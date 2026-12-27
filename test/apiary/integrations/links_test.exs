defmodule Apiary.Integrations.LinksTest do
  # The link of a reference (`Apiary.Integrations.Links`), by the steps of the section Links
  # in the README of the integration contract.
  use ExUnit.Case, async: true

  alias Apiary.Integrations.Links

  @commit "3e2d1c0b9a8f7e6d5c4b3a291807f6e5d4c3b2a1"
  @links [
    %{
      "system" => "code.example.com",
      "template" => "https://code.example.com/{collection_path}/commit/{path}"
    },
    %{
      "system" => "desk.example.com",
      "template" => "https://desk.example.com/conversations/{path}"
    }
  ]

  defp place(path, system \\ "code.example.com"), do: %{system: system, path: path}

  defp conversation(path),
    do: Links.fill(@links, place(path, "desk.example.com"), place("returns", "desk.example.com"))

  test "fills the contract's examples" do
    assert Links.fill(@links, place(@commit), place("acme/shop")) ==
             "https://code.example.com/acme/shop/commit/#{@commit}"

    assert conversation("48213") == "https://desk.example.com/conversations/48213"
  end

  test "writes each value as the contract's table has it" do
    for {value, written} <- [
          {"a/b", "a/b"},
          {"a b", "a%20b"},
          {"a?b", "a%3Fb"},
          {"a#b", "a%23b"},
          {"a%b", "a%25b"},
          {"ä", "%C3%A4"}
        ] do
      assert conversation(value) == "https://desk.example.com/conversations/" <> written
    end

    for value <- ["..", ".", "a//b", "a/../b", ""], do: assert(conversation(value) == nil)
    assert Links.fill(@links, place(@commit), place("acme/../shop")) == nil
  end

  test "a value cannot change the host" do
    links = [%{"system" => "code.example.com", "template" => "https://code.example.com/{path}"}]

    assert Links.fill(links, place("a@b"), place("acme/shop")) == "https://code.example.com/a%40b"
    assert Links.fill(links, place("//evil.example"), place("acme/shop")) == nil
  end

  test "makes no link for the collection itself" do
    path_alone = [
      %{"system" => "code.example.com", "template" => "https://code.example.com/{path}"}
    ]

    for links <- [@links, path_alone] do
      assert Links.fill(links, place("acme/shop"), place("acme/shop")) == nil
    end
  end

  test "makes no link without a template, a stored address or one system for both" do
    assert Links.fill([], place(@commit), place("acme/shop")) == nil
    assert Links.fill(@links, place(@commit), nil) == nil
    assert Links.fill(@links, place(@commit), place(nil, nil)) == nil
    assert Links.fill(@links, place(nil, nil), place("acme/shop")) == nil
    assert Links.fill(@links, place(@commit), place("acme/shop", "desk.example.com")) == nil
  end
end

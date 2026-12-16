defmodule Apiary.Adapters.ChangeNounTest do
  # What an adapter calls a work item's change request (`Apiary.Adapters.change_noun/2`):
  # the words its description declares for the kinds the work item can send it, when every
  # such kind has the same words; nil, for "change request", otherwise.
  use ExUnit.Case, async: true

  alias Apiary.Adapters
  alias Apiary.Nodes.Node

  @pull %{"one" => "pull request", "other" => "pull requests"}
  @merge %{"one" => "merge request", "other" => "merge requests"}

  defp adapter(kinds, nouns), do: %Node{kind: :adapter, change_kinds: kinds, change_nouns: nouns}

  test "one kind the adapter applies, with words: those words" do
    adapter = adapter(["pull-request", "reply"], %{"pull-request" => @pull})

    assert Adapters.change_noun(adapter, ["pull-request"]) ==
             %{one: "pull request", other: "pull requests"}

    # A kind the adapter does not apply does not count, nor does a kind named twice.
    assert Adapters.change_noun(adapter, ["pull-request", "pull-request", "summary"]) ==
             %{one: "pull request", other: "pull requests"}
  end

  test "two kinds with the same words: those words" do
    adapter = adapter(["pull-request", "patch"], %{"pull-request" => @pull, "patch" => @pull})

    assert Adapters.change_noun(adapter, ["pull-request", "patch"]) ==
             %{one: "pull request", other: "pull requests"}
  end

  test "kinds with different words, or a kind without words: nil" do
    adapter = adapter(["pull-request", "patch"], %{"pull-request" => @pull, "patch" => @merge})
    assert Adapters.change_noun(adapter, ["pull-request", "patch"]) == nil

    adapter = adapter(["pull-request", "reply"], %{"pull-request" => @pull})
    assert Adapters.change_noun(adapter, ["pull-request", "reply"]) == nil
    assert Adapters.change_noun(adapter, ["reply"]) == nil
  end

  test "no kind the adapter applies, or an adapter with no words or kinds: nil" do
    adapter = adapter(["pull-request"], %{"pull-request" => @pull})
    assert Adapters.change_noun(adapter, []) == nil
    assert Adapters.change_noun(adapter, ["reply"]) == nil

    assert Adapters.change_noun(adapter(["pull-request"], nil), ["pull-request"]) == nil
    assert Adapters.change_noun(adapter(nil, nil), ["pull-request"]) == nil
  end
end

defmodule Apiary.Kinds.RuntimeTest do
  use ExUnit.Case, async: true

  alias Apiary.Kinds.{Runtime, Runtimes}

  @path Path.expand("../../../priv/contract/runtimes.json", __DIR__)

  # The vendored runtime named `name`, as decoded.
  defp vendored(name) do
    @path
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("runtimes")
    |> Enum.find(&(&1["name"] == name))
  end

  defp with_key_auth(runtime, auth),
    do: put_in(runtime, ["model", "keys"], [%{hd(runtime["model"]["keys"]) | "auth" => auth}])

  test "the catalogue is each vendored runtime read" do
    assert Runtimes.list() == Enum.map(~w(claude codex), &Runtime.read!(vendored(&1)))
  end

  test "a runtime's sources are read, and a runtime without them stops the compile" do
    assert Runtime.read!(vendored("claude")).sources == ["output", "hooks"]
    assert Runtime.read!(vendored("codex")).sources == ["output", "hooks"]

    claude = vendored("claude")
    assert %Runtime{} = Runtime.read!(Map.put(claude, "must_understand", ["/sources/0"]))
    assert_raise KeyError, fn -> claude |> Map.delete("sources") |> Runtime.read!() end
  end

  test "a member that Qory Apiary does not read is ignored, at any depth" do
    claude = vendored("claude")
    read = Runtime.read!(claude)

    unknown =
      claude
      |> Map.put("zz", 1)
      |> put_in(["model", "zz"], 1)
      |> put_in(["model", "effort", "run", "zz"], 1)

    assert %{read | model: unknown["model"]} == Runtime.read!(unknown)

    auth = Map.put(%{"scheme" => "bearer"}, "zz", 1)
    assert %Runtime{model_keys: [%{"auth" => ^auth}]} = Runtime.read!(with_key_auth(claude, auth))
  end

  test "a must_understand that lists only members Qory Apiary reads is read" do
    claude = vendored("claude")

    for list <- [
          [],
          ["/name", "/reserves", "/egress_hosts/0"],
          ["/denies", "/denies/0", "/credential_files", "/credential_files/0"],
          ["/model/formats/0", "/model/keys/2/auth/oauth", "/model/effort/run/values"],
          ["/model/endpoint/variable", "/declares/0/hosts/1"]
        ] do
      assert %Runtime{name: "claude"} = Runtime.read!(Map.put(claude, "must_understand", list)),
             inspect(list)
    end

    auth = %{"scheme" => "header", "header" => "x-api-key", "must_understand" => ["/header"]}
    assert %Runtime{} = Runtime.read!(with_key_auth(claude, auth))
  end

  test "a must_understand that lists a member Qory Apiary does not read fails the compile" do
    claude = vendored("claude")

    for list <- [
          ["/zz"],
          ["/one_of"],
          ["/resume"],
          ["/model/overrides"],
          ["/model/effort/agent"],
          ["/declares/0/auth"],
          ["/must_understand"],
          ["/model/formats/01"],
          "/name"
        ] do
      assert_raise ArgumentError, ~r/must_understand/, fn ->
        Runtime.read!(Map.put(claude, "must_understand", list))
      end
    end

    for auth <- [
          %{"scheme" => "bearer", "must_understand" => ["/account_header"]},
          %{"scheme" => "bearer", "must_understand" => ["/zz"]}
        ] do
      assert_raise ArgumentError, ~r/must_understand/, fn ->
        Runtime.read!(with_key_auth(claude, auth))
      end
    end
  end

  test "an unknown scheme fails the compile, in a model key and in a declaration" do
    claude = vendored("claude")

    assert_raise ArgumentError, ~r/unknown scheme "digest"/, fn ->
      Runtime.read!(with_key_auth(claude, %{"scheme" => "digest"}))
    end

    declaration = %{"id" => "token", "name" => "TOKEN", "hosts" => [], "auth" => %{}}

    assert_raise ArgumentError, ~r/unknown scheme nil/, fn ->
      Runtime.read!(%{claude | "declares" => [declaration]})
    end
  end

  test "an unknown format fails the compile, in the model's formats and in a model key" do
    claude = vendored("claude")

    assert_raise ArgumentError, ~r/unknown format "anthropic-chat"/, fn ->
      Runtime.read!(put_in(claude, ["model", "formats"], ["anthropic-chat"]))
    end

    [key | _] = claude["model"]["keys"]

    assert_raise ArgumentError, ~r/unknown format "anthropic-chat"/, fn ->
      Runtime.read!(put_in(claude, ["model", "keys"], [%{key | "format" => "anthropic-chat"}]))
    end
  end
end

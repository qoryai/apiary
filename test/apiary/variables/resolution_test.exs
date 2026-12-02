defmodule Apiary.Variables.ResolutionTest do
  use ExUnit.Case, async: true

  alias Apiary.Variables.{Denied, Resolution, Variable}

  defp v(name, value, locked \\ false), do: %Variable{name: name, value: value, locked: locked}

  test "a lower level overrides a higher one, name by name" do
    resolution =
      Resolution.resolve([
        {:above, [v("A", "above"), v("B", "above")]},
        {:workspace, [v("B", "workspace"), v("C", "workspace")]},
        {:target, [v("C", "target"), v("D", "target")]}
      ])

    assert Resolution.values(resolution) == %{
             "A" => "above",
             "B" => "workspace",
             "C" => "target",
             "D" => "target"
           }

    assert Enum.map(resolution.entries, &{&1.name, &1.set_by}) == [
             {"A", :above},
             {"B", :workspace},
             {"C", :target},
             {"D", :target}
           ]
  end

  test "a lock holds against every level below it, which is set aside" do
    resolution =
      Resolution.resolve([
        {:above, [v("REGION", "eu", true)]},
        {:workspace, [v("REGION", "us"), v("LEVEL", "info", true)]},
        {:target, [v("REGION", "ap"), v("LEVEL", "debug")]}
      ])

    assert Resolution.values(resolution) == %{"REGION" => "eu", "LEVEL" => "info"}

    assert Resolution.entry(resolution, "REGION") == %{
             name: "REGION",
             value: "eu",
             set_by: :above,
             locked_by: :above,
             ignored: [:workspace, :target]
           }

    assert %{locked_by: :workspace, ignored: [:target]} = Resolution.entry(resolution, "LEVEL")
  end

  test "a lower level's lock replaces what is above it and holds below it" do
    resolution =
      Resolution.resolve([
        {:above, [v("A", "above")]},
        {:workspace, [v("A", "workspace", true)]},
        {:target, [v("A", "target")]}
      ])

    assert %{value: "workspace", set_by: :workspace, locked_by: :workspace, ignored: [:target]} =
             Resolution.entry(resolution, "A")
  end

  test "names are one whatever their case, spelled as the highest level spells them" do
    resolution =
      Resolution.resolve([{:workspace, [v("Node_Env", "a")]}, {:target, [v("NODE_ENV", "b")]}])

    assert Resolution.values(resolution) == %{"Node_Env" => "b"}
    assert Resolution.entry(resolution, "node_env").set_by == :target
  end

  test "a name Forager keeps, or that breaks the rule, is left out from any level" do
    resolution =
      Resolution.resolve([
        {:above, [v("QORY_TOKEN", "x"), v("qory_other", "x"), v("BAD-NAME", "x"), v("OK", "x")]},
        {:workspace, [%{name: nil, value: "x"}, %{name: "NO_VALUE", value: nil}]}
      ])

    assert Resolution.values(resolution) == %{"OK" => "x"}
  end

  test "an AGENT_ name that a save refuses is left out from any level, the others kept" do
    resolution =
      Resolution.resolve([
        {:above, [v("AGENT_", "x"), v("AGENT_QORY_X", "x"), v("AGENT_TEST_USER", "a")]},
        {:workspace, [v("AGENT_1X", "x"), v("AGENT_AGENT_X", "b"), v("agent_1x", "c")]}
      ])

    assert Resolution.values(resolution) == %{
             "AGENT_TEST_USER" => "a",
             "AGENT_AGENT_X" => "b",
             "agent_1x" => "c"
           }
  end

  test "the limits are 126 names and 65536 bytes of names and values" do
    full = Resolution.resolve([{:workspace, for(i <- 1..126, do: v("N#{i}", ""))}])
    assert Resolution.check_limits(full) == :ok

    over = Resolution.resolve([{:workspace, for(i <- 1..127, do: v("N#{i}", ""))}])
    assert Resolution.check_limits(over) == {:error, :too_many_names}

    exact = Resolution.resolve([{:workspace, [v("A", String.duplicate("x", 65_535))]}])
    assert Resolution.size(exact) == %{names: 1, bytes: 65_536}
    assert Resolution.check_limits(exact) == :ok

    large = Resolution.resolve([{:workspace, [v("AB", String.duplicate("x", 65_535))]}])
    assert Resolution.check_limits(large) == {:error, :too_large}

    # Bytes, not characters.
    assert Resolution.size(Resolution.resolve([{:workspace, [v("E", "é")]}])).bytes == 3
  end

  test "an empty chain resolves to nothing" do
    assert Resolution.values(Resolution.resolve([])) == %{}
    assert Resolution.entry(Resolution.resolve([]), "A") == nil
  end

  describe "the deny list" do
    test "it is Forager's, vendored: names, patterns, forge tokens and model keys" do
      list =
        "priv/contract/denied-variables.json" |> File.read!() |> Jason.decode!()

      assert Denied.names() == list["names"]
      assert Denied.patterns() == list["patterns"]
      assert Denied.forge_tokens() == list["forge_tokens"]
      assert Denied.model_keys() == list["model_keys"]

      assert "BUN_OPTIONS" in Denied.names()
      assert Denied.patterns() == ["*_PROXY", "QORY_*"]
      assert "GH_TOKEN" in Denied.forge_tokens()
      assert "ANTHROPIC_API_KEY" in Denied.model_keys()
      assert "OPENAI_API_KEY" in Denied.model_keys()
      assert "CODEX_API_KEY" in Denied.model_keys()
    end

    test "a name, a pattern, a forge token and a model key are left out of a run, whatever the case" do
      for name <- ["PATH", "path", "Bun_Options", "HTTP_PROXY", "no_proxy", "QORY_TOKEN"],
          do: assert(Denied.left_out?(name), name)

      for name <- [
            "GH_TOKEN",
            "gh_token",
            "GITHUB_TOKEN",
            "ANTHROPIC_API_KEY",
            "anthropic_api_key",
            "OPENAI_API_KEY",
            "openai_api_key",
            "CODEX_API_KEY",
            "codex_api_key"
          ],
          do: assert(Denied.left_out?(name), name)

      for name <- ["NODE_ENV", "PATHS", "HTTP_PROXY_X", "MY_GH_TOKEN", "MY_OPENAI_API_KEY"],
          do: refute(Denied.left_out?(name), name)
    end

    test "a placeholder is denied a name and a pattern, never a forge token or a model key" do
      for name <- ["PATH", "path", "BUN_OPTIONS", "HTTP_PROXY", "QORY_TOKEN"],
          do: assert(Denied.denied?(name), name)

      for name <- ["GH_TOKEN", "GITHUB_TOKEN", "GITLAB_TOKEN", "ANTHROPIC_API_KEY"],
          do: refute(Denied.denied?(name), name)
    end

    test "QORY_* is on it and refused, whatever the case" do
      for name <- ["QORY_", "QORY_TOKEN", "qory_token", "Qory_Run_Id"] do
        assert Denied.refused?(name)
        assert Denied.denied?(name)
        assert Denied.left_out?(name)
      end

      for name <- ["QORY", "QORYX", "MY_QORY_TOKEN", "_QORY_"] do
        refute Denied.refused?(name)
        refute Denied.denied?(name)
        refute Denied.left_out?(name)
      end

      # Any other name on the list is saved, and warned about.
      refute Denied.refused?("PATH")
    end

    test "a pattern matches a whole name, * any run of characters, the empty one included" do
      assert Denied.matches?("*_PROXY", "HTTP_PROXY")
      assert Denied.matches?("*_PROXY", "_PROXY")
      assert Denied.matches?("*_PROXY", "no_proxy")
      refute Denied.matches?("*_PROXY", "HTTP_PROXY_X")
      assert Denied.matches?("A*B*C", "ABC")
      assert Denied.matches?("A*B*C", "AxxBxxC")
      refute Denied.matches?("A*B", "AxxBx")
      assert Denied.matches?("PATH", "path")
      refute Denied.matches?("PATH", "PATHS")
      # Only * is special.
      refute Denied.matches?("A.B", "AxB")
    end
  end
end

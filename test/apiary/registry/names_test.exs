defmodule Apiary.Registry.NamesTest do
  # The image names of the registry layout (`Apiary.Registry.Names`): the names Qory
  # Apiary makes, and `layout?/1`, the check every entry of a token passes.
  use ExUnit.Case, async: true

  alias Apiary.Registry.Names

  @instance "0123456789abcdef"
  @organisation "6f1c2a3e-0b7d-4c55-9a8e-2d4f6b8c0e11"
  @workspace "2b8e5d71-4f0a-4c3e-8d16-7a9c0e2f4b53"

  test "a target's image name is the instance, the organisation and the target, each 16 hex" do
    name = Names.target_name(@instance, @organisation, "tg_example")
    assert [@instance, org, "targets", target] = String.split(name, "/")
    assert org == Names.organisation(@organisation)
    assert target == Names.target("tg_example")
    assert org =~ ~r/\A[0-9a-f]{16}\z/ and target =~ ~r/\A[0-9a-f]{16}\z/
    assert Names.layout?(name)
  end

  test "an environment image's name is of the layout" do
    key = Names.environment_key(@organisation, @workspace, "env-1", "amd64")
    name = Names.environment_name(@instance, @organisation, key)
    assert name == "#{@instance}/#{Names.organisation(@organisation)}/environments/#{key}"
    assert Names.layout?(name)
  end

  test "the environment key is the organisation, the workspace, the environment_ref and the architecture" do
    key = Names.environment_key(@organisation, @workspace, "env-1", "amd64")
    assert Names.environment_key(@organisation, @workspace, "env-1", "amd64") == key

    assert key ==
             ["qory registry environment key v2", @organisation, @workspace, "env-1", "amd64"]
             |> Jason.encode!()
             |> then(&:crypto.hash(:sha256, &1))
             |> binary_part(0, 8)
             |> Base.encode16(case: :lower)

    for other <- [
          Names.environment_key(Ecto.UUID.generate(), @workspace, "env-1", "amd64"),
          Names.environment_key(@organisation, Ecto.UUID.generate(), "env-1", "amd64"),
          Names.environment_key(@organisation, @workspace, "env-2", "amd64"),
          Names.environment_key(@organisation, @workspace, "env-1", "arm64"),
          Names.environment_key(@organisation, @workspace, "env-1", nil)
        ] do
      assert other =~ ~r/\A[0-9a-f]{16}\z/
      refute other == key
    end
  end

  test "an instance name that is not 16 lower-case hex digits makes no name" do
    for instance <- ["shared", "upstream", "", "0123456789ABCDEF", "0123456789abcde", nil] do
      refute Names.instance?(instance)

      assert_raise MatchError, fn ->
        Names.target_name(instance, @organisation, "tg_example")
      end
    end
  end

  test "names under shared/ are of the layout" do
    for name <- ["shared/base", "shared/tools/node-22"] do
      assert Names.layout?(name), name
    end
  end

  test "no other name is of the layout, an empty name first" do
    long = "shared/" <> String.duplicate("a", 249)
    assert byte_size(long) == 256

    for name <- [
          "",
          "shared",
          "shared/",
          "shared//base",
          "shared/Base",
          "shared/base/",
          "shared/-base",
          "upstream",
          "upstream/docker.io",
          "upstream/docker.io/library/alpine",
          "upstream/ghcr.io/example/tool",
          "upstream/mcr.microsoft.com/dotnet/sdk",
          "upstream/quay.io/example/tool",
          "upstream/registry.example/x",
          "upstream/docker.io/Library",
          "#{@instance}/#{@instance}/targets",
          "#{@instance}/#{@instance}/other/#{@instance}",
          "#{@instance}/#{@instance}/targets/#{@instance}/x",
          "#{@instance}/#{@instance}/targets/0123456789ABCDEF",
          "/#{@instance}/#{@instance}/targets/#{@instance}",
          "base",
          "library/alpine",
          long,
          nil,
          42
        ] do
      refute Names.layout?(name), inspect(name)
    end
  end
end

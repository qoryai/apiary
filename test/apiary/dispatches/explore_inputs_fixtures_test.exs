defmodule Apiary.Dispatches.ExploreInputsFixturesTest do
  # The explore contract's fixtures, vendored under `test/fixtures/contract/explore/v1/`,
  # against the vendored `inputs.schema.json` (`Apiary.ExploreInputsSchema`): each input
  # under `inputs/` is valid, and each under `invalid/` is refused. Each under `closed/`
  # has a member that the schema does not define, so it is valid here, as a reader
  # ignores such a member; the contract's closed copy refuses it.
  use ExUnit.Case, async: true

  alias Apiary.ExploreInputsSchema

  @dir Path.expand("../../fixtures/contract/explore/v1", __DIR__)

  defp read(file), do: file |> File.read!() |> Jason.decode!()

  test "each input is valid, and each invalid one refused" do
    valid = Path.wildcard(Path.join(@dir, "inputs/*.json"))
    closed = Path.wildcard(Path.join(@dir, "closed/*.json"))
    invalid = Path.wildcard(Path.join(@dir, "invalid/*.json"))
    assert {length(valid), length(closed), length(invalid)} == {9, 13, 44}

    for file <- valid ++ closed do
      assert ExploreInputsSchema.validate(read(file)) == :ok, file
    end

    for file <- invalid do
      assert {:error, _} = ExploreInputsSchema.validate(read(file)), file
    end
  end
end

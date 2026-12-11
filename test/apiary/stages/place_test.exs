defmodule Apiary.Stages.PlaceTest do
  # A place of a stage's sequence found again by its workflow in another version of the
  # stage (`Apiary.Stages.Place`).
  use ExUnit.Case, async: true

  alias Apiary.Stages.Place

  defp stage(sequence), do: %{"sequence" => Enum.map(sequence, &entry/1)}

  defp entry(body) when is_list(body),
    do: %{"loop" => %{"rounds" => 3, "body" => Enum.map(body, &entry/1)}}

  defp entry(workflow), do: %{"workflow" => workflow}

  test "a place whose workflow is still there stays" do
    assert Place.find(stage(["plan", "build"]), {1, nil}, "build") == {1, nil}
    # Also where the workflow runs earlier too.
    assert Place.find(stage(["build", "check", "build"]), {2, nil}, "build") == {2, nil}
  end

  test "a place whose workflow moved is at the workflow's first entry" do
    assert Place.find(stage(["prepare", "plan", "build"]), {0, nil}, "plan") == {1, nil}
    assert Place.find(stage(["prepare", ["build", "review"]]), {0, 1}, "review") == {1, 1}
  end

  test "a place in a loop goes to one in a loop first, and one outside to one outside" do
    stage = stage(["prepare", "review", ["build", "review"]])
    assert Place.find(stage, {0, 0}, "review") == {2, 1}
    assert Place.find(stage, {0, nil}, "review") == {1, nil}
    assert Place.find(stage([["build"]]), {1, nil}, "build") == {0, 0}
  end

  test "a workflow the stage no longer runs is at none" do
    assert Place.find(stage(["plan"]), {1, nil}, "build") == :none
    assert Place.find(%{}, {0, nil}, "build") == :none
  end

  test "the sequence's end is the new sequence's end, and an unknown workflow's place stays" do
    assert Place.find(stage(["plan", "build"]), {1, nil}, "") == {2, nil}
    assert Place.find(stage(["plan", "build"]), {1, nil}, nil) == {1, nil}
  end

  test "workflow/2 is the workflow at a place, empty at the end" do
    stage = stage(["plan", ["build", "review"]])
    assert Place.workflow(stage, {0, nil}) == "plan"
    assert Place.workflow(stage, {1, 1}) == "review"
    assert Place.workflow(stage, {2, nil}) == ""
  end

  test "start/1 is the first entry's place, in its loop where it is one" do
    assert Place.start(stage(["plan"])) == {0, nil}
    assert Place.start(stage([["build"]])) == {0, 0}
    assert Place.start(stage([])) == {0, nil}
  end
end

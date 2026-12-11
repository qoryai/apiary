defmodule Apiary.Stages.Place do
  # Place finds a place of a stage's sequence in another version of the stage
  # (`Apiary.Processes`), as pure functions. A place is `{entry, loop_entry}`: the index in
  # the sequence, and the index in the body of the loop there, nil outside a loop. An
  # `entry` of the sequence's length or more is the sequence's end.
  #
  # Work items, runs and sessions keep a place as indexes, with the workflow that runs
  # there, and a new version can add, remove or move a stage's entries. So a place is found
  # by its workflow: where it was if the stage still has the workflow there, else at the
  # workflow's first entry, one in a loop first for a place in a loop.
  @moduledoc false

  @type t :: {non_neg_integer, non_neg_integer | nil}

  @doc false
  # find/3 is the place in `stage` of `workflow`, which another version of the stage, or
  # this one, has at `place`; `""` is the sequence's end, and nil is an unknown workflow,
  # whose place stays. `:none` where the stage does not run the workflow.
  @spec find(map, t, String.t() | nil) :: t | :none
  def find(_stage, place, nil), do: place
  def find(stage, _place, ""), do: {length(sequence(stage)), nil}

  def find(stage, {_entry, loop_entry} = place, workflow) do
    found = for {at, %{"workflow" => ^workflow}} <- entries(stage), do: at
    in_loop? = is_integer(loop_entry)

    if place in found,
      do: place,
      else:
        Enum.find(found, fn {_entry, at} -> is_integer(at) == in_loop? end) ||
          List.first(found, :none)
  end

  @doc false
  # workflow/2 is the workflow of `stage` at `place`, `""` at the sequence's end.
  @spec workflow(map, t) :: String.t()
  def workflow(stage, place) do
    case List.keyfind(entries(stage), place, 0) do
      {_place, %{"workflow" => workflow}} -> workflow
      _end -> ""
    end
  end

  @doc false
  # start/1 is the place of the stage's first entry.
  @spec start(map) :: t
  def start(stage) do
    case entries(stage) do
      [{place, _entry} | _rest] -> place
      [] -> {0, nil}
    end
  end

  defp entries(stage) do
    stage
    |> sequence()
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"loop" => %{"body" => body}}, i} ->
        for {entry, j} <- Enum.with_index(body), do: {{i, j}, entry}

      {entry, i} ->
        [{{i, nil}, entry}]
    end)
  end

  defp sequence(stage), do: Map.get(stage, "sequence") || []
end

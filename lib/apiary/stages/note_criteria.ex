defmodule Apiary.Stages.NoteCriteria do
  # The acceptance criteria that a person's note changes: a request for changes or a move
  # (`Apiary.Stages.GateDecision`, `gd_…`) and an escalation's note
  # (`Apiary.Stages.Escalation`, `es_…`) keep, in `criteria`, the ids of the criteria the
  # person ticked. The run API sends them with the note, until a run of the stage ends
  # with a result and within the take in the note was written in
  # (`Apiary.Stages.notes/1`), and a consumer lets the next run change only those
  # criteria, the ones an answer opens and the ones the note itself asks to change.
  #
  # The criteria a person can tick are the live ones, those with no `removed`, of the
  # newest acceptance criteria of the work item: the newest version of
  # `acceptance-criteria` `main` that no cancelled run wrote, when it is no withdrawal
  # (`acceptance-criteria.schema.json`). `validate/2` is the check of a note's ids against
  # them, at the time of the note.
  #
  # The page offers the boxes only at a stage where the criteria are locked (`locked?/2`),
  # and `GET work-item` sends that as `stage.criteria_locked`.
  @moduledoc false

  import Ecto.Changeset,
    only: [apply_action: 2, change: 2, get_change: 2, put_change: 3, validate_change: 3]

  alias Apiary.Artifacts
  alias Apiary.Processes
  alias Apiary.Stages.Artifacts, as: Stored
  alias Apiary.WorkItems.WorkItem

  @pattern ~r/\Aac-[1-9][0-9]{0,3}\z/

  # locked?/2 is whether the acceptance criteria are locked at the stage `stage_id` of a
  # process version's document: the stage comes after the last stage of its process
  # (`Apiary.Processes.process_of/2`), in the process's order, whose declared outputs list
  # `acceptance-criteria`. With no such stage they are locked at no stage. The order is the
  # document's, whatever track the work item is on, so a stage that a track skips still
  # counts.
  @doc false
  @spec locked?(map | nil, String.t() | nil) :: boolean
  def locked?(document, stage_id) when is_binary(stage_id) do
    stages = process_stages(document, stage_id)
    at = Enum.find_index(stages, &(&1["id"] == stage_id))
    last = stages |> Enum.reverse() |> Enum.find_index(&writes_criteria?/1)

    is_integer(at) and is_integer(last) and at > length(stages) - 1 - last
  end

  def locked?(_document, _stage_id), do: false

  # locked_from/2 is the name of the first stage, in the order of the process of the stage
  # `stage_id`, from that stage on, where the criteria are locked (`locked?/2`): the name of
  # `stage_id` where they are locked there; nil where they are locked nowhere after it.
  @doc false
  @spec locked_from(map | nil, String.t() | nil) :: String.t() | nil
  def locked_from(document, stage_id) when is_binary(stage_id) do
    document
    |> process_stages(stage_id)
    |> Enum.drop_while(&(&1["id"] != stage_id))
    |> Enum.find_value(&(locked?(document, &1["id"]) && &1["name"]))
  end

  def locked_from(_document, _stage_id), do: nil

  # The stages of the process of `document` that has the stage `stage_id`, in order; []
  # for none.
  defp process_stages(document, stage_id) do
    stages = (Processes.process_of(document, stage_id) || %{})["stages"] || []
    Enum.filter(stages, &is_map/1)
  end

  defp writes_criteria?(stage) do
    case stage["outputs"] do
      outputs when is_list(outputs) ->
        Enum.any?(outputs, &match?(%{"type" => "acceptance-criteria"}, &1))

      _none ->
        false
    end
  end

  @typedoc "A live criterion: its id (`ac-3`) and its text."
  @type criterion :: %{id: String.t(), text: String.t()}

  # live/1 is the live criteria of an acceptance criteria document, a version's file
  # decoded, in the document's order; [] for a value of another shape.
  @doc false
  @spec live(term) :: [criterion]
  def live(%{"criteria" => criteria}) when is_list(criteria) do
    for %{"id" => id, "text" => text} = criterion <- criteria,
        is_binary(id) and is_binary(text) and not Map.has_key?(criterion, "removed"),
        do: %{id: id, text: text}
  end

  def live(_document), do: []

  # current/1 is the live criteria of the work item's newest acceptance criteria, [] for
  # none: `{:error, :store_unavailable}` when the store cannot read that version's file.
  @doc false
  @spec current(WorkItem.t()) :: {:ok, [criterion]} | {:error, :store_unavailable}
  def current(%WorkItem{} = work_item) do
    with %{} = artifact <-
           Enum.find(
             Artifacts.list(work_item),
             &(&1.type == "acceptance-criteria" and &1.name == "main")
           ),
         %{withdrawn: false} = version <- Artifacts.newest_counted(artifact),
         {:ok, document} <- Stored.stored_json(version) do
      {:ok, live(document)}
    else
      {:error, :store_unavailable} = error -> error
      _none -> {:ok, []}
    end
  end

  # checked/2 is `ids`, the criteria a person ticked with a note on the work item, checked
  # against the live criteria of its newest acceptance criteria (`validate/2`) and put in
  # their order: `{:error, {:invalid, :criteria}}` for ids that `validate/2` refuses, and
  # `{:error, :store_unavailable}` when the store cannot read that version's file. No id
  # reads no file.
  @doc false
  @spec checked(WorkItem.t(), [String.t()]) ::
          {:ok, [String.t()]} | {:error, {:invalid, :criteria} | :store_unavailable}
  def checked(%WorkItem{}, []), do: {:ok, []}

  def checked(%WorkItem{} = work_item, ids) when is_list(ids) do
    with {:ok, live} <- current(work_item) do
      {%{criteria: []}, %{criteria: {:array, :string}}}
      |> change(criteria: ids)
      |> validate(live)
      |> apply_action(:validate)
      |> case do
        {:ok, %{criteria: criteria}} -> {:ok, criteria}
        {:error, _changeset} -> {:error, {:invalid, :criteria}}
      end
    end
  end

  def checked(%WorkItem{}, _ids), do: {:error, {:invalid, :criteria}}

  # validate/2 checks the ids in the change of `criteria` against `live`, the live
  # criteria at the time of the note (`current/1`): each id has the shape `ac-` and a
  # number from 1 to 9999 with no leading zero, appears once, and is the id of one of
  # `live`. A valid change is put in the order of `live`.
  @doc false
  @spec validate(Ecto.Changeset.t(), [criterion]) :: Ecto.Changeset.t()
  def validate(changeset, live) do
    ids = live |> Enum.map(& &1.id) |> Enum.uniq()

    changeset =
      validate_change(changeset, :criteria, fn :criteria, criteria ->
        cond do
          not Enum.all?(criteria, &(is_binary(&1) and Regex.match?(@pattern, &1))) ->
            [criteria: "has an id that is not a criterion's id"]

          Enum.uniq(criteria) != criteria ->
            [criteria: "has an id twice"]

          not Enum.all?(criteria, &(&1 in ids)) ->
            [criteria: "has an id that is not a live criterion"]

          true ->
            []
        end
      end)

    case {changeset.valid?, get_change(changeset, :criteria)} do
      {true, [_ | _] = criteria} ->
        put_change(changeset, :criteria, Enum.filter(ids, &(&1 in criteria)))

      _invalid_or_none ->
        changeset
    end
  end
end

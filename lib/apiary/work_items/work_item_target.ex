defmodule Apiary.WorkItems.WorkItemTarget do
  # One target of a work item, from the `targets.json` of its proposal's version: a
  # member's confirmation of the proposal sets it (`confirmed/2`), else the queue of a run
  # of a stage after Explore does (`settled/2`). It is the target
  # (`Apiary.Runs.Target`), its place in the file's order, from 1, and why the work item is
  # for it. A work item has 1 to 20, or none. Its target columns are read only for a work
  # item with none: a change request's take in, a take in at a later stage and `settled/2`,
  # for a proposal with no `targets.json`, write them. A move to another
  # workspace keeps the first target, made in that workspace where it has none, and the
  # columns (`Apiary.WorkItems.Moves`).
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.Adapters.Collection
  alias Apiary.Artifacts
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Version}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Repo
  alias Apiary.Runs.Target
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.{Explore, WorkItem}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "work_item_targets" do
    field :position, :integer
    field :why, :string
    field :inserted_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, WorkItem
    belongs_to :target, Target
  end

  @doc false
  # confirmed/2 sets the targets of `work_item`, held under its lock, from the
  # `targets.json` of the proposal version that the run `attempt` of its take in stands
  # at (`Apiary.WorkItems.Explore.proposal_version/3`), as the confirmation of that run
  # keeps it: each of its targets that is still a target of the work item's workspace, in
  # the file's order, in place of those before. `{:ok, work_item}`, unchanged for a
  # version with no `targets.json` or none of whose targets is left, which keeps the work
  # item's targets; `{:error, :store_unavailable}` where the store cannot give the file.
  @spec confirmed(WorkItem.t(), pos_integer) ::
          {:ok, WorkItem.t()} | {:error, :store_unavailable | Ecto.Changeset.t()}
  def confirmed(%WorkItem{} = work_item, attempt) do
    case proposed(work_item, attempt) do
      {:ok, [_ | _] = targets} -> set(work_item, targets)
      {:error, :store_unavailable} = unread -> unread
      _none -> {:ok, work_item}
    end
  end

  @doc false
  # settled/2 gives `work_item`, held under its lock, its targets before a run of a stage
  # after Explore is queued, where it has none and its workspace's domain requires one: the
  # targets of the `targets.json` of the proposal version that the take in's newest run of
  # the stage `explore_id`, Explore's, stands at, as a confirmation sets them; or, where
  # there is no such file, the target of its ticket, else of the ticket's collection, in
  # its target columns, where that is a destination of its workspace now
  # (`Apiary.Targets.destinations/1`). `{:ok, work_item}`, with the columns written;
  # unchanged for a work item with a target, for a test work item, and where neither gives
  # one, as for a file none of whose targets is left. `{:error, :store_unavailable}` where
  # the store cannot give the file.
  @spec settled(WorkItem.t(), String.t()) :: {:ok, WorkItem.t()} | {:error, :store_unavailable}
  def settled(%WorkItem{test: true} = work_item, _explore_id), do: {:ok, work_item}

  def settled(%WorkItem{} = work_item, explore_id) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    if targets(work_item) == [] and Domain.target_required?(workspace) do
      case proposed(work_item, explore_attempt(work_item, explore_id)) do
        {:ok, [_ | _] = targets} -> set(work_item, targets)
        {:ok, []} -> {:ok, work_item}
        :no_file -> {:ok, put_target!(work_item, ticket_target(work_item, workspace))}
        {:error, :store_unavailable} = unread -> unread
      end
    else
      {:ok, work_item}
    end
  end

  defp explore_attempt(work_item, explore_id) do
    Repo.one(
      from d in DispatchRun,
        as: :dispatch,
        where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
        where: ^Explore.at_stage(explore_id, true),
        select: max(d.attempt)
    )
  end

  # The target of the ticket of `work_item`, else of the ticket's collection, where it is a
  # destination of `workspace` now and keeps the rules of its domain; else nil. A ticket or
  # a collection that its adapter has not listed again since a migration cleared the
  # targets has no target ref: the collection's ref then stands for it.
  defp ticket_target(work_item, workspace) do
    ref =
      work_item.item_id &&
        Repo.one(
          from i in Item,
            join: c in Collection,
            on: c.id == i.collection_id,
            where: i.id == ^work_item.item_id,
            select:
              coalesce(
                i.target_collection_external_ref,
                coalesce(c.target_collection_external_ref, c.external_ref)
              )
        )

    key = [workspace_id: workspace.id, adapter_id: work_item.adapter_id]

    with true <- is_binary(ref),
         %Target{public_id: id} = target <-
           Repo.get_by(Target, key ++ [collection_external_ref: ref], log: false),
         true <- Enum.any?(Apiary.Targets.destinations(workspace.id), &(&1.id == id)),
         :ok <- Domain.check_target(workspace, target) do
      target
    else
      _none -> nil
    end
  end

  defp put_target!(work_item, nil), do: work_item

  defp put_target!(work_item, %Target{} = target) do
    fields = [
      target_collection_external_ref: target.collection_external_ref,
      target_system: target.system,
      target_path: target.path
    ]

    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), [set: fields],
        log: false
      )

    struct!(work_item, fields)
  end

  # The targets of the `targets.json` of the proposal version that the run `attempt` of the
  # work item's take in stands at, `{target, why}` in the file's order: `{:ok, targets}`,
  # with those that are still targets of its workspace; `:no_file` where the version has no
  # such file, or there is no version; `{:error, :store_unavailable}` where the store cannot
  # give the file.
  defp proposed(work_item, attempt) do
    number = attempt && Explore.proposal_version(work_item.id, work_item.take_in, attempt)

    case number && targets_file(work_item, number) do
      nil ->
        :no_file

      %ArtifactFile{} = file ->
        with {:ok, listed} <- read(file), do: {:ok, resolved(work_item, listed)}
    end
  end

  defp targets_file(work_item, number) do
    Repo.one(
      from f in ArtifactFile,
        join: v in Version,
        on: v.id == f.version_id,
        join: a in Artifact,
        on: a.id == v.artifact_id,
        where: a.work_item_id == ^work_item.id and a.type == "proposal" and a.name == "main",
        where: v.number == ^number and f.filename == "targets.json"
    )
  end

  # The `{id, why}` of each target of the file, in its order, which the push checked
  # (`Apiary.Artifacts.push/5`), none for a file that is not one; `{:error,
  # :store_unavailable}` where the store cannot give the file.
  defp read(file) do
    with {:ok, source} <- Artifacts.open_file(file),
         {:ok, bytes} <- bytes(source),
         {:ok, %{"targets" => targets}} when is_list(targets) <- Jason.decode(bytes) do
      {:ok, for(%{"id" => id, "why" => why} <- targets, do: {id, why})}
    else
      {:error, %Jason.DecodeError{}} -> {:ok, []}
      {:ok, _other} -> {:ok, []}
      {:error, _unreadable} -> {:error, :store_unavailable}
    end
  end

  defp bytes(path) when is_binary(path), do: File.read(path)
  defp bytes(stream), do: {:ok, Enum.join(stream)}

  # Each listed target that is a target of the work item's workspace, with its `why`.
  defp resolved(work_item, listed) do
    ids = Enum.map(listed, &elem(&1, 0))

    found =
      Repo.all(
        from t in Target, where: t.workspace_id == ^work_item.workspace_id and t.public_id in ^ids
      )
      |> Map.new(&{&1.public_id, &1})

    for {id, why} <- listed, Map.has_key?(found, id), do: {found[id], why}
  end

  @doc false
  # run_targets/1 is the ids of the targets that the stage runs of `work_item` after
  # Explore run in, one run each: its target rows in order; else the row of its target
  # (`WorkItem.target/1`), made where its workspace has none (`Target.id_of/3`); else
  # `[nil]`, for a work item with no target. Any other run of the work item runs in the
  # first.
  @spec run_targets(map) :: [Ecto.UUID.t() | nil, ...]
  def run_targets(%{id: id} = work_item) do
    rows =
      Repo.all(
        from t in __MODULE__,
          where: t.work_item_id == ^id,
          order_by: t.position,
          select: t.target_id
      )

    case {rows, WorkItem.target(work_item)} do
      {[_ | _], _target} -> rows
      {[], nil} -> [nil]
      {[], target} -> [Target.id_of(work_item.organisation_id, work_item.workspace_id, target)]
    end
  end

  @doc false
  # targets/1 is the targets of `work_item`: its target rows in order, else its one
  # target (`WorkItem.target/1`), else none.
  @spec targets(WorkItem.t()) :: [Apiary.Lingo.Domain.target()]
  def targets(%WorkItem{id: id} = work_item) do
    rows =
      Repo.all(
        from w in __MODULE__,
          join: t in Target,
          on: t.id == w.target_id,
          where: w.work_item_id == ^id,
          order_by: w.position,
          select: t
      )

    if rows == [], do: List.wrap(WorkItem.target(work_item)), else: rows
  end

  @doc false
  # set/2 sets `targets`, `{target, why}` in order, 1 to 20 targets of the workspace of
  # `work_item`, held under its lock, as its targets, in place of those before, as a
  # confirmation sets them (`confirmed/2`).
  @spec set(WorkItem.t(), [{Target.t(), String.t()}, ...]) :: {:ok, WorkItem.t()}
  def set(%WorkItem{} = work_item, [_first | _rest] = targets) do
    now = DateTime.utc_now()
    Repo.delete_all(from t in __MODULE__, where: t.work_item_id == ^work_item.id)

    rows =
      for {{target, why}, position} <- Enum.with_index(targets, 1),
          do: %{
            id: Ecto.UUID.generate(),
            organisation_id: work_item.organisation_id,
            workspace_id: work_item.workspace_id,
            work_item_id: work_item.id,
            target_id: target.id,
            position: position,
            why: why,
            inserted_at: now
          }

    Repo.insert_all(__MODULE__, rows)
    {:ok, work_item}
  end
end

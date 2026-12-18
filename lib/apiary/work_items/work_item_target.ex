defmodule Apiary.WorkItems.WorkItemTarget do
  # One target of a work item, which a member's confirmation of a proposal sets from the
  # `targets.json` of its version (`confirmed/2`): the target (`Apiary.Runs.Target`), its
  # place in the file's order, from 1, and why the work item is for it. A work item has
  # 1 to 20, or none. Its target columns are read only for a work item with none: a change
  # request's take in and a take in at a later stage write them. A move to another
  # workspace keeps the first target, made in that workspace where it has none, and the
  # columns (`Apiary.WorkItems.Moves`).
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.Artifacts
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Version}
  alias Apiary.Repo
  alias Apiary.Runs.Target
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
    number = Explore.proposal_version(work_item.id, work_item.take_in, attempt)

    with %ArtifactFile{} = file <- number && targets_file(work_item, number),
         {:ok, listed} <- read(file),
         [_ | _] = targets <- resolved(work_item, listed) do
      set(work_item, targets)
    else
      {:error, :store_unavailable} = unread -> unread
      _none -> {:ok, work_item}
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
  # (`Apiary.Artifacts.push/5`); `{:error, :store_unavailable}` where the store cannot
  # give the file.
  defp read(file) do
    with {:ok, source} <- Artifacts.open_file(file),
         {:ok, bytes} <- bytes(source),
         {:ok, %{"targets" => targets}} when is_list(targets) <- Jason.decode(bytes) do
      {:ok, for(%{"id" => id, "why" => why} <- targets, do: {id, why})}
    else
      {:error, %Jason.DecodeError{}} -> :error
      {:ok, _other} -> :error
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

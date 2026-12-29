defmodule Apiary.Runs.PushedCommit do
  # One commit a run reported it pushed to a place in another system, one row per commit and
  # place, kept in the order the run reported them. The run's qory reports each push through
  # the run API (`POST /v1/runs/<run_id>/pushed-commits`, docs/contract/run-api.md); the
  # next run of the work item reads the list (`for_run/2`) to continue from it, and the
  # place keeps the last one as its head (`Apiary.Dispatches.WritePlace.pushed!/3`).
  #
  # `collection` and `write_path` are the place the commit moved, as the run sent them: the
  # collection's ref and the path there, such as the run's `write_place` ref or a change
  # request's `write_path`. `system` and `path` are the repository the commit went
  # to, labels as the run sent them (`Apiary.Runs.Target.label/1`). `commit` is the
  # reference of the result, 1 to 256 bytes in the form of the workspace's domain
  # (`Apiary.Lingo.Domain.result_ref?/2`): in the software domain the full commit id.
  # `sequence` is the position in the run's list, from 1; `at` is when
  # Qory Apiary stored the row. `commits` is the newest commits of the push, which only a
  # member's run sends (`Apiary.Runs.Run.member?/1`), for that run's page: oldest first in
  # git's order, the last one `commit`, each `%{"commit", "subject", "time"}` as the run sent
  # it; nil for none. `subject` is a repository's text.
  #
  # Not an event projection: the rows are kept when a run's events are pruned
  # (`Apiary.Retention`) and go with the run.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.Repo
  alias Apiary.Runs.{Run, Target}
  alias Apiary.WorkItems.WorkItem

  @typedoc "One commit of one run."
  @type t :: %__MODULE__{}

  @typedoc "A commit as `for_run/2` lists it."
  @type entry :: %{
          collection: String.t(),
          write_path: String.t(),
          system: String.t(),
          path: String.t(),
          commit: String.t(),
          run_id: String.t(),
          cancelled: boolean,
          at: DateTime.t()
        }

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "run_pushed_commits" do
    field :sequence, :integer
    field :collection, :string
    field :write_path, :string
    field :system, :string
    field :path, :string
    field :commit, :string
    field :commits, {:array, :map}
    field :at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :run, Apiary.Runs.Run
  end

  @doc """
  Why a run's report is refused, or nil: `:run_ended` once the run's end is recorded, its
  run of the queue ended. A report is not refused while a member's cancel is requested
  (`Apiary.Runs.Run.cancel_requested?/1`): the run goes on until its exit arrives, and what
  it pushed before then is on the forge's branch, so it is kept and listed with the mark
  of the cancel. The one place the rule is written; `record/3` reads it under the work
  item's lock.
  """
  @spec refusal(DispatchRun.t() | nil) :: :run_ended | nil
  def refusal(%DispatchRun{state: :ended}), do: :run_ended
  def refusal(_dispatch_run), do: nil

  @doc """
  Stores the commits `repositories`, `[%{system:, path:, collection:, write_path:,
  commit:}]`, each with the `commits` of the push where the run sent them, as the next
  rows of the run's list, in the order given, `:ok`, and keeps the last commit of each
  place the run holds as its head (`Apiary.Dispatches.WritePlace.pushed!/3`). A commit the
  run reported before for the same place, system and path, or twice in `repositories`, is
  stored once and takes no position. Under the work item's lock, as a push and a cancel
  take it, with the run's run of the queue read again:
  `{:error, :run_ended}` when `refusal/1` says so, `{:error, :not_writable}` for a run
  with no target, `{:error, {:not_held, index}}` for a member's run
  (`Apiary.Runs.Run.member?/1`) where the entry at `index`, from 0, has a place that the run
  does not hold (`Apiary.Dispatches.WritePlace.held?/3`), and `{:error, :not_found}` for a
  work item or a run that is gone. An error stores nothing.
  """
  @spec record(WorkItem.t(), Run.t(), [map]) ::
          :ok
          | {:error, :run_ended | :not_writable | :not_found | {:not_held, non_neg_integer}}
  def record(%WorkItem{} = work_item, %Run{} = run, repositories) when is_list(repositories) do
    result =
      Repo.transact(fn ->
        with %WorkItem{} <- held(work_item),
             %Run{} = run <- Repo.get(Run, run.id),
             %DispatchRun{} = dispatch_run <- Repo.get(DispatchRun, run.dispatch_run_id),
             nil <- refusal(dispatch_run),
             {:target, %{}} <- {:target, Target.dispatched(dispatch_run.id)},
             :ok <- held_places(run, repositories) do
          :ok = store(run, repositories)
          {:ok, WritePlace.pushed!(run.organisation_id, dispatch_run.id, repositories)}
        else
          :run_ended -> {:error, :run_ended}
          {:target, nil} -> {:error, :not_writable}
          {:not_held, _index} = not_held -> {:error, not_held}
          _gone -> {:error, :not_found}
        end
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  defp held(%WorkItem{id: id, workspace_id: workspace_id}) do
    Repo.one(
      from w in WorkItem,
        where: w.id == ^id and w.workspace_id == ^workspace_id,
        lock: "FOR UPDATE"
    )
  end

  # On a machine qory alone reports, on the host; on a member's computer any program that
  # can use the member's key can. The take holds each place that the run's documents let it
  # write, until the run ends.
  defp held_places(%Run{organisation_id: organisation_id, dispatch_run_id: id} = run, entries) do
    index =
      Run.member?(run) &&
        Enum.find_index(entries, &(not WritePlace.held?(organisation_id, id, &1)))

    if index, do: {:not_held, index}, else: :ok
  end

  defp store(%Run{} = run, repositories) do
    stored =
      MapSet.new(
        Repo.all(
          from c in __MODULE__,
            where: c.run_id == ^run.id,
            select: {c.collection, c.write_path, c.system, c.path, c.commit}
        )
      )

    last =
      Repo.one(from c in __MODULE__, where: c.run_id == ^run.id, select: max(c.sequence)) || 0

    now = DateTime.utc_now()

    rows =
      repositories
      |> Enum.map(&{{&1.collection, &1.write_path, &1.system, &1.path, &1.commit}, &1[:commits]})
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.reject(&MapSet.member?(stored, elem(&1, 0)))
      |> Enum.with_index(last + 1)
      |> Enum.map(fn {{{collection, write_path, system, path, commit}, commits}, sequence} ->
        %{
          id: Ecto.UUID.generate(),
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          sequence: sequence,
          collection: collection,
          write_path: write_path,
          system: system,
          path: path,
          commit: commit,
          commits: commits,
          at: now
        }
      end)

    if rows != [], do: Repo.insert_all(__MODULE__, rows)
    :ok
  end

  @doc """
  The commits the earlier runs of the run's work item reported, each as an entry, with none
  that `run` reported: the runs of the work item (`work_item_id` of their run of the queue,
  whatever their stage) with a lower number than `run`'s, and the earlier runs of the
  workspace that pushed to one of the work item's places, such as its group's runs
  (`Apiary.Dispatches.WritableChanges.grouped/1`), ordered by run number, then by the
  position in the run's list. `cancelled` is whether a member cancelled the run that
  reported the commit (`cancel_requested_at`), read now: a run that ended at its time limit,
  was released or lost its machine has no mark. `[]` for none.
  """
  @spec for_run(WorkItem.t(), Run.t()) :: [entry]
  def for_run(%WorkItem{id: work_item_id} = work_item, %Run{id: run_id, number: number})
      when is_integer(number) do
    query =
      from(c in __MODULE__,
        join: r in Run,
        on: r.id == c.run_id,
        join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        where: r.id != ^run_id and r.number < ^number,
        select: %{
          id: c.id,
          number: r.number,
          sequence: c.sequence,
          collection: c.collection,
          write_path: c.write_path,
          system: c.system,
          path: c.path,
          commit: c.commit,
          run_id: r.node_run_id,
          cancelled: not is_nil(r.cancel_requested_at),
          at: c.at
        }
      )

    # Two reads, each by its own index: the runs of the work item, and the commits of its
    # places, one in each target, which runs of another work item, such as its group's,
    # may have pushed.
    place =
      for place <- WritePlace.work_places(work_item),
          entry <-
            Repo.all(
              from [c] in query,
                where: c.workspace_id == ^work_item.workspace_id,
                where: c.collection == ^place.collection and c.write_path == ^place.path
            ),
          do: entry

    Repo.all(from [_c, _r, d] in query, where: d.work_item_id == ^work_item_id)
    |> Enum.concat(place)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&{&1.number, &1.sequence})
    |> Enum.map(&Map.drop(&1, [:id, :number, :sequence]))
    |> selection()
  end

  def for_run(_work_item, _run), do: []

  @doc false
  # of_run/1 is the commits that `run` reported, in the order it reported them, each as an
  # entry of `for_run/2`, which leaves them out, with the `commits` of its push.
  @spec of_run(Run.t()) :: [map]
  def of_run(%Run{id: run_id} = run) do
    Repo.all(
      from c in __MODULE__,
        where: c.run_id == ^run_id,
        order_by: c.sequence,
        select: map(c, [:collection, :write_path, :system, :path, :commit, :commits, :at])
    )
    |> Enum.map(&Map.merge(&1, %{run_id: run.node_run_id, cancelled: Run.cancel_requested?(run)}))
  end

  # Which of the ordered entries `GET work-item` lists. All of them: qory reads the whole
  # list of every earlier run, since a cancelled run's commits are all needed to tell them
  # from a commit nobody reported. The one place to narrow the list.
  defp selection(entries), do: entries
end

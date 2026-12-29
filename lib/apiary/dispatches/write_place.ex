defmodule Apiary.Dispatches.WritePlace do
  # A place that runs write, and its lock: one row per organisation, collection and path,
  # never per work item. The path is a change request's `write_path`, or the `ref` of the
  # work place that the workspace type makes for a work item (`Apiary.Lingo.Domain.write_place/3`).
  #
  # A run with access `write` locks its work place, the `write_path` of each change
  # request it may write and the place of each work item its work item groups
  # (`of_run/1`); a run that reads locks none. The claim takes the
  # places (`take/1`): it records itself as each place's run (`dispatch_run_id`), and holds
  # the place while it is claimed or handed over. Runs that share a place so go one after
  # another, whatever their work item: the run of the process that starts on a conflict
  # first, then by rank, the order of their processes in the workspace's process file
  # (`ahead/3`), then by the queue's order, `queued_at`. A waiting
  # run is a row of the queue, so its wait survives a restart.
  #
  # shortcut: `dispatch_run_id` has no foreign key, so a run gone with its workspace leaves
  # its id, which holds nothing; add the key when a reader needs the run itself.
  #
  # `pushed_head` is the last commit that a run holding the place reported it pushed there
  # (`pushed!/3`), in the form of `Apiary.Lingo.Domain.result_ref?/2`, with `pushed_at`;
  # nil before the first.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Apiary.Dispatches.{DispatchRun, WritableChanges}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Repo
  alias Apiary.Runs.{RunCredentials, Target}
  alias Apiary.Stages
  alias Apiary.WorkItems.WorkItem

  @typedoc "A place that runs write: its collection's ref and its path there."
  @type place :: %{collection: String.t(), path: String.t()}

  @typedoc "A place's row."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "write_places" do
    field :collection, :string
    field :path, :string
    field :pushed_head, :string
    field :pushed_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :dispatch_run, DispatchRun
  end

  @doc """
  The places the run of the queue locks: none for a run that reads, or that has no work
  item; else its work place in the target it runs in (`work_place/2`), the `write_path` of each change
  request it may write (`Apiary.Dispatches.WritableChanges.sources/1`) and the place of
  each work item it groups (`Apiary.Dispatches.WritableChanges.grouped/1`), each once. A run
  whose harness walk has not resolved counts as one that writes.
  """
  @spec of_run(DispatchRun.t()) :: [place]
  def of_run(%DispatchRun{work_item_id: nil}), do: []

  def of_run(%DispatchRun{} = run) do
    if writes?(run), do: places(run), else: []
  end

  defp writes?(%DispatchRun{id: id} = run) do
    pending? =
      Repo.exists?(from h in RunHarness, where: h.dispatch_run_id == ^id and h.state == :pending)

    pending? or RunCredentials.run_access(run) == :write
  end

  defp places(%DispatchRun{work_item_id: work_item_id} = run) do
    work = WorkItem |> Repo.get(work_item_id) |> work_place(Target.dispatched(run.id))

    ids = for {_why, id} <- WritableChanges.sources(run), do: id

    changes =
      Repo.all(
        from c in Apiary.ChangeRequests.ChangeRequest,
          where: c.id in ^ids and c.organisation_id == ^run.organisation_id,
          where: not is_nil(c.write_path),
          select: %{collection: c.collection, path: c.write_path}
      )

    # A start run pushes nothing, so it lists no grouped place (`WritableChanges.form/4`).
    grouped =
      if Apiary.Stages.start_run?(run),
        do: [],
        else:
          for(
            entry <- WritableChanges.grouped(work_item_id),
            do: %{collection: entry.collection, path: entry.write_path}
          )

    Enum.uniq(List.wrap(work) ++ changes ++ grouped)
  end

  @doc """
  The work places of the work item, one in each of its targets, in order
  (`Apiary.WorkItems.WorkItemTarget`); else its one work place in its target
  (`WorkItem.target/1`); `[]` for none. Each stage run after Explore writes the place in
  its target.
  """
  @spec work_places(WorkItem.t()) :: [place]
  def work_places(%WorkItem{} = item) do
    for target <- Apiary.WorkItems.WorkItemTarget.targets(item),
        place = work_place(item, target),
        do: place
  end

  @doc """
  The work place of the work item in `target`, the target a run of it runs in: the
  target's collection, and the `ref` its workspace type makes from the name of the work
  item's place (`Apiary.WorkItems.PlaceName`). Nil for no target.
  """
  @spec work_place(WorkItem.t() | nil, Apiary.Lingo.Domain.target() | nil) :: place | nil
  def work_place(%WorkItem{place_name: name} = item, %{collection_external_ref: collection})
      when is_binary(name) and is_binary(collection) do
    workspace = Repo.get(Workspace, item.workspace_id)
    %{collection: collection, path: Domain.write_place(workspace, name, collection).ref}
  end

  def work_place(_work_item, _target), do: nil

  @doc """
  Takes the places of the run of the queue for the claim's transaction (`of_run/1`):
  `:ok`, with the run recorded as each place's run, or `:busy`, when another claim holds
  one of them, another run holding one is claimed or handed over (`holder/3`), a
  waiting run that goes first writes one (`ahead/3`), or a start of the process that
  starts on a conflict waits on the run's work item, for a run of another process
  (`Apiary.Stages`): its run goes first once it starts. The
  places are taken with transaction-level advisory locks, without waiting, so two claims
  that have not committed never both take a place; once a claim commits, the run's state
  holds its places. A run with no places takes none. `order` is as `ahead/3` takes it.
  """
  @spec take(DispatchRun.t(), order | nil | :read) :: :ok | :busy
  def take(%DispatchRun{} = run, order \\ :read) do
    case of_run(run) do
      [] ->
        :ok

      places ->
        order = if order == :read, do: order(run.workspace_id), else: order

        if Enum.all?(places, &locked?(run.organisation_id, &1)) and
             is_nil(holder(run.organisation_id, places, run.id)) and
             is_nil(ahead(run, places, order)) and not conflict_held?(run, order) do
          hold!(run, places)
        else
          :busy
        end
    end
  end

  @doc """
  Whether a start of the process that starts on a conflict waits on the work item of
  `run`, a run of another process, which then waits on its places (`take/2`). `order` is
  as `ahead/3` takes it.
  """
  @spec conflict_held?(DispatchRun.t(), order | nil | :read) :: boolean
  def conflict_held?(run, order \\ :read)

  def conflict_held?(run, :read), do: conflict_held?(run, order(run.workspace_id))

  def conflict_held?(run, %{resolver: resolver, processes: processes})
      when is_binary(resolver) do
    process = Map.get_lazy(processes, run.id, fn -> Stages.run_process(run) end)

    process != resolver and
      Apiary.Facts.MemberStart.process_open?(run.work_item_id, resolver)
  end

  def conflict_held?(_run, _order), do: false

  defp locked?(organisation_id, %{collection: collection, path: path}) do
    {:ok, organisation} = Ecto.UUID.dump(organisation_id)

    %{rows: [[locked]]} =
      Repo.query!(
        "SELECT pg_try_advisory_xact_lock(hashtextextended('apiary:write-place:' || $1::uuid::text || ':' || $2 || ':' || $3, 0))",
        [organisation, collection, path]
      )

    locked
  end

  defp hold!(%DispatchRun{id: id, organisation_id: organisation_id}, places) do
    rows =
      for place <- places,
          do: %{
            id: Ecto.UUID.generate(),
            organisation_id: organisation_id,
            collection: place.collection,
            path: place.path,
            dispatch_run_id: id
          }

    {_count, _rows} =
      Repo.insert_all(__MODULE__, rows,
        on_conflict: {:replace, [:dispatch_run_id]},
        conflict_target: [:organisation_id, :collection, :path]
      )

    :ok
  end

  @doc """
  The run of the queue, other than `except`, that holds one of `places` of the
  organisation: claimed or handed over, and recorded as the place's run. Nil for none.
  """
  @spec holder(Ecto.UUID.t(), [place], Ecto.UUID.t() | nil) :: DispatchRun.t() | nil
  def holder(_organisation_id, [], _except), do: nil

  def holder(organisation_id, places, except) do
    any =
      Enum.reduce(places, dynamic(false), fn place, any ->
        dynamic([p], ^any or (p.collection == ^place.collection and p.path == ^place.path))
      end)

    query =
      from p in __MODULE__,
        join: r in DispatchRun,
        on: r.id == p.dispatch_run_id,
        where: p.organisation_id == ^organisation_id,
        where: ^any,
        where: r.state in [:claimed, :handed_over],
        order_by: [asc: r.queued_at, asc: r.id],
        limit: 1,
        select: r

    Repo.one(if except, do: from([_p, r] in query, where: r.id != ^except), else: query)
  end

  @doc """
  The waiting run of the queue, of the workspace of `run`, that goes before `run` on one of
  `places`, the places it writes: a run of the process that starts on a conflict with the
  base, before any other, else a run of a process that the workspace's `qory.process/v2`
  file ranks earlier (`Apiary.Stages.place_order/1`); which writes one of them, which no
  red base holds (`Apiary.Facts.Base.held?/1`) and which waits for no variables
  (`Apiary.Dispatches.requeue_for_variables/2`); the oldest first. A run that holds the
  place finishes first (`holder/3`). Nil for none, for a run of the process that starts on
  a conflict, and for a run of no ranked process. `order` is `order/1` of the workspace,
  read once for many runs; `:read` reads it.
  """
  # shortcut: a run waits behind an earlier process's run that waits for anything else
  # too; pass over the runs a claim cannot take once a run is seen waiting long behind one.
  @spec ahead(DispatchRun.t(), [place], order | nil | :read) :: DispatchRun.t() | nil
  def ahead(%DispatchRun{} = run, places, order \\ :read) do
    case if(order == :read, do: order(run.workspace_id), else: order) do
      %{ranks: ranks, processes: processes} = order ->
        process = Map.get_lazy(processes, run.id, fn -> Stages.run_process(run) end)
        rank = ranks[process]

        if is_integer(rank) and not first?(process, order),
          do: Enum.find(order.waiting, &before?(&1, run, rank, places, order))

      nil ->
        nil
    end
  end

  defp before?(other, run, rank, places, %{ranks: ranks, processes: processes} = order) do
    process = processes[other.id]

    other.id != run.id and (first?(process, order) or (ranks[process] || rank) < rank) and
      not Apiary.Facts.Base.held?(other) and is_nil(other.waits_for_variables) and
      Enum.any?(of_run(other), &(&1 in places))
  end

  defp first?(process, %{resolver: resolver}), do: is_binary(process) and process == resolver

  @typedoc "What `ahead/3` reads of a workspace (`order/1`)."
  @type order :: %{
          ranks: %{String.t() => non_neg_integer},
          resolver: String.t() | nil,
          waiting: [DispatchRun.t()],
          processes: %{Ecto.UUID.t() => String.t() | nil}
        }

  @doc """
  What `ahead/3` reads of the workspace `workspace_id`, in a few queries: the ranks of its
  processes and the process that starts on a conflict (`Apiary.Stages.place_order/1`), its
  waiting runs of a work item, oldest first, without those of a work item that a member
  has, which no claim takes, and the process of each (`Apiary.Stages.run_processes/1`).
  Nil for a workspace with any other file.
  """
  @spec order(Ecto.UUID.t()) :: order | nil
  def order(workspace_id) do
    with {ranks, resolver} <- Stages.place_order(workspace_id) do
      waiting =
        Repo.all(
          from r in DispatchRun,
            as: :run,
            where: r.workspace_id == ^workspace_id and r.state == :waiting,
            where: not is_nil(r.work_item_id),
            where:
              not exists(
                from w in WorkItem.with_member(), where: w.id == parent_as(:run).work_item_id
              ),
            order_by: [asc: r.queued_at, asc: r.id]
        )

      %{
        ranks: ranks,
        resolver: resolver,
        waiting: waiting,
        processes: Stages.run_processes(waiting)
      }
    end
  end

  @doc """
  Whether the run of the queue `dispatch_run_id` is recorded as the run of the place of
  `commit`, its `collection` and `write_path` (`take/2`).
  """
  @spec held?(Ecto.UUID.t(), Ecto.UUID.t(), map) :: boolean
  def held?(organisation_id, dispatch_run_id, commit),
    do: Repo.exists?(held(organisation_id, dispatch_run_id, commit))

  defp held(organisation_id, dispatch_run_id, commit) do
    from p in __MODULE__,
      where: p.organisation_id == ^organisation_id and p.dispatch_run_id == ^dispatch_run_id,
      where: p.collection == ^commit.collection and p.path == ^commit.write_path
  end

  @doc """
  Keeps `commits`, `[%{collection:, write_path:, commit:}]` in the order the run of the
  queue `dispatch_run_id` reported them, as the pushed head of each place that run holds.
  A place the run does not hold keeps its head.
  """
  @spec pushed!(Ecto.UUID.t(), Ecto.UUID.t(), [map]) :: :ok
  def pushed!(organisation_id, dispatch_run_id, commits) do
    now = DateTime.utc_now()

    commits
    |> Enum.reverse()
    |> Enum.uniq_by(&{&1.collection, &1.write_path})
    |> Enum.each(fn commit ->
      Repo.update_all(held(organisation_id, dispatch_run_id, commit),
        set: [pushed_head: commit.commit, pushed_at: now]
      )
    end)
  end
end

defmodule Apiary.Dispatches.MemberRun do
  @moduledoc false

  # The run of a work item that a member has in a program on their computer, in place of a
  # machine (`Apiary.Runs.Run.member?/1`), with the feature `workflow_model`.
  #
  # A run is queued as any run, whoever has the work item. While a member has it
  # (`Apiary.WorkItems.WorkItem.with_member?/1`), no claim takes its waiting runs
  # (`Apiary.Dispatches.waiting_query/6`), and the member's take turns one of them into
  # the member's run: the run of the queue goes from `waiting` to `handed_over`, with no
  # dispatch, and its run record runs from the take, with the documents that a claim
  # would form (`Apiary.Dispatches.Handover.member_documents/4`), no node, no gateway, no
  # key and no deadline.
  #
  # **The take** (`take/3`), in this order: the person's right to start the stage; under
  # the lock, a work item that is not live, or that another member has; the run that the
  # person has already, which a repeat gets again with nothing changed; a workspace or a
  # target set to Enforce; a run of the work item on a machine. Each of those gives the
  # person nothing. Then the person has the work item, whether or not a run starts:
  #
  #   * the runs that wait are those of the target at the address the person works at,
  #     or, where no waiting run is of that target, all of them in the order of a claim:
  #     the process that starts on a conflict first, then the oldest;
  #   * the first of them that can start is the person's run. One whose target is set to
  #     Enforce, that a red base holds (`Apiary.Facts.Base`), whose harness is not read
  #     yet, or whose place another run holds (`Apiary.Dispatches.WritePlace`) is passed.
  #     Where none can start, the take says what the first of them waits for;
  #   * a run whose documents cannot be formed ends as at a claim, its stage steps, and
  #     the take is made again without it.
  #
  # The harness is read before the transaction, as for a claim
  # (`Apiary.Dispatches.HarnessReads`).
  #
  # **From a machine.** A take that names the machine's run of the work item, as the
  # refusal before it did (`cancel_run`), cancels that run for a person who may
  # (`run.cancel`), in a separate transaction (`stopped/4`): the person has the work item
  # from the same commit, so no other machine takes what the cancel leaves, and the take
  # waits for the `run`. One that a pool only claimed cannot be cancelled yet: the person
  # has the work item, and the next take that names it tries again. The cancel ends the
  # machine's run in its gateway's time and its stage escalates; the first take after that,
  # or a hand back or a free, starts the stage again (`restarted/1`). A run of a process that
  # an event, feedback or a start besides the take in started has no such stage: the run
  # that takes its place is queued with the cancel (`Apiary.Facts.Starter.taken_over/1`).
  #
  # **A ticket** that nobody took in is taken in and given to the person in one
  # transaction (`take_in/4`), and then taken as any work item.
  #
  # **Handing back.** The person has the work item until they hand it back
  # (`hand_back/2`), any member who may start its stage frees it (`free/2`), the person's
  # account is deleted (`Apiary.WorkItems.clear_member/1`), or the work item closes. A right
  # that the person loses takes nothing from them, and nobody cancels the run
  # (`Apiary.Runs.Cancel`). Each of them but the close leaves the work item (`leave!/3`): the
  # live run ends, `released`, and a machine goes on after the sessions that ended
  # (`Apiary.Dispatches.RunEnd.member_left/3`); runs that wait are left as they are, and a
  # claim takes them.
  #
  # Locks: the person's account `FOR SHARE`, as the deletion of an account holds it
  # `FOR NO KEY UPDATE` and then clears the person's work items; then the work item
  # `FOR UPDATE`; then its waiting runs of the queue, by id; then the run record. A claim
  # locks the run of the queue alone and reads the work item after it, so either the
  # claim's run is seen here, or the claim sees that a member has the work item.

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Access, Audit, Dispatches, MachineTypes, Policy, Repo, Stages, Targets}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Dispatches.{DispatchRun, Handover, HarnessReads, RunEnd, Settle, WritePlace}
  alias Apiary.Facts.{Base, Starter}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{Cancel, Run, Target}
  alias Apiary.Sources.Item
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.{Moves, WorkItem, WorkItemTarget}

  # The most waiting runs of one work item whose harness a take reads.
  @max_reads 100
  # Why a ticket cannot be taken in, by the ticket and its workspace.
  @cannot_take_in [:ticket_closed, :no_target, :target_invalid, :not_linked]

  @typedoc """
  What a take asks: the program the person works in, such as `claude`, the address of the
  place they work at, nil for none, and the id at the run API of the machine's run that
  they agreed to cancel, nil for none.
  """
  @type asked :: %{
          runtime: String.t(),
          address: %{system: String.t(), path: String.t()} | nil,
          cancel_run: Ecto.UUID.t() | nil
        }

  @typedoc """
  What the person has after a take: the work item, and its live run, or what its run waits
  for, or neither where nothing is due.
  """
  @type taken :: %{
          work_item: WorkItem.t(),
          run: Run.t() | nil,
          waits_for: :harness | :base | :write_place | :run | nil
        }

  @type refusal ::
          :not_found
          | :forbidden
          | :work_item_closed
          | {:work_item_taken, WorkItem.t()}
          | {:enforced, :workspace | {:target, String.t()}}
          | {:run_active, Ecto.UUID.t()}
          | :unavailable

  @doc false
  # take/4 gives `work_item`, of the scope's workspace, to the scope's person, whose
  # request `access_key` signed (the moduledoc).
  @spec take(Scope.t(), WorkItem.t(), AccessKey.t(), asked) ::
          {:ok, taken} | {:error, refusal}
  def take(%Scope{user: %User{}} = scope, %WorkItem{id: id} = work_item, access_key, asked) do
    with :ok <- may_start(scope) do
      now = Dispatches.now()
      reads = reads(scope, id, now)

      case Repo.transact(fn -> taken(scope, id, access_key, asked, reads, now) end) do
        {:error, {:run_active, run_id}} when run_id == asked.cancel_run ->
          stop(scope, work_item, access_key, asked, now)

        {:ok, {:ended, run}} ->
          tell(work_item, Stages.claim_ended([run.id]))
          take(scope, work_item, access_key, asked)

        {:ok, %{run: run} = taken} ->
          tell(work_item, [])
          if run, do: Apiary.Runs.broadcast_changed(run)
          {:ok, taken}

        {:error, _refusal} = refused ->
          refused
      end
    end
  end

  # The machine's run that the person agreed to cancel, then what the take gives; the take
  # is made again where the run left its machine meanwhile.
  defp stop(scope, work_item, access_key, %{cancel_run: run_id} = asked, now) do
    case Repo.transact(fn -> stopped(scope, work_item.id, run_id, now) end) do
      {:ok, :over} ->
        take(scope, work_item, access_key, asked)

      {:ok, {held, cancelled}} ->
        tell(work_item, [])
        if cancelled, do: Cancel.tell(cancelled)
        {:ok, %{work_item: held, run: nil, waits_for: :run}}

      {:error, _refusal} = refused ->
        refused
    end
  end

  # The locks of an end of the run (`Apiary.Dispatches.RunEnd.hold/1`), whose build comes
  # before the work item, after the person's account. Everything that the take checked is
  # read again under them.
  defp stopped(%Scope{user: user} = scope, id, run_id, now) do
    # Before any row, as a take in holds it: the cancelled run may be a start run.
    :ok = MachineTypes.hold()

    with :ok <- hold_account(user),
         dispatch_run_id when is_binary(dispatch_run_id) <- active(id, run_id),
         _held = RunEnd.hold(dispatch_run_id),
         {:ok, work_item} <- hold_work_item(scope, id),
         :ok <- live(work_item),
         :ok <- not_taken(work_item, user),
         %DispatchRun{state: state} = dispatch_run when state in [:claimed, :handed_over] <-
           RunEnd.lock(dispatch_run_id),
         :ok <- not_enforced(scope, work_item, dispatch_run),
         %Run{} = run = Repo.get_by!(Run, dispatch_run_id: dispatch_run_id),
         :ok <- may_cancel(scope, run) do
      work_item = give!(work_item, user, now)

      case Cancel.cancel_held(scope, run, dispatch_run) do
        {:ok, {_run, marked?} = cancelled} ->
          # A cancel in the browser that came first started none, and the take keeps that.
          if marked?, do: :ok = Starter.taken_over(dispatch_run)
          {:ok, {work_item, cancelled}}

        {:error, :not_running} ->
          {:ok, {work_item, nil}}
      end
    else
      {:error, _refusal} = refused -> refused
      _over -> {:ok, :over}
    end
  end

  # The run of the queue of the work item `id` whose id at the run API is `run_id`, while a
  # machine has it.
  defp active(id, run_id) do
    Repo.one(
      from d in DispatchRun,
        where: d.work_item_id == ^id and d.run_id == ^run_id,
        where: d.state in [:claimed, :handed_over],
        select: d.id
    )
  end

  defp may_cancel(scope, run) do
    case Access.authorize(scope, :"run.cancel", run) do
      :ok -> :ok
      {:error, _reason} -> {:error, :forbidden}
    end
  end

  @doc false
  # take_in/4 takes the ticket `item`, of the Backlog of the scope's workspace, in, gives
  # the new work item to the scope's person in the same transaction, and takes it
  # (`take/4`). A workspace or a target set to Enforce refuses it, with nothing taken in.
  # `{:error, {:taken_in, work_item}}` where another request took the ticket in first, and
  # `{:error, {:cannot_take_in, reason}}` for a ticket that a take in refuses.
  @spec take_in(Scope.t(), Item.t(), AccessKey.t(), asked) ::
          {:ok, taken}
          | {:error, refusal | {:taken_in, WorkItem.t()} | {:cannot_take_in, atom}}
  def take_in(%Scope{user: %User{} = user} = scope, %Item{public_id: id}, access_key, asked) do
    steps = %{
      before: fn -> hold_account(user) end,
      made: fn work_item ->
        with :ok <- not_enforced(scope, work_item, nil),
             do: {:ok, give!(work_item, user, Dispatches.now())}
      end
    }

    case Moves.take_in(scope, id, %{}, steps) do
      {:ok, work_item} -> take(scope, work_item, access_key, asked)
      {:error, {:taken, work_item}} -> {:error, {:taken_in, work_item}}
      {:error, {:no_workflow, _stage}} -> {:error, {:cannot_take_in, :no_workflow}}
      {:error, reason} when reason in @cannot_take_in -> {:error, {:cannot_take_in, reason}}
      {:error, :store_unavailable} -> {:error, :unavailable}
      {:error, _refusal} = refused -> refused
    end
  end

  @doc false
  # hand_back/2 takes `work_item`, of the scope's workspace, back from the scope's person,
  # who needs no right for it: also `:ok` where nobody has it, and
  # `{:error, {:work_item_taken, work_item}}` where another member does.
  @spec hand_back(Scope.t(), WorkItem.t()) ::
          :ok | {:error, :not_found | {:work_item_taken, WorkItem.t()} | :unavailable}
  def hand_back(%Scope{user: %User{} = user} = scope, %WorkItem{} = work_item),
    do: leave(scope, work_item, :handed_back, &not_taken(&1, user), fn _held -> :ok end)

  @doc false
  # decide/4 runs `act` on `work_item`, of the scope's workspace, in one transaction that
  # holds it: for the member who has it, who may start its stage. `act` reads the state that
  # the member was shown again, and does the page's act (`ApiaryWeb.WorkItemLive.Decision`).
  # `before` runs once the account is held and the work item is not, for a row that is
  # locked before a work item.
  @spec decide(
          Scope.t(),
          WorkItem.t(),
          (-> :ok),
          (WorkItem.t() -> {:ok, term} | {:error, reason})
        ) ::
          :ok | {:error, refusal | :not_taken | reason}
        when reason: term
  def decide(%Scope{user: %User{} = user} = scope, %WorkItem{id: id} = work_item, before, act) do
    with :ok <- may_start(scope) do
      Repo.transact(fn ->
        # Before a row is locked, as for a take in: a decision can start one at a stage.
        :ok = MachineTypes.hold()

        with :ok <- hold_account(user),
             :ok <- before.(),
             {:ok, held} <- hold_work_item(scope, id),
             :ok <- live(held),
             :ok <- not_taken(held, user),
             :ok <- if(held.member_id, do: :ok, else: {:error, :not_taken}),
             do: act.(held)
      end)
      |> case do
        {:ok, _done} ->
          # The act told of itself before this commit.
          Moves.tell(work_item)
          tell(work_item, [])

        {:error, _refusal} = refused ->
          refused
      end
    end
  end

  @doc false
  # free/2 takes `work_item`, of the scope's workspace, back from the member who has it in
  # `work_item`, as the person saw it, for a person who may start its stage, with an entry
  # in the trail. Also `:ok`, with no entry, where nobody has it any more, and
  # `{:error, {:work_item_taken, work_item}}` where another member has it now.
  @spec free(Scope.t(), WorkItem.t()) ::
          :ok
          | {:error, :not_found | :forbidden | {:work_item_taken, WorkItem.t()} | :unavailable}
  def free(%Scope{user: %User{id: user_id}} = scope, %WorkItem{member_id: seen} = work_item) do
    # Asked again under the lock: the right may have gone while the act waited for it.
    allowed = fn held ->
      with :ok <- may_start(scope), do: still_with(held, seen)
    end

    with :ok <- may_start(scope),
         do: leave(scope, work_item, {:freed, user_id}, allowed, &freed(scope, &1))
  end

  defp still_with(held, seen) do
    if WorkItem.with_member?(held) and held.member_id != seen,
      do: {:error, {:work_item_taken, held}},
      else: :ok
  end

  # The act has the right of a take in, and its entry that action.
  defp freed(scope, %WorkItem{member_id: member_id, number: number} = held) do
    details = %{"freed" => true, "number" => number, "user_id" => member_id}

    if WorkItem.with_member?(held) do
      with {:ok, _entry} <-
             Audit.record(Repo, scope, :"work_item.take_in", held, %{details: details}),
           do: :ok
    else
      :ok
    end
  end

  defp leave(scope, %WorkItem{id: id}, how, allowed, recorded) do
    Repo.transact(fn ->
      with {:ok, held} <- hold_work_item(scope, id),
           :ok <- allowed.(held),
           :ok <- restarted(held),
           :ok <- recorded.(held),
           do: {:ok, leave!(held, how, Dispatches.now())}
    end)
    |> case do
      {:ok, left} -> told_left([left])
      {:error, _refusal} = refused -> refused
    end
  end

  @typedoc "What `leave!/3` changed: what to tell, and the ids of the runs it ended."
  @type left :: %{told: [term], runs: [Ecto.UUID.t()]}

  @doc false
  # leave!/3 ends what the member of `work_item` has, at `now`, in the caller's
  # transaction, which holds the work item `FOR UPDATE`: the work item, then the live run,
  # as `how` says (`Apiary.Dispatches.RunEnd.member_left/3`).
  # The caller tells it with `told_left/1` once its transaction commits.
  @spec leave!(
          WorkItem.t(),
          :handed_back | :taken_back | {:freed, Ecto.UUID.t()},
          DateTime.t()
        ) :: left
  def leave!(%WorkItem{id: id, workspace_id: workspace_id}, how, now) do
    # Before the run ends: a stage that steps at its end reads the work item again.
    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^id),
        set: [member_id: nil, member_since: nil, updated_at: now]
      )

    runs = RunEnd.member_runs([id])
    told = Enum.flat_map(runs, &RunEnd.member_left(&1, now, how))
    %{told: [workspace_id | Settle.told(id)] ++ told, runs: runs}
  end

  @doc false
  # told_left/1 tells the pages what each `leave!/3` changed.
  @spec told_left([left]) :: :ok
  def told_left(lefts) do
    lefts |> Enum.flat_map(& &1.told) |> Enum.uniq() |> Dispatches.broadcast()

    for run <-
          Repo.all(from r in Run, where: r.dispatch_run_id in ^Enum.flat_map(lefts, & &1.runs)),
        do: Apiary.Runs.broadcast_changed(run)

    :ok
  end

  defp may_start(%Scope{workspace: %Workspace{} = workspace} = scope) do
    case Access.authorize(scope, :"work_item.take_in", workspace) do
      :ok -> :ok
      {:error, _reason} -> {:error, :forbidden}
    end
  end

  # The live reads of the harness of the runs that the take may start, before its
  # transaction: none while another member has the work item, or a run of it is live.
  defp reads(%Scope{user: %User{id: user_id}}, id, now) do
    free =
      from w in WorkItem,
        where: w.id == ^id and w.state == :exploring,
        where: is_nil(w.member_id) or w.member_id == ^user_id,
        select: 1

    live =
      from l in DispatchRun,
        where: l.work_item_id == ^id and l.state in [:claimed, :handed_over],
        select: 1

    waiting =
      from r in DispatchRun,
        as: :run,
        where: r.work_item_id == ^id and r.state == :waiting,
        where: exists(free) and not exists(live)

    HarnessReads.prefetch(waiting, @max_reads, now)
  end

  defp taken(%Scope{user: user} = scope, id, access_key, asked, reads, now) do
    with :ok <- hold_account(user),
         {:ok, work_item} <- hold_work_item(scope, id),
         :ok <- live(work_item),
         :ok <- not_taken(work_item, user) do
      case live_run(work_item, user) do
        %Run{} = run -> {:ok, %{work_item: work_item, run: run, waits_for: nil}}
        nil -> given(scope, work_item, access_key, asked, reads, now)
      end
    end
  end

  # The take of a work item with no run of the person's.
  defp given(%Scope{user: user} = scope, work_item, access_key, asked, reads, now) do
    with :ok <- restarted(work_item) do
      waiting = lock_waiting(work_item)
      on_machine = on_machine(work_item)
      order = order(work_item)
      candidates = candidates(on_machine ++ waiting, asked.address, order)

      with :ok <- not_enforced(scope, work_item, List.first(candidates)),
           :ok <- no_machine(work_item, user, on_machine, candidates) do
        work_item = give!(work_item, user, now)
        start(scope, work_item, access_key, asked, {candidates, order, reads}, now)
      else
        :stopping -> {:ok, %{work_item: work_item, run: nil, waits_for: :run}}
        {:error, _refusal} = refused -> refused
      end
    end
  end

  # The stage of a work item that its member took from a machine, started again once the
  # cancelled run ended (`restarting/1`).
  defp restarted(%WorkItem{id: id, take_in: take_in} = work_item) do
    Enum.reduce_while(restarting(work_item), :ok, fn run, :ok ->
      case Stages.next_run(id, take_in, run.work_item_process_id) do
        {:error, :store_unavailable} -> {:halt, {:error, :unavailable}}
        _started -> {:cont, :ok}
      end
    end)
  end

  @doc false
  # restarting/1 is the runs of machines that the member of `work_item` took it from, which
  # ended since: the stage of each starts again as the member takes the work item or has it
  # no more, at the escalation of that end, while it is open. A stage that a person moved on
  # meanwhile is left as it is, and so is a process that a run of its start left stopped: the
  # run that takes that one's place is queued with the cancel (`Starter.taken_over/1`).
  @spec restarting(WorkItem.t()) :: [DispatchRun.t()]
  def restarting(%WorkItem{member_id: nil}), do: []

  def restarting(%WorkItem{id: id, take_in: take_in, member_since: since}) do
    Repo.all(
      from e in Escalation,
        join: d in DispatchRun,
        on: d.id == e.run_id,
        join: r in Run,
        on: r.dispatch_run_id == d.id,
        join: w in WorkItem,
        on: w.id == e.work_item_id,
        where: e.work_item_id == ^id and e.cause == :run_stopped,
        # The escalation is that of the process of the run's stage, not of one it started.
        where:
          is_nil(e.work_item_process_id) or
            e.work_item_process_id ==
              coalesce(d.work_item_process_id, w.taken_in_work_item_process_id),
        where: is_nil(e.resolved_at) and e.inserted_at >= ^since,
        where: d.take_in == ^take_in and d.state == :ended,
        where: is_nil(r.member_since) and not is_nil(r.cancel_requested_at),
        order_by: d.attempt,
        select: d
    )
  end

  # The person's account, held so that its deletion waits for the take, or comes first and
  # the take finds nobody.
  defp hold_account(%User{id: id}) do
    held =
      Repo.one(
        from u in User, where: u.id == ^id and is_nil(u.deleted_at), select: 1, lock: "FOR SHARE"
      )

    if held, do: :ok, else: {:error, :not_found}
  end

  defp hold_work_item(%Scope{workspace: %Workspace{id: workspace_id}}, id) do
    case Repo.one(
           from w in WorkItem,
             where: w.id == ^id and w.workspace_id == ^workspace_id,
             lock: "FOR UPDATE"
         ) do
      %WorkItem{} = work_item -> {:ok, work_item}
      nil -> {:error, :not_found}
    end
  end

  defp live(%WorkItem{state: :exploring}), do: :ok
  defp live(%WorkItem{}), do: {:error, :work_item_closed}

  defp not_taken(%WorkItem{member_id: id} = work_item, %User{id: user_id})
       when is_binary(id) and id != user_id,
       do: {:error, {:work_item_taken, work_item}}

  defp not_taken(%WorkItem{}, %User{}), do: :ok

  # The run of the work item that the person has now.
  defp live_run(%WorkItem{id: id}, %User{id: user_id}) do
    Repo.one(
      from r in Run,
        join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^id and d.state == :handed_over,
        where: r.member_id == ^user_id and not is_nil(r.member_since),
        order_by: [desc: r.member_since],
        limit: 1
    )
  end

  defp lock_waiting(%WorkItem{id: id}) do
    Repo.all(
      from r in DispatchRun,
        where: r.work_item_id == ^id and r.state == :waiting,
        order_by: r.id,
        lock: "FOR UPDATE"
    )
  end

  # The runs of the work item that a machine has, or a pool is starting one for, read once
  # its waiting runs are locked: a claim that came first has committed.
  defp on_machine(%WorkItem{id: id}) do
    Repo.all(
      from d in DispatchRun,
        join: r in Run,
        on: r.dispatch_run_id == d.id,
        where: d.work_item_id == ^id and d.state in [:claimed, :handed_over],
        where: is_nil(r.member_since)
    )
  end

  # What decides between runs that write one place, without the waiting runs of the work item,
  # which no claim takes once the member has it (`Apiary.Dispatches.WritePlace.order/1`):
  # of those, the order of `candidates/3` decides.
  defp order(%WorkItem{id: id, workspace_id: workspace_id}) do
    with %{waiting: waiting} = order <- WritePlace.order(workspace_id),
         do: %{order | waiting: Enum.reject(waiting, &(&1.work_item_id == id))}
  end

  # Of `runs`, those of the target at `address`, or all of them where none is: the runs on a
  # machine first, then the waiting ones in the order of a claim.
  defp candidates(runs, address, order) do
    at_address = Enum.filter(runs, &(address != nil and address(&1) == address))
    resolver = order && order.resolver

    Enum.sort_by(if(at_address == [], do: runs, else: at_address), fn run ->
      first? = is_binary(resolver) and Stages.run_process(run) == resolver
      {run.state == :waiting, not first?, DateTime.to_unix(run.queued_at, :microsecond), run.id}
    end)
  end

  defp address(%DispatchRun{id: id}) do
    case Target.dispatched(id) do
      %{system: system, path: path} -> %{system: system, path: path}
      nil -> nil
    end
  end

  # The mode in force for the target of `run`, a run that the take could start, for the work
  # item's first target where no run is due, and for the workspace where there is no target:
  # the organisation's Enforce counts in each.
  defp not_enforced(scope, work_item, run) do
    target_id = if run, do: run.target_id, else: hd(WorkItemTarget.run_targets(work_item))
    enforced(scope, target_id)
  end

  defp enforced(scope, nil) do
    if Policy.effective(scope, nil).mode == "enforce",
      do: {:error, {:enforced, :workspace}},
      else: :ok
  end

  defp enforced(scope, target_id) do
    %Target{} = target = Repo.get!(Target, target_id)

    case Policy.get_mode(scope, target) do
      %{mode: "enforce", floor: floor, workspace: workspace}
      when floor or workspace == "enforce" ->
        {:error, {:enforced, :workspace}}

      %{mode: "enforce"} ->
        {:error, {:enforced, {:target, target_name(scope, target)}}}

      _observed ->
        :ok
    end
  end

  # The target as its page names it: its system only where its path is shared.
  defp target_name(scope, %Target{system: system, path: path}) when is_binary(path) do
    if Targets.shared?(scope, path), do: "#{system}/#{path}", else: path
  end

  defp target_name(_scope, %Target{collection_external_ref: ref}), do: ref

  defp no_machine(_work_item, _user, [], _candidates), do: :ok

  # The machine's run of the target that the person works at, where one is, else the
  # first: `:stopping` while the person has the work item and that run is cancelled.
  defp no_machine(work_item, %User{id: user_id}, on_machine, candidates) do
    run = Enum.find(candidates, &(&1.state != :waiting)) || hd(on_machine)

    if work_item.member_id == user_id and Cancel.dispatch_run_cancelled?(run),
      do: :stopping,
      else: {:error, {:run_active, run.run_id}}
  end

  # The person has the work item since `now`, or as long as they had it.
  defp give!(%WorkItem{member_id: id} = work_item, %User{id: id}, _now), do: work_item

  defp give!(%WorkItem{} = work_item, %User{id: id}, now) do
    work_item
    |> Ecto.Changeset.change(member_id: id, member_since: now, updated_at: now)
    |> Repo.update!()
  end

  # The first of `candidates` that can start, started, or what the first of them waits for.
  # A run whose target is set to Enforce is passed: only a machine may run it.
  defp start(scope, work_item, access_key, asked, {candidates, order, reads}, now) do
    candidates
    |> Enum.reduce_while(nil, fn run, waits_for ->
      with :ok <- not_enforced(scope, work_item, run),
           {:ok, read} <- ready(run, order, reads, now) do
        {:halt, {:start, HarnessReads.with_record(run, read, reads), read}}
      else
        {:wait, reason} -> {:cont, waits_for || reason}
        {:error, {:enforced, _where}} -> {:cont, waits_for}
      end
    end)
    |> case do
      {:start, run, read} -> start(work_item, access_key, asked, run, read, now)
      waits_for -> {:ok, %{work_item: work_item, run: nil, waits_for: waits_for}}
    end
  end

  defp start(work_item, access_key, asked, run, read, now) do
    case Handover.member_documents(run, asked.runtime, read, now) do
      {:ok, formed} ->
        {:ok,
         %{
           work_item: work_item,
           run: start!(work_item, access_key, asked, run, formed, now),
           waits_for: nil
         }}

      {:end, cause} ->
        _changed = Handover.end_claimed(run, cause, now)
        {:ok, {:ended, run}}

      {:error, :unavailable} = error ->
        error
    end
  end

  # Whether a claim could take the waiting run, but for what only a machine's run waits
  # for: the keys of its models, its variables, an image, a pool.
  defp ready(run, order, reads, now) do
    cond do
      Base.held?(run) ->
        {:wait, :base}

      walk_pending?(run) ->
        {:wait, :harness}

      true ->
        with read when read != :wait <- HarnessReads.at_claim(run, reads, now),
             :ok <- WritePlace.take(run, order) do
          {:ok, read}
        else
          :wait -> {:wait, :harness}
          :busy -> {:wait, :write_place}
        end
    end
  end

  defp walk_pending?(%DispatchRun{id: id}),
    do:
      Repo.exists?(from h in RunHarness, where: h.dispatch_run_id == ^id and h.state != :resolved)

  # The waiting run made the person's: what a claim and a machine's start write, without
  # what a machine has.
  defp start!(work_item, access_key, asked, %DispatchRun{id: id} = dispatch_run, formed, now) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^id),
        set:
          [state: :handed_over, waits_for_variables: nil, updated_at: now] ++
            Dispatches.no_build()
      )

    target = dispatch_run.target_id && Repo.get!(Target, dispatch_run.target_id)

    run =
      Repo.one!(from r in Run, where: r.dispatch_run_id == ^id, lock: "FOR UPDATE")
      |> Ecto.Changeset.change(
        state: "running",
        started_at: now,
        member_id: work_item.member_id,
        member_since: now,
        member_program: asked.runtime,
        access_key_id: access_key.id,
        runtime: asked.runtime,
        target_id: target && target.id,
        target_system: target && target.system,
        target_path: target && target.path,
        run_settings: formed.run_settings,
        run_documents: formed.documents,
        features: Apiary.Features.recorded(),
        updated_at: now
      )
      |> Repo.update!()

    :ok = Stages.claim_sessions!(dispatch_run, :none, %{}, formed.first, formed.list)
    Repo.get!(Run, run.id)
  end

  # The pages of the work item and of its workspace's queue, whose waiting runs may wait
  # for something else now.
  defp tell(%WorkItem{id: id, workspace_id: workspace_id}, told),
    do: Dispatches.broadcast([workspace_id | Settle.told(id)] ++ told)
end

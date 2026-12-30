defmodule Apiary.Dispatches do
  @moduledoc false

  # The runs a workspace's node pools claim and start, as the provisioner contract has
  # them (qoryai/integrations, `contracts/provisioner/v1`): one queue per workspace, which
  # any node pool of the workspace claims from with its pool's access key
  # (`Apiary.Dispatches.DispatchRun`, `Apiary.Dispatches.Dispatch`). The instance's pool,
  # with no organisation and no workspace, claims from the queue of every workspace with
  # no pool in use.
  #
  # ## Queueing: `queue/2`, `queue_next/3`, `cancel_for_undo/1` and `cancel_for_close/2`
  #
  # Every run written to the queue is written with its run record,
  # in the same transaction, as its last step: `pending`, with no machine, its `rn_` id
  # and the next number of its workspace (`Apiary.Dispatches.Queued`). A run of the queue
  # that ends before its handover ends its record too, which keeps its number.
  #
  # `queue(work_item, take_in)` writes, inside the caller's transaction, the first run of a
  # take in of `work_item`: waiting, `attempt` 1 of `of/0`, for the step `step/0`, in the
  # workspace the work item is in as the transaction reads it, its row locked
  # `FOR UPDATE` first, so that a move of the work item to another workspace waits for
  # the run, or the run for the move. The database names a run's work item by the
  # organisation alone; this is what holds a queued run to its work item's workspace. The
  # run waits for no pool in particular: any pool of that workspace may claim it.
  #
  # `queue_next(work_item, take_in, opts)` writes, inside the caller's transaction, the next run
  # of a take in that has one: waiting, `attempt` one past the highest of the take in's
  # runs, of the same `of`, for the step `step/0`, in the work item's workspace, its row
  # locked `FOR UPDATE` first as `queue/2` locks it, and only then the take in's runs read.
  # Every new run counts toward `of`; a run back in the queue after a lapsed lease or a
  # release before its handover is the same run, not a new one. While a run of
  # the take in has not ended, waiting, claimed or handed over, it is `{:error, :running}`;
  # once the highest attempt is its `of`, `{:error, :used_up}`, unless the caller asks
  # `extend: true`, for a person's comment on a proposal: that run then has its `attempt`
  # and its `of` one more each, as an image requeue has, so run 3 of 3 is followed by run
  # 4 of 4 (`queue_next/3`). A take in with no run is
  # `{:error, :no_run}`, as its first run is `queue/2`'s to write. Two at once for one take
  # in take turns on the work item: the second reads the runs only once the first
  # committed, so the two never write the same attempt.
  #
  # `requeue_for_image(dispatch_run)` writes, inside the caller's transaction, which holds
  # the work item `FOR UPDATE`, the next run of the take in of a run whose exit found its
  # image missing from the registry, or whose build failed while an image still serves its
  # target (`Apiary.Dispatches.RunEnd`): waiting, with its
  # `attempt` and its `of` one more each and `image_requeue` set, so the take in loses no
  # attempt; attempt 2 of 3 ends, attempt 3 of 4 waits. It writes none for a run that came
  # from such a requeue, for a work item no longer in Explore, in another workspace or at
  # another take in, for a run of a stage that does not run, or while another run of the
  # same process in the same target has not ended: `{:error, :not_requeued}`.
  # `requeued_for_image?(run)` is whether a registered run's exit found its image missing
  # and the next run of that process in that target was written so: its page says so
  # (`ApiaryWeb.RunLive.Show`).
  #
  # `requeue_for_pause(dispatch_run, paused_until, report_wait_until)` writes, inside the
  # caller's transaction, in which the work item is locked `FOR UPDATE`, the run that
  # continues a run whose exit paused it (`Apiary.Dispatches.RunEnd`): at its model keys'
  # limit, or with `model_key_switch`, where Forager ended a session whose key the
  # provider refused, while another key of the run is usable or the key's sign-in is
  # renewing. The continuation is waiting, at the paused
  # run's place in its work item's process, with its `attempt` and its `of` one more each,
  # so the take in loses no attempt, its `queued_at` the paused run's, so it keeps the
  # paused run's place in the queue, `continues_id` the paused run, and
  # `report_wait_until`, nil for a pause at the limit: a claim takes it only once that
  # time has passed, or once the paused run's report marked a key `unauthorized`
  # (`keys_free/2`), so the paused run's model keys report, which can arrive after the
  # exit, is recorded before the claim orders the keys. The paused run
  # keeps `paused_until`. A continuation that pauses is continued again. It writes none for
  # a work item no longer in Explore, in another workspace or at another
  # take in, for a work item placed at another stage or whose stage does not run, or while
  # another run of the same process in the same target has not ended:
  # `{:error, :not_requeued}`.
  #
  # `end_held(work_item_ids, workspace_id, target, arch, now)` ends, inside the caller's
  # transaction, the waiting runs of those work items with `target` on the CPU
  # architecture `arch`, `build_failed`, with the outcome `error`, when the build they
  # were held on failed (`Apiary.Environments.build_failed/6`).
  #
  # `cancel_for_undo(work_item)`, inside the caller's transaction, is what an undo of
  # the work item's take in asks first. An undo works while no claim holds a run of the
  # current take in: `{:error, :claimed}` while a dispatch holds one, neither stale nor
  # ended before its handover, and once one was handed over, after its run ended too (a
  # dispatch keeps `handed_over_at`). Else it ends the take in's waiting runs, end cause
  # `undone`, a run back in the queue after a lapsed lease or a release among them, and answers `:ok`; a stale dispatch of a run it ends ends with it, end cause
  # `run_ended`. A lease that lapsed and was not yet swept is lapsed first
  # (`Apiary.Dispatches.Slots.free/2`), so the run it held waits again. The runs of the
  # take in are locked `FOR UPDATE` before their dispatches are looked at, so a claim of
  # one either commits before and is seen, or finds the run ended.
  #
  # `end_waiting(run_ids, now)`, inside the caller's transaction, ends those of the runs
  # that still wait, end cause `superseded`, as their work item left the stage they were
  # queued for, or the event that started them is open no more (`Apiary.Stages`).
  # `supersede(run)` does so for one that a new process version has no place for.
  # `end_left(run_ids, now)` does so for runs back in the queue from a claim, where their
  # work item left it meanwhile.
  #
  # `cancel_for_close(work_item_ids, now)`, inside the caller's transaction, which holds
  # the work items `FOR UPDATE`, is what a close of the work items asks
  # (`Apiary.WorkItems.close_locked/3`). Their runs not yet handed over, waiting or
  # claimed, are locked `FOR UPDATE` in the order of their ids; a lease that lapsed and
  # was not yet swept is lapsed first (`Apiary.Dispatches.Slots.free/2`), as an undo has
  # it. Then each run ends, end cause `closed`. A stale dispatch of one ends with it, end
  # cause `run_ended`; a claimed run's live dispatch, neither stale nor handed over, ends
  # with it, end cause `closed`: a dispatch that ended, which the provisioner contract
  # answers `410 gone`. The slot each ended dispatch held is freed once
  # (`Apiary.Dispatches.Slots.free/2`), and the run record of each ends cancelled, end
  # reason `closed`, a claimed run's run code with it (`Apiary.Dispatches.Queued`). A
  # handed-over run is left as it is: it goes on to its end, and its exit and its result
  # are taken as before. One that a member has, with no gateway to end it, ends `closed`
  # too (`Apiary.Dispatches.RunEnd.member_closed/2`).
  #
  # ## Claiming: `claim/4`
  #
  # `claim(access_key, now, body, offers)` is one try at a claim by the node pool of
  # `access_key`, for the claim's raw `body` and its `offers`, the machines the pool can
  # start (nil for none), in one transaction:
  #
  #   1. the key read again as a request's verification reads it
  #      (`Apiary.AccessKeys.fetch_for_verification/1`): revoked, of a pool deleted, or of a
  #      workspace or an organisation marked for deletion or out of use since, it is
  #      `{:error, :unauthorized}`;
  #   2. `dispatch.claim` asked of the key's workspace, or of the instance's pool for its
  #      key (`Apiary.Access`): any refusal is
  #      `{:error, :forbidden}`, one answer whatever its reason;
  #   3. the pool's row locked `FOR NO KEY UPDATE`, so two claims of one pool, and a
  #      claim and a registration on the pool (`Apiary.Nodes.check_instance_limit/3`,
  #      which locks it `FOR UPDATE`), take turns, while writes whose
  #      foreign keys to the pool take `FOR KEY SHARE` never wait on it
  #      (`Apiary.Dispatches.Slots`); then
  #      the claim's offers kept as the pool's (`nodes.offers`), written only when they
  #      differ;
  #   4. the gateway the pool's choice resolves to now (`Apiary.Gateways.resolve/1`),
  #      read `FOR SHARE`, with its active keys: a choice that leads to no gateway,
  #      direct among them, is `{:error, :no_gateway}`
  #      (`Apiary.Dispatches.Handover.gateway/1`);
  #   5. the slots due freed (`Apiary.Dispatches.Slots.free/2`), then the pool's limit
  #      counted: its held
  #      slots and its live runs that were not dispatched; at the limit, `{:ok, :none}`;
  #   6. the oldest waiting run of the key's workspace, by `queued_at`, that the claim may
  #      take, or, for the instance's pool, of any workspace with no pool in use: no pool
  #      that is not deleted, enrolled or not, in a workspace and an organisation in use
  #      (`waiting_query/5`); locked `FOR UPDATE SKIP LOCKED`, so two claims never take
  #      one run and neither waits on the other; none is `{:ok, :none}`. The run's
  #      machine type has to fit the pool (`fit/2`): with offers, one of them fits the
  #      type's spec (`Apiary.MachineTypes.fits?/2`), the default type's for a run queued
  #      before machine types; without offers, the run is of the default type, was
  #      queued on the type that was the default then, or was queued before machine
  #      types. A run held on a run that builds its target's image for the CPU
  #      architecture of the run's machine (`Apiary.Dispatches.DispatchRun.arch/2`, with
  #      the default type the claim read) is not taken (`Apiary.Environments.held/2`),
  #      nor one that a build that started after that read holds again
  #      (`Apiary.Environments.claim_image/4`): it
  #      waits, and so does a run whose harness walk is pending
  #      (`Apiary.Harnesses.WalkJob`), whose harness the claim reads again later
  #      (`Apiary.Dispatches.HarnessReads`). A run that writes a place that another run
  #      claimed or handed over holds waits too: one run at a time writes a place, as the
  #      claim takes the places (`Apiary.Dispatches.WritePlace.take/1`), and so does one
  #      whose place a waiting run of an earlier process writes. So does a run of a
  #      process that starts besides at take in that a red base holds
  #      (`Apiary.Facts.Base.held/0`), and a run that waits for variables
  #      (`waits_for_variables`, `release_variables/1`), and a run of a work item that a
  #      member has (`WorkItem.with_member?/1`), read again once its row is locked
  #      (`work_item_of/1`). A run is given the image its target's build made
  #      for that architecture, by a claim of any pool, nil for the
  #      pool's default;
  #      the first run of that architecture a claim takes while no image and no building
  #      run serve its target is given the build of that image instead, with no image,
  #      and its run of the queue keeps the collection, the pool, the architecture and
  #      the `environment_ref` it builds. Before that, the claim takes the build lock of
  #      the run's workspace, its target and architecture without waiting, passes the
  #      run where a claim of another pool holds it, and reads the live builds again
  #      (`Apiary.Environments.claim_image/4`): two claims of any pools of one
  #      architecture never give two runs the same build. The claim then makes the
  #      environment record of that collection and architecture where there is none, and
  #      holds it until it commits; once it holds one, it passes every later run that
  #      would build, so it holds one record at most.
  #      A run whose work item has no target is taken as any other. A run whose work item is no longer live (closed, undone, its
  #      connection ended, or gone) or no longer in the run's workspace is not handed
  #      out: it ends, `undone` for a work item undone and `closed` otherwise. A stale dispatch of a run ended so ends with
  #      it (`run_ended`), and the next is taken, up to 100 per claim;
  #   7. the run claimed and its dispatch written: its pool, its access key, its
  #      organisation and its workspace from the run, `claimed_at` `now`, `lease_until`
  #      `now` in whole seconds plus `lease_seconds/0`, and, for a pool with offers, the
  #      machine type and spec of the claim answer (`machine/3`);
  #   8. the run registered through that gateway, with a run code bound to it
  #      (`Apiary.Dispatches.Handover.register/2`). A run the claim cannot form ends, with
  #      its dispatch, and the next is taken, within the same 100; so is the next for a
  #      run left waiting, with its dispatch removed, because every key of its providers
  #      is in cooldown or the check of its provider's settings ran out of time or
  #      crashed. A run that cannot be registered for any other reason is
  #      `{:error, :unavailable}`, and the whole transaction rolls back. An exception
  #      rolls it back too, is logged by its module alone, and is
  #      `{:error, :unavailable}`.
  #
  # `{:ok, claimed}` carries the dispatch, its run, the run's work item, the pool, the
  # registered run, its run code and the address of the gateway the code is bound to. The
  # workspaces whose queue the freed slots or the ended runs changed are told, and the
  # registered run is broadcast as changed, once the transaction commits.
  #
  # ## The starter on a dispatch: `dispatched/3`, `release/3`, `upload_machine_log/3` and
  # `report_machine_end/3`
  #
  # `dispatched(access_key, dispatch_id, meta)` records that the starter of the pool of
  # `access_key` started the machine for a dispatch its pool claimed: the first one,
  # within the dispatch's lease, hands the dispatch over, and a later one changes nothing
  # (`Apiary.Dispatches.Handover`). The first redemption of the run's code hands it over
  # too (`Apiary.Runs.RunCode`).
  #
  # `release(access_key, dispatch_id, meta)` gives the dispatch's run back, with the
  # starter's reason, in one transaction, or refuses in the contract's order
  # (`Apiary.Dispatches.Release`): before the handover the dispatch ends, `released`, the
  # registered run goes with its run code, and the run waits again; after it the release
  # is refused, `machine_exists`, and nothing is written.
  #
  # `upload_machine_log(access_key, dispatch_id, meta)` stores the dispatch's machine log,
  # once per dispatch, before or after the dispatch ends, and `machine_log(scope,
  # dispatch_id)` reads it, for an instance admin alone (`Apiary.Dispatches.MachineLogs`).
  #
  # `report_machine_end(access_key, dispatch_id, meta)` keeps what the starter reports
  # about the removal of the dispatch's machine, any number of times, before or after the
  # dispatch ends; `gone` is final (`Apiary.Dispatches.MachineEnds`).
  #
  # ## The wake: `subscribe/1` and `broadcast/1`
  #
  # A claim held while its pool can claim nothing listens on its workspace's topic: a run
  # queued there, a run back in its queue, or a slot of its pools freed is told there as
  # `{Apiary.Dispatches, :changed}`, and the holder tries again. The instance's pool has
  # no workspace: its claim listens on the instance's topic, where every such change of
  # any workspace is told too, and tries again, as its claim reads the queues of every
  # workspace it serves. A run queued inside a transaction is told before that
  # transaction commits, so a holder may find nothing when told; it tries again at its
  # next poll (`ApiaryWeb.Contract.PoolClaimController`).
  #
  # ## The sweep: `sweep/1`
  #
  # `sweep(now)` frees what is due on every pool (`Apiary.Dispatches.Slots.free/2`), in
  # its transaction, and tells the workspaces it changed. `Apiary.Dispatches.Sweep` runs
  # it every minute.
  #
  # ## The end of a run handed over: `backstop_seconds/1`
  #
  # A run handed over ends with its registered run: by its exit, by its gateway's refusal,
  # or by the lost-run check, at its gateway's `attach_by` should it never attach, at its
  # backstop should it have no exit by then (`backstop_seconds/1` after its attach, moved
  # at each next session of a shared run), or
  # once it went 600 seconds without a heartbeat after its attach and before an exit
  # (`Apiary.Dispatches.RunEnd`). Its dispatch ends with it and the slot
  # it held is freed, once.
  #
  # ## The clock
  #
  # `now/0` is the one clock of the queue: a claim's `claimed_at` and `lease_until`, the
  # slots freed, the sweep and the end of a run its projection ended all read it, never the
  # database's.

  import Ecto.Query, only: [dynamic: 2, from: 2]

  require Logger

  alias Apiary.{Access, AccessKeys, Environments, MachineTypes, ModelKeys, Nodes, PublicId, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Handover, HarnessReads, MachineEnds}
  alias Apiary.Dispatches.{MachineLogs, Queued, Release}
  alias Apiary.Dispatches.{RunEnd, RunSettings, Settle}
  alias Apiary.Dispatches.{Slots, WritePlace}
  alias Apiary.Facts.{Base, Comments}
  alias Apiary.Harnesses.{RunHarness, WalkJob}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.{ProviderCredential, Target}
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess, WorkItemTarget}

  # The step every run of a take in is queued for: the contract's `workflow`.
  @step "workflow"
  # The runs a take in has at most, the explore contract's `run.of`.
  @of 3
  # How long a dispatch is the starter's, from its claim, in seconds.
  @lease_seconds 600
  # The waiting runs of work items no longer live one claim ends at most.
  @max_ended 100

  @typedoc """
  What a claim took: the dispatch, its run, the run's work item, the pool, the run registered for it, its run code, the address of the
  gateway the code is bound to, and what the run's documents are made from.
  """
  @type claimed :: %{
          dispatch: Dispatch.t(),
          run: DispatchRun.t(),
          work_item: WorkItem.t() | nil,
          collection: Collection.t() | nil,
          pool: Node.t(),
          registered: Apiary.Runs.Run.t(),
          run_code: String.t(),
          gateway_url: String.t(),
          documents: map
        }

  # step/0 is the step a run is queued for.
  @doc false
  @spec step() :: String.t()
  def step, do: @step

  # of/0 is the runs a take in has at most.
  @doc false
  @spec of() :: pos_integer
  def of, do: @of

  # lease_seconds/0 is how long a dispatch is the starter's, from its claim.
  @doc false
  @spec lease_seconds() :: pos_integer
  def lease_seconds, do: @lease_seconds

  # now/0 is the queue's clock.
  @doc false
  @spec now() :: DateTime.t()
  def now, do: DateTime.utc_now()

  # lease_until/1 is the lease of a dispatch claimed at `claimed_at`: in whole seconds,
  # `lease_seconds/0` after it, held to microseconds as the column is.
  @doc false
  @spec lease_until(DateTime.t()) :: DateTime.t()
  def lease_until(%DateTime{} = claimed_at) do
    lease_until =
      claimed_at
      |> DateTime.truncate(:second)
      |> DateTime.add(@lease_seconds, :second)

    %{lease_until | microsecond: {0, 6}}
  end

  ## Queueing

  # queue/3 writes the first run of take in `take_in` of `work_item`, waiting in the work
  # item's workspace, inside the caller's transaction (the moduledoc). `version` is the
  # process version the take in read (`Apiary.Stages.take_in_version/1`), nil for none.
  @doc false
  @spec queue(WorkItem.t(), pos_integer, Apiary.Processes.Version.t() | nil) ::
          {:ok, DispatchRun.t()} | {:error, Ecto.Changeset.t() | :store_unavailable}
  def queue(%WorkItem{id: id}, take_in, version \\ nil)
      when is_binary(id) and is_integer(take_in) do
    in_transaction!("queue/3")

    # Hand-over: with the workflow model, the take in enters the first stage of
    # `version`, and the stage runner queues its first run (`Apiary.Stages.take_in/3`).
    if Apiary.Stages.on?(),
      do: Apiary.Stages.take_in(id, take_in, version),
      else: id |> lock_work_item!() |> insert_run(take_in, 1, @of)
  end

  # queue_stage/3 writes a run the stage runner starts (`Apiary.Stages`), inside the
  # caller's transaction: the next attempt of take in `take_in` of the work item
  # `work_item_id`, its row locked `FOR UPDATE` first as `queue/2` locks it, with `of` the
  # attempt and the rounds left in the stage's loop (`rounds_left`), and the run's place in
  # the work item's process (`stage`: `process_version_id`, `stage_id`, `round`,
  # `stage_entry`, `loop_entry`, `workflow` and `machine_type`, `work_item_process_id` for
  # a run of a process other than the taken-in one, and `list_entry_id`, the process's
  # id, for a run of a process that starts besides at take in, which has no
  # `stage_entry`, with
  # `named_change_request_id` where a member named a change request for it, and
  # `target_id`, the target it runs in, where the stage runner gives one: else the work
  # item's first target, `insert_run/8`). Every run of the stage runner is for the step
  # `step/0`.
  @doc false
  @spec queue_stage(Ecto.UUID.t(), pos_integer, map) ::
          {:ok, DispatchRun.t()} | {:error, Ecto.Changeset.t()}
  def queue_stage(work_item_id, take_in, %{rounds_left: rounds_left, stage: stage})
      when is_binary(work_item_id) and is_integer(take_in) and is_integer(rounds_left) do
    in_transaction!("queue_stage/3")
    work_item = lock_work_item!(work_item_id)

    attempt =
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item_id and r.take_in == ^take_in,
          select: max(r.attempt)
      )

    attempt = (attempt || 0) + 1
    insert_run(work_item, take_in, attempt, attempt + max(rounds_left, 0), false, stage)
  end

  # renew_stage/2 gives `run`, a run of the queue that waits, the place `stage` in the work
  # item's process, as `queue_stage/3` takes it, inside the caller's transaction, which
  # holds its work item and then the run `FOR UPDATE`: its machine type, its model
  # providers and its harness walk are made again, as at its queue.
  @doc false
  @spec renew_stage(DispatchRun.t(), map) :: :ok
  def renew_stage(%DispatchRun{state: :waiting} = run, stage) do
    in_transaction!("renew_stage/2")
    run = run |> struct!(stage) |> struct!(machine_type(stage)) |> with_workflow()
    fields = [:explore, :machine_type, :machine_spec, :machine_type_was_default]
    changes = run |> Map.take(Map.keys(stage) ++ fields) |> Map.to_list()

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [model_provider_ids: model_providers(run), updated_at: now()] ++ changes
      )

    work_item = lock_work_item!(run.work_item_id)
    {:ok, walk} = WalkJob.queue_again(run, harness_place(work_item, run))
    if walk.state == :failed, do: Queued.ended([run.id], now())
    broadcast([run.workspace_id])
  end

  # supersede/1 ends `run`, a run of the queue that waits, `superseded`, with any stale
  # dispatch of it, inside the caller's transaction, which holds its work item and then
  # the run `FOR UPDATE`: the stage runner does not act on that end.
  @doc false
  @spec supersede(DispatchRun.t()) :: :ok
  def supersede(%DispatchRun{state: :waiting, id: id, workspace_id: workspace_id}) do
    in_transaction!("supersede/1")
    now = now()

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^id),
        set: [state: :ended, end_cause: :superseded, updated_at: now]
      )

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^id and not is_nil(d.stale_at) and is_nil(d.ended_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    _ended = Queued.ended([id], now)
    broadcast([workspace_id])
  end

  # queue_next/3 writes the next run of take in `take_in` of `work_item`, once every run
  # of the take in ended and while one is left of its `of`, or one more with `opts`
  # `extend: true`, waiting in the work item's workspace, inside the caller's transaction
  # (the moduledoc). The runs and the round are those of the process row whose place
  # `work_item` carries (`Apiary.Stages.row_run?/1`).
  @doc false
  @spec queue_next(WorkItem.t(), pos_integer, keyword) ::
          {:ok, DispatchRun.t() | nil}
          | {:error,
             :no_run
             | :running
             | :used_up
             | :not_waiting
             | :store_unavailable
             | Ecto.Changeset.t()}
  def queue_next(%WorkItem{id: id} = given, take_in, opts \\ [])
      when is_binary(id) and is_integer(take_in) do
    in_transaction!("queue_next/3")
    work_item = lock_work_item!(id)
    extend? = Keyword.get(opts, :extend, false)
    row = Apiary.Stages.process_row(given)
    row_run? = Apiary.Stages.row_run?(given)

    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          select: %DispatchRun{
            id: r.id,
            work_item_process_id: r.work_item_process_id,
            list_entry_id: r.list_entry_id,
            process_version_id: r.process_version_id,
            state: r.state,
            attempt: r.attempt,
            of: r.of
          }
      )
      |> Enum.filter(row_run?)

    case runs do
      # A row of another process whose first session ran in a run of the taken-in row has
      # no run of its own yet: its round starts the row's first.
      [] when is_binary(row) ->
        case Apiary.Stages.next_run(id, take_in, row) do
          :not_placed -> {:error, :no_run}
          queued_or_refused -> queued_or_refused
        end

      [] ->
        {:error, :no_run}

      runs ->
        %{attempt: attempt, of: of} = Enum.max_by(runs, & &1.attempt)

        cond do
          Enum.any?(runs, &(&1.state != :ended)) -> {:error, :running}
          attempt >= of and extend? -> next_run(work_item, take_in, row, attempt, of + 1)
          attempt >= of -> {:error, :used_up}
          true -> next_run(work_item, take_in, row, attempt, of)
        end
    end
  end

  # Hand-over: with the workflow model, the stage runner queues the next run of a work
  # item it placed in a stage (`Apiary.Stages.next_run/2`), and counts its `of`, or keeps
  # a member's feedback while the stage waits for a workflow, `{:ok, nil}`; one it did not
  # place gets the next run as before.
  defp next_run(work_item, take_in, row, attempt, of) do
    case Apiary.Stages.on?() && Apiary.Stages.next_run(work_item.id, take_in, row) do
      {:ok, _run} = queued -> queued
      {:error, _reason} = refused -> refused
      _not_placed -> insert_run(work_item, take_in, attempt + 1, of)
    end
  end

  # The work item `id` locked `FOR UPDATE`, as the transaction reads it: its id, its
  # organisation, the workspace it is in now and its target columns (`WorkItem.target/1`),
  # read for a work item with no target rows (`WorkItemTarget.run_targets/1`).
  defp lock_work_item!(id) do
    Repo.one!(
      from w in WorkItem,
        where: w.id == ^id,
        lock: "FOR UPDATE",
        select: %{
          id: w.id,
          organisation_id: w.organisation_id,
          workspace_id: w.workspace_id,
          adapter_id: w.adapter_id,
          target_collection_external_ref: w.target_collection_external_ref,
          target_system: w.target_system,
          target_path: w.target_path,
          test: w.test,
          connection_id: w.connection_id
        }
    )
  end

  # A waiting run of take in `take_in` of the locked work item, `attempt` of `of`, for the
  # step `step/0`, in the work item's organisation and workspace, with `image_requeue`,
  # and its harness walk (`Apiary.Harnesses.WalkJob.queue/2`); the workspace is told.
  # `stage` is the run's place in the work item's process, empty for a run the stage
  # runner did not start. The run is queued on the machine type of its place, or on the
  # default type, with that type's spec (`machine_type/1`); a run requeued for its image
  # keeps the type and spec of the run before it. It runs in the target `stage` gives,
  # else in the work item's first target (`WorkItemTarget.run_targets/1`).
  # A continuation (`requeue_for_pause/3`, `requeue_for_variables/2`) passes `continues`,
  # the run it continues: the new run's `continues_id` is set to it, its `queued_at` and
  # its `named_change_request_id` to that run's; and `report_wait_until` and
  # `waits_for_variables`, kept on the new run, nil for none.
  defp insert_run(
         work_item,
         take_in,
         attempt,
         of,
         image_requeue \\ false,
         stage \\ %{},
         continues \\ nil,
         report_wait_until \\ nil,
         waits_for_variables \\ nil
       ) do
    %{id: id, organisation_id: organisation_id, workspace_id: workspace_id} = work_item

    result =
      %DispatchRun{
        organisation_id: organisation_id,
        workspace_id: workspace_id,
        target_id:
          Map.get_lazy(stage, :target_id, fn -> hd(WorkItemTarget.run_targets(work_item)) end),
        image_requeue: image_requeue,
        continues_id: continues && continues.id,
        named_change_request_id: continues && continues.named_change_request_id,
        report_wait_until: report_wait_until,
        waits_for_variables: waits_for_variables
      }
      |> struct!(stage)
      |> struct!(machine_type(stage))
      |> with_workflow()
      |> DispatchRun.queue_changeset(%{
        work_item_id: id,
        step: @step,
        take_in: take_in,
        attempt: attempt,
        of: of,
        queued_at: (continues && continues.queued_at) || now()
      })
      |> with_model_providers()
      |> Repo.insert()

    with {:ok, run} <- result,
         {:ok, walk} <- WalkJob.queue(run, harness_place(work_item, run)) do
      # A continuation's record is written at its own queue time, though the run keeps the
      # paused run's `queued_at` for its place in the queue: its page and the lists show
      # when it was made.
      if continues, do: Queued.insert!(run, now()), else: Queued.insert!(run)
      broadcast([workspace_id])

      # A run with no workflow ended at its queue (`Apiary.Harnesses.WalkJob.queue/2`),
      # before its record was written: the record ends too. Each caller tells the end once
      # its transaction commits: a take in tells the workspace's queue and the work item
      # (`Apiary.WorkItems.Moves`); an answer and Explore again, the work item; the stage
      # runner, the work item (`Apiary.Stages`); a requeue for an image or a pause, the
      # workspace and the work item (`Apiary.Dispatches.RunEnd`).
      if walk.state == :failed do
        _ended = Queued.ended([run.id], now())
        {:ok, Repo.get!(DispatchRun, run.id)}
      else
        {:ok, run}
      end
    end
  end

  # The machine type and spec a run is queued on, and whether the type is the default:
  # those `stage` has, for a run requeued with the place of the run before it, else those
  # of the type named in its `machine_type`, or of the default type for none
  # (`Apiary.MachineTypes.queued_on/1`).
  defp machine_type(%{machine_spec: %{}} = stage),
    do: Map.take(stage, [:machine_type, :machine_spec, :machine_type_was_default])

  defp machine_type(stage), do: MachineTypes.queued_on(stage[:machine_type])

  # The new run's changeset with the model providers of its model choice as the choice is
  # when the run is queued (`model_providers/1`). A later change of a choice or of a
  # provider sets them again (`refresh_model_providers/1`), and the claim checks them.
  defp with_model_providers(changeset) do
    if changeset.valid? do
      ids = model_providers(Ecto.Changeset.apply_changes(changeset))
      Ecto.Changeset.put_change(changeset, :model_provider_ids, ids)
    else
      changeset
    end
  end

  # The model providers of the model choices for the run of the queue `dispatch_run`, in
  # the order a claim tries them: the provider of the choice in effect, the default
  # step's under a workflow's override, then the fallbacks
  # (`Apiary.Dispatches.RunSettings.model_providers/1`), while runs are given model keys
  # (`Apiary.Runs.ProviderCredential.applies?/0`); none else.
  defp model_providers(%DispatchRun{} = dispatch_run) do
    if ProviderCredential.applies?(),
      do: RunSettings.model_providers(dispatch_run),
      else: []
  end

  @doc false
  # refresh_model_providers/1 sets again the model providers of the waiting runs of the
  # queue in `place`, `{:workspace, id}`, `{:organisation, id}` or `:all`, from the model
  # choices as they are now (`model_providers/1`): called right after each change of a
  # model choice, of its fallbacks or of a model provider has committed, so that no run
  # waits for a provider that its choice no longer has. Each run is read and written
  # under its row's lock, one run at a time, and only while it waits (`refresh_run/1`): a
  # run that a claim holds is written once that claim has committed, if it waits again. A
  # claim in between reads the choice as it is (`Apiary.Dispatches.Handover.register/2`).
  # Inside a caller's transaction, each run written stays locked until it commits, and a
  # claim passes it by until then. `:ok`.
  @spec refresh_model_providers(
          {:workspace, Ecto.UUID.t()}
          | {:organisation, Ecto.UUID.t()}
          | :all
        ) :: :ok
  def refresh_model_providers(place) do
    query =
      from r in DispatchRun,
        where: r.state == :waiting and r.step == @step,
        order_by: r.id,
        select: r.id

    query =
      case place do
        {:workspace, id} -> from r in query, where: r.workspace_id == ^id
        {:organisation, id} -> from r in query, where: r.organisation_id == ^id
        :all -> query
      end

    Enum.each(Repo.all(query), &refresh_run/1)
  end

  # The model providers of the run of the queue `id` set again, in one transaction, while
  # it waits: its row is taken `FOR UPDATE` before its choice is read, so of two writes
  # after two changes, the one that writes last read the choice after both had committed.
  # The lock is taken after a savepoint, and a run left as it is rolls back to it, which
  # lets the row go at once, inside a caller's transaction too.
  defp refresh_run(id) do
    {:ok, :ok} =
      Repo.transact(fn ->
        Repo.query!("SAVEPOINT refresh_run")

        locked =
          Repo.one(
            from r in DispatchRun,
              where: r.id == ^id and r.state == :waiting and r.step == @step,
              lock: "FOR UPDATE"
          )

        with %DispatchRun{} = run <- locked,
             ids = model_providers(run),
             true <- ids != run.model_provider_ids do
          {1, _rows} =
            Repo.update_all(from(r in DispatchRun, where: r.id == ^id),
              set: [model_provider_ids: ids]
            )
        else
          _unchanged -> Repo.query!("ROLLBACK TO SAVEPOINT refresh_run")
        end

        Repo.query!("RELEASE SAVEPOINT refresh_run")
        {:ok, :ok}
      end)

    :ok
  end

  # `run` with whether it is a run of Explore, from its process version when it is queued
  # (`Apiary.Stages.explore_at_queue/4`); a run of a process that starts besides at take
  # in is none. A run of a stage keeps the workflow of its stage
  # entry. A run queued with the workflow model off has no stage, no version and no
  # workflow: its walk and its claim read the workflow of the row the Harness page saved,
  # else the first workflow of the current process version (`Apiary.Stacks.workflow/2`).
  defp with_workflow(%DispatchRun{process_version_id: id} = run) when is_binary(id) do
    version = Apiary.Processes.get_version!(id)

    explore = Apiary.Stages.explore_at_queue(@step, run.stage_id, run.workflow, version)
    %{run | explore: is_nil(run.list_entry_id) and explore}
  end

  defp with_workflow(%DispatchRun{} = run),
    do: %{run | explore: Apiary.Stages.explore_at_queue(@step, run.stage_id, run.workflow, nil)}

  # What the harness walk of `run` is for: `:test` for a test work item, `test` set and no
  # connection, as the database holds them together (`work_items_test_check`), which gets
  # the built-in harness (`Apiary.Harnesses.Builtin`); else the target the run runs in.
  defp harness_place(%{test: true, connection_id: nil}, _run), do: :test
  defp harness_place(_work_item, %DispatchRun{id: id}), do: Target.dispatched(id)

  # end_held/5 ends the waiting runs of the work items `work_item_ids`, which the caller
  # holds `FOR UPDATE` (`Apiary.Environments.hold_build/4`), in the workspace
  # `workspace_id`, in `target`, on the CPU architecture `arch` of the
  # build that failed (`Apiary.Dispatches.DispatchRun.arch/2`, with the default machine
  # type read now), `build_failed`, with the outcome `error`, with any stale
  # dispatch of them (`run_ended`), inside the caller's transaction
  # (`Apiary.Environments.build_failed/6`): the workspace and the work items to tell. A
  # run a claim took is no longer waiting and is left as it is, and so is a run of
  # another architecture, which waits for a build for that other architecture, and a run
  # whose work item a member has (`with_member/0`), which needs no image.
  @doc false
  @spec end_held(
          [Ecto.UUID.t()],
          Ecto.UUID.t(),
          %{system: String.t(), path: String.t()},
          String.t() | nil,
          DateTime.t()
        ) ::
          [Ecto.UUID.t() | Settle.told()]
  def end_held([], _workspace_id, _target, _arch, %DateTime{}), do: []

  def end_held(
        work_item_ids,
        workspace_id,
        %{system: system, path: path},
        arch,
        %DateTime{} = now
      )
      when is_binary(arch) or is_nil(arch) do
    in_transaction!("end_held/5")
    default = default_arch(MachineTypes.default_type())

    {_count, ended} =
      Repo.update_all(
        from(r in DispatchRun,
          as: :run,
          join: t in Target,
          on: t.id == r.target_id,
          where: r.work_item_id in ^work_item_ids and r.workspace_id == ^workspace_id,
          where: fragment("? = 'waiting'", r.state),
          where: t.system == ^system and t.path == ^path,
          where: not exists(with_member()),
          where:
            fragment(
              "coalesce(?->>'arch', ?) IS NOT DISTINCT FROM ?",
              r.machine_spec,
              type(^default, :string),
              type(^arch, :string)
            ),
          select: {r.id, r.work_item_id}
        ),
        set: [state: :ended, end_cause: :build_failed, result_outcome: :error, updated_at: now]
      )

    {run_ids, ended_work_items} = Enum.unzip(ended)

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id in ^run_ids,
          where: not is_nil(d.stale_at) and is_nil(d.ended_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    _ended = Queued.ended(run_ids, now)

    told =
      case ended_work_items do
        [] -> []
        ids -> [workspace_id | Enum.flat_map(Enum.uniq(ids), &Settle.told/1)]
      end

    # Hand-over: with the workflow model, the stage runner acts on each run's end
    # (`Apiary.Stages.run_ended_or_later/1`). It writes the work items, which the caller
    # holds `FOR UPDATE`. Where the stage cannot read a work item's questions, the run
    # still ends here and the stage sweep acts on its end later (`Apiary.Stages.sweep/3`).
    staged =
      if Apiary.Stages.on?(),
        do: Enum.flat_map(run_ids, &Apiary.Stages.run_ended_or_later/1),
        else: []

    told ++ Enum.reject(Enum.uniq(staged), &(&1 in told))
  end

  # take_in_run?/1 is whether `run`, a run of Explore (`explore` true), is the run that its
  # take in started: its first attempt, or a requeue of it at the same place. A requeue
  # is a run queued after a missing image (`image_requeue`, `requeue_for_image/1`) or a
  # pause (`continues_id`, `requeue_for_pause/3`), and every run after the first up to the
  # run must be one, of those that run one after another with it (`at_place/1`). A later
  # round, a retry and a return to the first stage are new runs, and a run after one of
  # them is none. A pause requeue at a later session's place, such as a later round of a
  # shared stage's loop, is none either.
  @doc false
  @spec take_in_run?(map) :: boolean
  def take_in_run?(%{explore: true, attempt: 1}), do: true

  def take_in_run?(
        %DispatchRun{explore: true, work_item_id: id, take_in: take_in, attempt: attempt} = run
      )
      when is_binary(id) and is_integer(take_in) and is_integer(attempt) and attempt > 1 do
    place = [:stage_id, :round, :stage_entry, :loop_entry]

    earlier =
      Repo.all(
        from r in at_place(run),
          where: r.attempt <= ^attempt,
          select: map(r, ^[:attempt, :image_requeue, :continues_id | place])
      )

    requeues = Enum.count(earlier, &(&1.image_requeue or &1.continues_id != nil))
    first = Enum.find(earlier, &(&1.attempt == 1))

    requeues == length(earlier) - 1 and first != nil and
      Map.take(first, place) == Map.take(run, place)
  end

  def take_in_run?(_run), do: false

  # requeue_for_image/1 writes the next run of the take in of `dispatch_run`, which its
  # end ended in the caller's transaction, by an exit that found its image missing or by a
  # failed build of an image that still serves, and which
  # holds its work item `FOR UPDATE` (`Apiary.Dispatches.RunEnd`): waiting, with its
  # attempt and its `of` one more each and `image_requeue` set, so the take in loses no
  # attempt. Only while `dispatch_run` is not such a run itself, a run may follow it
  # (`followed_work_item/1`) and, for a run of a stage, that stage runs (`staged?/2`): the
  # answer to a stage that waits for a person queues its run. A run of the start of a
  # process goes on after the work item left its stage. Else `{:error, :not_requeued}`. The
  # next run takes the take in's next attempt, the change request that a member named for
  # `dispatch_run`, and the comments that went with it (`Apiary.Facts.Comments.go_on/2`).
  @doc false
  @spec requeue_for_image(DispatchRun.t()) ::
          {:ok, DispatchRun.t()} | {:error, :not_requeued | Ecto.Changeset.t()}
  def requeue_for_image(
        %DispatchRun{
          image_requeue: false,
          work_item_id: id,
          take_in: take_in,
          attempt: attempt,
          of: of
        } = dispatch_run
      )
      when is_binary(id) and is_integer(take_in) do
    in_transaction!("requeue_for_image/1")

    with %{} = work_item <- followed_work_item(dispatch_run),
         true <- dispatch_run.list_entry_id != nil or staged?(work_item, dispatch_run) do
      next = next_attempt(id, take_in)
      insert_requeue(work_item, dispatch_run, next, of + next - attempt)
    else
      _not_requeued -> {:error, :not_requeued}
    end
  end

  def requeue_for_image(%DispatchRun{}), do: {:error, :not_requeued}

  defp insert_requeue(work_item, %DispatchRun{take_in: take_in} = dispatch_run, attempt, of) do
    named = Map.take(dispatch_run, [:named_change_request_id])
    place = Map.merge(stage_place(dispatch_run), named)

    with {:ok, next} <- insert_run(work_item, take_in, attempt, of, true, place) do
      :ok = Comments.go_on(dispatch_run, next)
      {:ok, next}
    end
  end

  # requeue_for_pause/3 writes the run that continues `dispatch_run`, which its end by an
  # exit that paused it ended in the caller's transaction, in which its work item is
  # locked `FOR UPDATE` (`Apiary.Dispatches.RunEnd`), with `report_wait_until` (nil for
  # none), and keeps `paused_until` on `dispatch_run` (the moduledoc); else `{:error,
  # :not_requeued}`, as for a run whose entry of its stage ended before the session that
  # paused (`Apiary.Stages.entry_ended?/1`): its end steps the stage.
  @doc false
  @spec requeue_for_pause(DispatchRun.t(), DateTime.t() | nil, DateTime.t() | nil) ::
          {:ok, DispatchRun.t()} | {:error, :not_requeued | Ecto.Changeset.t()}
  def requeue_for_pause(
        %DispatchRun{id: paused_id, work_item_id: id, take_in: take_in, step: step} =
          dispatch_run,
        paused_until,
        report_wait_until
      )
      when is_binary(id) and is_integer(take_in) and is_binary(step) do
    in_transaction!("requeue_for_pause/3")

    with %{} = work_item <- continuable(dispatch_run),
         false <- Apiary.Stages.entry_ended?(dispatch_run) do
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^paused_id),
          set: [paused_until: paused_until]
        )

      insert_continuation(work_item, dispatch_run, report_wait_until, nil)
    else
      _not_continued -> {:error, :not_requeued}
    end
  end

  def requeue_for_pause(%DispatchRun{}, _paused_until, _report_wait_until),
    do: {:error, :not_requeued}

  # requeue_for_hand_back/1 writes the run that goes on from `dispatch_run`, which a member
  # had and left and which ended in the caller's transaction, in which its work item is
  # locked `FOR UPDATE` (`Apiary.Dispatches.RunEnd.member_left/3`): waiting, at the place
  # in the work item's process of the session that no report ended. Its attempt and its
  # `of` are one more each, so the take in loses no attempt. It names the change request
  # that `dispatch_run` names, which it may write to too, reads the comments that went with
  # that run (`Apiary.Facts.Comments.go_on/2`), and continues no session of it. Only where
  # a run may continue `dispatch_run` (`continuable/1`): the stage runner ignores the end of
  # `dispatch_run`, so no other run takes its place; else `{:error, :not_requeued}`.
  @doc false
  @spec requeue_for_hand_back(DispatchRun.t()) ::
          {:ok, DispatchRun.t()} | {:error, :not_requeued | Ecto.Changeset.t()}
  def requeue_for_hand_back(%DispatchRun{work_item_id: id, take_in: take_in} = dispatch_run)
      when is_binary(id) and is_integer(take_in) do
    in_transaction!("requeue_for_hand_back/1")

    case continuable(dispatch_run) do
      %{} = work_item ->
        next = next_attempt(id, take_in)
        of = dispatch_run.of + next - dispatch_run.attempt
        named = dispatch_run.named_change_request_id
        place = dispatch_run |> stage_place() |> Map.put(:named_change_request_id, named)

        with {:ok, next} <- insert_run(work_item, take_in, next, of, false, place),
             :ok <- Comments.go_on(dispatch_run, next),
             do: {:ok, next}

      nil ->
        {:error, :not_requeued}
    end
  end

  # requeue_for_variables/2 writes the run that continues `dispatch_run`, whose verdict
  # asked a person to add variables to its target and which its end ended in the caller's
  # transaction, in which its work item is locked `FOR UPDATE`
  # (`Apiary.Dispatches.RunEnd`): as `requeue_for_pause/3` writes one, at the run's place
  # in its work item's process, with `waits_for_variables` `names`, the names its agent
  # does not receive; else `{:error, :not_requeued}`, under the same conditions: a run of a
  # later stage with `shared_run: true`, whose session with that verdict ended its sessions,
  # steps the stage. A claim takes it once a write of the variables gives the agent each
  # name (`release_variables/1`).
  @doc false
  @spec requeue_for_variables(DispatchRun.t(), [String.t(), ...]) ::
          {:ok, DispatchRun.t()} | {:error, :not_requeued | Ecto.Changeset.t()}
  def requeue_for_variables(
        %DispatchRun{work_item_id: id, take_in: take_in, step: step} = dispatch_run,
        [_ | _] = names
      )
      when is_binary(id) and is_integer(take_in) and is_binary(step) do
    in_transaction!("requeue_for_variables/2")

    with %{} = work_item <- continuable(dispatch_run),
         false <- Apiary.Stages.entry_ended?(dispatch_run) do
      insert_continuation(work_item, dispatch_run, nil, names)
    else
      _not_continued -> {:error, :not_requeued}
    end
  end

  # release_variables/1, inside the caller's transaction, which locked the workspaces of
  # `workspace_ids` `FOR NO KEY UPDATE` as a write of their variables does, lets a claim
  # take each waiting run of them that waits for variables (`requeue_for_variables/2`)
  # once its agent receives every name it waits for (`Apiary.Variables.not_for_agent/3`):
  # its `waits_for_variables` becomes nil. The
  # continuation is queued with its workspace's row held `FOR SHARE`
  # (`Apiary.Dispatches.RunEnd`), so either it sees the write's names or the write sees
  # it. What to tell once the transaction commits (`broadcast/1`): the workspaces whose
  # queue changed, and the work items of the runs let go.
  @doc false
  @spec release_variables([Ecto.UUID.t()]) :: [Ecto.UUID.t() | Settle.told()]
  def release_variables(workspace_ids) when is_list(workspace_ids) do
    in_transaction!("release_variables/1")

    waiting =
      Repo.all(
        from r in DispatchRun,
          where: r.workspace_id in ^workspace_ids and r.state == :waiting,
          where: not is_nil(r.waits_for_variables),
          select: struct(r, [:id, :workspace_id, :target_id, :work_item_id, :waits_for_variables])
      )

    released =
      waiting
      |> Enum.group_by(&{&1.workspace_id, &1.target_id})
      |> Enum.flat_map(fn {{workspace_id, target_id}, runs} ->
        workspace = Repo.get!(Workspace, workspace_id)

        case target_id && Repo.get(Target, target_id) do
          %Target{} = target ->
            names = runs |> Enum.flat_map(& &1.waits_for_variables) |> Enum.uniq()
            missing = Apiary.Variables.not_for_agent(workspace, target, names)

            Enum.filter(runs, fn run ->
              Enum.all?(run.waits_for_variables, &(&1 not in missing))
            end)

          nil ->
            []
        end
      end)

    ids = Enum.map(released, & &1.id)

    {_count, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id in ^ids and r.state == :waiting),
        set: [waits_for_variables: nil]
      )

    Enum.uniq(Enum.map(released, & &1.workspace_id)) ++
      Enum.flat_map(released, &Settle.told(&1.work_item_id))
  end

  # The work item of `dispatch_run`, locked by the caller, where a run may continue
  # `dispatch_run`: one may follow it (`followed_work_item/1`), and the work item is at its
  # stage (`staged?/2`). Nil otherwise.
  defp continuable(dispatch_run) do
    work_item = followed_work_item(dispatch_run)
    if work_item && staged?(work_item, dispatch_run), do: work_item
  end

  # The work item of `dispatch_run`, locked by the caller, with its place in the process
  # row of `dispatch_run`, where another run may follow at the place of `dispatch_run`: the
  # work item is in Explore, in its workspace and at its take in, and every run at that
  # place has ended, `dispatch_run` the last (`last_ended?/1`). Nil otherwise.
  defp followed_work_item(
         %DispatchRun{
           work_item_id: id,
           workspace_id: workspace_id,
           take_in: take_in,
           work_item_process_id: row
         } = dispatch_run
       ) do
    work_item =
      Repo.one!(
        from w in WorkItem,
          left_join: p in WorkItemProcess,
          on: p.id == coalesce(type(^row, :binary_id), w.taken_in_work_item_process_id),
          where: w.id == ^id,
          select: %{
            id: w.id,
            organisation_id: w.organisation_id,
            workspace_id: w.workspace_id,
            adapter_id: w.adapter_id,
            target_collection_external_ref: w.target_collection_external_ref,
            target_system: w.target_system,
            target_path: w.target_path,
            test: w.test,
            connection_id: w.connection_id,
            state: w.state,
            take_in: w.take_in,
            stage_id: p.stage_id,
            stage_state: p.stage_state,
            ended_at: p.ended_at
          }
      )

    if work_item.state == :exploring and work_item.workspace_id == workspace_id and
         work_item.take_in == take_in and last_ended?(dispatch_run),
       do: work_item
  end

  # The continuation of `dispatch_run`, its attempt and its total one more each, so the
  # take in loses no attempt.
  defp insert_continuation(
         work_item,
         %DispatchRun{take_in: take_in, attempt: attempt, of: of} = dispatch_run,
         report_wait_until,
         waits_for_variables
       ) do
    next = next_attempt(work_item.id, take_in)

    insert_run(
      work_item,
      take_in,
      next,
      of + next - attempt,
      false,
      stage_place(dispatch_run),
      dispatch_run,
      report_wait_until,
      waits_for_variables
    )
  end

  # With the workflow model, a run continues only at the stage its work item is placed
  # in, while that stage runs: a work item moved on, or whose stage waits for a person,
  # gets no continuation. A run with no stage counts for the stage the work item is in. A
  # work item the process has not placed (no `stage_state`) continues as with the model
  # off. A run of a process that starts besides at take in (`list_entry_id`) continues
  # while its work item is at its stage, in any state; a start run
  # (`Apiary.Stages.start_run/3`), which has no stage, only while its work item is in
  # none. A run of another process row than the taken-in one counts that row, while it
  # goes on.
  defp staged?(work_item, %DispatchRun{stage_id: stage_id, list_entry_id: list_entry_id}) do
    cond do
      work_item.ended_at != nil -> false
      not Apiary.Stages.on?() or is_nil(work_item.stage_state) -> true
      list_entry_id != nil -> stage_id == work_item.stage_id
      true -> stage_id in [nil, work_item.stage_id] and work_item.stage_state == :running
    end
  end

  # Whether every run at the place of `dispatch_run` (`at_place/1`) has ended,
  # `dispatch_run` the last. A run of another process, or in another target, runs beside
  # it and does not count.
  defp last_ended?(%DispatchRun{attempt: attempt} = dispatch_run) do
    runs = Repo.all(from r in at_place(dispatch_run), select: {r.state, r.attempt})

    Enum.all?(runs, &(elem(&1, 0) == :ended)) and
      Enum.max(Enum.map(runs, &elem(&1, 1))) == attempt
  end

  # The runs of the take in of `dispatch_run` that run one after another with it: those in
  # its process row, the taken-in row for none, and its target, none for nil, as each
  # target of a stage runs apart (`DispatchRun`). In the taken-in row, those of the same
  # start of a process (`list_entry_id`), else those of the stages, as `Apiary.Stages`
  # tells the newest run of each apart.
  defp at_place(%DispatchRun{work_item_process_id: row, target_id: target_id} = dispatch_run) do
    from r in DispatchRun,
      where: r.work_item_id == ^dispatch_run.work_item_id,
      where: r.take_in == ^dispatch_run.take_in,
      where: fragment("? IS NOT DISTINCT FROM ?", r.work_item_process_id, type(^row, :binary_id)),
      where: fragment("? IS NOT DISTINCT FROM ?", r.target_id, type(^target_id, :binary_id)),
      where: ^same_start(dispatch_run)
  end

  defp same_start(%DispatchRun{work_item_process_id: nil, list_entry_id: id}),
    do: dynamic([r], fragment("? IS NOT DISTINCT FROM ?", r.list_entry_id, type(^id, :string)))

  defp same_start(%DispatchRun{}), do: dynamic([_r], true)

  # The next attempt of the take in `take_in` of the work item `id`, over every row.
  defp next_attempt(id, take_in) do
    Repo.one(
      from r in DispatchRun,
        where: r.work_item_id == ^id and r.take_in == ^take_in,
        select: max(r.attempt)
    ) + 1
  end

  # The place in the work item's process of a run requeued for its image or its pause: the
  # same as the run's, so the stage runner reads the requeued run as the same round. A run
  # of a stage with `shared_run: true` keeps its first session's place in its columns, so
  # its place is that of the session no report ended (`Apiary.Stages.open_session/1`): a
  # run that paused in its second session continues that session's entry. A run of a
  # process that starts besides at take in keeps its place (`run_place/1`), and the answer
  # to its request before the first session says what runs.
  defp stage_place(%DispatchRun{} = run) do
    session =
      case Apiary.Stages.open_session(run) do
        %{source: :list} -> Apiary.Stages.newest_stage_session(run)
        session -> session
      end

    case session do
      nil ->
        run_place(run)

      session ->
        Map.merge(run_place(run), %{
          round: session.round,
          stage_entry: session.stage_entry,
          loop_entry: session.loop_entry,
          workflow: session.workflow
        })
    end
  end

  defp run_place(%DispatchRun{} = run) do
    Map.take(run, [
      :process_version_id,
      :stage_id,
      :round,
      :stage_entry,
      :loop_entry,
      :workflow,
      :list_entry_id,
      :trigger,
      :started_by,
      :work_item_process_id,
      :machine_type,
      :machine_spec,
      :machine_type_was_default,
      :target_id
    ])
  end

  # requeued_for_image?/1 is whether the registered run `run`, of a run of the queue,
  # exited `failed` with the reason `image_missing`, and the next run at its place
  # (`at_place/1`) was queued for that (`requeue_for_image/1`), read without a lock.
  @doc false
  @spec requeued_for_image?(Apiary.Runs.Run.t()) :: boolean
  def requeued_for_image?(%Apiary.Runs.Run{
        dispatch_run_id: id,
        exit_state: "failed",
        exit_reason: "image_missing"
      })
      when is_binary(id) do
    case Repo.get(DispatchRun, id) do
      %DispatchRun{work_item_id: work_item_id, take_in: take_in, attempt: attempt} = run
      when is_binary(work_item_id) and is_integer(take_in) ->
        Repo.one(
          from r in at_place(run),
            where: r.attempt > ^attempt,
            order_by: r.attempt,
            limit: 1,
            select: r.image_requeue
        ) == true

      _none ->
        false
    end
  end

  def requeued_for_image?(_run), do: false

  # cancel_for_undo/1 ends the waiting runs of the current take in of `work_item`, or
  # refuses while a claim holds one of its runs or once one was handed over, inside the
  # caller's transaction (the moduledoc).
  @doc false
  @spec cancel_for_undo(WorkItem.t()) :: :ok | {:error, :claimed}
  def cancel_for_undo(%WorkItem{id: id}) when is_binary(id) do
    in_transaction!("cancel_for_undo/1")
    now = now()

    take_in =
      Repo.one!(from w in WorkItem, where: w.id == ^id, lock: "FOR UPDATE", select: w.take_in)

    run_ids =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          order_by: r.id,
          lock: "FOR UPDATE",
          select: r.id
      )

    # A lease that lapsed unswept frees its run first; then the runs as they stand, and
    # whether any was ever handed over: a dispatch of it keeps `handed_over_at` after the
    # run ended, lost, run_ended or released after the handover.
    freed = if run_ids == [], do: [], else: Slots.free({:runs, run_ids}, now)
    runs = Repo.all(from r in DispatchRun, where: r.id in ^run_ids)

    handed_over? =
      Repo.exists?(
        from d in Dispatch,
          where: d.dispatch_run_id in ^run_ids and not is_nil(d.handed_over_at)
      )

    if handed_over? or Enum.any?(runs, &(&1.state in [:claimed, :handed_over])) do
      {:error, :claimed}
    else
      _ended = end_waiting(Enum.map(runs, & &1.id), :undone, now)
      broadcast(freed)
      :ok
    end
  end

  # end_waiting/2 ends, at `now`, those of the runs `run_ids` that still wait for a
  # machine, end cause `superseded`, inside the caller's transaction, which holds their
  # work items `FOR UPDATE`: the ids of the runs it ended. A stale dispatch of one ends
  # with it. A run that a claim took goes on.
  @doc false
  @spec end_waiting([Ecto.UUID.t()], DateTime.t()) :: [Ecto.UUID.t()]
  def end_waiting(run_ids, %DateTime{} = now) when is_list(run_ids) do
    in_transaction!("end_waiting/2")
    end_waiting(run_ids, :superseded, now)
  end

  # end_left/2 ends, as `end_waiting/2` does, those of the runs `run_ids`, back in the
  # queue from a claim, whose work item left their stage meanwhile, in the process row of
  # the run (`work_item_process_id`, the taken-in row for nil), or whose row of another
  # process ended: the ids of the runs it ended.
  @doc false
  @spec end_left([Ecto.UUID.t()], DateTime.t()) :: [Ecto.UUID.t()]
  def end_left(run_ids, %DateTime{} = now) when is_list(run_ids) do
    from(r in DispatchRun,
      join: w in WorkItem,
      on: w.id == r.work_item_id,
      join: p in WorkItemProcess,
      on: p.id == coalesce(r.work_item_process_id, w.taken_in_work_item_process_id),
      where: r.id in ^run_ids,
      where:
        r.stage_id != p.stage_id or
          (not is_nil(r.work_item_process_id) and not is_nil(p.ended_at)),
      select: r.id
    )
    |> Repo.all()
    |> end_waiting(now)
  end

  defp end_waiting(run_ids, cause, now) do
    {_count, ended} =
      Repo.update_all(
        from(r in DispatchRun,
          where: r.id in ^run_ids and r.state == :waiting,
          select: r.id
        ),
        set: [state: :ended, end_cause: cause, updated_at: now]
      )

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id in ^ended,
          where: not is_nil(d.stale_at) and is_nil(d.ended_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    _ended = Queued.ended(ended, now)
    ended
  end

  # cancel_for_close/2 ends the runs not yet handed over of the work items
  # `work_item_ids`, and their dispatches, at `now`, inside the caller's transaction (the
  # moduledoc): `{:ok, workspace_ids}`, the workspaces whose queue or slots changed, for
  # the caller to tell once its transaction commits.
  @doc false
  @spec cancel_for_close([Ecto.UUID.t()], DateTime.t()) :: {:ok, [Ecto.UUID.t()]}
  def cancel_for_close(work_item_ids, %DateTime{} = now) when is_list(work_item_ids) do
    in_transaction!("cancel_for_close/2")
    {:ok, workspace_ids} = cancel_queued(work_item_ids, now)
    {:ok, Enum.uniq(workspace_ids ++ RunEnd.member_closed(work_item_ids, now))}
  end

  defp cancel_queued(work_item_ids, now) do
    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id in ^work_item_ids,
          where: fragment("? IN ('waiting', 'claimed')", r.state),
          order_by: r.id,
          lock: "FOR UPDATE",
          select: {r.id, r.workspace_id}
      )

    case runs do
      [] ->
        {:ok, []}

      _some ->
        {run_ids, workspace_ids} = Enum.unzip(runs)

        # A lease that lapsed unswept frees its run first, as an undo has it.
        lapsed = Slots.free({:runs, run_ids}, now)

        {_count, _rows} =
          Repo.update_all(from(r in DispatchRun, where: r.id in ^run_ids),
            set: [state: :ended, end_cause: :closed, updated_at: now]
          )

        # A stale dispatch ends with its run; a live one, not handed over, as its run.
        {_count, _rows} =
          Repo.update_all(
            from(d in Dispatch,
              where: d.dispatch_run_id in ^run_ids,
              where: not is_nil(d.stale_at) and is_nil(d.ended_at)
            ),
            set: [ended_at: now, end_cause: :run_ended, updated_at: now]
          )

        {_count, _rows} =
          Repo.update_all(
            from(d in Dispatch,
              where: d.dispatch_run_id in ^run_ids,
              where: is_nil(d.stale_at) and is_nil(d.handed_over_at) and is_nil(d.ended_at)
            ),
            set: [ended_at: now, end_cause: :closed, updated_at: now]
          )

        # The run record of each run ends cancelled, `closed`, and keeps its number; a
        # claimed run's run code redeems no more (`Apiary.Dispatches.Queued`).
        _ended = Queued.ended(run_ids, now)
        freed = Slots.free({:runs, run_ids}, now)
        {:ok, Enum.uniq(workspace_ids ++ lapsed ++ freed)}
    end
  end

  ## Claiming

  # claim/4 is one try at a claim by the node pool of `access_key` at `now`, for the
  # claim's raw `body` and its `offers`, nil for none (the moduledoc): `{:ok, claimed}`,
  # `{:ok, :none}` when the pool can claim nothing now, or `{:error, :unauthorized |
  # :forbidden | :no_gateway | :unavailable}`, after which nothing is written.
  #
  # The pool keeps the claim's offers (`nodes.offers`) once the pool is locked, written
  # only when they differ from the ones it has. A pool with offers takes only a run whose
  # machine type one of them fits, and the claim answer has the type's key and spec; a
  # pool with none takes only a run of the default type, or queued on the type that was
  # the default then, and the answer has neither (`fit/2`). A run queued before machine
  # types, with no spec, is of the default type.
  @doc false
  @spec claim(
          AccessKey.t(),
          DateTime.t(),
          binary,
          [MachineTypes.spec()] | nil,
          String.t() | nil
        ) ::
          {:ok, claimed | :none}
          | {:error, :unauthorized | :forbidden | :no_gateway | :unavailable}
  def claim(
        %AccessKey{key_id: key_id},
        %DateTime{} = now,
        body \\ "",
        offers \\ nil,
        prebuild_image \\ nil
      )
      when is_binary(key_id) and is_binary(body) and (is_list(offers) or is_nil(offers)) and
             (is_binary(prebuild_image) or is_nil(prebuild_image)) do
    # The reads of the harnesses of the runs the claim may take, made before it locks
    # anything (`Apiary.Dispatches.HarnessReads`), and only while the pool, read without a
    # lock, is below its limit: a claim at the limit takes no run, and reads nothing. The
    # runs are those whose machine type fits the claim's offers (`fit/2`), as at the pick.
    reads =
      with {:ok, key} <- current_key(key_id),
           %Node{} = pool <-
             Repo.one(
               from n in Node,
                 where: n.id == ^key.node_id and n.kind == :pool and is_nil(n.deleted_at)
             ),
           :ok <- below_limit(pool, now) do
        default = MachineTypes.default_type()
        fit = fit(%{pool | offers: offers}, default)
        waiting = waiting_query(key, fit, now, [], default, prebuild_image)
        HarnessReads.prefetch(waiting, @max_ended, now)
      else
        _no_read -> %{}
      end

    # A provider whose settings check stops is checked once in the claim, however many
    # waiting runs need it (`Apiary.Connections.within_claim/1`).
    result =
      Apiary.Connections.within_claim(fn ->
        Repo.transact(fn ->
          with {:ok, key} <- current_key(key_id),
               :ok <- may_claim(key),
               {:ok, pool} <- lock_pool(key),
               pool = keep_offers(pool, offers),
               {:ok, gateway, keys} <- Handover.gateway(pool) do
            freed = Slots.free(pool.id, now)

            through = %{
              gateway: gateway,
              keys: keys,
              body: body,
              reads: reads,
              prebuild_image: prebuild_image
            }

            case take(key, pool, through, now) do
              {:error, :unavailable} = error -> error
              {taken, ended} -> {:ok, {taken, freed ++ ended}}
            end
          end
        end)
      end)

    case result do
      {:ok, {taken, freed}} ->
        # Hand-over: with the workflow model, the stage runner acts on the end of each run
        # the claim ended, once the claim commits, in a transaction of its own that locks
        # the work item before the run (`Apiary.Stages.claim_ended/1`).
        {staged, freed} = Enum.split_with(freed, &match?({:stage_run, _id}, &1))
        ids = Enum.map(staged, &elem(&1, 1))
        # A run taken leaves the workspace's queue: why its other queued runs wait may change
        # (`Apiary.Runs.Waiting`).
        broadcast(
          freed ++
            taken_in(taken) ++
            Apiary.Stages.claim_ended(ids)
        )

        Handover.broadcast_run({:ok, %{run: registered(taken)}})
        {:ok, taken}

      {:error, _reason} = error ->
        error
    end
  rescue
    exception ->
      Logger.error("a claim could not be made: #{inspect(exception.__struct__)}")
      {:error, :unavailable}
  end

  defp registered(%{registered: run}), do: run
  defp registered(:none), do: nil

  # The workspace of the run taken, and its work item, whose page shows its run no longer
  # queued.
  defp taken_in(%{run: %DispatchRun{workspace_id: workspace_id, work_item_id: work_item_id}}),
    do: [workspace_id | Settle.told(work_item_id)]

  defp taken_in(:none), do: []

  # current_key/1 is the key `key_id` as a request's verification reads it now: of the
  # same pool, workspace and organisation as when the request verified, or
  # `{:error, :unauthorized}`. The key of the instance's pool has neither, as its pool has
  # none.
  @doc false
  @spec current_key(String.t()) :: {:ok, AccessKey.t()} | {:error, :unauthorized}
  def current_key(key_id) do
    case AccessKeys.fetch_for_verification(key_id) do
      {:ok,
       %AccessKey{
         node: %Node{kind: :pool, id: pool_id, workspace_id: workspace_id},
         node_id: pool_id,
         workspace_id: workspace_id,
         organisation_id: organisation_id
       } = key}
      when is_binary(workspace_id) and is_binary(organisation_id) ->
        {:ok, key}

      {:ok,
       %AccessKey{
         node: %Node{kind: :pool, id: pool_id, workspace_id: nil, organisation_id: nil},
         node_id: pool_id,
         workspace_id: nil,
         organisation_id: nil
       } = key} ->
        {:ok, key}

      _other ->
        {:error, :unauthorized}
    end
  end

  # Asked of the key's place (`Apiary.Accounts.Scope.key_place/1`): the key's workspace,
  # the queue, or the instance's pool, which claims in every workspace with no pool in use.
  defp may_claim(key) do
    scope = Scope.for_access_key(key)

    case Access.authorize(scope, :"dispatch.claim", Scope.key_place(scope)) do
      :ok -> :ok
      {:error, _reason} -> {:error, :forbidden}
    end
  end

  defp keep_offers(%Node{offers: offers} = pool, offers), do: pool

  defp keep_offers(%Node{id: id} = pool, offers) do
    {1, _rows} = Repo.update_all(from(n in Node, where: n.id == ^id), set: [offers: offers])
    %{pool | offers: offers}
  end

  defp lock_pool(%AccessKey{node_id: pool_id} = key) do
    pool =
      Repo.one(
        from n in Node,
          where: n.id == ^pool_id and n.kind == :pool and is_nil(n.deleted_at),
          where: ^pool_place(key),
          lock: "FOR NO KEY UPDATE"
      )

    if pool, do: {:ok, pool}, else: {:error, :unauthorized}
  end

  # The pool of the key's workspace, or the instance's pool, with no organisation and no
  # workspace.
  defp pool_place(%AccessKey{workspace_id: nil}),
    do: dynamic([n], is_nil(n.organisation_id) and is_nil(n.workspace_id))

  defp pool_place(%AccessKey{workspace_id: workspace_id}),
    do: dynamic([n], n.workspace_id == ^workspace_id)

  # The oldest waiting run the pool may take, claimed and registered through the gateway
  # `through` has, with the workspaces whose queue it ended runs of; `:none` at the limit
  # or with none to take; `{:error, :unavailable}` when a run could not be registered. The
  # default type is read once per claim, and every run the claim looks at fits against it.
  defp take(key, pool, through, now) do
    case below_limit(pool, now) do
      :ok -> pick(key, pool, through, now, MachineTypes.default_type(), @max_ended, [], [])
      :at_limit -> {:none, []}
    end
  end

  # A waiting run whose work item can no longer be handed out is ended, with any stale dispatch of it (`run_ended`), and the next one
  # looked at; so is a run claimed that the claim cannot form
  # (`Apiary.Dispatches.Handover.register/2`): `max` at most per claim. A run whose
  # harness the claim reads again later (`Apiary.Dispatches.HarnessReads.at_claim/3`)
  # stays waiting, and the claim passes it (`skipped`).
  defp pick(_key, _pool, _through, _now, _default, 0, ended, _skipped), do: {:none, ended}

  defp pick(key, pool, through, now, default, max, ended, skipped) do
    stopped = Apiary.Connections.stopped_in_claim()

    waiting =
      waiting_query(key, fit(pool, default), now, stopped, default, through.prebuild_image)

    query = without_stopped(waiting, stopped)

    case Repo.one(from r in query, where: r.id not in ^skipped) do
      nil ->
        {:none, ended}

      %DispatchRun{} = run ->
        pick_run(key, pool, through, now, {run, default, max, ended, skipped})
    end
  end

  # Leaves out each run whose choice's provider, the first of its `model_provider_ids`,
  # is in `stopped`: the providers whose settings check stopped earlier in this claim
  # (`Apiary.Connections.stopped_in_claim/0`). Those runs take none of the claim's 100
  # tries. `waiting_query/5` leaves out runs whose other providers all count as cooling.
  defp without_stopped(query, []), do: query

  defp without_stopped(query, stopped) do
    from [run: r] in query,
      where:
        fragment(
          "coalesce((?)[1] <> ALL(?), true)",
          r.model_provider_ids,
          type(^stopped, {:array, Ecto.UUID})
        )
  end

  # The claim takes the places the run writes (`Apiary.Dispatches.WritePlace.take/1`), so
  # that one run at a time writes a place. `:busy` when another claim or another active run
  # holds one: the run stays waiting and the claim passes it. Two claims of different pools
  # may pick runs that share a place at once; the lock keeps the second from taking its
  # run. Once the claim commits, the claimed run's state, `claimed` and then `handed_over`
  # until the run ends, keeps the places' other runs waiting.
  # The order on a place (`WritePlace.order/1`) is read once a claim try for each
  # workspace, and kept in `through`.
  defp pick_run(key, pool, through, now, {run, default, max, ended, skipped} = picked) do
    orders = Map.get(through, :place_orders, %{})

    {order, through} =
      case Map.fetch(orders, run.workspace_id) do
        {:ok, order} ->
          {order, through}

        :error ->
          order = WritePlace.order(run.workspace_id)
          {order, Map.put(through, :place_orders, Map.put(orders, run.workspace_id, order))}
      end

    case WritePlace.take(run, order) do
      :ok -> pick_taken(key, pool, through, now, picked)
      :busy -> pick(key, pool, through, now, default, max - 1, ended, [run.id | skipped])
    end
  end

  # The order on the place that `through` keeps, without `run`, which the claim ended.
  defp forget(through, %DispatchRun{workspace_id: workspace_id} = run) do
    case through do
      %{place_orders: %{^workspace_id => %{waiting: waiting} = order} = orders} ->
        order = %{order | waiting: Enum.reject(waiting, &(&1.id == run.id))}
        %{through | place_orders: %{orders | workspace_id => order}}

      _other ->
        through
    end
  end

  defp pick_taken(key, pool, through, now, {run, default, max, ended, skipped}) do
    case for_run(run, default, Map.get(through, :holds_record, false), through.prebuild_image) do
      :held ->
        pick(key, pool, through, now, default, max - 1, ended, skipped)

      :skip ->
        pick(key, pool, through, now, default, max - 1, ended, [run.id | skipped])

      {:ok, for} ->
        case HarnessReads.at_claim(run, through.reads, now) do
          :wait ->
            pick(key, pool, through, now, default, max - 1, ended, [run.id | skipped])

          read ->
            run = HarnessReads.with_record(run, read, through.reads)
            register(key, pool, through, now, {run, for, read, default}, {max, ended, skipped})
        end

      {:end, cause} ->
        {1, _rows} =
          Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
            set: [state: :ended, end_cause: cause, updated_at: now]
          )

        # A stale dispatch of the run ends with it; the lapse freed its slot already.
        {_count, _rows} =
          Repo.update_all(
            from(d in Dispatch,
              where: d.dispatch_run_id == ^run.id,
              where: not is_nil(d.stale_at) and is_nil(d.ended_at)
            ),
            set: [ended_at: now, end_cause: :run_ended, updated_at: now]
          )

        _ended = Queued.ended([run.id], now)
        ended = [run.workspace_id | staged(run) ++ ended]
        pick(key, pool, forget(through, run), now, default, max - 1, ended, skipped)
    end
  end

  # The run `run` claimed for `for` with the machine type and spec of the claim answer
  # (`machine/3`, for the default type `default`), and registered with the harness `read`,
  # or, where it cannot be formed, ended and the next one looked at.
  defp register(key, pool, through, now, {run, for, read, default}, {max, ended, skipped}) do
    claimed = claim_run(key, pool, run, for, now, machine(pool, run, default))
    registering = through |> Map.put(:key, key) |> Map.put(:harness_read, read)

    case Handover.register(Map.merge(claimed, registering), now) do
      {:ok, registered} ->
        dispatch = %{
          claimed.dispatch
          | machine_lifetime_minutes: registered.machine_lifetime_minutes
        }

        {Map.merge(claimed, %{
           dispatch: dispatch,
           registered: registered.run,
           run_code: registered.run_code,
           gateway_url: registered.gateway_url,
           documents: registered.documents
         }), ended}

      {:ended, changed} ->
        through = holding(through, for)
        pick(key, pool, through, now, default, max - 1, staged(run) ++ changed ++ ended, skipped)

      {:wait, provider_ids} ->
        unclaim(claimed, provider_ids)
        through = holding(through, for)
        pick(key, pool, through, now, default, max - 1, ended, [run.id | skipped])

      {:error, :unavailable} = error ->
        error
    end
  end

  # A claim whose run was given a build and then not registered keeps the lock on that
  # build's environment record until it commits (`build/3`): it marks that in `through`,
  # so it gives no other build and locks no second record (`for_run/3`, the lock order
  # in `Apiary.Dispatches.Slots`).
  defp holding(through, %{build: _build}), do: Map.put(through, :holds_record, true)
  defp holding(through, _for), do: through

  # A run of a work item the claim ended, for the stage runner once the claim commits.
  defp staged(%DispatchRun{id: id}),
    do: if(Apiary.Stages.on?(), do: [{:stage_run, id}], else: [])

  # What the run is for: its work item, with the image kept for the target the run runs
  # in (`Apiary.Runs.Target.dispatched/1`), given to the claim as the work item's, and the CPU
  # architecture of its machine, read once with the default type `default`
  # (`Apiary.Dispatches.DispatchRun.arch/2`), or, for the run that builds that image, the
  # collection whose environment it builds, with that architecture
  # (`Apiary.Environments.claim_image/4`), and no image. A run held on a building run
  # since `waiting_query/5` read it is held again: `:held`, and it waits. A run whose
  # build another claim may be giving at that moment is `:skip`: it waits, and the claim
  # passes it. So is a run whose work item a member took meanwhile (`work_item_of/1`), and
  # a run that would build while the claim holds the record of another build,
  # `holds_record` (`holding/2`): a claim locks one environment record at most; and one
  # that would build under a claim with no `prebuild_image`, as its pool cannot
  # build: it waits for a pool that can. A run whose image serves and is a week old builds
  # it again only where it could be queued again after that build failed: not a run queued
  # again for its image, nor one that continues another, which a requeue for its image
  # would start from the beginning.
  defp for_run(%DispatchRun{} = run, default, holds_record, prebuild_image) do
    with {:ok, work_item} <- work_item_of(run) do
      work_item = Apiary.Stages.at_row(work_item)
      arch = DispatchRun.arch(run, default)
      target = Target.dispatched(run.id)
      at_target = %{work_item | target_system: target[:system], target_path: target[:path]}

      may_build = not holds_record and is_binary(prebuild_image)
      renews = not run.image_requeue and is_nil(run.continues_id)

      case Environments.claim_image(arch, at_target, may_build, prebuild_image, renews) do
        {:ok, image} ->
          {:ok, %{work_item: work_item, image: image}}

        :skip ->
          :skip

        {:build, collection} ->
          {:ok, %{work_item: work_item, image: nil, build: {collection, arch, prebuild_image}}}

        :held ->
          :held
      end
    end
  end

  # The run's work item when it is live, in the run's workspace, and its connection has
  # not ended; else the cause the run ends for: `undone` for a work item undone, `closed`
  # for any other (closed, its connection ended, moved to another workspace,
  # or gone). Read without a lock: the run is locked, so an undo waits for the claim and
  # is then refused; a close that commits meanwhile finds the run claimed. `:skip` when a
  # member took the work item since `waiting_query/5` read it: the take locks the run's row
  # too, so it either finds the run claimed or is seen here.
  #
  # A test work item has no connection to check (`WorkItem.test_changeset/2`): only one
  # with `test` set and no `connection_id` skips that check, and the database holds both
  # together (`work_items_test_check`). Every other work item keeps it.
  defp work_item_of(%DispatchRun{work_item_id: work_item_id, workspace_id: workspace_id}) do
    found =
      Repo.one(
        from w in WorkItem,
          left_join: c in Connection,
          on: c.id == w.connection_id,
          where: w.id == ^work_item_id,
          select: {w, c.state}
      )

    case found do
      {%WorkItem{state: :exploring, workspace_id: ^workspace_id, member_id: id}, _connection}
      when is_binary(id) ->
        :skip

      {%WorkItem{state: :exploring, workspace_id: ^workspace_id} = work_item, connection}
      when connection in [:pending, :connected] ->
        {:ok, work_item}

      {%WorkItem{
         state: :exploring,
         workspace_id: ^workspace_id,
         test: true,
         connection_id: nil
       } = work_item, nil} ->
        {:ok, work_item}

      {%WorkItem{state: :undone}, _connection} ->
        {:end, :undone}

      _ended_moved_or_gone ->
        {:end, :closed}
    end
  end

  # The claim of `claimed` taken back, in the claim's transaction, for a run its handover
  # leaves waiting (`Apiary.Dispatches.Handover.register/2`, `{:wait, provider_ids}`): the
  # dispatch the claim inserted goes, and the run of the queue waits again, as it was,
  # with its `updated_at` from before the claim, now for `provider_ids`, the providers the
  # claim found with every key in cooldown, so the claim's filter passes it
  # (`Apiary.ModelKeys.claimable/1`) until one of their keys is free; or with the
  # `model_provider_ids` it had, for a run whose provider's settings check ran out of
  # time or crashed, which the next claim tries again.
  defp unclaim(
         %{dispatch: %Dispatch{id: dispatch_id}, run: %DispatchRun{id: run_id} = run},
         provider_ids
       ) do
    {1, _rows} = Repo.delete_all(from d in Dispatch, where: d.id == ^dispatch_id)

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run_id and r.state == :claimed),
        set: [state: :waiting, model_provider_ids: provider_ids, updated_at: run.updated_at]
      )

    :ok
  end

  # The run claimed, with the build of its target's environment image where `for` has
  # one, and none where it has none, whatever an earlier claim of it gave it
  # (`Apiary.Dispatches.DispatchRun.builds?/1`).
  defp claim_run(key, pool, run, for, now, machine) do
    build = build(Map.get(for, :build), pool, now)

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [state: :claimed, updated_at: now] ++ build
      )

    run = struct(run, build)

    dispatch =
      %Dispatch{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        machine_type: machine && machine.key,
        machine_spec: machine && machine.spec
      }
      |> Dispatch.claim_changeset(%{
        dispatch_run_id: run.id,
        pool_id: key.node_id,
        access_key_id: key.id,
        claimed_at: now,
        lease_until: lease_until(now)
      })
      |> PublicId.Insert.insert!()

    Map.merge(
      %{dispatch: dispatch, run: %{run | state: :claimed}, work_item: nil, collection: nil},
      for |> Map.delete(:build) |> Map.put(:pool, pool)
    )
  end

  # The build of `collection` for the CPU architecture `arch`, by `pool`, under the
  # claim's prebuild image `prebuild_image`. Its record is made where there is none, so
  # the run's end can record a failure on it (`Apiary.Environments.make_record/2`).
  defp build({%Collection{} = collection, arch, prebuild_image}, pool, now) do
    :ok = Environments.make_record(collection, arch)

    [
      source_collection_id: collection.id,
      pool_id: pool.id,
      environment_ref: collection.environment_ref,
      environment_ref_at: now,
      environment_arch: arch,
      environment_prebuild_image: prebuild_image,
      build_over_at: nil
    ]
  end

  defp build(nil, _pool, _now), do: no_build()

  # no_build/0 is the fields of a run of the queue that builds no image, as a claim writes
  # them: an earlier claim of the run may have left a build on it.
  @doc false
  @spec no_build() :: keyword
  def no_build,
    do: [
      source_collection_id: nil,
      pool_id: nil,
      environment_ref: nil,
      environment_ref_at: nil,
      environment_arch: nil,
      environment_prebuild_image: nil,
      build_over_at: nil
    ]

  # fit/2 is the condition, on a run of the queue bound `:run`, that the pool `pool` may
  # take it by its machine type, given the default type `default`, nil for none: for a pool
  # with offers, that one of them fits the run's spec, or the default's for a run with no
  # spec (`Apiary.MachineTypes.fits?/2`); for a pool with none, that the run has no spec,
  # was queued on the type that was the default then, or is of the default type.
  defp fit(%Node{offers: offers}, default) when is_list(offers) do
    spec = default && MachineTypes.spec(default)

    dynamic(
      [run: r],
      fragment(
        """
        EXISTS (SELECT 1 FROM jsonb_to_recordset(?::jsonb)
          AS o(vcpus bigint, memory_mib bigint, disk_gib bigint, arch text, virtualization boolean),
          LATERAL (SELECT COALESCE(?, ?::jsonb) AS s) AS t
        WHERE o.vcpus >= (t.s->>'vcpus')::bigint AND o.memory_mib >= (t.s->>'memory_mib')::bigint
          AND o.disk_gib >= (t.s->>'disk_gib')::bigint AND o.arch = t.s->>'arch'
          AND (o.virtualization OR NOT (t.s->>'virtualization')::boolean))
        """,
        ^offers,
        r.machine_spec,
        ^spec
      )
    )
  end

  defp fit(%Node{}, nil),
    do: dynamic([run: r], is_nil(r.machine_spec) or r.machine_type_was_default)

  defp fit(%Node{}, %{key: key}),
    do:
      dynamic(
        [run: r],
        is_nil(r.machine_spec) or r.machine_type_was_default or r.machine_type == ^key
      )

  # The machine type and spec of the claim answer: for a pool with offers, the run's, or
  # the default's for a run with no spec; nil for a pool with none.
  defp machine(%Node{offers: offers}, %DispatchRun{machine_spec: %{} = spec} = run, _default)
       when is_list(offers),
       do: %{key: run.machine_type, spec: spec}

  defp machine(%Node{offers: offers}, %DispatchRun{}, %{} = default) when is_list(offers),
    do: %{key: default.key, spec: MachineTypes.spec(default)}

  defp machine(%Node{}, %DispatchRun{}, _default), do: nil

  # The pool's held slots and its live runs that were not dispatched, against its limit;
  # a pool without one takes any.
  defp below_limit(%Node{instance_limit: nil}, _now), do: :ok

  defp below_limit(%Node{instance_limit: limit} = pool, now) do
    if Nodes.instances_in_use(pool, now) < limit, do: :ok, else: :at_limit
  end

  # waiting_query/5 is the query of the oldest waiting run the pool of `key` may take at
  # `now`, the queue's clock when not given, locked `FOR UPDATE SKIP LOCKED`, of the runs
  # that pass `fit`, a condition on a run bound `:run`, by its machine type (`fit/2`), any
  # run when not given. A run held on a run that builds its target's image for the CPU
  # architecture of its machine, with `default` the default machine type, read when not
  # given (`Apiary.Environments.held/2`), is left waiting, and so is a run while every key
  # of each of its model providers is in cooldown at `now`, the providers `except` counted
  # as cooling (`keys_free/2`), and so is a run that a red base holds
  # (`Apiary.Facts.Base.held/0`), and a run whose work item a member has
  # (`with_member/0`). A run whose place another run holds is passed after the
  # pick (`pick_run/5`).
  @doc false
  @spec waiting_query(
          AccessKey.t(),
          Ecto.Query.dynamic_expr() | true,
          DateTime.t() | nil,
          [Ecto.UUID.t()],
          MachineTypes.MachineType.t() | nil,
          String.t() | nil
        ) :: Ecto.Query.t()
  def waiting_query(
        key,
        fit \\ true,
        now \\ nil,
        except \\ [],
        default \\ MachineTypes.default_type(),
        prebuild_image \\ nil
      )

  def waiting_query(
        %AccessKey{organisation_id: organisation_id, workspace_id: workspace_id},
        fit,
        now,
        except,
        default,
        prebuild_image
      )
      when is_binary(workspace_id) do
    query =
      from r in DispatchRun,
        as: :run,
        where: r.organisation_id == ^organisation_id and r.workspace_id == ^workspace_id,
        where: fragment("? = 'waiting'", r.state),
        where: ^fitting(fit),
        where: ^keys_free(now, except),
        where: is_nil(r.waits_for_variables),
        where: not exists(with_member()),
        where: not exists(walk_unresolved()),
        where: ^Base.not_held(),
        order_by: [asc: r.queued_at, asc: r.id],
        limit: 1,
        lock: "FOR UPDATE SKIP LOCKED"

    if Environments.holds?(workspace_id),
      do:
        from(r in query,
          where: not exists(Environments.held(default_arch(default), prebuild_image))
        ),
      else: query
  end

  # The instance's pool takes the oldest waiting run of any workspace with no pool in use,
  # across organisations, each in a place in use (`in_use_place/0`). A workspace whose pool never enrolled has a pool in use: its runs
  # wait for that pool.
  def waiting_query(%AccessKey{workspace_id: nil}, fit, now, except, default, prebuild_image) do
    takes =
      dynamic(
        [run: _r],
        ^no_pool_in_use() and
          not exists(Environments.held(default_arch(default), prebuild_image))
      )

    from r in DispatchRun,
      as: :run,
      where: fragment("? = 'waiting'", r.state),
      where: ^takes,
      where: ^fitting(fit),
      where: ^keys_free(now, except),
      where: is_nil(r.waits_for_variables),
      where: ^in_use_place(),
      where: not exists(with_member()),
      where: not exists(walk_unresolved()),
      where: ^Base.not_held(),
      order_by: [asc: r.queued_at, asc: r.id],
      limit: 1,
      lock: "FOR UPDATE SKIP LOCKED"
  end

  defp default_arch(default), do: DispatchRun.arch(%{machine_spec: nil}, default)

  defp fitting(true), do: dynamic([run: _r], true)
  defp fitting(fit), do: fit

  # The condition, on a run of the queue bound `:run`, that not every key of each of its
  # model providers is in cooldown at `now` (`Apiary.ModelKeys.claimable/2`), the
  # providers `except` counted as cooling, while runs are given model keys
  # (`Apiary.Runs.ProviderCredential.applies?/0`); and, whatever the features, that its
  # report window has ended (`report_waited/1`).
  defp keys_free(now, except) do
    now = now || now()

    if ProviderCredential.applies?(),
      do: dynamic([run: _r], ^ModelKeys.claimable(now, except: except) and ^report_waited(now)),
      else: report_waited(now)
  end

  # The condition, on a run of the queue bound `:run`, that it has no report window, or
  # that its window has ended at `now`: `report_wait_until` is null or not after `now`
  # (`requeue_for_pause/3`). The wait is about the paused run's report, not its keys.
  #
  # The report's arrival ends the wait early too: the run it continues (`continues_id`) has
  # a copy of a key that a report marked in this pause's window
  # (`model_key_copies.marked_at`, set by `Apiary.ModelKeys.reject/3`, not before the
  # window opened, 60 seconds before `report_wait_until`), and the key still needs a new
  # value (`Apiary.ModelKeys.Rejection`, whose `value_set_at` is the value's). A mark from
  # an earlier pause of the run does not count. The run then starts on the next key at
  # once, as the claim skips a key in that state.
  #
  # shortcut: the rejection condition is written in SQL again, as in
  # `Apiary.ModelKeys.claimable/2`, and a sign-in key that the report lists while its
  # renewal is pending is not marked, so the wait for it runs the 60 seconds. The tests of
  # `Apiary.Dispatches.SharedProvidersTest` give both the same rejections; replace the
  # copies with one shared fragment when a third place needs the condition.
  defp report_waited(now) do
    dynamic(
      [run: r],
      is_nil(r.report_wait_until) or r.report_wait_until <= ^now or
        fragment(
          """
          EXISTS (SELECT 1 FROM runs paused
            JOIN model_key_copies c ON c.run_id = paused.id
            JOIN secret_values v ON v.id = c.secret_value_id
            JOIN model_key_rejections j ON j.secret_value_id = v.id
              AND j.value_set_at IS NOT DISTINCT FROM v.value_set_at
            WHERE paused.dispatch_run_id = ?
              AND c.marked_at >= ? - (?::integer * interval '1 second'))
          """,
          r.continues_id,
          r.report_wait_until,
          ^Apiary.ModelKeys.Report.after_exit_seconds()
        )
    )
  end

  # The harness walk of a run bound `:run` that has not resolved: pending, or failed, which
  # ends the run in the transaction that writes it (`Apiary.Harnesses.WalkJob`).
  defp walk_unresolved do
    from h in RunHarness,
      where: h.dispatch_run_id == parent_as(:run).id and h.state != :resolved,
      select: 1
  end

  # The work item of the run of the queue bound `:run`, while a member has it
  # (`Apiary.WorkItems.WorkItem.with_member/0`).
  defp with_member do
    from w in WorkItem.with_member(),
      where: w.id == parent_as(:run).work_item_id,
      select: 1
  end

  # no_pool_in_use/0 is the condition, on a row bound `:run` with a `workspace_id`, a run
  # of the queue or a collection, that its workspace has no node pool in use: none that
  # is not deleted, enrolled or not. The instance's pool serves such a workspace.
  @doc false
  @spec no_pool_in_use() :: Ecto.Query.dynamic_expr()
  def no_pool_in_use do
    pool_in_use =
      from n in Node,
        where: n.workspace_id == parent_as(:run).workspace_id,
        where: n.kind == :pool and is_nil(n.deleted_at),
        select: 1

    dynamic([run: _r], not exists(pool_in_use))
  end

  # in_use_place/0 is the condition, on a row bound `:run` with a `workspace_id` and an
  # `organisation_id`, a run of the queue or a collection, that its workspace and its
  # organisation are in use: neither marked for deletion, nor the organisation out of use
  # (`Apiary.AccessKeys.place_in_use?/2`). A workspace pool's key is held to its place
  # when it is verified; the instance's pool's key has no place, so its claim holds each
  # run to the run's.
  @doc false
  @spec in_use_place() :: Ecto.Query.dynamic_expr()
  def in_use_place do
    in_use =
      from(w in Workspace,
        join: o in Organisation,
        as: :organisation,
        on: o.id == w.organisation_id,
        where: w.id == parent_as(:run).workspace_id,
        where: o.id == parent_as(:run).organisation_id,
        where: is_nil(w.deletion_marked_at) and is_nil(o.deletion_marked_at),
        select: 1
      )
      |> Apiary.Edition.active_organisations(:organisation)

    dynamic([run: _r], exists(in_use))
  end

  ## The starter on a dispatch

  # dispatched/3 records that the starter started the job for the dispatch `dispatch_id`
  # (`Apiary.Dispatches.Handover.dispatched/3`).
  @doc false
  @spec dispatched(AccessKey.t(), term, %{
          :external => map | nil,
          optional(:machine_type) => String.t() | nil
        }) ::
          :ok | {:error, Handover.refusal()}
  def dispatched(%AccessKey{} = access_key, dispatch_id, meta),
    do: Handover.dispatched(access_key, dispatch_id, meta)

  # release/3 gives back the run of the dispatch `dispatch_id`, with the starter's reason
  # (`Apiary.Dispatches.Release.release/3`).
  @doc false
  @spec release(AccessKey.t(), term, Release.release()) :: :ok | {:error, Release.refusal()}
  def release(%AccessKey{} = access_key, dispatch_id, meta),
    do: Release.release(access_key, dispatch_id, meta)

  # upload_machine_log/3 stores the machine log of the dispatch `dispatch_id`, once
  # (`Apiary.Dispatches.MachineLogs.upload/3`).
  @doc false
  @spec upload_machine_log(AccessKey.t(), term, MachineLogs.upload()) ::
          :ok | {:error, MachineLogs.refusal()}
  def upload_machine_log(%AccessKey{} = access_key, dispatch_id, meta),
    do: MachineLogs.upload(access_key, dispatch_id, meta)

  # machine_log/2 is the machine log of the dispatch `dispatch_id`, for an instance admin
  # alone (`Apiary.Dispatches.MachineLogs.machine_log/2`).
  @doc false
  @spec machine_log(Scope.t() | nil, term) ::
          {:ok, MachineLogs.machine_log()} | {:error, :forbidden | :not_found | :unreadable}
  def machine_log(scope, dispatch_id), do: MachineLogs.machine_log(scope, dispatch_id)

  # report_machine_end/3 keeps the state the starter reports for the machine of the
  # dispatch `dispatch_id` (`Apiary.Dispatches.MachineEnds.report/3`).
  @doc false
  @spec report_machine_end(AccessKey.t(), term, MachineEnds.report()) ::
          :ok | {:error, MachineEnds.refusal()}
  def report_machine_end(%AccessKey{} = access_key, dispatch_id, meta),
    do: MachineEnds.report(access_key, dispatch_id, meta)

  ## The end of a run handed over

  # backstop_seconds/1 is the seconds after its attach by which a run whose first session
  # has the time limit `minutes` has its exit, or is lost
  # (`Apiary.Dispatches.RunEnd.backstop_seconds/1`): 87,300 for a run with no time limit
  # (nil).
  @doc false
  @spec backstop_seconds(pos_integer | nil) :: pos_integer
  def backstop_seconds(minutes), do: RunEnd.backstop_seconds(minutes)

  ## The sweep

  # sweep/1 frees what is due at `now` on every pool and tells what changed: the ids of
  # the workspaces.
  @doc false
  @spec sweep(DateTime.t()) :: [Ecto.UUID.t() | Settle.told()]
  def sweep(%DateTime{} = now) do
    {:ok, freed} = Repo.transact(fn -> {:ok, Slots.free(:all, now)} end)
    changed = Enum.uniq(freed)
    broadcast(changed)
    changed
  end

  ## The wake

  # subscribe/1 listens for the changes of the queue and the slots of `workspace_id`, or,
  # with `:instance`, of every workspace.
  @doc false
  @spec subscribe(Ecto.UUID.t() | :instance) :: :ok | {:error, term}
  def subscribe(workspace_id) when is_binary(workspace_id) or workspace_id == :instance,
    do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(workspace_id))

  # unsubscribe/1 stops listening on `workspace_id`, or on `:instance`.
  @doc false
  @spec unsubscribe(Ecto.UUID.t() | :instance) :: :ok
  def unsubscribe(workspace_id) when is_binary(workspace_id) or workspace_id == :instance,
    do: Phoenix.PubSub.unsubscribe(Apiary.PubSub, topic(workspace_id))

  # broadcast/1 tells each workspace whose id `told` holds that its queue or its slots
  # changed, on its topic and on the topic of its touched runs, and the instance's topic
  # once when `told` has any workspace id, and each
  # work item `told` names as `{:work_item, workspace_id, public_id}`, whose run settled
  # (`Apiary.Dispatches.Settle`), that it changed, on the topic of the work items of its
  # workspace (`Apiary.WorkItems.topic/1`): `{:work_items_changed, ids}`, public ids
  # only, one message per workspace.
  @doc false
  @spec broadcast([Ecto.UUID.t() | Settle.told()]) :: :ok
  def broadcast(told) when is_list(told) do
    {work_items, workspace_ids} = told |> Enum.uniq() |> Enum.split_with(&is_tuple/1)

    # With the workflow model, a work item that changed may have changed its stage
    # (`Apiary.Stages`): it is told so too, on its stage's topic (`Apiary.Stages.topic/1`).
    if Apiary.Stages.on?() do
      for {:work_item, _workspace_id, public_id} <- work_items,
          do: Apiary.Stages.tell_stage(public_id)
    end

    for workspace_id <- workspace_ids,
        do: Phoenix.PubSub.broadcast(Apiary.PubSub, topic(workspace_id), {__MODULE__, :changed})

    # A queued run is a run record too (`Apiary.Dispatches.Queued`): the workspace's count
    # of alive runs is counted again (`Apiary.Runs.touched_topic/1`).
    for workspace_id <- workspace_ids,
        do:
          Phoenix.PubSub.broadcast(
            Apiary.PubSub,
            Apiary.Runs.touched_topic(workspace_id),
            {:runs_touched, workspace_id}
          )

    if workspace_ids != [],
      do: Phoenix.PubSub.broadcast(Apiary.PubSub, topic(:instance), {__MODULE__, :changed})

    for {workspace_id, ids} <-
          Enum.group_by(work_items, &elem(&1, 1), &elem(&1, 2)) do
      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        Apiary.WorkItems.topic(workspace_id),
        {:work_items_changed, ids}
      )
    end

    :ok
  end

  defp topic(:instance), do: "dispatches:instance"
  defp topic(workspace_id), do: "dispatches:" <> workspace_id

  defp in_transaction!(what) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Apiary.Dispatches.#{what} runs inside the caller's transaction")
  end
end

defmodule Apiary.Dispatches.Slots do
  @moduledoc false

  # The slots of a node pool's instance limit its claims take (the provisioner contract's
  # `claim.schema.json`): each dispatch takes one at its claim. A pool's limit counts the
  # machines that may exist, so a dispatch for which a machine was made holds its slot
  # until the starter reports that machine `gone` (`Apiary.Dispatches.MachineEnds`).
  # A dispatch holds its slot while `slot_freed_at` is nil. Every free here sets it only
  # where it is nil, so a second free while the slot is freed changes nothing;
  # `hold_again/2` sets it back to nil, and the next free writes the time of that free.
  #
  # **The rule, in one place: `due/2`.** A held slot is due to be freed once its dispatch
  # is done, ended or stale, and no machine is left for it: none was made, or the starter
  # reported it `gone`. A machine was made for a dispatch when its `dispatched` came
  # (`dispatched_at`), it was handed over (`handed_over_at`, also at a redemption of its
  # run code), the starter reported its machine's end (`machine_end_state`), or a machine
  # showed up too late (`late_machine_at`, `late_machine/2`); and for a stale dispatch
  # whose slot is held, as only `hold_again/2` holds a stale dispatch's slot. A `gone`
  # with no report and no `dispatched` before it frees the slot as any `gone` does. Every
  # path that ends a dispatch frees through `due/2`: its release (`free_slot/2`,
  # `Apiary.Dispatches.Release`), its end before its handover because its work item was
  # closed or undone or its run could not be formed, and its run's end, the lost-run check
  # and a machine stopped among them (`free/3`, through `free_due/2`). So does a report of
  # `gone` (`free_slot/2`). A slot not due waits for that report.
  #
  # **The safety net.** A dispatch done or handed over whose slot is still held has it
  # freed once the latest of its `dispatched_at`, its `handed_over_at` (a redemption of
  # its run code hands it over with no `dispatched`), its `machine_end_at` (its last
  # report) and its `late_machine_at` is `@net_minutes`, 60, past its machine's
  # lifetime, the claim answer's `max_lifetime_minutes`, which the dispatch keeps
  # (`machine_lifetime_minutes`); for a dispatch whose claim ended its run before
  # registering it, the only one with none (`Apiary.Dispatches.Handover.end_claimed/3`),
  # 1470 (`Apiary.Dispatches.DispatchRun.machine_lifetime_minutes/0`). A dispatch
  # with none of the four
  # counts from its `claimed_at`, which is earlier than any of them. The starter deletes
  # a machine at
  # the end of its lifetime, so a slot past the net counts a machine whose `gone` was
  # lost. The sweep, every minute (`Apiary.Dispatches.Sweep`), and every claim run the
  # net through `free/2`. A `gone` after the net is kept and frees nothing more; a
  # `deleting` or `delete_failed` after it takes the slot back, as after a lapse, until
  # the net passes again from that report's time.
  #
  # **A lapse frees at once.** The lapse of a lease before its handover frees the slot
  # and requeues the run, unless a machine for it already showed up that is not `gone`:
  # a report, or a late machine. A machine that shows up after the slot was freed, by a
  # lapse, a release, a close or an undo, takes the slot back, even past the pool's
  # limit, so the pool's further claims wait: a `dispatched` refused `lease_expired` or
  # `gone` (`Apiary.Dispatches.Handover`), a redemption of its run code refused because
  # the dispatch is stale or ended (`Apiary.Runs.RunCode`), both through
  # `late_machine/2`, or a report other than `gone` (`hold_again/2`). A `gone` that came
  # first leaves the slot freed. A close ends the run its claim registered, cancelled,
  # as a failed start leaves a run (`Apiary.Dispatches.Queued`): a redemption of its run
  # code after the close is a late machine, as after a release.
  #
  # - `held/1` counts the slots a pool's dispatches hold, read from the partial index on
  #   the held ones. `Apiary.Nodes.check_instance_limit/3` adds them to the pool's live
  #   runs that were not dispatched, and a claim counts the same (`Apiary.Dispatches`).
  # - `free/2` frees what is due at `now`, for one pool, for every pool (`:all`) or for
  #   the dispatches of some runs of the queue (`{:runs, ids}`, as an undo asks): a
  #   dispatch whose lease lapsed before its handover (`now` at or after `lease_until`,
  #   neither handed over, stale nor ended) is marked stale at `now`, its slot freed, the
  #   run registered at its claim failed, `lease_lapsed`, and out of its run of the queue
  #   (`Apiary.Dispatches.Handover.fail_start/3`), and its run, claimed, waits in its
  #   workspace's queue again with the same `run_id` and
  #   the same `queued_at`, so it takes back its place in the queue. A run that was given
  #   the build of its target's image keeps its build columns until its next claim, which
  #   writes them again (`Apiary.Dispatches`); waiting, it holds no run
  #   (`Apiary.Environments.held/1`). A dispatch that ended with its slot still held has
  #   it freed where `due/2` returns it.
  #   Whatever the state of the pool or of the key that claimed it: a deleted pool's or a
  #   revoked key's dispatch lapses at its `lease_until` as any other does. Its run then
  #   waits for the workspace's other pools.
  #   It answers the ids of the workspaces whose queue or slots changed, for the caller to
  #   tell once its transaction commits (`Apiary.Dispatches.broadcast/1`).
  # - `free_slot/2` frees one dispatch's slot where `due/2` returns it: for a release, and
  #   for a report of `gone`.
  # - `hold_again/2` takes back the slot of one dispatch for which a machine showed up,
  #   and `late_machine/2` writes when a machine showed up too late, then does the same.
  #
  # The writes for one dispatch take turns at its row: a report holds it `FOR UPDATE`
  # (`Apiary.Dispatches.MachineEnds`), and so do a `dispatched` and a release, and every
  # other write here asks its conditions again once it holds the row. A claim counts the
  # held slots under its pool's row; a slot taken back without that lock counts from the
  # next claim on.
  #
  # **Locks.** Every path that locks more than one of these takes them in this order, so
  # that no two paths wait on each other.
  #
  #   1. the collections (a listing's part, by ref, or an assign, by id,
  #      `FOR NO KEY UPDATE`; `Apiary.Adapters.Collections`, whose lock order lists what
  #      each holds before them, and the targets each makes after them; a Rebuild holds
  #      their connections `FOR SHARE`, by id, then them `FOR SHARE`, by id,
  #      `Apiary.Environments.rebuild/2`, and so do the end of a run whose image was
  #      missing, `Apiary.Environments.hold_missing/3`, and the end of a run that builds,
  #      `Apiary.Environments.hold_build/4`). A path that holds a work item after them
  #      holds it next: the end of a run that builds, its work item and the work items
  #      whose runs wait on its build, `FOR UPDATE`, by id; the end of a run whose image
  #      was missing, its work item `FOR UPDATE`. A path that writes collections holds
  #      them `FOR NO KEY UPDATE`, which the `FOR KEY SHARE` of a foreign key check on a
  #      collection never waits on; a path that deletes a collection or changes a key
  #      column of it (`id`, `public_id`, `organisation_id`, `adapter_id`) holds it
  #      `FOR UPDATE`;
  #   2. a node pool's row: a claim takes it `FOR NO KEY UPDATE` (`Apiary.Dispatches`), so
  #      a registration on the pool, which takes it `FOR UPDATE`
  #      (`Apiary.Nodes.check_instance_limit/3`), and another claim take turns with it,
  #      while the `FOR KEY SHARE` that writes take for their foreign keys to the pool
  #      never waits on it;
  #   3. the environment records, `FOR UPDATE`, by collection, then architecture, then
  #      workspace: a Rebuild locks every record of its workspace and its collections in
  #      one statement before it marks them stale (`Apiary.Environments.rebuild/2`); the
  #      end of a run that builds and the end of a run whose image was missing lock
  #      theirs, and so does the store of a build's report (`Apiary.Dispatches.Built`).
  #      A move of collections to another workspace, or to none, deletes their records
  #      of other workspaces after it holds the collections, in one statement for each
  #      workspace they move to (`Apiary.Environments.forget_moved/2`). A claim that
  #      makes a record the move is deleting waits for the move, and the move waits only
  #      on a claim that holds one of those records, which makes no other. A claim that
  #      would give a run the build first takes the build lock of its workspace, target
  #      and architecture, a transaction-level advisory lock, without waiting: where
  #      another claim holds it, the claim leaves the run waiting and passes it
  #      (`:skip`). With the lock, it reads the live builds again, in a new statement, so
  #      a build another claim committed meanwhile leaves its run waiting (`:held`,
  #      `Apiary.Environments.claim_image/3`). So a claim never waits on another for a
  #      build, whatever it does after. When it gives the build, it inserts the record of
  #      its workspace, collection and architecture where there is none
  #      (`Apiary.Environments.make_record/2`), with
  #      `ON CONFLICT DO UPDATE … WHERE`, which locks the record where there is one, and
  #      keeps both locks until it commits, whether it registers that run or not. A claim
  #      locks one record at most: once it holds one, it passes every later run that would
  #      build (`:skip`), so it never holds a record while it waits at another, as a
  #      Rebuild, which locks every record of its collections, could hold that one. It
  #      takes the record after the waiting run, as 5., out of this order. No path that
  #      holds a record then waits on that waiting run: only the end of a run that builds
  #      goes on to lock waiting runs, to end those held on its build
  #      (`Apiary.Environments.build_failed/6`), and only while that run's build is not
  #      over and its `environment_ref` is still its collection's. While so, that run is
  #      a live build of the record, so a claim of any pool of that architecture reads
  #      `:held` at its first read of the live builds and makes no record. The end of a
  #      run that builds whose exit is `environment_image_missing` also clears the
  #      environment images of that image's name on the records of its workspace
  #      (`Apiary.Environments.forget_environment_image/3`), out of this order, as the
  #      last lock of its end, after the run counter, but `FOR UPDATE SKIP LOCKED`, in one
  #      statement, so it waits on no path and no path waits on it while it waits: a
  #      record another transaction holds keeps the image until a build sent it from
  #      there ends the same way;
  #   4. the runs of the queue whose dispatch lapsed, `FOR UPDATE`, by id (`free/2`), and
  #      the runs `Apiary.Dispatches` ends for an undo or a close; a run of the queue is
  #      locked before the run registered for it (`Apiary.Dispatches.RunEnd`), as every
  #      path that locks both does. The free of such an end, of a run handed over, comes
  #      after the end has ended each of its dispatches, so it finds none lapsed;
  #   5. the waiting runs: a claim takes one `FOR UPDATE SKIP LOCKED`, which waits on
  #      none;
  #   6. the dispatches;
  #   7. the run counters (`run_counters`), by workspace, as a run's number takes them
  #      (`Apiary.Runs.Number`): last in every path but the claim, whose free takes them
  #      before the waiting run and the record (below).
  #
  # A claim (`Apiary.Dispatches`) keeps the order: the pool's row, as 2., then the
  # gateway's row `FOR SHARE`, then the free of its pool, as 4. and 6., which ends with
  # the counters of the runs it sets waiting again, as 7., then the waiting run it takes,
  # as 5., the record of a build it would give, as 3., and its
  # dispatch, inserted; then, for an explore run, the rows of the model providers its
  # choices name and of their keys' secrets, each `FOR SHARE`
  # (`Apiary.Dispatches.RunSettings`), which no path that locks anything above locks
  # after, and the run it registers (`Apiary.Dispatches.Handover.register/2`), as a run
  # of the queue is locked before the run registered for it. A `dispatched` keeps it too:
  # the free of its run, its run of the queue, then its dispatch.
  #
  # A release (`Apiary.Dispatches.Release`) keeps it as well, and holds one row before
  # the free of its run: its work item `FOR UPDATE`, as a close
  # (`Apiary.WorkItems.close_locked/3`) and `Apiary.Dispatches.queue_next/3` hold a work
  # item before its runs. Then the free of its run, its run of the queue, and its
  # dispatch. A path that locks a work item locks it before any run of the queue, with
  # one exception, the claim: its free sets a lapsed run back to waiting, the claim then
  # takes that run and writes it again, and Postgres checks the second write's foreign
  # key with a `FOR KEY SHARE` lock on the work item, taken after the claim holds the run
  # of the queue. A release that holds that work item and waits on that run can then
  # deadlock with the claim: Postgres aborts one side (40P01), the aborted side returns
  # `{:error, :unavailable}`, and the starter retries its call. The order of the queue
  # does not change. A move of the work item to another stage (`Apiary.Stages`) holds it
  # and then locks the runs of the stage it leaves `SKIP LOCKED`, so it never waits on
  # such a claim: the run that the claim holds goes on, and if it goes back to the queue,
  # `Apiary.Dispatches.end_left/2` ends it there.
  #
  # The end of a run that builds (`Apiary.Dispatches.RunEnd`), by the lost-run check or
  # by its exit, keeps it too: the connections and then the live collections of its
  # target that name an `environment_ref` `FOR SHARE`, by id, as 1. has a Rebuild hold
  # them, then its work item and the work items in Explore whose runs wait on its build
  # `FOR UPDATE`, by id, then its environment record `FOR UPDATE`, as 3. has it, then its
  # run of the queue, its registered run and its dispatches, then the free of its run,
  # which finds none lapsed; then, for a failure, the waiting runs of those work items it
  # ends `build_failed`; then, with the workflow model, the next run of its stage, whose
  # number takes the counter, as 7.; last, for an exit `environment_image_missing`, the
  # records of its workspace with that environment image's name
  # `FOR UPDATE SKIP LOCKED`, as 3. has them.
  # The record of a build's report (`Apiary.Dispatches.Built`) keeps it too: the
  # environment record `FOR UPDATE`, as 3., then the run of the queue that built it, by
  # the write of its `build_over_at`, as 4.; a refused report writes that run alone. The
  # lost-run check's retry of such a record takes the same locks. The end of a building
  # run records its stored report on the record and the run of the queue it holds, and
  # locks nothing more.
  # The end of any other run handed over, by the check or by an exit's projection, holds
  # its work item `FOR KEY SHARE` (`FOR UPDATE` with the workflow model on) in place of
  # the rows before the record, then the same.
  # The end of such a run whose exit says its image was missing first holds the
  # connections and then the collections of the records of that image `FOR SHARE`, by id,
  # as 1. has a Rebuild hold them, then its work item `FOR UPDATE`, then those records
  # `FOR UPDATE`, as 3. has them, then the same, and the next run of its take in,
  # inserted under its work item's lock, as `Apiary.Dispatches.queue_next/3` inserts one,
  # whose number takes the counter, as 7.
  #
  # **Two cycles, and their retries.** The claim takes a counter before a record, and two
  # ends take a record before a counter, so a claim and one of these ends can wait on
  # each other in one workspace, and Postgres refuses one of the two (40P01):
  #
  #   - the end of a run whose exit says its image was missing holds the records of that
  #     image, then takes the counter for the next run of its take in;
  #   - the end of a run that builds holds its environment record, then, with the
  #     workflow model, takes the counter for the next run of its stage. While its build
  #     is not over and its `environment_ref` is still its collection's, the run is a
  #     live build of the record, and no claim of any pool of that architecture makes it;
  #     once its build is over (`build_over_at`) or its collection's ref moved on, a
  #     claim may give another run the build there.
  #
  # The records an end clears an environment image on come after its counter and wait on
  # nothing, and a claim takes the build lock without waiting and locks one record at
  # most, so neither adds a cycle.
  #
  # The refused side writes nothing, as its whole transaction rolls back, and is tried
  # again. A refused claim is `{:error, :unavailable}`, which the claim's answer gives as
  # `503` `unavailable`, and its caller claims again. A refused end is logged, by the
  # exit's projection, which ends a run in a transaction of its own, or by the lost-run
  # check, and the lost-run check ends the run at its next tick, by the exit that is
  # stored, with the same locks (`Apiary.Dispatches.RunEnd.lose/3`,
  # `Apiary.Runs.Liveness`). The lost-run check runs on every instance; a configuration
  # that turns it off, as the tests do, leaves such a run handed over.
  #
  # `free/2` writes the dispatches with each write asking its conditions again, so a
  # dispatch handed over, ended or freed meanwhile is left as it is.
  #
  # `free/2` takes its lapsed dispatches in batches, `@batch` at most, by run id, each
  # batch after the last run of the one before, all in one transaction: so a later
  # batch locks its runs after an earlier one locked its runs and its dispatches. No two
  # paths wait on each other for that: it locks only the dispatches of the runs it holds;
  # and every path that locks runs
  # whose lease lapsed, another free, an undo or a close, takes them in the order of
  # their ids as well, so whichever of two waits on the other at a run holds only runs
  # of lower ids, which the other never asks for again. Every function here runs inside
  # the caller's transaction.

  import Ecto.Query, only: [from: 2]

  alias Apiary.Dispatches.{Dispatch, DispatchRun, Handover, Queued}
  alias Apiary.Repo

  # The lapsed dispatches one batch takes at most; `free/2` takes the next, after the
  # last run of the one before, while a whole one lapsed.
  @batch 500

  # The minutes past a machine's lifetime after which the safety net frees the slot of a
  # dispatch whose machine was never reported `gone` (`due/2`).
  @net_minutes 60

  # The slots the dispatches of `pool_id` hold.
  @doc false
  @spec held(Ecto.UUID.t()) :: non_neg_integer
  def held(pool_id) when is_binary(pool_id) do
    Repo.aggregate(
      from(d in Dispatch, where: d.pool_id == ^pool_id and is_nil(d.slot_freed_at)),
      :count
    )
  end

  # Frees what is due at `now` for the dispatches of `pool_id`, of every pool with `:all`,
  # or of the runs `ids` with `{:runs, ids}`, as the moduledoc says: the ids of the
  # workspaces whose queue or slots changed.
  @doc false
  @spec free(Ecto.UUID.t() | :all | {:runs, [Ecto.UUID.t()]}, DateTime.t()) :: [Ecto.UUID.t()]
  def free(pool, %DateTime{} = now)
      when is_binary(pool) or pool == :all or
             (is_tuple(pool) and tuple_size(pool) == 2 and elem(pool, 0) == :runs) do
    in_transaction!()
    {lapsed, requeued} = lapse(pool, now, nil, {[], []})
    freed = free_due(pool, now)
    # Each run that waits again is a new queued run, with the next number: its run record
    # failed in its batch (`Apiary.Dispatches.Queued`). The counters are taken last, once
    # every batch locked its runs, by workspace: no counter is held while a batch locks
    # runs of the queue, and two lapses take the counters in the same order.
    _queued = Queued.requeue!(requeued, now)
    Enum.uniq(lapsed ++ freed)
  end

  # Frees the slot of `dispatch` at `now`, once, where `due/2` returns it: `true` when
  # this call freed it, `false` when it was freed before or is not due.
  @doc false
  @spec free_slot(Dispatch.t(), DateTime.t()) :: boolean
  def free_slot(%Dispatch{id: id}, %DateTime{} = now) when is_binary(id) do
    in_transaction!()

    {count, _rows} =
      Repo.update_all(
        due(from(d in Dispatch, where: d.id == ^id), now),
        set: [slot_freed_at: now, updated_at: now]
      )

    count == 1
  end

  # Takes back, at `now`, the freed slot of `dispatch`, for which a machine showed up
  # after its slot was freed: a late machine or a report other than `gone`, written
  # before this call. Nothing changes for a dispatch whose machine was reported `gone`,
  # or for one with no sign of a machine, which a later `due/2` would free again. `true`
  # when this call took the slot back.
  @doc false
  @spec hold_again(Dispatch.t(), DateTime.t()) :: boolean
  def hold_again(%Dispatch{id: id}, %DateTime{} = now) when is_binary(id) do
    in_transaction!()

    from(d in Dispatch,
      where: d.id == ^id,
      where:
        not is_nil(d.stale_at) or not is_nil(d.machine_end_state) or
          not is_nil(d.late_machine_at)
    )
    |> take_back(now)
    |> Kernel.==(1)
  end

  # Writes that a machine showed up at `now` for `dispatch`, which takes none any more: a
  # `dispatched` refused, or a redemption of its run code refused because the dispatch is
  # stale or ended. `late_machine_at` keeps the latest time, and the slot is taken back
  # (`hold_again/2`). Under the lock the caller holds on the dispatch's row.
  @doc false
  @spec late_machine(Dispatch.t(), DateTime.t()) :: boolean
  def late_machine(%Dispatch{id: id} = dispatch, %DateTime{} = now) when is_binary(id) do
    in_transaction!()

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^id),
        set: [late_machine_at: now, updated_at: now]
      )

    hold_again(dispatch, now)
  end

  # The held slots of `query` due to be freed at `now`: the rule of the moduledoc. A
  # dispatch done, ended or stale, with no machine left: none was made, or it was reported
  # `gone`. Or the safety net: a dispatch done or handed over whose last sign of a
  # machine is older than the machine's lifetime and `@net_minutes`: the lifetime the
  # dispatch keeps, else a run's, only for a dispatch whose claim ended its run before
  # registering it (`Apiary.Dispatches.Handover.end_claimed/3`).
  defp due(query, now) do
    other_cutoff = cutoff(now, DispatchRun.machine_lifetime_minutes())

    from d in query,
      where: is_nil(d.slot_freed_at),
      where:
        ((not is_nil(d.ended_at) or not is_nil(d.stale_at)) and
           (fragment("? = 'gone'", d.machine_end_state) or
              (is_nil(d.dispatched_at) and is_nil(d.handed_over_at) and
                 is_nil(d.machine_end_state) and is_nil(d.late_machine_at) and
                 is_nil(d.stale_at)))) or
          ((not is_nil(d.ended_at) or not is_nil(d.stale_at) or not is_nil(d.handed_over_at)) and
             fragment(
               """
               GREATEST(?, ?, ?, ?, ?) <= COALESCE(? - make_interval(mins => ? + ?), ?)
               """,
               d.dispatched_at,
               d.handed_over_at,
               d.machine_end_at,
               d.late_machine_at,
               d.claimed_at,
               type(^now, :utc_datetime_usec),
               d.machine_lifetime_minutes,
               ^@net_minutes,
               type(^other_cutoff, :utc_datetime_usec)
             ))
  end

  # The time at or before which the last sign of a machine whose lifetime is `minutes` is
  # past that lifetime and `@net_minutes`, at `now`.
  defp cutoff(now, minutes), do: DateTime.add(now, -(minutes + @net_minutes) * 60, :second)

  # The freed slots of `query` held again at `now`, unless their machine was reported
  # `gone`: how many.
  defp take_back(query, now) do
    {count, _rows} =
      Repo.update_all(
        from(d in query,
          where: not is_nil(d.slot_freed_at),
          where: is_nil(d.machine_end_state) or fragment("? <> 'gone'", d.machine_end_state)
        ),
        set: [slot_freed_at: nil, updated_at: now]
      )

    count
  end

  # One batch of the lapsed dispatches, by run id, after the run `after_id`, then the
  # next, while a whole one lapsed: the runs, then their dispatches (the moduledoc).
  defp lapse(pool, now, after_id, {workspaces, requeued}) do
    candidates =
      pool
      |> candidates(now)
      |> after_run(after_id)
      |> Repo.all()

    case candidates do
      [] ->
        {workspaces, requeued}

      run_ids ->
        runs =
          Repo.all(
            from r in DispatchRun,
              where: r.id in ^run_ids,
              order_by: r.id,
              lock: "FOR UPDATE"
          )

        {_count, stale} =
          Repo.update_all(
            from(d in lapsed(pool, now),
              where: d.dispatch_run_id in ^run_ids,
              select: {d.dispatch_run_id, d.workspace_id, d.id}
            ),
            set: [stale_at: now, slot_freed_at: now, updated_at: now]
          )

        # A dispatch whose machine already showed up, reported and not `gone` or late,
        # keeps its slot: its run waits again all the same.
        _held =
          from(d in Dispatch,
            where: d.id in ^Enum.map(stale, &elem(&1, 2)),
            where: not is_nil(d.machine_end_state) or not is_nil(d.late_machine_at)
          )
          |> take_back(now)

        stale_dispatches = Map.new(stale, fn {run_id, _workspace_id, id} -> {run_id, id} end)
        stale_workspaces = Enum.map(stale, &elem(&1, 1))

        claimed =
          Enum.filter(runs, &(Map.has_key?(stale_dispatches, &1.id) and &1.state == :claimed))

        # The runs registered at their claims fail, `lease_lapsed`, and leave their runs
        # of the queue.
        _failed =
          claimed
          |> Enum.map(&{&1.id, Map.fetch!(stale_dispatches, &1.id)})
          |> Handover.fail_start("lease_lapsed", now)

        {_count, _rows} =
          Repo.update_all(
            from(r in DispatchRun,
              where: r.id in ^Enum.map(claimed, & &1.id),
              where: fragment("? = 'claimed'", r.state)
            ),
            set: [state: :waiting, updated_at: now]
          )

        _left = claimed |> Enum.map(& &1.id) |> Apiary.Dispatches.end_left(now)

        # The runs that wait again get their new records after the last batch (`free/2`).
        requeued = Enum.map(claimed, & &1.id) ++ requeued
        workspaces = Enum.uniq(stale_workspaces ++ workspaces)

        # Another batch, after the last run of this one, while a whole one lapsed.
        if length(candidates) == @batch,
          do: lapse(pool, now, List.last(run_ids), {workspaces, requeued}),
          else: {workspaces, requeued}
    end
  end

  # The runs of the next batch, `@batch` at most, by id, of the lapsed dispatches of
  # `pool`.
  defp candidates(pool, now) do
    from d in lapsed(pool, now),
      order_by: d.dispatch_run_id,
      limit: @batch,
      select: d.dispatch_run_id
  end

  defp after_run(query, nil), do: query
  defp after_run(query, run_id), do: from([d] in query, where: d.dispatch_run_id > ^run_id)

  # The dispatches whose lease lapsed before their handover at `now`, with their slot
  # held: neither handed over, stale nor ended.
  defp lapsed(pool, now) do
    from(d in Dispatch,
      where: is_nil(d.slot_freed_at) and is_nil(d.handed_over_at),
      where: is_nil(d.stale_at) and is_nil(d.ended_at),
      where: d.lease_until <= ^now
    )
    |> of_pool(pool)
  end

  # The held slots of `pool`'s dispatches that `due/2` returns, freed at `now`: the
  # ids of their workspaces.
  defp free_due(pool, now) do
    {_count, rows} =
      Repo.update_all(
        from(d in Dispatch, select: d.workspace_id)
        |> of_pool(pool)
        |> due(now),
        set: [slot_freed_at: now, updated_at: now]
      )

    Enum.uniq(rows)
  end

  defp of_pool(query, :all), do: query

  defp of_pool(query, {:runs, run_ids}) when is_list(run_ids),
    do: from(d in query, where: d.dispatch_run_id in ^run_ids)

  defp of_pool(query, pool_id), do: from(d in query, where: d.pool_id == ^pool_id)

  defp in_transaction! do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "the slots of a pool are freed inside the caller's transaction")
  end
end

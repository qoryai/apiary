defmodule Apiary.Dispatches.RunEndTest do
  # The end of a run a workspace's queue handed over (`Apiary.Dispatches.RunEnd`): by its
  # exit, whatever its state, or by the lost-run check, at its gateway's `attach_by`, at its
  # backstop, or after 600 s without a heartbeat. Each ends the run of the queue and its
  # dispatch once and frees the slot once; the first end decides the cause. The pool's
  # outcome is refused, not found, and ends nothing. Runs that were not handed over keep
  # the lost-run check as it was.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.{Dispatch, DispatchRun, RunEnd, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Runs.{Attach, Event, Fold, Liveness, Outcome, Projector, Run}

  @moduletag needs: :factory

  @image "registry.example.com:5000/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16)

  setup do
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{scope: scope, pool: pool, key: key}
  end

  defp handed_over!(ctx, attrs \\ %{}), do: handed_over_fixture(ctx.scope, ctx.key, attrs)

  defp queue_run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)
  defp dispatch!(%Dispatch{id: id}), do: Repo.get!(Dispatch, id)
  defp run!(%Run{id: id}), do: Repo.get!(Run, id)
  defp record!(%Record{id: id}), do: Repo.get!(Record, id)

  # The last good build, as the setup kept it.
  defp assert_build_kept(%{record: record}) do
    kept = [:image, :size, :commit, :built_at, :reported_ref, :built_ref]
    assert Map.take(record!(record), kept) == Map.take(record, kept)
  end

  # No run of the queue builds the collection but the one handed over.
  defp assert_nothing_queued(%{collection: collection, handed: handed}) do
    assert Repo.all(
             from r in DispatchRun,
               where: r.source_collection_id == ^collection.id,
               select: r.id
           ) == [handed.dispatch_run.id]
  end

  # A first loss of the collection's `environment_ref`: the record has it as `lost_ref`,
  # and no run is queued: the next claim of the pool gives a waiting run of the target the
  # build again (`Apiary.Environments.build_failed/6`).
  defp assert_first_loss(%{record: record} = ctx) do
    assert %Record{lost_ref: "env-1"} = Repo.get!(Record, record.id)
    assert_nothing_queued(ctx)
  end

  # The registered run of `dispatch_run` cancelled, `released`, as a release after the
  # handover recorded it before such a release was refused `machine_exists`.
  defp released_before!(%DispatchRun{id: id}) do
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^id),
        set: [released_at: Dispatches.now(), state: "cancelled", reason: "released"]
      )
  end

  # The run of the queue and its dispatch as an end leaves them.
  # A dispatch handed over had a machine: its slot stays held after its end, until the
  # starter reports the machine gone (`Apiary.Dispatches.Slots`).
  defp assert_ended(%{dispatch_run: dispatch_run, dispatch: dispatch}, cause) do
    assert %DispatchRun{state: :ended, end_cause: ^cause} = queue_run!(dispatch_run)

    assert %Dispatch{end_cause: ^cause, ended_at: %DateTime{}, slot_freed_at: nil} =
             dispatch!(dispatch)
  end

  defp gone!(key, %{dispatch: dispatch}),
    do: :ok = Dispatches.report_machine_end(key, dispatch.public_id, %{state: :gone})

  defp assert_live(%{dispatch_run: dispatch_run, dispatch: dispatch}) do
    assert %DispatchRun{state: :handed_over, end_cause: nil} = queue_run!(dispatch_run)
    assert %Dispatch{ended_at: nil, end_cause: nil, slot_freed_at: nil} = dispatch!(dispatch)
  end

  # The registered run heard at `at`, as its last heartbeat.
  defp beat!(%Run{id: id}, at) do
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^id), set: [last_heartbeat_at: at])

    :ok
  end

  describe "backstop_seconds/2 and lifetime_minutes/2" do
    # The seconds of sessions of `limits`: each session's setup, limit and margin.
    defp seconds(limits), do: limits |> Enum.map(&RunEnd.session_seconds/1) |> Enum.sum()

    test "a backstop is the first session's setup, limit and margin; fixed with no limit" do
      # 30 minutes of setup, the limit, and 90 minutes of margin.
      assert Dispatches.backstop_seconds("workflow", 15) == (30 + 15 + 90) * 60
      assert Dispatches.backstop_seconds("workflow", 30) == 150 * 60
      assert Dispatches.backstop_seconds("workflow", nil) == 87_300
      assert Dispatches.backstop_seconds("another_step", nil) == 87_300
      assert Dispatches.backstop_seconds(nil, nil) == 87_300
      assert RunEnd.session_seconds(90) == 210 * 60
    end

    test "a lifetime is the attach window and each session's setup, limit and margin" do
      # One session of 15 minutes: 25 + 30 + 15 + 90.
      assert RunEnd.lifetime_minutes("workflow", seconds([15])) == 160
      # Seven sessions of 390 minutes in all, 30 then three rounds of 90 and 30:
      # 25 + 7 × 30 + 390 + 7 × 90.
      assert RunEnd.lifetime_minutes("workflow", seconds([30, 90, 30, 90, 30, 90, 30])) == 1255
    end

    test "a lifetime is at most the contract's most; a run's with no limit is fixed" do
      # 25 + 30 + 1440 + 90, and 25 + 2 × (30 + 1440 + 90).
      assert RunEnd.lifetime_minutes("workflow", seconds([1440])) == 1585
      assert RunEnd.lifetime_minutes("workflow", seconds([1440, 1440])) == 3145
      # 25 + 6 × 1560 is 9385 and 25 + 7 × 1560 is 10,945: 7 days, 10,080, at most.
      assert RunEnd.lifetime_minutes("workflow", seconds(List.duplicate(1440, 6))) == 9385
      assert RunEnd.lifetime_minutes("workflow", seconds(List.duplicate(1440, 7))) == 10_080
      # The attach window and the fixed backstop: 25 + 1455.
      assert RunEnd.lifetime_minutes("workflow", nil) == 1480
    end

    test "a run that builds has the build's 4500 s, 75 minutes, more, within the contract's most" do
      assert RunEnd.build_seconds() == 4500
      # 25 + 30 + 15 + 90 + 75, and 25 + 1455 + 75.
      assert RunEnd.lifetime_minutes("workflow", seconds([15]), true) == 235
      assert RunEnd.lifetime_minutes("workflow", nil, true) == 1555
      # 9385 + 75, and 7 days, 10,080, at most.
      assert RunEnd.lifetime_minutes("workflow", seconds(List.duplicate(1440, 6)), true) == 9460
      assert RunEnd.lifetime_minutes("workflow", seconds(List.duplicate(1440, 7)), true) == 10_080
    end

    test "a run attached at the end of the attach window, 25 minutes after its claim, keeps its whole backstop" do
      claimed_at = ~U[2026-11-27 10:00:00.000000Z]
      attached_at = DateTime.add(claimed_at, 25 * 60, :second)

      # A run that builds has the build's seconds more on both.
      for {limits, first, builds?} <- [
            {[15], 15, false},
            {[30, 90, 30], 30, false},
            {nil, nil, false},
            {[15], 15, true},
            {nil, nil, true}
          ] do
        build = if builds?, do: RunEnd.build_seconds(), else: 0
        total = Dispatches.backstop_seconds("workflow", first) + build
        backstop_at = DateTime.add(attached_at, total, :second)
        lifetime = RunEnd.lifetime_minutes("workflow", limits && seconds(limits), builds?)
        assert RunEnd.capped(backstop_at, claimed_at, lifetime) == backstop_at, inspect(limits)
      end

      # One second later, the end of the lifetime cuts the backstop of a run of one session.
      late = DateTime.add(attached_at, 1, :second)
      backstop_at = DateTime.add(late, Dispatches.backstop_seconds("workflow", 15), :second)
      lifetime = RunEnd.lifetime_minutes("workflow", seconds([15]))
      assert RunEnd.capped(backstop_at, claimed_at, lifetime) != backstop_at
    end

    test "a backstop capped at the end of the machine's lifetime from the claim" do
      claimed_at = ~U[2026-11-27 10:00:00.000000Z]
      at = ~U[2026-11-27 12:00:00.000000Z]

      # A lifetime of 145 minutes ends at 12:25, after `at`; one of 100 at 11:40, before.
      assert RunEnd.capped(at, claimed_at, 145) == at
      assert RunEnd.capped(at, claimed_at, 100) == ~U[2026-11-27 11:40:00.000000Z]
      assert RunEnd.capped(at, nil, 100) == at
    end

    test "the silence is 600 s" do
      assert RunEnd.silence_seconds() == 600
    end
  end

  describe "the backstop" do
    test "a run beating still is lost at its backstop after its attach, and its dispatch ends lost",
         ctx do
      handed = handed_over!(ctx)
      backstop_at = handed.run.backstop_at
      # The setup, the time limit of 180 minutes and the margin of its first session.
      assert DateTime.diff(backstop_at, handed.run.attached_at) == (30 + 180 + 90) * 60

      # Heard a second ago, at the backstop: nothing yet.
      Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
        set: [last_heartbeat_at: DateTime.add(backstop_at, -1, :second)]
      )

      assert Liveness.check(backstop_at) == []
      assert run!(handed.run).state == "running"
      assert_live(handed)

      # A microsecond after it: lost, however recently it beat.
      after_it = DateTime.add(backstop_at, 1, :microsecond)
      :ok = Dispatches.subscribe(ctx.scope.workspace.id)

      assert [%Run{state: "lost", lost_at: ^after_it}] = Liveness.check(after_it)
      assert_ended(handed, :lost)
      assert dispatch!(handed.dispatch).ended_at == after_it
      assert Slots.held(ctx.pool.id) == 1
      assert_received {Dispatches, :changed}

      # Its machine gone, the slot is freed.
      gone!(ctx.key, handed)
      assert %Dispatch{slot_freed_at: %DateTime{}} = dispatch!(handed.dispatch)
      assert Slots.held(ctx.pool.id) == 0
    end

    test "a second check changes nothing, and frees nothing again", ctx do
      handed = handed_over!(ctx)
      first = DateTime.add(handed.run.backstop_at, 1, :second)
      Liveness.check(first)
      before = dispatch!(handed.dispatch)

      assert Liveness.check(DateTime.add(first, 60, :second)) == []
      assert dispatch!(handed.dispatch) == before
      assert queue_run!(handed.dispatch_run).end_cause == :lost
    end

    test "no heartbeat or start that arrives after it brings the run back", ctx do
      handed = handed_over!(ctx)
      lost_at = DateTime.add(handed.run.backstop_at, 1, :second)
      Liveness.check(lost_at)

      event_fixture(handed.run, 2, "run.started", started_data(),
        time: lost_at,
        received_at: DateTime.add(lost_at, 1, :second)
      )

      event_fixture(handed.run, 3, "run.heartbeat", %{"elapsed_seconds" => 1},
        time: lost_at,
        received_at: DateTime.add(lost_at, 2, :second)
      )

      assert {:ok, %Run{state: "lost", lost_at: ^lost_at}} = Projector.project(handed.run)
      assert_ended(handed, :lost)
    end

    test "a run silent and lost before it keeps that loss; its dispatch ends at 600 s of silence",
         ctx do
      beat = DateTime.add(DateTime.utc_now(), -300)
      # Attached before its last heartbeat, so the silence counts from the heartbeat.
      handed = handed_over!(ctx, %{last_heartbeat_at: beat, attached_at: DateTime.add(beat, -60)})
      now = DateTime.utc_now()

      assert [%Run{state: "lost"}] = Liveness.check(now)
      assert_live(handed)

      later = DateTime.add(beat, 601, :second)
      assert Liveness.check(later) == []
      assert run!(handed.run).lost_at == now
      assert_ended(handed, :lost)
    end

    test "the pool's outcome after the loss is refused, not found, and changes nothing", ctx do
      handed = handed_over!(ctx)
      Liveness.check(DateTime.add(handed.run.backstop_at, 1, :second))
      lost = run!(handed.run)

      assert give_outcome(ctx.key, handed.run, "failed", "no_longer_needed") ==
               {:error, :not_found}

      assert run!(handed.run) == lost
      assert_ended(handed, :lost)
    end

    test "an exit stored before it and not yet folded ends the run as its exit", ctx do
      handed = handed_over!(ctx)
      at = DateTime.add(handed.run.backstop_at, 1, :second)

      event_fixture(handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0},
        time: handed.run.backstop_at,
        received_at: DateTime.add(at, -5, :second)
      )

      # The sweep projects events older than ten seconds only: this one waits.
      Liveness.check(at)
      assert_live(handed)

      assert {:ok, %Run{state: "completed"}} = Projector.project(handed.run)
      assert_ended(handed, :run_ended)
    end

    test "an exit its projection skipped unfolded ends the run as its exit, never held", ctx do
      handed = handed_over!(ctx)

      exited =
        event_fixture(handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})

      # Marked projected as a pass that raised on it leaves it: the run never folded it.
      Repo.update_all(from(e in Event, where: e.id == ^exited.id),
        set: [projected_at: DateTime.utc_now()]
      )

      assert %Run{exited_at: nil, exit_state: nil} = run!(handed.run)
      beat!(handed.run, DateTime.add(handed.run.backstop_at, -1, :second))

      Liveness.check(handed.run.backstop_at)
      assert_live(handed)

      Liveness.check(DateTime.add(handed.run.backstop_at, 1, :second))
      assert_ended(handed, :run_ended)

      Liveness.check(DateTime.add(handed.run.backstop_at, 2, :second))
      assert_ended(handed, :run_ended)
    end

    test "a run its gateway never attached is lost at its attach_by, and its dispatch with it",
         ctx do
      handed = handed_over!(ctx, unattached())
      attach_by = handed.run.attach_by

      assert Liveness.check(attach_by) == []
      assert_live(handed)

      after_it = DateTime.add(attach_by, 1, :microsecond)
      assert [%Run{state: "lost"}] = Liveness.check(after_it)
      assert_ended(handed, :lost)
    end

    test "a run that is not handed over keeps the lost-run check as it was", ctx do
      # Through a gateway, attached a day ago, as a run handed over would be.
      now = DateTime.utc_now()
      hand_written = run_fixture(ctx.scope, gateway_run_attrs(DateTime.add(now, -86_400)))
      assert hand_written.backstop_at == nil
      later = DateTime.add(now, 3600, :second)
      beating = DateTime.add(later, -5, :second)

      Repo.update_all(from(r in Run, where: r.id == ^hand_written.id),
        set: [last_heartbeat_at: beating]
      )

      assert Liveness.check(later) == []
      assert run!(hand_written).state == "running"

      assert [%Run{id: id}] = Liveness.check(DateTime.add(beating, 91, :second))
      assert id == hand_written.id
    end

    test "alive/2 holds a run past its backstop as not alive", ctx do
      handed = handed_over!(ctx)

      Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
        set: [last_heartbeat_at: DateTime.add(handed.run.backstop_at, -1, :second)]
      )

      alive = fn at ->
        Repo.all(Liveness.alive(from(r in Run, as: :run, where: r.id == ^handed.run.id), at))
      end

      assert [%Run{}] = alive.(handed.run.backstop_at)
      assert alive.(DateTime.add(handed.run.backstop_at, 1, :microsecond)) == []
    end
  end

  describe "extend/3, at a next-session answer" do
    # A run handed over whose machine lives 1470 minutes from its claim, with its backstop
    # an hour from now, and the answer at `now`.
    setup ctx do
      handed = handed_over!(ctx)
      now = Dispatches.now()
      backstop_at = DateTime.add(now, 3600, :second)

      {1, _rows} =
        Repo.update_all(from(d in Dispatch, where: d.id == ^handed.dispatch.id),
          set: [machine_lifetime_minutes: 1470]
        )

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
          set: [backstop_at: backstop_at]
        )

      %{handed: handed, now: now, backstop_at: backstop_at}
    end

    defp extend!(handed, minutes, at) do
      {:ok, :ok} =
        Repo.transact(fn -> {:ok, RunEnd.extend(handed.dispatch_run.id, minutes, at)} end)

      run!(handed.run).backstop_at
    end

    test "moves the backstop to the answer and the session's setup, limit and margin; a repeat changes nothing",
         ctx do
      # 30 + 90 + 90 minutes from the answer, which the next session's setup starts after.
      extended = DateTime.add(ctx.now, (30 + 90 + 90) * 60, :second)
      assert extend!(ctx.handed, 90, ctx.now) == extended
      assert extend!(ctx.handed, 90, ctx.now) == extended
    end

    test "never moves the backstop earlier, nor for a run with no time limit", ctx do
      # 30 + 1 + 90 minutes from the answer is later than the hour left: moved.
      assert extend!(ctx.handed, 1, ctx.now) == DateTime.add(ctx.now, 121 * 60, :second)

      # An answer an hour earlier with a limit of 1 minute ends before it: kept.
      earlier = DateTime.add(ctx.now, -3600, :second)
      assert extend!(ctx.handed, 1, earlier) == DateTime.add(ctx.now, 121 * 60, :second)

      assert extend!(ctx.handed, nil, DateTime.add(ctx.now, 60, :second)) ==
               DateTime.add(ctx.now, 121 * 60, :second)
    end

    test "is at most the end of the lifetime the claim gave the machine", ctx do
      end_of_life = DateTime.add(ctx.handed.dispatch.claimed_at, 1470 * 60, :second)
      assert extend!(ctx.handed, 1440, ctx.now) == end_of_life
    end

    test "changes nothing for a run past its backstop or one that went silent", ctx do
      past = DateTime.add(ctx.backstop_at, 1, :second)
      assert extend!(ctx.handed, 90, past) == ctx.backstop_at
      assert extend!(ctx.handed, 90, ctx.backstop_at) == ctx.backstop_at

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.handed.run.id),
          set: [silenced_at: ctx.now]
        )

      assert extend!(ctx.handed, 90, ctx.now) == ctx.backstop_at
    end
  end

  describe "the silence" do
    test "an attached run 600 s without a heartbeat is lost for good, and its dispatch ends lost",
         ctx do
      handed = handed_over!(ctx)
      beat = handed.run.last_heartbeat_at
      silence_end = DateTime.add(beat, 600, :second)

      # 600 s after its last heartbeat: lost by the liveness rules, its dispatch still live.
      Liveness.check(silence_end)
      assert run!(handed.run).state == "lost"
      lost_at = run!(handed.run).lost_at
      assert_live(handed)

      after_it = DateTime.add(silence_end, 1, :microsecond)
      :ok = Dispatches.subscribe(ctx.scope.workspace.id)
      :ok = Apiary.Runs.subscribe(ctx.scope)

      assert Liveness.check(after_it) == []
      assert_ended(handed, :lost)
      assert Slots.held(ctx.pool.id) == 1
      assert_received {Dispatches, :changed}
      assert_received {:run_changed, %Run{state: "lost"}}

      # The loss is kept, and the deadline for its end is the end of its silence.
      assert %Run{
               state: "lost",
               lost_at: ^lost_at,
               backstop_at: ^silence_end,
               silenced_at: ^after_it
             } = run!(handed.run)

      # A heartbeat that arrives after it brings the run back no more.
      event_fixture(handed.run, 2, "run.heartbeat", %{"elapsed_seconds" => 700},
        time: after_it,
        received_at: DateTime.add(after_it, 1, :second)
      )

      assert {:ok, %Run{state: "lost", lost_at: ^lost_at}} = Projector.project(handed.run)
      assert_ended(handed, :lost)
    end

    test "a running run its interval keeps alive is set lost at the end of its silence", ctx do
      # Beats every 300 s: three intervals are 900 s, so the liveness rules have not lost it.
      handed =
        handed_over!(ctx, %{
          registration_interval_seconds: 300,
          attach_interval_seconds: 300
        })

      after_it = DateTime.add(handed.run.last_heartbeat_at, 601, :second)

      assert Liveness.check(after_it) == []
      assert_ended(handed, :lost)

      assert %Run{
               state: "lost",
               lost_at: ^after_it,
               backstop_at: backstop_at,
               silenced_at: ^after_it
             } = run!(handed.run)

      assert backstop_at == DateTime.add(handed.run.last_heartbeat_at, 600, :second)
    end

    test "a run without a heartbeat is measured from its attach", ctx do
      handed = handed_over!(ctx, %{last_heartbeat_at: nil})
      silence_end = DateTime.add(handed.run.attached_at, 600, :second)

      Liveness.check(silence_end)
      assert_live(handed)

      Liveness.check(DateTime.add(silence_end, 1, :microsecond))
      assert_ended(handed, :lost)
      assert run!(handed.run).backstop_at == silence_end
    end

    test "a heartbeat within 600 s keeps the dispatch", ctx do
      # Beats every 300 s: three intervals are 900 s, so the liveness rules keep it running.
      handed =
        handed_over!(ctx, %{registration_interval_seconds: 300, attach_interval_seconds: 300})

      at = DateTime.add(handed.run.attached_at, 3600, :second)
      beat!(handed.run, DateTime.add(at, -599, :second))

      assert Liveness.check(at) == []
      assert_live(handed)
      assert run!(handed.run).state == "running"
    end

    test "a heartbeat that arrived in time and is not yet folded keeps the dispatch", ctx do
      # Beats every 300 s, so the liveness rules keep it running through the check.
      handed =
        handed_over!(ctx, %{registration_interval_seconds: 300, attach_interval_seconds: 300})

      beat = handed.run.last_heartbeat_at
      silence_end = DateTime.add(beat, 600, :second)
      arrived = DateTime.add(silence_end, -5, :second)

      event_fixture(handed.run, 2, "run.heartbeat", %{"elapsed_seconds" => 600},
        time: arrived,
        received_at: arrived
      )

      # The sweep projects events older than ten seconds only: this one waits.
      assert Liveness.check(DateTime.add(silence_end, 1, :second)) == []
      assert_live(handed)
      assert %Run{silenced_at: nil, backstop_at: backstop_at} = run!(handed.run)
      assert backstop_at == handed.run.backstop_at

      assert {:ok, %Run{state: "running"}} = Projector.project(handed.run)
      assert Liveness.check(DateTime.add(arrived, 599, :second)) == []
      assert_live(handed)
    end

    test "a heartbeat that arrived before its end and is folded after it leaves the run lost",
         ctx do
      handed = handed_over!(ctx)
      silence_end = DateTime.add(handed.run.last_heartbeat_at, 600, :second)
      Liveness.check(DateTime.add(silence_end, 1, :second))
      assert_ended(handed, :lost)
      assert %Run{state: "lost", silenced_at: %DateTime{}} = run!(handed.run)

      # Stored once the end was written, as a store that committed late is.
      arrived = DateTime.add(silence_end, -5, :second)

      event_fixture(handed.run, 2, "run.heartbeat", %{"elapsed_seconds" => 600},
        time: arrived,
        received_at: arrived
      )

      event_fixture(handed.run, 3, "run.started", started_data(),
        time: arrived,
        received_at: arrived
      )

      assert {:ok, %Run{state: "lost"}} = Projector.project(handed.run)
      assert_ended(handed, :lost)
    end

    test "an exit that arrives after its end still changes the record", ctx do
      handed = handed_over!(ctx)
      after_it = DateTime.add(handed.run.last_heartbeat_at, 601, :second)
      Liveness.check(after_it)
      assert_ended(handed, :lost)

      event_fixture(handed.run, 9, "run.exited", %{"state" => "failed", "exit_code" => 1},
        time: after_it,
        received_at: DateTime.add(after_it, 1, :second)
      )

      assert {:ok, %Run{state: "failed", exit_code: 1}} = Projector.project(handed.run)
      assert_ended(handed, :lost)
    end

    test "the pool's outcome after its end is refused, not found, and changes nothing", ctx do
      handed = handed_over!(ctx)
      Liveness.check(DateTime.add(handed.run.last_heartbeat_at, 601, :second))
      assert_ended(handed, :lost)
      lost = run!(handed.run)

      assert give_outcome(ctx.key, handed.run, "failed", "no_longer_needed") ==
               {:error, :not_found}

      assert run!(handed.run) == lost
      assert_ended(handed, :lost)
    end

    test "a run whose exit came ends as its exit, however long it was silent", ctx do
      handed = handed_over!(ctx)

      Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
        set: [state: "completed", exit_state: "completed", exited_at: DateTime.utc_now()]
      )

      Liveness.check(DateTime.add(handed.run.last_heartbeat_at, 3600, :second))
      assert_ended(handed, :run_ended)
      assert %Run{silenced_at: nil, backstop_at: backstop_at} = run!(handed.run)
      assert backstop_at == handed.run.backstop_at
    end

    test "a run silent past its backstop keeps the backstop, and no silence end", ctx do
      handed = handed_over!(ctx)
      backstop_at = handed.run.backstop_at
      beat!(handed.run, DateTime.add(backstop_at, -300, :second))

      Liveness.check(DateTime.add(backstop_at, 301, :second))
      assert_ended(handed, :lost)

      assert %Run{state: "lost", backstop_at: ^backstop_at, silenced_at: nil} =
               run!(handed.run)
    end
  end

  describe "the attach" do
    # A run registered through a gateway and linked to a run of the queue handed over, as
    # its handover leaves it, before its gateway attaches it.
    setup ctx do
      gateway = gateway_fixture(ctx.scope)
      %{access_key: gateway_key} = contract_key_fixture(ctx.scope, node: gateway)
      %{access_key: node_key} = contract_key_fixture(ctx.scope)
      run_id = Ecto.UUID.generate()

      assert {:ok, %{run_key: run_key}} =
               register_run(node_key, gateway_registration(run_id), instance_id())

      work_item = work_item_fixture(ctx.scope)
      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

      Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
        set: [run_id: run_id, state: :handed_over]
      )

      :ok = forget_queued!(queued.id)

      Repo.update_all(from(r in Run, where: r.node_run_id == ^run_id),
        set: [dispatch_run_id: queued.id]
      )

      {:ok, body} = Attach.parse(attach_body(run_key))

      %{
        gateway_key: gateway_key,
        run_id: run_id,
        body: body,
        dispatch_run: queued,
        attach: fn -> Attach.attach(gateway_key, run_id, body, %{instance_id: instance_id()}) end
      }
    end

    test "sets the backstop from the attach and the step; a run not handed over has none",
         ctx do
      assert {:ok, %{run: run}} = ctx.attach.()
      assert DateTime.diff(run.backstop_at, run.attached_at, :microsecond) == 87_300 * 1_000_000

      %{access_key: node_key} = contract_key_fixture(ctx.scope)
      other = Ecto.UUID.generate()

      {:ok, %{run_key: run_key}} =
        register_run(node_key, gateway_registration(other), instance_id())

      {:ok, body} = Attach.parse(attach_body(run_key))

      assert {:ok, %{run: %Run{backstop_at: nil}}} =
               Attach.attach(ctx.gateway_key, other, body, %{})
    end

    test "is refused 410 gone once the run was released, before or after it attached", ctx do
      assert {:ok, %{run: run}} = ctx.attach.()
      released_before!(ctx.dispatch_run)

      # A repeat of the attach, by the instance that attached it.
      assert ctx.attach.() == {:error, :gone}
      assert run!(run).state == "cancelled"
    end

    test "of a run released before its gateway attached it is 410 gone", ctx do
      released_before!(ctx.dispatch_run)
      assert ctx.attach.() == {:error, :gone}
    end
  end

  describe "a run that builds its target's environment image, after its handover" do
    @describetag needs: [:factory, :registry]

    # A run of a fresh work item whose target a fresh collection names with `env-1`, given
    # the build by its claim through a pool with a gateway, said started and handed over,
    # its gateway not yet attached; then the record its claim made keeps a good build of
    # `env-1` from before, for no target, so it serves no run.
    setup ctx do
      place = handover_place_fixture(ctx.scope)
      build = build_handed_over!(ctx.scope, place.key)

      {1, _rows} =
        Repo.update_all(
          from(r in Record,
            where: r.pool_id == ^place.pool.id and r.source_collection_id == ^build.collection.id
          ),
          set: [
            image: @image,
            size: 734_003_200,
            commit: "9c1e4a7b",
            built_at: DateTime.utc_now(),
            reported_ref: "env-1",
            built_ref: "env-1"
          ]
        )

      record =
        Repo.get_by!(Record, pool_id: place.pool.id, source_collection_id: build.collection.id)

      run_key = redeemed_run_key!(build.run_code)
      run = Repo.get!(Run, build.run.id)

      {gateway_key, _seed} = place.gateway_key
      {:ok, body} = Attach.parse(attach_body(run_key))
      run_id = build.dispatch_run.run_id

      %{
        place: place,
        collection: build.collection,
        record: record,
        handed: %{
          dispatch_run: queue_run!(build.dispatch_run),
          dispatch: dispatch!(build.dispatch),
          run: run
        },
        attach: fn ->
          Attach.attach(gateway_key, run_id, body, %{instance_id: instance_id()})
        end
      }
    end

    # The time limit of the first session in the run's documents, as its attach reads it;
    # nil for none.
    defp first_limit(%Run{run_documents: documents}),
      do: Jason.decode!(documents)["time_limit_minutes"]

    test "its attach sets its backstop at its first session's and the build's 4500 s after it",
         ctx do
      assert DispatchRun.builds?(ctx.handed.dispatch_run)
      assert RunEnd.build_seconds() == 4500
      assert {:ok, %{run: run}} = ctx.attach.()

      seconds = Dispatches.backstop_seconds("workflow", first_limit(ctx.handed.run)) + 4500
      assert DateTime.diff(run.backstop_at, run.attached_at, :microsecond) == seconds * 1_000_000

      # The machine's lifetime from the claim counts the build too, so it cuts nothing.
      %Dispatch{claimed_at: claimed_at, machine_lifetime_minutes: lifetime} =
        ctx.handed.dispatch

      limit = first_limit(ctx.handed.run)
      assert lifetime == RunEnd.lifetime_minutes("workflow", limit && seconds([limit]), true)

      refute DateTime.compare(DateTime.add(claimed_at, lifetime * 60, :second), run.backstop_at) ==
               :lt
    end

    test "lost at its run key's attach_by records the build failed, lost, and queues nothing",
         ctx do
      held = [held!(ctx)]
      attach_by = ctx.handed.run.attach_by

      assert Liveness.check(attach_by) == []
      assert_live(ctx.handed)
      assert record!(ctx.record) == ctx.record

      after_it = DateTime.add(attach_by, 1, :microsecond)
      assert [%Run{state: "lost"}] = Liveness.check(after_it)
      assert_ended(ctx.handed, :lost)

      assert %Record{failure_cause: :lost, failure_reason: nil, failed_at: ^after_it} =
               record!(ctx.record)

      assert_build_kept(ctx)
      assert_first_loss(ctx)
      assert_held_waiting(held)
    end

    test "ended by its backstop records the build failed, timed_out, queues nothing and ends the held runs",
         ctx do
      held = [held!(ctx)]

      # A release failed the build before: its reason goes with the new failure.
      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.id == ^ctx.record.id),
          set: [
            failure_cause: :released,
            failure_reason: "The job could not start.",
            failed_at: DateTime.utc_now()
          ]
        )

      assert {:ok, %{run: run}} = ctx.attach.()
      failed = record!(ctx.record)
      beat!(run, DateTime.add(run.backstop_at, -100, :second))

      # Heard 100 s before its backstop, the registered run is lost by the liveness rules
      # at its backstop; the run of the queue waits for the backstop to pass.
      Liveness.check(run.backstop_at)
      assert_live(ctx.handed)
      assert record!(ctx.record) == failed

      after_it = DateTime.add(run.backstop_at, 1, :microsecond)
      Liveness.check(after_it)
      assert_ended(ctx.handed, :lost)

      assert %Record{
               failure_cause: :timed_out,
               failure_reason: nil,
               failed_at: ^after_it,
               lost_ref: nil
             } = record!(ctx.record)

      # A build past its backstop failed: no run is given it again, and the runs held for
      # it end.
      assert_build_kept(ctx)
      assert_nothing_queued(ctx)
      assert_held_ended(held)

      # A second check changes nothing.
      ended = record!(ctx.record)
      assert Liveness.check(DateTime.add(after_it, 60, :second)) == []
      assert record!(ctx.record) == ended
    end

    test "silent 600 s after its attach records the build failed, lost, and queues nothing",
         ctx do
      assert {:ok, %{run: run}} = ctx.attach.()
      after_it = DateTime.add(run.attached_at, 601, :second)

      Liveness.check(after_it)
      assert_ended(ctx.handed, :lost)

      assert %Record{failure_cause: :lost, failure_reason: nil, failed_at: ^after_it} =
               record!(ctx.record)

      assert %Run{state: "lost"} = run!(ctx.handed.run)
      assert_build_kept(ctx)
      assert_first_loss(ctx)
    end

    # Its fetch's exit, stored and folded onto the registered run.
    defp exited!(ctx) do
      event_fixture(ctx.handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})

      assert {:ok, %Run{state: "completed", exited_at: %DateTime{}}} =
               Projector.project(ctx.handed.run)
    end

    # Its exit with `data`, stored and folded onto the registered run.
    defp exited!(ctx, data) do
      event_fixture(ctx.handed.run, 9, "run.exited", data)
      assert {:ok, %Run{exited_at: %DateTime{}} = run} = Projector.project(ctx.handed.run)
      run
    end

    for {state, data} <- [
          {"failed", %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1}},
          {"failed",
           %{"state" => "failed", "reason" => "prebuilt_image_too_large", "exit_code" => 1}},
          {"failed",
           %{"state" => "failed", "reason" => "environment_image_missing", "exit_code" => 1}},
          {"lost", %{"state" => "failed", "reason" => "session_lost"}}
        ] do
      test "its #{state} exit (#{data["reason"]}), once folded, ends it run_ended and records the build failed, #{state}",
           ctx do
        assert {:ok, %{run: _run}} = ctx.attach.()
        assert %Run{exit_state: unquote(state)} = exited!(ctx, unquote(Macro.escape(data)))
        assert_ended(ctx.handed, :run_ended)
        cause = String.to_existing_atom(unquote(state))

        assert %Record{failure_cause: ^cause, failure_reason: nil, failed_at: %DateTime{}} =
                 failed = record!(ctx.record)

        assert_build_kept(ctx)

        # A first loss keeps the ref as lost; a failure does not. No run is queued.
        if cause == :lost, do: assert_first_loss(ctx), else: assert_nothing_queued(ctx)
        assert Slots.held(ctx.place.pool.id) == 1

        # The lost-run check changes nothing of the queue or the record, and the pool's
        # outcome is refused.
        assert Liveness.check(DateTime.add(ctx.handed.run.attach_by, 3600, :second)) == []
        assert give_outcome(ctx.place.key, ctx.handed.run, "failed") == {:error, :not_found}
        assert_ended(ctx.handed, :run_ended)
        assert record!(ctx.record) == failed
      end
    end

    test "its failed exit for another reason records no failure, and the next claim gives a held run the build",
         ctx do
      held = [first | _rest] = [held!(ctx), held!(ctx)]
      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx, %{"state" => "failed", "exit_code" => 1})

      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
      assert_nothing_queued(ctx)
      assert_held_waiting(held)

      %{run: retry} = dispatched!(ctx.place.key)
      assert retry.id == first.id
      assert DispatchRun.builds?(retry)
    end

    # A waiting run of a fresh work item in Explore with the collection's target, held
    # for the pool's build of it.
    defp held!(ctx) do
      %{id: work_item_id} = target_work_item!(ctx.scope, ctx.collection)
      Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item_id)
    end

    # The runs held for the build, ended `build_failed` with the outcome `error`, never
    # dispatched.
    defp assert_held_ended(runs) do
      for run <- runs do
        assert %DispatchRun{state: :ended, end_cause: :build_failed, result_outcome: :error} =
                 queue_run!(run)

        assert Repo.all(from d in Dispatch, where: d.dispatch_run_id == ^run.id) == []
      end
    end

    defp assert_held_waiting(runs),
      do:
        for(
          run <- runs,
          do: assert(%DispatchRun{state: :waiting, environment_ref: nil} = queue_run!(run))
        )

    test "its failed exit ends the runs held for its build build_failed, with the outcome error",
         ctx do
      held = [held!(ctx), held!(ctx)]

      other =
        work_item_fixture(ctx.scope, %{
          target_system: "code.example.com",
          target_path: "acme/other"
        })

      {:ok, unheld} = Repo.transact(fn -> Dispatches.queue(other, 1) end)

      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed, lost_ref: nil} = record!(ctx.record)
      assert_held_ended(held)
      assert_nothing_queued(ctx)
      assert %DispatchRun{state: :waiting} = queue_run!(unheld)
    end

    @tag needs: [:factory, :security, :registry]
    test "its failed exit ends a held run whatever image its target's run configuration sets",
         ctx do
      held = [held!(ctx)]
      document = ~s({"version":1,"security_policy":{"version":1,"image":"with-docker"}})

      Repo.insert!(%Apiary.Policy.RunConfiguration{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        version: 2,
        document: document,
        digest: Apiary.Policy.Render.digest(document),
        rendered_at: DateTime.utc_now()
      })

      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed} = record!(ctx.record)
      assert_held_ended(held)
    end

    test "a first loss leaves the held runs waiting, and the next claim gives one the build; a second loss ends the rest",
         ctx do
      held = [first, second] = [held!(ctx), held!(ctx)]
      attach_by = ctx.handed.run.attach_by
      assert [%Run{state: "lost"}] = Liveness.check(DateTime.add(attach_by, 1, :microsecond))

      assert_first_loss(ctx)
      assert_held_waiting(held)

      # The next claim gives the oldest held run the build, and it is lost too.
      %{dispatch: dispatch, run: retry, registered: run} = dispatched!(ctx.place.key)
      assert retry.id == first.id
      assert %DispatchRun{environment_ref: "env-1"} = retry
      assert DispatchRun.builds?(retry)

      assert Liveness.check(DateTime.add(run.attach_by, 1, :microsecond)) != []
      assert %Dispatch{end_cause: :lost} = dispatch!(dispatch)
      assert %Record{failure_cause: :lost, lost_ref: nil} = record!(ctx.record)
      assert_held_ended([second])
    end

    for deleted? <- [false, true] do
      test "a failed build ends the held runs only where no live pool has the image for the target (the other pool deleted: #{deleted?})",
           ctx do
        held = [held!(ctx)]
        other = pool_fixture(ctx.scope)

        %Record{} = record = ctx.record

        Repo.insert!(%{
          record
          | id: nil,
            pool_id: other.id,
            built_target_system: ctx.collection.target_system,
            built_target_path: ctx.collection.target_path
        })

        if unquote(deleted?) do
          {1, _rows} =
            Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^other.id),
              set: [deleted_at: DateTime.utc_now()]
            )
        end

        assert {:ok, %{run: _run}} = ctx.attach.()
        exited!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

        assert %Record{failure_cause: :failed} = record!(ctx.record)

        # A deleted pool's image serves no run: the held runs end.
        if unquote(deleted?), do: assert_held_ended(held), else: assert_held_waiting(held)
      end
    end

    test "two pools whose builds fail one after the other: the first failure ends the held runs, once",
         ctx do
      # The second pool's claim gives a run of the target the build for that pool, before
      # the held run is queued.
      second = handover_place_fixture(ctx.scope)
      _work_item = target_work_item!(ctx.scope, ctx.collection)
      %{run: other_build, registered: registered, run_code: code} = dispatched!(second.key)
      assert other_build.pool_id == second.pool.id
      assert DispatchRun.builds?(other_build)
      held = [held!(ctx)]

      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})
      assert_held_ended(held)
      ended = Enum.map(held, &queue_run!/1)

      # The second pool's build attaches through the gateway its claim resolved to, and
      # fails: the held runs keep the end they have.
      {gateway_key, _seed} =
        Enum.find_value([ctx.place, second], fn place ->
          if place.gateway.id == registered.gateway_id, do: place.gateway_key
        end)

      {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(code)))

      assert {:ok, %{run: _run}} =
               Attach.attach(gateway_key, other_build.run_id, body, %{instance_id: instance_id()})

      event_fixture(registered, 9, "run.exited", %{
        "state" => "failed",
        "reason" => "prebuild_failed",
        "exit_code" => 1
      })

      assert {:ok, %Run{state: "failed"}} = Projector.project(registered)

      assert %DispatchRun{state: :ended, end_cause: :run_ended} = queue_run!(other_build)

      assert %Record{failure_cause: :failed} =
               Repo.get_by!(Record,
                 source_collection_id: ctx.collection.id,
                 pool_id: second.pool.id
               )

      assert Enum.map(held, &queue_run!/1) == ended
    end

    test "a failed or lost build of a ref its collection no longer has ends nothing and queues nothing",
         ctx do
      held = [held!(ctx)]

      {1, _rows} =
        Repo.update_all(
          from(c in Apiary.Adapters.Collection, where: c.id == ^ctx.collection.id),
          set: [environment_ref: "env-2"]
        )

      assert [%Run{state: "lost"}] =
               Liveness.check(DateTime.add(ctx.handed.run.attach_by, 1, :microsecond))

      assert %Record{failure_cause: :lost, lost_ref: nil} = record!(ctx.record)
      assert_nothing_queued(ctx)
      assert_held_waiting(held)
    end

    test "its cancelled exit ends it run_ended and records no failure", ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      assert %Run{exit_state: "cancelled"} = exited!(ctx, %{"state" => "cancelled"})
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
      assert Slots.held(ctx.place.pool.id) == 1
    end

    test "its failed build's exit whose end was not written: the lost-run check ends it run_ended, failed",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()

      # The exit folded, and the projection stopped before the end of the run of the queue.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.handed.run.id),
          set: [
            state: "failed",
            exit_state: "failed",
            exit_reason: "prebuild_failed",
            exited_at: DateTime.utc_now()
          ]
        )

      assert_live(ctx.handed)
      Liveness.check(DateTime.add(ctx.handed.run.attach_by, 60, :second))
      assert_ended(ctx.handed, :run_ended)
      assert %Record{failure_cause: :failed, failure_reason: nil} = record!(ctx.record)
      assert_build_kept(ctx)
      assert_nothing_queued(ctx)
    end

    test "its failed build's exit records nothing when the record's image is of a newer ref",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()

      # The image on the record was built by a run that took its ref after this one.
      newer = DateTime.add(ctx.handed.dispatch_run.environment_ref_at, 60, :second)

      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.id == ^ctx.record.id),
          set: [built_queued_at: newer]
        )

      kept = record!(ctx.record)
      exited!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == kept
    end

    test "its starter's outcome is refused, not found, and ends nothing", ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      assert give_outcome(ctx.place.key, ctx.handed.run, "failed") == {:error, :not_found}
      assert %Run{outcome_state: nil} = run!(ctx.handed.run)
      assert_live(ctx.handed)
      assert record!(ctx.record) == ctx.record
    end

    # The safety net of the slot of `dispatch`, whose machine was never reported gone: its
    # machine's lifetime and 60 minutes after its last sign of a machine.
    defp net(%Dispatch{} = dispatch) do
      last = Enum.max([dispatch.dispatched_at, dispatch.handed_over_at], DateTime)
      DateTime.add(last, (dispatch.machine_lifetime_minutes + 60) * 60, :second)
    end

    test "its slot, its machine never reported gone, is freed its lifetime and 60 minutes after its last sign of a machine",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx)
      assert_ended(ctx.handed, :run_ended)
      net = net(dispatch!(ctx.handed.dispatch))

      Dispatches.sweep(DateTime.add(net, -1, :microsecond))
      assert Slots.held(ctx.place.pool.id) == 1

      Dispatches.sweep(net)
      assert dispatch!(ctx.handed.dispatch).slot_freed_at == net
      assert Slots.held(ctx.place.pool.id) == 0
    end

    test "its slot, its run not ended and its machine never reported gone, is freed its lifetime and 60 minutes after its last sign of a machine",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      net = net(dispatch!(ctx.handed.dispatch))

      # The run still beats at the net, so the lost-run check leaves it live.
      beat!(ctx.handed.run, net)
      Dispatches.sweep(DateTime.add(net, -1, :microsecond))
      assert Slots.held(ctx.place.pool.id) == 1

      Dispatches.sweep(net)
      assert %DispatchRun{state: :handed_over} = queue_run!(ctx.handed.dispatch_run)

      assert %Dispatch{ended_at: nil, slot_freed_at: ^net} = dispatch!(ctx.handed.dispatch)
      assert Slots.held(ctx.place.pool.id) == 0
    end

    test "its succeeded exit, once folded, ends it run_ended, frees its slot once its machine is gone, and records no failure",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx)
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
      assert Slots.held(ctx.place.pool.id) == 1
      gone!(ctx.place.key, ctx.handed)
      assert Slots.held(ctx.place.pool.id) == 0
      assert_nothing_queued(ctx)
    end

    test "its succeeded exit whose end was not written: the lost-run check ends it run_ended, no failure",
         ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()

      # The exit folded, and the projection stopped before the end of the run of the queue.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.handed.run.id),
          set: [state: "completed", exit_state: "completed", exited_at: DateTime.utc_now()]
        )

      assert_live(ctx.handed)
      Liveness.check(DateTime.add(ctx.handed.run.attach_by, 60, :second))
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
    end

    test "after its exit, its release is gone and records nothing", ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx)

      assert Dispatches.release(ctx.place.key, ctx.handed.dispatch.public_id, %{
               reason: "The build failed."
             }) == {:error, :gone}

      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
    end

    test "after its exit, its starter's outcome is refused and records nothing", ctx do
      assert {:ok, %{run: _run}} = ctx.attach.()
      exited!(ctx)

      assert give_outcome(ctx.place.key, ctx.handed.run, "failed") == {:error, :not_found}
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record
    end

    test "after its succeeded exit, the lost-run check past its backstop changes nothing",
         ctx do
      assert {:ok, %{run: run}} = ctx.attach.()
      exited!(ctx)
      assert_ended(ctx.handed, :run_ended)

      assert Liveness.check(DateTime.add(run.backstop_at, 1, :second)) == []
      assert_ended(ctx.handed, :run_ended)
      assert record!(ctx.record) == ctx.record

      # The registered run keeps its exit's fold.
      assert %Run{state: "completed"} = run!(ctx.handed.run)
      assert_build_kept(ctx)
    end

    test "a record that is not there is not made", ctx do
      Repo.delete!(ctx.record)

      Liveness.check(DateTime.add(ctx.handed.run.attach_by, 1, :microsecond))
      assert_ended(ctx.handed, :lost)
      assert Repo.all(from r in Record, where: r.source_collection_id == ^ctx.collection.id) == []
    end
  end

  test "an explore run's end, lost or by its backstop, touches no environment record", ctx do
    record =
      Repo.insert!(%Record{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        pool_id: ctx.pool.id,
        source_collection_id: collection_fixture(ctx.scope).id,
        image: @image,
        size: 734_003_200,
        commit: "9c1e4a7b",
        built_at: DateTime.utc_now(),
        reported_ref: "env-1",
        built_ref: "env-1"
      })

    unattached = handed_over!(ctx, unattached())
    Liveness.check(DateTime.add(unattached.run.attach_by, 1, :microsecond))
    assert_ended(unattached, :lost)

    attached = handed_over!(ctx)
    Liveness.check(DateTime.add(attached.run.backstop_at, 1, :microsecond))
    assert_ended(attached, :lost)

    assert record!(record) == record
  end

  describe "the run's exit, and no outcome" do
    test "the pool's outcome is refused, not found, and ends nothing; the exit ends it once",
         ctx do
      handed = handed_over!(ctx)
      :ok = Dispatches.subscribe(ctx.scope.workspace.id)

      assert give_outcome(ctx.key, handed.run, "succeeded") == {:error, :not_found}
      assert %Run{outcome_state: nil} = run!(handed.run)
      assert_live(handed)
      refute_received {Dispatches, :changed}

      event_fixture(handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
      assert {:ok, %Run{state: "completed"}} = Projector.project(handed.run)
      assert_ended(handed, :run_ended)
      assert_received {Dispatches, :changed}

      # The backstop and a release: nothing moves.
      assert Liveness.check(DateTime.add(handed.run.backstop_at, 1, :second)) == []

      assert Dispatches.release(ctx.key, handed.dispatch.public_id, %{reason: "stopped"}) ==
               {:error, :gone}

      assert_ended(handed, :run_ended)
    end

    test "the exit, once folded, ends it run_ended", ctx do
      handed = handed_over!(ctx)
      :ok = Dispatches.subscribe(ctx.scope.workspace.id)

      event_fixture(handed.run, 9, "run.exited", %{"state" => "failed", "exit_code" => 1})
      assert {:ok, %Run{state: "failed"}} = Projector.project(handed.run)

      assert_ended(handed, :run_ended)
      assert_received {Dispatches, :changed}
    end

    test "an end its projection did not write is written by the lost-run check", ctx do
      handed = handed_over!(ctx)

      Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
        set: [state: "completed", exit_state: "completed", exited_at: DateTime.utc_now()]
      )

      Liveness.check(DateTime.utc_now())
      assert_ended(handed, :run_ended)
    end

    test "an outcome that gives the reason released or one of Forager's image codes has it dropped" do
      body = %{"version" => 1, "time" => "2026-10-17T12:00:00Z", "state" => "cancelled"}

      for reason <-
            ~w(released image_missing image_access_denied image_rate_limited image_registry_unreachable) do
        assert {:ok, %Outcome{state: "cancelled", reason: nil}} =
                 Outcome.parse(Map.put(body, "reason", reason))

        assert reason in Outcome.reserved_reasons()
      end
    end
  end

  describe "settle/1" do
    test "a release is cancelled, released, over an exit and a loss; an outcome decides over it" do
      released = %{
        state: "completed",
        reason: nil,
        lost_at: ~U[2026-10-17 12:00:00Z],
        released_at: ~U[2026-10-17 12:00:00Z],
        outcome_state: nil,
        outcome_reason: nil
      }

      assert %{state: "cancelled", reason: "released", lost_at: nil} = Fold.settle(released)

      assert %{state: "failed", reason: "crashed"} =
               Fold.settle(%{released | outcome_state: "failed", outcome_reason: "crashed"})

      assert Fold.settle(%{released | released_at: nil}) == %{released | released_at: nil}
    end

    test "a start that failed is failed, its cause the reason, over a pending or lost state" do
      for cause <- Apiary.Runs.Run.start_failures(), state <- ["pending", "lost"] do
        run = %{
          state: state,
          reason: nil,
          lost_at: ~U[2026-10-17 12:00:00Z],
          start_failure: cause,
          released_at: nil,
          outcome_state: nil,
          outcome_reason: nil
        }

        assert %{state: "failed", reason: ^cause, lost_at: nil} = Fold.settle(run)
      end
    end
  end

  test "the backstop's lose/1 runs nothing for a run of the queue with no registered run",
       ctx do
    work_item = work_item_fixture(ctx.scope)
    {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

    Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
      set: [state: :handed_over]
    )

    assert RunEnd.lose(DateTime.add(DateTime.utc_now(), 86_400, :second)) == []
    assert queue_run!(queued).state == :handed_over
  end
end

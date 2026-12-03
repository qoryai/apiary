defmodule Apiary.RetentionTest do
  use Apiary.DataCase, async: true

  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Organisations.Workspace
  alias Apiary.Retention
  alias Apiary.Runs.{Connection, Delivery, Event, LogChunk, Projector, Rebuild, Run, Step}
  alias Apiary.Runs.{SessionKeyWindow, SessionRecord, Sessions, TargetWrite}

  @now ~U[2026-12-01 03:00:00.000000Z]

  setup do
    %{scope: scope_fixture()}
  end

  defp days_ago(days), do: DateTime.add(@now, -days * 86_400, :second)

  # A whole run of the synthetic record, projected, last heard from `days` days ago.
  defp old_run(scope, days) do
    run = run_fixture(scope)
    events_fixture(run, record())
    {:ok, run} = Projector.project(run)

    Repo.insert!(%Delivery{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      access_key_id: key_id(scope),
      node_delivery_id: Ecto.UUID.generate(),
      node_run_id: run.node_run_id,
      received_at: days_ago(days),
      event_count: 15,
      inserted_count: 15,
      status: 202
    })

    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [last_event_at: days_ago(days), event_count: 15]
    )

    Repo.get!(Run, run.id)
  end

  # A run of the synthetic record with steps, projected, last heard from `days` days ago.
  defp steps_run(scope, days) do
    run = run_fixture(scope)
    events_fixture(run, steps_record())
    {:ok, run} = Projector.project(run)

    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [last_event_at: days_ago(days), event_count: 14]
    )

    Repo.get!(Run, run.id)
  end

  # The same run, lost `lost` days ago (nil: with no `lost_at`).
  defp lost_run(scope, days, lost) do
    run = old_run(scope, days)

    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [state: "lost", lost_at: lost && days_ago(lost)]
    )

    Repo.get!(Run, run.id)
  end

  defp key_id(scope) do
    %{access_key: %{id: id}} = access_key_fixture(scope)
    id
  end

  defp retain(scope, attrs) do
    {:ok, workspace} = Retention.update_retention(scope, Map.new(attrs))
    %{scope | workspace: workspace}
  end

  defp count(schema, run),
    do: Repo.aggregate(from(s in schema, where: s.run_id == ^run.id), :count)

  defp log_events(run) do
    Repo.aggregate(
      from(e in Event, where: e.run_id == ^run.id and e.type == "dev.qory.run.log"),
      :count
    )
  end

  describe "the setting" do
    test "is unlimited by default", %{scope: scope} do
      assert %Workspace{events_retention_days: nil, log_retention_days: nil} = scope.workspace
    end

    test "an owner sets it, each on its own, and clears it", %{scope: scope} do
      assert {:ok, %Workspace{events_retention_days: 90, log_retention_days: nil}} =
               Retention.update_retention(scope, %{"events_retention_days" => "90"})

      scope = retain(scope, log_retention_days: 30)
      assert scope.workspace.log_retention_days == 30

      assert {:ok, %Workspace{events_retention_days: nil, log_retention_days: 30}} =
               Retention.update_retention(scope, %{"events_retention_days" => ""})
    end

    test "a member does not", %{scope: scope} do
      %{scope: member} = member_fixture(scope)

      assert {:error, :forbidden} =
               Retention.update_retention(member, %{log_retention_days: 7})

      assert Repo.get!(Workspace, scope.workspace.id).log_retention_days == nil
    end

    test "the bounds", %{scope: scope} do
      for days <- [0, -1, 3651, 1_000_000] do
        assert {:error, changeset} =
                 Retention.update_retention(scope, %{events_retention_days: days})

        assert %{events_retention_days: [message]} = errors_on(changeset)
        assert message =~ "between 1 and 3650"

        assert {:error, changeset} =
                 Retention.update_retention(scope, %{log_retention_days: days})

        assert %{log_retention_days: [_]} = errors_on(changeset)
      end

      assert {:error, changeset} = Retention.update_retention(scope, %{log_retention_days: "1.5"})
      assert %{log_retention_days: [_]} = errors_on(changeset)

      for days <- [1, 3650] do
        assert {:ok, _workspace} =
                 Retention.update_retention(scope, %{
                   events_retention_days: days,
                   log_retention_days: days
                 })
      end
    end

    test "the database holds the bounds too", %{scope: scope} do
      assert_raise Postgrex.Error, ~r/workspaces_events_retention_days_check/, fn ->
        Repo.update_all(from(h in Workspace, where: h.id == ^scope.workspace.id),
          set: [events_retention_days: 0]
        )
      end
    end

    test "the log is not kept longer than the events", %{scope: scope} do
      assert {:error, changeset} =
               Retention.update_retention(scope, %{
                 events_retention_days: 30,
                 log_retention_days: 31
               })

      assert %{log_retention_days: [message]} = errors_on(changeset)
      assert message =~ "cannot be longer than the events are kept"
    end
  end

  describe "prune_workspace/2" do
    test "past the log cut-off a run loses its log bytes and keeps its timeline", %{scope: scope} do
      scope = retain(scope, log_retention_days: 30)
      old = old_run(scope, 31)
      young = old_run(scope, 29)

      result = Retention.prune_workspace(scope.workspace, now: @now)

      assert %{
               runs_pruned: 1,
               events_deleted: 2,
               log_chunks_deleted: 2,
               log_bytes_deleted: 12,
               deliveries_deleted: 0,
               complete: true,
               events_cutoff: nil
             } = result

      assert result.log_cutoff == days_ago(30)

      assert count(LogChunk, old) == 0
      assert log_events(old) == 0
      assert count(Event, old) == 13
      assert %Run{log_pruned_at: %DateTime{}, events_pruned_at: nil} = Repo.get!(Run, old.id)

      assert count(LogChunk, young) == 2
      assert count(Event, young) == 15
      assert %Run{log_pruned_at: nil} = Repo.get!(Run, young.id)
    end

    test "past the events cut-off a run keeps its session records and their key windows", %{
      scope: scope
    } do
      scope = retain(scope, events_retention_days: 90)
      # `due_or_pruned?/1` reads the database's clock, not `@now`, so the run ages and
      # retention prunes by that clock, which keeps the test right on any date.
      now = DateTime.utc_now()
      ago = &DateTime.add(now, -&1 * 86_400, :second)
      # The run is young when the gateway reports, and ages after.
      old = old_run(scope, 10)
      Repo.update_all(from(r in Run, where: r.id == ^old.id), set: [last_event_at: ago.(10)])

      :ok =
        Sessions.record_windows(old, 1, [
          %{
            secret_value_id: Ecto.UUID.generate(),
            window: "five_hour",
            utilization: 11,
            observed_at: days_ago(10)
          }
        ])

      Repo.update_all(from(r in Run, where: r.id == ^old.id), set: [last_event_at: ago.(91)])
      old = Repo.get!(Run, old.id)

      records = Repo.all(from r in SessionRecord, where: r.run_id == ^old.id, order_by: r.id)
      windows = Repo.all(SessionKeyWindow)
      assert [%SessionRecord{session_number: 1, started_at: %DateTime{}}] = records
      assert [%SessionKeyWindow{}] = windows

      # A report that arrives now, for a run that is due, writes no record and no window.
      :ok =
        Sessions.record_windows(old, 2, [
          %{
            secret_value_id: Ecto.UUID.generate(),
            window: "five_hour",
            utilization: 12,
            observed_at: days_ago(1)
          }
        ])

      assert Repo.all(from r in SessionRecord, where: r.run_id == ^old.id, order_by: r.id) ==
               records

      assert Repo.all(SessionKeyWindow) == windows

      assert %{runs_pruned: 1} = Retention.prune_workspace(scope.workspace, now: now)

      assert count(Event, old) == 0

      assert Repo.all(from r in SessionRecord, where: r.run_id == ^old.id, order_by: r.id) ==
               records

      assert Repo.all(SessionKeyWindow) == windows
    end

    test "past the events cut-off a run keeps its row, its counts and its connections", %{
      scope: scope
    } do
      scope = retain(scope, events_retention_days: 90)
      old = old_run(scope, 91)
      young = old_run(scope, 89)

      assert %{
               runs_pruned: 1,
               events_deleted: 15,
               log_chunks_deleted: 2,
               log_bytes_deleted: 12,
               deliveries_deleted: 1
             } = Retention.prune_workspace(scope.workspace, now: @now)

      assert count(Event, old) == 0
      assert count(LogChunk, old) == 0
      assert count(Connection, old) == 2

      pruned = Repo.get!(Run, old.id)
      assert %Run{events_pruned_at: %DateTime{}, log_pruned_at: %DateTime{}} = pruned

      kept = [
        :state,
        :runtime,
        :host,
        :target_path,
        :labels,
        :exit_code,
        :duration_ms,
        :denied_count
      ]

      assert Map.take(pruned, kept) == Map.take(old, kept)
      assert pruned.event_count == 15
      assert pruned.state == "completed"

      assert count(Event, young) == 15

      assert Repo.aggregate(
               from(d in Delivery, where: d.node_run_id == ^young.node_run_id),
               :count
             ) == 1
    end

    test "a run's steps go with its events, and a step's log lines with its log", %{
      scope: scope
    } do
      scope = retain(scope, events_retention_days: 90, log_retention_days: 30)
      ancient = steps_run(scope, 100)
      middle = steps_run(scope, 60)
      young = steps_run(scope, 10)

      dry = Retention.prune_workspace(scope.workspace, now: @now, dry_run: true)
      wet = Retention.prune_workspace(scope.workspace, now: @now)
      assert Map.delete(dry, :dry_run) == Map.delete(wet, :dry_run)

      # 14 events and 4 log chunks of the run past the events cut-off; 4 log events and 4
      # log chunks of the run past the log cut-off. No count holds the steps.
      assert %{runs_pruned: 2, events_deleted: 18, log_chunks_deleted: 8} = wet

      assert count(Step, ancient) == 0
      assert count(Event, ancient) == 0

      assert count(Step, middle) == 3
      assert count(LogChunk, middle) == 0
      assert log_events(middle) == 0

      assert count(Step, young) == 3
      assert count(LogChunk, young) == 4
    end

    test "a run's writes to its targets go with its events, not with its log", %{
      scope: scope
    } do
      scope = retain(scope, events_retention_days: 90, log_retention_days: 30)

      [ancient, middle] =
        for days <- [100, 60] do
          run = run_fixture(scope)

          events_fixture(run, [
            {1, "run.target_write",
             %{"system" => "git.example", "path" => "example-org/app", "state" => "started"}},
            {2, "run.target_write",
             %{"system" => "git.example", "path" => "example-org/app", "state" => "changed"}},
            {3, "run.exited", %{"state" => "succeeded", "exit_code" => 0}}
          ])

          {:ok, run} = Projector.project(run)

          Repo.update_all(from(r in Run, where: r.id == ^run.id),
            set: [last_event_at: days_ago(days), event_count: 3]
          )

          run
        end

      Retention.prune_workspace(scope.workspace, now: @now)

      assert count(TargetWrite, ancient) == 0
      assert count(TargetWrite, middle) == 2
    end

    test "both settings: the log first, the events later, nothing counted twice", %{scope: scope} do
      scope = retain(scope, events_retention_days: 90, log_retention_days: 30)
      _ancient = old_run(scope, 100)
      _middle = old_run(scope, 60)

      dry = Retention.prune_workspace(scope.workspace, now: @now, dry_run: true)
      wet = Retention.prune_workspace(scope.workspace, now: @now)

      counts = [:runs_pruned, :events_deleted, :log_chunks_deleted, :log_bytes_deleted]
      assert Map.take(dry, counts) == Map.take(wet, counts)

      assert %{runs_pruned: 2, events_deleted: 17, log_chunks_deleted: 4, log_bytes_deleted: 24} =
               wet

      # Again: nothing is left to do.
      assert %{runs_pruned: 0, events_deleted: 0} =
               Retention.prune_workspace(scope.workspace, now: @now)
    end

    test "a run that is alive is never pruned, however old", %{scope: scope} do
      scope = retain(scope, events_retention_days: 1)
      run = run_fixture(scope)
      events_fixture(run, Enum.take(record(), 9))
      {:ok, %Run{state: "running"}} = Projector.project(run)
      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [last_event_at: days_ago(50)])

      assert %{runs_pruned: 0} = Retention.prune_workspace(scope.workspace, now: @now)
      assert count(Event, run) == 9
    end

    test "deletes in batches, and a bound on the runs of one job leaves the rest for the next", %{
      scope: scope
    } do
      scope = retain(scope, events_retention_days: 10)
      runs = for days <- [40, 30, 20], do: old_run(scope, days)

      assert %{runs_pruned: 2, events_deleted: 30, complete: false} =
               Retention.prune_workspace(scope.workspace, now: @now, batch: 3, max_runs: 2)

      # Oldest first.
      assert [0, 0, 15] = Enum.map(runs, &count(Event, &1))

      assert %{runs_pruned: 1, complete: true} =
               Retention.prune_workspace(scope.workspace, now: @now, batch: 3, max_runs: 2)
    end

    test "a dry run deletes nothing and records nothing", %{scope: scope} do
      scope = retain(scope, events_retention_days: 10)
      run = old_run(scope, 11)

      assert %{runs_pruned: 1, events_deleted: 15, dry_run: true} =
               Retention.prune_workspace(scope.workspace, now: @now, dry_run: true)

      assert count(Event, run) == 15
      assert Repo.get!(Run, run.id).events_pruned_at == nil
      assert Retention.list_retention_runs(scope) == []
    end
  end

  describe "a lost run" do
    test "lost less than 7 days ago keeps its events and its log, however short the settings",
         %{scope: scope} do
      scope = retain(scope, events_retention_days: 10, log_retention_days: 1)
      past_events = lost_run(scope, 30, 6)
      past_log = lost_run(scope, 6, 6)
      chunks = count(LogChunk, past_log)

      assert %{runs_pruned: 0, events_deleted: 0, log_chunks_deleted: 0} =
               Retention.prune_workspace(scope.workspace, now: @now)

      assert count(Event, past_events) == 15
      assert count(Event, past_log) == 15
      assert count(LogChunk, past_log) == chunks
      assert %Run{events_pruned_at: nil, log_pruned_at: nil} = Repo.get!(Run, past_events.id)
      assert %Run{events_pruned_at: nil, log_pruned_at: nil} = Repo.get!(Run, past_log.id)
    end

    test "lost 8 days ago is pruned as any run that ended", %{scope: scope} do
      scope = retain(scope, events_retention_days: 10, log_retention_days: 1)
      past_events = lost_run(scope, 30, 8)
      past_log = lost_run(scope, 8, 8)

      assert %{runs_pruned: 2, events_deleted: 17} =
               Retention.prune_workspace(scope.workspace, now: @now)

      assert count(Event, past_events) == 0
      assert %Run{events_pruned_at: %DateTime{}} = Repo.get!(Run, past_events.id)
      assert log_events(past_log) == 0
      assert count(Event, past_log) == 13
      assert %Run{events_pruned_at: nil, log_pruned_at: %DateTime{}} = Repo.get!(Run, past_log.id)
    end

    test "with no lost_at, it counts as lost when it was last heard from", %{scope: scope} do
      scope = retain(scope, events_retention_days: 1)
      kept = lost_run(scope, 6, nil)
      gone = lost_run(scope, 8, nil)

      assert %{runs_pruned: 1} = Retention.prune_workspace(scope.workspace, now: @now)
      assert count(Event, kept) == 15
      assert count(Event, gone) == 0
    end

    test "a run that ended otherwise is pruned as before, and one running again is not",
         %{scope: scope} do
      scope = retain(scope, events_retention_days: 1)
      succeeded = old_run(scope, 6)
      failed = old_run(scope, 6)
      Repo.update_all(from(r in Run, where: r.id == ^failed.id), set: [state: "failed"])
      revived = old_run(scope, 50)

      Repo.update_all(from(r in Run, where: r.id == ^revived.id),
        set: [state: "running", lost_at: nil]
      )

      assert %{runs_pruned: 2} = Retention.prune_workspace(scope.workspace, now: @now)
      assert count(Event, succeeded) == 0
      assert count(Event, failed) == 0
      assert count(Event, revived) == 15
    end

    test "lost less than 7 days ago is not due for a rebuild either", %{scope: scope} do
      scope = retain(scope, events_retention_days: 1)
      # The check asks the database's clock, not the test's.
      ago = &DateTime.add(DateTime.utc_now(), -&1 * 86_400, :second)
      recent = old_run(scope, 50)
      long_ago = old_run(scope, 50)

      Repo.update_all(from(r in Run, where: r.id == ^recent.id),
        set: [state: "lost", lost_at: ago.(6), last_event_at: ago.(6)]
      )

      Repo.update_all(from(r in Run, where: r.id == ^long_ago.id),
        set: [state: "lost", lost_at: ago.(8), last_event_at: ago.(8)]
      )

      refute Retention.due_or_pruned?(Repo.get!(Run, recent.id))
      assert Retention.due_or_pruned?(Repo.get!(Run, long_ago.id))
    end
  end

  describe "rebuild on a pruned run" do
    test "keeps the projection of a run whose events are gone", %{scope: scope} do
      scope = retain(scope, events_retention_days: 10)
      run = old_run(scope, 50)
      Retention.prune_workspace(scope.workspace, now: @now)
      pruned = Repo.get!(Run, run.id)

      assert {:ok, kept} = Projector.rebuild(pruned)
      assert kept.state == "completed"
      assert Repo.get!(Run, run.id) == pruned
      assert count(Connection, run) == 2

      assert Rebuild.run() == %{rebuilt: 0, failed: 0}
      assert Repo.get!(Run, run.id) == pruned
      assert count(Connection, run) == 2
    end

    test "keeps the projection of a run retention is due to prune", %{scope: scope} do
      run = old_run(scope, 50)
      # The projector asks the database's clock, not the test's.
      long_ago = DateTime.add(DateTime.utc_now(), -50 * 86_400, :second)
      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [last_event_at: long_ago])
      # Half pruned, as a job that died would leave it, under a setting made since.
      Repo.delete_all(from e in Event, where: e.run_id == ^run.id and e.sequence < 8)

      Repo.update_all(from(h in Workspace, where: h.id == ^scope.workspace.id),
        set: [events_retention_days: 10]
      )

      assert {:ok, %Run{state: "completed"}} = Projector.rebuild(run)
      assert count(Connection, run) == 2
      assert Repo.get!(Run, run.id).denied_count == 1
    end

    test "rebuilds a run that lost only its log, without falling back over the gaps", %{
      scope: scope
    } do
      scope = retain(scope, log_retention_days: 10)
      run = old_run(scope, 50)
      Retention.prune_workspace(scope.workspace, now: @now)

      assert {:ok, rebuilt} = Projector.rebuild(Repo.get!(Run, run.id))
      assert rebuilt.state == "completed"
      assert rebuilt.projected_sequence == 15
      assert rebuilt.denied_count == 1
      assert %DateTime{} = rebuilt.log_pruned_at
      assert count(Connection, run) == 2
      assert count(LogChunk, run) == 0
    end
  end

  describe "Scheduler.until_next/3" do
    alias Apiary.Retention.Scheduler

    test "the next three o'clock, today or tomorrow, plus the jitter" do
      assert Scheduler.until_next(~U[2026-12-01 01:00:00Z], 3, 0) == 2 * 3_600_000
      assert Scheduler.until_next(~U[2026-12-01 03:00:00Z], 3, 0) == 24 * 3_600_000
      assert Scheduler.until_next(~U[2026-12-01 02:59:30Z], 3, 0) == 24 * 3_600_000 + 30_000
      assert Scheduler.until_next(~U[2026-12-01 23:00:00Z], 3, 60) == 4 * 3_600_000 + 60_000
    end
  end
end

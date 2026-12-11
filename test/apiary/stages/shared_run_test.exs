defmodule Apiary.Stages.SharedRunTest do
  # The entries of a stage with `shared_run: true` run as sessions of one run: what the
  # claim keeps (`Apiary.Stages.claim_sessions!/3`), the step on each session's end
  # (`Apiary.Stages.next_session/2`), the sessions it records, and the run's end at the
  # first outcome that queues no workflow of the stage.
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Findings, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Stages.{Escalation, GateDecision, Session, Withdrawals}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @no_verdict %{"text" => "The run stopped before its verdict.", "action" => "run_again"}

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  defp save!(scope, stages) do
    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, version} = Processes.save(scope, scope.workspace, document)
    version
  end

  defp stage(id, name, sequence, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      },
      extra
    )
  end

  defp build(sequence, extra \\ %{}),
    do: stage(@build, "Build", sequence, Map.merge(%{"shared_run" => true}, extra))

  defp loop(body, rounds \\ 3), do: %{"loop" => %{"rounds" => rounds, "body" => body}}

  defp workflows(names), do: Enum.map(names, &%{"workflow" => &1})

  defp reload(work_item), do: Repo.get!(WorkItem, work_item.id)

  defp runs(work_item),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id,
          order_by: [r.take_in, r.attempt]
      )

  defp sessions(run),
    do: Repo.all(from s in Session, where: s.dispatch_run_id == ^run.id, order_by: s.sequence)

  # The number of approvals at `stage_id` that count (`Apiary.Stages.Withdrawals`).
  defp approvals(work_item, stage_id) do
    from(d in GateDecision,
      as: :decision,
      where: d.work_item_id == ^work_item.id and d.kind == :approve and d.stage_id == ^stage_id
    )
    |> Withdrawals.counted(reload(work_item))
    |> Repo.aggregate(:count)
  end

  defp escalations(work_item),
    do: Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id)

  # The run stores the verdict `verdict` during its session, as a run does through the run
  # API; with `track`, a verdict that proposes that track.
  defp verdict!(run, verdict, track \\ nil) do
    document =
      if track,
        do: %{"verdict" => verdict, "track" => %{"id" => track, "reason" => "A small change."}},
        else: %{"verdict" => verdict}

    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Repo.get!(WorkItem, run.work_item_id),
        "verdict",
        document,
        stage_id: run.stage_id
      )

    :ok
  end

  defp report(run, session, state \\ "succeeded"),
    do: Stages.next_session(run, %{session: session, state: state, reason: nil})

  # What the claim of `run` keeps for its sessions, with the time limits as it read them
  # (`limits`, none to read them now), as `Apiary.Dispatches.Handover` calls it.
  defp claim!(run, limits \\ %{}) do
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, limits)} end)
    run
  end

  # The run, claimed: a save of the process leaves it on its version, where it renews a
  # run that waits.
  defp held!(run) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id), set: [state: :claimed])

    :ok
  end

  defp session_settings(run),
    do: Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.session_settings)

  # The work item taken in at the first stage, and its one run, not ended, claimed with the
  # access level `level`, the level its harness walk resolved.
  defp taken_in!(scope, level \\ :read) do
    work_item = taken_in_fixture(scope)
    run = newest_run(work_item)
    walk!(run, level)
    {work_item, claim!(run)}
  end

  # The workflows whose entry in the stack file the run's walk read has `judges: false`,
  # as the walk's job records them; nil as for a walk made before the column.
  defp non_judging!(run, names) do
    {1, _rows} =
      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
        set: [non_judging_workflows: names]
      )

    :ok
  end

  # A process of Plan, whose gate is none, then `build`: a run of Build is not the take
  # in's run, a run of Explore.
  defp save_after_plan!(scope, build) do
    plan = %{"gate" => %{"kind" => "none"}}

    save!(scope, [
      stage(Processes.new_stage_id(), "Plan", workflows(["plan-the-build"]), plan),
      build
    ])
  end

  # A work item taken in and passed through Plan, and its run of Build, claimed with the
  # level read.
  defp at_build!(scope) do
    passed = fn run, _registered -> verdict!(run, "passed") end
    work_item = scope |> taken_in_fixture() |> end_run!(passed)
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    run = newest_run(work_item)
    walk!(run, :read)
    {work_item, claim!(run)}
  end

  defp walk!(run, level) do
    case Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
           set: [access_level: level]
         ) do
      {0, _rows} ->
        Repo.insert!(%RunHarness{
          dispatch_run_id: run.id,
          state: :resolved,
          origin: :none,
          access_level: level
        })

      {1, _rows} ->
        :ok
    end
  end

  describe "a stage of four workflows and no loop" do
    test "runs as one run of four sessions, each started by the verdict of the one before", %{
      scope: scope
    } do
      names = ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      save!(scope, [
        build(workflows(names)),
        stage(@verify, "Verify", workflows(["verify-a-ticket"]))
      ])

      {work_item, run} = taken_in!(scope)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 0} = run

      for {workflow, session} <- Enum.with_index(tl(names), 2) do
        :ok = verdict!(run, "passed")

        assert {:session, next} = report(run, session - 1)

        assert next == %{
                 session: session,
                 workflow: workflow,
                 model_choice: nil,
                 model_provider_credential_name: nil,
                 time_limit_minutes: 180,
                 type_settings: %{"full_suite" => false},
                 inputs: next.inputs
               }

        assert %{"version" => 1, "work_item" => %{}, "run" => %{}} = next.inputs
        assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
        assert reload(work_item).stage_entry == session - 1
      end

      :ok = verdict!(run, "passed")
      assert report(run, 4) == :end

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      assert runs(work_item) |> Enum.map(& &1.id) == [run.id]

      assert [
               {1, 1, "plan-the-build", "succeeded"},
               {2, 2, "write-acceptance-checks", "succeeded"},
               {3, 3, "implement-changes", "succeeded"},
               {4, 4, "review-changes", "succeeded"}
             ] = for(s <- sessions(run), do: {s.sequence, s.forager_session, s.workflow, s.state})
    end

    # The process has no Explore stage: Build, its first stage, is shared, so the take in's
    # run is a run of Explore and shares its run.
    test "the take in's run of a first stage with shared_run shares its run", %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks))),
        stage(@verify, "Verify", workflows(["verify-a-ticket"]))
      ])

      {work_item, run} = taken_in!(scope)
      assert %DispatchRun{explore: true, stage_id: @build, workflow: "plan-the-build"} = run
      assert %{shared_run: true} = Stages.session_flags(run, :read)
      assert Stages.shared_workflows(run) == ~w(plan-the-build write-acceptance-checks)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      assert runs(work_item) |> Enum.map(& &1.id) == [run.id]
    end

    test "a session with no verdict escalates as a run of today with no verdict", %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)

      # The verdict of the session before does not count again.
      assert report(run, 2) == :end

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(work_item)
      assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)
    end

    test "a session of a workflow that does not judge goes on to the next workflow with no verdict",
         %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {work_item, run} = taken_in!(scope)
      non_judging!(run, ["write-acceptance-checks"])

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)

      # Session 2 stores no verdict: the run goes on in the same run.
      assert {:session, %{session: 3, workflow: "implement-changes"}} = report(run, 2)
      assert %WorkItem{stage_state: :running, stage_entry: 2} = reload(work_item)
      assert escalations(work_item) == []

      :ok = verdict!(run, "passed")
      assert report(run, 3) == :end
      assert %WorkItem{stage_state: :at_gate} = reload(work_item)
      assert runs(work_item) |> Enum.map(& &1.id) == [run.id]
    end

    test "the gate's track is the one a session of a judging workflow proposed, not a later non-judging one",
         %{scope: scope} do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ]

      gate = %{"kind" => "person", "approvers" => "members", "tracks" => ~w(standard fast-track)}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          build(workflows(~w(plan-the-build write-acceptance-checks)), %{"gate" => gate})
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      {work_item, run} = taken_in!(scope)
      non_judging!(run, ["write-acceptance-checks"])

      :ok = verdict!(run, "passed", "standard")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)

      # The session that does not judge pushes a newer verdict with another track.
      :ok = verdict!(run, "passed", "fast-track")
      assert report(run, 2) == :end

      work_item = reload(work_item)
      assert %WorkItem{stage_state: :at_gate} = work_item
      assert Stages.proposed_track(work_item) == "standard"

      # With a walk that lists no workflow, both sessions judge: the newest track counts.
      non_judging!(run, [])
      assert Stages.proposed_track(work_item) == "fast-track"

      # An approval with no track chosen records the track of the judging session.
      non_judging!(run, ["write-acceptance-checks"])
      assert {:ok, _done} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      assert [%GateDecision{track: "standard"}] =
               Repo.all(
                 from d in GateDecision,
                   where: d.work_item_id == ^work_item.id and d.kind == :approve
               )
    end

    test "no track of a run whose session failed or was cancelled is proposed, before its exit and after it",
         %{scope: scope} do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ]

      gate = %{"kind" => "person", "approvers" => "members", "tracks" => ~w(standard fast-track)}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          build(workflows(~w(plan-the-build write-acceptance-checks)), %{"gate" => gate})
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      for state <- ~w(failed cancelled) do
        {work_item, run} = taken_in!(scope)
        registered = registered!(scope, run)

        :ok = verdict!(run, "passed", "standard")
        assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)

        # Session 2 proposes Fast track, then fails or is cancelled. The step on that report
        # ends the run, which reads as stopped from then on: session 1's track does not
        # count either, before the run's exit and after it.
        :ok = verdict!(run, "passed", "fast-track")
        assert report(run, 2, state) == :end
        assert Stages.proposed_track(reload(work_item)) == nil

        exited!(run, registered, %{state: state, exit_state: state, outcome_state: nil})
        assert Stages.proposed_track(reload(work_item)) == nil
      end
    end

    test "a session of a workflow that does not judge, as the last entry, escalates with no verdict",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])

      {work_item, run} = taken_in!(scope)
      non_judging!(run, ["write-acceptance-checks"])

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      assert report(run, 2) == :end

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(work_item)
      assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)
    end

    test "a walk made before the column, or that lists other workflows, escalates as today",
         %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      for non_judging <- [nil, ["implement-changes"]] do
        {work_item, run} = taken_in!(scope)
        non_judging!(run, non_judging)

        :ok = verdict!(run, "passed")
        assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
        assert report(run, 2) == :end

        assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(work_item)
        assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)
      end
    end

    test "a run that exits with no verdict reads whether its newest session's workflow judges",
         %{scope: scope} do
      save_after_plan!(
        scope,
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      )

      # The run's first workflow does not judge; its second, the newest session's, judges.
      {work_item, run} = at_build!(scope)
      registered = registered!(scope, run)
      non_judging!(run, ["plan-the-build"])

      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      exited!(run, registered)

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(work_item)
      assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)

      # The newest session's workflow does not judge: the next entry is a new run.
      {work_item, run} = at_build!(scope)
      registered = registered!(scope, run)
      non_judging!(run, ["write-acceptance-checks"])

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      exited!(run, registered)

      assert %WorkItem{stage_state: :running, stage_entry: 2} = reload(work_item)
      assert [_plan, _shared, %DispatchRun{workflow: "implement-changes"}] = runs(work_item)
      assert escalations(work_item) == []
    end

    test "without shared_run, a run of a workflow that does not judge queues the next entry's run",
         %{scope: scope} do
      save_after_plan!(
        scope,
        stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
      )

      {work_item, run} = at_build!(scope)
      non_judging!(run, ["plan-the-build", "write-acceptance-checks"])

      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item

      assert [
               _plan,
               %DispatchRun{id: first},
               %DispatchRun{workflow: "write-acceptance-checks"} = next
             ] =
               runs(work_item)

      assert first == run.id
      assert escalations(work_item) == []

      # The last entry stops the stage with no verdict, though its workflow does not judge.
      walk!(next, :read)
      non_judging!(next, ["plan-the-build", "write-acceptance-checks"])
      work_item = end_run!(work_item, nil)

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = work_item
      assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)
    end

    test "without shared_run, a later run of a workflow that does not judge leaves the earlier run's track",
         %{scope: scope} do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ]

      gate = %{"kind" => "person", "approvers" => "members", "tracks" => ~w(standard fast-track)}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          stage(Processes.new_stage_id(), "Plan", workflows(["plan-the-build"]), %{
            "gate" => %{"kind" => "none"}
          }),
          stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)), %{
            "gate" => gate
          })
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      {work_item, _run} = at_build!(scope)

      work_item =
        end_run!(work_item, fn run, _registered -> verdict!(run, "passed", "standard") end)

      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item

      next = newest_run(work_item)
      assert %DispatchRun{workflow: "write-acceptance-checks"} = next
      walk!(next, :read)
      non_judging!(next, ["write-acceptance-checks"])

      work_item =
        end_run!(work_item, fn run, _registered -> verdict!(run, "passed", "fast-track") end)

      assert %WorkItem{stage_state: :at_gate} = work_item
      assert Stages.proposed_track(work_item) == "standard"
    end

    test "a failed session stops the run as a run of today that ended without a result", %{
      scope: scope
    } do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)

      assert report(run, 1, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 0} = reload(work_item)

      assert [
               %Escalation{
                 cause: :run_stopped,
                 points: [
                   %{
                     "text" => "The run stopped: it ended without a result.",
                     "action" => "run_again"
                   }
                 ]
               }
             ] = escalations(work_item)
    end

    test "a session that pushed a verdict and then failed or was cancelled stopped: its verdict does not count",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])

      for {state, reason} <- [{"failed", nil}, {"cancelled", "interrupted"}],
          value <- ["passed", "changes-requested"] do
        {work_item, run} = taken_in!(scope)
        :ok = verdict!(run, value)

        assert Stages.next_session(run, %{session: 1, state: state, reason: reason}) == :end
        assert %WorkItem{stage_state: :escalated, stage_entry: 0} = reload(work_item)
        assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] = escalations(work_item)
        assert [%Session{sequence: 1}] = sessions(run)
      end
    end

    test "a run that stopped after its last session pushed passed does not go on", %{
      scope: scope
    } do
      save_after_plan!(
        scope,
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      )

      stopped = [
        %{state: "failed", exit_state: "failed", outcome_state: "failed"},
        %{
          state: "lost",
          exit_state: "lost",
          exit_reason: "session_lost",
          outcome_state: "failed"
        },
        %{state: "cancelled", exit_state: "cancelled", exit_reason: "timeout", outcome_state: nil}
      ]

      for exit <- stopped do
        {work_item, run} = at_build!(scope)
        registered = registered!(scope, run)

        :ok = verdict!(run, "passed")
        assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
        :ok = verdict!(run, "passed")
        exited!(run, registered, exit)

        assert %WorkItem{stage_state: :escalated, stage_entry: 1} = work_item = reload(work_item)
        assert [%Escalation{cause: :run_stopped, points: [point]}] = escalations(work_item)

        # Why it stopped where there is a cause, else that it stopped before its verdict.
        if exit[:exit_reason] == "session_lost" do
          assert point == %{
                   "text" =>
                     "The run stopped: it was lost, because its machine stopped responding. " <>
                       "Nothing in #{work_item.target_path} needs to change.",
                   "action" => "run_again"
                 }
        else
          assert point == @no_verdict
        end
      end

      # The same verdicts from a run that exited completed go on to the next entry.
      {work_item, run} = at_build!(scope)
      registered = registered!(scope, run)
      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      :ok = verdict!(run, "passed")
      exited!(run, registered)

      assert %WorkItem{stage_state: :running, stage_entry: 2} = reload(work_item)
      assert escalations(work_item) == []
    end
  end

  describe "the run's backstop at a next session" do
    test "moves to the answer and the next session's setup, limit and margin, once", %{
      scope: scope
    } do
      save!(scope, [build(workflows(~w(plan-the-build review-changes)))])
      {_work_item, run} = taken_in!(scope)

      # The run attached, with its backstop a minute from now.
      backstop_at = DateTime.add(DateTime.utc_now(), 60, :second)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
          set: [backstop_at: backstop_at]
        )

      :ok = verdict!(run, "passed")
      assert {:session, %{time_limit_minutes: 180}} = report(run, 1)

      # From the time session 1 stored its answer: 30 minutes of setup, the limit of 180
      # and 90 of margin.
      [answered, _next] = sessions(run)
      extended = DateTime.add(answered.updated_at, (30 + 180 + 90) * 60, :second)
      assert Repo.get_by!(Run, dispatch_run_id: run.id).backstop_at == extended

      # A repeat of the report returns the stored answer and moves nothing.
      assert {:session, _next} = report(run, 1)
      assert Repo.get_by!(Run, dispatch_run_id: run.id).backstop_at == extended
    end
  end

  describe "a stage with a loop" do
    test "a session with no verdict in the loop runs the next workflow of the ring; changes requested run round 2, and round 3 ends the run with the escalation",
         %{scope: scope} do
      save!(scope, [
        build(
          workflows(~w(plan-the-build write-acceptance-checks)) ++
            [loop(workflows(~w(implement-changes review-changes)))]
        )
      ])

      {work_item, run} = taken_in!(scope, :write)

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, type_settings: %{"full_suite" => false}}} = report(run, 1)
      :ok = verdict!(run, "passed")

      assert {:session,
              %{session: 3, workflow: "implement-changes", type_settings: %{"full_suite" => true}}} =
               report(run, 2)

      # implement-changes stores no verdict: the ring runs review-changes.
      assert {:session,
              %{session: 4, workflow: "review-changes", type_settings: %{"full_suite" => true}}} =
               report(run, 3)

      for {round, session} <- [{2, 5}, {3, 7}] do
        :ok = verdict!(run, "changes-requested")

        assert {:session, %{session: ^session, workflow: "implement-changes"}} =
                 report(run, session - 1)

        assert %WorkItem{stage_round: ^round, loop_entry: 0} = reload(work_item)

        assert {:session, %{workflow: "review-changes"}} = report(run, session)
      end

      :ok = verdict!(run, "changes-requested")
      assert report(run, 8) == :end

      assert %WorkItem{stage_state: :escalated, stage_round: 3} = reload(work_item)
      assert [%Escalation{cause: :round_limit}] = escalations(work_item)
      assert length(runs(work_item)) == 1
    end

    test "a session's time limit is its workflow's in the time limits", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])

      {:ok, _limit} =
        Apiary.TimeLimits.put_limit(scope, :workspace, "write-acceptance-checks", 45)

      {_work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{time_limit_minutes: 45}} = report(run, 1)
    end

    test "a time limit saved after the claim changes nothing for the run", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])

      {:ok, _limit} =
        Apiary.TimeLimits.put_limit(scope, :workspace, "write-acceptance-checks", 45)

      {_work_item, run} = taken_in!(scope)

      {:ok, _limit} =
        Apiary.TimeLimits.put_limit(scope, :workspace, "write-acceptance-checks", 300)

      :ok = verdict!(run, "passed")
      assert {:session, %{time_limit_minutes: 45}} = report(run, 1)
    end

    test "the claim keeps each entry's settings, by its place, and the run's first session, for a write run",
         %{scope: scope} do
      save!(scope, [
        build([
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "implement-changes", "first_attempt" => true},
          loop(workflows(~w(implement-changes review-changes)))
        ])
      ])

      {:ok, _limit} = Apiary.TimeLimits.put_limit(scope, :workspace, "implement-changes", 60)
      {_work_item, run} = taken_in!(scope, :write)

      assert session_settings(run) == %{
               "0" => %{
                 "workflow" => "plan-the-build",
                 "time_limit_minutes" => 180,
                 "type_settings" => %{"full_suite" => false}
               },
               "1" => %{
                 "workflow" => "implement-changes",
                 "time_limit_minutes" => 60,
                 "type_settings" => %{"full_suite" => true}
               },
               "2.0" => %{
                 "workflow" => "implement-changes",
                 "time_limit_minutes" => 60,
                 "type_settings" => %{"full_suite" => true}
               },
               "2.1" => %{
                 "workflow" => "review-changes",
                 "time_limit_minutes" => 180,
                 "type_settings" => %{"full_suite" => true}
               }
             }

      assert [%Session{sequence: 1, forager_session: nil, stage_entry: 0, round: 1} = first] =
               sessions(run)

      assert first.workflow == "plan-the-build"
      assert Stages.shared_workflows(run) == ~w(plan-the-build implement-changes review-changes)
    end

    test "a second claim of the run replaces what the first kept", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {_work_item, run} = taken_in!(scope)
      [%Session{id: first_id}] = sessions(run)

      # The lease of the first claim lapsed, and the run is claimed again with other limits.
      claim!(run, %{"plan-the-build" => 30, "write-acceptance-checks" => 90})

      assert %{"0" => %{"time_limit_minutes" => 30}, "1" => %{"time_limit_minutes" => 90}} =
               session_settings(run)

      assert [%Session{sequence: 1, forager_session: nil} = again] = sessions(run)
      refute again.id == first_id

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, time_limit_minutes: 90}} = report(run, 1)
    end

    test "an entry with first_attempt of a write run runs the full suite after its session",
         %{scope: scope} do
      save!(scope, [
        build([
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "implement-changes", "first_attempt" => true}
        ])
      ])

      {_work_item, run} = taken_in!(scope, :write)
      :ok = verdict!(run, "passed")

      assert {:session, %{workflow: "implement-changes", type_settings: %{"full_suite" => true}}} =
               report(run, 1)
    end

    test "a run that reads or does not push runs no full suite after any session", %{
      scope: scope
    } do
      for level <- [:read, :write_no_push] do
        %{scope: scope} = if level == :read, do: %{scope: scope}, else: sign_up_fixture()

        save!(scope, [
          build([
            %{"workflow" => "plan-the-build"},
            %{"workflow" => "implement-changes", "first_attempt" => true},
            loop(workflows(~w(implement-changes review-changes)))
          ])
        ])

        {_work_item, run} = taken_in!(scope, level)

        assert session_settings(run) |> Map.values() |> Enum.map(& &1["type_settings"]) ==
                 List.duplicate(%{"full_suite" => false}, 4)

        :ok = verdict!(run, "passed")

        assert {:session,
                %{workflow: "implement-changes", type_settings: %{"full_suite" => false}}} =
                 report(run, 1)
      end
    end

    # A run of the example domain has no type settings, so no session has full_suite, even
    # where a software factory's run would run the full suite.
    test "a run of a workspace of another domain has no type settings in any session", %{
      scope: scope
    } do
      scope = with_domain(scope, "example")

      save!(scope, [
        build([
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "implement-changes", "first_attempt" => true},
          loop(workflows(~w(implement-changes review-changes)))
        ])
      ])

      {_work_item, run} = taken_in!(scope, :write)

      assert %{shared_run: true, type_settings: nil} = Stages.session_flags(run, :write)
      assert map_size(session_settings(run)) == 4

      for {_place, settings} <- session_settings(run) do
        assert settings["type_settings"] == nil
        refute Map.has_key?(settings, "full_suite")
      end

      :ok = verdict!(run, "passed")
      assert {:session, next} = report(run, 1)
      assert %{workflow: "implement-changes", type_settings: nil} = next
      refute Map.has_key?(next, :full_suite)
    end
  end

  describe "a repeat and the errors" do
    setup %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)
      %{work_item: work_item, run: run}
    end

    test "a repeat for the same session returns the stored result and steps once", %{
      work_item: work_item,
      run: run
    } do
      :ok = verdict!(run, "passed")
      assert {:session, first} = report(run, 1)
      placed = Map.take(reload(work_item), [:stage_entry, :stage_state, :stage_round])

      assert report(run, 1) == {:session, first}
      assert Map.take(reload(work_item), [:stage_entry, :stage_state, :stage_round]) == placed
      assert length(sessions(run)) == 2

      # The second session stores no verdict: the stage escalates once.
      assert report(run, 2) == :end
      assert report(run, 2) == :end
      assert length(escalations(work_item)) == 1
      assert length(sessions(run)) == 2
    end

    test "a lower session is a mismatch, and a session after the end is an error", %{run: run} do
      :ok = verdict!(run, "passed")
      assert {:session, _next} = report(run, 3)
      assert report(run, 2) == {:error, :session_mismatch}
      assert report(run, 4) == :end
      assert report(run, 1) == {:error, :session_mismatch}
      assert report(run, 5) == {:error, :run_ended}
    end

    test "an ended run, and one a member cancelled, are an error", %{scope: scope, run: run} do
      Apiary.RunEventsFixtures.run_fixture(scope, %{
        dispatch_run_id: run.id,
        cancel_requested_at: DateTime.utc_now()
      })

      assert report(run, 1) == {:error, :run_cancelled}

      run |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()
      assert report(run, 1) == {:error, :run_ended}
      assert [%Session{sequence: 1, forager_session: nil, response: nil}] = sessions(run)
    end

    test "a newer process version changes nothing for the run; once its sessions end, the stage goes on in the newer one",
         %{scope: scope, work_item: work_item, run: run} do
      :ok = held!(run)
      :ok = verdict!(run, "passed")

      for sequence <- [
            for(
              name <- ~w(plan-the-build write-acceptance-checks),
              do: %{"workflow" => name, "machine" => "default"}
            ),
            workflows(~w(plan-the-build review-changes write-acceptance-checks)),
            workflows(~w(plan-the-build))
          ] do
        save!(scope, [build(sequence), stage(@verify, "Verify", workflows(["verify-a-ticket"]))])
      end

      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)
      assert %WorkItem{stage_entry: 1, stage_state: :running} = reload(work_item)

      # The newest version's Build does not run the session's workflow, so Build starts
      # again there.
      :ok = verdict!(run, "passed")
      assert report(run, 2) == :end
      %{id: version_id} = Processes.current(scope.workspace)

      assert %DispatchRun{
               workflow: "plan-the-build",
               stage_entry: 0,
               process_version_id: ^version_id
             } = newest_run(work_item)

      assert escalations(work_item) == []
    end

    test "a next entry with no settings the claim kept ends the run, and nothing is written",
         %{work_item: work_item, run: run} do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
          set: [session_settings: Map.delete(session_settings(run), "1")]
        )

      :ok = verdict!(run, "passed")

      assert report(run, 1) == {:error, :run_ended}
      assert [%Session{sequence: 1, forager_session: nil, response: nil}] = sessions(run)
      assert %WorkItem{stage_entry: 0, stage_state: :running} = reload(work_item)
      assert escalations(work_item) == []
    end

    test "a run that no claim of a shared stage registered is not found", %{scope: scope} do
      work_item = taken_in_fixture(scope)
      run = newest_run(work_item)

      :ok = verdict!(run, "passed")
      assert report(run, 1) == {:error, :not_found}
      assert sessions(run) == []
      assert reload(work_item).stage_entry == 0
    end

    test "a report of another form is an error", %{run: run} do
      assert Stages.next_session(run, %{session: 1, state: "paused", reason: nil}) ==
               {:error, :invalid_request}

      assert Stages.next_session(run, %{session: 0, state: "succeeded"}) ==
               {:error, :invalid_request}

      assert Stages.next_session(run, %{session: 1, state: "failed", reason: 3}) ==
               {:error, :invalid_request}
    end
  end

  describe "a run that pauses" do
    test "in its second session continues that session's entry, and its next session steps on",
         %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)

      # The run ends at its model keys' limit in session 2, and its continuation is queued
      # (`Apiary.Dispatches.requeue_for_pause/2`).
      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert %DispatchRun{
               workflow: "write-acceptance-checks",
               stage_entry: 1,
               loop_entry: nil,
               round: 1
             } = continuation

      walk!(continuation, :read)
      continuation = claim!(continuation)

      assert [%Session{sequence: 1, workflow: "write-acceptance-checks", stage_entry: 1}] =
               sessions(continuation)

      :ok = verdict!(continuation, "passed")

      assert {:session, %{session: 2, workflow: "implement-changes"}} =
               report(continuation, 1)

      assert %WorkItem{stage_entry: 2, stage_state: :running} = reload(work_item)
    end

    # The trigger take_in (`Apiary.Dispatches.take_in_run?/1`) stays on the take in's run
    # requeued at its first session's place, and not on one requeued at a later round.
    test "keeps the take in's trigger at the first session's place, not at a later round", %{
      scope: scope
    } do
      save!(scope, [build([loop(workflows(~w(plan-the-build review-changes)))])])
      {_work_item, run} = taken_in!(scope)
      assert %DispatchRun{explore: true, attempt: 1} = run
      assert Apiary.Dispatches.take_in_run?(run)

      pause! = fn paused ->
        {:ok, continuation} =
          Repo.transact(fn ->
            paused
            |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
            |> Repo.update!()
            |> Apiary.Dispatches.requeue_for_pause(nil, nil)
          end)

        continuation
      end

      # Paused in session 1: the continuation runs round 1's first entry again.
      first = pause!.(run)

      assert %DispatchRun{attempt: 2, round: 1, loop_entry: 0, explore: true} = first
      assert first.continues_id == run.id
      assert Apiary.Dispatches.take_in_run?(first)

      # Round 2 of the loop starts plan-the-build again, in the same run.
      walk!(first, :read)
      first = claim!(first)
      assert {:session, %{session: 2, workflow: "review-changes"}} = report(first, 1)
      :ok = verdict!(first, "changes-requested")
      assert {:session, %{session: 3, workflow: "plan-the-build"}} = report(first, 2)

      # Paused there: the continuation is at round 2, a later place, with no trigger.
      later = pause!.(first)

      assert %DispatchRun{attempt: 3, round: 2, loop_entry: 0, explore: true} = later
      refute Apiary.Dispatches.take_in_run?(later)
    end

    test "in review-changes continues at write, so the next implement-changes can push",
         %{scope: scope} do
      save!(scope, [
        build([
          loop([
            %{"workflow" => "implement-changes"},
            %{"workflow" => "review-changes", "access" => "read"}
          ])
        ])
      ])

      {_work_item, run} = taken_in!(scope, :write)
      assert {:session, %{session: 2, workflow: "review-changes"}} = report(run, 1)

      # The run pauses in review-changes, and its continuation is queued there.
      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert %DispatchRun{workflow: "review-changes", stage_entry: 0, loop_entry: 1} =
               continuation

      # The walk of review-changes resolves read, and its harness declares write for
      # implement-changes: the continuation still writes.
      walk!(continuation, :read)

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^continuation.id),
          set: [workflow_levels: %{"implement-changes" => :write, "review-changes" => :write}]
        )

      assert Apiary.Runs.RunCredentials.run_access(continuation) == :write

      continuation = claim!(continuation)
      :ok = verdict!(continuation, "changes-requested")

      assert {:session, %{session: 2, workflow: "implement-changes"}} =
               report(continuation, 1)
    end

    # The session ids of the run's sessions: each writes its transcript at a path of its id.
    @session_ids %{1 => "a1b2c3d4", 2 => "e5f6a7b8"}

    defp transcript_path(session),
      do: "~/.claude/projects/-workspace/#{@session_ids[session]}.jsonl"

    defp transcript(session, bytes),
      do: %{
        "session" => session,
        "session_id" => @session_ids[session],
        "path" => transcript_path(session),
        "offset" => 0,
        "bytes" => Base.encode64(bytes)
      }

    # The registered run of `run`, which ran a session for each of `ran`, each with a
    # transcript chunk unless it is one of `silent`, and paused at its model keys' limit in
    # the last of them; then its run of the queue ended and continued, as
    # `Apiary.Dispatches.RunEnd` does. Each session started on its runtime in `runtimes`,
    # by session number, else on `claude`. The registered run and the continuation.
    defp paused_in!(scope, run, ran, silent \\ [], runtimes \\ %{}) do
      registered =
        Apiary.RunEventsFixtures.run_fixture(scope, %{
          dispatch_run_id: run.id,
          node_run_id: run.run_id,
          registered_at: DateTime.utc_now(),
          registration_labels: %{},
          registration_about: %{},
          registration_digest: :crypto.hash(:sha256, "registration"),
          registration_interval_seconds: 30,
          registration_answer_digest: Apiary.Policy.Render.digest(~s({"version":1}))
        })

      paused = List.last(ran)

      # Each later session's chunk has a lower sequence than the chunk of the session
      # before it, so a chunk of an earlier session is the run's newest.
      chunks =
        for session <- ran,
            session not in silent,
            do: {10 - session, "session.transcript", transcript(session, ~s({"s":#{session}}\n))}

      exits =
        for session <- ran do
          state = if session == paused, do: "paused", else: "succeeded"
          reason = if session == paused, do: "model_key_limit"
          data = %{"session" => session, "state" => state, "exit_code" => 1, "reason" => reason}
          {10 + session, "session.exited", data}
        end

      # The runtime of the last session is the paused run's (`runs.runtime`).
      starts =
        for session <- ran do
          data = %{"session" => session, "runtime" => Map.get(runtimes, session, "claude")}
          {session, "session.started", Apiary.RunEventsFixtures.session_started_data(data)}
        end

      exited = %{"state" => "paused", "reason" => "model_key_limit", "exit_code" => 143}
      Apiary.RunEventsFixtures.events_fixture(registered, starts ++ chunks ++ exits)
      Apiary.RunEventsFixtures.event_fixture(registered, 20, "run.exited", exited)
      assert {:ok, %Run{state: "paused"}} = Apiary.Runs.Projector.project(registered)

      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      {Repo.get!(Run, registered.id), continuation}
    end

    test "in its second session of three resumes the second session", %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {_work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)

      # Session 1 ran on Claude Code, and session 2 on Codex.
      {paused, continuation} =
        paused_in!(scope, run, [1, 2], [], %{1 => "claude", 2 => "codex"})

      assert paused.paused_session == 2
      assert paused.runtime == "codex"
      assert %{session_id: "a1b2c3d4"} = Apiary.Runs.Transcript.last(paused.id)

      # The continuation starts at session 2's entry, and resumes session 2's transcript on
      # session 2's runtime alone.
      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1} = continuation

      assert %{"session_id" => "e5f6a7b8", "path" => path} =
               Apiary.Runs.Transcript.resume_at_claim(continuation, "codex")

      assert path == transcript_path(2)
      assert Apiary.Runs.Transcript.resume_at_claim(continuation, "claude") == nil

      walk!(continuation, :read)

      assert [%Session{sequence: 1, workflow: "write-acceptance-checks"}] =
               continuation |> claim!() |> sessions()
    end

    test "in its second session on Claude Code after a first on Codex resumes on Claude Code alone",
         %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {_work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2}} = report(run, 1)

      {paused, continuation} =
        paused_in!(scope, run, [1, 2], [], %{1 => "codex", 2 => "claude"})

      assert paused.runtime == "claude"

      assert %{"session_id" => "e5f6a7b8", "path" => path} =
               Apiary.Runs.Transcript.resume_at_claim(continuation, "claude")

      assert path == transcript_path(2)
      assert Apiary.Runs.Transcript.resume_at_claim(continuation, "codex") == nil
    end

    test "in a second session that wrote no transcript starts that session afresh", %{
      scope: scope
    } do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {_work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2}} = report(run, 1)

      {paused, continuation} = paused_in!(scope, run, [1, 2], [2])
      assert paused.paused_session == 2

      # Session 1's transcript is there, but the continuation resumes no session: it runs
      # session 2's workflow in a new session.
      assert Apiary.Runs.Transcript.last(paused.id) != nil
      assert Apiary.Runs.Transcript.resume_at_claim(continuation, "claude") == nil
      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1} = continuation
    end

    test "in its second session, claimed through the handover, stores the resume of that session",
         %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {_work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2}} = report(run, 1)

      {paused, continuation} = paused_in!(scope, run, [1, 2])
      assert paused.runtime == "claude"
      walk!(continuation, :read)

      # The claim forms the run settings of session 2's workflow, which has no model
      # choice: the catalogue's runtime, the runtime session 2 ran on.
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)

      %{dispatch_run: claimed, run: registered} =
        Apiary.DispatchedRunsFixtures.handed_over(scope, key, continuation, %{})

      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1} = claimed
      assert registered.run_settings["runtime"] == paused.runtime

      assert %{"run_id" => run_id, "session_id" => "e5f6a7b8", "path" => path} =
               registered.resume

      assert {run_id, path} == {paused.node_run_id, transcript_path(2)}
    end
  end

  describe "the end of a run after a session" do
    setup %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)

      ended =
        run
        |> Ecto.Changeset.change(state: :ended, end_cause: :ticket_gone, result_outcome: :error)
        |> Repo.update!()

      %{work_item: work_item, run: ended}
    end

    test "is unknown for a run that registered no start, though an earlier claim kept its first session",
         %{work_item: work_item, run: run} do
      assert [%Session{sequence: 1}] = sessions(run)
      assert Stages.ended_after_session(run) == nil

      assert Apiary.Stages.StopCause.text(run, reload(work_item)) ==
               "The run did not start, because the work item's ticket is no longer in Qory Apiary.\n" <>
                 "Close the work item, or take the ticket in again."
    end

    test "is the newest session of a run that registered a start", %{
      work_item: work_item,
      run: run
    } do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
          set: [started_at: DateTime.utc_now()]
        )

      # The run started no session yet: it ended before its first session, and did not
      # start it.
      assert Stages.ended_after_session(run) == nil
      assert Stages.awaited_first_session?(run)

      assert Apiary.Stages.StopCause.text(run, reload(work_item)) =~
               "The run did not start, because the work item's ticket is no longer in Qory Apiary."

      # Its events start session 1. The step after it could not form the next input, so
      # the report of session 1 was not stored.
      registered = Repo.get_by!(Run, dispatch_run_id: run.id)

      Apiary.RunEventsFixtures.events_fixture(registered, [
        {1, "session.started", Apiary.RunEventsFixtures.session_started_data()}
      ])

      assert Stages.ended_after_session(run) == 1
      refute Stages.awaited_first_session?(run)

      assert Apiary.Stages.StopCause.text(run, reload(work_item)) ==
               "The work item's ticket is no longer in Qory Apiary, so the run ended after session 1.\n" <>
                 "Close the work item, or take the ticket in again."

      assert Apiary.Stages.StopCause.text(%{run | end_cause: :inputs_invalid}, reload(work_item)) ==
               "A value in the ticket or the work item breaks a rule for the input of the next session, such as its size limit, so the run ended after session 1.\n" <>
                 "Whoever can edit the ticket where it comes from shortens or corrects it, then takes it in again."
    end
  end

  test "a run of a stage without shared_run is not found, and runs one entry as today", %{
    scope: scope
  } do
    save!(scope, [
      stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
    ])

    {work_item, run} = taken_in!(scope)
    :ok = verdict!(run, "passed")
    assert report(run, 1) == {:error, :not_found}

    assert Stages.next_session(Ecto.UUID.generate(), %{session: 1, state: "succeeded"}) ==
             {:error, :not_found}

    assert reload(work_item).stage_entry == 0
    assert sessions(run) == []
    assert session_settings(run) == nil
  end

  # The registered run of `run`, claimed again after it, as a claim writes the run record
  # before it keeps what the sessions read.
  defp registered!(scope, run) do
    registered = Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: run.id})
    claim!(run)
    registered
  end

  # qory closes the run: its exit, with the registered run's columns `changes` changes,
  # settled as the projection settles it.
  defp exited!(run, registered, changes \\ %{}) do
    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: "completed",
      exit_state: "completed",
      started_at: DateTime.add(now, -90, :second),
      exited_at: DateTime.add(now, -60, :second),
      outcome_state: "succeeded",
      outcome_time: DateTime.add(now, -60, :second),
      outcome_received_at: DateTime.add(now, -30, :second),
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Ecto.Changeset.change(changes)
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
  end

  describe "the sessions a page reads (run_sessions/1)" do
    test "each session in order, with the verdict it stored and its times", %{scope: scope} do
      save!(scope, [
        build(
          workflows(~w(plan-the-build)) ++ [loop(workflows(~w(implement-changes review-changes)))]
        )
      ])

      {_work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert {:session, %{workflow: "review-changes"}} = report(run, 2)
      :ok = verdict!(run, "changes-requested")
      assert {:session, %{session: 4, workflow: "implement-changes"}} = report(run, 3)

      # Session 1's record has its times; the others have none, so their rows' times stand.
      started = ~U[2026-11-02 09:00:00.000000Z]
      ended = ~U[2026-11-02 09:10:00.000000Z]

      Repo.insert!(%Apiary.Runs.SessionRecord{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: registered.id,
        dispatch_run_id: run.id,
        work_item_id: run.work_item_id,
        session_number: 1,
        started_at: started,
        ended_at: ended
      })

      assert Stages.run_sessions([]) == %{}
      assert Stages.run_sessions(["rn_none"]) == %{}

      id = registered.public_id
      assert %{^id => sessions} = Stages.run_sessions([id])
      [one, two, three, four] = sessions

      assert %{workflow: "plan-the-build", round: 1, loop_entry: nil, state: "succeeded"} = one
      assert %{verdict: :passed, started_at: ^started, ended_at: ^ended} = one

      # Qory Apiary's clock stamped the rows: the machine's times are for display only.
      assert %DateTime{} = one.stamped_from
      assert %DateTime{} = one.stamped_to
      refute one.stamped_from == started
      refute one.stamped_to == ended
      assert DateTime.compare(one.stamped_from, one.stamped_to) != :gt
      assert DateTime.compare(one.stamped_to, two.stamped_from) != :gt

      assert %{workflow: "implement-changes", round: 1, loop_entry: 0, verdict: nil} = two
      assert %DateTime{} = two.ended_at
      assert %{workflow: "review-changes", round: 1, loop_entry: 1, verdict: :failed} = three

      assert %{workflow: "implement-changes", round: 2, state: nil, ended_at: nil} = four
      assert %{stamped_to: nil, stamped_from: %DateTime{}} = four
      assert %{verdict: nil, started_at: %DateTime{}} = four
    end
  end

  describe "the session that sent a run API request (request_session/2)" do
    setup %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build implement-changes review-changes)))])
      {_work_item, run} = taken_in!(scope)
      Repo.delete_all(from s in Session, where: s.dispatch_run_id == ^run.id)
      %{run: run}
    end

    defp row!(run, sequence, forager_session, workflow) do
      Repo.insert!(%Session{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        dispatch_run_id: run.id,
        sequence: sequence,
        forager_session: forager_session,
        stage_entry: sequence - 1,
        round: 1,
        workflow: workflow
      })
    end

    test "is nil for a run with no sessions, and the workflow is the run's", %{run: run} do
      for number <- [nil, 0, 1, 7] do
        assert Stages.request_session(run, number) == nil
        assert Stages.session_workflow(run, number) == run.workflow
      end
    end

    test "is the row with Forager's number, never the row with that sequence", %{run: run} do
      # Forager's numbers differ from the sequences.
      row!(run, 1, 2, "plan-the-build")
      row!(run, 2, 3, "implement-changes")
      row!(run, 3, nil, "review-changes")

      assert %Session{sequence: 1} = Stages.request_session(run, 2)
      assert %Session{sequence: 2} = Stages.request_session(run, 3)
      assert Stages.session_workflow(run, 2) == "plan-the-build"
      assert Stages.session_workflow(run, 3) == "implement-changes"

      # No row has Forager's number 1, and other rows have higher numbers: the newest row.
      assert %Session{sequence: 3} = Stages.request_session(run, 1)
    end

    test "is the newest session for no number and for 0", %{run: run} do
      row!(run, 1, 1, "plan-the-build")
      row!(run, 2, 2, "implement-changes")

      for number <- [nil, 0] do
        assert %Session{sequence: 2} = Stages.request_session(run, number)
        assert Stages.session_workflow(run, number) == "implement-changes"
      end
    end

    test "is the open session for a number above every reported one", %{run: run} do
      row!(run, 1, nil, "plan-the-build")
      assert %Session{sequence: 1} = Stages.request_session(run, 1)

      Repo.delete_all(from s in Session, where: s.dispatch_run_id == ^run.id)
      row!(run, 1, 1, "plan-the-build")
      row!(run, 2, nil, "implement-changes")
      row!(run, 3, 2, "review-changes")

      assert %Session{sequence: 2} = Stages.request_session(run, 7)
      assert Stages.session_workflow(run, 7) == "implement-changes"
    end

    test "is the newest session for a number above every reported one of a run with no open session",
         %{run: run} do
      row!(run, 1, 1, "plan-the-build")
      row!(run, 2, 2, "implement-changes")

      assert %Session{sequence: 2} = Stages.request_session(run, 7)
    end
  end

  describe "the runs of a shared stage (shared_sequences/1)" do
    setup %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build review-changes)))])

      {_work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)
      %{run: run, id: registered.public_id}
    end

    test "are the runs of a shared stage, each with the sequence of its process version",
         %{scope: scope, run: run, id: id} do
      :ok = held!(run)
      first = workflows(~w(plan-the-build review-changes))

      assert Stages.shared_sequences([]) == %{}
      assert Stages.shared_sequences(["rn_none"]) == %{}
      assert Stages.shared_sequences([id, "rn_none"]) == %{id => first}

      # A later version of the process with another sequence: a run claimed under it has
      # that sequence, and the first run keeps the sequence of its version.
      save!(scope, [build(workflows(~w(plan-the-build)))])
      {_work_item, run} = taken_in!(scope)
      second = registered!(scope, run).public_id

      assert Stages.shared_sequences([id, second]) == %{
               id => first,
               second => workflows(~w(plan-the-build))
             }
    end

    test "give a stage with no sequence an empty one", %{run: run, id: id} do
      version = Repo.get!(Processes.Version, run.process_version_id)

      stages =
        for stage <- version.document["stages"],
            do: if(stage["id"] == run.stage_id, do: Map.delete(stage, "sequence"), else: stage)

      {1, nil} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [document: %{version.document | "stages" => stages}]
        )

      assert Stages.shared_sequences([id]) == %{id => []}
    end

    test "leave out a run whose stage its process version does not have", %{run: run, id: id} do
      assert Map.keys(Stages.shared_sequences([id])) == [id]

      {1, nil} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [stage_id: "st_zzzzzzzzzz"]
        )

      assert Stages.shared_sequences([id]) == %{}
    end

    test "leave out a run with no process version, and read no version for it", %{
      run: run,
      id: id
    } do
      assert Map.keys(Stages.shared_sequences([id])) == [id]

      {1, nil} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [process_version_id: nil]
        )

      queries!()

      assert Stages.shared_sequences([id]) == %{}
      assert_received {:query, "SELECT" <> _rest = rows}
      assert rows =~ ~s(FROM "dispatch_runs")
      refute_received {:query, _query}
    end

    test "and run_sessions/1 read nothing for no run", %{id: id} do
      queries!()

      assert Stages.shared_sequences([]) == %{}
      assert Stages.run_sessions([]) == %{}
      refute_received {:query, _query}

      assert %{} = Stages.run_sessions([id])
      assert_received {:query, _query}
    end

    # Sends the test process each query it runs, as `{:query, sql}`.
    defp queries! do
      handler = "shared-run-queries-#{System.unique_integer()}"
      parent = self()

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == parent, do: send(parent, {:query, query})
        end,
        nil
      )

      ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(handler) end)
    end
  end

  describe "a run that ends with no report of its newest session" do
    setup %{scope: scope} do
      save!(scope, [
        build(workflows(~w(plan-the-build write-acceptance-checks implement-changes)))
      ])

      {work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      %{work_item: work_item, run: run, registered_run: registered}
    end

    test "does not step again on the verdict that the last session's step used", ctx do
      # Session 2 stores no verdict, and qory closes the run with no report of it, as
      # after a failed push step.
      exited!(ctx.run, ctx.registered_run)

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(ctx.work_item)

      assert [%Escalation{cause: :run_stopped, points: [@no_verdict]}] =
               escalations(ctx.work_item)

      assert runs(ctx.work_item) |> Enum.map(& &1.id) == [ctx.run.id]
    end

    test "steps on a verdict that the run stored after the last session's step", ctx do
      :ok = verdict!(ctx.run, "passed")
      exited!(ctx.run, ctx.registered_run)

      assert %WorkItem{stage_state: :running, stage_entry: 2} = reload(ctx.work_item)
      assert [_shared, %DispatchRun{workflow: "implement-changes"}] = runs(ctx.work_item)
      assert escalations(ctx.work_item) == []
    end
  end

  test "a return in a shared run writes the stage runner's move and withdraws the approvals " <>
         "of the stage it returns to, not of an earlier one",
       %{scope: scope} do
    plan = Processes.new_stage_id()
    none = %{"gate" => %{"kind" => "none"}}

    save!(scope, [
      stage(plan, "Plan", workflows(["plan-the-build"]), none),
      stage(@build, "Build", workflows(["implement-changes"]), none),
      stage(
        @verify,
        "Verify",
        [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}],
        %{"shared_run" => true}
      )
    ])

    passed = fn run, _registered -> verdict!(run, "passed") end
    work_item = scope |> taken_in_fixture() |> end_run!(passed) |> end_run!(passed)
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
    assert approvals(work_item, plan) == 1
    assert approvals(work_item, @build) == 1

    run = newest_run(work_item)
    walk!(run, :read)
    claim!(run)

    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        work_item,
        "verdict",
        %{
          "verdict" => "changes-requested",
          "points" => [%{"text" => "Criterion 2 fails.", "action" => "run_again"}]
        },
        stage_id: @verify
      )

    report(run, 1)
    assert %WorkItem{stage_id: @build} = reload(work_item)

    assert [
             %GateDecision{
               kind: :move,
               stage_id: @verify,
               to_stage_id: @build,
               automatic: true,
               user_id: nil
             }
           ] =
             Repo.all(
               from d in GateDecision, where: d.work_item_id == ^work_item.id and d.kind == :move
             )

    assert approvals(work_item, plan) == 1
    assert approvals(work_item, @build) == 0
  end

  test "a return in a shared run counts for the entry of the session that asked for changes",
       %{scope: scope} do
    plan = Processes.new_stage_id()
    none = %{"gate" => %{"kind" => "none"}}

    save!(scope, [
      stage(plan, "Plan", workflows(["plan-the-build"]), none),
      stage(@build, "Build", workflows(["implement-changes"]), none),
      stage(
        @verify,
        "Verify",
        [
          %{"workflow" => "capture-demos", "return" => %{"stage" => @build, "limit" => 2}},
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 1}}
        ],
        %{"shared_run" => true}
      )
    ])

    passed = fn run, _registered -> verdict!(run, "passed") end
    work_item = scope |> taken_in_fixture() |> end_run!(passed) |> end_run!(passed)

    # Verify's next shared run, claimed.
    verify_run = fn ->
      assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
      run = newest_run(work_item)
      walk!(run, :read)
      claim!(run)
    end

    back_in_build = fn run ->
      assert %WorkItem{stage_id: @build} = reload(work_item)
      assert escalations(work_item) == []
      Repo.get!(DispatchRun, run.id)
    end

    # The first session, capture-demos, returns the work item.
    run = verify_run.()
    :ok = verdict!(run, "changes-requested")
    report(run, 1)
    assert %DispatchRun{returned_to: @build, returned_entry: 0} = back_in_build.(run)
    end_run!(reload(work_item), passed)

    # The second session, verify-a-ticket, returns it: its first return, under its limit.
    run = verify_run.()
    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "verify-a-ticket"}} = report(run, 1)
    :ok = verdict!(run, "changes-requested")
    report(run, 2)
    assert %DispatchRun{stage_entry: 0, returned_entry: 1} = back_in_build.(run)
    end_run!(reload(work_item), passed)

    # capture-demos' second return is under its limit of 2: the run of verify-a-ticket's
    # return, whose first session was capture-demos, does not count for it.
    run = verify_run.()
    :ok = verdict!(run, "changes-requested")
    report(run, 1)
    assert %DispatchRun{returned_entry: 0} = back_in_build.(run)
  end

  test "a return to the session's own stage ends the shared run and starts the stage's " <>
         "first entry in a new run, and counts",
       %{scope: scope} do
    own = %{"workflow" => "write-acceptance-checks", "return" => %{"stage" => @build}}
    save_after_plan!(scope, build([%{"workflow" => "plan-the-build"}, own]))

    {work_item, run} = at_build!(scope)
    registered = registered!(scope, run)

    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
    :ok = verdict!(run, "changes-requested")
    assert report(run, 2) == :end

    assert %DispatchRun{returned_to: @build, returned_entry: 1} = Repo.get!(DispatchRun, run.id)

    assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0, stage_round: 1} =
             reload(work_item)

    assert %DispatchRun{workflow: "plan-the-build", stage_entry: 0} = next = newest_run(work_item)
    assert next.id != run.id

    # The old run's exit steps nothing: the new run stays the stage's run.
    exited!(run, registered)
    assert %WorkItem{stage_state: :running, stage_entry: 0} = reload(work_item)
    assert newest_run(work_item).id == next.id
    assert escalations(work_item) == []
  end

  test "a go-back from a session in a loop ends the shared run and starts the stage's " <>
         "first entry in a new run, and each entry of the loop counts its returns",
       %{scope: scope} do
    key = %{"return" => %{"stage" => @build, "limit" => 1}}

    body = [
      %{"workflow" => "plan-the-build"},
      Map.merge(%{"workflow" => "write-acceptance-checks"}, key),
      Map.merge(%{"workflow" => "review-changes"}, key)
    ]

    save_after_plan!(scope, build([loop(body)]))

    go_back = fn run ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Repo.get!(WorkItem, run.work_item_id),
          "verdict",
          %{
            "verdict" => "changes-requested",
            "points" => [%{"text" => "Criterion 2 cannot be met.", "action" => "go_back"}]
          },
          stage_id: run.stage_id
        )

      :ok
    end

    claimed = fn work_item ->
      run = newest_run(work_item)
      walk!(run, :read)
      claim!(run)
    end

    {work_item, run} = at_build!(scope)

    # write-acceptance-checks, the second session, asks to go back: the run ends.
    :ok = verdict!(run, "changes-requested")
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
    :ok = go_back.(run)
    assert report(run, 2) == :end

    assert %DispatchRun{returned_to: @build, returned_entry: 0} = Repo.get!(DispatchRun, run.id)

    assert %WorkItem{
             stage_id: @build,
             stage_state: :running,
             stage_entry: 0,
             loop_entry: 0,
             stage_round: 1
           } = reload(work_item)

    assert %DispatchRun{workflow: "plan-the-build", stage_entry: 0, round: 1} =
             second = newest_run(work_item)

    assert second.id != run.id
    assert escalations(work_item) == []

    # review-changes, the third session of the new run, goes back under its limit of 1,
    # though a run of the loop returned once.
    second = claimed.(work_item)
    :ok = verdict!(second, "changes-requested")
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(second, 1)
    :ok = verdict!(second, "changes-requested")
    assert {:session, %{workflow: "review-changes"}} = report(second, 2)
    :ok = go_back.(second)
    assert report(second, 3) == :end
    assert escalations(work_item) == []
    assert %DispatchRun{workflow: "plan-the-build"} = third = newest_run(work_item)
    assert third.id != second.id

    # write-acceptance-checks is at its limit of 1 by the first run's return.
    third = claimed.(work_item)
    :ok = verdict!(third, "changes-requested")
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(third, 1)
    :ok = go_back.(third)
    assert report(third, 2) == :end

    assert [%Escalation{cause: :return_limit, points: [limit, asked]}] = escalations(work_item)
    assert limit["text"] == "Went back 1 time, the limit."
    assert asked["action"] == "go_back"
    assert %WorkItem{stage_state: :escalated, stage_entry: 0, loop_entry: 1} = reload(work_item)
    assert newest_run(work_item).id == third.id
  end

  test "after a return of a shared run, Build lists the verdict and the verification that " <>
         "any session of that run made",
       %{scope: scope} do
    none = %{"gate" => %{"kind" => "none"}}

    save!(scope, [
      stage(@build, "Build", workflows(["implement-changes"]), none),
      stage(
        @verify,
        "Verify",
        [
          %{"workflow" => "capture-demos"},
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
        ],
        %{"shared_run" => true}
      )
    ])

    passed = fn run, _registered -> verdict!(run, "passed") end
    work_item = scope |> taken_in_fixture() |> end_run!(passed)
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

    run = newest_run(work_item)
    walk!(run, :read)
    claim!(run)

    # The first session, capture-demos, makes the verification; the second session,
    # verify-a-ticket, makes the verdict that returns the work item.
    {:ok, verification} =
      Stages.Artifacts.push(
        {:run, run},
        work_item,
        "verification",
        [json_file("verification", verification_document())],
        stage_id: @verify
      )

    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "verify-a-ticket"}} = report(run, 1)

    {:ok, verdict} =
      Stages.Artifacts.push_json(
        {:run, run},
        work_item,
        "verdict",
        %{"verdict" => "changes-requested"},
        stage_id: @verify
      )

    report(run, 2)
    assert %WorkItem{stage_id: @build} = reload(work_item)

    assert for(
             %{from: :return, type: type, version: %{id: id}} <- Stages.inputs(work_item),
             do: {type, id}
           ) == [{"verdict", verdict.public_id}, {"verification", verification.public_id}]
  end

  test "after a return by the continuation of a paused shared run, Build lists the " <>
         "verification the paused run made",
       %{scope: scope} do
    none = %{"gate" => %{"kind" => "none"}}

    save!(scope, [
      stage(@build, "Build", workflows(["implement-changes"]), none),
      stage(
        @verify,
        "Verify",
        [
          %{"workflow" => "capture-demos"},
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
        ],
        %{"shared_run" => true}
      )
    ])

    passed = fn run, _registered -> verdict!(run, "passed") end
    work_item = scope |> taken_in_fixture() |> end_run!(passed)
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

    run = newest_run(work_item)
    walk!(run, :read)
    claim!(run)

    # Session 1, capture-demos, makes the verification; the run then pauses in session 2.
    {:ok, verification} =
      Stages.Artifacts.push(
        {:run, run},
        work_item,
        "verification",
        [json_file("verification", verification_document())],
        stage_id: @verify
      )

    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "verify-a-ticket"}} = report(run, 1)

    {:ok, continuation} =
      Repo.transact(fn ->
        run
        |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
        |> Repo.update!()
        |> Apiary.Dispatches.requeue_for_pause(nil, nil)
      end)

    assert %DispatchRun{workflow: "verify-a-ticket", stage_entry: 1} = continuation
    assert continuation.continues_id == run.id
    walk!(continuation, :read)
    claim!(continuation)

    # The continuation's verify-a-ticket asks for changes, which returns the work item.
    {:ok, verdict} =
      Stages.Artifacts.push_json(
        {:run, continuation},
        work_item,
        "verdict",
        %{"verdict" => "changes-requested"},
        stage_id: @verify
      )

    report(continuation, 1)
    assert %WorkItem{stage_id: @build} = reload(work_item)
    assert %DispatchRun{returned_to: @build} = Repo.get!(DispatchRun, continuation.id)

    assert for(
             %{from: :return, type: type, version: %{id: id}} <- Stages.inputs(work_item),
             do: {type, id}
           ) == [{"verdict", verdict.public_id}, {"verification", verification.public_id}]
  end

  test "a last stage with gate none closes the work item at the end of the run's last session",
       %{scope: scope} do
    save!(scope, [
      build(workflows(~w(plan-the-build review-changes)), %{"gate" => %{"kind" => "none"}})
    ])

    {work_item, run} = taken_in!(scope)
    registered = registered!(scope, run)

    # A run that reports its sessions is handed over.
    run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()

    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "review-changes"}} = report(run, 1)
    :ok = verdict!(run, "passed")
    assert report(run, 2) == :end

    # The work item closes while the run is still open, and the close leaves the run as it
    # is: only a run not yet handed over ends with its work item.
    assert %WorkItem{state: :closed, stage_state: :done} = reload(work_item)
    assert %DispatchRun{state: :handed_over, end_cause: nil} = Repo.get!(DispatchRun, run.id)

    # A repeat of the report returns the end again and steps nothing.
    assert report(run, 2) == :end

    # qory closes the run after the end: the stage runner steps no more.
    exited!(run, registered)

    assert %WorkItem{state: :closed, stage_state: :done} = reload(work_item)
    assert %DispatchRun{state: :ended, end_cause: :run_ended} = Repo.get!(DispatchRun, run.id)
    assert escalations(work_item) == []
    assert runs(work_item) |> Enum.map(& &1.id) == [run.id]
    assert length(sessions(run)) == 2
  end

  test "at a gate none, a run that closes the last open blocking finding after its last " <>
         "session lets the stage go on",
       %{scope: scope} do
    save!(scope, [
      build(workflows(~w(implement-changes review-changes)), %{"gate" => %{"kind" => "none"}}),
      stage(@verify, "Verify", workflows(["verify-a-ticket"]))
    ])

    {work_item, run} = taken_in!(scope)
    registered = registered!(scope, run)
    run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()

    :ok =
      Target.insert_new(work_item.organisation_id, work_item.workspace_id, [
        WorkItem.target(work_item)
      ])

    target_id = Target.dispatched_id(run.workspace_id, run.id)

    post = fn event ->
      Findings.post(
        reload(work_item),
        %{run_id: registered.id, dispatch_run_id: run.id},
        %{bases: [], events: [Map.merge(%{by: "code-reviewer", target_id: target_id}, event)]}
      )
    end

    :ok = verdict!(run, "passed")
    assert {:session, %{workflow: "review-changes"}} = report(run, 1)

    # review-changes raises a blocking finding: the run's last session ends at the gate.
    {:ok, _answer} =
      post.(%{
        kind: "raise",
        ref: "r1",
        stage_id: @build,
        source_kind: "reviewer",
        source_name: "code-reviewer",
        severity: "blocking",
        place: %{"quote" => "total = price + tax - discount"},
        point: "The total is wrong",
        problem: "The tax is charged on the full price.",
        fix: "Subtract the discount first.",
        proof: "An order of 100.00 totals 110.00."
      })

    :ok = verdict!(run, "changes-requested")
    assert report(run, 2) == :end
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
    assert approvals(work_item, @build) == 0

    # The run, still open, closes the finding: the gate none passes, with no member.
    {:ok, _answer} = post.(%{kind: "close_fixed", number: 1, reason: "Fixed."})

    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
    assert approvals(work_item, @build) == 1
    assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
  end

  describe "loops, reruns and feedback in a shared run" do
    # Build with triage-review on new feedback, plan-the-build, then a loop of
    # implement-changes and review-changes, as one shared run.
    defp feedback_build do
      build([
        %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
        %{"workflow" => "plan-the-build"},
        loop(workflows(~w(implement-changes review-changes)))
      ])
    end

    defp again(text), do: %{"text" => text, "action" => "run_again"}

    # The run stores the verdict `document` during its session.
    defp verdict_document!(run, document) do
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Repo.get!(WorkItem, run.work_item_id),
          "verdict",
          document,
          stage_id: run.stage_id
        )

      :ok
    end

    # The sessions of the loop from implement-changes in session `from`, round 1: each
    # round's review requests changes, and round 3's stores `last`, which ends the run at
    # the round limit.
    defp to_round_limit!(run, from, last) do
      for round <- 1..3 do
        implement = from + (round - 1) * 2
        assert {:session, %{workflow: "review-changes"}} = report(run, implement)

        if round < 3 do
          :ok = verdict!(run, "changes-requested")
          next = implement + 2

          assert {:session, %{session: ^next, workflow: "implement-changes"}} =
                   report(run, implement + 1)
        else
          :ok = verdict_document!(run, last)
          assert report(run, implement + 1) == :end
        end
      end

      :ok
    end

    # The newest run of the work item, claimed as `taken_in!/2` claims the first.
    defp claimed_newest!(work_item) do
      run = newest_run(work_item)
      walk!(run, :read)
      claim!(run)
    end

    defp another_round!(scope, work_item, note) do
      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, note,
          expect_stage: @build
        )

      work_item
    end

    test "changes requested start the loop's next round in the same run; round 3 with open findings escalates with them",
         %{scope: scope} do
      save!(scope, [feedback_build()])

      # No feedback at the take in: triage-review is passed over.
      {work_item, run} = taken_in!(scope)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = run
      assert [%{workflow: "triage-review", reason: "feedback"}] = Stages.skips(work_item)

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "implement-changes"}} = report(run, 1)

      findings = [again("The export has no title."), again("The list does not sort by date.")]

      :ok =
        to_round_limit!(run, 2, %{
          "verdict" => "changes-requested",
          "points" => findings
        })

      assert %WorkItem{stage_state: :escalated, stage_round: 3, loop_entry: 1} =
               reload(work_item)

      assert runs(work_item) |> Enum.map(& &1.id) == [run.id]

      assert [{4, 2, "implement-changes"}, {6, 3, "implement-changes"}] =
               for(
                 s <- sessions(run),
                 s.workflow == "implement-changes",
                 s.round > 1,
                 do: {s.sequence, s.round, s.workflow}
               )

      assert [%Escalation{cause: :round_limit, points: [point]}] = escalations(work_item)

      assert point == %{
               "text" =>
                 "3 of 3 rounds ran, and 2 review findings are still open. " <>
                   "The export has no title. The list does not sort by date.",
               "action" => "run_again",
               "fix" =>
                 "Read the 2 open findings, then pick Accept as it is or Run another round.",
               "without_accept" => %{
                 "fix" => "Read the 2 open findings, then pick Run another round."
               },
               "open_findings" => 2
             }
    end

    test "Run another round with no comment reruns the failed workflow only", %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)

      # The machine of implement-changes' session fails.
      assert report(run, 2, "failed") == :end

      assert %WorkItem{stage_state: :escalated, stage_entry: 2, loop_entry: 0} =
               reload(work_item)

      work_item = another_round!(scope, work_item, nil)

      assert [_shared, rerun] = runs(work_item)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 2, loop_entry: 0} =
               rerun

      refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))
      assert [%{workflow: "triage-review"}] = Stages.skips(work_item)
    end

    test "Run another round after a stop in the loop's second workflow starts the loop again",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert {:session, %{workflow: "review-changes"}} = report(run, 2)

      # The machine of review-changes' session fails.
      assert report(run, 3, "failed") == :end
      assert %WorkItem{stage_state: :escalated, loop_entry: 1} = reload(work_item)

      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 2, loop_entry: 0, round: 1} =
               newest_run(work_item)
    end

    test "Run another round after a stopped run of Explore in the loop starts the loop again",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert {:session, %{workflow: "review-changes"}} = report(run, 2)
      assert report(run, 3, "failed") == :end

      # A run of Explore in a stage with `shared_run: true` runs the stage's workflows as
      # sessions of one run, as any other run of the stage.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id), set: [explore: true])

      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 2, loop_entry: 0, round: 1} =
               newest_run(work_item)
    end

    test "Run another round with a comment starts triage-review; once a run handled the note, it does not start it again",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      :ok = to_round_limit!(run, 2, %{"verdict" => "changes-requested"})

      # The note is feedback: Build starts again at its first entry, round 1.
      work_item = another_round!(scope, work_item, "Keep the title short.")

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      assert %WorkItem{stage_state: :running, stage_entry: 0, stage_round: 1} = work_item
      assert [%{kind: :escalation, note: "Keep the title short."}] = Stages.notes(work_item)

      # The new run's sessions: triage-review, plan-the-build, then the loop.
      second = claimed_newest!(work_item)
      :ok = verdict!(second, "passed")
      assert {:session, %{workflow: "plan-the-build"}} = report(second, 1)
      :ok = verdict!(second, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(second, 2)
      :ok = to_round_limit!(second, 3, %{"verdict" => "changes-requested"})

      # The note is still open, but the run started after it: a rerun with no comment
      # runs the loop again, not triage-review.
      assert [%{note: "Keep the title short."}] = Stages.notes(reload(work_item))
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 2, loop_entry: 0} =
               newest_run(work_item)

      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 1
    end

    test "a triage-review session that passed in a run whose later session failed handled no note, before the run's exit",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      :ok = to_round_limit!(run, 2, %{"verdict" => "changes-requested"})
      work_item = another_round!(scope, work_item, "Keep the title short.")

      # triage-review's and plan-the-build's sessions pass; implement-changes' session
      # fails. The step on that report ends the run, which reads as stopped from then on,
      # before its exit: triage-review's pass handled nothing.
      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = second
      :ok = verdict!(second, "passed")
      assert {:session, %{workflow: "plan-the-build"}} = report(second, 1)
      :ok = verdict!(second, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(second, 2)
      assert report(second, 3, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 2} = reload(work_item)

      # The note is unhandled: a rerun with no comment, before the run's exit, starts
      # triage-review again.
      assert [%{note: "Keep the title short."}] = Stages.notes(reload(work_item))

      assert Stages.starts_in(reload(work_item), :another_round) ==
               {:run, "triage-review", "Build"}

      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 2
    end

    test "a triage-review session that stopped runs again on Run another round with no note",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      :ok = to_round_limit!(run, 2, %{"verdict" => "changes-requested"})
      work_item = another_round!(scope, work_item, "Keep the title short.")

      # triage-review's session, the new run's first, stops: the note is unhandled.
      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = second
      assert report(second, 1, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 0} = reload(work_item)

      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      # Its session with a verdict `escalate` handles nothing either.
      third = claimed_newest!(work_item)

      :ok =
        verdict_document!(third, %{
          "verdict" => "escalate",
          "points" => [again("The note is unclear.")]
        })

      assert report(third, 1) == :end
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 3
    end

    test "a member's answer to an escalation's question starts triage-review", %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)

      # plan-the-build asks a question and escalates with it.
      push_output!(run, registered, questions_result(["Which export format?"]))

      :ok =
        verdict_document!(run, %{
          "verdict" => "escalate",
          "points" => [
            %{"text" => "The format is not chosen.", "action" => "answer", "question" => "q1"}
          ]
        })

      assert report(run, 1) == :end
      assert %WorkItem{stage_state: :waiting_answers, stage_entry: 1} = reload(work_item)
      assert [%Escalation{cause: :escalate, resolved_at: nil}] = escalations(work_item)

      exited!(run, registered)

      {:ok, _work_item} =
        WorkItems.answer(scope, reload(work_item), run.attempt, %{"1" => "PDF."})

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      assert %WorkItem{stage_state: :running, stage_entry: 0} = reload(work_item)
    end

    test "an answer given while no escalation is open starts nothing again: Run another round with no comment reruns the loop",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)

      # plan-the-build's session asks a question with no escalation.
      push_output!(run, registered, questions_result(["Which export format?"]))
      assert report(run, 1) == :end
      assert %WorkItem{stage_state: :waiting_answers, stage_entry: 1} = reload(work_item)
      assert escalations(work_item) == []
      exited!(run, registered)

      # The answer runs plan-the-build again, as the next run's first session.
      {:ok, _work_item} =
        WorkItems.answer(scope, reload(work_item), run.attempt, %{"1" => "PDF."})

      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = second

      # plan-the-build's session passes; implement-changes' session fails. The step on that
      # report ends the run, which reads as stopped from then on: plan-the-build's pass
      # handles nothing, and the answer stays unhandled.
      :ok = verdict!(second, "passed")
      assert {:session, %{session: 2, workflow: "implement-changes"}} = report(second, 1)
      assert report(second, 2, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 2} = reload(work_item)

      # A plain answer, given while no escalation was open, starts nothing again: a rerun
      # with no comment runs the loop again, not triage-review.
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 2, loop_entry: 0} =
               newest_run(work_item)

      refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))
    end

    # Shape, whose run stores the acceptance criteria, then Build, shared: triage-review on
    # new feedback, plan-the-build and write-acceptance-checks when the criteria changed,
    # then a loop of implement-changes and review-changes. The work item in Build.
    defp changed_build!(scope) do
      shape = Processes.new_stage_id()
      changed = %{"input" => "acceptance-criteria", "changed" => true}

      save!(scope, [
        stage(shape, "Shape", workflows(["shape-a-ticket"]), %{
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}],
          "gate" => %{"kind" => "none"}
        }),
        build([
          %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
          %{"workflow" => "plan-the-build", "when" => changed},
          %{"workflow" => "write-acceptance-checks", "when" => changed},
          loop(workflows(~w(implement-changes review-changes)))
        ])
      ])

      shaped = fn run, _registered ->
        {:ok, _version} =
          Stages.Artifacts.push(
            {:run, run},
            Repo.get!(WorkItem, run.work_item_id),
            "acceptance-criteria",
            [json_file("acceptance-criteria", criteria_document())],
            stage_id: run.stage_id
          )

        verdict!(run, "passed")
      end

      work_item = scope |> taken_in_fixture() |> end_run!(shaped)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      work_item
    end

    # Another round with a note, after the round limit, starts Build again at
    # triage-review. The criteria did not change since plan-the-build and
    # write-acceptance-checks passed, so the loop runs after triage-review.
    defp passed_over_after_feedback!(scope, work_item) do
      work_item = another_round!(scope, work_item, "Keep the title short.")
      run = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "implement-changes"}} = report(run, 1)

      assert [
               %{workflow: "triage-review", reason: "feedback"},
               %{workflow: "plan-the-build", input: "acceptance-criteria", changed: true},
               %{workflow: "write-acceptance-checks", input: "acceptance-criteria", changed: true}
             ] = Stages.skips(work_item)
    end

    test "a shared run whose second session passed counts for changed: true", %{scope: scope} do
      work_item = changed_build!(scope)

      # plan-the-build runs as the run's first session, write-acceptance-checks as its
      # second; both pass.
      run = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = run
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 3, workflow: "implement-changes"}} = report(run, 2)
      :ok = to_round_limit!(run, 3, %{"verdict" => "changes-requested"})

      passed_over_after_feedback!(scope, work_item)
    end

    test "no session of a run whose session passed and then failed counts for changed: true, before its exit",
         %{scope: scope} do
      work_item = changed_build!(scope)

      # plan-the-build passes; write-acceptance-checks pushes passed, then its session
      # fails, and the stage escalates. The step on that report ends the run, which reads
      # as stopped from then on, before its exit: neither pass counts.
      run = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = run
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)
      :ok = verdict!(run, "passed")
      assert report(run, 2, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 2} = reload(work_item)

      # A note starts Build again at triage-review; plan-the-build runs again after it.
      work_item = another_round!(scope, work_item, "Keep the title short.")
      run = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "plan-the-build"}} = report(run, 1)
    end

    test "a run whose session failed reads the same before its exit and after it", %{
      scope: scope
    } do
      work_item = changed_build!(scope)
      [shape | _rest] = runs(work_item)

      run = claimed_newest!(work_item)
      registered = registered!(scope, run)
      id = registered.public_id
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)
      assert report(run, 2, "failed") == :end

      # The run's verdict, its sessions' verdicts, and the run of the verdict that the run
      # API serves: Shape's, as no verdict of Build's run counts.
      read = fn ->
        work_item = reload(work_item)

        %{
          run: hd(Stages.runs(work_item)).verdict,
          sessions: Enum.map(Stages.run_sessions([id])[id], & &1.verdict),
          served: Stages.counted_verdict_version(work_item).run_id
        }
      end

      expected = %{run: nil, sessions: [nil, nil], served: shape.id}
      assert read.() == expected

      exited!(run, registered, %{state: "failed", exit_state: "failed", outcome_state: "failed"})
      assert read.() == expected

      # A note starts Build again at triage-review; plan-the-build runs again after it.
      work_item = another_round!(scope, work_item, "Keep the title short.")
      run = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "plan-the-build"}} = report(run, 1)
    end

    test "a run whose session failed with open questions shows no verdict, before its exit and after it",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)
      registered = registered!(scope, run)

      # plan-the-build's session passes: the run shows its verdict while it goes on.
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "implement-changes"}} = report(run, 1)
      assert [%{verdict: :passed}] = Stages.runs(reload(work_item))

      # implement-changes' session asks a question, then fails. The stage waits for the
      # answer and opens no escalation `run_stopped`, but the step on that report ends the
      # run, which reads as stopped from then on: plan-the-build's pass shows no more.
      push_output!(run, registered, questions_result(["Which export format?"]))
      assert report(run, 2, "failed") == :end
      assert %WorkItem{stage_state: :waiting_answers, stage_entry: 2} = reload(work_item)
      refute Enum.any?(escalations(work_item), &(&1.cause == :run_stopped))
      assert [%{verdict: nil}] = Stages.runs(reload(work_item))

      exited!(run, registered, %{state: "failed", exit_state: "failed", outcome_state: "failed"})
      assert [%{verdict: nil}] = Stages.runs(reload(work_item))
    end

    test "a triage-review session that passed and then failed handled no note", %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert report(run, 2, "failed") == :end
      work_item = another_round!(scope, work_item, "Keep the title short.")

      # triage-review's session pushes passed, then fails: the note is unhandled.
      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = second
      :ok = verdict!(second, "passed")
      assert report(second, 1, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 0} = reload(work_item)

      # A rerun with no comment starts triage-review again: no session handled the note. (A
      # member's accept here would handle it, `Apiary.StagesTest`.)
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)
    end

    test "a triage-review session that requested changes in a run a member cancelled handled no note",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert report(run, 2, "failed") == :end
      work_item = another_round!(scope, work_item, "Keep the title short.")

      # triage-review's session requests changes and succeeds; plan-the-build's session is
      # cancelled, as a member cancelled the run, which then exits.
      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = second
      registered = registered!(scope, second)
      :ok = verdict!(second, "changes-requested")
      assert {:session, %{workflow: "plan-the-build"}} = report(second, 1)
      assert report(second, 2, "cancelled") == :end

      registered =
        registered
        |> Ecto.Changeset.change(
          cancel_requested_at: DateTime.utc_now(),
          cancel_requested_by_id: scope.user.id
        )
        |> Repo.update!()

      :ok = exited!(second, registered)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      # A rerun with no comment starts triage-review: no session handled the note.
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)
    end

    test "a triage-review session that passed in a run that then failed handled no note",
         %{scope: scope} do
      save!(scope, [feedback_build()])
      {work_item, run} = taken_in!(scope)

      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      assert report(run, 2, "failed") == :end
      work_item = another_round!(scope, work_item, "Keep the title short.")

      # triage-review's session passes and succeeds; the run fails in plan-the-build's.
      second = claimed_newest!(work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = second
      registered = registered!(scope, second)
      :ok = verdict!(second, "passed")
      assert {:session, %{workflow: "plan-the-build"}} = report(second, 1)

      exited!(second, registered, %{
        state: "failed",
        exit_state: "failed",
        outcome_state: "failed"
      })

      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      # A rerun with no comment starts triage-review: no session handled the note.
      work_item = another_round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)
    end

    # The exits that stop a run: failed, lost, and cancelled with no member's cancel, as
    # at the run's time limit.
    for {state, exit} <- [
          {"failed", %{state: "failed", exit_state: "failed", outcome_state: "failed"}},
          {"lost",
           %{
             state: "lost",
             exit_state: "lost",
             exit_reason: "session_lost",
             outcome_state: "failed"
           }},
          {"cancelled",
           %{
             state: "cancelled",
             exit_state: "cancelled",
             exit_reason: "timeout",
             outcome_state: nil
           }}
        ] do
      test "a session that passed in a run that then exited #{state} does not count for changed: true",
           %{scope: scope} do
        work_item = changed_build!(scope)

        # plan-the-build passes and succeeds; the run exits in write-acceptance-checks'
        # session.
        run = claimed_newest!(work_item)
        assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = run
        registered = registered!(scope, run)
        :ok = verdict!(run, "passed")
        assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)
        exited!(run, registered, unquote(Macro.escape(exit)))
        assert %WorkItem{stage_state: :escalated, stage_entry: 2} = reload(work_item)

        # A note starts Build again at triage-review; plan-the-build runs again after it.
        work_item = another_round!(scope, work_item, "Keep the title short.")
        run = claimed_newest!(work_item)
        assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run
        :ok = verdict!(run, "passed")
        assert {:session, %{session: 2, workflow: "plan-the-build"}} = report(run, 1)
      end
    end

    test "a session that no report ended counts as passed when the run's end reads its passed verdict",
         %{scope: scope} do
      work_item = changed_build!(scope)
      run = newest_run(work_item)
      walk!(run, :read)
      registered = registered!(scope, run)

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} = report(run, 1)

      # write-acceptance-checks stores passed, and qory closes the run with no report of
      # its session: the run's end steps on that verdict.
      :ok = verdict!(run, "passed")
      exited!(run, registered)

      assert [_shape, _shared, %DispatchRun{workflow: "implement-changes"} = loop_run] =
               runs(work_item)

      walk!(loop_run, :read)
      claim!(loop_run)
      :ok = to_round_limit!(loop_run, 1, %{"verdict" => "changes-requested"})

      passed_over_after_feedback!(scope, work_item)
    end
  end

  test "a member's answer to a question that Verify asked starts verify-a-ticket alone", %{
    scope: scope
  } do
    save!(scope, [
      build(workflows(~w(plan-the-build triage-review)), %{"gate" => %{"kind" => "none"}}),
      stage(@verify, "Verify", workflows(["verify-a-ticket"]), %{"shared_run" => true})
    ])

    {work_item, build_run} = taken_in!(scope)

    # Build's two sessions pass, and its gate none passes on: Verify's run is queued
    # through today's dispatch, and Build's run ends.
    :ok = verdict!(build_run, "passed")
    assert {:session, %{workflow: "triage-review"}} = report(build_run, 1)
    :ok = verdict!(build_run, "passed")
    assert report(build_run, 2) == :end

    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
    verify_run = newest_run(work_item)
    assert %DispatchRun{workflow: "verify-a-ticket", stage_id: @verify} = verify_run
    build_run |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()

    # Build's run ends after its end: the stage runner steps no more.
    assert {:ok, []} = Repo.transact(fn -> {:ok, Stages.run_ended(build_run.id)} end)
    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)

    # Verify's session asks a question, and the stage waits for its answer.
    registered = Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: verify_run.id})
    claim!(verify_run)
    push_output!(verify_run, registered, questions_result(["Which browser?"]))
    assert report(verify_run, 1) == :end
    assert %WorkItem{stage_id: @verify, stage_state: :waiting_answers} = reload(work_item)

    # qory closes the run after the end: its exit, settled as the projection settles it.
    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: "completed",
      exit_state: "completed",
      started_at: DateTime.add(now, -90, :second),
      exited_at: DateTime.add(now, -60, :second),
      outcome_state: "succeeded",
      outcome_time: DateTime.add(now, -60, :second),
      outcome_received_at: DateTime.add(now, -30, :second),
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Repo.update!()

    verify_run |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()
    verify_run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
    assert %WorkItem{stage_id: @verify, stage_state: :waiting_answers} = reload(work_item)

    {:ok, _work_item} =
      WorkItems.answer(scope, reload(work_item), verify_run.attempt, %{"1" => "Firefox."})

    build_id = build_run.id
    verify_id = verify_run.id
    assert [%{id: ^build_id}, %{id: ^verify_id}, answered] = runs(work_item)

    assert %DispatchRun{workflow: "verify-a-ticket", stage_id: @verify, stage_entry: 0} =
             answered

    refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))
    assert length(sessions(build_run)) == 2
    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
  end

  describe "the request before the first session" do
    @base_version "89abcdef0123456789abcdef0123456789abcdef"

    defp before_first(run, more \\ %{}),
      do: Stages.next_session(run, Map.merge(%{session: 0, state: nil, reason: nil}, more))

    # What the pages read of the sessions of `run`, registered as `registered`.
    defp shown(run, registered) do
      rows =
        for session <-
              Map.get(Stages.run_sessions([registered.public_id]), registered.public_id, []),
            do: Map.take(session, [:sequence, :workflow, :round, :state, :forager_session])

      {rows, length(Map.get(Stages.session_rows_by_dispatch_run([run.id]), run.id, [])),
       Stages.newest_session(run).sequence}
    end

    # A work item at Build, whose stage has no `shared_run`, with a change request, and
    # its run of Build claimed as its documents say.
    defp at_build_with_change_request!(scope) do
      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      change_request = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      run = newest_run(work_item)
      walk!(run, :read)
      assert %{shared_run: true} = Stages.session_flags(run, :read)
      registered = Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: run.id})
      {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, true)} end)
      {work_item, run, change_request, registered}
    end

    test "answers the session the claim recorded, keeps the answer for a repeat, and steps nothing",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)
      placed = reload(work_item)
      backstop = Repo.get_by!(Run, dispatch_run_id: run.id).backstop_at

      assert {:session, %{session: 1, workflow: "plan-the-build", inputs: %{}} = first} =
               before_first(run, %{base: "merged", base_version: @base_version})

      assert first.time_limit_minutes == session_settings(run)["0"]["time_limit_minutes"]
      assert reload(work_item) == placed
      assert Repo.get_by!(Run, dispatch_run_id: run.id).backstop_at == backstop

      assert [
               %Session{sequence: 0, forager_session: 0, state: nil, verdict_number: nil} = zero,
               %Session{sequence: 1, forager_session: nil, response: nil}
             ] = sessions(run)

      assert %{base: "merged", base_version: @base_version, draft_version: nil} = zero
      assert %{"next" => "session", "session" => 1} = zero.response

      # A repeat gets the stored answer, whatever it says of the base, and writes nothing.
      assert before_first(run, %{base: "current"}) == {:session, first}
      assert sessions(run) == [zero | tl(sessions(run))]

      # The session's end steps the stage, and keeps what the request says of the change
      # request and the base.
      :ok = verdict!(run, "passed")

      assert {:session, %{session: 2, workflow: "write-acceptance-checks"}} =
               Stages.next_session(run, %{
                 session: 1,
                 state: "succeeded",
                 reason: nil,
                 draft_version: "0123456789abcdef0123456789abcdef01234567",
                 base: "conflicted",
                 base_version: @base_version
               })

      assert [^zero, %Session{sequence: 1} = one, %Session{sequence: 2}] = sessions(run)

      assert %{
               forager_session: 1,
               draft_version: "0123456789abcdef0123456789abcdef01234567",
               base: "conflicted",
               base_version: @base_version
             } = one

      # After a reported session, the answered request still gets its answer.
      assert before_first(run) == {:session, first}
      assert Stages.next_session_check(run) == :ok
    end

    test "is a mismatch after a reported session when it was never answered, and an error with a state",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {_work_item, run} = taken_in!(scope)

      assert Stages.next_session(run, %{session: 0, state: "succeeded", reason: nil}) ==
               {:error, :invalid_request}

      assert Stages.next_session(run, %{session: 0, state: nil, reason: "timeout"}) ==
               {:error, :invalid_request}

      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2}} = report(run, 1)
      assert before_first(run) == {:error, :session_mismatch}
      assert [%Session{sequence: 1}, %Session{sequence: 2}] = sessions(run)
    end

    test "a run that sends it shows the same sessions as a run that sends none", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])

      [older, newer] =
        for new? <- [false, true] do
          {_work_item, run} = taken_in!(scope)
          registered = registered!(scope, run)
          if new?, do: assert({:session, %{session: 1}} = before_first(run, %{base: "current"}))
          :ok = verdict!(run, "passed")
          assert {:session, %{session: 2}} = report(run, 1)
          shown(run, registered)
        end

      assert {[%{sequence: 1, state: "succeeded"}, %{sequence: 2, state: nil}], 2, 2} = older
      assert newer == older
    end

    test "a later claim replaces the answer until a session of the run ended", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {_work_item, run} = taken_in!(scope)

      assert {:session, %{session: 1}} = before_first(run)
      claim!(run)
      assert [%Session{sequence: 1}] = sessions(run)

      assert {:session, %{session: 1}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert {:session, %{session: 2}} = report(run, 1)
      claim!(run)
      assert [%Session{sequence: 0}, %Session{sequence: 1, forager_session: 1}] = sessions(run)
    end

    test "a run whose answer was the end does not stop its stage", %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)

      # Nothing answers the end before the first session yet, so the row is written here.
      Repo.insert!(%Session{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        dispatch_run_id: run.id,
        sequence: 0,
        forager_session: 0,
        stage_entry: 0,
        round: 1,
        workflow: run.workflow,
        response: %{"next" => "end"}
      })

      assert before_first(run) == :end

      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_state: :running, stage_entry: 0} = work_item
      assert escalations(work_item) == []
      assert [%DispatchRun{id: id}] = runs(work_item)
      assert id == run.id

      assert {[], nil} = Stages.sweep(DateTime.utc_now(), nil)
      assert %WorkItem{stage_state: :running} = reload(work_item)
    end
  end

  describe "a run of a work item with a change request, at a stage without shared_run" do
    setup %{scope: scope} do
      save_after_plan!(
        scope,
        stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
      )

      :ok
    end

    test "has shared_run in its documents, but not without a change request or in Explore", %{
      scope: scope
    } do
      work_item = taken_in_fixture(scope)
      explore = newest_run(work_item)

      Apiary.DeliveryFixtures.change_request_fixture(work_item,
        state: :closed,
        ended_at: DateTime.utc_now()
      )

      assert %{shared_run: false} = Stages.session_flags(explore, :read)
      Apiary.DeliveryFixtures.change_request_fixture(work_item)
      assert %{shared_run: false} = Stages.session_flags(explore, :read)

      {_work_item, run} = at_build!(scope)
      assert %{shared_run: false} = Stages.session_flags(run, :read)
      assert sessions(run) == []
      assert report(run, 1) == {:error, :not_found}
      assert before_first(run) == {:error, :not_found}
    end

    test "runs one entry in each run, whether or not the run sends the request before the first session",
         %{scope: scope} do
      for new? <- [false, true] do
        {work_item, run, change_request, registered} = at_build_with_change_request!(scope)

        # The claim keeps the run's one entry, and no model of a later session.
        assert %{"0" => %{"workflow" => "plan-the-build"} = kept} = session_settings(run)
        assert map_size(session_settings(run)) == 1
        refute Map.has_key?(kept, "model_choice")

        if new? do
          assert {:session, %{session: 1, workflow: "plan-the-build"} = first} =
                   before_first(run, %{base: "merged", base_version: @base_version})

          assert first.time_limit_minutes == kept["time_limit_minutes"]
          assert before_first(run) == {:session, first}
        end

        # The change request closes during the run: the run's requests go on.
        change_request
        |> Ecto.Changeset.change(state: :closed, ended_at: DateTime.utc_now())
        |> Repo.update!()

        # The session's end is the end of the run, and steps nothing.
        :ok = verdict!(run, "passed")

        assert Stages.next_session(run, %{
                 session: 1,
                 state: "succeeded",
                 reason: nil,
                 draft_version: "0123456789abcdef0123456789abcdef01234567",
                 base: "current",
                 base_version: @base_version
               }) == :end

        assert report(run, 1) == :end
        assert report(run, 2) == {:error, :run_ended}
        assert Stages.next_session_check(run) == {:error, :run_ended, 1}
        assert %WorkItem{stage_state: :running, stage_entry: 0} = reload(work_item)

        assert %Session{
                 sequence: 1,
                 forager_session: 1,
                 state: "succeeded",
                 response: nil,
                 verdict_number: nil,
                 draft_version: "0123456789abcdef0123456789abcdef01234567",
                 base: "current"
               } = List.last(sessions(run))

        # No page or count reads a session of the run.
        assert Stages.run_sessions([registered.public_id]) == %{}
        assert Stages.ended_after_session(Repo.reload!(run)) == nil

        # The run's end steps the stage as today: the next entry gets a run.
        work_item = end_run!(work_item, nil)
        assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item

        assert [_plan, %DispatchRun{id: id}, %DispatchRun{workflow: "write-acceptance-checks"}] =
                 runs(work_item)

        assert id == run.id
        assert escalations(work_item) == []
        assert Stages.run_sessions([registered.public_id]) == %{}
      end
    end
  end
end

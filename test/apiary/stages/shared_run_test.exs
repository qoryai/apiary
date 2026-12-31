defmodule Apiary.Stages.SharedRunTest.NoAnswerRight do
  # A reader without `work_item.answer`.
  def check(_scope, :"work_item.answer", _subject), do: {:error, :forbidden}
  def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
end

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

  alias Apiary.{Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.{DispatchRun, MemberRun, WritePlace}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Stages.{Escalation, GateDecision, Session, Withdrawals}
  alias Apiary.Stages.SharedRunTest.NoAnswerRight
  alias Apiary.WorkItems.{Explore, Feedback, WorkItem}
  alias ApiaryWeb.WorkItemLive.Decision

  @moduletag needs: [:factory, :workflow_model]

  @endpoint ApiaryWeb.Endpoint
  import Phoenix.ConnTest, only: [get: 2]
  require Phoenix.LiveViewTest

  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @plan "st_2qk8vcr5td"
  @ship "st_9fwm3t7hxb"
  @no_verdict %{"text" => "The agent stopped before it finished.", "action" => "run_again"}

  # The ids of the processes that `starts_fixture/3` makes of the entries with these ids.
  @conflicts_id start_id("resolve-conflicts")
  @triage_id start_id("triage-review")
  @checks_id start_id("fix-checks")
  @update_id start_id("update-from-base")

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

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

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

    # A verdict `escalate` has a point.
    document =
      if verdict == "escalate", do: Map.put(document, "points", [@no_verdict]), else: document

    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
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
                 session_access: nil,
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
      run |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()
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
                     "text" => "The stage ended without a result.",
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
                     "The stage stopped: it was lost, because its machine stopped responding. " <>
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

      blocking_finding!(run, "The total is wrong")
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

    test "an entry with full_suite false in a loop of a write run runs no full suite after its session",
         %{scope: scope} do
      save!(scope, [
        build([
          %{"workflow" => "plan-the-build"},
          loop([
            %{"workflow" => "write-acceptance-checks", "full_suite" => false},
            %{"workflow" => "implement-changes"}
          ])
        ])
      ])

      {_work_item, run} = taken_in!(scope, :write)

      assert %{
               "1.0" => %{"type_settings" => %{"full_suite" => false}},
               "1.1" => %{"type_settings" => %{"full_suite" => true}}
             } = session_settings(run)

      # The documents of a run placed in the loop's body read its entry there.
      for {loop_entry, full_suite} <- [{0, false}, {1, true}] do
        at = %{run | stage_entry: 1, loop_entry: loop_entry}

        assert %{type_settings: %{"full_suite" => ^full_suite}} =
                 Stages.session_flags(at, :write)
      end

      :ok = verdict!(run, "passed")

      assert {:session,
              %{workflow: "write-acceptance-checks", type_settings: %{"full_suite" => false}}} =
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

      # Its documents, and the answer before its first session, have the level of
      # review-changes, where it goes on, and the answer after it has none.
      assert Stages.session_flags(continuation, :write).session_access == "read"
      continuation = claim!(continuation)

      assert {:session, %{workflow: "review-changes", session_access: "read"}} =
               Stages.next_session(continuation, %{session: 0, state: nil, reason: nil})

      :ok = verdict!(continuation, "changes-requested")

      assert {:session, %{session: 2, workflow: "implement-changes", session_access: nil}} =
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
               "The stage did not start, because the work item's ticket is no longer in Qory Apiary.\n" <>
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
               "The stage did not start, because the work item's ticket is no longer in Qory Apiary."

      # Its events start session 1. The step after it could not form the next input, so
      # the report of session 1 was not stored.
      registered = Repo.get_by!(Run, dispatch_run_id: run.id)

      Apiary.RunEventsFixtures.events_fixture(registered, [
        {1, "session.started", Apiary.RunEventsFixtures.session_started_data()}
      ])

      assert Stages.ended_after_session(run) == 1
      refute Stages.awaited_first_session?(run)

      assert Apiary.Stages.StopCause.text(run, reload(work_item)) ==
               "The work item's ticket is no longer in Qory Apiary, so the stage stopped partway.\n" <>
                 "Close the work item, or take the ticket in again."

      assert Apiary.Stages.StopCause.text(%{run | end_cause: :inputs_invalid}, reload(work_item)) ==
               "A value in the ticket or the work item breaks a rule for the agent's input, such as its size limit, so the stage stopped partway.\n" <>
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

  test "a write run of a stage without shared_run shares its run for its one entry", %{
    scope: scope
  } do
    save!(scope, [
      stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
    ])

    {work_item, run} = taken_in!(scope, :write)
    assert %{shared_run: false} = Stages.session_flags(run, :read)
    assert %{shared_run: true, base_held: false} = Stages.session_flags(run, :write)

    # The claim keeps the documents' one entry, as it does for documents with shared_run.
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, %{})} end)

    # A conflicted base starts the session too: the run has no list to resolve it first.
    request = %{session: 0, state: nil, reason: nil, base: "conflicted"}

    assert {:session, %{session: 1, workflow: "plan-the-build"}} =
             Stages.next_session(run, request)

    :ok = verdict!(run, "passed")
    assert report(run, 1) == :end
    assert reload(work_item).stage_entry == 0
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
    exit!(run, registered, changes)
    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
  end

  # The exit of `exited!/3`, not settled.
  defp exit!(run, registered, changes \\ %{}) do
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

    test "is nil for a run with no sessions", %{run: run} do
      for number <- [nil, 0, 1, 7] do
        assert Stages.request_session(run, number) == nil
      end
    end

    test "is the row with Forager's number, never the row with that sequence", %{run: run} do
      # Forager's numbers differ from the sequences.
      row!(run, 1, 2, "plan-the-build")
      row!(run, 2, 3, "implement-changes")
      row!(run, 3, nil, "review-changes")

      assert %Session{sequence: 1, workflow: "plan-the-build"} = Stages.request_session(run, 2)
      assert %Session{sequence: 2, workflow: "implement-changes"} = Stages.request_session(run, 3)

      # No row has Forager's number 1, and other rows have higher numbers: the newest row.
      assert %Session{sequence: 3} = Stages.request_session(run, 1)
    end

    test "is the newest session for no number and for 0", %{run: run} do
      row!(run, 1, 1, "plan-the-build")
      row!(run, 2, 2, "implement-changes")

      for number <- [nil, 0] do
        assert %Session{sequence: 2} = session = Stages.request_session(run, number)
        assert session.workflow == "implement-changes"
      end
    end

    test "is the open session for a number above every reported one", %{run: run} do
      row!(run, 1, nil, "plan-the-build")
      assert %Session{sequence: 1} = Stages.request_session(run, 1)

      Repo.delete_all(from s in Session, where: s.dispatch_run_id == ^run.id)
      row!(run, 1, 1, "plan-the-build")
      row!(run, 2, nil, "implement-changes")
      row!(run, 3, 2, "review-changes")

      assert %Session{sequence: 2, workflow: "implement-changes"} = Stages.request_session(run, 7)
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
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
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

  describe "a new run after a session that only reads what an earlier session of its run left" do
    setup %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build implement-changes review-changes)))])

      :ok =
        Processes.record_declared(scope.workspace, %{
          "plan-the-build" => :write,
          "implement-changes" => :write,
          "review-changes" => :read
        })

      {work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(run, 1)
      %{work_item: work_item, run: run}
    end

    defp resolved(scope, work_item, resolution),
      do:
        Stages.resolve_escalation(scope, reload(work_item), resolution, nil, expect_stage: @build)

    test "Run another round after the review stopped starts the workflow before it", %{
      scope: scope,
      work_item: work_item,
      run: run
    } do
      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "review-changes"}} = report(run, 2)
      assert report(run, 3, "failed") == :end
      assert %WorkItem{stage_state: :escalated, stage_entry: 2} = reload(work_item)

      assert Stages.starts_in(work_item, :another_round) == {:run, "implement-changes", "Build"}
      {:ok, work_item} = resolved(scope, work_item, :another_round)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 1, round: 1} =
               again = newest_run(work_item)

      # The review then runs as that run's second session.
      walk!(again, :write)
      claim!(again)
      :ok = verdict!(again, "passed")
      assert {:session, %{session: 2, workflow: "review-changes"}} = report(again, 1)
    end

    test "an accept of the workflow before the review is not offered, and is refused", %{
      scope: scope,
      work_item: work_item,
      run: run
    } do
      :ok = verdict!(run, "escalate")
      assert report(run, 2) == :end

      assert %{accept_joins: true} = Stages.status(work_item, scope)
      assert %{entry: nil, run: :none} = Stages.accept_starts(reload(work_item))

      assert resolved(scope, work_item, :accept) == {:error, :invalid}
      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = reload(work_item)
      assert runs(work_item) |> Enum.map(& &1.id) == [run.id]
    end

    test "an accept before a workflow that can start a run is offered, and starts it", %{
      scope: scope
    } do
      {work_item, run} = taken_in!(scope)
      :ok = verdict!(run, "escalate")
      assert report(run, 1) == :end

      assert %{accept_joins: false} = Stages.status(work_item, scope)
      assert Stages.accept_starts(reload(work_item)).entry == "implement-changes"
      {:ok, work_item} = resolved(scope, work_item, :accept)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 1} = newest_run(work_item)
    end
  end

  describe "a passed verdict while the stage owns an open blocking finding" do
    # The run closes the finding `number` of its stage as fixed.
    defp fixed!(run, number) do
      event = %{
        kind: "close_fixed",
        by: "code-reviewer",
        number: number,
        target_id: Target.dispatched_id(run.workspace_id, run.id),
        reason: "Fixed."
      }

      {:ok, _answer} =
        Apiary.Findings.post(
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          %{run_id: Ecto.UUID.generate(), dispatch_run_id: run.id},
          %{bases: [], events: [event]}
        )

      :ok
    end

    defp pushed(run, verdict, points \\ nil) do
      document = %{"verdict" => verdict}
      document = if points, do: Map.put(document, "points", points), else: document

      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "verdict",
        document,
        stage_id: run.stage_id
      )
    end

    test "goes back to the start of Build, is stored before the repair, and is refused at " <>
           "the review until the finding is closed",
         %{scope: scope} do
      review = %{"workflow" => "review-changes", "return" => %{"stage" => @build}}
      small_change = Map.put(loop(workflows(["small-change"])), "when", %{"track" => "small"})

      # The approval of Plan records its gate's first track, so the last loop never runs.
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "small", "name" => "Small"}
      ]

      plan_gate = %{"kind" => "person", "approvers" => "members", "tracks" => ~w(standard small)}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          stage(@plan, "Plan", workflows(["plan-a-ticket"]), %{"gate" => plan_gate}),
          build(
            [
              loop(workflows(["plan-the-build"])),
              loop(workflows(["write-acceptance-checks"])),
              loop([%{"workflow" => "implement-changes"}, review]),
              small_change
            ],
            %{"gate" => %{"kind" => "none"}}
          ),
          stage(@verify, "Verify", workflows(["verify-a-ticket"]))
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      {:ok, _work_item} = Stages.approve(scope, reload(work_item), nil, expect_stage: @plan)

      claimed = fn ->
        run = newest_run(work_item)
        walk!(run, :read)
        run = claim!(run)
        non_judging!(run, ["implement-changes"])
        run
      end

      # The review raises f1 and asks to go back: a new run starts at Build's first entry.
      first = claimed.()

      for {workflow, session} <- [{"write-acceptance-checks", 1}, {"implement-changes", 2}] do
        assert {:ok, _version} = pushed(first, "passed")
        assert {:session, %{workflow: ^workflow}} = report(first, session)
      end

      assert {:session, %{workflow: "review-changes"}} = report(first, 3)
      number = blocking_finding!(first, "An acceptance check must be written again")
      go_back = [%{"text" => "Write the check again.", "action" => "go_back"}]
      assert {:ok, _version} = pushed(first, "changes-requested", go_back)
      assert report(first, 4) == :end

      # The entries before the review end `passed` with f1 open.
      second = claimed.()
      assert second.id != first.id
      assert second.workflow == "plan-the-build"
      assert {:ok, _version} = pushed(second, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(second, 1)
      assert {:ok, _version} = pushed(second, "passed")
      assert {:session, %{workflow: "implement-changes"}} = report(second, 2)

      # `passed` leaves the loop, so the review after implement-changes is no later entry.
      assert {:error, {:open_blocking_findings, _refusal}} = pushed(second, "passed")
      assert {:session, %{workflow: "review-changes"}} = report(second, 3)

      # The loop after the review is for another track, so the review ends the sequence.
      assert {:error, {:open_blocking_findings, %{stage_id: @build, findings: ["f1"]}}} =
               pushed(second, "passed")

      :ok = fixed!(second, number)
      assert {:ok, _version} = pushed(second, "passed")
      assert report(second, 4) == :end

      assert approvals(work_item, @build) == 1
      assert escalations(work_item) == []
      assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
    end

    test "is stored for the first of two entries, and refused for the last", %{scope: scope} do
      save_after_plan!(
        scope,
        stage(@verify, "Verify", workflows(["record-demos", "verify-a-ticket"]), %{
          "shared_run" => true
        })
      )

      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      run = newest_run(work_item)
      walk!(run, :read)
      run = claim!(run)
      blocking_finding!(run, "The page is blank")

      assert {:ok, _version} = pushed(run, "passed")
      assert {:session, %{workflow: "verify-a-ticket"}} = report(run, 1)
      assert {:error, {:open_blocking_findings, _refusal}} = pushed(run, "passed")
    end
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
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          document,
          stage_id: run.stage_id
        )

      :ok
    end

    # The sessions of the loop from implement-changes in session `from`, round 1: each
    # round's review requests changes, and round 3's raises f1, a blocking finding, and
    # stores `last`, which ends the run at the round limit. The finding is closed after, as
    # a run that fixed it would close it, so that a later run of Build may pass.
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
          blocking_finding!(run, "The total is wrong")
          :ok = verdict_document!(run, last)
          assert report(run, implement + 1) == :end

          Repo.update_all(
            from(f in Apiary.Findings.Finding, where: f.work_item_id == ^run.work_item_id),
            set: [state: "fixed"]
          )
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

    test "changes requested start the loop's next round in the same run; round 3 with an open blocking finding escalates with it",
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
                 "The agent used 3 of 3 review rounds, and 1 blocking finding is still open.",
               "action" => "run_again",
               "findings" => [
                 %{
                   "severity" => "blocking",
                   "text" => "The total is wrong. Subtract the discount first."
                 }
               ]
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
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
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
          served: hd(Stages.counted_verdict_versions(work_item)).run_id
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
    defp at_build_with_change_request!(scope, level \\ :read) do
      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      change_request = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      run = newest_run(work_item)
      walk!(run, level)
      assert %{shared_run: true} = Stages.session_flags(run, level)
      registered = Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: run.id})

      # The documents' `run_settings`, as the claim gives them for the first session.
      first = %{"model_choice" => %{"runtime" => "claude", "model" => "claude-sonnet-5-5"}}
      {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, first)} end)
      {work_item, run, change_request, registered}
    end

    test "a request with a merged base replaces the base of the findings on the run's target",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {work_item, run} = taken_in!(scope)

      :ok =
        Apiary.Runs.Target.insert_new(work_item.organisation_id, work_item.workspace_id, [
          WorkItem.target(work_item)
        ])

      target_id = Apiary.Runs.Target.dispatched_id(work_item.workspace_id, run.id)
      assert is_binary(target_id)

      bases = fn ->
        for b <- Apiary.Findings.bases(reload(work_item), %{"." => target_id}), do: b.base
      end

      # A base that is current replaces nothing.
      assert {:session, _first} =
               before_first(run, %{base: "current", base_version: @base_version})

      assert bases.() == []

      :ok = verdict!(run, "passed")
      merged = String.duplicate("b", 40)

      assert {:session, %{session: 2}} =
               Stages.next_session(run, %{
                 session: 1,
                 state: "succeeded",
                 reason: nil,
                 base: "merged",
                 base_version: merged
               })

      assert bases.() == [merged]

      # The same merged base again writes nothing.
      :ok = verdict!(run, "passed")

      assert Stages.next_session(run, %{
               session: 2,
               state: "succeeded",
               reason: nil,
               base: "merged",
               base_version: merged
             }) == :end

      assert bases.() == [merged]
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

      # The session's verdict keeps the version of the change request it was given on.
      assert %{draft_version: "0123456789abcdef0123456789abcdef01234567"} =
               Stages.Artifacts.newest_of_run(run, "verdict", "main")

      # After a reported session, the answered request still gets its answer.
      assert before_first(run) == {:session, first}
      assert Stages.next_session_check(run) == :ok

      # The next session's verdict keeps its own; the one before keeps the first.
      :ok = verdict!(run, "passed")

      _answer =
        Stages.next_session(run, %{
          session: 2,
          state: "succeeded",
          reason: nil,
          draft_version: "89abcdef0123456789abcdef0123456789abcdef"
        })

      drafts =
        Repo.all(
          from v in Apiary.Artifacts.Version,
            where: v.run_id == ^run.id,
            order_by: v.number,
            select: {v.number, v.draft_version}
        )

      assert drafts == [
               {1, "0123456789abcdef0123456789abcdef01234567"},
               {2, "89abcdef0123456789abcdef0123456789abcdef"}
             ]
    end

    test "is a mismatch after a reported session when it was never answered, and an error with a state",
         %{scope: scope} do
      save!(scope, [build(workflows(~w(plan-the-build write-acceptance-checks)))])
      {_work_item, run} = taken_in!(scope)

      assert Stages.next_session(run, %{session: 0, state: "succeeded", reason: nil}) ==
               {:error, :invalid_request}

      assert Stages.next_session(run, %{session: 0, state: nil, reason: "timeout"}) ==
               {:error, :invalid_request}

      # A version of the base that the base of the findings could not store.
      for number <- [0, 1], state = if(number == 0, do: nil, else: "succeeded") do
        assert Stages.next_session(run, %{
                 session: number,
                 state: state,
                 reason: nil,
                 base: "merged",
                 base_version: "main branch"
               }) == {:error, :invalid_request, "base_version"}
      end

      assert [%Session{sequence: 1, forager_session: nil}] = sessions(run)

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

  describe "a run of a work item with a change request, in a loop of a stage without shared_run" do
    test "keeps its entry at the loop's place, with the type settings of its documents", %{
      scope: scope
    } do
      save_after_plan!(
        scope,
        stage(@build, "Build", [loop(workflows(~w(implement-changes review-changes)))])
      )

      {_work_item, run, _change_request, _registered} = at_build_with_change_request!(scope)
      assert %DispatchRun{stage_entry: 0, loop_entry: 0, workflow: "implement-changes"} = run

      assert %{"0.0" => %{"workflow" => "implement-changes"} = kept} = session_settings(run)
      assert map_size(session_settings(run)) == 1
      assert kept["type_settings"] == Stages.session_flags(run, :read).type_settings

      assert {:session, %{session: 1, workflow: "implement-changes"} = first} = before_first(run)
      assert first.type_settings == kept["type_settings"]
      assert report(run, 1) == :end
    end

    test "keeps a body entry's full_suite false for a write run, as its documents have it", %{
      scope: scope
    } do
      save_after_plan!(
        scope,
        stage(@build, "Build", [
          loop([
            %{"workflow" => "write-acceptance-checks", "full_suite" => false},
            %{"workflow" => "implement-changes"}
          ])
        ])
      )

      {_work_item, run, _change_request, _registered} =
        at_build_with_change_request!(scope, :write)

      assert %DispatchRun{stage_entry: 0, loop_entry: 0, workflow: "write-acceptance-checks"} =
               run

      assert %{"0.0" => kept} = session_settings(run)
      assert kept["type_settings"] == %{"full_suite" => false}
      assert kept["type_settings"] == Stages.session_flags(run, :write).type_settings
    end

    test "keeps the loop's full_suite true for a write run of a body entry that sets none", %{
      scope: scope
    } do
      save_after_plan!(
        scope,
        stage(@build, "Build", [loop(workflows(~w(implement-changes review-changes)))])
      )

      {_work_item, run, _change_request, _registered} =
        at_build_with_change_request!(scope, :write)

      assert %DispatchRun{stage_entry: 0, loop_entry: 0} = run
      assert %{"0.0" => kept} = session_settings(run)
      assert kept["type_settings"] == %{"full_suite" => true}
      assert kept["type_settings"] == Stages.session_flags(run, :write).type_settings
    end

    test "a version of its run outside the loop keeps the run's round in the writer's words", %{
      scope: scope
    } do
      save_after_plan!(
        scope,
        stage(
          @build,
          "Build",
          workflows(~w(plan-the-build)) ++ [loop(workflows(~w(implement-changes review-changes)))]
        )
      )

      {work_item, run, _change_request, registered} = at_build_with_change_request!(scope)
      assert %DispatchRun{stage_entry: 0, loop_entry: nil, round: 1} = run
      assert [%Session{sequence: 1}] = sessions(run)
      :ok = verdict!(run, "passed")

      [version] =
        for artifact <- Apiary.Artifacts.with_sessions(Apiary.Artifacts.list(work_item)),
            version <- artifact.versions,
            version.run_id == run.id,
            do: version

      assert version.run.sessions == []

      assert ApiaryWeb.ArtifactComponents.writer(version) ==
               "Run #{registered.number} · round 1"
    end

    test "a later claim whose documents have no shared_run forgets what the first kept, until a session ended",
         %{scope: scope} do
      save_after_plan!(
        scope,
        stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
      )

      {_work_item, run, _change_request, _registered} = at_build_with_change_request!(scope)
      assert {:session, %{session: 1}} = before_first(run)
      assert [%Session{sequence: 0}, %Session{sequence: 1}] = sessions(run)

      claim!(run)
      assert sessions(run) == []
      assert session_settings(run) == nil
      assert before_first(run) == {:error, :not_found}
      assert report(run, 1) == {:error, :not_found}

      # A run that reported a session keeps its rows at a later claim.
      {_work_item, run, _change_request, _registered} = at_build_with_change_request!(scope)
      assert {:session, %{session: 1}} = before_first(run)
      assert report(run, 1) == :end
      claim!(run)
      assert [%Session{sequence: 0}, %Session{sequence: 1, forager_session: 1}] = sessions(run)
      assert %{"0" => _entry} = session_settings(run)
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

        # The claim keeps the run's one entry, as the documents have it.
        assert %{"0" => %{"workflow" => "plan-the-build"} = kept} = session_settings(run)
        assert map_size(session_settings(run)) == 1
        assert kept["type_settings"] == Stages.session_flags(run, :read).type_settings
        model = %{"runtime" => "claude", "model" => "claude-sonnet-5-5"}
        assert kept["model_choice"] == model

        if new? do
          assert {:session, %{session: 1, workflow: "plan-the-build"} = first} =
                   before_first(run, %{base: "merged", base_version: @base_version})

          assert first.time_limit_minutes == kept["time_limit_minutes"]
          assert first.model_choice == model
          assert first.type_settings == kept["type_settings"]
          assert before_first(run) == {:session, first}
        end

        # The change request closes during the run: the run's requests go on.
        change_request
        |> Ecto.Changeset.change(state: :closed, ended_at: DateTime.utc_now())
        |> Repo.update!()

        # The session's end is the end of the run, and steps nothing. The row keeps no
        # state: a session reported failed in a run that exits completed changes nothing.
        :ok = verdict!(run, "passed")

        assert Stages.next_session(run, %{
                 session: 1,
                 state: "failed",
                 reason: nil,
                 draft_version: "0123456789abcdef0123456789abcdef01234567",
                 base: "current",
                 base_version: @base_version
               }) == :end

        assert report(run, 1) == :end
        assert report(run, 2) == {:error, :run_ended}

        assert Stages.next_session_check(run) ==
                 {:error, :run_ended, if(new?, do: [1, 0], else: [1])}

        if new?, do: assert({:session, %{session: 1}} = before_first(run))
        assert %WorkItem{stage_state: :running, stage_entry: 0} = reload(work_item)

        assert %Session{
                 sequence: 1,
                 forager_session: 1,
                 state: nil,
                 reason: nil,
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

  # The entries that `starts_fixture/3` makes processes of.
  @triage %{
    "id" => "triage-review",
    "workflow" => "triage-review",
    "when" => %{"feedback" => "new"}
  }
  @conflicts %{
    "id" => "resolve-conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }
  @out_of_date %{"id" => "update-from-base", "when" => %{"event" => "change.out_of_date"}}

  # The processes `entries` besides the taken-in one (`starts_fixture/3`).
  defp list!(scope, entries), do: starts_fixture(scope.workspace, entries)

  defp close!(change_request) do
    change_request
    |> Ecto.Changeset.change(state: :closed, ended_at: DateTime.utc_now())
    |> Repo.update!()
  end

  describe "a session of another process" do
    @checks %{
      "id" => "fix-checks",
      "workflow" => "fix-checks",
      "when" => %{"event" => "change.checks_failed"}
    }

    # A work item at Build, whose entries are the workflows `names`, with a change request,
    # beside the processes made of `list` (a v1 file for none); its run of Build, claimed
    # and registered. Every
    # workflow writes, but for `levels`. The stage has `shared_run: true` unless `shared`
    # is false; `later` are the stages after it, which it passes into with no gate; the
    # work item has no change request where `change_request` is false; `access` is the
    # level of the run's documents; `not_kept` is what the claim left out; `build` and `plan` are members
    # of the stages Build and Plan, `plan_run` what Plan's run pushes, and `tracks` the
    # tracks of the process.
    defp at_build_listing!(scope, names, list, opts \\ []) do
      extra = if Keyword.get(opts, :shared, true), do: %{"shared_run" => true}, else: %{}
      none = %{"gate" => %{"kind" => "none"}}
      extra = if opts[:later], do: Map.merge(extra, none), else: extra
      extra = Map.merge(extra, Keyword.get(opts, :build, %{}))
      plan_extra = Map.merge(none, Keyword.get(opts, :plan, %{}))
      plan = stage(@plan, "Plan", workflows(["plan-the-build"]), plan_extra)

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          plan,
          stage(@build, "Build", Keyword.get(opts, :sequence, workflows(names)), extra)
          | Keyword.get(opts, :later, [])
        ]
      }

      document =
        Map.merge(document, if(opts[:tracks], do: %{"tracks" => opts[:tracks]}, else: %{}))

      saved = Processes.save(scope, scope.workspace, document)
      assert match?({:ok, _version}, saved) or match?({:error, [%{error: :unchanged}]}, saved)
      if list != [], do: list!(scope, list)

      passed = fn run, _registered -> verdict!(run, "passed") end
      plan_run = Keyword.get(opts, :plan_run, passed)
      work_item = scope |> taken_in_fixture() |> end_run!(plan_run)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      change_request =
        if Keyword.get(opts, :change_request, true),
          do: Apiary.DeliveryFixtures.change_request_fixture(work_item)

      run = newest_run(work_item)
      registered = claim_listing!(scope, run, opts)
      %{work_item: work_item, run: run, registered: registered, change_request: change_request}
    end

    # The claim of `run`, with its registered run and the documents it sends.
    defp claim_listing!(scope, run, opts \\ []) do
      walk!(run, :write)
      names = ~w(resolve-conflicts triage-review fix-checks review-changes implement-changes)
      levels = Map.merge(Map.new(names, &{&1, :write}), Keyword.get(opts, :levels, %{}))

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
        set: [workflow_levels: levels]
      )

      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [state: :claimed])

      registered = Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: run.id})
      documents = Jason.encode!(%{"access" => Keyword.get(opts, :access, "write")})
      registered = registered |> Ecto.Changeset.change(run_documents: documents) |> Repo.update!()

      not_kept = Keyword.get(opts, :not_kept, %{})

      list = %{
        entries: Enum.reject(Stages.list_entries(run), &is_map_key(not_kept, &1.id)),
        not_kept: not_kept
      }

      {:ok, :ok} =
        Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, %{}, list)} end)

      registered
    end

    defp fact!(change_request, kind, key \\ "9a8b7c6d5e4f") do
      Repo.insert!(%Apiary.Facts.Fact{
        organisation_id: change_request.organisation_id,
        workspace_id: change_request.workspace_id,
        change_request_id: change_request.id,
        work_item_id: change_request.work_item_id,
        kind: kind,
        key: key,
        state: :open,
        summary: "The change needs work.",
        reported_at: DateTime.utc_now()
      })
    end

    defp handled?(fact), do: Repo.reload!(fact).handled_at != nil

    # What a person reads of each point of `escalation`.
    defp texts(escalation) do
      for point <- escalation.points,
          do: Enum.join([point["text"] | List.wrap(point["fix"])], " ")
    end

    # A member's request for changes at Build, with a note.
    defp note!(scope, work_item) do
      work_item = reload(work_item)

      Repo.insert!(%GateDecision{
        public_id: Apiary.PublicId.generate(GateDecision.prefix()),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        stage_id: @build,
        process_version_id: Processes.version_for(work_item).id,
        user_id: scope.user.id,
        kind: :request_changes,
        note: "Round the total up.",
        take_in: work_item.take_in,
        inserted_at: DateTime.utc_now()
      })
    end

    test "with a question in place of the stage's next session, the run's end steps nothing",
         %{scope: scope} do
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks implement-changes), [@triage])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      ended = %{session: 1, state: "succeeded", base: "conflicted"}
      assert Stages.next_session(ctx.run, ended) == :end
      assert Stages.next_session(ctx.run, ended) == :end
      assert report(ctx.run, 2) == {:error, :run_ended}
      assert Stages.newest_session(ctx.run).sequence == 1

      work_item = end_run!(ctx.work_item, nil)
      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = work_item
      assert [%Escalation{cause: :round_limit}] = escalations(work_item)
      assert {[], nil} = Stages.sweep(DateTime.utc_now(), nil)

      assert [%{workflow: "write-acceptance-checks"}] =
               Stages.run_sessions([ctx.registered.public_id])[ctx.registered.public_id]
    end

    test "that reaches its round limit asks a person, and its fact stays open", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [Map.put(@conflicts, "round_limit", 1)])
      fact = fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)

      # changes-requested of an event process handles nothing.
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      refute handled?(fact)

      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert [%Escalation{cause: :round_limit} = escalation] = escalations(ctx.work_item)

      assert texts(escalation) == [
               "The change needs work. This is still so after 1 round of resolve-conflicts."
             ]
    end

    test "starts in no run after a session of the stage that stopped the stage", %{scope: scope} do
      for shared <- [true, false],
          {verdict, state} <- [
            {"passed", "failed"},
            {"passed", "cancelled"},
            {nil, "failed"},
            {"escalate", "succeeded"},
            {nil, "succeeded"}
          ] do
        ctx =
          at_build_listing!(scope, ~w(write-acceptance-checks), [@conflicts], shared: shared)

        assert {:session, %{session: 1}} = before_first(ctx.run)
        fact = fact!(ctx.change_request, "change.conflicted")
        if verdict, do: :ok = verdict!(ctx.run, verdict)

        assert {shared, verdict, state, :end} ==
                 {shared, verdict, state, report(ctx.run, 1, state)}

        # The run's end stops a stage without shared_run.
        exit = if state == "succeeded", do: "completed", else: state
        exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: exit})
        cause = if verdict == "escalate", do: :escalate, else: :run_stopped
        assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)
        assert [%Escalation{cause: ^cause}] = escalations(ctx.work_item)
        refute handled?(fact)
      end
    end

    test "starts in no run after the session that reached the stage's round limit", %{
      scope: scope
    } do
      loop = loop(workflows(~w(review-changes)), 1)
      ctx = at_build_listing!(scope, [], [@conflicts], sequence: [loop])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      fact = fact!(ctx.change_request, "change.conflicted")
      blocking_finding!(ctx.run, "The total is wrong")
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      assert [%Escalation{cause: :round_limit}] = escalations(ctx.work_item)
      refute handled?(fact)
    end

    test "starts in no run of a stage its process does not mark, with no change request", %{
      scope: scope
    } do
      opts = [shared: false, change_request: false]
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage], opts)
      note!(scope, ctx.work_item)
      assert Stages.list_entries(ctx.run) == []

      assert {:session, %{workflow: "write-acceptance-checks"}} =
               before_first(ctx.run, %{base: "conflicted"})
    end

    test "starts in no run whose claim kept no mark of its stage", %{scope: scope} do
      ctx =
        at_build_listing!(scope, ~w(write-acceptance-checks), [@triage], change_request: false)

      note!(scope, ctx.work_item)
      kept = Map.take(session_settings(ctx.run), ["0"])

      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^ctx.run.id),
        set: [session_settings: kept]
      )

      assert {:session, %{workflow: "write-acceptance-checks"}} =
               before_first(ctx.run, %{base: "conflicted"})
    end

    test "of a stage without shared_run has no shared_run for a read run with no change request",
         %{scope: scope} do
      ship = stage(@ship, "Ship", workflows(~w(review-changes)))
      opts = [shared: false, later: [ship], change_request: false]
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage], opts)
      refute Stages.session_flags(ctx.run, :read).shared_run
    end
  end

  describe "a question of a conflict or of a process's round limit" do
    @once Map.put(@conflicts, "round_limit", 1)
    @conflicted "Resolve the conflicts with the base."
    @entries ~w(write-acceptance-checks implement-changes)

    # A member's Run another round.
    defp run_again!(scope, ctx, note \\ nil) do
      assert {:ok, work_item} =
               Stages.resolve_escalation(scope, reload(ctx.work_item), :another_round, note,
                 expect_stage: reload(ctx.work_item).stage_id
               )

      work_item
    end

    defp escalate!(run, points), do: verdict_document!(run, escalate_document(points))

    defp escalate_document(points),
      do: %{
        "verdict" => "escalate",
        "points" => for(text <- points, do: %{"text" => text, "action" => "run_again"})
      }

    defp open(work_item) do
      assert [escalation] = Enum.filter(escalations(work_item), &is_nil(&1.resolved_at))
      escalation
    end

    # The work item, at the entry `entry` of Build in the state `state`.
    defp at!(ctx, state, entry) do
      work_item = reload(ctx.work_item)
      assert %WorkItem{stage_id: @build, stage_state: ^state, stage_entry: ^entry} = work_item
      work_item
    end

    test "joins what the stage asked, which waits on", %{scope: scope} do
      for shared <- [true, false] do
        ctx = at_build_listing!(scope, @entries, [@triage], shared: shared)
        assert {:session, %{session: 1}} = before_first(ctx.run)
        push_output!(ctx.run, ctx.registered, questions_result(["Which export format?"]))

        :ok =
          verdict_document!(ctx.run, %{
            "verdict" => "changes-requested"
          })

        conflict = %{session: 1, state: "succeeded", base: "conflicted"}
        assert Stages.next_session(ctx.run, conflict) == :end
        work_item = at!(ctx, :waiting_answers, 0)
        assert texts(open(work_item)) == [@conflicted]

        # The answers start the stage's entry again, as with no process.
        exited!(ctx.run, Repo.reload!(ctx.registered))
        {:ok, _} = WorkItems.answer(scope, work_item, ctx.run.attempt, %{"1" => "PDF."})
        at!(ctx, :running, 0)
        assert newest_run(work_item).workflow == "write-acceptance-checks"
        assert Enum.all?(escalations(work_item), & &1.resolved_at)
      end
    end

    test "leaves the round of a loop to the answers of the stage's questions it joins", %{
      scope: scope
    } do
      body = workflows(~w(review-changes implement-changes))
      ctx = at_build_listing!(scope, [], [@triage], sequence: [loop(body, 3)])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "changes-requested")
      assert {:session, %{workflow: "implement-changes"}} = report(ctx.run, 1)
      assert {:session, %{workflow: "review-changes"}} = report(ctx.run, 2)
      push_output!(ctx.run, ctx.registered, questions_result(["Which export format?"]))
      conflict = %{session: 3, state: "succeeded", base: "conflicted"}
      assert Stages.next_session(ctx.run, conflict) == :end
      work_item = at!(ctx, :waiting_answers, 0)
      assert texts(open(work_item)) == [@conflicted]
      exited!(ctx.run, Repo.reload!(ctx.registered))
      {:ok, _} = WorkItems.answer(scope, work_item, ctx.run.attempt, %{"1" => "PDF."})

      assert %DispatchRun{workflow: "review-changes", loop_entry: 0, round: 3} =
               newest_run(work_item)
    end

    test "leaves the count of an entry's returns as it is", %{scope: scope} do
      review = %{
        "workflow" => "review-changes",
        "return" => %{"stage" => @plan, "limit" => 1}
      }

      ctx = at_build_listing!(scope, [], [@triage], sequence: [review])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      end_run!(reload(ctx.work_item), fn run, _registered -> verdict!(run, "passed") end)
      at!(ctx, :running, 0)

      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      assert before_first(run, %{base: "conflicted"}) == :end
      exited!(run, Repo.reload!(registered))
      run_again!(scope, ctx)

      run = newest_run(ctx.work_item)
      claim_listing!(scope, run)
      assert {:session, %{session: 1}} = before_first(run)
      :ok = verdict!(run, "changes-requested")
      assert report(run, 1) == :end
      assert %Escalation{cause: :return_limit} = open(at!(ctx, :escalated, 0))
    end

    test "leaves the place in a loop to Run another round", %{scope: scope} do
      body = workflows(~w(review-changes implement-changes))
      ctx = at_build_listing!(scope, [], [@triage], sequence: [loop(body, 3)])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "changes-requested")
      assert {:session, %{workflow: "implement-changes"}} = report(ctx.run, 1)
      assert {:session, %{workflow: "review-changes"}} = report(ctx.run, 2)
      :ok = verdict!(ctx.run, "changes-requested")
      conflict = %{session: 3, state: "succeeded", base: "conflicted"}
      assert Stages.next_session(ctx.run, conflict) == :end
      at!(ctx, :escalated, 0)

      assert Stages.starts_in(reload(ctx.work_item), :another_round) ==
               {:run, "implement-changes", "Build"}

      run_again!(scope, ctx, "Take the new total.")

      assert %WorkItem{stage_state: :running, stage_entry: 0, loop_entry: 1, stage_round: 2} =
               reload(ctx.work_item)

      assert %DispatchRun{workflow: "implement-changes", loop_entry: 1, round: 2} =
               newest_run(ctx.work_item)
    end

    test "offers only Run another round and Close", %{scope: scope} do
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage])
      assert before_first(ctx.run, %{base: "conflicted"}) == :end
      work_item = reload(ctx.work_item)
      opts = [expect_stage: @build]

      for act <- [:accept, {:move_back, @plan}, {:move_back, @build}, {:switch, "any"}] do
        assert Stages.resolve_escalation(scope, work_item, act, nil, opts) == {:error, :invalid}
        assert Stages.starts_in(work_item, act) == :none
      end

      for stage <- [@plan, @build] do
        assert Stages.move(scope, work_item, stage, nil, opts) == {:error, :invalid}
        assert Stages.starts_in(work_item, {:move, stage}) == :none
      end

      assert Stages.approve(scope, work_item, nil, opts) == {:error, :not_at_gate}
      assert at!(ctx, :escalated, 0) == work_item

      # A close is the work item's, not an act on the escalation.
      assert Stages.resolve_escalation(scope, work_item, :close, nil, opts) == {:error, :invalid}
      assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, work_item)
    end

    test "at a gate for a conflict that no process can take starts no run", %{scope: scope} do
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage])
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      conflict = %{session: 1, state: "succeeded", base: "conflicted"}
      assert Stages.next_session(ctx.run, conflict) == :end
      at!(ctx, :escalated, 1)
      assert Stages.starts_in(reload(ctx.work_item), :another_round) == :none
      run_again!(scope, ctx)
      work_item = at!(ctx, :at_gate, 1)
      assert newest_run(work_item).id == ctx.run.id
    end

    test "waits for a person with the points of each fact, and the limit of 3", %{scope: scope} do
      ctx = at_gate!(scope, [Map.put(@conflicts, "round_limit", 3)])
      fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, _first} = before_first(ctx.run, %{base: "conflicted"})

      for n <- 1..2 do
        :ok = verdict!(ctx.run, "changes-requested")
        conflict = %{session: n, state: "succeeded", base: "conflicted"}
        assert {:session, _again} = Stages.next_session(ctx.run, conflict)
      end

      :ok = verdict!(ctx.run, "changes-requested")
      conflict = %{session: 3, state: "succeeded", base: "conflicted"}
      assert Stages.next_session(ctx.run, conflict) == :end

      assert texts(open(ctx.work_item)) == [
               "The change needs work. This is still so after 3 rounds of resolve-conflicts.",
               "Merging the base still conflicts after 3 rounds of resolve-conflicts."
             ]
    end

    test "names the process's workflow by the name the workspace gives it", %{scope: scope} do
      ctx = at_gate!(scope, [Map.put(@conflicts, "round_limit", 1)])

      :ok =
        Apiary.Processes.record_declared(scope.workspace, %{
          "resolve-conflicts" => %{access: :write, name: "Fix conflicts"}
        })

      fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      assert texts(open(ctx.work_item)) == [
               "The change needs work. This is still so after 1 round of Fix conflicts."
             ]
    end

    test "of a feedback process is not asked after a note during its session, which starts the count again",
         %{scope: scope} do
      once = Map.put(@triage, "round_limit", 1)
      ctx = scope |> at_gate!([once]) |> then(&asked!(scope, &1))
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      :ok = verdict!(ctx.run, "passed")
      assert {:session, %{session: 2, workflow: "triage-review"}} = report(ctx.run, 1)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 2) == :end
      assert escalations(ctx.work_item) == []
      at!(ctx, :at_gate, 1)
    end

    test "of a process counts its rounds in every run of the take in, since a person's newest act",
         %{scope: scope} do
      twice = Map.put(@conflicts, "round_limit", 2)

      for act <- [nil, :note, :answer, :comment, :start, :take_in] do
        ctx = at_gate!(scope, [twice])
        fact!(ctx.change_request, "change.conflicted")
        ctx = list_run!(scope, ctx, "resolve-conflicts")
        assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)
        :ok = verdict!(ctx.run, "changes-requested")
        assert {:session, %{workflow: "resolve-conflicts"}} = report(ctx.run, 1)

        # The second session pauses: no request says what it left, so it counts nothing.
        {:ok, run} =
          Repo.transact(fn ->
            ctx.run
            |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
            |> Repo.update!()
            |> Apiary.Dispatches.requeue_for_pause(nil, nil)
          end)

        assert run.list_entry_id == @conflicts_id
        claim_listing!(scope, run)
        acted!(scope, ctx, act)
        assert {act, {:session, %{workflow: "resolve-conflicts"}}} = {act, before_first(run)}
        :ok = verdict!(run, "changes-requested")
        answer = report(run, 1)

        if act do
          assert {^act, {:session, %{workflow: "resolve-conflicts"}}} = {act, answer}
        else
          assert answer == :end

          assert texts(open(ctx.work_item)) == [
                   "The change needs work. This is still so after 2 rounds of" <>
                     " resolve-conflicts."
                 ]
        end
      end
    end

    # A person's act on the work item of `ctx` that starts the round count again; nil for
    # none, `:take_in` for a run of `ctx` in an earlier take in.
    defp acted!(_scope, _ctx, nil), do: :ok
    defp acted!(scope, ctx, :note), do: note!(scope, ctx.work_item)

    defp acted!(scope, ctx, :answer) do
      Repo.insert!(%Apiary.WorkItems.WorkItemEvent{
        organisation_id: ctx.work_item.organisation_id,
        workspace_id: ctx.work_item.workspace_id,
        work_item_id: ctx.work_item.id,
        kind: :answered,
        actor_kind: :person,
        actor_id: scope.user.id,
        at: DateTime.utc_now()
      })
    end

    # Run another round on a comment from outside, as `WorkItems.round_on_comment/4` marks it.
    defp acted!(scope, ctx, :comment) do
      comment = fact!(ctx.change_request, "change.review_commented", "c9")

      :ok =
        Apiary.Facts.Comments.mark(comment, scope.user.id, DateTime.utc_now(), ctx.work_item.id)
    end

    defp acted!(scope, ctx, :start) do
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(ctx.work_item), @conflicts_id,
                 expect_stage: @build
               )
    end

    defp acted!(_scope, ctx, :take_in),
      do: Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.run.id), set: [take_in: 9])

    test "Run another round on a process's round-limit question at the gate starts a run of the process",
         %{scope: scope} do
      ctx = at_gate!(scope, [@once])
      fact = fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      # The question holds the stage the work item is at.
      assert %Escalation{cause: :round_limit, stage_id: @build} = open(ctx.work_item)
      at!(ctx, :escalated, 1)

      assert Stages.starts_in(reload(ctx.work_item), :another_round) ==
               {:run, "resolve-conflicts", "Build"}

      run_again!(scope, ctx, "Use the new total.")
      work_item = at!(ctx, :at_gate, 1)
      assert Enum.all?(escalations(work_item), & &1.resolved_at)

      run = newest_run(work_item)
      assert run.id not in [ctx.run.id, ctx.first_run.id]

      assert %DispatchRun{
               state: :waiting,
               list_entry_id: @conflicts_id,
               workflow: "resolve-conflicts",
               stage_id: @build,
               stage_entry: nil
             } = run

      # The answer starts the count again: the run's first session runs the process.
      claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      assert handled?(fact)
      at!(ctx, :at_gate, 1)
    end
  end

  describe "the gate of a stage whose runs go on" do
    # A process whose harness delivers `pull-request`, read at the work item's version.
    defp delivers!(work_item) do
      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "end_of_run"},
        "json_schema" => %{"type" => "object"}
      }

      template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
      id = Processes.version_for(reload(work_item)).id

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^id),
          set: [template: template]
        )
    end

    # Version `number` of `artifact`, made by `run`.
    defp made!(artifact, number, run) do
      Apiary.DeliveryFixtures.version_fixture(artifact, number,
        writer: :run,
        run_id: run.id,
        stage_id: run.stage_id,
        workflow: run.workflow,
        inserted_at: DateTime.utc_now()
      )
    end

    defp covered(work_item, stage_id) do
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :approve,
          where: d.stage_id == ^stage_id,
          order_by: d.inserted_at,
          select: d.versions
      )
    end

    defp approve(scope, work_item, stage_id),
      do: Stages.approve(scope, reload(work_item), nil, expect_stage: stage_id)

    # A work item at the gate of Build, whose shared run ended, beside the processes made of
    # `list`.
    defp at_gate!(scope, list, opts \\ []) do
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), list, opts)
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      delivers!(ctx.work_item)
      artifact = Apiary.DeliveryFixtures.artifact_fixture(ctx.work_item, "pull-request", "main")
      first = made!(artifact, 1, ctx.run)
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      at!(ctx, :at_gate, length(Keyword.get(opts, :sequence, [:one])))
      Map.merge(ctx, %{artifact: artifact, first: first})
    end

    # A run of the stage the work item is at, from its claim to the gate; with the version
    # `number` of `ctx.artifact` where it makes one.
    defp run_stage!(scope, ctx, number \\ nil) do
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{session: 1}} = before_first(run)
      :ok = verdict!(run, "passed")
      if number, do: made!(ctx.artifact, number, run)
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
    end

    # Version `number` of `ctx.artifact`, made at the gate by a run of a process alone.
    defp listed!(scope, ctx, number) do
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      version = made!(ctx.artifact, number, ctx.run)
      exited!(ctx.run, Repo.reload!(ctx.registered))
      version
    end

    # A process whose Build ends at a person's gate, with Ship after it.
    defp gated_build(extra \\ []) do
      ship = stage(@ship, "Ship", workflows(~w(ship-changes)))
      person = %{"gate" => %{"kind" => "person", "approvers" => "members"}}
      [later: [ship], build: person] ++ extra
    end

    test "an approval covers the version a process made at the gate, not a stage's run", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@conflicts], gated_build())
      second = listed!(scope, ctx, 2)
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      assert covered(ctx.work_item, @build) == [[second.public_id]]

      run_stage!(scope, ctx, 3)
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @ship)
      assert covered(ctx.work_item, @ship) == [[]]
    end

    test "with no process, an approval covers no version that the stage's run made", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [], gated_build())
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      assert covered(ctx.work_item, @build) == [[]]
    end

    test "an approval after a move to the stage covers what processes made there before, as the gate lists it",
         %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts], gated_build())
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      run_stage!(scope, ctx, 2)
      made = listed!(scope, ctx, 3)
      work_item = reload(ctx.work_item)
      assert {:ok, _moved} = Stages.move(scope, work_item, @ship, nil, expect_stage: @ship)
      run_stage!(scope, ctx)
      work_item = reload(ctx.work_item)

      changes =
        Stages.changes_since(
          work_item,
          Stages.Artifacts.list(work_item),
          nil,
          Processes.version_for(work_item)
        )

      assert Enum.map(changes.runs, & &1.version) == [made.public_id]
      assert {:ok, _work_item} = approve(scope, work_item, @ship)
      assert covered(work_item, @ship) == [[made.public_id]]
    end

    test "an approval covers no version older than one an earlier stage made after a move back",
         %{scope: scope} do
      ship = stage(@ship, "Ship", workflows(~w(ship-changes)))
      person = %{"gate" => %{"kind" => "person", "approvers" => "members"}}
      opts = [later: [stage(@verify, "Check", []), ship], build: person]
      ctx = at_gate!(scope, [@conflicts], opts)
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      listed!(scope, ctx, 2)
      work_item = reload(ctx.work_item)
      assert {:ok, _moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      run_stage!(scope, ctx, 3)
      assert {:ok, _work_item} = approve(scope, work_item, @build)
      assert {:ok, %WorkItem{stage_id: @ship}} = approve(scope, work_item, @verify)
      assert covered(work_item, @verify) == [[]]
    end

    test "an approval covers no version of an earlier take in", %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts])
      listed!(scope, ctx, 2)

      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id), set: [take_in: 2])

      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      assert covered(ctx.work_item, @build) == [[]]
    end

    # A run of the process made of the entry `id` alone, queued at the gate,
    # claimed, with `ctx.first_run` the stage's run.
    defp list_run!(scope, ctx, id, opts \\ []) do
      {:ok, run} =
        Repo.transact(fn -> Stages.queue_fact_run(reload(ctx.work_item), start_id(id)) end)

      registered = if Keyword.get(opts, :claim, true), do: claim_listing!(scope, run, opts)
      Map.merge(ctx, %{first_run: ctx.run, run: run, registered: registered})
    end

    defp number(run),
      do: Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.number)

    defp ask(scope, work_item, note \\ "Round the total up."),
      do: Stages.request_changes(scope, reload(work_item), note, nil, expect_stage: @build)

    defp hold(work_item), do: Stages.gate_hold(reload(work_item))

    test "a run that goes on holds Approve and a move forward, not a move back", %{scope: scope} do
      for claim <- [false, true] do
        ctx = at_gate!(scope, [@conflicts], gated_build())
        assert hold(ctx.work_item) == nil
        ctx = list_run!(scope, ctx, "resolve-conflicts", claim: claim)
        if claim, do: assert({:session, _first} = before_first(ctx.run, %{base: "conflicted"}))
        run = number(ctx.run)
        held = {:error, {:run_active, run}}
        assert hold(ctx.work_item) == %{run: run, workspace_id: scope.workspace.id, workflow: nil}
        assert approve(scope, ctx.work_item, @build) == held
        assert ask(scope, ctx.work_item) == held
        work_item = reload(ctx.work_item)
        move = &Stages.move(scope, work_item, &1, nil, expect_stage: @build)
        assert move.(@ship) == held
        assert covered(ctx.work_item, @build) == []
        assert [] == Repo.all(from d in GateDecision, where: d.kind == :request_changes)
        assert Stages.starts_in(work_item, :request_changes, true) == :none

        if claim do
          :ok = verdict!(ctx.run, "passed")
          assert report(ctx.run, 1) == :end
          exited!(ctx.run, Repo.reload!(ctx.registered))
          assert hold(ctx.work_item) == nil
          assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
        else
          assert {:ok, %WorkItem{stage_id: @plan}} = move.(@plan)
        end
      end
    end

    test "a run that does not write the work item's draft holds no Approve", %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts], gated_build())
      ctx = list_run!(scope, ctx, "resolve-conflicts")

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^ctx.run.id),
        set: [state: :resolved, access_level: :read]
      )

      assert hold(ctx.work_item) == nil
      assert {:ok, _work_item} = approve(scope, ctx.work_item, @build)
      assert Repo.reload!(ctx.run).state == :claimed
      assert %WorkItem{stage_id: @ship, stage_state: :running} = reload(ctx.work_item)
      assert [%DispatchRun{stage_id: @ship}] = waiting_runs(ctx.work_item)

      # The run that reads ends as before, and the next stage's run still waits for a
      # machine.
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @ship, stage_state: :running} = reload(ctx.work_item)
      assert [%DispatchRun{stage_id: @ship}] = waiting_runs(ctx.work_item)
    end

    defp waiting_runs(work_item),
      do:
        Repo.all(
          from r in DispatchRun, where: r.work_item_id == ^work_item.id and r.state == :waiting
        )

    test "Request changes passes a run that does not write the work item's draft",
         %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts], gated_build())
      ctx = list_run!(scope, ctx, "resolve-conflicts")

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^ctx.run.id),
        set: [state: :resolved, access_level: :read]
      )

      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      assert Repo.reload!(ctx.run).state == :claimed
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
      assert [%DispatchRun{stage_id: @build}] = waiting_runs(ctx.work_item)
    end

    test "Approve at the last stage passes a run that does not write the draft, which then ends",
         %{scope: scope} do
      person = %{"gate" => %{"kind" => "person", "approvers" => "members"}}
      ctx = at_gate!(scope, [@conflicts], build: person)
      ctx = list_run!(scope, ctx, "resolve-conflicts")

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^ctx.run.id),
        set: [state: :resolved, access_level: :read]
      )

      assert {:ok, %WorkItem{state: :closed, stage_state: :done}} =
               approve(scope, ctx.work_item, @build)

      assert %DispatchRun{state: :ended, end_cause: :closed} = Repo.reload!(ctx.run)
    end

    test "a move to another stage ends the run that waits there, and lets a claimed one go on", %{
      scope: scope
    } do
      for state <- [:waiting, :claimed] do
        ctx = at_gate!(scope, [@triage], gated_build())
        assert {:ok, %WorkItem{stage_id: @ship}} = approve(scope, ctx.work_item, @build)

        run =
          ctx.work_item |> newest_run() |> Ecto.Changeset.change(state: state) |> Repo.update!()

        work_item = reload(ctx.work_item)
        assert {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @ship)
        run = Repo.reload!(run)
        registered = Repo.get_by!(Run, dispatch_run_id: run.id)

        if state == :waiting do
          assert %{state: :ended, end_cause: :superseded} = run
          assert registered.state == "cancelled"
        else
          assert run.state == :claimed
          assert registered.state == "pending"
        end
      end
    end

    test "a run of a stage that the work item left holds Request changes too", %{scope: scope} do
      later = [
        stage(@verify, "Check", []),
        stage(@ship, "Ship", workflows(~w(implement-changes)), %{"shared_run" => true})
      ]

      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage], later: later)
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert {:ok, %WorkItem{stage_id: @ship}} = approve(scope, ctx.work_item, @verify)
      run = newest_run(ctx.work_item)
      claim_listing!(scope, run)
      assert {:session, _first} = before_first(run)
      work_item = reload(ctx.work_item)
      assert {:ok, back} = Stages.move(scope, work_item, @verify, nil, expect_stage: @ship)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = back
      assert %{workflow: nil} = hold(back)
      act = Stages.request_changes(scope, back, "Fix it.", nil, expect_stage: @verify)
      assert {:error, {:run_active, _number}} = act
    end

    test "a move ends a run for a note, which stays open", %{scope: scope} do
      ctx = at_gate!(scope, [@triage])
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      run = newest_run(ctx.work_item)
      assert %{state: :waiting, list_entry_id: @triage_id} = run
      move = &Stages.move(scope, reload(ctx.work_item), &2, nil, expect_stage: &1)
      assert {:ok, _work_item} = move.(@build, @plan)
      assert %{state: :ended, end_cause: :superseded} = Repo.reload!(run)

      note = fn ->
        for(
          %{kind: :request_changes} = note <- Stages.notes(reload(ctx.work_item)),
          do: note.note
        )
      end

      assert note.() == ["Round the total up."]
    end

    test "a run that cannot read a note holds Request changes too", %{scope: scope} do
      cases = [
        not_kept: [not_kept: %{"triage-review" => "key_cooling"}],
        level: [levels: %{"triage-review" => :read}],
        cancelled: [],
        ended: []
      ]

      for {reason, opts} <- cases do
        ctx = at_gate!(scope, [@triage, @conflicts])
        fact = fact!(ctx.change_request, "change.conflicted")
        ctx = list_run!(scope, ctx, "resolve-conflicts", opts)
        assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)

        if reason == :cancelled,
          do: cancel_requested!(ctx.registered)

        if reason == :ended do
          :ok = verdict!(ctx.run, "passed")
          assert report(ctx.run, 1) == :end
          assert Repo.reload!(fact).handled_at
        end

        run = number(ctx.run)

        assert {reason, hold(ctx.work_item)} ==
                 {reason, %{run: run, workspace_id: scope.workspace.id, workflow: nil}}

        assert ask(scope, ctx.work_item) == {:error, {:run_active, run}}
      end
    end

    defp cancel_requested!(registered) do
      registered
      |> Repo.reload!()
      |> Ecto.Changeset.change(cancel_requested_at: DateTime.utc_now())
      |> Repo.update!()
    end

    test "Request changes with no run going on starts a run of the feedback process alone", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@conflicts, @triage])
      work_item = reload(ctx.work_item)
      start = {:run, "triage-review", nil}
      assert Stages.starts_in(work_item, :request_changes, true) == start
      assert {:ok, %WorkItem{stage_state: :at_gate}} = ask(scope, ctx.work_item)
      run = newest_run(ctx.work_item)
      assert %{list_entry_id: @triage_id, workflow: "triage-review"} = run
      assert run.id != ctx.run.id

      assert hold(ctx.work_item) == %{
               run: number(run),
               workspace_id: scope.workspace.id,
               workflow: "triage-review"
             }

      claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
    end

    test "Request changes starts the stage as before where no process reads the note", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, %WorkItem{stage_state: :running}} = ask(scope, ctx.work_item)
      assert newest_run(ctx.work_item).list_entry_id == nil
    end

    # The run of the feedback process that Request changes started, claimed and in its
    # first session, with `ctx.first_run` the stage's run.
    defp asked!(scope, ctx) do
      assert {:ok, _work_item} = ask(scope, ctx.work_item, "Round the tax first.")
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      Map.merge(ctx, %{first_run: ctx.run, run: run, registered: registered})
    end

    test "a note that no session read starts a run at the run's end, once", %{scope: scope} do
      ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&asked!(scope, &1))
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: "failed"})
      second = newest_run(ctx.work_item)
      assert second.id != ctx.run.id
      assert second.list_entry_id == @triage_id

      # That run fails too: no other starts, and the note waits.
      registered = claim_listing!(scope, second)
      assert {:session, %{workflow: "triage-review"}} = before_first(second)
      exited!(second, registered |> Repo.reload!(), %{exit_state: "failed"})
      assert newest_run(ctx.work_item).id == second.id
      at!(ctx, :at_gate, 1)
    end

    test "a note that no session read starts no run where a member cancelled the run", %{
      scope: scope
    } do
      ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&asked!(scope, &1))
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      cancel_requested!(ctx.registered)
      exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: "cancelled"})
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "handles the facts that were open when it started, by its result", %{scope: scope} do
      for {verdict, state, handled?} <- [
            {"passed", "succeeded", true},
            {"changes-requested", "succeeded", false},
            {"passed", "failed", false},
            {"escalate", "succeeded", false}
          ] do
        ctx = at_gate!(scope, [@checks])
        fact = fact!(ctx.change_request, "change.checks_failed")
        ctx = list_run!(scope, ctx, "fix-checks")
        assert {:session, %{workflow: "fix-checks"}} = before_first(ctx.run)
        late = fact!(ctx.change_request, "change.checks_failed", "later")

        Repo.transact(fn ->
          {:ok,
           Apiary.Facts.Starter.opened(
             ctx.work_item.id,
             ctx.change_request.id,
             {late.kind, "later"}
           )}
        end)

        :ok = verdict!(ctx.run, verdict)

        # The process runs again, at least for the record that opened during the session,
        # unless a person must act first: after an escalation, or a session that stopped,
        # which asks a person on the process's row.
        answer = report(ctx.run, 1, state)

        if verdict == "escalate" or state == "failed",
          do: assert({verdict, state, answer} == {verdict, state, :end}),
          else: assert({:session, %{workflow: "fix-checks"}} = answer)

        if state == "failed" do
          assert %Apiary.WorkItems.WorkItemProcess{stage_state: :escalated} =
                   Repo.get_by!(Apiary.WorkItems.WorkItemProcess,
                     work_item_id: ctx.work_item.id,
                     process_id: @checks_id
                   )
        end

        assert {verdict, handled?(fact)} == {verdict, handled?}
        refute handled?(late)
      end
    end

    test "a feedback process that passed reads a note written during its session next", %{
      scope: scope
    } do
      ctx = scope |> at_gate!([@triage]) |> then(&asked!(scope, &1))
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      :ok = verdict!(ctx.run, "passed")
      assert {:session, %{session: 2, workflow: "triage-review"}} = report(ctx.run, 1)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 2) == :end
      at!(ctx, :at_gate, 1)
    end

    test "comments sent during a feedback run start one at its end, unless a session read them",
         %{
           scope: scope
         } do
      sent = fn ->
        ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&asked!(scope, &1))
        work_item = reload(ctx.work_item)
        stage = [expect_stage: @build]
        {:ok, _draft} = Feedback.add(scope, work_item, %{text: "Round the total up."}, stage)
        attempt = Explore.current(work_item, DateTime.utc_now()).step.attempt
        assert {:ok, _sent} = Feedback.send_all(scope, work_item, attempt, %{}, stage)
        assert newest_run(ctx.work_item).id == ctx.run.id
        ctx
      end

      ctx = sent.()
      exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: "failed"})
      second = newest_run(ctx.work_item)
      assert second.id != ctx.run.id
      registered = claim_listing!(scope, second)
      assert {:session, %{workflow: "triage-review"}} = before_first(second)
      exited!(second, Repo.reload!(registered), %{exit_state: "failed"})
      assert newest_run(ctx.work_item).id == second.id

      ctx = sent.()
      :ok = verdict!(ctx.run, "passed")
      assert {:session, %{session: 2, workflow: "triage-review"}} = report(ctx.run, 1)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 2) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "a run for an open fact starts at the stage, for the fact's process", %{scope: scope} do
      ctx = at_gate!(scope, [@triage, @out_of_date, @conflicts, @checks])

      start = fn id ->
        Repo.transact(fn -> Stages.queue_fact_run(reload(ctx.work_item), start_id(id)) end)
      end

      assert start.("no-such-entry") == {:error, :no_entry}

      # The merge alone runs in a run of its process, with the workflow for a conflict.
      assert {:ok, run} = start.("update-from-base")

      assert %{list_entry_id: @update_id, workflow: "resolve-conflicts", stage_entry: nil} =
               run

      at!(ctx, :at_gate, 1)
      assert start.("update-from-base") == {:error, :run_active}

      registered = claim_listing!(scope, run)
      assert before_first(run) == :end
      exited!(run, registered)
      assert {:ok, run} = start.("fix-checks")
      assert %{list_entry_id: @checks_id, workflow: "fix-checks"} = run

      {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, reload(ctx.work_item))
      assert start.("fix-checks") == {:error, :not_live}
    end

    # A target of the work item's workspace other than the work item's first: the
    # collection R_web.
    defp web_target(work_item) do
      Target.id_of(work_item.organisation_id, work_item.workspace_id, %{
        adapter_id: work_item.adapter_id,
        collection_external_ref: "R_web",
        system: "forge.example.com",
        path: "acme/web"
      })
    end

    test "a start of a process joins its run in the same target, and runs apart in another", %{
      scope: scope
    } do
      ctx = scope |> at_gate!([@checks]) |> then(&list_run!(scope, &1, "fix-checks"))
      work_item = reload(ctx.work_item)
      web = web_target(work_item)

      start = fn opts ->
        Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), @checks_id, opts) end)
      end

      assert start.([]) == {:error, :run_active}
      assert Stages.process_live_run(work_item, @checks_id, ctx.run.target_id).id == ctx.run.id
      assert Stages.process_live_run(work_item, @checks_id, web) == nil

      assert {:ok, %DispatchRun{list_entry_id: @checks_id, target_id: ^web} = run} =
               start.(target: web)

      assert start.(target: web) == {:error, :run_active}
      assert Stages.process_live_run(work_item, @checks_id, web).id == run.id
    end

    test "a run that an adapter's record starts runs in its change request's target, and joins the run there",
         %{scope: scope} do
      ctx = at_gate!(scope, [@checks])
      work_item = reload(ctx.work_item)
      connection = Repo.get!(Apiary.Adapters.Connection, work_item.connection_id)

      source_collection_fixture(scope, connection, %{
        external_ref: "R_web",
        target_system: "forge.example.com",
        target_path: "acme/web"
      })

      change_request =
        Apiary.DeliveryFixtures.change_request_fixture(work_item,
          adapter_id: work_item.adapter_id,
          collection: "R_web"
        )

      opened = fn change_request, key ->
        fact!(change_request, "change.checks_failed", key)

        Repo.transact(fn ->
          {:ok,
           Apiary.Facts.Starter.opened(
             work_item.id,
             change_request.id,
             {"change.checks_failed", key}
           )}
        end)
      end

      checks_runs = fn ->
        Repo.all(
          from d in DispatchRun,
            where: d.work_item_id == ^work_item.id and d.list_entry_id == @checks_id,
            order_by: d.inserted_at,
            select: d.target_id
        )
      end

      web = web_target(work_item)
      assert {:ok, :ok} = opened.(change_request, "1")
      assert checks_runs.() == [web]

      # A second record of that change request joins its run.
      assert {:ok, :ok} = opened.(change_request, "2")
      assert checks_runs.() == [web]

      # A record of a change request of the work item's target starts a run there.
      first = Repo.get!(Target, ctx.run.target_id)

      ctx.change_request
      |> Ecto.Changeset.change(
        adapter_id: first.adapter_id,
        collection: first.collection_external_ref
      )
      |> Repo.update!()

      assert {:ok, :ok} = opened.(ctx.change_request, "3")
      assert checks_runs.() == [web, first.id]

      # A run reads the records of the change requests in its target alone.
      keys = fn target_id ->
        run =
          Repo.one!(
            from d in DispatchRun,
              where: d.work_item_id == ^work_item.id and d.list_entry_id == @checks_id,
              where: d.target_id == ^target_id
          )

        for %{kind: "change.checks_failed", key: key} <-
              Apiary.Facts.Reader.open(reload(work_item), run: run),
            do: key
      end

      assert Enum.sort(keys.(web)) == ["1", "2"]
      assert keys.(first.id) == ["3"]
    end

    test "no run for a fact starts while a person is asked, or for a merge with no conflict process",
         %{
           scope: scope
         } do
      ctx = at_gate!(scope, [@out_of_date, @checks])

      start = fn id ->
        Repo.transact(fn -> Stages.queue_fact_run(reload(ctx.work_item), start_id(id)) end)
      end

      assert start.("update-from-base") == {:error, :no_entry}

      ctx = list_run!(scope, ctx, "fix-checks")
      fact!(ctx.change_request, "change.checks_failed")
      assert {:session, _first} = before_first(ctx.run)
      :ok = escalate!(ctx.run, ["The test needs a decision."])
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      # The process's row waits for a person; Deliver stays at its gate.
      assert [%{stage_state: :escalated}] = process_rows(ctx.work_item, @checks_id)
      at!(ctx, :at_gate, 1)
      start = fn -> Stages.queue_fact_run(reload(ctx.work_item), @checks_id) end
      assert Repo.transact(start) == {:error, :row_active}
    end

    test "a run for a fact continues after a pause at a stage that waits", %{scope: scope} do
      ctx = at_gate!(scope, [@checks])
      ctx = list_run!(scope, ctx, "fix-checks")

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :waiting_inputs)

      {:ok, continuation} =
        Repo.transact(fn ->
          ctx.run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert %DispatchRun{list_entry_id: @checks_id} = continuation
    end

    test "the continuation of a run of a process that paused in its session answers by the order",
         %{scope: scope} do
      ctx = at_gate!(scope, [@checks])
      ctx = list_run!(scope, ctx, "fix-checks")
      fact!(ctx.change_request, "change.checks_failed")
      assert {:session, %{workflow: "fix-checks"}} = before_first(ctx.run)

      # The run pauses in that session, with the fact still open.
      {:ok, continuation} =
        Repo.transact(fn ->
          ctx.run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert %DispatchRun{list_entry_id: @checks_id} = continuation
      _registered = claim_listing!(scope, continuation)

      # The paused session ran for the process, not the stage, so the order answers: the
      # process gets its session again.
      assert {:session, %{workflow: "fix-checks"}} = before_first(continuation)

      assert [%{source: :list, list_entry_id: @checks_id}] =
               Stages.session_rows_by_dispatch_run([continuation.id])[continuation.id]
    end
  end

  describe "Run another round on a comment from outside" do
    # A comment from outside on `change_request`, as the adapter reports it.
    defp comment!(change_request, text \\ "Round the tax too.", key \\ "c1") do
      change_request
      |> fact!("change.review_commented", key)
      |> Ecto.Changeset.change(
        comment_author_name: "Riley Example",
        comment_text: text,
        comment_url: "https://example.com/pull/7#comment-1"
      )
      |> Repo.update!()
    end

    defp round_on(scope, work_item, fact),
      do: WorkItems.round_on_comment(scope, reload(work_item), fact.id, expect_stage: @build)

    defp comment_notes(work_item),
      do: for(%{kind: :comment} = note <- Stages.run_notes(reload(work_item)), do: note)

    # The run of the feedback process that Run another round on a first comment started,
    # claimed, with `ctx.first_run` the stage's run.
    defp round_run!(scope, ctx) do
      first = comment!(ctx.change_request, "Round it first.", "c0")
      assert {:ok, _work_item} = round_on(scope, ctx.work_item, first)
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      Map.merge(ctx, %{first_run: ctx.run, run: run, registered: registered})
    end

    test "the comment starts nothing; the act marks it and starts a run of the process that reads it",
         %{scope: scope} do
      ctx = at_gate!(scope, [@triage, @conflicts])
      fact = comment!(ctx.change_request)

      Repo.transact(fn ->
        {:ok,
         Apiary.Facts.Starter.opened(ctx.work_item.id, ctx.change_request.id, {fact.kind, "c1"})}
      end)

      assert newest_run(ctx.work_item).id == ctx.run.id
      assert comment_notes(ctx.work_item) == []

      assert {:ok, %WorkItem{stage_state: :at_gate}} = round_on(scope, ctx.work_item, fact)

      assert %{acted_by_id: by, acted_at: %DateTime{}, acted_work_item_id: on} =
               Repo.reload!(fact)

      assert {by, on} == {scope.user.id, ctx.work_item.id}

      run = newest_run(ctx.work_item)
      assert %{list_entry_id: @triage_id, workflow: "triage-review"} = run
      assert run.id != ctx.run.id

      assert [%{author: "Riley Example", note: "Round the tax too.", id: nil, user_id: nil}] =
               comment_notes(ctx.work_item)

      # The run reads the note of the change request a run opened once.
      assert Repo.reload!(ctx.change_request).origin == :run
      texts = for note <- Stages.run_notes(reload(ctx.work_item), run), do: note.note
      assert Enum.count(texts, &(&1 == "Round the tax too.")) == 1

      # The stage's notes on the page leave it out; the Thread shows it.
      assert Enum.all?(Stages.notes(reload(ctx.work_item)), &(&1.kind != :comment))
      claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      assert round_on(scope, ctx.work_item, fact) == {:error, :already_acted}
    end

    test "during a run that reads notes, the act queues nothing and the run reads the comment next",
         %{scope: scope} do
      ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&round_run!(scope, &1))
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      comment = comment!(ctx.change_request)
      assert {:ok, _work_item} = round_on(scope, ctx.work_item, comment)
      assert newest_run(ctx.work_item).id == ctx.run.id
      :ok = verdict!(ctx.run, "passed")
      assert {:session, %{workflow: "triage-review"}} = report(ctx.run, 1)
    end

    test "a comment that the run of the process never read starts a run at its end", %{
      scope: scope
    } do
      ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&round_run!(scope, &1))
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      assert {:ok, _work_item} = round_on(scope, ctx.work_item, comment!(ctx.change_request))
      exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: "failed"})
      second = newest_run(ctx.work_item)
      assert {second.id != ctx.run.id, second.list_entry_id} == {true, @triage_id}
    end

    test "a comment that the run of the process never read starts a run away from a gate too", %{
      scope: scope
    } do
      for state <- [:done, :waiting_inputs] do
        ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&round_run!(scope, &1))

        Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: state)

        assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
        assert {:ok, _work_item} = round_on(scope, ctx.work_item, comment!(ctx.change_request))
        exited!(ctx.run, Repo.reload!(ctx.registered), %{exit_state: "failed"})
        second = newest_run(ctx.work_item)

        assert {state, second.id != ctx.run.id, second.list_entry_id} ==
                 {state, true, @triage_id}
      end
    end

    test "an approval of any stage after the act closes the comment's note", %{scope: scope} do
      ctx = scope |> at_gate!([@triage, @conflicts]) |> then(&round_run!(scope, &1))
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      assert [_note] = comment_notes(ctx.work_item)

      # Plan's approval, which its gate none made, comes after the act.
      {1, _rows} =
        Repo.update_all(
          from(d in GateDecision,
            where: d.work_item_id == ^ctx.work_item.id and d.stage_id == @plan,
            where: d.kind == :approve
          ),
          set: [inserted_at: DateTime.add(DateTime.utc_now(), 1, :second)]
        )

      assert comment_notes(ctx.work_item) == []
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
    end

    # Build with triage-review on new feedback, then write-acceptance-checks.
    @sorted [
      %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
      %{"workflow" => "write-acceptance-checks"}
    ]

    # The texts of the comments that `run` reads.
    defp read_in(ctx, run) do
      for %{kind: :comment} = note <- Stages.run_notes(reload(ctx.work_item), run), do: note.note
    end

    defp again(scope, ctx),
      do:
        Stages.resolve_escalation(scope, reload(ctx.work_item), :another_round, nil,
          expect_stage: @build
        )

    test "Run another round with no note starts at the first entry while a comment is unread", %{
      scope: scope
    } do
      ctx = at_build_listing!(scope, [], [], sequence: @sorted)
      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1} = ctx.run
      assert {:session, %{session: 1}} = before_first(ctx.run)
      assert report(ctx.run, 1, "failed") == :end
      assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)

      # Without the comment the round starts where the run stopped.
      assert {:run, "write-acceptance-checks", "Build"} =
               Stages.starts_in(ctx.work_item, :another_round)

      comment = comment!(ctx.change_request)
      comment!(ctx.change_request, " ", "blank")
      assert {:run, "triage-review", "Build"} = Stages.starts_in(ctx.work_item, :another_round)
      assert {:ok, _work_item} = again(scope, ctx)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} =
               run = newest_run(ctx.work_item)

      claim_listing!(scope, run)
      assert read_in(ctx, run) == ["Round the tax too."]

      # An escalate handles nothing; a member's accept of it does, and no approval did.
      :ok = verdict!(run, "escalate")
      assert report(run, 1) == :end
      refute handled?(comment)
      refute read_in(ctx, run) == []

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, reload(ctx.work_item), :accept, nil,
          expect_stage: @build
        )

      assert handled?(comment)
      assert read_in(ctx, run) == []

      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1} =
               newest_run(ctx.work_item)
    end

    test "in a stage without shared_run too, a member's accept handles what the session that escalated read",
         %{scope: scope} do
      ctx = at_build_listing!(scope, [], [], sequence: @sorted, shared: false)
      assert {:session, %{session: 1}} = before_first(ctx.run)
      assert report(ctx.run, 1, "failed") == :end
      failed = %{state: "failed", exit_state: "failed", outcome_state: "failed"}
      exited!(ctx.run, Repo.reload!(ctx.registered), failed)
      comment = comment!(ctx.change_request)
      assert {:ok, _work_item} = again(scope, ctx)
      run = newest_run(ctx.work_item)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      :ok = verdict!(run, "escalate")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      refute handled?(comment)

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, reload(ctx.work_item), :accept, nil,
          expect_stage: @build
        )

      assert handled?(comment)
    end

    test "an accept of an escalation that another session raised leaves the comment unread", %{
      scope: scope
    } do
      ctx = at_build_listing!(scope, [], [], sequence: @sorted)
      assert {:session, %{session: 1}} = before_first(ctx.run)
      comment = comment!(ctx.change_request)
      :ok = verdict!(ctx.run, "escalate")
      assert report(ctx.run, 1) == :end

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, reload(ctx.work_item), :accept, nil,
          expect_stage: @build
        )

      refute handled?(comment)
    end

    test "a comment that no member acted on starts no run, and a run of the feedback process reads it",
         %{scope: scope} do
      ctx = at_gate!(scope, [@triage, @conflicts])
      unread = comment!(ctx.change_request, "And the discount.", "c5")
      ctx = round_run!(scope, ctx)

      assert Enum.sort(read_in(ctx, ctx.run)) == ["And the discount.", "Round it first."]
      assert read_in(ctx, ctx.first_run) == ["Round it first."]
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      late = comment!(ctx.change_request, "Too late for this run.", "c6")
      :ok = verdict!(ctx.run, "changes-requested")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      assert newest_run(ctx.work_item).id == ctx.run.id
      assert %{acted_at: nil, acted_dispatch_run_id: read_by} = Repo.reload!(unread)
      assert {handled?(unread), read_by} == {true, ctx.run.id}
      refute handled?(late)
      assert round_on(scope, ctx.work_item, unread) == {:error, :already_acted}

      thread = Map.new(Apiary.Facts.Comments.thread(reload(ctx.work_item)), &{&1.id, &1})
      assert %{unread: false, went: nil, read_in: read_in} = thread[unread.id]
      assert read_in == number(ctx.run)
      assert %{unread: true, read_in: nil} = thread[late.id]
    end

    test "a run that waits with a comment picks its entry again once the change request closed",
         %{
           scope: scope
         } do
      ctx = at_gate!(scope, [], sequence: @sorted)
      comment!(ctx.change_request)
      work_item = reload(ctx.work_item)
      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = run = newest_run(work_item)
      :ok = Stages.pick_first(run.id)
      assert %DispatchRun{workflow: "triage-review"} = newest_run(work_item)

      close!(ctx.change_request)
      :ok = Stages.pick_first(run.id)

      assert %DispatchRun{workflow: "write-acceptance-checks", stage_entry: 1, id: id} =
               newest_run(work_item)

      assert id == run.id

      # The entry it passes over is on record before the run, as at the queue.
      assert [%{reason: "feedback", stage_entry: 0}] =
               Repo.all(
                 from s in Stages.Skip,
                   where: s.work_item_id == ^work_item.id,
                   where: s.after_attempt == ^(run.attempt - 1)
               )

      # A run that a machine took keeps its entry.
      held!(run)
      Repo.update_all(Apiary.ChangeRequests.ChangeRequest, set: [state: :open, ended_at: nil])
      :ok = Stages.pick_first(run.id)
      assert %DispatchRun{stage_entry: 1} = newest_run(work_item)
    end

    test "a comment the feedback process handled is not sorted again by the stage's entry", %{
      scope: scope
    } do
      ctx =
        scope
        |> at_gate!([@triage, @conflicts], sequence: @sorted)
        |> then(&round_run!(scope, &1))

      to_build = fn -> Stages.starts_in(ctx.work_item, {:move, @build}) end
      assert to_build.() == {:run, "triage-review", "Build"}
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert to_build.() == {:run, "write-acceptance-checks", "Build"}
    end

    test "a comment the stage's entry handled is not sorted again by the feedback process", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@triage, @conflicts], sequence: @sorted)
      comment = comment!(ctx.change_request)

      :ok =
        Apiary.Facts.Comments.mark(comment, scope.user.id, DateTime.utc_now(), ctx.work_item.id)

      work_item = reload(ctx.work_item)
      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
      :ok = verdict!(run, "passed")
      assert report(run, 2) == :end
      exited!(run, Repo.reload!(registered))
      assert newest_run(ctx.work_item).id == run.id
    end

    test "while a run's session reads a comment, its line names the run, and the act is refused",
         %{scope: scope} do
      ctx = at_gate!(scope, [], sequence: @sorted)
      comment = comment!(ctx.change_request)
      work_item = reload(ctx.work_item)
      foot = foot!(scope, work_item)
      assert foot.(comment) == {"The next Build run reads this comment.", true}

      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      run = newest_run(work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      late = comment!(ctx.change_request, "And the discount.", "c2")

      # The open page follows the run.
      assert foot.(comment) == {"Run #{number(run)} reads this comment.", false}
      assert foot.(late) == {"The next Build run reads this comment.", false}
      assert round_on(scope, work_item, comment) == {:error, {:run_active, number(run)}}
      assert Repo.reload!(comment).acted_at == nil
      assert Map.keys(Stages.reading_comments(reload(work_item))) == [comment.id]

      # The run ends and handled neither: both wait for the next run again.
      exited!(run, Repo.reload!(registered), %{
        state: "failed",
        exit_state: "failed",
        outcome_state: "failed"
      })

      foot = foot!(scope, work_item)

      for fact <- [comment, late],
          do: assert(foot.(fact) == {"The next Build run reads this comment.", true})
    end

    test "a comment that a cancelled run was reading waits for the next run again", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [], sequence: @sorted)
      comment = comment!(ctx.change_request)
      work_item = reload(ctx.work_item)
      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      run = newest_run(work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      end_as!(run, registered, "cancelled")
      assert foot!(scope, work_item).(comment) == {"The next Build run reads this comment.", true}
    end

    # What the Thread shows under a comment: its line, and whether its button is on.
    defp foot!(scope, work_item) do
      conn = Phoenix.ConnTest.build_conn() |> ApiaryWeb.ConnCase.log_in_user(scope.user)

      path =
        "/#{Phoenix.Param.to_param(scope.organisation)}/" <>
          "#{Phoenix.Param.to_param(scope.workspace)}/work/#{work_item.number}/thread"

      {:ok, view, _html} = Phoenix.LiveViewTest.live(conn, path)

      fn fact ->
        box = "#work-item-thread-oc-#{fact.id}"

        line =
          view
          |> Phoenix.LiveViewTest.render()
          |> LazyHTML.from_document()
          |> LazyHTML.query(box <> "-line")
          |> LazyHTML.text()
          |> String.split()
          |> Enum.join(" ")

        {line, Phoenix.LiveViewTest.has_element?(view, box <> "-round:not([disabled])")}
      end
    end

    test "an accept of a run whose feedback session failed leaves the comment unread", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [], sequence: @sorted)
      comment = comment!(ctx.change_request)
      work_item = reload(ctx.work_item)
      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      run = newest_run(work_item)
      claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      assert report(run, 1, "failed") == :end
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :accept, nil, expect_stage: @build)

      refute handled?(comment)
      assert [%{unread: true}] = Apiary.Facts.Comments.thread(reload(work_item))
    end

    test "a new first entry of a waiting run keeps the entries that the run before passed over",
         %{scope: scope} do
      input = %{"input" => "acceptance-criteria"}

      loop = %{
        "loop" => %{
          "rounds" => 2,
          "body" => [
            %{"workflow" => "plan-the-build", "when" => input},
            %{"workflow" => "implement-changes"}
          ]
        }
      }

      ctx =
        at_gate!(scope, [],
          plan: %{"outputs" => [%{"type" => "acceptance-criteria", "required" => false}]},
          sequence: [
            %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
            loop,
            %{"workflow" => "write-acceptance-checks", "when" => input}
          ]
        )

      skips = fn ->
        for s <-
              Repo.all(
                from s in Stages.Skip,
                  where: s.work_item_id == ^ctx.work_item.id and s.stage_id == ^@build,
                  order_by: [s.after_attempt, s.inserted_at]
              ),
            do: {s.stage_entry, s.loop_entry, s.after_attempt}
      end

      before = skips.()
      assert {2, nil, ctx.run.attempt} in before
      work_item = reload(ctx.work_item)
      {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 1, loop_entry: 1} =
               run = newest_run(work_item)

      queued = skips.()
      assert queued -- before == [{0, nil, ctx.run.attempt}, {1, 0, ctx.run.attempt}]

      # The comment comes: the run waits at the first entry, and its two records go.
      comment = comment!(ctx.change_request)
      :ok = Stages.pick_first(run.id)
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = newest_run(work_item)
      assert skips.() == before

      # It goes: the run waits in the loop again, with its two records.
      Repo.delete!(comment)
      :ok = Stages.pick_first(run.id)
      assert %DispatchRun{stage_entry: 1, loop_entry: 1} = newest_run(work_item)
      assert skips.() == queued
    end

    # How a run ends that read a comment in a session that passed, and whether the comment
    # is unread again: where the versions of the run count for nothing, as its member
    # cancelled it or its push failed.
    @read_ends [
      {"cancelled", true},
      {"push_head_changed", true},
      {"push_refused", true},
      {"push_not_recorded", true},
      {"agent_exited", false}
    ]

    defp end_as!(run, registered, "cancelled") do
      registered = Repo.reload!(registered)
      cancel_requested!(registered)
      exited!(run, Repo.reload!(registered), %{state: "cancelled", exit_state: "cancelled"})
    end

    defp end_as!(run, registered, reason) do
      exited!(run, Repo.reload!(registered), %{
        state: "failed",
        exit_state: "failed",
        exit_reason: reason,
        reason: reason,
        outcome_state: "failed"
      })
    end

    for {ending, again?} <- @read_ends do
      test "a comment that a stage's run read is unread again: #{again?}, once the run ended #{ending}",
           %{scope: scope} do
        ctx = at_gate!(scope, [], sequence: @sorted)
        comment = comment!(ctx.change_request)
        work_item = reload(ctx.work_item)
        {:ok, _work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
        run = newest_run(work_item)
        registered = claim_listing!(scope, run)
        assert {:session, %{workflow: "triage-review"}} = before_first(run)
        :ok = verdict!(run, "passed")
        assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)
        assert read_in(ctx, run) == []
        end_as!(run, registered, unquote(ending))

        assert [%{id: id, unread: unread, read_in: read_in}] =
                 Apiary.Facts.Comments.thread(reload(work_item))

        number = if unquote(again?), do: nil, else: number(run)
        assert {id, unread, read_in} == {comment.id, unquote(again?), number}

        # The next run gets it, or starts where the stage stopped.
        assert {:ok, _work_item} = again(scope, ctx)
        next = newest_run(work_item)
        assert next.id != run.id

        if unquote(again?) do
          assert next.workflow == "triage-review"
          assert read_in(ctx, next) == ["Round the tax too."]
        else
          assert next.workflow == "write-acceptance-checks"
          assert Apiary.Facts.Comments.unread(reload(work_item), next) == []
        end
      end

      test "comments that the feedback process read, clicked or not, are to sort again: #{again?}, once its run ended #{ending}",
           %{scope: scope} do
        ctx = at_gate!(scope, [@triage, @conflicts], sequence: @sorted)
        unread = comment!(ctx.change_request, "And the discount.", "c5")
        ctx = round_run!(scope, ctx)
        assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
        :ok = verdict!(ctx.run, "passed")
        assert report(ctx.run, 1) == :end
        end_as!(ctx.run, ctx.registered, unquote(ending))

        # No run starts by itself, for the clicked comment either.
        assert newest_run(ctx.work_item).id == ctx.run.id
        thread = Map.new(Apiary.Facts.Comments.thread(reload(ctx.work_item)), &{&1.id, &1})
        assert thread[unread.id].unread == unquote(again?)

        # The clicked one alone, by the same rule.
        Repo.delete!(unread)

        first = if unquote(again?), do: "triage-review", else: "write-acceptance-checks"
        assert Stages.starts_in(ctx.work_item, {:move, @build}) == {:run, first, "Build"}
      end
    end

    test "a run that cannot read the comment refuses the act", %{scope: scope} do
      ctx = at_gate!(scope, [@triage, @conflicts])
      fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)
      comment = comment!(ctx.change_request)
      assert round_on(scope, ctx.work_item, comment) == {:error, {:run_active, number(ctx.run)}}
      assert Repo.reload!(comment).acted_at == nil
    end

    test "with no feedback process, at a gate the act starts the stage as Request changes does",
         %{
           scope: scope
         } do
      ctx = at_gate!(scope, [@conflicts])
      comment = comment!(ctx.change_request)
      assert {:ok, %WorkItem{stage_state: :running}} = round_on(scope, ctx.work_item, comment)
      assert newest_run(ctx.work_item).list_entry_id == nil
      assert [%{note: "Round the tax too."}] = comment_notes(ctx.work_item)

      # The comment keeps no run, so its line is that of Request changes.
      assert %{acted_dispatch_run_id: nil} = comment = Repo.reload!(comment)
      assert Apiary.Facts.Comments.went(ctx.work_item, comment) == :stage
    end

    test "is refused for a record that is no open comment with text of the work item", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@triage])
      blank = comment!(ctx.change_request, " ", "c2")
      conflict = fact!(ctx.change_request, "change.conflicted")
      cleared = comment!(ctx.change_request, "Done.", "c3")
      Repo.update!(Ecto.Changeset.change(cleared, state: :cleared))

      other = at_gate!(scope, [@triage])
      theirs = comment!(other.change_request, "Theirs.", "c4")

      for {fact, refusal} <- [
            {blank, :blank},
            {conflict, :not_found},
            {cleared, :not_found},
            {theirs, :not_found},
            {%{id: "not-an-id"}, :not_found}
          ] do
        assert {fact.id, round_on(scope, ctx.work_item, fact)} == {fact.id, {:error, refusal}}
      end

      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "with an open escalation, the act is its Run another round, with the comment as its note",
         %{scope: scope} do
      ctx = at_build_listing!(scope, ~w(write-acceptance-checks), [@triage])
      assert before_first(ctx.run, %{base: "conflicted"}) == :end
      work_item = end_run!(ctx.work_item, nil)
      assert %WorkItem{stage_state: :escalated} = work_item
      comment = comment!(ctx.change_request)
      assert {:ok, workflow} = Stages.comment_offer(work_item)
      assert {:ok, %WorkItem{stage_state: :running}} = round_on(scope, work_item, comment)

      assert [%Escalation{resolution: :another_round, resolved_at: %DateTime{}}] =
               escalations(work_item)

      run = newest_run(work_item)
      assert run.id != ctx.run.id
      assert run.workflow == workflow

      # The comment keeps the run the act queued, the stage's next round, which its line
      # names.
      assert %{acted_dispatch_run_id: run_id} = comment = Repo.reload!(comment)
      assert run_id == run.id

      assert Apiary.Facts.Comments.went(work_item, comment) ==
               {:run, number(run), workflow}

      assert [%{note: "Round the tax too."}] = comment_notes(work_item)

      # The trail has the escalation's entry alone, with the comment's record.
      assert [%{"change" => "escalation_another_round", "fact_id" => fact_id}] =
               for(
                 e <- Repo.all(Apiary.Audit.Entry),
                 e.action == "gate.approve",
                 do: e.details
               )

      assert fact_id == comment.id
    end

    test "is refused where no run goes on and the stage neither waits at its gate nor is done",
         %{scope: scope} do
      for {list, state} <- [{[@conflicts], :waiting_inputs}, {[@triage], :running}] do
        ctx = at_gate!(scope, list)

        Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: state)

        comment = comment!(ctx.change_request)

        assert {state, Stages.comment_offer(reload(ctx.work_item))} ==
                 {state, {:error, :not_waiting}}

        assert {state, round_on(scope, ctx.work_item, comment)} == {state, {:error, :not_waiting}}
        assert Repo.reload!(comment).acted_at == nil
        assert newest_run(ctx.work_item).id == ctx.run.id
      end
    end

    test "the act stays the newest act for the round count once its change request ends", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@triage])
      comment = comment!(ctx.change_request)
      assert {:ok, _work_item} = round_on(scope, ctx.work_item, comment)
      acted_at = Repo.reload!(comment).acted_at
      assert Apiary.Facts.Comments.acted_at(reload(ctx.work_item)) == acted_at

      Repo.update_all(
        from(c in Apiary.ChangeRequests.ChangeRequest, where: c.id == ^ctx.change_request.id),
        set: [state: :accepted, ended_at: DateTime.utc_now()]
      )

      assert Apiary.Facts.Comments.acted_at(reload(ctx.work_item)) == acted_at
    end

    test "is refused for a member who is not an approver of the stage, and while questions wait",
         %{scope: scope} do
      gate = %{"gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}}
      ctx = at_gate!(scope, [@triage], build: gate)
      comment = comment!(ctx.change_request)
      member = Apiary.OrganisationsFixtures.member_fixture(scope)
      assert round_on(member.scope, ctx.work_item, comment) == {:error, :not_approver}

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :waiting_answers)

      assert round_on(scope, ctx.work_item, comment) == {:error, :waits_for_person}
      assert Repo.reload!(comment).acted_at == nil
    end
  end

  describe "a work item's change request, at its adapter" do
    alias Apiary.Adapters.Collection
    alias Apiary.Dispatches
    alias Apiary.Facts.{Base, Fact}
    alias Apiary.Runs.Waiting

    @kinds ~w(change.conflicted change.checks_failed change.out_of_date change.base_failed
      change.review_commented change.checks_passed)

    # A work item at the gate of Build (`at_gate!/3`), whose change request is the
    # adapter's `#34` in the collection of the work item's ticket.
    defp at_adapter!(scope, list, opts \\ []), do: scope |> at_gate!(list, opts) |> adapted!()

    defp adapted!(ctx) do
      adapter_id = ctx.work_item.adapter_id
      collection = Repo.one!(from c in Collection, where: c.adapter_id == ^adapter_id)

      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^adapter_id),
        set: [event_kinds: Enum.map(@kinds, &%{"kind" => &1, "label" => &1})]
      )

      change_request =
        ctx.change_request
        |> Ecto.Changeset.change(
          adapter_id: adapter_id,
          collection: collection.external_ref,
          external_ref: "34"
        )
        |> Repo.update!()

      Map.merge(ctx, %{change_request: change_request, collection: collection, at: nil})
    end

    # An adapter's event, as `Apiary.Facts.report/2` takes it, each later than the one
    # before it; about the change request `ref`, `34` when left out.
    defp event!(ctx, kind, opts \\ []) do
      node = Repo.get!(Apiary.Nodes.Node, ctx.work_item.adapter_id)

      key = %Apiary.AccessKeys.AccessKey{
        node_id: node.id,
        organisation_id: nil,
        workspace_id: nil,
        node: node
      }

      ref = ctx.collection.external_ref

      subject =
        if kind == "change.base_failed",
          do: {:collection, ref},
          else: {:change_ref, ref, Keyword.get(opts, :ref, "34")}

      event = %{
        time: Keyword.get_lazy(opts, :time, &DateTime.utc_now/0),
        kind: kind,
        key: Keyword.get(opts, :key, "9a8b7c6d5e4f"),
        state: Keyword.get(opts, :state, :open),
        summary: Keyword.get(opts, :summary, "The change needs work."),
        subject: subject,
        comment: nil,
        url: nil,
        failed_checks: opts[:failed_checks],
        checks: opts[:checks]
      }

      key_scope = %Apiary.Accounts.Scope{access_key: key}
      assert Apiary.Facts.report(key_scope, event) == {:ok, :accepted}
      event
    end

    defp red!(ctx), do: event!(ctx, "change.base_failed")
    defp cleared!(ctx), do: event!(ctx, "change.base_failed", state: :cleared)

    # The run of a process alone that the work item's newest run is, waiting.
    defp waiting!(ctx) do
      run = newest_run(ctx.work_item)
      assert %DispatchRun{state: :waiting, list_entry_id: id} = run
      assert is_binary(id)
      run
    end

    defp reason(run), do: run |> Repo.reload!() |> Waiting.reason()

    # The documents that a claim of the pool writes for `run`, the next that it takes,
    # whose walk read the target's harness file.
    defp documents!(scope, key, run),
      do: Jason.decode!(handed!(scope, key, run).run_documents)

    # The registered run of `run`, which a claim of the pool takes next and hands over, its
    # walk read the target's harness file.
    defp handed!(scope, key, run) do
      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
        set: [
          state: :resolved,
          origin: :file,
          target_version: String.duplicate("0a", 20),
          access_level: :write
        ]
      )

      %{run: registered} = Apiary.DispatchedRunsFixtures.handed_over(scope, key, run, %{})
      registered
    end

    # A pool of the scope's workspace, through the workspace's gateway, and its key.
    defp pool!(scope) do
      Apiary.DispatchedRunsFixtures.workspace_gateway!(scope)
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)
      {pool, key}
    end

    # The run of the queue that a claim of the pool takes next, locked as the claim locks
    # it; nil for none.
    defp next_claimed(key) do
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      run = Repo.one(Dispatches.waiting_query(key))
      run && run.id
    end

    test "a member who takes the work item waits for a red base, as a claim does", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      %{access_key: key} = Apiary.AccessKeysFixtures.login_key_fixture(scope)
      red!(ctx)
      event!(ctx, "change.checks_failed")
      %DispatchRun{id: id} = waiting!(ctx)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      take = fn ->
        MemberRun.take(scope, ctx.work_item, key, %{
          runtime: "claude",
          address: nil,
          cancel_run: nil
        })
      end

      assert {:ok, %{run: nil, waits_for: :base}} = take.()
      cleared!(ctx)
      assert {:ok, %{run: %{dispatch_run_id: ^id}, waits_for: nil}} = take.()
    end

    test "a run for an event waits while its base is red, and starts once it is not", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      {pool, key} = pool!(scope)
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      other = work_item_fixture(scope)
      {:ok, other} = Repo.transact(fn -> Dispatches.queue(other, 1) end)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      assert reason(run) == {:base, ctx.collection.title}

      # It does not count among the runs queued before the other, which a claim takes.
      assert reason(other) == {:pool, pool.name}
      claim = fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
      assert {:ok, %{run: %{id: id}}} = claim.()
      assert id == other.id
      assert claim.() == {:ok, :none}
      assert Repo.reload!(run).state == :waiting

      # A cleared event alone lets it go.
      cleared!(ctx)
      refute Base.held?(run)
      assert reason(run) == {:pool, pool.name}
      assert next_claimed(key) == run.id
    end

    test "a run of a process with no workflow waits too", %{scope: scope} do
      ctx = at_adapter!(scope, [@out_of_date, @conflicts])
      red!(ctx)
      event!(ctx, "change.out_of_date")
      assert Base.held?(waiting!(ctx))
    end

    test "a base that is not the work item's, or a change request that ended, holds no run", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks])
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      {_pool, key} = pool!(scope)
      red!(ctx)
      assert Base.held?(run)
      assert next_claimed(key) == nil
      other = Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope)
      fact = Repo.get_by!(Fact, kind: "change.base_failed")

      change = fn row, changes -> row |> Ecto.Changeset.change(changes) |> Repo.update!() end

      for {row, changes} <- [
            # Another collection, one of another adapter with the same ref among them.
            {fact, [collection_id: other.collection_id]},
            {ctx.change_request, [collection: "another/place"]},
            {ctx.change_request, [adapter_id: other.adapter_id]},
            # An ended change request, one that no run opened, an ended collection.
            {ctx.change_request, [state: :closed, ended_at: DateTime.utc_now()]},
            {ctx.collection, [ended_at: DateTime.utc_now(), ended_reason: :not_listed]},
            # Another kind of record of the collection.
            {fact, [kind: "case.replied"]}
          ] do
        before = Repo.reload!(row)
        changed = change.(before, changes)
        refute Base.held?(run), inspect(changes)
        assert next_claimed(key) == run.id
        change.(changed, Map.take(before, Keyword.keys(changes)))
        assert Base.held?(run)
      end
    end

    test "a run for a note starts on a red base, with its merge held", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@triage, @checks])
      red!(ctx)
      assert {:ok, _work_item} = ask(scope, ctx.work_item)
      run = waiting!(ctx)
      assert run.list_entry_id == @triage_id
      {_pool, key} = pool!(scope)
      refute Base.held?(run)
      assert next_claimed(key) == run.id
      refute match?({:base, _title}, reason(run))
      assert Stages.session_flags(run, :write).base_held
      refute Stages.session_flags(run, :read).base_held

      claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review", base_held: true}} = before_first(run)
    end

    # The event `kind` starts a run of the work item at its gate: the run.
    defp starts!(ctx, kind, opts \\ []) do
      before = newest_run(ctx.work_item)
      event!(ctx, kind, opts)
      run = waiting!(ctx)
      assert run.id != before.id
      run
    end

    # The run `run` claimed, and ended by its exit, with `changes` on its record.
    defp ran!(scope, run, changes) do
      registered = claim_listing!(scope, run)
      if changes[:cancel_requested_at], do: cancel_requested!(registered)
      exited!(run, Repo.reload!(registered), changes)
    end

    @failed %{exit_state: "failed"}

    test "a base that clears starts a run for an event that no session handled", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      red!(ctx)
      fact = fact!(ctx.change_request, "change.checks_failed")
      assert newest_run(ctx.work_item).id == ctx.run.id
      cleared!(ctx)
      run = waiting!(ctx)
      assert run.list_entry_id == @checks_id
      refute Base.held?(run)

      # Not while a run goes on, nor for a handled event, nor another collection's base.
      red!(ctx)
      cleared!(ctx)
      assert newest_run(ctx.work_item).id == run.id
      ran!(scope, run, @failed)
      assert newest_run(ctx.work_item).id == run.id
      fact |> Ecto.Changeset.change(handled_at: DateTime.utc_now()) |> Repo.update!()
      red!(ctx)
      cleared!(ctx)
      assert newest_run(ctx.work_item).id == run.id
      fact |> Ecto.Changeset.change(handled_at: nil) |> Repo.update!()
      red!(ctx)
      ctx.change_request |> Ecto.Changeset.change(collection: "another/place") |> Repo.update!()
      cleared!(ctx)
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a base that clears starts a run for each work item with a change request there", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks])
      other = at_adapter!(scope, [@checks])

      other.change_request
      |> Ecto.Changeset.change(
        adapter_id: ctx.change_request.adapter_id,
        collection: ctx.change_request.collection,
        external_ref: "35"
      )
      |> Repo.update!()

      red!(ctx)
      for c <- [ctx, other], do: fact!(c.change_request, "change.checks_failed")
      cleared!(ctx)

      for c <- [ctx, other] do
        run = newest_run(c.work_item)
        assert %DispatchRun{state: :waiting, list_entry_id: @checks_id} = run
        assert run.id != c.run.id
      end
    end

    test "a run that a red base holds holds no gate: Approve ends it, the event stays open", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks], gated_build())
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      assert Stages.gate_hold(reload(ctx.work_item)) == nil
      assert {:ok, %WorkItem{stage_id: @ship}} = approve(scope, ctx.work_item, @build)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)

      assert %Fact{state: :open, handled_at: nil} =
               Repo.get_by!(Fact, kind: "change.checks_failed")

      # The run of Ship alone, which reads the event.
      assert [%DispatchRun{stage_id: @ship, list_entry_id: nil}] =
               Enum.filter(runs(ctx.work_item), &(&1.state != :ended))
    end

    test "a run that a red base holds lets Request changes with no note reader end it", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks], gated_build())
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      assert {:ok, %WorkItem{stage_id: @build}} = ask(scope, ctx.work_item)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)

      # The stage starts again, as with no run, and holds its merge on the red base.
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil} = stage_run] =
               Enum.filter(runs(ctx.work_item), &(&1.state != :ended))

      refute Base.held?(stage_run)
      assert Stages.session_flags(stage_run, :write).base_held

      assert %Fact{state: :open, handled_at: nil} =
               Repo.get_by!(Fact, kind: "change.checks_failed")
    end

    test "a run that a red base holds lets Run another round on a comment end it", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks], gated_build())
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      comment = comment!(ctx.change_request)
      assert {:ok, %WorkItem{stage_id: @build}} = round_on(scope, ctx.work_item, comment)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)

      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] =
               Enum.filter(runs(ctx.work_item), &(&1.state != :ended))
    end

    test "a run that a red base holds lets a move forward end it", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks], gated_build())
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      work_item = reload(ctx.work_item)
      assert {:ok, _moved} = Stages.move(scope, work_item, @ship, nil, expect_stage: @build)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)
    end

    test "a run that waits once the base clears holds the gate again", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks], gated_build())
      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      cleared!(ctx)
      number = Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.number)

      assert Stages.gate_hold(reload(ctx.work_item)) == %{
               run: number,
               workspace_id: scope.workspace.id,
               workflow: nil
             }

      assert approve(scope, ctx.work_item, @build) == {:error, {:run_active, number}}
      assert Repo.reload!(run).state == :waiting
    end

    test "an event starts one run, of its process, also on a red base", %{scope: scope} do
      for red? <- [false, true] do
        ctx = at_adapter!(scope, [@conflicts, @checks])
        if red?, do: red!(ctx)
        event = event!(ctx, "change.checks_failed")
        run = waiting!(ctx)
        assert %{list_entry_id: @checks_id, workflow: "fix-checks", stage_id: @build} = run
        at!(ctx, :at_gate, 1)

        # A repeat, and an event of the process while its run goes on, start none.
        event!(ctx, "change.checks_failed", time: event.time)
        event!(ctx, "change.checks_failed")
        assert newest_run(ctx.work_item).id == run.id
        assert Enum.count(runs(ctx.work_item), &(&1.state != :ended)) == 1
      end
    end

    test "an event of another process while a run goes on starts a run of that process", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      first = starts!(ctx, "change.checks_failed")
      claim_listing!(scope, first)
      assert {:session, %{workflow: "fix-checks"}} = before_first(first)
      second = starts!(ctx, "change.conflicted")
      assert second.list_entry_id == @conflicts_id
      assert Repo.reload!(first).state != :ended
    end

    test "an event during a stage's run starts a run of its process", %{scope: scope} do
      ctx = scope |> at_build_listing!(~w(write-acceptance-checks), [@checks]) |> adapted!()
      assert {:session, %{session: 1}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      event!(ctx, "change.checks_failed")
      assert waiting!(ctx).list_entry_id == @checks_id
      exited!(ctx.run, Repo.reload!(ctx.registered))
      at!(ctx, :at_gate, 1)
    end

    test "a fact that a session handled starts no run", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      run = starts!(ctx, "change.checks_failed")
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      assert newest_run(ctx.work_item).id == run.id
    end

    test "an event sent again once its run ended starts no run", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      event = event!(ctx, "change.checks_failed")
      run = waiting!(ctx)
      ran!(scope, run, @failed)

      # The same event, and one that says again what the open record says.
      event!(ctx, "change.checks_failed", time: event.time)
      event!(ctx, "change.checks_failed")
      assert newest_run(ctx.work_item).id == run.id

      # Once it cleared and opens again, it is a new fact.
      event!(ctx, "change.checks_failed", state: :cleared)
      assert starts!(ctx, "change.checks_failed").list_entry_id == @checks_id
    end

    test "failed checks sent again reach the run that goes on, and start no second run", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks])
      run = starts!(ctx, "change.checks_failed", failed_checks: [%{"name" => "test"}])
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)

      checks = [%{"name" => "test", "log" => "1 of 212 tests failed"}, %{"name" => "lint"}]
      more = [summary: "2 checks failed.", failed_checks: checks]
      event!(ctx, "change.checks_failed", more)
      assert newest_run(ctx.work_item).id == run.id

      facts = Apiary.Facts.Reader.open(reload(ctx.work_item), run: run)
      [note] = ApiaryWeb.Contract.RunApi.Wire.event_notes(facts, run)

      assert %{"note" => "2 checks failed.", "event" => %{"failed_checks" => ^checks}} =
               note |> Jason.encode!() |> Jason.decode!()

      # None at the run's end, whether it failed or handled the record, and none for the
      # same checks sent once more after it.
      exited!(run, Repo.reload!(registered), @failed)
      assert newest_run(ctx.work_item).id == run.id
      event!(ctx, "change.checks_failed", more)
      assert newest_run(ctx.work_item).id == run.id
    end

    test "failed checks sent again leave a handled record handled", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      run = starts!(ctx, "change.checks_failed")
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      fact = Repo.get_by!(Fact, kind: "change.checks_failed")
      assert handled?(fact)

      event!(ctx, "change.checks_failed", failed_checks: [%{"name" => "lint"}])
      assert handled?(fact)
      assert newest_run(ctx.work_item).id == run.id
    end

    # The event of `kind`, cleared.
    defp clears!(ctx, kind, opts \\ []), do: event!(ctx, kind, [state: :cleared] ++ opts)

    defp superseded?(run),
      do: match?(%{state: :ended, end_cause: :superseded}, Repo.reload!(run))

    test "an event that clears during Build ends the run that waits; one that opens again starts another",
         %{scope: scope} do
      ctx = scope |> at_build_listing!(~w(write-acceptance-checks), [@checks]) |> adapted!()
      assert {:session, %{session: 1}} = before_first(ctx.run)
      first = starts!(ctx, "change.checks_failed")
      :ok = Dispatches.subscribe(scope.workspace.id)

      # Build pushes again: the checks of the new commit have no result yet.
      clears!(ctx, "change.checks_failed")
      assert superseded?(first)
      assert Repo.get_by!(Run, dispatch_run_id: first.id).state == "cancelled"
      assert process_rows(ctx.work_item, @checks_id) == []
      assert_received {Dispatches, :changed}
      assert Repo.reload!(ctx.run).state != :ended

      second = starts!(ctx, "change.checks_failed")
      assert second.list_entry_id == @checks_id

      # Build's end starts no other run beside it.
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == second.id
      refute superseded?(second)
    end

    test "each kind of event that clears ends the run it started, also on a red base", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@out_of_date, @checks, @conflicts])

      for red? <- [false, true] do
        if red?, do: red!(ctx)

        for kind <- ~w(change.checks_failed change.conflicted change.out_of_date) do
          run = starts!(ctx, kind)
          clears!(ctx, kind)
          assert superseded?(run)
          assert newest_run(ctx.work_item).id == run.id
        end
      end
    end

    test "a change request that ends ends the run that its event started", %{scope: scope} do
      for kind <- ~w(change.closed change.accepted) do
        ctx = at_adapter!(scope, [@checks])

        Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^ctx.work_item.adapter_id),
          set: [event_kinds: for(k <- [kind | @kinds], do: %{"kind" => k, "label" => k})]
        )

        run = starts!(ctx, "change.checks_failed")
        event!(ctx, kind)
        assert superseded?(run)
        assert newest_run(ctx.work_item).id == run.id
      end
    end

    test "a run waits on while another event or start of its process is open", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      run = starts!(ctx, "change.checks_failed")
      other = starts!(ctx, "change.conflicted")
      event!(ctx, "change.checks_failed", key: "b2")

      clears!(ctx, "change.checks_failed")
      refute superseded?(run)

      # The event of another process is no reason to wait.
      clears!(ctx, "change.checks_failed", key: "b2")
      assert superseded?(run)
      refute superseded?(other)

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(ctx.work_item), @conflicts_id,
                 expect_stage: @build
               )

      clears!(ctx, "change.conflicted")
      refute superseded?(other)
    end

    test "an event of a change request in another target keeps no run", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      run = starts!(ctx, "change.checks_failed")
      web = web_target(reload(ctx.work_item))
      event!(ctx, "change.checks_failed", key: "b2")
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [target_id: web])
      clears!(ctx, "change.checks_failed")
      assert superseded?(run)
    end

    test "a base that clears ends no run", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      red!(ctx)
      run = starts!(ctx, "change.checks_failed")
      cleared!(ctx)
      refute superseded?(run)
    end

    test "an event that clears ends no run that a claim took, and none that continues one", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@checks])

      for state <- [:claimed, :handed_over] do
        event!(ctx, "change.checks_failed")
        run = waiting!(ctx)
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [state: state])
        clears!(ctx, "change.checks_failed")
        assert Repo.reload!(run).state == state

        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [state: :ended, end_cause: :run_ended]
        )
      end

      run = starts!(ctx, "change.checks_failed")
      claim_listing!(scope, run)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)

      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Repo.reload!()
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Dispatches.requeue_for_pause(nil, nil)
        end)

      clears!(ctx, "change.checks_failed")
      assert Repo.reload!(continuation).state == :waiting
    end

    test "an event that clears ends no run that it did not start", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])

      # A member's start, which the event joined.
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(ctx.work_item), @checks_id, expect_stage: @build)

      member = waiting!(ctx)
      event!(ctx, "change.checks_failed")
      Apiary.Facts.MemberStart.close([ctx.work_item.id], DateTime.utc_now())
      clears!(ctx, "change.checks_failed")
      refute superseded?(member)

      # A conflict that the request of Build's run found, which the event joined.
      ctx =
        scope |> at_build_listing!(~w(write-acceptance-checks), [@conflicts]) |> adapted!()

      assert before_first(ctx.run, %{base: "conflicted"}) == :end

      assert [conflict] =
               Enum.filter(runs(ctx.work_item), &(&1.list_entry_id == @conflicts_id))

      assert %{trigger: :event, state: :waiting} = conflict
      event!(ctx, "change.conflicted")
      clears!(ctx, "change.conflicted")
      refute superseded?(conflict)
    end

    test "an event of the change request a work item was taken in from ends its run too", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks])

      row =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.work_item.organisation_id,
          adapter_id: ctx.work_item.adapter_id,
          collection: ctx.collection.external_ref,
          external_ref: "44"
        )

      taken_in = [source_change_request_id: row.id, external_ref: nil, item_id: nil]
      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id), set: taken_in)

      # The end of another process's run starts the run of such an event.
      first = starts!(ctx, "change.conflicted")
      event!(ctx, "change.checks_failed", ref: "44")
      ran!(scope, first, @failed)
      run = waiting!(ctx)
      assert run.list_entry_id == @checks_id
      clears!(ctx, "change.checks_failed", ref: "44")
      assert superseded?(run)
    end

    test "a kind that no process starts on starts no run", %{scope: scope} do
      ctx = at_adapter!(scope, [@checks])
      for kind <- @kinds -- ["change.checks_failed"], do: event!(ctx, kind)
      event!(ctx, "change.checks_failed", state: :cleared)
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "checks that passed start no run, also where a process starts on the kind",
         %{scope: scope} do
      ctx = at_adapter!(scope, [%{@checks | "when" => %{"event" => "change.checks_passed"}}])
      event!(ctx, "change.checks_passed", checks: [%{"name" => "test", "state" => "passed"}])
      assert Repo.get_by!(Fact, kind: "change.checks_passed").state == :open
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "a work item or a change request that ended starts no run", %{scope: scope} do
      for ended <- [:work_item, :change_request] do
        ctx = at_adapter!(scope, [@checks])

        if ended == :work_item do
          {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, reload(ctx.work_item))
        else
          close!(ctx.change_request)
        end

        event!(ctx, "change.checks_failed")
        assert newest_run(ctx.work_item).id == ctx.run.id
      end
    end

    test "a run that fails does not start again for a fact that was open when it started", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [Map.put(@checks, "round_limit", 3)])
      run = starts!(ctx, "change.checks_failed")
      ran!(scope, run, @failed)
      assert newest_run(ctx.work_item).id == run.id

      # An event that opens later starts one at once.
      second = starts!(ctx, "change.checks_failed", key: "0f1e2d3c4b5a")
      registered = claim_listing!(scope, second)

      # One that opens during the run starts one at its end, for the same process too.
      event!(ctx, "change.checks_failed", key: "a1b2c3d4e5f6")
      exited!(second, Repo.reload!(registered), @failed)
      third = waiting!(ctx)
      assert third.id != second.id
      ran!(scope, third, @failed)
      assert newest_run(ctx.work_item).id == third.id
    end

    test "two runs that fail do not start each other", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      first = starts!(ctx, "change.checks_failed")
      event!(ctx, "change.conflicted")
      ran!(scope, first, @failed)
      second = waiting!(ctx)
      assert {first.list_entry_id, second.list_entry_id} == {@checks_id, @conflicts_id}
      ran!(scope, second, @failed)
      assert newest_run(ctx.work_item).id == second.id
    end

    test "a run that a member cancelled starts none", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      run = starts!(ctx, "change.checks_failed")
      event!(ctx, "change.checks_failed", key: "0f1e2d3c4b5a")

      ran!(scope, run, %{exit_state: "cancelled", cancel_requested_at: DateTime.utc_now()})
      assert newest_run(ctx.work_item).id == run.id
    end

    test "the documents of a run of a process with no workflow have the workflow for a conflict",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@out_of_date, @checks, @conflicts])
      run = starts!(ctx, "change.out_of_date")
      assert %{list_entry_id: @update_id, workflow: "resolve-conflicts"} = run
      assert Stages.run_workflow(run) == "resolve-conflicts"
      assert %{shared_run: true, base_held: false} = Stages.session_flags(run, :write)

      {_pool, key} = pool!(scope)
      documents = documents!(scope, key, run)
      assert %{"shared_run" => true, "workflow" => "resolve-conflicts"} = documents
      refute Map.has_key?(documents, "base_held")
    end

    test "a run of a process with no workflow, whose merge had no conflict, starts once", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@out_of_date, @checks, @conflicts])
      run = starts!(ctx, "change.out_of_date")

      # The merge alone, with no conflict, runs no session; the adapter has not looked
      # again.
      registered = claim_listing!(scope, run)
      assert before_first(run, %{base: "merged"}) == :end
      exited!(run, Repo.reload!(registered))
      assert newest_run(ctx.work_item).id == run.id
    end
  end

  describe "a change request that a member named for a run" do
    alias Apiary.ChangeRequests.Link
    alias Apiary.Facts.{Base, Fact}

    # A change request of the adapter that no run opened, `44` in the collection of
    # `ctx`, linked to the work item of `ctx`.
    defp named_row!(ctx) do
      row =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.work_item.organisation_id,
          adapter_id: ctx.work_item.adapter_id,
          collection: ctx.collection.external_ref,
          external_ref: "44",
          write_path: "fix-total"
        )

      link!(row, ctx.work_item)
      row
    end

    defp link!(row, work_item) do
      Repo.insert!(%Link{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        change_request_id: row.id,
        evidence: :member
      })
    end

    # The run of a process alone that names `row`, for that process, queued at the gate.
    defp named_run!(ctx, row) do
      work_item = reload(ctx.work_item)
      entry = Stages.named_entry(work_item, row.id)
      {:ok, run} = Repo.transact(fn -> Stages.queue_fact_run(work_item, entry, named: row.id) end)
      assert run.named_change_request_id == row.id
      run
    end

    defp record(kind), do: Repo.get_by!(Fact, kind: kind, key: "9a8b7c6d5e4f")

    # An open `change.base_failed` record of `collection`, as an adapter's event keeps it.
    defp base_failed!(collection) do
      Repo.insert!(%Fact{
        organisation_id: collection.organisation_id,
        workspace_id: collection.workspace_id,
        collection_id: collection.id,
        adapter_id: collection.adapter_id,
        kind: "change.base_failed",
        key: "1f2e3d4c5b6a",
        state: :open,
        summary: "The base fails.",
        reported_at: DateTime.utc_now()
      })
    end

    test "a record of it runs its process in that run alone, and the conflict process for a conflict",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      row = named_row!(ctx)

      # Outside the run, its records start nothing.
      event!(ctx, "change.checks_failed", ref: "44")
      event!(ctx, "change.conflicted", ref: "44")
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert Stages.named_entry(reload(ctx.work_item), row.id) == @conflicts_id

      run = named_run!(ctx, row)
      assert %{list_entry_id: @conflicts_id, workflow: "resolve-conflicts"} = run
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
      :ok = verdict!(run, "passed")

      # The run runs its own process alone.
      assert report(run, 1) == :end
      assert %Fact{state: :open, handled_at: %DateTime{}} = record("change.conflicted")
      assert %Fact{state: :open, handled_at: nil} = record("change.checks_failed")
      exited!(run, Repo.reload!(registered))
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a record that the run left open starts nothing once it ended", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      row = named_row!(ctx)
      event!(ctx, "change.conflicted", ref: "44")
      run = named_run!(ctx, row)
      ran!(scope, run, @failed)
      assert %Fact{handled_at: nil} = record("change.conflicted")
      assert newest_run(ctx.work_item).id == run.id

      # A new record of it, after the run, starts nothing either.
      event!(ctx, "change.checks_failed", ref: "44")
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a record starts nothing for a second work item that links it", %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      row = named_row!(ctx)
      other = at_adapter!(scope, [@conflicts, @checks])
      link!(row, other.work_item)
      event!(ctx, "change.conflicted", ref: "44")
      event!(ctx, "change.checks_failed", ref: "44")
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert newest_run(other.work_item).id == other.run.id
      assert Apiary.Facts.Reader.open(reload(other.work_item)) == []
    end

    test "names the feedback process where no record of a process is open", %{scope: scope} do
      # With no record open: the feedback process; with none, no process.
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      assert Stages.named_entry(reload(ctx.work_item), row.id) == @triage_id
      ctx = at_adapter!(scope, [@conflicts])
      assert Stages.named_entry(reload(ctx.work_item), named_row!(ctx).id) == nil
    end

    test "a red base of its collection holds the run", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts, @checks, @triage])
      connection = Repo.get!(Apiary.Adapters.Connection, ctx.collection.connection_id)
      web = source_collection_fixture(scope, connection, %{external_ref: "R_web", title: "web"})
      ctx = %{ctx | collection: web}
      row = named_row!(ctx)
      event!(ctx, "change.checks_failed", ref: "44")
      failed = base_failed!(web)
      run = named_run!(ctx, row)
      assert run.list_entry_id == @checks_id
      assert Base.held?(run)
      assert Base.holds(run) == "web"
      assert %{base_held: true} = Stages.session_flags(run, :write)

      # A run that does not name it is not held.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [named_change_request_id: nil]
        )

      refute Base.held?(run)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [named_change_request_id: row.id]
        )

      failed |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      refute Base.held?(run)
    end

    test "has a shared run at a stage without one, whose entry does not run in it", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts], shared: false)
      row = named_row!(ctx)
      event!(ctx, "change.conflicted", ref: "44")
      run = named_run!(ctx, row)
      assert %{shared_run: true, base_held: false} = Stages.session_flags(run, :write)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end

      assert Enum.map(sessions(run), &{&1.source, &1.workflow}) |> Enum.uniq() ==
               [{:list, "resolve-conflicts"}]

      exited!(run, Repo.reload!(registered))
      at!(ctx, :at_gate, 1)
    end

    test "moves no work item: a changes-requested of triage returns nothing",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      note!(scope, ctx.work_item)
      run = named_run!(ctx, row)
      assert run.list_entry_id == @triage_id
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      :ok = verdict!(run, "changes-requested")
      assert report(run, 1) == :end
      refute Stages.named_changes_requested?(Repo.reload!(run))
      exited!(run, Repo.reload!(registered))
      at!(ctx, :at_gate, 1)
      assert Repo.reload!(run).returned_to == nil
      assert newest_run(ctx.work_item).id == run.id
      assert Stages.named_changes_requested?(Repo.reload!(run))
    end

    # The report of the named change request's folder, with the merge's `base`.
    defp folder(base),
      do: [%{name: "acme-shop-44", draft_version: nil, base: base, base_version: nil}]

    test "runs the conflict process where its folder's merge conflicts, under the round limit", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@once, @checks])
      row = named_row!(ctx)
      work_item = reload(ctx.work_item)

      {:ok, run} =
        Repo.transact(fn ->
          Stages.queue_fact_run(work_item, @conflicts_id, named: row.id)
        end)

      registered = claim_listing!(scope, run)
      conflicted = %{base: "merged", change_requests: folder("conflicted")}
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run, conflicted)
      :ok = verdict!(run, "passed")
      again = Map.merge(conflicted, %{session: 1, state: "succeeded", reason: nil})
      assert Stages.next_session(run, again) == :end
      assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)
      exited!(run, Repo.reload!(registered))
    end

    test "starts the conflict process where the working folder conflicts and its folder merged",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@conflicts, @checks])
      row = named_row!(ctx)
      work_item = reload(ctx.work_item)

      {:ok, run} =
        Repo.transact(fn -> Stages.queue_fact_run(work_item, @checks_id, named: row.id) end)

      claim_listing!(scope, run)
      report = %{base: "conflicted", change_requests: folder("merged")}

      # The conflict ends the run of Fix checks, and the conflict process gets a run, for
      # the working folder.
      assert before_first(run, report) == :end
      conflict = Enum.find(runs(ctx.work_item), &(&1.list_entry_id == @conflicts_id))
      assert %DispatchRun{state: :waiting, named_change_request_id: nil} = conflict
    end
  end

  describe "Start a run on a comment of a change request linked to a work item" do
    alias Apiary.ChangeRequests.Link
    alias Apiary.Facts.{Comments, Fact}

    defp start_on(scope, work_item, fact),
      do: WorkItems.named_round(scope, reload(work_item), fact.id, expect_stage: @build)

    defp named_comment_notes(work_item, run) do
      for %{kind: :comment} = note <- Stages.run_notes(reload(work_item), run), do: note
    end

    # The run of the feedback process that a click on a first comment of `row` started,
    # claimed, with `ctx.first_run` the stage's run.
    defp started!(scope, ctx, row) do
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, comment!(row, "Before.", "k0"))
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      Map.merge(ctx, %{first_run: ctx.run, run: run, registered: registered})
    end

    test "the comment starts nothing; the click marks it and queues one run that names the change request and reads it",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      fact = comment!(row)
      assert newest_run(ctx.work_item).id == ctx.run.id

      assert {:ok, %WorkItem{}} = start_on(scope, ctx.work_item, fact)
      run = newest_run(ctx.work_item)
      assert %{named_change_request_id: named, list_entry_id: @triage_id} = run
      assert named == row.id

      assert %Fact{acted_by_id: by, acted_work_item_id: on, acted_dispatch_run_id: went} =
               Repo.reload!(fact)

      assert {by, on, went} == {scope.user.id, ctx.work_item.id, run.id}

      # Only the run that names the change request reads the comment.
      assert [%{author: "Riley Example", note: "Round the tax too."}] =
               named_comment_notes(ctx.work_item, run)

      assert named_comment_notes(ctx.work_item, nil) == []
      assert named_comment_notes(ctx.work_item, ctx.run) == []
      claim_listing!(scope, run)
      assert {:session, %{workflow: "triage-review"}} = before_first(run)
      assert start_on(scope, ctx.work_item, fact) == {:error, :already_acted}
    end

    test "an approval that the gate of the run's process makes by itself leaves the comment open",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end

      # The stage of the run's process, of gate none, was approved after the click.
      clicked = Repo.one!(from(f in Fact, where: f.acted_dispatch_run_id == ^ctx.run.id)).acted_at

      %{"stages" => [%{"id" => stage_id}]} =
        Enum.find(
          Apiary.Processes.version_for(reload(ctx.work_item)).document["processes"],
          &(&1["id"] == @triage_id)
        )

      assert Repo.exists?(
               from(d in GateDecision,
                 where: d.work_item_id == ^ctx.work_item.id and d.stage_id == ^stage_id,
                 where: d.kind == :approve and d.inserted_at > ^clicked
               )
             )

      assert [%{note: "Before."}] = named_comment_notes(ctx.work_item, ctx.run)
    end

    test "while a run goes on, the click queues nothing, and the run starts at that run's end",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      fact = comment!(row)

      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert %Fact{acted_at: %DateTime{}, acted_dispatch_run_id: nil} = Repo.reload!(fact)
      assert [%Fact{}] = Comments.waiting(reload(ctx.work_item))
      assert Stages.named_wait(reload(ctx.work_item), row.id) == {:joins, number(ctx.run)}

      exited!(ctx.run, Repo.reload!(ctx.registered))
      run = newest_run(ctx.work_item)
      assert run.named_change_request_id == row.id
      assert Repo.reload!(fact).acted_dispatch_run_id == run.id
      assert Comments.waiting(reload(ctx.work_item)) == []

      # The run's own end starts nothing more.
      ran!(scope, run, @failed)
      assert newest_run(ctx.work_item).id == run.id
    end

    for {ending, changes} <- [
          {"died",
           %{
             state: "lost",
             exit_state: "lost",
             exit_reason: "session_lost",
             outcome_state: "failed"
           }},
          {"was refused",
           %{
             state: "failed",
             exit_state: "failed",
             exit_reason: "model_key_unauthorized",
             outcome_state: "failed"
           }}
        ] do
      test "a click after the process's last run #{ending} starts a run that names the change request",
           %{scope: scope} do
        ctx = at_adapter!(scope, [@triage, @conflicts])
        row = named_row!(ctx)
        ctx = started!(scope, ctx, row)
        assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
        exited!(ctx.run, Repo.reload!(ctx.registered), unquote(Macro.escape(changes)))
        assert [%{id: process, stage_state: :escalated}] = process_rows(ctx.work_item, @triage_id)
        assert newest_run(ctx.work_item).id == ctx.run.id

        fact = comment!(row)
        assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)
        run = newest_run(ctx.work_item)
        assert run.id != ctx.run.id
        assert run.named_change_request_id == row.id
        assert Repo.reload!(fact).acted_dispatch_run_id == run.id
        assert [%{id: ^process, stage_state: :running}] = process_rows(ctx.work_item, @triage_id)

        claim_listing!(scope, run)

        assert "Round the tax too." in Enum.map(
                 named_comment_notes(ctx.work_item, run),
                 & &1.note
               )

        assert {:session, %{workflow: "triage-review"}} = before_first(run)
      end
    end

    test "a start that waits for a run that an event started starts once the event clears", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [@conflicts])
      row = named_row!(ctx)
      fact!(row, "change.conflicted")
      waits_for = starts!(ctx, "change.conflicted")
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)
      assert newest_run(ctx.work_item).id == waits_for.id

      clears!(ctx, "change.conflicted")
      assert superseded?(waits_for)
      run = newest_run(ctx.work_item)
      assert %{state: :waiting, list_entry_id: @conflicts_id} = run
      assert run.named_change_request_id == row.id
      assert Repo.reload!(fact).acted_dispatch_run_id == run.id
    end

    test "a start that waits, whose link a member removed meanwhile, starts nothing and loses its mark",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      Repo.update_all(from(l in Link, where: l.change_request_id == ^row.id),
        set: [removed_at: DateTime.utc_now()]
      )

      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert %Fact{acted_at: nil, acted_by_id: nil, acted_work_item_id: nil} = Repo.reload!(fact)
    end

    test "a start that waits, while the stage waits for a person, waits on", %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :escalated)

      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert %Fact{acted_at: %DateTime{}, acted_dispatch_run_id: nil} = Repo.reload!(fact)
      assert {:process, "Deliver"} = Stages.named_wait(reload(ctx.work_item), row.id)
    end

    test "a start that waits, of a member who lost the right, starts nothing", %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      Repo.update_all(from(f in Fact, where: f.id == ^fact.id),
        set: [acted_by_id: Apiary.AccountsFixtures.user_fixture().id]
      )

      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert %Fact{acted_at: nil} = Repo.reload!(fact)
    end

    test "starts nothing on a comment where the process's access lets it push nothing", %{
      scope: scope
    } do
      ctx = at_adapter!(scope, [Map.put(@triage, "access", "write-no-push"), @conflicts])
      fact = ctx |> named_row!() |> comment!()

      assert start_on(scope, ctx.work_item, fact) == {:error, :no_entry}
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "is refused before anything is written", %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)

      refused = fn fact, reason ->
        assert start_on(scope, ctx.work_item, fact) == {:error, reason}
        assert newest_run(ctx.work_item).id == ctx.run.id
        assert %Fact{acted_at: nil} = Repo.reload!(fact)
      end

      # A blank comment, and one that a run of the work item's change request has.
      refused.(comment!(row, "  ", "c2"), :blank)
      refused.(comment!(ctx.change_request, "Round it.", "c3"), :not_found)

      # A change request it may not push to.
      for path <- [nil, "qory/7-total"] do
        row |> Ecto.Changeset.change(write_path: path) |> Repo.update!()
        refused.(comment!(row, "Round it.", "c4-#{path}"), :change_request_unwritable)
      end

      row |> Ecto.Changeset.change(write_path: "fix-total") |> Repo.update!()

      # A person's answer waits.
      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :waiting_answers)

      refused.(comment!(row, "Round it.", "c5"), :waits_for_person)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :at_gate)

      # Another work item was taken in from it.
      other = at_adapter!(scope, [@triage, @conflicts])

      taken_in = [source_change_request_id: row.id, external_ref: nil, item_id: nil]
      Repo.update_all(from(w in WorkItem, where: w.id == ^other.work_item.id), set: taken_in)
      refused.(comment!(row, "Round it.", "c6"), :other_work_item)
      Repo.delete_all(from(w in WorkItem, where: w.id == ^other.work_item.id))

      # A link that a member removed.
      Repo.update_all(from(l in Link, where: l.change_request_id == ^row.id),
        set: [removed_at: DateTime.utc_now()]
      )

      refused.(comment!(row, "Round it.", "c7"), :not_found)
    end

    test "a comment on a change request linked to two work items is started once, from one",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      other = at_adapter!(scope, [@triage, @conflicts])
      link!(row, other.work_item)
      fact = comment!(row)

      assert {:ok, _work_item} = start_on(scope, other.work_item, fact)
      run = newest_run(other.work_item)
      assert start_on(scope, ctx.work_item, fact) == {:error, :already_acted}
      assert newest_run(ctx.work_item).id == ctx.run.id
      assert [_comment] = named_comment_notes(other.work_item, run)
      assert named_comment_notes(ctx.work_item, run) == []
    end

    test "two clicks on one change request while a run goes on start one run, which reads both",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      first = comment!(row, "First.", "k1")
      second = comment!(row, "Second.", "k2")
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, first)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, second)

      exited!(ctx.run, Repo.reload!(ctx.registered))
      run = newest_run(ctx.work_item)
      assert run.named_change_request_id == row.id
      assert Repo.reload!(second).acted_dispatch_run_id == run.id
      assert Comments.waiting(reload(ctx.work_item)) == []

      assert ["First.", "Second."] ==
               Enum.map(named_comment_notes(ctx.work_item, run), & &1.note)

      ran!(scope, run, @failed)
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a click that waits, of a member who lost the right, does not go with the run of another",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      first = comment!(row, "First.", "k1")
      second = comment!(row, "Second.", "k2")
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, first)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, second)

      Repo.update_all(from(f in Fact, where: f.id == ^second.id),
        set: [acted_by_id: Apiary.AccountsFixtures.user_fixture().id]
      )

      exited!(ctx.run, Repo.reload!(ctx.registered))
      run = newest_run(ctx.work_item)
      assert run.named_change_request_id == row.id
      assert ["First."] == Enum.map(named_comment_notes(ctx.work_item, run), & &1.note)

      assert %Fact{acted_at: nil, acted_work_item_id: nil, acted_dispatch_run_id: nil} =
               Repo.reload!(second)
    end

    test "a start that waits for a person starts once the escalation is resolved",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      ctx = started!(scope, ctx, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :escalated)

      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert newest_run(ctx.work_item).id == ctx.run.id

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(ctx.work_item), :accept, nil,
                 expect_stage: @build
               )

      run = newest_run(ctx.work_item)
      assert run.named_change_request_id == row.id
      assert Repo.reload!(fact).acted_dispatch_run_id == run.id
    end

    test "a start that waits for a person's answers starts once an approval saves them",
         %{scope: scope} do
      # Ship, after Build, runs no workflow and waits at its gate.
      person = %{"gate" => %{"kind" => "person", "approvers" => "members"}}
      opts = [build: person, later: [stage(@ship, "Ship", [])]]

      ctx =
        scope
        |> at_build_listing!(~w(write-acceptance-checks), [@triage, @conflicts], opts)
        |> adapted!()

      assert {:session, %{session: 1}} = before_first(ctx.run)
      row = named_row!(ctx)
      started = started!(scope, ctx, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      question = %{
        "question" => "Which cards?",
        "options" => [
          %{"title" => "Both", "explanation" => "It fits.", "recommended" => true},
          %{"title" => "Neither", "explanation" => "It waits."}
        ]
      }

      registered = Repo.reload!(ctx.registered)
      push_output!(ctx.run, registered, questions_result([question]))
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(registered))
      assert %WorkItem{stage_state: :waiting_answers} = reload(ctx.work_item)

      exited!(started.run, Repo.reload!(started.registered))
      assert newest_run(ctx.work_item).id == started.run.id
      assert Repo.reload!(fact).acted_dispatch_run_id == nil

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(ctx.work_item), nil,
                 expect_stage: @build,
                 attempt: ctx.run.attempt,
                 answers: [%{"id" => "q1", "option" => "Both", "note" => nil}]
               )

      run = newest_run(ctx.work_item)
      assert run.named_change_request_id == row.id
      assert Repo.reload!(fact).acted_dispatch_run_id == run.id
    end

    test "a click from another work item is no act on the work item taken in from the change request",
         %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      other = at_adapter!(scope, [@triage, @conflicts])
      taken_in = [source_change_request_id: row.id, external_ref: nil, item_id: nil]
      Repo.update_all(from(w in WorkItem, where: w.id == ^other.work_item.id), set: taken_in)
      taken = reload(other.work_item)

      assert Comments.notes(taken) == []
      assert Comments.acted_at(taken) == nil

      assert [%{id: id, acted_at: nil, acted_by_id: nil, went: nil}] =
               for(%{change: nil} = entry <- Comments.thread(taken), do: entry)

      assert id == fact.id
      assert {:ok, %Fact{}} = Comments.held(taken, fact.id)
    end

    test "unmark/2 takes off only a mark whose start waits for that work item", %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      other = at_adapter!(scope, [@triage, @conflicts])
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)

      for work_item <- [ctx.work_item, other.work_item] do
        :ok = Comments.unmark(Repo.reload!(fact), work_item)
        assert %Fact{acted_at: %DateTime{}} = Repo.reload!(fact)
      end

      Repo.update_all(from(f in Fact, where: f.id == ^fact.id), set: [acted_dispatch_run_id: nil])
      :ok = Comments.unmark(Repo.reload!(fact), other.work_item)
      assert %Fact{acted_at: %DateTime{}} = Repo.reload!(fact)
      :ok = Comments.unmark(Repo.reload!(fact), ctx.work_item)
      assert %Fact{acted_at: nil, acted_work_item_id: nil} = Repo.reload!(fact)
    end

    test "a start whose work item ended counts as no click", %{scope: scope} do
      ctx = at_adapter!(scope, [@triage, @conflicts])
      row = named_row!(ctx)
      other = at_adapter!(scope, [@triage, @conflicts])
      link!(row, other.work_item)
      other = started!(scope, other, row)
      fact = comment!(row)
      assert {:ok, _work_item} = start_on(scope, other.work_item, fact)

      Repo.update_all(from(w in WorkItem, where: w.id == ^other.work_item.id),
        set: [state: :closed, closed_at: DateTime.utc_now()]
      )

      assert {:ok, _work_item} = start_on(scope, ctx.work_item, fact)
      assert newest_run(ctx.work_item).named_change_request_id == row.id
    end
  end

  describe "a member's start of a process (member_start/4)" do
    alias Apiary.Facts.MemberStart

    defp start(scope, work_item, entry),
      do: Stages.member_start(scope, reload(work_item), start_id(entry), expect_stage: @build)

    test "with no run going on, queues a run of the process alone whose first session runs it",
         %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts, @triage])
      assert Stages.member_start_queues?(reload(ctx.work_item))

      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               start(scope, ctx.work_item, "resolve-conflicts")

      run = newest_run(ctx.work_item)
      assert %{list_entry_id: @conflicts_id, workflow: "resolve-conflicts"} = run
      assert run.id != ctx.run.id
      assert MemberStart.open_entries(ctx.work_item.id) == [@conflicts_id]
      # Its documents have the trigger member; the run of the stage before has none.
      assert run.trigger == :member
      assert is_nil(ctx.run.trigger)

      # A second start of the process while the first is open is refused.
      assert start(scope, ctx.work_item, "resolve-conflicts") == {:error, :already_started}
      assert newest_run(ctx.work_item).id == run.id

      claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      assert MemberStart.open_entries(ctx.work_item.id) == []

      # Once its session read it, the process starts again.
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      assert MemberStart.open_entries(ctx.work_item.id) == [@conflicts_id]
    end

    test "a run of the process alone that ends with no session closes the start", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      exited!(run, registered)
      assert MemberStart.open_entries(ctx.work_item.id) == []
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a session of the process that fails closes the start, and nothing runs it again",
         %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      run = newest_run(ctx.work_item)
      claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
      assert report(run, 1, "failed") == :end
      assert MemberStart.open_entries(ctx.work_item.id) == []
    end

    test "a run that fails closes the start, and starts no run for it", %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      exited!(run, registered, %{exit_state: "failed"})
      assert MemberStart.open_entries(ctx.work_item.id) == []
      assert newest_run(ctx.work_item).id == run.id
    end

    test "a process that the file no longer has is refused", %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts, @checks])
      list!(scope, [@conflicts])
      assert start(scope, ctx.work_item, "fix-checks") == {:error, :no_entry}
    end

    test "a member's cancel of the run closes the start", %{scope: scope} do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      run = newest_run(ctx.work_item)

      running =
        scope
        |> claim_listing!(run)
        |> Repo.reload!()
        |> Ecto.Changeset.change(state: "running")
        |> Repo.update!()

      assert {:ok, _run} = Apiary.Runs.cancel(scope, running)
      assert MemberStart.open_entries(ctx.work_item.id) == []

      # While the cancelled run winds down, no start is taken.
      number = number(run)
      assert start(scope, ctx.work_item, "resolve-conflicts") == {:error, {:run_active, number}}
    end

    test "is refused for a process with no workflow, while a person is asked, and to a member who is not an approver",
         %{scope: scope} do
      gate = %{"gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}}
      ctx = at_gate!(scope, [@conflicts, @out_of_date], build: gate)
      assert start(scope, ctx.work_item, "update-from-base") == {:error, :no_entry}
      assert start(scope, ctx.work_item, "no-such-entry") == {:error, :no_entry}

      member = Apiary.OrganisationsFixtures.member_fixture(scope)
      assert start(member.scope, ctx.work_item, "resolve-conflicts") == {:error, :not_approver}

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :escalated)

      assert start(scope, ctx.work_item, "resolve-conflicts") == {:error, :waits_for_person}
      assert MemberStart.open_entries(ctx.work_item.id) == []

      # An open start closes when the work item ends.
      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :at_gate)

      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      {:ok, _closed} = WorkItems.close(scope, reload(ctx.work_item))
      assert MemberStart.open_entries(ctx.work_item.id) == []
      assert start(scope, ctx.work_item, "resolve-conflicts") == {:error, :not_live}
    end

    test "is read as a fact of its process alone, with no note", %{
      scope: scope
    } do
      ctx = at_gate!(scope, [@conflicts])
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      [fact] = Apiary.Facts.Reader.open(reload(ctx.work_item))
      assert %{kind: "member.start", entry_id: @conflicts_id, summary: nil} = fact
      # The run reads no note for it.
      assert ApiaryWeb.Contract.RunApi.Wire.event_notes([fact], newest_run(ctx.work_item)) == []
    end

    test "at Explore's gate, runs the process in a run of its own", %{scope: scope} do
      list!(scope, [@conflicts])
      work_item = explore_gate_fixture(scope)

      assert {:ok, _work_item} =
               Stages.member_start(scope, work_item, @conflicts_id,
                 expect_stage: work_item.stage_id
               )

      run = newest_run(work_item)
      assert %{list_entry_id: @conflicts_id, stage_id: stage_id} = run
      assert stage_id == work_item.stage_id
      claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
    end

    # A run of the process for a conflict, claimed and in its first session.
    defp in_session!(scope) do
      ctx = at_gate!(scope, [@conflicts])
      fact!(ctx.change_request, "change.conflicted")
      ctx = list_run!(scope, ctx, "resolve-conflicts")
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(ctx.run)
      ctx
    end

    test "while a run of the process goes on, queues nothing, and the run runs it at its next session",
         %{scope: scope} do
      ctx = in_session!(scope)
      refute Stages.member_start_queues?(reload(ctx.work_item))

      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               start(scope, ctx.work_item, "resolve-conflicts")

      assert newest_run(ctx.work_item).id == ctx.run.id
      assert MemberStart.open_entries(ctx.work_item.id) == [@conflicts_id]

      :ok = verdict!(ctx.run, "passed")
      assert {:session, %{session: 2, workflow: "resolve-conflicts"}} = report(ctx.run, 1)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 2) == :end
      assert MemberStart.open_entries(ctx.work_item.id) == []
      assert newest_run(ctx.work_item).id == ctx.run.id
    end

    test "a run of the process that ends before its next session starts a run for it at its end",
         %{scope: scope} do
      ctx = in_session!(scope)
      assert {:ok, _work_item} = start(scope, ctx.work_item, "resolve-conflicts")
      :ok = verdict!(ctx.run, "passed")
      exited!(ctx.run, Repo.reload!(ctx.registered))
      run = newest_run(ctx.work_item)
      assert run.id != ctx.run.id
      assert %DispatchRun{state: :waiting, list_entry_id: @conflicts_id} = run
      assert MemberStart.open_entries(ctx.work_item.id) == [@conflicts_id]
      at!(ctx, :at_gate, 1)

      claim_listing!(scope, run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run)
    end
  end

  describe "the processes of a v2 file that start on a work item" do
    @deliver "pr_7whv0xsbsg"
    @fix_a "pr_1s52kpm3y1"
    @fix_b "pr_8htn51amwd"
    @fix_a_stage "st_dv07zvw92x"
    @fix_b_stage "st_7j81k6kkdz"

    defp side(id, stage_id, name, workflow, start, extra \\ %{}) do
      Map.merge(
        %{
          "id" => id,
          "name" => name,
          "start" => start,
          "stages" => [
            stage(stage_id, name, workflows([workflow]), %{"gate" => %{"kind" => "none"}})
          ]
        },
        extra
      )
    end

    # A work item at Build of Deliver, the taken-in process of a v2 file with the
    # processes `more` besides, with a change request, and its claimed run of Build.
    # The last stage of Deliver is `last`, Verify when left out.
    defp at_build_v2!(scope, more, extra \\ %{}, last \\ nil) do
      plan = stage(@plan, "Plan", workflows(["plan-the-build"]), %{"gate" => %{"kind" => "none"}})
      build = stage(@build, "Build", workflows(["implement-changes"]), %{"shared_run" => true})

      deliver = %{
        "id" => @deliver,
        "name" => "Deliver",
        "start" => %{"take_in" => true},
        "stages" => [
          plan,
          build,
          last || stage(@verify, "Verify", workflows(["verify-a-ticket"]))
        ]
      }

      document =
        Map.merge(
          %{
            "schema" => "qory.process/v2",
            "machine" => "default",
            "processes" => [deliver | more]
          },
          extra
        )

      assert {:ok, _version} = Processes.save(scope, scope.workspace, document)
      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      change_request = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      run = newest_run(work_item)
      registered = claim_listing!(scope, run)
      %{work_item: work_item, run: run, registered: registered, change_request: change_request}
    end

    defp process_rows(work_item, process_id) do
      Repo.all(
        from p in Apiary.WorkItems.WorkItemProcess,
          where: p.work_item_id == ^work_item.id and p.process_id == ^process_id,
          order_by: p.inserted_at
      )
    end

    test "a red base holds the run of a process that an event starts, and clearing it releases it",
         %{scope: scope} do
      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{
            "event" => "change.checks_failed"
          })
        ])

      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(ctx.work_item)
      ctx = adapted!(ctx)

      red!(ctx)
      event!(ctx, "change.checks_failed")
      run = newest_run(ctx.work_item)
      assert %DispatchRun{state: :waiting, list_entry_id: @fix_a} = run
      assert Apiary.Facts.Base.held?(run)

      cleared!(ctx)
      refute Apiary.Facts.Base.held?(run)
    end

    test "one event starts each process it matches, each in a run of its own, each handling " <>
           "the record",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", event)
        ])

      %{run: run, work_item: work_item} = ctx
      taken_in = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id
      checks_failed!(ctx, "9a8b7c6d5e4f")
      fact = Repo.one!(from f in Apiary.Facts.Fact, where: f.work_item_id == ^work_item.id)

      # Build's run runs Build alone; each process has a run of its own.
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)

      assert [%{list_entry_id: @fix_a} = fix_a, %{list_entry_id: @fix_b} = fix_b] =
               Enum.filter(runs(work_item), &is_binary(&1.list_entry_id))

      fix_a_registered = claim_listing!(scope, fix_a)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix_a)

      assert [%{stage_id: @fix_a_stage, stage_state: :running, ended_at: nil}] =
               process_rows(work_item, @fix_a)

      :ok = verdict!(fix_a, "passed")
      assert report(fix_a, 1) == :end
      exited!(fix_a, Repo.reload!(fix_a_registered))
      assert [%{stage_state: :done, ended_at: %DateTime{}}] = process_rows(work_item, @fix_a)
      fact = Repo.reload!(fact)
      assert Map.keys(fact.handled_by) == [@fix_a] and is_nil(fact.handled_at)

      fix_b_registered = claim_listing!(scope, fix_b)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(fix_b)
      :ok = verdict!(fix_b, "passed")
      assert report(fix_b, 1) == :end
      exited!(fix_b, Repo.reload!(fix_b_registered))
      assert handled?(fact)
      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_b)

      # The work item's place stays the taken-in process's, and its list shows it once.
      %{rows: rows, counts: counts} = Apiary.WorkItems.WorkList.list(scope, %{view: :open})
      assert [_one] = Enum.filter(rows, &(&1.id == work_item.public_id))
      assert counts.open == 1
      assert Apiary.WorkItems.WorkList.stage_counts(scope, %{}) == [%{stage_id: @build, count: 1}]

      assert %WorkItem{stage_id: @build, taken_in_work_item_process_id: ^taken_in} =
               reload(work_item)

      # A new start after the end makes a new row, in a new run.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      next = Enum.find(runs(work_item), &(&1.list_entry_id == @fix_a and &1.state == :waiting))
      claim_listing!(scope, next)
      assert {:session, %{workflow: "fix-checks"}} = before_first(next)
      assert [%{ended_at: %DateTime{}}, %{ended_at: nil}] = process_rows(work_item, @fix_a)
    end

    # Fix checks started by a failed check, its one stage with `sequence` and `extra`, and
    # the process with `more`: its run, claimed and handed over by a pool with a harness
    # that gives the workflow write, its registered run and its documents, valid for the
    # documents check.
    defp started_fix!(scope, sequence, extra, more \\ %{}) do
      event = %{"event" => "change.checks_failed"}
      stage = stage(@fix_a_stage, "Fix checks", sequence, extra)

      fix =
        side(
          @fix_a,
          @fix_a_stage,
          "Fix checks",
          "fix-checks",
          event,
          Map.put(more, "stages", [stage])
        )

      ctx = at_build_v2!(scope, [fix])
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      checks_failed!(ctx, "9a8b7c6d5e4f")
      run = newest_run(ctx.work_item)
      assert %DispatchRun{state: :waiting, list_entry_id: @fix_a} = run
      {_pool, key} = pool!(scope)
      registered = handed!(scope, key, run)
      documents = Jason.decode!(registered.run_documents)
      assert ApiaryWeb.Contract.DocumentsCheck.check(documents) == :ok
      Map.merge(ctx, %{fix: run, fix_registered: registered, documents: documents, key: key})
    end

    test "the first entry's access lowers the first run of a started process whose stage shares its run",
         %{scope: scope} do
      body = [
        %{"workflow" => "fix-checks", "access" => "read"},
        %{"workflow" => "review-changes"}
      ]

      ctx = started_fix!(scope, [loop(body)], %{"shared_run" => true})

      assert %{"access" => "read", "shared_run" => true} = ctx.documents
      refute Map.has_key?(ctx.documents, "session_access")
      assert Apiary.Runs.RunCredentials.push(ctx.fix_registered) == nil
      assert {:session, first} = before_first(ctx.fix)
      assert %{session: 1, workflow: "fix-checks", session_access: nil} = first

      # The process goes on in a run of its row, whose sessions have the level of their
      # entries, round after round.
      :ok = verdict!(ctx.fix, "changes-requested")
      assert report(ctx.fix, 1) == :end
      exited!(ctx.fix, Repo.reload!(ctx.fix_registered))
      next = newest_run(ctx.work_item)
      assert %DispatchRun{workflow: "review-changes", list_entry_id: nil, loop_entry: 1} = next
      claim_listing!(scope, next)
      assert Apiary.Runs.RunCredentials.run_access(next) == :write
      assert Stages.session_flags(next, :write).session_access == nil
      assert {:session, %{workflow: "review-changes", session_access: nil}} = before_first(next)

      :ok = verdict!(next, "changes-requested")
      assert {:session, again} = report(next, 1)
      assert %{workflow: "fix-checks", session_access: "read"} = again
    end

    test "the first entry's access lowers the first run of a started process whose stage does not share its run",
         %{scope: scope} do
      ctx =
        started_fix!(scope, [%{"workflow" => "fix-checks", "access" => "read"}], %{})

      assert ctx.documents["access"] == "read"
      refute Map.has_key?(ctx.documents, "session_access")
      assert Apiary.Runs.RunCredentials.push(ctx.fix_registered) == nil

      assert {:session, %{workflow: "fix-checks", session_access: nil}} = before_first(ctx.fix)
    end

    test "the access of a started process lowers its first run as its entry's does",
         %{scope: scope} do
      sequence = workflows(["fix-checks"])
      ctx = started_fix!(scope, sequence, %{"shared_run" => true}, %{"access" => "read"})
      assert ctx.documents["access"] == "read"
      refute Map.has_key?(ctx.documents, "session_access")
      assert {:session, %{session_access: nil}} = before_first(ctx.fix)
    end

    test "a started process's run whose first entry sets no access has the level of its harness",
         %{} do
      for extra <- [%{}, %{"shared_run" => true}] do
        %{scope: scope} = sign_up_fixture()
        ctx = started_fix!(scope, workflows(["fix-checks"]), extra)
        assert ctx.documents["access"] == "write"
        refute Map.has_key?(ctx.documents, "session_access")
        assert {:session, %{session_access: nil}} = before_first(ctx.fix)
      end
    end

    # The documents of a run claimed before the entry's access lowered it have write.
    test "a started process's run that a claim sent write still starts its session", %{
      scope: scope
    } do
      ctx =
        started_fix!(scope, [%{"workflow" => "fix-checks", "access" => "read"}], %{})

      documents = Jason.encode!(%{ctx.documents | "access" => "write"})
      ctx.fix_registered |> Ecto.Changeset.change(run_documents: documents) |> Repo.update!()

      assert {:session, %{workflow: "fix-checks"}} = before_first(ctx.fix)
    end

    test "a process's result starts the process its then names, up to the chain limit", %{
      scope: scope
    } do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}

      ctx =
        at_build_v2!(
          scope,
          [
            side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
            side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
              "member" => true
            })
          ],
          %{"chain_limit" => 1}
        )

      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")

      # Fix checks passed: its then starts Resolve conflicts, one in a row, in a run of its
      # own once the run of Fix checks ends.
      assert report(fix, 1) == :end
      assert [%{chain: 1}] = process_rows(work_item, @fix_b)

      start =
        Repo.one!(
          from f in Apiary.Facts.Fact,
            where: f.work_item_id == ^work_item.id and f.kind == "process.start"
        )

      assert start.started_by == %{"run" => fix.run_id, "process" => @fix_a}
      exited!(fix, Repo.reload!(fix_registered))
      {resolve, _registered} = side_run!(scope, ctx)
      assert %DispatchRun{list_entry_id: @fix_b, trigger: :process} = resolve
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)

      # Resolve conflicts has no then: its row ends, and Build goes on apart.
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end
      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_b)
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
    end

    test "a process's then starts the process in the target of the run that ended", %{
      scope: scope
    } do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
            "member" => true
          })
        ])

      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      # The run of Fix checks runs in a target other than the work item's first.
      web = web_target(work_item)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^fix.id), set: [target_id: web])

      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))

      assert [%DispatchRun{state: :waiting, target_id: ^web}] = started(work_item, @fix_b)
    end

    # Build's run is cancelled in the browser while a session of Fix checks runs, whose
    # then starts Resolve conflicts before Build's run ends. Returns the work item once both
    # runs ended.
    defp then_beside_a_cancel!(scope) do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}
      member = %{"member" => true}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", member)
        ])

      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      running = [state: "running", started_at: DateTime.utc_now()]
      running = ctx.registered |> Ecto.Changeset.change(running) |> Repo.update!()
      assert {:ok, _cancelled} = Apiary.Runs.cancel(scope, running)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      assert Apiary.Facts.MemberStart.open_entries(ctx.work_item.id) == [@fix_b]

      cancelled = %{state: "cancelled", exit_state: "cancelled"}
      exited!(ctx.run, Repo.reload!(ctx.registered), cancelled)
      exited!(fix, Repo.reload!(fix_registered))
      ctx.work_item
    end

    test "a start by a process's then outlives a run cancelled beside it", %{scope: scope} do
      work_item = then_beside_a_cancel!(scope)
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == [@fix_b]
      assert [%DispatchRun{state: :waiting}] = started(work_item, @fix_b)
    end

    test "a member's approval that ends a process queues the run of the process its then names",
         %{scope: scope} do
      then = %{
        "then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}},
        "stages" => [stage(@fix_a_stage, "Fix checks", workflows(["fix-checks"]))]
      }

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{"member" => true}, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
            "member" => true
          })
        ])

      %{run: run, work_item: work_item} = ctx
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert [%{stage_state: :at_gate}] = process_rows(work_item, @fix_a)

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @fix_a_stage)

      assert [%{stage_state: :running}] = process_rows(work_item, @fix_b)
      assert [%DispatchRun{state: :waiting}] = started(work_item, @fix_b)
    end

    test "a member's accept that ends a process queues the run of the process its then names",
         %{scope: scope} do
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}
      member = %{"member" => true}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", member, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", member)
        ])

      %{run: run, work_item: work_item} = ctx
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = escalate!(fix, ["The check needs a key."])
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert [%{stage_state: :escalated}] = process_rows(work_item, @fix_a)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
                 expect_stage: @fix_a_stage
               )

      assert [%{stage_state: :running}] = process_rows(work_item, @fix_b)
      assert [%DispatchRun{state: :waiting}] = started(work_item, @fix_b)
    end

    test "an event start and a member start of a process join its run that goes on", %{
      scope: scope
    } do
      start = %{"event" => "change.checks_failed", "member" => true}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", start)])
      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      runs = Enum.map(runs(work_item), & &1.id)

      # A second failed check and a member's start while the run goes on queue no run.
      checks_failed!(ctx, "1b2c3d4e5f6a")

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      assert Enum.map(runs(work_item), & &1.id) == runs

      # The run reads both at its next session, which handles them.
      :ok = verdict!(fix, "passed")
      assert {:session, %{workflow: "fix-checks"}} = report(fix, 1)
      :ok = verdict!(fix, "passed")
      assert report(fix, 2) == :end
      exited!(fix, Repo.reload!(fix_registered))

      assert Enum.map(runs(work_item), & &1.id) == runs
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == []

      assert Repo.all(
               from f in Apiary.Facts.Fact,
                 where: f.work_item_id == ^work_item.id and f.kind == "change.checks_failed",
                 select: f.handled_at
             )
             |> Enum.all?(&match?(%DateTime{}, &1))
    end

    test "a then start of a process joins its run that waits", %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
            "member" => true
          })
        ])

      %{work_item: work_item} = ctx

      # A member starts Resolve conflicts, whose run waits; a failed check starts Fix checks.
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      resolve = newest_run(work_item)
      assert %DispatchRun{list_entry_id: @fix_b, state: :waiting} = resolve
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      # Fix checks passed: its then starts Resolve conflicts, which joins the run that waits.
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert process_rows(work_item, @fix_b) == []
      assert [@fix_b, @fix_b] = Apiary.Facts.MemberStart.open_entries(work_item.id)
      assert newest_run(work_item).id == fix.id

      claim_listing!(scope, resolve)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == []
      assert newest_run(work_item).id == fix.id
    end

    test "a then start of a process joins its run that is in a session", %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
            "member" => true
          })
        ])

      %{work_item: work_item} = ctx

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      resolve = newest_run(work_item)
      claim_listing!(scope, resolve)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
      assert [%{chain: 0, ended_at: nil} = row] = process_rows(work_item, @fix_b)

      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      # Fix checks passed while Resolve conflicts is in its session: no run, no move.
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert newest_run(work_item).id == fix.id
      assert [%{id: id, ended_at: nil}] = process_rows(work_item, @fix_b)
      assert id == row.id

      # The run of Resolve conflicts runs it at its next session.
      :ok = verdict!(resolve, "passed")
      assert {:session, %{workflow: "resolve-conflicts"}} = report(resolve, 1)
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 2) == :end
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == []
      assert newest_run(work_item).id == fix.id
    end

    test "a feedback process's changes-requested moves Deliver back to Build by its then", %{
      scope: scope
    } do
      then = %{"then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}}
      reached = %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
      feedback = %{"feedback" => "new", "when" => reached}
      analyze = side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", feedback, then)
      ctx = at_build_v2!(scope, [analyze])
      %{run: run, work_item: work_item} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)

      # Request changes with a note starts Analyze feedback, and moves nothing yet.
      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               Stages.request_changes(scope, reload(work_item), "Round the total up.", nil,
                 expect_stage: @build
               )

      {analyze, _registered} = side_run!(scope, ctx)
      assert %DispatchRun{list_entry_id: @fix_a, trigger: :feedback} = analyze
      assert {:session, %{workflow: "triage-review"}} = before_first(analyze)

      # Its changes-requested moves Deliver back to Build, which runs again.
      :ok = verdict!(analyze, "changes-requested")
      assert report(analyze, 1) == :end
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_a)
      assert %DispatchRun{returned_to: @build} = Repo.reload!(analyze)

      assert %DispatchRun{stage_id: @build, list_entry_id: nil, work_item_process_id: nil} =
               next = newest_run(work_item)

      assert next.id != run.id
    end

    # A work item at Build's gate of Deliver, beside the processes Update from base, whose
    # stage has no workflow, and Resolve conflicts. The adapter reports that the change is
    # out of date: the run of Update from base starts, handed over to a pool.
    defp out_of_date!(scope) do
      update = %{
        "id" => @fix_a,
        "name" => "Update from base",
        "start" => %{"event" => "change.out_of_date"},
        "access" => "write",
        "stages" => [
          stage(@fix_a_stage, "Update from base", [], %{"gate" => %{"kind" => "none"}})
        ]
      }

      conflicted = %{"event" => "change.conflicted"}
      resolve = side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicted)
      ctx = scope |> at_build_v2!([update, resolve]) |> adapted!()
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      {_pool, key} = pool!(scope)
      event!(ctx, "change.out_of_date")
      run = newest_run(ctx.work_item)
      assert %DispatchRun{list_entry_id: @fix_a, state: :waiting} = run
      Map.merge(ctx, %{update: run, update_registered: handed!(scope, key, run)})
    end

    defp out_of_date_fact(ctx),
      do:
        Repo.get_by!(Apiary.Facts.Fact,
          kind: "change.out_of_date",
          work_item_id: ctx.work_item.id
        )

    test "a process with no workflow runs as itself, on the workflow of Resolve conflicts", %{
      scope: scope
    } do
      ctx = out_of_date!(scope)

      assert %{
               "process" => %{"id" => @fix_a, "stage" => @fix_a_stage},
               "workflow" => "resolve-conflicts"
             } = Jason.decode!(ctx.update_registered.run_documents)

      assert Stages.run_process(ctx.update) == @fix_a
    end

    # The run of `out_of_date!/1`, whose merge of the base gave `base`, ended: its record is
    # handled, and no other run starts.
    defp merged_alone!(scope, base) do
      ctx = out_of_date!(scope)
      assert before_first(ctx.update, %{base: base}) == :end
      exited!(ctx.update, Repo.reload!(ctx.update_registered))
      assert %{state: :open, handled_at: %DateTime{}} = out_of_date_fact(ctx)
      assert newest_run(ctx.work_item).id == ctx.update.id
      assert process_rows(ctx.work_item, @fix_b) == []
    end

    test "a clean merge of a process with no workflow handles the record that started it", %{
      scope: scope
    } do
      merged_alone!(scope, "merged")
    end

    test "a process with no workflow on a current base handles the record that started it", %{
      scope: scope
    } do
      merged_alone!(scope, "current")
    end

    test "a conflict in a process with no workflow passes its record on to Resolve conflicts",
         %{scope: scope} do
      ctx = out_of_date!(scope)
      assert before_first(ctx.update, %{base: "conflicted"}) == :end
      exited!(ctx.update, Repo.reload!(ctx.update_registered))
      assert %{state: :open, handled_at: nil} = out_of_date_fact(ctx)

      assert [%DispatchRun{workflow: "resolve-conflicts", state: :waiting}] =
               Enum.filter(runs(ctx.work_item), &(&1.list_entry_id == @fix_b))

      # Update from base starts again, after it.
      assert [_ended, %DispatchRun{state: :waiting}] =
               Enum.filter(runs(ctx.work_item), &(&1.list_entry_id == @fix_a))
    end

    test "a conflict in one folder of a process with no workflow leaves its record open", %{
      scope: scope
    } do
      ctx = out_of_date!(scope)
      folder = %{name: "web", base: "conflicted", base_version: nil, draft_version: nil}
      report = %{base: "merged", change_requests: [folder]}
      assert before_first(ctx.update, report) == :end
      exited!(ctx.update, Repo.reload!(ctx.update_registered))
      assert %{state: :open, handled_at: nil} = out_of_date_fact(ctx)
    end

    # qory pushes the merge before its request before the first session: a push that fails
    # sends none, and the run fails.
    test "a process with no workflow whose push failed leaves its record open", %{
      scope: scope
    } do
      ctx = out_of_date!(scope)
      exited!(ctx.update, Repo.reload!(ctx.update_registered), %{exit_state: "failed"})
      assert %{state: :open, handled_at: nil} = out_of_date_fact(ctx)
    end

    test "on a red base, a note's run and the run of its then merge no base until it clears",
         %{scope: scope} do
      then = %{"then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}}
      feedback = %{"feedback" => "new"}
      analyze = side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", feedback, then)
      ctx = scope |> at_build_v2!([analyze]) |> adapted!()
      %{run: run, work_item: work_item} = ctx
      {_pool, key} = pool!(scope)
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      red!(ctx)

      # A note starts Analyze feedback in a run of its own, which merges no base.
      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               Stages.request_changes(scope, reload(work_item), "Round the total up.", nil,
                 expect_stage: @build
               )

      analyze = newest_run(work_item)
      assert %DispatchRun{list_entry_id: @fix_a, trigger: :feedback} = analyze
      registered = handed!(scope, key, analyze)
      assert %{"base_held" => true} = Jason.decode!(registered.run_documents)
      assert {:session, %{workflow: "triage-review", base_held: true}} = before_first(analyze)

      # Its then moves Deliver back to Build, whose run merges no base either.
      :ok = verdict!(analyze, "changes-requested")
      assert report(analyze, 1) == :end
      exited!(analyze, Repo.reload!(registered))
      build = newest_run(work_item)
      assert %DispatchRun{stage_id: @build, list_entry_id: nil, state: :waiting} = build
      assert %{"base_held" => true} = documents!(scope, key, build)

      # Once the base clears, its session merges it.
      cleared!(ctx)
      assert {:session, %{workflow: "implement-changes"} = next} = before_first(build)
      refute Map.has_key?(next, :base_held)
    end

    test "on a red base, a member's start merges no base, and starts with it once it clears",
         %{scope: scope} do
      start = %{"member" => true}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", start)])
      ctx = adapted!(ctx)
      %{run: run, work_item: work_item} = ctx
      {_pool, key} = pool!(scope)
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      for red? <- [true, false] do
        if red?, do: red!(ctx), else: cleared!(ctx)

        assert {:ok, _work_item} =
                 Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

        fix = newest_run(work_item)
        assert %DispatchRun{list_entry_id: @fix_a, trigger: :member, state: :waiting} = fix
        registered = handed!(scope, key, fix)
        assert Jason.decode!(registered.run_documents)["base_held"] == (red? || nil)
        assert {:session, %{workflow: "fix-checks"} = next} = before_first(fix)
        assert Map.get(next, :base_held) == (red? || nil)
        :ok = verdict!(fix, "passed")
        assert report(fix, 1) == :end
        exited!(fix, Repo.reload!(registered))
      end
    end

    test "a Start a run on a comment held by its process's row at its gate names that process",
         %{scope: scope} do
      feedback = %{"feedback" => "new"}

      analyze = %{
        "id" => @fix_a,
        "name" => "Analyze feedback",
        "start" => feedback,
        "stages" => [stage(@fix_a_stage, "Analyze feedback", workflows(["triage-review"]))]
      }

      ctx = scope |> at_build_v2!([analyze]) |> adapted!()
      %{work_item: work_item} = ctx
      row = named_row!(ctx)
      first = comment!(row, "Round the tax too.", "c1")
      second = comment!(row, "Keep the old price.", "c2")
      start_on = &WorkItems.named_round(scope, reload(work_item), &1.id, expect_stage: @build)

      assert {:ok, _work_item} = start_on.(first)
      named = newest_run(work_item)
      registered = claim_listing!(scope, named)
      assert {:session, %{workflow: "triage-review"}} = before_first(named)
      :ok = verdict!(named, "passed")
      assert report(named, 1) == :end
      exited!(named, Repo.reload!(registered))
      assert [%{stage_state: :at_gate, ended_at: nil}] = process_rows(work_item, @fix_a)

      # The second waits for that row, not for Build's run.
      assert {:ok, _work_item} = start_on.(second)
      assert newest_run(work_item).id == named.id
      assert Stages.named_wait(reload(work_item), row.id) == {:process, "Analyze feedback"}

      # Build's run ends; the gate passes and the row ends: the start gets its run.
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @fix_a_stage)

      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_a)
      next = newest_run(work_item)
      assert %DispatchRun{list_entry_id: @fix_a, named_change_request_id: id} = next
      assert id == row.id and next.id != named.id
      assert Repo.reload!(second).acted_dispatch_run_id == next.id
      assert "Keep the old price." in note_texts(work_item, next)
    end

    test "a Start a run on a comment held by its process's row at a middle gate goes with " <>
           "the next stage's run once the gate passes",
         %{scope: scope} do
      review = "st_5v8k2m4n6p"

      analyze = %{
        "id" => @fix_a,
        "name" => "Analyze feedback",
        "start" => %{"feedback" => "new"},
        "stages" => [
          stage(@fix_a_stage, "Analyze feedback", workflows(["triage-review"])),
          stage(review, "Review", workflows(["review-changes"]))
        ]
      }

      ctx = scope |> at_build_v2!([analyze]) |> adapted!()
      %{work_item: work_item} = ctx
      row = named_row!(ctx)
      first = comment!(row, "Round the tax too.", "c1")
      second = comment!(row, "Keep the old price.", "c2")
      start_on = &WorkItems.named_round(scope, reload(work_item), &1.id, expect_stage: @build)

      assert {:ok, _work_item} = start_on.(first)
      named = newest_run(work_item)
      registered = claim_listing!(scope, named)
      assert {:session, %{workflow: "triage-review"}} = before_first(named)
      :ok = verdict!(named, "passed")
      assert report(named, 1) == :end
      exited!(named, Repo.reload!(registered))
      assert [%{stage_id: @fix_a_stage, stage_state: :at_gate}] = process_rows(work_item, @fix_a)

      assert {:ok, _work_item} = start_on.(second)
      assert newest_run(work_item).id == named.id

      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      # The gate passes: Review's run takes the start at its first session.
      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @fix_a_stage)

      assert [%{stage_id: ^review, ended_at: nil}] = process_rows(work_item, @fix_a)
      next = newest_run(work_item)
      assert is_binary(next.work_item_process_id)
      claim_listing!(scope, next)
      assert {:session, %{workflow: "review-changes"}} = before_first(next)
      assert Repo.reload!(second).acted_dispatch_run_id == next.id
      assert "Keep the old price." in note_texts(work_item, next)
    end

    test "a Start a run on a comment held while its process's row waits for a person goes " <>
           "with the run the answer starts",
         %{scope: scope} do
      analyze = %{
        "id" => @fix_a,
        "name" => "Analyze feedback",
        "start" => %{"feedback" => "new"},
        "stages" => [stage(@fix_a_stage, "Analyze feedback", workflows(["triage-review"]))]
      }

      ctx = scope |> at_build_v2!([analyze]) |> adapted!()
      %{work_item: work_item} = ctx
      row = named_row!(ctx)
      first = comment!(row, "Round the tax too.", "c1")
      second = comment!(row, "Keep the old price.", "c2")
      start_on = &WorkItems.named_round(scope, reload(work_item), &1.id, expect_stage: @build)

      assert {:ok, _work_item} = start_on.(first)
      named = newest_run(work_item)
      registered = claim_listing!(scope, named)
      assert {:session, %{workflow: "triage-review"}} = before_first(named)
      :ok = verdict!(named, "escalate")
      assert report(named, 1) == :end
      exited!(named, Repo.reload!(registered))
      assert [%{stage_state: :escalated, ended_at: nil}] = process_rows(work_item, @fix_a)

      assert {:ok, _work_item} = start_on.(second)
      assert newest_run(work_item).id == named.id
      assert Stages.named_wait(reload(work_item), row.id) == {:process, "Analyze feedback"}

      # The answer starts a run of the row, whose session takes the start.
      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
                 expect_stage: @fix_a_stage
               )

      again = newest_run(work_item)
      assert is_binary(again.work_item_process_id)
      claim_listing!(scope, again)
      assert {:session, %{workflow: "triage-review"}} = before_first(again)
      assert Repo.reload!(second).acted_dispatch_run_id == again.id
      assert "Keep the old price." in note_texts(work_item, again)
    end

    defp note_texts(work_item, run),
      do: for(note <- Stages.run_notes(reload(work_item), run), do: note.note)

    test "a Start a run on a comment joins the run of its process that names its change request",
         %{scope: scope} do
      reached = %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
      feedback = %{"feedback" => "new", "when" => reached}
      analyze = side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", feedback)
      ctx = scope |> at_build_v2!([analyze]) |> adapted!()
      %{work_item: work_item} = ctx
      row = named_row!(ctx)
      first = comment!(row, "Round the tax too.", "c1")
      second = comment!(row, "Keep the old price.", "c2")
      start_on = &WorkItems.named_round(scope, reload(work_item), &1.id, expect_stage: @build)

      # The first click starts a run of Analyze feedback that names the change request.
      assert {:ok, _work_item} = start_on.(first)
      named = newest_run(work_item)
      assert %DispatchRun{list_entry_id: @fix_a, named_change_request_id: id} = named
      assert id == row.id

      # The second, while that run goes on, joins it.
      assert {:ok, _work_item} = start_on.(second)
      assert newest_run(work_item).id == named.id
      assert [%{id: waiting}] = Apiary.Facts.Comments.waiting(reload(work_item))
      assert waiting == second.id
      assert Stages.named_wait(reload(work_item), row.id) == {:joins, number(named)}

      # The run reads it at its next session.
      claim_listing!(scope, named)
      assert {:session, %{workflow: "triage-review"}} = before_first(named)
      assert Repo.reload!(second).acted_dispatch_run_id == named.id
      assert "Keep the old price." in note_texts(work_item, named)
      assert Apiary.Facts.Comments.waiting(reload(work_item)) == []
    end

    test "of two processes' runs that wait to write one place, the earlier process goes first",
         %{scope: scope} do
      member = %{"member" => true}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", member),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", member)
        ])

      %{run: run, work_item: work_item} = ctx

      # Resolve conflicts, ranked after Fix checks, starts first.
      for id <- [@fix_b, @fix_a] do
        assert {:ok, _work_item} =
                 Stages.member_start(scope, reload(work_item), id, expect_stage: @build)
      end

      assert [%{list_entry_id: @fix_b} = resolve, %{list_entry_id: @fix_a} = fix] =
               Enum.filter(runs(work_item), &(&1.state == :waiting))

      # Build's run, which held the place, ends.
      exited!(run, Repo.reload!(ctx.registered))
      assert [_resolve, _fix] = Enum.filter(runs(work_item), &(&1.state == :waiting))

      for waiting <- [resolve, fix],
          do: Apiary.DispatchedRunsFixtures.walk_resolved!(waiting, access_level: :write)

      _gateway = Apiary.DispatchedRunsFixtures.workspace_gateway!(scope)
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)

      # Resolve conflicts shows it waits for another run; Fix checks waits for nothing.
      assert {:place_run, _run} = Apiary.Runs.Waiting.reason(Repo.reload!(resolve))

      refute match?(
               {kind, _} when kind in [:place_run, :behind],
               Apiary.Runs.Waiting.reason(Repo.reload!(fix))
             )

      # The claim passes Resolve conflicts and takes Fix checks.
      assert {:ok, %{run: %DispatchRun{id: id}}} =
               Apiary.DispatchedRunsFixtures.walked_claim(key, Apiary.Dispatches.now())

      assert id == fix.id
      assert %DispatchRun{state: :waiting} = Repo.reload!(resolve)
    end

    test "while a member has a work item, none of its waiting runs goes before another run",
         %{scope: scope} do
      member = %{"member" => true}
      sides = [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", member)]
      %{work_item: work_item} = at_build_v2!(scope, sides)

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      assert [%{id: id}] = Enum.filter(runs(work_item), &(&1.state == :waiting))
      assert %{waiting: [%{id: ^id}]} = WritePlace.order(scope.workspace.id)

      Apiary.MemberRunsFixtures.with_member!(work_item, scope.user)
      assert %{waiting: []} = WritePlace.order(scope.workspace.id)
    end

    test "a conflict in Build's run gets a run of Resolve conflicts, which goes first on " <>
           "the place, and Build goes on in a new run",
         %{scope: scope} do
      conflicted = %{"event" => "change.conflicted"}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{"member" => true}),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicted)
        ])

      %{run: run, work_item: work_item} = ctx

      # qory's merge before Build's first session stopped on conflicts: the run ends.
      assert before_first(run, %{base: "conflicted"}) == :end
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

      waiting = Enum.filter(runs(work_item), &(&1.state == :waiting))

      assert [%DispatchRun{stage_id: @build} = build] =
               Enum.filter(waiting, &is_nil(&1.list_entry_id))

      assert [resolve] = Enum.filter(waiting, &(&1.list_entry_id == @fix_b))

      assert %DispatchRun{list_entry_id: @fix_b, trigger: :event} = resolve

      # Build's run ends; of the two runs that wait on the place, Resolve conflicts goes
      # first, ahead of Deliver's rank.
      exited!(run, Repo.reload!(ctx.registered))
      for waiting <- [build, resolve], do: walk!(waiting, :write)
      places = WritePlace.of_run(build)
      assert places != [] and places == WritePlace.of_run(resolve)
      assert %DispatchRun{id: id} = WritePlace.ahead(build, places)
      assert id == resolve.id
      assert WritePlace.ahead(resolve, places) == nil

      # A run that waits for variables goes before none.
      waits = fn names ->
        Repo.update_all(from(r in DispatchRun, where: r.id == ^resolve.id),
          set: [waits_for_variables: names]
        )
      end

      waits.(["SITE_URL"])
      assert WritePlace.ahead(build, places) == nil
      waits.(nil)

      # Its run runs Resolve conflicts on the conflicted merge.
      claim_listing!(scope, resolve)

      assert {:session, %{workflow: "resolve-conflicts"}} =
               before_first(resolve, %{base: "conflicted"})

      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end

      # Build's new run runs Build.
      claim_listing!(scope, build)
      assert {:session, %{workflow: "implement-changes"}} = before_first(build)
    end

    test "a conflict in a run of a process's start hands that start to a new run", %{
      scope: scope
    } do
      conflicted = %{"event" => "change.conflicted"}

      ctx =
        at_build_v2!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{"member" => true}),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicted)
        ])

      %{work_item: work_item} = ctx

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      {fix, fix_registered} = side_run!(scope, ctx)
      assert before_first(fix, %{base: "conflicted"}) == :end
      exited!(fix, Repo.reload!(fix_registered))

      waiting = Enum.filter(runs(work_item), &(&1.state == :waiting))
      assert [%{trigger: :member} = again] = Enum.filter(waiting, &(&1.list_entry_id == @fix_a))
      assert [_resolve] = Enum.filter(waiting, &(&1.list_entry_id == @fix_b))

      # The member's start is still open, and the new run runs it.
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == [@fix_a]
      claim_listing!(scope, again)
      assert {:session, %{workflow: "fix-checks"}} = before_first(again)
    end

    test "a conflict joins the run of Resolve conflicts that goes on", %{scope: scope} do
      conflicted = %{"event" => "change.conflicted", "member" => true}

      ctx =
        at_build_v2!(scope, [
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicted)
        ])

      %{run: run, work_item: work_item} = ctx

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      resolve = newest_run(work_item)
      assert %DispatchRun{list_entry_id: @fix_b, state: :waiting} = resolve

      assert before_first(run, %{base: "conflicted"}) == :end
      waiting = Enum.filter(runs(work_item), &(&1.state == :waiting))
      assert [%DispatchRun{id: id}] = Enum.filter(waiting, &(&1.list_entry_id == @fix_b))
      assert id == resolve.id
      assert [%DispatchRun{stage_id: @build}] = Enum.filter(waiting, &is_nil(&1.list_entry_id))
    end

    test "a conflict that Resolve conflicts can neither start nor join waits on its row, and " <>
           "the run the answer starts handles it before Build goes on",
         %{scope: scope} do
      conflicted = %{"event" => "change.conflicted", "member" => true}

      resolve_stages = [
        stage(@fix_b_stage, "Resolve conflicts", workflows(["resolve-conflicts"]))
      ]

      ctx =
        at_build_v2!(scope, [
          %{
            "id" => @fix_b,
            "name" => "Resolve conflicts",
            "start" => conflicted,
            "stages" => resolve_stages
          }
        ])

      %{run: run, work_item: work_item} = ctx

      # Resolve conflicts ran, and its row waits for a person.
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      {resolve, resolve_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
      :ok = verdict!(resolve, "escalate")
      assert report(resolve, 1) == :end
      exited!(resolve, Repo.reload!(resolve_registered))
      assert [%{stage_state: :escalated, ended_at: nil}] = process_rows(work_item, @fix_b)
      asked = length(escalations(work_item))

      # Build's merge stops on conflicts: no question; the start waits on the row, and
      # Build's new run waits on the place.
      assert before_first(run, %{base: "conflicted"}) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert length(escalations(work_item)) == asked
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [@fix_b] = Apiary.Facts.MemberStart.open_entries(work_item.id)

      assert [%DispatchRun{stage_id: @build, list_entry_id: nil} = build] =
               Enum.filter(runs(work_item), &(&1.state == :waiting))

      Apiary.DispatchedRunsFixtures.walk_resolved!(build, access_level: :write)
      assert WritePlace.take(build) == :busy

      # The answer starts a run of the row, whose session handles the start.
      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
                 expect_stage: @fix_b_stage
               )

      again = newest_run(work_item)
      assert is_binary(again.work_item_process_id)
      again_registered = claim_listing!(scope, again)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(again)
      :ok = verdict!(again, "passed")
      assert report(again, 1) == :end
      exited!(again, Repo.reload!(again_registered))
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == []

      # Build's run is claimed after it.
      assert WritePlace.take(build) == :ok
      claim_listing!(scope, build)
      assert {:session, %{workflow: "implement-changes"}} = before_first(build)
    end

    test "a conflict held by Resolve conflicts at its gate starts once the gate passes, " <>
           "before Build goes on",
         %{scope: scope} do
      conflicted = %{"event" => "change.conflicted", "member" => true}

      ctx =
        at_build_v2!(scope, [
          %{
            "id" => @fix_b,
            "name" => "Resolve conflicts",
            "start" => conflicted,
            "stages" => [
              stage(@fix_b_stage, "Resolve conflicts", workflows(["resolve-conflicts"]))
            ]
          }
        ])

      %{run: run, work_item: work_item} = ctx

      # Resolve conflicts ran, and its row waits at its gate.
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      {resolve, resolve_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end
      exited!(resolve, Repo.reload!(resolve_registered))
      assert [%{stage_state: :at_gate, ended_at: nil}] = process_rows(work_item, @fix_b)
      asked = length(escalations(work_item))

      # Build's merge stops on conflicts: the start waits on the row's gate.
      assert before_first(run, %{base: "conflicted"}) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert length(escalations(work_item)) == asked
      assert [@fix_b] = Apiary.Facts.MemberStart.open_entries(work_item.id)

      assert [%DispatchRun{stage_id: @build, list_entry_id: nil} = build] =
               Enum.filter(runs(work_item), &(&1.state == :waiting))

      Apiary.DispatchedRunsFixtures.walk_resolved!(build, access_level: :write)
      assert WritePlace.take(build) == :busy

      # The gate passes and the row ends: the start gets a run, which handles it.
      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @fix_b_stage)

      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_b)

      assert [%DispatchRun{} = again] =
               Enum.filter(
                 runs(work_item),
                 &(&1.state == :waiting and &1.list_entry_id == @fix_b)
               )

      again_registered = claim_listing!(scope, again)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(again)
      :ok = verdict!(again, "passed")
      assert report(again, 1) == :end
      exited!(again, Repo.reload!(again_registered))
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == []

      # Build's run is claimed after it.
      assert WritePlace.take(build) == :ok
      claim_listing!(scope, build)
      assert {:session, %{workflow: "implement-changes"}} = before_first(build)
    end

    test "a then moves a process onto the stage whose session is running: that run ends at " <>
           "its next request, and the stage gets one new run",
         %{scope: scope} do
      then = %{"then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}}

      analyze =
        side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", %{"member" => true}, then)

      ctx = at_build_v2!(scope, [analyze])
      %{run: run, work_item: work_item} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @build)

      {analyze, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "triage-review"}} = before_first(analyze)
      :ok = verdict!(analyze, "changes-requested")
      assert report(analyze, 1) == :end
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

      assert [%DispatchRun{stage_id: @build} = next] =
               Enum.filter(runs(work_item), &(&1.state == :waiting and is_nil(&1.list_entry_id)))

      assert next.id != run.id
      :ok = verdict!(run, "passed")
      assert report(run, 1) == {:error, :run_ended}
    end

    test "a join of a then start past the chain limit asks, and Continue joins the run", %{
      scope: scope
    } do
      triage = "pr_5v8k2m4n6p"
      to_fix = %{"then" => %{"passed" => %{"process" => @fix_a, "stage" => @fix_a_stage}}}
      to_resolve = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}
      member = %{"member" => true}

      ctx =
        at_build_v2!(
          scope,
          [
            side(triage, "st_5v8k2m4n6p", "Triage", "triage-review", member, to_fix),
            side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", member, to_resolve),
            side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", member)
          ],
          %{"chain_limit" => 1}
        )

      %{work_item: work_item} = ctx

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_b, expect_stage: @build)

      resolve = newest_run(work_item)

      # Triage passed starts Fix checks, the first start in a row.
      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), triage, expect_stage: @build)

      {first, first_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "triage-review"}} = before_first(first)
      :ok = verdict!(first, "passed")
      assert report(first, 1) == :end
      exited!(first, Repo.reload!(first_registered))
      assert [%{chain: 1}] = process_rows(work_item, @fix_a)

      {fix, _registered} = side_run!(scope, ctx)
      assert %DispatchRun{list_entry_id: @fix_a} = fix
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      assert [%Escalation{points: [point]}] = escalations(work_item)
      assert point["text"] == "Fix checks started 1 run in a row."
      refute Map.has_key?(point, "move")

      # Continue opens the start, which joins the run of Resolve conflicts that waits.
      run_again!(scope, %{work_item: work_item})
      assert [@fix_b, @fix_b] = Apiary.Facts.MemberStart.open_entries(work_item.id)

      assert [%DispatchRun{id: id}] =
               Enum.filter(runs(work_item), &(&1.list_entry_id == @fix_b))

      assert id == resolve.id
    end

    test "a then moves a process whose run is in a session: that run ends at its next " <>
           "request, and the stage gets one new run",
         %{scope: scope} do
      then = %{"then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}}

      analyze =
        side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", %{"member" => true}, then)

      ctx = at_build_v2!(scope, [analyze])
      %{run: run, work_item: work_item} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      assert {:ok, %WorkItem{stage_id: @verify}} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @build)

      verify = newest_run(work_item)
      claim_listing!(scope, verify)
      assert {:session, %{workflow: "verify-a-ticket"}} = before_first(verify)

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @fix_a, expect_stage: @verify)

      {analyze, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "triage-review"}} = before_first(analyze)
      :ok = verdict!(analyze, "changes-requested")
      assert report(analyze, 1) == :end
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

      assert [%DispatchRun{stage_id: @build}] =
               Enum.filter(
                 runs(work_item),
                 &(&1.state == :waiting and is_nil(&1.list_entry_id))
               )

      # Verify's run, which the stage no longer runs, ends at its next request.
      :ok = verdict!(verify, "passed")
      assert report(verify, 1) == {:error, :run_ended}
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
    end

    test "a chain of starts and a move by then reaches the chain question", %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      to_resolve = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}
      to_build = %{"then" => %{"passed" => %{"process" => @deliver, "stage" => @build}}}

      ctx =
        at_build_v2!(
          scope,
          [
            side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, to_resolve),
            side(
              @fix_b,
              @fix_b_stage,
              "Resolve conflicts",
              "resolve-conflicts",
              %{"member" => true},
              to_build
            )
          ],
          %{"chain_limit" => 1}
        )

      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert [%{chain: 1}] = process_rows(work_item, @fix_b)

      {resolve, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end

      # Its move of Deliver would be the second in a row: the work item asks.
      assert [%Escalation{points: [point]}] = escalations(work_item)
      assert point["text"] == "Resolve conflicts started 1 run in a row."
      assert point["move"] == @build
      assert %WorkItem{stage_id: @build} = reload(work_item)
      waiting = fn -> Enum.filter(runs(work_item), &(&1.state == :waiting)) end
      assert waiting.() == []

      # Continue makes the move, its count back at 0, with one new run of Build.
      run_again!(scope, %{work_item: work_item})
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting.()
      assert [%{chain: 0, ended_at: nil}] = process_rows(work_item, @deliver)
      assert %DispatchRun{returned_to: @build} = Repo.reload!(resolve)

      # Build's run from before the move ends at its next request.
      assert before_first(ctx.run) == {:error, :run_ended}
    end

    test "the chain question asks Continue, and its answer starts the process from 0", %{
      scope: scope
    } do
      event = %{"event" => "change.checks_failed"}
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}

      ctx =
        at_build_v2!(
          scope,
          [
            side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event, then),
            side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
              "member" => true
            })
          ],
          %{"chain_limit" => 1}
        )

      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {run, _registered} = side_run!(scope, ctx)

      # Fix checks' start was a result's already: the then of Fix checks is past the limit.
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)

      Repo.update_all(
        from(p in Apiary.WorkItems.WorkItemProcess,
          where: p.work_item_id == ^work_item.id and p.process_id == @fix_a
        ),
        set: [chain: 1]
      )

      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      assert process_rows(work_item, @fix_b) == []

      assert [%Escalation{points: [point]}] = escalations(work_item)
      assert point["text"] == "Fix checks started 1 run in a row."
      assert point["side_workflow"] == @fix_b
      assert point["chain"] == %{"run" => run.run_id, "process" => @fix_a}
      assert Stages.status(reload(work_item)).escalation.chain

      # Continue starts Resolve conflicts, its count back at 0, in the stage's next run.
      run_again!(scope, %{work_item: work_item})
      assert [%{chain: 0, ended_at: nil}] = process_rows(work_item, @fix_b)
      assert Apiary.Facts.MemberStart.open_entries(work_item.id) == [@fix_b]

      start =
        Repo.one!(
          from f in Apiary.Facts.Fact,
            where: f.work_item_id == ^work_item.id and f.kind == "process.start"
        )

      assert start.started_by == %{"run" => run.run_id, "process" => @fix_a}
      next = newest_run(work_item)
      assert next.id != run.id
      claim_listing!(scope, next)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(next)
    end

    test "only a process with a member start is in the menu, and start_entry is the stage picker",
         %{scope: scope} do
      picker =
        side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", %{"feedback" => "new"})

      member =
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{"member" => true})

      ctx = at_build_v2!(scope, [picker, member])

      assert [%{id: @fix_b, name: "Resolve conflicts"}] =
               Stages.member_starts(reload(ctx.work_item))

      assert {:error, :no_entry} =
               Stages.member_start(scope, reload(ctx.work_item), @fix_a, expect_stage: @build)

      version = Processes.current(scope.workspace)

      picked =
        put_in(version.document, ["processes", Access.at(0), "start_stage"], %{
          "picked_by" => @fix_a,
          "from" => [@build],
          "default" => @build
        })

      assert {:ok, _version} = Processes.save(scope, scope.workspace, picked)
      assert %{"id" => @fix_a} = Stages.start_entry(scope.workspace)
      assert Stages.start_stages(Processes.current(scope.workspace)) == [@build]
    end

    test "the menu offers no process while a member's cancel of the run winds down",
         %{scope: scope} do
      member =
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{"member" => true})

      ctx = at_build_v2!(scope, [member])
      assert [%{id: @fix_b, open: nil}] = Stages.member_starts(reload(ctx.work_item))

      running =
        ctx.registered
        |> Repo.reload!()
        |> Ecto.Changeset.change(state: "running")
        |> Repo.update!()

      assert {:ok, _run} = Apiary.Runs.cancel(scope, running)
      assert Stages.member_starts(reload(ctx.work_item)) == []
    end

    test "the menu offers no process while a person is asked, nor once the work item ends",
         %{scope: scope} do
      member =
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{"member" => true})

      ctx = at_build_v2!(scope, [member])
      assert [%{id: @fix_b, open: nil}] = Stages.member_starts(reload(ctx.work_item))

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :escalated)
      assert Stages.member_starts(reload(ctx.work_item)) == []

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :running)
      assert [%{id: @fix_b, open: nil}] = Stages.member_starts(reload(ctx.work_item))

      {:ok, closed} = WorkItems.close(scope, reload(ctx.work_item))
      assert Stages.member_starts(closed) == []
    end

    test "feedback starts a process once its stage is reached; a member starts one that allows",
         %{scope: scope} do
      reached = %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
      not_yet = %{"stage_reached" => %{"process" => @deliver, "stage" => @verify}}
      feedback = %{"feedback" => "new"}

      ctx =
        at_build_v2!(scope, [
          side(
            @fix_a,
            @fix_a_stage,
            "Analyze feedback",
            "triage-review",
            Map.put(feedback, "when", reached)
          ),
          side(
            @fix_b,
            @fix_b_stage,
            "Later feedback",
            "review-changes",
            Map.put(feedback, "when", not_yet)
          ),
          side("pr_mk63qn1fdz", "st_0000000a01", "Resolve conflicts", "resolve-conflicts", %{
            "member" => true
          })
        ])

      ids = Enum.map(Stages.entries_in_force(scope.workspace, reload(ctx.work_item)), & &1["id"])
      assert @fix_a in ids
      refute @fix_b in ids
      assert "pr_mk63qn1fdz" in ids

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(ctx.work_item), "pr_mk63qn1fdz",
                 expect_stage: @build
               )

      # The start gets a run of its own; Build's run runs Build alone.
      assert Apiary.Facts.MemberStart.open_entries(ctx.work_item.id) == ["pr_mk63qn1fdz"]

      assert {resolve, _registered} = side_run!(scope, ctx)
      assert %DispatchRun{list_entry_id: "pr_mk63qn1fdz", trigger: :member} = resolve
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve)
    end

    test "an event starts nothing on a work item that is not taken in", %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      {:ok, _closed} = WorkItems.close(scope, reload(ctx.work_item))
      runs = Enum.map(runs(ctx.work_item), & &1.id)
      fact = fact!(ctx.change_request, "change.checks_failed")

      Repo.transact(fn ->
        {:ok,
         Apiary.Facts.Starter.opened(
           ctx.work_item.id,
           ctx.change_request.id,
           {fact.kind, fact.key}
         )}
      end)

      assert Enum.map(runs(ctx.work_item), & &1.id) == runs
      assert process_rows(ctx.work_item, @fix_a) == []
    end

    test "a session that stops asks a person on its process's row, which stays live",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      taken_in = Repo.get!(WorkItem, ctx.work_item.id).taken_in_work_item_process_id
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      assert [%{ended_at: nil}] = process_rows(ctx.work_item, @fix_a)

      # The stop asks on the row of Fix checks; Build's run goes on apart.
      assert report(fix, 1, "failed") == :end
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)

      assert [%{id: row, stage_id: @fix_a_stage, stage_state: :escalated, ended_at: nil}] =
               process_rows(ctx.work_item, @fix_a)

      assert [%Escalation{cause: :run_stopped, stage_id: @fix_a_stage}] =
               for(
                 %Escalation{work_item_process_id: ^row} = e <- escalations(ctx.work_item),
                 do: e
               )

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
      assert open_escalations(ctx.work_item) == [{@fix_a_stage, row}]
      refute row == taken_in
    end

    test "an event starts nothing on a work item that was never taken in", %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      work_item = work_item_fixture(scope)
      change_request = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      fact = fact!(change_request, "change.checks_failed")

      Repo.transact(fn ->
        {:ok, Apiary.Facts.Starter.opened(work_item.id, change_request.id, {fact.kind, fact.key})}
      end)

      assert runs(work_item) == []
      assert process_rows(work_item, @fix_a) == []
    end

    test "a wait names the process that asks", %{scope: scope} do
      member = %{"member" => true}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", member)])
      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :waiting_answers)
      exited!(ctx.run, Repo.reload!(ctx.registered))

      Repo.insert!(%Escalation{
        public_id: Apiary.PublicId.generate("es"),
        organisation_id: ctx.work_item.organisation_id,
        workspace_id: ctx.work_item.workspace_id,
        work_item_id: ctx.work_item.id,
        stage_id: @build,
        process_version_id: Processes.current(scope.workspace).id,
        round: 1,
        cause: :escalate,
        points: [%{"text" => "Which check?", "action" => "run_again", "side_workflow" => @fix_a}],
        inserted_at: DateTime.utc_now()
      })

      assert Stages.named_wait(reload(ctx.work_item), ctx.change_request.id) ==
               {:process, "Fix checks"}
    end

    @two "pr_0000000b00"
    @two_fix "st_0000000b01"
    @two_review "st_0000000b02"

    # A process of two stages that a failed check starts: Fix checks, with gate none, then
    # Review fix, at a person's gate.
    defp two_stages do
      %{
        "id" => @two,
        "name" => "Fix and review",
        "start" => %{"event" => "change.checks_failed"},
        "stages" => [
          stage(@two_fix, "Fix checks", workflows(["fix-checks"]), %{
            "gate" => %{"kind" => "none"}
          }),
          stage(@two_review, "Review fix", workflows(["review-changes"]))
        ]
      }
    end

    # The work item of `at_build_v2!/3` with the process of `two_stages/0`, whose Build
    # asked a person and whose run ended, then a failed check that starts the process in a
    # run of its own: that run, claimed, at its first session, which runs Fix checks.
    defp two_stages_started!(scope) do
      ctx = at_build_v2!(scope, [two_stages()])
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "escalate")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(ctx.work_item)

      fact = fact!(ctx.change_request, "change.checks_failed")

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok,
           Apiary.Facts.Starter.opened(
             ctx.work_item.id,
             ctx.change_request.id,
             {fact.kind, fact.key}
           )}
        end)

      side = newest_run(ctx.work_item)
      assert side.list_entry_id == @two
      registered = claim_listing!(scope, side)
      assert {:session, %{workflow: "fix-checks"}} = before_first(side)
      Map.merge(ctx, %{side: side, side_registered: registered})
    end

    # The open escalations of the work item, each `{stage, process row}`.
    defp open_escalations(work_item) do
      for %Escalation{resolved_at: nil} = e <- escalations(work_item),
          do: {e.stage_id, e.work_item_process_id}
    end

    test "another process of two stages runs on its row to its gate, while Build asks apart",
         %{scope: scope} do
      ctx = two_stages_started!(scope)
      %{work_item: work_item, side: side} = ctx
      taken_in = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id

      assert [%{stage_id: @two_fix, stage_state: :running, ended_at: nil} = row] =
               process_rows(work_item, @two)

      # Fix checks passes its gate none, and Review fix runs in a run of the row.
      :ok = verdict!(side, "passed")
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(ctx.side_registered))
      assert [%{stage_id: @two_review, stage_state: :running}] = process_rows(work_item, @two)
      review = newest_run(work_item)
      assert %{stage_id: @two_review, work_item_process_id: row_id} = review
      assert row_id == row.id

      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)

      assert [%{stage_id: @two_review, stage_state: :at_gate, ended_at: nil}] =
               process_rows(work_item, @two)

      # Build stays where it was, with its question open beside the gate.
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert open_escalations(work_item) == [{@build, taken_in}]
    end

    test "Approve at another process's gate moves only its row, and a question resolves alone",
         %{scope: scope} do
      ctx = two_stages_started!(scope)
      %{work_item: work_item, side: side} = ctx
      taken_in = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id

      # The session of Fix checks escalates on its row: both rows ask at once.
      :ok = verdict!(side, "escalate")
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(ctx.side_registered))
      [row] = process_rows(work_item, @two)
      assert %{stage_id: @two_fix, stage_state: :escalated} = row

      assert Enum.sort(open_escalations(work_item)) ==
               Enum.sort([{@build, taken_in}, {@two_fix, row.id}])

      # Run another round answers the side question and runs Fix checks again on the row.
      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
                 expect_stage: @two_fix
               )

      assert open_escalations(work_item) == [{@build, taken_in}]
      assert %{stage_id: @two_fix, work_item_process_id: row_id} = newest_run(work_item)
      assert row_id == row.id

      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)
      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)
      assert [%{stage_id: @two_review, stage_state: :at_gate}] = process_rows(work_item, @two)

      # Request changes runs Review fix again on the row.
      assert {:ok, _work_item} =
               Stages.request_changes(scope, reload(work_item), "Name the check.", nil,
                 expect_stage: @two_review
               )

      assert [%{stage_id: @two_review, stage_state: :running}] = process_rows(work_item, @two)
      assert %{stage_id: @two_review, work_item_process_id: ^row_id} = newest_run(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert open_escalations(work_item) == [{@build, taken_in}]
      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)
      assert [%{stage_id: @two_review, stage_state: :at_gate}] = process_rows(work_item, @two)

      assert {:error, :stage_changed} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @verify)

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @two_review)

      assert [%{stage_state: :done, ended_at: %DateTime{}}] = process_rows(work_item, @two)
      assert approvals(work_item, @two_review) == 1
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert open_escalations(work_item) == [{@build, taken_in}]
    end

    test "each run of a process that failed checks start gets them, and no run of Build", %{
      scope: scope
    } do
      ctx = two_stages_started!(scope)
      %{work_item: work_item, side: side} = ctx
      checks = [%{"name" => "test", "log" => "1 of 212 tests failed"}]

      Repo.update_all(from(f in Apiary.Facts.Fact, where: f.work_item_id == ^work_item.id),
        set: [failed_checks: checks]
      )

      given = fn run ->
        facts = Apiary.Facts.Reader.open(reload(work_item), run: run)
        [note] = ApiaryWeb.Contract.RunApi.Wire.event_notes(facts, run)
        %{"event" => event} = note |> Jason.encode!() |> Jason.decode!()
        assert event["kind"] == "change.checks_failed"
        event["failed_checks"]
      end

      assert given.(side) == checks
      assert given.(ctx.run) == nil

      # The run asks a person, and Run another round queues the next run of Fix checks.
      :ok = verdict!(side, "escalate")
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(ctx.side_registered))

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
                 expect_stage: @two_fix
               )

      again = newest_run(work_item)
      assert %{stage_id: @two_fix, list_entry_id: nil} = again
      assert given.(again) == checks

      # So does the run of the process's next stage.
      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)
      review = newest_run(work_item)
      assert %{stage_id: @two_review, list_entry_id: nil} = review
      assert given.(review) == checks
    end

    test "the gate lists the changes of another process's runs, at its stages too",
         %{scope: scope} do
      ctx = at_build_v2!(scope, [two_stages()])
      %{work_item: work_item, run: run} = ctx
      delivers!(work_item)
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      mark = DateTime.utc_now()

      # A failed check starts the process: its start's run makes one change at Build, and
      # the run of its row at Review fix makes another.
      fact = fact!(ctx.change_request, "change.checks_failed")

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok,
           Apiary.Facts.Starter.opened(work_item.id, ctx.change_request.id, {fact.kind, fact.key})}
        end)

      side = newest_run(work_item)
      registered = claim_listing!(scope, side)
      assert {:session, %{workflow: "fix-checks"}} = before_first(side)
      :ok = verdict!(side, "passed")

      fixed =
        made!(Apiary.DeliveryFixtures.artifact_fixture(work_item, "pull-request", "fix"), 1, side)

      assert report(side, 1) == :end
      exited!(side, Repo.reload!(registered))

      review = newest_run(work_item)
      assert %{stage_id: @two_review, work_item_process_id: row_id} = review
      assert is_binary(row_id)
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      :ok = verdict!(review, "passed")

      reviewed =
        made!(
          Apiary.DeliveryFixtures.artifact_fixture(work_item, "pull-request", "main"),
          1,
          review
        )

      assert report(review, 1) == :end
      exited!(review, Repo.reload!(registered))

      assert [%{stage_id: @two_review, stage_state: :at_gate}] = process_rows(work_item, @two)
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      artifacts = Stages.Artifacts.list(work_item)
      changes = Stages.changes_since(work_item, artifacts, mark, Processes.version_for(work_item))

      assert Enum.map(changes.runs, & &1.version) == [fixed.public_id, reviewed.public_id]

      # The card says what each run did, by the start of its process.
      assert %{changes: [%{cause: :checks_failed}, %{cause: :checks_failed}]} =
               ApiaryWeb.WorkItemLive.GateChanges.since(changes, [], nil)
    end

    test "another process's run moves it to its next stage while Build goes on",
         %{scope: scope} do
      ctx = at_build_v2!(scope, [two_stages()])
      %{work_item: work_item, run: run} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, _registered} = side_run!(scope, ctx)

      # The process's run runs Fix checks; Build's run runs its own workflow; the row's run
      # of Review fix waits apart.
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end

      assert [%{stage_id: @two_review, stage_state: :running} = row] =
               process_rows(work_item, @two)

      assert %{stage_id: @two_review, work_item_process_id: row_id} =
               review = newest_run(work_item)

      assert row_id == row.id
      assert review.id != run.id
      assert %{state: state} = Repo.reload!(run)
      assert state != :ended

      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      assert [%{stage_id: @two_review, stage_state: :running}] = process_rows(work_item, @two)
      assert %{state: :waiting} = Repo.reload!(review)
    end

    test "another process's run at its next stage runs in the target of its start", %{
      scope: scope
    } do
      ctx = at_build_v2!(scope, [two_stages()])
      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)

      # The start runs in a target other than the work item's first.
      web = web_target(work_item)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^fix.id), set: [target_id: web])

      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      assert %{stage_id: @two_review, target_id: ^web} = newest_run(work_item)
    end

    # The stopped row `id` waits for a person at its round limit in place of its stop.
    defp at_round_limit!(id) do
      {1, _rows} =
        Repo.update_all(
          from(e in Escalation, where: e.work_item_process_id == ^id and is_nil(e.resolved_at)),
          set: [cause: :round_limit]
        )
    end

    test "a start of a process whose row goes on waits, and runs once an approval ends the row",
         %{scope: scope} do
      ctx = two_stages_started!(scope)
      %{work_item: work_item, side: side} = ctx
      taken_in = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id

      # The stopped session asks on the row, which stays at Fix checks.
      assert report(side, 1, "failed") == :end
      exited!(side, Repo.reload!(ctx.side_registered))

      assert [%{id: row, stage_id: @two_fix, stage_state: :escalated}] =
               process_rows(work_item, @two)

      assert Enum.sort(open_escalations(work_item)) ==
               Enum.sort([{@build, taken_in}, {@two_fix, row}])

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)

      at_round_limit!(row)

      # A new failed check starts nothing while the row goes on.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      assert newest_run(work_item).id == side.id

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
                 expect_stage: @two_fix
               )

      end_run!(work_item, fn run, _registered -> verdict!(run, "passed") end)
      assert [%{stage_id: @two_review, stage_state: :at_gate}] = process_rows(work_item, @two)
      review = newest_run(work_item)

      # The approval ends the row, and the start that waited runs.
      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @two_review)

      assert %DispatchRun{list_entry_id: @two, stage_id: @build} = next = newest_run(work_item)
      assert next.attempt > review.attempt
      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @two)
      assert open_escalations(work_item) == [{@build, taken_in}]
    end

    defp failed_check(key),
      do: Repo.get_by!(Apiary.Facts.Fact, kind: "change.checks_failed", key: key)

    test "a start of a process whose row waits for a person is read by the run the answer queues",
         %{scope: scope} do
      ctx = two_stages_started!(scope)
      %{work_item: work_item, side: side} = ctx
      assert report(side, 1, "failed") == :end
      exited!(side, Repo.reload!(ctx.side_registered))

      assert [%{id: row, stage_id: @two_fix, stage_state: :escalated}] =
               process_rows(work_item, @two)

      at_round_limit!(row)

      # A new failed check starts nothing while the row waits for the person.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      assert newest_run(work_item).id == side.id

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
                 expect_stage: @two_fix
               )

      # The answer queues the row's run at Review fix, whose session reads the start.
      review = newest_run(work_item)
      assert %DispatchRun{stage_id: @two_review, list_entry_id: nil} = review
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      :ok = verdict!(review, "passed")
      assert report(review, 1) == :end
      exited!(review, Repo.reload!(registered))
      assert failed_check("1b2c3d4e5f6a").handled_at

      # Once the approval ends the row, nothing runs it again.
      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @two_review)

      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @two)
      assert newest_run(work_item).id == review.id
    end

    test "a start of a process whose row has a run at a later stage joins it at its next session",
         %{scope: scope} do
      review =
        stage(@two_review, "Review fix", workflows(["review-changes", "verify-a-ticket"]), %{
          "shared_run" => true
        })

      process = Map.put(two_stages(), "stages", [hd(two_stages()["stages"]), review])
      ctx = at_build_v2!(scope, [process])
      %{work_item: work_item} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))

      review = newest_run(work_item)
      assert %DispatchRun{stage_id: @two_review, list_entry_id: nil} = review
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)

      # A failed check in the session queues no run; the session after it reads it.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      assert newest_run(work_item).id == review.id
      :ok = verdict!(review, "passed")
      assert {:session, %{workflow: "verify-a-ticket"}} = report(review, 1)
      refute failed_check("1b2c3d4e5f6a").handled_at
      :ok = verdict!(review, "passed")
      assert report(review, 2) == :end
      exited!(review, Repo.reload!(registered))
      assert failed_check("1b2c3d4e5f6a").handled_at
      assert newest_run(work_item).id == review.id
    end

    test "a start of a process whose row is at its gate waits, then the next stage's run reads it",
         %{scope: scope} do
      fix = stage(@two_fix, "Fix checks", workflows(["fix-checks"]))
      process = Map.put(two_stages(), "stages", [fix, List.last(two_stages()["stages"])])
      ctx = at_build_v2!(scope, [process])
      %{work_item: work_item} = ctx

      # Build asks a person, and its run, which writes the place, ends.
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "escalate")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert [%{stage_id: @two_fix, stage_state: :at_gate}] = process_rows(work_item, @two)

      # A failed check at the gate starts nothing.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      assert newest_run(work_item).id == fix.id

      # The approval queues Review fix's run, whose first session reads it; no run of the
      # process's start comes after.
      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @two_fix)

      review = newest_run(work_item)
      assert %DispatchRun{stage_id: @two_review, list_entry_id: nil} = review
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      :ok = verdict!(review, "passed")
      assert report(review, 1) == :end
      exited!(review, Repo.reload!(registered))
      assert failed_check("1b2c3d4e5f6a").handled_at

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(work_item), nil, expect_stage: @two_review)

      assert newest_run(work_item).id == review.id
    end

    # The newest run of the work item of `ctx`, a run that a start of a process queued,
    # claimed: `{run, registered}`.
    defp side_run!(scope, ctx) do
      run = newest_run(ctx.work_item)
      assert run.id != ctx.run.id and is_binary(run.list_entry_id)
      {run, claim_listing!(scope, run)}
    end

    # The runs of the starts of the process `process_id`.
    defp started(work_item, process_id),
      do: Enum.filter(runs(work_item), &(&1.list_entry_id == process_id))

    # A failed check opened on the change request of `ctx`, with the key `key`, as an
    # adapter's event opens it.
    defp checks_failed!(ctx, key) do
      fact = fact!(ctx.change_request, "change.checks_failed", key)

      Repo.transact(fn ->
        {:ok,
         Apiary.Facts.Starter.opened(
           ctx.work_item.id,
           ctx.change_request.id,
           {fact.kind, fact.key}
         )}
      end)
    end

    # `two_stages_started!/1` with Fix checks passed: the row at Review fix, whose run
    # waits.
    defp at_review!(scope) do
      ctx = two_stages_started!(scope)
      :ok = verdict!(ctx.side, "passed")
      assert report(ctx.side, 1) == :end
      exited!(ctx.side, Repo.reload!(ctx.side_registered))
      [row] = process_rows(ctx.work_item, @two)
      review = newest_run(ctx.work_item)
      assert %DispatchRun{stage_id: @two_review, state: :waiting} = review
      assert review.work_item_process_id == row.id
      Map.merge(ctx, %{row: row, review: review})
    end

    test "a member's start of a process of two stages runs its first stage, then its row's run",
         %{scope: scope} do
      member = Map.put(two_stages(), "start", %{"member" => true})
      ctx = at_build_v2!(scope, [member])
      %{work_item: work_item, run: run} = ctx

      assert {:ok, _work_item} =
               Stages.member_start(scope, reload(work_item), @two, expect_stage: @build)

      {fix, _registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end

      assert [%{id: row, stage_id: @two_review, stage_state: :running}] =
               process_rows(work_item, @two)

      assert %DispatchRun{stage_id: @two_review, work_item_process_id: ^row} =
               newest_run(work_item)

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
    end

    test "a run of a side row back from its claim waits on while its row stays at its stage",
         %{scope: scope} do
      %{review: review} = at_review!(scope)
      claim_listing!(scope, review)
      Repo.update_all(from(r in DispatchRun, where: r.id == ^review.id), set: [state: :waiting])

      # As a lapse or a release ends a run whose work item left its stage.
      assert {:ok, []} =
               Repo.transact(fn ->
                 {:ok, Apiary.Dispatches.end_left([review.id], DateTime.utc_now())}
               end)

      assert %DispatchRun{state: :waiting} = Repo.reload!(review)

      # Once its row ended, it ends.
      now = DateTime.utc_now()

      Repo.update_all(
        from(p in Apiary.WorkItems.WorkItemProcess, where: p.id == ^review.work_item_process_id),
        set: [stage_state: :done, ended_at: now]
      )

      assert {:ok, [id]} =
               Repo.transact(fn -> {:ok, Apiary.Dispatches.end_left([review.id], now)} end)

      assert id == review.id
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(review)
    end

    test "a paused run of a side row continues on its row", %{scope: scope} do
      %{review: review, row: row} = at_review!(scope)
      claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)

      {:ok, continuation} =
        Repo.transact(fn ->
          review
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert continuation.continues_id == review.id
      assert continuation.work_item_process_id == row.id
      assert continuation.stage_id == @two_review
      assert continuation.attempt > review.attempt
    end

    test "a new process version renews the waiting run of a side row", %{scope: scope} do
      %{review: review} = at_review!(scope)
      document = Processes.current(scope.workspace).document

      renamed =
        update_in(document["processes"], fn processes ->
          Enum.map(
            processes,
            &if(&1["id"] == @two, do: %{&1 | "name" => "Fix and check"}, else: &1)
          )
        end)

      assert {:ok, version} = Processes.save(scope, scope.workspace, renamed)
      assert %DispatchRun{state: :waiting, process_version_id: id} = Repo.reload!(review)
      assert id == version.id
    end

    test "an answer to a side row's questions runs that row's next round", %{scope: scope} do
      %{work_item: work_item, review: review, row: row} = at_review!(scope)
      taken_in = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      push_output!(review, registered, questions_result(["Which check failed?"]))
      assert report(review, 1) == :end
      exited!(review, Repo.reload!(registered))
      assert [%{stage_state: :waiting_answers}] = process_rows(work_item, @two)

      assert {:ok, _work_item} =
               WorkItems.answer(
                 scope,
                 reload(work_item),
                 review.attempt,
                 %{"1" => "The unit tests."},
                 expect_stage: @two_review
               )

      assert [%{stage_id: @two_review, stage_state: :running}] = process_rows(work_item, @two)
      next = newest_run(work_item)
      assert %DispatchRun{stage_id: @two_review} = next
      assert next.work_item_process_id == row.id
      assert next.attempt > review.attempt
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert open_escalations(work_item) == [{@build, taken_in}]
    end

    test "the questions of a process's first session ask on its row, and an answer there runs it again",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)

      # Fix checks runs in a run of its own, and asks.
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      push_output!(fix, Repo.reload!(fix_registered), questions_result(["Which check failed?"]))
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))

      assert [%{id: row, stage_state: :waiting_answers, asked: ["q1"]}] =
               process_rows(work_item, @fix_a)

      # An answer at the row while Build's run goes on queues the row's next run.
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)

      assert {:ok, _work_item} =
               WorkItems.answer(
                 scope,
                 reload(work_item),
                 fix.attempt,
                 %{"1" => "The unit tests."},
                 expect_stage: @fix_a_stage
               )

      assert [%{stage_state: :running}] = process_rows(work_item, @fix_a)
      next = newest_run(work_item)
      assert %DispatchRun{stage_id: @fix_a_stage, state: :waiting} = next
      assert next.work_item_process_id == row

      # Build ends at its gate, and asks nothing.
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      assert %DispatchRun{state: :waiting} = Repo.reload!(next)
    end

    test "a comment whose run asked a question takes no act until a member answers it", %{
      scope: scope
    } do
      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      ctx = at_build_v2!(scope, [sort])
      %{work_item: work_item, run: run} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_state: :at_gate} = reload(work_item)

      asked = comment!(ctx.change_request, "Round the tax too.", "c1")
      ctx = round_run!(scope, ctx)
      assert {:session, %{workflow: "triage-review"}} = before_first(ctx.run)
      late = comment!(ctx.change_request, "And the discount.", "c2")
      registered = Repo.reload!(ctx.registered)
      push_output!(ctx.run, registered, questions_result(["Which basket?"]))
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      # Its question waits on the process's row, Build at its gate.
      assert [%{stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)
      assert %WorkItem{stage_state: :at_gate} = work_item = reload(work_item)
      assert asked.id in Stages.asked_comments(work_item)
      refute late.id in Stages.asked_comments(work_item)
      assert round_on(scope, work_item, asked) == {:error, :waits_for_person}
      assert Repo.reload!(asked).acted_at == nil

      conn = Phoenix.ConnTest.build_conn() |> ApiaryWeb.ConnCase.log_in_user(scope.user)

      path =
        "/#{Phoenix.Param.to_param(scope.organisation)}/" <>
          "#{Phoenix.Param.to_param(scope.workspace)}/work/#{work_item.number}/thread"

      {:ok, view, _html} = Phoenix.LiveViewTest.live(conn, path)
      button = fn fact -> "#work-item-thread-oc-#{fact.id}-round" end
      refute Phoenix.LiveViewTest.has_element?(view, button.(asked) <> ":not([disabled])")
      assert Phoenix.LiveViewTest.has_element?(view, button.(late) <> ":not([disabled])")

      assert Phoenix.LiveViewTest.has_element?(
               view,
               "#work-item-thread-oc-#{asked.id}-line",
               "You can run Build again when the questions are answered."
             )

      assert {:ok, _work_item} =
               WorkItems.answer(scope, work_item, ctx.run.attempt, %{"1" => "The first."},
                 expect_stage: @fix_a_stage
               )

      assert Stages.asked_comments(reload(work_item)) == []
    end

    test "a comment that a member clicked during the feedback process's session stays unhandled once a member accepts its escalation",
         %{scope: scope} do
      event = %{"event" => "change.conflicted"}
      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      conflicts = side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", event)
      ctx = at_build_v2!(scope, [sort, conflicts])
      %{work_item: work_item, run: run} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      ctx = round_run!(scope, ctx)
      first = ctx.run
      assert {:session, %{workflow: "triage-review"}} = before_first(first)
      late = comment!(ctx.change_request, "And the discount.", "c2")
      assert {:ok, _work_item} = round_on(scope, work_item, late)
      assert newest_run(work_item).id == first.id
      :ok = verdict!(first, "escalate")
      assert report(first, 1) == :end
      exited!(first, Repo.reload!(ctx.registered))
      assert [%{stage_state: :escalated}] = process_rows(work_item, @fix_a)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
                 expect_stage: @fix_a_stage
               )

      # The end of the next run, of another process, starts the run that reads it.
      fact!(ctx.change_request, "change.conflicted")

      Repo.transact(fn ->
        {:ok, Stages.queue_fact_run(reload(work_item), @fix_b)}
      end)

      other = newest_run(work_item)
      assert %DispatchRun{workflow: "resolve-conflicts"} = other
      other_registered = claim_listing!(scope, other)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(other)
      :ok = verdict!(other, "passed")
      assert report(other, 1) == :end
      exited!(other, Repo.reload!(other_registered))
      next = newest_run(work_item)
      assert %DispatchRun{workflow: "triage-review"} = next
      assert next.id not in [first.id, other.id]
    end

    test "the card lists Build's question and another process's, and each answer runs its row",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      registered = Repo.reload!(ctx.registered)
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)

      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      push_output!(fix, Repo.reload!(fix_registered), questions_result(["Which check failed?"]))
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, registered, questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(work_item)

      assert [%{id: row, stage_state: :waiting_answers, asked: ["q1"]}] =
               process_rows(work_item, @fix_a)

      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())

      assert Enum.map(explore.questions, &{&1.number, &1.text}) == [
               {1, "Which check failed?"},
               {2, "Which basket?"}
             ]

      assert {:ok, _work_item} =
               WorkItems.answer(scope, reload(work_item), explore.answer_attempt, %{
                 "1" => "The unit tests.",
                 "2" => "The main one."
               })

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [%{stage_state: :running}] = process_rows(work_item, @fix_a)

      queued =
        for %DispatchRun{state: :waiting} = r <- runs(work_item),
            do: {r.stage_id, r.work_item_process_id}

      assert Enum.sort(queued) == Enum.sort([{@build, nil}, {@fix_a_stage, row}])
    end

    # Sends `answers`, by question text, from the form of the work item's Questions tab, as
    # a person does, and confirms the spend.
    defp send_on_card!(scope, work_item, answers) do
      conn =
        Phoenix.ConnTest.build_conn() |> ApiaryWeb.ConnCase.log_in_user(scope.user)

      path =
        "/#{Phoenix.Param.to_param(scope.organisation)}/" <>
          "#{Phoenix.Param.to_param(scope.workspace)}/work/#{work_item.number}/questions"

      {:ok, view, _html} = Phoenix.LiveViewTest.live(conn, path)
      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())

      given =
        for %{id: id, text: text} <- explore.questions,
            Map.has_key?(answers, text),
            into: %{},
            do: {id, %{"note" => answers[text]}}

      assert map_size(given) == map_size(answers)

      ApiaryWeb.ConnCase.send_feedback(
        view,
        %{"answers" => given},
        "#work-item-questions-open-form"
      )

      ApiaryWeb.ConnCase.confirm_spend(view)
    end

    # The runs of the work item that wait, each `{stage, process row}`.
    defp waiting_rows(work_item) do
      for %DispatchRun{state: :waiting} = r <- runs(work_item),
          do: {r.stage_id, r.work_item_process_id}
    end

    test "the card's form answers Build's question and the one its run asked for a process",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      registered = Repo.reload!(ctx.registered)
      checks_failed!(ctx, "9a8b7c6d5e4f")
      {fix, fix_registered} = side_run!(scope, ctx)

      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      push_output!(fix, Repo.reload!(fix_registered), questions_result(["Which check failed?"]))
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(fix_registered))
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, registered, questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      send_on_card!(scope, work_item, %{
        "Which check failed?" => "The unit tests.",
        "Which basket?" => "The main one."
      })

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [%{stage_state: :running}] = process_rows(work_item, @fix_a)
      assert Enum.sort(waiting_rows(work_item)) == Enum.sort([{@build, nil}, {@fix_a_stage, row}])
    end

    test "the card's form answers Build's question and one a process's run asked at its stage",
         %{scope: scope} do
      ctx = at_build_v2!(scope, [two_stages()])
      %{work_item: work_item, run: run} = ctx

      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, Repo.reload!(ctx.registered), questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      # The process's row reaches Review fix, whose run asks.
      checks_failed!(ctx, "2c3d4e5f6a7b")
      side = newest_run(work_item)
      side_registered = claim_listing!(scope, side)
      assert {:session, %{workflow: "fix-checks"}} = before_first(side)
      :ok = verdict!(side, "passed")
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(side_registered))
      review = newest_run(work_item)
      review_registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      push_output!(review, review_registered, questions_result(["Which check failed?"]))
      assert report(review, 1) == :end
      exited!(review, Repo.reload!(review_registered))

      assert [%{id: row, stage_id: @two_review, stage_state: :waiting_answers}] =
               process_rows(work_item, @two)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(work_item)

      send_on_card!(scope, work_item, %{
        "Which basket?" => "The main one.",
        "Which check failed?" => "The unit tests."
      })

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert [%{stage_id: @two_review, stage_state: :running}] = process_rows(work_item, @two)
      assert Enum.sort(waiting_rows(work_item)) == Enum.sort([{@build, nil}, {@two_review, row}])
    end

    # A work item at Release, the last stage of Deliver, which runs no workflow and waits at
    # its gate, with the processes `more` besides; `ctx.at` is its stage.
    defp at_release!(scope, more, release \\ stage(@verify, "Release", [])) do
      ctx = at_build_v2!(scope, more, %{}, release)
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      assert {:ok, _work_item} =
               Stages.approve(scope, reload(ctx.work_item), nil, expect_stage: @build)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(ctx.work_item)
      ctx
    end

    # The page of the work item on its tab `tab`, the one it opens on when left out.
    defp on_tab!(scope, work_item, tab \\ nil) do
      conn = ApiaryWeb.ConnCase.log_in_user(Phoenix.ConnTest.build_conn(), scope.user)

      path =
        "/#{Phoenix.Param.to_param(scope.organisation)}/" <>
          "#{Phoenix.Param.to_param(scope.workspace)}/work/#{work_item.number}#{tab && "/" <> tab}"

      {:ok, view, _html} = Phoenix.LiveViewTest.live(conn, path)
      view
    end

    # The newest run, of another process, asks `questions` in its session of `workflow` and
    # ends.
    defp asks!(scope, ctx, workflow, questions) do
      {run, registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: ^workflow}} = before_first(run)
      push_output!(run, Repo.reload!(registered), questions_result(questions))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      run
    end

    # The requests for changes at the work item's gates.
    defp changes_asked(work_item) do
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :request_changes
      )
    end

    # The answers of the work item, by the text of their question.
    defp answered(work_item) do
      {:ok, {_version, %{"questions" => questions}}} =
        Apiary.Explore.Questions.current(reload(work_item))

      for %{"answer" => %{"note" => text}} = question <- questions,
          into: %{},
          do: {question["question"], text}
    end

    test "at a last stage with no workflow, the questions of a comment's run are answered on " <>
           "the page, and its verdict sends the work item back to Build",
         %{scope: scope} do
      then = %{"then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}}
      reached = %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
      feedback = %{"feedback" => "new", "when" => reached}

      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", feedback, then)
      sort = Map.update!(sort, "stages", fn [one] -> [Map.put(one, "shared_run", true)] end)
      %{work_item: work_item} = ctx = at_release!(scope, [sort])

      # A comment at Release's gate starts the process.
      view = on_tab!(scope, work_item)
      ApiaryWeb.ConnCase.send_feedback(view, %{"comment" => "Round the total up."})
      ApiaryWeb.ConnCase.confirm_spend(view)
      first = asks!(scope, ctx, "triage-review", ["Which basket?", "Which sale?"])
      assert %DispatchRun{list_entry_id: @fix_a} = first

      assert [%{id: row, stage_state: :waiting_answers, asked: ["q1", "q2"]}] =
               process_rows(work_item, @fix_a)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)

      send_on_card!(scope, work_item, %{
        "Which basket?" => "The main one.",
        "Which sale?" => "The spring sale."
      })

      # The workflow starts again on the process's row, with the answers; Release waits on.
      assert answered(work_item) == %{
               "Which basket?" => "The main one.",
               "Which sale?" => "The spring sale."
             }

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)
      assert [%{id: ^row, stage_state: :running}] = process_rows(work_item, @fix_a)
      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      assert %DispatchRun{id: id, work_item_process_id: ^row} = again = newest_run(work_item)
      assert id != first.id
      registered = claim_listing!(scope, again)
      assert {:session, %{workflow: "triage-review"}} = before_first(again)

      # Its verdict sends the work item to Build, whose run waits.
      :ok = verdict!(again, "changes-requested")
      assert report(again, 1) == :end
      exited!(again, Repo.reload!(registered))
      assert [%{ended_at: %DateTime{}}] = process_rows(work_item, @fix_a)
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert waiting_rows(work_item) == [{@build, nil}]

      refute Phoenix.LiveViewTest.has_element?(
               on_tab!(scope, work_item, "stages/#{@build}"),
               "#work-item-feedback-send"
             )
    end

    test "at a gate, another process's question has its form on the stage's tab, and a " <>
           "comment goes with the answer",
         %{scope: scope} do
      checks = %{"event" => "change.checks_failed"}
      sort = side(@fix_b, @fix_b_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      fix = side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", checks)
      %{work_item: work_item, run: run} = ctx = at_build_v2!(scope, [fix, sort])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)

      view = on_tab!(scope, work_item, "stages/#{@build}")
      form = "form[id$='questions-open-form']"
      assert Phoenix.LiveViewTest.has_element?(view, form)

      ApiaryWeb.ConnCase.send_feedback(
        view,
        %{"answers" => %{"q1" => %{"note" => "The unit tests."}}, "comment" => "Round it up."},
        form
      )

      ApiaryWeb.ConnCase.confirm_spend(view)

      # The answer goes to the process that asked, the comment to Build's gate.
      assert answered(work_item) == %{"Which check failed?" => "The unit tests."}
      assert {@fix_a_stage, row} in waiting_rows(work_item)
      assert [%GateDecision{kind: :request_changes}] = changes_asked(work_item)
    end

    # A work item at Release's gate, whose only approver is the scope's person, with a
    # question of Fix checks, a process that an event started.
    defp asked_at_release!(scope) do
      event = %{"event" => "change.checks_failed"}
      checks = side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)
      approvers = %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      release = stage(@verify, "Release", [], %{"gate" => approvers})
      ctx = at_release!(scope, [checks], release)
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      ctx.work_item
    end

    test "at a gate, a member who is no approver answers another process's question", %{
      scope: scope
    } do
      work_item = asked_at_release!(scope)
      %{user: other} = member_fixture(scope)

      send_on_card!(workspace_scope(other, scope.workspace), work_item, %{
        "Which check failed?" => "The unit tests."
      })

      assert answered(work_item) == %{"Which check failed?" => "The unit tests."}
      assert [%{stage_state: :running}] = process_rows(work_item, @fix_a)
    end

    # The card of `view` has the count of the answers and Send, and is the bar of a small
    # window, with the questions folded.
    defp answers_on_card(view) do
      import Phoenix.LiveViewTest
      assert has_element?(view, "#work-item-feedback.q-fb-bar")
      assert has_element?(view, "#work-item-feedback-answered", "0 of 1 answered")
      assert has_element?(view, "#work-item-feedback-send")
      assert has_element?(view, "#work-item-feedback-fold", "Questions")
      assert has_element?(view, "#work-item-feedback-more #work-item-feedback-questions a")
    end

    test "at a last stage with no workflow, the card has the count and Send for another " <>
           "process's question on each tab, and the Questions tab its form",
         %{scope: scope} do
      work_item = asked_at_release!(scope)
      view = on_tab!(scope, work_item, "questions")
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-questions-open-form")
      answers_on_card(view)
      answers_on_card(on_tab!(scope, work_item))
    end

    test "while the stage is escalated, another process's question has its form, the count and " <>
           "Send, and the stage waits on",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "escalate")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)

      view = on_tab!(scope, work_item, "stages/#{@build}")
      assert Phoenix.LiveViewTest.has_element?(view, "form[id$='questions-open-form']")
      answers_on_card(view)
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-needs")

      send_on_card!(scope, work_item, %{"Which check failed?" => "The unit tests."})
      assert [%{stage_state: :running}] = process_rows(work_item, @fix_a)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
    end

    test "at a gate, a member who may not answer sees another process's question as text", %{
      scope: scope
    } do
      work_item = asked_at_release!(scope)
      form = "#work-item-questions-open-form"
      assert Phoenix.LiveViewTest.has_element?(on_tab!(scope, work_item, "questions"), form)

      :ok = Apiary.Edition.put_test_stub(NoAnswerRight)
      view = on_tab!(scope, work_item, "questions")
      assert Phoenix.LiveViewTest.render(view) =~ "Which check failed?"
      refute Phoenix.LiveViewTest.has_element?(view, form)
    end

    test "at a gate, the questions of two processes each go to the row that asked", %{
      scope: scope
    } do
      checks = %{"event" => "change.checks_failed"}
      conflicts = %{"event" => "change.conflicted"}

      %{work_item: work_item} =
        ctx =
        at_release!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", checks),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicts)
        ])

      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      fact!(ctx.change_request, "change.conflicted")
      Repo.transact(fn -> {:ok, Stages.queue_fact_run(reload(work_item), @fix_b)} end)
      asks!(scope, ctx, "resolve-conflicts", ["Which side wins?"])
      assert [%{id: a, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)
      assert [%{id: b, stage_state: :waiting_answers}] = process_rows(work_item, @fix_b)

      send_on_card!(scope, work_item, %{"Which side wins?" => "The change."})
      assert waiting_rows(work_item) == [{@fix_b_stage, b}]
      assert [%{stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      send_on_card!(scope, work_item, %{"Which check failed?" => "The unit tests."})

      assert Enum.sort(waiting_rows(work_item)) ==
               Enum.sort([{@fix_a_stage, a}, {@fix_b_stage, b}])
    end

    # A record of `kind` with the key `key` on the change request of `ctx`, opened as an
    # adapter's event opens it.
    defp opened!(ctx, kind, key) do
      fact = fact!(ctx.change_request, kind, key)

      Repo.transact(fn ->
        {:ok,
         Apiary.Facts.Starter.opened(
           ctx.work_item.id,
           ctx.change_request.id,
           {fact.kind, fact.key}
         )}
      end)

      fact
    end

    # A work item at the gate of Verify, the last stage of Deliver, whose three entries
    # passed, with the processes `more` besides.
    defp at_verify_gate!(scope, more) do
      entries = ~w(verify-a-ticket review-changes implement-changes)
      verify = stage(@verify, "Verify", workflows(entries), %{"shared_run" => true})
      ctx = at_build_v2!(scope, more, %{}, verify)
      assert {:session, _build} = before_first(ctx.run)
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      approve!(scope, ctx, @build)

      run = newest_run(ctx.work_item)
      registered = claim_listing!(scope, run)
      assert {:session, %{workflow: "verify-a-ticket"}} = before_first(run)

      for n <- 1..3 do
        :ok = verdict!(run, "passed")
        report(run, n)
      end

      exited!(run, Repo.reload!(registered))
      ctx = %{ctx | run: run, registered: registered}
      assert_at_gate!(ctx)
      ctx
    end

    defp approve!(scope, ctx, stage_id) do
      assert {:ok, work_item} =
               Stages.approve(scope, reload(ctx.work_item), nil, expect_stage: stage_id)

      work_item
    end

    # Verify is at its gate, with its three entries done, and asks nothing.
    defp assert_at_gate!(%{work_item: work_item}) do
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate, stage_round: 1, stage_entry: 3} =
               reload(work_item)

      assert for({@verify, _row} = open <- open_escalations(work_item), do: open) == []
    end

    defp conflicts_beside,
      do:
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
          "event" => "change.conflicted"
        })

    defp checks_beside,
      do:
        side(@fix_a, @fix_a_stage, "Fix failed checks", "fix-checks", %{
          "event" => "change.checks_failed"
        })

    # The start of a process beside Verify: a record of `kind`, or a member's start for nil.
    defp start_beside!(scope, ctx, nil) do
      {:ok, _work_item} =
        Stages.member_start(scope, reload(ctx.work_item), @fix_a, expect_stage: @verify)
    end

    defp start_beside!(_scope, ctx, kind), do: opened!(ctx, kind, "1a")

    # The newest run, of the process with `workflow`, on the harness shared with every
    # workspace, fails in its first session, whose next request has `more`, and ends.
    defp fails!(scope, ctx, workflow, more, harness \\ :qory) do
      {run, registered} = side_run!(scope, ctx)
      if harness == :qory, do: on_qory!(run)
      assert {:session, %{workflow: ^workflow}} = before_first(run, more)
      escalate!(run, ["It did not work."])
      ended = Map.merge(%{session: 1, state: "succeeded"}, more)
      assert Stages.next_session(run, ended) == :end
      exited!(run, Repo.reload!(registered))
      run
    end

    # The walk of `run` took the Qory harness, shared with every workspace.
    defp on_qory!(run) do
      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            state: :resolved,
            origin: :setting,
            document: %{"extends" => %{"stack" => "software"}}
          ]
        )
    end

    # Verify of `ctx` asks a person `points`, of the run `run_id`, as a run of a process that
    # starts besides at take in asks.
    defp ask_at_verify!(scope, %{work_item: work_item}, points, run_id \\ nil) do
      Repo.insert!(%Escalation{
        public_id: Apiary.PublicId.generate("es"),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        work_item_process_id: reload(work_item).taken_in_work_item_process_id,
        stage_id: @verify,
        process_version_id: Processes.current(scope.workspace).id,
        round: 1,
        cause: :round_limit,
        points: points,
        run_id: run_id,
        inserted_at: DateTime.utc_now()
      })

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :escalated)
    end

    # The rows of a work item whose Verify was asked about a conflict that a stopped run of
    # Resolve conflicts left: Verify escalated at the end of its sequence, the row of
    # Resolve conflicts and an older one of Fix failed checks stopped.
    defp asked_at_verify!(scope) do
      ctx = at_verify_gate!(scope, [checks_beside(), conflicts_beside()])
      opened!(ctx, "change.checks_failed", "1a")
      fails!(scope, ctx, "fix-checks", %{}, :workspace)
      conflict = opened!(ctx, "change.conflicted", "2b")
      resolve = fails!(scope, ctx, "resolve-conflicts", %{}, :workspace)
      %{work_item: work_item} = ctx

      points = Apiary.Stages.Points.list_question(nil, [%{kind: "change.conflicted"}], 0, %{})
      ask_at_verify!(scope, ctx, points, resolve.id)

      assert %WorkItem{stage_state: :escalated, stage_round: 1, stage_entry: 3} =
               reload(work_item)

      for id <- [@fix_a, @fix_b] do
        assert [%{stage_state: :escalated, stage_entry: 0, ended_at: nil}] =
                 process_rows(work_item, id)
      end

      Map.merge(ctx, %{resolve: resolve, conflict: conflict})
    end

    # "Resolve conflicts again" at Verify: Verify is at its gate at once, and the row of
    # Resolve conflicts goes on with a run, claimed.
    defp resolve_again!(scope, ctx) do
      [%{id: row}] = process_rows(ctx.work_item, @fix_b)

      assert Stages.starts_in(reload(ctx.work_item), :another_round) ==
               {:run, "resolve-conflicts", "Verify"}

      run_again!(scope, ctx)
      assert_at_gate!(ctx)
      assert [%{id: ^row, stage_state: :running}] = process_rows(ctx.work_item, @fix_b)
      assert open_escalations(ctx.work_item) |> Enum.map(&elem(&1, 0)) == [@fix_a_stage]
      {run, registered} = side_run!(scope, ctx)
      assert run.list_entry_id == @fix_b and run.id != ctx.resolve.id
      {run, registered}
    end

    for {what, process, kind, workflow, base} <- [
          {"Resolve conflicts, whose conflict stands", :conflicts, "change.conflicted",
           "resolve-conflicts", %{base: "conflicted"}},
          {"Fix failed checks, whose merge stops on a conflict that no process takes", :checks,
           "change.checks_failed", "fix-checks", %{base: "conflicted"}},
          {"a process of a workspace with no repository", :orders, nil, "triage-review", %{}}
        ] do
      test "a failed run of #{what}, stops its row alone: Verify keeps its gate", %{scope: scope} do
        process =
          case unquote(process) do
            :conflicts ->
              conflicts_beside()

            :checks ->
              checks_beside()

            :orders ->
              side(@fix_a, @fix_a_stage, "Check orders", "triage-review", %{"member" => true})
          end

        ctx = at_verify_gate!(scope, [process])

        start_beside!(scope, ctx, unquote(kind))

        # The merge of the base is clean at the first request of a run that no conflict
        # started, and stops at the next one.
        {run, registered} = side_run!(scope, ctx)
        first = if unquote(process) == :conflicts, do: unquote(Macro.escape(base)), else: %{}
        assert {:session, %{workflow: unquote(workflow)}} = before_first(run, first)
        escalate!(run, ["It did not work."])
        ended = Map.merge(%{session: 1, state: "succeeded"}, unquote(Macro.escape(base)))
        assert Stages.next_session(run, ended) == :end
        assert_at_gate!(ctx)

        exited!(run, Repo.reload!(registered))
        assert_at_gate!(ctx)

        assert [%{stage_state: :escalated, ended_at: nil}] =
                 process_rows(ctx.work_item, process["id"])

        assert newest_run(ctx.work_item).id == run.id
        assert %WorkItem{state: :closed} = approve!(scope, ctx, @verify)
      end
    end

    test "Resolve conflicts again once the conflict is gone runs no agent, Verify keeps its " <>
           "gate, and a second conflict starts a run",
         %{scope: scope} do
      ctx = asked_at_verify!(scope)
      ctx.conflict |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      {run, registered} = resolve_again!(scope, ctx)

      assert before_first(run, %{base: "merged"}) == :end
      exited!(run, Repo.reload!(registered))
      assert_at_gate!(ctx)
      assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_b)
      assert newest_run(ctx.work_item).id == run.id

      opened!(ctx, "change.conflicted", "3c")

      assert %DispatchRun{state: :waiting, list_entry_id: @fix_b} =
               next = newest_run(ctx.work_item)

      assert next.id != run.id
    end

    test "Resolve conflicts again once the conflict is gone leaves Approve on once its run ended",
         %{scope: scope} do
      ctx = asked_at_verify!(scope)
      ctx.conflict |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      {run, registered} = resolve_again!(scope, ctx)
      assert before_first(run, %{base: "current"}) == :end
      exited!(run, Repo.reload!(registered))
      assert %WorkItem{state: :closed} = approve!(scope, ctx, @verify)
    end

    test "Resolve conflicts again while the conflict stands starts the agent on the stopped " <>
           "row: a pass ends the row, and a second conflict starts a run",
         %{scope: scope} do
      ctx = asked_at_verify!(scope)
      {run, registered} = resolve_again!(scope, ctx)
      conflicted = %{base: "conflicted"}
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run, conflicted)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))

      assert_at_gate!(ctx)
      assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_b)
      assert Repo.reload!(ctx.conflict).handled_at != nil

      opened!(ctx, "change.conflicted", "3c")

      assert %DispatchRun{state: :waiting, list_entry_id: @fix_b} =
               next = newest_run(ctx.work_item)

      assert next.id != run.id
    end

    for {how, fails} <- [{"fails", :session}, {"stops before a session", :machine}] do
      test "Resolve conflicts again that #{how} stops its row alone", %{scope: scope} do
        ctx = asked_at_verify!(scope)
        {run, registered} = resolve_again!(scope, ctx)
        ends_failed!(run, registered, unquote(fails))

        assert_at_gate!(ctx)
        assert [%{stage_state: :escalated, ended_at: nil}] = process_rows(ctx.work_item, @fix_b)
        assert Enum.any?(open_escalations(ctx.work_item), &match?({@fix_b_stage, _row}, &1))
        assert newest_run(ctx.work_item).id == run.id
        assert %WorkItem{state: :closed} = approve!(scope, ctx, @verify)
      end
    end

    defp ends_failed!(run, registered, :session) do
      conflicted = %{base: "conflicted"}
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run, conflicted)
      escalate!(run, ["It did not work."])
      ended = Map.merge(%{session: 1, state: "succeeded"}, conflicted)
      assert Stages.next_session(run, ended) == :end
      exited!(run, Repo.reload!(registered))
    end

    defp ends_failed!(run, registered, :machine) do
      lost = %{state: "lost", exit_state: "lost", exit_reason: "session_lost"}
      exited!(run, Repo.reload!(registered), Map.put(lost, :outcome_state, "failed"))
    end

    test "Run another round on a row past its process's start goes on where the row is", %{
      scope: scope
    } do
      ctx = at_verify_gate!(scope, [two_stages()])
      opened!(ctx, "change.checks_failed", "1a")
      {fix, registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(fix)
      :ok = verdict!(fix, "passed")
      assert report(fix, 1) == :end
      exited!(fix, Repo.reload!(registered))
      review = newest_run(ctx.work_item)
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)
      escalate!(review, ["It did not work."])
      assert report(review, 1) == :end
      exited!(review, Repo.reload!(registered))
      assert [%{id: row, stage_state: :escalated}] = process_rows(ctx.work_item, @two)

      point = %{"text" => "It is so still.", "action" => "run_again", "side_workflow" => @two}
      ask_at_verify!(scope, ctx, [point])

      assert Stages.starts_in(reload(ctx.work_item), :another_round) ==
               {:run, "review-changes", "Verify"}

      run_again!(scope, ctx)
      assert_at_gate!(ctx)
      assert waiting_rows(ctx.work_item) == [{@two_review, row}]
    end

    test "a question of Resolve conflicts shows beside Verify's gate, and its answer starts " <>
           "the run",
         %{scope: scope} do
      ctx = at_verify_gate!(scope, [conflicts_beside()])
      opened!(ctx, "change.conflicted", "1a")
      {run, registered} = side_run!(scope, ctx)
      conflicted = %{base: "conflicted"}
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(run, conflicted)
      push_output!(run, Repo.reload!(registered), questions_result(["Which side wins?"]))
      ended = Map.merge(%{session: 1, state: "succeeded"}, conflicted)
      assert Stages.next_session(run, ended) == :end
      exited!(run, Repo.reload!(registered))
      assert_at_gate!(ctx)
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(ctx.work_item, @fix_b)

      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.render(view) =~ "Which side wins?"
      send_on_card!(scope, ctx.work_item, %{"Which side wins?" => "The new total."})
      assert_at_gate!(ctx)
      assert waiting_rows(ctx.work_item) == [{@fix_b_stage, row}]
    end

    # The page of the work item shows Verify's gate card, and no pause line.
    defp assert_gate_card!(view) do
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-stage-gate")
      refute Phoenix.LiveViewTest.has_element?(view, "#work-item-needs-paused")
    end

    # The page shows the pause line and the button `label` in place of Verify's gate card.
    defp assert_paused!(view, label) do
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-needs-paused")
      button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(button) =~ label

      for id <- ~w(#work-item-stage-gate #work-item-stage-gate-approve
            #work-item-stage-escalation-note #work-item-stage-escalation-criteria
            #work-item-stage-escalation-accept #work-item-stage-escalation-move),
          do: refute(Phoenix.LiveViewTest.has_element?(view, id))
    end

    test "a process beside the stage that a fault stopped shows the pause line in place of " <>
           "the gate, until its run passed",
         %{scope: scope} do
      ctx = at_verify_gate!(scope, [conflicts_beside()])
      assert_gate_card!(on_tab!(scope, ctx.work_item))
      opened!(ctx, "change.conflicted", "1a")
      fails!(scope, ctx, "resolve-conflicts", %{base: "conflicted"})
      view = on_tab!(scope, ctx.work_item)
      assert_paused!(view, "resolve-conflicts again")

      view
      |> Phoenix.LiveViewTest.form("#work-item-stage-escalation-form")
      |> Phoenix.LiveViewTest.render_submit(%{"how" => "another_round"})

      ApiaryWeb.ConnCase.confirm_spend(view)
      assert_at_gate!(ctx)
      assert_gate_card!(on_tab!(scope, ctx.work_item))

      {run, registered} = side_run!(scope, ctx)
      assert {:session, _resolve} = before_first(run, %{base: "conflicted"})
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_b)
      assert_gate_card!(on_tab!(scope, ctx.work_item))
    end

    # What the Work items list says of the work item's stage.
    defp listed(scope, work_item) do
      conn = ApiaryWeb.ConnCase.log_in_user(Phoenix.ConnTest.build_conn(), scope.user)

      path =
        "/#{Phoenix.Param.to_param(scope.organisation)}/" <>
          "#{Phoenix.Param.to_param(scope.workspace)}/work"

      {:ok, view, _html} = Phoenix.LiveViewTest.live(conn, path)

      view
      |> Phoenix.LiveViewTest.element(
        "#work-items-groups #work-item-#{work_item.public_id} .q-wl-nx"
      )
      |> Phoenix.LiveViewTest.render()
    end

    test "while a process beside the stage is paused, the server refuses each act but its " <>
           "round, the list reads Paused, and Close closes",
         %{scope: scope} do
      ctx = at_verify_gate!(scope, [conflicts_beside()])
      opened!(ctx, "change.conflicted", "1a")
      fails!(scope, ctx, "resolve-conflicts", %{base: "conflicted"})
      work_item = reload(ctx.work_item)
      assert Stages.paused?(work_item)
      assert listed(scope, work_item) =~ "Paused"
      at = [expect_stage: @verify]
      attempt = newest_run(work_item).attempt

      for {act, refused} <- [
            approve: Stages.approve(scope, work_item, nil, at),
            request_changes: Stages.request_changes(scope, work_item, "Round the tax.", nil, at),
            accept: Stages.resolve_escalation(scope, work_item, :accept, nil, at),
            move: Stages.move(scope, work_item, @build, nil, at),
            comment: Stages.comment_round(scope, work_item, Ecto.UUID.generate(), at),
            named: Stages.named_round(scope, work_item, Ecto.UUID.generate(), at),
            start: Stages.member_start(scope, work_item, @fix_b, at),
            send: Apiary.WorkItems.another_round(scope, work_item, attempt, %{}, at),
            answer: Apiary.WorkItems.answer(scope, work_item, attempt, [], at)
          ] do
        assert {act, refused} == {act, {:error, :paused}}
      end

      assert_at_gate!(ctx)
      assert Stages.member_starts(work_item) == []

      # The block's button runs the process again; the stage's own round is no act of it.
      assert Stages.resolve_escalation(scope, work_item, :another_round, nil, at) ==
               {:error, :paused}

      press_beside!(scope, ctx, @fix_b)
      refute Stages.paused?(reload(work_item))
      refute listed(scope, work_item) =~ "Paused"
      fails!(scope, ctx, "resolve-conflicts", %{base: "conflicted"})
      assert Stages.paused?(reload(work_item))
      assert {:ok, %WorkItem{state: :closed}} = Apiary.WorkItems.close(scope, work_item)
    end

    test "a paused stage shows its line once the process beside it, which stopped for a " <>
           "person's cause, ran again",
         %{scope: scope} do
      ctx = at_build_v2!(scope, [conflicts_beside()])
      on_qory!(ctx.run)
      end_as!(ctx.run, ctx.registered, "harness_invalid")
      assert_paused!(on_tab!(scope, ctx.work_item), "implement-changes again")
      assert listed(scope, ctx.work_item) =~ "Paused"

      opened!(ctx, "change.conflicted", "1a")
      {run, registered} = side_run!(scope, ctx)
      ends_failed!(run, registered, :machine)
      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-needs-paused")
      assert has?(view, "#work-item-needs-points")
      button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(button) =~ "resolve-conflicts again"
      refute listed(scope, ctx.work_item) =~ "Paused"

      # While it is queued, with a pool that can take it, and runs, the page asks nothing.
      ready_pool!(scope)
      press_beside!(scope, ctx, @fix_b)
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")
      refute listed(scope, ctx.work_item) =~ "Paused"
      {run, registered} = side_run!(scope, ctx)
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")
      assert {:session, _resolve} = before_first(run, %{base: "conflicted"})
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))

      assert_paused!(on_tab!(scope, ctx.work_item), "implement-changes again")
      assert listed(scope, ctx.work_item) =~ "Paused"
    end

    test "a process beside the stage that stops on the workspace's harness pauses nothing", %{
      scope: scope
    } do
      ctx = at_verify_gate!(scope, [conflicts_beside()])
      opened!(ctx, "change.conflicted", "1a")
      fails!(scope, ctx, "resolve-conflicts", %{base: "conflicted"}, :workspace)
      refute Stages.paused?(reload(ctx.work_item))
      refute listed(scope, ctx.work_item) =~ "Paused"
      assert %WorkItem{state: :closed} = approve!(scope, ctx, @verify)
    end

    test "the gate is back once the cause of the stopped process is gone, and an old stopped " <>
           "process whose checks passed holds none",
         %{scope: scope} do
      ctx = at_verify_gate!(scope, [checks_beside(), conflicts_beside()])
      checks = opened!(ctx, "change.checks_failed", "1a")
      fails!(scope, ctx, "fix-checks", %{})
      conflict = opened!(ctx, "change.conflicted", "2b")
      fails!(scope, ctx, "resolve-conflicts", %{base: "conflicted"})

      # Both causes are open: one block, of the first process of the file.
      assert_paused!(on_tab!(scope, ctx.work_item), "fix-checks again")

      checks |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      view = on_tab!(scope, ctx.work_item)
      assert_paused!(view, "resolve-conflicts again")

      # The open page is told, as an adapter's `cleared` event tells it.
      conflict |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      Apiary.ChangeRequests.broadcast(ctx.change_request)
      assert_gate_card!(view)

      assert length(open_escalations(ctx.work_item)) == 2
    end

    test "a new event lets a stopped process go on, once for each event", %{scope: scope} do
      ctx = at_verify_gate!(scope, [checks_beside()])
      first = opened!(ctx, "change.checks_failed", "1a")
      failed = fails!(scope, ctx, "fix-checks", %{})
      assert newest_run(ctx.work_item).id == failed.id
      assert [%{id: row, stage_state: :escalated}] = process_rows(ctx.work_item, @fix_a)

      first |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      opened!(ctx, "change.checks_failed", "2b")
      assert [%{id: ^row, stage_state: :running}] = process_rows(ctx.work_item, @fix_a)
      assert open_escalations(ctx.work_item) == []
      assert_at_gate!(ctx)

      again = fails!(scope, ctx, "fix-checks", %{})
      assert again.id != failed.id
      assert newest_run(ctx.work_item).id == again.id
      assert [%{id: ^row, stage_state: :escalated}] = process_rows(ctx.work_item, @fix_a)
    end

    # The button of the block of the stopped process `process_id`, as the page sends it.
    defp press_beside!(scope, %{work_item: work_item}, process_id) do
      [%{id: row, stage_state: :escalated}] = process_rows(work_item, process_id)
      stage_id = reload(work_item).stage_id

      assert {:run, _workflow, _stage} = Stages.starts_in(reload(work_item), {:beside, row})

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, reload(work_item), {:beside, row}, nil,
                 expect_stage: stage_id
               )

      row
    end

    for {how, fails} <- [{"fails", :session}, {"loses its machine", :machine}] do
      test "a process whose run #{how} at each new event starts none past its round limit, " <>
             "until a person starts it",
           %{scope: scope} do
        ctx = at_verify_gate!(scope, [conflicts_beside()])

        for key <- ~w(1a 2b) do
          opened!(ctx, "change.conflicted", key)
          {run, registered} = side_run!(scope, ctx)
          ends_failed!(run, registered, unquote(fails))
          assert [%{stage_state: :escalated}] = process_rows(ctx.work_item, @fix_b)
        end

        last = newest_run(ctx.work_item)
        opened!(ctx, "change.conflicted", "3c")
        opened!(ctx, "change.conflicted", "4d")
        assert newest_run(ctx.work_item).id == last.id
        assert length(started(ctx.work_item, @fix_b)) == 2
        assert_at_gate!(ctx)
        refute has?(on_tab!(scope, ctx.work_item), "#work-item-stage-gate")

        row = press_beside!(scope, ctx, @fix_b)
        {run, registered} = side_run!(scope, ctx)
        ends_failed!(run, registered, unquote(fails))
        assert [%{id: ^row, stage_state: :escalated}] = process_rows(ctx.work_item, @fix_b)
        opened!(ctx, "change.conflicted", "5e")
        assert %DispatchRun{state: :waiting} = newest_run(ctx.work_item)
        assert_at_gate!(ctx)
      end
    end

    defp has?(view, id), do: Phoenix.LiveViewTest.has_element?(view, id)

    test "the button of a process that no event starts runs its agent, and a pass ends it", %{
      scope: scope
    } do
      then = %{"then" => %{"passed" => %{"process" => @fix_b, "stage" => @fix_b_stage}}}
      member = %{"member" => true}
      orders = side(@fix_a, @fix_a_stage, "Check orders", "triage-review", member, then)
      report = side(@fix_b, @fix_b_stage, "Report orders", "review-changes", member)
      ctx = at_verify_gate!(scope, [orders, report])
      start_beside!(scope, ctx, nil)

      for {id, workflow} <- [{@fix_a, "triage-review"}, {@fix_b, "review-changes"}] do
        fails!(scope, ctx, workflow, %{})
        assert has?(on_tab!(scope, ctx.work_item), "#work-item-stage-escalation-another")
        press_beside!(scope, ctx, id)
        assert_at_gate!(ctx)
        {run, registered} = side_run!(scope, ctx)
        assert {:session, %{workflow: ^workflow}} = before_first(run)
        :ok = verdict!(run, "passed")
        assert report(run, 1) == :end
        exited!(run, Repo.reload!(registered))
        assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, id)
      end

      assert_gate_card!(on_tab!(scope, ctx.work_item))
    end

    for ending <- ~w(lost failed cancelled) do
      test "a run that ended #{ending} in its session stops its process, whose block has " <>
             "today's words for it in place of the gate",
           %{scope: scope} do
        ctx = at_verify_gate!(scope, [conflicts_beside()])
        opened!(ctx, "change.conflicted", "1a")
        {run, registered} = side_run!(scope, ctx)
        assert {:session, _resolve} = before_first(run, %{base: "conflicted"})

        case unquote(ending) do
          "lost" -> ends_failed!(run, registered, :machine)
          "failed" -> end_as!(run, registered, "agent_exited")
          "cancelled" -> end_as!(run, registered, "cancelled")
        end

        assert_at_gate!(ctx)
        assert [%{stage_state: :escalated}] = process_rows(ctx.work_item, @fix_b)
        view = on_tab!(scope, ctx.work_item)
        refute has?(view, "#work-item-stage-gate-approve")
        refute has?(view, "#work-item-needs-paused")
        points = view |> Phoenix.LiveViewTest.element("#work-item-needs-points")
        refute Phoenix.LiveViewTest.render(points) =~ "Verify"
        button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
        assert Phoenix.LiveViewTest.render(button) =~ "resolve-conflicts again"
        press_beside!(scope, ctx, @fix_b)
        assert_gate_card!(on_tab!(scope, ctx.work_item))
      end
    end

    test "while a stage's run waits for a conflict that Resolve conflicts did not solve, the " <>
           "page shows its block, and its pass lets the stage's run go",
         %{scope: scope} do
      conflicted = %{base: "conflicted"}
      ctx = at_build_v2!(scope, [conflicts_beside()])
      assert before_first(ctx.run, conflicted) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))

      {resolve, registered} = claimed!(scope, ctx, @fix_b)
      on_qory!(resolve)
      ends_failed!(resolve, registered, :session)
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")

      # Build's next run stops on the same conflict, and the one after it waits.
      {build, registered} = claimed!(scope, ctx, nil)
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")
      assert before_first(build, conflicted) == :end
      exited!(build, Repo.reload!(registered))
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
      assert %DispatchRun{state: :waiting, list_entry_id: nil} = newest_run(ctx.work_item)
      assert_paused!(on_tab!(scope, ctx.work_item), "resolve-conflicts again")

      press_beside!(scope, ctx, @fix_b)
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")
      {resolve, registered} = claimed!(scope, ctx, @fix_b)
      assert {:session, %{workflow: "resolve-conflicts"}} = before_first(resolve, conflicted)
      :ok = verdict!(resolve, "passed")
      assert report(resolve, 1) == :end
      exited!(resolve, Repo.reload!(registered))
      assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_b)
      assert {_build, _registered} = claimed!(scope, ctx, nil)
    end

    test "the button on Verify's question about a conflict brings the gate back with the run", %{
      scope: scope
    } do
      ctx = asked_at_verify!(scope)

      Repo.update_all(from(f in Apiary.Facts.Fact, where: f.kind == "change.checks_failed"),
        set: [state: :cleared]
      )

      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-needs-paused")
      button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(button) =~ "resolve-conflicts again"

      view
      |> Phoenix.LiveViewTest.form("#work-item-stage-escalation-form")
      |> Phoenix.LiveViewTest.render_submit(%{"how" => "another_round"})

      ApiaryWeb.ConnCase.confirm_spend(view)
      assert_at_gate!(ctx)
      assert_gate_card!(view)
      {run, _registered} = claimed!(scope, ctx, @fix_b)
      assert run.id != ctx.resolve.id
      assert {:session, _resolve} = before_first(run, %{base: "conflicted"})
    end

    # The waiting run of the start of the process `process_id`, nil for the stage's, claimed.
    defp claimed!(scope, %{work_item: work_item}, process_id) do
      assert [run] =
               for(
                 %DispatchRun{state: :waiting, list_entry_id: ^process_id} = run <-
                   runs(work_item),
                 do: run
               )

      {run, claim_listing!(scope, run)}
    end

    test "a stopped process hides what the stage asks, which is back with what the member " <>
           "typed",
         %{scope: scope} do
      ctx = at_build_v2!(scope, [checks_beside()])
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      push_output!(ctx.run, ctx.registered, questions_result(["Which basket?"]))
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_state: :waiting_answers} = reload(ctx.work_item)

      view = on_tab!(scope, ctx.work_item, "questions")
      form = "#work-item-questions-open-form"
      typed = %{"answers" => %{"q1" => %{"note" => "The main one."}}}
      view |> Phoenix.LiveViewTest.element(form) |> Phoenix.LiveViewTest.render_change(typed)

      checks = opened!(ctx, "change.checks_failed", "1a")
      fails!(scope, ctx, "fix-checks", %{})
      Apiary.ChangeRequests.broadcast(ctx.change_request)
      refute has?(view, form)
      refute has?(view, "#work-item-feedback-send")
      assert_paused!(view, "fix-checks again")

      checks |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      Apiary.ChangeRequests.broadcast(ctx.change_request)

      assert view |> Phoenix.LiveViewTest.element(form) |> Phoenix.LiveViewTest.render() =~
               "The main one."

      assert %WorkItem{stage_state: :waiting_answers} = reload(ctx.work_item)
    end

    test "a stopped process hides the stage's own decision, whose note is back after it", %{
      scope: scope
    } do
      ctx = at_build_v2!(scope, [checks_beside()])
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)
      escalate!(ctx.run, ["The totals differ."])
      assert report(ctx.run, 1) == :end
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)
      checks = opened!(ctx, "change.checks_failed", "1a")
      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.render(view) =~ "The totals differ."

      view
      |> Phoenix.LiveViewTest.form("#work-item-stage-escalation-form")
      |> Phoenix.LiveViewTest.render_change(%{"note" => "Round up."})

      fails!(scope, ctx, "fix-checks", %{})
      Apiary.ChangeRequests.broadcast(ctx.change_request)
      assert_paused!(view, "fix-checks again")
      refute Phoenix.LiveViewTest.render(view) =~ "The totals differ."

      # A member who acts on the stage's decision from an older page acts on that alone.
      assert Stages.starts_in(reload(ctx.work_item), :another_round) ==
               {:run, "implement-changes", "Build"}

      checks |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      Apiary.ChangeRequests.broadcast(ctx.change_request)
      assert Phoenix.LiveViewTest.render(view) =~ "The totals differ."

      note = Phoenix.LiveViewTest.element(view, "#work-item-stage-escalation-note")
      assert Phoenix.LiveViewTest.render(note) =~ "Round up."

      [%{id: row}] = process_rows(ctx.work_item, @fix_a)

      assert Stages.resolve_escalation(scope, reload(ctx.work_item), {:beside, row}, nil,
               expect_stage: @build
             ) == {:error, :not_escalated}
    end

    # Sets `changes` on the run of the queue `run`.
    defp set_queued!(run, changes),
      do:
        {1, _rows} = Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: changes)

    # A pool of the scope's workspace that is ready, so a run of the queue needs no person.
    defp ready_pool!(scope) do
      _gateway = Apiary.DispatchedRunsFixtures.workspace_gateway!(scope)
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      _key = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)
      Apiary.NodesFixtures.instance_fixture(pool)
      pool
    end

    # A work item whose Build stopped with the question "The totals differ.", or in the way
    # `how`, with Fix failed checks besides, which stopped too, for an open failed check; and
    # a ready pool. `:asks` is a question that waits for its answer, with Check orders
    # besides, which a member started and which stopped too.
    defp both_stopped!(scope, how \\ :escalate) do
      orders = side(@fix_b, @fix_b_stage, "Check orders", "triage-review", %{"member" => true})
      more = if how == :asks, do: [checks_beside(), orders], else: [checks_beside()]
      ctx = at_build_v2!(scope, more)
      assert {:session, %{workflow: "implement-changes"}} = before_first(ctx.run)

      if how == :asks do
        at = [expect_stage: @build]
        assert {:ok, _item} = Stages.member_start(scope, reload(ctx.work_item), @fix_b, at)
        fails!(scope, ctx, "triage-review", %{}, :workspace)
      end

      case how do
        :cancelled ->
          end_as!(ctx.run, ctx.registered, "cancelled")

        :asks ->
          questions = questions_result(["Which rate counts?"])
          push_output!(ctx.run, Repo.reload!(ctx.registered), questions)
          point = %{"text" => "No rate.", "action" => "answer", "question" => "q1"}
          verdict_document!(ctx.run, %{"verdict" => "escalate", "points" => [point]})
          assert report(ctx.run, 1) == :end
          exited!(ctx.run, Repo.reload!(ctx.registered))

        :escalate ->
          escalate!(ctx.run, ["The totals differ."])
          assert report(ctx.run, 1) == :end
          exited!(ctx.run, Repo.reload!(ctx.registered))
      end

      state = if how == :asks, do: :waiting_answers, else: :escalated
      assert %WorkItem{stage_id: @build, stage_state: ^state} = reload(ctx.work_item)
      checks = opened!(ctx, "change.checks_failed", "1a")
      fails!(scope, ctx, "fix-checks", %{}, :workspace)
      Map.merge(ctx, %{checks: checks, pool: ready_pool!(scope)})
    end

    # Whether the page, the Work items list, the sidebar's count and the Overview ask the
    # work item's owner for a decision: each of them says the same.
    defp decision_asked?(scope, %{work_item: work_item}) do
      view = on_tab!(scope, work_item)
      asked = has?(view, "#work-item-needs")
      waits = "Waits for a person"
      lists = Apiary.Overview.lists(scope, DateTime.utc_now())

      assert %{
               badge: Phoenix.LiveViewTest.has_element?(view, "#work-item-stage-state", waits),
               form: has?(view, "#work-item-stage-escalation-another"),
               executions:
                 Phoenix.LiveViewTest.render(on_tab!(scope, work_item, "executions")) =~ waits,
               list: listed(scope, work_item) =~ waits,
               count: WorkItems.count_waiting_on(scope),
               view: length(WorkItems.list_work_items(scope, view: :you).rows),
               overview: lists.waiting.count,
               decision: Decision.read(scope, reload(work_item)) != nil
             } == %{
               badge: asked,
               form: asked,
               executions: asked,
               list: asked,
               count: if(asked, do: 1, else: 0),
               view: if(asked, do: 1, else: 0),
               overview: if(asked, do: 1, else: 0),
               decision: asked
             }

      asked
    end

    # The line of each other process under the title.
    defp process_lines(scope, %{work_item: work_item}) do
      on_tab!(scope, work_item)
      |> Phoenix.LiveViewTest.render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#work-item-head-meta ~ p")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
    end

    test "a stopped stage asks nothing while a run of a process beside it is queued or " <>
           "runs, and its question is back once that passed",
         %{scope: scope} do
      ctx = both_stopped!(scope)
      assert decision_asked?(scope, ctx)
      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.render(view) =~ "fix-checks again"

      press_beside!(scope, ctx, @fix_a)
      refute decision_asked?(scope, ctx)
      assert process_lines(scope, ctx) == ["Fix failed checks · Queued"]
      assert listed(scope, ctx.work_item) =~ "Queued"

      {run, registered} = side_run!(scope, ctx)
      set_queued!(run, state: :handed_over)
      refute decision_asked?(scope, ctx)
      assert process_lines(scope, ctx) == ["Fix failed checks · Running"]
      assert listed(scope, ctx.work_item) =~ "Running"
      refute Phoenix.LiveViewTest.render(on_tab!(scope, ctx.work_item)) =~ "Build is running."

      assert {:session, %{workflow: "fix-checks"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      refute decision_asked?(scope, ctx)
      exited!(run, Repo.reload!(registered))

      assert decision_asked?(scope, ctx)
      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.render(view) =~ "The totals differ."
      button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(button) =~ "implement-changes again"
    end

    test "a process beside a stopped stage that stops again asks first, and a round of it " <>
           "reads Queued while the run before it ends",
         %{scope: scope} do
      ctx = both_stopped!(scope, :cancelled)
      press_beside!(scope, ctx, @fix_a)
      {run, registered} = side_run!(scope, ctx)
      set_queued!(run, state: :handed_over)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)
      refute decision_asked?(scope, ctx)
      escalate!(run, ["It did not work."])
      assert report(run, 1) == :end

      # Its process stopped, though the run has not ended.
      assert decision_asked?(scope, ctx)
      assert Phoenix.LiveViewTest.render(on_tab!(scope, ctx.work_item)) =~ "fix-checks again"

      press_beside!(scope, ctx, @fix_a)
      assert Repo.reload!(run).state != :ended
      refute decision_asked?(scope, ctx)
      assert process_lines(scope, ctx) == ["Fix failed checks · Queued"]

      exited!(run, Repo.reload!(registered))
      refute decision_asked?(scope, ctx)
      assert process_lines(scope, ctx) == ["Fix failed checks · Queued"]
    end

    test "an open page shows the stage's question while a red base holds the run of a " <>
           "process beside it in the queue",
         %{scope: scope} do
      ctx = scope |> both_stopped!() |> adapted!()
      press_beside!(scope, ctx, @fix_a)
      refute decision_asked?(scope, ctx)
      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-needs")

      red!(ctx)
      assert Apiary.Facts.Base.held?(newest_run(ctx.work_item))
      assert has?(view, "#work-item-needs")
      assert decision_asked?(scope, ctx)

      cleared!(ctx)
      refute has?(view, "#work-item-needs")
      refute decision_asked?(scope, ctx)
    end

    test "an open page shows the stage's question again once the run of a process beside " <>
           "it ends",
         %{scope: scope} do
      ctx = both_stopped!(scope)
      press_beside!(scope, ctx, @fix_a)
      {run, registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "fix-checks"}} = before_first(run)
      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-needs")

      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(registered))
      assert has?(view, "#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(view) =~ "The totals differ."
    end

    test "Executions says of no run that it waits for answers while a run beside the stage " <>
           "is queued in place of another process's stop",
         %{scope: scope} do
      ctx = both_stopped!(scope, :asks)
      waits? = fn -> Enum.any?(Stages.runs(reload(ctx.work_item)), & &1.waits) end
      assert waits?.()
      press_beside!(scope, ctx, @fix_a)
      refute waits?.()
      refute has?(on_tab!(scope, ctx.work_item), "#work-item-needs")
    end

    # Makes the queued run `run` of a process beside the stage of `ctx` wait for a person, in
    # the way `how`; returns what lets it go on.
    defp needs_person!(_scope, _ctx, run, :variables) do
      set_queued!(run, waits_for_variables: ["SITE_URL"])
      fn -> set_queued!(run, waits_for_variables: nil) end
    end

    defp needs_person!(scope, ctx, _run, :member) do
      held = Apiary.MemberRunsFixtures.with_member!(ctx.work_item, scope.user)

      fn ->
        held |> Ecto.Changeset.change(member_id: nil, member_since: nil) |> Repo.update!()
      end
    end

    defp needs_person!(_scope, ctx, _run, :pool) do
      keys = from k in Apiary.AccessKeys.AccessKey, where: k.node_id == ^ctx.pool.id
      Repo.update_all(keys, set: [revoked_at: DateTime.utc_now()])
      fn -> Repo.update_all(keys, set: [revoked_at: nil]) end
    end

    defp needs_person!(_scope, ctx, _run, :silent) do
      calls = from i in Apiary.Nodes.Instance, where: i.node_id == ^ctx.pool.id
      now = DateTime.utc_now()
      before = DateTime.add(now, -600, :second)
      Repo.update_all(calls, set: [first_seen_at: before, last_seen_at: before])
      fn -> Repo.update_all(calls, set: [last_seen_at: now]) end
    end

    defp needs_person!(_scope, ctx, run, :machine_type) do
      spec = Apiary.MachineTypesFixtures.spec()
      other = Apiary.MachineTypesFixtures.spec(%{arch: "arm64"})
      set_queued!(run, machine_type: "large", machine_spec: spec, machine_type_was_default: false)
      pool = Apiary.MachineTypesFixtures.with_offers(ctx.pool, [other])
      fn -> Apiary.MachineTypesFixtures.with_offers(pool, [spec]) end
    end

    defp needs_person!(scope, _ctx, run, :key) do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [%{value_id: "main", value: "sk-ant-beside"}]
        })

      set_queued!(run, model_provider_ids: [provider.id])
      value = Apiary.ModelKeysFixtures.key_value!(provider, "main")
      now = DateTime.utc_now()

      rejection =
        Repo.insert!(%Apiary.ModelKeys.Rejection{
          secret_value_id: value.id,
          organisation_id: value.organisation_id,
          rejected_at: now,
          value_set_at: value.value_set_at,
          updated_at: now
        })

      fn -> Repo.delete!(rejection) end
    end

    # The list of the Overview that has the one live work item, for a member whom it does not
    # ask: a silent machine's row and a provider's stand in Stopped for those that wait.
    defp listed_once(scope) do
      lists = Apiary.Overview.lists(scope, DateTime.utc_now())
      counts = %{waiting: lists.waiting.count, progress: lists.progress.count}
      counts = Map.put(counts, :stopped, length(lists.stopped))
      assert [{list, 1}] = for({list, n} <- counts, n > 0, do: {list, n})
      list
    end

    test "a work item page looks again on a timer only while a run waits beside its stop",
         %{scope: scope} do
      ctx = both_stopped!(scope)
      timer = &:sys.get_state(on_tab!(scope, &1).pid).socket.assigns.stop_timer
      assert timer.(ctx.work_item) == nil
      press_beside!(scope, ctx, @fix_a)
      assert timer.(ctx.work_item) != nil
      at = [state: :closed, closed_at: DateTime.utc_now()]
      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id), set: at)
      assert timer.(ctx.work_item) == nil
    end

    test "an open page asks again once the lease of the run beside the stage lapses and no " <>
           "machine is heard from",
         %{scope: scope} do
      ctx = both_stopped!(scope)
      press_beside!(scope, ctx, @fix_a)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, ctx.pool)
      now = Apiary.Dispatches.now()
      assert {:ok, %{run: %{id: id}}} = Apiary.DispatchedRunsFixtures.walked_claim(key, now)
      assert %DispatchRun{id: ^id, state: :claimed} = newest_run(ctx.work_item)
      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-needs")
      assert :sys.get_state(view.pid).socket.assigns.stop_timer != nil

      needs_person!(scope, ctx, newest_run(ctx.work_item), :silent)
      Apiary.Dispatches.sweep(DateTime.add(now, 1, :day))
      assert %DispatchRun{id: ^id, state: :waiting} = newest_run(ctx.work_item)
      send(view.pid, :stop_tick)
      assert has?(view, "#work-item-needs")
    end

    for {how, list, needs} <- [
          {:variables, :progress, [:factory, :workflow_model]},
          {:member, :progress, [:factory, :workflow_model]},
          {:pool, :stopped, [:factory, :workflow_model]},
          {:silent, :stopped, [:factory, :workflow_model]},
          {:machine_type, :stopped, [:factory, :workflow_model]},
          {:key, :stopped, [:factory, :workflow_model, :secrets]}
        ] do
      @tag needs: needs
      test "a queued run of a process beside the stage that waits for a person " <>
             "(#{how}) hides no question, on an open page too",
           %{scope: scope} do
        ctx = both_stopped!(scope)
        press_beside!(scope, ctx, @fix_a)
        refute decision_asked?(scope, ctx)
        view = on_tab!(scope, ctx.work_item)

        other = workspace_scope(member_fixture(scope, :member).user, scope.workspace)
        goes_on = needs_person!(scope, ctx, newest_run(ctx.work_item), unquote(how))
        assert decision_asked?(scope, ctx)
        assert listed_once(other) == unquote(list)
        send(view.pid, :stop_tick)
        assert has?(view, "#work-item-needs")

        goes_on.()
        refute decision_asked?(scope, ctx)
        send(view.pid, :stop_tick)
        refute has?(view, "#work-item-needs")
      end
    end

    # A work item at Verify's gate with Analyze feedback besides, whose run a member's
    # Request changes or comment, or a member's start, queued: `{ctx, run, registered}`.
    defp started_by!(scope, how) do
      start = if how == :member, do: %{"member" => true}, else: %{"feedback" => "new"}
      process = side(@fix_a, @fix_a_stage, "Analyze feedback", "triage-review", start)
      ctx = at_verify_gate!(scope, [process])

      case how do
        :member ->
          start_beside!(scope, ctx, nil)

        :request_changes ->
          assert {:ok, _work_item} =
                   Stages.request_changes(scope, reload(ctx.work_item), "Round it up.", nil,
                     expect_stage: @verify
                   )

        :comment ->
          comment = comment!(ctx.change_request)

          assert {:ok, _work_item} =
                   Stages.comment_round(scope, reload(ctx.work_item), comment.id,
                     expect_stage: @verify
                   )
      end

      {run, registered} = side_run!(scope, ctx)
      {ctx, run, registered}
    end

    for how <- ~w(request_changes comment member)a do
      test "a run started by #{how} that dies before its first session stops its process, " <>
             "whose button runs it again",
           %{scope: scope} do
        {ctx, run, registered} = started_by!(scope, unquote(how))
        ends_failed!(run, registered, :machine)

        assert_at_gate!(ctx)
        assert newest_run(ctx.work_item).id == run.id
        assert [%{id: row, stage_state: :escalated}] = process_rows(ctx.work_item, @fix_a)
        view = on_tab!(scope, ctx.work_item)
        assert has?(view, "#work-item-needs-points")
        refute has?(view, "#work-item-stage-gate-approve")
        button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
        assert Phoenix.LiveViewTest.render(button) =~ "triage-review again"

        # A process with a feedback start runs only for a note that no run read.
        assert press_beside!(scope, ctx, @fix_a) == row
        {again, registered} = side_run!(scope, ctx)
        assert again.id != run.id
        assert {:session, %{workflow: "triage-review"}} = before_first(again)
        unread = %{request_changes: ["Round it up."], comment: ["Round the tax too."], member: []}
        assert note_texts(ctx.work_item, again) == unread[unquote(how)]
        :ok = verdict!(again, "passed")
        assert report(again, 1) == :end
        exited!(again, Repo.reload!(registered))
        assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_a)
        assert newest_run(ctx.work_item).id == again.id
        assert_gate_card!(on_tab!(scope, ctx.work_item))
      end
    end

    # `run` cancelled by the scope's member on its page, then ended by its gateway.
    defp cancel!(scope, run, registered) do
      running =
        registered
        |> Repo.reload!()
        |> Ecto.Changeset.change(state: "running")
        |> Repo.update!()

      assert {:ok, _cancelled} = Apiary.Runs.cancel(scope, running)

      exited!(run, Repo.reload!(registered), %{
        state: "cancelled",
        exit_state: "cancelled",
        outcome_state: nil,
        outcome_time: nil,
        outcome_received_at: nil,
        outcome_digest: nil
      })
    end

    # The page after `cancel!/3` shows the stop, by the member, of the process `process_id`
    # that runs `workflow`, named `name`, whose button runs it again; nothing is queued.
    defp assert_cancelled!(scope, ctx, process_id, name, workflow) do
      assert Enum.all?(runs(ctx.work_item), &(&1.state == :ended))
      assert [%{stage_state: :escalated}] = process_rows(ctx.work_item, process_id)
      assert process_lines(scope, ctx) == []
      view = on_tab!(scope, ctx.work_item)
      refute has?(view, "#work-item-stage-gate-approve")
      points = view |> Phoenix.LiveViewTest.element("#work-item-needs-points")
      member = scope.user.email |> String.split("@") |> hd()
      assert Phoenix.LiveViewTest.render(points) =~ "#{member} cancelled #{name}."
      button = view |> Phoenix.LiveViewTest.element("#work-item-stage-escalation-another")
      assert Phoenix.LiveViewTest.render(button) =~ "#{workflow} again"
    end

    for session? <- [false, true] do
      test "a run that an event started and a member cancels, its session started: " <>
             "#{session?}, shows the stop, and its button runs it again",
           %{scope: scope} do
        {workflow, name} = {"fix-checks", "Fix failed checks"}
        ctx = at_verify_gate!(scope, [checks_beside()])
        opened!(ctx, "change.checks_failed", "1a")
        {run, registered} = side_run!(scope, ctx)
        if unquote(session?), do: assert({:session, _first} = before_first(run))
        cancel!(scope, run, registered)
        assert_at_gate!(ctx)
        assert_cancelled!(scope, ctx, @fix_a, name, workflow)

        # A round that the button started, and that a member cancels too.
        ready_pool!(scope)
        press_beside!(scope, ctx, @fix_a)
        assert process_lines(scope, ctx) == [name <> " · Queued"]
        {again, registered} = side_run!(scope, ctx)
        cancel!(scope, again, registered)
        assert_cancelled!(scope, ctx, @fix_a, name, workflow)

        press_beside!(scope, ctx, @fix_a)
        {last, registered} = side_run!(scope, ctx)
        assert {:session, %{workflow: ^workflow}} = before_first(last)
        :ok = verdict!(last, "passed")
        assert report(last, 1) == :end
        exited!(last, Repo.reload!(registered))
        assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_a)
        assert_gate_card!(on_tab!(scope, ctx.work_item))
      end
    end

    for session? <- [false, true], how <- ~w(request_changes member)a do
      test "a run started by #{how} that a member cancels, its session started: #{session?}, " <>
             "stops nothing",
           %{scope: scope} do
        {ctx, run, registered} = started_by!(scope, unquote(how))
        if unquote(session?), do: assert({:session, _first} = before_first(run))
        cancel!(scope, run, registered)
        assert Enum.all?(process_rows(ctx.work_item, @fix_a), & &1.ended_at)
        assert newest_run(ctx.work_item).id == run.id
        assert process_lines(scope, ctx) == []
        assert_gate_card!(on_tab!(scope, ctx.work_item))
      end
    end

    test "at Explore's gate, a paused process beside it refuses Confirm and Explore again", %{
      scope: scope
    } do
      member = %{"member" => true}

      document = %{
        "schema" => "qory.process/v2",
        "machine" => "default",
        "processes" => [
          %{
            "id" => @deliver,
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => [
              stage(@plan, "Explore", workflows(["explore-a-ticket"])),
              stage(@build, "Build", workflows(["implement-changes"]))
            ]
          },
          side(@fix_a, @fix_a_stage, "Check orders", "triage-review", member)
        ]
      }

      assert {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = explore_gate_fixture(scope)
      ctx = %{work_item: work_item, run: newest_run(work_item)}
      at = [expect_stage: @plan]
      assert {:ok, _work_item} = Stages.member_start(scope, work_item, @fix_a, at)
      fails!(scope, ctx, "triage-review", %{})
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @plan, stage_state: :at_gate} = work_item
      assert Stages.paused?(work_item)

      assert Apiary.WorkItems.confirm(scope, work_item, 1) == {:error, :paused}
      assert Apiary.WorkItems.explore_again(scope, work_item, 1) == {:error, :paused}
      assert %WorkItem{stage_id: @plan, stage_state: :at_gate} = reload(work_item)
      assert_paused!(on_tab!(scope, work_item), "triage-review again")
    end

    test "a process that waits for a person's answer goes on waiting at a new event", %{
      scope: scope
    } do
      ctx = at_verify_gate!(scope, [checks_beside()])
      opened!(ctx, "change.checks_failed", "1a")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      run = newest_run(ctx.work_item)
      opened!(ctx, "change.checks_failed", "2b")
      assert newest_run(ctx.work_item).id == run.id
      assert [%{stage_state: :waiting_answers}] = process_rows(ctx.work_item, @fix_a)
      assert_gate_card!(on_tab!(scope, ctx.work_item))
    end

    test "the run that a new event queued for a stopped process ends with the event, and the " <>
           "process ends",
         %{scope: scope} do
      ctx = at_verify_gate!(scope, [checks_beside()])
      opened!(ctx, "change.checks_failed", "1a")
      fails!(scope, ctx, "fix-checks", %{})
      opened!(ctx, "change.checks_failed", "2b")
      run = newest_run(ctx.work_item)
      assert run.state == :waiting

      Repo.update_all(from(f in Apiary.Facts.Fact, where: f.kind == "change.checks_failed"),
        set: [state: :cleared]
      )

      Repo.transact(fn -> {:ok, Apiary.Facts.Starter.cleared(ctx.change_request)} end)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)
      assert [%{ended_at: %DateTime{}}] = process_rows(ctx.work_item, @fix_a)
      assert_at_gate!(ctx)
    end

    test "the block of a question of a process that starts besides has a note only where that " <>
           "process reads feedback",
         %{scope: scope} do
      note = "#work-item-stage-escalation-note"
      ctx = asked_at_verify!(scope)
      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-stage-escalation-form")
      refute Phoenix.LiveViewTest.has_element?(view, note)

      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      ctx = at_verify_gate!(scope, [sort])

      point = %{"text" => "It is so still.", "action" => "run_again", "side_workflow" => @fix_a}
      ask_at_verify!(scope, ctx, [point])
      view = on_tab!(scope, ctx.work_item)
      assert Phoenix.LiveViewTest.has_element?(view, note)
    end

    # A work item whose Build waits for answers to "Which basket?" and "Which sale?", beside
    # the processes Fix checks, with "Which check failed?" and "Which suite?", and Resolve
    # conflicts, with "Which side wins?", which wait for theirs.
    defp all_ask!(scope) do
      checks =
        side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{
          "event" => "change.checks_failed"
        })

      conflicts =
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
          "event" => "change.conflicted"
        })

      %{work_item: work_item, run: run} = ctx = at_build_v2!(scope, [checks, conflicts])
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?", "Which suite?"])
      fact!(ctx.change_request, "change.conflicted")
      Repo.transact(fn -> {:ok, Stages.queue_fact_run(reload(work_item), @fix_b)} end)
      asks!(scope, ctx, "resolve-conflicts", ["Which side wins?"])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)

      push_output!(
        run,
        Repo.reload!(ctx.registered),
        questions_result(["Which basket?", "Which sale?"])
      )

      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(work_item)
      work_item
    end

    for {what, texts, comment, starts} <- [
          {"the stage's answers", ["Which basket?", "Which sale?"], nil, ["Build"]},
          {"the stage's answers and a comment", ["Which basket?", "Which sale?"], "Round it up.",
           ["Build"]},
          {"one of the stage's answers", ["Which basket?"], nil, ["Build"]},
          {"another process's answers", ["Which check failed?", "Which suite?"], nil,
           ["Fix checks"]},
          {"another process's answers and a comment", ["Which check failed?", "Which suite?"],
           "Round it up.", ["Build", "Fix checks"]},
          {"one of another process's answers", ["Which suite?"], nil, ["Fix checks"]},
          {"the answers of the stage and of another process",
           ["Which basket?", "Which check failed?"], nil, ["Build", "Fix checks"]},
          {"the answers of the stage and of another process, and a comment",
           ["Which basket?", "Which check failed?"], "Round it up.", ["Build", "Fix checks"]},
          {"the answers of two other processes", ["Which check failed?", "Which side wins?"], nil,
           ["Fix checks", "Resolve conflicts"]},
          {"the answers of two other processes and a comment",
           ["Which check failed?", "Which side wins?"], "Round it up.",
           ["Build", "Fix checks", "Resolve conflicts"]},
          {"all answers", ["Which basket?", "Which check failed?", "Which side wins?"], nil,
           ["Build", "Fix checks", "Resolve conflicts"]}
        ] do
      test "while the stage and other processes wait, the dialog names each run that " <>
             "starts with #{what}",
           %{scope: scope} do
        work_item = all_ask!(scope)
        explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())

        answers =
          for %{id: id, text: text} <- explore.questions,
              text in unquote(texts),
              into: %{},
              do: {id, "An answer."}

        assert map_size(answers) == length(unquote(texts))
        {view, line} = drafted!(scope, work_item, answers, unquote(comment))
        named = Regex.scan(~r/(?:Starts|Runs) (.+?)(?: again)? on a machine\./, line)
        assert Enum.map(named, &List.last/1) == unquote(starts)
        ApiaryWeb.ConnCase.confirm_spend(view)

        names = %{
          @build => "Build",
          @fix_a_stage => "Fix checks",
          @fix_b_stage => "Resolve conflicts"
        }

        started = for {stage, _row} <- waiting_rows(work_item), do: names[stage]
        assert Enum.sort(started) == unquote(starts)
      end
    end

    # The id of each question of the work item, by its text.
    defp question_ids(work_item) do
      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())
      Map.new(explore.questions, &{&1.text, &1.id})
    end

    test "while another process runs again with a question left open, Send is off with an " <>
           "answer to it, and the stage's answer alone goes",
         %{scope: scope} do
      work_item = all_ask!(scope)
      send_on_card!(scope, work_item, %{"Which suite?" => "The unit tests."})
      assert [{@fix_a_stage, checks}] = waiting_rows(work_item)

      ids = question_ids(work_item)
      view = on_tab!(scope, work_item, "questions")

      off? = fn ->
        Phoenix.LiveViewTest.has_element?(view, "#work-item-feedback-send[disabled]")
      end

      draft = fn answers ->
        view
        |> Phoenix.LiveViewTest.element("#work-item-questions-open-form")
        |> Phoenix.LiveViewTest.render_change(%{
          "answers" => Map.new(answers, fn {text, note} -> {ids[text], %{"note" => note}} end)
        })
      end

      draft.(%{"Which basket?" => "The first."})
      refute off?.()
      draft.(%{"Which basket?" => "The first.", "Which check failed?" => "The unit tests."})
      assert off?.()
      draft.(%{"Which basket?" => "The first.", "Which check failed?" => ""})
      refute off?.()

      ApiaryWeb.ConnCase.send_feedback(view)
      ApiaryWeb.ConnCase.confirm_spend(view)

      assert answered(work_item) == %{
               "Which suite?" => "The unit tests.",
               "Which basket?" => "The first."
             }

      assert [{@build, nil}, {@fix_a_stage, ^checks}] =
               Enum.sort_by(waiting_rows(work_item), &elem(&1, 1))
    end

    test "a send refused because another process ran again first names that process's stage", %{
      scope: scope
    } do
      work_item = all_ask!(scope)
      ids = question_ids(work_item)

      {view, _line} =
        drafted!(scope, work_item, %{
          ids["Which basket?"] => "The first.",
          ids["Which check failed?"] => "The unit tests."
        })

      # Another member answers Fix checks before the dialog's confirmation.
      answers = [%{"id" => ids["Which suite?"], "note" => "All of them."}]

      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())
      given = %{answers: answers}
      stage = [expect_stage: @build]

      assert {:ok, _sent} =
               Feedback.send_all(scope, reload(work_item), explore.answer_attempt, given, stage)

      html = ApiaryWeb.ConnCase.confirm_spend(view)
      assert html =~ "Send it again when Fix checks finishes."
      refute html =~ "Send it again when Build finishes."
      assert answered(work_item) == %{"Which suite?" => "All of them."}
    end

    test "while the stage is escalated, another process's question is answered on the page", %{
      scope: scope
    } do
      %{work_item: work_item, side: side} = ctx = two_stages_started!(scope)
      registered = Repo.reload!(ctx.side_registered)
      push_output!(side, registered, questions_result(["Which check failed?"]))
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(registered))
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @two)

      send_on_card!(scope, work_item, %{"Which check failed?" => "The unit tests."})
      assert waiting_rows(work_item) == [{@two_fix, row}]
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
    end

    # Drafts `answers`, by question id, on the Questions tab, with the comment `comment` on
    # the stage, and clicks Send: the page, with the dialog open, and the dialog's line.
    defp drafted!(scope, work_item, answers, comment \\ nil) do
      view = on_tab!(scope, work_item, "questions")
      answers = Map.new(answers, fn {id, note} -> {id, %{"note" => note}} end)
      draft = if comment, do: %{"comment" => comment}, else: %{}

      ApiaryWeb.ConnCase.send_feedback(
        view,
        Map.put(draft, "answers", answers),
        "#work-item-questions-open-form"
      )

      line =
        view
        |> Phoenix.LiveViewTest.element("#spend-dialog-line")
        |> Phoenix.LiveViewTest.render()

      {view, line}
    end

    test "a comment opened again by a reply stops no answer at a gate, also of a member who " <>
           "may not comment",
         %{scope: scope} do
      feedback =
        side(@fix_b, @fix_b_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})

      checks =
        side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{
          "event" => "change.checks_failed"
        })

      ctx = at_build_v2!(scope, [checks, feedback])
      %{work_item: work_item, run: run} = ctx
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))

      # A comment on Build, a run's reply, and a person's reply that opens it again.
      stage = [expect_stage: @build]
      draft = %{text: "Round it up."}
      {:ok, _draft} = Feedback.add(scope, reload(work_item), draft, stage)
      {:ok, _sent} = Feedback.send_all(scope, reload(work_item), run.attempt, %{}, stage)
      {sort, registered} = side_run!(scope, ctx)
      assert {:session, %{workflow: "triage-review"}} = before_first(sort)
      reply_as_run!(sort, Repo.reload!(registered))
      :ok = verdict!(sort, "passed")
      assert report(sort, 1) == :end
      exited!(sort, Repo.reload!(registered))
      {:ok, _item} = WorkItems.reply(scope, reload(work_item), run.attempt, "c1", "Not yet.")

      assert {:ok, %{reopened: 1}} =
               Feedback.plan(scope, reload(work_item), run.attempt, %{}, stage)

      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      # In a program, the answers, a new comment and the one that is open again each have
      # their act.
      {decision, sends} = read_decision(scope, work_item)

      assert sends == [
               {"send", "Fix checks", :required, :none},
               {"send-comment", "triage-review", :none, :required},
               {"send-again", "Build", :none, :none}
             ]

      assert for(%{id: "send" <> _, label: label} <- decision.acts, do: label) ==
               ["Send answers", "Send comment", "Send open comments"]

      # Only this person approves Build, so another member may answer, not comment.
      version = Processes.version_for(reload(work_item))
      approvers = %{"members" => [scope.user.id]}

      document =
        update_stage(version.document, @build, &put_in(&1, ["gate", "approvers"], approvers))

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      %{user: other} = member_fixture(scope)
      theirs = workspace_scope(other, scope.workspace)

      {_decision, sends} = read_decision(theirs, work_item)
      assert sends == [{"send", "Fix checks", :required, :none}]
      {view, line} = drafted!(theirs, work_item, %{"q1" => "The unit tests."})
      assert Phoenix.LiveViewTest.has_element?(view, "#work-item-feedback-send", "Send 1 answer")
      assert line =~ "Starts Fix checks on"
      refute line =~ "Build"
      ApiaryWeb.ConnCase.confirm_spend(view)
      assert answered(work_item) == %{"Which check failed?" => "The unit tests."}
      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
    end

    test "in a program, a comment that is open again goes with a new one, and no draft goes " <>
           "with an answer to another process",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      stage = [expect_stage: @build]
      draft = %{text: "Round it up."}

      # Build passes, a comment starts its next run, which replies, and a person's reply
      # opens the comment again.
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      {:ok, _draft} = Feedback.add(scope, reload(work_item), draft, stage)
      {:ok, _sent} = Feedback.send_all(scope, reload(work_item), run.attempt, %{}, stage)
      again = newest_run(work_item)
      registered = claim_listing!(scope, again)
      assert {:session, %{workflow: "implement-changes"}} = before_first(again)
      reply_as_run!(again, Repo.reload!(registered))
      :ok = verdict!(again, "passed")
      assert report(again, 1) == :end
      exited!(again, Repo.reload!(registered))
      {:ok, _item} = WorkItems.reply(scope, reload(work_item), again.attempt, "c1", "Not yet.")

      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      # Another comment, which the person has not sent in the browser.
      {:ok, _draft} = Feedback.add(scope, reload(work_item), draft, stage)
      {decision, sends} = read_decision(scope, work_item)

      assert sends == [
               {"send", "Fix checks", :required, :none},
               {"send-comment", "Build", :none, :optional}
             ]

      assert for(%{id: "send" <> _, label: label} <- decision.acts, do: label) ==
               ["Send answers", "Send comments"]

      assert decide(scope, work_item, decision, "send", [{"q1", "The unit tests."}], nil) == :ok
      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      assert [_draft] = Repo.all(Apiary.WorkItems.FeedbackDraft)
    end

    test "a comment beside answers to the process that reads comments starts one run, which " <>
           "reads both",
         %{scope: scope} do
      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      %{work_item: work_item} = ctx = at_release!(scope, [sort])
      view = on_tab!(scope, work_item)
      ApiaryWeb.ConnCase.send_feedback(view, %{"comment" => "Round the total up."})
      ApiaryWeb.ConnCase.confirm_spend(view)
      first = asks!(scope, ctx, "triage-review", ["Which basket?"])
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      {view, line} = drafted!(scope, work_item, %{"q1" => "The main one."}, "And the tax.")

      assert Phoenix.LiveViewTest.has_element?(
               view,
               "#work-item-feedback-send",
               "Send 1 answer and 1 comment"
             )

      assert line =~ "Starts Sort feedback on"
      refute line =~ "Runs "
      ApiaryWeb.ConnCase.confirm_spend(view)

      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      again = newest_run(work_item)
      assert again.id != first.id
      registered = claim_listing!(scope, again)
      notes = for note <- Stages.run_notes(reload(work_item), again), do: note.note
      assert "And the tax." in notes
      assert answered(work_item) == %{"Which basket?" => "The main one."}
      assert {:session, %{workflow: "triage-review"}} = before_first(again)

      # The comment is read: no other run starts for it.
      :ok = verdict!(again, "passed")
      assert report(again, 1) == :end
      exited!(again, Repo.reload!(registered))
      assert newest_run(work_item).id == again.id
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)
    end

    test "the dialog says each run that a send starts", %{scope: scope} do
      checks =
        side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{
          "event" => "change.checks_failed"
        })

      conflicts =
        side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", %{
          "event" => "change.conflicted"
        })

      sort = side(@two, @two_fix, "Sort feedback", "triage-review", %{"feedback" => "new"})
      %{work_item: work_item} = ctx = at_release!(scope, [checks, conflicts, sort])
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      fact!(ctx.change_request, "change.conflicted")
      Repo.transact(fn -> {:ok, Stages.queue_fact_run(reload(work_item), @fix_b)} end)
      asks!(scope, ctx, "resolve-conflicts", ["Which side wins?"])

      answers = %{"q1" => "The unit tests.", "q2" => "The change."}
      {view, line} = drafted!(scope, work_item, answers, "Round it up.")
      assert line =~ "Starts Fix checks on"
      assert line =~ "Starts Resolve conflicts on"
      assert line =~ ~r/Runs [^.]*\./
      ApiaryWeb.ConnCase.confirm_spend(view)

      assert Enum.sort(for {stage, _row} <- waiting_rows(work_item), do: stage) ==
               Enum.sort([@fix_a_stage, @fix_b_stage, @verify])
    end

    test "a comment left on a stage that escalated since stays unsent, and the answers go", %{
      scope: scope
    } do
      %{work_item: work_item, side: side} = ctx = two_stages_started!(scope)
      stage = [expect_stage: @build]
      {:ok, _draft} = Feedback.add(scope, reload(work_item), %{text: "Round it up."}, stage)
      registered = Repo.reload!(ctx.side_registered)
      push_output!(side, registered, questions_result(["Which check failed?"]))
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(registered))
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @two)

      {view, _line} = drafted!(scope, work_item, %{"q1" => "The unit tests."})
      button = "#work-item-feedback-send"

      assert view |> Phoenix.LiveViewTest.element(button) |> Phoenix.LiveViewTest.render() =~
               ~r/Send 1 answer\s*</

      ApiaryWeb.ConnCase.confirm_spend(view)
      assert waiting_rows(work_item) == [{@two_fix, row}]
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert [%{text: "Round it up."}] = Feedback.list(scope, reload(work_item))
    end

    test "a comment typed before the stage escalated stays typed once the answers go", %{
      scope: scope
    } do
      checks =
        side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", %{
          "event" => "change.checks_failed"
        })

      %{work_item: work_item, run: run} = ctx = at_build_v2!(scope, [checks])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      :ok = verdict!(run, "passed")
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])

      # The stage's state changes while the page is open.
      now = fn state ->
        taken_in = Repo.reload!(work_item).taken_in_work_item_process_id
        rows = from(p in Apiary.WorkItems.WorkItemProcess, where: p.id == ^taken_in)
        {1, _rows} = Repo.update_all(rows, set: [stage_state: state])
        WorkItems.Moves.tell(reload(work_item))
      end

      view = on_tab!(scope, work_item, "questions")
      field = "#work-item-feedback-stage textarea"
      stage = Phoenix.LiveViewTest.element(view, "#work-item-feedback-stage")
      Phoenix.LiveViewTest.render_change(stage, %{"comment" => "Round it up."})
      answers = Phoenix.LiveViewTest.element(view, "#work-item-questions-open-form")
      Phoenix.LiveViewTest.render_change(answers, %{"answers" => %{"q1" => %{"note" => "Unit."}}})
      now.(:escalated)
      refute Phoenix.LiveViewTest.has_element?(view, field)

      view
      |> Phoenix.LiveViewTest.element("#work-item-feedback-send")
      |> Phoenix.LiveViewTest.render_click()

      ApiaryWeb.ConnCase.confirm_spend(view)
      assert answered(work_item) == %{"Which check failed?" => "Unit."}

      now.(:at_gate)
      assert Phoenix.LiveViewTest.has_element?(view, field, "Round it up.")
    end

    # The decision of `work_item` that a member reads in a program on their computer, its
    # Sends as `{id, starts, answers, comment}`.
    defp read_decision(scope, work_item) do
      decision = Decision.read(scope, reload(work_item))

      sends =
        for %{id: "send" <> _rest} = act <- decision.acts,
            do: {act.id, act.starts, act.answers, act.comment}

      {decision, sends}
    end

    defp decide(scope, work_item, decision, act, answers, comment) do
      hold = fn _before, act ->
        with {:ok, _done} <- Repo.transact(fn -> act.(reload(work_item)) end), do: :ok
      end

      answers = for {id, note} <- answers, do: %{"id" => id, "option" => nil, "note" => note}
      asked = %{seen: decision.seen, act: act, answers: answers, comment: comment}
      Decision.decide(scope, reload(work_item), hold, asked)
    end

    test "in a program, one act takes answers and a comment where one run reads both", %{
      scope: scope
    } do
      sort = side(@fix_a, @fix_a_stage, "Sort feedback", "triage-review", %{"feedback" => "new"})
      %{work_item: work_item} = ctx = at_release!(scope, [sort])
      {decision, sends} = read_decision(scope, work_item)
      assert sends == [{"send", "triage-review", :none, :required}]
      assert decide(scope, work_item, decision, "send", [], "Round the total up.") == :ok
      asks!(scope, ctx, "triage-review", ["Which basket?"])
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @fix_a)

      {decision, sends} = read_decision(scope, work_item)
      assert %{kind: :approval, questions: [%{id: "q1", text: "Which basket?"}]} = decision
      assert sends == [{"send", "Sort feedback", :optional, :optional}]
      assert "Send" in for(act <- decision.acts, do: act.label)
      assert decide(scope, work_item, decision, "send", [], nil) == {:error, :invalid}
      answers = [{"q1", "The main one."}]
      assert decide(scope, work_item, decision, "send", answers, "And the tax.") == :ok

      assert waiting_rows(work_item) == [{@fix_a_stage, row}]

      notes =
        for note <- Stages.run_notes(reload(work_item), newest_run(work_item)), do: note.note

      assert "And the tax." in notes
      assert answered(work_item) == %{"Which basket?" => "The main one."}
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)
    end

    test "in a program, answers and a comment that two runs read are two acts", %{scope: scope} do
      event = &%{"event" => &1}
      checks = event.("change.checks_failed")
      conflicts = event.("change.conflicted")

      %{work_item: work_item} =
        ctx =
        at_release!(scope, [
          side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", checks),
          side(@fix_b, @fix_b_stage, "Resolve conflicts", "resolve-conflicts", conflicts),
          side(@two, @two_fix, "Sort feedback", "triage-review", %{"feedback" => "new"})
        ])

      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      fact!(ctx.change_request, "change.conflicted")
      Repo.transact(fn -> {:ok, Stages.queue_fact_run(reload(work_item), @fix_b)} end)
      asks!(scope, ctx, "resolve-conflicts", ["Which side wins?"])

      {decision, sends} = read_decision(scope, work_item)
      assert %{kind: :approval, questions: [_, _]} = decision

      assert [
               {"send", both, :required, :none},
               {"send-comment", "triage-review", :none, :required}
             ] = sends

      assert both |> String.split(", ") |> Enum.sort() == ["Fix checks", "Resolve conflicts"]

      assert ["Send answers", "Send comment"] =
               for(%{id: "send" <> _, label: label} <- decision.acts, do: label)

      # An answer to one starts that one alone; the other still waits.
      assert decide(scope, work_item, decision, "send", [{"q1", "The unit tests."}], nil) == :ok
      assert [{@fix_a_stage, _row}] = waiting_rows(work_item)
      assert answered(work_item) == %{"Which check failed?" => "The unit tests."}

      assert decide(scope, work_item, decision, "send", [{"q2", "Ours."}], nil) ==
               {:error, :changed}
    end

    test "in a program, another process's question is answered while the stage is escalated, " <>
           "and only by a member who may answer",
         %{scope: scope} do
      %{work_item: work_item, side: side} = ctx = two_stages_started!(scope)
      registered = Repo.reload!(ctx.side_registered)
      push_output!(side, registered, questions_result(["Which check failed?"]))
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(registered))
      assert [%{id: row, stage_state: :waiting_answers}] = process_rows(work_item, @two)

      {decision, sends} = read_decision(scope, work_item)
      assert %{kind: :stopped, questions: [%{id: "q1"}]} = decision
      assert [{"send", starts, :required, :none}] = sends
      assert is_binary(starts)

      :ok = Apiary.Edition.put_test_stub(NoAnswerRight)
      assert {%{questions: []}, []} = read_decision(scope, work_item)

      assert decide(scope, work_item, decision, "send", [{"q1", "Unit."}], nil) ==
               {:error, :changed}

      :ok = Apiary.Edition.put_test_stub(Apiary.Edition.module())

      assert decide(scope, work_item, decision, "send", [{"q1", "Unit."}], nil) == :ok
      assert waiting_rows(work_item) == [{@two_fix, row}]
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
    end

    test "in a program, while the stage and another process wait, the answers name both runs, " <>
           "and a comment is another act",
         %{scope: scope} do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, Repo.reload!(ctx.registered), questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert [%{id: row}] = process_rows(work_item, @fix_a)

      {decision, sends} = read_decision(scope, work_item)
      assert %{kind: :answers, questions: [%{id: "q1"}, %{id: "q2"}]} = decision

      assert sends == [
               {"send", "Build, Fix checks", :required, :none},
               {"send-comment", "Build", :none, :required}
             ]

      # An answer to one process starts its run alone.
      assert decide(scope, work_item, decision, "send", [{"q1", "The unit tests."}], nil) == :ok
      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(work_item)
    end

    test "while the stage and another process wait, one answer runs only the row that asked", %{
      scope: scope
    } do
      event = %{"event" => "change.checks_failed"}
      ctx = at_build_v2!(scope, [side(@fix_a, @fix_a_stage, "Fix checks", "fix-checks", event)])
      %{work_item: work_item, run: run} = ctx
      checks_failed!(ctx, "9a8b7c6d5e4f")
      asks!(scope, ctx, "fix-checks", ["Which check failed?"])
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, Repo.reload!(ctx.registered), questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert [%{id: row}] = process_rows(work_item, @fix_a)

      send_on_card!(scope, work_item, %{"Which check failed?" => "The unit tests."})
      assert waiting_rows(work_item) == [{@fix_a_stage, row}]
      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(work_item)
    end

    test "a newer run of a side row leaves the taken-in card's run as it is", %{scope: scope} do
      ctx = at_build_v2!(scope, [two_stages()])
      %{work_item: work_item, run: run} = ctx

      # Build asks a question of its own.
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      push_output!(run, Repo.reload!(ctx.registered), questions_result(["Which basket?"]))
      assert report(run, 1) == :end
      exited!(run, Repo.reload!(ctx.registered))
      assert %WorkItem{stage_state: :waiting_answers} = reload(work_item)

      # A failed check starts the process, whose row moves to Review fix with a newer run.
      checks_failed!(ctx, "2c3d4e5f6a7b")
      side = newest_run(work_item)
      registered = claim_listing!(scope, side)
      assert {:session, %{workflow: "fix-checks"}} = before_first(side)
      :ok = verdict!(side, "passed")
      assert report(side, 1) == :end
      exited!(side, Repo.reload!(registered))
      assert %DispatchRun{stage_id: @two_review} = review = newest_run(work_item)
      assert review.attempt > run.attempt

      # The page lists the side row's run, and its moves name Build's run.
      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())
      assert explore.run.attempt == review.attempt
      assert explore.answer_attempt == run.attempt

      assert {:ok, _work_item} =
               WorkItems.answer(scope, reload(work_item), run.attempt, %{"1" => "The main one."})

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

      # The answers started Build's new run, though the side row's run came in between.
      explore = Apiary.WorkItems.ExploreView.explore(reload(work_item), DateTime.utc_now())
      assert %{stage_id: @build, after_answers: true} = explore.run
      assert explore.run.attempt == review.attempt + 1
    end

    # Deliver, whose last stage Build has gate none, beside the process of `two_stages/0`:
    # Build's run, claimed and handed over, runs its own workflow, and a run of its own ran
    # Fix checks for a failed check. With `fix` "succeeded", Fix checks passed and the
    # row's run of Review fix waits apart; with "failed", the row asks at Fix checks.
    defp done_ready!(scope, fix \\ "succeeded") do
      plan = stage(@plan, "Plan", workflows(["plan-the-build"]), %{"gate" => %{"kind" => "none"}})

      build =
        stage(@build, "Build", workflows(["implement-changes"]), %{
          "shared_run" => true,
          "gate" => %{"kind" => "none"}
        })

      deliver = %{
        "id" => @deliver,
        "name" => "Deliver",
        "start" => %{"take_in" => true},
        "stages" => [plan, build]
      }

      document = %{
        "schema" => "qory.process/v2",
        "machine" => "default",
        "processes" => [deliver, two_stages()]
      }

      assert {:ok, _version} = Processes.save(scope, scope.workspace, document)
      passed = fn run, _registered -> verdict!(run, "passed") end
      work_item = scope |> taken_in_fixture() |> end_run!(passed)
      change_request = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      run = newest_run(work_item)
      registered = claim_listing!(scope, run)
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [state: :handed_over])
      checks_failed!(%{work_item: work_item, change_request: change_request}, "9a8b7c6d5e4f")
      {side, side_registered} = side_run!(scope, %{work_item: work_item, run: run})
      assert {:session, %{workflow: "fix-checks"}} = before_first(side)
      if fix == "succeeded", do: :ok = verdict!(side, "passed")
      assert report(side, 1, fix) == :end
      exited!(side, Repo.reload!(side_registered))
      assert {:session, %{workflow: "implement-changes"}} = before_first(run)
      [row] = process_rows(work_item, @two)

      %{
        work_item: work_item,
        run: run,
        registered: registered,
        change_request: change_request,
        row: row
      }
    end

    # Build's last session passes: Deliver ends at its last stage, and the work item is done.
    defp done!(ctx) do
      :ok = verdict!(ctx.run, "passed")
      assert report(ctx.run, 1) == :end
      assert %WorkItem{state: :closed, stage_state: :done} = reload(ctx.work_item)
    end

    test "done ends the other processes: a run that waits ends, and the queue is told " <>
           "once the end commits",
         %{scope: scope} do
      ctx = done_ready!(scope)
      %{work_item: %{workspace_id: workspace_id}} = ctx
      assert %{stage_id: @two_review, stage_state: :running} = ctx.row
      review = newest_run(ctx.work_item)
      assert %DispatchRun{state: :waiting, work_item_process_id: row_id} = review
      assert row_id == ctx.row.id

      # Build's run exits with its verdict passed: its end ends Deliver at its last stage.
      :ok = Apiary.Dispatches.subscribe(workspace_id)
      :ok = verdict!(ctx.run, "passed")
      exit!(ctx.run, Repo.reload!(ctx.registered))
      settle = fn -> Apiary.Dispatches.Settle.settle(ctx.run.id) end

      # An end that rolls back tells nothing; its told list names the workspace.
      assert {:error, told} = Repo.transact(fn -> Repo.rollback(settle.()) end)
      assert workspace_id in told
      refute_received {Apiary.Dispatches, :changed}
      assert %DispatchRun{state: :waiting} = Repo.reload!(review)

      settle.() |> Apiary.Dispatches.broadcast()
      assert_received {Apiary.Dispatches, :changed}
      assert %WorkItem{state: :closed, stage_state: :done} = reload(ctx.work_item)
      assert %DispatchRun{state: :ended, end_cause: :closed} = Repo.reload!(review)

      assert [%{stage_state: :running, ended_at: %DateTime{}}] =
               process_rows(ctx.work_item, @two)

      assert newest_run(ctx.work_item).id == review.id
    end

    test "done lets a run of another process go on to an end that changes nothing, and a " <>
           "start that waited never runs",
         %{scope: scope} do
      ctx = done_ready!(scope)
      review = newest_run(ctx.work_item)
      registered = claim_listing!(scope, review)
      assert {:session, %{workflow: "review-changes"}} = before_first(review)

      Repo.update_all(from(r in DispatchRun, where: r.id == ^review.id),
        set: [state: :handed_over]
      )

      # A new failed check waits while the row goes on.
      checks_failed!(ctx, "1b2c3d4e5f6a")
      assert newest_run(ctx.work_item).id == review.id

      done!(ctx)
      exited!(ctx.run, Repo.reload!(ctx.registered))
      assert %DispatchRun{state: :handed_over} = Repo.reload!(review)
      assert [%{ended_at: %DateTime{}} = row] = process_rows(ctx.work_item, @two)

      # The run's session ends with no next one, and its end steps nothing.
      :ok = verdict!(review, "escalate")
      assert report(review, 1) == {:error, :run_ended}
      exited!(review, Repo.reload!(registered))

      assert newest_run(ctx.work_item).id == review.id
      assert open_escalations(ctx.work_item) == []
      assert process_rows(ctx.work_item, @two) == [row]
      assert %WorkItem{state: :closed, stage_state: :done} = reload(ctx.work_item)
    end

    test "done resolves the question of another process", %{scope: scope} do
      ctx = done_ready!(scope, "failed")
      assert %{stage_id: @two_fix, stage_state: :escalated, id: row} = ctx.row
      assert open_escalations(ctx.work_item) == [{@two_fix, row}]

      done!(ctx)
      assert open_escalations(ctx.work_item) == []

      assert [%Escalation{resolution: :close}] =
               for(
                 %Escalation{work_item_process_id: ^row} = e <- escalations(ctx.work_item),
                 do: e
               )
    end

    test "Close resolves the question of another process", %{scope: scope} do
      closed = done_ready!(scope, "failed")
      assert open_escalations(closed.work_item) == [{@two_fix, closed.row.id}]
      assert {:ok, _work_item} = WorkItems.close(scope, reload(closed.work_item))
      assert open_escalations(closed.work_item) == []
      assert [%{ended_at: %DateTime{}}] = process_rows(closed.work_item, @two)
    end
  end
end

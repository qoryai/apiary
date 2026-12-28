defmodule Apiary.Stages.PerTargetSharedRunTest do
  # A stage after Explore with `shared_run: true`, as the software factory's Build and
  # Verify have, of a work item with two targets: each target's run runs each of its
  # sessions, whatever the other target's run does meanwhile, and the stage steps once
  # every target's run has its result (`Apiary.Stages`).
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Dispatches, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.Run
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @findings [%{"text" => "The export has no PDF.", "action" => "run_again"}]

  setup do
    %{scope: scope} = sign_up_fixture()
    save!(scope)
    web = destination_fixture(scope, %{path: "acme/shop-web"})
    api = destination_fixture(scope, %{path: "acme/shop-api"})
    work_item = explore_gate_fixture(scope)

    {:ok, _work_item} =
      WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
        {web, "The page shows the export."},
        {api, "The API makes the PDF."}
      ])

    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
    [web_run, api_run] = runs(work_item, @build)
    assert {web_run.target_id, api_run.target_id} == {web.id, api.id}
    %{scope: scope, work_item: work_item, web: web, api: api, web_run: web_run, api_run: api_run}
  end

  # Explore at a person's gate; Build, a plan, checks where the work item has a mockup, as
  # it has not here, then a loop of an implementation and its review, 2 rounds, gate none;
  # Verify, the demos and the check. A review, the demos and the check each return to Build
  # at most 2 times.
  defp save!(scope) do
    stage = fn id, name, sequence, extra ->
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

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.(@explore, "Explore", [%{"workflow" => "explore-a-ticket"}], %{
            "outputs" => [
              %{"type" => "proposal", "required" => true},
              %{"type" => "mockup", "required" => false}
            ]
          }),
          stage.(
            @build,
            "Build",
            [
              %{"workflow" => "plan-the-build"},
              %{"workflow" => "write-acceptance-checks", "when" => %{"input" => "mockup"}},
              %{
                "loop" => %{
                  "rounds" => 2,
                  "body" => [
                    %{"workflow" => "implement-changes"},
                    %{
                      "workflow" => "review-changes",
                      "return" => %{"stage" => @build, "limit" => 2}
                    }
                  ]
                }
              }
            ],
            %{"shared_run" => true, "gate" => %{"kind" => "none"}}
          ),
          stage.(
            @verify,
            "Verify",
            [
              %{
                "workflow" => "record-demos",
                "return" => %{"stage" => @build, "limit" => 2}
              },
              %{
                "workflow" => "verify-a-ticket",
                "return" => %{"stage" => @build, "limit" => 2}
              }
            ],
            %{"shared_run" => true}
          )
        ]
      })
  end

  defp runs(work_item, stage_id),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.stage_id == ^stage_id,
          order_by: r.attempt
      )

  defp reload(work_item), do: Stages.at_row(Repo.get!(WorkItem, work_item.id))

  # A machine claims `run`, which waits: its claim keeps its sessions.
  defp claim!(scope, run) do
    assert %DispatchRun{state: :waiting} = Repo.reload!(run)

    {:ok, :ok} =
      Repo.transact(fn ->
        Repo.insert!(
          %RunHarness{
            dispatch_run_id: run.id,
            state: :resolved,
            origin: :none,
            access_level: :read
          },
          on_conflict: :nothing
        )

        Apiary.RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: run.id})

        {1, _rows} =
          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id), set: [state: :claimed])

        {:ok, Stages.claim_sessions!(run, %{})}
      end)

    run
  end

  # Session `number` of `run` stores `verdict` and ends: the workflow of the session that
  # comes next, `:end`, or the error.
  defp session!(run, number, verdict, points \\ nil) do
    {:ok, _version} = push_verdict(run, verdict, points)

    case Stages.next_session(run, %{session: number, state: "succeeded", reason: nil}) do
      {:session, %{workflow: workflow}} -> workflow
      other -> other
    end
  end

  defp push_verdict(run, verdict, points \\ nil) do
    document =
      if points, do: %{"verdict" => verdict, "points" => points}, else: %{"verdict" => verdict}

    Stages.Artifacts.push_json(
      {:run, run},
      Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
      "verdict",
      document,
      stage_id: run.stage_id
    )
  end

  # `run` asks `questions` in its session `number`, and ends.
  defp ask!(run, number, questions) do
    push_result!(
      run,
      Repo.get_by!(Run, dispatch_run_id: run.id),
      questions_result(questions)
    )

    assert Stages.next_session(run, %{session: number, state: "succeeded", reason: nil}) == :end
    end_run_of_queue!(run, nil)
  end

  # Session `number` of `run` fails, and the run ends.
  defp fail!(run, number) do
    assert Stages.next_session(run, %{session: number, state: "failed", reason: nil}) == :end
    end_run_of_queue!(run, nil)
  end

  # Both runs of Build are claimed, and the web app's has passed its plan.
  defp web_ahead!(ctx) do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)
    assert session!(ctx.web_run, 1, "passed") == "implement-changes"
  end

  # The runs of Build's sequence after the first two, by target: where each starts.
  defp again(ctx) do
    assert [_web, _api | again] = runs(ctx.work_item, @build)
    for %{list_entry_id: nil} = run <- again, do: {run.target_id, run.workflow}
  end

  # Every session of a run of Build passes at once, and the run ends.
  defp build!(run) do
    assert session!(run, 1, "passed") == "implement-changes"
    assert session!(run, 2, "changes-requested") == "review-changes"
    assert session!(run, 3, "passed") == :end
    end_run_of_queue!(run, nil)
  end

  defp verify_started!(work_item, targets) do
    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
    started = Enum.filter(runs(work_item, @verify), &(&1.state == :waiting))
    assert Enum.map(started, & &1.target_id) == Enum.map(targets, & &1.id)
    started
  end

  test "a run that goes on runs each of its sessions after the other target's run ended", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)

    build!(ctx.web_run)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
    assert runs(ctx.work_item, @verify) == []

    build!(ctx.api_run)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "a run that waits is claimed and runs after the other target's run ended", ctx do
    claim!(ctx.scope, ctx.web_run)
    build!(ctx.web_run)

    assert Repo.reload!(ctx.api_run).end_cause == nil
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

    claim!(ctx.scope, ctx.api_run)
    build!(ctx.api_run)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "each run counts the rounds of the loop that it ran", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)

    assert session!(ctx.web_run, 1, "passed") == "implement-changes"
    assert session!(ctx.api_run, 1, "passed") == "implement-changes"
    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 3, "changes-requested", @findings) == "implement-changes"
    assert session!(ctx.api_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.api_run, 3, "changes-requested", @findings) == "implement-changes"
    assert session!(ctx.web_run, 4, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 5, "passed") == :end
    end_run_of_queue!(ctx.web_run, nil)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

    assert session!(ctx.api_run, 4, "changes-requested") == "review-changes"
    assert session!(ctx.api_run, 5, "passed") == :end
    end_run_of_queue!(ctx.api_run, nil)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "a return of Verify and Request changes at its gate give each target its run", ctx do
    for run <- [ctx.web_run, ctx.api_run] do
      claim!(ctx.scope, run)
      build!(run)
    end

    [web_run, api_run] = verify_started!(ctx.work_item, [ctx.web, ctx.api])
    claim!(ctx.scope, web_run)
    assert session!(web_run, 1, "passed") == "verify-a-ticket"
    assert session!(web_run, 2, "changes-requested", @findings) == :end
    end_run_of_queue!(web_run, nil)

    # The API's run checks its target before the work item returns.
    assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(ctx.work_item)
    claim!(ctx.scope, api_run)
    assert session!(api_run, 1, "passed") == "verify-a-ticket"
    assert session!(api_run, 2, "passed") == :end
    end_run_of_queue!(api_run, nil)

    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
    assert [_web, _api, again] = runs(ctx.work_item, @build)
    assert again.target_id == ctx.web.id
    claim!(ctx.scope, again)
    build!(again)

    [checked] = verify_started!(ctx.work_item, [ctx.web])
    claim!(ctx.scope, checked)
    assert session!(checked, 1, "passed") == "verify-a-ticket"
    assert session!(checked, 2, "passed") == :end
    work_item = end_run_of_queue!(checked, nil)
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

    {:ok, _work_item} =
      Stages.request_changes(ctx.scope, work_item, "Add the PDF.", nil, expect_stage: @verify)

    assert [_, _, _, web_run, api_run] = runs(ctx.work_item, @build)
    claim!(ctx.scope, web_run)
    claim!(ctx.scope, api_run)
    build!(api_run)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
    build!(web_run)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  # Verify's runs, once Build passed: the API's passes, and the web app's asks a question
  # with a recommended option in its session `number`, 1 for the demos and 2 for the check.
  defp asked_at_verify!(ctx, number) do
    for run <- [claim!(ctx.scope, ctx.web_run), claim!(ctx.scope, ctx.api_run)], do: build!(run)
    [web, api] = verify_started!(ctx.work_item, [ctx.web, ctx.api])
    claim!(ctx.scope, web)
    claim!(ctx.scope, api)
    assert session!(api, 1, "passed") == "verify-a-ticket"
    assert session!(api, 2, "passed") == :end
    end_run_of_queue!(api, nil)
    if number == 2, do: assert(session!(web, 1, "passed") == "verify-a-ticket")

    ask!(web, number, [
      %{
        "question" => "Which browsers?",
        "options" => [
          %{"title" => "All", "explanation" => "It fits.", "recommended" => true},
          %{"title" => "One", "explanation" => "It waits."}
        ]
      }
    ])

    assert %WorkItem{stage_id: @verify, stage_state: :waiting_answers} = reload(ctx.work_item)
    {reload(ctx.work_item), max(web.attempt, api.attempt)}
  end

  test "the recommended option of one target's question approves the stage at once", ctx do
    {work_item, attempt} = asked_at_verify!(ctx, 2)
    assert Stages.on_answers(work_item) == %{"q1" => "All"}
    answers = [%{"id" => "q1", "option" => "All", "note" => nil}]

    assert {:ok, %WorkItem{stage_state: :done}} =
             Stages.approve(ctx.scope, work_item, nil,
               expect_stage: @verify,
               answers: answers,
               attempt: attempt
             )

    assert length(runs(work_item, @verify)) == 2
  end

  test "no option approves the stage while a workflow of a target's run is left", ctx do
    {work_item, _attempt} = asked_at_verify!(ctx, 1)
    assert Stages.on_answers(work_item) == nil
  end

  test "a run whose question waits for an answer lets the other target's run go on, and the answer runs it alone",
       ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)

    assert session!(ctx.web_run, 1, "passed") == "implement-changes"

    push_result!(
      ctx.web_run,
      Repo.get_by!(Run, dispatch_run_id: ctx.web_run.id),
      questions_result()
    )

    report = %{session: 2, state: "succeeded", reason: nil}
    assert Stages.next_session(ctx.web_run, report) == :end
    end_run_of_queue!(ctx.web_run, nil)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

    work_item = build!(ctx.api_run)
    assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item

    {:ok, _work_item} =
      WorkItems.answer(ctx.scope, work_item, ctx.api_run.attempt, %{"1" => "a", "2" => "b"})

    assert [_web, _api, again] = runs(ctx.work_item, @build)
    assert {again.target_id, again.workflow} == {ctx.web.id, "implement-changes"}
    claim!(ctx.scope, again)
    assert session!(again, 1, "changes-requested") == "review-changes"
    assert session!(again, 2, "passed") == :end
    end_run_of_queue!(again, nil)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "a run that stopped stops the stage once the other target's run ended", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)

    assert session!(ctx.web_run, 1, "passed") == "implement-changes"
    failed = %{session: 2, state: "failed", reason: nil}
    assert Stages.next_session(ctx.web_run, failed) == :end
    end_run_of_queue!(ctx.web_run, nil)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

    # Its sessions ended, so no run continues it, also where it asked for variables.
    assert {:ok, {:error, :not_requeued}} =
             Repo.transact(fn ->
               run = Repo.reload!(ctx.web_run)
               {:ok, Dispatches.requeue_for_variables(run, ["SITE_URL"])}
             end)

    work_item = build!(ctx.api_run)
    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
    assert {work_item.stage_entry, work_item.loop_entry} == {2, 0}

    assert [%Escalation{cause: :run_stopped, run_id: run_id}] =
             Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id)

    assert run_id == ctx.web_run.id
  end

  test "a run at the loop's last round does not stop at another target's open finding", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)
    number = blocking_finding!(ctx.api_run, "The total is wrong")

    assert session!(ctx.web_run, 1, "passed") == "implement-changes"
    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 3, "changes-requested") == "implement-changes"
    assert session!(ctx.web_run, 4, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 5, "changes-requested", @findings) == :end
    end_run_of_queue!(ctx.web_run, nil)

    Repo.update_all(from(f in Apiary.Findings.Finding, where: f.number == ^number),
      set: [state: "fixed"]
    )

    build!(ctx.api_run)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "a run passes with another target's finding open, and the stage ends once it is fixed",
       ctx do
    web_ahead!(ctx)
    number = blocking_finding!(ctx.api_run, "The total is wrong")

    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 3, "changes-requested") == "implement-changes"
    assert session!(ctx.web_run, 4, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 5, "passed") == :end
    end_run_of_queue!(ctx.web_run, nil)

    assert session!(ctx.api_run, 1, "passed") == "implement-changes"
    assert session!(ctx.api_run, 2, "changes-requested") == "review-changes"

    assert {:error, {:open_blocking_findings, %{count: 1}}} = push_verdict(ctx.api_run, "passed")

    Repo.update_all(from(f in Apiary.Findings.Finding, where: f.number == ^number),
      set: [state: "fixed"]
    )

    assert session!(ctx.api_run, 3, "passed") == :end
    end_run_of_queue!(ctx.api_run, nil)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "a finding open on one target holds the stage once every run passed", ctx do
    web_ahead!(ctx)
    assert session!(ctx.api_run, 1, "passed") == "implement-changes"
    assert session!(ctx.api_run, 2, "changes-requested") == "review-changes"
    {:ok, _version} = push_verdict(ctx.api_run, "passed")
    blocking_finding!(ctx.api_run, "The total is wrong")
    report = %{session: 3, state: "succeeded", reason: nil}
    assert Stages.next_session(ctx.api_run, report) == :end
    end_run_of_queue!(ctx.api_run, nil)

    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 3, "passed") == :end
    work_item = end_run_of_queue!(ctx.web_run, nil)

    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
    assert runs(ctx.work_item, @verify) == []
  end

  test "with one target, a finding on the target of another change request refuses passed",
       ctx do
    web_ahead!(ctx)
    blocking_finding!(ctx.api_run, "The total is wrong")
    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"

    Repo.delete_all(
      from t in WorkItemTarget,
        where: t.work_item_id == ^ctx.work_item.id and t.target_id == ^ctx.api.id
    )

    assert {:error, {:open_blocking_findings, %{count: 1}}} = push_verdict(ctx.web_run, "passed")
  end

  for {session, workflow} <- [{0, "plan-the-build"}, {2, "review-changes"}] do
    test "a conflict in one target's run after session #{session} runs that target alone again",
         ctx do
      starts_fixture(ctx.scope.workspace, [
        %{
          "id" => "resolve-conflicts",
          "workflow" => "resolve-conflicts",
          "when" => %{"event" => "change.conflicted"}
        }
      ])

      claim!(ctx.scope, ctx.web_run)
      claim!(ctx.scope, ctx.api_run)

      if unquote(session) == 2 do
        assert session!(ctx.web_run, 1, "passed") == "implement-changes"
        {:ok, _version} = push_verdict(ctx.web_run, "changes-requested")
      end

      assert Stages.next_session(ctx.web_run, %{
               session: unquote(session),
               state: if(unquote(session) == 2, do: "succeeded"),
               reason: nil,
               base: "conflicted"
             }) == :end

      assert again(ctx) == [{ctx.web.id, unquote(workflow)}]
      build!(ctx.api_run)
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)
      assert again(ctx) == [{ctx.web.id, unquote(workflow)}]
    end
  end

  test "runs that stopped at different places start again at the earliest", ctx do
    web_ahead!(ctx)
    fail!(ctx.web_run, 2)
    work_item = fail!(ctx.api_run, 1)
    assert %WorkItem{stage_state: :escalated, stage_entry: 0} = work_item

    {:ok, _work_item} =
      Stages.resolve_escalation(ctx.scope, work_item, :another_round, nil, expect_stage: @build)

    assert again(ctx) == [{ctx.web.id, "plan-the-build"}, {ctx.api.id, "plan-the-build"}]
  end

  test "runs that asked at different places start again at the earliest", ctx do
    web_ahead!(ctx)
    ask!(ctx.web_run, 2, ["Which font?"])
    work_item = ask!(ctx.api_run, 1, ["Which format?"])
    assert %WorkItem{stage_state: :waiting_answers, stage_entry: 0} = work_item

    {:ok, _work_item} =
      WorkItems.answer(ctx.scope, work_item, ctx.api_run.attempt, %{"1" => "a", "2" => "b"})

    assert again(ctx) == [{ctx.web.id, "plan-the-build"}, {ctx.api.id, "plan-the-build"}]
  end

  test "a run with no target stops at its question", ctx do
    Repo.delete_all(from t in WorkItemTarget, where: t.work_item_id == ^ctx.work_item.id)
    Repo.delete!(ctx.api_run)
    run = ctx.web_run |> Ecto.Changeset.change(target_id: nil) |> Repo.update!()

    claim!(ctx.scope, run)
    ask!(run, 1, ["Which font?"])
    assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = reload(ctx.work_item)
  end

  test "a run that continues a paused run counts for its target", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)
    assert session!(ctx.api_run, 1, "passed") == "implement-changes"

    {:ok, continuation} =
      Repo.transact(fn ->
        Repo.one!(from w in WorkItem, where: w.id == ^ctx.work_item.id, lock: "FOR UPDATE")

        Repo.reload!(ctx.api_run)
        |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
        |> Repo.update!()

        Dispatches.requeue_for_pause(Repo.reload!(ctx.api_run), nil, nil)
      end)

    assert {continuation.stage_entry, continuation.loop_entry} == {2, 0}
    build!(ctx.web_run)
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

    claim!(ctx.scope, continuation)
    assert session!(continuation, 1, "changes-requested") == "review-changes"
    assert session!(continuation, 2, "passed") == :end
    end_run_of_queue!(continuation, nil)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
  end

  test "runs that return from Verify at different entries each return at theirs", ctx do
    for run <- [ctx.web_run, ctx.api_run] do
      claim!(ctx.scope, run)
      build!(run)
    end

    [web_run, api_run] = verify_started!(ctx.work_item, [ctx.web, ctx.api])
    claim!(ctx.scope, web_run)
    claim!(ctx.scope, api_run)
    assert session!(web_run, 1, "passed") == "verify-a-ticket"
    assert session!(web_run, 2, "changes-requested", @findings) == :end
    assert session!(api_run, 1, "changes-requested", @findings) == :end
    end_run_of_queue!(web_run, nil)
    end_run_of_queue!(api_run, nil)

    assert Enum.map([web_run, api_run], &Repo.reload!(&1).returned_entry) == [1, 0]
    assert [_web, _api, web, api] = runs(ctx.work_item, @build)
    assert {web.target_id, api.target_id} == {ctx.web.id, ctx.api.id}
  end

  test "a stage that runs again after a return has the reasons of both targets' runs", ctx do
    for run <- [ctx.web_run, ctx.api_run] do
      claim!(ctx.scope, run)
      build!(run)
    end

    assert Stages.sent_back(reload(ctx.work_item)) == nil

    [web_run, api_run] = verify_started!(ctx.work_item, [ctx.web, ctx.api])
    claim!(ctx.scope, web_run)
    claim!(ctx.scope, api_run)
    [web, api] = for r <- [web_run, api_run], do: Repo.get_by!(Run, dispatch_run_id: r.id)

    blocking_finding!(web_run, "The total is wrong", web.id)
    assert session!(web_run, 1, "changes-requested") == :end
    assert session!(api_run, 1, "passed") == "verify-a-ticket"
    assert session!(api_run, 2, "changes-requested", @findings) == :end
    end_run_of_queue!(web_run, nil)
    end_run_of_queue!(api_run, nil)

    total = %{severity: "blocking", text: "The total is wrong."}
    pdf = %{severity: nil, text: "The export has no PDF."}

    # Each session of both runs of Build has them.
    assert [_web, _api, web_again, api_again] = runs(ctx.work_item, @build)
    claim!(ctx.scope, web_again)
    assert session!(web_again, 1, "passed") == "implement-changes"

    assert %{from: [@verify], reasons: [^total, ^pdf]} =
             Stages.sent_back(reload(ctx.work_item))

    # Each run that returned has what it found alone.
    assert Stages.run_sent_back(web) == %{stage: "Build", reasons: [total]}
    assert Stages.run_sent_back(api) == %{stage: "Build", reasons: [pdf]}

    # Build passes its gate, so the next round has none.
    assert session!(web_again, 2, "changes-requested") == "review-changes"
    assert session!(web_again, 3, "passed") == :end
    end_run_of_queue!(web_again, nil)
    claim!(ctx.scope, api_again)
    build!(api_again)
    verify_started!(ctx.work_item, [ctx.web, ctx.api])
    assert Stages.sent_back(reload(ctx.work_item)) == nil
  end

  test "a run that used its rounds does not hide the return of another target's run", ctx do
    claim!(ctx.scope, ctx.web_run)
    claim!(ctx.scope, ctx.api_run)

    assert session!(ctx.web_run, 1, "passed") == "implement-changes"
    assert session!(ctx.web_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 3, "changes-requested") == "implement-changes"
    assert session!(ctx.web_run, 4, "changes-requested") == "review-changes"
    assert session!(ctx.web_run, 5, "changes-requested", @findings) == :end
    end_run_of_queue!(ctx.web_run, nil)

    go_back = [%{"text" => "The plan misses the PDF.", "action" => "go_back"}]
    assert session!(ctx.api_run, 1, "passed") == "implement-changes"
    assert session!(ctx.api_run, 2, "changes-requested") == "review-changes"
    assert session!(ctx.api_run, 3, "changes-requested", go_back) == :end
    work_item = end_run_of_queue!(ctx.api_run, nil)

    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert Repo.reload!(ctx.api_run).returned_to == @build
    assert Repo.reload!(ctx.web_run).returned_to == nil
    assert length(runs(ctx.work_item, @build)) == 4
  end

  test "an entry that both runs pass over is recorded once", ctx do
    for run <- [ctx.web_run, ctx.api_run] do
      claim!(ctx.scope, run)
      assert session!(run, 1, "passed") == "implement-changes"
    end

    assert [%{workflow: "write-acceptance-checks"}] = Stages.skips(reload(ctx.work_item))
  end
end

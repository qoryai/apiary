defmodule Apiary.WorkflowEndToEndTest do
  # One work item through Deliver, the taken-in process of a `qory.process/v2` file whose stages
  # are those of the software type's default, with no stub: a gateway claims, attaches and ends
  # each run and signs every run API request through the whole endpoint; people act through the
  # stage runner (`Apiary.Stages`) and the process versions (`Apiary.Processes`); artifacts are
  # stored in the real tables and store (`Apiary.Artifacts`).
  #
  # Each test drives the steps before it again, then the step it is named for:
  #
  #   1. Dana saves version 2, the file with the process Deliver. Take in: Explore's run is
  #      queued under version 2, on Deliver's row of the work item.
  #   2. The run's documents name Deliver and Explore. The run reads its work item, pushes a
  #      proposal, and ends; Explore reaches its gate.
  #   3. Dana saves version 3, in which Shape runs a workflow and has a required output,
  #      and Build reads the criteria and has a loop and an output, and assigns the work
  #      item to it. Dana confirms Explore; Shape's run pushes acceptance criteria and
  #      ends; Shape is at its gate. Dana approves Shape; Build is entered with the
  #      criteria as its input.
  #   4. A Build run pushes a walkthrough and gives `changes-requested`; the second round
  #      gives `passed`. The Exists check passes, and Build is at its gate.
  #   5. Dana requests changes; the next run stops, and Build escalates (`run_stopped`).
  #      Dana runs another round with a note, which starts the loop at round 1 again,
  #      and the next run reads the note.
  #   6. That run gives `changes-requested`. Dana saves version 4; the run queued for round
  #      2 moves to version 4.
  #
  # Test 7 drives steps 1 and 2, then step 7: Dana saves version 3, in which Build runs
  # capture-demo once, outside a loop. Build's run pushes a walkthrough and ends with no
  # verdict; Build escalates (`run_stopped`), and Dana accepts the walkthrough as it is.
  #
  # Test 8 drives steps 1 and 2, then step 8: Dana saves version 3, in which Shape runs
  # shape-a-ticket and requires a spec and acceptance criteria. Shape's run pushes a spec alone
  # and passes; Shape escalates with the point "Shape wrote no acceptance criteria.", and the
  # page shows no Accept as it is. Run another round's run pushes the criteria, and Shape reaches
  # its gate, where Approve works with the optional outputs still missing.
  #
  # Not async: the store's folder and the modules the stage runner and the run API call
  # are the application's settings.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.WorkflowEndToEnd

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  @moduletag needs: [:workflow_model, :factory]
  @moduletag :tmp_dir

  # The process Deliver of the software factory's file, and the stages of the software
  # type's default process (`Apiary.Processes`).
  @deliver "pr_7whv0xsbsg"
  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"

  @title "Add gift cards to the Web shop checkout"

  setup %{tmp_dir: tmp_dir} do
    # The real modules: the store in a folder of this test, and no stand-in for
    # `Apiary.Artifacts`, `Apiary.Processes` or `Apiary.Features` in the stage runner or
    # the run API, whatever the configuration of the suite sets.
    put_env(:artifacts_dir, Path.join(tmp_dir, "store"))
    put_env(Apiary.Stages.Artifacts, Apiary.Artifacts)
    put_env(ApiaryWeb.Contract.RunApi.Boundary, [])

    unique = System.unique_integer([:positive])

    %{scope: scope} =
      sign_up_fixture(%{email: "dana-#{unique}@example.com", organisation_name: "Acme #{unique}"})

    %{scope: scope, place: Apiary.DispatchedRunsFixtures.handover_place_fixture(scope)}
  end

  ## The tests

  test "1. a take in queues Explore's run of Deliver under the saved file", ctx do
    step_1(ctx)
  end

  test "2. the run reads its work item, pushes a proposal and ends; Explore is at its gate",
       ctx do
    ctx |> step_1() |> step_2()
  end

  test "3. Shape's run makes the acceptance criteria; Shape's approval starts Build", ctx do
    ctx |> step_1() |> step_2() |> step_3()
  end

  test "4. changes-requested runs a second round; passed and the Exists check open the gate",
       ctx do
    ctx |> step_1() |> step_2() |> step_3() |> step_4()
  end

  test "5. a stopped run escalates; another round with a note reaches the next run", ctx do
    ctx |> step_1() |> step_2() |> step_3() |> step_4() |> step_5()
  end

  test "6. a version saved while a run waits moves the run", ctx do
    ctx |> step_1() |> step_2() |> step_3() |> step_4() |> step_5() |> step_6()
  end

  test "7. a run outside a loop that ends with no verdict escalates run_stopped", ctx do
    ctx |> step_1() |> step_2() |> step_7()
  end

  test "8. a run that stored no acceptance criteria: no Accept as it is; another round writes them",
       ctx do
    ctx |> step_1() |> step_2() |> step_8()
  end

  ## The steps

  # 1. Dana saves version 2: a `qory.process/v2` file whose process Deliver starts at take
  # in, with the stages of version 1, the copy of the software type's default. Take in: the
  # work item enters Explore on Deliver's row, and explore-a-ticket's first round is
  # queued under version 2.
  defp step_1(ctx) do
    default = Processes.current(ctx.scope.workspace)
    assert %{number: 1, author_id: nil} = default
    assert default.document == Processes.default_document(ctx.scope.workspace)

    {:ok, first} = Processes.save(ctx.scope, ctx.scope.workspace, file(default.document))
    assert %{number: 2, status: :current} = first

    ticket =
      Apiary.WorkItemsFixtures.backlog_ticket_fixture(ctx.scope, %{
        title: @title,
        body: "Acme customers want to pay part of an order with a gift card.",
        filed_by_name: "Dana"
      })

    {:ok, taken} = WorkItems.take_in(ctx.scope, ticket.public_id)
    work_item = Apiary.WorkItemsFixtures.confirmed_target!(taken)
    assert Processes.version_for(work_item).id == first.id
    assert_place(work_item, @explore, :running, 1)

    assert %WorkItemProcess{process_id: @deliver, stage_id: @explore} =
             Repo.get!(WorkItemProcess, work_item.taken_in_work_item_process_id)

    assert [run] = runs(work_item)

    assert %DispatchRun{
             state: :waiting,
             workflow: "explore-a-ticket",
             stage_id: @explore,
             round: 1
           } = run

    assert run.process_version_id == first.id

    Map.merge(ctx, %{work_item: work_item, first: first})
  end

  # 2. The gateway claims and attaches explore-a-ticket's run, whose documents name Deliver
  # and Explore and the take in that started it. The run reads its work item, pushes a
  # proposal, and ends; with no question open, Explore goes on to its Exists check and its
  # gate.
  defp step_2(ctx) do
    run = claim!(ctx)

    assert %{"process" => %{"id" => @deliver, "stage" => @explore}, "trigger" => "take_in"} =
             documents(run)

    snapshot = json_response(read!(ctx, run, "/work-item"), 200)
    assert snapshot["version"] == 1
    assert snapshot["work_item"]["id"] == ctx.work_item.public_id

    assert snapshot["run"] == %{
             "id" => run.run_id,
             "number" => run.number,
             "workflow" => "explore-a-ticket",
             "round" => 1,
             "can_return" => false
           }

    assert snapshot["stage"] == %{
             "id" => @explore,
             "name" => "Explore",
             "slug" => "explore",
             "round" => 1,
             "rounds" => nil,
             "state" => "running",
             "criteria_locked" => false
           }

    assert snapshot["inputs"] == []
    refute Map.has_key?(snapshot, "answers")

    assert snapshot["outputs"] == [
             %{"type" => "proposal", "required" => true, "version" => nil, "check" => "missing"}
           ]

    assert snapshot["ticket"]["title"] == @title
    assert snapshot["verdict"] == nil
    assert snapshot["notes"] == []

    proposal = proposal()

    pushed =
      json_response(
        write!(ctx, run, "/artifacts", push_body("proposal", "proposal.md", proposal)),
        201
      )

    assert %{"type" => "proposal", "name" => "main", "version" => %{"number" => 1}} =
             pushed["artifact"]

    verdict!(ctx, run, %{"verdict" => "passed"})
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert_place(work_item, @explore, :at_gate, 1)

    # A run reads its work item's artifacts after it ends: the proposal it pushed, and its
    # verdict.
    index = json_response(read!(ctx, run, "/artifacts"), 200)
    assert %{"newest_version" => 1} = artifact(index, "proposal")
    assert %{"newest_version" => 1} = artifact(index, "verdict")

    for version <- artifact(index, "proposal")["versions"] do
      assert version["writer"] == %{
               "kind" => "run",
               "run_id" => run.run_id,
               "workflow" => "explore-a-ticket"
             }

      assert version["stage_id"] == @explore
    end

    status = Stages.status(work_item, ctx.scope)
    assert [%{type: "proposal", check: :passed, version: %{number: 1}}] = status.outputs
    assert status.gate.approvable?

    Map.put(ctx, :work_item, work_item)
  end

  # 3. Dana saves version 3, whose Shape runs shape-a-ticket and must output acceptance
  # criteria, and whose Build reads them and runs a loop of capture-demo that must write an
  # walkthrough. The work item is in it at once. Dana confirms Explore's proposal at its
  # gate: Shape's run is queued. The run pushes the criteria through the run API and gives
  # `passed`, and Shape waits at its gate. Dana approves Shape: Build is entered with its
  # input.
  defp step_3(ctx) do
    %{scope: scope} = ctx

    {:ok, second} = Processes.save(scope, scope.workspace, build_document(ctx.first.document))
    assert %{number: 3, status: :current} = second
    assert Processes.get_version!(ctx.first.id).status == :past

    work_item = reload(ctx.work_item)
    assert Processes.version_for(work_item).id == second.id
    assert_place(work_item, @explore, :at_gate, 1)

    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
    work_item = reload(work_item)
    assert_place(work_item, @shape, :running, 1)
    assert Processes.version_for(work_item).id == second.id

    assert %DispatchRun{state: :waiting, workflow: "shape-a-ticket", stage_id: @shape} =
             newest_run(work_item)

    # The approval covers the newest proposal, the one the run pushed.
    proposal = Artifacts.newest(work_item, "proposal")
    assert proposal.number == 1

    assert [%GateDecision{kind: :approve, versions: [proposal_id]}] =
             decisions(work_item, @explore)

    assert proposal_id == proposal.public_id

    # Shape's run pushes the criteria, its required output, and gives `passed`.
    run = claim!(ctx)

    body =
      push_body(
        "acceptance-criteria",
        "acceptance-criteria.json",
        Apiary.StagesFixtures.criteria_document()
      )

    assert %{"artifact" => %{"type" => "acceptance-criteria", "version" => %{"number" => 1}}} =
             json_response(write!(ctx, run, "/artifacts", body), 201)

    verdict!(ctx, run, %{"verdict" => "passed"})
    end_run!(ctx, run)

    work_item = reload(work_item)
    assert_place(work_item, @shape, :at_gate, 1)
    criteria = Artifacts.newest(work_item, "acceptance-criteria")
    assert %{number: 1, writer: :run, stage_id: @shape} = criteria

    status = Stages.status(work_item, scope)
    assert status.missing_outputs == []
    assert [%{type: "acceptance-criteria", check: :passed}] = status.outputs
    assert status.gate.approvable?

    {:ok, _work_item} =
      Stages.approve(scope, work_item, "Agreed with the Web shop team.", expect_stage: @shape)

    work_item = reload(work_item)
    assert_place(work_item, @build, :running, 1)

    assert [%GateDecision{kind: :approve, versions: versions}] = decisions(work_item, @shape)

    assert criteria.public_id in versions

    assert %DispatchRun{
             state: :waiting,
             workflow: "capture-demo",
             stage_id: @build,
             round: 1
           } = run = newest_run(work_item)

    assert run.process_version_id == second.id

    Map.merge(ctx, %{work_item: work_item, second: second, criteria: criteria})
  end

  # 4. Build's first run reads the approved criteria, pushes a walkthrough and gives
  # `changes-requested`: the loop's ring of one workflow starts round 2. The second run
  # pushes the next walkthrough and gives `passed`: the loop ends, the Exists check of the
  # walkthrough passes, and Build waits at its gate.
  defp step_4(ctx) do
    run = claim!(ctx)
    snapshot = json_response(read!(ctx, run, "/work-item"), 200)

    assert snapshot["run"] == %{
             "id" => run.run_id,
             "number" => run.number,
             "workflow" => "capture-demo",
             "round" => 1,
             "can_return" => false
           }

    assert snapshot["stage"] == %{
             "id" => @build,
             "name" => "Build",
             "slug" => "build",
             "round" => 1,
             "rounds" => 3,
             "state" => "running",
             # Shape, before Build, lists the acceptance criteria among its outputs.
             "criteria_locked" => true
           }

    assert snapshot["inputs"] == [
             %{
               "type" => "acceptance-criteria",
               "required" => true,
               "version" => %{"id" => ctx.criteria.public_id, "number" => 1}
             }
           ]

    assert snapshot["outputs"] == [
             %{
               "type" => "walkthrough",
               "required" => true,
               "version" => nil,
               "check" => "missing"
             }
           ]

    pushed = push_walkthrough!(ctx, run, "# Gift cards\n\nThe payment step has a field.\n")
    assert pushed["version"]["number"] == 1

    verdict!(ctx, run, %{"verdict" => "changes-requested"})
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert_place(work_item, @build, :running, 2)

    second = claim!(ctx)
    snapshot = json_response(read!(ctx, second, "/work-item"), 200)

    assert snapshot["run"] == %{
             "id" => second.run_id,
             "number" => second.number,
             "workflow" => "capture-demo",
             "round" => 2,
             "can_return" => false
           }

    assert %{"round" => 2, "rounds" => 3, "state" => "running"} = snapshot["stage"]
    assert %{"verdict" => "changes-requested", "points" => nil} = snapshot["verdict"]
    assert snapshot["gaps"] == nil

    assert [%{"type" => "walkthrough", "check" => "passed", "version" => %{"number" => 1}}] =
             snapshot["outputs"]

    pushed = push_walkthrough!(ctx, second, "# Gift cards\n\nTwo gift cards pay one order.\n")
    assert pushed["version"]["number"] == 2
    verdict!(ctx, second, %{"verdict" => "passed"})
    end_run!(ctx, second)

    work_item = reload(work_item)
    assert_place(work_item, @build, :at_gate, 2)

    status = Stages.status(work_item, ctx.scope)
    assert [%{type: "walkthrough", check: :passed, version: %{number: 2}}] = status.outputs
    assert status.gate.approvable?
    assert status.escalation == nil

    assert [%{verdict: :passed, round: 2}, %{verdict: :failed, round: 1} | _explore] =
             Stages.runs(work_item)

    index = json_response(read!(ctx, second, "/artifacts"), 200)
    walkthrough = artifact(index, "walkthrough")
    assert %{"stage_id" => @build, "newest_version" => 2} = walkthrough

    assert [
             %{"number" => 2, "writer" => %{"run_id" => second_id}},
             %{"number" => 1, "writer" => %{"run_id" => first_id}}
           ] = walkthrough["versions"]

    assert {second_id, first_id} == {second.run_id, run.run_id}

    # The acceptance criteria are the version Shape's gate approved, written by Shape's run.
    criteria = artifact(index, "acceptance-criteria")

    assert %{
             "stage_id" => @shape,
             "approved_version" => approved,
             "newest_version" => 1,
             "changed_after_approval" => false,
             "versions" => [
               %{"number" => 1, "writer" => %{"kind" => "run"}, "approvals" => [_]}
             ]
           } = criteria

    assert approved == ctx.criteria.public_id

    Map.merge(ctx, %{work_item: work_item, walkthrough_id: hd(walkthrough["versions"])["id"]})
  end

  # 5. Dana requests changes at Build's gate, pointing at the walkthrough: round 1 of the
  # loop runs again. That run stops with a failed exit and no verdict, and Build escalates
  # with the cause `run_stopped`. Dana runs another round with a note, which starts the
  # loop again at round 1; the next run reads both notes as work item data.
  defp step_5(ctx) do
    %{scope: scope} = ctx
    change_note = "Show a payment with two gift cards."

    {:ok, _work_item} =
      Stages.request_changes(scope, ctx.work_item, change_note, ctx.walkthrough_id,
        expect_stage: @build
      )

    work_item = reload(ctx.work_item)
    assert_place(work_item, @build, :running, 1)

    stopped = claim!(ctx)
    snapshot = json_response(read!(ctx, stopped, "/work-item"), 200)

    assert [
             %{
               "kind" => "request_changes",
               "stage_id" => @build,
               "note" => ^change_note,
               "artifact_version_id" => artifact_version_id,
               "by" => %{"name" => name}
             }
           ] = snapshot["notes"]

    assert is_binary(name)

    assert artifact_version_id == ctx.walkthrough_id

    end_run!(ctx, stopped, state: "failed")

    work_item = reload(work_item)
    assert_place(work_item, @build, :escalated, 1)

    assert %Escalation{cause: :run_stopped, round: 1, points: points} =
             Repo.one!(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
             )

    assert points == [
             %{
               "text" => "The stage ended without a result.",
               "action" => "run_again"
             }
           ]

    assert %{escalation: %{cause: :run_stopped, points: ^points}, gaps: nil} =
             Stages.status(work_item, scope)

    # A run that has ended writes nothing.
    assert json_response(write!(ctx, stopped, "/verdict", %{"verdict" => "passed"}), 409) == %{
             "error" => "run_ended",
             "message" =>
               "The run has ended, so it can no longer push artifacts or give a verdict."
           }

    escalation_note = "Use the Acme test gift card."

    {:ok, _work_item} =
      Stages.resolve_escalation(scope, work_item, :another_round, escalation_note,
        expect_stage: @build
      )

    work_item = reload(work_item)
    assert_place(work_item, @build, :running, 1)

    next = claim!(ctx)
    snapshot = json_response(read!(ctx, next, "/work-item"), 200)

    assert snapshot["run"] == %{
             "id" => next.run_id,
             "number" => next.number,
             "workflow" => "capture-demo",
             "round" => 1,
             "can_return" => false
           }

    assert %{"round" => 1, "state" => "running"} = snapshot["stage"]

    assert [
             %{"kind" => "request_changes", "note" => ^change_note},
             %{"kind" => "escalation", "stage_id" => @build, "note" => ^escalation_note}
           ] = snapshot["notes"]

    Map.merge(ctx, %{work_item: work_item, run: next})
  end

  # 6. The run of round 1 gives `changes-requested`, so round 2 is queued. Dana saves
  # version 4, with five rounds for Build's loop: the work item keeps its place, and the
  # queued run moves to version 4, while the ended runs keep version 3.
  defp step_6(ctx) do
    %{scope: scope, run: run} = ctx

    verdict!(ctx, run, %{"verdict" => "changes-requested"})
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert_place(work_item, @build, :running, 2)
    queued = newest_run(work_item)
    assert %DispatchRun{state: :waiting, round: 2} = queued
    assert queued.process_version_id == ctx.second.id

    {:ok, third} = Processes.save(scope, scope.workspace, rounds(ctx.second.document, 5))
    assert %{number: 4, status: :current} = third

    work_item = reload(work_item)
    assert Processes.version_for(work_item).id == third.id
    assert_place(work_item, @build, :running, 2)
    assert Repo.get!(DispatchRun, queued.id).process_version_id == third.id
    assert Repo.get!(DispatchRun, run.dispatch_run_id).process_version_id == ctx.second.id

    assert %{version: %{number: 4}, round: 2, rounds: 5} = Stages.status(work_item, scope)

    moved = claim!(ctx)
    assert moved.dispatch_run_id == queued.id
    snapshot = json_response(read!(ctx, moved, "/work-item"), 200)

    assert %{"id" => @build, "round" => 2, "rounds" => 5, "state" => "running"} =
             snapshot["stage"]

    ctx
  end

  # 7. Dana saves version 3, whose Build runs capture-demo once, outside a loop, and must
  # output a walkthrough. Dana confirms Explore and
  # approves Shape, which has no workflow and no output: Build is entered. Build's run
  # pushes a walkthrough and ends by its exit with no verdict: Build escalates with the
  # cause `run_stopped` and its point, and the stage's run list shows no verdict for the run.
  # The walkthrough has a version, so Dana accepts it as it is, and Build waits at its gate.
  defp step_7(ctx) do
    %{scope: scope} = ctx

    {:ok, _version} =
      Processes.save(scope, scope.workspace, single_build_document(ctx.first.document))

    {:ok, _work_item} = Stages.approve(scope, ctx.work_item, nil, expect_stage: @explore)
    work_item = reload(ctx.work_item)
    assert_place(work_item, @shape, :at_gate, 1)

    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    work_item = reload(work_item)
    assert_place(work_item, @build, :running, 1)

    assert %DispatchRun{
             state: :waiting,
             workflow: "capture-demo",
             stage_id: @build,
             loop_entry: nil,
             round: 1
           } = newest_run(work_item)

    run = claim!(ctx)
    push_walkthrough!(ctx, run, "# Gift cards\n\nThe payment step has a field.\n")
    end_run!(ctx, run)

    work_item = reload(work_item)
    assert_place(work_item, @build, :escalated, 1)

    no_verdict = [%{"text" => "The agent stopped before it finished.", "action" => "run_again"}]

    assert %Escalation{cause: :run_stopped, round: 1, points: ^no_verdict} =
             Repo.one!(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
             )

    assert %{escalation: %{cause: :run_stopped}} = Stages.status(work_item, scope)
    assert [%{verdict: nil, round: 1, stage_id: @build} | _explore] = Stages.runs(work_item)

    {:ok, _work_item} =
      Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

    work_item = reload(work_item)
    assert_place(work_item, @build, :at_gate, 1)
    assert [%{type: "walkthrough", check: :passed}] = Stages.status(work_item, scope).outputs

    Map.put(ctx, :work_item, work_item)
  end

  # 8. Dana saves version 3, whose Shape runs shape-a-ticket with a spec and acceptance
  # criteria required, and a decision record, a mockup and demo scenarios optional, and
  # confirms Explore. Shape's run pushes a spec and passes: the Exists check of the
  # criteria fails, and Shape escalates `check_failed`. Accept as it is is neither shown
  # nor taken. Dana runs another round; its run pushes the criteria and passes, Shape is at
  # its gate, and Dana approves it.
  defp step_8(ctx) do
    %{scope: scope} = ctx

    for name <- ["spec", "demo-scenarios"] do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{"name" => name, "base_view" => "document"})
    end

    {:ok, _version} = Processes.save(scope, scope.workspace, shape_document(ctx.first.document))
    {:ok, _work_item} = Stages.approve(scope, ctx.work_item, nil, expect_stage: @explore)
    work_item = reload(ctx.work_item)
    assert_place(work_item, @shape, :running, 1)

    run = claim!(ctx)
    body = push_body("spec", "spec.md", "# Voucher\n\nThe total keeps the voucher.\n")

    assert %{"artifact" => %{"type" => "spec"}} =
             json_response(write!(ctx, run, "/artifacts", body), 201)

    verdict!(ctx, run, %{"verdict" => "passed"})
    end_run!(ctx, run)

    work_item = reload(work_item)
    assert_place(work_item, @shape, :escalated, 1)

    point = %{
      "text" => "Shape wrote no acceptance criteria.",
      "action" => "run_again",
      "missing_type" => "acceptance-criteria"
    }

    assert %Escalation{cause: :check_failed, points: [^point]} =
             Repo.one!(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
             )

    assert Stages.missing_outputs(work_item) == ["acceptance-criteria"]

    # The page shows the point once, with no second "Run another round.", and shows Run
    # another round and Move back, and no Accept as it is.
    conn = log_in_user(build_conn(), scope.user)
    path = ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"
    {:ok, view, _html} = live(conn, path)

    assert view |> element("#work-item-needs-point-1") |> render() |> text() ==
             "Shape wrote no acceptance criteria."

    refute has_element?(view, "#work-item-stage-escalation-accept")
    assert has_element?(view, "#work-item-stage-escalation-another")
    assert has_element?(view, "#work-item-stage-escalation-move")
    refute has_element?(view, "#work-item-stage-escalation-close")

    assert Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape) ==
             {:error, :invalid}

    assert_place(reload(work_item), @shape, :escalated, 1)

    {:ok, _work_item} =
      Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @shape)

    run = claim!(ctx)

    body =
      push_body(
        "acceptance-criteria",
        "acceptance-criteria.json",
        Apiary.StagesFixtures.criteria_document()
      )

    assert %{"artifact" => %{"type" => "acceptance-criteria"}} =
             json_response(write!(ctx, run, "/artifacts", body), 201)

    verdict!(ctx, run, %{"verdict" => "passed"})
    end_run!(ctx, run)

    work_item = reload(work_item)
    assert_place(work_item, @shape, :at_gate, 1)

    status = Stages.status(work_item, scope)
    assert status.missing_outputs == []

    assert [
             %{type: "spec", required: true, check: :passed},
             %{type: "acceptance-criteria", required: true, check: :passed},
             %{type: "decision-record", required: false, check: :missing},
             %{type: "mockup", required: false, check: :missing},
             %{type: "demo-scenarios", required: false, check: :missing}
           ] = status.outputs

    assert status.gate.approvable?

    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    assert %WorkItem{stage_id: @build} = reload(work_item)

    Map.put(ctx, :work_item, work_item)
  end

  # The text of an element's HTML, its whitespace collapsed.
  defp text(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  ## The run API (`Apiary.WorkflowEndToEnd`)

  defp push_walkthrough!(ctx, run, text) do
    body = push_body("walkthrough", "walkthrough.md", text)
    pushed = json_response(write!(ctx, run, "/artifacts", body), 201)
    assert %{"type" => "walkthrough", "name" => "main"} = pushed["artifact"]
    pushed["artifact"]
  end

  defp artifact(index, type) do
    assert [artifact] = Enum.filter(index["artifacts"], &(&1["type"] == type))
    artifact
  end

  ## The documents

  # The proposal explore-a-ticket's run pushes, as Markdown.
  defp proposal do
    """
    ## What this is

    Acme customers pay part of a Web shop order with a gift card.

    ## How to do it

    Take the gift card as a second payment of the order.

    ## Alternatives

    - Turn the gift card into a discount. Why not: a discount changes the order's taxes.
    """
  end

  # Version 3: Shape runs shape-a-ticket and must output acceptance criteria; Build reads
  # them, runs a loop of capture-demo, at most 3 rounds, and must output a walkthrough.
  defp build_document(document) do
    update_stage(document, fn
      %{"id" => @shape} = stage ->
        Map.merge(stage, %{
          "sequence" => [%{"workflow" => "shape-a-ticket"}],
          "outputs" => [%{"type" => "acceptance-criteria", "required" => true}]
        })

      %{"id" => @build} = stage ->
        Map.merge(stage, %{
          "inputs" => [%{"type" => "acceptance-criteria", "required" => true}],
          "sequence" => [
            %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "capture-demo"}]}}
          ],
          "outputs" => [%{"type" => "walkthrough", "required" => true}]
        })

      stage ->
        stage
    end)
  end

  # Version 3 for test 8: Shape as the software factory's process has it, with a spec and
  # acceptance criteria required, and a decision record, a mockup and demo scenarios
  # optional.
  defp shape_document(document) do
    update_stage(document, fn
      %{"id" => @shape} = stage ->
        Map.merge(stage, %{
          "sequence" => [%{"workflow" => "shape-a-ticket"}],
          "outputs" => [
            %{"type" => "spec", "required" => true},
            %{"type" => "acceptance-criteria", "required" => true},
            %{"type" => "decision-record", "required" => false},
            %{"type" => "mockup", "required" => false},
            %{"type" => "demo-scenarios", "required" => false}
          ]
        })

      stage ->
        stage
    end)
  end

  # Version 3 for test 7: Build runs capture-demo once, outside a loop, and must output an
  # walkthrough.
  defp single_build_document(document) do
    update_stage(document, fn
      %{"id" => @build} = stage ->
        Map.merge(stage, %{
          "sequence" => [%{"workflow" => "capture-demo"}],
          "outputs" => [%{"type" => "walkthrough", "required" => true}]
        })

      stage ->
        stage
    end)
  end

  defp rounds(document, rounds) do
    update_stage(document, fn
      %{"id" => @build} = stage ->
        put_in(stage, ["sequence", Access.at(0), "loop", "rounds"], rounds)

      stage ->
        stage
    end)
  end

  # The file of version 2: the stages of the default `document` as the process Deliver,
  # which starts at take in.
  defp file(document) do
    deliver = %{
      "id" => @deliver,
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "stages" => document["stages"]
    }

    %{"schema" => "qory.process/v2", "machine" => document["machine"], "processes" => [deliver]}
  end

  # The file `document` with `fun` applied to each stage of Deliver.
  defp update_stage(document, fun),
    do: update_in(document, ["processes", Access.at(0), "stages"], &Enum.map(&1, fun))
end

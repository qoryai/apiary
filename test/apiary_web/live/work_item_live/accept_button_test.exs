defmodule ApiaryWeb.WorkItemLive.AcceptButtonTest do
  # The escalation card's accept button on the work item page: where an accept does not
  # take the stage to its gate, the button, its spend dialog and the points whose action
  # is the button read the name of the entry the accept starts: its name in the process,
  # else its workflow's name (`Apiary.Stages.status/2`'s `accept_entry`); where the accept
  # takes the stage to its gate, they read Accept as it is. Each case is reached through
  # real runs: Build runs plan-implementation, then capture-demo, then a loop of
  # implement-the-change and review-the-change; Verify runs a loop of
  # write-acceptance-checks and review-acceptance-checks, then verify-implementation, an
  # entry with the name "Acceptance test run".
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module
  # is not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @accept "Accept as it is"
  @card "#work-item-stage-escalation-accept"
  @another "#work-item-needs #work-item-stage-escalation-another"

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  # Alex approves Build with the owner; Kim is a member who does not.
  setup %{scope: scope} do
    alex = member_fixture(scope).user
    kim = member_fixture(scope).user

    for name <- ~w(spec build-plan build-report acceptance-checks test-report),
        name not in Enum.map(Artifacts.types(scope.workspace), & &1.name) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope, [scope.user.id, alex.id])
    %{kim: kim}
  end

  describe "an earlier workflow" do
    test "1. escalated on plan-implementation: capture-demo", %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "capture-demo", "Build"}

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to capture-demo"
      refute render(view) =~ @accept

      assert texts(view, "#work-item-needs-points li") == [
               "The ticket does not say how close to the start a member may still cancel a " <>
                 "booking."
             ]
    end

    test "2. the dialog: Go on to capture-demo? and Go on to capture-demo; the line is kept",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      before = runs(work_item)

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      assert line(view, "#spend-dialog-title") == "Go on to capture-demo?"
      assert line(view, "#spend-dialog-go") == "Go on to capture-demo"

      assert line(view, "#spend-dialog-line") == "Starts Build on a machine."

      refute render(view) =~ @accept

      view |> form("#spend-dialog-form") |> render_submit()

      assert %Escalation{resolution: :accept} = escalation(work_item)
      assert runs(work_item) == before + 1
      assert %DispatchRun{workflow: "capture-demo"} = newest_run(work_item)
    end

    test "the dialog showed capture-demo, the accept would now start another: nothing changes",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      before = runs(work_item)

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      assert line(view, "#spend-dialog-go") == "Go on to capture-demo"

      # A version with no capture-demo becomes current while the dialog is open.
      document = Processes.current(scope.workspace).document

      stages =
        for stage <- document["stages"] do
          if stage["id"] == @build,
            do: Map.update!(stage, "sequence", &List.delete_at(&1, 1)),
            else: stage
        end

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      assert Stages.accept_starts(reload(work_item)).entry == "implement-the-change"
      assert has_element?(view, "#spend-dialog-form")

      view |> form("#spend-dialog-form") |> render_submit()

      assert runs(work_item) == before
      assert %Escalation{resolution: nil} = escalation(work_item)
      assert line(view, @card) == "Go on to implement-the-change"
    end

    test "no dialog: the card named capture-demo, the accept would now start none: nothing changes",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert line(view, @card) == "Go on to capture-demo"

      # The accept now takes Build to its gate and starts no run, so no dialog opens.
      save_build!(scope, &gate_only/1)
      assert %{entry: nil, run: :none} = Stages.accept_starts(reload(work_item))

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      refute has_element?(view, "#spend-dialog-form")
      assert %Escalation{resolution: nil} = escalation(work_item)
      assert line(view, @card) == @accept
    end

    test "the dialog's current version starts no run: the accept it shows is the one checked",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert line(view, @card) == "Go on to capture-demo"
      before = runs(work_item)

      # In the current version the accept takes Build to its gate; a trial still starts
      # capture-demo.
      original = Processes.current(scope.workspace).document
      save_build!(scope, &gate_only/1)
      {:ok, _trial} = Processes.save(scope, scope.workspace, original, trial: true)

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      assert line(view, "#spend-dialog-go") == @accept

      view |> form("#spend-dialog-form") |> render_submit()

      assert %Escalation{resolution: :accept} = escalation(work_item)
      assert runs(work_item) == before
    end

    test "a confirm that sends another process version than the dialog shows starts nothing",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)

      # A trial whose Build has another name, as a trial must differ from the current
      # version; its accept also starts capture-demo.
      trial = save_build!(scope, &%{&1 | "name" => "Build and demo"}, trial: true)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      before = runs(work_item)

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      assert line(view, "#spend-dialog-go") == "Go on to capture-demo"

      view
      |> form("#spend-dialog-form")
      |> render_submit(%{"process_version" => Integer.to_string(trial.number)})

      assert runs(work_item) == before
      assert %Escalation{resolution: nil} = escalation(work_item)
      assert has_element?(view, "#spend-dialog-form")

      # The dialog now shows the trial's; a confirm of it starts the run in the trial.
      view |> form("#spend-dialog-form") |> render_submit()
      assert %DispatchRun{workflow: "capture-demo"} = run = newest_run(work_item)
      assert run.process_version_id == trial.id
    end

    test "an accept with no note is left off the page's notes; one with a note is listed", %{
      conn: conn,
      scope: scope
    } do
      silent = case_one!(scope)

      {:ok, _started} =
        Stages.resolve_escalation(scope, silent, :accept, nil, expect_stage: silent.stage_id)

      # The next run reads the accept; the page lists nothing for it.
      assert [%{kind: :escalation, resolution: :accept, note: nil}] = Stages.notes(silent)
      {:ok, view, _html} = live(conn, page(scope, silent.number))
      assert texts(view, "#work-item-notes li") == []

      noted = case_one!(scope)

      {:ok, _started} =
        Stages.resolve_escalation(scope, noted, :accept, "Any time before the start.",
          expect_stage: noted.stage_id
        )

      {:ok, view, _html} = live(conn, page(scope, noted.number))
      assert [_accept] = texts(view, "#work-item-notes li")
      assert has_element?(view, "#work-item-notes", "Any time before the start.")
    end

    test "3. the next entry is a loop: implement-the-change, the loop's first workflow",
         %{conn: conn, scope: scope} do
      work_item = case_two!(scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "implement-the-change", "Build"}

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to implement-the-change"
      refute render(view) =~ @accept

      assert texts(view, "#work-item-needs-points li") == [
               "The preview's booking site has no courts, so the demo shows an empty week."
             ]

      assert_dialog(view, "implement-the-change", "Build")
    end

    test "4. the next entry has a name: Acceptance test run, in the button",
         %{conn: conn, scope: scope} do
      work_item = case_three!(scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "verify-implementation", "Verify"}

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to Acceptance test run"
      refute render(view) =~ @accept

      first =
        "Blocking f1: Check ac-2 books a doubles game but does not check that four players " <>
          "are named. Subtract the discount first."

      second =
        "Blocking f2: Check ac-4 runs on a weekday only, and the club opens doubles slots at " <>
          "weekends. Subtract the discount first."

      assert texts(view, "#work-item-needs-points li") == [
               "The agent used 2 of 2 review rounds, and 2 blocking findings are still open. " <>
                 first <> " " <> second,
               first,
               second
             ]

      # The dialog line has the stage the run starts in.
      assert_dialog(view, "Acceptance test run", "Verify")
    end

    test "4, a point stored before the list of findings has the count of open findings",
         %{conn: conn, scope: scope} do
      work_item = case_three!(scope)
      escalated = escalation(work_item)

      # A round limit's point as the stage runner stored it before it listed the findings:
      # the findings in the text, the fix, and the count of open findings.
      point = %{
        "text" =>
          "The agent used 2 of 2 review rounds, and 2 review findings are still open. A. B.",
        "action" => "run_again",
        "fix" => "Read the 2 open findings, then pick Accept as it is or Run Verify again.",
        "without_accept" => %{"fix" => "Read the 2 open findings, then pick Run Verify again."},
        "open_findings" => 2
      }

      for {stored, fix} <- [
            {point, "Read the 2 open findings."},
            {Map.delete(point, "open_findings"),
             "Read the 2 open findings, then pick Run Verify again."}
          ] do
        escalated |> Ecto.Changeset.change(points: [stored]) |> Repo.update!()
        {:ok, view, _html} = live(conn, page(scope, work_item.number))

        assert line(view, @card) == "Go on to Acceptance test run"

        assert texts(view, "#work-item-needs-points li") == [
                 "The agent used 2 of 2 review rounds, and 2 review findings are still open. A. B. " <>
                   fix
               ]
      end
    end

    test "8. a return limit on capture-demo: the action is implement-the-change",
         %{conn: conn, scope: scope} do
      work_item = case_return_limit!(scope)
      assert %Escalation{cause: :return_limit} = escalation(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to implement-the-change"
      assert has_element?(view, "#work-item-stage-escalation-move", "Move back")
      refute render(view) =~ @accept

      assert texts(view, "#work-item-needs-points li") == [
               "Went back 1 time, the limit.",
               "The spec does not say who gets the court when two members wait for it."
             ]

      assert_dialog(view, "implement-the-change", "Build")
    end
  end

  describe "the last workflow" do
    @first_row "Blocking f1: The block leaves in place the bookings that members made " <>
                 "before it. Subtract the discount first."
    @second_row "Blocking f2: The block's end time ignores the club's time zone. Subtract " <>
                  "the discount first."

    test "5. every required output stored: Accept as it is, in the button",
         %{conn: conn, scope: scope} do
      work_item = case_last_loop!(scope, true)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == @accept
      refute render(view) =~ "Start "

      assert texts(view, "#work-item-needs-points li") == [
               "The agent used 2 of 2 review rounds, and 2 blocking findings are still open. " <>
                 @first_row <> " " <> @second_row,
               @first_row,
               @second_row
             ]

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      # The accept takes Build to its gate: no run, no dialog.
      refute has_element?(view, "#spend-dialog")
      assert %Escalation{resolution: :accept} = escalation(work_item)
    end

    test "6. a required output missing: no accept button",
         %{conn: conn, scope: scope} do
      work_item = case_last_loop!(scope, false)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, @card)
      refute render(view) =~ @accept
      refute render(view) =~ "Start "

      assert texts(view, "#work-item-needs-points li") == [
               "The agent used 2 of 2 review rounds, and 2 blocking findings are still open. " <>
                 @first_row <> " " <> @second_row,
               @first_row,
               @second_row
             ]
    end

    test "7. a member who may not decide: no buttons, and who decides", %{
      scope: scope,
      kim: kim
    } do
      work_item = case_last_loop!(scope, true)
      {:ok, view, _html} = live(log_in_user(build_conn(), kim), page(scope, work_item.number))

      refute has_element?(view, @card)
      refute has_element?(view, "#work-item-stage-escalation-form")
      refute render(view) =~ @accept
      refute render(view) =~ "Start "

      assert [point, @first_row, @second_row] = texts(view, "#work-item-needs-points li")

      assert point =~
               ~r/^The agent used 2 of 2 review rounds, and 2 blocking findings are still open\. .* An approver of Build decides: .+\.$/
    end
  end

  describe "one filled button" do
    test "the run asks only for another round: Run another round is the filled button",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      # Run another round under the points is the page's one filled button; the card's
      # next step is plain, as Move back and Close are.
      assert filled(view) == ["work-item-stage-escalation-another"]

      assert line(view, "#work-item-needs #work-item-stage-escalation-another") ==
               "plan-implementation again"

      assert line(view, @card) == "Go on to capture-demo"
      refute has_element?(view, "#{@card}.btn-primary")

      # The point ends with its sentence, and the card leaves the count of points to the
      # block beside it.
      assert texts(view, "#work-item-needs-points li") == [
               "The ticket does not say how close to the start a member may still cancel a " <>
                 "booking."
             ]

      refute has_element?(view, "#work-item-stage-waits")

      # The note has no hint under it.
      assert has_element?(view, "#work-item-stage-escalation-note")
      refute render(view) =~ "The agent reads your note the next time it works on this work item."
    end

    test "another process's question: Run another round, with its note, and Close in the header",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      # The same work item with a stage's question has the card's other buttons.
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, @card)
      assert has_element?(view, "#work-item-stage-escalation-move")

      entry = %{"id" => "resolve-conflicts", "workflow" => "resolve-conflicts"}

      fact = %{kind: "change.state", summary: "The change needs work."}
      names = %{"resolve-conflicts" => "Resolve conflicts"}
      points = Stages.Points.list_question(entry, [fact], 3, names)
      escalated = escalation(work_item)

      escalated
      |> Ecto.Changeset.change(cause: :round_limit, round: 1, points: points)
      |> Repo.update!()

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert texts(view, "#work-item-needs-points li") == [
               "The change needs work. This is still so after 3 rounds of Resolve conflicts."
             ]

      assert filled(view) == ["work-item-stage-escalation-another"]
      assert has_element?(view, "#work-item-needs #work-item-stage-escalation-note")
      # The card's form, which the block's buttons submit through, shows nothing.
      assert has_element?(view, "#work-item-stage-escalation-form.hidden")
      refute has_element?(view, "#work-item-stage-escalation-close")
      assert has_element?(view, "#work-item-head-close")
      refute has_element?(view, @card)
      refute has_element?(view, "#work-item-stage-escalation-move")
      refute has_element?(view, "[id^='work-item-stage-escalation-switch']")
      refute render(view) =~ @accept

      for {event, params} <- [
            {"stage_resolve", %{"how" => "accept"}},
            {"stage_move", %{"stage" => @shape}}
          ] do
        render_hook(view, event, Map.merge(params, %{"seen" => @build, "note" => ""}))
      end

      assert %Escalation{resolution: nil} = escalation(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
    end

    test "a question at the process file's chain limit offers Continue", %{
      conn: conn,
      scope: scope
    } do
      work_item = case_one!(scope)
      started_by = %{"run" => Ecto.UUID.generate(), "process" => "pr_1s52kpm3y1"}
      point = Stages.Points.chain_limit("Fix failed checks", 5, "pr_8htn51amwd", started_by)

      work_item
      |> escalation()
      |> Ecto.Changeset.change(cause: :round_limit, round: 1, points: [point])
      |> Repo.update!()

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert texts(view, "#work-item-needs-points li") == [
               "Fix failed checks started 5 runs in a row."
             ]

      assert filled(view) == ["work-item-stage-escalation-another"]
      assert texts(view, "#work-item-stage-escalation-another") == ["Continue"]
    end

    test "another process's question at the gate, with no entry to run: no dialog, and no run",
         %{conn: conn, scope: scope} do
      work_item = case_last_loop!(scope, true)

      {:ok, _at_gate} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      # The same work item where a conflict with the base at its gate asks.
      escalation(work_item)
      |> Ecto.Changeset.change(
        resolution: nil,
        resolved_at: nil,
        resolved_by_id: nil,
        points: Stages.Points.list_question(nil, [%{kind: "change.conflicted"}], 0, %{})
      )
      |> Repo.update!()

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :escalated)
      before = runs(work_item)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert texts(view, "#work-item-needs-points li") == [
               "Resolve the conflicts with the base."
             ]

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "another_round"})

      refute has_element?(view, "#spend-dialog")
      assert %WorkItem{stage_state: :at_gate} = reload(work_item)
      assert runs(work_item) == before
    end

    test "a run of another process alone at the gate: the card's Approve stays the filled button, off until the run ends",
         %{conn: conn, scope: scope} do
      work_item = case_last_loop!(scope, true)

      {:ok, _at_gate} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      work_item = reload(work_item)
      assert %WorkItem{stage_state: :at_gate} = work_item

      {:ok, run} =
        Repo.transact(fn ->
          Apiary.Dispatches.queue_stage(work_item.id, work_item.take_in, %{
            rounds_left: 0,
            stage: %{
              process_version_id: Processes.version_for(work_item).id,
              stage_id: @build,
              round: 1,
              list_entry_id: "resolve-conflicts",
              workflow: "resolve-conflicts",
              machine_type: newest_run(work_item).machine_type
            }
          })
        end)

      %{number: number} = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      for ended? <- [false, true] do
        if ended?, do: end_run!(work_item, nil)

        {:ok, view, _html} = live(conn, page(scope, work_item.number))
        assert filled(view) == ["work-item-stage-gate-approve-go"]
        assert has_element?(view, "#work-item-stage-gate-approve-go[disabled]") != ended?
        {:ok, _view, html} = live(conn, page(scope, work_item.number) <> "/executions")

        view = executions_view(html)
        assert Enum.find(view["stages"], &(&1["name"] == "Build"))["run"]["word"] == "Now"

        assert {:ok, _view, _html} =
                 live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{number}")
      end
    end

    test "a point with its fix line: the card's next step stays the filled button",
         %{conn: conn, scope: scope} do
      work_item = case_three!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert filled(view) == ["work-item-stage-escalation-accept"]
      assert line(view, @card) == "Go on to Acceptance test run"
      refute has_element?(view, "#work-item-stage-escalation-another.btn-primary")
    end

    test "the last workflow ends at its gate: the card's Approve is the filled button",
         %{conn: conn, scope: scope} do
      work_item = case_last_loop!(scope, true)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert filled(view) == ["work-item-stage-escalation-accept"]

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})

      # No block of points, and the card's next step is filled, as before the change.
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      refute has_element?(view, "#work-item-needs")
      assert filled(view) == ["work-item-stage-gate-approve-go"]
    end
  end

  describe "the buttons name the workflow they start" do
    test "a loop's stop: Go on to Acceptance test run, and write-acceptance-checks again, which starts it",
         %{conn: conn, scope: scope} do
      work_item = case_three!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to Acceptance test run"
      assert line(view, @another) == "write-acceptance-checks again"

      assert started(view, work_item, "another_round", "") == {
               "write-acceptance-checks again",
               "write-acceptance-checks"
             }
    end

    test "a one-round stop: Go on to capture-demo starts capture-demo",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert started(view, work_item, "accept", "") == {"Go on to capture-demo", "capture-demo"}
    end

    test "a one-round stop: plan-implementation again starts plan-implementation",
         %{conn: conn, scope: scope} do
      work_item = case_one!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @another) == "plan-implementation again"

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "another_round"})

      assert dialog(view) == {"plan-implementation again?", "plan-implementation again"}
      view |> element("#spend-dialog-cancel") |> render_click()

      assert started(view, work_item, "another_round", "") ==
               {"plan-implementation again", "plan-implementation"}
    end

    test "a stop in a shared run's review: the button names the workflow before it, which starts",
         %{conn: conn, scope: scope} do
      work_item = reviewed_stop!(scope, ~w(passed passed escalate))
      assert %WorkItem{stage_entry: 2} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @another) == "implement-the-change again"

      assert started(view, work_item, "another_round", "") ==
               {"implement-the-change again", "implement-the-change"}
    end

    test "a stop before a shared run's review: no accept, the again button and Move back",
         %{conn: conn, scope: scope} do
      work_item = reviewed_stop!(scope, ~w(passed escalate))
      assert %WorkItem{stage_entry: 1} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, @card)
      assert has_element?(view, "#work-item-stage-escalation-move", "Move back")
      assert line(view, @another) == "implement-the-change again"
      assert filled(view) == ["work-item-stage-escalation-another"]

      # An accept sent all the same changes nothing.
      before = runs(work_item)
      render_hook(view, "stage_resolve", %{"how" => "accept", "seen" => @build, "note" => ""})
      refute has_element?(view, "#spend-dialog-form")
      assert runs(work_item) == before
      assert %Escalation{resolution: nil} = escalation(work_item)

      assert started(view, work_item, "another_round", "") ==
               {"implement-the-change again", "implement-the-change"}
    end

    test "a stop before a workflow that can start a shared run: the accept goes on to it",
         %{conn: conn, scope: scope} do
      work_item = reviewed_stop!(scope, ~w(escalate))
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @card) == "Go on to implement-the-change"

      assert started(view, work_item, "accept", "") ==
               {"Go on to implement-the-change", "implement-the-change"}
    end

    test "a note that starts the stage again: the button names the stage's first entry",
         %{conn: conn, scope: scope} do
      # An entry with the condition `{feedback: new}` makes Build start again from its
      # first entry on a note.
      save_build!(scope, fn build ->
        update_in(build, ["sequence", Access.at(2), "loop", "body", Access.at(1)], fn entry ->
          Map.put(entry, "unless", %{"feedback" => "new"})
        end)
      end)

      work_item = case_two!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert line(view, @another) == "capture-demo again"

      # The dialog's title and button follow the note typed in the dialog.
      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "another_round"})

      assert dialog(view) == {"capture-demo again?", "capture-demo again"}

      view
      |> form("#spend-dialog-form")
      |> render_change(%{"note" => "Seed the preview with two courts."})

      assert dialog(view) == {"plan-implementation again?", "plan-implementation again"}

      view |> form("#spend-dialog-form") |> render_change(%{"note" => " "})
      assert dialog(view) == {"capture-demo again?", "capture-demo again"}
      view |> element("#spend-dialog-cancel") |> render_click()

      view
      |> form("#work-item-stage-escalation-form")
      |> render_change(%{"note" => "Seed the preview with two courts."})

      assert line(view, @another) == "plan-implementation again"

      assert started(view, work_item, "another_round", "Seed the preview with two courts.") ==
               {"plan-implementation again", "plan-implementation"}
    end
  end

  # Build as one shared run of plan-implementation, implement-the-change and a review that
  # only reads, whose runs end with `verdicts`, the last one `escalate`.
  defp reviewed_stop!(scope, verdicts) do
    save_build!(scope, fn build ->
      Map.merge(build, %{
        "shared_run" => true,
        "sequence" => [
          %{"workflow" => "plan-implementation"},
          %{"workflow" => "implement-the-change"},
          %{"workflow" => "review-the-change", "access" => "read"}
        ],
        "outputs" => [%{"type" => "build-report", "required" => false}]
      })
    end)

    verdicts
    |> Enum.reduce(at_build!(scope), fn verdict, work_item ->
      points = if verdict == "escalate", do: [again("The change could not be read.")]

      work_item
      |> end_run!(fn run, registered ->
        stored!(run, "build-report", "## Build report\n\nTests: 212 passed, 0 failed.\n")
        verdict(verdict, points).(run, registered)
      end)
      |> reload()
    end)
    |> escalated!()
  end

  # Clicks the card's `how` with `note`, then the dialog's confirm: the confirm's label,
  # and the workflow of the run it started.
  defp started(view, work_item, how, note) do
    before = runs(work_item)

    view
    |> form("#work-item-stage-escalation-form", %{"note" => note})
    |> render_submit(%{"how" => how})

    label = line(view, "#spend-dialog-go")
    view |> form("#spend-dialog-form") |> render_submit()
    assert runs(work_item) == before + 1

    workflow =
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id,
          order_by: [desc: r.take_in, desc: r.attempt],
          limit: 1,
          select: r.workflow
      )

    {label, workflow}
  end

  # The open dialog's title and its confirm button's words.
  defp dialog(view), do: {line(view, "#spend-dialog-title"), line(view, "#spend-dialog-go")}

  # The ids of the filled (primary) buttons of the work item's stage card and of the block
  # "What Qory needs from you".
  defp filled(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-stage .btn-primary, #work-item-needs .btn-primary")
    |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
  end

  # Opens the accept's dialog: its title and its button read "Go on to" the workflow
  # `workflow`, and its line has the stage of the run, `stage`.
  defp assert_dialog(view, workflow, stage) do
    view
    |> form("#work-item-stage-escalation-form", %{"note" => ""})
    |> render_submit(%{"how" => "accept"})

    assert line(view, "#spend-dialog-title") == "Go on to #{workflow}?"
    assert line(view, "#spend-dialog-go") == "Go on to #{workflow}"

    assert line(view, "#spend-dialog-line") == "Starts #{stage} on a machine."

    refute render(view) =~ @accept
  end

  ## The cases, reached through real runs

  # 1. Build escalated on plan-implementation, which stored a build plan; next: capture-demo.
  defp case_one!(scope) do
    scope
    |> at_build!()
    |> end_run!(fn run, registered ->
      stored!(run, "build-plan", "## Build plan\n\nAdd Cancel booking to My bookings.\n")

      verdict(
        "escalate",
        [
          again(
            "The ticket does not say how close to the start a member may still cancel a booking."
          )
        ]
      ).(run, registered)
    end)
    |> escalated!()
  end

  # 2. Build escalated on capture-demo; plan-implementation passed; next: the loop.
  defp case_two!(scope) do
    scope
    |> at_build!()
    |> end_run!(fn run, registered ->
      stored!(run, "build-plan", "## Build plan\n\nAdd a week view of the free courts.\n")
      verdict("passed").(run, registered)
    end)
    |> reload()
    |> end_run!(
      verdict("escalate", [
        again("The preview's booking site has no courts, so the demo shows an empty week.")
      ])
    )
    |> escalated!()
  end

  # 3. Build passes and is approved; Verify's loop reaches its round limit with two open
  # findings; next: verify-implementation, the entry "Acceptance test run".
  defp case_three!(scope) do
    work_item = scope |> at_build!() |> build_passes!()
    {:ok, _at_verify} = Stages.approve(scope, reload(work_item), nil, expect_stage: @build)

    findings = [
      again("Check ac-2 books a doubles game but does not check that four players are named."),
      again("Check ac-4 runs on a weekday only, and the club opens doubles slots at weekends.")
    ]

    Enum.reduce(1..2, reload(work_item), fn round, work_item ->
      work_item
      # In a loop, `passed` leaves the loop: the writer ends with no verdict.
      |> end_run!(fn run, _registered ->
        stored!(run, "acceptance-checks", "## Acceptance checks\n\n1. Book a doubles game.\n")
      end)
      |> reload()
      |> end_run!(changes(round, findings))
      |> reload()
    end)
    |> escalated!(@verify)
  end

  # 5, 6 and 7. Build's last loop reaches its round limit with two open findings; the
  # build report is stored (`report`) or not.
  defp case_last_loop!(scope, report) do
    findings = [
      again("The block leaves in place the bookings that members made before it."),
      again("The block's end time ignores the club's time zone.")
    ]

    work_item =
      scope
      |> at_build!()
      |> end_run!(fn run, registered ->
        stored!(run, "build-plan", "## Build plan\n\nBlock courts for a weekend.\n")
        verdict("passed").(run, registered)
      end)
      |> reload()
      |> end_run!(verdict("passed"))
      |> reload()

    Enum.reduce(1..2, work_item, fn round, work_item ->
      work_item
      # In a loop, `passed` leaves the loop: the change ends with no verdict.
      |> end_run!(fn run, _registered ->
        if report,
          do: stored!(run, "build-report", "## Build report\n\nTests: 212 passed, 0 failed.\n")
      end)
      |> reload()
      |> end_run!(changes(round, findings))
      |> reload()
    end)
    |> escalated!()
  end

  # 8. capture-demo's run ends `changes-requested`, which returns the work item to Shape
  # (its return key, limit 1); after Shape's next run and approval, capture-demo's run
  # ends `changes-requested` again: Build escalates at its return limit; next: the loop.
  defp case_return_limit!(scope) do
    capture = fn work_item ->
      work_item
      |> end_run!(fn run, registered ->
        stored!(run, "build-plan", "## Build plan\n\nAdd Join the waiting list.\n")
        verdict("passed").(run, registered)
      end)
      |> reload()
      |> end_run!(
        verdict("changes-requested", [
          again("The spec does not say who gets the court when two members wait for it.")
        ])
      )
      |> reload()
    end

    work_item = scope |> at_build!() |> capture.()
    assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item

    work_item =
      end_run!(work_item, fn run, registered ->
        stored!(run, "spec", "## Spec\n\nThe member who joined first gets the court.\n")
        verdict("passed").(run, registered)
      end)

    {:ok, _at_build} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)
    work_item |> reload() |> capture.() |> escalated!()
  end

  # Build's whole sequence passes: plan, demo, and one round of the loop with the build
  # report.
  defp build_passes!(work_item) do
    work_item
    |> end_run!(fn run, registered ->
      stored!(run, "build-plan", "## Build plan\n\nAdd a doubles option.\n")
      verdict("passed").(run, registered)
    end)
    |> reload()
    |> end_run!(verdict("passed"))
    |> reload()
    |> end_run!(fn run, _registered ->
      stored!(run, "build-report", "## Build report\n\nTests: 198 passed, 0 failed.\n")
    end)
    |> reload()
    |> end_run!(verdict("passed"))
    |> reload()
  end

  # A work item through Explore and Shape, with Build's first run queued.
  defp at_build!(scope) do
    work_item =
      scope
      |> taken_in_fixture()
      |> end_run!(fn run, registered ->
        Apiary.WorkItemsFixtures.push_result!(
          run,
          registered,
          Apiary.WorkItemsFixtures.understood_result()
        )

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{
              "verdict" => "passed",
              "track" => %{"id" => "standard", "reason" => "The change adds a rule."}
            },
            stage_id: run.stage_id
          )
      end)

    {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1, track: "standard")

    work_item =
      work_item
      |> reload()
      |> end_run!(fn run, registered ->
        stored!(run, "spec", "## Spec\n\nThe change.\n")
        verdict("passed").(run, registered)
      end)

    {:ok, _at_build} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)
    work_item = reload(work_item)
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    work_item
  end

  defp escalated!(work_item, stage_id \\ @build) do
    work_item = reload(work_item)
    assert %WorkItem{stage_id: ^stage_id, stage_state: :escalated} = work_item
    work_item
  end

  # The walk's process: Explore's gate offers the track Standard; Shape writes a spec;
  # Build and Verify as the module's head describes them, Build with its return key to
  # Shape (limit 1) on capture-demo and its gate approved by `approvers`.
  defp process!(scope, approvers) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @explore, "gate" => gate} = stage ->
          %{stage | "gate" => Map.put(gate, "tracks", ["standard"])}

        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" => [%{"type" => "spec", "required" => false}],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "spec", "required" => false}],
            "sequence" => [
              %{"workflow" => "plan-implementation"},
              %{"workflow" => "capture-demo", "return" => %{"stage" => @shape, "limit" => 1}},
              loop(["implement-the-change", "review-the-change"])
            ],
            "outputs" => [
              %{"type" => "build-plan", "required" => false},
              %{"type" => "build-report", "required" => true}
            ],
            "gate" => %{"kind" => "person", "approvers" => %{"members" => approvers}}
          })

        %{"id" => @verify} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "build-report", "required" => false}],
            "sequence" => [
              loop(["write-acceptance-checks", "review-acceptance-checks"]),
              %{"workflow" => "verify-implementation", "name" => "Acceptance test run"}
            ],
            "outputs" => [
              %{"type" => "acceptance-checks", "required" => false},
              %{"type" => "test-report", "required" => true}
            ],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        stage ->
          stage
      end)

    document =
      document
      |> Map.put("stages", stages)
      |> Map.put("tracks", [
        %{
          "id" => "standard",
          "name" => "Standard",
          "description" => "Shape writes a spec. Build plans, demos and makes the change."
        }
      ])

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
  end

  # A version made from the current one, with Build changed by `fun`, saved as current or,
  # with `trial: true`, as a trial.
  defp save_build!(scope, fun, opts \\ []) do
    document = Processes.current(scope.workspace).document

    stages =
      for stage <- document["stages"],
          do: if(stage["id"] == @build, do: fun.(stage), else: stage)

    {:ok, version} =
      Processes.save(scope, scope.workspace, %{document | "stages" => stages}, opts)

    version
  end

  # Build runs plan-implementation only and needs no build report: an accept of its
  # escalation takes it to its gate.
  defp gate_only(build) do
    %{
      build
      | "sequence" => [%{"workflow" => "plan-implementation"}],
        "outputs" => [%{"type" => "build-plan", "required" => false}]
    }
  end

  defp loop(workflows),
    do: %{"loop" => %{"rounds" => 2, "body" => Enum.map(workflows, &%{"workflow" => &1})}}

  defp stored!(run, type, text) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        type,
        [%{filename: "#{type}.md", content_type: "text/markdown", binary: text}],
        name: "main",
        stage_id: run.stage_id
      )

    version
  end

  # The end of a run that pushes the verdict `verdict`, with `points` where given.
  # A `changes-requested` verdict with `points`; in round 1 the run also raises a blocking
  # finding for each point, which stays open, so the loop stops at its limit.
  defp changes(1, points) do
    fn run, registered ->
      for %{"text" => text} <- points, do: blocking_finding!(run, text)
      verdict("changes-requested", points).(run, registered)
    end
  end

  defp changes(_round, points), do: verdict("changes-requested", points)

  defp verdict(verdict, points \\ nil) do
    document =
      if points,
        do: %{"verdict" => verdict, "points" => points},
        else: %{"verdict" => verdict}

    fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          document,
          stage_id: run.stage_id
        )
    end
  end

  defp again(text), do: %{"text" => text, "action" => "run_again"}

  defp reload(%WorkItem{id: id}), do: Apiary.Stages.at_row(Repo.get!(WorkItem, id))

  # The Executions tab's canvas view, its `data-view`.
  defp executions_view(html) do
    [element] =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#work-item-executions-canvas")
      |> Enum.to_list()

    element
    |> LazyHTML.attribute("data-view")
    |> List.first()
    |> Jason.decode!()
  end

  defp escalation(work_item),
    do:
      Repo.one(
        from e in Escalation,
          where: e.work_item_id == ^work_item.id,
          order_by: [desc: e.inserted_at],
          limit: 1
      )

  defp runs(work_item),
    do: Repo.aggregate(from(r in DispatchRun, where: r.work_item_id == ^work_item.id), :count)

  defp page(scope, number), do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  # The text of the element `selector`, its whitespace collapsed.
  defp line(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # The texts of the elements `selector` matches, each with its whitespace collapsed.
  defp texts(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end
end

defmodule ApiaryWeb.WorkItemLive.FindingsTest do
  # The work item page after a click on Approve that an open blocking finding stops
  # (`Apiary.Findings`): the action the page offers there, then the rule, where the page
  # shows why a move was not made.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Findings, Processes, Repo, Stages}
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  setup :register_and_log_in_user

  # Explore, whose one workflow runs only for new feedback, at a gate none, then Build, one
  # workflow at a person's gate. A take in's run is then a run of Build.
  defp process!(scope) do
    stage = fn id, name, sequence, gate ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => gate
      }
    end

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.(
            @explore,
            "Explore",
            [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
            %{"kind" => "none"}
          ),
          stage.(@build, "Build", [%{"workflow" => "implement-changes"}], %{
            "kind" => "person",
            "approvers" => "members"
          })
        ]
      })
  end

  # Explore, passed over; Build, the workflows `build` at a gate none; and Verify, which
  # returns to Build, at a person's gate.
  defp returning_process!(scope, build) do
    stage = fn id, name, sequence, gate ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => gate
      }
    end

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.(
            @explore,
            "Explore",
            [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
            %{"kind" => "none"}
          ),
          stage.(@build, "Build", Enum.map(build, &%{"workflow" => &1}), %{"kind" => "none"}),
          stage.(
            @verify,
            "Verify",
            [
              %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
            ],
            %{"kind" => "person", "approvers" => "members"}
          )
        ]
      })
  end

  # A taken in work item whose first run does `first` and ends; then the stage `stage_id`
  # owns `count` open blocking findings on the run's target, each with `attrs` too, stored
  # as they are, as a run of another process may raise one while the stage waits at its gate.
  defp raised!(scope, stage_id, count, first, attrs \\ %{}) do
    work_item = taken_in_fixture(scope)
    run = newest_run(work_item)

    :ok =
      Target.insert_new(work_item.organisation_id, work_item.workspace_id, [
        Target.dispatched(run.id)
      ])

    work_item = end_run!(work_item, first)
    for number <- 1..count, do: finding!(work_item, run, stage_id, number, attrs)
    work_item
  end

  # The open blocking finding `number` of the stage `stage_id` on the target of `run`,
  # with `attrs` too, stored as it is.
  defp finding!(work_item, run, stage_id, number, attrs) do
    %Findings.Finding{
      organisation_id: work_item.organisation_id,
      work_item_id: work_item.id,
      number: number,
      take_in: work_item.take_in,
      target_id: Target.dispatched_id(run.workspace_id, run.id),
      stage_id: stage_id,
      source_kind: "reviewer",
      source_name: "code-reviewer",
      severity: "blocking",
      place: %{"quote" => "total = price + tax - discount"},
      point: "The total is wrong",
      problem: "The tax is charged on the full price.",
      fix: "Subtract the discount first.",
      proof: "An order of 100.00 totals 110.00."
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  defp verdict(verdict, extra \\ %{}) do
    fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          Map.put(extra, "verdict", verdict),
          stage_id: run.stage_id
        )
    end
  end

  defp open!(conn, scope, work_item) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}")

    view
  end

  defp line(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  test "Approve at Explore's Confirm: write a comment and click Send, then the rule", ctx do
    work_item =
      raised!(ctx.scope, @explore, 1, fn run, registered ->
        push_result!(run, registered, understood_result())
      end)

    assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

    view = open!(ctx.conn, ctx.scope, work_item)
    refute has_element?(view, "#work-item-step-error")
    assert has_element?(view, "#work-item-feedback-send", "Send")
    view |> element("#work-item-step-go") |> render_click()

    # The line is above the Approve that was clicked, on the step card.
    assert line(view, "#work-item-step-error") ==
             "Write a comment and click Send. 1 blocking finding is open. " <>
               "Explore passes only when none is open."

    assert line(view, "#work-item-look-unfixed-list-0-0") == "Blocking The total is wrong."

    # Nothing told the page that the work item changed, so the line stays.
    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#work-item-step-error")
    assert Stages.at_row(Repo.reload!(work_item)).stage_id == @explore

    # On the Ticket tab the step card shows the line too; another tab clears it.
    scope = ctx.scope

    render_patch(
      view,
      ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/ticket"
    )

    refute has_element?(view, "#work-item-step-error")
    view |> element("#work-item-step-go") |> render_click()
    assert line(view, "#work-item-step-error") =~ "1 blocking finding is open."
  end

  # A run of another process raised the blocking finding while Build waits at its gate.
  test "Approve at a person's gate: write a comment and click Send, then the rule, and the list",
       ctx do
    process!(ctx.scope)
    work_item = raised!(ctx.scope, @build, 1, verdict("passed"))
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    view = open!(ctx.conn, ctx.scope, work_item)
    refute has_element?(view, "#work-item-stage-notice")
    view |> element("#work-item-stage-gate-approve") |> render_submit()

    assert line(view, "#work-item-stage-notice") ==
             "Write a comment and click Send. 1 blocking finding is open. " <>
               "Build passes only when none is open."

    list = "#work-item-look-unfixed"
    assert line(view, "#{list} h2") == "Findings left unfixed"
    assert line(view, "#{list}-list-0-0") == "Blocking The total is wrong."
    assert has_element?(view, "#work-item-feedback-send", "Send")
    assert Stages.at_row(Repo.reload!(work_item)).stage_id == @build
  end

  test "Approve at Explore's Confirm, clicked on the Ticket tab: write a comment and click Send",
       ctx do
    work_item =
      raised!(ctx.scope, @explore, 1, fn run, registered ->
        push_result!(run, registered, understood_result())
      end)

    scope = ctx.scope

    {:ok, view, _html} =
      live(
        ctx.conn,
        ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/ticket"
      )

    view |> element("#work-item-step-go") |> render_click()

    assert line(view, "#work-item-step-error") ==
             "Write a comment and click Send. 1 blocking finding is open. " <>
               "Explore passes only when none is open."
  end

  test "a stage outside a loop that ends with an open blocking finding stops and lists it",
       ctx do
    process!(ctx.scope)

    work_item =
      ctx.scope
      |> taken_in_fixture()
      |> end_run!(fn run, registered ->
        blocking_finding!(run, "The total is wrong")
        verdict("changes-requested").(run, registered)
      end)

    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
    view = open!(ctx.conn, ctx.scope, work_item)

    assert line(view, "#work-item-needs-points") ==
             "The agent used 1 of 1 review round, and 1 blocking finding is still open. " <>
               "Blocking The total is wrong. Subtract the discount first."
  end

  test "Explore with an open blocking finding stops and lists it on its tab", ctx do
    work_item =
      ctx.scope
      |> taken_in_fixture()
      |> end_run!(fn run, registered ->
        push_result!(run, registered, understood_result())
        blocking_finding!(run, "The proposal is too wide")
      end)

    assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
    view = open!(ctx.conn, ctx.scope, work_item)

    assert line(view, "#work-item-needs-points") ==
             "The agent used 1 of 1 review round, and 1 blocking finding is still open. " <>
               "Blocking The proposal is too wide. Subtract the discount first."
  end

  describe "findings left unfixed above the outputs at a gate" do
    @not_blocking %{severity: "non-blocking"}

    test "lists the stage's open non-blocking findings, each with its severity", ctx do
      process!(ctx.scope)
      work_item = raised!(ctx.scope, @build, 2, verdict("passed"), @not_blocking)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      view = open!(ctx.conn, ctx.scope, work_item)
      list = "#work-item-look-unfixed"

      assert line(view, "#{list} h2") == "Findings left unfixed"
      assert line(view, "#{list}-list-0-0") == "Not blocking The total is wrong."
      assert line(view, "#{list}-list-0-1") == "Not blocking The total is wrong."
      refute has_element?(view, "#{list}-list-0-by")
      refute has_element?(view, "#{list}-list-1")
      assert has_element?(view, "#work-item-stage-gate-approve")
    end

    test "a finding a person accepted follows the line of who accepted it", ctx do
      process!(ctx.scope)
      work_item = raised!(ctx.scope, @build, 1, verdict("passed"), @not_blocking)
      :ok = Findings.accept_open(Apiary.Stages.at_row(work_item), @build, ctx.scope.user.id)

      view = open!(ctx.conn, ctx.scope, work_item)
      list = "#work-item-look-unfixed-list"
      name = Regex.escape(ApiaryWeb.People.short(ctx.scope.user.email))

      assert line(view, "#{list}-0-by") =~ ~r/\AAccepted as it is in Build by #{name}, .+\.\z/
      assert line(view, "#{list}-0-0") == "Not blocking The total is wrong."
    end

    test "Build's tab lists a finding of Explore raised while Build waits at its gate", ctx do
      process!(ctx.scope)
      work_item = raised!(ctx.scope, @build, 1, verdict("passed"), @not_blocking)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      {:ok, view, _html} =
        live(
          ctx.conn,
          ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work/#{work_item.number}/stages/#{@build}"
        )

      refute has_element?(view, "#work-item-tab-unfixed")

      # A run of another process raises it; the page reads again on its next message.
      finding!(work_item, newest_run(work_item), @explore, 2, @not_blocking)
      send(view.pid, {:stage_changed, work_item.id})

      assert line(view, "#work-item-look-unfixed-list-0-0") == "Not blocking The total is wrong."
    end

    test "Explore's Confirm lists them on Explore's tab", ctx do
      work_item =
        raised!(
          ctx.scope,
          @explore,
          1,
          fn run, registered -> push_result!(run, registered, understood_result()) end,
          @not_blocking
        )

      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

      view = open!(ctx.conn, ctx.scope, work_item)
      list = "#work-item-look-unfixed"

      assert line(view, "#{list} h2") == "Findings left unfixed"
      assert line(view, "#{list}-list-0-0") == "Not blocking The total is wrong."
      refute has_element?(view, "#{list}-list-1")
      assert has_element?(view, "#work-item-step-go")
    end
  end

  # Explore, passed over; Build, two workflows at a gate none; Verify, which returns to
  # Build. Verify returned the work item with two findings, and Build runs again.
  describe "a stage that runs again after a return" do
    setup ctx do
      returning_process!(ctx.scope, ["implement-changes", "review-changes"])

      work_item =
        ctx.scope
        |> taken_in_fixture()
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))
        |> end_run!(fn run, registered ->
          blocking_finding!(run, "The export has no PDF", registered.id)
          blocking_finding!(run, "The total is wrong", registered.id)
          verdict("changes-requested").(run, registered)
        end)

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      %{work_item: work_item}
    end

    defp tab!(ctx, stage_id, work_item \\ nil) do
      %{number: number} = work_item || ctx.work_item

      {:ok, view, _html} =
        live(
          ctx.conn,
          ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work/#{number}/stages/#{stage_id}"
        )

      view
    end

    @wait "#work-item-tab-wait"

    test "its tab says who sent it back and lists the findings, also once answered", ctx do
      view = tab!(ctx, @build)
      assert line(view, "#{@wait}-h") == "Build is queued again, sent back by Verify."

      both = "Blocking The export has no PDF. Blocking The total is wrong."
      assert line(view, "#{@wait}-findings") == both

      live_stage_run!(ctx.work_item, @build)
      view = tab!(ctx, @build)
      assert line(view, "#{@wait}-h") == "Build is running again, sent back by Verify."
      # The findings stand right under the heading, with no line on what the agent reads.
      assert line(view, @wait) == "Build is running again, sent back by Verify. " <> both

      # The next workflow of the stage has them too.
      work_item = end_run!(ctx.work_item, verdict("passed"))
      assert newest_run(work_item).workflow == "review-changes"
      assert line(tab!(ctx, @build), "#{@wait}-findings") == both
    end

    test "a run that answers or comments started says those instead", ctx do
      work_item =
        end_run!(ctx.work_item, fn run, registered ->
          push_result!(run, registered, questions_result(["Which font?"]))
        end)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item
      attempt = newest_run(work_item).attempt
      {:ok, _} = Apiary.WorkItems.answer(ctx.scope, work_item, attempt, %{"1" => "Serif."})

      view = tab!(ctx, @build)
      assert line(view, "#{@wait}-h") == "Build is queued again, with your answers."
      refute has_element?(view, "#{@wait}-findings")

      # The workflow after it is of the same round.
      end_run!(work_item, verdict("passed"))

      assert line(tab!(ctx, @build), "#{@wait}-h") ==
               "Build is queued again, sent back by Verify."
    end

    test "a member's comments on the stage start another round", ctx do
      flow = ApiaryWeb.WorkItemLive.Workflow.page(ctx.scope, ctx.work_item)
      attempt = newest_run(ctx.work_item).attempt

      back = fn run ->
        ApiaryWeb.WorkItemLive.Workflow.sent_back(flow, flow.stage, ctx.work_item, [run])
      end

      sent = %{sent: true, process: nil, attempt: attempt}
      assert back.(sent) == nil
      assert %{stage: "Verify"} = back.(%{sent | sent: false})
      assert %{stage: "Verify"} = back.(%{sent | process: "fix-checks"})
      assert %{stage: "Verify"} = back.(%{sent | attempt: 1})
    end

    test "the later stage's tab says where it sent it until it runs again", ctx do
      view = tab!(ctx, @verify)
      assert line(view, "#work-item-tab-sent-to") == "Verify sent it back to Build."
      refute has_element?(view, "#work-item-tab-sent-to ul")

      view |> element("#work-item-tab-sent-to a", "Build") |> render_click()
      assert has_element?(view, "#{@wait}-findings")
      refute has_element?(view, "#work-item-tab-sent-to")

      ctx.work_item |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))
      refute has_element?(tab!(ctx, @verify), "#work-item-tab-sent-to")
      refute has_element?(tab!(ctx, @build), "#{@wait}-h")
    end

    test "the page of the run that sent it back keeps what the run found", ctx do
      page = fn stage_id ->
        run =
          Repo.one!(
            from r in Apiary.Runs.Run,
              join: d in Apiary.Dispatches.DispatchRun,
              on: d.id == r.dispatch_run_id,
              where: d.work_item_id == ^ctx.work_item.id and d.stage_id == ^stage_id,
              order_by: r.number,
              limit: 1
          )

        path = ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/runs/#{run.number}"
        {:ok, view, _html} = live(ctx.conn, path)
        view
      end

      Repo.update_all(from(f in Findings.Finding, where: f.work_item_id == ^ctx.work_item.id),
        set: [state: "fixed"]
      )

      view = page.(@verify)

      assert line(view, "#run-sent-back") ==
               "Sent back to Build. Blocking The export has no PDF. Blocking The total is wrong."

      refute has_element?(page.(@build), "#run-sent-back")
    end
  end

  describe "the findings that sent the work item back" do
    # Verify returned the work item to Build with two findings, and Build stopped.
    setup ctx do
      returning_process!(ctx.scope, ["implement-changes"])

      work_item =
        ctx.scope
        |> taken_in_fixture()
        |> end_run!(verdict("passed"))
        |> end_run!(fn run, registered ->
          blocking_finding!(run, "The export has no PDF", registered.id)
          blocking_finding!(run, "The total is wrong", registered.id)
          verdict("changes-requested").(run, registered)
        end)
        |> end_run!(
          verdict("escalate", %{
            "points" => [%{"text" => "One part needs a decision.", "action" => "run_again"}]
          })
        )

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      %{work_item: work_item}
    end

    defp go_on(view) do
      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "accept"})
    end

    defp states(work_item),
      do:
        Repo.all(
          from f in Findings.Finding,
            where: f.work_item_id == ^work_item.id,
            order_by: f.number,
            select: f.state
        )

    test "are listed with the stage they come from, and the accept accepts them", ctx do
      view = open!(ctx.conn, ctx.scope, ctx.work_item)

      assert line(view, "#work-item-needs-returned") ==
               "Blocking The export has no PDF.Verify Blocking The total is wrong.Verify"

      go_on(view)
      view |> form("#spend-dialog-form") |> render_submit()

      assert states(ctx.work_item) == ["accepted", "accepted"]
      assert Stages.at_row(Repo.reload!(ctx.work_item)).stage_id == @verify
    end

    test "are not on the card of a paused stage", ctx do
      {:ok, work_item} =
        Stages.resolve_escalation(ctx.scope, ctx.work_item, :another_round, nil,
          expect_stage: @build
        )

      work_item = end_run!(work_item, nil, %{exit_fault_from: "qory"})
      view = open!(ctx.conn, ctx.scope, work_item)
      assert has_element?(view, "#work-item-needs-paused")
      refute has_element?(view, "#work-item-needs-returned")
      assert states(work_item) == ["open", "open"]
    end

    test "one closed while the dialog is open: the accept changes nothing", ctx do
      view = open!(ctx.conn, ctx.scope, ctx.work_item)
      go_on(view)

      Repo.update_all(
        from(f in Findings.Finding, where: f.work_item_id == ^ctx.work_item.id and f.number == 1),
        set: [state: "fixed"]
      )

      view |> form("#spend-dialog-form") |> render_submit()

      assert states(ctx.work_item) == ["fixed", "open"]
      assert Stages.at_row(Repo.reload!(ctx.work_item)).stage_id == @build
      assert line(view, "#work-item-needs-returned") == "Blocking The total is wrong.Verify"
    end

    test "read as accepted in Build on Verify's tab", ctx do
      view = open!(ctx.conn, ctx.scope, ctx.work_item)
      go_on(view)
      view |> form("#spend-dialog-form") |> render_submit()
      work_item = end_run!(ctx.work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      view = open!(ctx.conn, ctx.scope, work_item)
      list = "#work-item-look-unfixed-list"
      assert line(view, "#{list}-0-by") =~ "Accepted as it is in Build by "
      assert line(view, "#{list}-0-0") == "Blocking The export has no PDF."
    end
  end
end

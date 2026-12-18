defmodule ApiaryWeb.WorkItemLive.FindingsTest do
  # The work item page after a click on Approve that an open blocking finding stops
  # (`Apiary.Findings`): the action the page offers there, then the rule, where the page
  # shows why a move was not made.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Findings, Processes, Repo, Stages}
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"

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

  defp verdict(verdict) do
    fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          %{"verdict" => verdict},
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

  test "Approve at Explore's Confirm: click Ask for a new proposal, then the rule", ctx do
    work_item =
      raised!(ctx.scope, @explore, 1, fn run, registered ->
        push_result!(run, registered, understood_result())
      end)

    assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

    view = open!(ctx.conn, ctx.scope, work_item)
    refute has_element?(view, "#work-item-step-error")
    assert has_element?(view, "#work-item-explore-gate-send", "Ask for a new proposal")
    view |> element("#work-item-step-go") |> render_click()

    # The line is under the Approve that was clicked, on the step card, and quotes the
    # gate's button.
    assert line(view, "#work-item-step-error") ==
             "Click Ask for a new proposal. 1 blocking finding is open. " <>
               "Explore passes only when none is open."

    assert line(view, "#work-item-step-unfixed-list-0-0") == "Blocking The total is wrong."
    refute has_element?(view, "#work-item-explore-gate-error")

    # Nothing told the page that the work item changed, so the line stays.
    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#work-item-step-error")
    assert has_element?(view, "#work-item-explore-gate button", "Ask for a new proposal")
    assert Stages.at_row(Repo.reload!(work_item)).stage_id == @explore

    # On the Ticket tab, which has no gate, the step card shows the line too; another tab
    # clears it.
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
  test "Approve at a person's gate: click Request changes, then the rule, and the list", ctx do
    process!(ctx.scope)
    work_item = raised!(ctx.scope, @build, 1, verdict("passed"))
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    view = open!(ctx.conn, ctx.scope, work_item)
    refute has_element?(view, "#work-item-stage-notice")
    view |> element("#work-item-stage-gate-approve") |> render_submit()

    assert line(view, "#work-item-stage-notice") ==
             "Click Request changes. 1 blocking finding is open. " <>
               "Build passes only when none is open."

    list = "#work-item-stage-gate-unfixed"
    assert line(view, "#{list} h3") == "Findings left unfixed"
    assert line(view, "#{list}-list-0-0") == "Blocking The total is wrong."
    assert has_element?(view, "#work-item-stage-gate-ask-changes", "Request changes")
    assert Stages.at_row(Repo.reload!(work_item)).stage_id == @build
  end

  test "Approve at Explore's Confirm, clicked on the Ticket tab: click Ask for a new proposal",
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
             "Click Ask for a new proposal. 1 blocking finding is open. " <>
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
               "Blocking f1: The total is wrong. Subtract the discount first."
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
               "Blocking f1: The proposal is too wide. Subtract the discount first."
  end

  describe "findings left unfixed on the gate card" do
    @not_blocking %{severity: "non-blocking"}

    test "lists the stage's open non-blocking findings, each with its severity", ctx do
      process!(ctx.scope)
      work_item = raised!(ctx.scope, @build, 2, verdict("passed"), @not_blocking)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      view = open!(ctx.conn, ctx.scope, work_item)
      list = "#work-item-stage-gate-unfixed"

      assert line(view, "#{list} h3") == "Findings left unfixed"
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
      list = "#work-item-stage-gate-unfixed-list"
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

      assert line(view, "#work-item-tab-unfixed-list-0-0") == "Not blocking The total is wrong."
    end

    # At Explore's Confirm the step card is the stage's one card, with no gate card.
    test "Explore's Confirm lists them on the step card", ctx do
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
      list = "#work-item-step-unfixed"

      assert line(view, "#{list} h3") == "Findings left unfixed"
      assert line(view, "#{list}-list-0-0") == "Not blocking The total is wrong."
      refute has_element?(view, "#{list}-list-1")
      assert has_element?(view, "#work-item-step-go")
    end
  end
end

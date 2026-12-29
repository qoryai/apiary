defmodule ApiaryWeb.WorkItemLive.TakeInStartTest do
  # A work item taken in from a change request at the start of its take in, in no stage,
  # on its page: its start run reads as any run, the stages are none reached and there is
  # no Explore; once that run ended with no stage picked, why, and Start at; and the lines
  # of the stage the take in started at, with the stages it skipped.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.StagesFixtures, only: [end_run!: 2, starts_fixture: 3, start_id: 1]
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @talk "st_p9w5cvh311"
  @draft "st_6ns22c4pav"
  @check "st_m1mqbeywdg"

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = ticket_connection_fixture(scope)

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      title: "example/shop",
      target_system: "code.example.com",
      target_path: "example/shop"
    })

    stage = fn id, name, sequence ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "outputs" => [],
        "sequence" => sequence,
        "gate" => %{"kind" => "person", "approvers" => "members"}
      }
    end

    [first | _rest] = Processes.default_document("software")["stages"]

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          first,
          stage.(@talk, "Talk", []),
          stage.(@draft, "Draft", [%{"workflow" => "draft-it"}]),
          stage.(@check, "Check", [%{"workflow" => "check-it"}])
        ]
      })

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: "R_shop",
        path: "example/shop",
        external_ref: "#44",
        write_path: "fix"
      )

    %{row: row}
  end

  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}

  # The work item of the change request, taken in where the process Triage picks the
  # start, so its start run is queued.
  defp started!(%{scope: scope, row: row}) do
    starts_fixture(scope.workspace, [@triage], "triage")

    {:ok, work_item} = WorkItems.take_in_change_request(scope, row.public_id, %{})
    work_item
  end

  # The same, its start run ended with no stage picked: it was lost.
  defp ended!(ctx) do
    work_item = started!(ctx)

    Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :lost]
    )

    work_item
  end

  defp page(scope, number, rest \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> rest

  # The view the Executions tab's canvas draws.
  defp executions(conn, scope, number) do
    {:ok, _view, html} = live(conn, page(scope, number, "/executions"))

    [element] =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#work-item-executions-canvas")
      |> Enum.to_list()

    element |> LazyHTML.attribute("data-view") |> List.first() |> Jason.decode!()
  end

  defp card(view, name), do: Enum.find(view["stages"], &(&1["name"] == name))

  test "the start card's heading is the name the stack declares for the workflow" do
    start = %{workflow: "triage-review", name: "Analyze feedback", points: nil, picks: []}

    html =
      render_component(&ApiaryWeb.WorkItemLive.StageComponents.start_card/1,
        start: start,
        status: :queued
      )

    assert html =~ ~r{<h2 id="work-item-start-h">\s*Analyze feedback\s*</h2>}
    refute html =~ "triage-review"
  end

  test "the Thread names the start run by its workflow, in no stage and after a stage", ctx do
    work_item = started!(ctx)
    end_run!(work_item, nil)

    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number, "/thread"))
    assert has_element?(view, "[id^='work-item-thread-ev-']", "triage-review started")
    refute has_element?(view, "[id^='work-item-thread-ev-']", "Explore")

    {:ok, _placed} = Stages.start_at(ctx.scope, work_item, @check)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number, "/thread"))
    assert has_element?(view, "[id^='work-item-thread-ev-']", "triage-review started")
    refute has_element?(view, "[id^='work-item-thread-ev-']", "Explore")
  end

  describe "while its start run is queued" do
    test "the run reads as any run, no stage is reached, and there is no Explore", ctx do
      work_item = started!(ctx)
      {:ok, view, html} = live(ctx.conn, page(ctx.scope, work_item.number))

      # The stack declares no name for the workflow: the card names it by its id.
      assert has_element?(view, "#work-item-start h2", "triage-review")
      assert has_element?(view, "#work-item-start-state", "Queued")
      refute has_element?(view, "#work-item-start-form")
      refute html =~ "Explore reads"
      refute has_element?(view, "#work-item-head-meta", "Explore")
      refute has_element?(view, "#work-item-tabs a", "Explore")
      refute has_element?(view, "#work-item-head-stages [aria-current]")
      assert has_element?(view, "#work-item-head-stages-#{@check}")

      assert {:error, {:live_redirect, %{to: to}}} =
               live(ctx.conn, page(ctx.scope, work_item.number, "/explore"))

      assert to == page(ctx.scope, work_item.number)

      view = executions(ctx.conn, ctx.scope, work_item.number)

      for name <- ["Talk", "Draft", "Check"],
          do: assert(card(view, name)["run"] == %{"place" => "later", "word" => "Not started"})
    end
  end

  test "under a v2 file, its stages are those of the process that starts at take in", ctx do
    work_item = started!(ctx)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))

    assert has_element?(view, "#work-item-start")

    for id <- [@talk, @draft, @check],
        do: assert(has_element?(view, "#work-item-head-stages-#{id}"))

    triage =
      ctx.scope.workspace
      |> Processes.current()
      |> Processes.processes()
      |> Enum.find(&(&1["id"] == start_id("triage")))

    [%{"id" => triage_stage}] = triage["stages"]
    refute has_element?(view, "#work-item-head-stages-#{triage_stage}")
  end

  describe "while its start run runs" do
    test "Executions draws the stages, none reached, and the lane of the start run's " <>
           "process, at Now",
         ctx do
      work_item = started!(ctx)

      Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
        set: [state: :handed_over]
      )

      {:ok, page_view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))
      assert has_element?(page_view, "#work-item-start-state", "Running")

      view = executions(ctx.conn, ctx.scope, work_item.number)

      for name <- ["Talk", "Draft", "Check"],
          do: assert(card(view, name)["run"] == %{"place" => "later", "word" => "Not started"})

      triage = start_id("triage")

      assert [%{"name" => "Deliver"}, %{"id" => ^triage, "stages" => [triage_card]}] =
               view["processes"]

      assert triage_card["run"] == %{"place" => "now", "word" => "Now"}
      assert %{"state" => "running", "current" => true} = triage_card["states"]["0"]
    end

    test "Executions keeps the lane of the start run's process once the file no longer has it",
         ctx do
      %{scope: scope} = ctx
      work_item = started!(ctx)

      Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
        set: [state: :handed_over]
      )

      # A process that starts on a conflict with the base too, which never ran.
      starts_fixture(
        scope.workspace,
        [
          %{
            "id" => "resolve",
            "workflow" => "resolve-conflicts",
            "when" => %{"event" => "change.conflicted"}
          },
          @triage
        ],
        "triage"
      )

      triage = start_id("triage")
      view = executions(ctx.conn, scope, work_item.number)

      assert [%{"name" => "Deliver"}, %{"id" => ^triage, "number" => 3}] = view["processes"]

      # A new version of the file without Triage: its start run keeps its lane.
      version = Processes.current(scope.workspace)

      processes =
        for process <- version.document["processes"],
            process["id"] != triage,
            do: Map.delete(process, "start_stage")

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{version.document | "processes" => processes})

      view = executions(ctx.conn, scope, work_item.number)

      assert [
               %{"name" => "Deliver"},
               %{"id" => ^triage, "number" => 3, "name" => "triage-review", "stages" => [card]}
             ] = view["processes"]

      assert %{"state" => "running"} = card["states"]["0"]
    end
  end

  describe "once its start run ended with no stage picked" do
    test "says why, and starts the work at the stage a member picks", ctx do
      work_item = ended!(ctx)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))

      assert has_element?(view, "#work-item-start-points li")
      refute has_element?(view, "#work-item-start-state")
      assert has_element?(view, "#work-item-head-stage-status", "Waits for a person")
      refute has_element?(view, "#work-item-start-form input[value=#{@talk}]")
      assert has_element?(view, "#work-item-start-form input[value=#{@draft}]")
      assert has_element?(view, "#work-item-start-form input[value=#{@check}][checked]")

      view
      |> form("#work-item-start-form", %{"start" => %{"stage" => @draft}})
      |> render_submit()

      assert %WorkItem{stage_id: @draft, start_stage_id: @draft} =
               Apiary.Stages.at_row(Repo.reload!(work_item))

      refute has_element?(view, "#work-item-start")
      assert has_element?(view, "#work-item-head-stages [aria-current]", "Draft")
    end

    test "says why where Start at was refused, and starts nothing", ctx do
      work_item = ended!(ctx)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))

      # A stage that can't start the work, as a forged form sends.
      view
      |> element("#work-item-start-form")
      |> render_submit(%{"start" => %{"stage" => @talk}})

      assert has_element?(view, "#work-item-start-error", "The work item changed")
      assert %WorkItem{stage_id: nil} = Apiary.Stages.at_row(Repo.reload!(work_item))

      # Another member started it meanwhile, before the page heard of it: the page read
      # again has no Start at, and says why as its error.
      {:ok, _work_item} = Stages.start_at(ctx.scope, work_item, @check)
      html = render_submit(view, "start_at", %{"start" => %{"stage" => @draft}})

      assert html =~ "The work item changed"
      refute has_element?(view, "#work-item-start")
      assert %WorkItem{stage_id: @check} = Apiary.Stages.at_row(Repo.reload!(work_item))
    end

    test "the Work items list says it waits for a person, not that Explore's run stopped", ctx do
      work_item = ended!(ctx)

      {:ok, _view, html} =
        live(ctx.conn, ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work")

      assert html =~ "##{work_item.number}"
      assert html =~ "Waits for a person"
      refute html =~ "Explore&#39;s run"
    end

    test "has no Start at for a member who may not take work in", ctx do
      work_item = ended!(ctx)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.TakesNothingIn)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))

      assert has_element?(view, "#work-item-start-points li")
      refute has_element?(view, "#work-item-start-form")

      # A Start at sent all the same starts nothing, and says why.
      render_submit(view, "start_at", %{"start" => %{"stage" => @draft}})
      assert has_element?(view, "#work-item-start-error", "Your access or the work item changed")
      assert %WorkItem{stage_id: nil} = Apiary.Stages.at_row(Repo.reload!(work_item))
    end
  end

  describe "the stage the take in started at" do
    test "says why on the rail and on Executions, and the stages before it read Skipped",
         ctx do
      work_item = ended!(ctx)
      {:ok, _work_item} = Stages.start_at(ctx.scope, work_item, @check)

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [start_reason: "The change is **drafted**; it needs its `checks`."]
      )

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))

      assert has_element?(
               view,
               "#work-item-stage-started",
               "Started at Check: The change is drafted; it needs its checks."
             )

      assert has_element?(view, "#work-item-stage-started b", "drafted")

      # A start a member picked has no line of why.
      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [start_reason: nil])
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item.number))
      refute has_element?(view, "#work-item-stage-started")

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [start_reason: "The change is **drafted**; it needs its `checks`."]
      )

      view = executions(ctx.conn, ctx.scope, work_item.number)

      assert card(view, "Check")["run"]["line"] ==
               "Started here: The change is drafted; it needs its checks."

      assert card(view, "Talk")["run"] == %{"place" => "before", "word" => "Skipped"}
      assert card(view, "Draft")["run"] == %{"place" => "before", "word" => "Skipped"}
      assert card(view, "Draft")["lanes"] == []

      # A stage passed over that a run of the take in ran in reads as one that ran.
      Repo.update_all(
        from(r in DispatchRun, where: r.work_item_id == ^work_item.id and r.stage_id == @check),
        set: [stage_id: @draft]
      )

      view = executions(ctx.conn, ctx.scope, work_item.number)
      refute card(view, "Draft")["run"]["word"] == "Skipped"
      assert card(view, "Draft")["lanes"] != []
      assert card(view, "Talk")["run"]["word"] == "Skipped"
    end
  end
end

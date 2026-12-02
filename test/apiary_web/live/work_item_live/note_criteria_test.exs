defmodule ApiaryWeb.WorkItemLive.NoteCriteriaTest do
  # The group "Criteria this note changes" under the note of Request changes, of Move back
  # while a stage waits for inputs, and of an escalation: one box per live criterion of the
  # work item's newest acceptance criteria, none without criteria. The spend dialog shows
  # the boxes again, ticked as on the page, and the act keeps the dialog's ticks
  # (`Apiary.Stages.NoteCriteria`). Every state comes from real runs.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [understood_result: 0]

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @workflows ~w(shape-a-ticket plan-the-build verify-a-ticket)

  @legend "Criteria this note changes"
  @hint "The next run can change only the criteria you tick. Tick none if your note changes no criterion."

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope} do
    workspace = scope.workspace

    :ok =
      Processes.record_declared(
        workspace,
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++ @workflows
      )

    for workflow <- @workflows do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    for name <- ~w(spec build-report verify-report) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope)
    :ok
  end

  # The default process with Shape writing the spec and the acceptance criteria, Build
  # running plan-the-build at a person's gate, and Verify requiring the verify report,
  # which no run writes: once Build passes, Verify waits for inputs.
  defp process!(scope) do
    document = Processes.default_document("software")
    gate = %{"kind" => "person", "approvers" => "members"}

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" => [
              %{"type" => "spec", "required" => false},
              %{"type" => "acceptance-criteria", "required" => false}
            ],
            "gate" => gate
          })

        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "acceptance-criteria", "required" => false}],
            "sequence" => [%{"workflow" => "plan-the-build"}],
            "outputs" => [%{"type" => "build-report", "required" => false}],
            "gate" => gate
          })

        %{"id" => @verify} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "verify-report", "required" => true}],
            "sequence" => [%{"workflow" => "verify-a-ticket"}],
            "outputs" => [],
            "gate" => gate
          })

        stage ->
          stage
      end)

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
  end

  defp reload(%WorkItem{id: id}), do: Repo.get!(WorkItem, id)

  defp page(scope, number), do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  defp end_run(work_item, fun), do: work_item |> reload() |> end_run!(fun) |> reload()

  defp json!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Repo.get!(WorkItem, run.work_item_id),
        type,
        document,
        stage_id: run.stage_id
      )
  end

  # A work item at Build after its run, which ended with `verdict`: at Build's gate for a
  # verdict passed. Shape's run stored `criteria` as the acceptance criteria (`ac-1` and
  # `ac-3` live, `ac-2` removed, by default), or none for nil.
  defp at_build!(scope, criteria, verdict \\ %{"verdict" => "passed"}) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    work_item =
      end_run(work_item, fn run, _registered ->
        if criteria, do: json!(run, "acceptance-criteria", criteria)
        json!(run, "verdict", %{"verdict" => "passed"})
      end)

    {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    end_run(work_item, fn run, _registered -> json!(run, "verdict", verdict) end)
  end

  defp at_gate!(scope, criteria \\ criteria_document()) do
    work_item = at_build!(scope, criteria)
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
    work_item
  end

  defp escalated!(scope, criteria \\ criteria_document()) do
    verdict = %{
      "verdict" => "escalate",
      "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
    }

    work_item = at_build!(scope, criteria, verdict)
    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
    work_item
  end

  defp waiting_inputs!(scope, criteria \\ criteria_document()) do
    work_item = at_gate!(scope, criteria)
    {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
    work_item = reload(work_item)
    assert %WorkItem{stage_id: @verify, stage_state: :waiting_inputs} = work_item
    work_item
  end

  # The labels of the boxes of the group `id`, in order, with the ids of the ticked ones.
  defp boxes(view, id) do
    document = view |> render() |> LazyHTML.from_document()

    labels =
      document
      |> LazyHTML.query("fieldset##{id} label")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))

    ticked =
      document
      |> LazyHTML.query("fieldset##{id} input[type=checkbox][checked]")
      |> LazyHTML.attribute("value")

    {labels, ticked}
  end

  @labels [
    "AC-1 · The checkout takes a gift card code.",
    "AC-3 · The basket shows what the gift card leaves to pay."
  ]

  defp assert_group(view, id) do
    assert has_element?(view, "fieldset##{id} > legend", @legend)
    assert has_element?(view, "fieldset##{id}[aria-describedby='#{id}-hint']")
    assert has_element?(view, "##{id}-hint", @hint)
    assert boxes(view, id) == {@labels, []}
    assert has_element?(view, "input##{id}-ac-1[name='criteria[]'][value='ac-1']")
    assert has_element?(view, "label[for='#{id}-ac-1']")
  end

  # Confirms the spend dialog that the act opened: it shows the group with `ticked`, and
  # Confirm sends `criteria`, or the boxes as they are for nil.
  defp confirm!(view, ticked, criteria \\ nil) do
    assert has_element?(view, "#spend-dialog")
    assert has_element?(view, "fieldset#spend-dialog-criteria > legend", @legend)
    assert boxes(view, "spend-dialog-criteria") == {@labels, ticked}

    form = form(view, "#spend-dialog-form")
    if criteria, do: render_submit(form, %{"criteria" => criteria}), else: render_submit(form)
  end

  defp decision(work_item, kind),
    do:
      Repo.one!(
        from d in GateDecision, where: d.work_item_id == ^work_item.id and d.kind == ^kind
      )

  describe "Request changes" do
    test "shows one box per live criterion, and keeps the ticks the dialog confirms",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()
      assert_group(view, "work-item-stage-gate-changes-criteria")

      view
      |> form("#work-item-stage-gate-changes", %{
        "note" => "Name the price rule.",
        "criteria" => ["ac-3", "ac-1"]
      })
      |> render_submit()

      confirm!(view, ["ac-1", "ac-3"])

      assert %GateDecision{note: "Name the price rule.", criteria: ["ac-1", "ac-3"]} =
               decision(work_item, :request_changes)
    end

    test "keeps the dialog's ticks where they differ from the form's",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()

      view
      |> form("#work-item-stage-gate-changes", %{
        "note" => "Name the price rule.",
        "criteria" => ["ac-1"]
      })
      |> render_submit()

      confirm!(view, ["ac-1"], ["ac-3"])
      assert %GateDecision{criteria: ["ac-3"]} = decision(work_item, :request_changes)
    end

    test "the boxes ticked in the dialog stay ticked while the note changes, and Confirm keeps them",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()

      view
      |> form("#work-item-stage-gate-changes", %{
        "note" => "Name the price rule.",
        "criteria" => ["ac-1"]
      })
      |> render_submit()

      assert boxes(view, "spend-dialog-criteria") == {@labels, ["ac-1"]}

      view
      |> element("#spend-dialog-form")
      |> render_change(%{"note" => "Name the price rule and the coupon.", "criteria" => ["ac-3"]})

      assert boxes(view, "spend-dialog-criteria") == {@labels, ["ac-3"]}

      view |> form("#spend-dialog-form") |> render_submit()

      assert %GateDecision{note: "Name the price rule and the coupon.", criteria: ["ac-3"]} =
               decision(work_item, :request_changes)
    end

    test "refuses ticks that are not the live criteria, shows the notice and stores nothing",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      for criteria <- [["ac-1", "ac-1"], ["ac-9"], "ac-1", %{"0" => "ac-1"}] do
        # The form stays open after a refusal.
        unless has_element?(view, "#work-item-stage-gate-changes"),
          do: view |> element("#work-item-stage-gate-ask-changes") |> render_click()

        view
        |> form("#work-item-stage-gate-changes", %{"note" => "Name the price rule."})
        |> render_submit()

        view
        |> element("#spend-dialog-form")
        |> render_submit(%{"note" => "Name the price rule.", "criteria" => criteria})

        assert render(view) =~ "Reload the page and act again", inspect(criteria)

        assert Repo.all(
                 from d in GateDecision,
                   where: d.work_item_id == ^work_item.id and d.kind == :request_changes
               ) == []

        assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
      end
    end

    test "with no box ticked keeps an empty list", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()

      view
      |> form("#work-item-stage-gate-changes", %{"note" => "Name the price rule."})
      |> render_submit()

      confirm!(view, [])
      assert %GateDecision{criteria: []} = decision(work_item, :request_changes)
    end

    test "without acceptance criteria shows no group", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()
      assert has_element?(view, "#work-item-stage-gate-changes")
      refute has_element?(view, "#work-item-stage-gate-changes-criteria")
      refute render(view) =~ @legend

      view
      |> form("#work-item-stage-gate-changes", %{"note" => "Name the price rule."})
      |> render_submit()

      assert has_element?(view, "#spend-dialog")
      refute has_element?(view, "#spend-dialog-criteria")
      view |> form("#spend-dialog-form") |> render_submit()

      assert %GateDecision{criteria: []} = decision(work_item, :request_changes)
    end
  end

  describe "Move back while a stage waits for inputs" do
    test "shows one box per live criterion, and keeps the ticks", %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert_group(view, "work-item-stage-move-criteria")

      view
      |> form("#work-item-stage-move", %{
        "stage" => @build,
        "note" => "Show the gift card total.",
        "criteria" => ["ac-3"]
      })
      |> render_submit()

      confirm!(view, ["ac-3"])

      assert %GateDecision{note: "Show the gift card total.", criteria: ["ac-3"]} =
               decision(work_item, :move)
    end

    test "without acceptance criteria shows no group", %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-move")
      refute has_element?(view, "#work-item-stage-move-criteria")
    end
  end

  describe "an escalation's note" do
    test "shows one box per live criterion in the escalation's form, and keeps the ticks",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      id = "work-item-stage-escalation-criteria"
      assert_group(view, id)

      # The boxes are under the points, outside the escalation card's form, which they
      # name.
      assert has_element?(view, "##{id}-ac-1[form='work-item-stage-escalation-form']")

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{
        "how" => "another_round",
        "note" => "Use the sale price.",
        "criteria" => ["ac-1"]
      })

      confirm!(view, ["ac-1"])

      assert %Escalation{note: "Use the sale price.", criteria: ["ac-1"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    test "without acceptance criteria shows no group", %{conn: conn, scope: scope} do
      work_item = escalated!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-escalation-note")
      refute has_element?(view, "#work-item-stage-escalation-criteria")
    end
  end
end

defmodule ApiaryWeb.WorkItemLive.NoteCriteriaTest do
  # The tick "Let the run change AC-n" on a comment at a gate, and the group "Criteria this
  # note changes" under the note of Move back
  # while a stage waits for inputs, and of an escalation: one box per live criterion of the
  # work item's newest acceptance criteria, none without criteria. The spend dialog
  # repeats neither, and the act keeps the page's ticks (`Apiary.Stages.NoteCriteria`). The group shows only where the criteria are locked:
  # after Shape, the last stage whose outputs list them. An escalation whose run stopped on
  # a fault in Qory pauses the stage: a pause line and Run another round above the note
  # (`Apiary.Stages.StopCause.paused?/1`). Every state comes from real runs.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [questions_result: 1, understood_result: 0]

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"

  @workflows ~w(shape-a-ticket plan-the-build verify-a-ticket)

  @legend "Criteria this note changes"
  @hint "The next run changes only the criteria you tick or ask to change in your note."

  # The hint where the act's run starts in a stage whose criteria are not locked: that run
  # changes any criterion, and the ticks limit the runs from the first locked stage on.
  @from_build "From Build on, runs change only the criteria you tick or ask to change in your note."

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
  # which no run writes: once Build passes, Verify waits for inputs. `build` and `verify`
  # are merged into Build and Verify.
  defp process!(scope, build \\ %{}, verify \\ %{}) do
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
          |> Map.merge(build)

        %{"id" => @verify} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "verify-report", "required" => true}],
            "sequence" => [%{"workflow" => "verify-a-ticket"}],
            "outputs" => [],
            "gate" => gate
          })
          |> Map.merge(verify)

        stage ->
          stage
      end)

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
  end

  defp reload(%WorkItem{id: id}), do: Apiary.Stages.at_row(Repo.get!(WorkItem, id))

  defp page(scope, number), do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  defp end_run(work_item, fun), do: work_item |> reload() |> end_run!(fun) |> reload()

  defp json!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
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

  # The labels show AC-3's bold word without its marks.
  defp marked_criteria do
    update_in(
      criteria_document(),
      ["criteria", Access.at(2), "text"],
      &String.replace(&1, "gift card", "**gift card**")
    )
  end

  defp at_gate!(scope, criteria \\ marked_criteria()) do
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

  # A work item on Fast track escalated at Build, in a process of Explore, whose outputs
  # list the acceptance criteria, Shape, whose gate offers the tracks and whose outputs do
  # not list them, and Build, which requires the spec on Standard only. The criteria are
  # locked at Shape and Build. Build's run stored the criteria, then escalated.
  defp switch_escalated!(scope) do
    document = Processes.default_document("software")
    gate = %{"kind" => "person", "approvers" => "members"}

    stages =
      for stage <- document["stages"], stage["id"] in [@explore, @shape, @build] do
        case stage do
          %{"id" => @explore} ->
            Map.update(
              stage,
              "outputs",
              [],
              &(&1 ++ [%{"type" => "acceptance-criteria", "required" => false}])
            )

          %{"id" => @shape} ->
            stage
            |> Map.drop(["when", "unless"])
            |> Map.merge(%{
              "inputs" => [],
              "sequence" => [%{"workflow" => "shape-a-ticket"}],
              "outputs" => [],
              "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])
            })

          %{"id" => @build} ->
            Map.merge(stage, %{
              "inputs" => [
                %{"type" => "spec", "required" => true, "unless" => %{"track" => "fast-track"}}
              ],
              "sequence" => [%{"workflow" => "plan-the-build"}],
              "outputs" => [],
              "gate" => gate
            })
        end
      end

    tracks = [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast track"}
    ]

    {:ok, _version} =
      Processes.save(
        scope,
        scope.workspace,
        Map.merge(document, %{"stages" => stages, "tracks" => tracks})
      )

    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    shaped =
      end_run(work_item, fn run, _registered ->
        json!(run, "verdict", %{"verdict" => "passed"})
      end)

    assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = shaped
    {:ok, _built} = Stages.approve(scope, shaped, nil, expect_stage: @shape, track: "fast-track")
    assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

    escalated =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", criteria_document())

        json!(run, "verdict", %{
          "verdict" => "escalate",
          "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
        })
      end)

    assert %WorkItem{stage_id: @build, stage_state: :escalated} = escalated
    assert [%{id: "standard"}] = Stages.switch_tracks(escalated)
    escalated
  end

  # A work item at Shape after Shape's run stored the acceptance criteria and ended with
  # `verdict`. Shape lists the criteria among its outputs, so they are not locked there.
  defp at_shape!(scope, verdict) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    end_run(work_item, fn run, _registered ->
      json!(run, "acceptance-criteria", criteria_document())
      json!(run, "verdict", verdict)
    end)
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

  defp assert_group(view, id, hint \\ @hint) do
    assert has_element?(view, "fieldset##{id} > legend", @legend)
    assert has_element?(view, "fieldset##{id}[aria-describedby='#{id}-hint']")
    assert has_element?(view, "##{id}-hint", hint)
    assert boxes(view, id) == {@labels, []}
    assert has_element?(view, "input##{id}-ac-1[name='criteria[]'][value='ac-1']")
    assert has_element?(view, "label[for='#{id}-ac-1']")
  end

  # Confirms the spend dialog that the act opened, which repeats neither the note nor the
  # boxes of the page.
  defp confirm!(view) do
    assert has_element?(view, "#spend-dialog")
    refute has_element?(view, "#spend-dialog textarea")
    refute has_element?(view, "#spend-dialog input[type=checkbox]")
    view |> form("#spend-dialog-form") |> render_submit()
  end

  # A change of Move back's form while the stage waits for inputs, with `params` over what
  # the form holds.
  defp pick!(view, params), do: view |> form("#work-item-stage-move") |> render_change(params)

  # A change of the form of an escalation's block, with `params` over what the form holds.
  defp escalation_change!(view, params),
    do: view |> form("#work-item-stage-escalation-form") |> render_change(params)

  defp decision(work_item, kind),
    do:
      Repo.one!(
        from d in GateDecision, where: d.work_item_id == ^work_item.id and d.kind == ^kind
      )

  # A comment on the criterion `id` written on the page, the tick as `change`.
  defp comment!(view, id, text, change) do
    view |> element("[phx-click=feedback_open][phx-value-target='#{id}']") |> render_click()
    draft = if change, do: %{"text" => text, "change" => "true"}, else: %{"text" => text}
    view |> form("#work-item-feedback-new", draft) |> render_submit()
  end

  describe "a comment on a locked criterion" do
    # At Build's gate, whose run wrote the verification: its rows are the locked criteria.
    defp verified!(scope) do
      process!(scope, %{"outputs" => [%{"type" => "verification", "required" => false}]})
      work_item = at_shape!(scope, %{"verdict" => "passed"})
      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      end_run(work_item, fn run, _registered ->
        verify!(run)
      end)
    end

    defp verify!(run) do
      json!(run, "verification", %{
        "target_version" => String.duplicate("a", 40),
        "criteria_version" => 1,
        "matrix" => [
          %{"criterion" => "ac-1", "state" => "met", "evidence" => "The film shows it."},
          %{"criterion" => "ac-3", "state" => "not_met", "evidence" => "No price is shown."}
        ],
        "failed_scenarios" => [],
        "model_families" => ["claude", "deepseek"]
      })

      json!(run, "verdict", %{"verdict" => "passed"})
    end

    test "has the tick, off at first, and Send lets the run change the ticked criteria alone",
         %{conn: conn, scope: scope} do
      work_item = verified!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@build}")

      view |> element("[phx-click=feedback_open][phx-value-target='ac-3']") |> render_click()
      tick = "#work-item-feedback-new-change"
      assert has_element?(view, "label.q-fb-let", "Let the run change AC-3")
      assert has_element?(view, tick)
      refute has_element?(view, "#{tick}[checked]")

      comment!(view, "ac-3", "Name the price rule.", true)
      comment!(view, "ac-1", "Which card?", false)

      comments = "#work-item-feedback-comments"
      assert has_element?(view, "#{comments} .hero-lock-open-micro")
      assert has_element?(view, "#work-item-feedback-send", "Send 2 comments")

      send_feedback(view)
      refute has_element?(view, "#spend-dialog-note")
      refute has_element?(view, "#spend-dialog-criteria")
      confirm_spend(view)

      assert %GateDecision{criteria: ["ac-3"]} = decision(work_item, :request_changes)
    end

    test "counts a tick set in a form that is open", %{conn: conn, scope: scope} do
      work_item = verified!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@build}")
      comment!(view, "ac-1", "Which card?", true)

      view |> element("[phx-click='feedback_change']") |> render_click()

      render_hook(view, "feedback_draft", %{"draft" => draft_id(view), "text" => "Which card?"})

      view |> element("[phx-click=feedback_open][phx-value-target='ac-3']") |> render_click()

      view
      |> element("#work-item-feedback-new")
      |> render_change(%{"text" => "Name the price rule.", "change" => "true"})

      send_feedback(view)
      confirm_spend(view)
      assert %GateDecision{criteria: ["ac-3"]} = decision(work_item, :request_changes)
    end

    test "with the tick, while questions wait: Send asks to take it off", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope, %{"verdict" => "passed"})
      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item = end_run!(work_item, &ask/2)
      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item

      criteria =
        Enum.find_value(Apiary.Artifacts.list(work_item), fn
          %{type: "acceptance-criteria", versions: [version | _older]} -> version.public_id
          _other -> nil
        end)

      {:ok, _draft} =
        Apiary.WorkItems.Feedback.add(
          scope,
          work_item,
          %{
            text: "Name the price rule.",
            version: criteria,
            spot: %{"criterion" => "ac-3"},
            change_criterion: true
          },
          expect_stage: @build
        )

      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@build}")
      send_feedback(view)
      confirm_spend(view)

      assert has_element?(
               view,
               "#work-item-feedback-error",
               "Take the tick off the comment on AC-3, then send again. This run cannot change a criterion."
             )
    end

    test "loses the tick on Change", %{conn: conn, scope: scope} do
      work_item = verified!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@build}")
      comment!(view, "ac-1", "Name the price rule.", true)

      view |> element("[phx-click='feedback_change']") |> render_click()
      assert has_element?(view, "form[phx-submit='feedback_save'] input[name=change][checked]")

      # A browser sends nothing for a box that is not ticked.
      render_hook(view, "feedback_save", %{
        "draft" => draft_id(view),
        "text" => "Name the price rule."
      })

      refute has_element?(view, "#work-item-feedback-comments .hero-lock-open-micro")
      send_feedback(view)
      confirm_spend(view)
      assert %GateDecision{criteria: []} = decision(work_item, :request_changes)
    end
  end

  describe "a gate whose tab does not show the locked criteria" do
    @criteria_link "#work-item-stage-gate-criteria-link a"

    test "links them: Release's card opens the list on Shape's tab", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _at_release} = Stages.enter(work_item, @release, :test)
      assert %WorkItem{stage_id: @release, stage_state: :at_gate} = reload(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      frame = "work-item-tab-output-acceptance-criteria"
      refute has_element?(view, "##{frame}-parts-ac-3")

      shape = page(scope, work_item.number) <> "/stages/#{@shape}?open=acceptance-criteria"
      link = "#{@criteria_link}[href='#{shape}##{frame}']"
      view |> element(link, ~r/^\s*Acceptance criteria\s*$/) |> render_click()
      assert_patch(view, shape)
      assert has_element?(view, "##{frame} details[open], details##{frame}[open]")
      assert has_element?(view, "##{frame}-parts-ac-3")
    end

    test "is neither Shape's, whose run writes them, nor Verify's, whose tab has their rows",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, %{
        "inputs" => [],
        "outputs" => [%{"type" => "verification", "required" => false}]
      })

      work_item = at_shape!(scope, %{"verdict" => "passed"})
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-stage-gate")
      refute has_element?(view, @criteria_link)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      # Build's tab has no row of them.
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, @criteria_link)

      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      work_item = end_run(work_item, fn run, _registered -> verify!(run) end)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-stage-gate")
      refute has_element?(view, @criteria_link)
    end

    # A click on the place "AC-3" in the column of the gate, of a comment written on the tab
    # of the stage `written`: the DOM id that the page brings into view, which it has.
    defp shown_place!(conn, scope, work_item, written) do
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{written}")
      comment!(view, "ac-3", "Name the price rule.", false)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      view |> element("#work-item-feedback-comments .q-fb-spot", "AC-3") |> render_click()
      assert_push_event(view, "feedback:show", %{target: target})
      assert has_element?(view, "[id='#{target}']")
      target
    end

    test "a comment's place is its row, on Verify's own tab too", %{conn: conn, scope: scope} do
      process!(scope, %{}, %{
        "inputs" => [],
        "outputs" => [%{"type" => "verification", "required" => false}]
      })

      criteria = "work-item-tab-output-acceptance-criteria-parts-ac-3"

      at_build = at_gate!(scope)
      assert shown_place!(conn, scope, at_build, @shape) == criteria

      at_release = at_gate!(scope)
      {:ok, _at_release} = Stages.enter(at_release, @release, :test)
      assert shown_place!(conn, scope, at_release, @shape) == criteria

      at_verify = at_gate!(scope)
      {:ok, _at_verify} = Stages.approve(scope, at_verify, nil, expect_stage: @build)
      end_run(at_verify, fn run, _registered -> verify!(run) end)

      assert shown_place!(conn, scope, at_verify, @verify) ==
               "work-item-tab-output-verification-parts-matrix-ac-3"

      # Shape's gate: the criteria are not locked, and its tab has the comment button.
      at_shape = at_shape!(scope, %{"verdict" => "passed"})
      assert shown_place!(conn, scope, at_shape, @shape) == criteria
    end

    test "takes the comment on the criteria's tab, in the column and the Send of the gate",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      build = page(scope, work_item.number) <> "/stages/#{@build}"
      shape = page(scope, work_item.number) <> "/stages/#{@shape}"

      {:ok, view, _html} = live(conn, build)
      refute has_element?(view, "[phx-click=feedback_open][phx-value-kind=criterion]")

      # Shape's outputs take comments at their rows alone.
      {:ok, view, _html} = live(conn, shape)
      assert has_element?(view, "[phx-click=feedback_open][phx-value-target='ac-3']")
      refute has_element?(view, "[phx-click=feedback_open][phx-value-kind=output]")

      comment!(view, "ac-3", "Name the price rule.", true)
      comment!(view, "ac-1", "Which card?", false)
      assert has_element?(view, "[phx-value-target='ac-3'] .q-fb-n", "1")
      assert has_element?(view, "[phx-value-target='ac-1'] .q-fb-n", "2")
      refute has_element?(view, "#work-item-feedback-kept")

      # From Build's tab, the comment's place is its row on Shape's.
      {:ok, view, _html} = live(conn, build)
      assert has_element?(view, "#work-item-feedback-comments .hero-lock-open-micro")
      view |> element("#work-item-feedback-comments .q-fb-spot", "AC-1") |> render_click()
      assert_patch(view, shape)

      assert_push_event(view, "feedback:show", %{target: target})
      assert target == "work-item-tab-output-acceptance-criteria-parts-ac-1"
      assert has_element?(view, "##{target}")

      assert has_element?(view, "#work-item-feedback-send", "Send 2 comments")
      runs = length(runs(work_item))
      send_feedback(view)
      confirm_spend(view)

      assert %GateDecision{stage_id: @build, criteria: ["ac-3"]} =
               decision(work_item, :request_changes)

      assert [%{stage_id: @build, workflow: "plan-the-build", state: :waiting} | earlier] =
               runs(work_item)

      assert length(earlier) == runs

      # The run going, the criteria take no comment.
      refute has_element?(view, "[phx-click=feedback_open]")
    end

    test "takes none from a member whom the gate does not list",
         %{conn: conn, scope: scope} do
      process!(scope, %{
        "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      })

      work_item = at_gate!(scope)
      %{user: other} = Apiary.OrganisationsFixtures.member_fixture(scope, :member)

      {:ok, view, _html} =
        live(
          log_in_user(build_conn(), other),
          page(scope, work_item.number) <> "/stages/#{@shape}"
        )

      refute has_element?(view, "[phx-click=feedback_open]")
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@shape}")
      assert has_element?(view, "[phx-click=feedback_open]")
    end
  end

  # The work item's runs of the queue, the newest first.
  defp runs(work_item) do
    Repo.all(
      from r in Apiary.Dispatches.DispatchRun,
        where: r.work_item_id == ^work_item.id,
        order_by: [desc: r.attempt]
    )
  end

  # The id of the page's one comment that is not sent.
  defp draft_id(view) do
    [%{public_id: id}] = :sys.get_state(view.pid).socket.assigns.drafts
    id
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

      confirm!(view)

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

  describe "Move back at a gate" do
    # Verify's gate: the criteria are locked at Build, the nearest earlier stage, which Move
    # back opens on, and not at Shape.
    test "the boxes are of the stage picked in its list", %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"inputs" => []})
      at_build = at_build!(scope, criteria_document())
      {:ok, _at_verify} = Stages.approve(scope, at_build, nil, expect_stage: @build)

      work_item =
        end_run(at_build, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-move-criteria"

      view |> element("#work-item-head-move-back") |> render_click()
      assert has_element?(view, "#work-item-stage-move-stage option[value='#{@build}']")
      assert_group(view, id)

      pick!(view, %{"stage" => @shape})
      refute has_element?(view, "##{id}")
    end
  end

  describe "Move back's target" do
    # The note of Move back goes to the run of the stage picked in the list: the criteria
    # are locked at Build, the nearest earlier stage of Verify, and not at Shape.
    test "the boxes follow the stage picked in the list", %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-move-criteria"

      assert has_element?(view, "#work-item-stage-move-stage option[value='#{@build}']")
      assert_group(view, id)

      pick!(view, %{"stage" => @shape})
      refute has_element?(view, "##{id}")
      assert has_element?(view, "#work-item-stage-move-stage option[value='#{@shape}'][selected]")

      pick!(view, %{"stage" => @build})
      assert_group(view, id)
    end

    test "the note and the ticks stay when the list changes", %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-move-criteria"
      note = "Show the gift card total."

      pick!(view, %{"stage" => @build, "note" => note, "criteria" => ["ac-3"]})
      assert has_element?(view, "#work-item-stage-move-note", note)
      assert boxes(view, id) == {@labels, ["ac-3"]}

      # At Shape the form shows no boxes, so it sends no ticks: the ticks stay for Build.
      pick!(view, %{"stage" => @shape})
      assert has_element?(view, "#work-item-stage-move-note", note)
      refute has_element?(view, "##{id}")

      pick!(view, %{"stage" => @build})
      assert has_element?(view, "#work-item-stage-move-note", note)
      assert boxes(view, id) == {@labels, ["ac-3"]}

      pick!(view, %{"stage" => @build, "criteria" => []})
      assert boxes(view, id) == {@labels, []}
    end

    test "after the move, the form is empty when the stage waits again",
         %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      note = "Show the gift card total."

      pick!(view, %{"stage" => @build, "note" => note, "criteria" => ["ac-3"]})
      view |> form("#work-item-stage-move") |> render_submit()
      confirm!(view)

      assert %WorkItem{stage_id: @build} = reload(work_item)

      at_gate =
        end_run(work_item, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = at_gate
      {:ok, _at_verify} = Stages.approve(scope, at_gate, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @verify, stage_state: :waiting_inputs} = reload(work_item)

      render(view)
      assert has_element?(view, "#work-item-stage-move-stage")
      refute has_element?(view, "#work-item-stage-move-stage option[selected]")
      refute has_element?(view, "#work-item-stage-move-note", note)
      assert boxes(view, "work-item-stage-move-criteria") == {@labels, []}
    end

    test "a stage that is not in the list shows the boxes of the nearest earlier stage",
         %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      render_change(view, "stage_move_change", %{"seen" => @verify, "stage" => "st_0000000000"})
      assert_group(view, "work-item-stage-move-criteria")

      # The pick, kept while the stage waits, is read again when the page reloads.
      send(view.pid, {:stage_changed, work_item.id})
      assert_group(view, "work-item-stage-move-criteria")
    end

    test "to Shape, the move keeps no ticks, even hand-made ones",
         %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      pick!(view, %{"stage" => @shape})

      view
      |> element("#work-item-stage-move")
      |> render_submit(%{
        "stage" => @shape,
        "note" => "Show the gift card total.",
        "criteria" => ["ac-3"]
      })

      confirm!(view)

      assert %GateDecision{to_stage_id: @shape, criteria: []} = decision(work_item, :move)
    end
  end

  describe "ticks from a request that the page did not send" do
    test "Request changes at Shape keeps none; at Build it keeps them", %{scope: scope} do
      shaped = at_shape!(scope, %{"verdict" => "passed"})

      assert {:ok, _work_item} =
               Stages.request_changes(scope, shaped, "Name the price rule.", nil,
                 expect_stage: @shape,
                 criteria: ["ac-1", "ac-2"]
               )

      # `ac-2` is a removed criterion, which Build would refuse: at Shape it is dropped.
      assert %GateDecision{criteria: []} = decision(shaped, :request_changes)

      built = at_gate!(scope)

      assert {:ok, _work_item} =
               Stages.request_changes(scope, built, "Name the price rule.", nil,
                 expect_stage: @build,
                 criteria: ["ac-1"]
               )

      assert %GateDecision{criteria: ["ac-1"]} = decision(built, :request_changes)
    end

    test "an escalation's note at Shape keeps none", %{scope: scope} do
      work_item =
        at_shape!(scope, %{
          "verdict" => "escalate",
          "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
        })

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, work_item, :another_round, "Use the sale price.",
                 expect_stage: @shape,
                 criteria: ["ac-1"]
               )

      assert %Escalation{note: "Use the sale price.", criteria: []} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end
  end

  describe "an escalation's note" do
    test "shows one box per live criterion in the escalation's form, and keeps the ticks",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      id = "work-item-stage-escalation-criteria"
      # Move back's list opens on Shape, where the criteria are not locked.
      assert_group(view, id, @from_build)

      # The note, the boxes and the buttons are one form in the block, and the stage's card
      # has no control.
      assert has_element?(view, "#work-item-needs #work-item-stage-escalation-form ##{id}-ac-1")
      refute has_element?(view, "#work-item-stage :is(form, button, textarea)")

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{
        "how" => "another_round",
        "note" => "Use the sale price.",
        "criteria" => ["ac-1"]
      })

      confirm!(view)

      assert %Escalation{note: "Use the sale price.", criteria: ["ac-1"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    test "the block: the points, the note, the criteria, then one row of buttons", %{
      conn: conn,
      scope: scope
    } do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      block = view |> element("#work-item-needs") |> render()

      at =
        for part <- [
              ~s(id="work-item-needs-points"),
              ~s(id="work-item-stage-escalation-note"),
              ~s(id="work-item-stage-escalation-criteria"),
              "q-xp-needs-acts",
              ~s(id="work-item-stage-escalation-another"),
              ~s(id="work-item-stage-escalation-move")
            ],
            do: block |> :binary.match(part) |> elem(0)

      assert at == Enum.sort(at)

      refute has_element?(
               view,
               "#work-item-needs button[type=submit]:not(.q-xp-needs-acts *)"
             )
    end

    test "the text and the ticks stay when the dialog is cancelled and when the page is read again",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      typed = %{"note" => "Use the sale price.", "criteria" => ["ac-3"]}

      stay = fn ->
        assert has_element?(view, "#work-item-stage-escalation-note", "Use the sale price.")
        assert boxes(view, "work-item-stage-escalation-criteria") == {@labels, ["ac-3"]}
      end

      view |> element("#work-item-stage-escalation-form") |> render_change(typed)
      send(view.pid, {:stage_changed, work_item.id})
      stay.()

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(Map.put(typed, "how", "another_round"))

      assert has_element?(view, "#spend-dialog")
      view |> element("#spend-dialog-cancel") |> render_click()
      refute has_element?(view, "#spend-dialog")
      stay.()
    end

    # Cancel is shared by a comment's delete and Close work item…:
    # it leaves the block's hint as it is.
    test "Cancel of Close work item… leaves the block's hint", %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"
      assert hint(view, id) == @from_build
      render_click(view, "ask_close", %{"number" => work_item.number})
      render_click(view, "cancel_question", %{})
      assert hint(view, id) == @from_build
    end

    test "a question of a run of a process that starts besides has no note and no criteria",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)

      Repo.update_all(
        from(e in Apiary.Stages.Escalation, where: e.work_item_id == ^work_item.id),
        set: [
          points: [
            %{"text" => "It is so still.", "action" => "run_again", "side_workflow" => true}
          ]
        ]
      )

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-stage-escalation-another")
      refute has_element?(view, "#work-item-stage-escalation-note")
      refute has_element?(view, "#work-item-stage-escalation-criteria")
    end

    # The escalation's note goes to the escalated stage's run, whichever stage Move back's
    # list picks. Only the hint follows the pick: Explore's run changes any criterion.
    test "a stage picked in Move back's list leaves the boxes as they are",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"

      escalation_change!(view, %{"stage" => @explore})
      assert has_element?(view, "fieldset##{id} > legend", @legend)
      assert boxes(view, id) == {@labels, []}

      assert has_element?(view, "##{id}-hint", @from_build)
    end

    test "the stage picked in Move back's list ends with the escalation",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      select = "#work-item-stage-escalation-stage"

      assert has_element?(view, "#{select}[value='#{@shape}']")
      escalation_change!(view, %{"stage" => @explore})
      assert has_element?(view, "#{select}[value='#{@explore}']")

      {:ok, _running} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
          expect_stage: @build
        )

      render(view)
      refute has_element?(view, select)

      escalated =
        end_run(work_item, fn run, _registered ->
          json!(run, "verdict", %{
            "verdict" => "escalate",
            "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
          })
        end)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = escalated
      render(view)
      assert has_element?(view, "#{select}[value='#{@shape}']")
    end

    test "Move back's list on the escalated stage itself: the hint names the next run",
         %{conn: conn, scope: scope} do
      # Build's workflow returns to Build once; its second changes-requested escalates at
      # the return limit, and Move back's list opens on Build, where the criteria are locked.
      process!(scope, %{
        "sequence" => [
          %{"workflow" => "plan-the-build", "return" => %{"stage" => @build, "limit" => 1}}
        ]
      })

      changes = %{"verdict" => "changes-requested"}
      work_item = at_build!(scope, criteria_document(), changes)
      work_item = end_run(work_item, fn run, _registered -> json!(run, "verdict", changes) end)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"

      assert has_element?(view, "#work-item-stage-escalation-stage[value='#{@build}']")

      assert has_element?(
               view,
               "#work-item-stage-escalation-move-#{@build}",
               "Build, from its first step"
             )

      assert has_element?(view, "##{id}-hint", @hint)

      escalation_change!(view, %{"stage" => @explore})
      assert has_element?(view, "##{id}-hint", @from_build)
    end

    test "the note and the ticks stay when Move back's list changes",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"
      note = "Use the sale price."

      escalation_change!(view, %{"note" => note, "criteria" => ["ac-1"]})
      escalation_change!(view, %{"stage" => @explore})

      assert has_element?(view, "#work-item-stage-escalation-note", note)
      assert boxes(view, id) == {@labels, ["ac-1"]}

      assert has_element?(
               view,
               "#work-item-stage-escalation-stage[value='#{@explore}']"
             )

      escalation_change!(view, %{"criteria" => []})
      assert boxes(view, id) == {@labels, []}
      assert has_element?(view, "#work-item-stage-escalation-note", note)
    end

    # Switch to Standard enters Build again, which waits for the spec that only Standard
    # requires: the stage stays Build and its state changes.
    test "a switch that leaves the stage waiting for inputs ends the pick, the note and the ticks",
         %{conn: conn, scope: scope} do
      work_item = switch_escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      note = "Use the sale price."

      # Shape, the nearest earlier stage, picked by hand, with the note and a tick.
      escalation_change!(view, %{"stage" => @shape, "note" => note, "criteria" => ["ac-1"]})
      assert has_element?(view, "#work-item-stage-escalation-note", note)
      assert boxes(view, "work-item-stage-escalation-criteria") == {@labels, ["ac-1"]}

      assert has_element?(
               view,
               "#work-item-stage-escalation-stage[value='#{@shape}']"
             )

      # The switch starts no run, as Build waits for the spec: its dialog has only what the
      # switch undoes, and the escalation keeps the note and the ticks of the page.
      view
      |> form("#work-item-stage-escalation-form")
      |> put_submitter("#work-item-stage-escalation-switch-standard")
      |> render_submit()

      assert %Escalation{resolution: nil} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      refute has_element?(view, "#spend-dialog-line")

      assert has_element?(
               view,
               ~s|#spend-dialog[aria-describedby="spend-dialog-effect"] #spend-dialog-effect|,
               ~r/^\s*Approvals after \w+ no longer count\.\s*$/
             )

      confirm!(view)

      assert %Escalation{resolution: :switch, note: ^note, criteria: ["ac-1"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_inputs} = reload(work_item)
      render(view)

      # Move back opens on Shape, where the criteria are locked: the boxes show, none
      # ticked.
      assert_group(view, "work-item-stage-move-criteria")
      refute has_element?(view, "#work-item-stage-move-criteria input[checked]")
      refute has_element?(view, "#work-item-stage-move-stage option[selected]")
      refute has_element?(view, "#work-item-stage-move-note", note)
    end

    test "a change sent for another stage, or another state, is not kept",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      note = "Use the sale price."

      render_change(view, "stage_escalation_change", %{"seen" => @shape, "note" => note})
      refute has_element?(view, "#work-item-stage-escalation-note", note)

      # Move back's change, while the stage is escalated, not waiting for inputs.
      render_change(view, "stage_move_change", %{
        "seen" => @build,
        "stage" => @explore,
        "note" => note
      })

      refute has_element?(view, "#work-item-stage-escalation-note", note)

      render_change(view, "stage_escalation_change", %{"seen" => @build, "note" => note})
      assert has_element?(view, "#work-item-stage-escalation-note", note)
    end

    test "without acceptance criteria shows no group", %{conn: conn, scope: scope} do
      work_item = escalated!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-escalation-note")
      refute has_element?(view, "#work-item-stage-escalation-criteria")
    end
  end

  # The note and the list have the classes of the standard fields (`CoreComponents.input/1`,
  # `type="textarea"` and `type="select"`): a bare textarea or select has no border and no
  # fill.
  describe "the note's and the list's fields" do
    test "an escalation's note, and Move back a button", %{conn: conn, scope: scope} do
      work_item = escalated!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "textarea#work-item-stage-escalation-note.textarea.textarea-sm")
      assert has_element?(view, "button#work-item-stage-escalation-move.btn.btn-sm")
    end

    test "Move back's list and note", %{conn: conn, scope: scope} do
      work_item = waiting_inputs!(scope, nil)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "select#work-item-stage-move-stage.select.select-sm")
      assert has_element?(view, "textarea#work-item-stage-move-note.textarea.textarea-sm")
    end
  end

  describe "where the criteria are not locked" do
    test "at Shape's gate, a comment on a criterion has no tick, and Send keeps none",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope, %{"verdict" => "passed"})
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/stages/#{@shape}")

      view |> element("[phx-click=feedback_open][phx-value-target='ac-1']") |> render_click()
      assert has_element?(view, "#work-item-feedback-new")
      refute has_element?(view, "#work-item-feedback-new-change")

      view |> form("#work-item-feedback-new", %{"text" => "Name the price."}) |> render_submit()
      send_feedback(view)
      confirm_spend(view)
      assert %GateDecision{criteria: []} = decision(work_item, :request_changes)
    end

    test "at an escalation of Explore, the note shows no group and keeps none",
         %{conn: conn, scope: scope} do
      # Explore's run stored acceptance criteria, then failed: Explore escalates.
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(
          fn run, _registered -> json!(run, "acceptance-criteria", criteria_document()) end,
          %{exit_state: "failed", outcome_state: "failed"}
        )

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-escalation-note")
      refute has_element?(view, "#work-item-stage-escalation-criteria")
      refute render(view) =~ @legend

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{"how" => "another_round", "note" => "Use the sale price."})

      confirm!(view)

      assert %Escalation{note: "Use the sale price.", criteria: []} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    test "at an escalation of Shape, the escalation's note shows no group",
         %{conn: conn, scope: scope} do
      work_item =
        at_shape!(scope, %{
          "verdict" => "escalate",
          "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
        })

      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-escalation-note")
      refute has_element?(view, "#work-item-stage-escalation-criteria")
      refute render(view) =~ @legend
    end
  end

  describe "the hint under the boxes" do
    @escalate %{
      "verdict" => "escalate",
      "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
    }

    # Verify with no required input, whose run returns the work item to Build.
    @verify_returns %{
      "inputs" => [],
      "sequence" => [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build}}]
    }

    defp hint(view, id),
      do:
        view
        |> element("##{id}-hint")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.trim()

    # A work item at Verify after Build's gate passed and Verify's run ended with `verdict`.
    defp at_verify!(scope, verdict) do
      work_item = at_gate!(scope)
      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      end_run(work_item, fn run, _registered -> json!(run, "verdict", verdict) end)
    end

    # The block has one note for each of its acts, and its hint follows the stage Move
    # back stands for. Escalated at Verify, the list opens on Build, where the criteria
    # are locked; Shape is not locked, and the runs from Build on read the ticks.
    test "the escalation's Move back to Shape names Build",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, Map.delete(@verify_returns, "sequence"))
      work_item = at_verify!(scope, @escalate)
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"
      assert hint(view, id) == @hint
      escalation_change!(view, %{"stage" => @shape})
      assert hint(view, id) == @from_build
      escalation_change!(view, %{"stage" => @build})
      assert hint(view, id) == @hint
      escalation_change!(view, %{"stage" => @shape})

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{
        "how" => "move_back",
        "stage" => @shape,
        "note" => "Use the sale price."
      })

      confirm!(view)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = reload(work_item)
    end

    # Escalated at Build, the list opens on Shape, the nearest earlier stage, where the
    # criteria are not locked.
    test "the block opens with the hint of the stage its list shows",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert hint(view, "work-item-stage-escalation-criteria") == @from_build
    end

    # Verify's run returns the work item to Shape once (limit 1); the second
    # changes-requested escalates at the return limit, and the list opens on Shape, the
    # return's stage, not on Build, the nearest one.
    test "the block opens on the return's stage with its hint", %{conn: conn, scope: scope} do
      changes = %{
        "verdict" => "changes-requested",
        "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
      }

      process!(scope, %{}, %{
        "inputs" => [],
        "sequence" => [
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @shape, "limit" => 1}}
        ]
      })

      work_item = at_verify!(scope, changes)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      work_item = end_run(work_item, fn run, _registered -> json!(run, "verdict", changes) end)
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(
               view,
               "#work-item-stage-escalation-stage[value='#{@shape}']"
             )

      assert hint(view, "work-item-stage-escalation-criteria") == @from_build
    end

    # The block's form has the stage, so each change sends it.
    test "a change of the ticks or of the note leaves the block's hint as it is",
         %{conn: conn, scope: scope} do
      work_item = escalated!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      id = "work-item-stage-escalation-criteria"
      shown = hint(view, id)
      escalation_change!(view, %{"criteria" => ["ac-1"]})
      assert hint(view, id) == shown
      escalation_change!(view, %{"note" => "Use the sale price."})
      assert hint(view, id) == shown
    end

    test "the block keeps the hint of the stage picked when the page reads the work item again",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, Map.delete(@verify_returns, "sequence"))
      work_item = at_verify!(scope, @escalate)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      escalation_change!(view, %{"stage" => @shape})
      send(view.pid, {:stage_changed, work_item.id})
      assert hint(view, "work-item-stage-escalation-criteria") == @from_build
    end

    test "the escalation's Move back to Build keeps the hint", %{conn: conn, scope: scope} do
      process!(scope, %{}, Map.delete(@verify_returns, "sequence"))
      work_item = at_verify!(scope, @escalate)
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      escalation_change!(view, %{"stage" => @build})
      assert hint(view, "work-item-stage-escalation-criteria") == @hint

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{
        "how" => "move_back",
        "stage" => @build,
        "note" => "Use the sale price."
      })

      confirm!(view)
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
    end

    # A process of Explore, whose gate offers the tracks, Shape, which runs on Standard
    # only, and Build, with `explore`, `shape` and `build` merged into them; and a work
    # item on Fast track whose Build run stored the criteria and ended with `verdict`.
    defp on_fast_track!(scope, verdict, explore, shape, build) do
      document = Processes.default_document("software")
      gate = %{"kind" => "person", "approvers" => "members"}

      stages =
        for stage <- document["stages"], stage["id"] in [@explore, @shape, @build] do
          case stage do
            %{"id" => @explore} ->
              stage
              |> Map.put("gate", Map.put(gate, "tracks", ["standard", "fast-track"]))
              |> Map.merge(explore)

            %{"id" => @shape} ->
              stage
              |> Map.drop(["unless"])
              |> Map.merge(%{
                "when" => %{"track" => "standard"},
                "sequence" => [%{"workflow" => "shape-a-ticket"}],
                "outputs" => [%{"type" => "acceptance-criteria", "required" => false}],
                "gate" => gate
              })
              |> Map.merge(shape)

            %{"id" => @build} ->
              stage
              |> Map.merge(%{
                "inputs" => [],
                "sequence" => [%{"workflow" => "plan-the-build"}],
                "outputs" => [],
                "gate" => gate
              })
              |> Map.merge(build)
          end
        end

      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ]

      {:ok, _version} =
        Processes.save(
          scope,
          scope.workspace,
          Map.merge(document, %{"stages" => stages, "tracks" => tracks})
        )

      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", criteria_document())
        json!(run, "verdict", verdict)
      end)
    end

    # On Fast track Build escalated: Switch to Standard starts Shape. Its dialog has what
    # starts and what the switch undoes, and the note goes with it.
    test "a switch: its dialog has one line on the approvals, and it keeps the note",
         %{conn: conn, scope: scope} do
      work_item = on_fast_track!(scope, @escalate, %{}, %{}, %{})
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{"switch" => "standard", "note" => "Use the sale price."})

      assert has_element?(
               view,
               "#spend-dialog-effect",
               "Approvals after Explore no longer count."
             )

      assert has_element?(
               view,
               ~s|#spend-dialog[aria-describedby="spend-dialog-line spend-dialog-effect"]|
             )

      confirm!(view)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = reload(work_item)

      assert %Escalation{resolution: :switch, note: "Use the sale price."} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    # Build's gate is `none`: Accept as it is approves Build and starts Verify's run, which
    # reads the note and its ticks, as an accepted note stays open for the take in.
    test "Accept as it is that passes a gate none keeps the ticks for the next stage's run",
         %{scope: scope} do
      process!(scope, %{"gate" => %{"kind" => "none"}}, %{"inputs" => []})
      work_item = escalated!(scope)

      # An id that is not a live criterion is refused, as for every act.
      assert {:error, {:invalid, :criteria}} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, "Use the sale price.",
                 criteria: ["ac-2"],
                 expect_stage: @build
               )

      {:ok, _accepted} =
        Stages.resolve_escalation(scope, reload(work_item), :accept, "Use the sale price.",
          criteria: ["ac-1"],
          expect_stage: @build
        )

      assert %Escalation{id: escalation_id, resolution: :accept, criteria: ["ac-1"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      # Verify's run reads the note with its ticks.
      escalation = Repo.get!(Escalation, escalation_id)

      assert [%{resolution: :accept, criteria: ["ac-1"]}] =
               Enum.filter(Stages.notes(work_item), &(&1.id == escalation.public_id))

      # Verify's run delivers on the ticks. They stay used after a move back to Build, whose
      # runs all started before the accept.
      work_item =
        end_run!(work_item, fn run, _registered ->
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      {:ok, work_item} =
        Stages.move(scope, work_item, @build, "Only fix the typo.", expect_stage: @verify)

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      criteria = for %{criteria: ticks} <- Stages.notes(work_item), do: ticks
      assert criteria == [[], []]
    end
  end

  describe "a run that stopped on a fault in Qory" do
    @pause_line "Paused: a problem in Qory, not in this work item."

    # The registered run's end of a run whose harness stopped it.
    @harness_invalid %{
      state: "failed",
      exit_state: "failed",
      exit_reason: "harness_invalid",
      reason: "harness_invalid",
      outcome_state: "failed"
    }

    # Sets the harness of the work item's newest run: the Qory harness of the workspace's
    # type (`:qory`), shared with every workspace, or a harness file in the target
    # (`:workspace`), which the workspace's maintainer can fix. `{:chosen, git}` is the
    # workspace's choice of the harness at `git`, the walk of its stack: the Qory harness
    # at its address, or a harness repository of the workspace's.
    defp harness!(work_item, place) do
      run = newest_run(work_item)
      Repo.delete_all(from h in RunHarness, where: h.dispatch_run_id == ^run.id)

      walk =
        case place do
          :qory ->
            [origin: :setting, document: %{"extends" => %{"stack" => "software"}}]

          :workspace ->
            [origin: :file]

          {:chosen, git} ->
            stack =
              Repo.insert!(%Apiary.Stacks.Stack{
                organisation_id: work_item.organisation_id,
                workspace_id: work_item.workspace_id,
                choice: if(git == Apiary.Harnesses.Qory.git(), do: :qory, else: :repository),
                version_kind: :branch,
                version_name: "main",
                harness: "extends:\n  git: #{git}\n  stack: software\n"
              })

            base = %{"git" => git, "ref" => "main", "stack" => "software"}
            [origin: :setting, stack_id: stack.id, document: %{"extends" => base}]
        end

      Repo.insert!(
        struct!(
          RunHarness,
          [dispatch_run_id: run.id, state: :resolved, workflow: run.workflow] ++ walk
        )
      )

      work_item
    end

    # A work item at Build, with the acceptance criteria locked there, whose run ended
    # `harness_invalid` on the harness at `place`.
    defp harness_stopped!(scope, place) do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "acceptance-criteria", criteria_document())
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item = work_item |> reload() |> harness!(place) |> end_run!(nil, @harness_invalid)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      work_item
    end

    defp escalation!(work_item),
      do:
        Repo.one!(
          from e in Escalation, where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
        )

    test "on Qory's harness: the run's page reads Stopped and why, with no run that continues it",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert has_element?(view, "#run-state", "Stopped")
      refute has_element?(view, "#run-state", "Failed")
      assert has_element?(view, "#run-reason", "harness stopped the run")
      # Details reads it the same way.
      assert has_element?(view, "#run-facts .q-sdot-failed", "Stopped")
      refute has_element?(view, "#run-facts", "Failed")
      refute render(view) =~ "Continues in run"
      # The Run list's heading reads it the same way.
      refute render(view) =~ ~r/· Failed/

      # So does its row in the Recent runs of its machine.
      node = Apiary.NodesFixtures.node_fixture(scope, name: "build-01")

      {1, _runs} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [node_id: node.id]
        )

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{node}")

      render_async(view)
      row = "#node-runs-table #run-#{run.public_id}"
      assert has_element?(view, "#{row} .q-st-failed", "Stopped")
      refute has_element?(view, row, "Failed")
    end

    test "on Qory's harness: the run's row in the runs list reads Stopped when its end arrives",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      # The page reads the run while it runs; then its end changes the row in place.
      set_state = fn state ->
        {1, _runs} =
          Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
            set: [state: state]
          )
      end

      set_state.("running")
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      render_async(view)
      row = "#run-#{run.public_id}"
      assert has_element?(view, "#{row} .q-st-w", "Running")

      set_state.("failed")
      Apiary.Runs.broadcast_changed(Repo.get!(Apiary.Runs.Run, run.id))

      assert has_element?(view, "#{row} .q-st-failed .q-st-w", "Stopped")
      refute has_element?(view, "#{row} .q-st-w", "Failed")
    end

    test "on Qory's harness: the Overview reads Stopped when the run's end arrives",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      # The workspace's set-up is finished, so the page shows its runs. The page keeps what
      # the message patched: its next read is an hour away.
      Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
      previous = Application.get_env(:apiary, ApiaryWeb.WorkspaceLive.Overview)
      Application.put_env(:apiary, ApiaryWeb.WorkspaceLive.Overview, coalesce: 3_600_000)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:apiary, ApiaryWeb.WorkspaceLive.Overview, previous),
          else: Application.delete_env(:apiary, ApiaryWeb.WorkspaceLive.Overview)
      end)

      # The page reads the run while it runs, quiet for an hour: the newest run of a target.
      now = DateTime.utc_now()
      shop = Apiary.RunListFixtures.shop()
      %{target_id: target_id} = Apiary.RunListFixtures.started_run(scope, shop, ago: 600)

      {1, _runs} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [
            state: "running",
            target_id: target_id,
            started_at: now,
            last_heartbeat_at: DateTime.add(now, -3600, :second)
          ]
        )

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      render_async(view, 5_000)
      chip = "#active-#{target_id}"
      row = "#att-run-#{run.public_id}"
      assert has_element?(view, "#{chip} .q-rs-w", "Running")
      assert has_element?(view, "#{row}[data-kind=quiet]")

      {1, _runs} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [state: "failed"]
        )

      send(view.pid, {:run_changed, Repo.get!(Apiary.Runs.Run, run.id)})

      assert has_element?(view, "#{chip} .q-rs-failed .q-rs-w", "Stopped")
      refute has_element?(view, chip, "Failed")
      assert has_element?(view, "#{row}.q-resolved", "Stopped.")
      refute has_element?(view, row, "Failed.")

      # The page's next read of its runs keeps both.
      send(view.pid, :run_flush)
      render_async(view, 5_000)
      assert has_element?(view, "#{chip} .q-rs-failed .q-rs-w", "Stopped")
      refute has_element?(view, chip, "Failed")
      assert has_element?(view, "#{row}.q-resolved", "Stopped.")
      refute has_element?(view, row, "Failed.")
    end

    test "on Qory's harness: a target's page reads Stopped",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      target =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "github.example",
          path: "acme/shop"
        })

      {1, _runs} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [target_id: target.id]
        )

      # The summary's first and last runs say so.
      summary = Apiary.Targets.summary(scope, target)
      assert summary.first.qory_paused and summary.last.qory_paused

      # The last runs on the target's page, also when the run changes in place.
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/targets/#{target.public_id}")

      render_async(view)
      row = "#target-last-runs-#{run.id}"
      assert has_element?(view, "#{row} .q-sdot-failed", "Stopped")
      refute has_element?(view, row, "Failed")

      send(view.pid, {:run_changed, Repo.get!(Apiary.Runs.Run, run.id)})
      assert has_element?(view, "#{row} .q-sdot-failed", "Stopped")
      refute has_element?(view, row, "Failed")
    end

    test "on Qory's harness: the Targets index, the Overview, Search or jump to, and the runs list with its preview read Stopped",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      target =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "github.example",
          path: "acme/shop"
        })

      {1, _runs} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [target_id: target.id]
        )

      # The target's last run in the Targets index.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/targets")
      render_async(view)
      row = "#target-#{target.id}"
      assert has_element?(view, row, "Stopped")
      refute has_element?(view, row, "Failed")

      # The target's last run among the Overview's Active targets, once set-up is finished.
      Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      render_async(view, 5_000)
      chip = "#active-#{target.id}"
      assert has_element?(view, "#{chip} .q-rs-failed .q-rs-w", "Stopped")
      refute has_element?(view, chip, "Failed")

      # The run's state in Search or jump to.
      answer =
        conn
        |> put_req_header("accept", "application/json")
        |> get(~p"/#{scope.organisation}/#{scope.workspace}/jump", %{"q" => run.public_id})
        |> json_response(200)

      runs = Enum.find(answer["groups"], &(&1["label"] == "Runs"))
      assert [%{"detail" => "Stopped"}] = runs["items"]

      # The run's row in the runs list as the page reads it, and its preview.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      render_async(view)
      row = "#run-#{run.public_id}"
      assert has_element?(view, "#{row} .q-st-failed .q-st-w", "Stopped")
      refute has_element?(view, "#{row} .q-st-w", "Failed")

      render_hook(view, "viewport", %{"wide" => true})
      render_hook(view, "select", %{"id" => Integer.to_string(run.number)})
      render_async(view)
      assert has_element?(view, "#runs-preview .q-st-failed .q-st-w", "Stopped")
      refute has_element?(view, "#runs-preview .q-st-w", "Failed")
    end

    test "on Qory's harness: the run's page says Stopped and why to a screen reader when its end arrives",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      dispatch_run = newest_run(work_item)

      run =
        Repo.one!(
          from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^dispatch_run.id, select: r
        )

      set_state = fn state ->
        {1, _runs} =
          Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
            set: [state: state]
          )
      end

      set_state.("running")

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      set_state.("failed")
      Apiary.Runs.broadcast_changed(Repo.get!(Apiary.Runs.Run, run.id))

      assert has_element?(view, "#run-state", "Stopped")
      assert has_element?(view, "#run-announcer", "Stopped · harness stopped the run")
      refute has_element?(view, "#run-announcer", "Run failed")
    end

    test "on Qory's harness: a pause line and Run another round alone, which sends no note",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :qory)
      assert %Escalation{cause: :run_stopped} = escalation!(work_item)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-needs-points")
      assert has_element?(view, "#work-item-stage-escalation-another", "plan-the-build again")

      # The block has no other control: the stop is not the reader's to decide.
      assert view
             |> element("#work-item-needs")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("button, textarea, input:not([type=hidden])")
             |> Enum.flat_map(&LazyHTML.attribute(&1, "id")) ==
               ["work-item-stage-escalation-another"]

      # A paused stage keeps Run another round plain, and has no other next step.
      assert filled(view) == []

      # The rail card has the stage's label; the head says it too.
      assert has_element?(view, "#work-item-stage-state", "Paused")
      refute has_element?(view, "#work-item-stage-state", "Waits for a person")
      assert has_element?(view, "#work-item-head-stage-status", "Build · Paused")
      # The member has no point, so the card has no "Waits for you" line.
      refute has_element?(view, "#work-item-stage-waits")
      refute has_element?(view, "#work-item-stage-escalation-run")
      refute has_element?(view, "#work-item-stage-escalation-close")

      # The run's row in Build's runs, in lower case as the fold's other words.
      assert [row] = fold_rows(view)
      assert row =~ "plan-the-build · review round 1 · stopped"

      # The round carries neither the note nor the ticks of the form.
      view
      |> element("#work-item-stage-escalation-form")
      |> render_submit(%{
        "how" => "another_round",
        "note" => "Use the sale price.",
        "criteria" => ["ac-1"]
      })

      confirm!(view)

      assert %Escalation{resolution: :another_round, note: nil, criteria: []} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
    end

    test "Stages.resolve_escalation/5 keeps no note and no ticks for another round",
         %{scope: scope} do
      work_item = harness_stopped!(scope, :qory)

      assert {:ok, _running} =
               Stages.resolve_escalation(
                 scope,
                 work_item,
                 :another_round,
                 "Use the sale price.",
                 expect_stage: @build,
                 criteria: ["ac-1"]
               )

      assert %Escalation{resolution: :another_round, note: nil, criteria: []} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      refute Enum.any?(Stages.notes(reload(work_item)), &(&1.kind == :escalation))

      # On the workspace's harness the note and the ticks stay, as before.
      work_item = harness_stopped!(scope, :workspace)

      assert {:ok, _running} =
               Stages.resolve_escalation(
                 scope,
                 work_item,
                 :another_round,
                 "Use the sale price.",
                 expect_stage: @build,
                 criteria: ["ac-1"]
               )

      assert %Escalation{note: "Use the sale price.", criteria: ["ac-1"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    test "at Explore on another tab, the card has only the link to the block",
         %{conn: conn, scope: scope} do
      work_item =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(nil, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/thread")

      refute has_element?(view, "#work-item-needs")
      refute has_element?(view, "#work-item-stage :is(form, button, textarea)")

      assert has_element?(
               view,
               ~s|#work-item-stage a[href="#{page(scope, work_item.number)}/explore#work-item-needs"]|,
               "Your decision on Explore"
             )
    end

    test "at Explore on another tab, a member who may not decide gets no link to the block",
         %{scope: scope} do
      document = Processes.default_document("software")
      gate = %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}

      stages =
        for stage <- document["stages"],
            do: if(stage["id"] == @explore, do: Map.put(stage, "gate", gate), else: stage)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      work_item =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(nil, @harness_invalid)

      %{user: other} = Apiary.OrganisationsFixtures.member_fixture(scope, :member)
      conn = log_in_user(build_conn(), other)
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/thread")

      assert has_element?(view, "#work-item-stage-state", "Paused")
      refute has_element?(view, "#work-item-stage-decision")
    end

    test "on Qory's harness after the run pushed a verdict: paused all the same",
         %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "acceptance-criteria", criteria_document())
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      work_item =
        work_item
        |> reload()
        |> harness!(:qory)
        |> end_run!(
          fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end,
          @harness_invalid
        )

      # The `passed` does not count after the stop: the stage stays at Build, escalated,
      # and does not go on to its gate.
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = escalation!(work_item)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-state", "Paused")
      assert has_element?(view, "#work-item-record-fold", "stopped")
    end

    test "on the Qory harness the workspace chose: a pause line", %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, {:chosen, Apiary.Harnesses.Qory.git()})
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-needs-points")
      refute has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-state", "Paused")
    end

    test "on a harness repository the workspace chose: the stop as before",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, {:chosen, "https://code.example.com/acme/harness"})
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-needs-paused")

      assert has_element?(
               view,
               "#work-item-needs-points",
               "The stage stopped: a problem in the harness."
             )

      assert has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-state", "Waits for a person")
    end

    test "on the workspace's harness: the stop as before", %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :workspace)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-needs-paused")

      assert has_element?(
               view,
               "#work-item-needs-points",
               "The stage stopped: a problem in the harness."
             )

      refute has_element?(view, "#work-item-stage-waits")
      assert has_element?(view, "#work-item-stage-escalation-note")
      assert_group(view, "work-item-stage-escalation-criteria", @from_build)
      assert has_element?(view, "#work-item-stage-state", "Waits for a person")
      assert has_element?(view, "#work-item-record-fold", "plan-the-build")
      refute has_element?(view, "#work-item-record-fold", "stopped")
    end

    test "on a harness file of the target, a fault that Qory's module wrote: a pause line",
         %{conn: conn, scope: scope} do
      work_item = harness_stopped!(scope, :workspace)
      dispatch_run = newest_run(work_item)
      run = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: dispatch_run.id)

      Apiary.RunEventsFixtures.events_fixture(run, [
        {1, "run.exited",
         %{
           "state" => "failed",
           "reason" => "harness_invalid",
           "exit_code" => 1,
           "fault" => %{"module" => "core", "from" => "qory"}
         }}
      ])

      {:ok, %{exit_fault_from: "qory"}} = Apiary.Runs.Projector.project(run)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-needs-points")
      refute has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-state", "Paused")
    end

    test "the round limit after a paused round: the escalation as before",
         %{conn: conn, scope: scope} do
      process!(scope, %{
        "sequence" => [
          %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "plan-the-build"}]}}
        ]
      })

      work_item = harness_stopped!(scope, :qory)

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      work_item =
        end_run(work_item, fn run, _registered ->
          blocking_finding!(run, "The ticket names two prices")

          json!(run, "verdict", %{
            "verdict" => "changes-requested",
            "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
          })
        end)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :round_limit} = escalation!(work_item)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-needs-paused")
      assert has_element?(view, "#work-item-needs-points")
      assert has_element?(view, "#work-item-stage-escalation-note")
      assert_group(view, "work-item-stage-escalation-criteria", @from_build)
      assert has_element?(view, "#work-item-stage-state", "Waits for a person")

      # The paused round's run keeps its row, beside the newer run of the same round, which
      # did not pass.
      rows = fold_rows(view)
      assert length(rows) == 2
      assert Enum.any?(rows, &(&1 =~ "plan-the-build · review round 1 · did not pass"))
      assert Enum.any?(rows, &(&1 =~ "plan-the-build · review round 1 · stopped"))
    end

    # Build loops plan-the-build for 2 rounds. Round 1 stops on the harness at `place`,
    # then Another round, whose run asks for changes.
    defp looped_round!(scope, place) do
      process!(scope, %{
        "sequence" => [
          %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "plan-the-build"}]}}
        ]
      })

      work_item = harness_stopped!(scope, place)

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      end_run(work_item, fn run, _registered ->
        json!(run, "verdict", %{
          "verdict" => "changes-requested",
          "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
        })
      end)
    end

    test "a paused round uses up none of the loop's rounds", %{scope: scope} do
      work_item = looped_round!(scope, :qory)

      # Round 1 ran again and asked for changes, so round 2 runs: no round limit.
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %{round: 2} = newest_run(work_item)

      refute Repo.exists?(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and e.cause == :round_limit
             )
    end

    test "after a stop on the workspace's harness, Another round starts the loop at round 1 too",
         %{scope: scope} do
      work_item = looped_round!(scope, :workspace)

      # The member answered the escalation: round 1 ran again and asked for changes, so
      # round 2 runs.
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %{round: 2} = newest_run(work_item)

      refute Repo.exists?(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and e.cause == :round_limit
             )
    end

    test "the Work items list reads Paused for a paused stage", %{conn: conn, scope: scope} do
      paused = harness_stopped!(scope, :qory)
      stopped = harness_stopped!(scope, :workspace)

      explored =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(nil, @harness_invalid)

      list = ~p"/#{scope.organisation}/#{scope.workspace}/work"
      {:ok, view, _html} = live(conn, list)

      # Under their stage's group, each row shows its state alone.
      row = &"#work-items-groups #work-item-#{&1.public_id} .q-wl-nx"
      assert texts(view, row.(paused)) == ["Paused"]
      assert texts(view, row.(stopped)) == ["Waits for a person"]
      assert texts(view, row.(explored)) == ["Paused"]

      # With no group above it, a row keeps its stage's name.
      {:ok, view, _html} = live(conn, list <> "?view=you")
      row = &"#work-items-rows #work-item-#{&1.public_id} .q-wl-nx"
      assert texts(view, row.(paused)) == ["Build · Paused"]
      assert texts(view, row.(stopped)) == ["Build · Waits for a person"]
      assert texts(view, row.(explored)) == ["Explore · Paused"]
    end

    # A Build run of one shared run of plan-the-build then verify-a-ticket: plan-the-build
    # reports its end, then the run ends with `harness_invalid` on Qory's harness while
    # verify-a-ticket runs, so that session has no report.
    test "in a shared run: the run's line and its unreported session read stopped",
         %{conn: conn, scope: scope} do
      process!(scope, %{
        "sequence" => [%{"workflow" => "plan-the-build"}, %{"workflow" => "verify-a-ticket"}],
        "shared_run" => true
      })

      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "acceptance-criteria", criteria_document())
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item = work_item |> reload() |> harness!(:qory)
      run = newest_run(work_item)
      registered = claimed!(run)
      json!(run, "verdict", %{"verdict" => "passed"})
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      failed_exit!(run, registered)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      line = "#work-item-record-#{registered.number}-s"
      assert has_element?(view, line, "2 workflows")
      assert has_element?(view, line, "stopped")
      refute has_element?(view, line, "failed")

      assert [plan, verify] = session_rows(view, registered.number)
      assert plan =~ "plan-the-build"
      assert verify =~ "verify-a-ticket · stopped"
    end

    # Build loops plan-the-build then verify-a-ticket for 2 rounds, as one shared run. The
    # run stops on Qory's harness in round 1, while verify-a-ticket runs.
    test "in a shared run in a loop: Another round runs the round again from its first entry",
         %{scope: scope} do
      process!(scope, %{
        "sequence" => [
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [%{"workflow" => "plan-the-build"}, %{"workflow" => "verify-a-ticket"}]
            }
          }
        ],
        "shared_run" => true
      })

      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "acceptance-criteria", criteria_document())
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item = work_item |> reload() |> harness!(:qory)
      stopped = newest_run(work_item)
      registered = claimed!(stopped)
      {:session, %{workflow: "verify-a-ticket"}} = report!(stopped, 1)
      failed_exit!(stopped, registered)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = escalation!(work_item)

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      # The rerun starts at the loop's first entry, in the same round.
      rerun = newest_run(work_item)
      assert rerun.id != stopped.id
      assert %{workflow: "plan-the-build", loop_entry: 0, round: 1} = rerun

      # Round 1 asks for changes, so round 2 runs in the same run: no round limit.
      _registered = claimed!(rerun)
      {:session, %{workflow: "verify-a-ticket"}} = report!(rerun, 1)

      json!(rerun, "verdict", %{
        "verdict" => "changes-requested",
        "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
      })

      assert {:session, %{workflow: "plan-the-build"}} = report!(rerun, 2)
      assert %WorkItem{stage_state: :running, stage_round: 2, loop_entry: 0} = reload(work_item)

      refute Repo.exists?(
               from e in Escalation,
                 where: e.work_item_id == ^work_item.id and e.cause == :round_limit
             )
    end

    # On a track, the runs fold reads the paused run as paused: Fast track skips Shape, and
    # Build's first entry runs on Standard only.
    test "on a track, the runs fold reads the run stopped", %{conn: conn, scope: scope} do
      tracked!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build} = work_item

      work_item = work_item |> harness!(:qory) |> end_run!(nil, @harness_invalid)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, view, _html} =
        live(
          conn,
          ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/stages/#{@build}"
        )

      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      assert [row] = fold_rows(view)
      assert row =~ "plan-the-build · review round 1 · stopped"
    end

    # At Explore, the stage card and the block "What Qory needs from you" are the same
    # as at a later stage, on the Explore tab: the same rule pauses it.
    test "at Explore, on Qory's harness: a pause line and Run another round",
         %{conn: conn, scope: scope} do
      work_item =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(nil, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-needs-points")
      refute has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-escalation-another", "Analyze request again")
      assert has_element?(view, "#work-item-head-stage-status", "Explore · Paused")

      # Explore's run row reads stopped, as a later stage's.
      assert [row] = fold_rows(view)
      assert row =~ "Analyze request · review round 1 · stopped"
    end
  end

  describe "other faults in Qory pause the stage on Qory's harness" do
    @pause_line "Paused: a problem in Qory, not in this work item."

    # A work item at Build, with the acceptance criteria locked there, whose run of
    # plan-the-build has not ended, on the harness at `place`.
    defp build_run!(scope, place) do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, _registered ->
          json!(run, "acceptance-criteria", criteria_document())
          json!(run, "verdict", %{"verdict" => "passed"})
        end)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item |> reload() |> harness!(place)
    end

    defp open_escalation!(work_item),
      do:
        Repo.one!(
          from e in Escalation, where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
        )

    # Whether the page shows the pause line in place of the points, and the Work items list
    # reads the stage Paused (`Apiary.Stages.paused_work_items/1`).
    defp paused?(conn, scope, work_item) do
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      shown = has_element?(view, "#work-item-needs-paused", @pause_line)
      assert shown == not has_element?(view, "#work-item-needs-points")
      listed = MapSet.member?(Stages.paused_work_items([work_item.id]), work_item.id)
      assert shown == listed
      shown
    end

    @escalated_point "The ticket names two prices."

    defp escalate_verdict(run, _registered) do
      json!(run, "verdict", %{
        "verdict" => "escalate",
        "points" => [%{"text" => @escalated_point, "action" => "run_again"}]
      })
    end

    test "escalate, then the harness stopped the run: paused, with no point of the escalate",
         %{conn: conn, scope: scope} do
      work_item =
        scope |> build_run!(:qory) |> end_run!(&escalate_verdict/2, @harness_invalid)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped, points: points} = open_escalation!(work_item)
      refute Enum.any?(points, &(&1["text"] == @escalated_point))

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute has_element?(view, "#work-item-needs-points")
      refute render(view) =~ @escalated_point
      refute has_element?(view, "#work-item-stage-escalation-note")
      assert has_element?(view, "#work-item-stage-state", "Paused")

      # Run again starts the stage's workflow again, with no note.
      stopped = newest_run(work_item)

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Use the sale price.",
          expect_stage: @build
        )

      assert %Escalation{resolution: :another_round, note: nil} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert %{workflow: "plan-the-build", state: :waiting} = again = newest_run(work_item)
      assert again.id != stopped.id
    end

    test "at Explore, escalate, then the harness stopped the run: paused, with no point of the escalate",
         %{conn: conn, scope: scope} do
      work_item =
        scope
        |> taken_in_fixture()
        |> harness!(:qory)
        |> end_run!(&escalate_verdict/2, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped, points: points} = open_escalation!(work_item)
      refute Enum.any?(points, &(&1["text"] == @escalated_point))

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-needs-paused", @pause_line)
      refute render(view) =~ @escalated_point
      assert paused?(conn, scope, work_item)
    end

    test "escalate, then the harness stopped the run, on the workspace's harness: the points and the stop",
         %{conn: conn, scope: scope} do
      work_item =
        scope |> build_run!(:workspace) |> end_run!(&escalate_verdict/2, @harness_invalid)

      assert %Escalation{cause: :escalate, points: [%{"text" => @escalated_point}, _stop]} =
               open_escalation!(work_item)

      refute paused?(conn, scope, work_item)
    end

    test "a failed check pauses on Qory's harness and stays a point on the workspace's",
         %{conn: conn, scope: scope} do
      process!(scope, %{"outputs" => [%{"type" => "build-report", "required" => true}]})

      # The Qory harness the workspace chose pauses too.
      for {place, paused} <- [
            {:qory, true},
            {:workspace, false},
            {{:chosen, Apiary.Harnesses.Qory.git()}, true}
          ] do
        work_item =
          scope
          |> build_run!(place)
          |> end_run!(fn run, _registered ->
            json!(run, "verdict", %{"verdict" => "passed"})
          end)

        assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
        assert %Escalation{cause: :check_failed} = open_escalation!(work_item)
        assert paused?(conn, scope, work_item) == paused

        # Run again runs the stage's sequence again.
        stopped = newest_run(work_item)

        {:ok, _running} =
          Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

        assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
        assert %{workflow: "plan-the-build", state: :waiting} = again = newest_run(work_item)
        assert again.id != stopped.id
      end
    end

    test "a run with no verdict pauses on Qory's harness and stays a point on the workspace's",
         %{conn: conn, scope: scope} do
      for {place, paused} <- [qory: true, workspace: false] do
        work_item = scope |> build_run!(place) |> end_run!(nil)

        assert %Escalation{
                 cause: :run_stopped,
                 points: [%{"text" => "The agent stopped before it finished."}]
               } = open_escalation!(work_item)

        assert paused?(conn, scope, work_item) == paused

        {:ok, _running} =
          Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

        assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      end
    end

    test "an error, a run that stopped reporting and unreadable settings pause on Qory's harness",
         %{conn: conn, scope: scope} do
      # The run ends with an error result while its registered run fails.
      error = fn work_item ->
        end_run!(
          work_item,
          fn run, _registered ->
            run
            |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended, result_outcome: :error)
            |> Repo.update!()
          end,
          %{state: "failed", exit_state: "failed", outcome_state: "failed"}
        )
      end

      lost = fn work_item ->
        run = newest_run(work_item)
        run |> Ecto.Changeset.change(state: :ended, end_cause: :lost) |> Repo.update!()
        {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
        reload(work_item)
      end

      settings = fn work_item ->
        end_run!(work_item, nil, %{
          state: "failed",
          exit_state: "failed",
          exit_reason: "run_documents_invalid",
          outcome_state: "failed"
        })
      end

      for {stop, text} <- [
            {error, "The stage ended with an error."},
            {lost, "The stage stopped reporting."},
            {settings, "The machine could not read the run's settings."}
          ],
          {place, paused} <- [qory: true, workspace: stop == settings] do
        work_item = scope |> build_run!(place) |> stop.()

        assert %Escalation{cause: :run_stopped, points: [%{"text" => shown}]} =
                 open_escalation!(work_item)

        assert String.starts_with?(shown, text)

        assert paused?(conn, scope, work_item) == paused
      end
    end

    test "a stop with a fix line keeps its point on Qory's harness", %{conn: conn, scope: scope} do
      # The provider refused every model key, after the run pushed a verdict that does not
      # count: the point is the refusal, not a run with no verdict.
      refused =
        scope
        |> build_run!(:qory)
        |> end_run!(
          fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end,
          %{
            state: "failed",
            exit_state: "failed",
            exit_reason: "model_key_unauthorized",
            outcome_state: "failed"
          }
        )

      assert %Escalation{cause: :run_stopped, points: [%{"text" => "Access was refused."}]} =
               open_escalation!(refused)

      refute paused?(conn, scope, refused)

      # A machine of a pool of the workspace that stopped responding.
      lost = build_run!(scope, :qory)
      run = newest_run(lost)

      lost =
        end_run!(lost, nil, %{state: "lost", exit_state: "lost", exit_reason: "session_lost"})

      assert %Escalation{cause: :run_stopped, run_id: run_id} = open_escalation!(lost)
      assert run_id == run.id
      refute paused?(conn, scope, lost)
    end

    test "a round limit with failed checks stays a point on Qory's harness",
         %{conn: conn, scope: scope} do
      process!(scope, %{
        "sequence" => [
          %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "plan-the-build"}]}}
        ],
        "outputs" => [%{"type" => "build-report", "required" => true}]
      })

      work_item =
        scope
        |> build_run!(:qory)
        |> end_run!(fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end)

      assert %Escalation{cause: :round_limit, points: [_round | checks]} =
               open_escalation!(work_item)

      assert checks != []
      refute paused?(conn, scope, work_item)
    end

    test "a paused failed check and run with no verdict: Run another round alone and no point",
         %{conn: conn, scope: scope} do
      no_verdict = scope |> build_run!(:qory) |> end_run!(nil)
      process!(scope, %{"outputs" => [%{"type" => "build-report", "required" => true}]})

      checked =
        scope
        |> build_run!(:qory)
        |> end_run!(fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end)

      for {work_item, point} <- [
            {no_verdict, "The agent stopped before it finished."},
            {checked, "build-report"}
          ] do
        {:ok, view, _html} = live(conn, page(scope, work_item.number))

        assert has_element?(view, "#work-item-needs-paused", @pause_line)
        refute render(view) =~ point
        refute has_element?(view, "#work-item-stage-escalation-note")
        assert has_element?(view, "#work-item-stage-escalation-another", "plan-the-build again")
        refute has_element?(view, "#work-item-stage-escalation-move")
        assert has_element?(view, "#work-item-stage-state", "Paused")
        assert has_element?(view, "#work-item-head-stage-status", "Build · Paused")
      end
    end

    # The run of Build, claimed with documents that have its one entry as a session
    # (`Stages.claim_sessions!/5` with `first`), as qory's run of a stage reports it, with
    # that session started, and its registered run.
    defp session_claimed!(work_item) do
      run = newest_run(work_item)
      registered = claimed!(run)
      run = Repo.reload!(run)
      {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, %{})} end)
      {:session, _first} = Stages.next_session(run, %{session: 0, state: nil, reason: nil})
      {run, registered}
    end

    # The run of Build reports its one session, which pushed `verdict` and ended
    # `succeeded`; then qory closes the run with `harness_invalid` on Qory's harness.
    defp session_stopped!(scope, verdict) do
      work_item = build_run!(scope, :qory)
      {run, registered} = session_claimed!(work_item)
      json!(run, "verdict", verdict)
      :end = report!(run, 1)
      failed_exit!(run, registered)
      reload(work_item)
    end

    test "a session that pushed escalate, then the harness stopped the run: paused",
         %{conn: conn, scope: scope} do
      work_item =
        session_stopped!(scope, %{
          "verdict" => "escalate",
          "points" => [%{"text" => @escalated_point, "action" => "run_again"}]
        })

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped, points: points} = open_escalation!(work_item)
      refute Enum.any?(points, &(&1["text"] == @escalated_point))
      assert paused?(conn, scope, work_item)
    end

    test "a session that pushed passed, then the harness stopped the run: paused, and the stage does not go on",
         %{conn: conn, scope: scope} do
      work_item = session_stopped!(scope, %{"verdict" => "passed"})

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = open_escalation!(work_item)
      assert paused?(conn, scope, work_item)
    end

    @question "Which basket?"

    # The run asks `@question` and leaves it open.
    defp ask(run, registered),
      do: Apiary.WorkItemsFixtures.push_result!(run, registered, questions_result([@question]))

    # The open questions of the work item's newest questions, by their text.
    defp open_questions(work_item) do
      {:ok, {_version, document}} = Apiary.Explore.Questions.current(work_item)
      for question <- Apiary.Explore.Questions.open(document), do: question["question"]
    end

    # Whether the stage's card shows the questions as what the stage waits for.
    defp waits_for_answers?(conn, scope, work_item) do
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      has_element?(view, "#work-item-feedback-questions")
    end

    # Whether Send shows on the Explore tab and on the Questions tab; both or neither.
    defp answer_form?(conn, scope, work_item) do
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      explore = has_element?(view, "#work-item-feedback-send")
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/questions")
      assert has_element?(view, "#work-item-feedback-send") == explore
      explore
    end

    test "open questions, then the harness stopped the run: paused, and Run again keeps the questions",
         %{conn: conn, scope: scope} do
      work_item = scope |> build_run!(:qory) |> end_run!(&ask/2, @harness_invalid)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped, points: points} = open_escalation!(work_item)
      refute Enum.any?(points, &(&1["action"] == "answer"))
      assert paused?(conn, scope, work_item)
      refute waits_for_answers?(conn, scope, work_item)

      # Neither the stage's card nor what it needs shows the question.
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-stage-state", "Paused")
      refute has_element?(view, "#work-item-stage", @question)
      refute has_element?(view, "#work-item-needs", @question)

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work")
      row = "#work-items-groups #work-item-#{work_item.public_id} .q-wl-nx"
      assert texts(view, row) == ["Paused"]

      # The question stays open.
      assert open_questions(work_item) == [@question]

      # Run again starts a new run, which still has the question: it ends with no verdict,
      # and the stage waits for the answer.
      stopped = newest_run(work_item)

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      assert %{workflow: "plan-the-build", state: :waiting} = again = newest_run(work_item)
      assert again.id != stopped.id
      assert open_questions(work_item) == [@question]

      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item
      assert open_questions(work_item) == [@question]
    end

    test "open questions, then the harness stopped the run, on the workspace's harness: waits for answers",
         %{conn: conn, scope: scope} do
      work_item = scope |> build_run!(:workspace) |> end_run!(&ask/2, @harness_invalid)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item
      assert waits_for_answers?(conn, scope, work_item)
      assert open_questions(work_item) == [@question]
    end

    test "open questions with no fault: waits for answers", %{conn: conn, scope: scope} do
      work_item = scope |> build_run!(:qory) |> end_run!(&ask/2)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item
      assert waits_for_answers?(conn, scope, work_item)
    end

    test "at Explore, open questions, then the harness stopped the run: paused",
         %{conn: conn, scope: scope} do
      work_item =
        scope
        |> taken_in_fixture()
        |> harness!(:qory)
        |> end_run!(&ask/2, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = open_escalation!(work_item)
      assert paused?(conn, scope, work_item)
      assert open_questions(work_item) == [@question]

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      refute has_element?(view, "#work-item-step-state", "Needs answers")
      refute answer_form?(conn, scope, work_item)

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work")
      row = "#work-items-groups #work-item-#{work_item.public_id} .q-wl-nx"
      assert texts(view, row) == ["Paused"]

      # Run again starts a new run, which still has the question: it ends with no verdict,
      # Explore waits for the answer, and the form is back.
      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @explore)

      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_id: @explore, stage_state: :waiting_answers} = work_item
      assert open_questions(work_item) == [@question]
      assert answer_form?(conn, scope, work_item)

      # On the workspace's harness, Explore waits for the answers.
      kept =
        scope
        |> taken_in_fixture()
        |> harness!(:workspace)
        |> end_run!(&ask/2, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :waiting_answers} = kept
      {:ok, view, _html} = live(conn, page(scope, kept.number))
      assert has_element?(view, "#work-item-step-state", "Needs answers")
    end

    test "questions or escalate, then another stop in Qory: paused, and the workspace's harness keeps them",
         %{conn: conn, scope: scope} do
      code =
        &%{
          state: "failed",
          exit_state: "failed",
          exit_reason: &1,
          reason: &1,
          outcome_state: "failed"
        }

      for {left, code, place, paused} <- [
            {&ask/2, code.("run_api_failed"), :workspace, true},
            {&ask/2, code.("run_documents_invalid"), :qory, true},
            {&ask/2, code.("push_refused"), :qory, false},
            {&escalate_verdict/2, code.("push_not_recorded"), :workspace, true},
            {&escalate_verdict/2, code.("push_refused"), :qory, false}
          ] do
        work_item = scope |> build_run!(place) |> end_run!(left, code)
        assert {code.reason, Stages.paused?(work_item)} == {code.reason, paused}
        if paused, do: assert(paused?(conn, scope, work_item))
      end
    end

    test "while paused, the page has Run again and Close alone, and the server refuses each other act",
         %{conn: conn, scope: scope} do
      for {place, paused} <- [qory: true, workspace: false] do
        work_item = scope |> build_run!(place) |> end_run!(nil)
        {:ok, view, _html} = live(conn, page(scope, work_item.number))
        assert has_element?(view, "#work-item-stage-escalation-another", "plan-the-build again")
        assert has_element?(view, "[phx-click=ask_close]")

        for control <- ~w(note criteria accept move) do
          assert has_element?(view, "#work-item-stage-escalation-#{control}") == not paused,
                 control
        end

        at = [expect_stage: @build]

        for {act, refused} <- [
              accept: Stages.resolve_escalation(scope, work_item, :accept, nil, at),
              switch:
                Stages.resolve_escalation(scope, work_item, {:switch, "fast-track"}, nil, at),
              move_back:
                Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, nil, at),
              move: Stages.move(scope, work_item, @shape, nil, at),
              approve: Stages.approve(scope, work_item, nil, at),
              request_changes:
                Stages.request_changes(scope, work_item, "Round the tax.", nil, at),
              comment: WorkItems.round_on_comment(scope, work_item, Ecto.UUID.generate(), at),
              named: WorkItems.named_round(scope, work_item, Ecto.UUID.generate(), at),
              start: Stages.member_start(scope, work_item, Ecto.UUID.generate(), at),
              send: WorkItems.another_round(scope, work_item, 3, %{}, at),
              answer: WorkItems.answer(scope, work_item, 3, [], at)
            ],
            paused do
          assert {act, refused} == {act, {:error, :paused}}
        end

        # A form sent from a page that was open before the pause draws the page again.
        if paused do
          render_hook(view, "stage_resolve", %{
            "number" => work_item.number,
            "seen" => @build,
            "how" => "accept"
          })

          assert has_element?(view, "#work-item-needs-paused", @pause_line)
          assert %WorkItem{stage_state: :escalated} = reload(work_item)
          assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, work_item)
        end
      end
    end

    test "at Explore, a pause refuses the answers and takes Explore again",
         %{scope: scope} do
      stopped =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(nil, @harness_invalid)

      assert Stages.paused?(stopped)

      assert {:ok, %WorkItem{stage_state: :running}} =
               WorkItems.explore_again(scope, stopped, 1)

      work_item =
        scope |> taken_in_fixture() |> harness!(:qory) |> end_run!(&ask/2, @harness_invalid)

      assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item

      assert WorkItems.answer(scope, work_item, 1, [%{"id" => "q1", "note" => "The blue one."}]) ==
               {:error, :paused}
    end

    test "a question comes back after a pause unchanged, with the answer the reader typed",
         %{conn: conn, scope: scope} do
      asks = fn run, registered ->
        result = questions_result(["Which sale?", @question])
        Apiary.WorkItemsFixtures.push_result!(run, registered, result)
      end

      work_item = scope |> taken_in_fixture() |> end_run!(asks)
      {:ok, view, _html} = live(conn, page(scope, work_item.number) <> "/questions")
      {:ok, {_version, document}} = Apiary.Explore.Questions.current(work_item)
      [%{"id" => first}, %{"id" => id}] = Apiary.Explore.Questions.open(document)

      render_hook(view, "answer_draft", %{
        "number" => "#{work_item.number}",
        "answers" => %{id => %{"note" => "The blue one."}}
      })

      assert render(view) =~ "The blue one."

      # Another member answers the first question, and the run for it stops in Qory.
      {:ok, _running} =
        WorkItems.answer(scope, work_item, 1, [%{"id" => first, "note" => "Winter."}])

      work_item = work_item |> reload() |> harness!(:qory) |> end_run!(nil, @harness_invalid)
      render(view)
      assert has_element?(view, "#work-item-stage-state", "Paused")
      refute has_element?(view, "#work-item-feedback-send")
      refute render(view) =~ "The blue one."
      assert open_questions(work_item) == [@question]

      {:ok, _running} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @explore)

      work_item = end_run!(reload(work_item), nil)
      assert %WorkItem{stage_state: :waiting_answers} = work_item
      assert open_questions(work_item) == [@question]
      render(view)
      refute has_element?(view, "#work-item-stage-state", "Paused")
      assert has_element?(view, "#work-item-feedback-send")
      assert render(view) =~ "The blue one."
    end

    test "a session that left open questions, then the harness stopped the run: paused",
         %{conn: conn, scope: scope} do
      work_item = build_run!(scope, :qory)
      {run, registered} = session_claimed!(work_item)
      ask(run, registered)
      :end = report!(run, 1)
      failed_exit!(run, registered)
      work_item = reload(work_item)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = open_escalation!(work_item)
      assert paused?(conn, scope, work_item)
      assert open_questions(work_item) == [@question]
    end

    test "a run with no verdict pauses however it ended: a failed session, or a failed run after a verdict",
         %{conn: conn, scope: scope} do
      # The session failed with no verdict, and the run exited completed.
      work_item = build_run!(scope, :qory)
      {run, registered} = session_claimed!(work_item)
      :end = Stages.next_session(run, %{session: 1, state: "failed", reason: nil})

      registered
      |> Ecto.Changeset.change(state: "completed", exit_state: "completed")
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
      work_item = reload(work_item)

      assert %Escalation{
               cause: :run_stopped,
               points: [%{"text" => "The agent stopped before it finished."}]
             } = open_escalation!(work_item)

      assert paused?(conn, scope, work_item)

      # The run pushed passed, which does not count, then failed with no known cause.
      failed =
        scope
        |> build_run!(:qory)
        |> end_run!(
          fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end,
          %{state: "failed", exit_state: "failed", outcome_state: "failed"}
        )

      assert %Escalation{
               cause: :run_stopped,
               points: [%{"text" => "The agent stopped before it finished."}]
             } = open_escalation!(failed)

      assert paused?(conn, scope, failed)
    end

    test "the Work items list reads Paused for a failed check and a run with no verdict",
         %{conn: conn, scope: scope} do
      no_verdict = scope |> build_run!(:qory) |> end_run!(nil)
      stays = scope |> build_run!(:workspace) |> end_run!(nil)

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work")
      row = &"#work-items-groups #work-item-#{&1.public_id} .q-wl-nx"
      assert texts(view, row.(no_verdict)) == ["Paused"]
      assert texts(view, row.(stays)) == ["Waits for a person"]

      process!(scope, %{"outputs" => [%{"type" => "build-report", "required" => true}]})

      checked =
        scope
        |> build_run!(:qory)
        |> end_run!(fn run, _registered -> json!(run, "verdict", %{"verdict" => "passed"}) end)

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work")
      assert texts(view, row.(checked)) == ["Paused"]
    end
  end

  # The ids of the filled (primary) buttons of the page.
  defp filled(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(".btn-primary")
    |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
  end

  # The texts of the elements `selector` names, each with its spaces made one.
  defp texts(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  # The rows of the fold of runs, newest first, each its parts joined by " · ".
  defp fold_rows(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-record-fold > .q-xp-inner > .q-xp-runrow")
    |> Enum.map(fn row ->
      row
      |> LazyHTML.query(".q-xp-it")
      |> Enum.map_join(" · ", &(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
    end)
  end

  # The session rows of the fold of the shared run `number`, each its parts joined by " · ".
  defp session_rows(view, number) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-record-#{number} > .q-xp-inner > .q-xp-runrow")
    |> Enum.map(fn row ->
      row
      |> LazyHTML.query(".q-xp-it")
      |> Enum.map_join(" · ", &(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
    end)
  end

  # The run of the queue `run` claimed as a run of a shared stage: its registered run
  # running, its dispatch handed over and its first session kept
  # (`Apiary.Stages.claim_sessions!/2`). The registered run.
  defp claimed!(run) do
    now = DateTime.utc_now()

    registered =
      %Apiary.Runs.Run{
        number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        node_run_id: run.run_id,
        dispatch_run_id: run.id
      }
      |> Ecto.Changeset.change(%{state: "running", started_at: now, last_heartbeat_at: now})
      |> Apiary.RunEventsFixtures.insert_run!()

    run = run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{})} end)
    registered
  end

  # The end of the session `session` of `run`, as the run reports it.
  defp report!(run, session),
    do: Stages.next_session(run, %{session: session, state: "succeeded", reason: nil})

  # qory closes the shared run with `harness_invalid`, settled as the projection settles it.
  defp failed_exit!(run, registered) do
    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: "failed",
      exit_state: "failed",
      exit_reason: "harness_invalid",
      reason: "harness_invalid",
      exited_at: now,
      outcome_state: "failed",
      outcome_time: now,
      outcome_received_at: now,
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
    :ok
  end

  # Explore's gate offers Standard and Fast track; Shape runs on Standard only, and Build's
  # first entry, shape-a-ticket, too.
  defp tracked!(scope) do
    document = Processes.default_document("software")
    gate = %{"kind" => "person", "approvers" => "members"}

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @explore, "gate" => explore_gate} = stage ->
          %{stage | "gate" => Map.put(explore_gate, "tracks", ["standard", "fast-track"])}

        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "when" => %{"track" => "standard"}
          })

        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "inputs" => [],
            "sequence" => [
              %{"workflow" => "shape-a-ticket", "unless" => %{"track" => "fast-track"}},
              %{"workflow" => "plan-the-build"}
            ],
            "outputs" => [%{"type" => "build-report", "required" => false}],
            "gate" => gate
          })

        stage ->
          stage
      end)

    document =
      document
      |> Map.put("stages", stages)
      |> Map.put("tracks", [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ])

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
  end
end

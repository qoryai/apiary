defmodule ApiaryWeb.WorkItemLive.FeedbackTest do
  # A person's comments on a stage's outputs (`ApiaryWeb.WorkItemLive.Feedback`): where they
  # write them, the column that lists them, and Send.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures, only: [member_fixture: 2]
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Artifacts.Delivery
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.GateDecision
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}
  alias ApiaryWeb.WorkflowFake
  alias ApiaryWeb.WorkItemLive.Feedback

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"

  @column "#work-item-feedback"
  @send "#work-item-feedback-send"
  @new "#work-item-feedback-new"

  @spec_text "The checkout takes a gift card. It has 16 digits."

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
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++ ["shape-a-ticket"]
      )

    Repo.insert!(%Apiary.Stacks.Stack{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      workflow: "shape-a-ticket",
      access: :read
    })

    {:ok, _type} =
      Artifacts.create_type(scope, workspace, %{
        "name" => "spec",
        "base_view" => "document",
        "size_limit" => 1_048_576,
        "max_files" => 1
      })

    shape!(scope, "members")
    :ok
  end

  # The default process, whose Shape runs a workflow and writes the spec and a mockup, with
  # `approvers` at its gate, and what `also` lists too.
  defp shape!(scope, approvers, also \\ []) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" =>
              for(type <- ["spec", "mockup" | also], do: %{"type" => type, "required" => false}),
            "gate" => %{"kind" => "person", "approvers" => approvers}
          })

        stage ->
          stage
      end)

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
  end

  defp reload(%WorkItem{id: id}), do: Stages.at_row(Repo.get!(WorkItem, id))

  defp page(scope, work_item, rest),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}" <> rest

  defp open!(conn, scope, work_item, rest) do
    {:ok, view, _html} = live(conn, page(scope, work_item, rest))
    view
  end

  defp explore_gate!(scope),
    do: scope |> taken_in_fixture() |> end_run!(understood_result()) |> reload()

  # A work item whose run at Shape wrote the spec and passed: at Shape's gate.
  defp shape_gate!(scope, also \\ fn _run, _work_item -> :ok end) do
    work_item = explore_gate!(scope)
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
    round!(work_item, fn run -> also.(run, reload(work_item)) end)
  end

  # Shape's run writes the spec, then does `also`, and passes.
  defp round!(work_item, also \\ fn _run -> :ok end) do
    work_item
    |> reload()
    |> end_run!(fn run, _registered ->
      stored!(run, "spec", [%{filename: "spec.md", binary: @spec_text}])
      also.(run)

      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          reload_of(run),
          "verdict",
          %{
            "verdict" => "passed"
          },
          stage_id: run.stage_id
        )
    end)
    |> reload()
  end

  defp reload_of(run), do: Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

  defp stored!(run, type, files) do
    {:ok, version} =
      Artifacts.push({:run, run}, reload_of(run), type, files, stage_id: run.stage_id)

    version
  end

  defp mockup!(run) do
    index = %{
      "start" => "home",
      "screens" => [
        %{
          "id" => "home",
          "title" => "Home",
          "file" => "home.html",
          "criteria" => [],
          "links" => []
        }
      ]
    }

    stored!(run, "mockup", [
      %{filename: "screens.json", binary: Jason.encode!(index)},
      %{
        filename: "home.html",
        binary:
          ~s(<!doctype html><html><head><meta charset="utf-8"><title>Home</title></head>) <>
            "<body><h1>Your basket</h1></body></html>"
      }
    ])
  end

  defp version(work_item, type) do
    Enum.find_value(Artifacts.list(reload(work_item)), fn
      %{type: ^type, versions: [version | _older]} -> version.public_id
      _other -> nil
    end)
  end

  # A comment on a sentence, as `feedback_frame.js` opens it.
  defp on_sentence!(view, version, sentence, text) do
    render_hook(view, "feedback_open", %{
      "kind" => "sentence",
      "version" => version,
      "target" => sentence,
      "frame" => "work-item-tab-output-spec",
      "x" => 40,
      "y" => 60
    })

    view |> form(@new, %{"text" => text}) |> render_submit()
  end

  defp type!(view, text),
    do: view |> element("#work-item-feedback-stage") |> render_change(%{"comment" => text})

  defp comments(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#{@column}-comments .q-fb-list > li")
    |> Enum.map(fn item ->
      for part <- [".q-fb-n", ".q-fb-spot", ".q-fb-text"],
          do: item |> LazyHTML.query(part) |> LazyHTML.text() |> String.trim()
    end)
  end

  defp sentences(view, frame) do
    [json] =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("##{frame}")
      |> LazyHTML.attribute("data-sentences")

    Jason.decode!(json)
  end

  # A click in the mockup, as its frame sends it.
  defp on_mockup!(view, version, text) do
    element = %{words: "Your basket", selector: "body>:nth-child(1)"}
    send(view.pid, {:mockup_spot, version, %{screen: "home", element: element, x: 10, y: 10}})
    view |> form(@new, %{"text" => text}) |> render_submit()
  end

  # The places and texts of the forms of `view`, as the browser sends them to the page it
  # connects to again: what each form has, to the event that the page's form of that id names.
  defp reconnected!(view, conn, scope, work_item, rest) do
    page = view |> render() |> LazyHTML.from_document()
    again = open!(conn, scope, work_item, rest)
    empty = again |> render() |> LazyHTML.from_document()

    for form <- LazyHTML.query(page, "form[phx-change]"),
        [id] = LazyHTML.attribute(form, "id"),
        [kept] <- [Enum.to_list(LazyHTML.query(empty, "form[id='#{id}']"))],
        LazyHTML.attribute(kept, "phx-change") == LazyHTML.attribute(form, "phx-change"),
        [event] <- [LazyHTML.attribute(kept, "phx-auto-recover")] do
      inputs =
        for input <- LazyHTML.query(form, "input[type=hidden]"), into: %{} do
          [name] = LazyHTML.attribute(input, "name")
          [value] = LazyHTML.attribute(input, "value")
          {name, value}
        end

      text = form |> LazyHTML.query("textarea") |> LazyHTML.text() |> String.trim()
      render_hook(again, event, Map.put(inputs, "text", text))
    end

    again
  end

  # The form of a comment on all of the spec, with `text` typed and not added.
  defp typing!(view, text) do
    view |> element("#work-item-tab-output-spec-comment") |> render_click()
    view |> element(@new) |> render_change(%{"text" => text})
  end

  # The form of the comment `draft`, with `text` typed and not saved.
  defp changing!(view, draft, text) do
    view |> element("#{@column}-#{draft.public_id}-change") |> render_click()
    view |> element("#{@column}-#{draft.public_id}-form") |> render_change(%{"text" => text})
  end

  # The comments that were sent, each with the output or the sentence it is on.
  defp sent(work_item) do
    case Apiary.Explore.ReviewComments.newest(reload(work_item)) do
      {_version, document} ->
        for c <- Apiary.Explore.ReviewComments.entries(document),
            do: {c["text"], c["on"]["quote"] || c["on"]["artifact"]}

      nil ->
        []
    end
  end

  defp runs(work_item),
    do: Repo.aggregate(from(d in DispatchRun, where: d.work_item_id == ^work_item.id), :count)

  describe "the comments" do
    test "on a sentence, an output and the stage: numbered at their places and in the column",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      spec = version(work_item, "spec")
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert has_element?(view, "#{@send}[disabled]", "Send")

      on_sentence!(view, spec, "It has 16 digits.", "Some have 19.")
      refute has_element?(view, "#{@new}-text")

      view |> element("#work-item-tab-output-spec-comment") |> render_click()
      assert has_element?(view, @new, "Spec")
      view |> form(@new, %{"text" => "Name the shops."}) |> render_submit()

      type!(view, "Keep the coupon field.")
      assert has_element?(view, @send, "Send 3 comments")

      view
      |> element("#work-item-feedback-stage")
      |> render_submit(%{"comment" => "Keep the coupon field."})

      assert comments(view) == [
               ["3", "Shape", "Keep the coupon field."],
               ["2", "Spec", "Name the shops."],
               ["1", "“It has 16 digits.”", "Some have 19."]
             ]

      assert %{"marks" => [%{"n" => 1, "at" => "It has 16 digits."}]} =
               sentences(view, "work-item-tab-output-spec")

      # The field, then the one line and the buttons, then all that grows with the comments,
      # which a small window folds.
      parts = ~w(stage unread send more comments)

      assert view
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query(
               "#work-item-stage-gate-approve-go, " <>
                 Enum.map_join(parts, ", ", &"#{@column}-#{&1}")
             )
             |> LazyHTML.attribute("id") ==
               ~w(work-item-feedback-stage work-item-feedback-unread work-item-stage-gate-approve-go) ++
                 ~w(work-item-feedback-send work-item-feedback-more work-item-feedback-comments)

      assert has_element?(view, "#{@column}.q-fb-bar[phx-hook=FootBar]")

      assert has_element?(
               view,
               "#{@column}-fold[aria-expanded=false][aria-controls=work-item-feedback-more]",
               "3 comments"
             )

      assert has_element?(view, "#work-item-tab-output-spec-comment .q-fb-n", "2")
      assert has_element?(view, "#{@column}-unread", "Approve leaves 3 comments unread.")
    end

    test "with no text: the line on the field, and no comment", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", " ")

      assert has_element?(view, "#{@new}-error", "Write your comment.")
      assert comments(view) == []

      view |> element("#{@new}-cancel") |> render_click()
      refute has_element?(view, "#{@new}-text")
    end

    test "on a place in the mockup", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope, fn run, _work_item -> mockup!(run) end)
      mockup = version(work_item, "mockup")
      view = open!(conn, scope, work_item, "/stages/#{@shape}")

      spot = %{
        screen: "home",
        element: %{words: "Your basket", selector: "body > h1:nth-child(1)"},
        x: 10,
        y: 10
      }

      send(view.pid, {:mockup_spot, mockup, spot})
      assert has_element?(view, @new, "Home · Your basket")
      view |> form(@new, %{"text" => "Make it bigger."}) |> render_submit()
      assert comments(view) == [["1", "Home · Your basket", "Make it bigger."]]

      # The mockup as a whole, with the button of its header.
      view
      |> element("[phx-click=feedback_open][phx-value-version=#{mockup}]")
      |> render_click()

      view |> form(@new, %{"text" => "Add the empty basket."}) |> render_submit()
      assert hd(comments(view)) == ["2", "Mockup", "Add the empty basket."]
    end

    test "stay after a reload, and the person's other window follows; another member sees none",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      path = "/stages/#{@shape}"
      view = open!(conn, scope, work_item, path)
      other = open!(conn, scope, work_item, path)
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")

      assert [line] = comments(view)
      assert comments(other) == [line]
      assert comments(open!(conn, scope, work_item, path)) == [line]

      member = log_in_user(build_conn(), member_fixture(scope, :member).user)
      assert comments(open!(member, scope, work_item, path)) == []
    end

    test "are changed and deleted in the column", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")

      view |> element("[phx-click=feedback_change]") |> render_click()

      view
      |> form("form[phx-submit=feedback_save]", %{"text" => "Take 19 too."})
      |> render_submit()

      assert comments(view) == [["1", "“It has 16 digits.”", "Take 19 too."]]

      [%{public_id: id}] = WorkItems.Feedback.list(scope, work_item)
      render_click(view, "feedback_delete", %{"id" => id})
      assert comments(view) == []
      assert has_element?(view, "#{@send}[disabled]", "Send")
    end

    test "keep a text edited in Change when another form opens", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      spec = version(work_item, "spec")
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, spec, "It has 16 digits.", "Some have 19.")
      on_sentence!(view, spec, "The checkout takes a gift card.", "Which one?")
      [first, second] = WorkItems.Feedback.list(scope, work_item)
      change = &(view |> element("#{@column}-#{&1.public_id}-change") |> render_click())
      form = &"#{@column}-#{&1.public_id}-form"

      change.(first)
      view |> element(form.(first)) |> render_change(%{"text" => "Take 19 too."})
      change.(second)
      assert has_element?(view, form.(first), "Take 19 too.")

      # The second is as it was, so the form for a new comment closes it.
      view |> element("#work-item-tab-output-spec-comment") |> render_click()
      assert has_element?(view, form.(first), "Take 19 too.")
      refute has_element?(view, "#{form.(second)}-text")

      view |> form(form.(first), %{"text" => "Take 19 too."}) |> render_submit()
      assert [["2", _other, "Which one?"], ["1", _place, "Take 19 too."]] = comments(view)
    end

    test "that a changed stage or work item refuses say so, by Add and by Save",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      view |> element("[phx-click=feedback_change]") |> render_click()

      changed =
        "Check the page, then try again. The work item changed, so your comment was not saved."

      # The gate passes, and the page has not read it yet.
      Repo.update_all(
        from(p in WorkItems.WorkItemProcess, where: p.work_item_id == ^work_item.id),
        set: [stage_id: @build]
      )

      view
      |> form("form[phx-submit=feedback_save]", %{"text" => "Take 19 too."})
      |> render_submit()

      assert has_element?(view, "form[phx-submit=feedback_save]", changed)

      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Take 20 too.")
      assert has_element?(view, "#{@new}-error", changed)

      assert Feedback.error(:closed) == "Try again. Qory Apiary could not save your comment."
    end

    test "say so where the work item closed", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      changing!(view, hd(WorkItems.Feedback.list(scope, work_item)), "Take 19 too.")

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [state: :closed, closed_at: DateTime.utc_now()]
      )

      lost =
        "Reload the page. Your access or the work item changed, so your comment was not saved."

      view |> element("form[phx-submit=feedback_save]") |> render_submit(%{"text" => "Take 19."})
      assert has_element?(view, "form[phx-submit=feedback_save]", lost)
      typing!(view, "Which card?")
      view |> element(@new) |> render_submit(%{"text" => "Which card?"})
      assert has_element?(view, "#{@new}-error", lost)
    end

    test "on an output named after its target never show the stored name",
         %{conn: conn, scope: scope} do
      targets =
        for path <- ["acme/api", "acme/web"], do: destination_fixture(scope, %{path: path})

      names = Enum.map(targets, &Delivery.name(&1.collection_external_ref))

      write! = fn run, names ->
        for name <- names do
          {:ok, version} =
            Artifacts.push(
              {:run, run},
              reload_of(run),
              "spec",
              [%{filename: "spec.md", binary: @spec_text}],
              stage_id: run.stage_id,
              name: name
            )

          version
        end
      end

      heads = fn view ->
        view |> render() |> LazyHTML.from_document() |> LazyHTML.query("h2.q-xp-frame-t")
      end

      place! = fn names ->
        work_item = shape_gate!(scope, fn run, _work_item -> write!.(run, names) end)

        {:ok, _set} =
          WorkItemTarget.set(
            Repo.get!(WorkItem, work_item.id),
            for(t <- targets, do: {t, "Yes."})
          )

        version =
          Enum.find_value(Artifacts.list(work_item), fn artifact ->
            if artifact.name == hd(names), do: hd(artifact.versions).public_id
          end)

        view = open!(conn, scope, work_item, "/stages/#{@shape}")

        view
        |> element("[phx-click=feedback_open][phx-value-version=#{version}]")
        |> render_click()

        view |> form(@new, %{"text" => "Shorter."}) |> render_submit()
        [["1", place, _text]] = comments(view)
        assert has_element?(view, "[phx-click=feedback_open][aria-label='Comment on #{place}']")
        assert view |> heads.() |> LazyHTML.text() =~ place
        send_feedback(view)
        confirm_spend(view)
        thread = open!(conn, scope, work_item, "/thread")
        assert has_element?(thread, "#work-item-thread .q-fb-spot", place)
        for html <- [render(view), render(thread)], do: refute(html =~ "Spec · t-")
        place
      end

      assert place!.(Enum.take(names, 1)) == "Spec"
      assert place!.(names) == "Spec · acme/api"
    end

    test "being written stay open at their places over a lost connection",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope, fn run, _work_item -> mockup!(run) end)
      path = "/stages/#{@shape}"
      view = open!(conn, scope, work_item, path)
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      [%{public_id: id}] = WorkItems.Feedback.list(scope, work_item)
      view |> element("[phx-click=feedback_change]") |> render_click()
      change = "#{@column}-#{id}-form"
      view |> element(change) |> render_change(%{"text" => "Take 19 too."})
      view |> element("#work-item-tab-output-spec-comment") |> render_click()
      view |> element(@new) |> render_change(%{"text" => "Name the shops."})

      view = reconnected!(view, conn, scope, work_item, path)
      assert has_element?(view, "#work-item-tab-output-spec #{@new}", "Name the shops.")
      assert has_element?(view, change, "Take 19 too.")
      view |> form(@new, %{"text" => "Name the shops."}) |> render_submit()
      assert [["2", "Spec", "Name the shops."], _first] = comments(view)

      # Over a mockup, whose frame still takes the clicks.
      mockup = version(work_item, "mockup")
      element = %{words: "Your basket", selector: "body>:nth-child(1)"}
      send(view.pid, {:mockup_spot, mockup, %{screen: "home", element: element, x: 10, y: 20}})
      view |> element(@new) |> render_change(%{"text" => "Make it bigger."})
      view = reconnected!(view, conn, scope, work_item, path)
      assert has_element?(view, ".q-mockup-spot[data-x='10'][data-y='20'] #{@new}", "Home")
      assert has_element?(view, @new, "Make it bigger.")
      assert has_element?(view, "[phx-click=mockup-comment][aria-checked=true]")
    end

    test "have their pins again on the mockup of a tab that takes comments again",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope, fn run, _work_item -> mockup!(run) end)
      mockup = version(work_item, "mockup")
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_mockup!(view, mockup, "Make it bigger.")
      pins = fn -> :sys.get_state(view.pid).socket.assigns.mockup_viewers[mockup].pins end
      assert %{"home" => [_pin]} = pins.()

      {:ok, _approved} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      render(view)
      assert %{"home" => [_pin]} = pins.()

      place_row!(work_item.id, stage_state: :at_gate, stage_id: @shape)
      send(view.pid, {:stage_changed, work_item.id})
      render(view)
      assert %{"home" => [_pin]} = pins.()
    end

    test "on an earlier version keep that version, and have no mark on the newest",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")

      {:ok, _round} =
        Stages.request_changes(scope, work_item, "Name the shops.", nil, expect_stage: @shape)

      work_item = round!(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert comments(view) == [["1", "“It has 16 digits.” · Version 1", "Some have 19."]]
      assert %{"marks" => []} = sentences(view, "work-item-tab-output-spec")
    end

    test "after Approve stay on the stage's tab with Delete, and without Change and Send",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      {:ok, _approved} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert render(view) =~ "Some have 19."

      assert line(view, "#work-item-feedback-kept-list-comments-h") == "Comments not sent 1"
      # Send is Build's, whose gate waits, and has nothing to send.
      assert has_element?(view, "#{@send}[disabled]", "Send")
      refute has_element?(view, "[phx-click=feedback_open]")
      refute has_element?(view, "[phx-click=feedback_change]")

      [%{public_id: id}] = WorkItems.Feedback.list(scope, work_item)
      render_click(view, "feedback_delete", %{"id" => id})
      refute render(view) =~ "Some have 19."
    end
  end

  describe "Reply to a comment on a criterion" do
    defp criteria!(run, criteria) do
      document = criteria_document(%{"criteria" => criteria})

      {:ok, _version} =
        Stages.Artifacts.push_json({:run, run}, reload_of(run), "acceptance-criteria", document,
          stage_id: run.stage_id
        )
    end

    test "links to the criterion on Shape's tab, while that tab has it", %{
      conn: conn,
      scope: scope
    } do
      shape!(scope, "members", ["acceptance-criteria"])
      [first, second, third] = criteria_document()["criteria"]
      work_item = shape_gate!(scope, fn run, _ -> criteria!(run, [first, second, third]) end)
      shape = "/stages/#{@shape}"
      criteria = version(work_item, "acceptance-criteria")
      view = open!(conn, scope, work_item, shape <> "?open=acceptance-criteria")

      # c1 is on the criterion AC-3, c2 on the whole output.
      for {kind, text} <- [{"criterion", "Name the price rule."}, {"output", "Fewer of them."}] do
        view
        |> element(
          "[phx-click=feedback_open][phx-value-kind=#{kind}][phx-value-version=#{criteria}]" <>
            if(kind == "criterion", do: "[phx-value-target=ac-3]", else: "")
        )
        |> render_click()

        view |> form(@new, %{"text" => text}) |> render_submit()
      end

      send_feedback(view)
      confirm_spend(view)

      # The next run changes the words of AC-3, and leaves both comments open.
      newer = "The basket shows the price after the gift card."
      changed = [first, second, %{third | "text" => newer}]
      round!(work_item, fn run -> criteria!(run, changed) end)

      card = "#work-item-review-page-comment"
      row = "#work-item-tab-output-acceptance-criteria-parts-ac-3"
      path = page(scope, work_item, shape <> "?open=acceptance-criteria" <> row)
      link = ~s|#{card} .q-fb-spot a.text-accent[target=_blank][rel=noopener][href="#{path}"]|

      view = open!(conn, scope, work_item, shape <> "?reply=c1")
      assert has_element?(view, "#{card} .q-rc-by", "You, on acceptance criteria version 1")
      assert has_element?(view, link, "AC-3")
      assert has_element?(view, "#{link} .sr-only", "(opens in a new tab)")

      # The tab shows the newest words of the criterion.
      view = open!(conn, scope, work_item, shape <> "?open=acceptance-criteria")
      assert has_element?(view, row, newer)

      # The list of the comments has the place as text.
      assert has_element?(view, "#work-item-review-c1 .q-fb-spot", "AC-3")
      refute has_element?(view, "#work-item-review-c1 .q-fb-spot a")

      # A comment on the whole output has no line for its place.
      view = open!(conn, scope, work_item, shape <> "?reply=c2")
      assert has_element?(view, "#{card} .q-rc-by", "You, on acceptance criteria version 1")
      refute has_element?(view, "#{card} .q-fb-spot")

      # A version without the criterion leaves its row out of the tab.
      view = open!(conn, scope, work_item, shape)
      send_feedback(view, %{"comment" => "Leave the price out."})
      confirm_spend(view)
      round!(work_item, fn run -> criteria!(run, [first, second]) end)
      view = open!(conn, scope, work_item, shape <> "?reply=c1")
      assert has_element?(view, "#{card} .q-fb-spot", "AC-3")
      refute has_element?(view, "#{card} .q-fb-spot a")
    end

    test "links to the criterion on Shape's tab after Build's run wrote the criteria", %{
      conn: conn,
      scope: scope
    } do
      shape!(scope, "members", ["acceptance-criteria"])
      [first, second, third] = criteria_document()["criteria"]
      work_item = shape_gate!(scope, fn run, _ -> criteria!(run, [first, second, third]) end)
      shape = "/stages/#{@shape}"
      criteria = version(work_item, "acceptance-criteria")

      {:ok, _draft} =
        WorkItems.Feedback.add(
          scope,
          work_item,
          %{text: "Name it.", version: criteria, spot: %{"criterion" => "ac-3"}},
          expect_stage: @shape
        )

      view = open!(conn, scope, work_item, shape)
      send_feedback(view)
      confirm_spend(view)
      work_item = round!(work_item)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      newer = %{third | "text" => "The basket shows the price after the gift card."}
      live_stage_run!(work_item)
      work_item = round!(work_item, fn run -> criteria!(run, [first, second, newer]) end)
      assert %WorkItem{stage_id: @build} = work_item
      {:ok, _at_shape} = Stages.move(scope, work_item, @shape, nil, expect_stage: @build)
      round!(work_item)

      row = "#work-item-tab-output-acceptance-criteria-parts-ac-3"
      open = shape <> "?open=acceptance-criteria"
      view = open!(conn, scope, work_item, open)
      assert has_element?(view, row)

      view = open!(conn, scope, work_item, shape <> "?reply=c1")
      place = "#work-item-review-page-comment .q-fb-spot"
      assert has_element?(view, ~s|#{place} a[href="#{page(scope, work_item, open <> row)}"]|)
    end
  end

  describe "a person who may not comment" do
    test "has no comment button, no field and no Send", %{conn: conn, scope: scope} do
      listed = member_fixture(scope, :member)
      shape!(scope, %{"members" => [listed.user.id]})
      work_item = explore_gate!(scope)
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
      work_item = round!(work_item)

      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert has_element?(view, "#work-item-tab-output-spec", "It has 16 digits.")
      refute has_element?(view, "[phx-click=feedback_open]")
      refute has_element?(view, "#work-item-tab-output-spec[data-version]")
      refute has_element?(view, "#work-item-feedback-stage textarea")
      refute has_element?(view, @send)

      # A forged event opens no field.
      render_hook(view, "feedback_open", %{
        "kind" => "output",
        "version" => version(work_item, "spec")
      })

      refute has_element?(view, "#{@new}-text")

      approver =
        open!(log_in_user(build_conn(), listed.user), scope, work_item, "/stages/#{@shape}")

      assert has_element?(approver, @send)
    end
  end

  describe "Approve while questions wait" do
    @approve "#work-item-stage-gate-approve-go"
    @proposal "#work-item-step-go"
    @questions "#work-item-tab-questions-open-form"

    # A work item whose run at Shape wrote the spec, asked two questions with a recommended
    # option each, and passed: Shape waits for answers. Build runs a workflow.
    defp asked_at_shape!(scope) do
      document =
        update_stage(
          Processes.current(scope.workspace).document,
          @build,
          &Map.put(&1, "sequence", [%{"workflow" => "shape-a-ticket"}])
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      work_item =
        shape_gate!(scope, fn run, _work_item ->
          registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)
          push_output!(run, registered, two_questions())
        end)

      assert %WorkItem{stage_id: @shape, stage_state: :waiting_answers} = work_item
      work_item
    end

    defp two_questions do
      questions_result(
        for {text, recommended} <- [{"Which cards?", "Both"}, {"Which shops?", "All shops"}] do
          %{
            "question" => text,
            "options" => [
              %{"title" => recommended, "explanation" => "It fits.", "recommended" => true},
              %{"title" => "Neither", "explanation" => "It waits."}
            ]
          }
        end
      )
    end

    # The same at Explore, whose run wrote the proposal and left a finding that does not
    # block; its gate offers `tracks`.
    defp asked_at_explore!(scope, tracks \\ []) do
      if tracks != [] do
        declared = for id <- tracks, do: %{"id" => id, "name" => String.capitalize(id)}

        document =
          Processes.current(scope.workspace).document
          |> Map.put("tracks", declared)
          |> update_stage(@explore, &put_in(&1, ["gate", "tracks"], tracks))

        {:ok, _version} = Processes.save(scope, scope.workspace, document)
      end

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_output!(run, registered, understood_result())
          push_output!(run, registered, two_questions())
          blocking_finding!(run, "The total is wrong")
          Repo.update_all(Apiary.Findings.Finding, set: [severity: "non-blocking"])

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload_of(run),
              "verdict",
              %{"verdict" => "passed"},
              stage_id: run.stage_id
            )
        end)
        |> reload()

      assert %WorkItem{stage_id: @explore, stage_state: :waiting_answers} = work_item
      work_item
    end

    defp pick!(view, picks) do
      answers =
        for {id, option} <- picks, into: %{}, do: {id, %{"option" => option, "note" => ""}}

      view |> element(@questions) |> render_change(%{"answers" => answers})
    end

    defp approve!(view), do: view |> element("#work-item-stage-gate-approve") |> render_submit()

    test "takes the place of Send once every recommended option is picked, and starts Build",
         %{conn: conn, scope: scope} do
      work_item = asked_at_shape!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert has_element?(view, "#{@approve}[disabled]", "Approve")
      assert has_element?(view, "#{@send}[disabled]", "Send")

      # A click that outruns the button's change does nothing.
      approve!(view)
      refute has_element?(view, "#spend-dialog")

      pick!(view, %{"q1" => "1"})
      assert has_element?(view, "#{@approve}[disabled]")
      assert has_element?(view, "#{@send}.btn-primary", "Send 1 answer")

      pick!(view, %{"q1" => "1", "q2" => "1"})
      assert has_element?(view, "#{@approve}.btn-primary:not([disabled])", "Approve")
      refute has_element?(view, @send)

      approve!(view)
      assert has_element?(view, "#spend-dialog-title", "Approve this stage?")
      assert has_element?(view, "#spend-dialog", "Starts Build on")
      assert runs(work_item) == before
      confirm_spend(view)

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)
      assert runs(work_item) == before + 1
      refute has_element?(view, @approve)
    end

    test "at Explore, approves the proposal and starts Shape", %{conn: conn, scope: scope} do
      work_item = asked_at_explore!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/explore")
      form = "#work-item-explore-questions-open-form"
      picks = &%{"answers" => %{"q1" => %{"option" => "1"}, "q2" => %{"option" => &1}}}

      assert has_element?(view, "#{@proposal}[disabled]", "Approve")
      assert has_element?(view, "#{@send}[disabled]", "Send")
      unfixed = "#work-item-look-unfixed-list-0-0"
      assert has_element?(view, unfixed, "The total is wrong")

      # Another option: Send, and a click of Approve does nothing.
      view |> element(form) |> render_change(picks.("2"))
      assert has_element?(view, "#{@proposal}[disabled]")
      assert has_element?(view, unfixed)
      assert has_element?(view, "#{@send}.btn-primary", "Send 2 answers")
      render_click(view, "confirm", %{"number" => "#{work_item.number}"})
      refute has_element?(view, "#spend-dialog")

      view |> element(form) |> render_change(picks.("1"))
      assert has_element?(view, "#{@proposal}.btn-primary:not([disabled])", "Approve")
      assert has_element?(view, unfixed)
      refute has_element?(view, @send)

      view |> element(@proposal) |> render_click()
      assert has_element?(view, "#spend-dialog-title", "Approve the proposal?")
      assert has_element?(view, "#spend-dialog", "Starts Shape on")
      confirm_spend(view)

      assert %WorkItem{stage_id: @shape, stage_state: :running} = reload(work_item)
      assert runs(work_item) == before + 1
      refute has_element?(view, @proposal)
    end

    test "at Explore, takes the track that the reader picks, as with no question", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_explore!(scope, ["standard", "small"])
      view = open!(conn, scope, work_item, "/questions")
      refute has_element?(view, "#work-item-step-line")

      view
      |> element("#work-item-questions-open-form")
      |> render_change(%{"answers" => %{"q1" => %{"option" => "1"}, "q2" => %{"option" => "1"}}})

      # The tracks are on Explore's tab, so Approve waits for a pick there.
      assert has_element?(view, "#{@proposal}[disabled]")
      assert has_element?(view, "#work-item-step-line", "Pick a track and approve the proposal.")
      render_click(view, "confirm", %{"number" => "#{work_item.number}"})
      refute has_element?(view, "#spend-dialog")

      render_patch(view, page(scope, work_item, "/explore"))
      assert has_element?(view, "#{@proposal}:not([disabled])")

      view
      |> element("#work-item-feedback-stage")
      |> render_change(%{"_target" => ["track"], "track" => "small"})

      view |> element(@proposal) |> render_click()
      confirm_spend(view)

      assert %WorkItem{stage_id: @shape} = reload(work_item)

      assert [%GateDecision{stage_id: @explore, track: "small"}] =
               Repo.all(from d in GateDecision, where: d.work_item_id == ^work_item.id)
    end

    test "is off beside Send with another option, a note or a comment", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_shape!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")

      send_shown = fn words ->
        assert has_element?(view, "#{@approve}[disabled]")
        assert has_element?(view, "#{@send}.btn-primary", words)
        refute has_element?(view, "#{@column}-unread")
        approve!(view)
        refute has_element?(view, "#spend-dialog")
      end

      pick!(view, %{"q1" => "1", "q2" => "2"})
      send_shown.("Send 2 answers")

      view
      |> element(@questions)
      |> render_change(%{
        "answers" => %{
          "q1" => %{"option" => "1", "note" => ""},
          "q2" => %{"option" => "1", "note" => "The new ones too."}
        }
      })

      send_shown.("Send 2 answers")

      # A comment typed and not added, then added, then deleted.
      pick!(view, %{"q1" => "1", "q2" => "1"})
      type!(view, "Keep the coupon field.")
      send_shown.("Send 2 answers and 1 comment")
      view |> element("#work-item-feedback-stage") |> render_submit(%{"comment" => "Go on."})
      send_shown.("Send 2 answers and 1 comment")

      [%{public_id: id}] = WorkItems.Feedback.list(scope, work_item)
      render_click(view, "feedback_delete", %{"id" => id})
      assert has_element?(view, "#{@approve}:not([disabled])")
      refute has_element?(view, @send)
    end

    test "a member who may not approve has Send alone, and a round runs", %{scope: scope} do
      member = member_fixture(scope, :member)
      shape!(scope, %{"members" => [scope.user.id]})
      work_item = asked_at_shape!(scope)

      view =
        open!(log_in_user(build_conn(), member.user), scope, work_item, "/stages/#{@shape}")

      pick!(view, %{"q1" => "1", "q2" => "1"})
      refute has_element?(view, @approve)
      assert has_element?(view, "#{@send}.btn-primary", "Send 2 answers")
      view |> element(@send) |> render_click()
      confirm_spend(view)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = reload(work_item)
    end

    test "a click after another member answered is refused, and nothing is approved", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_shape!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      pick!(view, %{"q1" => "1", "q2" => "1"})
      approve!(view)

      attempt = newest_run(work_item).attempt
      {:ok, _} = WorkItems.answer(scope, work_item, attempt, %{"1" => "Neither", "2" => "None"})

      before = runs(work_item)
      confirm_spend(view)

      assert has_element?(
               view,
               "#work-item-stage",
               "Check the stage and act again. Shape changed before your click."
             )

      assert runs(work_item) == before
      assert %WorkItem{stage_id: @shape, stage_state: :running} = reload(work_item)
    end
  end

  describe "Send" do
    test "at Shape's gate: every comment in one version, with its place, and one run",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")

      send_feedback(view, %{"comment" => "Keep the coupon field."})
      assert has_element?(view, "#spend-dialog-title", "Send 2 comments?")
      refute has_element?(view, "#spend-dialog-note")
      confirm_spend(view)

      assert runs(work_item) == before + 1
      assert WorkItems.Feedback.list(scope, work_item) == []

      # A second click finds nothing to send.
      render_click(view, "send", %{"number" => "#{work_item.number}", "seen" => @shape})
      assert runs(work_item) == before + 1

      assert [%GateDecision{note: nil}] =
               Repo.all(
                 from d in GateDecision,
                   where: d.work_item_id == ^work_item.id and d.kind == :request_changes
               )

      {_version, document} = Apiary.Explore.ReviewComments.newest(reload(work_item))

      assert [
               {"Some have 19.", %{"quote" => "It has 16 digits."}},
               {"Keep the coupon field.", on}
             ] =
               for(c <- Apiary.Explore.ReviewComments.entries(document), do: {c["text"], c["on"]})

      refute Map.has_key?(on, "quote")
    end

    # What the page shows after a Send of `texts` at Shape's gate, while the run waits, then
    # while it runs, each for the member who sent them, then for another: the heading and the
    # line of the run, and the line on the first comment.
    defp sent!(conn, scope, texts) do
      work_item = shape_gate!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")

      for text <- texts,
          do: on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", text)

      send_feedback(view)
      confirm_spend(view)
      assert runs(work_item) == before + 1

      %{user: member} = member_fixture(scope, :member)
      conns = [conn, log_in_user(build_conn(), member)]
      queued = Enum.map(conns, &run_lines(&1, scope, work_item))

      live_stage_run!(work_item)
      queued ++ Enum.map(conns, &run_lines(&1, scope, work_item))
    end

    defp run_lines(conn, scope, work_item) do
      view = open!(conn, scope, work_item, "/stages/#{@shape}")

      # A request for changes with no text is no note, and the run reads the comments.
      refute has_element?(view, "#work-item-notes")
      refute has_element?(view, "#{@column}-unread")

      {line(view, "#work-item-tab-wait-h"), line(view, "#work-item-tab-wait p:last-child"),
       line(view, "#work-item-review-c1-reading")}
    end

    defp line(view, selector) do
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query(selector)
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    for {texts, words} <- [
          {["Some have 19."], "comment"},
          {["Some have 19.", "Name the shops."], "comments"}
        ],
        {process, name, queued, running} <- [
          {false, "Shape", "Shape is queued again", "Shape is running again"},
          {true, "Analyze feedback", "Analyze feedback is queued", "Analyze feedback is running"}
        ] do
      test "the page names #{name}, queued and running, with the #{words}",
           %{conn: conn, scope: scope} do
        if unquote(process), do: feedback_process!(scope)

        assert sent!(conn, scope, unquote(texts)) ==
                 for(
                   whose <- ["your", "the"],
                   do:
                     {"#{unquote(queued)}, with #{whose} #{unquote(words)}.",
                      "#{unquote(name)} starts when a machine is free. The agent reads the ticket, " <>
                        "the newest outputs and #{whose} #{unquote(words)}.",
                      "The next #{unquote(name)} run reads this comment."}
                 ) ++
                   for(
                     whose <- ["your", "the"],
                     do:
                       {"#{unquote(running)}, with #{whose} #{unquote(words)}.",
                        "The agent reads the ticket, the newest outputs and #{whose} " <>
                          "#{unquote(words)}, then writes the next versions.",
                        "The agent is reading this comment."}
                   )
      end
    end

    test "the page names a process that runs without comments", %{conn: conn, scope: scope} do
      feedback_process!(scope)
      work_item = shape_gate!(scope)

      {:ok, _run} =
        Repo.transact(fn -> Stages.queue_fact_run(work_item, start_id("triage")) end)

      assert {"Analyze feedback is queued.",
              "Analyze feedback starts when a machine is free. The agent reads the ticket and the stage's inputs.",
              ""} = run_lines(conn, scope, work_item)
    end

    # Analyze feedback, a process that starts on the comments of a gate.
    defp feedback_process!(scope) do
      starts_fixture(scope.workspace, [
        %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      ])

      :ok =
        Processes.record_declared(scope.workspace, %{
          "shape-a-ticket" => %{access: :read},
          "triage-review" => %{access: :read, name: "Analyze feedback"}
        })
    end

    test "Approve says how many comments it leaves unread again once their run is cancelled",
         %{conn: conn, scope: scope} do
      feedback_process!(scope)
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      assert has_element?(view, "#{@column}-unread", "Approve leaves 1 comment unread.")
      send_feedback(view)
      confirm_spend(view)

      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      refute has_element?(view, "#{@column}-unread")

      Repo.update!(
        Ecto.Changeset.change(newest_run(work_item), state: :ended, end_cause: :released)
      )

      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      assert has_element?(view, "#{@column}-unread", "Approve leaves 1 comment unread.")
    end

    test "at Explore's gate: the comments on the proposal and the next run", %{
      conn: conn,
      scope: scope
    } do
      work_item = explore_gate!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/explore")

      view |> element("[phx-click=feedback_open]") |> render_click()
      view |> form(@new, %{"text" => "Name the shops."}) |> render_submit()
      assert comments(view) == [["1", "Proposal", "Name the shops."]]
      send_feedback(view)
      confirm_spend(view)

      assert runs(work_item) == before + 1
      assert reload(work_item).stage_id == @explore

      view = open!(conn, scope, work_item, "/thread")
      assert has_element?(view, "#work-item-thread", "You wrote a comment on the proposal")
      assert has_element?(view, "#work-item-thread", "Name the shops.")
    end

    test "with questions open: the answers and the comments in one run, one entry in the Thread",
         %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result()) |> reload()
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/explore")
      assert has_element?(view, "#{@column}-questions-h", "Questions")
      assert has_element?(view, "#{@column}-answered", "0 of 2 answered")

      send_feedback(
        view,
        %{"answers" => %{"q1" => %{"note" => "Both."}}, "comment" => "Keep the coupon field."},
        "#work-item-explore-questions-open-form"
      )

      assert has_element?(view, "#{@column}-answered", "1 of 2 answered")
      assert has_element?(view, "#spend-dialog-title", "Send 1 answer and 1 comment?")
      confirm_spend(view)
      assert runs(work_item) == before + 1

      thread = open!(conn, scope, work_item, "/thread")

      assert has_element?(
               thread,
               "#work-item-thread",
               "You answered 1 question and wrote a comment"
             )

      assert has_element?(thread, "#work-item-thread", "Keep the coupon field.")
    end

    test "the Thread has every comment of a Send, with its place", %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      send_feedback(view, %{"comment" => "Keep the coupon field."})
      confirm_spend(view)

      thread = open!(conn, scope, work_item, "/thread")
      assert has_element?(thread, "#work-item-thread", "You wrote 2 comments")
      assert has_element?(thread, "#work-item-thread .q-fb-spot", "“It has 16 digits.”")
      assert has_element?(thread, "#work-item-thread", "Some have 19.")
      assert has_element?(thread, "#work-item-thread", "Keep the coupon field.")
    end

    test "asks for a text that the last read of the page could not send",
         %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result()) |> reload()
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/explore")
      questions = element(view, "#work-item-explore-questions-open-form")

      for note <- ["", "Both shops."] do
        render_change(questions, %{"answers" => %{"q1" => %{"option" => "own", "note" => note}}})
      end

      view |> element(@send) |> render_click()
      assert has_element?(view, "#spend-dialog-title", "Send 1 answer?")
      assert runs(work_item) == before

      work_item = shape_gate!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      type!(view, String.duplicate("a", 5000))
      type!(view, "Shorter.")
      view |> element(@send) |> render_click()
      assert has_element?(view, "#spend-dialog-title", "Send 1 comment?")
      assert runs(work_item) == before
    end

    test "sends what is typed in Change and not saved, and ignores an empty form",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      spec = version(work_item, "spec")
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, spec, "It has 16 digits.", "Some have 19.")
      on_sentence!(view, spec, "The checkout takes a gift card.", "Which one?")
      type!(view, "Keep the coupon field.")
      view |> element("#work-item-feedback-stage") |> render_submit(%{"comment" => "Go on."})
      [first, second, third] = WorkItems.Feedback.list(scope, work_item)

      changing!(view, first, "Take 19 too.")
      changing!(view, second, "Which card?")
      changing!(view, third, " ")
      typing!(view, " ")
      assert has_element?(view, @send, "Send 3 comments")

      send_feedback(view)
      assert has_element?(view, "#spend-dialog-title", "Send 3 comments?")
      confirm_spend(view)

      assert sent(work_item) == [
               {"Take 19 too.", "It has 16 digits."},
               {"Which card?", "The checkout takes a gift card."},
               {"Go on.", nil}
             ]

      refute has_element?(view, "form[phx-submit=feedback_save]")
      refute has_element?(view, "#{@new}-text")
    end

    test "sends the new comment being written, beside one in the list and as the only one",
         %{conn: conn, scope: scope} do
      for listed <- [["Some have 19."], []] do
        work_item = shape_gate!(scope)
        spec = version(work_item, "spec")
        view = open!(conn, scope, work_item, "/stages/#{@shape}")
        for text <- listed, do: on_sentence!(view, spec, "It has 16 digits.", text)

        words = if listed == [], do: "Send 1 comment", else: "Send 2 comments"
        typing!(view, "Which card?")
        assert has_element?(view, "#{@send}:not([disabled])", words)
        send_feedback(view)
        assert has_element?(view, "#spend-dialog-title", "#{words}?")
        confirm_spend(view)

        assert sent(work_item) ==
                 for(text <- listed, do: {text, "It has 16 digits."}) ++ [{"Which card?", "spec"}]

        refute has_element?(view, "#{@new}-text")
      end
    end

    test "with a typed text that is too long says so in its form, and sends nothing",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      before = runs(work_item)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")
      [draft] = WorkItems.Feedback.list(scope, work_item)
      form = "#{@column}-#{draft.public_id}-form"
      long = String.duplicate("a", 4001)
      too_long = "Shorten the comment to 4,000 characters or fewer."

      changing!(view, draft, "Take 19 too.")
      typing!(view, long)
      send_feedback(view)
      assert has_element?(view, "#{@new}-error", too_long)
      assert has_element?(view, "#{@new}-text", long)
      assert has_element?(view, "#{form}-text", "Take 19 too.")
      refute has_element?(view, "#work-item-feedback-error")

      # Its form is on the tab it was opened on.
      render_patch(view, page(scope, work_item, "/explore"))
      send_feedback(view)
      assert has_element?(view, "#work-item-feedback-error", too_long)

      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      changing!(view, draft, long)
      typing!(view, "Which card?")
      send_feedback(view)
      assert has_element?(view, "#{form}-error", too_long)
      assert has_element?(view, "#{@new}-text", "Which card?")
      assert sent(work_item) == []
      assert runs(work_item) == before
      assert [%{text: "Some have 19."}] = WorkItems.Feedback.list(scope, work_item)

      view |> element(form) |> render_change(%{"text" => "Take 19 too."})
      send_feedback(view)
      confirm_spend(view)

      assert sent(work_item) == [{"Take 19 too.", "It has 16 digits."}, {"Which card?", "spec"}]
    end

    test "counts no text typed for a stage that the work item has left",
         %{conn: conn, scope: scope} do
      work_item = shape_gate!(scope)
      view = open!(conn, scope, work_item, "/stages/#{@shape}")
      typing!(view, "Which card?")
      assert has_element?(view, @send, "Send 1 comment")

      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      refute render(view) =~ "Send 1 comment"
    end

    test "counts a comment that a person's reply opened again", %{conn: conn, scope: scope} do
      work_item = explore_gate!(scope)
      {:ok, _} = WorkItems.review_comment(scope, work_item, 1, "Name the shops.")
      {:ok, _} = WorkItems.send_review_comments(scope, work_item, 1)

      # The run answers the comment, which closes it.
      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, registered ->
          reply_as_run!(run, registered)
          push_result!(run, registered, understood_result())
        end)
        |> reload()

      view = open!(conn, scope, work_item, "/explore")
      assert has_element?(view, "#{@send}[disabled]", "Send")

      {:ok, _} = WorkItems.reply(scope, work_item, 2, "c1", "Only the two in town.")
      view = open!(conn, scope, work_item, "/explore")
      assert has_element?(view, "#{@send}:not([disabled])", "Send 1 comment")
    end
  end

  test "a stage that stopped has no comment button, no field and no Send",
       %{conn: conn, scope: scope} do
    work_item = shape_gate!(scope)
    view = open!(conn, scope, work_item, "/stages/#{@shape}")
    on_sentence!(view, version(work_item, "spec"), "It has 16 digits.", "Some have 19.")

    place_row!(work_item.id, stage_state: :escalated)
    view = open!(conn, scope, work_item, "/stages/#{@shape}")
    refute has_element?(view, "[phx-click=feedback_open]")
    refute has_element?(view, @send)
    assert render(view) =~ "Some have 19."
  end
end

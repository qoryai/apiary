defmodule ApiaryWeb.StagesLiveTest do
  @moduledoc """
  Workspace settings › Workflows (`ApiaryWeb.StagesLive.Index`), the sidebar's Workflows entry
  and the Harness page's link to it: not found while the feature `workflow_model` is off;
  the canvas, the editor, with the inspector of the selected stage; adding a stage at a
  place ("+"), renaming, moving and removing it; a stage's sequence, loop, inputs, outputs
  and gate; the placement check; a save, a trial and the history; a member's page, with
  the same canvas and the editor's inspector, every field disabled; the tabs Stages and Details, with one draft;
  the harness's workflows, read again from the workspace's harness choice against stub
  adapters (`Req.Test`); and a workflow's dropdown, with its check or cross.

  Not async: each test sets the instance's features, which are the whole node's.
  """
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.HarnessReadsFixtures
  import Apiary.MachineTypesFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Processes
  alias Apiary.Repo
  alias Apiary.TimeLimits
  alias ApiaryWeb.StagesLive.{Draft, Editor, Inspector, Words}

  @moduletag with_features: Apiary.Features.all()

  @harness_process "modules/software-factory/process.yaml"

  setup :register_and_log_in_user

  setup %{scope: scope} do
    %{path: workspace_path(scope, "/settings/workflows")}
  end

  # The adapter calls the stub adapters received (`Apiary.HarnessReadsFixtures`).
  defp calls do
    receive do
      {:harness_call, path, call} -> [{path, call} | calls()]
    after
      0 -> []
    end
  end

  # The id of the default process's stage `name`.
  defp id_of(name),
    do: Enum.find(Processes.default_document("software")["stages"], &(&1["name"] == name))["id"]

  defp card(view, name), do: Enum.find(canvas_view(view)["stages"], &(&1["name"] == name))

  # The steps of a card with one lane and no heading: a stage before any gate offers tracks.
  defp steps(view, name) do
    [%{"tracks" => nil, "sequence" => steps}] = card(view, name)["lanes"]
    steps
  end

  # The status of a request the feature's gate answers, as a response or as an error.
  defp status(conn, path) do
    get(conn, path).status
  rescue
    _error -> elem(assert_error_sent(:not_found, fn -> get(conn, path) end), 0)
  end

  # The stages' names and ids, in the order the canvas draws them.
  defp names(view), do: Enum.map(canvas_view(view)["stages"], & &1["name"])
  defp ids(view), do: Enum.map(canvas_view(view)["stages"], & &1["id"])

  # A click or Enter on the card `name` on the canvas.
  defp select(view, name), do: render_hook(view, "select", %{"id" => card(view, name)["id"]})

  # Sends the stage form with `stage` merged into its values. `form/3` takes only a name the
  # workflow dropdown offers; the values of `stage` go unchecked, as any request may send.
  defp change_stage(view, stage),
    do: view |> form("#stage-form") |> render_change(%{"stage" => stage})

  # The number field `field` shows no error and sends its change at blur, and Save, with
  # nothing changed, is one of the buttons the browser enables while a person types in it.
  defp assert_draft_number(view, field) do
    assert has_element?(
             view,
             "#{field}[data-draft-number][phx-debounce='blur']:not([aria-invalid])"
           )

    assert has_element?(view, "#stages-save[data-draft='false'][disabled]")
  end

  # The options of the select `id`, in order: each value, and whether it is selected.
  defp workflow_options(view, id) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("select##{id} option")
    |> Enum.map(&{hd(LazyHTML.attribute(&1, "value")), LazyHTML.attribute(&1, "selected") != []})
  end

  defp canvas_view(view), do: canvas_data(view, "data-view")

  # The Details tab, and back to the Stages tab: a patch, so the draft stays.
  defp details(view, path), do: render_patch(view, path <> "?tab=details")
  defp stages_tab(view, path), do: render_patch(view, path)

  defp canvas_data(view, attribute) do
    [json] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#stages-canvas")
      |> LazyHTML.attribute(attribute)

    Jason.decode!(json)
  end

  # The ids of the elements `selector` matches.
  defp panel_ids(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("id")
  end

  # Each field of the stage panel by its id, with its value: a select's chosen option, a
  # box's or a radio's value and check, a text area's text, another field's value.
  defp panel_values(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(
      "#stage-panel input:not([type=hidden]), #stage-panel select, #stage-panel textarea"
    )
    |> Enum.map(fn node ->
      value =
        case {LazyHTML.tag(node), LazyHTML.attribute(node, "type")} do
          {["select"], _type} ->
            node |> LazyHTML.query("option[selected]") |> LazyHTML.attribute("value")

          {["textarea"], _type} ->
            LazyHTML.text(node)

          {_tag, [type]} when type in ["checkbox", "radio"] ->
            {LazyHTML.attribute(node, "value"), LazyHTML.attribute(node, "checked") != []}

          _other ->
            LazyHTML.attribute(node, "value")
        end

      {LazyHTML.attribute(node, "id"), value}
    end)
  end

  # The fields and buttons of the stage panel that a person could use: each one that is
  # not hidden and not disabled, by its tag and id.
  defp usable_controls(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(
      "#stage-panel input:not([type=hidden]):not([disabled]), " <>
        "#stage-panel select:not([disabled]), #stage-panel textarea:not([disabled]), " <>
        "#stage-panel button:not([disabled])"
    )
    |> Enum.map(&{LazyHTML.tag(&1), LazyHTML.attribute(&1, "id")})
  end

  describe "the feature" do
    @tag with_features: Apiary.Features.all() -- [:workflow_model]
    test "off: Workflows is not found, and the Harness page keeps its workflow choice", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      assert status(conn, path) == 404

      {:ok, view, _html} = live(conn, workspace_path(scope, "/settings/harness"))
      assert has_element?(view, "#workflow-form")
      refute has_element?(view, "#workflow-stages")
    end

    test "on: the Harness page keeps the harness, drops the workflow choice and links to Workflows",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, workspace_path(scope, "/settings/harness"))
      assert has_element?(view, "#workflow-harness")
      refute has_element?(view, "#workflow-form")
      refute has_element?(view, "#workflow-what")
      assert has_element?(view, ~s(#workflow-stages-link[href="#{path}"]))
    end
  end

  describe "an owner" do
    test "sees the software type's five stages on the canvas, the inspector and the harness",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      # The Qory harness's names, recorded when the page opens.
      render_async(view)

      assert has_element?(view, "#settings-section-title", "Workflows")

      assert has_element?(
               view,
               ~s(#settings-tab-workflows[href="#{path}"][aria-current="page"]),
               "Workflows"
             )

      assert has_element?(view, "#settings-tab-harness", "Harness")
      refute has_element?(view, "#settings-tab-workflow")
      assert names(view) == ~w(Explore Shape Build Verify Release)

      # No list and no form beside the canvas: the canvas is the editor.
      refute has_element?(view, "#stages-list")
      assert has_element?(view, "#stages-editor #stages-canvas")
      assert has_element?(view, "#stages-editor #stage-panel")

      # Stages opens first, at the page's address; the other settings are on Details.
      assert has_element?(view, ~s(#stages-tabs-stages[href="#{path}"][aria-current="page"]))
      assert has_element?(view, ~s(#stages-tabs-details[href="#{path}?tab=details"]))
      refute has_element?(view, "#stages-harness")
      refute has_element?(view, "#stages-history")

      details(view, path)
      assert has_element?(view, ~s(#stages-tabs-details[aria-current="page"]))
      refute has_element?(view, "#stages-canvas")

      assert has_element?(
               view,
               "#stages-details > p:first-child",
               "Every work item of #{scope.workspace.name} goes through these stages, in order."
             )

      assert has_element?(view, "#stages-harness", "Harness: Qory harness, stack software")

      assert has_element?(
               view,
               ~s(#stages-harness-open[href="#{workspace_path(scope, "/settings/harness")}"]),
               "Open Harness"
             )

      # The commit version 1 was copied from.
      assert has_element?(
               view,
               "#stages-harness",
               "commit #{String.slice(Apiary.QoryHarnessFixture.commit(), 0, 7)}"
             )

      assert has_element?(view, "#stages-version", "Editing version 1, current.")
      assert has_element?(view, "#stages-check-clear")
      assert has_element?(view, "#stages-version-1", "The first version.")

      stages_tab(view, path)

      assert has_element?(
               view,
               ~s(#stages-canvas[phx-update="ignore"][data-script="/assets/js/canvas.js"])
             )

      canvas = canvas_view(view)
      assert canvas["editable"]
      assert canvas["selected"] == id_of("Explore")
      assert canvas["first"] == "Add a stage before Explore"

      # The canvas scrolls to cards out of view: no "more" control. Its buttons: the zoom,
      # Focus and Full screen.
      words = canvas_data(view, "data-words")
      refute Enum.any?(~w(left right left_label right_label fit), &Map.has_key?(words, &1))
      assert words["focus"] == "Focus"
      assert words["full_screen"] == "Full screen"

      assert words["node"] ==
               "Press Enter to open the stage beside the canvas. Move it with the up and down arrow keys."

      assert [explore | _] = canvas["stages"]

      assert explore == %{
               "id" => id_of("Explore"),
               "name" => "Explore",
               "description" => nil,
               "label" => "Explore. explore-a-ticket. Gate: a member approves",
               "lanes" => [
                 %{"tracks" => nil, "sequence" => [%{"workflow" => "explore-a-ticket"}]}
               ],
               "gate" => "Gate: a member approves",
               "add" => "Add a stage after Explore",
               "alerts" => [],
               "marks" => %{
                 "explore-a-ticket" => %{
                   "listed" => true,
                   "label" => "explore-a-ticket: a stage can run it"
                 }
               }
             }

      assert has_element?(view, "#stage-panel-title", "Edit Explore")
      assert has_element?(view, "#stages-version", "Editing version 1, current.")
    end

    test "a switch of tabs keeps the draft, and Save is on both tabs", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      view |> form("#stage-form", stage: %{name: "Discover"}) |> render_change()

      details(view, path)
      assert has_element?(view, "#stages-dirty", "Unsaved changes")
      assert has_element?(view, "#stages-save:not([disabled])")
      view |> form("#stages-process-form", process: %{machine: "large"}) |> render_change()

      stages_tab(view, path)
      assert hd(names(view)) == "Discover"
      view |> element("#stages-save") |> render_click()

      saved = Processes.current(scope.workspace)
      assert saved.document["machine"] == "large"
      assert [%{"name" => "Discover"} | _rest] = Processes.stages(saved)
    end

    test "adds a stage with a new id at a +, renames, moves and removes it", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)

      # The + before the first card.
      render_hook(view, "add_stage", %{"at" => "0"})
      assert names(view) == ["New stage", "Explore", "Shape", "Build", "Verify", "Release"]
      assert canvas_view(view)["first"] == "Add a stage before New stage"
      assert has_element?(view, "#stage-panel-title", "Edit New stage")
      view |> element("#stage-remove") |> render_click()

      # The + between Explore and Shape.
      render_hook(view, "add_stage", %{"at" => "1"})
      assert names(view) == ["Explore", "New stage", "Shape", "Build", "Verify", "Release"]
      assert has_element?(view, "#stage-panel-title", "Edit New stage")
      view |> element("#stage-remove") |> render_click()

      # The + after the last card.
      render_hook(view, "add_stage", %{"at" => "5"})
      assert names(view) == ["Explore", "Shape", "Build", "Verify", "Release", "New stage"]
      id = List.last(ids(view))
      assert id =~ ~r/^st_[0-9a-hjkmnp-tv-z]{10}$/
      assert has_element?(view, "#stage-panel-title", "Edit New stage")
      assert has_element?(view, "#stages-dirty")

      view |> form("#stage-form", stage: %{name: "Demo"}) |> render_change()
      assert List.last(names(view)) == "Demo"
      assert List.last(ids(view)) == id

      # The left arrow key on the card.
      render_hook(view, "move", %{"id" => id, "by" => "-1"})
      assert names(view) == ~w(Explore Shape Build Verify Demo Release)

      render_hook(view, "reorder", %{"ids" => [id | List.delete(ids(view), id)]})
      assert names(view) == ~w(Demo Explore Shape Build Verify Release)

      # An order that is not the same stages changes nothing.
      render_hook(view, "reorder", %{"ids" => [id_of("Explore")]})
      assert names(view) == ~w(Demo Explore Shape Build Verify Release)

      view |> element(~s(#stage-remove[aria-label="Remove Demo"])) |> render_click()
      assert names(view) == ~w(Explore Shape Build Verify Release)
      refute has_element?(view, "#stages-dirty")
    end

    test "the entries under Sequence, Inputs and Outputs sit in their box's body, apart from its heading",
         %{
           conn: conn,
           path: path
         } do
      {:ok, view, _html} = live(conn, path)

      # Shape has no workflow and no input: "No workflow" and "None" are in the bodies.
      select(view, "Shape")
      assert has_element?(view, "#stage-sequence > div > p", "No workflow")
      assert has_element?(view, "#stage-inputs > div > p", "None")

      # A workflow, a loop, an input and an output are in the bodies too.
      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()
      view |> element("#stage-add-inputs") |> render_click()
      view |> element("#stage-add-outputs") |> render_click()

      assert has_element?(view, "#stage-sequence > div > #stage-entry-0")
      assert has_element?(view, "#stage-sequence > div > #stage-loop-1")
      assert has_element?(view, "#stage-inputs > div > #stage-inputs-0")
      assert has_element?(view, "#stage-outputs > div > #stage-outputs-0")

      # The headings and the Add buttons stay in the box's header, outside the body.
      for key <- ~w(sequence inputs outputs) do
        assert has_element?(view, "#stage-#{key} > header h3")
        refute has_element?(view, "#stage-#{key} > div [id^=stage-add-]")
      end

      assert has_element?(view, "#stage-sequence > header #stage-add-entry")
      assert has_element?(view, "#stage-sequence > header #stage-add-loop")
      assert has_element?(view, "#stage-inputs > header #stage-add-inputs")
      assert has_element?(view, "#stage-outputs > header #stage-add-outputs")
    end

    test "keeps an entry's machine type default, shown as Default (Standard)", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      document =
        put_in(
          Processes.current(scope.workspace).document,
          ["stages", Access.at(0), "sequence", Access.at(0), "machine"],
          "default"
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      selected = "select#stage-entry-0-machine option[value=default][selected]"
      assert has_element?(view, selected, "Default (Standard)")

      assert has_element?(
               view,
               "select#stage-entry-0-machine option[value='']",
               "Workspace default (Standard)"
             )

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "default"}}})
      |> render_change()

      assert has_element?(view, selected, "Default (Standard)")
    end

    test "edits a sequence: a workflow, a loop with its rounds, and a machine type", %{
      conn: conn,
      path: path
    } do
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()

      view
      |> form("#stage-form",
        stage: %{sequence: %{"0" => %{machine: "large"}, "1" => %{rounds: "40"}}}
      )
      |> render_change()

      # The form is novalidate: 40 is refused under the field, and the loop keeps 2.
      assert Enum.at(steps(view, "Build"), 1) == %{
               "loop" => "at most 2 rounds",
               "workflows" => ["explore-a-ticket"]
             }

      assert has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")

      view
      |> form("#stage-form", stage: %{sequence: %{"1" => %{rounds: "10"}}})
      |> render_change()

      assert Enum.at(steps(view, "Build"), 1)["loop"] == "at most 10 rounds"
      refute has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
      assert has_element?(view, "select#stage-entry-0-machine option[value=large][selected]")

      # The machine help text, once, under the default machine type only, on Details.
      hint =
        "Workflows that pick no machine type run on this one. The people who run this Qory Apiary add machine types."

      refute has_element?(view, "#stage-panel", "Workflows that pick no machine type")
      details(view, path)
      assert has_element?(view, "#stages-process-form", hint)
      refute render(view) =~ "It does not choose the machine that runs it."
      stages_tab(view, path)

      view |> element(~s(#stage-loop-1 button[phx-click="remove_loop"])) |> render_click()
      refute has_element?(view, "#stage-loop-1")
      assert has_element?(view, "#stage-entry-1-workflow")
    end

    test "a workflow the harness does not list: the fix for an editor, the fact for a member" do
      waits = "Build waits and starts no run: the harness does not list capture-demo."

      for harness <- [:workspace, :qory_workspace] do
        assert Words.undeclared("Build", "capture-demo", harness, false) == waits
        editor = Words.undeclared("Build", "capture-demo", harness, true)
        assert editor == Words.undeclared("Build", "capture-demo", harness)
        assert editor =~ ~r/[Cc]hoose another workflow for Build/
      end

      # Instance settings: one text for everyone.
      assert Words.undeclared("Build", "capture-demo", :qory, false) ==
               Words.undeclared("Build", "capture-demo", :qory, true)

      refute Words.undeclared("Build", "capture-demo", :qory, false) == waits
    end

    test "the placement check lists a workflow the harness does not declare and an input no earlier stage outputs",
         %{conn: conn, path: path, scope: scope} do
      # A version saved with capture-demo, which the Qory harness does not list.
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          &Draft.add_entry(&1, "capture-demo", nil)
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      # The page records the Qory harness's names when it opens.
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Build")

      undeclared =
        "Choose another workflow for Build. To keep capture-demo, change the harness in Workspace settings › Harness to one that lists it under workflows. The Qory harness does not list capture-demo, so Build waits and starts no run."

      assert has_element?(view, "#stage-panel [data-stage-alert]", undeclared)
      assert undeclared in card(view, "Build")["alerts"]

      details(view, path)
      assert has_element?(view, ~s(#stages-check [data-problem="missing_workflow"]), undeclared)
      stages_tab(view, path)

      # A member, who may not edit, reads what it means and no fix.
      %{user: user} = member_fixture(scope)
      {:ok, member, _html} = live(log_in_user(build_conn(), user), path)
      render_async(member)
      select(member, "Build")
      waits = "Build waits and starts no run: the harness does not list capture-demo."

      assert has_element?(member, "#stage-panel [data-stage-alert]", waits)
      assert card(member, "Build")["alerts"] == [waits]
      details(member, path)
      assert has_element?(member, ~s(#stages-check [data-problem="missing_workflow"]), waits)
      refute render(member) =~ "Choose another workflow"

      # A dropdown of the names the harness lists, then the entry's name, which it lacks.
      assert workflow_options(view, "stage-entry-0-workflow") ==
               [{"explore-a-ticket", false}, {"capture-demo", true}]

      refute has_element?(view, "input#stage-entry-0-workflow")
      refute has_element?(view, "datalist")

      view |> element("#stage-add-inputs") |> render_click()
      details(view, path)

      assert has_element?(
               view,
               ~s(#stages-check [data-problem="input_not_output"]),
               "Build needs acceptance-criteria as an input, and no stage before Build lists it as an output."
             )
    end

    test "the gate: none, any member, or named members", %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)

      assert card(view, "Explore")["gate"] == "Gate: a member approves"

      view
      |> form("#stage-form", stage: %{gate: %{kind: "person", approvers: "named"}})
      |> render_change()

      assert has_element?(view, "#stage-gate-named", scope.user.email)

      view
      |> form("#stage-form",
        stage: %{gate: %{kind: "person", approvers: "named", named: ["", scope.user.id]}}
      )
      |> render_change()

      gate = "Gate: #{ApiaryWeb.People.short(scope.user.email)} approves"
      assert card(view, "Explore")["gate"] == gate
      refute Jason.encode!(canvas_view(view)) =~ scope.user.id

      # Any member and Named members sit under "A person approves", above "No gate".
      gate_html = view |> element("#stage-gate") |> render()

      [person, approvers, none] =
        for marker <- ["stage-gate-kind-0", "stage-gate-approvers", "stage-gate-kind-1"],
            do: :binary.match(gate_html, marker) |> elem(0)

      assert person < approvers and approvers < none

      refute has_element?(view, "#stage-gate-none-line")

      view |> form("#stage-form", stage: %{gate: %{kind: "none"}}) |> render_change()
      assert card(view, "Explore")["gate"] == "No gate"
      refute has_element?(view, "#stage-gate-named")

      # Under No gate, how a gate none approves.
      assert has_element?(
               view,
               "#stage-gate-none-line",
               "Recorded as approved automatically, with the time. At the round limit, a member decides."
             )
    end

    test "the gate of the last stage, which hands over, in the canvas and the panel", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      doc = Processes.default_document("software")
      id = List.last(doc["stages"])["id"]
      doc = Apiary.StagesFixtures.update_stage(doc, id, &Map.put(&1, "hands_over", true))
      {:ok, _version} = Processes.save(scope, scope.workspace, doc)
      {:ok, view, _html} = live(conn, path)

      assert card(view, "Release")["gate"] ==
               "Gate: change requests merged, or a member approves"

      assert card(view, "Explore")["gate"] == "Gate: a member approves"
      assert has_element?(view, "#stage-gate", "A person approves before the work item moves on")
      select(view, "Release")

      assert has_element?(
               view,
               "#stage-gate",
               "The change requests are merged, or a person approves"
             )
    end

    test "a named approver shows by name in the history, never by id", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)

      view
      |> form("#stage-form", stage: %{gate: %{kind: "person", approvers: "named"}})
      |> render_change()

      view
      |> form("#stage-form",
        stage: %{gate: %{kind: "person", approvers: "named", named: ["", scope.user.id]}}
      )
      |> render_change()

      view |> element("#stages-save") |> render_click()
      details(view, path)

      history = view |> element("#stages-history") |> render()

      assert history =~
               "Changed the gate of Explore: #{ApiaryWeb.People.short(scope.user.email)} approves."

      refute history =~ scope.user.id
    end

    test "a type the workspace does not have links to the Artifact types section", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          &Draft.add_artifact(&1, "inputs", "brief")
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path <> "?tab=details")

      assert has_element?(
               view,
               ~s(#stages-check [data-problem="missing_type"] a[href="#{workspace_path(scope, "/settings/artifact-types")}"]),
               "Define it"
             )
    end

    test "a hidden standard type is not offered, and a stage that has it is a missing type",
         %{conn: conn, path: path, scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Explore"),
          &Draft.add_artifact(&1, "outputs", "walkthrough")
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [shown_standard_types: ["mockup"]]
        )

      {:ok, view, _html} = live(conn, path <> "?tab=details")

      assert has_element?(
               view,
               ~s(#stages-check [data-problem="missing_type"]),
               Words.missing_type("Explore", "walkthrough")
             )

      assert has_element?(
               view,
               ~s(#stages-check [data-problem="missing_type"] a[href="#{workspace_path(scope, "/settings/artifact-types")}"]),
               "Switch it on"
             )

      {:ok, view, _html} = live(conn, path)

      assert has_element?(view, ~s(#stage-outputs-0-type option[value="mockup"]))
      assert has_element?(view, ~s(#stage-outputs-0-type option[value="verdict"]))
      refute has_element?(view, ~s(#stage-outputs-0-type option[value="screenshot"]))
    end

    test "a type that Qory Apiary alone writes is offered as an input only", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      view |> element("#stage-add-inputs") |> render_click()
      view |> element("#stage-add-outputs") |> render_click()

      option = ~s(option[value="change-description"])
      assert has_element?(view, "#stage-inputs-0-type #{option}")
      refute has_element?(view, "#stage-outputs #{option}")
    end

    test "a custom type of the workspace is a type the process may name", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _type} =
        Apiary.Artifacts.create_type(scope, scope.workspace, %{
          "name" => "brief",
          "base_view" => "document"
        })

      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          &Draft.add_artifact(&1, "inputs", "brief")
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path <> "?tab=details")

      assert has_element?(view, "#stages-check")
      refute has_element?(view, ~s(#stages-check [data-problem="missing_type"]))
    end

    test "saves a version, with its changes in the history", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)
      render_hook(view, "add_stage", %{"at" => "5"})
      assert has_element?(view, "#stages-dirty.badge-warning", "Unsaved changes")
      select(view, "Release")
      view |> element("#stage-remove") |> render_click()

      view |> element("#stages-save") |> render_click()

      assert has_element?(view, "#stages-notice", "Saved as version 2.")
      assert has_element?(view, "#stages-version", "Editing version 2, current.")
      refute has_element?(view, "#stages-dirty")
      details(view, path)
      assert has_element?(view, "#stages-version-2", "Removed the stage Release.")
      assert has_element?(view, "#stages-version-2", "Added the stage New stage.")

      # The author by name, as the policy history shows people, not by address.
      author = ApiaryWeb.People.short(scope.user.email)
      assert has_element?(view, "#stages-version-2", author <> ", ")
      refute has_element?(view, "#stages-version-2", scope.user.email)

      # A later refusal replaces the notice: the document is now the saved one.
      render_hook(view, "save", %{"trial" => "false"})
      refute has_element?(view, "#stages-notice")
      assert has_element?(view, "#stages-save-note", "Nothing to save")
      assert has_element?(view, "#stages-version-1", "past")
    end

    test "a stage's description: the form, the card, a save, and an empty field removes it", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)
      select(view, "Shape")

      assert has_element?(view, ~s(#stage-form label[for="stage-description"]), "Description")
      assert has_element?(view, ~s(textarea#stage-description[maxlength="500"]))
      refute has_element?(view, "#stage-description-hint")

      # A browser sends a textarea's line breaks as CRLF.
      view
      |> form("#stage-form",
        stage: %{description: "Turn the ticket into a plan.\r\nKeep it short."}
      )
      |> render_change()

      text = "Turn the ticket into a plan.\nKeep it short."
      assert card(view, "Shape")["description"] == text

      assert card(view, "Shape")["label"] =~
               "Shape. Turn the ticket into a plan.\nKeep it short. "

      assert card(view, "Explore")["description"] == nil
      assert has_element?(view, "textarea#stage-description", "Keep it short.")

      # More than 500 characters keeps the first 500.
      view
      |> form("#stage-form", stage: %{description: String.duplicate("a", 501)})
      |> render_change()

      assert card(view, "Shape")["description"] == String.duplicate("a", 500)

      # The cut counts code points, as the schema's maxLength does, and keeps whole
      # graphemes: "é" written as "e" and a combining accent is one grapheme of two.
      accent = "e\u0301"

      view
      |> form("#stage-form", stage: %{description: "a" <> String.duplicate(accent, 300)})
      |> render_change()

      cut = card(view, "Shape")["description"]
      assert cut == "a" <> String.duplicate(accent, 249)
      assert length(String.codepoints(cut)) == 499

      view |> form("#stage-form", stage: %{description: text}) |> render_change()
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 2.")

      assert Processes.stage(Processes.current(scope.workspace), id_of("Shape"))["description"] ==
               text

      # The page opened again shows the saved description.
      {:ok, view, _html} = live(conn, path)
      select(view, "Shape")
      assert card(view, "Shape")["description"] == text
      assert has_element?(view, "textarea#stage-description", "Keep it short.")

      view |> form("#stage-form", stage: %{description: "  \r\n "}) |> render_change()
      assert card(view, "Shape")["description"] == nil
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      refute Map.has_key?(
               Processes.stage(Processes.current(scope.workspace), id_of("Shape")),
               "description"
             )
    end

    test "the first change of a stage's name or description is sent at once, for Save", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#stages-save[disabled]")

      # The browser sets the pause after that change, and removes it on blur.
      assert has_element?(view, "#stage-form[phx-change*='phx-debounce']")

      for field <- ["#stage-name", "#stage-description"] do
        assert has_element?(view, "#{field}[phx-blur*='phx-debounce']:not([phx-debounce])")
      end

      view |> form("#stage-form", stage: %{name: "D"}) |> render_change()
      assert has_element?(view, "#stages-save:not([disabled])")

      # An emptied name shows no error before a save.
      view |> form("#stage-form", stage: %{name: ""}) |> render_change()
      refute has_element?(view, "#stage-name-error")
      refute has_element?(view, "#stage-name[aria-invalid]")
    end

    # The browser enables the draft's buttons while a number field has a valid new number
    # (assets/js/draft_numbers.js); the field sends its change when it loses the focus.
    test "a loop's rounds: Save saves a valid number, and shows the error of another", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)
      view |> element("#stage-add-loop") |> render_click()
      view |> element("#stages-save") |> render_click()

      assert_draft_number(view, "#stage-loop-1-rounds")

      change_stage(view, %{"sequence" => %{"1" => %{"rounds" => "12"}}})
      assert has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
      assert has_element?(view, "#stages-save[disabled]")

      change_stage(view, %{"sequence" => %{"1" => %{"rounds" => "4"}}})
      view |> element("#stages-save") |> render_click()

      assert %{"sequence" => [_entry, %{"loop" => %{"rounds" => 4}}]} =
               Processes.stage(Processes.current(scope.workspace), id_of("Explore"))
    end

    test "Enter in a field of the stage's form does not submit it", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)

      # A disabled submit button before the fields: the browser then ignores Enter.
      assert has_element?(view, "#stage-form > button[type=submit][disabled]:first-child")
      refute has_element?(view, "#stage-form button[type=submit]:not([disabled])")
    end

    test "a save of a stage without a name is refused", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      view |> form("#stage-form", stage: %{name: " "}) |> render_change()
      view |> element("#stages-save") |> render_click()

      # Next to the name, as the form is novalidate, and on the card.
      error = "Give every stage a name of 1 to 60 characters."
      assert error in Enum.at(canvas_view(view)["stages"], 0)["alerts"]
      assert has_element?(view, "#stage-form", error)
      refute has_element?(view, "[data-save-error]")

      assert has_element?(view, "#stages-version", "Editing version 1, current.")
    end

    test "a duplicate name shows next to the name of the stage it is in", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      select(view, "Shape")
      view |> form("#stage-form", stage: %{name: " explore "}) |> render_change()
      select(view, "Explore")

      view |> element("#stages-save") |> render_click()

      # Shape, the second stage named so, is selected, with the error next to its name and
      # on its card.
      [explore, shape | _] = canvas_view(view)["stages"]
      assert Enum.any?(shape["alerts"], &(&1 =~ "Two stages have the name"))
      assert explore["alerts"] == []
      assert has_element?(view, ~s(#stage-name[value=" explore "]))
      assert has_element?(view, "#stage-form", "Two stages have the name")
      assert has_element?(view, ~s(#stage-name[aria-invalid="true"]))
      refute has_element?(view, "[data-save-error]")
      assert has_element?(view, "#stages-version", "Editing version 1, current.")
    end

    test "a harness whose schema of type settings fails a value shows what to change above the canvas",
         %{conn: conn, path: path, scope: scope} do
      schema = %{"type" => "object", "properties" => %{"full_suite" => %{"const" => true}}}

      {1, _rows} =
        Repo.update_all(
          from(v in Processes.Version, where: v.workspace_id == ^scope.workspace.id),
          set: [
            template: %{
              "source" => "repository",
              "commit" => String.duplicate("a", 40),
              "type_settings_schema" => schema
            }
          ]
        )

      {:ok, view, _html} = live(conn, path)
      view |> form("#stage-form", stage: %{name: "Discover"}) |> render_change()
      view |> element("#stages-save") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "Change type_settings.json_schema in process.yaml so that it accepts " <>
                 ~s({"full_suite": false}. The schema fails it: value should be true.)
             )

      assert has_element?(view, "#stages-version", "Editing version 1, current.")
    end

    test "a Qory harness whose schema of type settings fails a value shows the support line",
         %{conn: conn, path: path, scope: scope} do
      Apiary.QoryHarnessFixture.files()
      |> Map.update!(@harness_process, &String.replace(&1, "{type: boolean}", "{const: true}"))
      |> Apiary.QoryHarnessFixture.serve!()

      {:ok, commit} = Apiary.Harnesses.Qory.read({:branch, "main"})
      v1 = Processes.current(scope.workspace)
      Repo.update!(Ecto.Changeset.change(v1, template: %{v1.template | "commit" => commit}))

      {:ok, view, _html} = live(conn, path)
      view |> form("#stage-form", stage: %{name: "Discover"}) |> render_change()
      view |> element("#stages-save") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "Contact support. The Qory harness has a process that Qory Apiary cannot use, " <>
                 "so you cannot save changes until support fixes it."
             )

      refute has_element?(view, "[data-save-error]", "type_settings")
    end

    test "an unchanged document shows next to Save", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      render_hook(view, "save", %{"trial" => "false"})

      assert has_element?(
               view,
               "#stages-save-note",
               "Nothing to save: the stages are the same as in the version you started from."
             )

      refute has_element?(view, "[data-save-error]")
    end

    test "saves a trial and makes it current", %{conn: conn, path: path, scope: scope} do
      _item = work_item_fixture(scope, %{title: "Web shop checkout"})
      {:ok, view, _html} = live(conn, path)

      view |> form("#stage-form", stage: %{name: "Discover"}) |> render_change()
      view |> element("#stages-save-trial") |> render_click()
      assert has_element?(view, "#stages-notice", ~r/\ASaved as version 2, a trial\.\z/)
      details(view, path)

      assert has_element?(view, "#stages-trial-title", "Trial: version 2")
      # A trial has no list of work items: the dialog that starts a run picks it.
      refute has_element?(view, "#stages-trial", "Web shop checkout")

      view |> element("#stages-make-current") |> render_click()
      assert has_element?(view, "#stages-notice", ~r/\AVersion 2 is now current\.\z/)
      refute has_element?(view, "#stages-trial")
      assert has_element?(view, "#stages-version-2", "Renamed the stage Explore to Discover.")
    end

    test "a drop of a trial returns to the current version", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)

      view |> element(~s(#stage-remove[aria-label="Remove Explore"])) |> render_click()
      view |> element("#stages-save-trial") |> render_click()
      details(view, path)

      view |> element("#stages-drop-trial") |> render_click()
      assert has_element?(view, "#stages-notice", ~r/\ADropped version 2\.\z/)
      assert has_element?(view, "#stages-version-2", "dropped")
      assert has_element?(view, "#stages-version", "Editing version 1, current.")
    end

    test "a version lists its changes against the version its save started from", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      v1 = Processes.current(scope.workspace)

      {added, _id} =
        Apiary.StagesFixtures.on_stages(v1.document, &Draft.add_stage(&1, "Discover"))

      {:ok, v2} = Processes.save(scope, scope.workspace, added, trial: true)
      {:ok, _v2} = Processes.drop_trial(scope, v2)

      renamed =
        Apiary.StagesFixtures.update_stage(
          v1.document,
          id_of("Shape"),
          &Map.put(&1, "name", "Plan")
        )

      {:ok, _v3} = Processes.save(scope, scope.workspace, renamed, based_on: v1)

      {:ok, view, _html} = live(conn, path <> "?tab=details")

      assert has_element?(view, "#stages-version-3", "Renamed the stage Shape to Plan.")
      refute has_element?(view, "#stages-version-3", "Discover")
      assert has_element?(view, "#stages-version-2", "Added the stage Discover.")
    end

    test "a trial dropped in another tab: the page shows the versions again", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {renamed, _id} =
        Apiary.StagesFixtures.on_stages(
          Processes.current(scope.workspace).document,
          &Draft.add_stage(&1, "Discover")
        )

      {:ok, trial} = Processes.save(scope, scope.workspace, renamed, trial: true)
      {:ok, view, _html} = live(conn, path <> "?tab=details")
      assert has_element?(view, "#stages-trial")

      {:ok, _trial} = Processes.drop_trial(scope, trial)
      view |> element("#stages-make-current") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "The versions changed since this page loaded"
             )

      refute has_element?(view, "[data-save-error]", "Only owners and admins")
      refute has_element?(view, "#stages-trial")
      assert has_element?(view, "#stages-version-2", "dropped")
    end

    test "a trial made elsewhere: the page shows it, and a second trial is refused", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)

      {added, _id} =
        Apiary.StagesFixtures.on_stages(
          Processes.current(scope.workspace).document,
          &Draft.add_stage(&1, "Discover")
        )

      {:ok, _trial} = Processes.save(scope, scope.workspace, added, trial: true)

      view |> form("#stage-form", stage: %{name: "Plan"}) |> render_change()
      view |> element("#stages-save-trial") |> render_click()

      assert has_element?(view, "[data-save-error]", "Version 2 is already a trial.")
      details(view, path)
      assert has_element?(view, "#stages-trial-title", "Trial: version 2")
      assert has_element?(view, "#stages-dirty")
      assert [2, 1] == Enum.map(Processes.list_versions(scope.workspace), & &1.number)
    end

    test "a trial with a work item in a stage only the trial has is dropped", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      item = work_item_fixture(scope, %{title: "Web shop checkout"})

      {added, discover} =
        Apiary.StagesFixtures.on_stages(
          Processes.current(scope.workspace).document,
          &Draft.add_stage(&1, "Discover")
        )

      {:ok, _trial} = Processes.save(scope, scope.workspace, added, trial: true)
      Apiary.StagesFixtures.place_row!(item.id, stage_id: discover)

      {:ok, view, _html} = live(conn, path <> "?tab=details")
      view |> element("#stages-drop-trial") |> render_click()

      assert has_element?(view, "#stages-notice", "Dropped version 2.")
      refute has_element?(view, "#stages-trial")
    end

    test "an admin edits too", %{scope: scope, path: path} do
      %{user: user} = member_fixture(scope, :admin)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)
      assert has_element?(view, "#stage-form")
      assert has_element?(view, "#stage-remove")
      assert canvas_view(view)["editable"]
    end
  end

  describe "the when key" do
    @when_proposal %{"input" => "proposal"}

    test "survives an edit of the entry and of the output, a rename of its workflow included",
         %{conn: conn, path: path, scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            stage
            |> Map.put("sequence", [%{"workflow" => "capture-demos", "when" => @when_proposal}])
            |> Map.put("outputs", [
              %{"type" => "demo-video", "required" => true, "when" => @when_proposal}
            ])
          end
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      change_stage(view, %{
        "sequence" => %{"0" => %{"workflow" => "record-demos", "machine" => "default"}},
        "outputs" => %{"0" => %{"type" => "demo-video", "required" => "false"}}
      })

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      build =
        Enum.find(
          Processes.stages(Processes.current(scope.workspace)),
          &(&1["id"] == id_of("Build"))
        )

      assert build["sequence"] == [
               %{"workflow" => "record-demos", "machine" => "default", "when" => @when_proposal}
             ]

      assert build["outputs"] == [
               %{"type" => "demo-video", "required" => false, "when" => @when_proposal}
             ]
    end
  end

  describe "a refused when key" do
    test "the refusal names the entry or the output, the stage and the input type" do
      on = %{"input" => "demo-scenarios"}

      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            stage
            |> Map.put("sequence", [
              %{"workflow" => "capture-demos", "when" => on},
              %{
                "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix-demos", "when" => on}]}
              }
            ])
            |> Map.put("outputs", [%{"type" => "demo-video", "required" => true, "when" => on}])
          end
        )

      assert {:error, errors} = Processes.validate(document)

      assert Enum.map(errors, &Words.refusal(&1, document)) == [
               "Remove the condition on capture-demos in Build, or add an earlier stage that makes demo-scenarios.",
               "Remove the condition on fix-demos in Build, or add an earlier stage that makes demo-scenarios.",
               "Remove the condition on the output demo-video in Build, or add an earlier stage that makes demo-scenarios."
             ]
    end
  end

  describe "the changed key" do
    @changed %{"input" => "proposal", "changed" => true}

    test "survives an edit of the entries, in a loop's body too, a rename included",
         %{conn: conn, path: path, scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            Map.put(stage, "sequence", [
              %{"workflow" => "capture-demos", "when" => @changed},
              %{"workflow" => "plan-it", "unless" => @changed},
              %{
                "loop" => %{
                  "rounds" => 2,
                  "body" => [%{"workflow" => "fix-demos", "when" => @changed}]
                }
              }
            ])
          end
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      change_stage(view, %{
        "sequence" => %{
          "0" => %{"workflow" => "record-demos", "machine" => "default"},
          "1" => %{"workflow" => "plan-it-again"},
          "2" => %{"rounds" => "3", "body" => %{"0" => %{"workflow" => "fix-demos"}}}
        }
      })

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      build =
        Enum.find(
          Processes.stages(Processes.current(scope.workspace)),
          &(&1["id"] == id_of("Build"))
        )

      assert build["sequence"] == [
               %{"workflow" => "record-demos", "machine" => "default", "when" => @changed},
               %{"workflow" => "plan-it-again", "unless" => @changed},
               %{
                 "loop" => %{
                   "rounds" => 3,
                   "body" => [%{"workflow" => "fix-demos", "when" => @changed}]
                 }
               }
             ]
    end

    test "a save with changed: true off a workflow entry says to move it", %{scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            Map.put(stage, "when", @changed)
          end
        )

      assert {:error, errors} = Processes.validate(document)

      assert Enum.map(errors, &Words.refusal(&1, document)) == [
               "Move `changed: true` to a workflow entry: only an entry has runs to compare with."
             ]

      assert {:error, [%{error: :condition_changed_entry_only}]} =
               Processes.save(scope, scope.workspace, document)
    end

    test "a save with feedback: new off a workflow entry says to move it", %{scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            Map.put(stage, "unless", %{"feedback" => "new"})
          end
        )

      assert {:error, errors} = Processes.validate(document)

      assert Enum.map(errors, &Words.refusal(&1, document)) == [
               "Move `feedback: new` to a workflow entry: only an entry starts a run."
             ]

      assert {:error, [%{error: :condition_feedback_entry_only}]} =
               Processes.save(scope, scope.workspace, document)
    end

    test "the refusal names the entry, the stage and the input type, as for an input condition" do
      on = %{"input" => "demo-scenarios", "changed" => true}

      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            Map.put(stage, "sequence", [%{"workflow" => "capture-demos", "unless" => on}])
          end
        )

      assert {:error, errors} = Processes.validate(document)

      assert Enum.map(errors, &Words.refusal(&1, document)) == [
               "Remove the condition on capture-demos in Build, or add an earlier stage that makes demo-scenarios."
             ]
    end
  end

  describe "tracks, when and unless" do
    @fast %{"track" => "fast-track"}

    defp tracked_document do
      "software"
      |> Processes.default_document()
      |> Map.put("tracks", [
        %{"id" => "standard", "name" => "Standard", "description" => "Every stage runs."},
        %{"id" => "fast-track", "name" => "Fast track", "description" => "Skips Shape."}
      ])
      |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
        %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard", "fast-track"])}
      end)
      |> Apiary.StagesFixtures.update_stage(id_of("Build"), fn stage ->
        stage
        |> Map.put("when", @fast)
        |> Map.put("inputs", [
          %{"type" => "proposal", "required" => true, "unless" => @fast}
        ])
        |> Map.put("outputs", [
          %{"type" => "demo-video", "required" => true, "unless" => @fast}
        ])
        |> Map.put("sequence", [
          %{"workflow" => "capture-demos", "unless" => @fast},
          %{
            "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix-demos", "when" => @fast}]},
            "when" => %{"track" => "standard"}
          }
        ])
      end)
    end

    test "survive an edit of the stage, and the gate's tracks survive a change of its approvers",
         %{conn: conn, path: path, scope: scope} do
      document = tracked_document()
      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      select(view, "Build")

      change_stage(view, %{
        "name" => "Build it",
        "sequence" => %{
          "0" => %{"workflow" => "record-demos", "machine" => "default"},
          "1" => %{"rounds" => "3", "body" => %{"0" => %{"workflow" => "fix-demos"}}}
        }
      })

      select(view, "Explore")
      change_stage(view, %{"gate" => %{"kind" => "person", "approvers" => "members"}})
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      saved = Processes.current(scope.workspace).document
      assert saved["tracks"] == document["tracks"]

      [explore, _shape, build | _rest] = Processes.stages(saved)
      assert explore["gate"]["tracks"] == ["standard", "fast-track"]
      assert build["name"] == "Build it"
      assert build["when"] == @fast
      assert build["inputs"] == [%{"type" => "proposal", "required" => true, "unless" => @fast}]

      assert build["outputs"] == [
               %{"type" => "demo-video", "required" => true, "unless" => @fast}
             ]

      assert build["sequence"] == [
               %{"workflow" => "record-demos", "machine" => "default", "unless" => @fast},
               %{
                 "loop" => %{
                   "rounds" => 3,
                   "body" => [%{"workflow" => "fix-demos", "when" => @fast}]
                 },
                 "when" => %{"track" => "standard"}
               }
             ]
    end

    test "Remove loop moves the loop's condition onto each workflow",
         %{conn: conn, path: path, scope: scope} do
      document =
        Apiary.StagesFixtures.update_stage(tracked_document(), id_of("Build"), fn stage ->
          %{
            stage
            | "sequence" => [
                %{
                  "loop" => %{
                    "rounds" => 2,
                    "body" => [%{"workflow" => "capture-demos"}, %{"workflow" => "fix-demos"}]
                  },
                  "unless" => @fast
                }
              ]
          }
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      view |> element(~s(#stage-loop-0 button[phx-click="remove_loop"])) |> render_click()
      refute has_element?(view, "#stage-loop-0")
      refute has_element?(view, "[data-save-error]")

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      build =
        Enum.find(Processes.stages(Processes.current(scope.workspace)), &(&1["name"] == "Build"))

      assert build["sequence"] == [
               %{"workflow" => "capture-demos", "unless" => @fast},
               %{"workflow" => "fix-demos", "unless" => @fast}
             ]
    end

    test "Remove loop keeps a loop whose condition cannot move to a workflow that has one",
         %{conn: conn, path: path, scope: scope} do
      {:ok, _version} = Processes.save(scope, scope.workspace, tracked_document())
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      view |> element(~s(#stage-loop-1 button[phx-click="remove_loop"])) |> render_click()

      assert has_element?(view, "#stage-loop-1")

      assert has_element?(
               view,
               "[data-save-error]",
               "Keep this loop. Its condition cannot move to fix-demos, which has a condition already."
             )

      # The first sentence is the fix, at most 100 characters, and has no workflow name.
      [first | _rest] = String.split(Words.loop_kept("fix-demos"), ". ", parts: 2)
      assert first == "Keep this loop"
      refute first =~ "fix-demos"
    end

    test "a gate changed to no approval offers no track", %{conn: conn, path: path, scope: scope} do
      document =
        Map.put(tracked_document(), "stages", Processes.default_document("software")["stages"])

      document =
        Apiary.StagesFixtures.update_stage(document, id_of("Explore"), fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard"])}
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      select(view, "Explore")
      change_stage(view, %{"gate" => %{"kind" => "none"}})
      view |> element("#stages-save") |> render_click()

      [explore | _rest] = Processes.stages(Processes.current(scope.workspace))
      assert explore["gate"] == %{"kind" => "none"}
      assert Processes.current(scope.workspace).document["tracks"] == tracked_document()["tracks"]
    end
  end

  describe "tracks and conditions on the page, read-only" do
    @on_fast %{"track" => "fast-track"}

    # Explore offers both tracks; Shape is skipped on Fast track; Build has an entry that
    # runs on Fast track, one and a loop that run on the other track.
    defp shown_document do
      "software"
      |> Processes.default_document()
      |> Map.put("tracks", [
        %{"id" => "standard", "name" => "Standard", "description" => "Every stage runs."},
        %{"id" => "fast-track", "name" => "Fast track", "description" => "Skips Shape."}
      ])
      |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
        %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard", "fast-track"])}
      end)
      |> Apiary.StagesFixtures.update_stage(id_of("Shape"), fn stage ->
        stage |> Map.put("unless", @on_fast) |> Map.put("description", "Plan it.")
      end)
      |> Apiary.StagesFixtures.update_stage(id_of("Build"), fn stage ->
        Map.put(stage, "sequence", [
          %{"workflow" => "make-a-small-change", "name" => "Quick change", "when" => @on_fast},
          %{"workflow" => "plan-the-build", "unless" => @on_fast},
          %{
            "loop" => %{
              "rounds" => 3,
              "body" => [
                %{"workflow" => "implement-changes"},
                %{
                  "workflow" => "review-changes",
                  "name" => "Review round",
                  "when" => %{"track" => "standard"}
                }
              ]
            },
            "unless" => @on_fast
          }
        ])
      end)
    end

    defp save_shown(%{scope: scope}),
      do: {:ok, _version} = Processes.save(scope, scope.workspace, shown_document())

    test "the cards show what the gate offers and each condition",
         %{conn: conn, path: path} = ctx do
      save_shown(ctx)
      {:ok, view, _html} = live(conn, path)

      explore = card(view, "Explore")
      assert explore["offers"] == "Offers: Standard, Fast track"
      assert explore["label"] =~ "Gate: a member approves. Offers: Standard, Fast track"
      assert explore["condition"] == nil

      shape = card(view, "Shape")
      assert shape["condition"] == "Skipped on Fast track"
      assert shape["offers"] == nil
      assert shape["label"] =~ ~r/\AShape\. Skipped on Fast track\. Plan it\. /

      # Explore comes before the gate that offers the tracks: one lane, with no heading.
      assert [%{"tracks" => nil}] = explore["lanes"]
      # Shape is skipped on Fast track: a Standard lane only.
      assert [%{"tracks" => "Standard"}] = shape["lanes"]

      # Build: a lane for each track, in the process's order, with the steps that run on
      # it; the card has no "Runs on" line.
      build = card(view, "Build")

      assert build["lanes"] == [
               %{
                 "tracks" => "Standard",
                 "sequence" => [
                   %{"workflow" => "plan-the-build"},
                   %{
                     "loop" => "at most 3 rounds",
                     "workflows" => ["implement-changes", "review-changes"]
                   }
                 ]
               },
               %{"tracks" => "Fast track", "sequence" => [%{"workflow" => "make-a-small-change"}]}
             ]

      refute Jason.encode!(build) =~ "Runs on"

      assert build["label"] =~
               "Standard: plan-the-build. a loop of implement-changes, review-changes, at most 3 rounds. " <>
                 "Fast track: make-a-small-change. "
    end

    test "Explore's gate and Shape's condition show in the editor's panel, with no field",
         %{
           conn: conn,
           path: path
         } = ctx do
      save_shown(ctx)
      {:ok, view, _html} = live(conn, path)

      select(view, "Explore")
      assert has_element?(view, "#stage-gate #stage-gate-tracks", "Offers: Standard, Fast track")
      refute has_element?(view, "#stage-condition")

      select(view, "Shape")
      assert has_element?(view, "#stage-condition dt", "Condition")
      assert has_element?(view, "#stage-condition dd", "Skipped on Fast track")
      refute has_element?(view, "#stage-gate-tracks")
      refute has_element?(view, "#stage-condition input, #stage-condition select")
    end

    test "Build's panel shows each entry's name and condition, and the loop's",
         %{
           conn: conn,
           path: path
         } = ctx do
      save_shown(ctx)
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      assert has_element?(view, "#stage-entry-0", "Name: Quick change")
      assert has_element?(view, "#stage-entry-0", "Runs on Fast track.")
      refute has_element?(view, "#stage-entry-1", "Name:")
      assert has_element?(view, "#stage-entry-1", "Runs on Standard only.")
      assert has_element?(view, "#stage-loop-2-condition", "Runs on Standard only.")
      refute has_element?(view, "#stage-entry-2-0", "Runs on")
      assert has_element?(view, "#stage-entry-2-1", "Name: Review round")
      assert has_element?(view, "#stage-entry-2-1", "Runs on Standard.")
      refute has_element?(view, "#stage-condition")

      # The conditions are text: the form has no field for a track or a condition.
      html = view |> element("#stage-form") |> render()
      refute html =~ "unless"
      refute html =~ "[track]"
    end

    test "a member's panel shows the editor's lines, with every field disabled",
         %{path: path} = ctx do
      save_shown(ctx)
      %{user: user} = member_fixture(ctx.scope)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)

      select(view, "Explore")
      assert has_element?(view, "#stage-gate #stage-gate-tracks", "Offers: Standard, Fast track")

      select(view, "Shape")
      assert has_element?(view, "#stage-condition dt", "Condition")
      assert has_element?(view, "#stage-condition dd", "Skipped on Fast track")

      select(view, "Build")
      assert has_element?(view, "#stage-entry-0", "Name: Quick change")
      assert has_element?(view, "#stage-entry-0", "Runs on Fast track.")
      assert has_element?(view, "#stage-entry-1", "Runs on Standard only.")
      assert has_element?(view, "#stage-loop-2-condition", "Runs on Standard only.")
      assert has_element?(view, "#stage-entry-2-1", "Name: Review round")
      assert usable_controls(view) == []
    end

    test "a track that is not the other offered one is named in an unless", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      document =
        shown_document()
        |> Map.update!("tracks", &(&1 ++ [%{"id" => "slow", "name" => "Slow"}]))
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
          %{
            stage
            | "gate" => Map.put(stage["gate"], "tracks", ["standard", "fast-track", "slow"])
          }
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      select(view, "Build")
      assert has_element?(view, "#stage-entry-1", "Runs on Standard or Slow only.")

      # Slow runs Build's loop without review-changes, so it has a lane after Fast track.
      assert Enum.map(card(view, "Build")["lanes"], & &1["tracks"]) ==
               ["Standard", "Fast track", "Slow"]

      urgent =
        document
        |> Map.update!("tracks", &(&1 ++ [%{"id" => "urgent", "name" => "Urgent"}]))
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
          %{
            stage
            | "gate" =>
                Map.put(stage["gate"], "tracks", ["standard", "fast-track", "slow", "urgent"])
          }
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, urgent)
      {:ok, view, _html} = live(conn, path)

      select(view, "Build")
      assert has_element?(view, "#stage-entry-1", "Runs on Standard, Slow or Urgent only.")

      # Slow and Urgent run the same steps on Build, so they share one lane.
      assert Enum.map(card(view, "Build")["lanes"], & &1["tracks"]) ==
               ["Standard", "Fast track", "Slow and Urgent"]
    end

    test "a process with no tracks and no condition shows none of it", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, html} = live(conn, path)

      for stage <- canvas_view(view)["stages"] do
        refute Map.has_key?(stage, "condition")
        refute Map.has_key?(stage, "offers")
        # One lane with no heading.
        assert [%{"tracks" => nil}] = stage["lanes"]
        refute stage["label"] =~ "Offers"
      end

      for name <- ["Explore", "Shape", "Build"] do
        select(view, name)
        refute has_element?(view, "#stage-condition")
        refute has_element?(view, "#stage-gate-tracks")
        refute has_element?(view, "#stage-form p", "Name:")
      end

      refute html =~ "Offers:"

      details(view, path)
      refute has_element?(view, "#stages-tracks")

      assert has_element?(
               view,
               "#stages-details-line",
               "Every work item of #{scope.workspace.name} goes through these stages, in order. Each save makes a new version."
             )
    end

    test "the Details tab lists the tracks before the placement check, and says a track skips",
         %{conn: conn, path: path} = ctx do
      save_shown(ctx)
      {:ok, view, _html} = live(conn, path)
      details(view, path)

      assert has_element?(view, "#stages-tracks h2", "Tracks")
      assert has_element?(view, "#stages-tracks li", "Standard")
      assert has_element?(view, "#stages-tracks li", "Every stage runs.")
      assert has_element?(view, "#stages-tracks li", "Fast track")
      assert has_element?(view, "#stages-tracks li", "Skips Shape.")

      html = render(view)
      {tracks, _} = :binary.match(html, ~s(id="stages-tracks"))
      {check, _} = :binary.match(html, ~s(id="stages-check"))
      assert tracks < check

      line = view |> element("#stages-details-line") |> render()
      assert line =~ "goes through these stages in order, except a stage that its track skips."
      assert line =~ "Each save makes a new version."
      refute line =~ "stages, in order"
    end

    test "a stage that runs only on a track has only that track's lane on its card, and its line in its panel",
         %{
           conn: conn,
           path: path,
           scope: scope
         } do
      document =
        Apiary.StagesFixtures.update_stage(
          shown_document(),
          id_of("Build"),
          &Map.put(&1, "when", @on_fast)
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      # The lane heading says the track: no "Runs on" line on the card or in its label.
      build = card(view, "Build")
      refute Map.has_key?(build, "condition")
      refute build["label"] =~ "Runs on"
      assert build["label"] =~ "Fast track: make-a-small-change. "
      assert [%{"tracks" => "Fast track"}] = build["lanes"]

      select(view, "Build")
      assert has_element?(view, "#stage-condition dt", "Condition")
      assert has_element?(view, "#stage-condition dd", "Runs on Fast track.")
    end

    test "a save that changes one stage's condition lists that stage only", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _version} = Processes.save(scope, scope.workspace, shown_document())

      changed =
        Apiary.StagesFixtures.update_stage(
          shown_document(),
          id_of("Build"),
          &Map.put(&1, "when", @on_fast)
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, changed)

      {:ok, view, _html} = live(conn, path)
      details(view, path)

      assert has_element?(view, "#stages-version-3", "Build: condition changed.")

      for other <- ["Explore", "Shape", "Verify", "Release"] do
        refute has_element?(view, "#stages-version-3", "#{other}: condition changed.")
      end

      assert view
             |> element("#stages-version-3")
             |> render()
             |> String.split("condition changed")
             |> length() == 2
    end

    test "the history says when only the tracks, or only a condition, changed", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _version} = Processes.save(scope, scope.workspace, shown_document())

      renamed =
        Map.update!(shown_document(), "tracks", fn [first, second] ->
          [%{first | "name" => "Normal"}, second]
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, renamed)

      loosened =
        Apiary.StagesFixtures.update_stage(renamed, id_of("Shape"), &Map.delete(&1, "unless"))

      {:ok, _version} = Processes.save(scope, scope.workspace, loosened)

      {:ok, view, _html} = live(conn, path)
      details(view, path)

      assert has_element?(view, "#stages-version-2", "Tracks changed.")

      assert has_element?(
               view,
               "#stages-version-2",
               "Changed the gate of Explore: any member approves. Offers: Standard, Fast track."
             )

      assert has_element?(view, "#stages-version-3", "Tracks changed.")
      assert has_element?(view, "#stages-version-4", "Shape: condition changed.")
      refute has_element?(view, "#stages-version-4", "Tracks changed.")
      refute has_element?(view, "#stages-version-3", "condition changed")
    end
  end

  describe "a refused track or condition" do
    defp refusals(document) do
      assert {:error, errors} = Processes.validate(document)
      Enum.map(errors, &Words.refusal(&1, document))
    end

    test "the refusal says what to remove or add, with the stage and the track or type" do
      on = %{"track" => "fast-track"}
      doc = Processes.default_document("software")

      document =
        doc
        |> Map.put("tracks", [%{"id" => "fast-track", "name" => "Fast track"}])
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
          Map.put(stage, "when", on)
        end)
        |> Apiary.StagesFixtures.update_stage(id_of("Build"), fn stage ->
          stage
          |> Map.put("unless", %{"input" => "demo-scenarios"})
          |> Map.put("inputs", [
            %{"type" => "proposal", "required" => true, "when" => on},
            %{"type" => "mockup", "required" => true, "unless" => %{"input" => "demo-scenarios"}}
          ])
          |> Map.put("sequence", [
            %{"workflow" => "capture-demos", "unless" => on},
            %{
              "loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix-demos"}]},
              "when" => on
            }
          ])
        end)

      assert refusals(document) == [
               "Remove the condition on Explore, or let an earlier stage offer the track fast-track at its gate.",
               "Remove the condition on Build, or add an earlier stage that makes demo-scenarios.",
               "Remove the condition on the input proposal in Build, or let an earlier stage offer the track fast-track at its gate.",
               "Remove the condition on the input mockup in Build, or add an earlier stage that makes demo-scenarios.",
               "Remove the condition on capture-demos in Build, or let an earlier stage offer the track fast-track at its gate.",
               "Remove the condition on a loop in Build, or let an earlier stage offer the track fast-track at its gate."
             ]
    end

    test "the refusal of both when and unless names the item" do
      both = %{"when" => %{"track" => "standard"}, "unless" => %{"track" => "standard"}}

      document =
        "software"
        |> Processes.default_document()
        |> Map.put("tracks", [%{"id" => "standard", "name" => "Standard"}])
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard"])}
        end)
        |> Apiary.StagesFixtures.update_stage(id_of("Build"), fn stage ->
          stage
          |> Map.merge(both)
          |> Map.put("inputs", [Map.merge(%{"type" => "proposal", "required" => true}, both)])
          |> Map.put("sequence", [
            Map.merge(%{"workflow" => "capture-demos"}, both),
            Map.merge(
              %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "fix-demos"}]}},
              both
            )
          ])
        end)

      assert refusals(document) == [
               "Keep one condition on Build: remove its when or its unless.",
               "Keep one condition on the input proposal in Build: remove its when or its unless.",
               "Keep one condition on capture-demos in Build: remove its when or its unless.",
               "Keep one condition on a loop in Build: remove its when or its unless."
             ]
    end

    test "the refusal of a track id twice, a gate's undeclared track, and tracks on a gate with no approval" do
      doc = Processes.default_document("software")

      duplicate =
        Map.put(doc, "tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "standard", "name" => "Standard again"}
        ])

      assert refusals(duplicate) == [
               "Give each track a different id. Two tracks have the id standard."
             ]

      undeclared =
        Apiary.StagesFixtures.update_stage(doc, id_of("Explore"), fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ["express"])}
        end)

      assert refusals(undeclared) == [
               "Remove the track express from the gate of Explore, or add it to the tracks of the process."
             ]

      none =
        doc
        |> Map.put("tracks", [%{"id" => "standard", "name" => "Standard"}])
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), fn stage ->
          %{stage | "gate" => %{"kind" => "none", "tracks" => ["standard"]}}
        end)

      assert refusals(none) == [
               "Remove the tracks from the gate of Explore, or let a person approve at it. A gate with no approval offers no track."
             ]
    end

    test "the refusal of too many tracks, a description that is too long, and a gate that lists a track twice" do
      doc = Processes.default_document("software")

      eleven = for n <- 1..11, do: %{"id" => "track-#{n}", "name" => "Track #{n}"}
      assert "Keep at most 10 tracks in the process." in refusals(Map.put(doc, "tracks", eleven))

      long = [
        %{
          "id" => "fast-track",
          "name" => "Fast track",
          "description" => String.duplicate("a", 501)
        }
      ]

      assert "Shorten the description of Fast track to at most 500 characters." in refusals(
               Map.put(doc, "tracks", long)
             )

      declared = Map.put(doc, "tracks", [%{"id" => "standard", "name" => "Standard"}])

      twice =
        Apiary.StagesFixtures.update_stage(declared, id_of("Explore"), fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard", "standard"])}
        end)

      assert "List each track once in the gate of Explore." in refusals(twice)

      many =
        Apiary.StagesFixtures.update_stage(declared, id_of("Explore"), fn stage ->
          ids = for n <- 1..11, do: "track-#{n}"
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ids)}
        end)

      assert "Offer at most 10 tracks at the gate of Explore." in refusals(many)
    end

    test "the refusal of a track with an id or a name that breaks the schema" do
      doc = Processes.default_document("software")
      track = Map.put(doc, "tracks", [%{"id" => "Fast", "name" => "Fast track"}])

      text =
        "Give every track an id of at most 40 lower-case letters, digits and hyphens, such as small-change, and a name of 1 to 60 characters."

      assert text in refusals(track)

      gate =
        Apiary.StagesFixtures.update_stage(doc, id_of("Explore"), fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ["Small Change"])}
        end)

      assert "Write each track of the gate of Explore as an id of lower-case words joined by hyphens, such as small-change." in refusals(
               gate
             )
    end
  end

  describe "a workspace with no template" do
    test "the harness line shows the stack core", %{conn: conn, path: path, scope: scope} do
      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [qory_stack: nil]
        )

      {:ok, view, _html} = live(conn, path)
      details(view, path)

      assert has_element?(view, "#stages-harness", "Harness: Qory harness, stack core")
    end
  end

  describe "Export process.yaml" do
    # The document of the workspace's current version, with a first stage whose gate
    # lists the person.
    defp listing_people(scope) do
      document = Processes.current(scope.workspace).document

      update_in(document["stages"], fn [first | rest] ->
        gate = %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
        [Map.put(first, "gate", gate) | rest]
      end)
    end

    test "an owner gets the button and the line, on both tabs", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)

      href = path <> "/process.yaml"
      assert has_element?(view, ~s(#stages-export-button[href="#{href}"][download]), "Export")
      assert has_element?(view, "#stages-export-button", "Export process.yaml")

      assert has_element?(
               view,
               "#stages-export-line",
               "Commit this file to a harness repository. Workspaces that use that harness get it at their next update."
             )

      refute has_element?(view, "#stages-export-people")

      details(view, path)
      assert has_element?(view, "#stages-export-button")
    end

    test "the line is in the engine's words in another domain",
         %{conn: conn, path: path, scope: scope} do
      with_domain(scope, "example")
      {:ok, view, _html} = live(conn, path)

      assert has_element?(
               view,
               "#stages-export-line",
               "Save this file in a harness source. Workspaces that use that harness get it at their next update."
             )
    end

    test "the line adds the people's gates when the current version lists people", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _version} = Processes.save(scope, scope.workspace, listing_people(scope))

      {:ok, view, _html} = live(conn, path)

      assert has_element?(
               view,
               "#stages-export-people",
               "Gates that list people export as all members."
             )
    end

    test "a trial that lists people adds nothing, since the file has the current version", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _trial} =
        Processes.save(scope, scope.workspace, listing_people(scope), trial: true)

      {:ok, view, _html} = live(conn, path)

      assert has_element?(view, "#stages-export-button")
      refute has_element?(view, "#stages-export-people")
    end

    test "a member gets no button and no line", %{path: path, scope: scope} do
      {:ok, _version} = Processes.save(scope, scope.workspace, listing_people(scope))
      %{user: user} = member_fixture(scope)

      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)

      refute has_element?(view, "#stages-export")
      refute render(view) =~ "Export process.yaml"
      refute render(view) =~ "harness repository"
    end
  end

  describe "a refused save's banner, for a stage's sequence and lists" do
    defp save(view) do
      view |> element("#stages-save") |> render_click()

      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-save-error]")
      |> LazyHTML.text()
    end

    setup %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      %{view: view}
    end

    # A machine type that breaks the schema's pattern, as a stored document or a recovered
    # form can have it, at `sequence` of the stage: the picker offers no such value, and a
    # save of it is refused.
    defp bad_machine(view, stage, sequence) do
      render_hook(view, "edit_stage", %{
        "stage" => %{"id" => id_of(stage), "sequence" => sequence}
      })
    end

    test "a refused machine type: the banner points at the marked field", %{view: view} do
      bad_machine(view, "Explore", %{"0" => %{"machine" => "Gone"}})

      assert save(view) =~ "Explore: fix the fields marked below."
      assert has_element?(view, "#stage-entry-0 summary [data-machine-error]")
    end

    test "a default machine type removed since the page read the list is saved and kept", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      machine_type_fixture(key: "gone")
      {:ok, view, _html} = live(conn, path)
      remove_machine_types(~w(gone))
      details(view, path)
      view |> form("#stages-process-form", process: %{machine: "gone"}) |> render_change()

      assert save(view) == ""
      assert Processes.current(scope.workspace).document["machine"] == "gone"

      assert has_element?(
               view,
               "#stages-machine option[value=gone][selected]",
               "Default (Standard)"
             )
    end

    test "a refused machine type in a loop: the same", %{view: view} do
      view |> element("#stage-add-loop") |> render_click()

      bad_machine(view, "Explore", %{
        "0" => %{},
        "1" => %{"body" => %{"0" => %{"machine" => "Gone"}}}
      })

      assert save(view) =~ "Explore: fix the fields marked below."
      assert has_element?(view, "#stage-entry-1-0 summary [data-machine-error]")
    end

    test "a corrected machine type takes its stage's line away", %{view: view} do
      bad_machine(view, "Explore", %{"0" => %{"machine" => "Gone"}})

      assert save(view) =~ "Explore: fix the fields marked below."

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "standard"}}})
      |> render_change()

      refute has_element?(view, "[data-machine-error]")
      refute has_element?(view, "[data-save-error]")

      # By value, as the row's mark is: the same value in an `edit_stage` event, as one sent
      # before the page's patch arrives, shows both again. The picker no longer offers it.
      render_hook(view, "edit_stage", %{
        "stage" => %{"id" => id_of("Explore"), "sequence" => %{"0" => %{"machine" => "Gone"}}}
      })

      assert has_element?(view, "[data-machine-error]")
      assert has_element?(view, "[data-save-error]", "Explore: fix the fields marked below.")
    end

    test "each stage with a mark has one line, with the stage's name today", %{view: view} do
      bad_machine(view, "Explore", %{"0" => %{"machine" => "Gone"}})
      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      bad_machine(view, "Build", %{"0" => %{"machine" => "Gone-too"}})

      banner = save(view)
      assert banner =~ "Explore: fix the fields marked below."
      assert banner =~ "Build: fix the fields marked below."

      view |> form("#stage-form", stage: %{name: "Plan"}) |> render_change()
      assert has_element?(view, "[data-save-error]", "Plan: fix the fields marked below.")
      refute has_element?(view, "[data-save-error]", "Build:")

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: ""}}})
      |> render_change()

      refute has_element?(view, "[data-save-error]", "Plan:")
      assert has_element?(view, "[data-save-error]", "Explore: fix the fields marked below.")
    end

    test "more than 20 workflows: no field to mark", %{view: view} do
      for _i <- 1..20, do: view |> element("#stage-add-entry") |> render_click()

      assert save(view) =~ "Explore: keep at most 20 entries in each list."
    end

    test "more than 20 inputs: no field to mark", %{view: view} do
      add = ~s(button[phx-click="add_artifact"][phx-value-key="inputs"])
      for _i <- 1..21, do: view |> element(add) |> render_click()

      assert save(view) =~ "Explore: keep at most 20 entries in each list."
    end

    test "more than 10 workflows in a loop: no field to mark", %{view: view} do
      view |> element("#stage-add-loop") |> render_click()

      for _i <- 1..10 do
        view |> element(~s(#stage-loop-1 button[phx-click="add_entry"])) |> render_click()
      end

      assert save(view) == "Explore: keep at most 10 workflows in a loop."
    end

    test "a loop of 10 workflows is saved", %{view: view} do
      view |> element("#stage-add-loop") |> render_click()

      for _i <- 1..9 do
        view |> element(~s(#stage-loop-1 button[phx-click="add_entry"])) |> render_click()
      end

      assert save(view) == ""
      assert has_element?(view, "#stages-notice")
    end

    test "a loop too long with a refused machine type: both lines", %{view: view} do
      view |> element("#stage-add-loop") |> render_click()

      for _i <- 1..10 do
        view |> element(~s(#stage-loop-1 button[phx-click="add_entry"])) |> render_click()
      end

      # A stored document or a recovered form can have a value that breaks the schema's pattern.
      # Validation fails on the loop first, so the instance's list is not read.
      body = Map.new(0..10, &{"#{&1}", if(&1 == 0, do: %{"machine" => "not valid"}, else: %{})})

      render_hook(view, "edit_stage", %{
        "stage" => %{
          "id" => id_of("Explore"),
          "sequence" => %{"0" => %{}, "1" => %{"body" => body}}
        }
      })

      banner = save(view)
      assert banner =~ "Explore: keep at most 10 workflows in a loop."
      assert banner =~ "Explore: fix the fields marked below."
    end

    test "a refusal selects the stage with the refused value, with another stage selected", %{
      view: view
    } do
      inputs = ~s(button[phx-click="add_artifact"][phx-value-key="inputs"])
      for _i <- 1..21, do: view |> element(inputs) |> render_click()
      select(view, "Build")

      assert save(view) == "Explore: keep at most 20 entries in each list."
      assert canvas_view(view)["selected"] == id_of("Explore")
    end

    test "a refusal keeps the selected stage if the refused value is in it", %{view: view} do
      bad_machine(view, "Explore", %{"0" => %{"machine" => "Gone"}})
      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      bad_machine(view, "Build", %{"0" => %{"machine" => "Gone-too"}})

      assert save(view) =~ "Build: fix the fields marked below."
      assert canvas_view(view)["selected"] == id_of("Build")
      assert has_element?(view, ~s{#stage-entry-0 summary [data-machine-error]})
    end

    # Explore and Build saved with a row at place 0 and a loop at place 1, then a bad workflow
    # name and bad rounds sent for Build. Explore, selected after `load/2`, has valid values
    # at both places.
    defp bad_values_on_build(view) do
      view |> element("#stage-add-loop") |> render_click()
      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()
      save(view)
      select(view, "Build")

      change_stage(view, %{
        "name" => "Assemble",
        "sequence" => %{"0" => %{"workflow" => "Bad_Name"}, "1" => %{"rounds" => "40"}}
      })

      assert has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
      assert has_element?(view, "#stage-panel", "Write a workflow name")
    end

    defp no_errors_by_place_on_explore(view) do
      assert canvas_view(view)["selected"] == id_of("Explore")
      assert has_element?(view, "#stage-loop-1")
      refute has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
      refute has_element?(view, "#stage-panel", "Write a workflow name")
    end

    test "a successful save drops the errors by place", %{view: view} do
      bad_values_on_build(view)
      assert save(view) == ""
      assert has_element?(view, "#stages-notice")
      no_errors_by_place_on_explore(view)
    end

    test "Discard drops the errors by place", %{view: view} do
      bad_values_on_build(view)
      view |> element("#stages-discard") |> render_click()
      no_errors_by_place_on_explore(view)
    end

    test "a refusal that selects another stage drops the errors by place", %{view: view} do
      bad_machine(view, "Explore", %{"0" => %{"machine" => "Gone"}})

      view |> element("#stage-add-loop") |> render_click()

      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()

      view
      |> form("#stage-form", stage: %{sequence: %{"1" => %{rounds: "40"}}})
      |> render_change()

      assert has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")

      save(view)

      assert canvas_view(view)["selected"] == id_of("Explore")
      refute has_element?(view, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
    end
  end

  describe "a form's values after a reconnect" do
    # A reconnect mounts the page with the first stage selected, then LiveView's form recovery
    # sends the form as it stood. These tests send that event with Explore selected.
    setup %{conn: conn, path: path} do
      machine_type_fixture(key: "gpu-large")
      {:ok, view, _html} = live(conn, path)
      %{view: view}
    end

    test "go to the stage in the form's id, which becomes the selected stage", %{view: view} do
      before = canvas_view(view)["stages"]
      assert canvas_view(view)["selected"] == id_of("Explore")

      render_hook(view, "edit_stage", %{
        "stage" => %{"id" => id_of("Release"), "name" => "Ship"}
      })

      assert names(view) ==
               Enum.map(before, &if(&1["name"] == "Release", do: "Ship", else: &1["name"]))

      assert ids(view) == Enum.map(before, & &1["id"])
      assert canvas_view(view)["selected"] == id_of("Release")
      assert has_element?(view, "#stage-panel-title", "Edit Ship")
      assert has_element?(view, ~s(#stage-form-id[value="#{id_of("Release")}"]))
      assert card(view, "Explore")["lanes"] == Enum.at(before, 0)["lanes"]
    end

    # Saves Build with `rows`, the form's values for the rows that `make` adds with the buttons,
    # and returns a new page on the saved version, as after a reconnect.
    defp saved_build(view, conn, path, make, rows) do
      select(view, "Build")
      make.(view)
      change_stage(view, rows)
      save(view)
      {:ok, page, _html} = live(conn, path)
      page
    end

    defp add(view, selector), do: view |> element(selector) |> render_click()

    defp recover(page, form) do
      id = card(page, "Build")["id"]

      render_hook(page, "edit_stage", %{
        "stage" => Map.merge(%{"id" => id, "name" => "Build"}, form)
      })
    end

    test "after an unsaved Remove, the stage's rows stay", %{view: view, conn: conn, path: path} do
      page =
        saved_build(
          view,
          conn,
          path,
          fn view ->
            add(view, "#stage-add-entry")
            add(view, "#stage-add-entry")
          end,
          %{
            "sequence" => %{
              "0" => %{"workflow" => "review-notes"},
              "1" => %{"workflow" => "check-links", "machine" => "gpu-large"}
            }
          }
        )

      recover(page, %{
        "sequence" => %{"0" => %{"workflow" => "check-links", "machine" => "gpu-large"}}
      })

      assert steps(page, "Build") == [
               %{"workflow" => "review-notes"},
               %{"workflow" => "check-links"}
             ]

      refute has_element?(page, ~s(#stage-entry-0-machine option[value="gpu-large"][selected]))
      assert has_element?(page, ~s(#stage-entry-1-machine option[value="gpu-large"][selected]))
    end

    test "after an unsaved Remove loop, the stage's rows stay", %{
      view: view,
      conn: conn,
      path: path
    } do
      page =
        saved_build(
          view,
          conn,
          path,
          fn view ->
            add(view, "#stage-add-entry")
            add(view, "#stage-add-loop")
            add(view, ~s(#stage-loop-1 button[phx-click="add_entry"]))
            add(view, "#stage-add-entry")
          end,
          %{
            "sequence" => %{
              "0" => %{"workflow" => "first-step"},
              "1" => %{
                "body" => %{"0" => %{"workflow" => "loop-a"}, "1" => %{"workflow" => "loop-b"}}
              },
              "2" => %{"workflow" => "last-step"}
            }
          }
        )

      saved = steps(page, "Build")
      assert List.last(saved) == %{"workflow" => "last-step"}

      recover(page, %{
        "sequence" => %{
          "0" => %{"workflow" => "first-step"},
          "1" => %{"workflow" => "loop-a", "rounds" => "99"},
          "2" => %{"workflow" => "loop-b"},
          "3" => %{"workflow" => "last-step"}
        }
      })

      assert steps(page, "Build") == saved
      refute has_element?(page, "#stage-loop-1", "Give the loop 1 to 10 rounds.")
    end

    test "after an unsaved Remove on inputs or outputs, those rows stay", %{
      view: view,
      conn: conn,
      path: path
    } do
      inputs = ~s(button[phx-click="add_artifact"][phx-value-key="inputs"])

      page =
        saved_build(
          view,
          conn,
          path,
          fn view ->
            add(view, inputs)
            add(view, inputs)
          end,
          %{}
        )

      select(page, "Build")
      rows = page |> element("#stage-inputs") |> render()
      assert rows =~ ~s(id="stage-inputs-1-required")

      recover(page, %{"inputs" => %{"0" => %{"required" => "false"}}})

      assert page |> element("#stage-inputs") |> render() == rows
    end

    test "on rows of the same shape, the form's values replace the stage's", %{
      view: view,
      conn: conn,
      path: path
    } do
      page =
        saved_build(view, conn, path, &add(&1, "#stage-add-entry"), %{
          "sequence" => %{"0" => %{"workflow" => "review-notes"}}
        })

      recover(page, %{
        "name" => "Ship",
        "sequence" => %{"0" => %{"workflow" => "check-links", "machine" => "gpu-large"}}
      })

      assert steps(page, "Ship") == [%{"workflow" => "check-links"}]
      assert has_element?(page, ~s(#stage-entry-0-machine option[value="gpu-large"][selected]))
    end

    test "after an unsaved Remove, the name still goes to the stage", %{
      view: view,
      conn: conn,
      path: path
    } do
      page =
        saved_build(
          view,
          conn,
          path,
          fn view ->
            add(view, "#stage-add-entry")
            add(view, "#stage-add-entry")
          end,
          %{
            "sequence" => %{
              "0" => %{"workflow" => "review-notes"},
              "1" => %{"workflow" => "check-links"}
            }
          }
        )

      recover(page, %{"name" => "Ship", "sequence" => %{"0" => %{"workflow" => "check-links"}}})

      assert steps(page, "Ship") == [
               %{"workflow" => "review-notes"},
               %{"workflow" => "check-links"}
             ]
    end

    test "are ignored without a stage of that id in the draft", %{view: view} do
      before = names(view)

      for params <- [%{"id" => "st_0000000000", "name" => "Ship"}, %{"name" => "Ship"}] do
        render_hook(view, "edit_stage", %{"stage" => params})
        assert names(view) == before
        assert canvas_view(view)["selected"] == id_of("Explore")
      end
    end
  end

  describe "the stage form's boxes and folds" do
    # Build, with a workflow, then a loop of the workflows `names`.
    defp build_with_loop(view, names) do
      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()

      for _name <- tl(names) do
        view |> element(~s(#stage-loop-1 button[phx-click="add_entry"])) |> render_click()
      end

      body = names |> Enum.with_index() |> Map.new(fn {n, j} -> {"#{j}", %{workflow: n}} end)
      view |> form("#stage-form", stage: %{sequence: %{"1" => %{body: body}}}) |> render_change()
    end

    defp offsets(html, markers), do: Enum.map(markers, &(:binary.match(html, &1) |> elem(0)))

    defp fold(view, entry) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s{details[id^="#{entry}-settings-"]})
    end

    test "the boxes come in the order a stage works, each with a heading under the panel's", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      form_html = view |> element("#stage-form") |> render()

      inputs_sequence_outputs_gate = ~w(id="stage-inputs" id="stage-sequence"
                                        id="stage-outputs" id="stage-gate")

      assert offsets(form_html, ["id=\"stage-name\"" | inputs_sequence_outputs_gate]) ==
               Enum.sort(offsets(form_html, ["id=\"stage-name\"" | inputs_sequence_outputs_gate]))

      for {box, title} <- [
            {"inputs", "Inputs"},
            {"sequence", "Sequence"},
            {"outputs", "Outputs"},
            {"gate", "Gate"}
          ] do
        assert has_element?(view, "section#stage-#{box}.q-sect-side > header h3", title)
      end

      # Each Add sits on the heading row of its box, and the gate's choices stay a group.
      assert has_element?(view, "#stage-inputs > header #stage-add-inputs")
      assert has_element?(view, "#stage-sequence > header #stage-add-entry")
      assert has_element?(view, "#stage-sequence > header #stage-add-loop")
      assert has_element?(view, "#stage-outputs > header #stage-add-outputs")
      assert has_element?(view, "#stage-gate fieldset > legend.sr-only", "Gate")
      refute has_element?(view, "#stage-panel [role=dialog]")
      refute has_element?(view, "#stage-panel dialog")
    end

    test "a row's fold starts closed in a native summary, with Change and Close for each state",
         %{
           conn: conn,
           path: path
         } do
      {:ok, view, _html} = live(conn, path)
      explore = id_of("Explore")
      details = ~s{details#stage-entry-0-settings-#{explore}}

      # Closed, and the fold's id includes the stage's, so an open state stays with its stage.
      assert has_element?(view, details <> ".q-tool.group:not([open])")

      assert has_element?(
               view,
               details <> " > summary",
               "Machine type: Workspace default (Standard)"
             )

      # The summary is the control: native, so a key and a tap work, with no hover. Each word
      # shows in one state only.
      assert has_element?(view, details <> " > summary .group-open\\:hidden", "Change")
      assert has_element?(view, details <> " > summary .hidden.group-open\\:inline", "Close")

      # The canvas's pan key is Space. Without this class, Space did nothing in a browser.
      assert has_element?(view, details <> " > summary.nokey")

      # A patch leaves `open` as the browser has it, so a change elsewhere keeps a row open.
      assert fold(view, "stage-entry-0") |> LazyHTML.attribute("phx-mounted") |> hd() =~
               "ignore_attrs"

      # Inside the fold: the field and the words for the check.
      assert has_element?(view, details <> " #stage-entry-0-machine")
      assert has_element?(view, details <> ~s{ [data-mark="listed"]}, "A stage can run it")

      # On the row, the check alone, with its words for a screen reader and as a title. A
      # phone reaches the words by opening the row.
      assert has_element?(
               view,
               ~s{#stage-entry-0-workflow-mark[data-mark="listed"][title="A stage can run it"] .sr-only},
               "A stage can run it"
             )

      refute has_element?(view, details <> " #stage-entry-0-workflow-mark")

      # Another stage has other folds.
      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      refute has_element?(view, details)
      assert has_element?(view, ~s{details#stage-entry-0-settings-#{id_of("Build")}})
    end

    test "a row's fold has the picker: the default, then the instance's types", %{
      conn: conn,
      path: path
    } do
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      picker = ~s{details[id^="stage-entry-0-settings-"] select#stage-entry-0-machine}

      assert has_element?(view, picker <> " option[value='']", "Workspace default (Standard)")
      assert has_element?(view, picker <> " option[value=standard]", "Standard: 2 vCPUs, 4 GiB")
      assert has_element?(view, picker <> " option[value=large]", "Large: 4 vCPUs, 16 GiB")
    end

    test "a key no machine type has: the notice beside the picker, the line when closed", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      # A new instance has the type browser; this one has none.
      remove_machine_types(["browser"])
      version = Processes.current(scope.workspace)

      document =
        put_in(
          version.document,
          ["stages", Access.at(0), "sequence", Access.at(0), "machine"],
          "browser"
        )

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      [%{"workflow" => workflow} | _rest] = hd(document["stages"])["sequence"]
      name = Apiary.Stages.workflow_name(Apiary.Stages.workflow_names(scope.workspace), workflow)
      {:ok, view, _html} = live(conn, path)
      summary = ~s{details[id^="stage-entry-0-settings-"] > summary}

      assert has_element?(view, summary, "Machine type: Workspace default (Standard)")
      assert has_element?(view, summary, "Pick a machine type: no type has the key browser.")
      assert has_element?(view, "#stage-entry-0-missing-line.group-open\\:hidden")

      assert view
             |> element("#stage-entry-0-missing")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.text()
             |> String.split()
             |> Enum.join(" ") ==
               "#{name}: pick a machine type. The process.yaml this workspace was made from sets machine: browser, and this Qory Apiary has no machine type with the key browser. Until you pick one, #{name} runs on the default type, Standard."

      # The picker keeps the key, with the words of the type the runs start on.
      assert has_element?(
               view,
               "#stage-entry-0-machine option[value=browser][selected]",
               "Workspace default (Standard)"
             )

      # A save keeps the key; a type with the key ends the notice.
      view |> form("#stage-form", stage: %{name: "Explore two"}) |> render_change()
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice")
      assert has_element?(view, "#stage-entry-0-missing")

      machine_type_fixture(key: "browser", name: "Browser tests")
      {:ok, view, _html} = live(conn, path)
      refute has_element?(view, "#stage-entry-0-missing")
      assert has_element?(view, summary, "Machine type: Browser tests")
    end

    test "a key no machine type has: a member reads the fact in the line, and in the notice only the type runs start on",
         %{
           path: path,
           scope: scope
         } do
      remove_machine_types(["browser"])
      version = Processes.current(scope.workspace)

      document =
        put_in(
          version.document,
          ["stages", Access.at(0), "sequence", Access.at(0), "machine"],
          "browser"
        )

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      %{user: user} = member_fixture(scope)
      [%{"workflow" => workflow} | _rest] = hd(document["stages"])["sequence"]
      name = Apiary.Stages.workflow_name(Apiary.Stages.workflow_names(scope.workspace), workflow)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)

      # The line stays while the fold is open: the notice in the fold does not say it.
      line = "#stage-entry-0-missing-line"
      assert has_element?(view, line, "No machine type has the key browser.")
      refute has_element?(view, "#{line}.group-open\\:hidden")

      # The notice has only the type the runs start on: no step, and no word of picking.
      assert view
             |> element("#stage-entry-0-missing")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.text()
             |> String.split()
             |> Enum.join(" ") ==
               "#{name} runs on the default type, Standard."

      refute render(view) =~ "Pick a machine type"
      assert has_element?(view, "#stage-entry-0-machine[disabled]")
    end

    test "the closed line shows the row's machine type, else the stage's default", %{
      conn: conn,
      path: path
    } do
      machine_type_fixture(key: "large")
      machine_type_fixture(key: "medium")
      {:ok, view, _html} = live(conn, path)

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "large"}}})
      |> render_change()

      assert has_element?(
               view,
               ~s{details[id^="stage-entry-0-settings-"] > summary},
               "Machine type: Large"
             )

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: ""}}})
      |> render_change()

      assert has_element?(
               view,
               ~s{details[id^="stage-entry-0-settings-"] > summary},
               "Machine type: Workspace default (Standard)"
             )

      details(view, path)
      view |> form("#stages-process-form", process: %{machine: "medium"}) |> render_change()
      stages_tab(view, path)

      assert has_element?(
               view,
               ~s{details[id^="stage-entry-0-settings-"] > summary},
               "Machine type: Workspace default (Medium)"
             )
    end

    # A stage Build whose sequence is `entries`, saved as the current version.
    defp build_with!(scope, entries) do
      document = Processes.default_document("software")
      at = Enum.find_index(document["stages"], &(&1["name"] == "Build"))
      document = put_in(document, ["stages", Access.at(at), "sequence"], entries)
      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      :ok
    end

    defp access_line(view, entry),
      do:
        view
        |> element("#stage-entry-#{entry}-access")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.trim()

    test "a row shows the harness's access level as one read-only line", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      # The Explore stage's first workflow, which the Qory harness's stack declares read.
      assert has_element?(
               view,
               "p#stage-entry-0-access",
               "Access: Read only (set by the harness)"
             )

      assert access_line(view, 0) == "Access: Read only (set by the harness)"

      # No fold, no Change, no field: the level is set by the harness, or in process.yaml.
      refute has_element?(view, ~s{details[id^="stage-entry-0-access"]})
      refute has_element?(view, "#stage-entry-0-access button, #stage-entry-0-access a")
      refute has_element?(view, ~s{select[name$="[access]"]})
      refute has_element?(view, ~s{[name$="[access]"]})
    end

    test "a save writes no access of its own, and keeps the entry's from process.yaml", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      build_with!(scope, [
        %{"workflow" => "plan-the-build", "access" => "read"},
        %{"workflow" => "write-checks"}
      ])

      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "standard"}}})
      |> render_change()

      view |> element("#stages-save") |> render_click()

      build =
        Enum.find(Processes.stages(Processes.current(scope.workspace)), &(&1["name"] == "Build"))

      assert build["sequence"] == [
               %{"workflow" => "plan-the-build", "access" => "read", "machine" => "standard"},
               %{"workflow" => "write-checks"}
             ]
    end

    test "a type of 64 characters beside an empty stage name has no mark", %{
      conn: conn,
      path: path
    } do
      long = String.duplicate("a", 64)
      machine_type_fixture(key: long)
      {:ok, view, _html} = live(conn, path)

      view
      |> form("#stage-form", stage: %{name: "", sequence: %{"0" => %{machine: long}}})
      |> render_change()

      view |> element("#stages-save") |> render_click()

      assert has_element?(view, "#stage-panel", "Give every stage a name")
      refute has_element?(view, "[data-machine-error]")
    end

    test "a stored type that breaks the schema's pattern is marked on its closed row", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      version = Processes.current(scope.workspace)

      document =
        put_in(
          version.document,
          ["stages", Access.at(0), "sequence", Access.at(0), "machine"],
          "gpu.large"
        )

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      {:ok, view, _html} = live(conn, path)

      view |> form("#stage-form", stage: %{name: "Explore two"}) |> render_change()
      view |> element("#stages-save") |> render_click()

      assert has_element?(view, "[data-save-error]", "Explore two: fix the fields marked below.")
      refute has_element?(view, "[data-save-error]", "a value is not valid")

      assert has_element?(
               view,
               ~s{details[id^="stage-entry-0-settings-"]:not([open]) > summary [data-machine-error]},
               "Choose a machine type from the list."
             )
    end

    test "a default picked on a document with no machine stays in the draft", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      machine_type_fixture(key: "large")

      document =
        scope.workspace
        |> Processes.current()
        |> Map.fetch!(:document)
        |> Map.delete("machine")
        |> put_in(["stages", Access.at(0), "description"], "No default machine type.")

      {:ok, version} = Processes.save(scope, scope.workspace, document)
      refute Map.has_key?(version.document, "machine")

      {:ok, view, _html} = live(conn, path)
      details(view, path)
      view |> form("#stages-process-form", process: %{machine: "large"}) |> render_change()

      assert has_element?(view, "#stages-machine option[value=large][selected]")
    end

    test "after a save the picker keeps a removed type only on the row that has it", %{
      conn: conn,
      path: path
    } do
      machine_type_fixture(key: "gone")
      {:ok, view, _html} = live(conn, path)
      remove_machine_types(~w(gone))
      view |> element("#stage-add-entry") |> render_click()

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "gone"}}})
      |> render_change()

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice")

      assert has_element?(
               view,
               "#stage-entry-0-machine option[value=gone][selected]",
               "Workspace default (Standard)"
             )

      assert has_element?(view, "#stage-entry-1-machine")
      refute has_element?(view, "#stage-entry-1-machine option[value=gone]")

      view
      |> form("#stage-form", stage: %{sequence: %{"0" => %{machine: "standard"}}})
      |> render_change()

      refute has_element?(view, "#stage-entry-0-machine option[value=gone]")
    end

    test "a refused machine type shows on a closed row and at its field, until the value changes",
         %{conn: conn, path: path} do
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      build_with_loop(view, ~w(explore-a-ticket explore-a-ticket))
      error = "Choose a machine type from the list."

      # A value that breaks the schema's pattern, as a recovered form can have it.
      render_hook(view, "edit_stage", %{
        "stage" => %{
          "id" => id_of("Build"),
          "sequence" => %{
            "0" => %{},
            "1" => %{"body" => %{"0" => %{}, "1" => %{"machine" => "Gone"}}}
          }
        }
      })

      # Before a save, as before: the form takes the value.
      refute has_element?(view, "[data-machine-error]")

      view |> element("#stages-save") |> render_click()

      # Above the canvas, as before, and on the summary line, which a closed fold shows.
      assert has_element?(view, "[data-save-error]")

      assert has_element?(
               view,
               ~s{details[id^="stage-entry-1-1-settings-"]:not([open]) > summary [data-machine-error]},
               error
             )

      # At the field, for an open fold.
      assert has_element?(view, ~s(#stage-entry-1-1-machine[aria-invalid="true"]))
      assert has_element?(view, "#stage-entry-1-1-machine-error", error)

      # On no other row.
      refute has_element?(view, ~s{details[id^="stage-entry-1-0-settings-"] [data-machine-error]})
      refute has_element?(view, ~s{details[id^="stage-entry-0-settings-"] [data-machine-error]})

      # A change of the value ends the row's error.
      view
      |> form("#stage-form", stage: %{sequence: %{"1" => %{body: %{"1" => %{machine: "large"}}}}})
      |> render_change()

      refute has_element?(view, "[data-machine-error]")
      refute has_element?(view, "#stage-entry-1-1-machine-error")
    end

    test "a machine type shows as refused only after a save refused it, on any stage", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)

      render_hook(view, "edit_stage", %{
        "stage" => %{"id" => id_of("Explore"), "sequence" => %{"0" => %{"machine" => "Gone"}}}
      })

      select(view, "Build")
      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stages-save") |> render_click()

      # The selected stage, Build, has no such row, so the stage that has one is selected.
      assert canvas_view(view)["selected"] == id_of("Explore")
      assert has_element?(view, ~s{#stage-entry-0 summary [data-machine-error]})

      # Discard forgets the refused value: the same value in an `edit_stage` event, as one sent
      # before the page's patch arrives, shows nothing before a save.
      view |> element("#stages-discard") |> render_click()

      render_hook(view, "edit_stage", %{
        "stage" => %{"id" => id_of("Explore"), "sequence" => %{"0" => %{"machine" => "Gone"}}}
      })

      refute has_element?(view, "[data-machine-error]")
    end

    test "errors on the fields of a row stay visible: a workflow's name and a loop's rounds", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      build_with_loop(view, ~w(explore-a-ticket explore-a-ticket))

      change_stage(view, %{
        "sequence" => %{
          "0" => %{"workflow" => "Not Valid"},
          "1" => %{"rounds" => "40", "body" => %{"0" => %{"workflow" => "Not Valid"}}}
        }
      })

      # Outside any fold.
      assert has_element?(view, "#stage-entry-0 > div:first-child", "Write a workflow name")
      assert has_element?(view, "#stage-entry-1-0 > div:first-child", "Write a workflow name")
      assert has_element?(view, "#stage-loop-1 .q-stage-rounds", "Give the loop 1 to 10 rounds.")
    end

    test "every field of the form reaches the saved document", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      for name <- ~w(small medium large), do: machine_type_fixture(key: name)
      {:ok, view, _html} = live(conn, path)
      build_with_loop(view, ~w(explore-a-ticket explore-a-ticket))
      view |> element("#stage-add-inputs") |> render_click()
      view |> element("#stage-add-outputs") |> render_click()

      [type | _rest] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#stage-outputs-0-type option")
        |> LazyHTML.attribute("value")

      view
      |> form("#stage-form",
        stage: %{
          name: "Make",
          sequence: %{
            "0" => %{workflow: "explore-a-ticket", machine: "small"},
            "1" => %{
              rounds: "5",
              body: %{
                "0" => %{machine: "medium"},
                "1" => %{workflow: "explore-a-ticket", machine: "large"}
              }
            }
          },
          inputs: %{"0" => %{type: type, required: "false"}},
          outputs: %{"0" => %{type: type, required: "true"}},
          gate: %{kind: "none"}
        }
      )
      |> render_change()

      assert has_element?(view, "#stages-dirty", "Unsaved changes")
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 2.")

      saved = Processes.current(scope.workspace).document
      stage = Enum.find(Processes.stages(saved), &(&1["name"] == "Make"))

      assert stage["sequence"] == [
               %{"workflow" => "explore-a-ticket", "machine" => "small"},
               %{
                 "loop" => %{
                   "rounds" => 5,
                   "body" => [
                     %{"workflow" => "explore-a-ticket", "machine" => "medium"},
                     %{"workflow" => "explore-a-ticket", "machine" => "large"}
                   ]
                 }
               }
             ]

      assert [%{"type" => ^type, "required" => false}] = stage["inputs"]
      assert [%{"type" => ^type, "required" => true}] = stage["outputs"]
      assert stage["gate"]["kind"] == "none"

      # The form adds no image field, at any level of the document or on the page.
      refute saved |> Jason.encode!() |> String.contains?("image")
      select(view, "Make")
      html = view |> element("#stage-panel") |> render()
      refute html =~ "[image]"
      refute html =~ "Browser image"
    end

    test "one workflow has one row, with one fold and Remove", %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)

      assert has_element?(view, "#stage-entry-0")
      refute has_element?(view, "#stage-entry-1")
      refute has_element?(view, "#stage-entry-0.border-t")
      assert fold(view, "stage-entry-0") |> Enum.count() == 1
      assert has_element?(view, ~s(#stage-entry-0 button[phx-click="remove_entry"]), "Remove")

      # The field keeps its name for a screen reader, with no visible label.
      assert has_element?(view, ~s(#stage-entry-0-workflow[aria-label="Workflow"]))
      refute has_element?(view, ~s(#stage-entry-0 label[for="stage-entry-0-workflow"]))
    end

    test "a loop of several: a row and a fold each, and adding and removing keep working", %{
      conn: conn,
      path: path
    } do
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      build_with_loop(view, ~w(explore-a-ticket explore-a-ticket explore-a-ticket))

      for j <- 0..2 do
        assert fold(view, "stage-entry-1-#{j}") |> Enum.count() == 1

        assert has_element?(
                 view,
                 ~s(#stage-loop-1 #stage-entry-1-#{j} button[phx-click="remove_entry"])
               )
      end

      refute has_element?(view, "#stage-entry-1-0.border-t")
      assert has_element?(view, "#stage-entry-1-1.border-t")

      # A picked machine type stays through an add, and a remove moves its row up.
      view
      |> form("#stage-form", stage: %{sequence: %{"1" => %{body: %{"2" => %{machine: "large"}}}}})
      |> render_change()

      view |> element(~s(#stage-loop-1 button[phx-click="add_entry"])) |> render_click()
      assert has_element?(view, "#stage-entry-1-2-machine option[value=large][selected]")
      assert has_element?(view, "#stage-entry-1-3")

      view
      |> element(~s(#stage-entry-1-0 button[phx-click="remove_entry"]))
      |> render_click()

      assert has_element?(view, "#stage-entry-1-1-machine option[value=large][selected]")
      refute has_element?(view, "#stage-entry-1-3")

      for j <- [1, 1] do
        view
        |> element(~s(#stage-entry-1-#{j} button[phx-click="remove_entry"]))
        |> render_click()
      end

      # A loop of one shows no Remove on its row. Remove loop keeps the workflow.
      refute has_element?(view, ~s(#stage-entry-1-0 button[phx-click="remove_entry"]))
      view |> element(~s(#stage-loop-1 button[phx-click="remove_loop"])) |> render_click()
      refute has_element?(view, "#stage-loop-1")
      assert has_element?(view, "#stage-entry-1")
      assert has_element?(view, "#stage-entry-1.border-t")
    end

    test "a workflow that the harness does not list keeps its words on the row", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)

      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "not-in-the-list"}}})

      assert has_element?(
               view,
               ~s{#stage-entry-0 > div:first-child [data-mark="missing"].w-full},
               "Not in the harness"
             )

      refute has_element?(view, ~s{#stage-entry-0-workflow-mark .sr-only})
      refute has_element?(view, ~s{details[id^="stage-entry-0-settings-"] [data-mark]})
    end

    test "a stage with no workflow shows No workflow, and offers the Add buttons", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      assert has_element?(view, "#stage-sequence", "No workflow")
      assert has_element?(view, "#stage-sequence #stage-add-entry")
      refute has_element?(view, "#stage-sequence details")
    end
  end

  describe "a workflow's return (choice 10)" do
    # Verify with capture-demos, then verify-a-ticket, which returns to Build on changes
    # requested, with `key` as its return key (none for nil); saved as the current version.
    setup %{scope: scope} do
      build = id_of("Build")
      verify = id_of("Verify")

      returning = fn key ->
        document = Processes.current(scope.workspace).document

        stages =
          Enum.map(document["stages"], fn
            %{"id" => ^verify} = stage ->
              %{
                stage
                | "sequence" => [
                    %{"workflow" => "capture-demos"},
                    Map.merge(
                      %{"workflow" => "verify-a-ticket"},
                      if(key, do: %{"return" => key}, else: %{})
                    )
                  ]
              }

            stage ->
              stage
          end)

        {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      end

      %{build: build, verify: verify, returning: returning}
    end

    defp verify_entry(scope, verify) do
      stage = Processes.stage(Processes.current(scope.workspace), verify)
      Enum.at(stage["sequence"], 1)
    end

    test "the fold of an entry with the key: its stage, its most returns and the line", %{
      conn: conn,
      path: path,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      fold = "details[id^=stage-entry-1-return-]"
      assert has_element?(view, fold, "On changes requested: return to Build, at most 2 returns")

      assert has_element?(
               view,
               "#{fold} label[for=stage-entry-1-return]",
               "On changes requested, return to"
             )

      assert has_element?(view, "#{fold} label[for=stage-entry-1-returns]", "Returns at most")

      assert has_element?(
               view,
               "#{fold} p",
               "At the third return, Qory Apiary escalates to a member."
             )

      assert has_element?(
               view,
               "input#stage-entry-1-returns[type=number][min='1'][max='10'][value='2']"
             )

      # The stages before Verify, in order, after Do not return, then Verify itself.
      assert workflow_options(view, "stage-entry-1-return") == [
               {"", false},
               {id_of("Explore"), false},
               {id_of("Shape"), false},
               {build, true},
               {id_of("Verify"), false}
             ]

      assert has_element?(view, "select#stage-entry-1-return option[value='']", "Do not return")

      assert has_element?(
               view,
               "select#stage-entry-1-return option[value='#{id_of("Verify")}']",
               "This stage, from the start"
             )

      # An entry with no key has the fold with Do not return picked, and an entry in a loop
      # has none (the next tests).
      assert has_element?(
               view,
               "details[id^=stage-entry-0-return-] summary",
               "On changes requested: do not return"
             )

      # The first stage has the fold too, with no key.
      select(view, "Explore")

      assert has_element?(
               view,
               "details[id^=stage-entry-0-return-] summary",
               "On changes requested: do not return"
             )
    end

    test "each workflow outside a loop has the return select, in the first stage too; a loop's has none",
         %{
           conn: conn,
           path: path,
           scope: scope,
           build: build,
           returning: returning
         } do
      returning.(%{"stage" => build})
      document = Processes.current(scope.workspace).document
      explore = id_of("Explore")
      shape = id_of("Shape")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => ^explore} = stage ->
            %{stage | "sequence" => [%{"workflow" => "plan-a-ticket"}]}

          %{"id" => ^shape} = stage ->
            %{
              stage
              | "sequence" => [
                  %{"workflow" => "shape-a-ticket"},
                  %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "check-a-ticket"}]}}
                ]
            }

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      {:ok, view, _html} = live(conn, path)

      # The first stage has the fold too, with This stage, from the start, as its only
      # stage to return to.
      select(view, "Explore")
      assert has_element?(view, "details[id^=stage-entry-0-return-]")
      assert workflow_options(view, "stage-entry-0-return") == [{"", true}, {explore, false}]

      assert has_element?(
               view,
               "select#stage-entry-0-return option[value='#{explore}']",
               "This stage, from the start"
             )

      # Shape: Explore is earlier. The workflow has the fold with it, and the loop's workflow
      # has the fold with Shape alone.
      select(view, "Shape")
      assert has_element?(view, "details[id^=stage-entry-0-return-]")
      refute has_element?(view, "details[id^=stage-entry-1-return-]")
      assert has_element?(view, "details[id^=stage-entry-1-0-return-]")
      assert workflow_options(view, "stage-entry-1-0-return") == [{"", true}, {shape, false}]

      assert workflow_options(view, "stage-entry-0-return") ==
               [{"", true}, {explore, false}, {shape, false}]

      # Verify: the entry with no key and the entry with one offer the same options, in order.
      select(view, "Verify")

      for entry <- 0..1 do
        assert workflow_options(view, "stage-entry-#{entry}-return") |> Enum.map(&elem(&1, 0)) ==
                 ["", explore, shape, build, id_of("Verify")]
      end

      assert has_element?(view, "select#stage-entry-0-return option[value=''][selected]")
      assert has_element?(view, "select#stage-entry-1-return option[value='#{build}'][selected]")
    end

    test "with Do not return the fold has only the select; a stage sets the key and the limit 2",
         %{
           conn: conn,
           path: path,
           scope: scope,
           build: build,
           verify: verify,
           returning: returning
         } do
      returning.(nil)
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      fold = "details[id^=stage-entry-0-return-]"
      assert has_element?(view, "#{fold} summary", "On changes requested: do not return")

      assert has_element?(
               view,
               "#{fold} label[for=stage-entry-0-return]",
               "On changes requested, return to"
             )

      assert has_element?(view, "#{fold} select#stage-entry-0-return")
      refute has_element?(view, "#{fold} input")
      refute has_element?(view, "#{fold} label[for=stage-entry-0-returns]")
      refute has_element?(view, "#{fold} p")

      change_stage(view, %{"sequence" => %{"0" => %{"return" => build}}})

      assert has_element?(
               view,
               "#{fold} summary",
               "On changes requested: return to Build, at most 2 returns"
             )

      assert has_element?(view, "#{fold} input#stage-entry-0-returns[type=number][value='2']")

      assert has_element?(
               view,
               "#{fold} p",
               "At the third return, Qory Apiary escalates to a member."
             )

      assert has_element?(view, "select#stage-entry-0-return option[value='#{build}'][selected]")

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      stage = Processes.stage(Processes.current(scope.workspace), verify)
      assert Enum.at(stage["sequence"], 0)["return"] == %{"stage" => build}

      # Do not return again removes the key and the fold's field and line.
      select(view, "Verify")
      change_stage(view, %{"sequence" => %{"0" => %{"return" => ""}}})
      assert has_element?(view, "#{fold} summary", "On changes requested: do not return")
      refute has_element?(view, "#{fold} input")
      refute has_element?(view, "#{fold} p")
    end

    test "a saved key to the entry's stage renders in the fold with that stage picked",
         %{conn: conn, path: path, verify: verify, returning: returning} do
      returning.(%{"stage" => verify})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(view, "details[id^=stage-entry-1-return-] summary")
      assert has_element?(view, "select#stage-entry-1-return option[value='#{verify}'][selected]")
    end

    test "the key survives an edit of its entry, a rename of its workflow included", %{
      conn: conn,
      path: path,
      scope: scope,
      build: build,
      verify: verify,
      returning: returning
    } do
      returning.(%{"stage" => build, "limit" => 2})
      machine_type_fixture(key: "large")
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      change_stage(view, %{
        "sequence" => %{
          "0" => %{"workflow" => "capture-demos"},
          "1" => %{"workflow" => "check-a-ticket", "machine" => "large"}
        }
      })

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      assert verify_entry(scope, verify) == %{
               "workflow" => "check-a-ticket",
               "machine" => "large",
               "return" => %{"stage" => build, "limit" => 2}
             }

      # A draft that Draft edits keeps the key too.
      doc = Processes.current(scope.workspace).document
      stage = Processes.stage(doc, verify)

      edited =
        Draft.apply_form(stage, %{
          "sequence" => %{"0" => %{"workflow" => "a"}, "1" => %{"workflow" => "b"}}
        })

      assert Enum.at(edited["sequence"], 1)["return"] == %{"stage" => build, "limit" => 2}
    end

    test "Returns at most and the stage change the key; Do not return removes it", %{
      conn: conn,
      path: path,
      scope: scope,
      build: build,
      verify: verify,
      returning: returning
    } do
      returning.(%{"stage" => build})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      change_stage(view, %{
        "sequence" => %{"1" => %{"return" => id_of("Shape"), "returns" => "3"}}
      })

      fold = "details[id^=stage-entry-1-return-]"
      assert has_element?(view, fold, "On changes requested: return to Shape, at most 3 returns")

      assert has_element?(
               view,
               "#{fold} p",
               "At the fourth return, Qory Apiary escalates to a member."
             )

      # A number outside 1 to 10 keeps the most returns the key has.
      change_stage(view, %{"sequence" => %{"1" => %{"returns" => "11"}}})
      assert has_element?(view, fold, "at most 3 returns")

      change_stage(view, %{"sequence" => %{"1" => %{"returns" => "1"}}})
      assert has_element?(view, fold, "On changes requested: return to Shape, at most 1 return")

      assert has_element?(
               view,
               "#{fold} p",
               "At the second return, Qory Apiary escalates to a member."
             )

      view |> element("#stages-save") |> render_click()

      assert verify_entry(scope, verify)["return"] == %{"stage" => id_of("Shape"), "limit" => 1}

      select(view, "Verify")
      change_stage(view, %{"sequence" => %{"1" => %{"return" => ""}}})
      assert has_element?(view, fold, "On changes requested: do not return")
      refute has_element?(view, "#{fold} input")
      view |> element("#stages-save") |> render_click()
      refute Map.has_key?(verify_entry(scope, verify), "return")
    end

    test "Returns at most outside 1 to 10 shows the error under the field, and Save saves 1 to 10",
         %{
           conn: conn,
           path: path,
           scope: scope,
           verify: verify,
           build: build,
           returning: returning
         } do
      returning.(%{"stage" => build})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")
      fold = "details[id^=stage-entry-1-return-]"
      assert_draft_number(view, "#stage-entry-1-returns")

      for text <- ["0", "11", ""] do
        change_stage(view, %{"sequence" => %{"1" => %{"returns" => text}}})
        assert has_element?(view, "#{fold} .q-stage-rounds", "Enter 1 to 10 returns.")
        assert has_element?(view, fold, "at most 2 returns")
        assert has_element?(view, "#stages-save[disabled]")
      end

      change_stage(view, %{"sequence" => %{"1" => %{"returns" => "4"}}})
      refute has_element?(view, fold, "Enter 1 to 10 returns.")
      assert has_element?(view, fold, "at most 4 returns")

      view |> element("#stages-save") |> render_click()
      assert verify_entry(scope, verify)["return"] == %{"stage" => build, "limit" => 4}
    end

    test "the first stage: a return to itself shows in the fold and on the card, saves, and a member sees it disabled",
         %{conn: conn, path: path, scope: scope} do
      explore = id_of("Explore")
      {:ok, view, _html} = live(conn, path)
      select(view, "Explore")
      change_stage(view, %{"sequence" => %{"0" => %{"return" => explore}}})

      assert has_element?(
               view,
               "details[id^=stage-entry-0-return-] summary",
               "On changes requested: return to this stage, from the start, at most 2 returns"
             )

      assert hd(steps(view, "Explore"))["returns"] ==
               "Returns to this stage, from the start, at most 2 times"

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      stage = Processes.stage(Processes.current(scope.workspace), explore)
      # The limit is the default, 2, which the key leaves out.
      assert hd(stage["sequence"])["return"] == %{"stage" => explore}

      %{user: user} = member_fixture(scope)
      {:ok, read_only, _html} = live(log_in_user(build_conn(), user), path)
      select(read_only, "Explore")

      # A member gets the same fold, with its field disabled.
      assert has_element?(
               read_only,
               "details[id^=stage-entry-0-return-] summary",
               "On changes requested: return to this stage, from the start, at most 2 returns"
             )

      assert has_element?(
               read_only,
               "select#stage-entry-0-return[disabled] option[value='#{explore}'][selected]",
               "This stage, from the start"
             )
    end

    test "a return to the workflow's stage: This stage, from the start, saved as it is", %{
      conn: conn,
      path: path,
      scope: scope,
      returning: returning
    } do
      verify = id_of("Verify")
      returning.(nil)
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")
      change_stage(view, %{"sequence" => %{"1" => %{"return" => verify}}})

      fold = "details[id^=stage-entry-1-return-]"

      assert has_element?(
               view,
               "#{fold} summary",
               "On changes requested: return to this stage, from the start, at most 2 returns"
             )

      assert has_element?(
               view,
               "select#stage-entry-1-return option[value='#{verify}'][selected]",
               "This stage, from the start"
             )

      refute has_element?(view, fold, "Pick")

      change_stage(view, %{"sequence" => %{"1" => %{"returns" => "1"}}})

      assert has_element?(
               view,
               "#{fold} summary",
               "On changes requested: return to this stage, from the start, at most 1 return"
             )

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      assert %{"return" => %{"stage" => ^verify, "limit" => 1}} = verify_entry(scope, verify)
    end

    # Verify with capture-demos, then a loop of plan-the-build and verify-a-ticket, which
    # has `key` as its return key (none for nil); saved as the current version.
    defp looping!(scope, key) do
      document = Processes.current(scope.workspace).document
      verify = id_of("Verify")

      body = [
        %{"workflow" => "plan-the-build"},
        Map.merge(%{"workflow" => "verify-a-ticket"}, if(key, do: %{"return" => key}, else: %{}))
      ]

      stages =
        Enum.map(document["stages"], fn
          %{"id" => ^verify} = stage ->
            %{
              stage
              | "sequence" => [
                  %{"workflow" => "capture-demos"},
                  %{"loop" => %{"rounds" => 3, "body" => body}}
                ]
            }

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    end

    defp loop_entry(scope, verify) do
      stage = Processes.stage(Processes.current(scope.workspace), verify)
      Enum.at(Enum.at(stage["sequence"], 1)["loop"]["body"], 1)
    end

    defp in_loop(fields), do: %{"sequence" => %{"1" => %{"body" => %{"1" => fields}}}}

    test "a workflow in a loop: the fold offers this stage only, with its most returns, and saves",
         %{conn: conn, path: path, scope: scope, verify: verify} do
      looping!(scope, nil)
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      fold = "details[id^=stage-entry-1-1-return-]"
      assert has_element?(view, "#{fold} summary", "On a request to go back: do not return")
      assert has_element?(view, "details[id^=stage-entry-1-0-return-]")

      # Do not return, then the workflow's stage: no earlier stage.
      assert workflow_options(view, "stage-entry-1-1-return") == [{"", true}, {verify, false}]
      assert has_element?(view, "select#stage-entry-1-1-return option[value='']", "Do not return")

      assert has_element?(
               view,
               "select#stage-entry-1-1-return option[value='#{verify}']",
               "This stage, from the start"
             )

      refute has_element?(view, "#{fold} label[for=stage-entry-1-1-returns]")
      refute Map.has_key?(Enum.at(steps(view, "Verify"), 1), "returns")

      change_stage(view, in_loop(%{"return" => verify}))

      assert has_element?(
               view,
               "#{fold} summary",
               "On a request to go back: return to this stage, from the start, at most 2 returns"
             )

      assert workflow_options(view, "stage-entry-1-1-return") == [{"", false}, {verify, true}]
      assert has_element?(view, "#{fold} label[for=stage-entry-1-1-returns]", "Returns at most")

      assert has_element?(
               view,
               "#{fold} label[for=stage-entry-1-1-return]",
               "On a request to go back, return to"
             )

      # A workflow outside the loop keeps the words of changes requested.
      assert has_element?(
               view,
               "label[for=stage-entry-0-return]",
               "On changes requested, return to"
             )

      assert has_element?(
               view,
               "details[id^=stage-entry-0-return-] summary",
               "On changes requested: do not return"
             )

      assert has_element?(
               view,
               "input#stage-entry-1-1-returns[type=number][min='1'][max='10'][value='2']"
             )

      assert has_element?(
               view,
               "#{fold} p",
               "At the third return, Qory Apiary escalates to a member."
             )

      # The card has the line under the workflow, in the loop.
      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               [nil, "Returns to this stage, from the start, at most 2 times"]

      assert card(view, "Verify")["label"] =~
               "a loop of plan-the-build, verify-a-ticket, at most 3 rounds. " <>
                 "verify-a-ticket: returns to this stage, from the start, at most 2 times. "

      # A number outside 1 to 10 shows the error under the field and keeps the limit.
      for text <- ["0", "11", ""] do
        change_stage(view, in_loop(%{"returns" => text}))
        assert has_element?(view, "#{fold} .q-stage-rounds", "Enter 1 to 10 returns.")
        assert has_element?(view, fold, "at most 2 returns")
        refute has_element?(view, "#stage-loop-1-rounds ~ *", "Enter 1 to 10 returns.")
      end

      change_stage(view, in_loop(%{"returns" => "1"}))
      refute has_element?(view, fold, "Enter 1 to 10 returns.")

      assert has_element?(
               view,
               "#{fold} summary",
               "On a request to go back: return to this stage, from the start, at most 1 return"
             )

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")
      assert loop_entry(scope, verify)["return"] == %{"stage" => verify, "limit" => 1}

      # Do not return removes the key.
      select(view, "Verify")
      change_stage(view, in_loop(%{"return" => ""}))
      assert has_element?(view, "#{fold} summary", "On a request to go back: do not return")
      view |> element("#stages-save") |> render_click()
      refute Map.has_key?(loop_entry(scope, verify), "return")
    end

    test "in a loop, a return to another stage shows what to pick, in the fold and for a save",
         %{conn: conn, path: path, scope: scope, build: build, verify: verify} do
      looping!(scope, %{"stage" => verify})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      # No option of the select is another stage: only a request made by hand sets one.
      change_stage(view, in_loop(%{"return" => build}))

      fold = "details[id^=stage-entry-1-1-return-]"

      assert has_element?(
               view,
               "#{fold} summary",
               "In a loop, pick this stage or Do not return."
             )

      chosen = "select#stage-entry-1-1-return option[value='#{build}'][selected][hidden]"
      assert has_element?(view, chosen)

      text = view |> element(fold) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

      assert [_before, _after] =
               String.split(text, "In a loop, pick this stage or Do not return.")

      view |> element("#stages-save") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "In a loop, pick this stage or Do not return."
             )

      refute has_element?(view, "[data-save-error]", "a value is not valid")
      assert loop_entry(scope, verify)["return"] == %{"stage" => verify}
    end

    test "Remove loop keeps the workflow's return, which is then a return outside a loop", %{
      conn: conn,
      path: path,
      scope: scope,
      verify: verify
    } do
      looping!(scope, %{"stage" => verify, "limit" => 3})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      view |> element(~s(#stage-loop-1 button[phx-click="remove_loop"])) |> render_click()

      assert has_element?(
               view,
               "details[id^=stage-entry-2-return-] summary",
               "On changes requested: return to this stage, from the start, at most 3 returns"
             )

      assert Enum.at(steps(view, "Verify"), 2) == %{
               "workflow" => "verify-a-ticket",
               "returns" => "Returns to this stage, from the start, at most 3 times"
             }

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      stage = Processes.stage(Processes.current(scope.workspace), verify)

      assert Enum.at(stage["sequence"], 2) ==
               %{"workflow" => "verify-a-ticket", "return" => %{"stage" => verify, "limit" => 3}}
    end

    test "a return to a removed stage shows what to pick, in the fold and for a save", %{
      conn: conn,
      path: path,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build})
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")
      view |> element("#stage-remove") |> render_click()
      select(view, "Verify")

      fold = "details[id^=stage-entry-1-return-]"

      assert has_element?(
               view,
               "#{fold} summary",
               "Pick this stage or an earlier one."
             )

      # The field keeps the removed stage with no words, outside the list: the sentence
      # shows once, as the fold's line.
      chosen = "select#stage-entry-1-return option[value='#{build}'][selected][hidden]"
      assert has_element?(view, chosen)

      assert view |> element(chosen) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() ==
               ""

      text = view |> element(fold) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
      refute text =~ build
      assert [_before, _after] = String.split(text, "Pick this stage or an earlier one.")

      # Another change of the form keeps the key.
      change_stage(view, %{"sequence" => %{"1" => %{"return" => build, "returns" => "1"}}})
      assert has_element?(view, "#{fold} summary", "Pick this stage or an earlier one.")

      view |> element("#stages-save") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "Pick this stage or an earlier one."
             )

      refute has_element?(view, "[data-save-error]", "a value is not valid")
    end
  end

  describe "a workflow's time limit" do
    # The field of Explore's first row, explore-a-ticket, with its form, its button and its
    # lines.
    @field "#stage-entry-0-time-limit"
    @form "#stage-entry-0-time-limit-form"
    @hint "15 to 1440 minutes. If you leave it empty, each session of this workflow stops after 180 minutes."
    @error "Enter 15 to 1440 minutes, or leave the field empty."

    defp limit(scope) do
      {:ok, limits} = TimeLimits.list_limits(scope)
      for %{target_id: nil} = l <- limits, into: %{}, do: {l.workflow, l.minutes}
    end

    defp change_limit(view, minutes),
      do: view |> element(@form) |> render_change(%{"time_limit" => %{"minutes" => minutes}})

    defp save_limit(view, minutes),
      do: view |> element(@form) |> render_submit(%{"time_limit" => %{"minutes" => minutes}})

    defp leave_limit(view, minutes),
      do: view |> element(@field) |> render_blur(%{"value" => minutes})

    test "with none saved: the default, an empty field, its hint, and nothing to save", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      summary = ~s{details[id^="stage-entry-0-settings-"] > summary}

      assert has_element?(view, summary, "Machine type: Workspace default (Standard)")

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-line",
               "Time limit: 180 minutes (default)"
             )

      assert has_element?(
               view,
               ~s{label[for="stage-entry-0-time-limit"]},
               "Time limit, in minutes"
             )

      # A text field with the numeric keyboard: a number field's text that is no number
      # reaches the page as an empty value.
      assert has_element?(view, ~s{#{@field}[type="text"][inputmode="numeric"][value=""]})
      assert has_element?(view, ~s{#{@field}[form="stage-entry-0-time-limit-form"]})
      assert has_element?(view, "#stage-entry-0-time-limit-hint", @hint)
      assert has_element?(view, "#stage-entry-0-time-limit-save[disabled]", "Save time limit")

      # The field is not in the stage's form: a change of it changes no draft.
      refute has_element?(view, "#stage-form #{@form}")
      change_limit(view, "240")
      assert has_element?(view, "#stages-save[disabled]")
      refute has_element?(view, "#stage-entry-0-time-limit-save[disabled]")
    end

    test "Save time limit writes the limit at once, outside the process, and an empty field clears it",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      versions = length(Processes.list_versions(scope.workspace))

      change_limit(view, "240")
      save_limit(view, "240")

      assert limit(scope) == %{"explore-a-ticket" => 240}
      assert length(Processes.list_versions(scope.workspace)) == versions
      assert has_element?(view, "#stages-save[disabled]")
      assert has_element?(view, "#stage-entry-0-time-limit-line", "Time limit: 240 minutes")
      refute has_element?(view, "#stage-entry-0-time-limit-line", "default")
      assert has_element?(view, "#stage-entry-0-time-limit-saved[role=status]", "Saved.")
      assert has_element?(view, "#stage-entry-0-time-limit-hint", @hint)
      assert has_element?(view, "#stage-entry-0-time-limit-save[disabled]")

      # The page loaded again shows the saved minutes in the field.
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, ~s{#{@field}[value="240"]})
      refute has_element?(view, "#stage-entry-0-time-limit-saved")

      change_limit(view, "")
      refute has_element?(view, "#stage-entry-0-time-limit-save[disabled]")
      save_limit(view, "")

      assert limit(scope) == %{}
      assert length(Processes.list_versions(scope.workspace)) == versions

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-line",
               "Time limit: 180 minutes (default)"
             )

      assert has_element?(view, "#stage-entry-0-time-limit-saved", "Saved.")
    end

    test "14 and 1441 minutes are refused with the panel's text, and nothing is saved", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, _} = TimeLimits.put_limit(scope, :workspace, "explore-a-ticket", 240)
      {:ok, view, _html} = live(conn, path)

      # Until the field first loses the focus, the disabled button alone shows the value is
      # not one to save; from then on, the error shows as the value changes.
      change_limit(view, "14")
      assert has_element?(view, "#stage-entry-0-time-limit-save[disabled]")
      refute has_element?(view, "#stage-entry-0-time-limit-error")

      for minutes <- ~w(14 1441 90.5 24x) do
        change_limit(view, minutes)
        assert has_element?(view, "#stage-entry-0-time-limit-save[disabled]")
        leave_limit(view, minutes)
        assert has_element?(view, "#stage-entry-0-time-limit-error", @error)
        assert has_element?(view, ~s{#{@field}.input-error[aria-invalid="true"]})
        refute has_element?(view, "#stage-entry-0-time-limit-hint")

        save_limit(view, minutes)
        assert has_element?(view, "#stage-entry-0-time-limit-error", @error)
        refute has_element?(view, "#stage-entry-0-time-limit-saved")
        assert has_element?(view, "#stage-entry-0-time-limit-line", "Time limit: 240 minutes")
        assert limit(scope) == %{"explore-a-ticket" => 240}
      end

      change_limit(view, "15")
      refute has_element?(view, "#stage-entry-0-time-limit-error")
      save_limit(view, "15")
      assert limit(scope) == %{"explore-a-ticket" => 15}
    end

    test "a member reads the limit on the fold's line and in a disabled field, and a save is refused",
         %{scope: scope} do
      %{user: user} = member_fixture(scope)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), user), workspace_path(scope, "/settings/workflows"))

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-line",
               "Time limit: 180 minutes (default)"
             )

      assert has_element?(view, ~s(#stage-entry-0-time-limit[disabled][value=""]))

      {:ok, _} = TimeLimits.put_limit(scope, :workspace, "explore-a-ticket", 240)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), user), workspace_path(scope, "/settings/workflows"))

      assert has_element?(view, "#stage-entry-0-time-limit-line", "Time limit: 240 minutes")
      refute has_element?(view, "#stage-entry-0-time-limit-line", "default)")
      assert has_element?(view, ~s(#stage-entry-0-time-limit[disabled][value="240"]))
      refute has_element?(view, "#stage-entry-0-time-limit-save")
      assert usable_controls(view) == []

      html =
        render_hook(view, "time_limit_save", %{
          "time_limit" => %{
            "row" => "#{id_of("Explore")}/stage-entry-0",
            "workflow" => "explore-a-ticket",
            "minutes" => "30"
          }
        })

      assert html =~ "Only owners and admins can change the stages."

      assert limit(scope) == %{"explore-a-ticket" => 240}
    end

    test "the hint of what to enter shows to a person who may set the limit, not to a member",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#stage-entry-0-time-limit-hint", @hint)
      assert has_element?(view, ~s{#{@field}[aria-describedby="stage-entry-0-time-limit-hint"]})

      %{user: user} = member_fixture(scope)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)

      assert has_element?(view, ~s{#{@field}[disabled]})
      refute has_element?(view, "#stage-entry-0-time-limit-hint")
      refute has_element?(view, ~s{#{@field}[aria-describedby]})
      refute render(view) =~ "If you leave it empty"
    end

    test "an admin saves a limit", %{path: path, scope: scope} do
      %{user: user} = member_fixture(scope, :admin)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)

      change_limit(view, "300")
      save_limit(view, "300")

      assert limit(scope) == %{"explore-a-ticket" => 300}
      assert has_element?(view, "#stage-entry-0-time-limit-saved", "Saved.")
    end

    test "a workflow in two rows and two stages has one limit, shown in each", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      twice = [%{"workflow" => "explore-a-ticket"}, %{"workflow" => "explore-a-ticket"}]

      document =
        Processes.default_document("software")
        |> Apiary.StagesFixtures.update_stage(id_of("Explore"), &Map.put(&1, "sequence", twice))
        |> Apiary.StagesFixtures.update_stage(
          id_of("Shape"),
          &Map.put(&1, "sequence", [%{"workflow" => "explore-a-ticket"}])
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)

      change_limit(view, "240")
      save_limit(view, "240")

      assert limit(scope) == %{"explore-a-ticket" => 240}

      for row <- ~w(stage-entry-0 stage-entry-1) do
        assert has_element?(view, "##{row}-time-limit-line", "Time limit: 240 minutes")
      end

      # The second row's field shows the saved minutes, with nothing to save.
      assert has_element?(view, ~s{#stage-entry-1-time-limit[value="240"]})
      assert has_element?(view, "#stage-entry-1-time-limit-save[disabled]")

      select(view, "Shape")
      assert has_element?(view, "#stage-entry-0-time-limit-line", "Time limit: 240 minutes")
      assert has_element?(view, ~s{#stage-entry-0-time-limit[value="240"]})
    end

    test "a workflow of the draft alone has a disabled field, no button, and a hint to save the stage first",
         %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)

      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "write-a-brief"}}})

      assert has_element?(view, ~s{#{@field}[disabled]})
      refute has_element?(view, "#stage-entry-0-time-limit-save")

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-hint",
               "Save the stage first to set this workflow's time limit."
             )

      refute has_element?(view, "#stage-entry-0-time-limit-hint", @hint)

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-line",
               "Time limit: 180 minutes (default)"
             )

      # Back to a workflow of the saved process, the field and its button come back.
      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "explore-a-ticket"}}})
      refute has_element?(view, ~s{#{@field}[disabled]})
      assert has_element?(view, "#stage-entry-0-time-limit-hint", @hint)
      assert has_element?(view, "#stage-entry-0-time-limit-save")
    end

    test "a draft row of a workflow with a time limit shows the default, and its save keeps the limit",
         %{conn: conn, path: path, scope: scope} do
      # A time limit set while the workflow is in no version.
      {:ok, _limit} = TimeLimits.put_limit(scope, :workspace, "write-a-brief", 45)
      {:ok, view, _html} = live(conn, path)

      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "write-a-brief"}}})

      assert has_element?(
               view,
               "#stage-entry-0-time-limit-line",
               "Time limit: 180 minutes (default)"
             )

      refute has_element?(view, ~s{#{@field}[value="45"]})

      # Saved, the workflow is in the process, which keeps its limit.
      view |> element("#stages-save") |> render_click()
      assert %{"write-a-brief" => 45} = limit(scope)

      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, ~s{#{@field}[value="45"]})
    end

    test "a row the stage does not show, or a workflow the saved process does not have, saves nothing",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      explore = id_of("Explore")

      for {row, workflow} <- [
            {"x/stage-entry-0", "explore-a-ticket"},
            {"#{explore}/stage-entry-9", "explore-a-ticket"},
            {"#{explore}/stage-entry-0", "implement-changes"},
            {"#{explore}/stage-entry-0", "Bad Name"}
          ] do
        html =
          render_hook(view, "time_limit_save", %{
            "time_limit" => %{"row" => row, "workflow" => workflow, "minutes" => "30"}
          })

        refute html =~ "Only owners and admins can change the stages.", "#{row} #{workflow}"
        refute has_element?(view, "#stage-entry-0-time-limit-saved")
      end

      # A workflow of the draft alone: a save sent anyway writes nothing.
      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "write-a-brief"}}})

      html =
        render_hook(view, "time_limit_save", %{
          "time_limit" => %{
            "row" => "#{explore}/stage-entry-0",
            "workflow" => "write-a-brief",
            "minutes" => "30"
          }
        })

      refute html =~ "Only owners and admins can change the stages."
      refute has_element?(view, "#stage-entry-0-time-limit-saved")
      assert limit(scope) == %{}
    end
  end

  describe "a member's panel" do
    setup %{scope: scope} do
      %{user: user} = member_fixture(scope)
      %{member: log_in_user(build_conn(), user)}
    end

    test "is the editor's panel: the same boxes, rows, folds and values, with no edit control",
         %{conn: conn, member: member, path: path, scope: scope} do
      {:ok, _version} = Processes.save(scope, scope.workspace, shown_document())
      {:ok, editor, _html} = live(conn, path)
      {:ok, view, _html} = live(member, path)

      for name <- names(view) do
        select(editor, name)
        select(view, name)

        # Every element of the editor's panel is in the member's, but for its buttons and
        # the time limits' hints of what to enter.
        editor_ids = panel_ids(editor, "#stage-panel [id]")
        member_ids = panel_ids(view, "#stage-panel [id]")
        assert member_ids -- editor_ids == [], name

        edit_only =
          panel_ids(editor, "#stage-panel button[id]") ++
            panel_ids(editor, "#stage-panel [id$='-time-limit-hint']")

        assert (editor_ids -- member_ids) -- edit_only == [], name

        # Each field shows the editor's value, disabled.
        assert panel_values(view) == panel_values(editor), name
        assert usable_controls(view) == [], name

        assert has_element?(view, "#stage-panel-title", name)
        refute has_element?(view, "#stage-panel-title", "Edit")
      end

      select(editor, "Build")
      select(view, "Build")

      # The four boxes, in the editor's order, with the workflows' rows and folds.
      html = view |> element("#stage-panel") |> render()
      markers = ~w(id="stage-inputs" id="stage-sequence" id="stage-outputs" id="stage-gate")
      assert offsets(html, markers) == Enum.sort(offsets(html, markers))
      assert has_element?(view, "#stage-loop-2 #stage-entry-2-0 details summary")

      assert has_element?(
               view,
               "#stage-entry-0 summary",
               "Machine type: Workspace default (Standard)"
             )

      # No Add, no Remove, no Change or Close, and a form that sends no change.
      assert has_element?(editor, "#stage-panel summary", "Change")

      for selector <-
            ~w(#stage-remove #stage-add-entry #stage-add-loop #stage-add-inputs #stage-add-outputs) do
        assert has_element?(editor, selector), selector
        refute has_element?(view, selector), selector
      end

      refute has_element?(view, "#stage-panel button")
      refute has_element?(view, "#stage-panel summary", "Change")
      refute has_element?(view, "#stage-panel summary", "Close")
      assert has_element?(editor, ~s(#stage-form[phx-change*="edit_stage"]))
      assert has_element?(view, "#stage-form")
      refute has_element?(view, "#stage-form[phx-change]")

      # The read-only list of the sequence is gone.
      refute has_element?(view, "#stage-panel ul")
      refute has_element?(view, "#stage-panel li")
    end
  end

  describe "a workflow's return on its card and in a member's panel (choice 10)" do
    # Verify with capture-demos, then verify-a-ticket, which returns to Build with `key`
    # (no return for nil).
    setup %{scope: scope} do
      build = id_of("Build")
      verify = id_of("Verify")

      returning = fn key ->
        document = Processes.current(scope.workspace).document

        stages =
          Enum.map(document["stages"], fn
            %{"id" => ^verify} = stage ->
              %{
                stage
                | "sequence" => [
                    %{"workflow" => "capture-demos"},
                    Map.merge(
                      %{"workflow" => "verify-a-ticket"},
                      if(key, do: %{"return" => key}, else: %{})
                    )
                  ]
              }

            stage ->
              stage
          end)

        {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      end

      %{user: user} = member_fixture(scope)
      %{build: build, returning: returning, member: log_in_user(build_conn(), user)}
    end

    test "a return to the workflow's stage, in the panel and on the card", %{
      member: conn,
      path: path,
      returning: returning
    } do
      verify = id_of("Verify")
      returning.(%{"stage" => verify})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1 summary",
               "On changes requested: return to this stage, from the start, at most 2 returns"
             )

      assert has_element?(
               view,
               "select#stage-entry-1-return[disabled] option[value='#{verify}'][selected]",
               "This stage, from the start"
             )

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               "Returns to this stage, from the start, at most 2 times"

      assert card(view, "Verify")["label"] =~
               "verify-a-ticket. Returns to this stage, from the start, at most 2 times."

      returning.(%{"stage" => verify, "limit" => 1})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1 summary",
               "On changes requested: return to this stage, from the start, at most 1 return"
             )

      assert has_element?(view, ~s(#stage-entry-1-returns[disabled][value="1"]))

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               "Returns to this stage, from the start, at most 1 time"
    end

    test "a member sees the return of a workflow in a loop, with nothing to change", %{
      member: conn,
      path: path,
      scope: scope
    } do
      verify = id_of("Verify")
      looping!(scope, %{"stage" => verify})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      fold = "details[id^=stage-entry-1-1-return-]"

      assert has_element?(
               view,
               "#{fold} summary",
               "On a request to go back: return to this stage, from the start, at most 2 returns"
             )

      refute has_element?(view, "#{fold} summary", "Change")

      assert has_element?(
               view,
               "select#stage-entry-1-1-return[disabled] option[value='#{verify}'][selected]",
               "This stage, from the start"
             )

      assert has_element?(view, ~s(#stage-entry-1-1-returns[disabled][value="2"]))

      # The loop's other workflow has the fold with Do not return, disabled too.
      assert has_element?(
               view,
               "details[id^=stage-entry-1-0-return-] summary",
               "On a request to go back: do not return"
             )

      assert has_element?(view, "select#stage-entry-1-0-return[disabled]")

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               [nil, "Returns to this stage, from the start, at most 2 times"]
    end

    test "the plural, in the panel and on the card; a workflow with none keeps its line", %{
      member: conn,
      path: path,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1 summary",
               "On changes requested: return to Build, at most 2 returns"
             )

      assert has_element?(
               view,
               "select#stage-entry-1-return[disabled] option[value='#{build}'][selected]",
               "Build"
             )

      assert has_element?(view, "#stage-entry-0 summary", "On changes requested: do not return")
      refute has_element?(view, "#stage-entry-0 summary", "return to")

      card = card(view, "Verify")

      assert steps(view, "Verify") == [
               %{"workflow" => "capture-demos"},
               %{
                 "workflow" => "verify-a-ticket",
                 "returns" => "Returns to Build, at most 2 times"
               }
             ]

      assert card["label"] =~ "verify-a-ticket. Returns to Build, at most 2 times."

      # No other card has a line for a return.
      for other <- canvas_view(view)["stages"],
          other["name"] != "Verify",
          lane <- other["lanes"] do
        refute Enum.any?(lane["sequence"], &Map.has_key?(&1, "returns"))
      end
    end

    test "a member reads the return and the saved time limit in the row's folds", %{
      member: conn,
      path: path,
      scope: scope,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build})
      {:ok, _} = TimeLimits.put_limit(scope, :workspace, "verify-a-ticket", 90)
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1 summary",
               "On changes requested: return to Build, at most 2 returns"
             )

      assert has_element?(view, "#stage-entry-1-time-limit-line", "Time limit: 90 minutes")

      {:ok, _} = TimeLimits.delete_limit(scope, :workspace, "verify-a-ticket")
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1-time-limit-line",
               "Time limit: 180 minutes (default)"
             )
    end

    test "a saved return shows in a fresh mount: the select for the editor, disabled for a member",
         %{conn: conn, member: member, path: path, build: build, returning: returning} do
      returning.(nil)
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")
      change_stage(view, %{"sequence" => %{"1" => %{"return" => build}}})
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      # A new mount reads the saved version, not the draft of the first page.
      {:ok, fresh, _html} = live(conn, path)
      select(fresh, "Verify")

      assert workflow_options(fresh, "stage-entry-1-return") |> Enum.filter(&elem(&1, 1)) == [
               {build, true}
             ]

      assert has_element?(
               fresh,
               "select#stage-entry-1-return option[value='#{build}'][selected]",
               "Build"
             )

      {:ok, read_only, _html} = live(member, path)
      select(read_only, "Verify")

      assert has_element?(
               read_only,
               "select#stage-entry-1-return[disabled] option[value='#{build}'][selected]",
               "Build"
             )

      assert has_element?(
               read_only,
               "#stage-entry-1 summary",
               "On changes requested: return to Build, at most 2 returns"
             )
    end

    test "the singular, at a limit of 1", %{
      member: conn,
      path: path,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build, "limit" => 1})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert has_element?(
               view,
               "#stage-entry-1 summary",
               "On changes requested: return to Build, at most 1 return"
             )

      refute has_element?(view, "#stage-entry-1 summary", "1 returns")
      assert has_element?(view, ~s(#stage-entry-1-returns[disabled][value="1"]))

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               "Returns to Build, at most 1 time"
    end

    test "the card follows the draft, and a return to a removed stage has no line", %{
      conn: conn,
      path: path,
      build: build,
      returning: returning
    } do
      returning.(%{"stage" => build, "limit" => 3})
      {:ok, view, _html} = live(conn, path)
      select(view, "Verify")

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               "Returns to Build, at most 3 times"

      change_stage(view, %{"sequence" => %{"1" => %{"return" => id_of("Shape")}}})

      assert Enum.at(steps(view, "Verify"), 1)["returns"] ==
               "Returns to Shape, at most 3 times"

      change_stage(view, %{"sequence" => %{"1" => %{"return" => ""}}})
      assert steps(view, "Verify") |> Enum.at(1) == %{"workflow" => "verify-a-ticket"}

      change_stage(view, %{"sequence" => %{"1" => %{"return" => build}}})
      select(view, "Build")
      view |> element("#stage-remove") |> render_click()
      assert steps(view, "Verify") |> Enum.at(1) == %{"workflow" => "verify-a-ticket"}
    end
  end

  describe "a member" do
    setup %{scope: scope} do
      %{user: user} = member_fixture(scope)
      %{member: log_in_user(build_conn(), user)}
    end

    test "reads the stages on the same canvas, with no edit control", %{
      member: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)

      # The sidebar's Workflows entry, for a member too, with no Harness entry.
      assert has_element?(view, ~s(#settings-tab-workflows[href="#{path}"][aria-current="page"]))
      refute has_element?(view, "#settings-tab-harness")

      details(view, path)
      assert has_element?(view, "#stages-harness", "Harness: Qory harness, stack software")
      refute has_element?(view, "#stages-harness-open")

      assert has_element?(
               view,
               "select#stages-machine[disabled] option[value=default][selected]",
               "Default (Standard)"
             )

      for selector <- ~w(#stages-trial #stages-save) do
        refute has_element?(view, selector), selector
      end

      stages_tab(view, path)

      assert names(view) == ~w(Explore Shape Build Verify Release)
      refute canvas_view(view)["editable"]
      # Focus, for a member too.
      assert canvas_data(view, "data-words")["focus"] == "Focus"
      assert has_element?(view, "#stage-panel-title", "Explore")

      assert has_element?(
               view,
               "select#stage-entry-0-workflow[disabled] option[selected]",
               Apiary.Stages.workflow_name(
                 Apiary.Stages.workflow_names(scope.workspace),
                 "explore-a-ticket"
               )
             )

      assert has_element?(
               view,
               "#stage-entry-0 summary",
               "Machine type: Workspace default (Standard)"
             )

      assert has_element?(view, "#stages-version", "Version 1, current.")
      refute has_element?(view, "#stages-version", "Editing")
      assert has_element?(view, "#stage-gate-kind-0[checked][disabled]")
      refute has_element?(view, "#stage-panel", "Gate: a member approves")

      for selector <-
            ~w(#stage-remove #stages-save #stages-save-trial #stages-trial) do
        refute has_element?(view, selector), selector
      end

      refute has_element?(view, "#stage-form[phx-change]")
      refute has_element?(view, ~s(button[phx-click="remove_stage"]))

      # A click or Enter on a card opens it, read-only.
      select(view, "Build")
      assert has_element?(view, "#stage-panel-title", "Build")
    end

    test "reads the Details tab's Default machine type in the owner's select, disabled, with no save",
         %{conn: conn, member: member, path: path, scope: scope} do
      machine_type_fixture(key: "large", name: "Large")
      document = Processes.current(scope.workspace).document

      {:ok, _version} =
        Processes.save(scope, scope.workspace, Map.put(document, "machine", "large"))

      {:ok, editor, _html} = live(conn, path <> "?tab=details")
      {:ok, view, _html} = live(member, path <> "?tab=details")

      chosen = fn view ->
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#stages-process-form select option[selected]")
        |> Enum.map(&{LazyHTML.attribute(&1, "value"), LazyHTML.text(&1)})
      end

      # The same field, with the same value and options, disabled.
      assert [{["large"], _words}] = chosen.(view)
      assert chosen.(view) == chosen.(editor)

      options = fn view ->
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#stages-process-form select option")
        |> LazyHTML.attribute("value")
      end

      assert options.(view) == options.(editor)

      assert has_element?(editor, "select#stages-machine:not([disabled])")
      assert has_element?(view, "select#stages-machine[disabled]")
      assert has_element?(view, "#stages-process-form", Inspector.machine_hint())

      # A form that sends no change, and no save.
      assert has_element?(editor, ~s(#stages-process-form[phx-change="edit_process"]))
      refute has_element?(view, "#stages-process-form[phx-change]")
      refute has_element?(view, "#stages-save")
      refute has_element?(view, "#stages-machine-read")
    end

    test "reads a stage's description in full, with its line breaks, in the disabled field",
         %{member: conn, path: path, scope: scope} do
      text = "Turn the proposal into a plan for the storefront.\nA member checks the plan."
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"name" => "Shape"} = stage -> Map.put(stage, "description", text)
          stage -> stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      {:ok, view, _html} = live(conn, path)

      description = fn ->
        [field] =
          view
          |> render()
          |> LazyHTML.from_fragment()
          |> LazyHTML.query("textarea#stage-description[disabled]")
          |> Enum.to_list()

        LazyHTML.text(field)
      end

      # Explore, first and selected, has none: the field is empty.
      assert has_element?(view, "#stage-panel-title", "Explore")
      assert description.() == ""

      # The whole text, its line break kept, with no white space around it.
      select(view, "Shape")
      assert description.() == text
    end

    test "a save, a make current and a drop are refused", %{
      member: conn,
      path: path,
      scope: scope
    } do
      {added, _id} =
        Apiary.StagesFixtures.on_stages(
          Processes.current(scope.workspace).document,
          &Draft.add_stage(&1, "Discover")
        )

      {:ok, _trial} = Processes.save(scope, scope.workspace, added, trial: true)
      {:ok, view, _html} = live(conn, path)

      for {event, params} <- [
            {"save", %{"trial" => "false"}},
            {"save", %{"trial" => "true"}},
            {"make_current", %{}},
            {"drop_trial", %{}}
          ] do
        assert render_hook(view, event, params) =~ "Only owners and admins can change the stages.",
               event
      end

      assert Enum.map(Processes.list_versions(scope.workspace), &{&1.number, &1.status}) ==
               [{2, :trial}, {1, :current}]
    end

    test "each edit event is refused, and nothing changes", %{member: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      drawn = canvas_view(view)
      [first | _] = ids = ids(view)

      edits = [
        {"reorder", %{"ids" => Enum.reverse(ids)}},
        {"move", %{"id" => first, "by" => "1"}},
        {"add_stage", %{"at" => "1"}},
        {"remove_stage", %{"id" => first}},
        {"edit_stage", %{"stage" => %{"id" => first, "name" => "Renamed"}}},
        {"edit_process", %{"process" => %{"machine" => "default"}}},
        {"add_entry", %{}},
        {"remove_entry", %{"at" => "0"}},
        {"add_loop", %{}},
        {"remove_loop", %{"at" => "0"}},
        {"add_artifact", %{"key" => "inputs"}},
        {"remove_artifact", %{"key" => "outputs", "at" => "0"}},
        {"discard", %{}}
      ]

      # The list has every edit event the editor takes.
      assert Editor.events() -- Enum.map(edits, &elem(&1, 0)) == []

      for {event, params} <- edits do
        assert render_hook(view, event, params) =~ "Only owners and admins can change the stages.",
               event
      end

      assert canvas_view(view) == drawn
      assert names(view) == ~w(Explore Shape Build Verify Release)
      refute has_element?(view, "#stages-dirty")
    end
  end

  describe "Make current of a trial from the harness" do
    # A trial saved from the Qory harness at a commit whose template has the stack core.
    setup %{scope: scope} do
      files =
        Map.update!(Apiary.QoryHarnessFixture.files(), @harness_process, fn process ->
          String.replace(process, "stack: software\n", "stack: core\n", global: false)
        end)

      Apiary.QoryHarnessFixture.serve!(files)
      {:ok, _commit} = Apiary.Harnesses.Qory.read({:branch, "main"})
      {:ok, update} = Apiary.Processes.HarnessUpdate.read(scope, scope.workspace)

      {:ok, trial} =
        Apiary.Processes.HarnessUpdate.save(scope, scope.workspace, update, trial: true)

      %{trial: trial}
    end

    test "with a stack for the shared harness says to change that stack", ctx do
      Apiary.Stacks.put_stack(
        ctx.scope,
        {:organisation, ctx.scope.organisation},
        ~s(extends:\n  git: "#{Apiary.Harnesses.Qory.git()}"\n  ref: "main"\n  stack: "software"\n),
        choice: :qory,
        version: {:branch, "main"}
      )

      {:ok, view, _html} = live(ctx.conn, ctx.path)
      details(view, ctx.path)
      view |> element("#stages-make-current") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "Change the stack of the harness your organisation shares, then press Make current again. Every workspace that takes that harness uses its stack."
             )

      assert %{status: :trial} = Repo.reload!(ctx.trial)
    end

    test "after the harness choice changed says to press Update from harness again", ctx do
      {:ok, view, _html} = live(ctx.conn, ctx.path)
      details(view, ctx.path)

      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: web\n",
        choice: :repository,
        version_kind: :branch,
        version_name: "main"
      })

      view |> element("#stages-make-current") |> render_click()

      assert has_element?(
               view,
               "[data-save-error]",
               "Press Update from harness again. The harness choice changed after you opened this difference."
             )

      assert %{status: :trial} = Repo.reload!(ctx.trial)
    end
  end

  describe "the harness's workflows" do
    @harness "https://code.example.com/acme/harness"
    @base %{"git" => @harness, "ref" => "HEAD", "stack" => "triage"}
    @stack "modules:\n  - name: core\n    source: {path: modules/core}\n"
    @files %{
      {"R_harness", "harness.yaml"} => "exports:\n  stacks: [triage, other]\n",
      {"R_harness", "stacks/triage/qory-stack.yaml"} =>
        @stack <> "workflows:\n  triage: {}\n  fix: {}\n",
      {"R_harness", "stacks/other/qory-stack.yaml"} => @stack <> "workflows:\n  review: {}\n"
    }

    # The workspace chooses the harness repository's stack `other`; its saved workflow
    # document extends the stack `triage`, which the page no longer reads.
    setup %{scope: scope} do
      adapter = call_adapter_fixture()
      {connection, _nonce} = connection_fixture(scope, adapter.adapter, :listed)
      live_grant_fixture(scope.organisation.id, adapter.adapter, connection, "G_acme")
      harness_collection_fixture(connection, @harness, "acme/harness")
      covered = %{adapter.adapter.id => %{@harness => {"G_acme", "R_harness"}}}
      {:ok, _stack} = Apiary.Stacks.Sources.save(scope, @base, "fix")
      # A branch is chosen at the commit it points to.
      versions = %{"R_harness" => String.duplicate("c3", 20)}
      serve_calls([adapter], covered: covered, files: @files, versions: versions)

      {:ok, _choice} =
        Apiary.Stacks.Sources.choose(
          scope,
          {:repository, %{git: @harness}, "other", {:branch, "main"}}
        )

      calls()
      %{adapter: adapter, covered: covered}
    end

    test "read when the page opens: the chosen harness's stack is recorded, as Check again reads it",
         %{conn: conn, path: path, scope: scope, adapter: adapter, covered: covered} do
      serve_calls([adapter], covered: covered, files: @files)
      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      # The choice's stack, and not the stack the saved workflow document extends.
      assert %{names: ["review"]} = Processes.declared_snapshot(scope.workspace)

      # The field of Explore, the selected stage, offers the harness's names, with fix, the
      # saved workflow, among them, and no name of the Qory harness's but the entry's
      # explore-a-ticket, last.
      assert workflow_options(view, "stage-entry-0-workflow") ==
               [{"fix", false}, {"review", false}, {"explore-a-ticket", true}]

      # A name the harness repository does not list: list it in the stack, or choose another.
      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "capture-demo"}}})

      assert has_element?(
               view,
               "#stage-panel [data-stage-alert]",
               "List capture-demo under workflows in the harness's qory-stack.yaml, or choose another workflow for Explore. Until then, Explore waits and starts no run."
             )

      details(view, path)

      assert has_element?(
               view,
               "#stages-workflows-list",
               "Workflows the harness listed just now: review."
             )

      refute has_element?(view, "#stages-workflows-error")
      stages_tab(view, path)
      refute has_element?(view, "#stage-sequence-read")

      # The same read as Check again on a work item.
      assert Apiary.Stacks.Sources.chosen_workflows(scope, scope.workspace) == {:ok, ["review"]}
    end

    test "a row shows the level the harness's stack declares, and the lower level its entry sets",
         %{conn: conn, path: path, scope: scope, adapter: adapter, covered: covered} do
      stack =
        @stack <>
          """
          workflows:
            plan-the-build: {access: write}
            write-checks: {access: write}
            verify: {access: write}
            capture-demos: {access: write-no-push}
            implement: {access: write-no-push}
            explore-a-ticket: {name: Analyze request, access: read}
          """

      files = Map.put(@files, {"R_harness", "stacks/other/qory-stack.yaml"}, stack)

      build_with!(scope, [
        %{"workflow" => "plan-the-build", "access" => "read"},
        %{"workflow" => "write-checks"},
        %{"workflow" => "verify", "access" => "write-no-push"},
        %{"workflow" => "capture-demos", "access" => "write-no-push"},
        %{"workflow" => "unlisted-one"},
        %{"workflow" => "explore-a-ticket", "access" => "write-no-push"},
        %{"workflow" => "implement"}
      ])

      serve_calls([adapter], covered: covered, files: files)
      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      select(view, "Build")

      # A stage lowers the level in process.yaml, and the line gives both levels.
      assert access_line(view, 0) ==
               "Access: Read only (set for this stage; the harness allows Write and push)"

      assert access_line(view, 1) == "Access: Write and push (set by the harness)"

      assert access_line(view, 2) ==
               "Access: Write, no push (set for this stage; the harness allows Write and push)"

      assert access_line(view, 3) == "Access: Write, no push (set by the harness)"

      # A workflow the harness does not list has no line, and its row has the mark.
      refute has_element?(view, "#stage-entry-4-access")
      assert has_element?(view, "#stage-entry-4-workflow-mark[data-mark=missing]")

      # An entry never raises the level: Write, no push under a harness that declares read.
      assert access_line(view, 5) == "Access: Read only (set by the harness)"
      assert access_line(view, 6) == "Access: Write, no push (set by the harness)"

      # The same stages in a process with access write-no-push, which the line names where
      # the process, not the entry, is what lowers the level.
      %{document: v1} = Processes.current(scope.workspace)

      deliver = %{
        "id" => "pr_7whv0xsbsg",
        "name" => "Deliver",
        "start" => %{"take_in" => true},
        "access" => "write-no-push",
        "stages" => v1["stages"]
      }

      document = %{
        "schema" => "qory.process/v2",
        "machine" => v1["machine"],
        "processes" => [deliver]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      select(view, "Build")

      assert for(row <- [0, 1, 2, 3, 5], do: access_line(view, row)) == [
               "Access: Read only (set for this stage; the harness allows Write and push)",
               "Access: Write, no push (set for this process; the harness allows Write and push)",
               "Access: Write, no push (set for this stage; the harness allows Write and push)",
               "Access: Write, no push (set by the harness)",
               "Access: Read only (set by the harness)"
             ]
    end

    test "a row has no Access line while the level the harness declares is unknown",
         %{conn: conn, path: path, scope: scope, adapter: adapter, covered: covered} do
      # A snapshot kept before the levels were: the names, and no level.
      :ok = Processes.record_declared(scope.workspace, ["review"])

      {1, _rows} =
        Repo.update_all(
          from(w in "workspaces", where: w.id == type(^scope.workspace.id, :binary_id)),
          set: [declared_access: nil]
        )

      build_with!(scope, [%{"workflow" => "review"}])
      serve_calls([adapter], covered: covered, files: @files, down: true)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      select(view, "Build")

      assert has_element?(view, "#stage-entry-0-workflow-mark[data-mark=listed]")
      refute has_element?(view, "#stage-entry-0-access")
    end

    test "a read that fails keeps the list of the last read, with the cause",
         %{conn: conn, path: path, scope: scope, adapter: adapter, covered: covered} do
      :ok = Processes.record_declared(scope.workspace, ["triage"])
      snapshot = Processes.declared_snapshot(scope.workspace)
      serve_calls([adapter], covered: covered, files: @files, down: true)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      assert Processes.declared_snapshot(scope.workspace) == snapshot

      # fix, the saved workflow, is not in the snapshot: the field offers it, the line
      # leaves it out.
      assert has_element?(view, ~s(#stage-entry-0-workflow option[value="fix"]))
      details(view, path)

      assert has_element?(
               view,
               "#stages-workflows-list",
               "Workflows the harness listed just now: triage."
             )

      refute has_element?(view, "#stages-workflows-list", "fix")

      assert has_element?(
               view,
               "#stages-workflows-error",
               "Reading the harness failed, so the list is from the read just now."
             )
    end

    test "a first read that fails: the line, no marks, and the cause", %{
      conn: conn,
      path: path,
      scope: scope,
      adapter: adapter,
      covered: covered
    } do
      serve_calls([adapter], covered: covered, files: @files, down: true)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      assert Processes.declared_snapshot(scope.workspace) == nil
      assert Enum.all?(canvas_view(view)["stages"], &(&1["marks"] == %{}))
      refute has_element?(view, "#stage-panel [data-mark]")

      details(view, path)
      assert has_element?(view, "#stages-workflows-list", "The harness has not been read yet.")
      assert has_element?(view, "#stages-workflows-error", "Reading the harness failed.")
    end

    test "a read that fails: its line above the workflows, and the dropdown of the stored list",
         %{conn: conn, path: path, scope: scope, adapter: adapter, covered: covered} do
      :ok = Processes.record_declared(scope.workspace, ["triage"])
      serve_calls([adapter], covered: covered, files: @files, down: true)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      assert has_element?(
               view,
               "#stage-sequence #stage-sequence-read.text-error",
               "Reading the harness failed, so the list is from the read just now."
             )

      assert has_element?(view, "#stage-sequence-read + #stage-entry-0")

      # The stored list and fix, the saved workflow, then the entry's name.
      assert workflow_options(view, "stage-entry-0-workflow") ==
               [{"fix", false}, {"triage", false}, {"explore-a-ticket", true}]

      refute has_element?(view, "#stage-entry-0-workflow[disabled]")
    end

    test "a change of another field leaves a row with no name without an error", %{
      conn: conn,
      path: path,
      scope: scope,
      adapter: adapter,
      covered: covered
    } do
      # No list and no Qory harness's workflow to start a new row with.
      id = scope.workspace.id

      Repo.delete_all(
        from s in Apiary.Stacks.Stack, where: s.workspace_id == ^id and not is_nil(s.workflow)
      )

      :ok = Processes.record_declared(scope.workspace, [])

      Apiary.QoryHarnessFixture.files()
      |> Map.update!(
        "stacks/software/qory-stack.yaml",
        &String.replace(
          &1,
          "workflows:\n  explore-a-ticket: {name: Analyze request, access: read}\n",
          "workflows: {}\n"
        )
      )
      |> Apiary.QoryHarnessFixture.serve!()

      {:ok, _commit} = Apiary.Harnesses.Qory.read({:branch, "main"})
      serve_calls([adapter], covered: covered, files: @files, down: true)

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      view |> element("#stage-add-entry") |> render_click()
      assert workflow_options(view, "stage-entry-1-workflow") == [{"", true}]

      view |> form("#stage-form", stage: %{name: "Explore two"}) |> render_change()

      assert has_element?(view, "#stage-panel-title", "Edit Explore two")
      refute has_element?(view, "#stage-entry-1", "Write a workflow name")
      refute has_element?(view, ~s{#stage-entry-1-workflow[aria-invalid="true"]})
      assert List.last(steps(view, "Explore two")) == %{"workflow" => ""}

      # A name that breaks the pattern still gets the error.
      change_stage(view, %{"sequence" => %{"1" => %{"workflow" => "Bad_Name"}}})
      assert has_element?(view, "#stage-entry-1", "Write a workflow name")
    end

    test "a row added with no name keeps none once the list fills", %{
      conn: conn,
      path: path,
      scope: scope,
      adapter: adapter,
      covered: covered
    } do
      # No list and no Qory harness's workflow to start a new row with.
      id = scope.workspace.id

      Repo.delete_all(
        from s in Apiary.Stacks.Stack, where: s.workspace_id == ^id and not is_nil(s.workflow)
      )

      :ok = Processes.record_declared(scope.workspace, [])

      Apiary.QoryHarnessFixture.files()
      |> Map.update!(
        "stacks/software/qory-stack.yaml",
        &String.replace(
          &1,
          "workflows:\n  explore-a-ticket: {name: Analyze request, access: read}\n",
          "workflows: {}\n"
        )
      )
      |> Apiary.QoryHarnessFixture.serve!()

      {:ok, _commit} = Apiary.Harnesses.Qory.read({:branch, "main"})

      # The read waits for the test, then fails once; its retry reads the list.
      test = self()
      serve_calls([adapter], covered: covered, files: @files)

      Req.Test.expect(Apiary.Adapters.Calls, fn conn ->
        send(test, {:held, self()})

        receive do
          :go -> :ok
        after
          5_000 -> :ok
        end

        Req.Test.transport_error(conn, :econnrefused)
      end)

      {:ok, view, _html} = live(conn, path)
      assert_receive {:held, call}, 2_000

      # The card shows a row with no name as "".
      view |> element("#stage-add-entry") |> render_click()
      assert List.last(steps(view, "Explore")) == %{"workflow" => ""}

      send(call, :go)
      render_async(view, 5_000)

      assert workflow_options(view, "stage-entry-1-workflow") == [{"", true}, {"review", false}]

      # A change of another field sends no name for the row.
      view |> form("#stage-form", stage: %{name: "Explore two"}) |> render_change()
      assert List.last(steps(view, "Explore two")) == %{"workflow" => ""}
    end

    test "the page shows the stored list before the read ends", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      :ok = Processes.record_declared(scope.workspace, ["review"])
      test = self()
      {:ok, gate} = Agent.start_link(fn -> :held end)

      # The first call waits for the test; a call after it fails at once.
      Req.Test.stub(Apiary.Adapters.Calls, fn conn ->
        if Agent.get(gate, & &1) == :held do
          send(test, {:held, self()})

          receive do
            :go -> :ok
          after
            5_000 -> :ok
          end
        end

        Req.Test.transport_error(conn, :econnrefused)
      end)

      {:ok, view, _html} = live(conn, path <> "?tab=details")
      assert_receive {:held, call}, 2_000

      assert has_element?(view, "#stages-workflows-list", "listed just now: review.")
      refute has_element?(view, "#stages-workflows-error")

      Agent.update(gate, fn _held -> :open end)
      send(call, :go)
      render_async(view, 5_000)
      assert has_element?(view, "#stages-workflows-error")
    end

    test "a member sees the same list and time, and the page reads nothing", %{
      scope: scope,
      path: path,
      adapter: adapter,
      covered: covered
    } do
      :ok = Processes.record_declared(scope.workspace, ["review"])
      snapshot = Processes.declared_snapshot(scope.workspace)
      serve_calls([adapter], covered: covered, files: @files)
      %{user: user} = member_fixture(scope)

      {:ok, view, _html} = live(log_in_user(build_conn(), user), path <> "?tab=details")
      render_async(view, 5_000)

      refute_received {:harness_call, _path, _call}
      assert Processes.declared_snapshot(scope.workspace) == snapshot

      assert has_element?(
               view,
               "#stages-workflows-list",
               "Workflows the harness listed just now: review."
             )
    end

    test "a read that listed no workflows says so, with its time", %{scope: scope, path: path} do
      :ok = Processes.record_declared(scope.workspace, [])
      %{user: user} = member_fixture(scope)

      {:ok, view, _html} = live(log_in_user(build_conn(), user), path <> "?tab=details")

      assert has_element?(
               view,
               "#stages-workflows-list",
               "The harness listed no workflows just now."
             )
    end

    test "a harness chosen while the read runs keeps its snapshot", %{
      conn: conn,
      path: path,
      scope: scope,
      adapter: adapter,
      covered: covered
    } do
      test = self()
      {:ok, gate} = Agent.start_link(fn -> :held end)

      # The first call waits for the test, then fails; the retry reaches the stub below.
      Req.Test.stub(Apiary.Adapters.Calls, fn conn ->
        if Agent.get(gate, & &1) == :held do
          send(test, {:held, self()})

          receive do
            :go -> :ok
          after
            5_000 -> :ok
          end
        end

        Req.Test.transport_error(conn, :econnrefused)
      end)

      {:ok, view, _html} = live(conn, path <> "?tab=details")
      assert_receive {:held, call}, 2_000

      # The person chooses the stack triage while the read of other runs.
      Agent.update(gate, fn _held -> :open end)
      versions = %{"R_harness" => String.duplicate("c3", 20)}
      serve_calls([adapter], covered: covered, files: @files, versions: versions)

      {:ok, _choice} =
        Apiary.Stacks.Sources.choose(
          scope,
          {:repository, %{git: @harness}, "triage", {:branch, "main"}}
        )

      :ok = Processes.record_declared(scope.workspace, ["fix", "triage"])
      snapshot = Processes.declared_snapshot(scope.workspace)

      send(call, :go)
      render_async(view, 5_000)

      # The read of other ended, and its workflows are not recorded over the snapshot.
      assert Enum.any?(calls(), &match?({"read", _call}, &1))
      assert Processes.declared_snapshot(scope.workspace) == snapshot
      refute has_element?(view, "#stages-workflows-error")
    end
  end

  describe "a workspace on the Qory harness whose stack lists no workflows" do
    test "shows the cross, the harness's empty read, and no name of another stack", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      id = scope.workspace.id

      {1, _rows} =
        Repo.update_all(from(w in Apiary.Organisations.Workspace, where: w.id == ^id),
          set: [qory_stack: nil]
        )

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      assert Processes.declared_snapshot(scope.workspace).names == []

      assert card(view, "Explore")["marks"] == %{
               "explore-a-ticket" => %{
                 "listed" => false,
                 "label" => "explore-a-ticket: not in the harness"
               }
             }

      details(view, path)

      assert has_element?(view, "#stages-workflows-list", "The harness listed no workflows")
      refute has_element?(view, "#stages-workflows-list", "The Qory harness's workflows")
    end

    test "the workflow dropdown has one option, the saved name, with the cross and the alert",
         %{conn: conn, path: path, scope: scope} do
      id = scope.workspace.id

      {1, _rows} =
        Repo.update_all(from(w in Apiary.Organisations.Workspace, where: w.id == ^id),
          set: [qory_stack: nil]
        )

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)

      assert workflow_options(view, "stage-entry-0-workflow") == [{"explore-a-ticket", true}]
      refute has_element?(view, "#stage-entry-0-workflow[disabled]")

      assert has_element?(
               view,
               ~s{#stage-entry-0-workflow-mark[data-mark="missing"]},
               "Not in the harness"
             )

      assert has_element?(view, "#stage-panel [data-stage-alert]", "explore-a-ticket")
    end
  end

  describe "a harness repository with no workflows and no saved workflow" do
    test "a new entry starts with the Qory harness's first name", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: scope.workspace.organisation_id,
        workspace_id: scope.workspace.id,
        choice: :repository,
        version_kind: :commit,
        version_name: String.duplicate("c3", 20),
        harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: core\n"
      })

      :ok = Processes.record_declared(scope.workspace, [])
      assert Processes.declared_workflows(scope.workspace) == []

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      select(view, "Shape")

      view |> element("#stage-add-entry") |> render_click()

      assert steps(view, "Shape") == [%{"workflow" => "explore-a-ticket"}]
    end
  end

  describe "a workspace on a tag of the Qory harness, with no workflows of its stack" do
    test "a new entry starts with the first name of the tag, not of main", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      files =
        Map.update!(
          Apiary.QoryHarnessFixture.files(),
          "stacks/software/qory-stack.yaml",
          fn stack ->
            String.replace(
              stack,
              "  explore-a-ticket: {name: Analyze request, access: read}\n",
              "  chart-a-ticket: {access: read}\n  explore-a-ticket: {name: Analyze request, access: read}\n"
            )
          end
        )

      Apiary.QoryHarnessFixture.serve!(files, tags: ["v1.0.0"])
      {:ok, _commit} = Apiary.Harnesses.Qory.read({:tag, "v1.0.0"})

      # A choice of the tag whose document has no stack: the page lists no workflow of it.
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: scope.workspace.organisation_id,
        workspace_id: scope.workspace.id,
        choice: :qory,
        version_kind: :tag,
        version_name: "v1.0.0",
        harness: "extends:\n  git: #{Apiary.Harnesses.Qory.git()}\n  ref: v1.0.0\n"
      })

      :ok = Processes.record_declared(scope.workspace, [])
      assert Processes.declared_workflows(scope.workspace) == []

      {:ok, view, _html} = live(conn, path)
      render_async(view, 5_000)
      select(view, "Shape")

      view |> element("#stage-add-entry") |> render_click()

      assert steps(view, "Shape") == [%{"workflow" => "chart-a-ticket"}]
    end
  end

  describe "the workflow's name and its mark" do
    setup %{scope: scope} do
      # Build runs explore-a-ticket, then a loop of it, then capture-demo.
      document =
        Apiary.StagesFixtures.update_stage(
          Processes.default_document("software"),
          id_of("Build"),
          fn stage ->
            stage
            |> Draft.add_entry("explore-a-ticket", nil)
            |> Draft.add_loop("explore-a-ticket")
            |> Draft.add_entry("capture-demo", nil)
          end
        )

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      :ok
    end

    test "a saved name the harness does not list is the last option, until another is picked",
         %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Build")

      assert workflow_options(view, "stage-entry-2-workflow") ==
               [{"explore-a-ticket", false}, {"capture-demo", true}]

      assert has_element?(view, ~s{#stage-entry-2-workflow-mark[data-mark="missing"]})

      view
      |> form("#stage-form", stage: %{sequence: %{"2" => %{workflow: "explore-a-ticket"}}})
      |> render_change()

      assert workflow_options(view, "stage-entry-2-workflow") == [{"explore-a-ticket", true}]

      view |> element("#stages-discard") |> render_click()
      select(view, "Build")

      assert workflow_options(view, "stage-entry-2-workflow") ==
               [{"explore-a-ticket", false}, {"capture-demo", true}]
    end

    test "a sent name that matches the pattern is the entry's workflow; any other keeps it, with an error at the field",
         %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      select(view, "Build")

      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => "triage-bugs"}}})

      assert hd(steps(view, "Build")) == %{"workflow" => "triage-bugs"}
      refute has_element?(view, "#stage-entry-0", "Write a workflow name")

      for refused <- ["Triage", "triage bugs", "-triage", "", String.duplicate("a", 56)] do
        change_stage(view, %{"sequence" => %{"0" => %{"workflow" => refused}}})

        assert hd(steps(view, "Build")) == %{"workflow" => "triage-bugs"}, refused

        assert has_element?(
                 view,
                 "#stage-entry-0",
                 "Write a workflow name of lower-case letters, digits and hyphens that starts with a letter, at most 55 characters."
               ),
               refused

        assert has_element?(view, ~s{#stage-entry-0-workflow[aria-invalid="true"]}), refused
      end

      # The same in a loop, by the loop's place and the workflow's.
      change_stage(view, %{"sequence" => %{"1" => %{"body" => %{"0" => %{"workflow" => "Nope"}}}}})

      assert has_element?(view, "#stage-entry-1-0", "Write a workflow name")

      assert Enum.at(steps(view, "Build"), 1)["workflows"] == ["explore-a-ticket"]

      # A name of 55 characters, the most a workflow name has, is the entry's workflow.
      longest = "triage-" <> String.duplicate("a", 48)

      change_stage(view, %{"sequence" => %{"0" => %{"workflow" => longest}}})

      assert hd(steps(view, "Build")) == %{"workflow" => longest}

      # A save sends the name, which no harness lists.
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")
    end

    test "Add workflow and Add loop start with the first name a stage may run", %{
      conn: conn,
      path: path
    } do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Shape")

      view |> element("#stage-add-entry") |> render_click()
      view |> element("#stage-add-loop") |> render_click()

      assert steps(view, "Shape") == [
               %{"workflow" => "explore-a-ticket"},
               %{"loop" => "at most 2 rounds", "workflows" => ["explore-a-ticket"]}
             ]
    end

    test "on the Qory harness: no read and no failure line, the Qory names, and a check or a cross beside each workflow",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Build")

      # The Qory harness is not read: its names are recorded.
      assert %{names: ["explore-a-ticket"]} = Processes.declared_snapshot(scope.workspace)

      # On the card: explore-a-ticket, of the Qory harness, has a check; capture-demo a
      # cross.
      assert card(view, "Build")["marks"] == %{
               "explore-a-ticket" => %{
                 "listed" => true,
                 "label" => "explore-a-ticket: a stage can run it"
               },
               "capture-demo" => %{
                 "listed" => false,
                 "label" => "capture-demo: not in the harness"
               }
             }

      assert card(view, "Explore")["marks"] == %{
               "explore-a-ticket" => %{
                 "listed" => true,
                 "label" => "explore-a-ticket: a stage can run it"
               }
             }

      # In the panel, beside each field.
      assert has_element?(
               view,
               ~s{#stage-entry-0-workflow-mark[data-mark="listed"]},
               "A stage can run it"
             )

      assert has_element?(
               view,
               ~s{#stage-entry-1-0-workflow-mark[data-mark="listed"]},
               "A stage can run it"
             )

      assert has_element?(
               view,
               ~s{#stage-entry-2-workflow-mark[data-mark="missing"]},
               "Not in the harness"
             )

      # A picked name a stage may run gets a check.
      view
      |> form("#stage-form", stage: %{sequence: %{"2" => %{workflow: "explore-a-ticket"}}})
      |> render_change()

      assert has_element?(view, ~s{#stage-entry-2-workflow-mark[data-mark="listed"]})
      assert card(view, "Build")["alerts"] == []

      # Details: the Qory harness's workflows, with no time of a read, and no read that
      # failed.
      details(view, path)
      assert has_element?(view, "#stages-workflows")
      refute has_element?(view, "#stages-workflows-error")

      assert has_element?(
               view,
               "#stages-workflows-list",
               "The Qory harness's workflows: Analyze request."
             )

      refute render(element(view, "#stages-details")) =~ "listed"

      assert has_element?(view, "#stages-check-clear", "Every workflow is declared")

      # A member reads the same marks, on each row of the sequence.
      %{user: user} = member_fixture(scope)
      {:ok, member, _html} = live(log_in_user(build_conn(), user), path)
      select(member, "Build")

      assert card(member, "Build")["marks"]["capture-demo"]["listed"] == false

      assert has_element?(
               member,
               ~s{#stage-sequence [data-mark="missing"]},
               "Not in the harness"
             )

      assert has_element?(
               member,
               ~s{#stage-sequence [data-mark="listed"]},
               "A stage can run it"
             )
    end

    test "on the Qory harness, before its workflows are recorded: no marks, the Qory line, and no workflow listed as missing",
         %{path: path, scope: scope} do
      # A member's page reads nothing, so the harness stays unread.
      %{user: user} = member_fixture(scope)
      {:ok, view, _html} = live(log_in_user(build_conn(), user), path)
      render_async(view)
      assert Processes.declared_snapshot(scope.workspace) == nil
      select(view, "Build")

      assert Enum.all?(canvas_view(view)["stages"], &(&1["marks"] == %{}))
      assert card(view, "Build")["alerts"] == []
      refute has_element?(view, "#stage-panel [data-mark]")
      refute has_element?(view, "#stage-panel [data-stage-alert]")

      # The Qory harness is never read: its workflows, and when they are checked.
      details(view, path)

      assert has_element?(
               view,
               "#stages-workflows-list",
               "The Qory harness's workflows: Analyze request."
             )

      assert has_element?(view, "#stages-check")
      refute has_element?(view, ~s(#stages-check [data-problem="missing_workflow"]))

      assert has_element?(
               view,
               "#stages-check-clear",
               "Every type exists, and every input is an output of an earlier stage. The workflows are checked once an owner or admin opens this page."
             )

      refute render(element(view, "#stages-details")) =~ ~r/harness is read|been read/
    end
  end

  describe "the words" do
    test "a gate that stops offering tracks says so" do
      offering = shown_document()
      explore = id_of("Explore")

      offering_none =
        Apiary.StagesFixtures.update_stage(offering, explore, fn stage ->
          Map.update!(stage, "gate", &Map.delete(&1, "tracks"))
        end)

      gate_line = fn older, newer ->
        for {:gate_changed, _id, _detail} = change <- Processes.diff(older, newer),
            do: Words.change(change, older, newer)
      end

      assert gate_line.(offering, offering_none) ==
               ["Changed the gate of Explore: any member approves. Offers no track."]

      assert gate_line.(offering_none, offering) ==
               [
                 "Changed the gate of Explore: any member approves. Offers: Standard, Fast track."
               ]
    end

    # A v2 document of the default's stages as Deliver, then Fix and Resolve, one step each.
    defp two_processes do
      step = fn id, name ->
        %{"id" => id, "name" => name, "sequence" => [], "gate" => %{"kind" => "none"}}
      end

      %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{
            "id" => "pr_0000000001",
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => Processes.default_document("software")["stages"]
          },
          %{
            "id" => "pr_0000000002",
            "name" => "Fix",
            "start" => %{"member" => true},
            "stages" => [step.("st_00000000f1", "Fix")]
          },
          %{
            "id" => "pr_0000000003",
            "name" => "Resolve",
            "start" => %{"event" => "change.conflicted"},
            "stages" => [step.("st_00000000r1", "Resolve")]
          }
        ]
      }
    end

    defp lines(old, new),
      do: for(change <- Processes.diff(old, new), do: Words.change(change, old, new))

    test "a process added reads as its name, added" do
      old = %{two_processes() | "processes" => Enum.take(two_processes()["processes"], 2)}
      assert lines(old, two_processes()) == ["Resolve added.", "Added the stage Resolve."]
    end

    test "a process removed reads as its name, removed" do
      new = %{two_processes() | "processes" => Enum.take(two_processes()["processes"], 2)}
      assert lines(two_processes(), new) == ["Resolve removed.", "Removed the stage Resolve."]
    end

    test "a change of the rank alone reads as one line, with no stage moved" do
      [deliver, fix, resolve] = two_processes()["processes"]
      new = %{two_processes() | "processes" => [resolve, deliver, fix]}
      assert lines(two_processes(), new) == ["Process order changed."]
    end

    test "a change of a process's start or round limit reads as its name, start or limits changed" do
      [deliver, fix, resolve] = two_processes()["processes"]

      started = %{
        two_processes()
        | "processes" => [deliver, Map.put(fix, "start", %{"feedback" => "new"}), resolve]
      }

      assert lines(two_processes(), started) == ["Fix: start or limits changed."]

      limited = %{
        two_processes()
        | "processes" => [deliver, fix, Map.put(resolve, "round_limit", 4)]
      }

      assert lines(two_processes(), limited) == ["Resolve: start or limits changed."]
      # The default round limit, written out, is no change.
      same = %{
        two_processes()
        | "processes" => [deliver, fix, Map.put(resolve, "round_limit", 2)]
      }

      assert lines(two_processes(), same) == []
    end

    test "each change of a version reads in plain words" do
      old = Processes.default_document("software")

      new =
        old
        |> Map.put("machine", "large")
        |> Apiary.StagesFixtures.update_stage(id_of("Shape"), &Map.put(&1, "name", "Plan"))
        |> Apiary.StagesFixtures.on_stages(&Draft.move(&1, id_of("Release"), -1))
        |> Apiary.StagesFixtures.update_stage(
          id_of("Build"),
          &Draft.add_entry(&1, "explore-a-ticket", nil)
        )
        |> Apiary.StagesFixtures.update_stage(
          id_of("Verify"),
          &Map.put(&1, "description", "Check it.")
        )

      lines = for change <- Processes.diff(old, new), do: Words.change(change, old, new)

      assert "Changed the description of Verify." in lines
      assert "Changed the default machine type from Default to large." in lines
      assert "Renamed the stage Shape to Plan." in lines
      assert "Changed the sequence of Build." in lines
      assert Enum.any?(lines, &(&1 =~ ~r/^Moved (Release|Verify) from place \d to place \d\.$/))
    end

    test "a change of the default machine type reads Default with no type name, also after the instance default changes" do
      large = machine_type_fixture(key: "large")
      none = Processes.default_document("software") |> Map.delete("machine")
      on_large = Map.put(none, "machine", "large")
      on_default = Map.put(none, "machine", "default")

      line = fn older, newer ->
        [line] =
          for change <- Processes.diff(older, newer), do: Words.change(change, older, newer)

        line
      end

      from_default = "Changed the default machine type from Default to large."
      to_default = "Changed the default machine type from large to Default."

      assert line.(none, on_large) == from_default
      assert line.(on_large, on_default) == to_default

      # No machine and `default` run on the same type: a change between them has no line.
      assert Processes.diff(none, on_default) == []
      assert Processes.diff(on_default, none) == []

      # A version does not record which type was the default when it was saved: a later
      # change of the instance's default changes no line.
      make_default!(large)

      assert line.(none, on_large) == from_default
      assert line.(on_large, on_default) == to_default
    end

    test "a person who left reads Former member at the start of a line, else a former member" do
      gone = %{
        "gate" => %{"kind" => "person", "approvers" => %{"members" => [Ecto.UUID.generate()]}}
      }

      assert Words.person_first(%{}, hd(gone["gate"]["approvers"]["members"])) ==
               "Former member"

      assert Words.gate_line(gone, %{}) == "Gate: a former member approves"
    end

    test "the last stage's gate, where it hands over, names its change requests" do
      doc = Processes.default_document("software")
      id = List.last(doc["stages"])["id"]
      doc = Apiary.StagesFixtures.update_stage(doc, id, &Map.put(&1, "hands_over", true))
      last = List.last(doc["stages"])
      person = %{Ecto.UUID.generate() => "Ada", Ecto.UUID.generate() => "Ben"}
      named = &put_in(last, ["gate", "approvers"], %{"members" => &1})
      [one, _other] = both = Map.keys(person)

      words = fn stage, doc ->
        {Words.gate_line(stage, person, doc), Words.person_gate(stage, doc)}
      end

      for {locale, done} <- [{"en", "accepted"}, {"en@software", "merged"}] do
        Gettext.with_locale(ApiaryWeb.Gettext, locale, fn ->
          radio = "The change requests are #{done}, or a person approves"

          assert words.(last, doc) ==
                   {"Gate: change requests #{done}, or a member approves", radio}

          assert words.(named.([one]), doc) ==
                   {"Gate: change requests #{done}, or #{person[one]} approves", radio}

          assert {"Gate: change requests " <> line, ^radio} = words.(named.(both), doc)
          assert line =~ ~r/^#{done}, or one of (Ada|Ben).+(Ada|Ben) approves$/

          # A marked stage with a stage after it, and a last one without the mark.
          today = {"Gate: a member approves", "A person approves before the work item moves on"}
          more = Map.update!(doc, "stages", &(&1 ++ [%{last | "id" => "st_7h2xn4c9pf"}]))
          assert words.(last, more) == today
          plain = Processes.default_document("software")
          assert words.(List.last(plain["stages"]), plain) == today
        end)
      end
    end

    test "a refused save says which stage and what to do" do
      doc = Processes.default_document("software")

      assert Words.refusal(%{path: "#/stages/2/name", error: :schema, detail: :pattern}, doc) ==
               "Give every stage a name of 1 to 60 characters."

      assert Words.refusal(
               %{path: "#/stages/1/name", error: :duplicate_stage_name, detail: nil},
               doc
             ) == "Two stages have the name Shape. Give each stage a different name."

      assert Words.refusal(
               %{path: "#/stages/0/sequence/0/loop/rounds", error: :schema, detail: :maximum},
               doc
             ) == "Explore: a value is not valid. Check the stage, then save again."

      for list <- ~w(sequence inputs outputs) do
        assert Words.refusal(
                 %{path: "#/stages/0/#{list}", error: :schema, detail: :maxItems},
                 doc
               ) == "Explore: keep at most 20 entries in each list."
      end
    end
  end

  describe "a qory.process/v1 file" do
    # The workspace's v1 file with a workflow at Build.
    setup %{scope: scope} do
      %{document: document} = Processes.current(scope.workspace)
      build = id_of("Build")

      document =
        Apiary.StagesFixtures.update_stage(
          document,
          build,
          &Map.put(&1, "sequence", [%{"workflow" => "build-it"}])
        )

      {:ok, v1} = Processes.save(scope, scope.workspace, document)
      %{v1: v1, build: build}
    end

    defp page_draft(view), do: :sys.get_state(view.pid).socket.assigns.draft

    test "reads as v2: Deliver with its stages, and no other process",
         %{conn: conn, path: path, scope: scope, v1: v1, build: build} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      deliver_id = Processes.process_id(scope.workspace.id)
      from = Apiary.Stages.start_stages(v1)
      assert build in from

      assert %{"schema" => "qory.process/v2", "processes" => [deliver]} = draft = page_draft(view)
      assert draft["machine"] == v1.document["machine"]

      assert deliver == %{
               "id" => deliver_id,
               "name" => "Deliver",
               "start" => %{"take_in" => true},
               "start_stage" => %{"from" => from, "default" => hd(from)},
               "stages" => v1.document["stages"]
             }

      {:ok, again, _html} = live(conn, path)
      render_async(again)
      assert page_draft(again) == draft

      # The lane of the take-in process; nothing is changed until an edit.
      data = canvas_view(view)
      assert [%{"id" => ^deliver_id, "name" => "Deliver", "column" => true}] = data["processes"]
      refute has_element?(view, "#stages-dirty")

      # Until a save, the workspace keeps its v1 file, and a take in runs on it.
      assert Processes.current(scope.workspace).id == v1.id
      work_item = Apiary.StagesFixtures.taken_in_fixture(scope)
      assert work_item.stage_id == hd(v1.document["stages"])["id"]

      assert [%{process_version_id: version_id}] =
               Repo.all(
                 from r in Apiary.Dispatches.DispatchRun, where: r.work_item_id == ^work_item.id
               )

      assert version_id == v1.id
      assert Apiary.Stages.newest_entries(scope.workspace) == []
    end

    test "a Save of an edit stores v2", %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Shape")
      view |> form("#stage-form", stage: %{name: "Plan"}) |> render_change()
      draft = page_draft(view)
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version 3.")

      saved = Processes.current(scope.workspace).document
      assert saved == draft
      assert Processes.v2?(saved)

      assert Enum.map(Apiary.Processes.take_in_process(saved)["stages"], & &1["name"]) ==
               ~w(Explore Plan Build Verify Release)

      # Read again, the page has the saved file as it is.
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      assert page_draft(view) == saved
    end
  end

  describe "a qory.process/v2 file" do
    @deliver "pr_7whv0xsbsg"
    @resolve "pr_8htn51amwd"
    @fix "pr_1s52kpm3y1"

    # The workspace's process saved as a v2 file: its stages as Deliver, which starts at
    # take in, then Resolve conflicts and Fix failed checks, one step each.
    setup %{scope: scope} do
      v1 = Processes.current(scope.workspace).document

      step = fn id, name, workflow ->
        %{
          "id" => id,
          "name" => name,
          "inputs" => [],
          "sequence" => [%{"workflow" => workflow}],
          "outputs" => [],
          "gate" => %{"kind" => "none"}
        }
      end

      document = %{
        "schema" => "qory.process/v2",
        "machine" => v1["machine"],
        "processes" => [
          %{
            "id" => @deliver,
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => v1["stages"]
          },
          %{
            "id" => @resolve,
            "name" => "Resolve conflicts",
            "start" => %{"event" => "change.conflicted", "member" => true},
            "stages" => [step.("st_7j81k6kkdz", "Resolve conflicts", "explore-a-ticket")]
          },
          %{
            "id" => @fix,
            "name" => "Fix failed checks",
            "start" => %{"feedback" => "new"},
            "round_limit" => 3,
            "access" => "read",
            "stages" => [step.("st_dv07zvw92x", "Fix failed checks", "explore-a-ticket")]
          }
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      %{document: document}
    end

    defp lanes(view), do: canvas_view(view)["processes"]
    defp lane_names(view), do: Enum.map(lanes(view), & &1["name"])

    defp saved(scope), do: Processes.current(scope.workspace).document

    # Sends the process form with `params` merged into its values, unchecked, as any request
    # may send them.
    defp change_process(view, params),
      do: view |> form("#process-form") |> render_change(%{"process" => params})

    # The page's draft, which no element shows whole.
    defp draft(view), do: :sys.get_state(view.pid).socket.assigns.draft

    test "the canvas has one lane per process in rank order, the take-in process framing the stages",
         %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      data = canvas_view(view)
      assert names(view) == ~w(Explore Shape Build Verify Release)
      assert data["process_mode"] == "edit"
      assert data["add_process"] == "Add process"

      assert [
               %{"number" => 1, "column" => true, "steps" => []} = deliver,
               %{"number" => 2, "column" => false} = resolve,
               %{"number" => 3, "column" => false} = fix
             ] = data["processes"]

      assert deliver["starts"] == [%{"text" => "When taken in", "code" => false}]

      assert resolve["starts"] == [
               %{"text" => "change.conflicted", "code" => true},
               %{"text" => "From the … menu", "code" => false}
             ]

      assert fix["starts"] == [%{"text" => "When a member gives feedback", "code" => false}]
      assert fix["steps"] == ["explore-a-ticket"]

      # The stages of the take-in process are edited as before.
      assert has_element?(view, "#stage-panel-title", "Edit Explore")
      view |> form("#stage-form", stage: %{name: "Discover"}) |> render_change()
      assert hd(names(view)) == "Discover"
      refute render(view) =~ "Standalone workflows"
      refute render(view) =~ "Approve the list"
    end

    test "a lane opens beside the canvas; each change goes into the draft, and Save keeps the one file",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      # The take-in process's lane opens nothing.
      render_hook(view, "select_process", %{"id" => @deliver})
      refute has_element?(view, "#process-panel")

      render_hook(view, "select_process", %{"id" => @fix})
      assert has_element?(view, "#process-panel-title", "Edit Fix failed checks")
      refute has_element?(view, "#process-panel button", "Remove")
      refute has_element?(view, "#stage-panel")
      assert Enum.find(lanes(view), &(&1["id"] == @fix))["selected"]
      assert canvas_view(view)["selected"] == nil
      assert has_element?(view, ~s(#process-when option[value="@feedback"][selected]))
      assert has_element?(view, "#process-workflow")
      assert has_element?(view, ~s(input[name="process[round_limit]"][value="3"]))
      assert_draft_number(view, ~s(input[name="process[round_limit]"]))
      assert has_element?(view, "#process-form > button[type=submit][disabled]:first-child")

      # A round limit outside 1 to 10 changes nothing and says so.
      change_process(view, %{"round_limit" => "12"})

      assert render(view) =~ "Choose 1 to 10 rounds."
      assert has_element?(view, "#stages-save[disabled]")
      assert Draft.process(draft(view), @fix)["round_limit"] == 3

      change_process(view, %{
        "when" => "change.checks_failed",
        "member" => "true",
        "round_limit" => "2"
      })

      fix = Draft.process(draft(view), @fix)
      assert fix["start"] == %{"event" => "change.checks_failed", "member" => true}
      assert fix["round_limit"] == 2

      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      assert %{"schema" => "qory.process/v2", "processes" => processes} = saved(scope)
      assert Enum.map(processes, & &1["id"]) == [@deliver, @resolve, @fix]

      assert Enum.at(processes, 2)["start"] == %{
               "event" => "change.checks_failed",
               "member" => true
             }

      # The form has no access: the save keeps the process's.
      assert Enum.map(processes, & &1["access"]) == [nil, nil, "read"]
    end

    test "Starts does not offer checks that passed", %{conn: conn, path: path, scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)

      Apiary.Nodes.Node
      |> Repo.get!(work_item.adapter_id)
      |> Ecto.Changeset.change(
        event_kinds: [
          %{"kind" => "change.checks_failed", "label" => "When checks fail"},
          %{"kind" => "change.checks_passed", "label" => "When checks pass"}
        ]
      )
      |> Repo.update!()

      {:ok, view, _html} = live(conn, path)
      render_async(view)
      render_hook(view, "select_process", %{"id" => @fix})
      assert has_element?(view, "#process-when option", "When checks fail")
      refute has_element?(view, "#process-when option", "When checks pass")
    end

    test "Add process adds a lane with a new id, and a drag or the arrow keys set the rank",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      render_hook(view, "add_process", %{})
      assert [_, _, _, added] = lanes(view)
      assert "pr_" <> _ = added["id"]
      assert added["id"] =~ ~r/^pr_[0-9a-hjkmnp-tv-z]{10}$/
      assert added["starts"] == [%{"text" => "From the … menu", "code" => false}]
      assert added["selected"]
      assert has_element?(view, "#process-panel")
      # Its one step runs the first workflow offered, and the process takes its name.
      assert {:ok, workflow} = Draft.step_workflow(Draft.process(draft(view), added["id"]))
      assert added["steps"] == [workflow]
      assert added["name"] == "Analyze request"

      render_hook(view, "reorder_processes", %{"ids" => [@fix, @deliver, added["id"], @resolve]})

      assert lane_names(view) == [
               "Fix failed checks",
               "Deliver",
               added["name"],
               "Resolve conflicts"
             ]

      assert Enum.map(lanes(view), & &1["number"]) == [1, 2, 3, 4]

      # An order of another set of processes changes nothing.
      render_hook(view, "reorder_processes", %{"ids" => [@fix, @deliver]})
      assert length(lanes(view)) == 4

      render_hook(view, "move_process", %{"id" => @resolve, "by" => "-1"})

      assert lane_names(view) == [
               "Fix failed checks",
               "Deliver",
               "Resolve conflicts",
               added["name"]
             ]

      view |> element("#stages-save") |> render_click()

      assert Enum.map(saved(scope)["processes"], & &1["id"]) ==
               [@fix, @deliver, @resolve, added["id"]]
    end

    test "a Save after a change of the rank alone keeps the processes in the new order",
         %{conn: conn, path: path, scope: scope} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      render_hook(view, "reorder_processes", %{"ids" => [@fix, @resolve, @deliver]})
      view |> element("#stages-save") |> render_click()
      assert has_element?(view, "#stages-notice", "Saved as version")

      assert Enum.map(saved(scope)["processes"], & &1["id"]) == [@fix, @resolve, @deliver]
    end

    test "a step's workflow: the process named as its workflow takes the new one's name",
         %{conn: conn, path: path} do
      {:ok, view, _html} = live(conn, path)
      render_async(view)

      render_hook(view, "add_process", %{})
      added = List.last(lanes(view))
      {:ok, old} = Draft.step_workflow(Draft.process(draft(view), added["id"]))

      change_process(view, %{"workflow" => "triage"})
      process = Draft.process(draft(view), added["id"])
      assert {:ok, "triage"} = Draft.step_workflow(process)
      assert process["name"] == "triage"
      assert hd(process["stages"])["name"] == "triage"
      refute old == "triage"

      # A process named otherwise keeps its name.
      render_hook(view, "select_process", %{"id" => @resolve})
      change_process(view, %{"workflow" => "triage"})
      assert Draft.process(draft(view), @resolve)["name"] == "Resolve conflicts"

      # No workflow: the step runs none.
      change_process(view, %{"workflow" => ""})
      assert {:ok, nil} = Draft.step_workflow(Draft.process(draft(view), @resolve))
      assert Enum.find(lanes(view), &(&1["id"] == @resolve))["steps"] == ["No workflow"]
    end

    test "a member's lanes are read only: no lane opens, and an edit of the lanes is refused",
         %{path: path, scope: scope} do
      %{user: user} = member_fixture(scope)
      {:ok, member, _html} = live(log_in_user(build_conn(), user), path)
      render_async(member)

      assert canvas_view(member)["process_mode"] == "read"
      refute Map.has_key?(canvas_view(member), "add_process")

      for {event, params} <- [
            {"select_process", %{"id" => @fix}},
            {"add_process", %{}},
            {"reorder_processes", %{"ids" => [@fix, @resolve, @deliver]}},
            {"move_process", %{"id" => @fix, "by" => "-1"}},
            {"change_process", %{"process" => %{"id" => @fix, "member" => "true"}}}
          ] do
        render_hook(member, event, params)
        assert render(member) =~ "Only owners and admins"
        refute has_element?(member, "#process-panel")
      end

      assert lane_names(member) == ["Deliver", "Resolve conflicts", "Fix failed checks"]
    end

    test "a refused save names the stage of the take-in process", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, path)
      render_async(view)
      select(view, "Shape")
      view |> form("#stage-form", stage: %{name: "Explore"}) |> render_change()
      select(view, "Explore")

      # Refused as :duplicate_stage_name at #/processes/0/stages/1/name.
      view |> element("#stages-save") |> render_click()

      [explore, shape | _] = canvas_view(view)["stages"]
      assert Enum.any?(shape["alerts"], &(&1 =~ "Two stages have the name Explore"))
      assert explore["alerts"] == []
      assert canvas_view(view)["selected"] == id_of("Shape")
      assert has_element?(view, ~s(#stage-name[value="Explore"][aria-invalid="true"]))
      assert has_element?(view, "#stage-form", "Two stages have the name Explore")

      assert hd(saved(scope)["processes"])["stages"] |> Enum.map(& &1["name"]) |> Enum.at(1) ==
               "Shape"
    end
  end
end

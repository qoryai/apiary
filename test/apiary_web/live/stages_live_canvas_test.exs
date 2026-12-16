defmodule ApiaryWeb.StagesLive.CanvasTest do
  @moduledoc """
  The Stages canvas component (`ApiaryWeb.StagesLive.Canvas`) on its own: a process
  document in the editable mode and in the view-only mode, from plain data alone.
  """
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Apiary.Processes
  alias ApiaryWeb.StagesLive.Canvas

  defp document, do: Processes.default_document("software")

  defp canvas(attrs) do
    html = render_component(&Canvas.canvas/1, Map.merge(%{id: "type-canvas"}, attrs))

    [element] =
      html |> LazyHTML.from_fragment() |> LazyHTML.query("#type-canvas") |> Enum.to_list()

    element
  end

  defp data(element, name),
    do: element |> LazyHTML.attribute(name) |> List.first() |> Jason.decode!()

  test "view only: the stages and their lines, with nothing to edit" do
    element = canvas(%{document: document(), mode: :view})
    view = data(element, "data-view")

    refute view["editable"]
    assert view["selected"] == nil
    # The pages of workspace types and New workspace pass no list: no card.
    refute Map.has_key?(view, "list")
    assert Enum.map(view["stages"], & &1["name"]) == ~w(Explore Shape Build Verify Release)

    assert %{
             "lanes" => [%{"tracks" => nil, "sequence" => [%{"workflow" => "explore-a-ticket"}]}],
             "gate" => "Gate: a member approves",
             "alerts" => []
           } = hd(view["stages"])

    assert LazyHTML.attribute(element, "phx-update") == ["ignore"]
    # app.css sizes the box: as tall as its column, or the rest of the window in a
    # `.q-canvas-fill` box.
    assert LazyHTML.attribute(element, "class") == ["q-canvas"]

    assert LazyHTML.text(element) =~
             "The canvas did not load. Reload the page to see the stages."

    assert data(element, "data-words")["label"] == "Stages, in order"
  end

  test "editable: the same stages, with the selected stage and each card's alerts" do
    [first | _] = document()["stages"]

    element =
      canvas(%{
        document: document(),
        mode: :edit,
        selected: first["id"],
        alerts: %{first["id"] => ["A line on Explore."]}
      })

    view = data(element, "data-view")

    assert view["editable"]
    assert view["selected"] == first["id"]
    assert view["first"] == "Add a stage before Explore"
    assert hd(view["stages"])["alerts"] == ["A line on Explore."]
    assert hd(view["stages"])["add"] == "Add a stage after Explore"

    assert LazyHTML.text(element) =~
             "The canvas did not load. Reload the page to edit the stages."
  end

  test "marks: each workflow listed has a check, any other a cross, each with its words; none without the list" do
    [explore | _] = document()["stages"]

    doc =
      Apiary.StagesFixtures.update_stage(
        document(),
        explore["id"],
        &ApiaryWeb.StagesLive.Draft.add_entry(&1, "constructor", nil)
      )

    view = data(canvas(%{document: doc, mode: :view, marks: ["explore-a-ticket"]}), "data-view")

    assert hd(view["stages"])["marks"] == %{
             "explore-a-ticket" => %{
               "listed" => true,
               "label" => "explore-a-ticket: a stage can run it"
             },
             "constructor" => %{"listed" => false, "label" => "constructor: not in the harness"}
           }

    # A stage with no workflow has no marks; nor has any stage without the list.
    assert Enum.at(view["stages"], 1)["marks"] == %{}

    assert Enum.all?(
             data(canvas(%{document: doc, mode: :view}), "data-view")["stages"],
             &(&1["marks"] == %{})
           )
  end

  test "a stage's description reaches its card as plain text; a stage without one has none" do
    text = "Plan the <b>Checkout</b> change.\n**Not Markdown.**"

    doc =
      Map.update!(document(), "stages", fn [explore, shape | rest] ->
        [
          explore,
          Map.put(shape, "description", text),
          Map.put(hd(rest), "description", " ") | tl(rest)
        ]
      end)

    element = canvas(%{document: doc, mode: :view})
    [explore, shape, build | _] = data(element, "data-view")["stages"]

    assert shape["description"] == text
    assert shape["label"] == "Shape. #{text}. No workflow. Gate: a member approves"
    # A blank description is none.
    assert explore["description"] == nil
    assert build["description"] == nil
    assert build["label"] == "Build. No workflow. Gate: a member approves"
    # The text is in the JSON of an attribute, never markup on the page.
    assert LazyHTML.query(element, "b") |> Enum.to_list() == []
  end

  test "a card's label ends a description with one full stop, and adds none after ? or !" do
    label = fn text ->
      doc =
        Map.update!(document(), "stages", fn [explore, shape | rest] ->
          [explore, Map.put(shape, "description", text) | rest]
        end)

      Enum.at(Canvas.view(doc, :view).stages, 1).label
    end

    assert label.("Plan the change.") ==
             "Shape. Plan the change. No workflow. Gate: a member approves"

    assert label.("Plan the change") ==
             "Shape. Plan the change. No workflow. Gate: a member approves"

    assert label.("Wait for the vendor...") ==
             "Shape. Wait for the vendor... No workflow. Gate: a member approves"

    assert label.("Ready?") == "Shape. Ready? No workflow. Gate: a member approves"
    assert label.("Ship it!") == "Shape. Ship it! No workflow. Gate: a member approves"
  end

  test "a stage with hands_over has the handover line, and a stage without has none" do
    doc = document()
    build = Enum.find(doc["stages"], &(&1["name"] == "Build"))

    marked =
      Apiary.StagesFixtures.update_stage(doc, build["id"], &Map.put(&1, "hands_over", true))

    stages = Canvas.view(marked, :view).stages

    build = Enum.find(stages, &(&1.name == "Build"))
    assert build.hands_over == "Hands the change over for review."
    assert build.label =~ ~r/\ABuild\. Hands the change over for review\. /

    # Only the marked stage has the line; the stages after it are handed over too, but
    # draw nothing.
    for stage <- stages, stage.name != "Build", do: refute(Map.has_key?(stage, :hands_over))
    refute Enum.any?(Canvas.view(doc, :view).stages, &Map.has_key?(&1, :hands_over))
  end

  describe "lanes" do
    # Explore offers Standard and Fast track. Shape is skipped on Fast track and has no
    # workflow. Build runs a loop on Standard and one workflow on Fast track. Verify runs the
    # same workflow on both. Release runs a workflow on Standard only.
    defp laned_document do
      doc = document()
      id = fn name -> Enum.find(doc["stages"], &(&1["name"] == name))["id"] end
      on_fast = %{"track" => "fast-track"}

      doc
      |> Map.put("tracks", [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"}
      ])
      |> Apiary.StagesFixtures.update_stage(id.("Explore"), fn stage ->
        %{stage | "gate" => Map.put(stage["gate"], "tracks", ["standard", "fast-track"])}
      end)
      |> Apiary.StagesFixtures.update_stage(id.("Shape"), &Map.put(&1, "unless", on_fast))
      |> Apiary.StagesFixtures.update_stage(id.("Build"), fn stage ->
        Map.put(stage, "sequence", [
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [
                %{"workflow" => "make-a-small-change"},
                %{"workflow" => "review-a-small-change"}
              ]
            },
            "unless" => on_fast
          },
          %{"workflow" => "make-a-small-change", "when" => on_fast}
        ])
      end)
      |> Apiary.StagesFixtures.update_stage(
        id.("Verify"),
        &Map.put(&1, "sequence", [%{"workflow" => "capture-demos"}])
      )
      |> Apiary.StagesFixtures.update_stage(id.("Release"), fn stage ->
        Map.put(stage, "sequence", [
          %{"workflow" => "deploy", "when" => %{"track" => "standard"}}
        ])
      end)
    end

    defp laned(doc \\ laned_document(), name),
      do: Enum.find(Canvas.view(doc, :view).stages, &(&1.name == name))

    test "a stage before any gate offers tracks has one lane with no heading" do
      assert [%{tracks: nil, sequence: [%{workflow: "explore-a-ticket"}]}] =
               laned("Explore").lanes

      assert laned("Explore").label =~ ~r/\AExplore\. explore-a-ticket\. /
    end

    test "two tracks with different steps: a lane each, in the process's order, with the loop's rounds" do
      build = laned("Build")

      assert build.lanes == [
               %{
                 tracks: "Standard",
                 sequence: [
                   %{
                     loop: "at most 2 rounds",
                     workflows: ["make-a-small-change", "review-a-small-change"]
                   }
                 ]
               },
               %{tracks: "Fast track", sequence: [%{workflow: "make-a-small-change"}]}
             ]

      # Read lane by lane; the card has no "Runs on" line.
      assert build.label =~
               "Build. Standard: a loop of make-a-small-change, review-a-small-change, at most 2 rounds. " <>
                 "Fast track: make-a-small-change. "

      refute Jason.encode!(build) =~ "Runs on"
    end

    test "a workflow in a loop with a return to its stage has the line, by its place in the loop" do
      id = fn name -> Enum.find(document()["stages"], &(&1["name"] == name))["id"] end

      looped = fn key ->
        Apiary.StagesFixtures.update_stage(document(), id.("Verify"), fn stage ->
          Map.put(stage, "sequence", [
            %{
              "loop" => %{
                "rounds" => 3,
                "body" => [
                  %{"workflow" => "capture-demos"},
                  Map.merge(%{"workflow" => "verify-a-ticket"}, key)
                ]
              }
            }
          ])
        end)
      end

      verify = laned(looped.(%{"return" => %{"stage" => id.("Verify"), "limit" => 1}}), "Verify")

      assert verify.lanes == [
               %{
                 tracks: nil,
                 sequence: [
                   %{
                     loop: "at most 3 rounds",
                     workflows: ["capture-demos", "verify-a-ticket"],
                     returns: [nil, "Returns to this stage, from the start, at most 1 time"],
                     spoken_returns: [
                       nil,
                       "verify-a-ticket: returns to this stage, from the start, at most 1 time"
                     ]
                   }
                 ]
               }
             ]

      assert verify.label =~
               "Verify. a loop of capture-demos, verify-a-ticket, at most 3 rounds. " <>
                 "verify-a-ticket: returns to this stage, from the start, at most 1 time. "

      # With a return on both workflows, the label names the workflow of each; the lines
      # under the workflows do not.
      both =
        document()
        |> Apiary.StagesFixtures.update_stage(id.("Verify"), fn stage ->
          body =
            for {name, limit} <- [{"capture-demos", 1}, {"verify-a-ticket", 2}] do
              %{"workflow" => name, "return" => %{"stage" => id.("Verify"), "limit" => limit}}
            end

          Map.put(stage, "sequence", [%{"loop" => %{"rounds" => 3, "body" => body}}])
        end)
        |> laned("Verify")

      assert [%{sequence: [%{returns: lines}]}] = both.lanes

      assert lines == [
               "Returns to this stage, from the start, at most 1 time",
               "Returns to this stage, from the start, at most 2 times"
             ]

      assert both.label =~
               "Verify. a loop of capture-demos, verify-a-ticket, at most 3 rounds. " <>
                 "capture-demos: returns to this stage, from the start, at most 1 time. " <>
                 "verify-a-ticket: returns to this stage, from the start, at most 2 times. "

      # A loop with no return, and one whose key is to another stage, which a save
      # refuses, have no line.
      for key <- [%{}, %{"return" => %{"stage" => id.("Build")}}] do
        assert [%{sequence: [step]}] = laned(looped.(key), "Verify").lanes

        assert step == %{
                 loop: "at most 3 rounds",
                 workflows: ["capture-demos", "verify-a-ticket"]
               }
      end
    end

    test "tracks with the same steps share one lane, headed with both names" do
      assert [%{tracks: "Standard and Fast track", sequence: [%{workflow: "capture-demos"}]}] =
               laned("Verify").lanes

      assert laned("Verify").label =~ "Verify. Standard and Fast track: capture-demos. "
    end

    test "a skipped track has no lane, and the Skipped line stays" do
      shape = laned("Shape")
      assert shape.condition == "Skipped on Fast track"
      assert [%{tracks: "Standard", sequence: []}] = shape.lanes
      # No workflow on any lane: read once, as the card shows it.
      assert shape.label =~ ~r/\AShape\. Skipped on Fast track\. No workflow\. /
    end

    test "a stage that runs on one track has that track's lane and no Runs on line" do
      doc =
        Apiary.StagesFixtures.update_stage(
          laned_document(),
          laned("Verify").id,
          &Map.put(&1, "when", %{"track" => "fast-track"})
        )

      verify = laned(doc, "Verify")
      assert [%{tracks: "Fast track"}] = verify.lanes
      refute Map.has_key?(verify, :condition)
      assert verify.label =~ ~r/\AVerify\. Fast track: capture-demos\. /

      # With an unless too, the card keeps the Skipped line only.
      both =
        Apiary.StagesFixtures.update_stage(
          doc,
          verify.id,
          &Map.put(&1, "unless", %{"track" => "standard"})
        )

      assert laned(both, "Verify").condition == "Skipped on Standard"
      refute laned(both, "Verify").label =~ "Runs on"
    end

    test "a lane with no workflow reads No workflow" do
      assert laned("Release").lanes == [
               %{tracks: "Standard", sequence: [%{workflow: "deploy"}]},
               %{tracks: "Fast track", sequence: []}
             ]

      assert laned("Release").label =~ "Standard: deploy. Fast track: No workflow. "
    end

    test "a loop with no workflow on a track is left out of that lane; a condition on an input decides no lane" do
      doc =
        Apiary.StagesFixtures.update_stage(laned_document(), laned("Build").id, fn stage ->
          Map.put(stage, "sequence", [
            %{
              "loop" => %{
                "rounds" => 1,
                "body" => [%{"workflow" => "triage-review", "when" => %{"track" => "standard"}}]
              }
            },
            %{"workflow" => "plan-the-build", "when" => %{"input" => "proposal"}}
          ])
        end)

      assert laned(doc, "Build").lanes == [
               %{
                 tracks: "Standard",
                 sequence: [
                   %{loop: "at most 1 round", workflows: ["triage-review"]},
                   %{workflow: "plan-the-build"}
                 ]
               },
               %{tracks: "Fast track", sequence: [%{workflow: "plan-the-build"}]}
             ]
    end
  end

  test "a document with no stages draws an empty line" do
    assert %{editable: false, first: nil, stages: []} =
             Canvas.view(%{"stages" => []}, :view)
  end

  test "the filling box puts the side beside the canvas from 1328 px on Stages and Workspace types, from 1024 px elsewhere and in Focus and Full screen" do
    css = File.read!(Path.expand("../../../assets/css/app.css", __DIR__))

    # The rules of the media block that starts with the filling box's page, as
    # {selector, declarations}, with comments and line breaks removed.
    rules = fn width ->
      [_, rest] =
        Regex.split(
          ~r/@media \(min-width: #{width}px\) \{(?=\s*\.q-page:has\(\.q-canvas-fill)/,
          css,
          parts: 2
        )

      [block, _] = String.split(rest, "\n  }\n", parts: 2)

      ~r/([^{}]+)\{([^{}]*)\}/
      |> Regex.scan(String.replace(block, ~r{/\*.*?\*/}s, ""))
      |> Enum.map(fn [_, selector, body] ->
        {selector |> String.replace(~r/\s+/, " ") |> String.trim(),
         body |> String.split(";") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))}
      end)
    end

    # A selector of every box but `#stages-editor` and `#type-editor`.
    others = ~r/:not\((:where\()?#stages-editor, #type-editor\)/
    wide = rules.(1328)

    {focus, rest} =
      Enum.split_with(rules.(1024), fn {selector, _} ->
        selector =~ ~r/q-canvas-focus|:fullscreen/
      end)

    # Workspace settings › Workflows (`#stages-editor`) and Instance settings › Workspace types
    # (`#type-editor`): from 1328 px, the sidebar (240), the settings menu (216), a 360 px
    # card with 16 px at each side (392) and the side (480).
    assert Enum.all?(wide, fn {selector, _} ->
             selector =~ ":where(#stages-editor, #type-editor)" and not (selector =~ others)
           end)

    assert "grid-template-columns: minmax(0, 1fr) auto" in Map.fetch!(
             Map.new(wide),
             ".q-canvas-fill:where(#stages-editor, #type-editor)"
           )

    # Every other box, a workspace type's page (`#workspace-type`): from 1024 px, with the
    # same declarations, rule by rule.
    assert Enum.all?(rest, fn {selector, _} -> selector =~ others end)

    assert Enum.map(rest, &elem(&1, 1)) == Enum.map(wide, &elem(&1, 1))

    # In Focus and Full screen the sidebar and the settings menu are hidden: from 1024 px
    # on Stages and Workspace types too, with no `min-height`.
    side = Map.fetch!(Map.new(wide), ":where(#stages-editor, #type-editor) > .q-canvas-side")

    assert focus == [
             {"html.q-canvas-focus .q-canvas-fill:where(#stages-editor, #type-editor), " <>
                ".q-canvas-fill:where(#stages-editor, #type-editor):fullscreen",
              ["grid-template-columns: minmax(0, 1fr) auto"]},
             {"html.q-canvas-focus .q-canvas-fill:where(#stages-editor, #type-editor) > .q-canvas, " <>
                ".q-canvas-fill:where(#stages-editor, #type-editor):fullscreen > .q-canvas",
              ["height: auto"]},
             {"html.q-canvas-focus :where(#stages-editor, #type-editor) > .q-canvas-side, " <>
                ":where(#stages-editor, #type-editor):fullscreen > .q-canvas-side", side}
           ]
  end

  # The default process as a qory.process/v2 document: Fix failed checks ranked first, then
  # the take-in process Deliver, then a process of two stages.
  defp v2_document do
    %{
      "schema" => "qory.process/v2",
      "processes" => [
        %{
          "id" => "pr_1s52kpm3y1",
          "name" => "Fix failed checks",
          "start" => %{"event" => "change.checks_failed", "member" => true},
          "stages" => [
            %{
              "id" => "st_dv07zvw92x",
              "name" => "Fix",
              "sequence" => [%{"workflow" => "fix-checks"}]
            }
          ]
        },
        %{
          "id" => "pr_7whv0xsbsg",
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => document()["stages"]
        },
        %{
          "id" => "pr_8htn51amwd",
          "name" => "Review",
          "start" => %{"feedback" => "new"},
          "stages" => [
            %{"id" => "st_0000000001", "name" => "Read", "sequence" => []},
            %{"id" => "st_0000000002", "name" => "Answer", "sequence" => []}
          ]
        }
      ]
    }
  end

  test "a v2 document: the take-in process's stages, and one lane per process in rank order" do
    view =
      Canvas.view(v2_document(), :edit,
        lanes: :edit,
        process: "pr_8htn51amwd",
        labels: %{"change.checks_failed" => "When checks fail"},
        names: %{"fix-checks" => "Fix failed checks"}
      )

    assert Enum.map(view.stages, & &1.name) == ~w(Explore Shape Build Verify Release)
    assert view.process_mode == :edit
    assert view.add_process == "Add process"

    assert [fix, deliver, review] = view.processes
    assert %{number: 1, column: false, steps: ["Fix failed checks"], selected: false} = fix

    assert fix.starts == [
             %{text: "When checks fail", code: false},
             %{text: "From the … menu", code: false}
           ]

    assert %{number: 2, column: true, steps: [], starts: [%{text: "When taken in"}]} = deliver

    # A process of several stages shows each stage's name.
    assert %{number: 3, selected: true, steps: ["Read", "Answer"]} = review
    assert review.starts == [%{text: "When a member gives feedback", code: false}]

    # Read only: no Add process; a v1 document has no lanes.
    refute Map.has_key?(Canvas.view(v2_document(), :view), :add_process)
    assert Canvas.view(v2_document(), :view).process_mode == :read
    refute Map.has_key?(Canvas.view(document(), :edit, lanes: :edit), :processes)
  end

  test "a v2 document's canvas component draws its lanes read only by default" do
    element = canvas(%{document: v2_document(), mode: :view, selectable: false})
    view = data(element, "data-view")

    assert view["process_mode"] == "read"
    assert Enum.map(view["processes"], & &1["name"]) == ["Fix failed checks", "Deliver", "Review"]
    # No integration labels the kind here: it shows as itself, in code font.
    assert hd(hd(view["processes"])["starts"]) == %{
             "text" => "change.checks_failed",
             "code" => true
           }
  end
end

defmodule ApiaryWeb.StagesLive.Canvas do
  # The Stages canvas as one component: a process document (`Apiary.Processes`) drawn as
  # its stages in a column, top to bottom, on dots, in one of two modes.
  #
  #   * `:edit`: the person drags a card, moves it with the arrow keys and adds a stage at
  #     a "+"; the canvas sends "reorder", "move" and "add_stage" to the page, which
  #     changes the document.
  #   * `:view`: the cards show their stages, workflows, loops and gates, with no "+", no
  #     drag and no move; the canvas sends no event that changes the document.
  #
  # A `qory.process/v2` document is drawn as one lane per process, top to bottom in rank
  # order, each with its number, its name and its starts: the take-in process's lane
  # frames the stage cards, and each other lane has its step. With `lanes: :edit` a lane
  # has a grip: a drag, or the up and down arrow keys on the lane, sends
  # "reorder_processes" or "move_process"; Add process under the last lane sends
  # "add_process", and a click or Enter on a lane other than the take-in process's sends
  # "select_process" with its id.
  #
  # In both modes a click or Enter on a card sends "select" with the stage's id, unless
  # `selectable` is false: then a card opens nothing and the canvas sends no event, for a
  # page with no "select" to take, such as New workspace's preview. The
  # canvas is drawn by `assets/js/canvas.js` (React Flow) through the colocated hook
  # below; it reads `data-view` once, then each "stages:view" event the page pushes with
  # `view/3`. With a `view` the page formed (the work item's Executions tab), it follows
  # `data-view` instead (`data-follow`), as the page sends it again when it changed. Its
  # inputs are plain data: the document, the mode, and optionally the
  # selected stage's id, the names of named approvers, each stage's alert lines and the
  # workflows a stage may run, which mark each workflow on a card with a check or a cross.
  #
  # In both modes the canvas has, at its top right, Zoom out, Zoom in, Focus (`f`: the box
  # takes the window until Escape) and Full screen. Put it first in a `.q-canvas-fill` box, with
  # the inspector or a side panel in a `.q-canvas-side` after it, and the box takes the
  # rest of the window with the side beside the canvas (app.css); Focus and Full screen
  # then show the canvas and the side. Elsewhere the canvas is as tall as its column.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.{Processes, Stages}
  alias ApiaryWeb.StagesLive.{Draft, Words}

  attr :id, :string, required: true
  attr :document, :map, required: true, doc: "the process document, with its stages"
  attr :mode, :atom, required: true, values: [:edit, :view]
  attr :selected, :string, default: nil, doc: "the id of the selected stage, nil for none"

  attr :people, :map,
    default: %{},
    doc: "a named approver's user id to the name a gate line shows"

  attr :alerts, :map, default: %{}, doc: "a stage's id to the alert lines its card shows"

  attr :marks, :list,
    default: nil,
    doc:
      "the workflows the harness lists, each marked with a check, any other with a cross; nil for no marks"

  attr :selectable, :boolean,
    default: true,
    doc: "whether a click or Enter on a card sends \"select\"; false sends no event"

  attr :lanes, :atom,
    default: :read,
    values: [:edit, :read],
    doc:
      "what the lanes of a `qory.process/v2` document send: `:edit`, a click, a drag, the arrow keys and Add process; `:read`, nothing"

  attr :process, :string, default: nil, doc: "the id of the selected process, nil for none"

  attr :labels, :map, default: %{}, doc: "an event kind to the label its integration gives it"

  attr :view, :map,
    default: nil,
    doc:
      "a view the page formed from `view/3`, drawn in place of the document's (the work item's Executions tab, `ApiaryWeb.WorkItemLive.Executions.view/4`); nil for none"

  def canvas(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook=".StagesCanvas"
      phx-update="ignore"
      data-script={~p"/assets/js/canvas.js"}
      data-stylesheet={~p"/assets/js/canvas.css"}
      data-view={
        Jason.encode!(
          @view ||
            view(@document, @mode,
              selected: @selected,
              people: @people,
              alerts: @alerts,
              marks: @marks,
              selectable: @selectable,
              lanes: @lanes,
              process: @process,
              labels: @labels
            )
        )
      }
      data-words={Jason.encode!(words())}
      data-follow={@view != nil}
      class="q-canvas"
    >
      <%!-- Outside a `.q-canvas-fill` box the canvas sets its height to its column's. --%>
      <div data-canvas></div>
      <p data-canvas-failed hidden class="p-4 text-[13px]/5 text-muted">
        {failed_line(@mode)}
      </p>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".StagesCanvas">
      import {StagesCanvas} from "@/js/hooks/stages_canvas"
      export default StagesCanvas
    </script>
    """
  end

  defp failed_line(:edit),
    do: gettext("The canvas did not load. Reload the page to edit the stages.")

  defp failed_line(:view),
    do: gettext("The canvas did not load. Reload the page to see the stages.")

  @doc false
  # view/3 is what the canvas draws for `document` in `mode`: each stage's name, its
  # description (nil for none), its line for a track that skips it (`Words.card_condition/2`,
  # nil for none), its line for the handover for review (`Words.hands_over/1`, nil for
  # none), its lanes (`Words.card_lanes/3`), and lines, as text, with `offers`, the
  # tracks its gate offers (nil for none). The stages are the take-in process's
  # (`ApiaryWeb.StagesLive.Draft.stages/1`). `opts`: `selected`, `people`, `alerts`,
  # `marks`, `selectable`, `lanes`, `process` and `labels`, as the component's
  # attributes, and `names`, the name of each workflow by id (`Stages.workflow_names/1`).
  #
  # A `qory.process/v2` document also has `processes`, one lane per process in rank
  # order (`lanes/2`), and with `lanes: :edit`, `add_process`, the words of Add process
  # under the last lane. A v1 document has neither key.
  def view(document, mode, opts \\ []) when mode in [:edit, :view] do
    people = Keyword.get(opts, :people, %{})
    alerts = Keyword.get(opts, :alerts, %{})
    listed = Keyword.get(opts, :marks)
    names = Keyword.get(opts, :names, %{})
    stages = Draft.stages(document)

    %{
      editable: mode == :edit,
      selectable: Keyword.get(opts, :selectable, true),
      selected: Keyword.get(opts, :selected),
      first:
        case stages do
          [first | _] -> Words.add_before(first["name"])
          [] -> nil
        end,
      stages:
        for stage <- stages do
          lanes = Words.card_lanes(stage, document, names)

          %{
            id: stage["id"],
            name: stage["name"],
            description: Words.description(stage),
            label: Words.card_label(stage, people, document, lanes),
            lanes: lanes,
            gate: Words.gate_line(stage, people, document),
            add: Words.add_after(stage["name"]),
            alerts: Map.get(alerts, stage["id"], []),
            marks: marks(stage, listed, names)
          }
          |> put_words(:condition, Words.card_condition(stage, document))
          |> put_words(:hands_over, Words.hands_over(stage))
          |> put_words(:offers, Words.offers(stage, document))
        end
    }
    |> lanes(document, opts)
  end

  # The lanes of a v2 document (`view/3`): each process's `id`, its `number` in rank
  # order, its `name`, its `starts` (`Words.process_starts/2`), whether it is the
  # `column`, the take-in process whose stages are the cards, its `steps`, the name of
  # each other process's step, and whether it is `selected`. `lanes` says what the lanes
  # send, as the component's attribute, is `process_mode`. A v1 document has no lane.
  defp lanes(view, document, opts) do
    if Processes.v2?(document) do
      process_lanes(view, Processes.processes(document), opts)
      |> put_words(
        :add_process,
        if(Keyword.get(opts, :lanes, :read) == :edit, do: gettext("Add process"))
      )
    else
      view
    end
  end

  defp process_lanes(view, processes, opts) do
    labels = Keyword.get(opts, :labels, %{})
    names = Keyword.get(opts, :names, %{})
    selected = Keyword.get(opts, :process)
    column = Processes.take_in_process(%{"processes" => processes}) || %{}

    view
    |> Map.put(:process_mode, Keyword.get(opts, :lanes, :read))
    |> Map.put(
      :processes,
      for {process, number} <- Enum.with_index(processes, 1) do
        %{
          id: process["id"],
          number: number,
          name: process["name"],
          starts: Words.process_starts(process, labels),
          column: process == column,
          steps: if(process == column, do: [], else: steps(process, names)),
          selected: selected != nil and process["id"] == selected
        }
      end
    )
  end

  # The step of a process of one stage: its workflow by name, "No workflow" for none; for
  # a process of several stages, each stage's name.
  defp steps(%{"stages" => [stage]}, names) do
    case Processes.workflows(stage) do
      [] -> [gettext("No workflow")]
      workflows -> Enum.map(workflows, &Stages.workflow_name(names, &1))
    end
  end

  defp steps(process, _names), do: Enum.map(process["stages"] || [], & &1["name"])

  # The key of a card's data that a stage with a track, a condition or the handover mark
  # has, and no key for a stage with none, so that a process with none is drawn as it was.
  defp put_words(map, _key, nil), do: map
  defp put_words(map, key, text), do: Map.put(map, key, text)

  # Each workflow of the stage by id, with whether the harness lists it and its label,
  # which names it; none with no list.
  defp marks(_stage, nil, _names), do: %{}

  defp marks(stage, listed, names) do
    for id <- workflow_ids(stage), into: %{} do
      listed? = id in listed

      {id, %{listed: listed?, label: Words.mark_label(Stages.workflow_name(names, id), listed?)}}
    end
  end

  defp workflow_ids(stage) do
    Enum.flat_map(stage["sequence"] || [], fn
      %{"loop" => %{"body" => body}} -> Enum.map(body, &to_string(&1["workflow"]))
      entry -> [to_string(entry["workflow"])]
    end)
  end

  # The canvas's words, as text.
  defp words do
    %{
      label: gettext("Stages, in order"),
      node:
        gettext(
          "Press Enter to open the stage beside the canvas. Move it with the up and down arrow keys."
        ),
      node_read: gettext("Press Enter to open the stage beside the canvas."),
      node_view: gettext("View only: the stage's workflows and gate."),
      moved: gettext("Moved the selected stage."),
      no_workflow: gettext("No workflow"),
      zoom_in: gettext("Zoom in"),
      zoom_out: gettext("Zoom out"),
      controls: gettext("Canvas controls"),
      focus: gettext("Focus"),
      focus_title: gettext("Focus: the canvas takes the window (f)"),
      full_screen: gettext("Full screen"),
      leave_full_screen: gettext("Leave full screen")
    }
  end
end

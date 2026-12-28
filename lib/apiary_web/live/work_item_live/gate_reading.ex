defmodule ApiaryWeb.WorkItemLive.GateReading do
  # What a person reads before an approval, at the top of the tab of the stage that waits, at
  # full width: what runs changed since they last looked, what to look at with the acceptance
  # criteria that changed, what runs changed and why, the findings left unfixed, the outputs
  # that are missing, a version of another stage that the approval records and the tab shows
  # nowhere else, and a line for each optional output that was not made. The card in the rail has only what they do
  # (`ApiaryWeb.WorkItemLive.StageComponents`), and on another tab a link to the first part
  # (`heading/1`).
  #
  # `read/2` decides the parts from what the page read, once for each read of the page; the
  # rows of the changed criteria are in the frames under it (`rows/2`).
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.{GateChanges, StageComponents, StageTab, VerifyTab, Workflow}

  @dom_id "work-item-look"

  @doc false
  # read/2 is the parts for `flow` (`ApiaryWeb.WorkItemLive.Workflow.page/2`), each empty
  # where there is none; nil where the card asks for no approval
  # (`Workflow.asks_approval?/1`). `read` has `compared`, the changes of each
  # acceptance criteria artifact, `%{version_id:, changes:}` by its name, `note`
  # (`GateChanges.note_lines/4`) and `recorded`, the versions the approval records
  # (`Apiary.Stages.gate_frames/3`). At Explore, whose approval is of the proposal, only the
  # findings are a part.
  @spec read(map | nil, map) :: map | nil
  def read(%{ended: false} = flow, %{compared: compared, note: note, recorded: recorded}) do
    if Workflow.asks_approval?(flow) do
      read = %{
        stage: flow.stage.name,
        since: nil,
        look_at: [],
        compared: %{},
        note: [],
        unfixed: flow.unfixed || [],
        missing: [],
        recorded: [],
        unmade: [],
        by_person: Map.get(flow, :passes, :person) == :person
      }

      if flow.explore and (flow.confirm_gate or flow.on_answers != nil),
        do: read,
        else: %{
          read
          | since: flow.changed_since,
            look_at: flow.look_at,
            compared: compared,
            note: note,
            missing: if(flow.state == :at_gate, do: flow.missing_outputs, else: []),
            recorded: others(flow, compared, recorded),
            unmade: unmade(flow)
        }
    end
  end

  def read(_flow, _read), do: nil

  # The optional outputs with no version, by type, for the stage's tab; none for a stage with
  # no tab, which runs no workflow that makes one. The questions are on the Questions tab.
  defp unmade(flow) do
    for %{version: nil, required: false, type: type} <- flow.outputs,
        type != "questions",
        StageTab.current(flow) != nil,
        do: type
  end

  # The versions of other stages that an approval records and no frame shows: at a stage with
  # no tab, and at one with a `verification` output (`StageTab.verify_frames/2`). Every other
  # stage's tab has a frame for each version. Not those of the types it delivers, which the card names,
  # nor criteria whose changes the rows show, nor an input the tab frames.
  defp others(flow, compared, recorded) do
    tab? = StageTab.current(flow) != nil

    if StageTab.verify?(flow.stage) or not tab? do
      framed =
        if tab? and StageComponents.started_no_run?(flow),
          do: Enum.map(flow.inputs, & &1.type),
          else: []

      delivered = Enum.map(flow.delivered, & &1.type)
      types = ["questions", "review-comments"] ++ flow.stage.outputs ++ framed ++ delivered
      shown = for {_name, %{version_id: id}} <- compared, do: id

      for %{type: type, name: name, version: version} <- recorded,
          type not in types,
          version.public_id not in shown do
        change = flow.changes[version.public_id]

        %{
          type: type,
          name: name,
          version: version.number,
          version_id: version.public_id,
          mark: change && GateChanges.mark(change.of, change.whose),
          scenario: change[:scenario]
        }
      end
    else
      []
    end
  end

  @doc false
  # heading/1 is the heading of the first part of `read` (`read/2`), for the card's link to it
  # from another tab; nil where there is none.
  @spec heading(map | nil) :: String.t() | nil
  def heading(nil), do: nil

  def heading(read) do
    cond do
      read.since -> read.since.heading
      look?(read) -> look_heading()
      read.note != [] or changes(read) != [] -> note_heading()
      read.unfixed != [] -> unfixed_heading()
      read.missing != [] -> missing_heading(read)
      read.recorded != [] -> read.recorded |> hd() |> StageComponents.version_heading()
      true -> nil
    end
  end

  @doc false
  # any?/1 is whether `reading/1` shows something of `read`.
  @spec any?(map) :: boolean
  def any?(read), do: heading(read) != nil or read.unmade != []

  @doc false
  # dom_id/0 is the DOM id of the parts, for a link to them.
  def dom_id, do: @dom_id

  defp look?(read), do: read.look_at != [] or Enum.any?(changes(read), &(not by_qory?(&1)))

  defp changes(read), do: for({_name, %{changes: changes}} <- read.compared, c <- changes, do: c)

  # A change that no person asked for stands with what Qory changed.
  defp by_qory?(change), do: change.mark == GateChanges.by_qory()

  defp look_heading, do: gettext("Look at this before you accept the work")
  defp note_heading, do: gettext("What Qory changed")
  defp unfixed_heading, do: gettext("Findings left unfixed")

  defp missing_heading(read),
    do:
      gettext("%{stage} needs %{inputs}",
        stage: read.stage,
        inputs: StageComponents.outputs_words(read.missing)
      )

  @doc false
  # rows/2 is where the tab's `frames` have a row for each criterion: by the public id of a
  # version of the acceptance criteria, the DOM id of the frame's list and, for a
  # verification, its results. A verification has the newest criteria, `criteria_version`.
  @spec rows([map], String.t() | nil) :: %{String.t() => {String.t(), [map] | nil}}
  def rows(frames, criteria_version) do
    for frame <- Enum.reverse(frames),
        row = frame_rows(frame, "#{frame_id(frame)}-parts", criteria_version),
        into: %{},
        do: row
  end

  defp frame_rows(%{kind: :verification, read: {:verification, [_ | _] = read}}, id, version)
       when is_binary(version),
       do: {version, {id, read}}

  defp frame_rows(%{kind: :criteria, version_id: version}, id, _newest) when is_binary(version),
    do: {version, {id, nil}}

  defp frame_rows(_frame, _id, _newest), do: nil

  defp frame_id(frame), do: "work-item-tab-output-#{StageComponents.frame_key(frame)}"

  # The address of the row of a changed criterion: in the frame that has it, else in the
  # list of this block.
  defp row_path(%{version_id: version, id: id}, rows) do
    case rows[version] do
      {list, nil} -> "##{list}-#{id}"
      {list, results} -> "##{VerifyTab.row_id(list, results, id)}"
      nil -> "##{@dom_id}-criterion-#{id}"
    end
  end

  attr :read, :map, required: true, doc: "`read/2`"
  attr :rows, :map, default: %{}, doc: "`rows/2` of the tab"

  attr :version_path, :any,
    required: true,
    doc: "a function of a version's public id (`av_…`): its page"

  @doc false
  # reading/1 is the parts, each a frame with its heading, then a line for each optional
  # output that was not made.
  def reading(assigns) do
    {listed, unlisted} =
      assigns.read |> changes() |> Enum.split_with(&Map.has_key?(assigns.rows, &1.version_id))

    {by_qory, asked} = Enum.split_with(unlisted, &by_qory?/1)
    listed = Enum.reject(listed, &by_qory?/1)

    assigns =
      assign(assigns,
        id: @dom_id,
        look: look?(assigns.read),
        # "Changed on your request: AC-2, AC-3", a line for each mark.
        lines: Enum.map(Enum.uniq_by(listed, & &1.mark), &{&1.mark, marked(listed, &1.mark)}),
        # The changes that no frame of the tab has a row for.
        asked: asked,
        by_qory: by_qory
      )

    ~H"""
    <div :if={any?(@read)} id={@id} class="grid grid-cols-1 gap-5">
      <.part :if={@read.since} id={"#{@id}-since"} icon="hero-arrow-path-micro">
        <:heading>{@read.since.heading}</:heading>
        <GateChanges.changed_since
          id={"#{@id}-since-runs"}
          since={@read.since}
          by_person={@read.by_person}
          version_path={@version_path}
        />
      </.part>
      <.part :if={@look} id={"#{@id}-at"} icon="hero-flag-micro">
        <:heading>{look_heading()}</:heading>
        <ul :if={@read.look_at != []} id={"#{@id}-at-points"} class="grid gap-2 wrap-anywhere">
          <li :for={line <- @read.look_at}>
            <WorkItemComponents.run_text value={%{text: line}} key={:text} />
          </li>
        </ul>
        <div :if={@lines != []} id={"#{@id}-changed"} class="grid gap-1">
          <p :for={{mark, changes} <- @lines}>
            <.rich text={
              rich_gettext("%{change}: %{criteria}",
                change: mark,
                criteria:
                  changes
                  |> Enum.map(&{:href, row_path(&1, @rows), VerifyTab.shown_id(&1.id)})
                  |> Enum.intersperse(", ")
              )
            } />
          </p>
        </div>
        <.criteria changes={@asked} />
      </.part>
      <.part
        :if={@read.note != [] or @by_qory != []}
        id={"#{@id}-note"}
        icon="hero-pencil-square-micro"
      >
        <:heading>{note_heading()}</:heading>
        <GateChanges.note
          id={"#{@id}-note"}
          lines={@read.note}
          row={&row_path(&1, @rows)}
        />
        <.criteria changes={@by_qory} />
      </.part>
      <.part :if={@read.unfixed != []} id={"#{@id}-unfixed"} icon="hero-exclamation-triangle-micro">
        <:heading>{unfixed_heading()}</:heading>
        <WorkItemComponents.unfixed_findings
          id={"#{@id}-unfixed-list"}
          findings={@read.unfixed}
        />
      </.part>
      <.part :if={@read.missing != []} id={"#{@id}-missing"} icon="hero-exclamation-triangle-micro">
        <:heading>{missing_heading(@read)}</:heading>
      </.part>
      <.part
        :for={other <- @read.recorded}
        id={"#{@id}-recorded-#{StageComponents.frame_key(other)}"}
        icon="hero-document-text-micro"
      >
        <:heading>
          <.link navigate={@version_path.(other.version_id)} class="text-accent">
            {StageComponents.version_heading(other)}
          </.link>
        </:heading>
        <p :if={other.mark} class="text-warning">{other.mark}</p>
        <VerifyTab.scenario_steps
          :if={other.scenario}
          id={"#{@id}-recorded-#{StageComponents.frame_key(other)}-scenario"}
          scenario={other.scenario}
        />
      </.part>
      <p :for={type <- @read.unmade} id={"#{@id}-unmade-#{type}"} class="text-xs text-muted">
        {WorkItemComponents.output_heading(type)} · {gettext("Optional, none")}
      </p>
    </div>
    """
  end

  attr :changes, :list, required: true

  defp criteria(assigns) do
    assigns = assign(assigns, :id, "#{@dom_id}-criterion")

    ~H"""
    <ul :if={@changes != []} class="grid gap-3">
      <li :for={change <- @changes} id={"#{@id}-#{change.id}"} class="wrap-anywhere">
        <p id={"#{@id}-#{change.id}-text"}>
          <span class="font-medium">{VerifyTab.shown_id(change.id)}</span>
          <GateChanges.marked_words words={change.text} />
        </p>
        <GateChanges.change_lines id={"#{@id}-#{change.id}"} change={change} />
      </li>
    </ul>
    """
  end

  defp marked(changes, mark), do: Enum.filter(changes, &(&1.mark == mark))

  attr :id, :string, required: true
  attr :icon, :string, required: true
  slot :heading, required: true
  slot :inner_block

  defp part(assigns) do
    ~H"""
    <section id={@id} class="q-xp-frame" aria-labelledby={"#{@id}-h"}>
      <div class="q-xp-frame-h">
        <.icon name={@icon} class="q-xp-frame-i size-4" />
        <h2 id={"#{@id}-h"} class="q-xp-frame-t">{render_slot(@heading)}</h2>
      </div>
      <div :if={@inner_block != []} class="q-xp-body q-xp-needs-body grid gap-3 text-[13px]/5">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end
end

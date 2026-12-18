defmodule ApiaryWeb.SpendDialog do
  # The confirmation before an action that spends: one that starts a run, which takes a
  # machine, or a Rebuild, after which the next run builds its image. The action's click opens a dialog over
  # the page, with the action's name as a question, one line on what starts, the
  # action's fields where it has them, and Cancel and the action's name. Only the
  # confirm button acts.
  #
  # **The page's part.** A page keeps the open confirmation in its `:spend` assign, nil
  # while none is open. Where a click starts a run, the page assigns `ask/3`'s map and
  # does nothing else; `dialog/1` draws it. The confirm button sends `"spend_confirm"`
  # with the dialog's fields: the page takes the map (`take/2`), sets `:spend` to nil
  # first, and acts with the action's event and the click's params, the dialog's fields
  # put over them. A second `"spend_confirm"` finds `:spend` nil and does nothing, so a
  # double click starts one run. `"spend_cancel"` sets `:spend` to nil and changes
  # nothing else; the page's fields keep what the reader typed.
  #
  # **The dialog** is a native `<dialog>` opened modal by the `SpendDialog` hook
  # (`assets/js/hooks/spend_dialog.js`): the page under it is inert, so focus stays in
  # it. Focus goes to Cancel, not to the confirm button, where an Enter held down from
  # the action's button would confirm at once; with `focus` set, it goes to that element
  # (`data-focus`). Focus goes back to the action's button (`return_to`) when the dialog
  # closes. Escape and a click outside the box send `"spend_cancel"`.
  # LiveView disables the confirm button while its submit is in flight.
  #
  # **The process version.** While the workspace has a trial, the dialog of an act that
  # starts a run has the field Process version, Current or a trial, for a member who may
  # pick one (`choose/2`). The page opens each version's confirmation and the dialog shows
  # the picked one's, so its line follows the pick (`version/2`).
  #
  # `frame/1` is the dialog with any body and width, for an action whose confirmation
  # shows more than a line and a note. With a `side`, it is the wide dialog: a box almost
  # as tall as the window, a head with the title and a close button (×), a body edge to
  # edge whose two columns, the body and the side, scroll apart, and a foot with a line
  # beside the buttons (`foot_line`). Its focus opens on Cancel, as for any dialog, or
  # on the element whose id is `focus`. With a `body_label`, its first column is a region with that name for a screen
  # reader; without one, a plain block.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.Organisations.Workspace
  alias Apiary.Stages
  alias Apiary.WorkspaceSetup
  alias ApiaryWeb.NodeComponents
  alias ApiaryWeb.WorkItemLive.StageComponents

  @note_units 2 * 2_000

  # The box's distance from the top of the page, in px, as in the approved pictures.
  @top 170

  @typedoc """
  An open confirmation: the action's `event` and the `params` of its click, the dialog's
  `title` and `action` (the confirm button's words), its `line`, rich text, or nil where
  the act starts no run, the id of the action's button (`return_to`), the action's note,
  or nil for none, and the box's distance from the top of the page in px (`top`).
  `lines` is nil, or the line with no note (`plain`) and the line with a note (`noted`),
  where the note changes what starts, with the confirm button's words (`actions`) and the
  title (`titles`) for each: the dialog then shows the ones for the note typed
  (`noted/2`). `criteria` is nil, or the acceptance criteria a note can tick (`options`,
  each `%{id:, text:}`) with the ids ticked (`ticked`) and the first locked stage from
  where the run starts, or nil where the run starts in a locked stage (`locked_from`).
  `versions` and `version` are the process versions to pick from and the picked one
  (`choose/2`).
  """
  @type t :: %{
          optional(:versions) => [%{value: String.t(), label: String.t(), spend: t}],
          optional(:version) => String.t(),
          event: String.t(),
          params: map,
          title: String.t(),
          action: String.t(),
          line: term,
          return_to: String.t() | nil,
          top: pos_integer,
          note: nil | %{value: String.t(), optional: boolean, hint: String.t() | nil},
          lines:
            nil
            | %{
                plain: term,
                noted: term,
                actions: %{plain: String.t(), noted: String.t()},
                titles: %{plain: String.t(), noted: String.t()}
              },
          criteria: nil | %{options: [map], ticked: [String.t()], locked_from: String.t() | nil}
        }

  # ask/3 is the confirmation of `event`, sent with `params`; `opts` has `:title`,
  # `:action`, `:line` and `:return_to`, and `:note` for an action with a note: the
  # dialog then shows the note's field with `params["note"]`, and `optional` and `hint`
  # as set in `:note`; `:top` for a box at another distance from the top than 170 px;
  # `:noted_line`, with `:note`, for the line where the note is not blank, `:line` then
  # being the line with no note; either is nil where that act starts no run, and the
  # dialog then shows no line. `:noted_action`, with `:noted_line`, is the confirm button's
  # words where the note is not blank, `:action` then being those with no note; `:action`
  # by default. `:noted_title`, with `:noted_line`, is the title where the note is not
  # blank, as `:noted_action` is the button's words; `:title` by default. `:criteria`,
  # with `:note`, is the acceptance criteria the note can tick
  # (`ApiaryWeb.WorkItemLive.StageComponents.note_criteria/1`), shown under the note with
  # the ids of `params["criteria"]` ticked; none for []. `:locked_from` is the stage the
  # boxes' hint names (`locked_from` of that component), nil by default.
  @doc false
  @spec ask(String.t(), map, keyword) :: t
  def ask(event, params, opts) do
    note =
      case Keyword.get(opts, :note) do
        nil ->
          nil

        note ->
          %{
            value: note_value(params["note"]),
            optional: Keyword.get(note, :optional, true),
            hint: Keyword.get(note, :hint)
          }
      end

    criteria =
      case {note, Keyword.get(opts, :criteria, [])} do
        {%{}, [_ | _] = options} ->
          %{
            options: options,
            ticked: ids(params["criteria"]),
            locked_from: Keyword.get(opts, :locked_from)
          }

        _none ->
          nil
      end

    lines =
      if note && Keyword.has_key?(opts, :noted_line),
        do: %{
          plain: Keyword.fetch!(opts, :line),
          noted: Keyword.fetch!(opts, :noted_line),
          actions: %{
            plain: Keyword.fetch!(opts, :action),
            noted: Keyword.get(opts, :noted_action, Keyword.fetch!(opts, :action))
          },
          titles: %{
            plain: Keyword.fetch!(opts, :title),
            noted: Keyword.get(opts, :noted_title, Keyword.fetch!(opts, :title))
          }
        },
        else: nil

    noted(
      %{
        event: event,
        params: params,
        title: Keyword.fetch!(opts, :title),
        action: Keyword.fetch!(opts, :action),
        line: Keyword.fetch!(opts, :line),
        return_to: Keyword.get(opts, :return_to),
        top: top(Keyword.get(opts, :top, @top)),
        note: note,
        lines: lines,
        criteria: criteria
      },
      note && note.value
    )
  end

  # choose/2 is the confirmation with the field Process version: `current`, the act's in
  # the workspace's current version, chosen, and each `{number, confirmation}` of `trials`.
  # `current` is nil where the act cannot be in that version, and as it is for no trial.
  @doc false
  @spec choose(t | nil, [{pos_integer, t}]) :: t | nil
  def choose(current, []), do: current

  def choose(current, trials) do
    versions =
      if(current, do: [%{value: "", label: current_label(), spend: current}], else: []) ++
        for {number, spend} <- trials,
            do: %{value: Integer.to_string(number), label: trial_label(number), spend: spend}

    picked(versions, hd(versions))
  end

  # without_run/1 is the confirmation `spend` of an act that starts no run.
  @doc false
  @spec without_run(t) :: t
  def without_run(spend), do: %{spend | line: nil, lines: nil}

  # version/2 is the confirmation for the process version `value` picked in the dialog,
  # with the note and the ticks it has; as it is for any other value.
  @doc false
  @spec version(t, term) :: t
  def version(%{versions: versions} = spend, value) do
    case Enum.find(versions, &(&1.value == value)) do
      nil ->
        spend

      version ->
        versions
        |> picked(version)
        |> noted(spend.note && spend.note.value)
        |> ticked(spend.criteria && spend.criteria.ticked)
    end
  end

  def version(spend, _value), do: spend

  defp picked(versions, %{value: value, spend: spend}),
    do: Map.merge(spend, %{versions: versions, version: value})

  # current_label/0 and trial_label/1 are the choices of the field Process version.
  @doc false
  @spec current_label() :: String.t()
  def current_label, do: gettext("Current")

  @doc false
  @spec trial_label(pos_integer) :: String.t()
  def trial_label(number), do: gettext("Trial %{number}", number: number)

  # noted/2 is the confirmation with the note `value` typed in the dialog, and the line,
  # the confirm button's words and the title for it where the confirmation has `lines`:
  # `noted` for a note that is not blank, else `plain`.
  @doc false
  @spec noted(t, term) :: t
  def noted(%{note: nil} = spend, _value), do: spend

  def noted(%{lines: nil} = spend, value),
    do: %{spend | note: %{spend.note | value: note_value(value)}}

  def noted(%{lines: lines} = spend, value) do
    value = note_value(value)
    noted? = String.trim(value) != ""
    line = if noted?, do: lines.noted, else: lines.plain
    action = if noted?, do: lines.actions.noted, else: lines.actions.plain
    title = if noted?, do: lines.titles.noted, else: lines.titles.plain
    %{spend | note: %{spend.note | value: value}, line: line, action: action, title: title}
  end

  # ticked/2 is the confirmation with the criteria ticked in the dialog, `ids`.
  @doc false
  @spec ticked(t, term) :: t
  def ticked(%{criteria: %{} = criteria} = spend, ids),
    do: %{spend | criteria: %{criteria | ticked: ids(ids)}}

  def ticked(spend, _ids), do: spend

  defp ids(ids), do: for(id <- List.wrap(ids), is_binary(id), do: id)

  # `:top` of `ask/3`: an integer of px; any other value raises.
  defp top(top) when is_integer(top), do: top

  defp top(other),
    do: raise(ArgumentError, "Pass :top to ask/3 as an integer of px, not #{inspect(other)}.")

  defp note_value(value) when is_binary(value), do: value
  defp note_value(_value), do: ""

  # shown?/2 is whether the confirm `dialog` sent is of the process version the open
  # confirmation `spend` shows: false where the dialog has the field Process version and
  # sent another value than the picked one (`version/2`); true otherwise.
  @doc false
  @spec shown?(t, map) :: boolean
  def shown?(%{versions: _versions, version: picked}, dialog) do
    case dialog["process_version"] do
      value when is_binary(value) -> value == picked
      _none -> true
    end
  end

  def shown?(_spend, _dialog), do: true

  # take/2 is the open confirmation's event and the params to act with: the click's,
  # with the dialog's note over them where the dialog has a note field, and the
  # criteria ticked in the dialog where it shows them, [] for none, any other value as it
  # came, for the act to refuse, and the process version picked, `process_version`, where
  # the dialog has the field; nil while no confirmation is open.
  @doc false
  @spec take(t | nil, map) :: {String.t(), map} | nil
  def take(nil, _params), do: nil

  def take(%{versions: _versions, version: picked} = spend, dialog) do
    {event, params} = spend |> Map.drop([:versions, :version]) |> take(dialog)
    {event, Map.put(params, "process_version", dialog["process_version"] || picked)}
  end

  def take(%{event: event, params: params, note: nil}, _dialog), do: {event, params}

  def take(%{event: event, params: params} = spend, dialog) do
    params = Map.put(params, "note", note_value(dialog["note"]))

    case spend do
      %{criteria: %{}} -> {event, Map.put(params, "criteria", dialog["criteria"] || [])}
      _none -> {event, params}
    end
  end

  ## The lines

  # run_line/2 is what a run starts: `{:workflow, id, stage}` where the code knows the
  # run's workflow, with the name of the stage the run is in, else `{:stage, name}`, the
  # stage whose next run it is; on a machine, in the words of `machine/1`.
  @doc false
  @spec run_line({:workflow, String.t(), String.t()} | {:stage, String.t()}, Workspace.t()) ::
          term
  def run_line({:workflow, _workflow, stage}, %Workspace{} = workspace) do
    gettext("Starts %{stage} on %{machine}.", stage: stage, machine: machine(workspace))
  end

  def run_line({:stage, stage}, %Workspace{} = workspace) do
    gettext("Runs %{stage} again on %{machine}.",
      stage: stage,
      machine: machine(workspace)
    )
  end

  # process_line/2 is what Request changes at a gate starts where a process that starts
  # besides at take in reads the note: a run of `workflow`, by its name in `names`, the
  # workspace's workflow names that the page read once (`Apiary.Stages.workflow_names/1`),
  # else its id.
  @doc false
  @spec process_line(String.t(), %{String.t() => String.t()}) :: term
  def process_line(workflow, names) when is_binary(workflow),
    do: gettext("Runs %{workflow}.", workflow: Stages.workflow_name(names, workflow))

  # take_in_line/3 is what a take in starts, said with the action's name (`action`, the
  # confirm button's words), from what `Apiary.Stages.take_in_starts/2` reads: Explore,
  # whatever its workflow, on a machine; nil where the take in starts no run, so the foot
  # has no line.
  @doc false
  @spec take_in_line(String.t(), {:run, String.t() | nil} | :none, Workspace.t()) ::
          term | nil
  def take_in_line(action, {:run, _workflow}, %Workspace{} = workspace) do
    gettext("%{action} starts Explore on %{machine}.",
      action: action,
      machine: machine(workspace)
    )
  end

  def take_in_line(_action, :none, %Workspace{}), do: nil

  # start_line/2 is what a take in that starts at a stage the person picks starts, said
  # with the action's name (`action`): a run, on a machine.
  @doc false
  @spec start_line(String.t(), Workspace.t()) :: term
  def start_line(action, %Workspace{} = workspace),
    do:
      gettext("%{action} starts a run on %{machine}.",
        action: action,
        machine: machine(workspace)
      )

  # test_line/1 is what the set-up's Run the test starts: a run of the harness built in.
  @doc false
  @spec test_line(Workspace.t()) :: String.t()
  def test_line(%Workspace{} = workspace) do
    gettext("Starts a run of qory's hello example on %{machine}.", machine: machine(workspace))
  end

  # build_line/1 is what a target's Rebuild asks for: in the target's workspace, the next
  # run of the target on each CPU architecture of a machine builds the image again,
  # before its work.
  @doc false
  @spec build_line(Workspace.t()) :: String.t()
  def build_line(%Workspace{name: name}),
    do:
      gettext(
        "In %{workspace}, the next run on each machine architecture builds the image again first.",
        workspace: name
      )

  # The machine a run takes: the one pool that serves the workspace's runs
  # (`Apiary.WorkspaceSetup.serving_pools/1`), in the words the pages use in a sentence
  # (`ApiaryWeb.NodeComponents.in_text/2`); with more than one, a machine of a pool in the
  # workspace; with none, a machine with no pool.
  defp machine(%Workspace{} = workspace) do
    case WorkspaceSetup.serving_pools(workspace) do
      [] -> gettext("a machine")
      [%{name: name} = pool] when is_binary(name) -> NodeComponents.in_text(pool)
      _more -> gettext("a machine of a pool in %{workspace}", workspace: workspace.name)
    end
  end

  ## The dialog

  attr :spend, :map, required: true, doc: "the open confirmation (`ask/3`)"
  attr :id, :string, default: "spend-dialog"

  # The open confirmation: its line, then the action's note, where it has one. Where the
  # note changes what starts (`lines`), the form sends `"spend_note"` as the note changes,
  # and the page sets the confirmation to `noted/2`'s.
  @doc false
  def dialog(assigns) do
    ~H"""
    <.frame
      id={@id}
      title={@spend.title}
      action={@spend.action}
      return_to={@spend.return_to}
      describedby={@spend.line && "#{@id}-line"}
      top={@spend.top}
      change={(@spend[:lines] || @spend[:versions]) && "spend_note"}
    >
      <p :if={@spend.line} id={"#{@id}-line"}><.rich text={@spend.line} /></p>
      <.version_input
        :if={@spend[:versions]}
        id={"#{@id}-version"}
        versions={@spend.versions}
        value={@spend.version}
      />
      <.input
        :if={@spend.note}
        id={"#{@id}-note"}
        name="note"
        type="textarea"
        value={@spend.note.value}
        label={gettext("Note")}
        optional={@spend.note.optional}
        hint={@spend.note.hint}
        rows="3"
        maxlength={note_units()}
      />
      <StageComponents.note_criteria
        :if={@spend[:criteria]}
        id={"#{@id}-criteria"}
        criteria={@spend.criteria.options}
        ticked={@spend.criteria.ticked}
        locked_from={@spend.criteria.locked_from}
      />
    </.frame>
    """
  end

  attr :id, :string, required: true
  attr :versions, :list, required: true, doc: "the choices, each with its `value` and `label`"
  attr :value, :string, required: true

  # The field Process version of a dialog that starts a run (the moduledoc).
  @doc false
  def version_input(assigns) do
    ~H"""
    <.input
      id={@id}
      name="process_version"
      type="select"
      value={@value}
      label={gettext("Process version")}
      options={for version <- @versions, do: {version.label, version.value}}
    />
    """
  end

  defp note_units, do: @note_units

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :action, :string, required: true, doc: "the confirm button's words: the action's name"

  attr :return_to, :string,
    default: nil,
    doc: "the id of the action's button, which takes the focus back"

  attr :top, :integer,
    default: @top,
    doc: "the box's distance from the top of the page, in px"

  attr :describedby, :string,
    default: nil,
    doc: "the id of the line on what starts, which a screen reader reads with the title"

  attr :width, :string, default: nil, doc: "the box's CSS width; 500 px wide, or less, unless set"
  attr :confirm, :string, default: "spend_confirm", doc: "the event the confirm button sends"
  attr :cancel, :string, default: "spend_cancel", doc: "the event Cancel sends"

  attr :change, :string,
    default: nil,
    doc: "the event the form sends as its fields change; none unless set"

  attr :focus, :string,
    default: nil,
    doc: "the id of the element that takes the focus as the dialog opens; Cancel's unless set"

  slot :inner_block, required: true, doc: "the body: what starts, and the action's fields"

  attr :body_label, :string,
    default: nil,
    doc:
      "the wide dialog's name of its first column, the body, for a screen reader; nil makes the column no region"

  slot :side, doc: "the wide dialog's second column, beside the body"
  slot :foot_line, doc: "the wide dialog's line beside the buttons: what starts"

  # The dialog with any body, as `dialog/1` fills it; with a `side`, the wide dialog.
  @doc false
  def frame(%{side: [_ | _]} = assigns) do
    ~H"""
    <dialog
      id={@id}
      class="q-spend q-spend-wide"
      style={"padding-top: #{Integer.to_string(@top)}px"}
      aria-labelledby={"#{@id}-title"}
      aria-describedby={@describedby}
      phx-hook="SpendDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      phx-window-keydown={@cancel}
      phx-key="Escape"
      data-return={@return_to}
      data-focus={@focus || "#{@id}-cancel"}
    >
      <form
        id={"#{@id}-form"}
        class="q-spend-box"
        style={@width && "width: min(#{@width}, 100%)"}
        phx-submit={@confirm}
        phx-change={@change}
        phx-click-away={@cancel}
        novalidate
      >
        <div class="q-spend-head">
          <h2 id={"#{@id}-title"} class="q-spend-t">{@title}</h2>
          <.button
            id={"#{@id}-close"}
            type="button"
            variant="ghost"
            class="btn-square"
            phx-click={@cancel}
            aria-label={gettext("Close")}
            title={gettext("Close")}
          >
            <.icon name="hero-x-mark-micro" class="size-3.5" />
          </.button>
        </div>
        <div class="q-spend-cols">
          <div class="q-spend-col" role={@body_label && "region"} aria-label={@body_label}>
            {render_slot(@inner_block)}
          </div>
          <div class="q-spend-col q-spend-side">{render_slot(@side)}</div>
        </div>
        <div class="q-spend-foot">
          <p :if={@foot_line != []} id={"#{@id}-line"} class="q-spend-line">
            {render_slot(@foot_line)}
          </p>
          <.button id={"#{@id}-cancel"} type="button" phx-click={@cancel}>
            {gettext("Cancel")}
          </.button>
          <.button id={"#{@id}-go"} type="submit" variant="primary">{@action}</.button>
        </div>
      </form>
    </dialog>
    """
  end

  def frame(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="q-spend"
      style={"padding-top: #{Integer.to_string(@top)}px"}
      aria-labelledby={"#{@id}-title"}
      aria-describedby={@describedby}
      phx-hook="SpendDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      phx-window-keydown={@cancel}
      phx-key="Escape"
      data-return={@return_to}
      data-focus={@focus || "#{@id}-cancel"}
    >
      <form
        id={"#{@id}-form"}
        class="q-spend-box"
        style={@width && "width: min(#{@width}, 100%)"}
        phx-submit={@confirm}
        phx-change={@change}
        phx-click-away={@cancel}
        novalidate
      >
        <h2 id={"#{@id}-title"} class="q-spend-t">{@title}</h2>
        <div class="q-spend-body">{render_slot(@inner_block)}</div>
        <div class="q-spend-foot">
          <.button id={"#{@id}-cancel"} type="button" phx-click={@cancel}>
            {gettext("Cancel")}
          </.button>
          <.button id={"#{@id}-go"} type="submit" variant="primary">{@action}</.button>
        </div>
      </form>
    </dialog>
    """
  end
end

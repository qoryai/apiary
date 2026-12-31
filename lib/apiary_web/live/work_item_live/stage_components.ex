defmodule ApiaryWeb.WorkItemLive.StageComponents do
  # The stage parts of the work item page and the board under the workflow model
  # (`ApiaryWeb.WorkItemLive.Workflow`): the stage track, the stage card in the rail (its
  # state: running, waiting for inputs, for answers or for a workflow, escalated, at the
  # gate, done), the runs, the approval marks, and the board's columns.
  #
  # Every component takes the plain maps `ApiaryWeb.WorkItemLive.Workflow.page/2` and
  # `board/1` give. Stage names, workflow names, artifact types and gaps come from the
  # workspace's process, its harness and its runs: a component only interpolates them,
  # so HEEx escapes them.
  #
  # The events the stage card sends, each with `number`, the work item's number:
  #
  #   * `"stage_approve"` - Approve, with `note`;
  #   * `"stage_resolve"` - an escalation action: `how` (`accept`, `another_round` or
  #     `move_back`), `note`, and `stage` for `move_back`; or, with no `how`, `switch`, the
  #     id of the track to switch to, or `move_back`, the id of the stage a Move back menu
  #     item moves back to;
  #   * `"stage_move"` - Move back while the stage waits for inputs, or at the gate from the
  #     header's More: `stage` and `note`.
  #
  # Each form with a note also sends `criteria`, the ids of the acceptance criteria ticked
  # under it (`note_criteria/1`), absent where none is ticked.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias ApiaryWeb.{
    ChangeRequestComponents,
    MemberComponents,
    PauseWords,
    People,
    PreparationComponents,
    SettingsComponents
  }

  alias QoryUI.RichText

  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.{Feedback, StageTab, VerifyTab, Workflow}

  @note_units 2 * 2_000

  ## The stage track

  @doc """
  The stages of the version the work item is in, in order: those before the current
  stage done, the current one the current step (`aria-current="step"`), amber while it
  waits for a person.
  """
  attr :id, :string, default: "work-item-head-stages"
  attr :page, :map, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.page/2`"

  def process_track(assigns) do
    assigns = assign(assigns, :wait, waits?(assigns.page.state) and !assigns.page.ended)

    ~H"""
    <div id={@id} class="q-wi-track">
      <ol aria-label={gettext("Stages")} class="flex-wrap">
        <li
          :for={{stage, i} <- Enum.with_index(@page.stages, 1)}
          id={"#{@id}-#{stage.id}"}
          class={[
            "q-wi-stage",
            "q-wi-stage-#{track_class(stage.at)}",
            stage[:not_run] && "q-wi-stage-skipped",
            stage.at == :now && @wait && "q-wi-stage-wait"
          ]}
          aria-current={stage.at == :now && "step"}
        >
          <span class="q-wi-stage-n" aria-hidden="true">
            <%= cond do %>
              <% stage[:not_run] -> %>
              <% stage.at == :done -> %>
                <.icon name="hero-check-micro" class="size-3" />
              <% true -> %>
                {i}
            <% end %>
          </span>
          {stage.name}
          <span :if={stage[:not_run]} id={"#{@id}-#{stage.id}-not-run"} class="q-wi-stage-note">
            {gettext("not run")}
          </span>
        </li>
      </ol>
    </div>
    """
  end

  # The stage's waiting or running run: it has a path only at Explore.
  defp live_run(page),
    do: Enum.find(page.runs, &(&1.shows in [:running, :queued] and &1.stage_id == page.stage.id))

  defp track_class(:done), do: "done"
  defp track_class(:now), do: "now"
  defp track_class(:todo), do: "todo"

  defp waits?(state),
    do: state in [:waiting_inputs, :waiting_answers, :waiting_workflow, :escalated, :at_gate]

  ## The stage card

  @doc """
  The current stage in the rail: its name, its state and round, then what the state
  needs. Waiting for inputs lists each missing required input with Add; its Move back is in
  the body (`move_block/1`); waiting for answers links to the block "Your decision on
  <stage>" while an escalation waits too; waiting for a workflow names the workflow the
  harness no longer declares; escalated has no control, as the block has them all, only a
  link to the block where it is on another tab; at the gate shows the gate card. At the card's foot is the column
  (`ApiaryWeb.WorkItemLive.Feedback.column/1`), where the reader can answer or comment.
  What to read before an approval is on the stage's tab
  (`ApiaryWeb.WorkItemLive.GateReading`), and on another tab the card links to it (`look`).
  """
  attr :id, :string, default: "work-item-stage"
  attr :page, :map, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.page/2`"
  attr :number, :integer, required: true, doc: "the work item's number"

  attr :look, :map,
    default: nil,
    doc: "on another tab, the first part of what to read before an approval, `%{words:, path:}`"

  attr :answers_path, :string,
    default: nil,
    doc: "the current stage's tab, with the questions, for a card with no column"

  attr :column, :map,
    default: nil,
    doc:
      "while questions wait, another process's included, or at the gate, `ApiaryWeb.WorkItemLive.Feedback.column/1`'s; nil for none"

  attr :check, :any,
    default: nil,
    doc:
      "Check the harness again: `:checking`, `{:still_missing, workflow}`, `{:failed, message}` with `message` as rich text (`QoryUI.RichText`), or nil"

  attr :notice, :string,
    default: nil,
    doc:
      "why the page did not act: the work item moved, or a move back went forward; nil while the block with the buttons shows it (`needs_block/1`, `move_block/1`)"

  attr :needs_path, :string,
    default: "#work-item-needs",
    doc: "where the block \"Your decision on <stage>\" is (`needs_block/1`)"

  attr :plain, :boolean,
    default: false,
    doc: "whether its filled button is plain: while a red confirmation on the page is open"

  attr :change_noun, :map,
    default: nil,
    doc: "as in `ApiaryWeb.ChangeRequestComponents.change_requests/1`"

  attr :workspace, :any, default: nil, doc: "the workspace, whose domain chooses the icons"

  attr :run_path, :any,
    default: nil,
    doc: "a function of a run's number to its page, or nil; nil for no links"

  attr :with_member, :map,
    default: nil,
    doc: "who has the work item (`ApiaryWeb.MemberComponents.of/2`), nil for none"

  attr :now, :any, default: nil, doc: "the time it is drawn at"

  def stage_card(assigns) do
    ~H"""
    <section
      id={@id}
      class={["q-wi-step", waits?(@page.state) && @page.can_decide && "q-wi-step-ask"]}
      aria-labelledby={"#{@id}-h"}
      data-mockup-beside
    >
      <div class="q-wi-step-h">
        <h2 id={"#{@id}-h"}>{@page.stage.name}</h2>
        <span id={"#{@id}-state"}>
          <.state_badge state={shown_state(@page)} words={shown_words(@page)} />
        </span>
        <WorkItemComponents.run_link
          :if={@page.state == :running}
          id={"#{@id}-run-link"}
          run={live_run(@page)}
        />
      </div>
      <MemberComponents.with_line :if={@with_member} member={@with_member} now={@now} />
      <p :if={started(@page)} id={"#{@id}-started"}>
        <.rich text={
          rich_gettext("Started at %{stage}: %{why}",
            stage: @page.stage.name,
            why: Markdown.inline(started(@page))
          )
        } />
      </p>
      <p :if={@page.rounds && !@page.at_explore} id={"#{@id}-round"}>
        {gettext("Review round %{round} of %{rounds}",
          round: Format.number(@page.round || 1),
          rounds: Format.number(@page.rounds)
        )}
      </p>
      <p
        :if={@notice && !foot?(@page, @column)}
        id={"#{@id}-notice"}
        class="q-xp-err"
        role="alert"
      >
        {@notice}
      </p>
      <.stage_body
        id={@id}
        page={@page}
        number={@number}
        look={@look}
        answers_path={@answers_path}
        column={@column}
        notice={@notice}
        check={@check}
        needs_path={@needs_path}
        plain={@plain}
        change_noun={@change_noun}
        workspace={@workspace}
        run_path={@run_path}
      />
      <Feedback.column
        :if={@column && @page.state != :at_gate}
        number={@number}
        column={@column}
        bar
      >
        <:error><.notice_line id={@id} notice={@notice} /></:error>
        <:approve :if={:approve in gate_controls(@page, @column)}>
          <.approve
            id={"#{@id}-gate"}
            page={@page}
            number={@number}
            column={@column}
            plain={@plain}
          />
        </:approve>
      </Feedback.column>
    </section>
    """
  end

  # Whether the card has the buttons Approve and Send at its foot, where the notice is above
  # them.
  defp foot?(_page, %{}), do: true
  defp foot?(%{state: :at_gate} = page, nil), do: gate_controls(page, nil) != []
  defp foot?(_page, nil), do: false

  # Why the take in started at the current stage, from the run that picked it; nil at any
  # other stage, and where a member picked it.
  defp started(%{start: %{stage_id: id, reason: why}, stage: %{id: id}}) when is_binary(why),
    do: why

  defp started(_page), do: nil

  @doc """
  The rail's card while the work item is in no stage at the start of its take in
  (`ApiaryWeb.WorkItemLive.Workflow.start/2`): its start run, as any run reads, with its
  state and a link to it. Once that run ended with no stage picked, why, and Start at: the
  stages the work can start at, the last chosen.
  """
  attr :id, :string, default: "work-item-start"
  attr :start, :map, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.start/2`"
  attr :run, :map, default: nil, doc: "the start run as the page shows it, nil for none"
  attr :status, :atom, default: nil, doc: "the work item's status (`Apiary.WorkItems.Explore`)"
  attr :error, :string, default: nil, doc: "why the last Start at was refused, nil for none"

  attr :with_member, :map,
    default: nil,
    doc: "who has the work item (`ApiaryWeb.MemberComponents.of/2`), nil for none"

  attr :now, :any, default: nil, doc: "the time it is drawn at"

  def start_card(assigns) do
    assigns =
      assign(assigns,
        state: if(assigns.status in [:queued, :running], do: assigns.status),
        form: to_form(%{"stage" => assigns.start.picks |> List.last() |> pick_id()}, as: :start)
      )

    ~H"""
    <section
      id={@id}
      class={["q-wi-step", @start.picks != [] && "q-wi-step-ask"]}
      aria-labelledby={"#{@id}-h"}
    >
      <div class="q-wi-step-h">
        <h2 id={"#{@id}-h"}>{@start.name}</h2>
        <span :if={@state} id={"#{@id}-state"}>
          <.state_badge state={@state} words={state_words(@state)} />
        </span>
        <WorkItemComponents.run_link id={"#{@id}-run-link"} run={@run} />
      </div>
      <MemberComponents.with_line :if={@with_member} member={@with_member} now={@now} />
      <ul :if={@start.points not in [nil, []]} id={"#{@id}-points"} class="q-wi-points">
        <li :for={point <- @start.points}>
          <WorkItemComponents.run_text value={%{text: point["text"] || point[:text]}} key={:text} />
        </li>
      </ul>
      <.form :if={@start.picks != []} for={@form} id={"#{@id}-form"} phx-submit="start_at" novalidate>
        <.input
          field={@form[:stage]}
          type="radio"
          label={gettext("Start at")}
          options={Enum.map(@start.picks, &{&1.name, &1.id})}
        />
        <.button id={"#{@id}-submit"} type="submit" variant="primary" class="mt-3">
          {gettext("Start at")}
        </.button>
      </.form>
      <p :if={@error} id={"#{@id}-error"} role="alert" class="mt-2 text-sm text-error">
        {@error}
      </p>
    </section>
    """
  end

  defp pick_id(nil), do: nil
  defp pick_id(%{id: id}), do: id

  @doc false
  # start_status/1 is the status of a work item in no stage at the start of its take in,
  # by `status` (`Apiary.WorkItems.Explore`), in place of Explore's words: Queued or
  # Running while its start run is, else it waits for a person to pick the stage.
  @spec start_status(atom) :: %{words: String.t(), mark: atom}
  def start_status(:queued), do: %{words: gettext("Queued"), mark: :todo}
  def start_status(:running), do: %{words: gettext("Running"), mark: :run}
  def start_status(_status), do: %{words: gettext("Waits for a person"), mark: :wait}

  @doc """
  The stage's state as the stage card shows it, as a badge: on the step card, where it is
  the one card of the stage at Explore.
  """
  attr :id, :string, default: "work-item-step-state"
  attr :page, :map, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.page/2`"
  attr :quiet, :boolean, default: false, doc: "the stage's run has a late heartbeat"

  def stage_badge(assigns) do
    ~H"""
    <span id={@id}>
      <.state_badge state={shown_state(@page)} words={shown_words(@page)} quiet={@quiet} />
    </span>
    """
  end

  attr :state, :atom, required: true
  attr :words, :any, required: true, doc: "rich text"
  attr :quiet, :boolean, default: false

  defp state_badge(assigns) do
    assigns =
      assign(assigns,
        color:
          if(assigns.quiet and assigns.state == :running,
            do: "warning",
            else: state_color(assigns.state)
          )
      )

    ~H"""
    <.badge color={@color} class="q-wi-badge"><.rich text={@words} /></.badge>
    """
  end

  # The state as the card and the head show it: Queued while the stage's run waits for a
  # machine, as the step card and the run list say; Paused while it is escalated after a
  # fault in Qory (`Apiary.Stages.StopCause.paused_stage?/2`); Waits for a
  # person in a stage that the process has no more.
  defp shown_state(%{removed: true}), do: :escalated
  defp shown_state(%{state: :running, queued: true}), do: :queued
  defp shown_state(%{state: :escalated, escalation: %{paused: true}}), do: :paused
  defp shown_state(%{state: state}), do: state

  # The words of the state, as rich text: Queued with when the stage's run starts while it
  # waits on its model keys (`starts_words`, `ApiaryWeb.PreparationComponents.starts_words/3`),
  # "Queued · Starts at 14:00", or with the line that asks for variables, the target's
  # name a link; else the state's word.
  defp shown_words(page) do
    words = state_words(shown_state(page))

    starts =
      Map.get_lazy(page, :starts_words, fn ->
        PreparationComponents.starts_words(page[:starts], nil)
      end)

    case shown_state(page) == :queued && starts do
      starts when starts not in [nil, false] -> [words, " · ", starts]
      _none -> words
    end
  end

  defp state_color(:queued), do: "neutral"
  defp state_color(:running), do: "info"
  defp state_color(:at_gate), do: "info"
  defp state_color(:done), do: "neutral"
  defp state_color(_state), do: "warning"

  defp state_words(:queued), do: gettext("Queued")
  defp state_words(:running), do: gettext("Running")
  defp state_words(:waiting_inputs), do: gettext("Waits for inputs")
  defp state_words(:waiting_answers), do: gettext("Needs answers")
  defp state_words(:waiting_workflow), do: gettext("Waits for a workflow")
  defp state_words(:escalated), do: gettext("Waits for a person")
  defp state_words(:paused), do: gettext("Paused")
  defp state_words(:at_gate), do: gettext("At the gate")
  defp state_words(:done), do: gettext("Done")

  @doc """
  The head's status for the stage the work item is at: the stage and its state, with the
  mark of the work item's status that matches them.
  """
  def head_status(page) do
    %{
      words: page.stage.name <> " · " <> RichText.plain_text(shown_words(page)),
      mark: head_mark(page)
    }
  end

  @doc """
  A row's status under its stage's group: `head_status/1` without the stage, which the
  group shows.
  """
  def group_status(page), do: %{words: state_words(shown_state(page)), mark: head_mark(page)}

  defp head_mark(%{state: :running, queued: true}), do: :todo
  defp head_mark(%{state: :running}), do: :run
  defp head_mark(%{state: :done}), do: :ready
  defp head_mark(%{can_decide: true}), do: :wait
  defp head_mark(_page), do: :wait_other

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :number, :integer, required: true
  attr :look, :map, default: nil
  attr :answers_path, :string, default: nil
  attr :column, :map, default: nil
  attr :notice, :string, default: nil
  attr :check, :any, default: nil
  attr :needs_path, :string, default: "#work-item-needs"
  attr :plain, :boolean, default: false
  attr :change_noun, :map, default: nil
  attr :workspace, :any, default: nil
  attr :run_path, :any, default: nil

  defp stage_body(%{page: %{state: :running}} = assigns) do
    assigns =
      assign(
        assigns,
        :line,
        gettext("%{stage} is running.", stage: assigns.page.stage.name)
      )

    ~H"""
    <p :if={!@page.queued and !@page[:held_state]} id={"#{@id}-line"}><.rich text={@line} /></p>
    """
  end

  defp stage_body(%{page: %{state: :waiting_inputs}} = assigns) do
    assigns =
      assign(
        assigns,
        :missing,
        for(%{required: true, version: nil, type: type} <- assigns.page.inputs, do: type)
      )

    ~H"""
    <p :if={@page[:removed]} id={"#{@id}-removed"}>
      {gettext("Its stage was removed. Move it to another stage.")}
    </p>
    <.needs :if={!@page[:removed]} id={@id} page={@page} types={@missing} />
    """
  end

  defp stage_body(%{page: %{state: :waiting_answers}} = assigns) do
    ~H"""
    <p :if={!@column} id={"#{@id}-line"}>
      {gettext("%{stage} waits for answers to the agent's questions.", stage: @page.stage.name)}
    </p>
    <.link
      :if={!@column && @answers_path && !@page.explore}
      id={"#{@id}-answers"}
      patch={@answers_path}
      class="q-link"
    >
      {gettext("Answer the questions")}
    </.link>
    <WorkItemComponents.waits_line
      :if={@page.escalation && @page.escalation.points != []}
      count={length(@page.escalation.points)}
      path={@needs_path}
    />
    <.look_link :if={@column} id={"#{@id}-gate"} look={@look} />
    """
  end

  defp stage_body(%{page: %{state: :waiting_workflow}} = assigns) do
    ~H"""
    <p :for={{line, i} <- Enum.with_index(@page.gaps)} id={"#{@id}-gap-#{i}"}>{line}</p>
    <form :if={@page.can_decide} id={"#{@id}-check"} phx-submit="stage_check" novalidate>
      <input type="hidden" name="number" value={@number} />
      <input type="hidden" name="seen" value={@page.stage.id} />
      <%= case @check do %>
        <% {:still_missing, workflow} -> %>
          <p id={"#{@id}-check-result"} class="q-xp-err">
            {gettext("The harness still does not list %{workflow}.", workflow: workflow)}
          </p>
          <.button id={"#{@id}-check-go"} type="submit">{gettext("Check the harness again")}</.button>
        <% {:failed, message} -> %>
          <p id={"#{@id}-check-result"} class="q-xp-err"><.rich text={message} /></p>
          <.button id={"#{@id}-check-go"} type="submit">{gettext("Check the harness again")}</.button>
        <% :checking -> %>
          <.button id={"#{@id}-check-go"} type="submit" disabled>
            {gettext("Checking the harness…")}
          </.button>
        <% _none -> %>
          <.button id={"#{@id}-check-go"} type="submit">{gettext("Check the harness again")}</.button>
      <% end %>
    </form>
    """
  end

  # The link to the block "Your decision on <stage>" (`needs_block/1`) from another tab: for
  # a reader who may decide by its points, or by its heading where it lists none, as for a
  # paused stage; for any other reader by its heading, where it lists points.
  defp stage_body(%{page: %{state: :escalated, escalation: escalation}} = assigns) do
    assigns =
      assign(
        assigns,
        :count,
        if(escalation && !escalation[:paused], do: length(escalation.points), else: 0)
      )

    ~H"""
    <WorkItemComponents.waits_line
      :if={@count > 0 and @page.can_decide}
      count={@count}
      path={@needs_path}
    />
    <p
      :if={@count == 0 == @page.can_decide and not String.starts_with?(@needs_path, "#")}
      id={"#{@id}-decision"}
    >
      <.link href={@needs_path} class="q-link">{decision_title(@page)}</.link>
    </p>
    """
  end

  defp stage_body(%{page: %{state: :at_gate}} = assigns) do
    ~H"""
    <.gate_card
      id={"#{@id}-gate"}
      page={@page}
      number={@number}
      look={@look}
      column={@column}
      notice={@notice}
      notice_id={@id}
      plain={@plain}
      change_noun={@change_noun}
      workspace={@workspace}
      run_path={@run_path}
    />
    """
  end

  defp stage_body(%{page: %{state: :done}} = assigns) do
    ~H"""
    <p id={"#{@id}-line"}>{gettext("Every stage is done.")}</p>
    """
  end

  attr :id, :string, required: true, doc: "the DOM id of the card"
  attr :notice, :string, required: true

  defp notice_line(assigns) do
    ~H"""
    <p :if={@notice} id={"#{@id}-notice"} class="q-xp-err" role="alert">{@notice}</p>
    """
  end

  attr :id, :string, required: true, doc: "the DOM id of the gate card"
  attr :look, :map, required: true

  # The link to what to read before an approval, from another tab.
  defp look_link(assigns) do
    ~H"""
    <p :if={@look} id={"#{@id}-look"}>
      <.link patch={@look.path} class="q-link">{@look.words}</.link>
    </p>
    """
  end

  ## The gate card

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :types, :list, required: true

  # What the stage needs: a line, then each type.
  defp needs(assigns) do
    ~H"""
    <p id={"#{@id}-line"}>
      {gettext("%{stage} needs %{inputs}",
        stage: @page.stage.name,
        inputs: outputs_words(@types)
      )}
    </p>
    <ul id={"#{@id}-inputs"} class="flex flex-col gap-1">
      <li :for={type <- @types} id={"#{@id}-input-#{type}"} class="flex items-center gap-2">
        <span class="q-grow">{type_words(type)}</span>
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :number, :integer, required: true
  attr :look, :map, default: nil
  attr :column, :map, default: nil
  attr :notice, :string, default: nil
  attr :notice_id, :string, required: true
  attr :plain, :boolean, default: false
  attr :change_noun, :map, default: nil
  attr :workspace, :any, default: nil
  attr :run_path, :any, default: nil

  # The gate's box: what a person does, and the short lines that belong to it. What they read
  # is on the stage's tab (`ApiaryWeb.WorkItemLive.GateReading`), so nothing above the
  # buttons grows with the work.
  defp gate_card(assigns) do
    page = assigns.page
    by_person = Map.get(page, :passes, :person) == :person

    assigns =
      assign(assigns,
        controls: gate_controls(page, assigns.column),
        # Whether a person passes the gate, and not its change requests.
        by_person: by_person,
        # Who may approve. A gate `none` takes no decision: the stage passes on once its
        # outputs exist.
        approvers:
          if(by_person and page.gate_kind != "none" and not page.confirm_gate,
            do: page.gate_approver_line || approvers_line(page.approvers)
          ),
        lines: gate_lines(Map.get(assigns.page, :lines, []), assigns.page),
        # The change requests that count at the gate, by place
        # (`Apiary.Stages.AcceptedGate`).
        gate_changes: Map.get(assigns.page, :gate_changes, []),
        # A run goes on: Approve waits for its end, and Send where that run reads no note.
        hold: page[:hold]
      )

    ~H"""
    <div id={@id} class="flex flex-col gap-2">
      <p :for={{line, i} <- Enum.with_index(@lines)} id={"#{@id}-line-#{i}"}>
        <%= if StageTab.verify?(@page.stage) and titled?(line) do %>
          <.rich text={
            rich_gettext("%{type}: %{target}",
              type: WorkItemComponents.output_heading(line.type),
              target: {:part, :title}
            )
          }>
            <:part name={:title}>
              <.change_title
                id={"#{@id}-line-#{i}-title"}
                title={line.title}
                url={line.url}
                standing={line.standing}
              />
            </:part>
          </.rich>
        <% else %>
          {line_words(line)}
        <% end %>
      </p>
      <.look_link id={@id} look={@look} />
      <p
        :if={@page.outputs == [] and @gate_changes == [] and not started_no_run?(@page)}
        id={"#{@id}-none"}
      >
        {gettext("This stage has no outputs.")}
      </p>
      <p :if={@page[:criteria_path]} id={"#{@id}-criteria-link"}>
        <.link patch={@page.criteria_path} class="text-accent">{gettext("Acceptance criteria")}</.link>
      </p>
      <p :if={@approvers} id={"#{@id}-approvers"} class="text-xs opacity-70">{@approvers}</p>
      <div :if={@gate_changes != []} id={"#{@id}-change-requests"} class="q-cr">
        <div :for={group <- @gate_changes} class="q-cr-group">
          <ChangeRequestComponents.place heading={group.heading} />
          <ul class="flex flex-col gap-1">
            <li :for={line <- group.lines} id={"#{@id}-cr-#{line.id}"} class="q-cr-line">
              <ChangeRequestComponents.change_request_ref
                line={line}
                noun={@change_noun}
                workspace={@workspace}
              />
              <%!-- The link's hidden text says the state already. --%>
              <span aria-hidden="true">{ChangeRequestComponents.state_hint(line.state)}</span>
            </li>
          </ul>
        </div>
      </div>
      <Feedback.column
        :if={@column != nil or @controls != []}
        number={@number}
        column={@column}
        bar
      >
        <:error><.notice_line id={@notice_id} notice={@notice} /></:error>
        <:line :if={@hold && @controls != []}>
          <p id={"#{@id}-hold"}>
            <.rich text={hold_line(@hold, hold_run(@hold, @workspace, @run_path), @by_person)} />
          </p>
        </:line>
        <:approve :if={:approve in @controls}>
          <.approve id={@id} page={@page} number={@number} column={@column} plain={@plain} />
        </:approve>
      </Feedback.column>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :number, :integer, required: true
  attr :column, :map, required: true
  attr :plain, :boolean, required: true

  # Approve, at the gate, and while the stage waits for answers with which it may be approved
  # at once (`page.on_answers`): off there until the reader gave them and wrote nothing else
  # (`approve_off` of the column).
  defp approve(assigns) do
    ~H"""
    <form novalidate id={"#{@id}-approve"} phx-submit="stage_approve">
      <input type="hidden" name="number" value={@number} />
      <input type="hidden" name="seen" value={@page.stage.id} />
      <input type="hidden" name="note" value="" />
      <.button
        id={"#{@id}-approve-go"}
        type="submit"
        variant={
          if WorkItemComponents.approve_filled?(@column, @plain),
            do: "primary",
            else: "default"
        }
        disabled={
          @page[:hold] != nil or
            (@column != nil and (@column.decisions != [] or @column.approve_off))
        }
        aria-describedby={
          cond do
            # The line of a run that holds the gate stands in the place of the others.
            @page[:hold] -> "#{@id}-hold"
            @column && @column.decisions != [] -> "work-item-feedback-decisions-h"
            true -> WorkItemComponents.unread_id(@column)
          end
        }
      >
        <.icon name="hero-check-micro" class="size-3.5" />{gettext("Approve")}
      </.button>
    </form>
    """
  end

  # Why the gate card's buttons are off while a run goes on (`Apiary.Stages.gate_hold/1`).
  # Where the gate's change requests pass it, and no person (`by_person?` false), the card
  # has no Approve, so the line does not name it. `run` is the run's number (`hold_run/3`).
  defp hold_line(%{workflow: nil}, run, false),
    do: rich_gettext("You can send comments when Run %{run} ends.", run: run)

  defp hold_line(%{workflow: workflow}, run, false),
    do:
      rich_gettext("If you send comments now, %{workflow} reads them in Run %{run}.",
        run: run,
        workflow: workflow
      )

  defp hold_line(%{workflow: nil}, run, _by_person?),
    do: rich_gettext("You can approve or send comments when Run %{run} ends.", run: run)

  defp hold_line(%{workflow: workflow}, run, _by_person?) do
    rich_gettext(
      "You can approve when Run %{run} ends. If you send comments now, %{workflow} reads them in that run.",
      run: run,
      workflow: workflow
    )
  end

  defp approvers_line({:listed, _ids}),
    do: gettext("Only the members this stage lists can approve.")

  defp approvers_line(_members), do: nil

  # The number of the run that holds the gate, a link to its page where it is a run of the
  # page's workspace that the reader may read.
  defp hold_run(%{run: number, workspace_id: id}, workspace, run_path) do
    path = run_path && workspace && workspace.id == id && run_path.(number)
    if path, do: {:link, path, to_string(number), "text-accent"}, else: number
  end

  # The controls the stage card has at its foot: `:approve` where the gate may pass
  # (`page.approvable`), or answers may pass it (`page.on_answers`), and `:send` where the reader can comment (`column`); none for a
  # reader who may not decide, and at Explore's Confirm gate.
  @doc false
  @spec gate_controls(map, map | nil) :: [atom]
  def gate_controls(page, column) do
    if page.can_decide and not page.confirm_gate,
      do:
        for(
          {control, true} <- [
            approve: page.approvable or page[:on_answers] != nil,
            send: page.gate_kind != "none" and column != nil and column.on
          ],
          do: control
        ),
      else: []
  end

  @doc false
  # started_no_run?/1 is whether `page`'s stage, at a gate that offers no track, of a work
  # item on a track, ran no workflow in the take in and has entries the runner passed over:
  # there is no run of the stage to read. A work item on no track is never so.
  @spec started_no_run?(map) :: boolean
  def started_no_run?(%{
        state: :at_gate,
        track: %{},
        offers: [],
        stage: stage,
        runs: runs,
        skips: skips
      }) do
    not Enum.any?(runs, &(&1.stage_id == stage.id)) and
      Enum.any?(skips, &(&1.stage_id == stage.id))
  end

  def started_no_run?(_page), do: false

  @doc false
  # gate_outputs/1 is what the tab of `page`'s stage says of each output's version beside its
  # number, where the card asks for an approval: by the artifact's type and name,
  # `%{check:, mark:}`, how the output's check went and the version's approval mark
  # (`approval_mark/1`).
  @spec gate_outputs(map) :: %{{String.t(), String.t()} => map}
  def gate_outputs(%{outputs: outputs, index: index}) do
    marks = Map.new(index, &{{&1.type, &1.name}, &1})

    for output <- outputs, named <- named_rows(output), into: %{} do
      key = {output.type, named.name}
      {key, %{check: check_words(output), mark: marks[key]}}
    end
  end

  # An output's names that the gate shows (`names`), `main` alone where it has none.
  defp named_rows(%{names: [_ | _] = names}), do: names
  defp named_rows(_output), do: [%{name: "main"}]

  defp check_words(%{check: :passed}), do: gettext("Passed")
  defp check_words(%{check: :not_checked}), do: gettext("Not checked in this version")
  defp check_words(%{check: :missing}), do: gettext("Missing")

  ## Lines with links

  attr :line, :string, required: true
  attr :path, :any, default: nil, doc: "the set-up step Harness, where the fix is on it"
  attr :runs, :map, default: %{}, doc: "the paths of the runs the line names, by number"

  # A line of text, escaped; the words "the set-up step Harness" link to that step where
  # the fix is on it, and the number of each run it names, "run #15", to that run's page
  # where `runs` has it (`run_links/2`). A line with those words is this Qory Apiary's
  # sentence, so its halves are as written.
  defp gap_line(assigns) do
    words = "the set-up step Harness"

    parts =
      if is_binary(assigns.path),
        do: String.split(assigns.line, words, parts: 2),
        else: [assigns.line]

    text =
      case parts do
        [before, rest] ->
          [
            run_numbers(before, assigns.runs),
            {:link, assigns.path, words},
            run_numbers(rest, assigns.runs)
          ]

        [line] ->
          run_links(line, assigns.runs)
      end

    assigns = assign(assigns, :text, text)

    ~H"""
    <.rich text={@text} />
    """
  end

  # `line` as rich text: in each "run #15" it names, "#15" links to the run's page where
  # `runs` has the path of run 15 (`ApiaryWeb.RunPaths.run_ref/0`). A stored stop cause
  # names a run so (`Apiary.Stages.StopCause`). With no such run, the line may be one that
  # an agent wrote, and has its inline marks (`Markdown.inline/1`).
  defp run_links(line, runs) when map_size(runs) == 0, do: Markdown.inline(line)
  defp run_links(line, runs), do: run_numbers(line, runs)

  defp run_numbers(line, runs) do
    ApiaryWeb.RunPaths.run_ref()
    |> Regex.split(line, include_captures: true, trim: true)
    |> Enum.map(fn piece ->
      with "#" <> digits <- piece,
           {number, ""} <- Integer.parse(digits),
           path when is_binary(path) <- runs[number] do
        {:link, path, piece}
      else
        _text -> piece
      end
    end)
  end

  # another_round_first?/1 is whether an escalated stage offers only another round: a
  # question of a run of a process that starts besides at take in (`side_workflow`),
  # whose block has no other button; or
  # the run's verdict escalated, the run stopped, or a check failed (cause `escalate`,
  # `run_stopped` or `check_failed`), with no switch offered, not paused, and every point
  # is `run_again` with no fix line, or one that says what to do after another round
  # (`after_round`). Then Run <stage> again in the block "Your decision
  # on <stage>" is the page's one filled button, and its accept (Accept as it
  # is, or the entry's name) is a plain one, as Move back is. Elsewhere, as
  # where a round or return limit's fix line names the buttons, the accept
  # is the filled button.
  @doc false
  @spec another_round_first?(map) :: boolean
  def another_round_first?(%{state: :escalated, escalation: %{side_workflow: true}}), do: true

  def another_round_first?(
        %{
          state: :escalated,
          escalation: %{cause: cause, points: [_ | _] = points} = escalation
        } = page
      )
      when cause in [:escalate, :run_stopped, :check_failed] do
    (Map.get(page, :switch) || []) == [] and escalation[:paused] != true and
      Enum.all?(points, &(&1.action == :run_again and (is_nil(&1[:fix]) or &1[:after_round])))
  end

  def another_round_first?(_page), do: false

  # card_filled?/2 is whether the stage card of `page`, with the column `column`, has a
  # filled button: the column's Send, Add or Save, or the gate card's Approve.
  @doc false
  @spec card_filled?(map, map | nil) :: boolean
  def card_filled?(%{state: :at_gate} = page, nil), do: :approve in gate_controls(page, nil)

  def card_filled?(_page, column), do: column != nil and column.filled != nil

  # block_filled?/1 is whether the block "Your decision on <stage>" (`needs_block/1`) has a
  # filled button: for a reader who may decide, Run <stage> again where the stage offers
  # only another round, else the accept where the block shows one.
  @doc false
  @spec block_filled?(map) :: boolean
  def block_filled?(page),
    do:
      page.state == :escalated and page.can_decide == true and
        (another_round_first?(page) or accept_shown?(page))

  # Whether the block of the escalated `page` shows its accept button (Accept as it is, or
  # the entry's name): to a reader who may decide, where `Workflow.accept?/2` is true.
  @doc false
  @spec accept_shown?(map) :: boolean
  def accept_shown?(page) do
    accept =
      case page.escalation do
        %{accept: accept} ->
          accept

        _none ->
          Workflow.accept?(
            Map.get(page, :accept_needs, []) == [],
            Map.get(page, :switch) || []
          )
      end

    page.can_decide == true and accept == true
  end

  # accept_label/1 is the label of the block's accept button: "Go on to
  # <workflow>", with the name of the entry that the accept starts (`start`,
  # `ApiaryWeb.WorkItemLive.Workflow`), else Accept as it is. accept_title/1 is the title
  # of its spend dialog.
  @doc false
  @spec accept_label(String.t() | nil) :: String.t()
  def accept_label(nil), do: gettext("Accept as it is")
  def accept_label(start), do: gettext("Go on to %{workflow}", workflow: start)

  # again_label/2 is the label of Run another round of an escalated stage named `stage`:
  # "<workflow> again", with the name of the workflow that the another round starts
  # (`Apiary.Stages.starts_in/4`), else Run <stage> again where it starts no run.
  # again_title/2 is the title of its spend dialog.
  @doc false
  @spec again_label(String.t() | nil, String.t()) :: String.t()
  def again_label(nil, stage), do: WorkItemComponents.rerun_label(stage)
  def again_label(workflow, _stage), do: gettext("%{workflow} again", workflow: workflow)

  @doc false
  @spec again_title(String.t() | nil, String.t()) :: String.t()
  def again_title(nil, stage), do: WorkItemComponents.rerun_title(stage)
  def again_title(workflow, _stage), do: gettext("%{workflow} again?", workflow: workflow)

  @doc false
  @spec accept_title(String.t() | nil) :: String.t()
  def accept_title(nil), do: gettext("Accept as it is?")
  def accept_title(start), do: gettext("Go on to %{workflow}?", workflow: start)

  # restart_label/1 is the label of the one Move back button, whose option is the escalated
  # stage itself, and of the confirm button of a Move back to that stage.
  @doc false
  @spec restart_label(String.t()) :: String.t()
  def restart_label(stage), do: gettext("Restart %{stage}", stage: stage)

  # switch_label/1 is the label of the button that switches to `track`; a return limit's
  # point uses it for the button's words (`ApiaryWeb.WorkItemLive.Workflow`).
  @doc false
  @spec switch_label(map) :: String.t()
  def switch_label(track), do: gettext("Switch to %{track}", track: track.name)

  ## Your decision on the stage

  @doc """
  The block "Your decision on <stage>": the points of the stage's open escalation, one
  numbered sentence each, those that name a question in the order of the questions'
  numbers (`by_question/1`). An `answer` point is followed by "Answer question N.", with
  "question N" linked to the question on the Questions tab; a `run_again` point by its fix
  line where it has one, and by nothing otherwise. While the stage is escalated, a reader
  who may decide finds the note, the criteria it changes and every button that sends them
  under the points, in one form and in this order (`needs_form/1`).
  While the stage waits for answers, the answers run the next round, so the block has no
  form. For a reader who may not decide, the heading is the stage and its state, as in the
  page's head (`head_status/1`), and the block has no form. An escalation that a fault in
  Qory raised (`paused`,
  `Apiary.Stages.StopCause.paused_stage?/2`) shows one pause line in place of the points,
  with Run <stage> again alone under it. The block shows no
  output of the stage: the stage's tab does. Under the points it lists the findings that sent the
  work item back to the stage (`returned`), each with its severity and the name of the
  stage it comes from, which the accept accepts.

  A review whose verdict has a kind Qory Apiary does not know reads as escalate, and its
  points read differently (`review?/1`): a line with the count of problems the review
  found comes first, each point has two lines (`review_point/1`), and a small line under
  the points shows the kind.
  """
  attr :id, :string, default: "work-item-needs"
  attr :page, :map, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.page/2`"
  attr :number, :integer, required: true, doc: "the work item's number"

  attr :questions, :list,
    default: [],
    doc: "the questions of the take in, each with its `id` and `number` as the tabs number them"

  attr :question_path, :string,
    default: "",
    doc: "the path of the tab where the questions are; empty on that tab"

  attr :questions_id, :string,
    default: "work-item-questions",
    doc: "the id before `-question-N` of a question on that tab"

  attr :note_criteria, :list,
    default: [],
    doc: "the criteria a note to the next run can tick (`note_criteria/1`)"

  attr :note_draft, :map,
    default: %{note: nil, ticked: []},
    doc: "what is typed and ticked in the escalation's note, shown again"

  attr :pick, :string,
    default: nil,
    doc: "the stage that Move back stands for (`Workflow.move_back_target/2`), nil for none"

  attr :locked_from, :string,
    default: nil,
    doc: "`locked_from` of the note's boxes (`note_criteria/1`), for the act picked"

  attr :notice, :string,
    default: nil,
    doc: "why the page did not act, right above the buttons (`stage_card/1`)"

  attr :class, :string, default: nil

  attr :plain, :boolean,
    default: false,
    doc: "whether its filled button is plain: while a red confirmation on the page is open"

  def needs_block(assigns) do
    numbers = Map.new(assigns.questions, &{&1.id, &1.number})

    assigns =
      assign(assigns,
        points:
          (assigns.page.escalation || %{points: []}).points
          |> Enum.map(&Map.put(&1, :number, numbers[&1.question]))
          |> by_question(),
        form: assigns.page.state == :escalated and assigns.page.can_decide,
        paused: (assigns.page.escalation || %{})[:paused] == true,
        review: review?(assigns.page),
        unknown_kind: (assigns.page.escalation || %{})[:unknown_kind],
        returned: (assigns.page.escalation || %{})[:returned] || [],
        texts: Map.new(assigns.questions, &{&1.id, &1[:text]})
      )

    assigns =
      assign(assigns,
        bare:
          not (assigns.form or assigns.paused) and assigns.points == [] and
            assigns.returned == []
      )

    ~H"""
    <.decision_frame id={@id} page={@page} bare={@bare} class={@class}>
      <p :if={@paused} id={"#{@id}-paused"}>
        {gettext("Paused: a problem in Qory, not in this work item.")}
      </p>
      <p :if={@review} id={"#{@id}-found"} class="mb-3 text-sm">
        {ngettext(
          "The review of %{stage} found %{number} problem outside the acceptance criteria.",
          "The review of %{stage} found %{number} problems outside the acceptance criteria.",
          length(@points),
          number: Format.number(length(@points)),
          stage: @page.stage.name
        )}
        {next_step(@page, @points)}
      </p>
      <ol
        :if={@points != [] and not @paused}
        id={"#{@id}-points"}
        class="q-xp-needs-points"
      >
        <li :for={{point, i} <- Enum.with_index(@points, 1)} id={"#{@id}-point-#{i}"}>
          <.review_point
            :if={@review}
            id={"#{@id}-point-#{i}"}
            point={point}
            question={@texts[point.question]}
            href={
              point.number &&
                "#{@question_path}##{@questions_id}-question-#{point.number}"
            }
          />
          <.point
            :if={not @review}
            point={point}
            href={
              point.number &&
                "#{@question_path}##{@questions_id}-question-#{point.number}"
            }
            harness_path={@page.escalation && @page.escalation[:harness_path]}
            run_paths={(@page.escalation && @page.escalation[:run_paths]) || %{}}
          />
        </li>
      </ol>
      <.findings :if={@returned != []} id={"#{@id}-returned"} findings={@returned} />
      <.unknown_kind_line
        :if={@review and @page.can_decide}
        id={"#{@id}-kind"}
        kind={@unknown_kind}
        page={@page}
      />
      <.needs_form
        :if={@form}
        id="work-item-stage-escalation"
        page={@page}
        number={@number}
        paused={@paused}
        note_criteria={@note_criteria}
        note_draft={@note_draft}
        locked_from={@locked_from}
        pick={@pick}
        plain={@plain}
        notice={@notice}
      />
    </.decision_frame>
    """
  end

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :bare, :boolean, default: false, doc: "whether the heading is all it has"
  attr :class, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  # The frame of the block "Your decision on <stage>", round its points and form
  # (`needs_block/1`) or Move back's form (`move_block/1`).
  defp decision_frame(assigns) do
    ~H"""
    <section
      id={@id}
      class={["q-xp-frame q-xp-needs", @class]}
      aria-labelledby={"#{@id}-h"}
      {@rest}
    >
      <div class="q-xp-frame-h">
        <.icon name="hero-flag-micro" class="q-xp-frame-i size-4" />
        <h2 id={"#{@id}-h"} class="q-xp-frame-t">{decision_title(@page)}</h2>
      </div>
      <div :if={!@bare} class="q-xp-body q-xp-needs-body">{render_slot(@inner_block)}</div>
    </section>
    """
  end

  defp decision_title(%{can_decide: true} = page),
    do: gettext("Your decision on %{stage}", stage: page.stage.name)

  defp decision_title(page), do: head_status(page).words

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :number, :integer, required: true
  attr :paused, :boolean, required: true
  attr :note_criteria, :list, required: true
  attr :note_draft, :map, required: true
  attr :locked_from, :string, required: true
  attr :pick, :string, required: true
  attr :plain, :boolean, required: true
  attr :notice, :string, required: true

  # The block's form: the note, the criteria it changes, then in one row every button that
  # sends them: Run <stage> again, a switch to each track the page offers (`page.switch`),
  # the accept (`accept_shown?/1`: none beside a switch) and Move back. A paused stage has
  # Run <stage> again alone, which sends no note. A question of a run of a process that
  # starts besides at take in (`side_workflow`) has the note only where that process reads
  # feedback (`side_reads_note`), and never the criteria. The notice is in the row, above
  # the buttons, so it stays in sight with them.
  #
  # Move back is one control: with one option (`Workflow.back_options/1`), the escalated
  # stage of a first stage, a button "Restart <stage>", which sends the hidden `stage`;
  # with more, a menu of the earlier stages and the escalated stage (the `Menu` hook), whose
  # item sends its stage as `move_back`, as a switch sends its track. Close work item… is in
  # the header's More.
  #
  # The form makes no box (`contents`), so the row stays in sight for the whole block. A
  # change of the form (`"stage_escalation_change"`) keeps the pick, the note and the ticks.
  defp needs_form(assigns) do
    {_picked, move_to} = Workflow.move_back_target(assigns.page, assigns.pick)

    assigns =
      assign(assigns,
        switch: Map.get(assigns.page, :switch) || [],
        accept: accept_shown?(assigns.page),
        back: Workflow.back_options(assigns.page),
        move_to: move_to
      )

    side? = assigns.page.escalation[:side_workflow] == true

    assigns =
      assign(assigns,
        note?: not side? or assigns.page.escalation[:side_reads_note] == true,
        note_criteria: if(side?, do: [], else: assigns.note_criteria)
      )

    ~H"""
    <form
      id={"#{@id}-form"}
      class="contents"
      phx-submit="stage_resolve"
      phx-change="stage_escalation_change"
      novalidate
    >
      <input type="hidden" name="number" value={@number} />
      <input type="hidden" name="seen" value={@page.stage.id} />
      <div :if={@paused} class="q-wi-acts mt-3">
        <.acts_notice notice={@notice} />
        <.again_button id={@id} page={@page} plain={@plain} />
      </div>
      <%= if not @paused do %>
        <div :if={@note?} class="q-xp-needs-form flex flex-col gap-2">
          <.note id={"#{@id}-note"} value={@note_draft.note} />
          <.note_criteria
            id={"#{@id}-criteria"}
            criteria={@note_criteria}
            ticked={@note_draft.ticked}
            locked_from={@locked_from}
          />
        </div>
        <div class="q-xp-needs-acts q-wi-acts">
          <.acts_notice notice={@notice} />
          <.again_button
            id={@id}
            page={@page}
            note={if @note?, do: @note_draft.note}
            plain={@plain}
          />
          <.button
            :for={track <- @switch}
            id={"#{@id}-switch-#{track.id}"}
            type="submit"
            name="switch"
            value={track.id}
          >
            {switch_label(track)}
          </.button>
          <.button
            :if={@accept}
            id={"#{@id}-accept"}
            type="submit"
            name="how"
            value="accept"
            variant={if another_round_first?(@page) or @plain, do: "default", else: "primary"}
          >
            {accept_label(@page.escalation[:start])}
          </.button>
          <input
            :if={@back != []}
            type="hidden"
            id={"#{@id}-stage"}
            name="stage"
            value={@move_to.id}
          />
          <.button
            :if={match?([_], @back)}
            id={"#{@id}-move"}
            type="submit"
            name="how"
            value="move_back"
          >
            {restart_label(@page.stage.name)}
          </.button>
          <div
            :if={match?([_, _ | _], @back)}
            id={"#{@id}-move-menu"}
            class="q-listmenu dropdown"
            phx-hook="Menu"
            data-float
            phx-mounted={JS.ignore_attributes(["class"])}
          >
            <.button
              id={"#{@id}-move"}
              type="button"
              aria-haspopup="menu"
              aria-expanded="false"
              phx-mounted={JS.ignore_attributes(["aria-expanded"])}
            >
              {gettext("Move back")}<.icon name="hero-chevron-down-micro" class="size-4" />
            </.button>
            <ul
              class="q-rowmenu-list q-listmenu-list menu menu-sm dropdown-content"
              role="menu"
              aria-label={gettext("Stage to return to")}
              popover="manual"
              phx-mounted={JS.ignore_attributes(["style"])}
            >
              <.menu_item
                :for={{stage, label} <- @back}
                id={"#{@id}-move-#{stage.id}"}
                type="submit"
                name="move_back"
                value={stage.id}
              >
                {label}
              </.menu_item>
            </ul>
          </div>
        </div>
      <% end %>
    </form>
    """
  end

  attr :notice, :string, required: true

  # The page's notice on a line of its row of buttons, with the id it has in the card, where
  # it then does not show (`stage_card/1`).
  defp acts_notice(assigns) do
    ~H"""
    <p :if={@notice} id="work-item-stage-notice" class="q-xp-err basis-full" role="alert">
      {@notice}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :page, :map, required: true
  attr :note, :string, default: nil, doc: "the note it sends, nil for none"
  attr :plain, :boolean, required: true

  # Run <stage> again: the filled button where the run asks only for another round
  # (`another_round_first?/1`), else a plain one.
  defp again_button(assigns) do
    ~H"""
    <.button
      id={"#{@id}-another"}
      type="submit"
      name="how"
      value="another_round"
      variant={if another_round_first?(@page) and not @plain, do: "primary", else: "default"}
    >
      {if @page.escalation[:chain],
        do: gettext("Continue"),
        else: again_label(again(@page.escalation, @note), @page.stage.name)}
    </.button>
    """
  end

  # The workflow that the another round of `escalation` starts with the note `note`, as the
  # card read it (`again` of `ApiaryWeb.WorkItemLive.Workflow`): the one with a note where
  # `note` is not blank, as the act reads it; nil where it starts no run.
  defp again(escalation, note) do
    again = escalation[:again] || %{}
    if String.trim(note || "") == "", do: again[:plain], else: again[:noted]
  end

  # The points in the order the block lists them: the points that name a question the tabs
  # number take the places those points have, in the order of the questions' numbers, two
  # of one question in the order the run wrote them; every other point keeps its place. So
  # "Answer question 2." comes before "Answer question 3." whatever order the run wrote.
  # The stored points and the run API keep the run's order.
  defp by_question(points) do
    numbered? = &match?(%{action: :answer, number: n} when is_integer(n), &1)
    sorted = points |> Enum.filter(numbered?) |> Enum.sort_by(& &1.number)

    {listed, []} =
      Enum.map_reduce(points, sorted, fn point, rest ->
        if numbered?.(point), do: {hd(rest), tl(rest)}, else: {point, rest}
      end)

    listed
  end

  attr :point, :map, required: true
  attr :href, :string, default: nil, doc: "the question of an `answer` point, nil for none"
  attr :harness_path, :any, default: nil
  attr :run_paths, :map, default: %{}, doc: "the paths of the runs the point names, by number"

  # A point's sentence, escaped, then the sentence of its action. An `answer` point adds
  # "Answer question N.", with "question N" linked to its question; a `run_again` point
  # adds its fix line, escaped, where it has one: a run's or a stop cause's, and nothing
  # otherwise, as Run <stage> again is the button under the points. In a fix line, the
  # words "the set-up step Harness" link to that step when `harness_path` is set
  # (`gap_line/1`); only a run stopped at that step sets it. In the sentence and the fix
  # line, the number of a run the line names, "run #15", links to that run's page where
  # `run_paths` has it (`run_links/2`). A stop's open findings come with their severity:
  # a round limit's `findings` in a list under its sentence, a return limit's point of one
  # finding with its `severity` before its text.
  defp point(%{point: %{action: :answer, number: n}, href: href} = assigns)
       when is_integer(n) and is_binary(href) do
    # The sentence is split at a marker, so that the link keeps its place in any locale.
    marker = <<0>>
    [before, rest] = String.split(gettext("Answer %{question}.", question: marker), marker)

    assigns =
      assign(assigns,
        before: before,
        rest: rest,
        words: gettext("question %{number}", number: Format.number(n))
      )

    ~H"""
    <.rich text={Markdown.inline(@point.text)} /> {@before}<.link href={@href} class="q-link">{@words}</.link>{@rest}
    """
  end

  defp point(%{point: %{action: :answer}} = assigns) do
    ~H"""
    <.rich text={Markdown.inline(@point.text)} /> {gettext("Answer the question.")}
    """
  end

  defp point(assigns) do
    fix = assigns.point[:fix]

    assigns =
      assign(assigns,
        line: fix,
        path: fix && assigns.harness_path
      )

    ~H"""
    <span :if={@point[:severity]} class="flex items-start gap-2">
      <WorkItemComponents.finding_severity severity={@point.severity} />
      <span><.gap_line line={@point.text} runs={@run_paths} /></span>
    </span>
    <.gap_line :if={!@point[:severity]} line={@point.text} runs={@run_paths} />
    <.findings :if={@point[:findings] not in [nil, []]} findings={@point.findings} />
    <.gap_line
      :if={@line}
      line={@line}
      path={@path}
      runs={@run_paths}
    />
    """
  end

  attr :id, :string, default: nil
  attr :findings, :list, required: true, doc: "each `%{severity:, text:}`, and `stage`, if any"

  @doc false
  # findings/1 is a list of findings with their severity, each with the name of its stage
  # where it has one: on the card of a stage that waits, on the tab of a stage that runs
  # again after a return, and on the page of the run that returned the work item. A point of
  # a verdict has no severity, nil, and no badge.
  def findings(assigns) do
    ~H"""
    <ul id={@id} class="my-2 grid gap-2">
      <li
        :for={finding <- @findings}
        class="flex items-start gap-2 border-b border-base-300 pb-2 last:border-b-0"
      >
        <WorkItemComponents.finding_severity :if={finding.severity} severity={finding.severity} />
        <div class="min-w-0 flex-1">
          <WorkItemComponents.run_text value={finding} key={:text} />
          <p :if={finding[:stage]} class="text-xs opacity-70">{finding.stage}</p>
        </div>
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true
  attr :point, :map, required: true
  attr :question, :string, default: nil, doc: "the text of an `answer` point's question"
  attr :href, :string, default: nil, doc: "the question of an `answer` point, nil for none"

  # A point of a review's verdict (`review?/1`) on two lines: what the review found, then
  # what it needs: "Needs your answer: question N", with "question N" linked and the
  # question's text under it, or "To fix: " and the point's fix. A `run_again` point with
  # no fix has the first line alone.
  defp review_point(%{point: %{action: :answer, number: n}, href: href} = assigns)
       when is_integer(n) and is_binary(href) do
    # The sentence is split at a marker, so that the link keeps its place in any locale.
    marker = <<0>>

    [before, rest] =
      String.split(gettext("Needs your answer: %{question}", question: marker), marker)

    assigns =
      assign(assigns,
        before: before,
        rest: rest,
        words: gettext("question %{number}", number: Format.number(n))
      )

    ~H"""
    <WorkItemComponents.run_text id={"#{@id}-text"} value={@point} key={:text} />
    <p id={"#{@id}-needs"} class="text-[0.8125rem] opacity-80">
      {@before}<.link href={@href} class="q-link">{@words}</.link>{@rest}
    </p>
    <div :if={@question} id={"#{@id}-question"} class="text-[0.8125rem] opacity-80">
      <WorkItemComponents.run_text value={%{text: @question}} key={:text} />
    </div>
    """
  end

  defp review_point(%{point: %{action: :answer}} = assigns) do
    ~H"""
    <WorkItemComponents.run_text id={"#{@id}-text"} value={@point} key={:text} />
    <p id={"#{@id}-needs"} class="text-[0.8125rem] opacity-80">{gettext("Answer the question.")}</p>
    """
  end

  defp review_point(assigns) do
    ~H"""
    <WorkItemComponents.run_text id={"#{@id}-text"} value={@point} key={:text} />
    <p :if={@point[:fix]} id={"#{@id}-needs"} class="text-[0.8125rem] opacity-80">
      <.rich text={rich_gettext("To fix: %{fix}", fix: Markdown.inline(@point.fix))} />
    </p>
    """
  end

  attr :id, :string, required: true
  attr :kind, :string, required: true
  attr :page, :map, required: true

  # The line under a review whose verdict has a kind Qory Apiary does not know, with the
  # kind in code font. The sentence is split at a marker, so that the kind keeps its place
  # in any locale.
  defp unknown_kind_line(assigns) do
    marker = <<0>>

    [before, rest] =
      String.split(
        gettext(
          "The review sent the result %{kind}, which this Qory Apiary does not know, so %{stage} waits for you.",
          kind: marker,
          stage: assigns.page.stage.name
        ),
        marker
      )

    assigns = assign(assigns, before: before, rest: rest)

    ~H"""
    <p id={@id} class="mt-3 text-xs opacity-70">
      {@before}<code class="font-mono">{@kind}</code>{@rest}
    </p>
    """
  end

  # The sentence after the count of a review's problems: where a point needs an answer,
  # the step that answers it, with the number of the first such question; nil otherwise.
  defp next_step(page, points) do
    case for(%{action: :answer, number: n} <- points, is_integer(n), do: n) do
      [n | _rest] ->
        gettext("Answer question %{n}, then click Send: %{stage} runs again on both.",
          n: Format.number(n),
          stage: page.stage.name
        )

      [] ->
        nil
    end
  end

  # review?/1 is whether the open escalation of `page` lists the points of a review whose
  # verdict has a kind Qory Apiary does not know, which reads as escalate
  # (`unknown_kind`): cause `escalate`, with points, and not a question of a run of a
  # process that starts besides at take in. Its block then counts the problems and shows
  # the kind. A verdict `escalate` keeps the block as it is.
  @doc false
  @spec review?(map) :: boolean
  def review?(%{
        escalation: %{cause: :escalate, points: [_ | _], unknown_kind: kind} = escalation
      })
      when is_binary(kind),
      do: escalation[:side_workflow] != true

  def review?(_page), do: false

  ## Move back

  attr :page, :map, required: true
  attr :number, :integer, required: true

  attr :note_criteria, :list,
    default: [],
    doc: "the criteria the note can tick, for the stage picked in the list"

  attr :pick, :string, default: nil, doc: "the stage picked in the list, nil for the nearest"

  attr :draft, :map,
    default: %{note: nil, ticked: []},
    doc: "the note and the ticks as the form last sent them, shown again"

  attr :cancel, :boolean, default: false, doc: "whether it has Cancel (`cancel_question`)"

  attr :notice, :string,
    default: nil,
    doc: "why the page did not act, right above the buttons (`stage_card/1`)"

  # The block "Your decision on <stage>" with Move back's form: while the stage waits for
  # inputs, and at the gate, where the header's More opens it and it has Cancel. The note
  # goes to the run of the stage picked in the list, so a change of the form
  # (`stage_move_change`) shows the criteria of that stage again (`note_criteria/1`), with
  # the note and the ticks kept.
  @doc false
  def move_block(assigns) do
    assigns = assign(assigns, id: "work-item-stage-move")

    ~H"""
    <.decision_frame
      id="work-item-move-back"
      page={@page}
      class="mb-3"
      phx-mounted={@cancel && JS.focus_first()}
    >
      <form
        novalidate
        id={@id}
        phx-submit="stage_move"
        phx-change="stage_move_change"
        class="contents"
      >
        <input type="hidden" name="number" value={@number} />
        <input type="hidden" name="seen" value={@page.stage.id} />
        <div class="flex flex-col gap-2 text-[0.8125rem]">
          <label for={"#{@id}-stage"}>
            {if @page[:removed], do: gettext("Move to"), else: gettext("Move back to")}
          </label>
          <select id={"#{@id}-stage"} name="stage" class="select select-sm">
            <option
              :for={stage <- Enum.reverse(@page.earlier)}
              value={stage.id}
              selected={stage.id == @pick}
            >
              {stage.name}
            </option>
          </select>
          <.note id={"#{@id}-note"} value={@draft.note} />
          <.note_criteria id={"#{@id}-criteria"} criteria={@note_criteria} ticked={@draft.ticked} />
        </div>
        <div class="q-xp-needs-acts q-wi-acts">
          <.acts_notice notice={@notice} />
          <.button id={"#{@id}-go"} type="submit">
            {if @page[:removed], do: gettext("Move"), else: gettext("Move back")}
          </.button>
          <.button :if={@cancel} id={"#{@id}-cancel"} type="button" phx-click="cancel_question">
            {gettext("Cancel")}
          </.button>
        </div>
      </form>
    </.decision_frame>
    """
  end

  attr :id, :string, required: true
  attr :error, :any, default: nil, doc: "what is wrong with the note, or nil"
  attr :value, :string, default: nil, doc: "the text to show again, or nil"

  defp note(assigns) do
    assigns = assign(assigns, :units, @note_units)

    ~H"""
    <label for={@id}>{gettext("Note")}</label>
    <textarea
      id={@id}
      name="note"
      rows="2"
      class={["textarea textarea-sm", @error && "input-error"]}
      maxlength={@units}
      aria-describedby={@error && "#{@id}-error"}
      aria-invalid={@error && "true"}
      phx-debounce="blur"
    >{["\n", @value || ""]}</textarea>
    <p :if={@error} id={"#{@id}-error"} class="q-xp-err">
      <.icon name="hero-exclamation-triangle-micro" class="size-3.5" />{@error}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :criteria, :list, required: true, doc: "the live criteria, each `%{id:, text:}`"
  attr :ticked, :list, default: [], doc: "the ids of the criteria ticked"

  attr :locked_from, :string,
    default: nil,
    doc: "the first locked stage from where the act's run starts, nil where that is locked"

  @doc false
  # note_criteria/1 is the group under a note to the next run: one checkbox for each live
  # criterion of the work item's newest acceptance criteria (`Apiary.Stages.NoteCriteria`),
  # in their order, labelled with the criterion's id as the page shows it and its text. A
  # box sends the criterion's id in `criteria`. With no criteria there is no group.
  #
  # The hint says which runs change only the criteria that the note ticks or asks to change.
  # Where the act's run starts in a stage whose criteria are not locked, that run changes
  # any criterion, and the limit holds from the first locked stage on (`locked_from`).
  def note_criteria(assigns) do
    ~H"""
    <fieldset
      :if={@criteria != []}
      id={@id}
      class="flex flex-col gap-1"
      aria-describedby={"#{@id}-hint"}
    >
      <legend class="text-sm">{gettext("Criteria this note changes")}</legend>
      <%!-- Tells a change of the form that it showed the boxes, so that no ticks mean none. --%>
      <input type="hidden" name="criteria_shown" value="true" />
      <p id={"#{@id}-hint"} class="text-xs opacity-70">
        <%= if @locked_from do %>
          {gettext(
            "From %{stage} on, runs change only the criteria you tick or ask to change in your note.",
            stage: @locked_from
          )}
        <% else %>
          {gettext("The next run changes only the criteria you tick or ask to change in your note.")}
        <% end %>
      </p>
      <label
        :for={criterion <- @criteria}
        for={"#{@id}-#{criterion.id}"}
        class="flex cursor-pointer items-start gap-2 text-[13.5px]/5 max-md:min-h-10"
      >
        <input
          type="checkbox"
          id={"#{@id}-#{criterion.id}"}
          name="criteria[]"
          value={criterion.id}
          checked={criterion.id in @ticked}
          class="checkbox checkbox-sm checkbox-primary mt-0.5"
        />
        <span>{VerifyTab.shown_id(criterion.id)} · <.rich text={Markdown.inline(criterion.text)} /></span>
      </label>
    </fieldset>
    """
  end

  ## The runs

  @doc """
  The runs of the work item, newest first: each an attempt, counted from the work item's
  first run ("Attempt 2"), so that it is not taken for the run's number in its workspace
  ("Run 3"), with its workflow, its round and its verdict, or none yet.
  """
  attr :id, :string, default: "work-item-runs"
  attr :runs, :list, required: true

  def stage_runs(assigns) do
    ~H"""
    <section id={@id} class="q-xp-sec" aria-labelledby={"#{@id}-h"}>
      <h3 id={"#{@id}-h"}>{gettext("Attempts")}</h3>
      <p :if={@runs == []} id={"#{@id}-none"}>{gettext("No attempt yet.")}</p>
      <ol :if={@runs != []} class="flex flex-col gap-1">
        <li :for={{run, i} <- Enum.with_index(@runs)} id={"#{@id}-#{i}"}>
          <.rich text={run_words(run)} />
        </li>
      </ol>
    </section>
    """
  end

  # A run that ran no session of its stage (`Apiary.Stages.runs/1`) has no workflow, and no
  # verdict once it ended.
  defp run_words(%{stage_session: :none} = run) do
    parts = verdict_parts(%{run | workflow: nil}, "text-info-soft-content")
    parts = if run.shows == :no_verdict, do: Enum.drop(parts, -1), else: parts
    Enum.intersperse([WorkItemComponents.attempt_words(run) | parts], " · ")
  end

  defp run_words(run) do
    rich_gettext("%{attempt} · %{workflow} · %{round} · %{verdict}",
      attempt: WorkItemComponents.attempt_words(run),
      workflow: run[:workflow_name] || run.workflow || "",
      round: gettext("review round %{round}", round: Format.number(run.round || 1)),
      verdict: verdict_word(run, "text-info-soft-content")
    )
  end

  @doc false
  # verdict_parts/2 is a stage run's workflow, round and verdict, in the words of its row
  # in `stage_runs/1`, the word running in the colours `running_class`. A run with no
  # workflow or no round has no part for it. A paused run with a pause record has a part
  # for each of its words (`ApiaryWeb.PauseWords.parts/2`).
  def verdict_parts(run, running_class) do
    verdict =
      if run.shows == :paused and Map.get(run, :cancelling) != true and run[:paused] != nil,
        do: PauseWords.parts(run.paused, run.paused_path),
        else: [verdict_word(run, running_class)]

    [
      run.workflow && (run[:workflow_name] || run.workflow),
      run.round && gettext("review round %{round}", round: Format.number(run.round))
    ]
    |> Kernel.++(verdict)
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  # The verdict of a stage run, or what it shows without one. A run a member cancelled
  # that has not ended (`cancelling`, `Apiary.Runs.Cancel.cancelling?/1`) is Cancelling,
  # in the colours of its run's state (`run_state`) as the run's line on the tab: those of
  # running while it runs, red once it is lost. A paused run with a pause record
  # (`Apiary.Dispatches.Pause`) reads Stopped, why it ended and the run that continues it
  # (`ApiaryWeb.PauseWords.line/2`); one with none stopped on a fault in Qory, and reads
  # stopped.
  defp verdict_word(run, running_class) do
    cond do
      Map.get(run, :cancelling) == true ->
        word(%{class: cancelling_class(run, running_class), word: gettext("Cancelling")})

      run.shows == :running ->
        word(%{class: running_class, word: shows_words(:running)})

      run.shows == :paused and run[:paused] != nil ->
        PauseWords.line(run.paused, run.paused_path)

      true ->
        shows_words(run.shows)
    end
  end

  defp cancelling_class(run, running_class) do
    case Map.get(run, :run_state) do
      state when state in [nil, :running] -> running_class
      state -> WorkItemComponents.state_class(%{state: state})
    end
  end

  defp word(assigns) do
    ~H"""
    <span class={@class}>{@word}</span>
    """
  end

  defp shows_words(:passed), do: gettext("passed")
  defp shows_words(:failed), do: gettext("did not pass")
  defp shows_words(:questions), do: gettext("questions")
  defp shows_words(:queued), do: gettext("queued")
  defp shows_words(:running), do: gettext("running")
  defp shows_words(:no_verdict), do: gettext("stopped without a result")
  defp shows_words(:paused), do: gettext("stopped")
  defp shows_words(:undone), do: undone_word()

  # The word of a run an undo of its take in ended, after its round. The one place it is
  # set.
  defp undone_word, do: gettext("undone")

  @doc false
  # stage_notes/1 lists what the work item's next run reads as work item data
  # (`Apiary.Stages.notes/1`), oldest first: each with its kind and its stage.
  attr :id, :string, default: "work-item-notes"
  attr :notes, :list, required: true

  def stage_notes(assigns) do
    ~H"""
    <section :if={@notes != []} id={@id} class="q-xp-sec" aria-labelledby={"#{@id}-h"}>
      <h3 id={"#{@id}-h"}>{gettext("Notes for the agent")}</h3>
      <ol class="flex flex-col gap-2">
        <li :for={{note, i} <- Enum.with_index(@notes)} id={"#{@id}-#{i}"}>
          <p class="text-xs opacity-70">
            {note_words(note)}{if note.stage, do: " · #{note.stage}"}
          </p>
          <p :if={note.text not in [nil, ""]} class="whitespace-pre-line">{note.text}</p>
        </li>
      </ol>
    </section>
    """
  end

  # A comment on Explore's proposal is an answer to the run API, and a comment here.
  defp note_words(%{comment: true}), do: gettext("Comment")
  defp note_words(%{kind: :request_changes}), do: gettext("Changes requested")
  defp note_words(%{kind: :move}), do: gettext("Moved")
  defp note_words(%{kind: :escalation}), do: gettext("Escalation resolved")
  defp note_words(%{kind: :answer}), do: gettext("Answer")
  defp note_words(%{kind: :check}), do: gettext("Failed check")
  defp note_words(_note), do: gettext("Note")

  ## Approval marks

  @doc """
  The approval marks of the work item's artifacts: "Approved v2; v3 is newer" for an
  output with a newer version than the one approved, and "Changed after approval" for
  an earlier stage's artifact edited after its gate.
  """
  attr :id, :string, default: "work-item-marks"
  attr :index, :list, required: true

  def approval_marks(assigns) do
    assigns =
      assign(
        assigns,
        :marked,
        Enum.filter(assigns.index, &(&1.newer || &1.changed_after_approval))
      )

    ~H"""
    <ul :if={@marked != []} id={@id} class="flex flex-col gap-1">
      <li :for={mark <- @marked} id={"#{@id}-#{mark.type}-#{mark.name}"}>
        {type_words(mark.type)} ·
        <.approval_mark id={"#{@id}-#{mark.type}-#{mark.name}-m"} mark={mark} />
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true
  attr :mark, :map, default: nil

  @doc false
  def approval_mark(assigns) do
    ~H"""
    <span :if={newer_shown?(@mark)} id={@id} class="text-warning">
      {gettext("Approved v%{approved}; v%{newer} is newer",
        approved: Format.number(@mark.approved),
        newer: Format.number(@mark.newer)
      )}
    </span>
    <span :if={newer_shown?(@mark) and changed_shown?(@mark)}> · </span>
    <span :if={changed_shown?(@mark)} id={"#{@id}-changed"} class="text-warning">
      {gettext("Changed after approval")}
    </span>
    """
  end

  # The parts that `approval_mark/1` shows for `mark`: "Approved v1; v2 is newer" and
  # "Changed after approval"; `approval_shown?/1`, whether it shows either.
  defp newer_shown?(mark), do: !!(mark && mark.approved && mark.newer)
  defp changed_shown?(mark), do: !!(mark && mark.changed_after_approval)
  @doc false
  def approval_shown?(mark), do: newer_shown?(mark) or changed_shown?(mark)

  ## The board

  @doc """
  The board under the workflow model: a box for each stage of the workspace's current
  process version, then one for each stage that version removed while work items remain
  in it, marked with the version that has it. Each box has its name and its count.
  """
  attr :id, :string, default: "work-items-board"
  attr :columns, :list, required: true, doc: "`ApiaryWeb.WorkItemLive.Workflow.board/3`"

  def board_columns(assigns) do
    ~H"""
    <div id={@id} class="q-wl-flow q-wl-flow-stages" role="group" aria-label={gettext("Stages")}>
      <div
        :for={{column, i} <- Enum.with_index(@columns)}
        id={"#{@id}-#{i}"}
        class="q-wl-st content-start"
      >
        <span id={"#{@id}-#{i}-h"} class="q-wl-st-name">
          {column.name || gettext("Removed stage")}
        </span>
        <span class="q-wl-st-n">{Format.number(column.count)}</span>
        <span :if={column.removed} id={"#{@id}-#{i}-removed"} class="q-wl-st-what">
          <%= if column.version do %>
            {gettext("From version %{number}. This stage is not in the current version.",
              number: Format.number(column.version)
            )}
          <% else %>
            {gettext("This stage is not in the current version.")}
          <% end %>
        </span>
      </div>
    </div>
    """
  end

  ## Words

  @doc false
  # type_words/1 is an artifact type in a sentence: its name with spaces for hyphens,
  # "acceptance criteria" for `acceptance-criteria` (`Apiary.Artifacts.Type.words/1`).
  def type_words(type) when is_binary(type), do: Apiary.Artifacts.Type.words(type)
  def type_words(type), do: to_string(type)

  @doc false
  # titled?/1 is whether a gate line (`Apiary.OutputVersions.gate_line/3`) shows the
  # change's title: it has one, and the version did not fail as `invalid`, whose line says
  # which member to fix. Verify's gate and input frame show it (`StageTab.verify?/1`).
  @spec titled?(map) :: boolean
  def titled?(%{title: title, delivery: delivery}) when is_binary(title),
    do: not match?({:failed, :invalid, _failure}, delivery)

  def titled?(_line), do: false

  @doc false
  # standing_words/1 is where a delivered version's delivery stands
  # (`Apiary.Artifacts.Delivery.standing/2`) in words, for a row or a title that it
  # follows after " · ": "not delivered yet" while it is sent again, "not delivered" for
  # any other failure, nil for none and for `:none`, a version that is never delivered.
  @spec standing_words(:trying | :not_delivered | :none | nil) :: String.t() | nil
  def standing_words(:trying), do: gettext("not delivered yet")
  def standing_words(:not_delivered), do: gettext("not delivered")
  def standing_words(none) when none in [nil, :none], do: nil

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :url, :string, default: nil, doc: "the change's address; nil until it is delivered"

  attr :standing, :atom,
    default: nil,
    doc:
      "where its delivery stands (`Apiary.Artifacts.Delivery.standing/2`); `:none` for a version that is never delivered"

  @doc false
  # change_title/1 is a delivered version's change by its title (`OutputVersions.change/3`):
  # a link to the change once its destination gave an address, else where its delivery
  # stands (`standing_words/1`), "not delivered yet" before any answer.
  def change_title(assigns) do
    link = external_url?(assigns.url)

    assigns =
      assign(assigns,
        link: link,
        words: if(!link, do: standing_words(assigns.standing || :trying))
      )

    ~H"""
    <.external_link :if={@link} id={@id} href={@url} class="font-medium">{@title}</.external_link><span
      :if={!@link}
      id={@id}
      class="font-medium"
    >{@title}</span><span :if={@words} class="text-muted"> · {@words}</span>
    """
  end

  # The lines of the versions at the gate that the card shows. Where it lists the gate's
  # change requests, their place says what "<type heading>: <target>" says, so only a line
  # that says more stays: why a version is not sent, or on Verify's gate its title.
  defp gate_lines(lines, page) do
    if Map.get(page, :gate_changes, []) == [],
      do: lines,
      else:
        Enum.filter(
          lines,
          &(match?({:failed, :invalid, _failure}, &1.delivery) or
              (StageTab.verify?(page.stage) and titled?(&1)))
        )
  end

  # The line of a version at the gate: "<type heading>: <target>", with the member whose value
  # the output type does not allow, where the version failed as `invalid` on a member that has
  # words, and "the version" where it has none.
  defp line_words(%{type: type, target: target, delivery: delivery}) do
    heading = WorkItemComponents.output_heading(type)
    target = Apiary.ExternalText.line(target)

    case delivery do
      {:failed, :invalid, %{member: member}} when is_binary(member) ->
        invalid_line(heading, target, member)

      {:failed, :invalid, %{title_pointer: true}} ->
        invalid_line(heading, target, gettext("the ticket's title"))

      {:failed, :invalid, _failure} ->
        invalid_line(heading, target, gettext("the version"))

      _other ->
        gettext("%{type}: %{target}", type: heading, target: target)
    end
  end

  defp invalid_line(heading, target, member) do
    gettext(
      "%{type}: %{target} · not sent: %{member} has a value that the output type does not allow",
      type: heading,
      target: target,
      member: member
    )
  end

  defp version_words(type, nil), do: type_words(type)

  defp version_words(type, number),
    do: gettext("%{type} v%{number}", type: type_words(type), number: Format.number(number))

  @doc false
  # version_heading/1 is an artifact's version as a heading: "Demo script v2".
  def version_heading(%{type: type, name: name, version: number}) do
    {first, rest} = type |> version_words(name, number) |> String.split_at(1)
    String.upcase(first) <> rest
  end

  # A version of a named artifact in today's plain form: the type's words, the name where
  # it is not `main`, and the number, such as "demo video scenario-1 v1".
  defp version_words(type, name, number) when name in [nil, "main"],
    do: version_words(type, number)

  defp version_words(type, _name, nil), do: type_words(type)

  defp version_words(type, name, number),
    do:
      gettext("%{type} %{name} v%{number}",
        type: type_words(type),
        name: name,
        number: Format.number(number)
      )

  @doc false
  # output_versions/1 is the summary's pieces of the record block at a stage after Explore:
  # "spec v1" for each of the current stage's outputs that has a version, in the stage's
  # order. An output with no version has no piece, as Explore's proposal does. The
  # questions have none: they are on the Questions tab.
  def output_versions(%{outputs: outputs}) do
    for %{type: type, version: number} when is_integer(number) and type != "questions" <- outputs,
        do: version_words(type, number)
  end

  @doc """
  frame_key/1 is an output frame's part of its DOM ids: the artifact's type, then, where
  the name is not `main`, `--`, the name and `--`, such as `spec` or
  `test-features--other--`. A type or a name has no `--` (`Apiary.Artifacts.Type.name?/1`),
  so no frame's key, with or without an id's suffix, equals another named frame's key.
  """
  @spec frame_key(map) :: String.t()
  def frame_key(%{type: type, name: name}) when name != "main", do: "#{type}--#{name}--"
  def frame_key(%{type: type}), do: type

  @doc "Artifact types in a sentence, each with \"the\": \"the acceptance criteria and the mockup\"."
  def outputs_words(types),
    do: types |> Enum.map(&gettext("the %{type}", type: type_words(&1))) |> words_list()

  @doc """
  approver_line/3 is the sentence of who decides on the stage whose name is `stage`, for a
  reader who may not: `approvers` as `ApiaryWeb.WorkItemLive.Workflow.approvers/1` returns
  them, and `members`, the workspace's memberships, each with its `user`, as
  `Apiary.Organisations.list_workspace_members/1` returns them. The names of the listed
  members follow the list's order; a listed id that is no member's is left out. With no
  member left, or none listed, the sentence is that nobody may approve the stage.
  """
  @spec approver_line(String.t(), :members | {:listed, [String.t()]}, [map]) :: String.t()
  def approver_line(stage, :members, _members),
    do: gettext("A member who may approve %{stage} decides.", stage: stage)

  def approver_line(stage, {:listed, ids}, members) do
    names = Map.new(members, &{&1.user.id, People.short(People.email(&1.user))})

    case for(id <- Enum.uniq(ids), Map.has_key?(names, id), do: names[id]) do
      [] ->
        gettext(
          "Nobody may approve %{stage}. Ask an admin to list its approvers in Workspace settings › %{workflows}.",
          stage: stage,
          workflows: SettingsComponents.workflows_label()
        )

      listed ->
        gettext("An approver of %{stage} decides: %{approvers}.",
          stage: stage,
          approvers: words_list(listed)
        )
    end
  end

  defp words_list([]), do: ""
  defp words_list([one]), do: one

  defp words_list(many) do
    {init, [last]} = Enum.split(many, -1)
    gettext("%{list} and %{last}", list: Enum.join(init, ", "), last: last)
  end
end

defmodule ApiaryWeb.WorkItemLive.Decision do
  @moduledoc false

  # The decision that a work item waits for, as its page has it, for the member who has the
  # work item in a program on their computer: what the page shows of it, and an act for each
  # button that the page offers this member (`read/2`); `decide/3` does one.
  #
  # What lets work pass a stage is on the page only: the decision has its labels (`on_page`).
  # Undo of the take in, "Run <process>", the links of change requests, a change of a decided
  # question outside What Qory changed, the pick of a trial version, a reply to one review
  # comment and the ticks of the criteria are on the page too, with no label here.
  #
  # Everything here comes from what the page reads (`ApiaryWeb.WorkItemLive.Workflow.page/3`,
  # `Apiary.WorkItems.explore/3`): the labels from the functions that write the buttons, what
  # an act starts from `Apiary.Stages.starts_in/4`, and the act from the function that the
  # button calls. So a button that the page adds is one entry in a list here.
  #
  # `seen` is a mark of the whole decision and of the state behind it. `decide/3` reads the
  # decision again, in a transaction that holds the work item, and does nothing where the
  # mark is another.
  #
  # An act has at most one text of the member, their comment, whatever the page calls it.
  # Where a comment changes an act's label or what it starts, the act is there twice: without
  # a comment and with one.

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Apiary.{Access, ExternalText, Findings, Processes, Repo, Stages, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Organisations.Workspace
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.{Moves, WorkItem}
  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.{ChangeRequestComponents, Format, WorkItemComponents}
  alias QoryUI.RichText
  alias ApiaryWeb.WorkItemLive.{Feedback, GateChanges, GateReading, Show, StageComponents}
  alias ApiaryWeb.WorkItemLive.{VerifyTab, View, Workflow}

  # The statuses of a run of Explore that gave no result.
  @no_result [:no_result, :lost, :time_limit, :cancelled]
  # The act that reads the harness again.
  @check "check"
  # The longest line and the longest texts of the member contract.
  @max_line 300
  @max_notice 4000
  @max_reason 24_000
  # The most labels of what is on the page only.
  @max_on_page 50
  # The most acts that undo a change.
  @max_undo 20
  # A program cuts a label after about as many characters.
  @shown_label 42

  @type use :: :none | :optional | :required
  @type act :: %{
          id: String.t(),
          label: String.t(),
          starts: String.t() | nil,
          answers: use,
          comment: use
        }
  @type version :: %{public_id: String.t(), files: [Apiary.Artifacts.ArtifactFile.t()]}
  @type output :: %{
          name: String.t(),
          type: String.t(),
          title: String.t(),
          version: version,
          change: :new | :changed | nil,
          mark: String.t() | nil,
          earlier: version | nil
        }
  @type notice :: %{
          kind:
            :changed_since
            | :look_at
            | :qory_changed
            | :missing_output
            | :approval_blocked
            | :change_request
            | :proposed
            | :unread_comments,
          text: String.t()
        }
  @type t :: %{
          kind: :answers | :approval | :stopped,
          seen: String.t(),
          questions: [map],
          outputs: [output],
          notices: [notice],
          reason: String.t() | nil,
          findings: [Findings.Finding.t()],
          waiting_comments: [map],
          acts: [act],
          on_page: [String.t()]
        }

  @typedoc "What a member decides: the mark they were shown, an act, their answers and comment."
  @type asked :: %{
          seen: String.t(),
          act: String.t(),
          answers: [%{String.t() => String.t() | nil}],
          comment: String.t() | nil
        }

  # read/2 is the decision that `work_item` waits for, for the member of `scope`, the scope
  # of its workspace; nil where it waits for no person.
  @spec read(Scope.t(), WorkItem.t()) :: t | nil
  def read(%Scope{} = scope, %WorkItem{} = work_item) do
    with {decision, _acts} <- decision(scope, work_item), do: decision
  end

  # decide/4 does the act that `asked` names on `work_item`, in the transaction of `hold`:
  # it runs its first function, holds the work item, and gives its second the held one.
  # `:changed` where the decision is another than the one that the member was shown;
  # `:invalid` where the act needs an answer or a comment that is missing, or an answer is
  # none of the question's or to a question that is not in the decision; else a refusal of
  # `hold`.
  @spec decide(Scope.t(), WorkItem.t(), hold, asked) ::
          :ok | {:error, :changed | :invalid | :work_item_closed | :unavailable | term}
        when hold: ((-> :ok), (WorkItem.t() -> {:ok, term} | {:error, term}) ->
                      :ok | {:error, term})
  def decide(%Scope{} = scope, %WorkItem{} = work_item, hold, asked) do
    with {:ok, harness} <- harness(scope, work_item, asked) do
      case hold.(before(scope, harness), &do_act(scope, &1, asked, harness)) do
        {:error, {:refused, refusal}} -> refused(scope, work_item, asked, harness, refusal)
        answer -> answer
      end
    end
  end

  # What the harness lists, for the act that checks it: a read over the network, so before
  # the work item is held. nil for any other act.
  defp harness(%Scope{user: %{id: user_id}} = scope, work_item, %{act: @check}) do
    if work_item.member_id == user_id and work_item.stage_state == :waiting_workflow and
         Access.can?(scope, :"gate.approve", work_item) do
      case Workflow.harness_read().(scope, scope.workspace) do
        {:ok, declared} -> {:ok, declared}
        _failed -> {:error, :unavailable}
      end
    else
      {:ok, nil}
    end
  end

  defp harness(_scope, _work_item, _asked), do: {:ok, nil}

  # What the harness lists is stored in the workspace's row, which is locked before a work
  # item (`Apiary.WorkItems`).
  defp before(_scope, nil), do: fn -> :ok end

  defp before(%Scope{workspace: %{id: id}}, _harness) do
    fn ->
      Repo.one(from w in Workspace, where: w.id == ^id, select: w.id, lock: "FOR NO KEY UPDATE")
      :ok
    end
  end

  defp do_act(scope, held, %{seen: seen, act: id} = asked, harness) do
    with {%{seen: ^seen, questions: questions}, acts} <- decision(scope, held),
         %{} = act <- Enum.find(acts, &(&1.id == id)),
         :ok <- shown(questions, asked.answers),
         :ok <- given(act, asked) do
      %{
        answers: if(act.answers == :none, do: [], else: asked.answers),
        comment: if(act.comment != :none, do: asked.comment),
        harness: harness
      }
      |> act.do.()
      |> outcome()
    else
      {:error, :invalid} -> {:error, :invalid}
      _another -> {:error, :changed}
    end
  end

  # An act that was on offer and is refused, once its transaction is undone. A check that
  # finds the workflow still missing is done, as asked: what the harness lists is stored,
  # as the page's check stores it. Any other refusal is of an act that should not have been
  # on offer, unless the state is another now.
  defp refused(scope, _work_item, _asked, harness, :still_missing),
    do: Processes.record_declared(scope.workspace, harness)

  defp refused(scope, work_item, %{seen: seen}, _harness, refusal) do
    case read(scope, work_item) do
      %{seen: ^seen} ->
        Logger.error("a member's decision that was on offer was refused: #{class(refusal)}")
        {:error, :unavailable}

      _another ->
        {:error, :changed}
    end
  end

  defp class(refusal) when is_atom(refusal), do: inspect(refusal)
  defp class(refusal) when is_tuple(refusal), do: refusal |> elem(0) |> class()
  defp class(%struct{}), do: inspect(struct)
  defp class(_refusal), do: "another"

  # Whether each answer is to a question of the decision, whatever the act takes.
  defp shown(questions, answers) do
    if Enum.all?(answers, fn %{"id" => id} -> Enum.any?(questions, &(&1.id == id)) end),
      do: :ok,
      else: {:error, :invalid}
  end

  defp given(%{answers: answers, comment: comment}, asked) do
    answered? = answers != :none and asked.answers != []
    commented? = comment != :none and asked.comment != nil

    cond do
      answers == :required and not answered? ->
        {:error, :invalid}

      comment == :required and not commented? ->
        {:error, :invalid}

      answers == :optional and comment == :optional and not (answered? or commented?) ->
        {:error, :invalid}

      true ->
        :ok
    end
  end

  defp outcome({:ok, _done} = ok), do: ok
  defp outcome({:error, {:invalid, _what}}), do: {:error, :invalid}
  defp outcome({:error, {:form, _id, _refusal}}), do: {:error, :invalid}
  defp outcome({:error, :store_unavailable}), do: {:error, :unavailable}
  defp outcome({:error, :not_live}), do: {:error, :work_item_closed}
  defp outcome({:error, refusal}), do: {:error, {:refused, refusal}}

  ## The state

  # The decision, and its acts with the function `do` of each.
  defp decision(scope, work_item) do
    with true <- Workflow.on?(scope),
         %{at: at} = page <- page(scope, work_item),
         kind when kind != nil <- kind(at, page) do
      page = Map.put(page, :approve, approve(page))
      comments = waiting_comments(page)
      offered = acts(at, page) ++ comment_acts(page, comments) ++ close(page)
      acts = distinct(for %{} = act <- offered, do: act)
      on_page = for {:on_page, label} <- offered, uniq: true, do: label

      shown = %{
        kind: kind,
        questions: page.questions,
        outputs: outputs(page),
        notices: notices(page),
        reason: reason(at, page),
        findings: findings(at, page),
        waiting_comments: Enum.map(comments, & &1.comment),
        acts: Enum.map(acts, &Map.delete(&1, :do)),
        on_page: Enum.take(on_page, @max_on_page)
      }

      {Map.put(shown, :seen, seen(page, shown)), acts}
    else
      _no_decision -> nil
    end
  end

  # What the page reads (`ApiaryWeb.WorkItemLive.Show`), with where the work item stands.
  defp page(scope, %WorkItem{number: number}) do
    with %WorkItem{state: :exploring} = row <- WorkItems.get_by_number(scope, number),
         row = %{row | process_version: Processes.current(scope.workspace)},
         now = DateTime.utc_now(),
         %{status: status} = explore <- WorkItems.explore(scope, row, now) do
      flow = Workflow.page(scope, row, proposal: status == :confirm, seen: last_look(scope, row))

      flow =
        flow &&
          %{
            flow
            | confirm_gate: flow.at_explore and status == :confirm,
              explore: flow.at_explore
          }

      page = %{
        scope: scope,
        row: row,
        now: now,
        flow: flow,
        explore: explore,
        start: if(is_nil(flow), do: Workflow.start(scope, row)),
        # The run that a move at Explore names, as the page names it.
        attempt: explore.answer_attempt || (explore.run && explore.run.attempt),
        names: Stages.workflow_names(scope.workspace)
      }

      page = Map.merge(page, %{at: at(page), reading: reading(page)})
      page = Map.put(page, :questions, questions(page))
      Map.put(page, :plan, if(page.at in [:answers, :gate], do: plan(page)))
    end
  end

  # When the member last saw the page ask for this approval. A take is no look at the page,
  # so it marks none.
  defp last_look(scope, %{stage_state: state} = row) when state in [:at_gate, :waiting_answers],
    do: Stages.gate_mark(row, scope.user.id)

  defp last_look(_scope, _row), do: nil

  # What the page shows to read before an approval (`GateReading.read/2`), with the versions
  # that an Approve records as `covered`; nil where the stage's card asks for none.
  defp reading(%{flow: flow, row: row, explore: %{questions: questions}}) do
    if Workflow.asks_approval?(flow) do
      artifacts = flow.held_read.artifacts
      {flow, reads} = Show.with_look_at(flow, artifacts, row.take_in, %{})
      covered = Stages.gate_frames(row, row.process_version, flow.stage.id)
      {compared, reads} = Show.compared(row, flow, questions, covered, artifacts, reads)
      {told, _reads} = Show.told(flow, questions, artifacts, reads)
      changes = Map.new(compared, fn {name, %{changes: changes}} -> {name, changes} end)
      runs = Stages.runs_since_approval(row)
      note = GateChanges.note_lines(told, runs, changes, fn _question -> nil end)

      flow
      |> GateReading.read(%{compared: compared, note: note, recorded: covered})
      |> Map.put(:covered, covered)
    end
  end

  defp at(%{flow: nil, start: %{points: points}}) when points != nil, do: :start
  defp at(%{flow: nil}), do: nil
  defp at(%{flow: %{state: :waiting_answers}}), do: :answers
  defp at(%{flow: %{state: :at_gate}}), do: :gate
  defp at(%{flow: %{state: :escalated}}), do: :escalated
  defp at(%{flow: %{state: :waiting_inputs}}), do: :inputs
  defp at(%{flow: %{state: :waiting_workflow}}), do: :workflow

  defp at(%{flow: %{state: :running, held_state: nil, explore: true}, explore: %{status: status}})
       when status in [:used_up | @no_result],
       do: :no_result

  defp at(_page), do: nil

  defp kind(:answers, _page), do: :answers
  defp kind(:gate, _page), do: :approval
  defp kind(nil, _page), do: nil
  defp kind(_stopped, _page), do: :stopped

  # The mark: what the member was shown, and what an act on it depends on and they were not.
  # A version of an artifact, a round, a new entry in the same stage, a run that waits,
  # another stop of a process beside the stage, a change of the process or of what a stage
  # starts each give another. So do another work
  # item and another person. Of a change request it has which one it is and whether it is
  # open, accepted or closed: its checks end, and its base moves, at any time. It has none
  # of what changed since the member last looked: a look at the page changes that.
  defp seen(%{row: row, flow: flow, explore: explore} = page, shown) do
    state = %{
      work_item: row.id,
      person: page.scope.user.id,
      shown: %{
        shown
        | notices: Enum.reject(shown.notices, &(&1.kind in [:change_request, :changed_since]))
      },
      change_requests:
        for(
          %{lines: lines} <- (flow && flow.gate_changes) || [],
          %{id: id, state: state} <- lines,
          do: {id, if(state in [:accepted, :closed], do: state, else: :open)}
        ),
      place: Map.take(row, [:take_in, :stage_id, :stage_round, :stage_entry, :stage_state]),
      attempt: page.attempt,
      status: explore.status,
      questions: explore.questions_version,
      process: row.process_version && row.process_version.id,
      version: flow && flow.version_id,
      proposed: flow && flow.proposed,
      on_answers: flow && flow.on_answers,
      start: flow && Workflow.shown_start(flow),
      hold: flow && flow.hold,
      stops:
        Repo.all(
          from e in Escalation,
            where: e.work_item_id == ^row.id and is_nil(e.resolved_at),
            order_by: e.id,
            select: e.id
        ),
      plan: page.plan,
      artifacts:
        for(
          artifact <- (flow && flow.held_read.artifacts) || [],
          version <- artifact.versions,
          do: {version.public_id, version.withdrawn}
        ),
      runs:
        Repo.all(
          from r in DispatchRun,
            where: r.work_item_id == ^row.id and r.state != :ended,
            order_by: r.id,
            select: {r.id, r.state}
        )
    }

    "1." <>
      (state
       |> :erlang.term_to_binary([:deterministic])
       |> then(&:crypto.hash(:sha256, &1))
       |> Base.url_encode64(padding: false))
  end

  ## What the page shows

  # The open questions that the member may answer: while the stage waits for answers, all;
  # wherever else it waits, also behind a stopped process beside it (`held_state`), those
  # that another process waits on, as the page has a form for them. A paused work item has
  # none: they come back with it.
  defp questions(%{at: :answers} = page), do: open(page)

  defp questions(%{flow: %{escalation: %{paused: true}}}), do: []

  defp questions(%{at: at, flow: %{state: state, held_state: held}, row: row} = page)
       when at != nil and state != :running and held != :running do
    if can?(page, :"work_item.answer") and Stages.asks_beside?(row) do
      open = open(page)
      {beside, _others} = Moves.answers_beside(row, Enum.map(open, &answer(&1.id, nil, "x")))
      asked = for {_row, answers} <- beside, %{"id" => id} <- answers, do: id
      Enum.filter(open, &(&1.id in asked))
    else
      []
    end
  end

  defp questions(_page), do: []

  defp open(%{explore: %{questions: questions}}) do
    ids = Map.new(questions, &{&1.number, &1.id})

    for %{state: :open} = question <- questions do
      question
      |> Map.take([:id, :text, :context, :about, :options])
      |> Map.put(:follows, for(n <- question.follows || [], id = ids[n], do: id))
    end
  end

  # The versions that an Approve records, each with what happened to it since a person
  # approved it. Acceptance criteria that the page compares have the version that it
  # compares them with.
  defp outputs(%{reading: nil}), do: []

  defp outputs(%{reading: reading, flow: flow, row: row}) do
    artifacts = Map.new(flow.held_read.artifacts, &{{&1.type, &1.name}, &1})
    approved = Stages.person_approved(row)

    covered =
      for %{type: type, name: name, version: %{files: [_ | _]} = version} <- reading.covered,
          type != "questions" do
        compared = compared(reading, version)

        last =
          if compared,
            do: compared.earlier,
            else: last_approved(artifacts[{type, name}], version, approved)

        {type, name, version, last, mark(flow.changes[version.public_id], compared)}
      end

    # The first approval of a stage has nothing to compare with.
    before? = Enum.any?(covered, fn {_type, _name, _version, last, _mark} -> last != nil end)

    for {type, name, version, last, mark} <- covered do
      changed? = last != nil and last.public_id != version.public_id

      %{
        type: type,
        name: name,
        title: title(type, name),
        version: files_of(version),
        change: if(changed?, do: :changed, else: if(before? and last == nil, do: :new)),
        mark: mark && line(mark),
        earlier: if(changed?, do: files_of(last))
      }
    end
  end

  defp compared(%{compared: compared}, %{public_id: id}),
    do: Enum.find_value(compared, fn {_name, one} -> one.version_id == id && one end)

  # The mark of a version that a person asked for, of the criteria with those that changed.
  defp mark(change, compared) do
    asked =
      for %{mark: mark} = one <- (compared && compared.changes) || [],
          mark != GateChanges.by_qory(),
          do: one

    cond do
      asked != [] -> asked |> marked() |> Enum.join(" · ")
      change != nil -> GateChanges.mark(change.of, change.whose)
      true -> nil
    end
  end

  # "Changed on your request: AC-2, AC-3", a line for each mark.
  defp marked(changes) do
    for mark <- changes |> Enum.map(& &1.mark) |> Enum.uniq() do
      ids = for %{mark: ^mark, id: id} <- changes, do: VerifyTab.shown_id(id)
      gettext("%{change}: %{criteria}", change: mark, criteria: Enum.join(ids, ", "))
    end
  end

  # The newest version of `artifact`, up to `version`, that a person approved, nil for none.
  defp last_approved(artifact, version, approved) do
    artifact.versions
    |> Enum.filter(&(&1.number <= version.number and &1.files != [] and &1.public_id in approved))
    |> Enum.max_by(& &1.number, fn -> nil end)
  end

  defp files_of(version), do: Map.take(version, [:public_id, :files])

  defp title(type, "main"), do: WorkItemComponents.output_heading(type)
  defp title(type, name), do: title(type, "main") <> " " <> name

  # The lines that the page shows for an approval, in its order: what changed since the
  # member last looked, what to look at, what runs changed, the outputs that are missing, why
  # there is no Approve, the change requests of the stage, the track that a run proposed, and
  # the comments that Approve leaves unread. Of a stage that asks and stopped too, who
  # resolves the stop, for a member who may not.
  defp notices(%{at: :answers, flow: %{escalation: %{}, can_decide: false}} = page),
    do: [%{kind: :approval_blocked, text: Workflow.who_decides(page.scope, page.flow.stage)}]

  defp notices(%{reading: nil}), do: []

  defp notices(%{flow: flow, reading: reading} = page) do
    since = reading.since

    for {kind, texts} <- [
          changed_since:
            if(since, do: GateChanges.changed_lines(since, reading.by_person), else: []),
          look_at: Enum.map(reading.look_at, &plain/1),
          qory_changed: qory_changed(reading),
          missing_output: needs(flow, reading.missing),
          approval_blocked: blocked(page),
          change_request: change_requests(page),
          proposed: proposed(page),
          unread_comments: if(page.approve != [], do: unread(page), else: [])
        ],
        text <- texts,
        shown = text(text, @max_notice),
        do: %{kind: kind, text: shown}
  end

  # Each change that a run recorded, with the criterion it changed, then the criteria that a
  # run changed with no record.
  defp qory_changed(%{note: lines, compared: compared}) do
    recorded = for %{change: %{} = change} <- lines, do: {change.version_id, change.id}

    unrecorded =
      for {_name, %{changes: changes}} <- compared,
          change <- changes,
          change.mark == GateChanges.by_qory(),
          {change.version_id, change.id} not in recorded,
          do: change

    said =
      for %{text: text, change: change} <- lines,
          do: if(change, do: "#{text} · #{VerifyTab.shown_id(change.id)}", else: text)

    said ++ marked(unrecorded)
  end

  # Who can approve, for a member who may not, or that blocking findings are open. A gate
  # `none` takes no approval.
  defp blocked(%{flow: %{gate_kind: "none"}}), do: []

  defp blocked(%{flow: flow, row: row, scope: scope} = page) do
    cond do
      not approver?(page) ->
        if flow.passes == :person, do: [Workflow.who_decides(scope, flow.stage)], else: []

      (count = length(Findings.open_blocking(row, flow.stage.id))) > 0 ->
        [count |> Findings.open_lines(flow.stage.name) |> Enum.join(" ")]

      true ->
        []
    end
  end

  # Whether the member may approve, whatever else stops an Approve.
  defp approver?(%{flow: %{confirm_gate: true}} = page), do: can?(page, :"work_item.confirm")
  defp approver?(%{flow: flow}), do: flow.can_decide

  # Each change request that the gate's card lists, with its state.
  defp change_requests(%{flow: flow, row: row}) do
    noun = WorkItems.change_nouns(row.organisation_id, [row.id])[row.id]

    for %{heading: heading, lines: lines} <- flow.gate_changes, line <- lines do
      [heading, ChangeRequestComponents.read_aloud(line, noun)]
      |> Enum.filter(& &1)
      |> Enum.join(" ")
    end
  end

  # The track that the picker marks as proposed, with its reason, for a member who picks one.
  defp proposed(%{flow: %{explore: true} = flow} = page) do
    with true <- approver?(page),
         %{name: name} <- Enum.find(flow.offers, &(&1.id == flow.proposed)) do
      reason = plain(flow.proposed_reason)
      track = gettext("Proposed by %{stage}", stage: flow.stage.name) <> ": " <> name
      [if(reason == "", do: track, else: Findings.sentence(track) <> " " <> reason)]
    else
      _none -> []
    end
  end

  defp proposed(_page), do: []

  # The words of a line of Markdown.
  defp plain(text), do: text |> Markdown.inline() |> RichText.plain_text()

  defp needs(_flow, []), do: []

  defp needs(flow, types) do
    [
      gettext("%{stage} needs %{inputs}",
        stage: flow.stage.name,
        inputs: StageComponents.outputs_words(types)
      )
    ]
  end

  # With the comments that this member wrote on the page and did not send, as the page says it.
  defp unread(%{flow: %{hold: %{workflow: workflow}}}) when is_binary(workflow), do: []

  defp unread(page) do
    case plan(page, %{}) do
      %{comments: comments, open: open} when comments + open > 0 ->
        [
          ngettext(
            "Approve leaves 1 comment unread.",
            "Approve leaves %{number} comments unread.",
            comments + open,
            number: Format.number(comments + open)
          )
        ]

      _none ->
        []
    end
  end

  # Why the stage stopped: the points of its card, each with its fix.
  defp reason(:start, %{start: start}),
    do: text(Enum.map_join(start.points, "\n\n", &(&1["text"] || "")), @max_reason)

  defp reason(:workflow, %{flow: flow}), do: text(Enum.join(flow.gaps, "\n"), @max_reason)

  defp reason(:inputs, %{flow: %{removed: true}}),
    do: gettext("Its stage was removed. Move it to another stage.")

  defp reason(:inputs, %{flow: flow}) do
    missing = for %{required: true, version: nil, type: type} <- flow.inputs, do: type
    flow |> needs(missing) |> List.first()
  end

  defp reason(:no_result, %{scope: scope, row: row, explore: explore, flow: flow}) do
    %{work_item: work_item} = View.page(scope, row, explore, [], %{})

    work_item
    |> Map.put(:explore_name, flow.stage.name)
    |> WorkItemComponents.explore_line()
    |> text(@max_reason)
  end

  defp reason(_at, %{flow: %{escalation: %{paused: true}}}),
    do: gettext("Paused: a problem in Qory, not in this work item.")

  defp reason(_at, %{flow: %{escalation: %{points: points}}}) do
    points
    |> Enum.map_join("\n\n", fn point ->
      [point.text, point[:fix]] |> Enum.filter(&is_binary/1) |> Enum.join("\n")
    end)
    |> text(@max_reason)
  end

  defp reason(_at, _page), do: nil

  # At an approval those left unfixed of the stage and of the stages before it, which the
  # stage's tab lists; of a stopped stage those that an accept closes, none where a pause or
  # a process beside the stage leaves nothing to accept.
  defp findings(:escalated, %{
         flow: %{escalation: %{paused: false, side_workflow: false}} = flow,
         row: row
       }),
       do: Findings.to_accept(row, flow.stage.id, Enum.map(flow.escalation.returned, & &1.id))

  defp findings(_at, %{reading: %{}, flow: %{stage: %{id: id}, stages: stages}, row: row}) do
    earlier = for stage <- Enum.take_while(stages, &(&1.id != id)), do: stage.id
    Findings.left_unfixed(row, [id | earlier])
  end

  defp findings(_at, _page), do: []

  ## The acts

  # The act is a start at the pick that comes first in the process
  # (`Apiary.Stages.first_start_stage/1`); the page alone has the others.
  defp acts(:start, %{start: %{picks: [_ | _] = picks} = start, row: row, scope: scope}) do
    label = &(gettext("Start at") <> " · " <> &1.name)
    first = Enum.find(picks, &(&1.id == start.first))

    [
      act("start:" <> first.id, label.(first), first.name, fn _given ->
        Stages.start_at(scope, row, first.id)
      end)
      | for(pick <- picks, pick.id != first.id, do: on_page(label.(pick)))
    ]
  end

  defp acts(:start, _page), do: []

  defp acts(:answers, page), do: page.approve ++ send_acts(page) ++ undo(page)

  defp acts(:gate, page) do
    page.approve ++
      send_acts(page) ++ undo(page) ++ move(page, Workflow.gate_move?(page.flow))
  end

  defp acts(:escalated, %{flow: %{can_decide: true}} = page),
    do: again(page) ++ switch(page) ++ accept(page) ++ back(page) ++ send_acts(page)

  defp acts(:escalated, page), do: send_acts(page)

  defp acts(:inputs, %{flow: flow} = page),
    do: move(page, flow.can_decide and flow.earlier != []) ++ send_acts(page)

  defp acts(:workflow, page), do: check(page) ++ send_acts(page)

  defp acts(:no_result, %{explore: %{status: :used_up}}), do: []

  defp acts(:no_result, %{scope: scope, row: row, attempt: attempt, flow: flow} = page) do
    if can?(page, :"work_item.explore_again") do
      [
        act(
          "explore",
          WorkItemComponents.rerun_label(flow.stage.name),
          starts(page, :next_run, false),
          fn _given ->
            WorkItems.explore_again(scope, row, attempt)
          end
        )
      ]
    else
      []
    end
  end

  # Approve, one for each track where the gate offers several: the page has a picker.
  # While the stage waits for answers, it is not there where a Send would have more to say.
  defp approve(%{flow: %{hold: nil} = flow, explore: explore} = page) do
    approve? =
      if flow.confirm_gate,
        do:
          explore.status == :confirm and can?(page, :"work_item.confirm") and
            Stages.confirmable(page.row, page.attempt) == :ok,
        else:
          :approve in StageComponents.gate_controls(flow, nil) and
            (flow.on_answers == nil or reopened(page) == 0) and
            Findings.open_blocking(page.row, flow.stage.id) == []

    if approve?, do: page |> approve_labels() |> Enum.map(&on_page/1), else: []
  end

  defp approve(_page), do: []

  defp approve_labels(%{flow: %{explore: true, offers: [_, _ | _] = offers} = flow}) do
    picked = Workflow.picked(flow, nil)

    for track <- Enum.sort_by(offers, &(&1.id != picked)),
        do: gettext("Approve") <> " · " <> track.name
  end

  defp approve_labels(_page), do: [gettext("Approve")]

  # Send: the answers and the comment in one act where one run reads both, else one act for
  # each. What the page would send too, the comments that this member wrote there and did not
  # send, stays there (`stored: false`). A stopped stage takes no comment, only the answers
  # to another process.
  defp send_acts(%{questions: questions, plan: plan} = page) do
    stage? = plan != nil and may_send?(page) and not Feedback.asks_nothing?(page.flow)
    answers = for question <- questions, do: answer(question.id, nil, "x")

    answered =
      if answers != [] and (stage? or page.at != :answers), do: sent(page, %{answers: answers})

    commented = if stage?, do: sent(page, %{text: "x"})
    both = if answered && commented, do: sent(page, %{answers: answers, text: "x"})
    # Nothing but the comments that a run reads again.
    bare = if stage? and plan.possible == :ok, do: plan.starts

    sends =
      cond do
        match?([_run], both) and both == answered and (page.at == :answers or bare == nil) ->
          [{"send", both, :optional, :optional}]

        both && both == commented ->
          [
            {"send", answered, :required, :none},
            {"send-comment", commented, :optional, :required}
          ]

        true ->
          comment = if bare != nil and bare == commented, do: :optional, else: :required

          [
            {"send", answered, :required, :none},
            {if(answered, do: "send-comment", else: "send"), commented, :none, comment},
            {"send-again", if(bare != commented, do: bare), :none, :none}
          ]
      end

    sends = Enum.filter(sends, fn {_id, starts, _answers, _comment} -> starts end)

    for {id, starts, answers, comment} <- sends do
      label = if match?([_], sends), do: gettext("Send"), else: send_label(answers, comment)
      act(id, label, listed(starts), &send_all(page, &1), answers: answers, comment: comment)
    end
  end

  # What each of several Sends sends: one that can go without a comment sends the open ones.
  defp send_label(:required, _comment), do: gettext("Send answers")
  defp send_label(_answers, :none), do: gettext("Send open comments")
  defp send_label(_answers, :optional), do: gettext("Send comments")
  defp send_label(_answers, :required), do: gettext("Send comment")

  # What a Send of `given` starts, a name or nil for each run; nil where it is refused.
  defp sent(page, given) do
    case plan(page, Map.put(given, :stored, false)) do
      %{possible: :ok, starts: starts} -> starts
      _refused -> nil
    end
  end

  # A round of a stage that asks and stopped too resolves the stop, which is an approver's.
  defp may_send?(%{at: :answers, flow: %{escalation: %{}, can_decide: false}}), do: false
  defp may_send?(_page), do: true

  defp send_all(%{scope: scope, row: row, attempt: attempt} = page, given) do
    within(page, fn ->
      WorkItems.Feedback.send_all(
        scope,
        row,
        attempt,
        %{answers: given.answers, text: given.comment, stored: false},
        expect_stage: row.stage_id
      )
    end)
  end

  # Each other option of a change that What Qory changed lists, such as the one that undoes
  # it, where the page offers its options: the change is a decision of the stage that waits,
  # and no person answered it. The comment is the note of the option. At the approval that the
  # change is part of, so for a member who may give it. The first of them in the list's order:
  # the page has all.
  defp undo(%{reading: %{note: [_ | _] = lines}, flow: %{can_decide: true} = flow} = page) do
    %{row: row, explore: explore} = page
    questions = Map.new(explore.questions, &{&1.number, &1})

    changes =
      for %{number: number} <- lines,
          question = questions[number],
          (question.stage_id || flow.explore_id) == row.stage_id,
          {option, place} <- Enum.with_index(question.options, 1),
          WorkItemComponents.decision_changed?(question, %{"option" => "#{place}"}),
          do: {question, option, place}

    starts = undo_starts(page, changes)

    for {question, option, place} <- changes, is_map_key(starts, question.id) do
      act(
        "change:#{question.id}:#{place}",
        undo_label(question, plain(option.title)),
        listed(starts[question.id]),
        &send_all(page, %{answers: [answer(question.id, option.title, &1.comment)], comment: nil}),
        comment: :optional
      )
    end
    |> Enum.take(@max_undo)
  end

  defp undo(_page), do: []

  # A run wrote the option and the question, so neither comes first: "Approve" alone would be
  # another act's label.
  defp undo_label(%{about: %{"type" => "acceptance-criteria", "item" => id}}, option)
       when is_binary(id),
       do:
         gettext("Answer %{criterion}: %{option}",
           criterion: VerifyTab.shown_id(id),
           option: option
         )

  defp undo_label(question, option),
    do: gettext("Answer: %{option} · %{question}", option: option, question: plain(question.text))

  # What a Send of one of `changes` starts, by its question's id, with none for a question that
  # takes no answer. One plan stands for all the questions of a process: a plan has of the
  # answers only whose questions they are and that there is one, whatever its option
  # (`Apiary.WorkItems.Feedback.plan/5`).
  defp undo_starts(_page, []), do: %{}

  defp undo_starts(page, changes) do
    answers =
      for {question, option, _place} <- Enum.uniq_by(changes, fn {one, _, _} -> one.id end),
          do: answer(question.id, option.title, nil)

    rows = Stages.question_rows(page.row, Enum.map(answers, & &1["id"]))

    for {_row, answers} <- Enum.group_by(answers, &rows[&1["id"]]),
        one <- same_starts(page, answers),
        into: %{},
        do: one
  end

  defp same_starts(_page, []), do: []

  defp same_starts(page, answers) do
    case read_plan(page, %{answers: answers, stored: false}) do
      {:ok, %{possible: :ok, starts: starts}} ->
        for %{"id" => id} <- answers, do: {id, starts}

      # The questions that take no answer, all of them: the others are read again without.
      {:error, {:invalid, %{} = refused}} ->
        same_starts(page, Enum.reject(answers, &is_map_key(refused, &1["id"])))

      _refused ->
        []
    end
  end

  # What Send has to say with nothing from the member: the comments that a run reads again.
  defp plan(page, given \\ %{stored: false}) do
    with {:ok, plan} <- read_plan(page, given), do: plan, else: (_refused -> nil)
  end

  defp read_plan(%{scope: scope, row: row, attempt: attempt} = page, given) do
    with {:ok, plan} <-
           WorkItems.Feedback.plan(scope, row, attempt, given, expect_stage: row.stage_id) do
      # Its runs by their names, not with the work item's row, which changes with every write
      # to it: the plan is part of the mark.
      {:ok,
       Map.update!(plan, :starts, fn runs ->
         for {row, act, noted} <- runs, do: starts(%{page | row: row}, act, noted)
       end)}
    end
  end

  defp reopened(%{plan: %{reopened: reopened}}), do: reopened
  defp reopened(_page), do: 0

  # Another round of a stopped stage, or of the stopped process beside it that the page shows
  # (`Workflow.again_act/1`). One that paused on a fault in Qory takes no note, and neither
  # does a process that reads none.
  defp again(%{flow: %{stage: stage} = flow} = page) do
    label = fn
      {:run, workflow, _stage} -> StageComponents.again_label(name(page, workflow), stage.name)
      :none -> StageComponents.again_label(nil, stage.name)
    end

    read = fn noted ->
      run = run(page, Workflow.again_act(flow), noted)
      chain? = flow.escalation != nil and flow.escalation.chain
      {if(chain?, do: gettext("Continue"), else: label.(run)), words(page, run)}
    end

    note? =
      case flow.escalation do
        %{paused: true} -> false
        %{side_workflow: true, side_reads_note: reads?} -> reads?
        _stage -> true
      end

    noted("again", read, note?, &decide_on(page, {:resolve, :another_round, &1.comment}))
  end

  defp accept(%{flow: flow}) do
    if StageComponents.accept_shown?(flow),
      do: [on_page(StageComponents.accept_label(flow.escalation && flow.escalation.start))],
      else: []
  end

  defp switch(%{flow: flow}),
    do: for(track <- flow.switch, do: on_page(StageComponents.switch_label(track)))

  # Move back of a stopped stage, one for each stage of the page's list.
  defp back(%{flow: flow} = page) do
    options = Workflow.back_options(flow)

    Enum.flat_map(options, fn {stage, name} ->
      label =
        if match?([_], options),
          do: StageComponents.restart_label(stage.name),
          else: gettext("Move back") <> " · " <> name

      noted(
        "back:" <> stage.id,
        &{label, starts(page, {:move_back, stage.id}, &1)},
        true,
        fn given ->
          decide_on(page, {:resolve, {:move_back, stage.id}, given.comment})
        end
      )
    end)
  end

  # A stage that the process has no more is before no other: a move out of it may pass over
  # stages.
  defp move(%{flow: %{hold: nil, removed: true, earlier: stages}}, true),
    do: for(stage <- Enum.reverse(stages), do: on_page(gettext("Move") <> " · " <> stage.name))

  defp move(%{flow: %{hold: nil} = flow} = page, true) do
    flow.earlier
    |> Enum.reverse()
    |> Enum.flat_map(fn stage ->
      read = &{gettext("Move back") <> " · " <> stage.name, starts(page, {:move, stage.id}, &1)}
      # A move goes to a stage of the current process, also from one that only a trial has.
      noted("move:" <> stage.id, read, true, fn given ->
        Workflow.decide(page.scope, page.row, flow, {:move, stage.id, given.comment})
      end)
    end)
  end

  defp move(_page, _offered), do: []

  # The read of the harness that the act is given was made before the work item was held.
  defp check(%{flow: %{can_decide: true}, scope: scope, row: row} = page) do
    [
      act(
        @check,
        gettext("Check the harness again"),
        starts(page, :found, false),
        fn %{harness: harness} ->
          within(page, fn ->
            Workflow.check(scope, row, fn _scope, _workspace -> {:ok, harness} end)
          end)
        end
      )
    ]
  end

  defp check(_page), do: []

  # The last act of every decision.
  defp close(%{scope: scope, row: row} = page) do
    if can?(page, :"work_item.close"),
      do: [
        act("close", gettext("Close work item"), nil, fn _given -> WorkItems.close(scope, row) end)
      ],
      else: []
  end

  ## The comments from outside

  # The comments of the Thread that have a button, with what the button does: `:round` runs
  # the stage again on a comment of the work item, `:named` starts a run on one of a linked
  # change request.
  defp waiting_comments(%{flow: %{can_decide: true}, scope: scope, row: row, now: now}) do
    comments =
      for %{kind: :outside_comment, comment: %{open: true, url: url} = comment} <-
            WorkItems.thread(scope, row, now),
          is_binary(url) and String.trim(comment.text || "") != "",
          do: comment

    asked = if comments != [], do: Stages.asked_comments(row), else: []

    offered? =
      Enum.any?(comments, &unread?/1) and match?({:ok, _workflow}, Stages.comment_offer(row))

    # A change request has the same offer for each of its comments.
    named =
      for(%{named: nil, change: %{other: false, row: change}} <- comments, do: change)
      |> Enum.uniq_by(& &1.id)
      |> Map.new(&{&1.id, Stages.named_offer(row, &1)})

    Enum.flat_map(comments, fn comment ->
      cond do
        unread?(comment) ->
          if offered? and comment.id not in asked, do: [waiting(comment, :round)], else: []

        match?(%{named: nil, change: %{other: false}}, comment) ->
          case named[comment.change.row.id] do
            {:ok, workflow} -> [waiting(comment, {:named, workflow})]
            {:error, _refusal} -> []
          end

        true ->
          []
      end
    end)
  end

  defp waiting_comments(_page), do: []

  defp unread?(comment),
    do: match?(%{went: nil, reading: nil, read_in: nil, change: nil}, comment)

  defp waiting(comment, does),
    do: %{
      does: does,
      change: comment.change,
      comment: Map.take(comment, [:id, :author, :text, :url])
    }

  defp comment_acts(_page, []), do: []

  defp comment_acts(%{scope: scope, row: row, flow: flow} = page, comments) do
    expect = [expect_stage: row.stage_id]

    for {%{does: does, comment: comment} = waiting, place} <- Enum.with_index(comments, 1) do
      # Several comments have the same button: each has the comment's place in the list.
      at = if match?([_], comments), do: "", else: "#{place}. "

      case does do
        :round ->
          label = at <> WorkItemComponents.rerun_label(flow.stage.name)

          act(
            "comment:" <> comment.id,
            label,
            words(page, Stages.comment_starts(row)),
            fn _given ->
              WorkItems.round_on_comment(scope, row, comment.id, expect)
            end
          )

        {:named, workflow} ->
          ref = ChangeRequestComponents.ref(waiting.change.line.ref, waiting.change.noun)
          label = at <> gettext("Start a run on %{ref}", ref: ref)

          act("comment:" <> comment.id, label, name(page, workflow), fn _given ->
            WorkItems.named_round(scope, row, comment.id, expect)
          end)
      end
    end
  end

  ## Helpers

  # What the page alone offers: its label, and no function that does it.
  defp on_page(label), do: {:on_page, line(label)}

  defp act(id, label, starts, act, uses \\ []) do
    %{
      id: id,
      label: line(label),
      starts: starts && line(starts),
      answers: Keyword.get(uses, :answers, :none),
      comment: Keyword.get(uses, :comment, :none),
      do: act
    }
  end

  # The acts, those numbered whose labels are the same in what a program shows of one.
  defp distinct(acts) do
    shown = &String.slice(&1.label, 0, @shown_label)
    same = acts |> Enum.frequencies_by(shown) |> Map.filter(fn {_label, n} -> n > 1 end)

    {acts, _places} =
      Enum.map_reduce(acts, %{}, fn act, places ->
        label = shown.(act)

        if is_map_key(same, label) do
          place = Map.get(places, label, 0) + 1
          {%{act | label: line("#{place}. #{act.label}")}, Map.put(places, label, place)}
        else
          {act, places}
        end
      end)

    acts
  end

  # The act `id` with a note of the member: one where a note changes neither its label nor
  # what it starts, `read.(noted)`, else two.
  defp noted(id, read, true, act) do
    case {read.(false), read.(true)} do
      {{label, starts}, {label, starts}} ->
        [act(id, label, starts, act, comment: :optional)]

      {{plain, plain_starts}, {noted, noted_starts}} ->
        [
          act(id, plain, plain_starts, act),
          act(id <> "+", noted, noted_starts, act, comment: :required)
        ]
    end
  end

  defp noted(id, read, false, act) do
    {label, starts} = read.(false)
    [act(id, label, starts, act)]
  end

  defp decide_on(%{scope: scope, row: row, flow: flow} = page, action),
    do: within(page, fn -> Workflow.decide(scope, row, flow, action) end)

  # `fun` in the version that a member's act on the page runs in: the trial that alone has
  # the work item's stage, where they may pick it, else the current one.
  defp within(%{flow: %{only_trial: true, version: number}, scope: scope}, fun) do
    case Stages.pick(scope, number) do
      {:ok, version} -> Stages.in_version(version, fun)
      {:error, _reason} -> fun.()
    end
  end

  defp within(_page, fun), do: fun.()

  defp run(page, act, noted),
    do: within(page, fn -> Stages.starts_in(page.row, act, noted) end)

  # What an act starts: the name of the run's stage, or of its workflow where the run is in
  # no stage. The page's dialog also names the machine, which is not where the member's next
  # run is.
  defp starts(page, act, noted), do: words(page, run(page, act, noted))

  defp words(page, {:run, workflow, nil}), do: name(page, workflow)
  defp words(_page, {:run, _workflow, stage}), do: stage
  defp words(_page, :none), do: nil

  # The names of the runs of one Send, nil for none.
  defp listed(starts) do
    case starts |> Enum.filter(& &1) |> Enum.uniq() do
      [] -> nil
      names -> Enum.join(names, ", ")
    end
  end

  defp name(%{names: names}, workflow), do: Stages.workflow_name(names, workflow)

  defp can?(%{scope: scope, row: row}, right), do: Access.can?(scope, right, row)

  defp answer(id, option, note), do: %{"id" => id, "option" => option, "note" => note}

  defp line(text), do: text |> ExternalText.line() |> cut(@max_line)

  # nil for a text with nothing to see.
  defp text(text, max) do
    with shown when is_binary(shown) <- ExternalText.present_lines(text), do: cut(shown, max)
  end

  defp cut(text, max), do: text |> String.codepoints() |> Enum.take(max) |> Enum.join()
end

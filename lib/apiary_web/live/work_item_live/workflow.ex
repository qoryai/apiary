defmodule ApiaryWeb.WorkItemLive.Workflow do
  # The workflow model on the work item page and the board, under the feature
  # `workflow_model`: what the pages read and do through `Apiary.Stages`,
  # `Apiary.Processes` and `Apiary.Artifacts`, and the plain maps the stage parts draw
  # (`ApiaryWeb.WorkItemLive.StageComponents`).
  #
  # **Check again.** `check/3` calls `Apiary.Stages.check_workflows/2`, which reads the
  # harness through its adapter. A test puts the read in the environment
  # (`harness_read`, a function of the scope and the workspace) in place of the adapter.
  #
  # **The work item's topics.** `subscribe/2` subscribes to the stage runner's topic of the
  # work item (`Apiary.Stages.subscribe/1`), where `{:stage_changed, id}` arrives, and to
  # its artifacts' (`Apiary.Artifacts.subscribe/2`), where `{:artifact_pushed, work_item_id,
  # version_id}` arrives.
  #
  # **The runs.** `Apiary.Stages.runs/1` of the current take in, each numbered by its
  # attempt in the take in, not the run's number in its workspace. A run whose `questions`
  # artifact has a version shows as questions: the versions carry the run of the queue, so
  # `runs/2` reads the registered runs' links to it (`runs`). A paused run with no verdict
  # that a run continues shows why it paused and the run that continues it
  # (`Apiary.Dispatches.Pause`, `with_pauses/2`).
  #
  # **The feature.** `on?/1` is whether the reader is shown `workflow_model`. A work item
  # the stage runner has not placed (`Apiary.Stages.status/2` is nil) draws as before the
  # feature.
  #
  # **Who decides.** A gate's Approve and Send with comments, every escalation action and a
  # move back take `gate.approve`, which `Apiary.Access` allows only for the stage's
  # listed approvers where the stage lists them. The page hides a button from everyone
  # else, and checks again with the scope read from the database on every event
  # (`decide/4`).
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Access, Accounts, Artifacts, Features, Findings}
  alias Apiary.{Organisations, Processes, Repo, Stages}
  alias Apiary.WorkItems
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.{DispatchRun, Pause}
  alias Apiary.Runs.{Cancel, Run}
  alias Apiary.Stages.{Approvers, Points}
  alias Apiary.WorkItems.{ExploreView, WorkItem, WorkItemProcess}
  alias ApiaryWeb.{People, PreparationComponents, RunPaths, SourceComponents}
  alias ApiaryWeb.WorkItemLive.{GateChanges, StageComponents, View}

  @states Apiary.Processes.Version.stage_states()
  @checks [:passed, :missing, :not_checked]
  @causes %{
    "round_limit" => :round_limit,
    "escalate" => :escalate,
    "check_failed" => :check_failed,
    "run_stopped" => :run_stopped,
    "return_limit" => :return_limit
  }

  @doc false
  # on?/1 is whether the reader of `scope` is shown the workflow model: the instance has
  # the feature `workflow_model`, and the scope does not hide it.
  @spec on?(Scope.t()) :: boolean
  def on?(scope), do: Features.visible?(scope, :workflow_model)

  ## The work item page

  @doc false
  # subscribe/2 subscribes the calling process to the topics of `row` that tell a change of
  # its stage or a pushed artifact.
  @spec subscribe(Scope.t(), struct) :: :ok | {:error, term}
  def subscribe(scope, row) do
    :ok = Stages.subscribe(row)
    Artifacts.subscribe(scope, row)
  end

  @doc false
  # page/2 is what the work item page draws of `row` under the workflow model: the
  # stages of its process version with the current one marked, the current stage with
  # its state, round and gaps, the runs, the inputs, the outputs at the gate, the
  # escalation, the artifacts' approval marks, but those of a withdrawn name
  # (`Apiary.Artifacts.withdrawn?/1`), and what the reader may do; nil for a work item the
  # stage runner has not placed. With `proposal: true`, the work item waits at Explore's
  # Confirm gate and the page reads the track the runs proposed (`proposed`); with none,
  # `proposed` is nil and no verdict is read. `seen` is when the reader last saw the gate
  # asking (`Apiary.Stages.gate_mark/2`), nil for never.
  @spec page(Scope.t(), struct, keyword) :: map | nil
  def page(scope, row, opts \\ []) do
    case Stages.status(row, scope) do
      nil -> nil
      status -> page(scope, row, beside(status, row, scope), opts)
    end
  end

  # The status of a stage that a stopped process beside it holds
  # (`Apiary.Stages.beside_stopped/1`): the page draws that stop (`beside_escalation/3`) in
  # place of what the stage asks, its gate, its question or its inputs, with one button, which
  # runs that process again. The row keeps its state, `held_state`, and once the process
  # passed or its cause is gone, what the stage asks is back.
  #
  # While a run of a process beside the stage works in place of either stop
  # (`Apiary.Stages.works_beside/1`), the page asks for no decision: it draws the stage as
  # one whose run, `works`, is queued or runs.
  defp beside(status, row, scope) do
    case Map.values(Stages.works_beside([row.id])) do
      [run] ->
        Map.merge(status, %{
          state: :running,
          held_state: status.state,
          works: run,
          removed: false,
          gaps: nil,
          gate: %{status.gate | approvable?: false},
          escalation: nil
        })

      [] ->
        beside_paused(status, row, scope)
    end
  end

  @doc false
  # stop_waits?/1 is whether the page of a live work item shows a stop of the stage or of a
  # process beside it, or a run in place of one (`works`), while a run has not started
  # (`waits`): that run may come to hide the stop, or hide it no more.
  @spec stop_waits?(map | nil) :: boolean
  def stop_waits?(%{ended: ended, waits: waits}), do: waits and not ended
  def stop_waits?(nil), do: false

  @doc false
  # stop_changed?/2 is whether the run in place of a stop is another now than on the page,
  # or came or went.
  @spec stop_changed?(map, struct) :: boolean
  def stop_changed?(%{works: works}, row) do
    now = Stages.works_beside([row.id])[row.id]
    (now && {now.id, now.state}) != (works && {works.id, works.state})
  end

  # A claimed run counts too: a lease that lapses and a pool that gives the run back put it
  # in the queue again, and tell no page of the work item.
  defp waits?(%{id: id}) do
    Repo.exists?(
      from r in DispatchRun, where: r.work_item_id == ^id and r.state in [:waiting, :claimed]
    )
  end

  defp beside_paused(%{removed: true} = status, _row, _scope), do: status

  defp beside_paused(status, row, scope) do
    work_item = Stages.at_row(Repo.get(WorkItem, row.id))

    case Stages.beside_stopped(work_item) do
      %{row: beside} ->
        Map.merge(status, %{
          state: :escalated,
          held_state: status.state,
          gaps: nil,
          gate: %{status.gate | approvable?: false},
          escalation: Stages.beside_escalation(work_item, beside, scope)
        })

      nil ->
        status
    end
  end

  @doc false
  # start/2 is what the work item page draws of `row` while it is in no stage at the start
  # of its take in (`Apiary.Stages.start_run/3`): a live work item taken in from a change
  # request by a start run, in no stage; nil for any other. It has the stages of the
  # version it is in (`Apiary.Processes.version_for/1`), none of them reached (`stages`,
  # as `page/2` has them), what the Executions tab reads (`document`, and no current
  # `stage`, runs or skips), the start run's `workflow` and the `name` the page shows for
  # it (`Apiary.Stages.workflow_name/2`), and, once that run ended with no stage picked,
  # why (`points`, `Apiary.Stages.start_points/1`) and the stages the reader may start the
  # work at (`picks`, `%{id:, name:}`, `Apiary.Stages.start_stages/1`; [] for a reader who
  # may not take a work item in), and the id of the `first` of them in the process
  # (`Apiary.Stages.first_start_stage/1`).
  @spec start(Scope.t(), struct) :: map | nil
  def start(scope, %WorkItem{source_change_request_id: source, stage_id: nil} = row)
      when is_binary(source) do
    if row.state == :exploring and Stages.taken_in_by_start_run?(row), do: started(scope, row)
  end

  def start(_scope, _row), do: nil

  defp started(scope, row) do
    version = Processes.version_for(row)
    document = version.document
    all = Enum.map(document_stages(document), &stage_map/1)
    points = Stages.start_points(row)
    workflow = start_workflow(row)

    picks =
      if points && Access.can?(scope, :"work_item.take_in", scope.workspace),
        do: for(id <- Stages.start_stages(version), do: Enum.find(all, &(&1.id == id))),
        else: []

    %{
      stages: track(all, nil, nil),
      state: nil,
      ended: false,
      document: document,
      stage: %{id: nil},
      all_runs: [],
      skips: [],
      held_read: %{},
      track: nil,
      workflow: workflow,
      name: workflow && Stages.workflow_name(workflow_names(scope), workflow),
      points: points,
      picks: picks,
      first: Stages.first_start_stage(version)
    }
  end

  defp start_of(row) do
    case Map.get(row, :start_stage_id) do
      nil -> nil
      id -> %{stage_id: id, reason: Map.get(row, :start_reason)}
    end
  end

  # The workflow of the take in's start run, nil for none.
  defp start_workflow(row) do
    Repo.one(
      from r in DispatchRun,
        where: r.work_item_id == ^row.id and r.take_in == ^row.take_in,
        where: is_nil(r.stage_id) and not is_nil(r.list_entry_id),
        order_by: [desc: r.attempt],
        limit: 1,
        select: r.workflow
    )
  end

  defp page(scope, row, status, opts) do
    version = Processes.version_for(row)
    artifacts = Artifacts.list(row)
    index = Stages.artifact_index(row, artifacts)
    all_runs = Stages.runs(row)
    names = workflow_names(scope)
    runs = runs(row, all_runs, index, names)
    document = get(version, :document) || %{}
    all = Enum.map(document_stages(document), &stage_map/1)
    current_id = id_of(get(status, :stage))
    at = Enum.find_index(all, &(&1.id == current_id))
    state = state(get(status, :state))
    outputs = Enum.map(get(status, :outputs) || [], &output/1)

    stage =
      Enum.find(
        all,
        stage_map(%{id: current_id, name: name_of(get(status, :stage))}),
        &(&1.id == current_id)
      )

    explore_id = Stages.explore_stage_id(row)
    runs = scope |> with_paths(runs, current_id, explore_id) |> with_pauses(scope)
    records = Stages.skip_records(row)
    gate_kind = get(get(status, :gate) || %{}, :kind)

    at_explore = stage.id == explore_id
    can_decide = Access.can?(scope, :"gate.approve", row)

    on_answers =
      if state == :waiting_answers and can_decide and Access.can?(scope, :"work_item.answer", row),
        do: Stages.on_answers(row)

    unfixed =
      if on_answers,
        do: Findings.unfixed(row, [current_id]),
        else: get(get(status, :gate) || %{}, :unfixed) || []

    # Explore's proposal waits, or would with the questions answered.
    proposal? = at_explore and (opts[:proposal] == true or on_answers != nil)

    track_offers =
      if state == :at_gate or proposal?,
        do: Stages.track_offers(row, version),
        else: %{offered: [], skipped: []}

    offers = track_offers.offered

    proposal =
      if offers != [] and proposal?,
        do: Stages.proposed_track_with_reason(row, artifacts)

    # The state is the taken-in process's, so a run of another process is none of its runs.
    taken_in? = &is_nil(&1.work_item_process_id)
    works = get(status, :works)

    queued =
      if works,
        do: works.state != :handed_over,
        else: state == :running and match?(%{shows: :queued}, Enum.find(runs, taken_in?))

    waiting =
      if works,
        do: [%{status: works.state, dispatch_run_id: works.id}],
        else: Enum.filter(all_runs, taken_in?)

    starts = if(queued, do: waiting_starts(scope, waiting))

    # A question of a run of a process that starts besides at take in, alone, and a pause
    # offer Run another round and Close.
    asks = get(status, :escalation) || %{}
    again_alone? = get(asks, :side_workflow) == true or get(asks, :paused) == true
    offers? = not (state == :escalated and again_alone?)
    # The escalation's accept and switches as a member's act reads them.
    act = act_version(scope, status)
    {card, card_version, acts} = card_status(scope, row, status, version, act)
    switch = if offers?, do: switch_tracks(row, state, card_version), else: []
    # The work item waits in a stage that the process has no more: a member moves it to
    # any stage.
    removed = get(status, :removed) == true

    earlier =
      cond do
        not offers? -> []
        removed -> all
        true -> Enum.take(all, at || 0)
      end

    changes = changes(scope, row, artifacts)
    accept_needs = List.wrap(get(card, :accept_needs))

    %{
      version: get(get(status, :version), :number) || get(version, :number),
      version_id: get(version, :id),
      stages: all |> track(at, state) |> not_run(records.stage_skips),
      # The process version's document, for the words of an entry's condition.
      document: document,
      # The track the work item is on, `%{id:, name:}`, nil for none.
      track: current_track(records.track, document),
      # The tracks the stage's gate offers, each `%{id:, name:, description:, hint:}`, with
      # the one its runs proposed (`proposed`, an id, nil for none).
      offers: offers,
      # The tracks the gate offers that skip a stage the work item already went through in
      # its take in, each `%{id:, name:, stage:}`, which the picker leaves out.
      skipped_offers: track_offers.skipped,
      proposed: proposal && proposal.id,
      # Why the runs proposed it (`track.reason` of the verdict), nil for none.
      proposed_reason: proposal && proposal.reason,
      stage: stage,
      state: state,
      # The state of the stage while a stopped process beside it holds it, or a run of a
      # process beside it works in place of a stop, nil otherwise.
      held_state: get(status, :held_state),
      # The run that works in place of a stop (`Apiary.Stages.works_beside/1`), nil for
      # none.
      works: works,
      # Whether the page shows a stop, or a run in place of one, and a run of the work item
      # waits in the queue or is claimed.
      waits: (state == :escalated or get(status, :held_state) != nil) and waits?(row),
      removed: removed,
      # Only the trial it is in has its stage (`Apiary.Stages.status/3`).
      only_trial: get(status, :only_trial) == true,
      # The stage runs, and its newest run, or the one that works in place of a stop, still
      # waits for a machine.
      queued: queued,
      # While it waits, its newest run's wait on its model keys
      # (`Apiary.Runs.Waiting.starts_all/3`), nil for none.
      starts: starts,
      # Those words, the line that asks for variables with the target's name a link to its
      # Variables tab (`ApiaryWeb.PreparationComponents.starts_words/3`).
      starts_words: starts_words(starts, scope),
      round: get(status, :round),
      rounds: shown_rounds(get(status, :round), get(status, :rounds)),
      # Whether the work item is in a loop, whose limit `rounds` is.
      loop: get(status, :loop) == true,
      gaps: lines(get(status, :gaps)),
      runs: runs,
      # Every run of the work item's stages, in every take in, as `Apiary.Stages.runs/1`
      # has them, newest first: the Executions tab reads them, not reading them again.
      all_runs: all_runs,
      # What the page read that `Apiary.Stages.held_entries/3` takes, so the Executions
      # tab does not read it again: the artifacts, and the status's approvals and the
      # stage's condition facts.
      held_read: Map.put(get(status, :read) || %{}, :artifacts, artifacts),
      # The workflow entries the runner passed over in the take in (`Apiary.Stages.skips/1`).
      skips: records.skips,
      # The stages the runner passed over whole in the take in (`Apiary.Stages.stage_skips/1`).
      stage_skips: records.stage_skips,
      # An accept with no note, and a request for changes with none, whose comments the
      # tab lists, are not shown; a move with no note still shows as Moved.
      # Once the last stage is done no run follows, so an accept, which stays in the
      # run's notes for the whole take in, is not listed.
      notes:
        for(
          n <- Stages.notes(row),
          not silent?(n),
          not (accept?(n) and last_done?(state, at, all)),
          do: note(n, all)
        ),
      inputs: Enum.map(get(status, :inputs) || [], &input/1),
      outputs: outputs,
      escalation:
        scope
        |> escalation(
          get(status, :escalation),
          runs,
          Enum.map(get(card, :outputs) || [], &output/1),
          accept_needs,
          %{
            switch: switch,
            earlier: earlier,
            start: fn -> card_start(row, act) end,
            again: fn noted -> card_again(row, act, again_act(status), noted) end,
            names: names,
            acts: acts and get(card, :accept_joins) != true,
            can_decide: can_decide,
            approver_line: approver_line(scope, stage, get(status, :escalation), can_decide)
          }
        ),
      approvers: approvers(stage),
      # The gate's approvers from `Apiary.Stages.status/2`: `:members`, or account ids.
      gate_approvers: get(get(status, :gate) || %{}, :approvers) || :members,
      gate_kind: gate_kind,
      approvable: get(get(status, :gate) || %{}, :approvable?) == true,
      # While the stage waits for answers, those with which this reader may approve it at
      # once (`Apiary.Stages.on_answers/1`), the option's title by question id; else nil.
      on_answers: on_answers,
      # Who passes the gate, `:person` but where its change requests do
      # (`Apiary.Stages.AcceptedGate.read/3`), and those that count there, by place.
      passes: get(get(status, :gate) || %{}, :passes) || :person,
      gate_changes: get(get(status, :gate) || %{}, :change_requests) || [],
      # Where the card asks for an approval (`asks_approval?/1`), the stage's findings left
      # unfixed (`unfixed/3`).
      unfixed: unfixed(scope, unfixed, Map.new([stage | earlier], &{&1.id, &1.name})),
      # Each version that a person's change made and no person's approval lists yet, by
      # its public id (`changes/3`).
      changes: changes,
      # At a gate, what holds it while a run goes on (`Apiary.Stages.gate_hold/1`), with its
      # workflow by its name, nil for none.
      hold: if(state == :at_gate, do: named_hold(Stages.gate_hold(row), names)),
      # Where the card asks for an approval (`asks_approval?/1`), what runs changed since the
      # reader last saw it asking, the option `seen` (`Apiary.Stages.gate_mark/2`), else since
      # a person last approved a stage (`GateChanges.since/3`), nil for none.
      changed_since:
        if(state == :at_gate or on_answers != nil,
          do:
            row
            |> Stages.changes_since(artifacts, opts[:seen], version)
            |> GateChanges.since(all, scope.user.id)
        ),
      # Who decides at the gate, for a reader who may not, where a version is changed
      # (`gate_approver_line/6`); nil otherwise.
      gate_approver_line: gate_approver_line(scope, stage, state, gate_kind, can_decide, changes),
      index: for(artifact <- index, not Artifacts.withdrawn?(artifact), do: indexed(artifact)),
      # The newest version of each delivered type, with its `type`; the work item page fills
      # `lines` from their documents (`Apiary.OutputVersions.gate_line/3`), which it reads once
      # per version.
      delivered: delivered(version, index),
      lines: [],
      # On a stage with a `verification` output, what to look at before an approval, which the
      # work item page fills.
      look_at: [],
      earlier: earlier,
      # The tracks an escalation offers a switch to (`Apiary.Stages.switch_tracks/1`), each
      # with its `id`, `name` and `gate`; with any, the card shows no
      # Accept as it is.
      switch: switch,
      missing_workflows: List.wrap(get(status, :waiting_workflow)),
      missing_outputs: List.wrap(get(status, :missing_outputs)),
      # The missing required outputs that Accept as it is requires, in the version a
      # member's act runs in (`card_status/5`).
      accept_needs: accept_needs,
      confirm_gate: false,
      explore: false,
      at_explore: at_explore,
      explore_id: explore_id,
      tabs: [],
      ended: false,
      can_decide: can_decide,
      # The stage the take in started at, and the one line of why that the run that picked
      # it gave (`start_stage_id`, `start_reason`), nil for a take in that started at the
      # first stage.
      start: start_of(row),
      # The name each workflow the workspace's harness lists gives, by id
      # (`Apiary.Stages.workflow_names/1`).
      workflow_names: names
    }
  end

  @doc false
  # sent_back/4 is why `stage` runs again after a later stage, or another process beside the
  # stage, returned the work item `row` to it (`Apiary.Stages.sent_back/1`), for its tab:
  # `stage`, the name of the stage that did, or of each, and `reasons`. nil where it does not
  # run, for no such return, and once a member's comments started a run of it after the
  # return: `runs`, the tab's.
  @spec sent_back(map | nil, map | nil, struct, [map]) ::
          %{stage: String.t(), reasons: [map]} | nil
  def sent_back(%{state: :running, held_state: nil, stage: %{id: id}}, %{id: id}, row, runs) do
    with %{from: from, reasons: reasons, attempt: attempt} <- Stages.sent_back(row),
         false <-
           Enum.any?(runs, &(&1[:sent] == true and is_nil(&1[:process]) and &1.attempt > attempt)),
         version = Processes.version_for(row),
         [_ | _] = names <-
           for(id <- from, %{"name" => name} <- [Processes.stage(version, id)], do: name) do
      %{stage: SourceComponents.joined(names, :and), reasons: reasons}
    else
      _none -> nil
    end
  end

  def sent_back(_flow, _stage, _row, _runs), do: nil

  @doc false
  # sent_to/3 is the stage, `%{id:, name:}`, that the newest run of `stage` returned the
  # work item `row` to, until a run of `stage` is queued after that; nil for none.
  @spec sent_to(map | nil, map | nil, struct) :: map | nil
  def sent_to(%{all_runs: _runs} = flow, %{id: id}, row) do
    runs = for run <- take_in_runs(flow, row), run.stage_id == id, do: run

    with %{returned: %{to: to, at: at}} when to != id <- Enum.find(runs, & &1.returned),
         false <- Enum.any?(runs, &DateTime.after?(&1.queued_at, at)) do
      Enum.find(flow.stages, &(&1.id == to))
    else
      _none -> nil
    end
  end

  def sent_to(_flow, _stage, _row), do: nil

  defp take_in_runs(flow, row), do: Enum.filter(flow.all_runs, &(&1.take_in == row.take_in))

  @doc false
  # asks_approval?/1 is whether the current stage's card shows this reader what an approval
  # covers: at the stage's gate, and while it waits for answers with which the reader may
  # approve it (`on_answers`), whether they gave them yet or not.
  @spec asks_approval?(map | nil) :: boolean
  def asks_approval?(%{state: :at_gate}), do: true
  def asks_approval?(%{on_answers: %{}}), do: true
  def asks_approval?(_flow), do: false

  @doc false
  # unfixed/3 is each of `findings` (`Apiary.Findings.unfixed/2`) as the page shows it:
  # `%{severity:, point:, accepted:}`, `accepted` `%{stage:, member:, at:}` with the name
  # of the stage it was accepted in from `names` (by id) and the person as the page shows
  # one, Former member for one whose account is gone; nil for an open finding.
  @spec unfixed(Scope.t(), [map], %{String.t() => String.t()}) :: [map]
  def unfixed(scope, findings, names) do
    people = View.people(scope, for(%{accepted: %{by: id}} <- findings, uniq: true, do: id))

    for finding <- findings do
      accepted =
        with %{by: by, at: at, stage_id: stage_id} <- finding.accepted,
             do: %{stage: names[stage_id], member: View.person(people, by).name, at: at}

      %{severity: finding.severity, point: finding.point, accepted: accepted}
    end
  end

  # The names of the workflows of the scope's workspace (`Apiary.Stages.workflow_names/1`).
  defp workflow_names(%Scope{workspace: %Apiary.Organisations.Workspace{} = workspace}),
    do: Apiary.Stages.workflow_names(workspace)

  defp workflow_names(_scope), do: %{}

  defp named_hold(%{workflow: workflow} = hold, names) when is_binary(workflow),
    do: %{hold | workflow: Stages.workflow_name(names, workflow)}

  defp named_hold(hold, _names), do: hold

  # The entry an accept starts, as `Apiary.Stages.status/2` gives it: the entry's name in
  # the process, else its workflow's id, which reads as the workflow's name.
  defp named(nil, _names), do: nil
  defp named(entry, names), do: Apiary.Stages.workflow_name(names, entry)

  # Who decides the escalation of `stage`, for a reader who may not
  # (`ApiaryWeb.WorkItemLive.StageComponents.approver_line/3`): the sentence that takes the
  # place of the action in the points (`worded/2`), in any state that keeps the
  # escalation, such as waiting for answers. nil with no escalation or for a reader who
  # may decide.
  defp approver_line(_scope, _stage, nil, _can_decide), do: nil

  defp approver_line(scope, stage, _escalation, false), do: who_decides(scope, stage)

  defp approver_line(_scope, _stage, _escalation, true), do: nil

  # Who decides at the gate of `stage` (`StageComponents.approver_line/3`), for a reader
  # who may not, at a gate that takes a decision, while a version is changed: the line
  # takes the place of the line of what to do above a changed version's acceptance
  # criteria. nil otherwise.
  defp gate_approver_line(scope, stage, :at_gate, gate_kind, false, changes)
       when gate_kind != "none" and changes != %{},
       do: who_decides(scope, stage)

  defp gate_approver_line(_scope, _stage, _state, _gate_kind, _can_decide, _changes), do: nil

  @doc false
  # who_decides/2 is the sentence of who decides on `stage`. It reads the members only for a
  # stage that lists approvers.
  @spec who_decides(Scope.t(), map) :: String.t()
  def who_decides(scope, stage) do
    approvers = approvers(stage)

    members =
      case approvers do
        {:listed, [_ | _]} -> Organisations.list_workspace_members(scope)
        _members_or_none -> []
      end

    StageComponents.approver_line(stage.name, approvers, members)
  end

  # The versions of `artifacts` that a person's change made and no person's approval
  # lists yet (`Apiary.Stages.unapproved_changes/2`), each with `of`, the kind of note
  # that asked for it (`ApiaryWeb.WorkItemLive.GateChanges.of/1`), and `whose`, who asked
  # for it, for the reader of `scope`, as the type `whose` of
  # `ApiaryWeb.WorkItemLive.GateChanges` has it: `:you` where the reader wrote the note,
  # else `{:name, name}`, the writer's short name, or `:member` where the writer's account
  # is gone.
  defp changes(scope, row, artifacts) do
    case Stages.unapproved_changes(row, artifacts) do
      changes when changes == %{} ->
        %{}

      changes ->
        reader = scope.user.id

        names =
          for user <- Accounts.list_users_by_id(Enum.map(Map.values(changes), & &1.by)),
              user.id != reader,
              is_nil(user.deleted_at),
              into: %{},
              do: {user.id, People.short(People.email(user))}

        Map.new(changes, fn {id, change} ->
          whose =
            cond do
              change.by == reader -> :you
              is_binary(names[change.by]) -> {:name, names[change.by]}
              true -> :member
            end

          {id, Map.merge(change, %{whose: whose, of: GateChanges.of(change.version.decision_id)})}
        end)
    end
  end

  # The tracks an escalation offers a switch to, in the version `card_status/5` gives
  # (nil for the page's).
  defp switch_tracks(row, :escalated, nil), do: Stages.switch_tracks(row)

  defp switch_tracks(row, :escalated, version),
    do: Stages.in_version(version, fn -> Stages.switch_tracks(row) end)

  defp switch_tracks(_row, _state, _version), do: []

  # The version a member's act on the page runs in unless the member picks another in the
  # spend dialog, as `ApiaryWeb.WorkItemLive.Show` picks it: the trial that alone has the
  # work item's stage, where the reader may pick it (`Apiary.Stages.pick/2`), else
  # `:current`.
  defp act_version(scope, status) do
    with true <- get(status, :only_trial) == true,
         {:ok, trial} <- Stages.pick(scope, get(get(status, :version), :number)) do
      trial
    else
      _current -> :current
    end
  end

  # `{status, version, acts}`: the stage's status for the escalation's accept and
  # switches, the version to read them in, and whether the act can accept. Where a
  # member's act runs in the version the page reads (`version`), the page's `status`, nil
  # and true. Where the page reads a trial and the act runs in the current version
  # (`act`), the status read again in that version, `:current` and true; where that
  # version has not the work item's stage, the act is refused there, so the page's
  # status, `:current`, which offers no switch, and false.
  defp card_status(scope, row, status, version, :current) do
    if get(version, :status) == :trial do
      current = Stages.in_version(:current, fn -> Processes.version_for(row) end)

      case Processes.stage(current, get(row, :stage_id)) do
        nil ->
          {status, :current, false}

        _stage ->
          read = Stages.in_version(:current, fn -> Stages.status(row, scope) end)
          {read || status, :current, true}
      end
    else
      {status, nil, true}
    end
  end

  defp card_status(_scope, _row, status, _version, _trial), do: {status, nil, true}

  # The track the work item is on, with the name the process version declares, else the id.
  defp current_track(nil, _document), do: nil

  defp current_track(id, document),
    do: %{id: id, name: ApiaryWeb.StagesLive.Words.track_name(document, id)}

  # The stages the runner passed over whole in the take in, each with `not_run` true.
  defp not_run(stages, stage_skips) do
    passed_over = MapSet.new(stage_skips, & &1.stage_id)

    for stage <- stages,
        do: Map.put(stage, :not_run, stage.at != :now and MapSet.member?(passed_over, stage.id))
  end

  @doc false
  # picked/2 is the track the gate's picker has selected for `page`, a map of `page/2`, with
  # `draft`, the id the reader chose, nil for none: the draft where the gate offers it, else
  # the track its runs proposed, else the track the work item is on, else the gate's first
  # track, as `Apiary.Stages.approve/4` records it; nil where the gate offers none.
  @spec picked(map, String.t() | nil) :: String.t() | nil
  def picked(%{offers: offers} = page, draft) do
    ids = Enum.map(offers, & &1.id)
    current = page.track && page.track.id

    cond do
      draft in ids -> draft
      page.proposed in ids -> page.proposed
      current in ids -> current
      true -> List.first(ids)
    end
  end

  # The round limit as the card counts it: Run <stage> again at the limit runs one
  # round more, which is then the last before the stage escalates again, so the count is
  # never under the round.
  defp shown_rounds(round, rounds) when is_integer(round) and is_integer(rounds),
    do: max(round, rounds)

  defp shown_rounds(_round, rounds), do: rounds

  # The stages of the version, each with whether it is done, the current one or to come.
  defp track(all, nil, _state), do: Enum.map(all, &Map.put(&1, :at, :todo))

  defp track(all, at, state) do
    for {stage, i} <- Enum.with_index(all) do
      at =
        cond do
          i < at or (i == at and state == :done) -> :done
          i == at -> :now
          true -> :todo
        end

      Map.put(stage, :at, at)
    end
  end

  defp stage_map(stage) do
    %{
      id: get(stage, :id),
      name: get(stage, :name),
      gate: get(stage, :gate) || %{},
      sequence: get(stage, :sequence) || [],
      outputs: for(output <- get(stage, :outputs) || [], do: get(output, :type))
    }
  end

  defp state(state) when state in @states, do: state

  defp state(state) when is_binary(state),
    do: Enum.find(@states, :running, &(Atom.to_string(&1) == state))

  defp state(_state), do: :running

  # The runs of the work item's current take in, newest first, each numbered by its attempt
  # in the take in, as the step card and Details count it, with its workflow, its round,
  # and what it gave: its verdict, its questions, or, with neither, its state; and whether
  # a member cancelled its run and the run has not ended (`cancelling`).
  defp runs(row, all, index, names) do
    take_in = current_take_in(row, all)
    runs = Enum.filter(all, &(&1.take_in == take_in))
    asked = asked(runs, index)

    for run <- runs do
      %{
        id: run.id,
        number: run.attempt,
        attempt: run.attempt,
        run_number: nil,
        stage_id: run.stage_id,
        path: nil,
        workflow: run.workflow,
        workflow_name: run.workflow && Apiary.Stages.workflow_name(names, run.workflow),
        round: run.round,
        shows: shows(run, asked),
        stage_session: run.stage_session,
        work_item_process_id: run.work_item_process_id,
        paused: nil,
        paused_path: nil,
        cancelling: false,
        run_state: nil
      }
    end
    |> with_cancelling()
  end

  # Each registered run that a member cancelled and that has not ended is cancelling
  # (`Apiary.Runs.Cancel.cancelling?/1`), with its stored state (`run_state`): the fields
  # the rule reads, in one query.
  defp with_cancelling(runs) do
    ids = for %{id: id} when is_binary(id) <- runs, do: id

    cancelling =
      if ids == [] do
        %{}
      else
        Repo.all(
          from r in Run.registered(),
            where: r.public_id in ^ids and not is_nil(r.cancel_requested_at),
            select:
              {r.public_id,
               %{
                 state: r.state,
                 cancel_requested_at: r.cancel_requested_at,
                 exit_state: r.exit_state,
                 exited_at: r.exited_at,
                 silenced_at: r.silenced_at,
                 backstop_at: r.backstop_at,
                 attached_at: r.attached_at,
                 attach_by: r.attach_by,
                 events_pruned_at: r.events_pruned_at
               }}
        )
        |> Enum.filter(fn {_id, run} -> Cancel.cancelling?(run) end)
        |> Map.new(fn {id, run} -> {id, String.to_existing_atom(run.state)} end)
      end

    for run <- runs do
      case cancelling[run.id] do
        nil -> run
        state -> %{run | cancelling: true, run_state: state}
      end
    end
  end

  # While the work item is at Explore, each of Explore's runs has the path of its page, by
  # the rule of the Explore tab's run links (`ApiaryWeb.RunPaths.run_path/2`). At a later
  # stage, and for a later stage's run, the path stays nil.
  defp with_paths(scope, runs, explore_id, explore_id) do
    ids = for %{id: id, stage_id: ^explore_id} when is_binary(id) <- runs, do: id

    rows =
      Repo.all(
        from r in Run.registered(),
          where: r.public_id in ^ids,
          select: {r.public_id, %{number: r.number, workspace_id: r.workspace_id}}
      )
      |> Map.new()

    ctx = %{
      scope: scope,
      readable: RunPaths.readable(scope, Enum.map(Map.values(rows), & &1.workspace_id))
    }

    for run <- runs do
      row = rows[run.id]
      %{run | path: RunPaths.run_path(ctx, row), run_number: row && row.number}
    end
  end

  defp with_paths(_scope, runs, _stage_id, _explore_id), do: runs

  # Each paused run that shows no verdict, with why it paused and the path of the run
  # that continues it, where the reader may read that run's workspace.
  defp with_pauses(runs, scope) do
    pauses = Pause.of_public_ids(for %{id: id} when is_binary(id) <- runs, do: id)

    ctx = %{
      scope: scope,
      readable: RunPaths.readable(scope, Enum.map(Map.values(pauses), & &1.workspace_id))
    }

    for run <- runs do
      case pauses[run.id] do
        %{} = pause when run.shows == :no_verdict ->
          %{run | shows: :paused, paused: pause, paused_path: RunPaths.run_path(ctx, pause)}

        _other ->
          run
      end
    end
  end

  # The wait on its model keys of the newest run that waits: a work item has one at most.
  defp starts_words({:variables, _target, _names} = starts, %Scope{} = scope),
    do: PreparationComponents.starts_words(starts, scope.organisation, scope.workspace)

  defp starts_words(starts, _scope), do: PreparationComponents.starts_words(starts, nil)

  defp waiting_starts(scope, all_runs) do
    case Enum.find(all_runs, &(&1.status == :waiting)) do
      %{dispatch_run_id: id} ->
        [id] |> Apiary.Runs.Waiting.starts_all(DateTime.utc_now(), scope.user) |> Map.get(id)

      nil ->
        nil
    end
  end

  # The work item's take in, else the take in of its newest run.
  defp current_take_in(%{take_in: take_in}, _runs) when is_integer(take_in), do: take_in
  defp current_take_in(_row, [run | _runs]), do: run.take_in
  defp current_take_in(_row, []), do: nil

  # The registered runs (`rn_…`) whose run of the queue has a `questions` version.
  defp asked(runs, index) do
    queued =
      for %{type: "questions"} = artifact <- index,
          version <- Map.get(artifact, :versions, []),
          is_binary(version[:run_id]),
          do: version.run_id

    registered(runs, queued)
  end

  # The public ids (`rn_…`) of `runs` whose run of the queue is one of `queued`.
  defp registered(runs, queued) do
    ids = for %{id: id} when is_binary(id) <- runs, do: id

    if queued == [] or ids == [] do
      MapSet.new()
    else
      Repo.all(
        from r in Run.registered(),
          where: r.public_id in ^ids and r.dispatch_run_id in ^Enum.uniq(queued),
          select: r.public_id
      )
      |> MapSet.new()
    end
  end

  # What a run shows: its verdict, queued or running, its questions; a run an undo of its
  # take in ended, undone; a run that stopped on a fault in Qory, paused
  # (`Apiary.Stages.StopCause.paused?/1`), with no pause record (`paused` nil); an ended
  # run with neither ended without a verdict. The page does not tell a run that ended with
  # a result from one that stopped otherwise.
  defp shows(%{verdict: verdict}, _asked) when verdict in [:passed, :failed], do: verdict
  defp shows(%{status: :ended, end_cause: :undone}, _asked), do: :undone
  defp shows(%{status: status}, _asked) when status in [:waiting, :claimed], do: :queued

  defp shows(%{status: :handed_over}, _asked), do: :running
  defp shows(%{paused: true}, _asked), do: :paused

  defp shows(%{id: id}, asked) when is_binary(id) do
    if MapSet.member?(asked, id), do: :questions, else: :no_verdict
  end

  defp shows(_run, _asked), do: :no_verdict

  # The set-up step Harness, where an escalation's fix is on it (`set_up_step: :harness`).
  defp harness_path(%Scope{organisation: organisation, workspace: workspace}, :harness),
    do: ~p"/#{organisation}/#{workspace}/set-up/harness"

  defp harness_path(_scope, _step), do: nil

  # The run an escalation came from, as the run list numbers it: the run whose page has
  # the failed build's log (`build_run`, `rn_…`), else the run that stopped or escalated,
  # by the registered run of its run of the queue.
  defp escalated_run(escalation, runs) do
    queued = get(get(escalation, :run), :id)

    id =
      get(escalation, :build_run) ||
        (queued &&
           Repo.one(
             from r in Run.registered(),
               where: r.dispatch_run_id == ^queued,
               select: r.public_id,
               limit: 1
           ))

    Enum.find(runs, &(is_binary(id) and &1.id == id))
  end

  # An escalation a member accepted with no note, or a request for changes with no text:
  # the run reads it, the page lists nothing.
  defp silent?(%{kind: :escalation, resolution: :accept, note: note}), do: not is_binary(note)
  defp silent?(%{kind: :request_changes, note: note}), do: note in [nil, ""]
  defp silent?(_note), do: false

  defp accept?(note), do: match?(%{kind: :escalation, resolution: :accept}, note)

  # Whether the work item's last stage is done: no stage is left to run.
  defp last_done?(:done, at, all) when is_integer(at), do: at == length(all) - 1
  defp last_done?(_state, _at, _all), do: false

  # A note the next run reads, with the name of its stage in the version.
  defp note(note, stages) do
    %{
      kind: note.kind,
      comment: Map.get(note, :comment) == true,
      stage: Enum.find_value(stages, &(&1.id == note.stage_id && &1.name)),
      text: note.note
    }
  end

  defp input(input) do
    %{
      type: get(input, :type),
      required: get(input, :required) == true,
      version: number_of(get(input, :version)),
      version_id: id_of(get(input, :version))
    }
  end

  defp output(output) do
    check = get(output, :check)

    %{
      type: get(output, :type),
      required: get(output, :required) == true,
      version: number_of(get(output, :version)),
      version_id: id_of(get(output, :version)),
      names: for(named <- get(output, :names) || [], do: named_output(named)),
      check: if(check in @checks, do: check, else: :missing)
    }
  end

  # The work item's newest version of each delivered type of the process version's harness
  # record (`Processes.delivered_entries/1`), in any artifact of the type, as the artifact
  # index has it (`id`, its public id; `files`), in the order of the record. A withdrawn
  # name and a version a cancelled run wrote count for none.
  defp delivered(version, index) do
    for %{"name" => type} <- Processes.delivered_entries(Processes.harness_template(version)),
        %{} = newest <- [newest_of(index, type)],
        do: Map.put(newest, :type, type)
  end

  defp newest_of(index, type) do
    index
    |> Enum.filter(&(&1.type == type and not Artifacts.withdrawn?(&1)))
    |> Enum.map(&Artifacts.newest_counted/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.number}, fn -> nil end)
  end

  # The newest version of one name of an output type (`Apiary.Stages.status/2`).
  defp named_output(named),
    do: %{name: get(named, :name), version: get(named, :number), version_id: get(named, :id)}

  defp escalation(_scope, nil, _runs, _outputs, _missing, _controls), do: nil

  # `outputs` and `missing` are the stage's outputs and the missing required output types
  # that Accept as it is requires (`outputs` and `accept_needs` of `Apiary.Stages.status/2`,
  # in the version of `card_status/5`: the missing ones where the accept takes the stage
  # to its gate): with any missing, the stage has no result to accept. `accept` is
  # whether the card shows Accept as it is (`accept?/2`, and `acts` of `controls`, false
  # where the act cannot accept, `card_status/5`, or would start an entry that only runs
  # after another in one run, `accept_joins` of `Apiary.Stages.status/2`). `controls` has
  # `switch` and `earlier`, the page's tracks to switch to and earlier stages, `start`, a function that
  # reads what an accept starts (`card_start/2`), `again`, a function that reads what Run
  # another round starts (`card_again/3`), `names`, the workflows' names
  # (`workflow_names/1`), `acts`, `can_decide` and `approver_line` (`approver_line/4`); the
  # points' words follow the controls the card shows (`points/2`). `start` is that entry's
  # name where the card shows the accept button, and the button then reads it in place of
  # Accept as it is (`StageComponents.accept_label/1`); nil elsewhere.
  defp escalation(scope, escalation, runs, outputs, missing, controls) do
    %{switch: switch} = controls
    cause = get(escalation, :cause)
    cause = if is_atom(cause) and not is_nil(cause), do: Atom.to_string(cause), else: cause
    cause = Map.get(@causes, cause, :escalate)

    run = escalated_run(escalation, runs)

    result =
      List.wrap(missing) == [] and
        result?(cause, outputs, get(escalation, :no_verdict) == true, run) and
        get(escalation, :side_workflow) != true and get(escalation, :paused) != true

    accept = accept?(result, switch) and Map.get(controls, :acts, true)

    # Read only for a card that shows the accept to a reader who may decide.
    shown =
      if accept and Map.get(controls, :can_decide, true),
        do: controls.start.()

    returned = get(escalation, :returned) || []
    shown = shown && Map.put(shown, :returned, for(%{id: id} <- returned, do: id))
    start = shown && named(shown.entry, Map.get(controls, :names, %{}))

    # Read only for a reader who may decide, who sees Run another round, and only where
    # its button names a workflow, not Continue at a chain limit; with a note only where
    # the card has the note's field, not for a paused stage or a process beside it.
    again =
      if Map.get(controls, :can_decide, true) and get(escalation, :chain) != true do
        paused = get(escalation, :paused) == true or get(escalation, :beside) != nil
        names = Map.get(controls, :names, %{})
        runs = %{false => controls.again.(false)}
        runs = if paused, do: runs, else: Map.put(runs, true, controls.again.(true))

        %{
          plain: named(again_workflow(runs[false]), names),
          noted: if(not paused, do: named(again_workflow(runs[true]), names)),
          runs: runs
        }
      end

    points =
      points(get(escalation, :points), Map.merge(controls, %{accept: accept, start: start}))

    %{
      cause: cause,
      # An escalation that a fault in Qory raised: the card shows a pause line and
      # Run <stage> again alone (`Apiary.Stages.StopCause.paused_stage?/2`).
      paused: get(escalation, :paused) == true,
      # The id of the row of the stopped process beside the stage that the card shows, which
      # Run another round runs again (`again_act/1`); nil for the stage's escalation.
      beside: get(escalation, :beside),
      # A question of a run of a process that starts besides at take in, alone, which
      # offers no accept.
      side_workflow: get(escalation, :side_workflow) == true,
      # Whether that process reads a note (`StageComponents.needs_block/1`).
      side_reads_note: get(escalation, :side_reads_note) == true,
      # A question at a file's chain limit, whose Run <stage> again reads Continue.
      chain: get(escalation, :chain) == true,
      accept: accept,
      start: start,
      # What the accept starts as the card read it (`card_start/2`), with the ids of
      # `returned`, which the accept checks; nil where the card reads none.
      shown_start: shown,
      # The workflow that Run another round starts, without a note (`plain`) and with one
      # (`noted`), nil where it starts no run, and what the card read for each, by whether
      # it has a note (`runs`, `card_again/3`); nil where the card reads none. Its button
      # names it (`StageComponents.again_label/2`), and its dialog reads `runs`.
      again: again,
      points: points,
      # The findings that sent the work item back to the stage, each `%{id:, severity:,
      # text:, stage:}` with the name of its stage, which the accept accepts.
      returned: returned,
      round: get(escalation, :round),
      run: run,
      harness_path: harness_path(scope, get(escalation, :set_up_step)),
      run_paths: run_paths(scope, cause, points),
      return_to: get(escalation, :return_to),
      # The kind of the run's verdict where Qory Apiary does not know it, which reads as
      # escalate; nil otherwise.
      unknown_kind: get(escalation, :unknown_kind)
    }
  end

  # The pages of the runs that a stopped run's points name as "run #15", by number
  # (`Apiary.Stages.StopCause`): the run that built its environment, or the run to give
  # support. That run is often another work item's, so it is found by its number in the
  # work item's workspace, where the reader may read runs
  # (`ApiaryWeb.RunPaths.run_path/2`). None for an escalation of another cause, whose
  # points a run may have written.
  defp run_paths(%Scope{workspace: %{id: workspace_id}} = scope, :run_stopped, points) do
    numbers =
      for %{} = point <- points,
          line <- [point.text, point[:fix]],
          is_binary(line),
          ["#" <> digits] <- Regex.scan(RunPaths.run_ref(), line),
          {number, ""} = Integer.parse(digits),
          uniq: true,
          do: number

    rows =
      if numbers == [],
        do: [],
        else:
          Repo.all(
            from r in Run,
              where: r.workspace_id == ^workspace_id and r.number in ^numbers,
              select: %{number: r.number, workspace_id: r.workspace_id}
          )

    ctx = %{scope: scope, readable: RunPaths.readable(scope, Enum.map(rows, & &1.workspace_id))}

    for row <- rows, path = RunPaths.run_path(ctx, row), into: %{}, do: {row.number, path}
  end

  defp run_paths(_scope, _cause, _points), do: %{}

  # accept?/2 is whether the escalation's block shows Accept as it is: where the stage has
  # a result to accept (`result`, `escalation/6`) and the block shows no switch
  # (`switch`). The button, the check of a sent accept (`checked/2`) and the points'
  # words (`points/2`) read it.
  @doc false
  @spec accept?(boolean, list) :: boolean
  def accept?(result, switch), do: result == true and switch == []

  # back_options/1 is the stages of the escalation's Move back list, in its order,
  # each `{stage, label}`: the earlier stages, nearest first, then the escalated stage,
  # labelled "<Stage>, from its first step", where there is an earlier stage or the return
  # of the escalation names it (`return_to`: an entry's return to its stage). Empty with
  # none.
  @doc false
  @spec back_options(map) :: [{map, String.t()}]
  def back_options(%{earlier: earlier} = page) do
    same =
      if earlier != [] or same_stage_return?(page),
        do: [{page.stage, gettext("%{stage}, from its first step", stage: page.stage.name)}],
        else: []

    Enum.map(Enum.reverse(earlier), &{&1, &1.name}) ++ same
  end

  def back_options(_page), do: []

  # Whether the return of the page's escalation names the escalated stage.
  defp same_stage_return?(%{stage: %{id: id}} = page) when is_binary(id),
    do: get(Map.get(page, :escalation) || %{}, :return_to) == id

  defp same_stage_return?(_page), do: false

  # move_back_target/2 is the stage that the escalation's Move back stands for, as
  # `{picked, stage}`: `picked` is the stage last picked in its list (`pick`) where the
  # list has it, else the return's stage (`return_to` of the page's escalation); `stage`
  # is that stage of the list, else the list's first, the nearest earlier stage; nil with
  # an empty list. The block's hidden `stage` and the hint under the note's boxes follow
  # `stage`.
  @doc false
  @spec move_back_target(map, String.t() | nil) :: {String.t() | nil, map | nil}
  def move_back_target(%{earlier: _earlier} = page, pick) do
    stages = page |> back_options() |> Enum.map(&elem(&1, 0))

    picked =
      if Enum.any?(stages, &(&1.id == pick)),
        do: pick,
        else: get(Map.get(page, :escalation) || %{}, :return_to)

    {picked, Enum.find(stages, &(&1.id == picked)) || List.first(stages)}
  end

  def move_back_target(_page, _pick), do: {nil, nil}

  # An escalation's points as the block "Your decision on <stage>" shows them: each
  # with its text, its action (`:answer` or `:run_again`) and, for `:answer`, the id of
  # its question; a `:run_again` point with its fix line, if any, and `after_round`,
  # whether that line says what to do after another round, and the open findings a stop
  # lists: `findings`, each `%{severity:, text:}`, under a round limit's point, and
  # `severity` on a return limit's point of one finding. A return limit's point
  # is its count (`worded/2`); where the card shows no Accept as it is, another point's
  # `without_accept` fields replace those that pick it (`Apiary.Stages.Points`). A point
  # without text is left out.
  defp points(points, controls) when is_list(points) do
    for %{} = point <- points,
        point = worded(point, controls),
        text = get(point, :text),
        is_binary(text) and text != "" do
      case get(point, :action) do
        action when action in ["answer", :answer] ->
          %{text: text, action: :answer, question: get(point, :question)}

        _run_again ->
          %{
            text: text,
            action: :run_again,
            question: nil,
            fix: get(point, :fix),
            after_round: get(point, :after_round) == true,
            severity: get(point, :severity),
            findings:
              for(
                %{} = finding <- get(point, :findings) || [],
                do: %{severity: get(finding, :severity), text: get(finding, :text)}
              )
          }
      end
    end
  end

  defp points(_none, _controls), do: []

  # worded/2 is `point` (string keys, as stored) with the words for the card's controls
  # `controls` (`%{accept:, switch:, earlier:}`): a return limit's point is its count of
  # returns alone (`return_count/1`); another point keeps its words, with its
  # `without_accept` fields where the card shows no Accept as it is, and a round limit's
  # fix with the entry's name where the card shows it (`start`). For a reader who
  # may not decide (`can_decide` false; true where `controls` has none), the sentence
  # `approver_line` comes before a return limit's count, takes the place of a round
  # limit's fix, and follows a failed check's fact (`undecided/2`).
  @doc false
  @spec worded(map, map) :: map
  def worded(point, controls) do
    decides = Map.get(controls, :can_decide, true)

    case get(point, :return_stage) do
      to when is_binary(to) and decides ->
        return_count(point)

      to when is_binary(to) ->
        undecided_return(point, controls.approver_line)

      _other when decides ->
        without_accept(point, controls.accept, Map.get(controls, :start))

      _other ->
        undecided(point, controls.approver_line)
    end
  end

  # A return limit's point is its count alone. One stored before the count was the text
  # has the action as its text and the count as its fix: the count takes the text's place.
  defp return_count(point) do
    case get(point, :fix) do
      fix when is_binary(fix) -> point |> Map.put("text", fix) |> Map.delete("fix")
      _none -> point
    end
  end

  # For a reader who may not decide, who decides comes first, then the count.
  defp undecided_return(point, line) do
    count = return_count(point)
    Map.merge(count, %{"text" => line, "fix" => get(count, :text)})
  end

  defp without_accept(point, false, _start) do
    case get(point, :without_accept) do
      %{} = words -> Map.merge(point, Map.take(words, ["text", "fix"]))
      _none -> point
    end
  end

  defp without_accept(point, _accept, start) when is_binary(start), do: with_start(point)

  defp without_accept(point, _accept, _start), do: point

  # A round limit's point where the card shows the name of an entry in place of Accept as
  # it is: its fix has the count of open findings (`open_findings`, `Points.start_fix/1`).
  # A point stored with no count has its `without_accept` fields, which contain only
  # Run <stage> again. Another point keeps its words.
  defp with_start(point) do
    case {get(point, :open_findings), get(point, :without_accept)} do
      {count, _words} when is_integer(count) ->
        Map.put(point, "fix", Points.start_fix(count))

      {_none, %{} = words} ->
        Map.merge(point, Map.take(words, ["text", "fix"]))

      _other ->
        point
    end
  end

  # A point for a reader who may not decide (`Apiary.Stages.Points`): a round limit's
  # with open findings (`findings`, or `without_accept` where stored before it) has who
  # decides in place of its fix; a failed check's (`missing_type`) has its fact, then who
  # decides. Another point keeps its words.
  defp undecided(point, line) do
    cond do
      is_map(get(point, :without_accept)) ->
        point |> Map.put("fix", line) |> Map.delete("without_accept")

      match?([_ | _], get(point, :findings)) ->
        Map.put(point, "fix", line)

      is_binary(get(point, :missing_type)) ->
        Map.put(point, "fix", line)

      true ->
        point
    end
  end

  # Whether the stage has a result to accept as it is, where the check of the accept
  # requires no missing output (`escalation/6`): a version of one of its outputs; for a
  # stage with no outputs, a run that did not stop before its verdict; or a run of the
  # stage that ended with no verdict (`no_verdict`, `Apiary.Stages.status/2`) where no
  # output is required. The run of an escalation the migration placed has no stage, so
  # the page lists it nowhere (`Apiary.Stages.runs/1`) and that clause does not apply to
  # it.
  defp result?(:run_stopped, outputs, true, %{}),
    do: Enum.any?(outputs, & &1.version_id) or not Enum.any?(outputs, & &1.required)

  defp result?(cause, [], _no_verdict, _run), do: cause != :run_stopped
  defp result?(_cause, outputs, _no_verdict, _run), do: Enum.any?(outputs, & &1.version_id)

  # An artifact of the index with its approval marks: the number of the version a gate
  # approved, with the newest approval of it (`approval`: who, whether a gate `none`
  # recorded it with no member, whether the stage's gate was `none` then, the stage and
  # when), and of a newer one where there is one.
  defp indexed(artifact) do
    versions = get(artifact, :versions) || []
    approved = Enum.find(versions, &(get(&1, :id) == get(artifact, :approved_version)))
    # The index's `newest`: never a version that does not count, nor a person's
    # version of the type in `submit.type` (`Apiary.Stages.artifact_index/2`).
    newest = Enum.find(versions, &(get(&1, :id) == get(artifact, :newest)))
    approval = approved && List.last(get(approved, :approvals) || [])
    approved = approved && get(approved, :number)
    newest = newest && get(newest, :number)

    %{
      type: get(artifact, :type),
      name: get(artifact, :name) || "main",
      approved: approved,
      approval: approval && approval_of(approval),
      newer: if(approved && newest && newest > approved, do: newest),
      changed_after_approval: get(artifact, :changed_after_approval) == true
    }
  end

  defp approval_of(approval) do
    %{
      by: get(approval, :user_id),
      automatic: get(approval, :automatic) == true,
      gate_none: get(approval, :gate_none) == true,
      stage_id: get(approval, :stage_id),
      at: get(approval, :inserted_at)
    }
  end

  @doc """
  approvers/1 is who approves the gate of `stage`, a stage of the page (`page/2`):
  `:members` where it lists no approvers, so any member with `gate.approve` may, else
  `{:listed, ids}`, the account ids it lists, in its order.
  """
  @spec approvers(map) :: :members | {:listed, [String.t()]}
  def approvers(%{gate: gate}) do
    case get(gate, :approvers) do
      %{} = listed -> {:listed, get(listed, :members) || []}
      _members -> :members
    end
  end

  def approvers(_stage), do: :members

  ## The list's rows

  # Explore's statuses (`Apiary.WorkItems.explore/3`) under which a work item at Explore
  # keeps Explore's words, as the work item page's head does.
  @explore_statuses [
    :queued,
    :running,
    :questions,
    :used_up,
    :no_result,
    :lost,
    :time_limit,
    :cancelled,
    :confirm
  ]

  @doc false
  # row_statuses/3 is, for the Work items list's rows (`Apiary.WorkItems.WorkList`), the
  # status each live work item the stage runner placed shows in place of Explore's words,
  # by the row's id: the stage and its state, with its mark, as the work item page's head
  # shows them (`ApiaryWeb.WorkItemLive.StageComponents.head_status/1`), or, for rows
  # under their stage's group (`grouped`), the state alone
  # (`ApiaryWeb.WorkItemLive.StageComponents.group_status/1`). A row is left out, and
  # keeps Explore's words, where it is not placed. A row at Explore, the first stage of
  # its version, keeps them too while a run, its questions or its gate are what the stage
  # is at, with the stage's name (`explore_name`) alone here. A row at a stage that the
  # current version has no more waits for a person, as on its page
  # (`Apiary.Stages.removed?/1`: not while its run is there). A row at the start of a take
  # in from a change request reads Queued, Running or Waits for a person
  # (`ApiaryWeb.WorkItemLive.StageComponents.start_status/1`). A row that ended
  # keeps its words, and has a mark alone: `:done` where every stage is done, else
  # `:stopped`. A row that is paused, by a stop of its stage or of a process beside it,
  # reads Paused, as on its page (`Apiary.Stages.paused_work_items/1`, read for all the
  # rows at once). A row where a run of a process beside the stage works in place of a stop
  # reads Queued or Running, by that run (`Apiary.Stages.works_beside/1`).
  @spec row_statuses(Scope.t(), [map], boolean) :: %{String.t() => map}
  def row_statuses(scope, rows, grouped \\ false)

  def row_statuses(_scope, [], _grouped), do: %{}

  def row_statuses(%Scope{workspace: workspace} = scope, rows, grouped) do
    placed = placed(workspace, for(%{id: id, state: :exploring} <- rows, do: id))

    ids = for {_id, work_item} <- placed, do: work_item.id
    works = Stages.works_beside(ids)
    paused = Stages.paused_work_items(ids -- Map.keys(works))

    queued = queued_ids(for {_id, %{stage_state: :running} = w} <- placed, do: w.id)

    # A stage that the current version has no more is read from the version that had it.
    versions =
      if Enum.any?(placed, fn {_id, work_item} -> is_nil(placed_stage(work_item)) end),
        do: Processes.list_versions(workspace),
        else: []

    status =
      if grouped, do: &StageComponents.group_status/1, else: &StageComponents.head_status/1

    for %{id: id} = row <- rows, work_item = placed[id], into: %{} do
      waits = %{
        paused: MapSet.member?(paused, work_item.id),
        queued: work_item.id in queued,
        works: works[work_item.id]
      }

      {id, row_status(scope, row, work_item, status, versions, waits)}
    end
    |> Enum.reject(fn {_id, status} -> is_nil(status) end)
    |> Map.new()
    |> Map.merge(ended_marks(rows))
    |> Map.merge(start_statuses(rows))
  end

  # Those of the work items `ids` whose newest run of a stage of the taken-in process, in the
  # take in, still waits for a machine, as `page/2` has `queued`: one query for all the rows.
  defp queued_ids([]), do: []

  defp queued_ids(ids) do
    newest =
      Repo.all(
        from d in DispatchRun,
          join: w in WorkItem,
          on: w.id == d.work_item_id and d.take_in == w.take_in,
          where: w.id in ^ids and not is_nil(d.stage_id),
          where: is_nil(d.list_entry_id) and is_nil(d.work_item_process_id),
          distinct: d.work_item_id,
          order_by: [asc: d.work_item_id, desc: d.attempt],
          select: {d.work_item_id, d.state}
      )

    for {id, state} <- newest, state in [:waiting, :claimed], do: id
  end

  # A live work item taken in from a change request, in no stage, is at the start of its
  # take in: it has no Explore (`StageComponents.start_status/1`).
  defp start_statuses(rows) do
    for %{id: id, state: :exploring, stage_id: nil, change_request: %{}} = row <- rows,
        into: %{},
        do: {id, StageComponents.start_status(row.status)}
  end

  defp ended_marks(rows) do
    for %{id: id, state: state} = row <- rows, state in [:closed, :undone], into: %{} do
      {id, %{mark: if(row[:ended_reason] == "last_stage_done", do: :done, else: :stopped)}}
    end
  end

  defp row_status(scope, row, work_item, status, versions, waits) do
    had = version_with(versions, work_item.stage_id)
    current = placed_stage(work_item)
    raw = current || stage_of(had, work_item.stage_id)

    {state, queued} =
      cond do
        waits.works -> {:running, waits.works.state != :handed_over}
        waits.paused -> {:escalated, false}
        true -> {state(work_item.stage_state), waits.queued}
      end

    cond do
      is_nil(raw) ->
        nil

      is_nil(waits.works) and
        work_item.stage_id == Stages.explore_stage_in(work_item.process_version) and
        state in [:running, :waiting_answers, :at_gate] and row.status in @explore_statuses ->
        %{explore_name: stage_map(raw).name}

      true ->
        stage = stage_map(raw)

        status.(%{
          stage: stage,
          state: state,
          removed:
            is_nil(waits.works) and is_nil(current) and get(had, :status) != :trial and
              Stages.removed?(work_item),
          queued: queued,
          escalation: %{paused: waits.paused},
          can_decide: Access.can?(scope, :"gate.approve", work_item)
        })
    end
  end

  @doc false
  # row_confirmers/2 is, for the Work items list's rows (`Apiary.WorkItems.WorkList`) whose
  # proposal waits at Explore's gate, who confirms next where the stage the work item is
  # in lists its approvers, by the row's id: `:you` where the reader may confirm
  # (`work_item.confirm`, `Apiary.Access`), else the listed account ids, in the gate's
  # order. `:left_explore` for a work item at a later stage, as the work item page reads
  # it (`Apiary.Stages.explore_stage_id/1`): no one confirms there. A row whose stage
  # lists no one, or that the stage runner did not place, is left out, and keeps the
  # owner rule. The same queries for any number of rows (`placed/2`).
  @spec row_confirmers(Scope.t(), [map]) ::
          %{String.t() => :you | [Ecto.UUID.t()] | :left_explore}
  def row_confirmers(%Scope{workspace: workspace} = scope, rows) do
    ids = for %{id: id, state: :exploring, status: :confirm} <- rows, do: id

    for {id, work_item} <- placed(workspace, ids),
        confirmers when not is_nil(confirmers) <- [row_confirmer(scope, work_item)],
        into: %{},
        do: {id, confirmers}
  end

  defp row_confirmer(scope, work_item) do
    listed = listed(placed_stage(work_item))

    cond do
      work_item.stage_id != Stages.explore_stage_in(work_item.process_version) ->
        :left_explore

      not match?([_ | _], listed) ->
        nil

      Access.can?(scope, :"work_item.confirm", work_item) ->
        :you

      true ->
        listed
    end
  end

  defp listed(nil), do: :members
  defp listed(stage), do: Approvers.listed(stage)

  @doc false
  # row_liveness/2 is, for the Work items list's rows of the public ids `ids`, the liveness
  # of each work item's running run in its current take in (`View.liveness_of/1`):
  # `:alive` or `:quiet`, by the row's id. As the work item page follows a run, only a run
  # of the scope's workspace is read. A row with no such run is left out, and its running
  # mark stays blue and still. One query for any number of rows; the latest attempt where
  # two runs run.
  @spec row_liveness(Scope.t(), [String.t()]) :: %{String.t() => :alive | :quiet}
  def row_liveness(_scope, []), do: %{}

  def row_liveness(%Scope{workspace: %{id: workspace_id}}, ids) do
    from(r in Run.registered(),
      join: d in DispatchRun,
      on: d.id == r.dispatch_run_id,
      join: w in WorkItem,
      on: w.id == d.work_item_id and d.take_in == w.take_in,
      where: w.workspace_id == ^workspace_id and w.public_id in ^ids,
      where: r.workspace_id == ^workspace_id and r.state == "running",
      distinct: w.public_id,
      order_by: [asc: w.public_id, desc: d.attempt],
      select: {w.public_id, struct(r, ^ExploreView.heard_fields())}
    )
    |> Repo.all()
    |> Map.new(fn {id, run} -> {id, View.liveness_of(ExploreView.heard(run))} end)
  end

  @doc false
  # row_processes/2 is, for the Work items list's rows of the public ids `ids`, each work
  # item's other processes that run, by the row's id: the live rows of processes other
  # than the taken-in one whose stage runs, in the order they started, each with its
  # process's name in the workspace's current process version and its state as
  # `StageComponents.start_status/1` gives it: Running once its newest run, one of the row
  # or of the start of its process, is handed over, else Queued: the run before it may still
  # end. A row whose newest run ended is left out, and so is one whose process the version
  # does not name. One query for any number of rows.
  @spec row_processes(Scope.t(), [String.t()]) :: %{String.t() => [map]}
  def row_processes(_scope, []), do: %{}

  def row_processes(%Scope{workspace: workspace}, ids) do
    names =
      for %{"id" => id, "name" => name} <- Processes.processes(Processes.current(workspace)),
          into: %{},
          do: {id, name}

    query =
      from p in WorkItemProcess,
        as: :row,
        join: w in WorkItem,
        as: :work_item,
        on: w.id == p.work_item_id,
        where: w.workspace_id == ^workspace.id and w.public_id in ^ids,
        where: is_nil(w.taken_in_work_item_process_id) or p.id != w.taken_in_work_item_process_id,
        where: is_nil(p.ended_at) and p.stage_state == :running,
        order_by: [asc: p.inserted_at, asc: p.id],
        select:
          {w.public_id, p.process_id,
           subquery(
             from r in DispatchRun,
               where:
                 r.work_item_process_id == parent_as(:row).id or
                   (is_nil(r.work_item_process_id) and
                      r.list_entry_id == parent_as(:row).process_id and
                      r.work_item_id == parent_as(:work_item).id and
                      r.take_in == parent_as(:work_item).take_in),
               order_by: [desc: r.take_in, desc: r.attempt],
               limit: 1,
               select: r.state
           )}

    # A subquery in a select gives the state as the database has it, a string.
    for {id, process_id, newest} when newest not in [nil, "ended"] <- Repo.all(query),
        Map.has_key?(names, process_id) do
      status =
        StageComponents.start_status(if newest == "handed_over", do: :running, else: :queued)

      {id, Map.put(status, :name, names[process_id])}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The work items of the public ids `ids` that the stage runner placed, by public id, each
  # with the workspace's current process version, also for one in a trial, so that `Apiary.Access` reads no version
  # per work item: a query for the work items and one for the version.
  defp placed(_workspace, []), do: %{}

  defp placed(%{id: workspace_id} = workspace, ids) do
    work_items =
      Repo.all(
        from w in WorkItem,
          join: p in WorkItemProcess,
          on: p.id == w.taken_in_work_item_process_id,
          where: w.workspace_id == ^workspace_id and w.public_id in ^ids,
          where: not is_nil(p.stage_state)
      )
      |> Stages.at_row()

    if work_items == [] do
      %{}
    else
      current = Processes.current(workspace)

      Map.new(work_items, &{&1.public_id, %{&1 | process_version: current}})
    end
  end

  # The stage of its process version that the placed work item `work_item` is in, as the
  # version's document has it; nil for none.
  defp placed_stage(%WorkItem{process_version: version, stage_id: stage_id}),
    do: stage_of(version, stage_id)

  defp stage_of(version, id), do: Enum.find(stages_of(version), &(get(&1, :id) == id))

  # The newest of `versions` that has the stage `id`, nil for none.
  defp version_with(versions, id) do
    versions
    |> Enum.sort_by(&(-(get(&1, :number) || 0)))
    |> Enum.find(&stage_of(&1, id))
  end

  ## What a reader does

  @doc false
  # decide/4 does `action` on `row` for the reader of `scope`, after it asks again,
  # with the scope read from the database, whether the reader may: `gate.approve`
  # (`Apiary.Access`), which only the stage's listed approvers have where it lists them;
  # `{:error, :forbidden}` or `{:error, :not_approver}` otherwise.
  # `page` is the page as the reader saw it, for the stage and the earlier stages.
  # `criteria` is the ids of the acceptance criteria that the note of a move or an
  # escalation changes, as the reader ticked them. `start` in
  # `opts` is what the person was shown that an accept starts (type
  # `Apiary.Stages.shown_start`); without it, what the card of `page` said
  # (`shown_start/1`). `answers` and `attempt` in `opts` are what an approval saves first
  # (`Apiary.Stages.approve/4`).
  @spec decide(Scope.t(), struct, map, tuple, [String.t()], keyword) ::
          {:ok, term} | {:error, term}
  def decide(scope, row, page, action, criteria \\ [], opts \\ []) do
    expect = [expect_stage: page.stage.id, criteria: criteria]

    with :ok <- Access.authorize(scope, :"gate.approve", row),
         {:ok, action} <- checked(action, page) do
      case action do
        {:approve, note} ->
          Stages.approve(scope, row, note, expect)

        {:approve, note, track} ->
          read = [track: track] ++ Keyword.take(opts, [:answers, :attempt])
          Stages.approve(scope, row, note, read ++ expect)

        {:resolve, :accept, note} ->
          Stages.resolve_escalation(
            scope,
            row,
            :accept,
            note,
            expect ++ [start: Keyword.get_lazy(opts, :start, fn -> shown_start(page) end)]
          )

        {:resolve, :another_round, note} ->
          Stages.resolve_escalation(scope, row, again_act(page), note, expect)

        {:resolve, how, note} ->
          Stages.resolve_escalation(scope, row, how, note, expect)

        {:move, stage_id, note} ->
          Stages.move(scope, row, stage_id, note, expect)
      end
    end
  end

  # What the card's accept starts, read as the accept reads it
  # (`Apiary.Stages.accept_starts/1`) in `act`, the version a member's act runs in
  # (`act_version/2`): its `version`, `entry` and `run`.
  defp card_start(row, act) do
    act
    |> Stages.in_version(fn -> Stages.accept_starts(row) end)
    |> Map.take([:version, :entry, :run])
  end

  # What Run another round of the card starts, with a note for `noted`, read as the act
  # reads it (`Apiary.Stages.starts_in/4`) in `act`, the version a member's act runs in
  # (`act_version/2`).
  defp card_again(row, act, again, noted),
    do: Stages.in_version(act, fn -> Stages.starts_in(row, again, noted) end)

  @doc false
  # again_act/1 is what Run another round of the card of `page` is for
  # `Apiary.Stages.resolve_escalation/5` and `starts_in/4`: `{:beside, row_id}` where the
  # card shows a stopped process beside the stage, else `:another_round`.
  @spec again_act(map | nil) :: Stages.resolution()
  def again_act(%{escalation: %{beside: id}}) when is_binary(id), do: {:beside, id}
  def again_act(_page), do: :another_round

  defp again_workflow({:run, workflow, _stage}), do: workflow
  defp again_workflow(:none), do: nil

  @doc false
  # shown_start/1 is what the card's accept button of `page` said it starts
  # (`card_start/2`, type `Apiary.Stages.shown_start`); one with version nil where the card
  # read none.
  @spec shown_start(map) :: Stages.shown_start()
  def shown_start(%{escalation: %{shown_start: %{} = shown}}), do: shown
  def shown_start(_page), do: %{version: nil, entry: nil, run: :none, returned: []}

  # An action the page offered: a move back only to a stage the page lists.
  #
  # At Explore's gate, a member confirms the proposal (`Apiary.WorkItems.confirm/4`),
  # which approves the gate: the page offers no Approve of the stage there.
  defp checked({:approve, _note}, %{confirm_gate: true}), do: {:error, :confirm_gate}
  defp checked({:approve, _note, _track}, %{confirm_gate: true}), do: {:error, :confirm_gate}

  # Accept as it is only where the card shows it (`accept?/2`).
  defp checked({:resolve, :accept, _note}, %{escalation: %{accept: false}}),
    do: {:error, :invalid}

  # A switch to a track the card offers; `Apiary.Stages` refuses any other, with the reason.
  defp checked({:resolve, {:switch, _track}, _note} = action, %{switch: [_ | _]}),
    do: {:ok, action}

  defp checked({:resolve, {:switch, _track}, _note}, _page), do: {:error, :invalid}

  defp checked({:resolve, {:move_back, id}, _note} = action, page),
    do: back(action, id, page, back?(page, id))

  # A person's move resolves the escalation as a move back.
  defp checked({:move, id, _note} = action, page), do: back(action, id, page, earlier?(page, id))

  defp checked(action, _page), do: {:ok, action}

  # A move back: to a stage it may go to (`allowed`), `:not_earlier` for another stage of
  # the version, and `:unknown_stage` for a stage the version does not have.
  defp back(action, id, page, allowed) do
    cond do
      allowed -> {:ok, action}
      Enum.any?(page.stages, &(&1.id == id)) -> {:error, :not_earlier}
      true -> {:error, :unknown_stage}
    end
  end

  @doc false
  # earlier?/2 is whether `id` is a stage before the work item's stage, as `page` lists
  # them (`earlier`): the only stage a person's move goes back to.
  @spec earlier?(map, String.t()) :: boolean
  def earlier?(%{earlier: earlier}, id), do: Enum.any?(earlier, &(&1.id == id))
  def earlier?(_page, _id), do: false

  @doc false
  # gate_move?/1 is whether the page offers Move back… in the header's More: at a gate,
  # where the process has an earlier stage, for a reader who may decide there.
  @spec gate_move?(map | nil) :: boolean
  def gate_move?(%{state: :at_gate, ended: false, can_decide: true, earlier: [_ | _]}), do: true
  def gate_move?(_page), do: false

  @doc false
  # back?/2 is whether an escalation's Move back may go to `id`: a stage of the block's list
  # (`back_options/1`), an earlier stage or the escalated stage.
  @spec back?(map, String.t()) :: boolean
  def back?(page, id), do: Enum.any?(back_options(page), fn {stage, _label} -> stage.id == id end)

  @doc false
  # check/2 reads again whether the harness lists the workflows of the work item's stage
  # while it waits for one (`Apiary.Stages.check_workflows/2`), for a reader who may act
  # on the stage (`gate.approve`, `Apiary.Access`), checked again with the scope read from
  # the database: `{:ok, work_item}` once the stage started, `{:error, :still_missing}`,
  # or another `{:error, reason}`. `read` reads the harness.
  @spec check(Scope.t(), struct, (Scope.t(), struct -> term)) :: {:ok, struct} | {:error, term}
  def check(scope, row, read \\ harness_read()) do
    with :ok <- Access.authorize(scope, :"gate.approve", row),
         do: Stages.check_workflows(scope, row, read)
  end

  @doc false
  # harness_read/0 is the read of the workflows that a workspace's harness lists.
  @spec harness_read() :: (Scope.t(), struct -> term)
  def harness_read do
    Application.get_env(:apiary, __MODULE__, [])[:harness_read] ||
      (&Apiary.Stacks.Sources.chosen_declared/2)
  end

  ## The board

  @doc false
  # board/3 is the board's columns for the scope's workspace, each with how many live work
  # items are in it under the search and the filters of `params`
  # (`Apiary.WorkItems.list_stage_counts/3`): one for each stage of its current process
  # version, in order, then one for each stage that version removed while a live work item
  # is still in it, marked with the newest version that has it. A work item the process has
  # not placed yet counts in the first stage, where every work item starts.
  # nil where the current version has no stage (`Apiary.Processes.current/1` makes
  # version 1 for a workspace with none): the list then shows as before the feature.
  @spec board(Scope.t(), map, DateTime.t()) :: [map] | nil
  def board(scope, params, now) do
    current = Processes.current(scope.workspace)

    if stages_of(current) == [],
      do: nil,
      else: columns(scope, WorkItems.list_stage_counts(scope, params, now), current)
  end

  defp columns(scope, counts, current) do
    versions = Processes.list_versions(scope.workspace)
    stages = Enum.map(stages_of(current), &stage_map/1)
    first = hd(stages)
    counts = for row <- counts, do: %{row | stage_id: row.stage_id || first.id}

    ids = MapSet.new(stages, & &1.id)
    by_stage = Enum.group_by(counts, & &1.stage_id)

    columns =
      for stage <- stages do
        %{
          id: stage.id,
          name: stage.name,
          removed: false,
          version: nil,
          count: total(Map.get(by_stage, stage.id, []))
        }
      end

    removed =
      counts
      |> Enum.reject(&MapSet.member?(ids, &1.stage_id))
      |> Enum.group_by(& &1.stage_id)
      |> Enum.map(fn {id, stage_counts} -> removed_column(id, stage_counts, versions) end)
      |> Enum.sort_by(&{-(&1.version || 0), &1.name || ""})

    columns ++ removed
  end

  defp total(stage_counts), do: stage_counts |> Enum.map(& &1.count) |> Enum.sum()

  @doc false
  # groups/2 is the Open view's rows by the board's columns, in the board's order: a group
  # for each column with a row, with the column's place on the board (`index`), name and
  # count, and its rows in their order. A row the process has not placed yet is in the
  # first column.
  @spec groups([map], [map]) :: [map]
  def groups([first | _columns] = board, rows) do
    by_stage = Enum.group_by(rows, &(&1.stage_id || first.id))

    for {column, index} <- Enum.with_index(board), rows = by_stage[column.id] do
      %{index: index, name: column.name, count: column.count, rows: rows}
    end
  end

  # A stage the current version removed: its name and number in the newest version of the
  # workspace that has it; nil for both where no version has it.
  defp removed_column(id, stage_counts, versions) do
    version = version_with(versions, id)

    %{
      id: id,
      name: get(stage_of(version, id) || %{}, :name),
      removed: true,
      version: version && get(version, :number),
      count: total(stage_counts)
    }
  end

  defp stages_of(version), do: document_stages(get(version, :document))

  # The stages of a process version's document: in a `qory.process/v2` document, those of
  # the process that starts at take in (`Apiary.Processes.take_in_process/1`).
  defp document_stages(document) do
    case document || %{} do
      %{"schema" => "qory.process/v2"} = document ->
        (Processes.take_in_process(document) || %{})["stages"] || []

      document ->
        get(document, :stages) || []
    end
  end

  ## Reading the contract's maps

  # A field of a map from the contract: by its atom key, or its string key where the map
  # came from a JSON document.
  defp get(nil, _key), do: nil

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp get(_other, _key), do: nil

  defp id_of(nil), do: nil
  defp id_of(id) when is_binary(id), do: id
  defp id_of(map), do: get(map, :id)

  defp name_of(map) when is_map(map), do: get(map, :name)
  defp name_of(_other), do: nil

  defp number_of(nil), do: nil
  defp number_of(n) when is_integer(n), do: n
  defp number_of(map), do: get(map, :number)

  # Gaps as lines: a text's non-blank lines, without a list mark; a list as it is.
  defp lines(nil), do: []
  defp lines(list) when is_list(list), do: Enum.filter(list, &is_binary/1)

  defp lines(text) when is_binary(text) do
    text
    |> String.split(~r/\R/)
    |> Enum.map(&(&1 |> String.trim() |> String.replace(~r/^[-*•]\s+/u, "")))
    |> Enum.reject(&(&1 == ""))
  end

  defp lines(_other), do: []
end

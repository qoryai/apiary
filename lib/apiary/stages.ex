defmodule Apiary.Stages do
  # Stages is the stage runner of the workflow model (feature `workflow_model`): it moves a
  # work item through the stages of its process version (`Apiary.Processes`), starts the
  # runs of each stage's sequence, reads each run's end, opens the gate, and keeps the
  # people's decisions at gates (`Apiary.Stages.GateDecision`) and the escalations
  # (`Apiary.Stages.Escalation`). The rules are pure functions (`Apiary.Stages.Runner`);
  # this module reads the facts they need and applies what they decide.
  #
  # ## Where a work item is
  #
  # A work item keeps its stage, the stage's state, the round and its position in the
  # stage's sequence in its process row (`work_item_processes.stage_id`, `stage_state`,
  # `stage_round`, `stage_entry`, `loop_entry`), with the workflow at that position
  # (`stage_workflow`, `Apiary.Stages.Place`) and the round that each loop it left in this
  # pass of the sequence ended with (`stage_loop_rounds`, the runner's `loop_rounds`),
  # which `at_row/1` puts on the work item where it is read. Each other process it is in
  # steps on its own row the same way (`at_row/2`): that row's runs
  # (`dispatch_runs.work_item_process_id`), its open escalation and a person's act at its
  # stage (`expect_stage`) are its own, and the taken-in row stays as it is. It keeps no
  # process version: it is in its workspace's current one, or in the trial its newest run
  # ran under (`Apiary.Processes.version_for/1`). Each run the runner starts keeps its
  # place and its process version, with its workflow and machine type (`dispatch_runs`),
  # and finishes in that version, whichever version becomes current. Every run is
  # queued through today's dispatch, for the step `workflow`
  # (`Apiary.Dispatches.queue_stage/3`).
  #
  # ## Hand-over points (called only with the feature on)
  #
  #   * `take_in/3`, from `Apiary.Dispatches.queue/3`: a take in enters the first stage of
  #     the workspace's current version. A take in, a take in again or a test where that
  #     stage has no workflow is refused before it writes anything (`take_in_version/1`).
  #   * `next_run/2`, from `Apiary.Dispatches.queue_next/3`: answers to a run's questions,
  #     a send of the review comments while those questions wait, Explore again after a
  #     run that stopped, or a send of the review comments at a stage's gate, run the
  #     stage's next round.
  #   * `run_ended/1`, from the end of a run (`Apiary.Dispatches.RunEnd.finish/5`) and from
  #     its settle (`Apiary.Dispatches.Settle.settle/1`), in their transaction: the runner
  #     reads what the run gave and acts. A run ended `run_ended` is read once its outcome
  #     is stored.
  #   * `confirmed/3`, from `Apiary.WorkItems.confirm/4`: a confirmation of Explore's
  #     proposal approves Explore's gate.
  #
  # ## A gate `none`
  #
  # A gate `none` records the approval of the stage's newest outputs, then the work item
  # enters the next stage, so a later stage reads those versions as its inputs. The
  # approval has no member and is `automatic` when the stage passed its gate; it has the
  # member who accepted the escalation that ended the stage otherwise. It writes no entry
  # in the audit trail: no person acted, or the accept wrote its entry.
  #
  # ## A gate that its change requests pass
  #
  # The gate of the last stage of a process, where that stage hands the change over,
  # passes with no person once the change requests that count there are all accepted
  # (`Apiary.Stages.AcceptedGate`), under the checks of Approve and with the versions
  # Approve records (`pass_when_accepted/1`). The approval has no member and is
  # `automatic`, and writes no entry in the audit trail, as at a gate `none`.
  #
  # ## A person's change to an approved output
  #
  # A run of a later stage stores a new version of an approved output. The version links
  # to a person's note, its `decision` (`Apiary.Stages.Notes`), which contains the change
  # the person asked for. Every later run reads that version in place of the approved one
  # (`read_version/7`), and the next approval by a person at a gate lists it
  # (`approve/4`). A gate `none` lists no version with a `decision`. The work item page
  # marks the version until an approval lists it or a later version of its artifact
  # (`unapproved_changes/2`).
  #
  # ## A move back
  #
  # Every way back to an earlier stage writes a `:move` with the stage it lands on: a
  # member's Move (`move/5`), an escalation's Move back and a switch of track
  # (`resolve_escalation/5`), and, with no member and `automatic` (`runner_move!/4`), a
  # run's return, a return of Request changes, and a take in again (`take_in/3`). An
  # approval of the stage it lands on or of a later one, made before it, no longer counts,
  # and neither does an approval of an earlier take in (`Apiary.Stages.Withdrawals`): every
  # read of approvals reads only those that count. A move back to Explore's stage or before
  # it withdraws the confirmation of Explore's proposal too, so Approve at Explore's gate
  # confirms again (`Apiary.WorkItems.Explore.confirmation/2`). The approvals and the
  # confirmation stay stored.
  #
  # ## After the last stage
  #
  # A work item closes when its last stage finishes, in the same transaction, as the
  # instance with the reason `last_stage_done`: `closed_by_id` stays empty and
  # `stage_state` stays `:done` (`Apiary.WorkItems.Finished`).
  #
  # ## Explore
  #
  # A run of Explore's workflow pushes its `proposal` and its `questions` during the run
  # through the run API, and Core pushes nothing for it. At the end of every run of
  # Explore, and of a run of any other workflow that ended by its exit, the newest
  # questions of the work item with a question of the run's take in that waits for an
  # answer make the stage wait for answers, whatever else the run did
  # (`Apiary.Explore.Questions.open_in_take_in/2`; one left open in an earlier take in
  # does not count). A run that also pushed the verdict `escalate` keeps its escalation,
  # with the verdict's points, open while the stage waits for answers; the answers resolve
  # it as another round (`next_run/2`). Otherwise a run of Explore that ended by its exit
  # and whose newest verdict named `main` is `escalate` escalates, `escalate`, with the
  # verdict's points, as a run of any other workflow does (`reported_verdict/1`). Explore reads only
  # `escalate`: any other verdict counts as none. Otherwise a run of Explore that stopped
  # escalates, `run_stopped`, with the cause, and any other counts as a run with no
  # verdict, which goes on where the run's take in has a proposal or the run left open
  # questions (`Apiary.Explore.Outcome`), or where the run pushed `passed` or
  # `changes-requested`, to the stage's checks; it escalates, `run_stopped`, otherwise
  # (`Apiary.Stages.Runner`). Newest questions whose file cannot be read raise
  # `Apiary.Stages.QuestionsUnreadable` at those ends. At the end of a run of any
  # workflow, a verdict whose file the store cannot read raises
  # `Apiary.Stages.VerdictUnreadable`. A refusal or a lost run
  # (`Apiary.Dispatches.RunEnd`) rolls back and stores nothing, as the run of the queue is
  # still handed over: the lost-run check ends it again at a later tick
  # (`Apiary.Dispatches.RunEnd.lose/3`). An exit is stored with no outcome
  # (`Apiary.Dispatches.Settle`); the settle sweep settles it later, and then the stage
  # acts, unless the file becomes unreadable after Settle read it; then the exit rolls
  # back and the lost-run check ends it again. A settle that raises rolls back, and
  # the settle sweep settles the run again. A claim, a failed harness walk and a held run
  # whose build failed store the end and leave the stage as it is
  # (`run_ended_or_later/1`), and the stage sweep acts on the end later (`sweep/3`). Any
  # other workflow reports with artifacts: the open questions of the run's take in, else
  # the verdict `escalate` the run pushed, else stopped when its registered run failed, was
  # lost or was cancelled, else the newest `verdict` the run pushed (`reported_result/3`).
  # As Explore counts a proposal, a verdict other than `escalate` counts only from a run
  # that did not stop (`counted_verdict/2`): a run that stopped after it pushed one
  # escalates, `run_stopped`, as a run with no verdict does.
  #
  # ## What a person does
  #
  # `resolve_escalation/4` acts only on a stage that is `:escalated`: while an
  # escalation's stage waits for answers, it is `{:error, :not_escalated}`.
  #
  # `approve/3`, `request_changes/4`, `resolve_escalation/4` and `move/4` ask
  # `gate.approve` (`Apiary.Access`) of the work item, before its lock and again of the
  # locked row, which allows only the
  # stage's listed approvers where the stage lists them (by their account's id,
  # `Apiary.Stages.Approvers`), else `:not_approver`. Each writes one
  # entry in the audit trail, `gate.approve`, with `details.change` `approve`,
  # `request_changes`, `escalation_<resolution>` or `move`.
  #
  # A member's move that runs the stage's next round (`member_round/4`: an answer, a send
  # of the review comments, Run another round and Explore again) asks the same of the work item where the round resolves an open
  # escalation of the stage, while the stage is escalated or waits for answers beside it,
  # and where it runs a stage after Explore's again from its gate. The escalation then has
  # the person as `resolved_by`, and the trail the entry `escalation_another_round`; a run
  # again from the gate, the entry `another_round`.
  #
  # A stage waits at its gate while a required output is missing (`missing_outputs/1`). At
  # the gate of a stage with a workflow, and while it is escalated, an output is required
  # only where a run of the stage in the take in was asked for it, in the process version
  # the run was queued on (`outputs/6`).
  # `approve/4` returns `{:error, {:outputs_missing, types}}` for a stage with no
  # workflow, and `{:error, {:outputs_not_written, types}}` for a stage that runs one, or
  # `{:error, {:outputs_not_written, types, to}}` where Request changes at its gate
  # returns the work item to the stage whose name is `to` (`Runner.gate_return/2`).
  # Accept as it is that would take the stage to its gate is refused with `:invalid` while
  # one is missing (`resolve_escalation/5`).
  #
  # ## What is told
  #
  # `{:stage_changed, public_id}` on the work item's topic (`topic/1`), once the change
  # commits; on a hand-over inside another
  # module's transaction, through what that module tells (`Apiary.Dispatches.broadcast/1`),
  # or, for a take in and an answer, at once.
  @moduledoc false

  import Ecto.Query, warn: false

  require Logger

  # The ends of a run the stage runner ignores (`run_result/2`).
  @ignored_ends [:closed, :undone, :released, :superseded]
  # The ends one stage sweep reads at most (`sweep/3`).
  @stage_batch 100
  # The most bytes a session's result takes, encoded (`session_answer_limit/0`).
  @session_answer_bytes 1_048_576

  # The access levels, by their names in a process, in a run's documents and in a harness.
  @access_levels %{"read" => :read, "write-no-push" => :write_no_push, "write" => :write}

  alias Apiary.{
    Access,
    Audit,
    Dispatches,
    Features,
    Findings,
    MachineTypes,
    ModelChoices,
    Processes,
    PublicId,
    Repo
  }

  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{Delivery, Type}
  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.Facts.{Base, Comments, MemberStart}
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.{Cancel, Run, SessionRecord, Target}
  alias Apiary.Stacks.Sources
  alias Apiary.Stages.{AcceptedGate, Approvers, Artifacts, Check, Escalation}
  alias Apiary.Stages.{GateDecision, GateView}
  alias Apiary.Stages.NoteCriteria
  alias Apiary.Stages.{Notes, Place, Points}
  alias Apiary.Stages.Order
  alias Apiary.Stages.{Runner, Session, Skip, Withdrawals}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems
  alias Apiary.WorkItems.{Explore, Moves, Standing, WorkItem, WorkItemProcess, WorkItemTarget}

  # The runs a workflow outside a loop may have in one round of its entry: its first,
  # and one after each set of answers, as today's Explore has in one take in.
  @question_runs 3
  # The types of a stage's run that a return lists as inputs (`returned_inputs/4`).
  @returned_types ["verdict", "verification"]
  @action :"gate.approve"
  @max_note 4000

  @typedoc """
  What started a run's process, as its documents have it (`dispatch_runs.trigger` and
  `started_by`): the trigger, and `%{"event" => kind}` for an event or `%{"run" =>
  run_id, "process" => id}` for another process's result, nil for any other.
  """
  @type cause :: {:take_in | :event | :feedback | :process | :member | nil, map | nil}

  @typedoc "A resolution of an escalation."
  @type resolution ::
          :accept
          | :another_round
          | {:beside, Ecto.UUID.t()}
          | {:move_back, String.t()}
          | {:switch, String.t()}

  @typedoc "Why a person's action is refused."
  @type refusal ::
          :not_found
          | :forbidden
          | :not_placed
          | :not_at_gate
          | :not_escalated
          | :not_approver
          | :not_earlier
          | :unknown_stage
          | :not_live
          | :stage_changed
          | {:outputs_missing, [String.t()]}
          | {:outputs_not_written, [String.t()]}
          | {:outputs_not_written, [String.t()], String.t()}
          | {:track_not_offered, String.t()}
          | {:track_not_offered, String.t(), String.t()}
          | {:track_skips_entered, String.t(), String.t()}
          | {:already_on, String.t()}
          | {:run_active, pos_integer}
          | Findings.refusal()
          | :store_unavailable
          | {:invalid, :note}
          | :note_missing
          | :not_found
          | :already_acted
          | :blank
          | :waits_for_person
          | :paused
          | :not_waiting
          | :other_work_item
          | :change_request_unwritable
          | :no_entry
          | :already_started
          | term

  @typedoc """
  What a person was shown that an accept starts: `version`, `entry` and `run` of
  `accept_starts/1`; and `returned`, the ids of the findings that the card lists of the
  later stage that returned the work item (`returned` of the escalation in `status/2`),
  which the accept accepts.
  """
  @type shown_start :: %{
          version: Ecto.UUID.t() | nil,
          entry: String.t() | nil,
          run: {:run, String.t(), String.t()} | :none,
          returned: [Ecto.UUID.t()]
        }

  @typedoc """
  The stage the person acted on, as their page showed it: `expect_stage: stage_id`,
  required. An action on a work item that is no longer in that stage, or that names
  none, changes nothing and returns `{:error, :stage_changed}`. `track` is the id of the
  track an approval chooses (`approve/4`, `confirmed/3`); nil, or no `track`, for the
  default. `trail` is more details for the act's entry in the audit trail
  (`resolve_escalation/5`). `start` is what the person was shown that the accept starts
  and accepts (`t:shown_start/0`). An accept that now reads another of them is refused with
  `{:error, :stage_changed}` (`resolve_escalation/5`). A `version` of nil, where the person
  was shown no accept read, is not checked. `comments` writes the comments that a request for changes stands
  for (`request_changes/5`). `answers` is the answers by question id that an approval saves
  first, and `attempt` the take in's latest run as the page read it (`approve/4`).
  """
  @type expect :: [
          expect_stage: String.t(),
          track: String.t() | nil,
          criteria: [String.t()],
          trail: %{String.t() => term},
          start: shown_start,
          comments: (WorkItem.t(), boolean -> {:ok, [String.t()]} | {:error, term}),
          answers: [%{String.t() => String.t() | nil}],
          attempt: pos_integer | nil,
          now: DateTime.t()
        ]

  # on?/0 is whether the workflow model is on for the instance.
  @doc false
  @spec on?() :: boolean
  def on?, do: Features.on?(:workflow_model)

  # topic/1 is the PubSub topic of one work item's stage, by the work item or its public
  # id: `{:stage_changed, public_id}` arrives there, and nothing else.
  @doc false
  @spec topic(WorkItem.t() | String.t()) :: String.t()
  def topic(%WorkItem{public_id: public_id}), do: topic(public_id)
  def topic(public_id) when is_binary(public_id), do: "stages:work_item:" <> public_id

  # subscribe/1 subscribes the caller to the work item's stage (`topic/1`).
  @doc false
  @spec subscribe(WorkItem.t() | String.t()) :: :ok | {:error, term}
  def subscribe(work_item), do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(work_item))

  ## Hand-over points

  # take_in/3 places the work item `id`, locked by the caller's transaction, at take in
  # `take_in` in the first stage of `version`, starts it and writes the row of its process
  # (`process_row!/2`): `{:ok, run}`, nil when the stage waits. `version` is the one
  # `take_in_version/1` read for the take in, so the check and the take in read one
  # version; nil reads the workspace's current version. The caller holds the table of
  # machine types from before it reads the version (`Apiary.MachineTypes.hold/0`), so no
  # key change commits between that read and the commit.
  @doc false
  @spec take_in(Ecto.UUID.t(), pos_integer, Processes.Version.t() | nil) ::
          {:ok, DispatchRun.t() | nil} | {:error, :store_unavailable}
  def take_in(id, take_in, version \\ nil) when is_binary(id) and is_integer(take_in) do
    in_transaction!()
    work_item = unpick!(%{lock!(id) | take_in: take_in})
    version = version || Processes.current(Repo.get!(Workspace, work_item.workspace_id))
    first = take_in_stage(version)
    :ok = close_open(work_item, :close, nil, nil)
    :ok = runner_move!(work_item, version, work_item.stage_id, first["id"])
    {work_item, run} = enter_locked(work_item, version, first)
    :ok = process_row!(work_item.id, version)
    tell_now(work_item)
    {:ok, run}
  rescue
    Apiary.Stages.QuestionsUnreadable -> questions_unreadable()
  end

  # start_run/3 starts take in `take_in` of the work item `id` with no stage: it queues the
  # take in's start run, a run of the process that `start_entry/1` gives, whose
  # `dispatch_runs.stage_id` is
  # nil. The work item is exploring, in no stage, until a stage is picked for it. `{:ok,
  # run}`; or, with nothing written, `{:error, :no_start_stage}` where no stage of
  # `version` after the first has a workflow (`start_stages/1`): there is no stage to
  # pick, and Take in is not offered for such a process; and `{:error, :no_entry}` where
  # there is no such process. The caller's transaction holds the table of machine types
  # from before it read `version` (`start_version/1`), as for `take_in/3`, and wrote the
  # work item. This locks it, closes an open escalation that it had, and, where the take
  # in before this one left it in a stage, records the move out of that stage as
  # `take_in/3` does. The workflow model is on.
  @doc false
  @spec start_run(Ecto.UUID.t(), pos_integer, Processes.Version.t()) ::
          {:ok, DispatchRun.t()} | {:error, :no_start_stage | :no_entry}
  def start_run(id, take_in, %Processes.Version{} = version)
      when is_binary(id) and is_integer(take_in) do
    in_transaction!()
    work_item = %{lock!(id) | take_in: take_in}

    case start_stages(version) != [] && start_entry(Repo.get!(Workspace, work_item.workspace_id)) do
      false ->
        {:error, :no_start_stage}

      nil ->
        {:error, :no_entry}

      entry ->
        :ok = close_open(work_item, :close, nil, nil)
        :ok = runner_move!(work_item, version, work_item.stage_id, explore_stage_in(version))
        work_item = unplace!(work_item)
        run = queue_entry!(work_item, version, nil, entry)
        tell_now(work_item)
        {:ok, run}
    end
  end

  # start_stages/1 is the ids of the stages of the process version `version` where a take
  # in may start at a later stage (`start_at/4`), in the order of its document: each stage
  # with a workflow in its sequence but the document's first stage, which every take in
  # enters.
  @doc false
  @spec start_stages(Processes.Version.t()) :: [String.t()]
  def start_stages(%Processes.Version{document: %{"stages" => [_first | rest]}}),
    do: for(stage <- rest, Runner.workflows(stage) != [], do: stage["id"])

  def start_stages(%Processes.Version{} = version) do
    case take_in_process(version) do
      %{"start_stage" => %{"from" => from, "default" => default}} ->
        [default | List.delete(from, default)]

      _none ->
        []
    end
  end

  # first_start_stage/1 is the one of `start_stages/1` that comes first in the process, as
  # the first of them can be the process's default, a later stage; nil for none. A start at
  # a stage passes over the stages before it, so the program of a member starts at no other
  # one: by a decision (`ApiaryWeb.WorkItemLive.Decision`) or by the verdict of a start run
  # (`start_pick/3`).
  @doc false
  @spec first_start_stage(Processes.Version.t()) :: String.t() | nil
  def first_start_stage(%Processes.Version{} = version) do
    ids = start_stages(version)
    Enum.find_value(Processes.stages(version), &(&1["id"] in ids && &1["id"]))
  end

  # start_at/4 starts take in `take_in` of the work item `id`, locked by the caller's
  # transaction, at the stage `stage_id` of `version`, one of `start_stages/1`, as Take in
  # does where no process is set for a start run (`start_run/3`): the work
  # item gets the stage as `start_stage_id`, with no `start_reason`, each stage before it
  # is passed over whole with the reason `started_later` (`Apiary.Stages.Skip`), and the
  # stage starts as a stage entered does, which may queue its run. The caller holds the
  # table of machine types from before it read `version`, as for `take_in/3`.
  # `{:ok, work_item}`, or `{:error, :not_start_stage}` with nothing written, and
  # `{:error, :store_unavailable}` where the newest questions cannot be read.
  @doc false
  @spec start_at(Ecto.UUID.t(), pos_integer, Processes.Version.t(), String.t()) ::
          {:ok, WorkItem.t()} | {:error, :not_start_stage | :store_unavailable}
  def start_at(id, take_in, %Processes.Version{} = version, stage_id)
      when is_binary(id) and is_integer(take_in) do
    in_transaction!()
    work_item = %{lock!(id) | take_in: take_in}

    if stage_id in start_stages(version) do
      :ok = close_open(work_item, :close, nil, nil)
      :ok = runner_move!(work_item, version, work_item.stage_id, stage_id)
      {work_item, _run} = start_locked(work_item, version, stage_id, nil)
      tell_now(work_item)
      {:ok, work_item}
    else
      {:error, :not_start_stage}
    end
  rescue
    Apiary.Stages.QuestionsUnreadable -> questions_unreadable()
  end

  # start_at/3 is a member's start of the work item at the stage `stage_id`, once its start
  # run (`start_run/3`) ended with no stage picked: the same as `start_at/4`, with the
  # right to take a work item in. Refused: `:not_found`, `:forbidden`, `:not_live`;
  # `:placed` for a work item in a stage; `:run_active` while a run of it has not ended;
  # `:not_start_stage`; `:store_unavailable`.
  @doc false
  @spec start_at(Scope.t(), WorkItem.t(), String.t()) ::
          {:ok, WorkItem.t()}
          | {:error,
             :not_found
             | :forbidden
             | :not_live
             | :placed
             | :run_active
             | :not_start_stage
             | :store_unavailable}
  def start_at(%Scope{} = scope, %WorkItem{id: id}, stage_id) do
    by_member(fn ->
      transact(fn ->
        # As for a take in, the table of machine types is held before the version is read.
        :ok = MachineTypes.hold()

        with {:ok, id} <- Ecto.UUID.cast(id),
             {:ok, workspace} <- workspace(scope),
             %WorkItem{} = found <- in_workspace(workspace, id),
             :ok <- Access.authorize(scope, :"work_item.take_in", workspace),
             work_item = lock!(found.id),
             :ok <- live(work_item),
             :ok <- startable(work_item),
             nil <- active_run(work_item),
             version = Processes.version_for(work_item),
             true <- stage_id in start_stages(version) do
          {work_item, _run} = start_locked(work_item, version, stage_id, nil)
          {:ok, _entry} = audit(scope, work_item, "move", %{"stage_id" => stage_id})
          {:ok, work_item}
        else
          :error -> {:error, :not_found}
          nil -> {:error, :not_found}
          %DispatchRun{} -> {:error, :run_active}
          false -> {:error, :not_start_stage}
          {:error, _reason} = refused -> refused
        end
      end)
    end)
  end

  # The work item in no stage whose take in has a start run.
  defp startable(%WorkItem{stage_id: nil} = work_item),
    do: if(taken_in_by_start_run?(work_item), do: :ok, else: {:error, :placed})

  defp startable(%WorkItem{}), do: {:error, :placed}

  # start_locked/4 starts the work item, locked and in no stage, at the stage `stage_id` of
  # `version`: it writes the stage and `reason` (nil for none) as the take in's start, a
  # record `started_later` of each stage before it, enters the stage (`enter_locked/4`),
  # whose result it gives, and writes the row of its process (`process_row!/2`).
  defp start_locked(work_item, version, stage_id, reason) do
    fields = [start_stage_id: stage_id, start_reason: reason]
    {1, _rows} = Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: fields)
    work_item = struct!(work_item, fields)

    stages = (Processes.process_of(version, stage_id) || %{})["stages"] || []

    for stage <- Enum.take_while(stages, &(&1["id"] != stage_id)) do
      skip!(work_item, version, stage, %{
        workflow: nil,
        entry: nil,
        loop_entry: nil,
        round: 1,
        input: nil,
        track: nil,
        negated: false,
        reason: "started_later"
      })
    end

    result = enter_locked(work_item, version, Processes.run_stage(version, stage_id))
    :ok = process_row!(work_item.id, version)
    result
  end

  # process_row!/2 keeps the work item's place in the row of its taken-in process
  # (`Apiary.WorkItems.WorkItemProcess`, `work_items.taken_in_work_item_process_id`): the
  # live row of the process of `version` that has its stage, made where the work item has
  # none, holds the place, and the work item names it. The place is the one the work item
  # `id`'s row holds, or, for a work item given whole, the one it carries, as an undo puts
  # it back. The rows of other processes stay. A work item in no stage, and the work item
  # `id` with a nil `version`, keeps no row, and `version` is then not read.
  @doc false
  @spec process_row!(Ecto.UUID.t() | WorkItem.t(), Processes.Version.t() | nil) :: :ok
  def process_row!(id, nil) when is_binary(id) do
    Repo.delete_all(from p in WorkItemProcess, where: p.work_item_id == ^id)
    point!(id, nil)
  end

  def process_row!(id, version) when is_binary(id),
    do: process_row!(at_row(Repo.get!(WorkItem, id)), version)

  def process_row!(%WorkItem{id: id} = work_item, version) do
    case work_item.stage_id && Processes.process_id(version, work_item.stage_id) do
      nil ->
        process_row!(id, nil)

      process_id when work_item.state == :closed or work_item.stage_state == :done ->
        point!(id, done_row!(work_item, process_id))

      process_id ->
        point!(id, put_row!(work_item, process_id).id)
    end
  end

  # The row of a work item that finished or was closed, whose process ended, as an undo
  # of a take in again puts it back: its newest ended row of `process_id`, with the work
  # item's place, and no live row of that process; a new ended row where it has none.
  defp done_row!(%WorkItem{id: id} = work_item, process_id) do
    rows = from p in WorkItemProcess, where: p.work_item_id == ^id and p.process_id == ^process_id
    Repo.delete_all(from p in rows, where: is_nil(p.ended_at))
    place = Map.take(work_item, WorkItemProcess.place_fields())

    case Repo.one(
           from p in rows, where: not is_nil(p.ended_at), order_by: [desc: p.ended_at], limit: 1
         ) do
      %WorkItemProcess{} = row ->
        row |> Ecto.Changeset.change(place) |> Repo.update!()
        row.id

      nil ->
        put_row!(work_item, process_id, ended_at: DateTime.utc_now()).id
    end
  end

  # The work item `id` names the row `row_id` as its taken-in process's (nil for none).
  defp point!(id, row_id) do
    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^id),
        set: [taken_in_work_item_process_id: row_id]
      )

    :ok
  end

  # The work item's live row of the process `process_id`, made where it has none, with
  # the place the work item has, and `fields` besides.
  defp put_row!(work_item, process_id, fields \\ []) do
    %WorkItemProcess{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      process_id: process_id
    }
    |> struct!(Map.take(work_item, WorkItemProcess.place_fields()))
    |> struct!(fields)
    |> Repo.insert!(
      on_conflict:
        {:replace, WorkItemProcess.place_fields() ++ Keyword.keys(fields) ++ [:updated_at]},
      conflict_target:
        {:unsafe_fragment,
         "(work_item_id, process_id) WHERE work_item_id IS NOT NULL AND ended_at IS NULL"},
      returning: [:id]
    )
  end

  # place_row!/2 writes the place of `work_item` to the row of its taken-in process, where
  # the runner keeps it: the process id the version gives its stage, `process_id`, re-keys
  # the row, as for a version made current with another id for that process, and nil, a
  # stage the version has no more, keeps the row's id. A work item with no such row, or
  # whose taken-in process ended, as a take in again finds it, gets a new one, which it
  # names (`process_row!/2`). A work item at the row of another process (`at_row/2`)
  # writes that row while it goes on, and names nothing.
  defp place_row!(work_item, process_id) do
    if side?(work_item), do: side_row!(work_item), else: taken_in_row!(work_item, process_id)
  end

  defp side_row!(work_item) do
    fields = Map.to_list(Map.take(work_item, WorkItemProcess.place_fields()))

    Repo.update_all(
      from(p in WorkItemProcess, where: p.id == ^work_item.process_row_id and is_nil(p.ended_at)),
      set: fields ++ [updated_at: DateTime.utc_now()]
    )

    :ok
  end

  defp taken_in_row!(work_item, process_id) do
    row_id =
      Repo.one!(
        from w in WorkItem, where: w.id == ^work_item.id, select: w.taken_in_work_item_process_id
      )

    case row_id && Repo.get(WorkItemProcess, row_id) do
      %WorkItemProcess{ended_at: nil} = row ->
        keyed = if process_id, do: [process_id: process_id], else: []
        fields = Map.to_list(Map.take(work_item, WorkItemProcess.place_fields())) ++ keyed

        {1, _rows} =
          Repo.update_all(from(p in WorkItemProcess, where: p.id == ^row.id),
            set: fields ++ [updated_at: DateTime.utc_now()]
          )

        :ok

      _none when is_binary(process_id) ->
        point!(work_item.id, put_row!(work_item, process_id).id)

      _none ->
        :ok
    end
  end

  # The work item with no stage of a start (`start_at/4`), as a take in again leaves it.
  defp unpick!(work_item) do
    fields = [start_stage_id: nil, start_reason: nil]
    {1, _rows} = Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: fields)
    struct!(work_item, fields)
  end

  # start_entry/1 is the process of the workspace's `qory.process/v2` file that a start
  # run (`start_run/3`) runs: the one that the taken-in process's `start_stage` names in
  # `picked_by`, with a workflow, as `Apiary.Processes.start_entries/1` gives it; nil for
  # none.
  @doc false
  @spec start_entry(Workspace.t()) :: map | nil
  def start_entry(%Workspace{} = workspace) do
    with {version, entries} <- file_entries(workspace) do
      picked_by = get_in(take_in_process(version) || %{}, ["start_stage", "picked_by"])
      Enum.find(entries, &(&1["id"] == picked_by and is_binary(&1["workflow"])))
    end
  end

  # declared_access/2 is the access level that the workflow `workflow` declares in the
  # Qory harness of the work item's workspace (`Apiary.Processes.qory_workflow_levels/1`):
  # a run of it gets no higher one. Nil where it is not known before a run: for another
  # harness, a stack that does not list the workflow, and no workflow.
  @doc false
  @spec declared_access(WorkItem.t(), String.t() | nil) :: :read | :write_no_push | :write | nil
  def declared_access(%WorkItem{workspace_id: workspace_id}, workflow) when is_binary(workflow) do
    workspace = Repo.get!(Workspace, workspace_id)

    case Apiary.Stacks.Sources.chosen(workspace) do
      %{choice: :qory} = qory ->
        Map.get(Processes.qory_workflow_levels(qory), workflow)

      _other ->
        nil
    end
  end

  def declared_access(%WorkItem{}, nil), do: nil

  # start_version/1 is the process version that a take in with no stage enters
  # (`start_run/3`): as for `take_in_version/1`, the trial a member picked for the act, else
  # the workspace's current one. Its first stage may have no workflow.
  @doc false
  @spec start_version(Workspace.t()) :: Processes.Version.t()
  def start_version(%Workspace{} = workspace),
    do: Processes.act_version(workspace.id) || Processes.current(workspace)

  # start_run?/1 is whether `run` is a start run (`start_run/3`): a run of a process that
  # starts besides at take in, with no stage.
  @doc false
  @spec start_run?(DispatchRun.t()) :: boolean
  def start_run?(%DispatchRun{stage_id: nil, list_entry_id: id}), do: is_binary(id)
  def start_run?(%DispatchRun{}), do: false

  # start_points/1 is why the start run (`start_run/3`) of a live work item that is in no
  # stage ended with no stage picked, as points (`Apiary.Stages.Points`): those of the
  # verdict it stored, [] for a verdict with none, or why it stopped. A run that stopped on
  # a fault in Qory has why it stopped, whatever it stored (`paused_escalate/3`). A run
  # that did not stop and stored no verdict has the point of one with no verdict. nil for
  # any other work item, as one whose start run has not ended, or whose end is not settled
  # yet.
  @doc false
  @spec start_points(WorkItem.t()) :: [Points.t()] | nil
  def start_points(%WorkItem{id: id}) do
    with %WorkItem{state: :exploring, stage_id: nil} = work_item <- at_row(Repo.get(WorkItem, id)),
         %DispatchRun{state: :ended} = run <- take_in_run(work_item),
         true <- start_run?(run),
         true <- run.end_cause != :run_ended or run.result_outcome != nil do
      start_points(work_item, run)
    else
      _other -> nil
    end
  end

  defp start_points(work_item, run) do
    state = with %Session{state: state} <- newest_reported(sessions(run)), do: state
    verdict = run |> start_verdict() |> counted_verdict(run) |> counted_verdict(state)

    case {paused_escalate(verdict, run, work_item), stopped?(run)} do
      {{:stopped, points}, _stopped} ->
        points

      {{:verdict, kind, points}, _stopped} when kind != nil ->
        shown_answers(work_item, run, kind, points || [])

      {_none, true} ->
        stopped_points(run, work_item)

      {_none, false} when state in ["failed", "cancelled"] ->
        Points.run_stopped(StopCause.no_result(), nil)

      {_none, false} ->
        Points.no_verdict()
    end
  end

  # The verdict that a start run stored in its session, where it ended by its
  # exit and no member cancelled it; nil for none, and for a file the store cannot read.
  defp start_verdict(%DispatchRun{end_cause: :run_ended} = run) do
    with false <- Cancel.dispatch_run_cancelled?(run),
         %{} = version <- Artifacts.newest_of_run(run, "verdict", "main"),
         {:ok, %{} = document} <- Artifacts.stored_json(version) do
      {:verdict, verdict(document["verdict"]), points(document["points"])}
    else
      _none -> nil
    end
  end

  defp start_verdict(%DispatchRun{}), do: nil

  # `points` as `open_points/2` gives them; as they are where the questions cannot be read.
  defp shown_answers(work_item, run, kind, points) do
    {:verdict, _kind, points} =
      open_points({:verdict, kind, points}, open_questions(work_item, run))

    points
  rescue
    Apiary.Stages.QuestionsUnreadable -> points
  end

  # The work item in no stage and with no start (`start_at/4`), and in no process
  # (`Apiary.WorkItems.WorkItemProcess`).
  defp unplace!(work_item) do
    fields = [start_stage_id: nil, start_reason: nil]
    {1, _rows} = Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: fields)
    :ok = process_row!(work_item.id, nil)
    :ok = Apiary.Artifacts.Handover.sync(work_item.id)

    struct!(work_item,
      start_stage_id: nil,
      start_reason: nil,
      stage_id: nil,
      stage_state: nil,
      stage_round: nil,
      stage_entered_at: nil,
      stage_entry: nil,
      loop_entry: nil,
      stage_loop_rounds: %{}
    )
  end

  # pick/2 is the trial version with the number `number` of the scope's workspace, for a
  # member who picks it for the run an act starts (`in_version/2`): it needs
  # `process.edit`, as a trial can have no gate. `:not_a_trial` for any other number.
  @doc false
  @spec pick(Scope.t(), pos_integer) ::
          {:ok, Processes.Version.t()} | {:error, :not_a_trial | term}
  def pick(%Scope{} = scope, number) when is_integer(number) do
    with {:ok, workspace} <- workspace(scope),
         :ok <- Access.authorize(scope, :"process.edit", workspace) do
      case Enum.find(Processes.trials(workspace), &(&1.number == number)) do
        nil -> {:error, :not_a_trial}
        trial -> {:ok, trial}
      end
    end
  end

  # in_version/2 runs `fun`, a member's act, such as `approve/4` or a take in, or a read of
  # what one starts, such as `starts_in/4`, in the trial `version` the member picked
  # (`pick/2`): the run it starts is of that version. Without it an act is in the
  # workspace's current version. A run that Apiary starts by itself is in the version of
  # `Apiary.Processes.version_for/1`.
  @doc false
  @spec in_version(Processes.Version.t() | :current, (-> result)) :: result when result: var
  defdelegate in_version(version, fun), to: Processes

  # What a person's act that runs in its caller's transaction gives where the newest
  # questions cannot be read (`take_in/3`, `next_run/2`): the store's error.
  # The caller's transaction ends with it, so what the act wrote before the read rolls
  # back, and its page shows the store's words.
  defp questions_unreadable, do: {:error, :store_unavailable}

  # next_run/2 runs the next round of the stage of the work item `id`, locked by the
  # caller's transaction: after answers, or a send of the review comments while the
  # questions wait, the same workflow; after an escalation or a run that stopped, another
  # round; at the gate, after a send of the review comments on the stage's outputs, another
  # round from where the stage's sequence runs again (`Apiary.Stages.Runner.step/4`). In a
  # stage with the condition `{feedback: new}`, another round while a member's feedback is
  # unhandled, and answers that resolve an open escalation or come with a comment or a
  # reply, start the stage again at its first entry (`Runner.feedback_entry?/3`).
  # `{:ok, run}`; `{:ok, nil}` when such feedback starts the stage again and the stage
  # waits for a workflow, so the member's feedback is kept, and where the answer to a
  # question of a run of a process that starts besides at take in (`go_on/4`) starts no
  # run; `{:error,
  # :store_unavailable}` where the newest questions, or a file that the round needs, such
  # as the proposal's `targets.json` (`settled!/3`), cannot be read; `{:error,
  # :not_waiting}` when any other round waits for a workflow, where the process has the
  # stage no more, and for a work item in no stage whose start run (`start_run/3`) ended;
  # `:not_placed` for any other work item the runner did not place.
  # With `row`, the id of a row of another process than the taken-in one, the round is
  # that row's (`at_row/2`).
  @doc false
  @spec next_run(Ecto.UUID.t(), pos_integer, Ecto.UUID.t() | nil) ::
          {:ok, DispatchRun.t() | nil}
          | {:error, :not_waiting | :store_unavailable}
          | :not_placed
  def next_run(id, take_in, row \\ nil) when is_binary(id) and is_integer(take_in) do
    by_member(fn ->
      in_transaction!()
      work_item = %{lock!(id, row) | take_in: take_in}

      with {:ok, version, stage} <- placed(work_item) do
        {event, escalation} = next_event(work_item)
        paused = match?({:another_round, _cause}, event) and paused_escalation?(escalation)
        question = list_question(work_item, escalation)
        if escalation, do: :ok = resolve!(escalation, :another_round, nil, nil)
        answer = %{escalation_answer: escalation_answer?(event, escalation)}

        {work_item, run} =
          if question,
            do: go_on(work_item, version, stage, question),
            else:
              apply_event(
                work_item,
                version,
                stage,
                event,
                nil,
                Map.put(answer, :paused, paused)
              )

        tell_now(work_item)

        cond do
          run ->
            {:ok, run}

          question != nil ->
            {:ok, nil}

          work_item.stage_state == :waiting_workflow and
              Runner.feedback_entry?(
                stage,
                event,
                Map.merge(facts(work_item, version, stage), answer)
              ) ->
            {:ok, nil}

          true ->
            {:error, :not_waiting}
        end
      else
        :not_placed ->
          if work_item.stage_id || taken_in_by_start_run?(work_item),
            do: {:error, :not_waiting},
            else: :not_placed
      end
    end)
  rescue
    _unreadable in [Apiary.Stages.QuestionsUnreadable, Apiary.Stages.DeliveryUnreadable] ->
      {:error, :store_unavailable}
  end

  # taken_in_by_start_run?/1 is whether the newest run of the work item's take in is its
  # start run (`start_run/3`).
  @doc false
  @spec taken_in_by_start_run?(WorkItem.t()) :: boolean
  def taken_in_by_start_run?(%WorkItem{} = work_item) do
    case take_in_run(work_item) do
      nil -> false
      run -> start_run?(run)
    end
  end

  # The newest run of the work item's take in, nil for none.
  defp take_in_run(%WorkItem{id: id, take_in: take_in}) do
    Repo.one(
      from r in DispatchRun,
        where: r.work_item_id == ^id and r.take_in == ^take_in,
        order_by: [desc: r.attempt],
        limit: 1
    )
  end

  # The event of the next round `next_run/2` runs, with the open escalation it resolves as
  # another round, or nil for none.
  defp next_event(%WorkItem{stage_state: :waiting_answers} = work_item),
    do: {:answered, open_escalation(work_item)}

  defp next_event(%WorkItem{stage_state: :escalated} = work_item) do
    case open_escalation(work_item) do
      %Escalation{cause: cause} = escalation -> {{:another_round, cause}, escalation}
      nil -> {{:another_round, :run_stopped}, nil}
    end
  end

  # A send of the review comments at the gate: at the end of the sequence, another round
  # runs it again, its last loop for a stage with one, else from its start. A run that stopped
  # runs another round too.
  defp next_event(%WorkItem{}), do: {{:another_round, :run_stopped}, nil}

  # Whether `event`, with the open `escalation`, is answers that resolve an escalation of
  # the stage (`Runner`, `facts.escalation_answer`). One whose points are all those of a
  # run of a process that starts besides at take in is none: they joined the stage's
  # questions.
  defp escalation_answer?(:answered, %Escalation{points: points}),
    do: not Points.side_workflow?(points)

  defp escalation_answer?(_event, _escalation), do: false

  # hold_work_item/1 locks the work item of the run of the queue `dispatch_run_id`
  # `FOR UPDATE`, before the run is locked, in the order every path keeps.
  @doc false
  @spec hold_work_item(Ecto.UUID.t()) :: :ok
  def hold_work_item(dispatch_run_id) when is_binary(dispatch_run_id) do
    case Repo.one(from d in DispatchRun, where: d.id == ^dispatch_run_id, select: d.work_item_id) do
      nil -> :ok
      work_item_id -> lock!(work_item_id) && :ok
    end
  end

  # run_ended/1 acts on the end of the run of the queue `run`, or its id, inside the
  # caller's transaction, which locked its work item `FOR UPDATE` before the run of the
  # queue (`hold_work_item/1`, or `Apiary.Dispatches.RunEnd.hold/1`, or
  # `Apiary.Environments.hold_build/4` for the runs a build held): when the run is the
  # newest of its work item's stage, the stage is running, and what the run gave is
  # known. The work items to tell once the transaction commits
  # (`Apiary.Dispatches.broadcast/1`). A run of a process other than the taken-in one
  # steps that process's row (`at_row/2`).
  @doc false
  @spec run_ended(DispatchRun.t() | Ecto.UUID.t()) :: [Apiary.Dispatches.Settle.told()]
  def run_ended(%DispatchRun{id: id}), do: run_ended(id)

  def run_ended(id) when is_binary(id) do
    in_transaction!()

    with %DispatchRun{state: :ended, step: "workflow", work_item_id: work_item_id} = run
         when is_binary(work_item_id) <- Repo.get(DispatchRun, id),
         %WorkItem{} = work_item <- lock!(work_item_id, run.work_item_process_id),
         true <- is_binary(work_item.stage_id) do
      :ok = close_starts(work_item, run)

      told =
        case {current_run?(work_item, run), placed(work_item)} do
          {true, _placed} ->
            step_ended(work_item, run) ++ read_comment(work_item_id, run)

          {false, {:ok, version, stage}} ->
            read_note(work_item, version, stage, run, [:request_changes, :comment])

          {false, :not_placed} ->
            []
        end

      # After a note that starts the next run of the process, and before an event, which
      # starts one only within the process's rounds.
      :ok = start_ended!(work_item, run)
      Enum.uniq(told ++ read_named(work_item_id) ++ read_facts(work_item, run))
    else
      _other -> []
    end
  end

  # A member's start of a process closes where the work item's newest run stopped:
  # it failed, was cancelled or lost (`stopped?/1`), but not where it was taken out of the
  # queue to be queued again. A start that a run of its process was queued for closes at
  # that run's end too, whether or not a session of it ran. The member sees the run and
  # starts again; nothing retries.
  defp close_starts(work_item, run) do
    cond do
      run.take_in != work_item.take_in or run.end_cause in [:released, :superseded] ->
        :ok

      # A run of another process than the taken-in one steps that process's row alone: it
      # closes no member's start.
      is_binary(run.work_item_process_id) ->
        :ok

      # A run that a member cancelled closes only the starts with a time after the cancel: a
      # cancel in the browser closed the others (`Apiary.Runs.cancel/2`), and a take over
      # keeps them for the member. The time of a start by another process's result is when
      # the session with that result started (`then_start/7`), so one made after the cancel
      # can have an earlier time, and goes on.
      newest_run?(run) and stopped?(run) ->
        cancelled = if on?(), do: Cancel.cancelled_run(run)
        since = cancelled && cancelled.cancel_requested_at
        MemberStart.close([work_item.id], DateTime.utc_now(), since)

      # A newer run of the same start reads its starts (`conflict_run!/4`).
      process_run?(run) and not newest_run?(run) ->
        :ok

      is_binary(run.list_entry_id) ->
        MemberStart.session_ended(work_item, run.list_entry_id, run.queued_at, false)

      true ->
        :ok
    end
  end

  defp step_ended(work_item, run) do
    with {:ok, result, run_facts} <- run_result(work_item, run),
         :ok <- run_read_comments!(work_item, run, result),
         {:ok, at, run_id, result, run_facts} <-
           with_targets(work_item, run, result, run_facts) do
      at |> ended({:run, result}, run_id, run_facts) |> told()
    else
      _unsettled -> []
    end
  end

  # The rank of a run that passed (`rank/6`).
  @passed_rank 3

  # What steps the stage once `run`, a run of a stage after Explore, gave `result`: the
  # result of the run of each target that the stage runs in now (`stage_targets/3`) at
  # the entry of `run`, once each has one, as `{:ok, work_item, run_id, result, facts}`,
  # the work item at the place that the result steps; `:wait` while one has none. The
  # result that steps is the one that stops the stage first (`rank/6`): a stop, questions
  # or `escalate`, then `changes-requested`, then no verdict, then `passed`; of equal ones,
  # that of the earliest place, where every run that starts again starts, then in the order
  # of the targets. `facts` lists as `:returned_runs` the other runs that did not pass,
  # which return with it (`returned!/6`), so a target whose run gave no verdict runs again
  # too. Any other run steps the stage alone. `answered?` is as `run_result/3` has it.
  defp with_targets(work_item, run, result, facts, answered? \\ false) do
    with true <- target_run?(run),
         {:ok, version, stage} <- placed(work_item),
         [_ | _] = others <- other_targets(work_item, version, stage, run) do
      results =
        for other <- others do
          case other_result(work_item, other, answered?) do
            {:ok, result, facts} -> {other, result, facts}
            _none -> :wait
          end
        end

      if :wait in results do
        :wait
      else
        all =
          for {r, result, facts} <- [{run, result, facts} | results] do
            at = if shared_stage(r), do: at_run_place(work_item, r), else: work_item
            {r, at, result, facts, rank(work_item, version, stage, r, result, facts)}
          end

        {first, at, result, facts, _rank} =
          Enum.min_by(all, fn {r, at, _result, _facts, rank} ->
            {rank, at.stage_entry, at.loop_entry || 0, r.attempt}
          end)

        returned =
          for {r, _, _, _, rank} <- all, r.id != first.id and rank < @passed_rank, do: r.id

        {:ok, at, first.id, result, Map.put(facts, :returned_runs, returned)}
      end
    else
      _one -> {:ok, work_item, run.id, result, facts}
    end
  end

  # The newest run, at the entry of `run`, of each other target that the stage runs in now,
  # in any round: a target whose run did not ask the questions that the answers answer
  # keeps its run's result while the run that asked runs again (`asked_place/2`). The runs
  # of a stage with `shared_run: true` each run the stage's entries, and one that continues
  # a paused run starts at a later entry: there, the newest run of the stage.
  defp other_targets(work_item, version, stage, run) do
    targets = stage_targets(work_item, version, stage) -- [run.target_id]

    from(d in DispatchRun,
      where: d.work_item_id == ^run.work_item_id and d.take_in == ^run.take_in,
      where: is_nil(d.work_item_process_id) and not is_nil(d.stage_entry),
      where: d.target_id in ^Enum.reject(targets, &is_nil/1),
      distinct: d.target_id,
      order_by: [asc: d.target_id, desc: d.attempt]
    )
    |> Repo.all()
    |> Enum.filter(
      if shared_stage(run),
        do: &(&1.stage_id == run.stage_id),
        else:
          &({&1.stage_id, &1.stage_entry, &1.loop_entry, &1.workflow} ==
              {run.stage_id, run.stage_entry, run.loop_entry, run.workflow})
    )
  end

  # Whether `run` is a run of a stage with `shared_run: true` that steps the stage together
  # with the runs of other targets (`with_targets/4`). Such a run steps from session to
  # session at its place (`at_run_place/2`), whatever the other runs do, and its end steps
  # the stage.
  defp beside?(work_item, version, stage, run),
    do:
      shared_stage(run) != nil and target_run?(run) and
        other_targets(work_item, version, stage, run) != []

  # `work_item` at the place of `run`, a run of a stage with `shared_run: true`: that of its
  # newest session, else where it starts. The work item keeps one place, that of the run
  # that stepped last, so the runs of several targets each read theirs here. The rounds of
  # the loops that the run left are those of its sessions, and of the sessions of the runs
  # it continues; those of the loops before them are the work item's.
  defp at_run_place(work_item, run) do
    at = newest_stage_session(run) || run
    [%{stage_entry: start} | _later] = runs = continued(run)

    before =
      Map.filter(loop_rounds(work_item.stage_loop_rounds), fn {entry, _round} ->
        entry < start
      end)

    left =
      for run <- runs,
          session <- sessions(run),
          is_integer(session.loop_entry) and session.stage_entry < at.stage_entry,
          into: before,
          do: {session.stage_entry, session.round}

    %{
      work_item
      | stage_entry: at.stage_entry,
        loop_entry: at.loop_entry,
        stage_round: at.round,
        stage_workflow: at.workflow,
        stage_loop_rounds: left
    }
  end

  # `run` after the runs it continues, the first one first.
  defp continued(%DispatchRun{continues_id: id} = run) when is_binary(id),
    do: continued(Repo.get!(DispatchRun, id)) ++ [run]

  defp continued(run), do: [run]

  # What the run of another target gave: once it ended, or once its entry ended while it
  # goes on (`entry_ended?/1`).
  defp other_result(work_item, %DispatchRun{state: :ended} = run, answered?),
    do: run_result(work_item, run, answered?)

  defp other_result(work_item, run, answered?) do
    if entry_ended?(run),
      do: read_result(work_item, %{run | explore: explore_run?(run)}, answered?),
      else: :wait
  end

  # How soon the result of `run` stops the stage, lowest first (`with_targets/4`). A run of
  # a stage with `shared_run: true` ends at a place that the other targets' runs may not be
  # at, so what its result does there counts: one that ends the sequence counts as passed,
  # also `changes-requested` at a loop's round limit with no blocking finding open, and one
  # after which the sequence goes on, as of a run that ended early, as no verdict.
  defp rank(work_item, version, stage, run, result, facts) do
    if shared_stage(run) do
      at = at_run_place(work_item, run)
      facts = at |> facts(version, stage, target_id: run.target_id) |> Map.merge(facts)
      outcome = step(at, stage, {:run, result}, facts)

      cond do
        outcome.state == :at_gate or :approve in outcome.actions -> @passed_rank
        outcome.state in [:running, :waiting_workflow] -> 2
        true -> stops(result)
      end
    else
      stops(result)
    end
  end

  defp stops({:verdict, :passed, _points}), do: @passed_rank
  defp stops({:verdict, nil, _points}), do: 2
  defp stops({:verdict, :changes_requested, _points}), do: 1
  defp stops(_stop_questions_or_escalate), do: 0

  # Where a comment from outside that a member ran another round on starts no run of a
  # process that starts besides at take in: the stage runs, or waits for a person's
  # answer.
  @no_comment_run [:running, :escalated, :waiting_answers]

  # The end of a stage's run, `run`, once the stage stepped on its result: a comment from
  # outside that a member ran another round on (`comment_round/4`) while the run went on,
  # and that no session read, starts a run of a process that starts besides at take in
  # where the stage now lets one start (`read_note/5`).
  defp read_comment(id, run) do
    work_item = lock!(id)

    case placed(work_item) do
      {:ok, version, stage} -> read_note(work_item, version, stage, run, [:comment])
      :not_placed -> []
    end
  end

  # The end of `run` while the work item is in the run's stage: a note of one of `kinds`
  # that no session of the process with a `feedback` start handled
  # (`unhandled_feedback/3`), as the run failed or passed the process over, starts a run
  # of that process. A note of Request changes does so where the work item waits at the
  # stage's gate; a comment from outside that a member ran another round on, wherever the
  # act starts such a run (`comment_round/4`), so not while the stage runs or waits for a
  # person. A run that a member cancelled starts none, nor does a run that was queued for
  # that entry after the note, so a run that fails again and again starts no other: the
  # note waits for the next run.
  defp read_note(work_item, version, stage, run, kinds) do
    kinds = if work_item.stage_state == :at_gate, do: kinds, else: kinds -- [:request_changes]

    with %WorkItem{state: :exploring, stage_state: state} when state not in @no_comment_run <-
           work_item,
         [_ | _] <- kinds,
         true <- run.stage_id == stage["id"] and run.take_in == work_item.take_in,
         true <- newest_run?(run) and not Cancel.dispatch_run_cancelled?(run),
         %{"id" => id} <- feedback_entry(work_item, version, stage),
         unhandled = unhandled_feedback(work_item, stage, ranked_entries(work_item)),
         [_ | _] = notes <- Enum.filter(unhandled, &(&1.kind in kinds)),
         newest = latest(Enum.map(notes, & &1.inserted_at)),
         false <- run.list_entry_id == id and DateTime.after?(run.queued_at, newest),
         {:ok, _run} <- queue_fact_run(work_item, id, cause: {:feedback, nil}) do
      told(lock!(work_item.id))
    else
      _none -> []
    end
  end

  # The end of `run` starts a run for a fact that it left open and not handled
  # (`Apiary.Facts.Starter.run_ended/1`), unless the stage's step or a note started one.
  defp read_facts(work_item, run) do
    case Apiary.Facts.Starter.run_ended(run) do
      {:ok, _run} -> told(lock!(work_item.id))
      :none -> []
    end
  end

  # The work item after its newest run ended, with `event`, what the run gave: the stage
  # goes on in the workspace's current version, whichever version the run ran under. Where
  # that version has no such stage, nothing runs, and the work item waits for a person to
  # move it.
  # A row of another process than the taken-in one that the step ends at its last stage
  # starts what its `then` names (`process_then!/3`).
  defp ended(work_item, event, run_id, run_facts) do
    case place(work_item) do
      {:ok, version, stage} ->
        {work_item, _run} = apply_event(work_item, version, stage, event, run_id, run_facts)
        {:run, result} = event
        :ok = process_then!(work_item, result_outcome(result), run_id)
        work_item

      {:removed, version, _stage} ->
        wait_removed!(work_item, version)
    end
  end

  # renew_items/1 takes the open work items of the workspace to its current process
  # version, inside the transaction that makes a version current, which holds the
  # workspace: each run that waits is renewed (`renew_run/1`), and each change request
  # says whether it is handed over now (`Apiary.Artifacts.Handover.sync/1`). A run that a
  # machine has goes on as it is.
  @doc false
  @spec renew_items(Ecto.UUID.t()) :: :ok
  def renew_items(workspace_id) when is_binary(workspace_id) do
    in_transaction!()

    ids =
      Repo.all(
        from w in WorkItem,
          join: p in WorkItemProcess,
          on: p.id == w.taken_in_work_item_process_id,
          where: w.workspace_id == ^workspace_id and w.state == :exploring,
          where: not is_nil(p.stage_id),
          order_by: w.id,
          select: w.id
      )

    # Every work item is held before anything else is, as a run's end and a member's act
    # hold theirs first.
    work_items = Enum.map(ids, &lock!/1)
    Enum.each(work_items, &renew_waiting/1)
    Enum.each(ids, &(:ok = Apiary.Artifacts.Handover.sync(&1)))

    :ok
  end

  # renew_run/1 renews the run of the queue `id` where it waits on a process version that
  # is past or dropped, so it starts under the workspace's current version: its place, its
  # machine type and its harness are those of that version. Where the version's stage does
  # not run its workflow any more, the run ends and the stage starts again; where the
  # version has no such stage, the run ends and the work item waits for a person to move
  # it. A run of a process that starts besides at take in changes nothing for the stage: it
  # moves to the version, or ends where it cannot run there (`renew_process_run/2`). A
  # start run stays on the version it was queued on (`unplaced/2`). `:ok`.
  @doc false
  @spec renew_run(Ecto.UUID.t()) :: :ok
  def renew_run(id) when is_binary(id) do
    {:ok, :ok} =
      Repo.transact(fn ->
        with %DispatchRun{work_item_id: work_item_id} when is_binary(work_item_id) <-
               Repo.get(DispatchRun, id),
             do: work_item_id |> lock!() |> renew_waiting()

        {:ok, :ok}
      end)

    :ok
  end

  # Each live process row of the work item renews its waiting run: the taken-in row, then
  # the rows of other processes (`at_row/2`).
  defp renew_waiting(%WorkItem{} = work_item) do
    taken_in = work_item.taken_in_work_item_process_id

    others =
      Repo.all(
        from p in WorkItemProcess,
          where: p.work_item_id == ^work_item.id and is_nil(p.ended_at),
          order_by: p.inserted_at
      )

    for at <- [work_item | for(p <- others, p.id != taken_in, do: at_row(work_item, p))],
        do: :ok = renew_row(at)

    :ok
  end

  # The waiting runs of the row on a past or dropped version are renewed: each run of a
  # process that starts besides at take in alone (`renew_process_run/2`), also one queued
  # at a stage that the work item left (`Dispatches.requeue_for_image/1`), and the runs of
  # the row's stage, one for each target the stage runs in, in one pass
  # (`renew_waiting/2`). In no stage, only a start run waits, which is not renewed.
  defp renew_row(%WorkItem{stage_id: nil}), do: :ok

  defp renew_row(work_item) do
    runs =
      Repo.all(
        from r in DispatchRun,
          join: v in Processes.Version,
          on: v.id == r.process_version_id,
          where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
          where: r.state == :waiting and not is_nil(r.stage_id),
          where: r.stage_id == ^work_item.stage_id or not is_nil(r.list_entry_id),
          where: ^row_runs(work_item),
          where: v.status in [:past, :dropped],
          order_by: [desc: r.attempt],
          lock: fragment("FOR UPDATE OF ?", r)
      )

    {process_runs, stage_runs} = Enum.split_with(runs, & &1.list_entry_id)
    Enum.each(process_runs, &(:ok = renew_process_run(work_item, &1)))
    if stage_runs == [], do: :ok, else: renew_waiting(work_item, stage_runs)
  end

  # `run`, a run of a process that starts besides at take in, takes from the version what
  # its queue took from the version before (`entry_fields/2`), and the stage stays as it
  # is. The run ends where the version has no such process, no workflow for it, or not the
  # stage of the work item or the one the run was queued at, as no session of such a run
  # starts there (`session_stage/3`, `claimed_entries/4`). Its event stays open.
  defp renew_process_run(work_item, %DispatchRun{list_entry_id: id} = run) do
    with {:ok, version, _stage} <- placed(work_item),
         %{} <- Processes.run_stage(version, run.stage_id),
         entries = Processes.start_entries(version) || [],
         %{} = entry <- Enum.find(entries, &(&1["id"] == id)),
         %{} = entry <-
           if(entry["workflow"], do: entry, else: merge_entry(entry, conflict_entry(entries))) do
      Dispatches.renew_stage(run, entry_fields(version, entry))
    else
      _none -> Dispatches.supersede(run)
    end
  end

  # `runs` are runs of the stage. The work item is placed at their place only while its
  # stage runs them: a run that waits beside a stage that waits for a person, such as the
  # continuation of a paused run, moves only itself, and where the version does not run
  # its workflow it is superseded, with the stage left as it is. While the stage runs, a
  # run whose workflow the version does not run supersedes them all, and the stage starts
  # again once (`restart/4`), which queues each target's run again.
  defp renew_waiting(work_item, runs) do
    running? = work_item.stage_state == :running
    placed = for run <- runs, do: {run, renew_place(work_item, run)}

    cond do
      Enum.any?(placed, &match?({_run, {:removed, _version}}, &1)) ->
        Enum.each(runs, &(:ok = Dispatches.supersede(&1)))
        {_run, {:removed, version}} = Enum.find(placed, &match?({_run, {:removed, _}}, &1))
        work_item |> wait_removed!(version) |> tell_now()

      running? and Enum.any?(placed, &match?({_run, {:dropped, _at_run}}, &1)) ->
        {_run, {:dropped, at_run}} = Enum.find(placed, &match?({_run, {:dropped, _}}, &1))
        {:ok, version, stage} = place(at_run)
        restart(at_run, runs, version, stage)

      true ->
        for {run, at} <- placed do
          case at do
            {:kept, at_run, version, stage} -> renew!(at_run, run, version, stage, running?)
            {:dropped, _at_run} -> :ok = Dispatches.supersede(run)
          end
        end
    end

    :ok
  end

  # Where `run` stands in the workspace's current version: `{:kept, at_run, version,
  # stage}` where its stage runs its workflow there, `{:dropped, at_run}` where it does
  # not, `{:removed, version}` where the version has no such stage; `at_run` the work
  # item at the run's place.
  defp renew_place(work_item, run) do
    at_run = %{
      work_item
      | stage_entry: run.stage_entry,
        loop_entry: run.loop_entry,
        stage_workflow: run.workflow
    }

    with {:ok, version, stage} <- place(at_run),
         true <- kept_place?(at_run, stage) do
      {:kept, at_run, version, stage}
    else
      false -> {:dropped, at_run}
      {:removed, version, _stage} -> {:removed, version}
    end
  end

  defp renew!(at_run, run, version, stage, running?) do
    %{entry: entry, loop_entry: loop_entry, round: round} =
      position = position(at_run, stage)

    machine = Runner.entry_at(stage, position)["machine"]
    if running?, do: place!(at_run, version, stage, at_run.stage_state, position)

    Dispatches.renew_stage(run, %{
      process_version_id: version.id,
      stage_entry: entry,
      loop_entry: loop_entry,
      round: round,
      machine_type:
        MachineTypes.run_key(
          machine || version.document["machine"] || "default",
          version.document["machine"]
        )
    })
  end

  # pick_first/1 picks the first entry of its stage again for the run of the queue `id`,
  # which waits for a machine at the start of a stage that reads feedback, before the claim
  # locks the run: a comment from outside that came, went or was read since the run was
  # queued changes which entry is first. Such a run waits at the entry the stage starts
  # with, with new feedback or without. Each target's run moves with it; none does once a
  # machine had one of them, or where one goes on from a paused run. A stage whose facts
  # cannot be read stays as it is. `:ok`.
  @doc false
  @spec pick_first(Ecto.UUID.t()) :: :ok
  def pick_first(id) when is_binary(id) do
    {:ok, :ok} =
      Repo.transact(fn ->
        with %DispatchRun{work_item_id: work_item_id} = run when is_binary(work_item_id) <-
               Repo.get(DispatchRun, id),
             %WorkItem{state: :exploring, stage_state: :running} = work_item <-
               lock!(work_item_id, run.work_item_process_id),
             {:ok, %{id: version_id} = version, stage} when version_id == run.process_version_id <-
               placed(work_item),
             true <- run.stage_id == stage["id"] and Runner.feedback_stage?(stage),
             [_ | _] = runs <- first_runs(work_item, stage),
             %{} = facts <- readable_facts(work_item, version, stage) do
          pick_first(work_item, version, stage, runs, facts)
        end

        {:ok, :ok}
      end)

    :ok
  end

  defp pick_first(work_item, version, stage, [run | _] = runs, facts) do
    now = Runner.first(stage, facts)
    queued = Runner.first(stage, %{facts | feedback: not facts.feedback})
    place = {run.stage_entry, run.loop_entry, run.workflow}

    with %{} = spec <- queued_spec(now),
         false <- spec_place(spec) == place,
         ^place <- queued |> queued_spec() |> spec_place() do
      before =
        Repo.one(
          from r in DispatchRun,
            where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
            where: r.attempt < ^run.attempt,
            where: ^row_runs(work_item),
            select: max(r.attempt)
        ) || 0

      for {:skip, skipped} <- queued.actions,
          do: unskip!(work_item, stage, skipped, before)

      for {:skip, skipped} <- now.actions, do: skip!(work_item, version, stage, skipped, before)
      work_item = place!(work_item, version, stage, :running, now.position)
      per_target? = not side?(work_item) and per_target?(version, stage)

      for run <- runs do
        left = rounds_left(work_item, stage, spec, per_target?, run.target_id)

        Dispatches.renew_stage(run, %{
          of: run.attempt + max(left, 0),
          round: spec.round,
          stage_entry: spec.entry,
          loop_entry: spec.loop_entry,
          workflow: spec.workflow,
          machine_type: MachineTypes.run_key(spec.machine_type, version.document["machine"])
        })
      end
    end
  end

  # The runs of the work item's row in `stage` that have not ended, locked, one for each
  # target, where each waits at one place, no pool claimed one, and none goes on from a
  # paused run; [] else.
  defp first_runs(work_item, stage) do
    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
          where: r.stage_id == ^stage["id"] and is_nil(r.list_entry_id),
          where: ^row_runs(work_item),
          where: r.state != :ended,
          order_by: r.attempt,
          lock: "FOR UPDATE"
      )

    if Enum.all?(
         runs,
         &(&1.state == :waiting and &1.round == 1 and &1.continues_id == nil and
             claimed_at(&1) == nil)
       ) and match?([_one], Enum.uniq_by(runs, &{&1.stage_entry, &1.loop_entry})),
       do: runs,
       else: []
  end

  # Deletes the record of the entry of `spec` that the runner passed over as it queued the
  # run after the run `before`: the newest one, as the end of that run may have passed over
  # the same entry before (`skip!/5`).
  defp unskip!(work_item, stage, spec, before) do
    newest =
      from s in Skip,
        where: s.work_item_id == ^work_item.id and s.take_in == ^work_item.take_in,
        where: s.stage_id == ^stage["id"] and s.after_attempt == ^before,
        where: s.stage_entry == ^spec.entry and s.workflow == ^spec.workflow,
        where:
          fragment("? IS NOT DISTINCT FROM ?", s.loop_entry, type(^spec.loop_entry, :integer)),
        order_by: [desc: s.inserted_at],
        limit: 1,
        select: s.id

    Repo.delete_all(from s in Skip, where: s.id in subquery(newest))
  end

  defp queued_spec(%{actions: actions}),
    do: Enum.find_value(actions, &(match?({:queue, _spec}, &1) && elem(&1, 1)))

  defp spec_place(nil), do: nil
  defp spec_place(spec), do: {spec.entry, spec.loop_entry, spec.workflow}

  # The stage again, in place of `runs`, one of whose workflows it runs no more. The facts
  # are read before anything is written: where a questions file cannot be read, the runs
  # wait on, and the next claim renews them (`renew_run/1`).
  defp restart(work_item, runs, version, stage) do
    case readable_facts(work_item, version, stage) do
      nil ->
        :ok

      facts ->
        Enum.each(runs, &(:ok = Dispatches.supersede(&1)))
        {work_item, _run} = apply_event(work_item, version, stage, :resume, nil, facts)
        tell_now(work_item)
    end
  end

  defp readable_facts(work_item, version, stage) do
    facts(work_item, version, stage)
  rescue
    Apiary.Stages.QuestionsUnreadable -> nil
  end

  # run_ended_or_later/1 is `run_ended/1` for an end that is stored whatever the stage
  # does: a claim's, a harness walk's that failed, and a held run's whose build failed.
  # Where the newest questions of the run's work item cannot be read, it writes nothing,
  # logs one warning with the run's id and gives none: the stage sweep acts on the end
  # later (`sweep/3`). Nothing is written before that read, so the caller's transaction
  # goes on: a step reads its stage's facts, which raise for that file, before it writes
  # (`apply_event/7`). Two later reads of the same file come after the stage's writes:
  # the links of a gate `none` that passes (`approve_none!/4`) and the facts of the stage
  # the work item enters next. Both happen only at an end that passes the stage, and such
  # an end read the newest questions first, for its open questions (`open_questions/2`)
  # and then for its stage's facts, before any write. A gate `none` whose send cannot read a version's file raises
  # `Apiary.Stages.DeliveryUnreadable` after its approval is written, so that error is not
  # caught here: the caller's transaction rolls back, as for an unreadable verdict.
  @doc false
  @spec run_ended_or_later(Ecto.UUID.t()) :: [Apiary.Dispatches.Settle.told()]
  def run_ended_or_later(id) when is_binary(id) do
    run_ended(id)
  rescue
    Apiary.Stages.QuestionsUnreadable ->
      Logger.warning("stage end left for later, newest questions unreadable dispatch_run=#{id}")
      []
  end

  # The states a run reports for a session of a shared run that ended
  # (`next_session/2`). A session that paused sends no report.
  @session_states ~w(succeeded failed cancelled)

  # shared_workflows/1 is the workflows of the stage of `run`, a run of the queue, where
  # the stage has `shared_run: true` (`shared_stage/1`):
  # each workflow of its workflow entries once, those in a loop's body included, in the
  # sequence's order. Empty for any other run. The claim reads the time limit of each
  # (`Apiary.Dispatches.RunSettings.hold/1`).
  @doc false
  @spec shared_workflows(DispatchRun.t()) :: [String.t()]
  def shared_workflows(%DispatchRun{} = run) do
    case shared_stage(run) do
      nil -> []
      stage -> stage |> workflow_entries() |> Enum.map(&elem(&1, 1)["workflow"]) |> Enum.uniq()
    end
  end

  # list_entries/1 is the processes of the workspace's `qory.process/v2` file that `run`, a
  # run of the queue, may run as sessions, each `%{id:, workflow:}`: for a run that
  # answers by the answer order (`list_run?/2`), those with a workflow in force
  # (`entries_in_force/2`), then those that a member started on the work item
  # (`run_list/2`), an id once; of them, the run's process alone (`own_entries/2`), so
  # none for a stage's run. None for any other run, and with the workflow model off.
  #
  # The claim reads them once, before it locks anything
  # (`Apiary.Dispatches.RunSettings.hold/1`), and keeps those that can have their model
  # and key in the run (`Apiary.Dispatches.RunSettings.build/2`, `list`). Those it keeps
  # count for the run's keys, its time (`session_seconds/4`) and the settings on the run
  # (`claim_sessions!/5`). An entry never ends or delays a claim. A next-session answer
  # starts one (`next_answer/3`).
  @doc false
  @spec list_entries(DispatchRun.t()) :: [%{id: String.t(), workflow: String.t()}]
  def list_entries(%DispatchRun{} = run) do
    if on?() and list_run?(run) do
      workspace = Repo.get!(Workspace, run.workspace_id)

      work_item = at_row(Repo.get!(WorkItem, run.work_item_id))

      for %{"id" => id, "workflow" => workflow} when is_binary(workflow) <-
            workspace |> run_list(work_item) |> own_entries(run),
          do: %{id: id, workflow: workflow}
    else
      []
    end
  end

  # The processes `entries` (`list_entries/1`) as workflow entries of a sequence. Such an
  # entry has no `access`, so its level is its workflow's in the run's harness.
  defp list_sequence(entries),
    do: for(%{workflow: workflow} <- entries, do: %{"workflow" => workflow})

  # counted_stage/2 is the workflow entries of `run` with the processes `list`
  # (`list_entries/1`, not empty), as a stage whose sequence has them, for the access rule
  # of one run (`Apiary.Processes.shared_access/2`, `with_list_level/4`): the entries of
  # the run's stage with `shared_run: true`, then those of `list`; for a run of any other
  # stage, its one entry, then those of `list`; nil for a run of no stage, and for a run
  # of a stage without `shared_run` that is not at an entry of its workflow
  # (`at_own_entry?/2`). A stage's run has no processes (`own_entries/2`), so no run
  # reaches it.
  defp counted_stage(%DispatchRun{} = run, list) do
    case shared_stage(run) || list_stage(run) do
      nil ->
        nil

      %{"shared_run" => true} = stage ->
        %{stage | "sequence" => (stage["sequence"] || []) ++ list_sequence(list)}

      stage ->
        if at_own_entry?(stage, run) do
          position = %{entry: run.stage_entry, loop_entry: run.loop_entry}
          %{stage | "sequence" => [Runner.entry_at(stage, position) | list_sequence(list)]}
        end
    end
  end

  # The flags of a run with no stage or entry (`session_flags/2`).
  @no_session_flags %{
    shared_run: false,
    base_held: false,
    unfinished_held: false,
    session_access: nil,
    type_settings: nil
  }

  # session_flags/2 is what the documents of `run`, a run of the queue of a stage, have of
  # its stage and its entry (`Apiary.Dispatches.Handover`), for the access level the claim
  # computed for it (`level`, `Apiary.Runs.RunCredentials.run_access/1`): `shared_run`,
  # true where the stage has `shared_run: true`, for every run that answers by the answer
  # order (`list_run?/2`), the rule that `next_session/2` takes
  # requests by, and for every run with access `write`, whose claim keeps its one entry
  # (`claim_sessions!/5`), so its request before the first session gets that session and
  # the request after it the end; `base_held`, true for such a run that continues one
  # that paused in a session of the stage, which comes first (`next_step/2`): a merge
  # before it could stop on conflicts that the session does not resolve; true for a start
  # run (`start_run/3`), as no merge comes before a stage starts; for a run of a process
  # with an `event` start that starts on a red base, for a member's note
  # (`Apiary.Facts.Base`); and for every run with access `write` whose base is red, whatever
  # started it (`red_write?/3`);
  # `unfinished_held`, whether qory pushes no unfinished work of the run
  # (`unfinished_held?/1`);
  # `session_access`, the level that qory holds the run's first session to
  # (`session_access/2`);
  # and `type_settings`, the type settings of the workspace's domain for the run's entry
  # (`type_settings/4`), nil for a domain whose runs have none. False and nil for a run
  # the stage runner did not queue.
  @doc false
  @spec session_flags(DispatchRun.t(), :read | :write_no_push | :write) :: %{
          shared_run: boolean,
          base_held: boolean,
          unfinished_held: boolean,
          session_access: String.t() | nil,
          type_settings: map | nil
        }
  def session_flags(%DispatchRun{list_entry_id: id} = run, level) when is_binary(id) do
    workspace = Repo.get!(Workspace, run.workspace_id)

    %{
      shared_run: true,
      base_held: start_run?(run) or (Base.red?(run) and (level == :write or Base.event?(run))),
      unfinished_held: unfinished_held?(run),
      session_access: nil,
      type_settings: type_settings(workspace, %{"workflow" => run.workflow}, nil, level)
    }
  end

  def session_flags(
        %DispatchRun{stage_id: stage_id, process_version_id: version_id, stage_entry: entry} =
          run,
        level
      )
      when is_binary(stage_id) and is_binary(version_id) and is_integer(entry) do
    case Processes.run_stage(Processes.get_version!(version_id), stage_id) do
      nil ->
        @no_session_flags

      stage ->
        workspace = Repo.get!(Workspace, run.workspace_id)
        shared? = shared_stage(run) != nil or list_run?(run)

        %{
          shared_run: shared? or level == :write,
          base_held: (shared? and continues_stage_session?(run)) or red_write?(run, level),
          unfinished_held: unfinished_held?(run),
          session_access: session_access(run, run_entry(stage, entry, run.loop_entry)),
          type_settings:
            run_type_settings(
              workspace,
              stage,
              entry,
              run.loop_entry,
              settings_level(run, level)
            )
        }
    end
  end

  def session_flags(%DispatchRun{}, _level), do: @no_session_flags

  # unfinished_held?/1 is whether the process of `run` (`run_process/1`) starts besides at
  # take in, on an event or feedback, in the run's process version: qory then pushes no
  # unfinished work of a run that stops, whoever started it.
  defp unfinished_held?(%DispatchRun{process_version_id: version_id} = run)
       when is_binary(version_id) do
    entries = version_id |> Processes.get_version!() |> Processes.start_entries()
    process = run_process(run)
    Enum.any?(entries || [], &(&1["id"] == process and is_map_key(&1, "when")))
  end

  defp unfinished_held?(%DispatchRun{}), do: false

  # session_access/2: the level that qory holds the session of `run` at the workflow entry
  # `entry` to, `session_access` of the run contract: the entry's `access`, `read` or
  # `write-no-push`, in a stage with `shared_run: true`. Nil for an entry with none, in any
  # other stage, and for a run with no target: the contract allows the member only with
  # `access`, which such a run's documents lack.
  defp session_access(run, %{"access" => access}) when access in ["read", "write-no-push"],
    do: if(shared_stage(run) && Apiary.Runs.Target.dispatched(run.id), do: access)

  defp session_access(_run, _entry), do: nil

  # started_level/2: the access level of a run of a process that starts besides at take in
  # (`list_entry_id`), whose harness gives its workflow the level `level`: the lower of
  # `level` and the `access` of the process's first entry in the run's process version
  # (`Apiary.Processes.start_entries/1`), the one entry the run runs, in a stage with
  # `shared_run: true` too. `level` where the version does not have the process.
  defp started_level(%DispatchRun{list_entry_id: id, process_version_id: version_id}, level)
       when is_binary(version_id) do
    entries = version_id |> Processes.get_version!() |> Processes.start_entries()

    case Enum.find(entries || [], &(&1["id"] == id)) do
      %{"access" => access} -> lower_level(level, Map.fetch!(@access_levels, access))
      _none -> level
    end
  end

  defp started_level(%DispatchRun{}, level), do: level

  # The level that the type settings of `run`, with access `level`, are read at: that of its
  # workflows, `:write_no_push` for a run that pushes its merge of the base alone
  # (`workflow_writes?/1`).
  defp settings_level(run, :write),
    do: if(workflow_writes?(run), do: :write, else: :write_no_push)

  defp settings_level(_run, level), do: level

  # run_type_settings/5: the type settings of a run at `entry` and `loop_entry` of
  # `stage`, those of its workflow entry (`run_entry/3`).
  defp run_type_settings(workspace, stage, entry, loop_entry, level),
    do: type_settings(workspace, run_entry(stage, entry, loop_entry), loop_entry, level)

  # run_entry/3: the workflow entry of a run at `entry` of `stage`: the entry of the loop's
  # body at `loop_entry` for a run in a loop's body, else the entry at `entry`, a workflow
  # entry or a loop.
  defp run_entry(stage, entry, loop_entry) when is_integer(loop_entry),
    do: Runner.entry_at(stage, %{entry: entry, loop_entry: loop_entry})

  defp run_entry(stage, entry, nil), do: Enum.at(stage["sequence"] || [], entry)

  # red_write?/3 is whether `run`, with the access level `level`, writes while the base of
  # one of its change requests is red (`Apiary.Facts.Base.red?/1`): a red base is a fact
  # of the place, so the run holds its base merge, whatever started it. A nil `level` is
  # read only on a red base (`Apiary.Runs.RunCredentials.run_access/1`); `red`, whether
  # the base is red where a caller read it already, nil where it did not.
  defp red_write?(run, level, red \\ nil)

  defp red_write?(run, nil, red) do
    red = if is_nil(red), do: Base.red?(run), else: red
    red and Apiary.Runs.RunCredentials.run_access(run) == :write
  end

  defp red_write?(run, level, _red), do: level == :write and Base.red?(run)

  # claim_sessions!/5 keeps, at the claim of `run`, a run of the queue of a stage with
  # `shared_run: true` (`shared_stage/1`), what its later sessions read, inside the
  # caller's transaction, which holds the run and wrote its run record
  # (`Apiary.Dispatches.Handover`):
  #
  #   * on its run record, `session_settings` (`Apiary.Runs.Run`): for each workflow entry
  #     of the stage, those in a loop's body included, by its place, its `workflow`, its
  #     `time_limit_minutes` (the workflow's minutes in `limits`, the time limits as the
  #     claim read them, `Apiary.Dispatches.RunSettings.hold/1`, else read now; none with
  #     `factory` off), `type_settings` (`type_settings/4`, with `settings_level/2`,
  #     which every session of the run has, a `read` entry's in a `write` run included; nil
  #     for a domain whose runs have none), `session_access` where the entry sets it
  #     (`session_access/2`), and `model_choice`, the workflow's runtime and
  #     model in `models` as the claim formed them
  #     (`Apiary.Dispatches.RunSettings.build/2`, `sessions`), present for every entry of
  #     a run that the claim formed run settings for, and
  #     `model_provider_credential_name`, the key the session starts on, for a session
  #     on a provider other than the default model provider credential's; without it,
  #     the session joins the group of the run's default model provider credential.
  #     `next_session/2` reads these, so a change to the time limits or the model choices
  #     after the claim changes nothing for the run. For a run of a process that starts
  #     besides at take in, the same for that process where the claim kept it
  #     (`list.entries`), by `list:` and the process's id (`list_place/1`), with the type
  #     settings of an entry with no `first_attempt` or `full_suite`; and, under
  #     `list_not_kept`, the process where it did not keep it, its id with the code of why
  #     (`list.not_kept`, `Apiary.Dispatches.RunSettings.build/2`). For a run of a stage
  #     that its process marks for a shared run (`shared_mark?/1`), also
  #     `shared_mark` true;
  #   * its first session (`Apiary.Stages.Session`), sequence 1, at the run's position, or
  #     of its process for a run of a process that starts besides at take in, with the
  #     run's workflow. The sessions of an earlier claim of the run that no report reached
  #     are replaced, as a run whose lease lapsed is claimed again.
  #
  # A run of a stage without `shared_run` whose documents have `shared_run` true, as it
  # answers by the answer order or writes, keeps the same of the one entry it runs, and
  # its first session. `first` is given for such documents, as the claim formed them
  # (`session_flags/2`), nil for any other: the `model_choice` of their `run_settings`, or
  # no member for documents with none. The entry's settings are those of the documents, so
  # the answer to the request before the first session starts the session the documents
  # describe (`first_session/2`). Nothing for any other run.
  #
  # A run that a member takes in a program on their computer keeps the same, as its take is
  # its claim: with no time limit (`limits` `:none`, so each `time_limit_minutes` is nil)
  # and no model choice, as the program runs on the member's model.
  @doc false
  @spec claim_sessions!(
          DispatchRun.t(),
          %{optional(String.t()) => pos_integer} | :none,
          %{optional(String.t()) => %{String.t() => map | String.t()}},
          %{optional(String.t()) => map} | nil,
          %{entries: [%{id: String.t(), workflow: String.t()}], not_kept: map} | nil
        ) :: :ok
  def claim_sessions!(%DispatchRun{} = run, limits, models \\ %{}, first \\ nil, list \\ nil)
      when (is_map(limits) or limits == :none) and is_map(models) and
             (is_nil(first) or is_map(first)) and
             (is_nil(list) or is_map(list)) do
    list = list || %{entries: [], not_kept: %{}}

    case claimed_entries(run, models, first, list.entries) do
      {[], _models} ->
        forget_sessions(run)

      {entries, models} ->
        level = settings_level(run, Apiary.Runs.RunCredentials.run_access(run, list.entries))
        workspace = Repo.get!(Workspace, run.workspace_id)

        settings =
          entries
          |> Map.new(fn {place, workflow, entry, loop_entry} ->
            minutes = session_minutes(run, limits, workflow)

            {place,
             Map.merge(
               %{
                 "workflow" => workflow,
                 "time_limit_minutes" => minutes,
                 "type_settings" => type_settings(workspace, entry, loop_entry, level)
               },
               Map.take(Map.get(models, workflow, %{}), [
                 "model_choice",
                 "model_provider_credential_name"
               ])
             )
             |> put_access(session_access(run, entry))}
          end)
          |> with_not_kept(first && Map.delete(list.not_kept, run.list_entry_id))
          |> with_shared_mark(run)

        {1, _rows} =
          Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
            set: [session_settings: settings]
          )

        {_count, _rows} =
          Repo.delete_all(
            from s in Session,
              where: s.dispatch_run_id == ^run.id and is_nil(s.forager_session),
              where: is_nil(s.response)
          )

        # The answer to the request before the first session is the claim's: one that an
        # earlier claim got goes, unless a session of the run ended since.
        if newest_reported(sessions(run)) == nil,
          do:
            Repo.delete_all(
              from s in Session, where: s.dispatch_run_id == ^run.id and s.sequence == 0
            )

        insert_session!(
          run,
          1,
          %{
            workflow: run.workflow,
            entry: run.stage_entry,
            loop_entry: run.loop_entry,
            round: if(run.list_entry_id, do: nil, else: run.round),
            source: if(run.list_entry_id, do: :list, else: :stage),
            list_entry_id: run.list_entry_id
          },
          on_conflict: :nothing,
          conflict_target: [:dispatch_run_id, :sequence]
        )

        :ok
    end
  end

  defp put_access(settings, nil), do: settings
  defp put_access(settings, access), do: Map.put(settings, "session_access", access)

  # A claim that keeps no sessions for `run` forgets what an earlier claim of it kept,
  # where the run reported no session since: its rows and the settings on its run record.
  # So a run of a stage without `shared_run` whose change request ended between two
  # claims, and whose documents now have no `shared_run`, gets `not_found` for a
  # next-session request, as any run with no `shared_run`. A run that reported a session
  # keeps its rows.
  defp forget_sessions(run) do
    rows = from s in Session, where: s.dispatch_run_id == ^run.id

    if Repo.exists?(rows) and
         not Repo.exists?(from s in rows, where: s.forager_session >= 1) do
      {_count, _rows} = Repo.delete_all(rows)

      {_count, _rows} =
        Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
          set: [session_settings: nil]
        )
    end

    :ok
  end

  # The processes that the claim did not keep for the run, by id, each with the code of
  # why (`Apiary.Dispatches.RunSettings.build/2`, `list`), under `list_not_kept` of the
  # run's `session_settings`; nothing for none. No reader of a place meets that key: an
  # entry there has no settings, so no session of it starts (`at_level/2`).
  defp with_not_kept(settings, %{} = not_kept) when map_size(not_kept) > 0,
    do: Map.put(settings, "list_not_kept", not_kept)

  defp with_not_kept(settings, _none), do: settings

  # Whether the run is one of a stage that its process marks for a shared run
  # (`shared_mark?/1`), as `shared_mark` of the run's `session_settings`, nothing for
  # any other: the run's later requests read it (`list_run?/2`). No reader of a place
  # meets that key.
  defp with_shared_mark(settings, run) do
    if shared_mark?(run), do: Map.put(settings, "shared_mark", true), else: settings
  end

  # The workflow entries whose settings the claim of `run` keeps, each `{place, workflow,
  # entry, loop_entry}`, with the models of their workflows: those of a stage with
  # `shared_run: true`, with `models`; for a run of any other stage whose documents have
  # `shared_run` true (`first` given), as it answers by the answer order or writes, the
  # run's one entry, with the type settings as the documents have them
  # (`session_flags/2`) and `first` as its workflow's model; else none. For documents with
  # `shared_run` true, the processes `list` that the claim kept come after them, each at
  # `list_place/1` with its workflow's model in `models`. A run of a process that starts
  # besides at take in, a start run among them, keeps its process, with `first`, whether
  # or not `list` has it.
  defp claimed_entries(run, models, first, list) do
    list =
      for %{id: id, workflow: workflow} <- (first && list) || [],
          do: {list_place(id), workflow, %{"workflow" => workflow}, nil}

    case {shared_stage(run), first && (list_stage(run) || start_run?(run) || entry_stage(run))} do
      {nil, listed} when listed not in [nil, false] and is_binary(run.list_entry_id) ->
        place = list_place(run.list_entry_id)
        own = {place, run.workflow, %{"workflow" => run.workflow}, nil}

        {[own | Enum.reject(list, &(elem(&1, 0) == place))], Map.put(models, run.workflow, first)}

      {nil, %{} = stage} ->
        place = session_place(run.stage_entry, run.loop_entry)
        entry = run_entry(stage, run.stage_entry, run.loop_entry)

        {[{place, run.workflow, entry, run.loop_entry} | list],
         Map.put(models, run.workflow, first)}

      {nil, _none} ->
        {[], models}

      {stage, _first} ->
        {for(
           {place, entry, loop_entry} <- workflow_entries(stage),
           do: {place, entry["workflow"], entry, loop_entry}
         ) ++ list, models}
    end
  end

  # The key of `session_settings` for the process `id` that starts besides at take in,
  # which has no place in a stage: `list:` and the process's id. A stage entry's key is
  # its place, digits and a dot (`session_place/2`), so the two never meet.
  defp list_place(id), do: "list:" <> id

  # The key of `session_settings` for the entry that `session` ran for.
  defp settings_place(%Session{source: :list, list_entry_id: id}), do: list_place(id)

  defp settings_place(%Session{stage_entry: entry, loop_entry: loop_entry}),
    do: session_place(entry, loop_entry)

  # session_seconds/4 is the seconds of the most sessions that `run`, a run of the queue,
  # can run, each session's setup, limit and margin
  # (`Apiary.Dispatches.RunEnd.session_seconds/1`), from the limits its claim reads: for a
  # run of a stage with `shared_run: true`, the sessions of the stage's heaviest count
  # (`Apiary.Stages.Runner.heaviest/3`), each limit as `claim_sessions!/5` keeps it from
  # `limits`; for any other run, the one session of `limit`; and one session more of each
  # of `list`, the processes that the claim kept. At
  # most the seconds of the contract's most lifetime
  # (`Apiary.Dispatches.DispatchRun.max_machine_lifetime_minutes/0`). Nil when a limit is
  # missing, as with `factory` off, or the stage has no workflow.
  @doc false
  @spec session_seconds(
          DispatchRun.t(),
          pos_integer | nil,
          %{optional(String.t()) => pos_integer},
          [%{id: String.t(), workflow: String.t()}]
        ) :: pos_integer | nil
  def session_seconds(%DispatchRun{} = run, limit, limits, list \\ [])
      when is_map(limits) and is_list(list) do
    cap = DispatchRun.max_machine_lifetime_minutes() * 60
    listed = for %{workflow: workflow} <- list, do: session_minutes(run, limits, workflow)

    stage_seconds =
      case shared_stage(run) do
        nil ->
          if is_integer(limit), do: min(weight(limit), cap)

        stage ->
          minutes = Map.new(Runner.workflows(stage), &{&1, session_minutes(run, limits, &1)})

          if minutes != %{} and Enum.all?(Map.values(minutes), &is_integer/1),
            do: Runner.heaviest(stage, &weight(Map.fetch!(minutes, &1)), cap)
      end

    if is_integer(stage_seconds) and Enum.all?(listed, &is_integer/1),
      do: min(stage_seconds + (listed |> Enum.map(&weight/1) |> Enum.sum()), cap)
  end

  # The weight of a session whose limit is `minutes`: the seconds it may take.
  defp weight(minutes), do: Apiary.Dispatches.RunEnd.session_seconds(minutes)

  # The minutes of a session of `workflow` of `run`: its limit in `limits`, as the claim
  # read them, else read now; none for a run with no time limits (`:none`).
  defp session_minutes(_run, :none, _workflow), do: nil

  defp session_minutes(run, limits, workflow) do
    Map.get_lazy(limits, workflow, fn ->
      Apiary.Dispatches.RunSettings.time_limit_minutes(run, workflow)
    end)
  end

  # The workflow entries of `stage`, those in a loop's body included, in the sequence's
  # order: `{place, entry, loop_entry}`, `place` the key of `session_settings`
  # (`session_place/2`) and `loop_entry` the entry's index in its loop's body, nil outside
  # a loop.
  defp workflow_entries(stage) do
    (stage["sequence"] || [])
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"loop" => %{"body" => body}}, i} ->
        for {entry, j} <- Enum.with_index(body), do: {session_place(i, j), entry, j}

      {entry, i} ->
        [{session_place(i, nil), entry, nil}]
    end)
  end

  defp session_place(entry, nil), do: Integer.to_string(entry)
  defp session_place(entry, loop_entry), do: "#{entry}.#{loop_entry}"

  # type_settings/4: the type settings of a session of `entry`, the workflow entry of the
  # run, its body entry for a run in a loop's body, of a run of `workspace` with the
  # access level `level`: those of the workspace's domain
  # (`Apiary.Lingo.Domain.type_settings/2`).
  # The saves of a process check every value of these against the schema of type settings
  # the process registers (`Apiary.Processes.check_type_settings/2`).
  # shortcut: written unchecked for a process that registers no such schema; replace when
  # the process contract requires the schema.
  defp type_settings(workspace, entry, loop_entry, level),
    do:
      Apiary.Lingo.Domain.type_settings(workspace, %{
        level: level,
        entry: entry,
        loop_entry: loop_entry
      })

  # shared_access/1 checks, at the claim of `run`, a run of the queue, that the workflow
  # entries of its stage, where the stage has `shared_run: true`, have access levels that
  # one run can have, one level or `read` beside one other level
  # (`Apiary.Processes.shared_access/2`), with the levels the run's harness resolves for
  # its workflows, as the run's credential takes them (`run_levels/2`): its walk can
  # resolve other levels than the workspace's harness declared at the process's save.
  # `:ok` for any other run; `{:error, detail}` with the stage's name for a run whose
  # entries mix levels in any other way, which the claim ends `shared_access_differs`
  # (`Apiary.Dispatches.Handover`).
  @doc false
  @spec shared_access(DispatchRun.t()) ::
          :ok
          | {:error,
             %{
               stage: String.t(),
               detail: :access | {:access, String.t(), String.t(), String.t()}
             }}
  def shared_access(%DispatchRun{} = run) do
    with %{} = stage <- shared_stage(run),
         {:error, detail} <- Processes.shared_access(stage, run_levels(run, stage)) do
      {:error, %{stage: stage["name"], detail: detail}}
    else
      _same -> :ok
    end
  end

  # shared_models/1 checks, at the claim of `run`, a run of the queue, that the model
  # choices of the workflows of its stage, where the stage has `shared_run: true`, fit the
  # one run (`Apiary.Processes.shared_models/3`), with the choices resolved at the run's
  # target as the claim resolves them (`Apiary.ModelChoices.shared_models/3`): a changed
  # default provider, a cleared model choice or a change of the harness can break them
  # after the save. The providers the run can start on are those of the stage's first
  # workflow's choice, or, for a run that continues a paused run, the provider of the
  # session that paused (`Apiary.Runs.Run.session_provider_ids/2`). `:ok` for any other
  # run; `{:error, %{stage: name, detail: detail}}` for a run whose choices do not fit,
  # which the claim ends `too_many_providers`, `model_choice_missing` or
  # `session_key_missing` (`Apiary.Dispatches.Handover`), and which the lines of such a
  # run read again.
  @doc false
  @spec shared_models(DispatchRun.t()) ::
          :ok
          | {:error,
             %{
               stage: String.t(),
               detail:
                 {:too_many_providers, pos_integer, [String.t()]}
                 | {:model_choice_missing, String.t(), String.t(), String.t()}
                 | {:session_key_missing, :machine, String.t()}
                 | {:session_key_missing, :no_key, String.t(), String.t()}
                 | {:session_key_missing, :other_api, String.t(), String.t(), String.t(),
                    String.t()}
             }}
  def shared_models(%DispatchRun{} = run) do
    with %{} = stage <- shared_stage(run),
         workspace = Repo.get!(Workspace, run.workspace_id),
         target = Apiary.Dispatches.RunSettings.target_of(run),
         start_ids = start_provider_ids(run),
         models =
           ModelChoices.shared_models(workspace, target, shared_workflows(run), start_ids || []),
         {:error, detail} <- Processes.shared_models(stage, models, start_ids) do
      {:error, %{stage: stage["name"], detail: detail}}
    else
      _fits -> :ok
    end
  end

  # The providers a continuation starts on: those of the session that paused in the run
  # it continues, or that run's, for a run that continues one whose verdict asked for
  # variables (`Apiary.Dispatches.requeue_for_variables/2`), which has no session that
  # paused; nil for a run that continues none.
  defp start_provider_ids(%DispatchRun{continues_id: id}) when is_binary(id) do
    case Repo.one(from r in Run, where: r.dispatch_run_id == ^id, limit: 1) do
      %Run{} = paused -> Run.session_provider_ids(paused, paused.paused_session)
      nil -> nil
    end
  end

  defp start_provider_ids(_run), do: nil

  # The stage of `run`, a run of the queue, where the stage has `shared_run: true`; nil for
  # any other run. A run of Explore shares its run as any other, and a run of a process
  # that starts besides at take in (`list_entry_id`) runs no entry of the stage.
  defp shared_stage(%DispatchRun{
         step: "workflow",
         list_entry_id: nil,
         work_item_id: work_item_id,
         stage_id: stage_id,
         process_version_id: version_id
       })
       when is_binary(work_item_id) and is_binary(stage_id) and is_binary(version_id) do
    stage = Processes.run_stage(Processes.get_version!(version_id), stage_id)
    if stage && Processes.shared_run?(stage), do: stage
  end

  defp shared_stage(%DispatchRun{}), do: nil

  # Whether `run`, a run of the queue of a stage other than Explore, or of Explore for a
  # work item taken in from a change request (`list_stage/1`), answers by the answer order
  # (`Apiary.Stages.Order`): it is a run of a process that starts besides at take in
  # (`list_entry_id`), its process marks its stage for a shared run (`shared_mark?/1`), or
  # its work item has a change request (`run_change_request?/2`), an open one that a run
  # opened or the one it was taken in from. The documents of such a run have `shared_run`
  # true whatever its stage (`session_flags/2`): it sends the request before its first
  # session and after each session (`next_session/2`). The claim of a run of a process
  # that starts besides at take in keeps that process's settings (`list_entries/1`); a
  # stage's run runs no other process's session. At a stage without `shared_run`, the run
  # still runs one entry of the stage, and the stage's next entry gets a run apart. A run
  # of another process's row (`work_item_process_id`) does not answer by the order.
  #
  # `settings` is the `session_settings` that the run's claim kept, nil at the claim: the
  # mark counts as the claim read it, so a run answers as its documents say.
  defp list_run?(%DispatchRun{work_item_id: work_item_id} = run, settings \\ nil) do
    shared_mark? =
      if settings, do: settings["shared_mark"] == true, else: shared_mark?(run)

    is_nil(run.work_item_process_id) and list_stage(run) != nil and
      (run.list_entry_id != nil or shared_mark? or run_change_request?(work_item_id))
  end

  # Whether the work item has a change request that a run opened and that is open, or,
  # with `source?`, was taken in from one, in any state: a run that pushes nothing lists
  # it closed too (`Apiary.Dispatches.WritableChanges`).
  defp run_change_request?(work_item_id, source? \\ true) do
    Repo.exists?(
      from c in Apiary.ChangeRequests.ChangeRequest,
        where: c.work_item_id == ^work_item_id and c.origin == :run and c.state == :open
    ) or
      (source? and source?(work_item_id))
  end

  # Whether the processes of `run`, a run that answers by the answer order
  # (`list_run?/2`), may raise its level (`with_list_level/4`): not for the change request
  # its work item was taken in from alone, nor for a run of Explore. A stage's run has no
  # processes (`own_entries/2`), so none raises a level.
  defp list_raises?(%DispatchRun{work_item_id: work_item_id} = run),
    do:
      not explore_run?(run) and
        (shared_mark?(run) or run_change_request?(work_item_id, false))

  # Whether the stage of `run`, a run of the queue of a stage other than Explore
  # (`list_stage/1`), is one that its process marks for a shared run (`shared_run: true`).
  defp shared_mark?(run) do
    case not explore_run?(run) && list_stage(run) do
      %{} = stage -> Processes.shared_run?(stage)
      _none -> false
    end
  end

  # Whether the work item `work_item_id` was taken in from a change request.
  defp source?(work_item_id),
    do:
      Repo.exists?(
        from w in WorkItem,
          where: w.id == ^work_item_id and not is_nil(w.source_change_request_id)
      )

  # The stage of `run`, a run of the queue that the stage runner queued for a workflow
  # entry of a stage other than Explore, or of Explore for a work item taken in from a
  # change request, which every run lists (`Apiary.Dispatches.WritableChanges`), or for a
  # process that starts besides at take in; nil for any other run.
  defp list_stage(
         %DispatchRun{
           step: "workflow",
           work_item_id: work_item_id,
           stage_id: stage_id,
           process_version_id: version_id,
           stage_entry: entry,
           list_entry_id: list_entry_id
         } = run
       )
       when is_binary(work_item_id) and is_binary(stage_id) and is_binary(version_id) and
              (is_integer(entry) or is_binary(list_entry_id)) do
    if list_entry_id || not explore_run?(run) || source?(work_item_id),
      do: Processes.run_stage(Processes.get_version!(version_id), stage_id)
  end

  defp list_stage(%DispatchRun{}), do: nil

  # The stage of `run`, a run of the queue that the stage runner queued for a workflow
  # entry of a stage, Explore included; nil for any other run. A write run's documents
  # have `shared_run` true at any stage (`session_flags/2`), so its claim keeps its one
  # entry (`claimed_entries/4`).
  defp entry_stage(%DispatchRun{
         step: "workflow",
         work_item_id: work_item_id,
         stage_id: stage_id,
         process_version_id: version_id,
         stage_entry: entry,
         list_entry_id: nil
       })
       when is_binary(work_item_id) and is_binary(stage_id) and is_binary(version_id) and
              is_integer(entry),
       do: Processes.run_stage(Processes.get_version!(version_id), stage_id)

  defp entry_stage(%DispatchRun{}), do: nil

  # next_session/2 steps the stage runner on the end of a session of `run`, a run of the
  # queue (or its id) of a stage with `shared_run: true` (`Apiary.Processes.shared_run?/1`),
  # whose entries run as sessions of that one run, and records the session
  # (`Apiary.Stages.Session`). `report` is the session's end as the run reports it:
  # `session`, the run's number for the session that ended, and `state` (`succeeded`,
  # `failed` or `cancelled`) and `reason`, nil for none.
  #
  # The step reads the session's end as the end of a run of today is read: the open
  # questions of the run's take in, else the newest `verdict` version that the run stored
  # after the previous step, else, for `failed` or `cancelled`, a stopped run with the
  # cause "The run ended without a result.". A session with none of these is a run
  # with no verdict, and the runner steps as for a run of today that ended with no
  # verdict: in a loop the ring goes on, so a workflow with no verdict runs the loop's
  # next workflow; outside a loop the stage escalates `run_stopped`. A verdict the run
  # stored before the previous step does not count again.
  #
  # The result is the runner's outcome: `{:session, next}` where it queues a workflow of
  # the same stage, which runs as the run's next session; `:end` where it queues none (an
  # escalation, open questions, the gate, or the next stage, whose run is queued through
  # today's dispatch). `next` has `session`, Qory Apiary's number for it in the run,
  # `workflow`, `time_limit_minutes` and `type_settings` (the settings of its entry as the
  # claim kept them, `claim_sessions!/5`), `inputs` (the run's inputs,
  # `Apiary.Dispatches.Inputs.explore/4`, with the work item's track at the step,
  # `input_track/2`), and `model_choice` and
  # `model_provider_credential_name`, the runtime and model of the entry's workflow and
  # the credential the session joins with, and `session_access`, the level that qory holds
  # the session to, as the claim kept them (`claim_sessions!/5`);
  # each nil where the claim kept none. With no `model_provider_credential_name`, the
  # session joins with the group of the run's default model provider credential.
  #
  # A `report` with `session` 0, and `state` and `reason` nil, is the request before the
  # first session: its result is `{:session, first}`, the session the claim recorded, and
  # nothing steps (`first_session/2`). A `report` may have `draft_version`, `base` and
  # `base_version`, which are kept with the session, and `change_requests`, the same of
  # each other folder by its `name`; `draft_version` is also kept on the verdict that the
  # session pushed. A step, not a repeat, replaces the stored base of the findings of each
  # folder that reports `base` `merged` with a `base_version` (`replace_bases/3`). For a
  # run of a stage without
  # `shared_run` whose documents have `shared_run` true, the end of the entry's session
  # steps nothing (`entry_ended/3`), unless a question to a person follows (`ask!/2`): the
  # result is `:end`.
  #
  # In a run that answers by the answer order (`list_run?/2`), what comes next is the
  # order's (`Apiary.Stages.Order`, `next_step/2`). A session of a run of a process that
  # starts besides at take in steps no stage. A start run
  # (`start_run/3`) runs the session the claim recorded, whose answer also has `base_held`
  # true, then ends.
  #
  # The step is recorded with its result, and a repeat for the same `session` returns
  # that result and steps nothing. A step that starts the next session moves the run's
  # backstop to the time the result was recorded and the next session's setup, time limit
  # and margin, under the work item's lock (`Apiary.Dispatches.RunEnd.extend/3`).
  # Errors, with nothing written:
  # `{:error, :not_found}` for an unknown run, a run the stage runner did not queue, and a
  # run that no claim kept sessions for (`claim_sessions!/5`): one of a stage without
  # `shared_run` whose work item had no change request;
  # `{:error, :invalid_request}` for a report of another form, and
  # `{:error, :invalid_request, "base_version"}` for a `base_version` that does not fit
  # the stored base of the findings (`base_fits?/1`), and
  # `{:error, :invalid_request, "change_requests[<i>].base_version"}` for such a
  # `base_version` of a folder;
  # `{:error, :run_ended}` for a run that ended, that the stage no longer runs, whose work
  # item is at another place of the stage than the session, whose next entry has no
  # settings the claim kept, or whose last step returned `:end`;
  # `{:error, :run_cancelled}` for a run that a member cancelled;
  # `{:error, :session_mismatch}` for a `session` lower than the newest the run reported,
  # but a repeat of an answered request before the first session;
  # `{:error, :unavailable}` when the store cannot read the verdict's or the questions'
  # file; and `{:error, :ticket_gone}` or `{:error, :inputs_invalid}` for inputs that
  # cannot be formed (`Apiary.Dispatches.Inputs.explore/4`), or that do not fit the
  # result's 1 MiB with every comment left out (`session_answer/5`).
  @doc false
  @spec next_session(DispatchRun.t() | Ecto.UUID.t(), map) ::
          {:session, map}
          | :end
          | {:error, :invalid_request, String.t()}
          | {:error,
             :not_found
             | :invalid_request
             | :run_ended
             | :run_cancelled
             | :session_mismatch
             | :unavailable
             | :ticket_gone
             | :inputs_invalid}
  def next_session(%DispatchRun{id: id}, report), do: next_session(id, report)

  def next_session(id, %{session: number, state: state} = report)
      when is_binary(id) and is_integer(number) and
             ((number >= 1 and state in @session_states) or (number == 0 and is_nil(state))) do
    reason = Map.get(report, :reason)
    unfit = Enum.find_index(report[:change_requests] || [], &(not base_fits?(&1.base_version)))

    cond do
      not (is_nil(reason) or (is_binary(reason) and number >= 1)) ->
        {:error, :invalid_request}

      not base_fits?(report[:base_version]) ->
        {:error, :invalid_request, "base_version"}

      unfit != nil ->
        {:error, :invalid_request, "change_requests[#{unfit}].base_version"}

      true ->
        case Repo.transact(fn -> session_step(id, report) end) do
          {:ok, response} ->
            Dispatches.broadcast(Map.get(response, :told, []))
            response.result

          {:error, _reason} = refused ->
            refused
        end
    end
  rescue
    _unreadable in [
      Apiary.Stages.VerdictUnreadable,
      Apiary.Stages.QuestionsUnreadable,
      Apiary.Stages.DeliveryUnreadable
    ] ->
      {:error, :unavailable}
  end

  def next_session(_run, _report), do: {:error, :invalid_request}

  # The stored bases of the findings of the run's folders that the merges of `report`
  # replace, under the work item's lock: the working folder's, ".", on the run's target,
  # and each other folder's by its name, on the target of the change request that the run
  # lists (`Apiary.Dispatches.WritableChanges.places/2`), where `base` is `merged` with a
  # `base_version`.
  defp replace_bases(work_item, run, report) do
    merged =
      for %{base: "merged", base_version: version} = folder <-
            [Map.put(report, :name, ".") | report[:change_requests] || []],
          is_binary(version),
          into: %{},
          do: {folder.name, version}

    if merged == %{},
      do: :ok,
      else:
        Findings.replace_bases(
          work_item,
          Apiary.Dispatches.WritableChanges.places(
            run,
            Apiary.Runs.Target.dispatched_id(work_item.workspace_id, run.id)
          ),
          merged
        )
  end

  # Whether `base_version` of a next-session request fits the stored base of the findings
  # (`Apiary.Runs.Target.version?/1`). The request's reader takes any version of 1 to 256
  # characters, as the request's schema does.
  defp base_fits?(nil), do: true
  defp base_fits?(version), do: Apiary.Runs.Target.version?(version)

  # next_session_check/1 runs the checks of the run of a next-session request of `run`, a
  # run of the queue (or its id), which come before its body is read, in the run
  # contract's order: `{:error, :not_found}` for an unknown run, a run the stage runner did
  # not queue, and a run that no claim kept sessions for (`claim_sessions!/5`);
  # then `{:error, :run_ended}` or `{:error, :run_cancelled}` for a run that ended or that
  # a member cancelled; then `{:error, :run_ended, repeats}` for a run whose stage no
  # longer runs it or whose last step returned `:end`. `repeats` has the number of the
  # newest session the run reported, and 0 for an answered request before the first
  # session: a report with one of these is a repeat, for
  # which next_session/2 returns the stored result, so that a lost answer does not end the
  # run another way. Else `:ok`. It reads without the work item's lock, and next_session/2
  # checks all of it again under the lock.
  @doc false
  @spec next_session_check(DispatchRun.t() | Ecto.UUID.t()) ::
          :ok
          | {:error, :not_found | :run_ended | :run_cancelled}
          | {:error, :run_ended, [non_neg_integer]}
  def next_session_check(%DispatchRun{id: id}), do: next_session_check(id)

  def next_session_check(id) when is_binary(id) do
    with {:ok, run} <- session_run(id),
         {:ok, _settings} <- session_settings(run),
         [_ | _] = sessions <- sessions(run),
         :ok <- run_live(run) do
      work_item = at_row(at_row(Repo.get!(WorkItem, run.work_item_id)), run.work_item_process_id)

      with %Session{} = pending <- open(sessions),
           {:ok, _version, _stage} <- session_stage(work_item, run, pending) do
        :ok
      else
        _ended ->
          {:error, :run_ended,
           for(
             %Session{forager_session: n} <- [newest_reported(sessions), first_answer(run)],
             do: n
           )}
      end
    else
      [] -> {:error, :not_found}
      {:error, _reason} = refused -> refused
    end
  end

  defp session_step(id, %{session: number} = report) do
    :ok = MachineTypes.hold()

    with {:ok, run} <- session_run(id),
         work_item = lock!(run.work_item_id, run.work_item_process_id),
         # The run is locked after its work item, as an end and the backstop's move lock
         # them (`Apiary.Dispatches.RunEnd.extend/3`): a claim, which holds the run alone,
         # cannot replace the run's rows during the step (`claim_sessions!/5`).
         %DispatchRun{} = run <- Apiary.Dispatches.RunEnd.lock(id),
         :ok <- run_live(run),
         {:ok, settings} <- session_settings(run),
         sessions = sessions(run),
         {:step, pending} <- reported(sessions, number, first_answer(run)),
         {:ok, version, stage} <- session_stage(work_item, run, pending) do
      :ok = replace_bases(work_item, run, report)

      work_item =
        if beside?(work_item, version, stage, run),
          do: at_run_place(work_item, run),
          else: work_item

      step = %{work_item: work_item, run: run, version: version, settings: settings}
      step = Map.put(step, :report, report)

      cond do
        number == 0 -> first_session(step, pending)
        pending.source == :list -> list_ended(step, pending)
        shared_stage(run) == nil -> entry_ended(step, stage, pending)
        true -> stage_step(step, stage, pending)
      end
    else
      {:stored, stored} -> {:ok, %{result: response(stored)}}
      {:error, _reason} = refused -> refused
      nil -> {:error, :not_found}
    end
  end

  # The request before the first session: the answer is the session that comes first
  # (`next_answer/3`): the one the claim recorded, with the settings of its entry as the
  # claim kept them, so the run starts on the workflow of its documents; or the end.
  # Nothing steps, and for the claim's session the run's backstop stays the claim's. The
  # answer is kept with the request's `base` and `base_version` on a separate row,
  # `sequence` 0 (`Apiary.Stages.Session`), which is no session of the run. The session a
  # claim recorded for a run of a process that starts besides at take in is no session of
  # the stage, so the order alone says which session, if any, comes first; that
  # of a start run comes first.
  defp first_session(%{run: run, report: report} = step, pending) do
    waiting = if pending.source == :stage or start_run?(run), do: pending

    with {:ok, stored, next} <- next_answer(step, nil, waiting) do
      kept =
        run
        |> insert_session!(
          0,
          session_place_of(if match?(%Session{}, next), do: next, else: pending)
        )
        |> Ecto.Changeset.change(
          forager_session: 0,
          base: report[:base],
          base_version: report[:base_version],
          response: stored
        )
        |> Repo.update!()

      :ok = merged_alone!(step, stored)
      if next != pending, do: :ok = follow!(step, next, stored, kept)
      told = if next != pending, do: told(step.work_item), else: []
      {:ok, %{result: response(stored), told: told}}
    end
  end

  # The answer `stored` to the request before the first session of a run of a process with
  # no workflow (`list_run_entry/2`): where it is the end, and qory merged the base or found
  # it current in every folder, qory pushed the merge before the request, so the run
  # handles the records of its process's `event` start, as a session's `passed` does
  # (`handle_events/4`). On a conflict in any folder they stay open for the run of the
  # process that starts on one; a push that failed sends no request.
  defp merged_alone!(%{run: %DispatchRun{list_entry_id: id} = run} = step, %{"next" => "end"})
       when is_binary(id) do
    %{work_item: work_item, report: report} = step

    with base when base in [:current, :merged] <- order_base(report),
         workspace = Repo.get!(Workspace, work_item.workspace_id),
         %{"start" => _start} = entry <-
           Enum.find(entries_in_force(workspace, work_item), &(&1["id"] == id)),
         false <- is_map_key(entry, "workflow") do
      session = %{list_entry_id: id, inserted_at: DateTime.utc_now()}
      handle_events(work_item, run, session, {:verdict, :passed, []})
    else
      _other -> :ok
    end
  end

  defp merged_alone!(_step, _stored), do: :ok

  # The end of the session of a run of a stage without `shared_run`, whose documents have
  # `shared_run` true as it answers by the answer order (`list_run?/2`) or writes: the
  # run ran its one entry, so the answer is the end, and the stage's next entry gets a run
  # of today. Nothing steps: the run's
  # end steps the stage (`run_ended/1`). With the end as the answer, the row has no
  # `response`. It keeps the request's number and versions, and neither `state` nor
  # `reason`: how the run ended is read from its exit alone, as for a run with no row. The
  # row of a run that a member has keeps both, for an end without a state
  # (`closing_report/1`), and the stage reads neither (`stage_state/1`).
  # With a question to a person as the answer (`ask!/2`), the row keeps them all, and the
  # number of the newest verdict version, for the entry's result (`entry_session/1`).
  # After a session that will stop the stage at the run's end (`stops?/3`), the answer is
  # the end.
  defp entry_ended(step, stage, pending) do
    %{work_item: work_item, run: run, version: version, report: report} = step
    newest = newest_seen(run)
    {pushed, seen} = session_verdict(run, newest)
    :ok = verdict_draft(run, seen, newest, report[:draft_version])
    result = session_result(work_item, run, report.state, pushed)
    :ok = read_comments!(work_item, run, pending, counted_verdict(pushed, report.state))
    facts = session_facts(work_item, version, stage, run, pending)
    outcome = step(work_item, stage, {:run, result}, facts)
    step = Map.put(step, :stops?, stops?(report.state, result, outcome))
    kept = reported(report)
    shown = if member_run?(run), do: kept, else: Keyword.drop(kept, [:state, :reason])
    ended = Ecto.Changeset.change(pending, shown)
    ended = Repo.update!(ended)
    :ok = row_read!(work_item, run, ended, counted_verdict(pushed, report.state))

    with {:ok, stored, next} <- next_answer(step, ended, nil) do
      if next do
        newest = Artifacts.newest_of_run(run, "verdict", "main")

        ended =
          ended
          |> Ecto.Changeset.change(
            state: kept[:state],
            reason: kept[:reason],
            verdict_number: newest && newest.number,
            response: stored
          )
          |> Repo.update!()

        :ok = follow!(step, next, stored, ended)
      end

      told = if match?({:ask, _question}, next), do: told(work_item), else: []
      {:ok, %{result: response(stored), told: told}}
    end
  end

  # The end of a session of a run of a process that starts besides at take in: it steps
  # no stage of the taken-in process. The verdict it stored, if it counts, handles the
  # facts of its process (`handle_facts/4`) and steps the process's row
  # (`process_step/5`), which may ask a person. Once a newer run of the work item is
  # queued, it asks nothing.
  defp list_ended(%{work_item: work_item, run: run, report: report} = step, pending) do
    newest = newest_seen(run)
    {pushed, seen} = session_verdict(run, newest)
    :ok = verdict_draft(run, seen, newest, report[:draft_version])

    ended =
      pending
      |> Ecto.Changeset.change([{:verdict_number, seen} | reported(report)])
      |> Repo.update!()

    verdict = counted_verdict(pushed, report.state)
    :ok = handle_facts(work_item, run, ended, verdict)
    :ok = read_comments!(work_item, run, ended, verdict)
    {stepped?, chained} = process_step(work_item, run, ended, report.state, pushed)

    step =
      cond do
        not newest_run?(run) ->
          step

        start_run?(run) ->
          Map.put(step, :pick, start_pick(run, step.version, verdict))

        stepped? ->
          # A process's session asks on its row, through its step.
          Map.put(step, :asks, chained)

        true ->
          step
      end

    answer(step, ended, waiting(work_item, run))
  end

  # start_pick/3 is the stage that the session of the start run `run` (`start_run/3`)
  # picked, `{stage_id, reason}`, from `verdict`, its verdict that counts
  # (`counted_verdict/2`): none from a session that failed or was cancelled. Only a
  # `passed` has a stage (`Apiary.Artifacts`), the newest version of the run's verdict,
  # which the session stored. nil for none, for a run that a member cancelled, and for a run
  # that a member has where it is any other than the first (`first_start_stage/1`): the
  # work item's page then asks.
  defp start_pick(run, version, {:verdict, :passed, _points}) do
    with false <- Cancel.dispatch_run_cancelled?(run),
         %{} = pushed <- Artifacts.newest_of_run(run, "verdict", "main"),
         {:ok, %{"stage" => %{"id" => id} = stage}} <- Artifacts.stored_json(pushed),
         true <- id == first_start_stage(version) or not member_run?(run) do
      {id, stage["reason"]}
    else
      _none -> nil
    end
  end

  defp start_pick(_run, _version, _verdict), do: nil

  # The session of the stage that no report ended yet, while the stage still runs the run
  # and the work item is at the session's place; else the row goes, and nil, as for none.
  defp waiting(work_item, run) do
    with %Session{} = waiting <- Enum.find(sessions(run), &is_nil(&1.forager_session)) do
      case session_stage(work_item, run, waiting) do
        {:ok, _version, _stage} ->
          waiting

        {:error, :run_ended} ->
          Repo.delete!(waiting)
          nil
      end
    end
  end

  defp stage_step(step, stage, pending) do
    %{work_item: work_item, run: run, version: version, report: report} = step
    newest = newest_seen(run)
    {pushed, seen} = session_verdict(run, newest)
    :ok = verdict_draft(run, seen, newest, report[:draft_version])
    result = session_result(work_item, run, report.state, pushed)
    :ok = read_comments!(work_item, run, pending, counted_verdict(pushed, report.state))

    beside? = beside?(work_item, version, stage, run)
    facts = session_facts(work_item, version, stage, run, pending, beside?)
    event = {:run, result}
    outcome = step(work_item, stage, event, facts)

    # A run goes on, session after session, in the version it was claimed on. Once its
    # sessions end, the workspace's current version decides; with runs of other targets
    # beside it, at the run's end (`with_targets/4`).
    {work_item, next} =
      cond do
        Enum.any?(outcome.actions, &match?({:queue, _spec}, &1)) ->
          apply_outcome(work_item, version, stage, outcome, run.id, nil, :session)

        beside? ->
          {work_item, nil}

        true ->
          {ended(work_item, event, run.id, Map.take(facts, [:judges])), nil}
      end

    step = Map.put(step, :stops?, stops?(report.state, result, outcome))

    ended =
      pending
      |> Ecto.Changeset.change([{:verdict_number, seen} | reported(report)])
      |> Repo.update!()

    :ok = row_read!(work_item, run, ended, counted_verdict(pushed, report.state))

    next_session =
      if spec = session_spec(next), do: insert_session!(run, pending.sequence + 1, spec)

    answer(%{step | work_item: work_item}, ended, next_session)
  end

  # The verdict that the session pushed, the run's verdict `seen` when it is newer than
  # `newest`, keeps the version of the change request that the session worked on, as the
  # request that reports the session's end has it.
  defp verdict_draft(run, seen, newest, draft)
       when is_integer(seen) and seen != newest and is_binary(draft),
       do: Apiary.Stages.Artifacts.keep_draft_version(run, seen, draft)

  defp verdict_draft(_run, _seen, _newest, _draft), do: :ok

  # The stage's facts for the runner at the end of `session`, a session of it; with
  # `beside?` (`beside?/4`), of the findings only those on the run's target.
  defp session_facts(work_item, version, stage, run, session, beside? \\ false) do
    work_item
    |> facts(version, stage, if(beside?, do: [target_id: run.target_id], else: []))
    |> Map.put(:judges, run_judges?(run.id, session.workflow))
  end

  # Whether a session of the stage that ended in `state` with `result` stopped the stage,
  # as the runner's `outcome` of it says: it failed or was cancelled, its verdict is
  # `escalate`, the stage escalated for another reason, or the session returned the work
  # item. The run then ends.
  defp stops?(state, result, outcome) do
    state in ["failed", "cancelled"] or outcome.state == :escalated or
      match?({:questions, _texts, [_point | _points]}, result) or
      Enum.any?(outcome.actions, &match?({:return, _stage_id}, &1))
  end

  # The number of the newest verdict version that the steps on the run's sessions saw; nil
  # for none.
  defp newest_seen(run) do
    run
    |> sessions()
    |> Enum.map(& &1.verdict_number)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
  end

  # The answer after the session `ended`, kept on its row (`next_answer/3`), whose
  # `updated_at` stays when the session ended: `list_handled_at/3` compares it with the
  # start of a run that this answer may have queued.
  defp answer(step, ended, waiting) do
    with {:ok, stored, next} <- next_answer(step, ended, waiting) do
      ended =
        ended
        |> Ecto.Changeset.change(response: stored)
        |> Ecto.Changeset.force_change(:updated_at, ended.updated_at)
        |> Repo.update!()

      :ok = follow!(step, next, stored, ended)
      {:ok, %{result: response(stored), told: told(step.work_item)}}
    end
  end

  # What follows the answer `stored`, which the row `answered` keeps: the start of the
  # session `next`, or the question `next` to a person; nothing for nil.
  defp follow!(_step, nil, _stored, _answered), do: :ok
  defp follow!(step, {:ask, question}, _stored, _answered), do: ask!(step, question)

  defp follow!(step, %Session{} = session, stored, answered),
    do: started!(step.run, session, stored, answered)

  # The start of `session`, by the answer `stored` that the row `answered` keeps: the
  # session starts now, a waiting one too, and the run's backstop moves to its end.
  defp started!(run, session, stored, %{updated_at: at} = _answered) do
    {1, _rows} =
      Repo.update_all(from(s in Session, where: s.id == ^session.id), set: [inserted_at: at])

    :ok = Apiary.Dispatches.RunEnd.extend(run.id, stored["time_limit_minutes"], at)
  end

  # The answer to a request, as a row keeps it (`response`), and what follows it: the row
  # of the session it starts, `{:ask, question}` for a question to a person, which ends
  # the run, or nil for the end. It is what the answer order says is next
  # (`Apiary.Stages.Order`). `ended` is the row of the session that ended, nil for
  # the request before the first session, and `waiting` the row of the stage's next
  # session, nil for none. Where the answer is the end, `waiting` never runs.
  defp next_answer(%{run: run} = step, ended, waiting) do
    {next, red} =
      case next_step(step, waiting) do
        {:red_read, next, red} -> {next, red}
        next -> {next, nil}
      end

    step = Map.put(step, :base_red, red)

    case next do
      {:list, entry} ->
        :ok =
          process_started!(step.work_item, entry,
            start_run_id: run.id,
            asked: [],
            chain: then_chain(step.work_item, entry["id"])
          )

        session_start(step, list_session!(run, ended, entry))

      {:stage, %Session{} = session} ->
        :ok = row_comments!(step.work_item, run)
        session_start(step, session)

      {:ask, question} ->
        {:ok, %{"next" => "end"}, {:ask, question}}

      {:conflict, entry} ->
        case conflict_run!(step, entry, ended, waiting) do
          :ok ->
            {:ok, %{"next" => "end"}, nil}

          :ask ->
            fact = %{kind: "change.conflicted", key: nil, handled_on: nil, entry_id: nil}
            {:ok, %{"next" => "end"}, {:ask, %{entry: nil, facts: [fact], count: 0}}}
        end

      {:start, {stage_id, reason}} ->
        if stage_id in start_stages(step.version),
          do: {_work_item, _run} = start_locked(step.work_item, step.version, stage_id, reason)

        {:ok, %{"next" => "end"}, nil}

      :end ->
        {:ok, %{"next" => "end"}, nil}
    end
  end

  # The row of the session of the process `entry` that comes next (`next_answer/3`). At
  # the request before the first session of a run of a process that starts besides at
  # take in, it is the row that the claim wrote.
  defp list_session!(run, nil = _ended, entry) do
    run
    |> sessions()
    |> open()
    |> Ecto.Changeset.change(workflow: entry["workflow"], list_entry_id: entry["id"])
    |> Repo.update!()
  end

  defp list_session!(run, ended, entry) do
    insert_session!(run, ended.sequence + 1, %{
      workflow: entry["workflow"],
      entry: nil,
      loop_entry: nil,
      round: nil,
      source: :list,
      list_entry_id: entry["id"]
    })
  end

  # The answer that starts `session`, with the settings the claim kept for its entry.
  defp session_start(%{work_item: work_item, run: run} = step, session) do
    with {:ok, kept} <- entry_settings(step.settings, session),
         {:ok, stored} <- session_answer(work_item, run, session, kept, step[:base_red]),
         do: {:ok, stored, session}
  end

  # next_step/2 is what the answer order says comes next in the run
  # (`Apiary.Stages.Order.next/1`), from the open facts of its work item, the run's
  # process (`own_entries/2`) and the run's sessions; `waiting` is the stage's next
  # session. For a run that does not answer by the answer order, `waiting` or the end. So
  # is it once the work item is no longer explored. A run that continues one that paused
  # in a session of the stage first runs that session again, which may resume the paused
  # one's transcript (`Apiary.Runs.Transcript.resume_at_claim/2`). After a session of the
  # stage that stopped the stage (`stops?`), and once a newer run of the work item is
  # queued, the end. A question that the step of a process's row asks after a session of a
  # run of a process that starts besides at take in (`asks`, `list_ended/2`) comes before
  # the order. A start run has no order: the session the claim recorded, then the end, and
  # the stage its session picked (`pick`, `start_pick/3`) starts (`{:start, pick}`), with
  # a separate run.
  defp next_step(%{work_item: %{id: id}, run: run} = step, waiting) do
    work_item = at_row(Repo.get!(WorkItem, id))
    sessions = run |> sessions() |> Enum.filter(& &1.forager_session)
    listed? = Enum.any?(sessions, &(&1.source == :list)) or list_run?(run, step.settings)

    cond do
      start_run?(run) ->
        cond do
          not newest_run?(run) -> :end
          waiting -> {:stage, waiting}
          pick = step[:pick] -> {:start, pick}
          true -> :end
        end

      step.report.session == 0 and continues_stage_session?(run) ->
        {:stage, waiting}

      step[:stops?] || not newest_run?(run) ->
        :end

      entry = conflict_elsewhere(step, run) ->
        {:conflict, entry}

      listed? and work_item.state == :exploring ->
        asks = if step.report.session > 0, do: step[:asks]

        input =
          unless asks,
            do:
              step
              |> order_input(work_item, sessions, waiting)
              |> held_by_base(run)
              |> keep_still_open()

        next =
          cond do
            asks -> {:ask, asks}
            row_took_over?(work_item, run) -> :end
            true -> Order.next(input)
          end

        if is_boolean(input[:red]), do: {:red_read, next, input.red}, else: next

      waiting ->
        {:stage, waiting}

      true ->
        :end
    end
  end

  # Whether the row of the process that `run` was started for is past its start: it waits
  # for a person, or has a run (`not_running/2`). What is left is the row's, so the run
  # ends and asks nothing on the taken-in process, whose stage keeps its place and gate.
  defp row_took_over?(work_item, %DispatchRun{list_entry_id: id}) when is_binary(id),
    do: not_running([%{"start" => true, "id" => id}], work_item) == []

  defp row_took_over?(_work_item, _run), do: false

  # Whether `run` continues a run that paused in a session of the stage, or that asked for
  # variables in one (`Apiary.Dispatches.requeue_for_variables/2`): it starts the stage's
  # session again, new.
  defp continues_stage_session?(%DispatchRun{continues_id: paused_id}) when is_binary(paused_id),
    do: not match?(%Session{source: :list}, open_session(%DispatchRun{id: paused_id}))

  defp continues_stage_session?(%DispatchRun{}), do: false

  # What `Apiary.Stages.Order.next/1` reads at a request, from `sessions`, the
  # sessions of the run that ended.
  defp order_input(%{run: run, version: version} = step, work_item, sessions, waiting) do
    listed = ranked_entries(work_item)
    stage = Processes.run_stage(version, work_item.stage_id)
    feedback? = feedback?(work_item, stage, listed, run)
    facts = Apiary.Facts.Reader.open(work_item, run: run, feedback: feedback?)
    base = order_base(step.report)
    :ok = join_named!(work_item, run)

    kept =
      listed
      |> Enum.filter(&kept?(&1, step.settings))
      |> not_running(work_item)
      |> own_entries(run)

    open? = base == :conflicted or Enum.any?(facts, &is_nil(&1.handled_on))
    # Whether the base is red, read only where an event is open; the answer's
    # `base_held` takes it (`next_answer/3`).
    red = if events?(facts), do: Base.red?(run)

    %{
      facts: facts,
      base: base,
      base_red: red == true,
      red: red,
      # The access levels are read only where an entry may start.
      entries: if(open?, do: at_level(kept, run), else: kept),
      started_for: if(run.list_entry_id, do: :list, else: :stage),
      sessions: Enum.map(sessions, &Map.take(&1, [:id, :source, :list_entry_id])),
      counted: if(listed == [], do: [], else: round_sessions(work_item, run)),
      next_entry: waiting,
      shared_run: shared_stage(run) != nil
    }
  end

  # Marks `run`, locked, as one whose `event` records a red base held, when the order
  # passes over them (`Apiary.Facts.Starter`).
  defp held_by_base(%{base_red: true} = input, %DispatchRun{held_by_base: false, id: id}) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^id), set: [held_by_base: true])

    input
  end

  defp held_by_base(input, _run), do: input

  # Whether a record of an `event` entry is open and not handled.
  defp events?(facts),
    do: Enum.any?(facts, &match?(%{handled_on: nil, entry: %{"when" => %{"event" => _kind}}}, &1))

  # The base of a request, as the order reads it: `conflicted` where the merge stopped on
  # conflicts in the working folder or in the folder of a change request that the run
  # lists (`change_requests`), else the working folder's.
  defp order_base(%{} = report) do
    folders = [report[:base] | for(folder <- report[:change_requests] || [], do: folder[:base])]
    if "conflicted" in folders, do: :conflicted, else: order_base(report[:base])
  end

  defp order_base("current"), do: :current
  defp order_base("merged"), do: :merged
  defp order_base("conflicted"), do: :conflicted
  defp order_base(nil), do: nil

  # entries_in_force/2 is the entries that the starts of the work item `work_item` run,
  # besides its taken-in process: with a `qory.process/v2` current version, its processes
  # that start besides at take in (`Apiary.Processes.start_entries/1`) and whose `when`
  # holds for the work item (`start_holds?/3`), live from the start, as saving the file
  # approves them; none for any other version.
  @doc false
  @spec entries_in_force(Workspace.t(), WorkItem.t()) :: [map]
  def entries_in_force(%Workspace{} = workspace, %WorkItem{} = work_item) do
    case file_entries(workspace) do
      {version, entries} -> Enum.filter(entries, &start_holds?(&1, work_item, version))
      nil -> []
    end
  end

  # newest_entries/1 is every entry that a start of a work item of `workspace` may run, in
  # order, whether or not its `when` holds: with a `qory.process/v2` current version, its
  # processes that start besides at take in; none for any other version.
  @doc false
  @spec newest_entries(Workspace.t()) :: [map]
  def newest_entries(%Workspace{} = workspace) do
    case file_entries(workspace) do
      {_version, entries} -> entries
      nil -> []
    end
  end

  # The current version of `workspace` and its start entries, for a `qory.process/v2`
  # version; nil for any other.
  defp file_entries(workspace) do
    with %Processes.Version{} = version <- Processes.current_or_nil(workspace),
         entries when is_list(entries) <- Processes.start_entries(version),
         do: {version, entries}
  end

  # Whether a member may start the entry from the "..." menu: a process whose start has
  # `member: true`, with a workflow.
  defp member_entry?(entry), do: entry["member"] == true and is_binary(entry["workflow"])

  # start_holds?/3 is whether the `when` of the start of the process `entry` holds for
  # `work_item` in `version`: `stage_reached` holds once the work item's newest row of
  # that process is at that stage or a later one of it. A start with none holds.
  defp start_holds?(
         %{"start" => %{"when" => %{"stage_reached" => %{"process" => id, "stage" => stage}}}},
         work_item,
         version
       ) do
    ids =
      for %{"id" => ^id, "stages" => stages} <- Processes.processes(version),
          %{"id" => stage_id} <- stages,
          do: stage_id

    reached =
      Repo.one(
        from p in WorkItemProcess,
          where: p.work_item_id == ^work_item.id and p.process_id == ^id,
          order_by: [desc: p.inserted_at],
          limit: 1,
          select: p.stage_id
      )

    reached in Enum.drop_while(ids, &(&1 != stage))
  end

  defp start_holds?(_entry, _work_item, _version), do: true

  # own_entries/2 is those of `entries` that `run` may run as sessions: of a
  # `qory.process/v2` file, the process that the run was started for alone. A start of a
  # process joins only a run of that process; a start of another, a conflict with the base
  # too (`conflict_elsewhere/2`), gets a separate run (`queue_fact_run/3`), so a run of the
  # taken-in process runs no other process.
  defp own_entries(entries, run) do
    Enum.filter(entries, &(&1["id"] == run.list_entry_id))
  end

  # conflict_elsewhere/2 is the process of a `qory.process/v2` file that starts on a
  # conflict with the base (`conflict_entry/1`), where qory's merge in `run`, a run of
  # another process, stopped on conflicts (`order_base/1`): that process gets a separate
  # run, and `run` ends (`conflict_run!/4`). Nil for a run of that process, for a file with
  # no such process, whose order asks a person, and for any other request.
  defp conflict_elsewhere(%{report: report, version: version}, run) do
    with :conflicted <- order_base(report),
         [_ | _] = entries <- Processes.start_entries(version),
         %{"id" => id} = entry <- conflict_entry(entries),
         true <- id != run_process(run),
         do: entry,
         else: (_none -> nil)
  end

  # conflict_run!/4 hands the conflict of `step`'s run to a run of the process `entry`
  # that starts on one, or to its run that goes on (`queue_fact_run/3`), which goes first
  # on the place (`Apiary.Dispatches.WritePlace.ahead/3`). The run ends, and what it was
  # to run next gets a new run: the stage's next session `waiting`, from where the stage
  # is, or, for the request before the first session of a run of a process's start, a run
  # of that start. After a session of a stage that runs one entry a run, the run's end
  # steps the stage as for any run; a run of that process's row past its start that goes
  # on takes the conflict too. Where that row waits for a person or is at its gate, the
  # start waits on the row (`not_running/2`) as a start of that process, and the new run
  # waits on the place until a session of that process handles it
  # (`Apiary.Dispatches.WritePlace.take/2`). `:ask` where the start cannot be made.
  defp conflict_run!(%{work_item: work_item, run: run, version: version}, entry, ended, waiting) do
    cause = {:event, %{"event" => "change.conflicted"}}

    case queue_fact_run(work_item, entry["id"], cause: cause, target: run.target_id) do
      {:ok, _run} ->
        again!(work_item, run, version, ended, waiting)

      {:error, :run_active} ->
        again!(work_item, run, version, ended, waiting)

      {:error, :row_active} ->
        if is_nil(row_live_run(work_item, entry["id"])) do
          started_by = %{"run" => run.run_id, "process" => run_process(run)}
          :ok = MemberStart.open_process(work_item, entry["id"], started_by, DateTime.utc_now())
        end

        again!(work_item, run, version, ended, waiting)

      {:error, _reason} ->
        :ask
    end
  end

  # What a run that a conflict ended was to run next, in a new run (`conflict_run!/4`): of
  # the run's target alone, as the runs of other targets go on.
  defp again!(work_item, run, version, ended, waiting) do
    cond do
      waiting ->
        stage = Processes.run_stage(version, work_item.stage_id)
        only = if run.target_id != nil and target_run?(run), do: {:stage, [run.target_id]}
        {_work_item, _run} = apply_event(work_item, version, stage, :resume, nil, %{asked: only})

      is_nil(ended) and process_run?(run) ->
        start = %{"id" => run.list_entry_id, "workflow" => run.workflow}

        next =
          queue_entry!(work_item, version, run.stage_id, start,
            cause: {run.trigger, run.started_by},
            target: run.target_id
          )

        row_goes_on!(run, next)

      true ->
        :ok
    end

    :ok
  end

  # The entries a run of the work item reads (`run_list/2`), in the order of the file.
  defp ranked_entries(work_item) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)
    ids = for %{"id" => id} <- newest_entries(workspace), do: id

    workspace
    |> run_list(work_item)
    |> Enum.sort_by(&(Enum.find_index(ids, fn id -> id == &1["id"] end) || length(ids)))
  end

  # The processes that a run of the work item reads: those in force (`entries_in_force/2`),
  # then each with a workflow that a member started on the work item and whose start is
  # open (`Apiary.Facts.MemberStart`). An id counts once, in the place the entries in force
  # give it: as the file has it where a start of it is open, the process that the member's
  # menu named.
  defp run_list(workspace, work_item) do
    in_force = entries_in_force(workspace, work_item)

    started =
      case MemberStart.open_entries(work_item.id) do
        [] ->
          []

        ids ->
          for %{"id" => id} = entry <- newest_entries(workspace),
              member_entry?(entry),
              id in ids,
              do: entry
      end

    newest = Map.new(started, &{&1["id"], &1})

    (in_force ++ started)
    |> Enum.uniq_by(& &1["id"])
    |> Enum.map(&Map.get(newest, &1["id"], &1))
  end

  # A process can run as a session of `run` where its claim kept the process's settings,
  # with the process's workflow of now (`kept?/2`), and the level of that workflow
  # is the run's own (`at_level/2`). A run never gives a workflow more access than it
  # declares, nor less.
  defp kept?(%{"id" => id, "workflow" => workflow}, settings) when is_binary(workflow),
    do: match?(%{"workflow" => ^workflow}, settings[list_place(id)])

  defp kept?(_no_workflow, _settings), do: false

  # Those of `entries`, processes with a workflow, whose workflow has the access
  # level in the documents that the claim sent `run`, a run of the queue: the level that
  # its harness gives the workflow, or that level lowered by the process's first entry
  # (`started_level/2`). Documents sent before a claim lowered it have the first.
  defp at_level([], _run), do: []

  defp at_level(entries, %DispatchRun{id: id} = run) do
    levels = run_levels(run, %{"sequence" => Enum.map(entries, &Map.take(&1, ["workflow"]))})

    level = @access_levels[Cancel.sent_access(dispatch_run_id: id)]

    Enum.filter(entries, fn %{"workflow" => workflow} ->
      level in [levels[workflow], started_level(run, levels[workflow])]
    end)
  end

  # The sessions that the round count of the processes reads at a request of `run`
  # (`Apiary.Stages.Order`, `counted`): the `:list` sessions in the work item's take in
  # that started since a person's newest act (`acted_at/1`), without those of an
  # earlier run that ended before its next request, as no request says whether the fact
  # was still open after them; `run` is nil outside a request.
  defp round_sessions(work_item, run) do
    since = acted_at(work_item)

    for {of, %Session{source: :list} = session} <- ended_sessions(work_item),
        started_after?(session.inserted_at, since),
        (run != nil and of.id == run.id) or session.still_open != nil,
        do: Map.take(session, [:id, :list_entry_id, :still_open])
  end

  # The sessions of the runs of the work item's take in that a report ended, oldest first,
  # each `{run, session}`, without the `:list` sessions that ended once a newer run was
  # queued, which handled no feedback and asked nothing (`newer_run/0`), and without the
  # start run's (`start_run/3`), which no stage reads.
  defp ended_sessions(%WorkItem{id: id, take_in: take_in}) do
    Repo.all(
      from s in Session,
        as: :session,
        join: d in DispatchRun,
        as: :run,
        on: d.id == s.dispatch_run_id,
        where: d.work_item_id == ^id and d.take_in == ^take_in and not is_nil(d.stage_id),
        where: s.sequence >= 1 and not is_nil(s.forager_session),
        where: s.source != :list or not exists(newer_run()),
        order_by: [d.attempt, s.sequence],
        select: {d, s}
    )
  end

  # The runs of the same process row newer than the run `run` of the query around it
  # that were queued before its session `session` ended.
  defp newer_run do
    from n in DispatchRun,
      where:
        n.work_item_id == parent_as(:run).work_item_id and
          n.take_in == parent_as(:run).take_in and n.attempt > parent_as(:run).attempt and
          n.inserted_at < parent_as(:session).updated_at,
      where:
        fragment(
          "? IS NOT DISTINCT FROM ?",
          n.work_item_process_id,
          parent_as(:run).work_item_process_id
        )
  end

  # When a person last acted on the work item in a way that starts the round count of the
  # processes again, and answers the questions that their runs asked: a decision
  # (`decided_at/1`), an answer or a comment (the `:answered` events), Run another round
  # on a comment from outside (`Comments.acted_at/1`), or a start of a process from the
  # "..." menu (`MemberStart.acted_at/1`); nil for never.
  defp acted_at(%WorkItem{id: id} = work_item) do
    answered =
      Repo.one(
        from e in Apiary.WorkItems.WorkItemEvent,
          where: e.work_item_id == ^id and e.kind == :answered,
          select: max(e.at)
      )

    latest([
      answered,
      decided_at(work_item),
      Comments.acted_at(work_item),
      MemberStart.acted_at(work_item)
    ])
  end

  # When a person last made a decision at a gate, a move, or resolved an escalation; nil
  # for never.
  defp decided_at(%WorkItem{id: id}) do
    decided =
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^id and not is_nil(d.user_id),
          select: max(d.inserted_at)
      )

    # An escalation that the stage runner closes, for another or a new take in, has the
    # resolution `close`, as one that a person closed, which ends the work item.
    resolved =
      Repo.all(
        from e in Escalation,
          where: e.work_item_id == ^id and e.resolution != :close,
          select: max(e.resolved_at)
      )

    latest(decided ++ resolved)
  end

  defp latest(times),
    do: times |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)

  # The session of a process's run (`:list`) that stored the newest version of the work
  # item's questions that a run stored; nil where no such session did, and where the
  # start run's did (`start_run/3`): its questions are no stage's.
  defp asker(%WorkItem{id: id}) do
    newest =
      Repo.one(
        from v in Apiary.Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.work_item_id == ^id and not is_nil(v.run_id),
          where: a.type == ^Apiary.Explore.Questions.type_name(),
          where: a.name == ^Apiary.Explore.Questions.name(),
          order_by: [desc: v.number],
          limit: 1,
          select: {v.run_id, v.inserted_at}
      )

    with {run_id, at} <- newest do
      Repo.one(
        from s in Session,
          join: d in DispatchRun,
          on: d.id == s.dispatch_run_id and not is_nil(d.stage_id),
          where: s.dispatch_run_id == ^run_id and s.sequence >= 1 and s.source == :list,
          where: s.inserted_at <= ^at and (is_nil(s.forager_session) or s.updated_at >= ^at),
          order_by: s.sequence,
          limit: 1
      )
    end
  end

  # Asks a person `question`, once the run's answer, the end, is kept: the work item waits
  # for that person (`:escalated`, or `:waiting_answers` for open questions), at its place
  # in its stage, with the question's points as its open escalation. Where the work item
  # waits for a person already, the points join the open escalation and it waits on. A run
  # of a stage without `shared_run` whose entry ended first steps the stage on the entry's
  # result (`entry_stepped/2`). Where that queues a newer run, this one asks nothing: the
  # newer one asks at its request before its first session. `question` is the answer
  # order's, or that of a process's step (`process_step/5`).
  defp ask!(%{run: run, work_item: %{id: id}}, question) do
    work_item = id |> lock!() |> entry_stepped(run)
    if newest_run?(run), do: ask_locked!(work_item, question, run.id), else: :ok
  end

  # ask_locked!/3 asks a person `question` on `work_item`, locked, as `ask!/2` does, with
  # `run_id` the run's.
  defp ask_locked!(work_item, question, run_id) do
    with %WorkItem{state: :exploring} <- work_item,
         {:ok, work_item_version, stage} <- placed(work_item) do
      question = asked(question, work_item)
      waits? = question.questions? or work_item.stage_state == :waiting_answers

      case {open_escalation(work_item), question} do
        {nil, %{points: []}} ->
          :ok

        {nil, %{cause: cause, points: points}} ->
          position = position(work_item, stage)
          :ok = escalate!(work_item, work_item_version, stage, position, cause, points, run_id)

        {%Escalation{} = open, %{points: points}} ->
          {1, _rows} =
            Repo.update_all(from(e in Escalation, where: e.id == ^open.id),
              set: [points: open.points ++ points]
            )
      end

      state = if waits?, do: :waiting_answers, else: :escalated
      place!(work_item, work_item_version, stage, state, position(work_item, stage))
    end

    :ok
  end

  # The answer order's question as `ask!/2` writes it, with the entry's workflow by the
  # name the workspace gives it now (`workflow_names/1`); a session's as it is.
  defp asked(%{points: _points} = question, _work_item), do: question

  defp asked(%{entry: entry, facts: facts, count: count}, work_item) do
    %{
      cause: :round_limit,
      points:
        Points.list_question(
          entry,
          facts,
          count,
          workflow_names(Repo.get!(Workspace, work_item.workspace_id))
        ),
      questions?: false
    }
  end

  # The work item after the result of the entry of `run` steps its stage, for a run of a
  # stage without `shared_run` whose entry ended (`entry_session/1`) and that the stage
  # still runs: what the run's end does (`run_ended/1`). The work item as it is for any
  # other run.
  defp entry_stepped(work_item, run) do
    with %Session{} <- entry_session(run),
         true <- current_run?(work_item, run),
         {:ok, version, stage} <- placed(work_item) do
      run = %{run | explore: explore_run?(run)}
      {:ok, result, facts} = read_result(work_item, run)

      case with_targets(work_item, run, result, facts) do
        {:ok, at, run_id, result, facts} ->
          {_work_item, _run} = apply_event(at, version, stage, {:run, result}, run_id, facts)

          lock!(work_item.id)

        :wait ->
          work_item
      end
    else
      _other -> work_item
    end
  end

  # The order's `input` with `still_open` of the newest counted session of each process,
  # kept on its row, as `Apiary.Stages.Order` says: whether every request
  # since the session showed a fact of its entry open and not handled.
  defp keep_still_open(input) do
    newest = Map.new(input.counted, &{&1.list_entry_id, &1.id})

    counted =
      for session <- input.counted do
        if newest[session.list_entry_id] == session.id do
          still_open =
            session.still_open != false and Order.still_open?(input, session.list_entry_id)

          {1, _rows} =
            Repo.update_all(from(s in Session, where: s.id == ^session.id),
              set: [still_open: still_open]
            )

          %{session | still_open: still_open}
        else
          session
        end
      end

    %{input | counted: counted}
  end

  # Whether the work item has feedback for a process of `listed` with a `feedback` start,
  # in the run `run` (`unhandled_feedback/4`).
  defp feedback?(work_item, stage, listed, run),
    do: unhandled_feedback(work_item, stage, listed, run) != []

  # The feedback of the work item for the processes of `listed` with a `feedback` start:
  # each open note (`feedback_notes/3`, with those that only `run` reads) that is feedback
  # (`feedback?/1`) and that nothing handled since (`feedback_handled_at/5`).
  defp unhandled_feedback(work_item, stage, listed, run \\ nil) do
    keys = for %{"id" => id, "when" => %{"feedback" => _new}} <- listed, do: {:list, id}

    with [_ | _] <- keys,
         [_ | _] = notes <- Enum.filter(feedback_notes(work_item, [], run), &feedback?/1) do
      handled = feedback_handled_at(work_item, stage, keys, true, :process)
      unhandled = Enum.filter(notes, &after?(&1, handled))
      spans = escalation_spans(work_item)
      {plain, others} = Enum.split_with(unhandled, &plain_answer?(&1, spans))
      others ++ unhandled_plain(work_item, stage, true, plain)
    else
      [] -> []
    end
  end

  # When the newest reader of feedback that handled it for `reader` started, nil for none:
  # a stage's workflow entry with `{feedback: new}` and a process with a `feedback` start
  # count for each other, so neither sorts what the other did. It is read for `stage` and
  # for `keys`, `{:list, id}` of each such process (`list_handled_at/3`); for each other
  # stage whose entry reads feedback too where `reader` is `:process`, and only for the
  # first stage of such a process where it is `:stage`, as each stage reads feedback once
  # for itself.
  defp feedback_handled_at(work_item, stage, keys, strict?, reader) do
    version = Processes.version_for(work_item)

    others =
      for other <- Processes.stages(version),
          other["id"] != stage["id"],
          places = feedback_places(version, other, reader),
          places != [],
          do: handled_at(work_item, other, strict?, places, nil)

    own = handled_at(work_item, stage, strict?, feedback_places(version, stage, :process), nil)
    latest([list_handled_at(work_item, keys, strict?), own | others])
  end

  # The places in `stage`, `{entry, loop_entry, workflow}`, whose sessions read feedback in
  # `version`: its workflow entries with `{feedback: new}` (`Runner.feedback_keys/1`), and,
  # for the first stage of a process with a `feedback` start, the place its start runs, as
  # after an answer the process's row runs that place again. For the reader `:stage`
  # (`feedback_handled_at/5`), the latter alone.
  defp feedback_places(version, stage, reader \\ :process) do
    started =
      for %{"stage" => id, "workflow" => workflow} <- feedback_starts(version),
          id == stage["id"],
          do: stage |> Place.start() |> Tuple.insert_at(2, workflow)

    if reader == :stage, do: started, else: Enum.uniq(Runner.feedback_keys(stage) ++ started)
  end

  # The start entries (`Apiary.Processes.start_entries/1`) of `version` with `{feedback:
  # new}`.
  defp feedback_starts(version),
    do:
      for(
        %{"when" => %{"feedback" => _new}} = entry <- Processes.start_entries(version) || [],
        do: entry
      )

  # Whether `place`, `run` or a session of it, runs a place that reads feedback: a process
  # with a `feedback` start, or a place of the run's stage (`feedback_places/2`), in the
  # version of the run.
  defp reads_feedback?(run, place \\ nil)
  defp reads_feedback?(%DispatchRun{process_version_id: nil}, _place), do: false

  defp reads_feedback?(run, place) do
    version = Processes.get_version!(run.process_version_id)
    id = run.list_entry_id
    stage = Processes.run_stage(version, run.stage_id)

    cond do
      is_binary(id) ->
        Enum.any?(feedback_starts(version), &(&1["id"] == id))

      is_nil(stage) ->
        false

      place == nil and Processes.shared_run?(stage) ->
        feedback_places(version, stage) != []

      true ->
        entry_key(stage, place || run) in feedback_places(version, stage)
    end
  end

  # read_comments!/4: `session` of `run` ended with `verdict`. A session that reads feedback
  # (`reads_feedback?/2`) and ended `passed` or `changes-requested` handled the comments from
  # outside that it read with no act of a member (`Apiary.Facts.Comments.read_by/3`).
  defp read_comments!(work_item, run, session, verdict) do
    if handled?(verdict) and reads_feedback?(run, session),
      do: Comments.read_by(work_item, run, session.inserted_at),
      else: :ok
  end

  # The same for `run`, which ended with `result` and kept no session: it read them from
  # its claim.
  defp run_read_comments!(work_item, run, result) do
    with true <- handled?(result) and newest_session(run) == nil and reads_feedback?(run, run),
         %DateTime{} = at <- claimed_at(run) do
      Comments.read_by(work_item, run, at)
    else
      _none -> :ok
    end
  end

  # The same for a member's accept of `escalation`: the accept handles what the session
  # that raised it read (`escalate_read_at/1`).
  defp accepted_comments!(work_item, escalation, :accept) do
    case escalate_read_at(escalation) do
      {run, at} -> Comments.read_by(work_item, run, at)
      nil -> :ok
    end
  end

  defp accepted_comments!(_work_item, _escalation, _resolution), do: :ok

  # The run of `escalation` and when its newest session started, or its claim for a run
  # that kept none, where that session reads feedback (`reads_feedback?/2`) and its verdict
  # is `escalate`: what it read, an accept handles. Nil for any other, such as a session
  # that failed, which sorted nothing. The verdict of a session that keeps no number of it,
  # in a stage without `shared_run`, is the newest of the run, which runs one session.
  defp escalate_read_at(%Escalation{run_id: id}) when is_binary(id) do
    run = Repo.get!(DispatchRun, id)
    session = newest_session(run)

    verdict =
      if session && session.verdict_number,
        do: session_verdict_at(run, session.verdict_number, false),
        else: newest_verdict(run)

    with true <- reads_feedback?(run, session || run),
         {:verdict, :escalate, _points} <- verdict,
         %DateTime{} = at <- if(session, do: session.inserted_at, else: claimed_at(run)) do
      {run, at}
    else
      _none -> nil
    end
  end

  defp escalate_read_at(%Escalation{}), do: nil

  # When a member took `run` in a program on their computer, else when a pool last claimed
  # it; nil for never.
  defp claimed_at(%DispatchRun{id: id}),
    do:
      Repo.one(
        from r in DispatchRun,
          left_join: m in Run,
          on: m.dispatch_run_id == r.id,
          left_join: d in Dispatches.Dispatch,
          on: d.dispatch_run_id == r.id,
          where: r.id == ^id,
          select: type(coalesce(max(m.member_since), max(d.claimed_at)), :utc_datetime_usec)
      )

  # When the newest session of the work item's runs that handled feedback started, of the
  # processes with one of `keys`, `{:list, id}`; nil for none.
  # A session that ended once a newer run was queued handled none, nor did one of a run
  # whose versions count for nothing (`Apiary.Runs.Run.versions_not_counted?/1`). Each
  # other counts by the state it ended in and by its verdict, however its run went on or
  # ended. The start run's session (`start_run/3`) handled none: the stage it starts reads
  # the feedback.
  defp list_handled_at(_work_item, [], _strict?), do: nil

  defp list_handled_at(work_item, keys, strict?) do
    from(s in Session,
      as: :session,
      join: d in DispatchRun,
      as: :run,
      on: d.id == s.dispatch_run_id,
      left_join: r in subquery(Run.registered()),
      on: r.dispatch_run_id == d.id,
      where: d.work_item_id == ^work_item.id and not is_nil(d.stage_id) and s.sequence >= 1,
      where: s.source != :list or not exists(newer_run()),
      where: not exists(Run.not_counted_dispatch_run(:run, :id)),
      order_by: [s.dispatch_run_id, s.sequence],
      select: {d, s, %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}
    )
    |> Repo.all()
    |> Enum.chunk_by(fn {run, _session, _registered} -> run.id end)
    |> started_sessions()
    |> handling_sessions(nil, keys, nil, strict?)
    |> newest_handled()
  end

  # process_started!/3 keeps a start of the process `entry`, an entry of a
  # `qory.process/v2` file (`Apiary.Processes.start_entries/1`), in the work item's live
  # row of that process, which enters its first stage, running at the stage's first
  # entry, whose workflow the entry's session runs, made where it has none, with `fields`
  # besides, as `chain`; a live row goes on as it is: a session of the entry starts
  # (`next_answer/3`), or a result starts the process (`then_start/7`). The session's end
  # steps the row (`process_step/5`). An entry with no `start` has no row.
  defp process_started!(work_item, entry, fields)

  defp process_started!(%WorkItem{} = work_item, %{"start" => _start} = entry, fields) do
    {at, loop_at} =
      with {version, _entries} <- file_entries(Repo.get!(Workspace, work_item.workspace_id)),
           %{} = stage <- Processes.run_stage(version, entry["stage"]),
           do: Place.start(stage),
           else: (_none -> {0, nil})

    place = [
      stage_id: entry["stage"],
      stage_state: :running,
      stage_round: 1,
      stage_entered_at: DateTime.utc_now(),
      stage_entry: at,
      loop_entry: loop_at,
      stage_loop_rounds: %{},
      stage_workflow: entry["workflow"]
    ]

    # A live row of the process holds a new start (`not_running/2`): the row goes on.
    {_count, _rows} =
      Repo.insert_all(
        WorkItemProcess,
        [
          [
            organisation_id: work_item.organisation_id,
            workspace_id: work_item.workspace_id,
            work_item_id: work_item.id,
            process_id: entry["id"],
            inserted_at: DateTime.utc_now(),
            updated_at: DateTime.utc_now()
          ] ++ place ++ fields
        ],
        on_conflict: :nothing,
        conflict_target:
          {:unsafe_fragment,
           "(work_item_id, process_id) WHERE work_item_id IS NOT NULL AND ended_at IS NULL"}
      )

    :ok
  end

  defp process_started!(_work_item, _entry, _fields), do: :ok

  # process_step/5 is the end of `session`, a session of a process of a
  # `qory.process/v2` file (`process_started!/3`) that ended in `state` with the verdict
  # `pushed` (`session_verdict/2`): the process's live row steps on it, as on the end of a
  # run of the entry it is at (`Runner.step/4`). From there the stage runner runs the
  # row's stages, their sequences, gates, loops and rounds, as for the taken-in process,
  # with runs of their own (`queue!/4`). A row whose stage the file has no more ends. A
  # session that stopped asks a person on the row, as a stopped run of the taken-in row
  # does. Where the step ends the process at its last stage with `passed` or
  # `changes-requested`, the process that its `then` names starts (`then_after!/4`).
  # `{true, the chain question of that start or nil}`; `{false, nil}`, stepping no row,
  # where the workspace's current file is no `qory.process/v2` file or no longer has the
  # session's process.
  defp process_step(work_item, run, session, state, pushed) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    with {version, entries} <- file_entries(workspace),
         %{} = entry <- Enum.find(entries, &(&1["id"] == session.list_entry_id)) do
      {true, row_step(work_item, run, session, version, entry["id"], {state, pushed})}
    else
      _list -> {false, nil}
    end
  end

  defp row_step(work_item, run, session, version, process_id, {state, pushed}) do
    row =
      Repo.one(
        from p in WorkItemProcess,
          where: p.work_item_id == ^work_item.id and p.process_id == ^process_id,
          where: is_nil(p.ended_at)
      )

    case row && Processes.run_stage(version, row.stage_id) do
      nil when is_nil(row) ->
        nil

      nil ->
        now = DateTime.utc_now()

        Repo.update_all(from(p in WorkItemProcess, where: p.id == ^row.id),
          set: [stage_state: :done, ended_at: now, updated_at: now]
        )

        nil

      stage ->
        side = at_row(work_item, row)

        # The questions the session left open ask on the row.
        open =
          if match?(%Session{id: id} when id == session.id, asker(work_item)),
            do: asked!(row, work_item, run, session),
            else: []

        result = session_result(state, pushed, open)

        facts =
          side
          |> facts(version, stage)
          |> Map.put(:judges, run_judges?(run.id, session.workflow))

        outcome = step(side, stage, {:run, result}, facts)
        {side, _run} = apply_outcome(side, version, stage, outcome, run.id, nil)
        then_after!(side, result_outcome(result), run, session.inserted_at)
    end
  end

  # The questions that `session`, the session of the process of `row` that asked last
  # (`asker/1`), left open in `run`, a run of the taken-in row of `work_item`: those open
  # now that were not open when it started, kept on the row (`asked`), whose questions
  # they are (`row_questions/2`).
  defp asked!(row, work_item, run, session) do
    before = MapSet.new(open_before(work_item, run, session.inserted_at), & &1["id"])
    open = Enum.reject(open_questions(work_item, run), &(&1["id"] in before))

    if open != [] do
      {1, _rows} =
        Repo.update_all(from(p in WorkItemProcess, where: p.id == ^row.id),
          set: [asked: Enum.uniq(row.asked ++ Enum.map(open, & &1["id"]))]
        )
    end

    open
  end

  # The result of a run or a session that ends a process at its last stage, for its
  # `then`: `passed` or `changes-requested`; nil for any other.
  defp result_outcome({:verdict, outcome, _points})
       when outcome in [:passed, :changes_requested],
       do: outcome

  defp result_outcome(_result), do: nil

  # then_after!/4 is the `then` of the process whose row `work_item` carries, where the
  # step that gave `work_item` ended that row at its last stage (`end_row!/3`) with
  # `outcome`, the result of `run` at `at`: its start (`then_start/7`), with the chain
  # question of that start, nil for none. Nil for a row that goes on, for any other
  # outcome, and for the taken-in row, whose last stage closes the work item.
  defp then_after!(work_item, outcome, run, at) do
    with true <- side?(work_item) and outcome != nil and run != nil,
         %WorkItemProcess{stage_state: :done, ended_at: %DateTime{}} = row <-
           Repo.get(WorkItemProcess, work_item.process_row_id),
         {version, entries} <- file_entries(Repo.get!(Workspace, work_item.workspace_id)),
         %{} = entry <- Enum.find(entries, &(&1["id"] == row.process_id)) do
      then_start(work_item, {run, at}, version, entries, entry, outcome, row.chain)
    else
      _none -> nil
    end
  end

  # process_then!/3 is `then_after!/4` for a step that is no `:list` session's:
  # `outcome` is the result of the run `run_id`, whose end stepped the row, or `:passed`
  # for a person's act, with `run_id` nil, whose run is then the newest of the row. Its
  # chain question asks a person on the taken-in process, as a session's does
  # (`ask_locked!/3`). After a person's act no run ends, so the run of the process that
  # `then` names is queued here (`Apiary.Facts.Starter.row_ended/1`).
  defp process_then!(work_item, outcome, run_id) do
    with true <- side?(work_item) and outcome != nil,
         run = if(run_id, do: Repo.get(DispatchRun, run_id), else: row_run(work_item)),
         %{} = question <- then_after!(work_item, outcome, run, DateTime.utc_now()) do
      ask_locked!(lock!(work_item.id), question, run && run.id)
    else
      nil when is_nil(run_id) and work_item.stage_state == :done ->
        _started = Apiary.Facts.Starter.row_ended(work_item.id)
        :ok

      _none ->
        :ok
    end
  end

  # The newest run of the row that `work_item` carries, else of its take in; nil for none.
  defp row_run(work_item) do
    Repo.one(
      from r in DispatchRun,
        where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
        order_by: [
          desc:
            fragment(
              "COALESCE(? = ?, false)",
              r.work_item_process_id,
              type(^work_item.process_row_id, :binary_id)
            ),
          desc: r.attempt
        ],
        limit: 1
    )
  end

  # then_start/7 is the `then` of the process `entry` for `outcome`, the result of `run`,
  # whose session or end came at `at`. Where the work item is in no live row of the
  # process that it names, it starts that process: a record of the start
  # (`Apiary.Facts.MemberStart.open_process/4`), at `at`, so the next session of the
  # process closes it, which the answer order reads, and the process's row with `chain`,
  # the starts in a row up to it; its run starts once `run` ends
  # (`Apiary.Facts.Starter.run_ended/1`), or joins a run of that process
  # (`queue_fact_run/3`), in the target of `run`. Where that passes the file's `chain_limit`, 5 where it has none,
  # it asks a person instead: the question, nil for none. Where the work item is in a live
  # row of it, it moves that row to the stage that `then` names (`then_move!/5`): the one
  # move across processes, such as the taken-in process back to Build. It never moves a row
  # forward: a row at an earlier stage stays as it is, and nothing starts or asks.
  defp then_start(work_item, {run, at}, version, entries, entry, outcome, chain) do
    key = if outcome == :passed, do: "passed", else: "changes-requested"

    with %{"process" => id} = to <- (entry["then"] || %{})[key] do
      started_by = %{"run" => run.run_id, "process" => entry["id"]}
      target = Enum.find(entries, &(&1["id"] == id))

      row = live_row(work_item, id)
      joins? = target != nil and process_live_run(work_item, id, run.target_id) != nil

      cond do
        is_nil(target) and is_nil(row) ->
          nil

        row != nil and not joins? and before?(version, row, to["stage"]) ->
          nil

        # The question of a move keeps the stage, which its Continue moves to (`go_on/4`).
        chain + 1 > (version.document["chain_limit"] || 5) ->
          point = Points.chain_limit(entry["name"], chain, id, started_by)

          %{
            cause: :round_limit,
            points: [if(row && not joins?, do: Map.put(point, "move", to["stage"]), else: point)],
            questions?: false
          }

        # A join counts as a start: the row that its session makes, or the row of the
        # run's session, has the chain (`then_chain/2`).
        joins? ->
          :ok = MemberStart.open_process(work_item, id, started_by, at)
          if row, do: :ok = chained!(row, chain + 1)
          nil

        row ->
          :ok = chained!(row, chain + 1)
          then_move!(work_item, row, version, to["stage"], run)

        true ->
          :ok = MemberStart.open_process(work_item, id, started_by, at)
          :ok = process_started!(work_item, target, chain: chain + 1)
          nil
      end
    else
      _none -> nil
    end
  end

  # then_move!/5 moves `row`, the live row of a process of the work item that no run of
  # its start steps (`then_start/7` joins such a run), to its stage
  # `stage_id`, as a return does, for the `then` of the process that
  # `run` ended: the stage is entered again from its start, and an open question of the row
  # closes. A run of the row that waits for a machine ends, and one that goes on ends at its
  # next session, as a newer run of the row is queued. A run that a member named a change
  # request for moves nothing, and neither does a move forward (`before?/3`). Nil, as a move
  # asks nothing.
  #
  # Where the verdict of `run` has a `go_back` point, the stage's runs read it as a return
  # (`returned_inputs/4`), and the runs that wait for failed checks end: the stage's work
  # comes first (`checks_held?/1`).
  defp then_move!(work_item, row, version, stage_id, run) do
    moved = at_row(lock!(work_item.id), row)

    with nil <- run.named_change_request_id,
         %{} = stage <- Processes.run_stage(version, stage_id),
         false <- before?(version, moved, stage_id) do
      asked? = asks_back?(run)
      position = if asked?, do: %{entry: run.stage_entry || 0, loop_entry: run.loop_entry}
      if asked?, do: _ended = end_start_runs(moved, waiting_checks(moved))
      :ok = end_waiting_at(moved, dynamic([r], is_nil(r.list_entry_id) and ^row_runs(moved)))
      :ok = close_open(moved, :close, nil, nil)
      :ok = returned!(moved, [run.id], stage_id, version, nil, position)
      :ok = runner_move!(moved, version, moved.stage_id, stage_id)
      {_work_item, _run} = enter_locked(moved, version, stage)
    end

    nil
  end

  # Whether `at`, a row or a work item at its row, is at a stage before `stage_id` in their
  # process.
  defp before?(version, at, stage_id),
    do: forward?(version, %{"id" => at.stage_id}, %{"id" => stage_id})

  # Whether the newest verdict of `run` is `changes-requested` with a `go_back` point.
  defp asks_back?(run) do
    case session_verdict(run, nil) do
      {{:verdict, :changes_requested, [_ | _] = points}, _number} ->
        Enum.any?(points, &(&1["action"] == "go_back"))

      _other ->
        false
    end
  end

  # The runs of the work item that wait for a machine and that failed checks started.
  defp waiting_checks(%WorkItem{id: id}) do
    Repo.all(
      from r in DispatchRun,
        where: r.work_item_id == ^id and r.state == :waiting and not is_nil(r.list_entry_id),
        where: is_nil(r.continues_id),
        where: fragment("?->>'event'", r.started_by) == "change.checks_failed",
        select: r.id
    )
  end

  # checks_held?/1 is whether failed checks start no run on `work_item` now: a run of another
  # process sent it back to its stage with a `go_back` point (`then_move!/5`), and that
  # stage's runs pushed nothing since, so the checks are those of the work that they are to
  # change. A push or the stage's end lets the checks still open start their run
  # (`Apiary.Facts.Starter`).
  #
  # shortcut: qory's merge of the base before the stage's first session counts as a push;
  # tell the two apart once a run for its checks is seen waiting beside the stage.
  @doc false
  @spec checks_held?(WorkItem.t()) :: boolean
  def checks_held?(%WorkItem{id: id, take_in: take_in} = work_item) do
    case then_return(work_item) do
      {_run, at} ->
        not Repo.exists?(
          from c in Apiary.Runs.PushedCommit,
            join: r in Run,
            on: r.id == c.run_id,
            join: d in DispatchRun,
            on: d.id == r.dispatch_run_id,
            where: d.work_item_id == ^id and d.take_in == ^take_in and c.at > ^at,
            where: is_nil(d.list_entry_id) and is_nil(d.work_item_process_id)
        )

      nil ->
        false
    end
  end

  # The newest return of the work item to the stage it is at by a run of another process
  # with a `go_back` point (`then_move!/5`), `{run, at}`, while the stage's gate has not
  # passed since (`left_since?/3`); nil for none.
  defp then_return(%WorkItem{stage_id: stage_id} = work_item) when is_binary(stage_id) do
    stage = %{"id" => stage_id}

    with {_run, at} = return <-
           work_item
           |> returned_runs(stage)
           |> Enum.find(fn {run, _at} -> process_run_of?(run) end),
         false <- left_since?(work_item, stage, at) do
      return
    else
      _none -> nil
    end
  end

  defp then_return(%WorkItem{}), do: nil

  # Whether `run` is a run of a process other than the taken-in one: of its start, or of its
  # row.
  defp process_run_of?(%DispatchRun{list_entry_id: entry_id, work_item_process_id: row_id}),
    do: is_binary(entry_id) or is_binary(row_id)

  # The row `row` counts `chain` starts in a row (`then_start/7`).
  defp chained!(%WorkItemProcess{id: id}, chain) do
    {1, _rows} =
      Repo.update_all(from(p in WorkItemProcess, where: p.id == ^id), set: [chain: chain])

    :ok
  end

  # then_chain/2 is the chain of the row that a session of the process `entry_id` makes
  # (`next_answer/3`): one more than the row of the process whose `then` started it, where
  # an open start of it came from one that joined the run (`then_start/7`). A process whose
  # `then` sent the work item back to its stage and that starts again before that stage's
  # gate passed goes on with the count of that move, so two that go back and forth reach
  # `chain_limit`. Else 0.
  defp then_chain(work_item, entry_id) do
    from(f in Apiary.Facts.Fact,
      join: p in WorkItemProcess,
      on:
        p.work_item_id == f.work_item_id and
          p.process_id == fragment("?->>'process'", f.started_by),
      where: f.work_item_id == ^work_item.id and f.kind == "process.start",
      where: f.key == ^entry_id and f.state == :open and is_nil(f.handled_at),
      order_by: [desc: p.inserted_at],
      limit: 1,
      select: p.chain
    )
    |> Repo.one()
    |> case do
      nil -> returned_chain(work_item, entry_id)
      chain -> chain + 1
    end
  end

  defp returned_chain(work_item, entry_id) do
    with {run, _at} <- then_return(work_item),
         ^entry_id <- run_process(run) do
      Repo.one!(
        from p in WorkItemProcess,
          where: p.id == ^work_item.taken_in_work_item_process_id,
          select: p.chain
      )
    else
      _other -> 0
    end
  end

  defp live_row(work_item, process_id) do
    Repo.one(
      from p in WorkItemProcess,
        where: p.work_item_id == ^work_item.id and p.process_id == ^process_id,
        where: is_nil(p.ended_at)
    )
  end

  # The entries of `entries` but the processes of a v2 file whose row on the work item
  # went on past its start, which a new start of such a process joins in place of a run
  # of its own: the next session of a run of the row reads it (`row_read!/4`). A row with a
  # run that goes on is read at that run's next session; a row that waits for a person, at
  # the session of the run that the answer queues; a row at its gate, at the first session
  # of the next stage's run once the gate passes. Where the row ends first, its end starts
  # a run (`Apiary.Facts.Starter.row_ended/1`). A row that a start made and whose run goes
  # on (`process_started!/3`) takes its session: the start joins that run.
  defp not_running(entries, work_item) do
    case for(%{"start" => _start, "id" => id} <- entries, do: id) do
      [] ->
        entries

      ids ->
        live =
          Repo.all(
            from p in WorkItemProcess,
              as: :row,
              where: p.work_item_id == ^work_item.id and p.process_id in ^ids,
              where: is_nil(p.ended_at),
              where:
                p.stage_state != :running or
                  exists(
                    from r in DispatchRun, where: r.work_item_process_id == parent_as(:row).id
                  ),
              select: p.process_id
          )

        Enum.reject(entries, &(&1["id"] in live))
    end
  end

  # The answer to a chain question (`then_start/7`) starts each process it is about, with
  # the count of starts in a row again from 0: the cause of the run it queues, as the
  # result that asked started it, else a member's.
  defp chain_go_on(work_item, %{chain: [_ | _] = chain}) do
    entries = newest_entries(Repo.get!(Workspace, work_item.workspace_id))

    for {id, started_by} <- chain, %{} = target <- [Enum.find(entries, &(&1["id"] == id))] do
      :ok = MemberStart.open_process(work_item, id, started_by, DateTime.utc_now())
      :ok = process_started!(work_item, target, chain: 0)
    end

    {:process, chain |> hd() |> elem(1)}
  end

  defp chain_go_on(_work_item, _question), do: {nil, nil}

  # row_read!/4: a session of a run of a process's row reads the starts of that process
  # that were open when it started, and handles them as a session of the process's start
  # does (`handle_facts/4`): a start of a process whose row is past its start joins the
  # row's run (`not_running/2`); a Start a run on a comment, as the session starts
  # (`row_comments!/2`). `:ok` for a run of no such row.
  defp row_read!(work_item, %DispatchRun{work_item_process_id: row_id} = run, session, verdict)
       when is_binary(row_id) do
    process_id =
      Repo.one!(from p in WorkItemProcess, where: p.id == ^row_id, select: p.process_id)

    handle_facts(work_item, run, %{session | list_entry_id: process_id}, verdict)
  end

  defp row_read!(_work_item, _run, _session, _verdict), do: :ok

  # row_comments!/2: as a session of `run`, a run of a process's row, starts, each Start
  # a run on a comment that waits, of a change request whose run would be of that process
  # (`named_entry/2`), and whose clicker may still act, goes with the run, whose session
  # reads it (`Apiary.Facts.Comments.named_notes/2`). `:ok` for a run of no such row.
  defp row_comments!(work_item, %DispatchRun{work_item_process_id: row_id} = run)
       when is_binary(row_id) do
    process_id =
      Repo.one!(from p in WorkItemProcess, where: p.id == ^row_id, select: p.process_id)

    joined =
      work_item
      |> Comments.waiting()
      |> Enum.filter(
        &(named_entry(work_item, &1.change_request_id) == process_id and
            clicker_may?(&1, work_item))
      )

    Comments.went_with(work_item, joined, run)
  end

  defp row_comments!(_work_item, _run), do: :ok

  # Records that `session` of `run`, which ended with the verdict `verdict`, handled the
  # open records of its entry's kind that were open when it started, among the records
  # that the run reads (`Apiary.Facts.Reader.open/2`): those of the work item's change
  # requests (`Apiary.Facts.Reader.owned/1`) and of the one that a member named for the
  # run. For an `event` entry, where the verdict is `passed`, or `changes-requested` where
  # the process has a `then` for it: it handed on what is left. Feedback has no record
  # (`list_handled_at/3`). A member's start of the session's entry that was open when it
  # started closes, handled where the verdict is `passed` or `changes-requested`
  # (`MemberStart.session_ended/4`): a start is never run again.
  defp handle_facts(work_item, run, session, verdict) do
    handled? =
      match?({:verdict, outcome, _points} when outcome in [:passed, :changes_requested], verdict)

    :ok =
      MemberStart.session_ended(work_item, session.list_entry_id, session.inserted_at, handled?)

    handle_events(work_item, run, session, verdict)
  end

  defp handle_events(work_item, run, session, {:verdict, outcome, _points})
       when outcome in [:passed, :changes_requested] do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    in_force = entries_in_force(workspace, work_item)

    for %{"id" => id, "when" => %{"event" => kind}} = entry <- in_force,
        id == session.list_entry_id,
        outcome == :passed or is_map_key(entry["then"] || %{}, "changes-requested") do
      now = DateTime.utc_now()
      ids = for %{id: id, kind: ^kind} <- Apiary.Facts.Reader.open(work_item, run: run), do: id
      of_kind = for %{"id" => id, "when" => %{"event" => ^kind}} <- in_force, do: id

      records =
        from(f in Apiary.Facts.Fact,
          where: f.id in ^ids,
          where: f.kind == ^kind and f.state == :open,
          where: f.updated_at <= ^session.inserted_at
        )

      # Each entry of the kind handles the record apart; it is handled once every one did.
      stamp = DateTime.to_iso8601(now)

      Repo.update_all(
        from(f in records,
          update: [
            set: [
              handled_by:
                fragment("? || jsonb_build_object(?::text, ?::text)", f.handled_by, ^id, ^stamp)
            ]
          ]
        ),
        []
      )

      Repo.update_all(
        from(f in records,
          where:
            fragment("jsonb_exists_all(?, ?)", f.handled_by, type(^of_kind, {:array, :string}))
        ),
        set: [handled_at: now]
      )
    end

    :ok
  end

  defp handle_events(_work_item, _run, _session, _verdict), do: :ok

  # What a row keeps of the request that reports its session's end.
  defp reported(report) do
    [
      forager_session: report.session,
      state: report.state,
      reason: Map.get(report, :reason),
      draft_version: report[:draft_version],
      base: report[:base],
      base_version: report[:base_version]
    ]
  end

  # The run of the queue `id`, once a claim kept sessions for it (`claim_sessions!/5`): a
  # run of a stage with `shared_run: true`, one that answers by the answer order, a write
  # run of
  # a stage entry (`entry_stage/1`), or a start run.
  defp session_run(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %DispatchRun{} = run <- Repo.get(DispatchRun, id),
         true <-
           start_run?(run) or (shared_stage(run) || list_stage(run) || entry_stage(run)) != nil do
      {:ok, run}
    else
      _other -> {:error, :not_found}
    end
  end

  # The settings of the entries of the run's stage, as its claim kept them on its run
  # record (`claim_sessions!/5`); `:not_found` for a run no such claim registered.
  defp session_settings(%DispatchRun{id: id}) do
    case Repo.one(from r in Run, where: r.dispatch_run_id == ^id, select: r.session_settings) do
      %{} = settings -> {:ok, settings}
      nil -> {:error, :not_found}
    end
  end

  defp run_live(%DispatchRun{state: :ended}), do: {:error, :run_ended}

  defp run_live(run),
    do: if(Cancel.dispatch_run_cancelled?(run), do: {:error, :run_cancelled}, else: :ok)

  # The sessions of the run, in order, without the answer to the request before the first
  # (`first_answer/1`).
  defp sessions(%DispatchRun{id: id}) do
    Repo.all(
      from s in Session,
        where: s.dispatch_run_id == ^id and s.sequence >= 1,
        order_by: s.sequence
    )
  end

  # The row that keeps the answer to the run's request before its first session
  # (`first_session/2`); nil for a run that sent none.
  defp first_answer(%DispatchRun{id: id}),
    do: Repo.one(from s in Session, where: s.dispatch_run_id == ^id and s.sequence == 0)

  # started/1 is the rows of `sessions`, a run's sessions in order, of the sessions that
  # the run started: those a report ended and, unless the last answer was the end, the
  # open one, which the run is in.
  defp started(sessions) do
    {ended, open} = Enum.split_while(sessions, & &1.forager_session)

    if match?(%{response: %{"next" => "end"}}, List.last(ended)),
      do: ended,
      else: ended ++ open
  end

  # member_sessions/1 is the sessions that the run of the queue `id`, one that a member
  # has or had in a program on their computer, started, in order: the workflow, the state
  # it was reported with, nil for none, and by Qory Apiary's clock when it started and
  # when its end was reported. None for a run whose stage keeps no sessions, and for nil,
  # a run whose run of the queue is gone.
  @doc false
  @spec member_sessions(Ecto.UUID.t() | nil) :: [
          %{
            workflow: String.t() | nil,
            state: String.t() | nil,
            started_at: DateTime.t(),
            ended_at: DateTime.t() | nil
          }
        ]
  def member_sessions(nil), do: []

  def member_sessions(id) when is_binary(id) do
    started = from s in started_rows(), where: s.dispatch_run_id == ^id, order_by: s.sequence

    for session <- Repo.all(started) do
      %{
        workflow: session.workflow,
        state: session.state,
        started_at: session.inserted_at,
        ended_at: session.state && session.updated_at
      }
    end
  end

  # started_rows/0 is the rows of the sessions that the runs of the queue started, as
  # `started/1` has those of one run.
  @doc false
  @spec started_rows() :: Ecto.Query.t()
  def started_rows do
    from s in Session,
      as: :session,
      where: s.sequence >= 1,
      where: not (is_nil(s.forager_session) and exists(end_answer(:session)))
  end

  # newest_session/1 is the newest session of `run`, a run of the queue of a stage with
  # `shared_run: true` (`Apiary.Stages.Session`): the session the run is in, or ended
  # last; nil for a run with none. Its `workflow` is the run's workflow now, as the run's
  # columns keep only its first session's.
  @doc false
  @spec newest_session(DispatchRun.t()) :: Session.t() | nil
  def newest_session(%DispatchRun{id: id} = run) when is_binary(id),
    do: run |> sessions() |> started() |> List.last()

  def newest_session(%DispatchRun{}), do: nil

  # newest_stage_session/1 is the newest session of `run` that ran, or is to run, an entry
  # of its stage; nil for a run with none. Its `stage_entry`, `loop_entry` and `round` are
  # the run's place in the stage now, as the run's columns keep only its first session's.
  @doc false
  @spec newest_stage_session(DispatchRun.t()) :: Session.t() | nil
  def newest_stage_session(%DispatchRun{id: id} = run) when is_binary(id),
    do: run |> sessions() |> Enum.filter(&(&1.source == :stage)) |> List.last()

  def newest_stage_session(%DispatchRun{}), do: nil

  # request_session/2 is the session of `run` that sent a run API request with the query
  # `session=number`, Forager's number of the session; nil for a run with no sessions.
  # The row with that `forager_session`; for a number above every reported one, the open
  # row (`forager_session` nil), as Forager's number is stored only when the session
  # ends. Any other number, nil and 0 are the newest session. `sequence` is never
  # compared with `number`.
  @doc false
  @spec request_session(DispatchRun.t(), non_neg_integer | nil) :: Session.t() | nil
  def request_session(%DispatchRun{id: id} = run, number)
      when is_binary(id) and is_integer(number) and number > 0 do
    sessions = sessions(run)
    reported = Enum.filter(sessions, & &1.forager_session)

    sent = Enum.find(reported, &(&1.forager_session == number))
    later? = Enum.all?(reported, &(&1.forager_session < number))
    open = later? && open(sessions)

    sent || open || sessions |> started() |> List.last()
  end

  def request_session(%DispatchRun{} = run, _number), do: newest_session(run)

  # can_return?/2 is whether a `changes-requested` verdict with no points returns
  # `work_item` from the entry that `run`, a run of it, is at: the entry has a return key
  # that counts there (`Runner.return_key/3`), also once the key's limit is reached. The
  # place and the process version are those of the step on that verdict (`session_stage/2`,
  # `at_run_place/2`): false for a run that steps no stage, for a run with no place, and
  # once the work item is in another stage. False in a loop, where only a verdict with a
  # `go_back` point returns.
  @doc false
  @spec can_return?(WorkItem.t(), DispatchRun.t()) :: boolean
  def can_return?(%WorkItem{} = work_item, %DispatchRun{} = run) do
    work_item = at_row(work_item, run.work_item_process_id)

    with {:ok, version, stage} <- session_stage(work_item, run),
         %{loop_entry: nil} = position <- work_item |> at_run_place(run) |> position(stage) do
      Runner.return_key(stage, position, %{earlier: earlier_names(version, stage)}) != nil
    else
      _no_place_or_loop -> false
    end
  end

  # goes_on_after_passed?/4 is whether the sequence of `stage`, a stage of the process
  # version `version`, goes on to a later entry when the run at `place` ends `passed`
  # (`Runner.goes_on_after_passed?/3`), with the condition facts of `work_item` as they are
  # now. `place` is the run's `entry` and `loop_entry`; false where `entry` is nil, as the
  # run's place is not known. Call it with the work item locked. If a condition changes
  # before the run's session ends, the end of the sequence still stops the stage.
  @doc false
  @spec goes_on_after_passed?(WorkItem.t(), Processes.Version.t(), map, %{
          entry: non_neg_integer | nil,
          loop_entry: non_neg_integer | nil
        }) :: boolean
  def goes_on_after_passed?(_work_item, _version, _stage, %{entry: nil}), do: false

  def goes_on_after_passed?(%WorkItem{} = work_item, version, stage, place) do
    artifacts = Artifacts.list(work_item)
    approvals = approvals_by_version(work_item)
    facts = condition_facts(work_item, version, stage, artifacts, false, approvals)
    Runner.goes_on_after_passed?(stage, place, facts)
  end

  # session_workflow/1 is the workflow of `run` now: for a run of a stage with
  # `shared_run: true`, that of its newest session (`newest_session/1`), else the run's.
  @doc false
  @spec session_workflow(DispatchRun.t()) :: String.t() | nil
  def session_workflow(%DispatchRun{} = run) do
    case newest_session(run) do
      nil -> run.workflow
      session -> session.workflow
    end
  end

  # session_credential/2 is the `model_provider_credential_name` that the claim of `run`,
  # a registered run with sessions, kept for its session number
  # `session` (`claim_sessions!/5`): the key whose group that session starts on. The
  # session is the one a report numbered `session` ended, else the open session
  # (`open_session/1`), the one a run that paused was in. Nil for a session of the default
  # model provider credential's group, and for a run with no session settings. Reads the
  # run's sessions as `session_rows_by_dispatch_run/1` does.
  @doc false
  @spec session_credential(map, pos_integer) :: String.t() | nil
  def session_credential(
        %{dispatch_run_id: dispatch_run_id, session_settings: %{} = settings},
        session
      )
      when is_binary(dispatch_run_id) and is_integer(session) do
    case numbered_session(dispatch_run_id, session) do
      %Session{} = session ->
        get_in(settings, [settings_place(session), "model_provider_credential_name"])

      _none ->
        nil
    end
  end

  def session_credential(_run, _session), do: nil

  # list_session?/2 says whether the session number `session` of `run`, a run as
  # `session_credential/2` takes it, is one of a run of a process that starts besides at
  # take in (`source: :list`).
  @doc false
  @spec list_session?(map, pos_integer) :: boolean
  def list_session?(%{dispatch_run_id: id}, session)
      when is_binary(id) and is_integer(session),
      do: match?(%Session{source: :list}, numbered_session(id, session))

  def list_session?(_run, _session), do: false

  # The session of the run of the queue `id` that a report numbered `session` ended, else
  # the open one; nil for none.
  defp numbered_session(id, session) do
    sessions = Map.get(session_rows_by_dispatch_run([id]), id, [])

    Enum.find(sessions, &(&1.forager_session == session)) ||
      Enum.find(sessions, &is_nil(&1.forager_session))
  end

  # session_rows_by_dispatch_run/1 is the stored `Session` rows of the runs of the queue
  # `dispatch_run_ids`, by run of the queue, each run's newest first: one read for every
  # run, without a session that did not start (`started/1`). Unlike `run_sessions/1`,
  # which a page reads by public id, it has the `:list` sessions and reads no session
  # records or verdicts.
  @doc false
  @spec session_rows_by_dispatch_run([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [Session.t()]}
  def session_rows_by_dispatch_run([]), do: %{}

  def session_rows_by_dispatch_run(dispatch_run_ids) when is_list(dispatch_run_ids) do
    Repo.all(
      from s in Session,
        where: s.dispatch_run_id in ^Enum.uniq(dispatch_run_ids) and s.sequence >= 1,
        order_by: [s.dispatch_run_id, s.sequence]
    )
    |> Enum.group_by(& &1.dispatch_run_id)
    |> Map.new(fn {id, sessions} -> {id, sessions |> started() |> Enum.reverse()} end)
  end

  # open_session/1 is the newest session of `run` that started and that no report ended:
  # the session a run that paused was in; nil for none.
  @doc false
  @spec open_session(DispatchRun.t()) :: Session.t() | nil
  def open_session(%DispatchRun{id: id} = run) when is_binary(id),
    do: run |> sessions() |> open()

  def open_session(%DispatchRun{}), do: nil

  defp open(sessions),
    do: sessions |> started() |> Enum.reverse() |> Enum.find(&is_nil(&1.forager_session))

  # ended_after_session/1 is the number of the session after which `run` ended, for a run
  # that ran a session: one whose dispatch was handed over or whose run record registered
  # a start, and that has a session (`newest_session/1`): a run of a stage with
  # `shared_run: true`, and a run of any other stage that the claim kept a session for,
  # as it answers by the answer order (`list_run?/2`) or writes. Both send next-session
  # requests
  # (`next_session/2`). The lines of `next_session_failed`, `ticket_gone` and
  # `inputs_invalid` all read it. Nil for any other run, such as
  # one a claim ended, whose sessions an earlier claim that lapsed kept. The number is the
  # place of the run's last session in the list of Start sessions on the run page, 1 to
  # n, the `sessions` of `Apiary.Runs.Preparation.read/3`, so the two agree; else the
  # count of its session records once retention deleted the events, else Qory Apiary's
  # `sequence` of the newest session whose end the run reported, for a run with neither.
  # An agent hook's session, which qory runs with no next-session request, is in that
  # list and has no `sequence`. Nil too for a run that started,
  # recorded and reported no session: it ended before its first session
  # (`awaited_first_session?/1`).
  @doc false
  @spec ended_after_session(DispatchRun.t()) :: pos_integer | nil
  def ended_after_session(%DispatchRun{} = run) do
    case last_session(run) do
      {:kept, {number, _workflows}} -> number
      _none -> nil
    end
  end

  # ended_after_session_named/1 is `ended_after_session/1` with the name the run page
  # gives that session without "Start session: " (`Apiary.Runs.Sessions.names/1`):
  # `{2, "Plan implementation (2)"}`; the name is nil for a session with no workflow. Nil
  # where `ended_after_session/1` is nil.
  @doc false
  @spec ended_after_session_named(DispatchRun.t()) :: {pos_integer, String.t() | nil} | nil
  def ended_after_session_named(%DispatchRun{} = run) do
    case last_session(run) do
      {:kept, {number, workflows}} ->
        names = workflow_names(Repo.get!(Workspace, run.workspace_id))

        name =
          workflows
          |> Enum.map(&(&1 && workflow_name(names, &1)))
          |> Apiary.Runs.Sessions.names()
          |> List.last()

        {number, name}

      _none ->
        nil
    end
  end

  # awaited_first_session?/1 says whether `run` ran, kept a session and ended before it
  # reported or started one: its request before the first session is the only one it can
  # have sent (`next_session/2`, session 0). `ended_after_session/1` is nil for it, as for
  # a run that kept no session.
  @doc false
  @spec awaited_first_session?(DispatchRun.t()) :: boolean
  def awaited_first_session?(%DispatchRun{} = run), do: last_session(run) == {:kept, nil}

  # Whether `run` ran and kept a session, and the number of the last session it ran with
  # the workflow of each session up to it, in order: `{:kept, {number, workflows}}`; `{:kept,
  # nil}` for a run whose run page lists no session and that has no session record and
  # reported no session's end; `:none` for any other run.
  defp last_session(%DispatchRun{id: id} = run) when is_binary(id) do
    ran? =
      Repo.exists?(
        from d in Apiary.Dispatches.Dispatch,
          where: d.dispatch_run_id == ^id and not is_nil(d.handed_over_at)
      ) or
        Repo.exists?(from r in Run, where: r.dispatch_run_id == ^id and not is_nil(r.started_at))

    if ran? and newest_session(run) != nil,
      do: {:kept, listed_sessions(run) || recorded_sessions(id) || reported_sequence(run)},
      else: :none
  end

  defp last_session(%DispatchRun{}), do: :none

  # Qory Apiary's `sequence` of the newest session of the run of the queue `run` whose end
  # the run reported, with the workflow of each session up to it, as
  # `Apiary.Runs.Sessions.workflows/2` reads it; nil for none.
  defp reported_sequence(%DispatchRun{id: id} = run) do
    sessions =
      Repo.all(
        from s in Session,
          where: s.dispatch_run_id == ^id and s.sequence >= 1,
          select: {s.sequence, s.workflow, s.forager_session}
      )

    case for({sequence, _workflow, forager} <- sessions, forager != nil, do: sequence) do
      [] ->
        nil

      reported ->
        number = Enum.max(reported)
        workflows = Map.new(sessions, fn {sequence, workflow, _} -> {sequence, workflow} end)
        {number, for(n <- 1..number, do: Map.get(workflows, n) || run.workflow)}
    end
  end

  # How many agent sessions the run page of `run`'s newest run record lists
  # (`Apiary.Runs.Preparation.read/3`), read in the run's workspace as the instance, with
  # the workflow of each, as the run page reads it (`Apiary.Runs.Sessions.workflows/2`);
  # nil for none.
  defp listed_sessions(%DispatchRun{id: id} = run) do
    with %Run{} = recorded <-
           Repo.one(
             from r in Run,
               where: r.dispatch_run_id == ^id,
               order_by: [desc: r.inserted_at],
               limit: 1
           ),
         scope =
           Scope.for_instance(
             Repo.get!(Organisation, run.organisation_id),
             Repo.get!(Workspace, run.workspace_id)
           ),
         [_ | _] = sessions <- Apiary.Runs.Preparation.read(scope, recorded, log: false).sessions do
      numbers = for %{session: n} when is_integer(n) <- sessions, do: n
      workflows = Apiary.Runs.Sessions.workflows(recorded, numbers)
      {length(sessions), Enum.map(sessions, &Map.get(workflows, &1.session))}
    else
      _none -> nil
    end
  end

  # How many sessions the records of the run of the queue `id` have, with the workflow of
  # each, in order; nil for none. A session has a record when its start is not bare
  # (`Apiary.Runs.Sessions`), as a session the run page lists has, so the count is the
  # place the page gave the last one.
  defp recorded_sessions(id) do
    case Repo.all(
           from r in SessionRecord,
             where: r.dispatch_run_id == ^id and not is_nil(r.session_number),
             distinct: r.session_number,
             order_by: r.session_number,
             select: r.workflow
         ) do
      [] -> nil
      workflows -> {length(workflows), workflows}
    end
  end

  # What a report of the session `number` does: a repeat of the newest session the run
  # reported returns that step's result; an older one is a mismatch; a newer one steps on
  # the session the run is in (`open/1`). A newer one may be more than one above the
  # newest: qory runs an agent hook as a session after a workflow session, with the next
  # number and no report. A run with no session recorded is one that no claim registered.
  # The request before the first session, `number` 0, gets the answer it got before
  # (`first`, `first_answer/1`); with none, it is a mismatch once the run reported a
  # session, else it steps on the claim's session. The stored result of a session whose
  # end stepped nothing is the end (`entry_ended/2`).
  defp reported(sessions, number, first) do
    newest = newest_reported(sessions)

    cond do
      number == 0 and first != nil ->
        {:stored, first.response}

      newest && number == newest.forager_session ->
        {:stored, newest.response || %{"next" => "end"}}

      newest && number < newest.forager_session ->
        {:error, :session_mismatch}

      sessions == [] ->
        {:error, :not_found}

      true ->
        case open(sessions) do
          nil -> {:error, :run_ended}
          pending -> {:step, pending}
        end
    end
  end

  # last_report/1 is the number of the newest next-session request of `run`, a run of the
  # queue, with the answer it got, as next_session/2 returned it: 0 for the request before
  # the first session. nil for a run that sent none.
  @doc false
  @spec last_report(DispatchRun.t()) :: {non_neg_integer, {:session, map} | :end} | nil
  def last_report(%DispatchRun{} = run) do
    case newest_reported(sessions(run)) || first_answer(run) do
      %Session{forager_session: number} = session when is_integer(number) ->
        {number, response(session.response || %{"next" => "end"})}

      %Session{response: %{} = stored} ->
        {0, response(stored)}

      nil ->
        nil
    end
  end

  # closing_report/1 is the state and reason of the newest next-session request of `run`,
  # a run of the queue that a member has, where its answer was the end; `succeeded` for
  # the request before the first session. nil for any other answer, and for none.
  @doc false
  @spec closing_report(DispatchRun.t()) :: {String.t(), String.t() | nil} | nil
  def closing_report(%DispatchRun{} = run) do
    case newest_reported(sessions(run)) || first_answer(run) do
      %Session{sequence: 0, response: %{"next" => "end"}} -> {"succeeded", nil}
      %Session{sequence: 0} -> nil
      %Session{response: %{"next" => "session"}} -> nil
      %Session{state: state, reason: reason} when is_binary(state) -> {state, reason}
      _none -> nil
    end
  end

  # The newest session of `sessions` that the run reported, nil for none.
  defp newest_reported(sessions) do
    sessions
    |> Enum.filter(& &1.forager_session)
    |> Enum.max_by(& &1.forager_session, fn -> nil end)
  end

  # The work item's stage, while the run can step on the end of `pending`: for a session
  # of a run of a process that starts besides at take in, while the work item is explored
  # in the run's take in, wherever it is, since the session's end steps no stage; of a
  # start run, while it is in no stage, so the stage is nil. For a session of the stage,
  # while the stage runs the run (`session_stage/2`) and the work item is at the session's
  # place (`pending_session/3`), or runs of other targets go on beside the run
  # (`beside?/4`), as the work item may be at the place of one of them.
  defp session_stage(work_item, run, %Session{source: :list}) do
    with true <- work_item.state == :exploring and work_item.take_in == run.take_in,
         {:ok, _version, _stage} = place <-
           if(start_run?(run), do: unplaced(work_item, run), else: placed(work_item)) do
      place
    else
      _other -> {:error, :run_ended}
    end
  end

  defp session_stage(work_item, run, pending) do
    with {:ok, version, stage} = placed <- session_stage(work_item, run) do
      if beside?(work_item, version, stage, run),
        do: placed,
        else: with({:ok, _pending} <- pending_session(pending, work_item, stage), do: placed)
    end
  end

  # The run's stage, in the process version the run was claimed on, while the run is the
  # newest of the work item's stage and the stage runs. The settings the claim kept are
  # that version's (`claim_sessions!/5`), so a newer version changes nothing for the run.
  defp session_stage(work_item, %DispatchRun{process_version_id: version_id} = run) do
    with true <- current_run?(work_item, run),
         %{} = version <-
           if(version_id,
             do: Processes.get_version!(version_id),
             else: Processes.version_for(work_item)
           ),
         %{} = stage <- Processes.run_stage(version, work_item.stage_id) do
      {:ok, version, stage}
    else
      _other -> {:error, :run_ended}
    end
  end

  # The session the report ends, recorded by the claim or by the step before, while the
  # work item is at its position in `stage`, the run's.
  defp pending_session(%Session{} = pending, work_item, stage) do
    if Map.take(position(work_item, stage) || %{}, [:entry, :loop_entry, :round]) ==
         %{entry: pending.stage_entry, loop_entry: pending.loop_entry, round: pending.round},
       do: {:ok, pending},
       else: {:error, :run_ended}
  end

  defp insert_session!(run, sequence, spec, opts \\ []) do
    %Session{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      dispatch_run_id: run.id,
      sequence: sequence,
      stage_entry: spec.entry,
      loop_entry: spec.loop_entry,
      round: spec.round,
      workflow: spec.workflow,
      source: Map.get(spec, :source, :stage),
      list_entry_id: Map.get(spec, :list_entry_id)
    }
    |> Repo.insert!(opts)
  end

  # What `session` ran, or is to run, as `insert_session!/4` takes it.
  defp session_place_of(session) do
    %{
      workflow: session.workflow,
      entry: session.stage_entry,
      loop_entry: session.loop_entry,
      round: session.round,
      source: session.source,
      list_entry_id: session.list_entry_id
    }
  end

  # The result of the session that ended in `state` with the verdict `pushed`
  # (`session_verdict/2`), as `reported_result/3` reads a run's end: a verdict other than
  # `escalate` counts only from a session that did not end `failed` or `cancelled`
  # (`counted_verdict/2`).
  defp session_result(work_item, run, state, pushed),
    do: session_result(state, pushed, open_questions(work_item, run))

  defp session_result(state, pushed, open) do
    verdict = counted_verdict(pushed, state)

    cond do
      open != [] ->
        {:questions, question_texts(open), escalate_points(verdict, open)}

      verdict ->
        open_points(verdict, open)

      pushed ->
        {:stopped, Points.no_verdict()}

      state in ["failed", "cancelled"] ->
        {:stopped, Points.run_stopped(StopCause.no_result(), nil)}

      true ->
        {:verdict, nil, nil}
    end
  end

  # The verdict that the session that ended stored: the run's newest version, where it is
  # newer than `previous`, the number the previous step saw; nil for none. With the number
  # of the newest version.
  defp session_verdict(run, previous),
    do: session_verdict(run, previous, Artifacts.newest_of_run(run, "verdict", "main"))

  defp session_verdict(_run, previous, newest) do
    case newest do
      nil ->
        {nil, previous}

      %{number: number} when is_integer(previous) and number <= previous ->
        {nil, previous}

      version ->
        case Artifacts.stored_json(version) do
          {:ok, document} ->
            document = document || %{}
            {{:verdict, verdict(document["verdict"]), points(document["points"])}, version.number}

          {:error, :store_unavailable} ->
            raise Apiary.Stages.VerdictUnreadable
        end
    end
  end

  defp session_spec({:session, spec}), do: spec
  defp session_spec(_other), do: nil

  # The settings the claim kept for the entry of `session`; a place the claim kept none for,
  # as of a version the claim did not read, ends the run as a stage that no longer runs
  # it does.
  defp entry_settings(settings, session) do
    case Map.fetch(settings, settings_place(session)) do
      {:ok, %{"time_limit_minutes" => _minutes} = entry} ->
        {:ok, entry}

      _other ->
        {:error, :run_ended}
    end
  end

  # The answer that starts `session`, with string keys, as a row keeps it: the session
  # with the settings of its entry as the claim kept them (`entry`). Its inputs take the
  # bytes of `session_answer_limit/0` that the rest of the answer leaves, with the oldest
  # comments left out first (`Apiary.Dispatches.Inputs`); inputs that cannot fit with
  # every comment left out are `{:error, :inputs_invalid}`, as are inputs that break
  # another rule, with one line in the instance's log. That of a start run has
  # `base_held`, and so has that of a run with access `write` while its base is red
  # (`red_write?/3`), with `red` whether the base is red where the order read it, nil
  # where it did not. `session_access` is there where the claim kept it for the entry.
  defp session_answer(work_item, run, session, entry, red) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    target = Apiary.Runs.Target.dispatched(run.id)

    stored = %{
      "next" => "session",
      "session" => session.sequence,
      "workflow" => session.workflow,
      "model_choice" => entry["model_choice"],
      "model_provider_credential_name" => entry["model_provider_credential_name"],
      "time_limit_minutes" => entry["time_limit_minutes"],
      "type_settings" => entry["type_settings"],
      "inputs" => %{}
    }

    held? = start_run?(run) or red_write?(run, nil, red)
    stored = if held?, do: Map.put(stored, "base_held", true), else: stored
    stored = put_access(stored, entry["session_access"])
    rest = byte_size(Jason.encode!(stored)) - byte_size("{}")

    ended = fn input, rule ->
      Logger.warning(
        "a next-session request ended a run, because its input breaks a rule " <>
          "end_cause=inputs_invalid run_id=#{run.run_id} " <>
          "work_item=#{work_item.public_id} input=#{input} rule=#{rule}"
      )

      {:error, :inputs_invalid}
    end

    case Apiary.Dispatches.Inputs.explore(
           work_item,
           run,
           %{
             domain: Apiary.Lingo.Domain.name(workspace),
             target: target,
             destinations: Apiary.Targets.destinations(workspace.id),
             track: input_track(run, work_item)
           },
           max(session_answer_limit() - rest, 1)
         ) do
      {:ok, inputs} ->
        {:ok, Map.put(stored, "inputs", inputs |> Jason.encode!() |> Jason.decode!())}

      {:error, :answer_too_large} ->
        ended.("inputs", "size")

      {:error, {:inputs_invalid, input, rule}} ->
        ended.(input, rule)

      {:error, :ticket_gone} = unformed ->
        unformed
    end
  end

  # session_answer_limit/0 is the most bytes a session's result takes, encoded: 1 MiB,
  # the largest `200` the gateway passes back to the next-session request. A test sets
  # `config :apiary, Apiary.Stages, session_answer_limit: bytes` (`Application.put_env/3`,
  # in a module that is not async), to see the inputs cut.
  defp session_answer_limit do
    :apiary
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:session_answer_limit, @session_answer_bytes)
  end

  # A recorded result as `next_session/2` returns it.
  defp response(%{"next" => "session"} = stored) do
    next = %{
      session: stored["session"],
      workflow: stored["workflow"],
      model_choice: stored["model_choice"],
      model_provider_credential_name: stored["model_provider_credential_name"],
      time_limit_minutes: stored["time_limit_minutes"],
      type_settings: stored["type_settings"],
      session_access: stored["session_access"],
      inputs: stored["inputs"]
    }

    {:session, if(stored["base_held"], do: Map.put(next, :base_held, true), else: next)}
  end

  defp response(%{"next" => "end"}), do: :end

  # sweep/3 acts on the ends the stage runner has not read: each run of Explore that is
  # the newest of its work item's take in and process row, ended, with its work item
  # exploring and the row's stage running, but a run ended `run_ended` with no outcome stored, which Settle stores
  # first (`Apiary.Dispatches.Settle`), and a run whose end the runner ignores. Such an
  # end is one that `run_ended_or_later/1` left, or whose act failed after the end was
  # stored. Every act of the runner on a run's end moves the stage or queues a newer run,
  # so an end acted on is not read again. At most `limit`, `@stage_batch` by default, by
  # id after `after_id`, or from the first for nil, each in a transaction that locks the
  # work item, then reads the run with no lock; one that raises is logged in one line by
  # its id and the exception's module. `{told, next}`: the work items to tell, and the
  # `after_id` of the next sweep, the last id read when it read `limit`, nil when it
  # read fewer. With the workflow model off, none.
  @doc false
  @spec sweep(DateTime.t(), Ecto.UUID.t() | nil, pos_integer) ::
          {[Apiary.Dispatches.Settle.told()], Ecto.UUID.t() | nil}
  def sweep(%DateTime{} = _now, after_id, limit \\ @stage_batch) do
    if on?() do
      newest =
        from r in DispatchRun,
          where:
            r.work_item_id == parent_as(:run).work_item_id and
              r.take_in == parent_as(:run).take_in,
          where:
            fragment(
              "? IS NOT DISTINCT FROM ?",
              r.work_item_process_id,
              parent_as(:run).work_item_process_id
            ),
          select: max(r.attempt)

      ids =
        from(r in DispatchRun,
          as: :run,
          join: w in WorkItem,
          on: w.id == r.work_item_id,
          join: p in WorkItemProcess,
          on: p.id == coalesce(r.work_item_process_id, w.taken_in_work_item_process_id),
          where: r.state == :ended and r.step == "workflow",
          where: r.end_cause not in ^@ignored_ends,
          where: not (r.end_cause == :run_ended and is_nil(r.result_outcome)),
          where:
            not exists(
              from s in ended_before_first(), where: s.dispatch_run_id == parent_as(:run).id
            ),
          where: w.state == :exploring and p.stage_state == :running and is_nil(p.ended_at),
          where: w.take_in == r.take_in,
          where: r.stage_id == p.stage_id or (is_nil(r.stage_id) and is_nil(r.list_entry_id)),
          where: r.attempt == subquery(newest),
          order_by: r.id,
          limit: ^limit,
          select: r.id
        )
        |> stage_after(after_id)
        |> Repo.all()

      next = if length(ids) == limit, do: List.last(ids)
      {Enum.flat_map(ids, &sweep_one/1), next}
    else
      {[], nil}
    end
  end

  defp stage_after(query, nil), do: query
  defp stage_after(query, id), do: from(r in query, where: r.id > ^id)

  defp sweep_one(id) do
    {:ok, told} =
      Repo.transact(fn ->
        :ok = hold_work_item(id)
        {:ok, run_ended(id)}
      end)

    Apiary.Runs.StuckLog.clear({:stage, id})
    told
  rescue
    exception ->
      module = exception.__struct__

      Apiary.Runs.StuckLog.log(:error, {:stage, id}, module, fn ->
        "stage end failed dispatch_run=#{id} error=#{inspect(module)}"
      end)

      []
  end

  # claim_ended/1 acts on the end of each run of the queue in `dispatch_run_ids`, which a
  # claim ended before they started, once the claim committed: each in a transaction that
  # locks its work item, then reads the run with no lock (`run_ended_or_later/1`). A
  # failure is logged, and the run's work item stays as it was until the stage sweep acts
  # on the run's end (`sweep/3`). The work items to tell (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec claim_ended([Ecto.UUID.t()]) :: [Apiary.Dispatches.Settle.told()]
  def claim_ended(dispatch_run_ids) when is_list(dispatch_run_ids),
    do: Enum.flat_map(dispatch_run_ids, &claim_ended_one/1)

  defp claim_ended_one(id) do
    {:ok, told} =
      Repo.transact(fn ->
        :ok = hold_work_item(id)
        {:ok, run_ended_or_later(id)}
      end)

    told
  rescue
    exception ->
      Logger.error(
        "a stage could not act on a run's end dispatch_run=#{id} error=#{inspect(exception.__struct__)}"
      )

      []
  end

  # limits/1 is the lowered access level of the run of the queue `run`
  # (`Apiary.Stages.Runner.limits/4`), read at its claim without a lock, with
  # the harness's declaration of its workflow as the claim reads it; nil for a run the
  # stage runner did not queue, or with the workflow model off. A stage its version does
  # not have counts as a stage with no entry.
  @doc false
  @spec limits(DispatchRun.t()) ::
          %{access: :read | :write_no_push | :write | nil} | nil
  def limits(%DispatchRun{stage_id: stage_id, process_version_id: version_id} = run)
      when is_binary(stage_id) and is_binary(version_id) do
    with true <- on?(),
         %Processes.Version{} = version <- Repo.get(Processes.Version, version_id) do
      stage = Processes.run_stage(version, stage_id) || %{}
      workspace = Repo.get!(Workspace, run.workspace_id)
      declaration = run.workflow && Processes.workflow_declaration(workspace, run.workflow)
      position = %{entry: run.stage_entry, loop_entry: run.loop_entry, round: run.round}
      Runner.limits(stage, position, declaration, run_workflow(run))
    else
      _none -> nil
    end
  end

  def limits(%DispatchRun{}), do: nil

  # run_access/3 is the access level of the run of the queue `run` whose harness walk
  # resolved `walk`, the harness's level: with the stage entry's level (`limits/1`) the
  # lower of the two, from lowest to highest `:read`, `:write_no_push` and `:write`; the
  # walk's with no entry level. A run of a stage with no limits (`limits/1` is nil: the
  # stage's version has no entry for its workflow, or the workflow model is off) has
  # `:read`. A run the stage runner did not queue has the walk's level.
  #
  # A run of a stage with `shared_run: true` runs every entry of the stage as a session,
  # and the stage may have `read` entries beside `write` or `write-no-push` entries
  # (`Apiary.Processes.shared_access/2`). Such a run has the highest level of the stage's
  # entries (`shared_level/3`), each as the run's harness resolves it, on whichever entry
  # it starts or, after a pause, starts again: a run that starts on a `read` entry of a
  # loop with a `write` entry writes, so the next session of the `write` entry can push.
  # Where that highest level is `:write_no_push` and the harness gives no workflow of the
  # stage `:write` (`harness_writes?/2`), the run has `:write`: qory merges the base before
  # the first session and pushes the merge, and the workflows still push nothing
  # (`workflow_writes?/1`).
  #
  # `list` is the processes the claim kept (`list_entries/1`), or nil to read them now,
  # for a caller that is no claim. A run of a process that starts besides at take in
  # (`list_entry_id`) runs that process's first entry alone, so it has the walk's level
  # lowered by that entry's `access`, in a shared stage too (`started_level/2`); a stage's
  # run runs no other process's session, so its `list` is empty (`with_list_level/4`).
  #
  # A run moved onto another workflow's entry, or onto no entry, keeps `:read` in a
  # stage with `shared_run: true`, and the level of its entry in any other stage.
  #
  # The claim computes the level once: the run's documents and its work credential row
  # keep it (`Apiary.Dispatches.Handover`, `Apiary.Runs.RunCredentials`). A run claimed as
  # write keeps renewing write tokens after a later process version lowers its entry, and
  # a waiting run gets the level of the entry of its process version (`process_version_id`)
  # when it is claimed.
  @doc false
  @spec run_access(
          :read | :write_no_push | :write,
          DispatchRun.t(),
          [%{id: String.t(), workflow: String.t()}] | nil
        ) :: :read | :write_no_push | :write
  def run_access(walk, run, list \\ nil)

  def run_access(walk, %DispatchRun{list_entry_id: id} = run, _list) when is_binary(id),
    do: started_level(run, walk)

  def run_access(walk, %DispatchRun{stage_id: stage_id} = run, list) when is_binary(stage_id) do
    # A read walk gives more than `:read` only with the workflow model on (`limits/1` is
    # nil with it off), to a run of a stage with `shared_run: true` and to a run with
    # processes in `list`. Any other read run is `:read` without a read of its
    # stage's limits, whose queries depend on the workspace's harness.
    stage = if walk != :read or on?(), do: shared_stage(run)
    list = list || list_entries(run)

    case {walk, stage, list} do
      {:read, nil, []} -> :read
      _other -> entry_access(walk, run, stage, list)
    end
  end

  def run_access(walk, %DispatchRun{}, _list), do: walk

  # entry_access/4 is `run_access/3` with the stage's limits: `stage` is the run's shared
  # stage (`shared_stage/1`), nil for none.
  defp entry_access(walk, run, stage, list) do
    case {limits(run), stage} do
      {nil, _stage} ->
        :read

      {_limits, %{} = stage} ->
        if at_own_entry?(stage, run),
          do: with_list_level(shared_run_level(walk, run, stage), run, walk, list),
          else: :read

      {%{access: entry}, nil} when entry in [:read, :write_no_push] ->
        with_list_level(lower_level(walk, entry), run, walk, list)

      {_no_level, nil} ->
        with_list_level(walk, run, walk, list)
    end
  end

  # The level `own` of a run, raised to the highest level of the processes `list`
  # (`list_entries/1`), each as the run's harness resolves its workflow
  # (`harness_levels/3`). `own` for no process, as for every run of a stage
  # (`own_entries/2`); and where `counted_stage/2` is nil, the mix is one that one run
  # cannot have (`Apiary.Processes.shared_access/2`), or `list_raises?/1` is false.
  defp with_list_level(own, run, walk, list) do
    with [_entry | _rest] <- list,
         true <- list_raises?(run),
         %{} = counted <- counted_stage(run, list),
         levels = harness_levels(run, counted, walk),
         :ok <- Processes.shared_access(counted, levels) do
      higher_level(own, Processes.shared_level(counted, levels) || :read)
    else
      _none_or_mix -> own
    end
  end

  # Whether the entry of `stage` at the place of `run` is an entry of the run's workflow,
  # as `Runner.limits/4` reads it: false for a run on another workflow's entry or on no
  # entry, which `Runner.limits/4` reads as `:read`.
  defp at_own_entry?(stage, %DispatchRun{workflow: workflow} = run) do
    position = %{entry: run.stage_entry, loop_entry: run.loop_entry}

    case is_integer(run.stage_entry) && Runner.entry_at(stage, position) do
      %{"workflow" => name} -> workflow in [nil, name]
      _none -> false
    end
  end

  # The level of a run of `stage`, a stage with `shared_run: true`: `shared_level/3`, and
  # `:write` for `:write_no_push` where `harness_writes?/2` is false (`run_access/3`).
  defp shared_run_level(walk, run, stage) do
    level = shared_level(walk, run, stage)
    if level == :write_no_push and not harness_writes?(run, stage), do: :write, else: level
  end

  # Whether the harness of `run` declares `:write` for a workflow of `stage`, before an
  # entry's `access` or a recorded level lowers it; true for a walk that kept no levels.
  # qory gives a session the lowest of the documents' access, its `session_access` (the
  # entry's `access`) and the harness's level, and never gets a recorded level: with
  # `write` in the documents, it would push what the agent of a workflow lowered by one
  # wrote.
  defp harness_writes?(%DispatchRun{id: id}, stage) do
    levels =
      Repo.one(
        from h in Apiary.Harnesses.RunHarness,
          where: h.dispatch_run_id == ^id,
          select: h.workflow_levels
      )

    is_nil(levels) or
      Enum.any?(workflow_entries(stage), fn {_place, %{"workflow" => workflow}, _loop_entry} ->
        levels[workflow] == :write
      end)
  end

  # workflow_writes?/1 is whether a workflow of `run`, a run of the queue with access
  # `write`, may push what its agent writes: false where the highest level of the entries
  # of its stage, a stage with `shared_run: true`, is lower than `:write`, so that the run
  # pushes its merge of the base alone (`run_access/3`).
  @doc false
  @spec workflow_writes?(DispatchRun.t()) :: boolean
  def workflow_writes?(%DispatchRun{} = run) do
    case shared_stage(run) do
      nil -> true
      stage -> Processes.shared_level(stage, run_levels(run, stage)) == :write
    end
  end

  # shared_level/3 is, for `run`, a run of the queue of `stage`, a stage with
  # `shared_run: true`, whose walk resolved `walk`, the highest level of the stage's
  # entries (`Apiary.Processes.shared_level/2`), each the lower of its `access` and the
  # level the run's harness resolves for its workflow (`harness_levels/3`).
  defp shared_level(walk, %DispatchRun{} = run, stage),
    do: Processes.shared_level(stage, harness_levels(run, stage, walk)) || :read

  # run_levels/2 is the level the harness of `run`, a run of the queue of `stage`, a stage
  # with `shared_run: true`, resolves for each workflow of the stage, as its credential
  # takes them (`Apiary.Runs.RunCredentials.run_access/1`): `:read` for each with no walk
  # or with the built-in harness, which reads for every workflow; else
  # `harness_levels/3`, the run's workflow at the level its walk resolved.
  defp run_levels(%DispatchRun{id: id} = run, stage) do
    walk =
      Repo.one(
        from h in Apiary.Harnesses.RunHarness,
          where: h.dispatch_run_id == ^id,
          select: %{origin: h.origin, level: h.access_level}
      )

    case walk do
      %{origin: origin, level: level} when origin != :builtin ->
        harness_levels(run, stage, level)

      _harness_read ->
        for {_place, %{"workflow" => workflow}, _loop_entry} <- workflow_entries(stage),
            into: %{},
            do: {workflow, :read}
    end
  end

  # harness_levels/3 is the level the harness of `run`, a run of the queue, resolves for
  # each workflow of `stage`, a stage with `shared_run: true` or the entries that the run
  # counts with its processes (`counted_stage/2`), as a walk of
  # that workflow in that harness would resolve it. The run's workflow has `walk`, the
  # level its walk resolved. Any other workflow has the level that the stack file the
  # run's walk read declares for it (`Apiary.Harnesses.RunHarness`, `workflow_levels`),
  # `:read` for one it does not list and for a walk that kept no levels, lowered to
  # `:read` where the stacks record `read` for it at the run's target
  # (`Apiary.Stacks.recorded_access/3`).
  defp harness_levels(%DispatchRun{id: id, workflow: own} = run, stage, walk) do
    workspace = Repo.get!(Workspace, run.workspace_id)
    target = Apiary.Runs.Target.dispatched(id)

    table =
      Repo.one(
        from h in Apiary.Harnesses.RunHarness,
          where: h.dispatch_run_id == ^id,
          select: h.workflow_levels
      ) || %{}

    for {_place, %{"workflow" => workflow}, _loop_entry} <- workflow_entries(stage),
        uniq: true,
        into: %{} do
      cond do
        workflow == own ->
          {workflow, walk}

        Apiary.Stacks.recorded_access(workspace, target, {:stage, workflow}) == :read ->
          {workflow, :read}

        true ->
          {workflow, Map.get(table, workflow, :read)}
      end
    end
  end

  @levels [:read, :write_no_push, :write]

  defp lower_level(one, other),
    do: Enum.min_by([one, other], fn level -> Enum.find_index(@levels, &(&1 == level)) end)

  defp higher_level(one, other),
    do: Enum.max_by([one, other], fn level -> Enum.find_index(@levels, &(&1 == level)) end)

  # workflow_names/1 is the name of each workflow the workspace knows, by id, for a page
  # that names many: the name kept with the workflow saved on the Harness page
  # (`Apiary.Processes.saved_workflow_names/1`), over it the names of the workspace's
  # snapshot (`Apiary.Processes.declared_snapshot/1`), and over those, on the Qory
  # harness, the names its stack declares (`Apiary.Processes.qory_workflow_names/1`). A
  # workflow the harness no longer lists, or that has no name, has none. `workflow_name/2`
  # reads it.
  @doc false
  @spec workflow_names(Workspace.t()) :: %{String.t() => String.t()}
  def workflow_names(%Workspace{} = workspace) do
    harness =
      case Sources.chosen(workspace) do
        %{choice: :qory} = qory -> Processes.qory_workflow_names(qory)
        _other -> %{}
      end

    snapshot =
      case Processes.declared_snapshot(workspace) do
        %{workflow_names: names} -> names
        nil -> %{}
      end

    workspace
    |> Processes.saved_workflow_names()
    |> Map.merge(snapshot)
    |> Map.merge(harness)
  end

  # workflow_name/2 is the name a page shows for `workflow`, given `names`, the names of
  # `workflow_names/1`: its name there, else `workflow` itself.
  @doc false
  @spec workflow_name(%{String.t() => String.t()}, String.t()) :: String.t()
  def workflow_name(names, workflow) when is_map(names) and is_binary(workflow),
    do: Map.get(names, workflow, workflow)

  # run_workflow/1 is the workflow a run of a stage starts, its `workflow`, with the
  # workflow model on: the name its harness walk, its documents, its time limits and its
  # model choice are read by; so it is for a start run (`start_run/3`), in no stage. nil
  # for a run the stage runner did not queue, or with the workflow model off, which keep
  # the workflow the Harness page saved (`Apiary.Stacks.workflow/2`).
  @doc false
  @spec run_workflow(DispatchRun.t()) :: String.t() | nil
  def run_workflow(%DispatchRun{stage_id: stage_id, list_entry_id: entry_id, workflow: workflow})
      when (is_binary(stage_id) or is_binary(entry_id)) and is_binary(workflow),
      do: if(on?(), do: workflow)

  def run_workflow(%DispatchRun{}), do: nil

  # first_workflow/1 is the workflow a take in starts under the process version
  # `version`: the first workflow of the first stage that a take in enters
  # (`Apiary.Stages.Runner.workflows/1`). That stage is Explore's in a software factory.
  # Nil for a version whose first stage has no workflow.
  @doc false
  @spec first_workflow(map | nil) :: String.t() | nil
  def first_workflow(version) do
    case take_in_stage(version) do
      %{} = first -> first |> Runner.workflows() |> List.first()
      nil -> nil
    end
  end

  # The first stage of the process of `version` that a take in enters
  # (`take_in_process/1`): a v1 document's first stage. Nil for none.
  defp take_in_stage(version) do
    case take_in_process(version) do
      %{"stages" => [first | _rest]} -> first
      _none -> nil
    end
  end

  # The process of `version` that starts at take in (`Processes.take_in_process/1`); nil
  # for none.
  defp take_in_process(%{document: document}) do
    process = Processes.take_in_process(document)
    if process && Processes.take_in?(process), do: process
  end

  defp take_in_process(_version), do: nil

  # take_in_version/1 is the process version a take in into `workspace` enters, which the
  # take in passes on to `take_in/3`: with the workflow model, `{:ok, version}`, the
  # workspace's current version, or `{:error, {:no_workflow, name}}` where its first
  # stage, named `name`, has no workflow (`first_workflow/1`). Without it, `{:ok, nil}`.
  # It writes nothing but the version `Apiary.Processes.current/1` makes for a workspace
  # with none.
  @doc false
  @spec take_in_version(Workspace.t()) ::
          {:ok, Processes.Version.t() | nil} | {:error, {:no_workflow, String.t()}}
  def take_in_version(%Workspace{} = workspace) do
    if on?() do
      version = Processes.act_version(workspace.id) || Processes.current(workspace)

      case take_in_stage(version) do
        %{} = first ->
          if first_workflow(version),
            do: {:ok, version},
            else: {:error, {:no_workflow, first["name"]}}

        _none ->
          {:ok, version}
      end
    else
      {:ok, nil}
    end
  end

  # take_in_starts/2 is the run a take in of the ticket `item_id` (`tk_…`) into
  # `workspace` would queue, read before the take in, as a page shows it
  # (`ApiaryWeb.SpendDialog.take_in_line/3`). It follows the take in's rule
  # (`Apiary.Dispatches.queue/3`). It writes nothing but, with the workflow model, the
  # version `Apiary.Processes.current/1` makes for a workspace with none. With the
  # workflow model, the take in enters the first stage of the workspace's current version
  # (`take_in/3`): the runner's step on that entry, on the facts of the ticket's work
  # item, which Take in again and Take in here bring back, or of a new one with no
  # artifacts. `{:run, workflow, stage}`, with the stage's name, or `:none` where the stage
  # waits, as for a required input with no version. Without it, a run with no stage, of the
  # workflow the run's walk reads (`Apiary.Stacks.workflow_for/2`), at the first target of
  # the ticket's work item (`WorkItemTarget.targets/1`), which a take in again keeps and a
  # take in sets none of: the one
  # row with a workflow at the workspace and that target, else the first workflow of the
  # current version, nil for none.
  @doc false
  @spec take_in_starts(Workspace.t(), String.t()) ::
          {:run, String.t() | nil, String.t() | nil} | :none
  def take_in_starts(%Workspace{} = workspace, item_id) when is_binary(item_id) do
    if on?() do
      version = Processes.act_version(workspace.id) || Processes.current(workspace)

      case take_in_stage(version) do
        %{} = first ->
          %{taken_in(workspace, item_id) | workspace_id: workspace.id}
          |> entered(version, first)

        _none ->
          :none
      end
    else
      target = workspace |> taken_in(item_id) |> WorkItemTarget.targets() |> List.first()
      {:run, Apiary.Stacks.workflow_for(workspace, target), nil}
    end
  end

  # The work item of the ticket `item_id` in the organisation of `workspace`, in any of
  # its workspaces and states; for a ticket with none, a work item whose id no row has, so
  # that every artifact, decision and check the runner reads of it is none.
  defp taken_in(%Workspace{organisation_id: organisation_id}, item_id) do
    at_row(
      Repo.one(
        from i in Apiary.Sources.Item,
          join: w in WorkItem,
          on:
            w.organisation_id == i.organisation_id and w.adapter_id == i.adapter_id and
              w.external_ref == i.external_ref,
          where: i.public_id == ^item_id and i.organisation_id == ^organisation_id,
          limit: 1,
          select: w
      )
    ) || %WorkItem{id: Ecto.UUID.generate(), organisation_id: organisation_id}
  end

  # confirmed/3 approves Explore's gate for the work item whose proposal the scope's
  # person confirmed in this transaction (`Apiary.WorkItems.confirm/4`), which passes
  # the stage of the confirmed run as `expect_stage` (`confirmed_stage_id/2`), and the
  # `track` the person chose, if any. At the gate it asks `work_item.confirm`
  # (`Apiary.Access`) of the locked work item again. The approval records its track as
  # `approve/4` does. Where the questions file cannot be read it returns
  # `{:error, :store_unavailable}` as `approve/4` does (`approve_locked/7`), and
  # `confirmable/2` has refused the confirmation before that.
  @doc false
  @spec confirmed(Scope.t(), WorkItem.t(), expect) :: {:ok, WorkItem.t()} | {:error, term}
  def confirmed(%Scope{} = scope, %WorkItem{id: id}, opts \\ []) do
    by_member(fn ->
      in_transaction!()
      work_item = lock!(id)

      allowed = fn -> Access.authorize(scope, :"work_item.confirm", work_item) end

      with {:ok, version, stage} <- placed(work_item),
           {:ok, track} <- confirm_checks(work_item, version, stage, opts, allowed),
           {:ok, work_item} <- approve_locked(scope, work_item, version, stage, nil, false, track) do
        tell_now(work_item)
        {:ok, work_item}
      else
        {:error, _refusal} = refused ->
          refused

        :not_at_gate ->
          {:ok, work_item}

        :not_placed ->
          if in_removed_stage?(work_item), do: {:error, :not_placed}, else: {:ok, work_item}
      end
    end)
  end

  # The checks of Confirm before it writes, which its read shares (`starts_in/4`): the
  # work item is in the stage of the confirmed run (`expected/2`, else `{:error,
  # :stage_changed}`) and waits at its gate (else `:not_at_gate`), `allowed`, the act's
  # access check, passes, and then the track it records (`chosen_track/4`). A read, with
  # no person, allows.
  defp confirm_checks(work_item, version, stage, opts, allowed) do
    with :ok <- expected(work_item, opts),
         :ok <- if(work_item.stage_state == :at_gate, do: :ok, else: :not_at_gate),
         :ok <- allowed.(),
         do: chosen_track(work_item, version, stage, opts)
  end

  # member_round/4 runs `move`, a member's move that queues the next round of the work
  # item's stage (`Apiary.WorkItems.Moves`: an answer, a send of the review comments, Run
  # another round, Explore again), inside one transaction, on the work item of the scope's
  # workspace locked. Where the stage is escalated, or waits for answers with an
  # escalation kept open beside its questions, that round resolves the escalation as
  # another round, the same act as `resolve_escalation/5`; where a stage after Explore's
  # waits at its gate, it runs that stage again. Each asks `gate.approve` and a place
  # among the stage's approvers, else nothing runs (`:not_approver`). The trail then has
  # a `gate.approve` entry, `escalation_another_round` with the escalation's
  # `resolved_by` set to the person, or `another_round` for a run again from the gate.
  # Where a stage after Explore's waits for anything else than answers or a run, such as
  # its inputs, while Explore's proposal still waits at Confirm, no round of that stage
  # starts from Explore's proposal (`:not_waiting`). Elsewhere `move` runs as it is: an
  # answer to the questions a stage waits for, with no escalation open, is every member's.
  # While the work item is paused, every move is refused (`not_paused/2`) but Explore again
  # (`act` `:again`) of an Explore that paused itself.
  @doc false
  @spec member_round(
          Scope.t(),
          WorkItem.t(),
          (-> {:ok, WorkItem.t()} | {:error, term}),
          :act | :again
        ) :: {:ok, WorkItem.t()} | {:error, term}
  def member_round(%Scope{} = scope, %WorkItem{id: id} = work_item, move, act \\ :act) do
    by_member(fn ->
      transact(fn ->
        case lock_scoped(scope, id, process_row(work_item)) do
          %WorkItem{} = row ->
            with :ok <- not_paused(row, act) do
              scope |> round_locked(work_item, row, move, act) |> after_person(row.stage_state)
            end

          nil ->
            move.()
        end
      end)
    end)
  end

  # The work item `id` of the scope's workspace, locked `FOR UPDATE`, at the process row
  # `row` (`at_row/2`); nil for none, whose move then refuses it, holding no row.
  defp lock_scoped(scope, id, row) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} <- in_workspace(workspace, uuid) do
      lock!(uuid, row)
    else
      _none -> nil
    end
  end

  # An escalated stage with no open escalation stored, as the migration placed it, has
  # one stored first (`escalation!/3`), so the round resolves it.
  defp round_locked(scope, work_item, %WorkItem{stage_state: :escalated} = row, move, act) do
    with {:ok, held, version, stage} <- hold(scope, work_item, [expect_stage: row.stage_id], act),
         %Escalation{} = escalation <- escalation!(held, version, stage),
         do: resolved_by(scope, work_item, escalation, move)
  end

  defp round_locked(scope, work_item, %WorkItem{stage_state: :waiting_answers} = row, move, act) do
    case open_escalation(row) do
      %Escalation{} = escalation ->
        with {:ok, _work_item, _version, _stage} <-
               hold(scope, work_item, [expect_stage: escalation.stage_id], act),
             do: resolved_by(scope, work_item, escalation, move)

      nil ->
        move.()
    end
  end

  defp round_locked(scope, work_item, %WorkItem{stage_state: state} = row, move, act) do
    explore = explore_stage_id(row)

    cond do
      is_nil(row.stage_id) or row.stage_id == explore or state == :running ->
        move.()

      state == :at_gate ->
        with {:ok, _work_item, _version, _stage} <-
               hold(scope, work_item, [expect_stage: row.stage_id], act),
             {:ok, work_item} <- move.(),
             {:ok, _entry} <-
               audit(scope, work_item, "another_round", %{"stage_id" => row.stage_id}),
             do: {:ok, work_item}

      is_binary(explore) ->
        {:error, :not_waiting}

      true ->
        move.()
    end
  end

  # Runs `move`, whose next round resolves `escalation` as another round (`next_run/2`),
  # then records the scope's person as the one who resolved it, with the trail's
  # `gate.approve` entry. A move that resolved it otherwise leaves it as it is.
  defp resolved_by(scope, work_item, escalation, move) do
    with {:ok, work_item} <- move.(),
         {1, _rows} <-
           Repo.update_all(
             from(e in Escalation,
               where: e.id == ^escalation.id and e.resolution == :another_round
             ),
             set: [resolved_by_id: scope.user.id]
           ),
         {:ok, _entry} <-
           audit(scope, work_item, "escalation_another_round", %{
             "stage_id" => escalation.stage_id,
             "cause" => Atom.to_string(escalation.cause)
           }) do
      {:ok, work_item}
    else
      {0, _rows} -> {:ok, at_row(Repo.get!(WorkItem, work_item.id))}
      {:error, _reason} = refused -> refused
    end
  end

  # confirmed_stage_id/2 is the stage whose proposal a confirmation of the run `attempt`
  # of the work item's take in confirms: the stage that run ran in, or, for a run with no
  # stage, Explore's stage (`explore_stage_id/1`).
  @doc false
  @spec confirmed_stage_id(WorkItem.t(), pos_integer) :: String.t() | nil
  def confirmed_stage_id(%WorkItem{id: id, take_in: take_in} = work_item, attempt) do
    Repo.one(
      from d in DispatchRun,
        where: d.work_item_id == ^id and d.take_in == ^take_in and d.attempt == ^attempt,
        where: d.step == "workflow",
        select: d.stage_id
    ) || explore_stage_id(work_item)
  end

  # confirmable/2 is `:ok` where a confirmation of the run `attempt` may pass the stage the
  # locked work item waits in, else the gate's refusal (`Apiary.Findings.gate/2`). A
  # confirmation calls it before it writes a row or broadcasts a change: a broadcast first
  # would show the workspace a confirmation that the gate then undoes. So it also refuses
  # with `{:error, :store_unavailable}` where the questions file cannot be read
  # (`links_read/1`), which the approval that follows would refuse, and with `{:error,
  # :not_placed}` in a stage the process has no more, and with `{:error, :paused}` while
  # the work item is paused (`pause/1`).
  @doc false
  @spec confirmable(WorkItem.t(), pos_integer) ::
          :ok | {:error, Findings.refusal() | :store_unavailable | :not_placed | :paused}
  def confirmable(%WorkItem{} = work_item, attempt) do
    cond do
      not on?() -> gate_passable(work_item, attempt)
      in_removed_stage?(work_item) -> {:error, :not_placed}
      paused?(work_item) -> {:error, :paused}
      true -> gate_passable(work_item, attempt)
    end
  end

  defp gate_passable(%WorkItem{stage_state: :at_gate} = work_item, attempt) do
    with true <- on?(),
         {:ok, _version, stage} <- placed(work_item),
         true <- stage["id"] == confirmed_stage_id(work_item, attempt) do
      with :ok <- Findings.gate(work_item, stage), do: links_read(Artifacts.list(work_item))
    else
      _no_gate -> :ok
    end
  end

  defp gate_passable(%WorkItem{}, _attempt), do: :ok

  # run_stage_id/2 is the stage a version that the run of the queue `run` pushes for
  # `work_item` is made in: the run's stage, or, for a run of Explore with no stage, one
  # queued before the workflow model was on, Explore's stage (`explore_stage_id/1`), as
  # `confirmed_stage_id/2` reads it. So the Exists check of
  # that stage finds the proposal the run pushed. nil for another run with no stage.
  @doc false
  @spec run_stage_id(DispatchRun.t(), WorkItem.t()) :: String.t() | nil
  def run_stage_id(%DispatchRun{stage_id: stage_id}, %WorkItem{}) when is_binary(stage_id),
    do: stage_id

  def run_stage_id(%DispatchRun{} = run, %WorkItem{} = work_item),
    do: if(explore_run?(run), do: explore_stage_id(work_item))

  # explore_stage_id/1 is the id of Explore's stage in the version the work item is
  # in (`explore_stage_in/1`); nil for none.
  @doc false
  @spec explore_stage_id(WorkItem.t()) :: String.t() | nil
  def explore_stage_id(%WorkItem{} = work_item),
    do: explore_stage_in(Processes.version_for(work_item))

  # explore_stage_in/1 is the id of Explore's stage in the process version `version`: the
  # first stage that a take in enters (`first_workflow/1`); nil for none.
  @doc false
  @spec explore_stage_in(map | nil) :: String.t() | nil
  def explore_stage_in(version) do
    case take_in_stage(version) do
      %{"id" => id} -> id
      _none -> nil
    end
  end

  ## What a person does

  # enter/3 moves the work item into the stage `stage_id` of its version and starts it.
  # `cause` is what moved it, for the caller's records. Checks no access: `move/4` is the
  # person's move. `{:error, :not_live}` for a work item that is not `:exploring`.
  @doc false
  @spec enter(WorkItem.t(), String.t(), atom) :: {:ok, WorkItem.t()} | {:error, refusal}
  def enter(%WorkItem{id: id}, stage_id, _cause) when is_binary(stage_id) do
    transact(fn ->
      work_item = lock!(id)
      version = Processes.version_for(work_item)

      with :ok <- live(work_item),
           stage when is_map(stage) <-
             Processes.run_stage(version, stage_id) || {:error, :unknown_stage} do
        :ok = close_open(work_item, :move_back, nil, nil)

        {work_item, _run} = enter_locked(work_item, version, stage, true)

        {:ok, work_item}
      end
    end)
  end

  # resume/1 starts a stage that waits for a required input or for a workflow, once the
  # input exists or the harness declares the workflow. Only tests call it.
  # A stage in any other state, or of a work item that is not `:exploring`, is left as it
  # is. `{:error, :not_placed}` for a work item the runner has not placed.
  @doc false
  @spec resume(WorkItem.t()) :: {:ok, WorkItem.t()} | {:error, refusal}
  def resume(%WorkItem{id: id}) do
    transact(fn ->
      work_item = lock!(id)

      case placed(work_item) do
        {:ok, version, stage} ->
          if work_item.state == :exploring and
               work_item.stage_state in [:waiting_inputs, :waiting_workflow] do
            {work_item, _run} = apply_event(work_item, version, stage, :resume)
            {:ok, work_item}
          else
            {:ok, work_item}
          end

        :not_placed ->
          {:error, :not_placed}
      end
    end)
  end

  # check_workflows/2 reads the workflows the workspace's harness lists now, with their
  # access levels, as the scope's person, through the harness sources
  # (`Apiary.Stacks.Sources`), stores them as
  # the workspace's snapshot, and starts the work item's stage when it waits for a
  # workflow the read found: `{:ok, work_item}`; `{:error, :still_missing}` when the
  # stage still waits; `{:error, :not_live}` for a work item that is not `:exploring`, read
  # under its lock; the read's error otherwise. It reads nothing for a person who may not
  # approve the stage's gate (`gate.approve`, asked of the work item): Access's reason.
  # `read` is the read, given only by tests.
  @doc false
  @spec check_workflows(Scope.t(), WorkItem.t(), (Scope.t(), Workspace.t() -> term)) ::
          {:ok, WorkItem.t()} | {:error, term}
  def check_workflows(%Scope{} = scope, %WorkItem{id: id}, read \\ &Sources.chosen_declared/2) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} = found <- in_workspace(workspace, id) || {:error, :not_found},
         :ok <- Access.authorize(scope, @action, found),
         {:ok, declared} <- read.(scope, workspace) do
      :ok = Processes.record_declared(workspace, declared)
      start_found(id)
    else
      :error -> {:error, :not_found}
      {:error, _reason} = refused -> refused
      other -> {:error, other}
    end
  end

  defp start_found(id) do
    by_member(fn ->
      transact(fn ->
        work_item = lock!(id)

        with :ok <- live(work_item),
             {:ok, version, stage} <- placed(work_item) do
          case on_found(work_item, fn -> facts(work_item, version, stage) end) do
            nil ->
              {:ok, work_item}

            :still_missing ->
              {:error, :still_missing}

            :resume ->
              {work_item, _run} = apply_event(work_item, version, stage, :resume)
              {:ok, work_item}
          end
        else
          :not_placed -> {:error, :not_placed}
          {:error, :not_live} = refused -> refused
        end
      end)
    end)
  end

  # The step after a read of the harness's workflows (`start_found/1`) for a stage that
  # waits for a workflow: `:resume` where the facts that `facts` returns have no
  # undeclared workflow, else `:still_missing`; nil for a stage in another state.
  defp on_found(%WorkItem{stage_state: :waiting_workflow}, facts),
    do: if(facts.().undeclared == [], do: :resume, else: :still_missing)

  defp on_found(%WorkItem{}, _facts), do: nil

  # approve/3 approves the gate of the work item's stage, with the scope's person's
  # `note`: the decision covers the newest version of each output made in the stage, and
  # the work item enters the next stage, or its stage is done after the last. At Explore's
  # gate it confirms today's proposal first (`Apiary.WorkItems.Moves`). The gate of any
  # stage is refused while a required output is missing (`missing_outputs/1`):
  # `{:error, {:outputs_missing, types}}` for a stage with no workflow, whose people make
  # its outputs, and `{:error, {:outputs_not_written, types}}` for a stage whose runs did
  # not write them, with the name of the stage that Request changes returns the work item
  # to as a third element where it returns it (`Runner.gate_return/2`).
  #
  # The decision records a track (`chosen_track/4`): the `track` of `opts` where the gate
  # offers it, else `{:error, {:track_not_offered, track}}`, and not where it skips a stage
  # the work item already entered in its take in, `{:error, {:track_skips_entered,
  # track_name, stage_name}}`; with none, the track the stage's runs proposed
  # (`proposed_track/1`) where the gate offers it, else the track the work item is on
  # (`track/1`) where the gate offers it, else the gate's first track, else none, each
  # leaving out such a track. A missing track never refuses an approval.
  #
  # While a run that writes the work item's draft waits or runs (`approve_run/1`), the
  # approval is refused with `{:error, {:run_active, number}}`, the run's number. While
  # the change requests of the gate pass it (`pass_when_accepted/1`), it is refused with
  # `{:error, :stage_changed}`: the page that offered Approve is old.
  #
  # With `answers` in `opts`, the stage waits for answers: the approval saves them first and
  # takes the stage to its gate, with no new round, in the same transaction. They must be the
  # answers that let the gate be approved (`on_answers/1`), as the questions are under the
  # work item's lock, else `{:error, :stage_changed}`. The member needs `work_item.answer`
  # too. At Explore it also confirms the proposal of the run that asked
  # (`confirm_explore/5`). A Start a run that waited for the answers then starts, as after a
  # Send (`after_person/2`). `now` in `opts`, the current time unless given, is the time of
  # the answers, for tests only.
  @doc false
  @spec approve(Scope.t(), WorkItem.t(), String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def approve(%Scope{} = scope, %WorkItem{} = work_item, note, opts \\ []) do
    approved =
      by_member(fn ->
        transact(fn ->
          with {:ok, note} <- note(note),
               {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
               :ok <- by_person(work_item, version, stage),
               {:ok, work_item, answered_at} <-
                 with_answers(scope, work_item, version, stage, opts),
               {:ok, track} <- approve_checks(work_item, version, stage, opts),
               :ok <- draft_held(work_item),
               {:ok, confirmed?} <-
                 confirm_explore(scope, work_item, version, stage, answered_at) do
            work_item = relock!(work_item)
            # A confirmation already wrote the act's entry in the audit trail.
            audit? = not confirmed?

            scope
            |> approve_locked(work_item, version, stage, note, audit?, track, answered_at)
            |> after_person(answered_at && :waiting_answers)
          end
        end)
      end)

    # The answers are told as a move's.
    with {:ok, work_item} <- approved, true <- opts[:answers] != nil, do: Moves.tell(work_item)
    approved
  end

  # The work item at its gate once the `answers` of `opts` are saved, and the time they
  # have; as it is, with nil, for an approval with none.
  defp with_answers(scope, work_item, version, stage, opts) do
    with [_ | _] = answers <- opts[:answers],
         :ok <- no_active_run(work_item),
         {:ok, ended} <- gate_on(work_item, version, stage, answers),
         now = opts[:now] || DateTime.utc_now(),
         :ok <- Moves.with_changes(scope, work_item, opts[:attempt], answers, [], now) do
      event = {:run, ended.result}
      {work_item, _run} = apply_event(ended.at, version, stage, event, ended.run_id, ended.facts)
      {:ok, work_item, now}
    else
      nil -> {:ok, work_item, nil}
      # The page that offered Approve is old.
      [] -> {:error, :stage_changed}
      {:error, {:invalid, _answers}} -> {:error, :stage_changed}
      {:error, reason} when reason in [:stale, :running, :not_waiting] -> {:error, :stage_changed}
      {:error, _reason} = refused -> refused
    end
  end

  # approved_at/2 is the time of an approval written at `now`. One that saved answers is
  # later than `answered_at`, their time, whatever the clock reads: an answer stays open for
  # the next run until a later approval (`open?/3`).
  @doc false
  @spec approved_at(DateTime.t() | nil, DateTime.t()) :: DateTime.t()
  def approved_at(nil, now), do: now

  def approved_at(answered_at, now),
    do: Enum.max([now, DateTime.add(answered_at, 1, :microsecond)], DateTime)

  # on_answers/1 is the answers with which the stage of the work item, which waits for
  # answers, may be approved with no new round (`approve/4`): the title of the recommended
  # option of each open question, by its id. The run's end is read again as with no question
  # open. Nil unless it ended `passed` and that takes the stage to a gate that a person may
  # approve now, each open question has a recommended option with no `proposal`, and no
  # escalation is open.
  @doc false
  @spec on_answers(WorkItem.t()) :: %{String.t() => String.t()} | nil
  def on_answers(%WorkItem{id: id}) do
    by_member(fn ->
      with %WorkItem{} = work_item <- at_row(Repo.get(WorkItem, id)),
           {:ok, version, stage} <- placed(work_item),
           {:ok, %{at: at, options: options}} <- answered_end(work_item, version, stage),
           :ok <- by_person(at, version, stage),
           {:ok, _track} <- approve_checks(at, version, stage, []) do
        options
      else
        _not_offered -> nil
      end
    end)
  end

  # `answered_end/3` where `answers` are its options and nothing else.
  defp gate_on(work_item, version, stage, answers) do
    given = Map.new(answers, &{&1["id"], {&1["option"], &1["note"]}})

    with {:ok, %{options: options} = ended} <- answered_end(work_item, version, stage) do
      if given == Map.new(options, fn {id, title} -> {id, {title, nil}} end),
        do: {:ok, ended},
        else: {:error, :stage_changed}
    end
  end

  # The end of the newest run of the stage that waits for answers, read as with no question
  # open: the work item at the gate that it takes the stage to (`at`), the answers that do so
  # (`options`, as `on_answers/1` has them), and what steps the stage there.
  defp answered_end(work_item, version, stage) do
    with %WorkItem{state: :exploring, stage_state: :waiting_answers} <- work_item,
         nil <- open_escalation(work_item),
         %DispatchRun{} = run <- stage_run(work_item, stage),
         [_ | _] = open <- open_questions(work_item, %{run | target_id: nil}),
         options = Map.new(open, &{&1["id"], recommended(&1)}),
         false <- nil in Map.values(options),
         {:ok, result, facts} <- run_result(work_item, run, true),
         {:ok, at, run_id, result, facts} <- with_targets(work_item, run, result, facts, true),
         true <- passed?(result, facts),
         read = Map.merge(facts(at, version, stage), Map.delete(facts, :returned_runs)),
         %{state: :at_gate} <- step(at, stage, {:run, result}, read) do
      at = %{at | stage_state: :at_gate}
      {:ok, %{at: at, options: options, run_id: run_id, result: result, facts: facts}}
    else
      _no_gate -> {:error, :stage_changed}
    end
  rescue
    _unreadable in [
      Apiary.Stages.DeliveryUnreadable,
      Apiary.Stages.QuestionsUnreadable,
      Apiary.Stages.VerdictUnreadable
    ] ->
      {:error, :store_unavailable}
  end

  # Whether a run ended `passed`: a run of Explore says so in its facts (`explore_result/3`).
  defp passed?({:verdict, :passed, _points}, _facts), do: true
  defp passed?({:verdict, nil, _points}, facts), do: facts[:explore_passed] == true
  defp passed?(_result, _facts), do: false

  # The title of the option that `question` recommends; nil for none, and for one with a
  # `proposal`, which changes an output.
  defp recommended(question) do
    case Enum.find(question["options"] || [], &(&1["recommended"] == true)) do
      %{"title" => title} = option when not is_map_key(option, "proposal") -> title
      _none -> nil
    end
  end

  # The newest run of the workflows of `stage` in the take in, at the row whose place
  # `work_item` carries; nil for none.
  defp stage_run(work_item, stage) do
    row = if side?(work_item), do: work_item.process_row_id

    Repo.one(
      from d in DispatchRun,
        where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
        where: d.stage_id == ^stage["id"] and is_nil(d.list_entry_id),
        where:
          fragment("? IS NOT DISTINCT FROM ?", d.work_item_process_id, type(^row, :binary_id)),
        order_by: [desc: d.attempt],
        limit: 1
    )
  end

  # Whether a person passes the gate, and not its change requests (`AcceptedGate.read/3`).
  defp by_person(work_item, version, stage) do
    case AcceptedGate.read(work_item, version, stage) do
      {:person, _rows} -> :ok
      _by_change_requests -> {:error, :stage_changed}
    end
  end

  # pass_when_accepted/1 passes each gate of the work item `id` whose change requests that
  # count are all accepted (`AcceptedGate`), in the caller's transaction: of its taken-in
  # process, then of each other process that runs. It takes the work item's lock and reads
  # what the gate needs under it. A gate that a check of Approve holds stays as it is.
  # Returns what to tell once the transaction commits (`Apiary.Dispatches.broadcast/1`),
  # [] where no gate passed.
  @doc false
  @spec pass_when_accepted(Ecto.UUID.t()) :: [
          Ecto.UUID.t() | {:work_item, Ecto.UUID.t(), String.t()}
        ]
  def pass_when_accepted(id) when is_binary(id) do
    in_transaction!()

    if on?() do
      work_item = lock!(id)

      rows =
        Repo.all(
          from p in WorkItemProcess,
            where: p.work_item_id == ^id and is_nil(p.ended_at) and p.stage_state == :at_gate,
            order_by: [asc: p.inserted_at, asc: p.id],
            select: p.id
        )
        |> Enum.sort_by(&(&1 != work_item.taken_in_work_item_process_id))

      # Read again for each row: the close of the work item ends the rows after it.
      passed =
        for row <- rows,
            at = lock!(id, row),
            {:ok, version, stage} <- [placed(at)],
            {:passed, work_item} <- [pass_accepted(at, version, stage)],
            do: work_item

      if passed == [], do: [], else: told(lock!(id))
    else
      []
    end
  end

  # sweep_accepted/0 passes the gates that `pass_when_accepted/1` passes, of every work
  # item at one, each work item in its transaction: those that a run's end, a reply that
  # matched a change request already accepted, or a check no longer in the way lets pass.
  # One that fails is logged, and the next minute's sweep tries it again.
  @doc false
  @spec sweep_accepted() :: :ok
  def sweep_accepted do
    ids = if on?(), do: Repo.all(waiting_accepted()), else: []

    for id <- ids do
      try do
        {:ok, told} = Repo.transact(fn -> {:ok, pass_when_accepted(id)} end)
        Dispatches.broadcast(told)
      rescue
        error ->
          Logger.error(
            "a gate was not passed by its change requests work_item=#{id} " <>
              inspect(error.__struct__)
          )
      end
    end

    :ok
  end

  # The live work items at a gate with a change request that is accepted, one of the work
  # item's runs or the one the work item was taken in from. `pass_when_accepted/1` reads
  # the rest.
  defp waiting_accepted do
    from w in WorkItem,
      join: p in WorkItemProcess,
      on: p.work_item_id == w.id and is_nil(p.ended_at) and p.stage_state == :at_gate,
      join: c in Apiary.ChangeRequests.ChangeRequest,
      on: c.work_item_id == w.id or c.id == w.source_change_request_id,
      where: w.state == :exploring and c.state == :accepted,
      distinct: true,
      select: w.id
  end

  # `{:passed, work_item}` where the change requests of the gate that `work_item` waits at
  # passed it, `:held` for any other. A refusal, and a file that cannot be read, write
  # nothing: the savepoint keeps what the caller's transaction wrote before.
  defp pass_accepted(
         %WorkItem{state: :exploring, stage_state: :at_gate} = work_item,
         version,
         stage
       ) do
    with {:accepted, _rows} <- AcceptedGate.read(work_item, version, stage) do
      Repo.query!("SAVEPOINT accepted_gate")

      case approve_accepted(work_item, version, stage) do
        {:ok, passed} ->
          Repo.query!("RELEASE SAVEPOINT accepted_gate")
          {:passed, passed}

        {:error, _refusal} ->
          Repo.query!("ROLLBACK TO SAVEPOINT accepted_gate")
          Repo.query!("RELEASE SAVEPOINT accepted_gate")
          :held
      end
    else
      _by_person -> :held
    end
  end

  defp pass_accepted(_work_item, _version, _stage), do: :held

  defp approve_accepted(work_item, version, stage) do
    with {:ok, track} <- approve_checks(work_item, version, stage, []),
         :ok <- draft_held(work_item),
         do: approve_locked(nil, work_item, version, stage, nil, false, track)
  rescue
    _unreadable in [
      Apiary.Stages.DeliveryUnreadable,
      Apiary.Stages.QuestionsUnreadable,
      Apiary.Stages.VerdictUnreadable
    ] ->
      {:error, :store_unavailable}
  end

  # The checks of Approve before it writes, which its read shares (`starts_in/4`): the
  # track it records.
  defp approve_checks(work_item, version, stage, opts) do
    with :ok <- at_gate(work_item, stage),
         :ok <- no_active_run(work_item),
         :ok <- outputs_exist(work_item, version, stage),
         do: chosen_track(work_item, version, stage, opts)
  end

  # While a run that writes the work item's draft waits or runs, its gate takes no
  # approval: the run may still change what the approval would cover
  # (`approve_run/1`).
  defp no_active_run(work_item) do
    case approve_run(work_item) do
      nil -> :ok
      run -> {:error, {:run_active, run_number(run)}}
    end
  end

  # While a run of the work item has not ended, a move forward does not pass its gate,
  # but for a run that a red base, or a start of the process that starts on a conflict,
  # holds in the queue (`gate_run/1`).
  defp no_gate_run(work_item) do
    case gate_run(work_item) do
      nil -> :ok
      run -> {:error, {:run_active, run_number(run)}}
    end
  end

  # The run that holds Approve at the gate of the work item: the run, of any work item,
  # that holds the work item's draft, one of its work places, one in each target
  # (`Apiary.Dispatches.WritePlace.work_places/1`), else its newest run that has not ended
  # and writes one of them, but for one that a red base, or a start of the process that
  # starts on a conflict, holds in the queue (`WritePlace.conflict_held?/2`): that start
  # may wait for this gate. A work item with no work place has no draft there: its run
  # that has not ended holds Approve (`gate_run/1`). Nil for none.
  defp approve_run(work_item) do
    case WritePlace.work_places(work_item) do
      [] ->
        gate_run(work_item)

      places ->
        WritePlace.holder(work_item.organisation_id, places, nil) ||
          draft_writer(work_item, places)
    end
  end

  defp draft_writer(work_item, places) do
    from(r in DispatchRun,
      where: r.work_item_id == ^work_item.id and r.state != :ended,
      order_by: [desc: r.take_in, desc: r.attempt]
    )
    |> Repo.all()
    |> Enum.find(fn run ->
      (run.state != :waiting or not (Base.held?(run) or WritePlace.conflict_held?(run))) and
        writes_any?(run, places)
    end)
  end

  # Approve and Request changes end each run that a red base holds in the queue where it
  # would write the draft (`end_held/1`), and pass a run that does not write it, and one
  # that a start of the process that starts on a conflict holds, which may wait for this
  # gate (`WritePlace.conflict_held?/2`).
  defp draft_held(work_item), do: work_item |> draft_runs() |> end_held()

  defp draft_runs(work_item) do
    places = WritePlace.work_places(work_item)

    work_item
    |> active_runs()
    |> Enum.reject(&(places != [] and not writes_any?(&1, places)))
    |> Enum.reject(&(&1.state == :waiting and WritePlace.conflict_held?(&1)))
  end

  defp writes_any?(run, places), do: Enum.any?(WritePlace.of_run(run), &(&1 in places))

  # The run that holds the gate of the work item: its newest run that has not ended, but
  # for one that a red base holds in the queue (`Apiary.Facts.Base`); nil for none.
  defp gate_run(work_item) do
    work_item
    |> active_runs()
    |> Enum.find(&(not queue_held?(&1)))
  end

  # Whether a red base, or a start of the process that starts on a conflict, holds the run
  # in the queue.
  defp queue_held?(%DispatchRun{state: :waiting} = run),
    do: Base.held?(run) or WritePlace.conflict_held?(run)

  defp queue_held?(%DispatchRun{}), do: false

  # An approval, and a Request changes whose note the run does not read, end each run of
  # `runs`, the work item's, that a red base holds in the queue, inside the
  # transaction, which holds the work item (`Apiary.Dispatches.end_waiting/2`): its event
  # records stay open, and the end starts no run. A run whose row a claim holds is being
  # claimed, and one that the base no longer holds may be: either holds the gate, and
  # nothing ends.
  defp end_held(runs) when is_list(runs) do
    held =
      for run <- runs do
        locked =
          Repo.one(
            from r in DispatchRun,
              where: r.id == ^run.id and r.state == :waiting,
              lock: "FOR UPDATE SKIP LOCKED"
          )

        {run, locked != nil and Base.held?(locked)}
      end

    case Enum.find(held, &(not elem(&1, 1))) do
      nil ->
        ids = for {run, true} <- held, do: run.id
        if ids != [], do: Dispatches.end_waiting(ids, DateTime.utc_now())
        :ok

      {run, false} ->
        {:error, {:run_active, run_number(run)}}
    end
  end

  # The newest run of the work item's that has not ended, one that waits for a machine
  # too; nil for none.
  defp active_run(%WorkItem{} = work_item), do: List.first(active_runs(work_item))

  # The runs of the work item's that have not ended, newest first: one of each process
  # row may go on.
  defp active_runs(%WorkItem{id: id}) do
    Repo.all(
      from r in DispatchRun,
        where: r.work_item_id == ^id and r.state != :ended,
        order_by: [desc: r.take_in, desc: r.attempt]
    )
  end

  # The number of the run of the queue `run`, which its record has from its queue on
  # (`Apiary.Dispatches.Queued`).
  defp run_number(%DispatchRun{id: id}),
    do: Repo.one(from r in Run, where: r.dispatch_run_id == ^id, select: max(r.number))

  # gate_hold/1 is what holds the gate that the work item waits at: the number of the run
  # that holds it (`run`, `approve_run/1`), its workspace (`workspace_id`), and the workflow
  # that reads a note of Request changes in that run (`workflow`, `note_reader/4`), nil
  # where Request changes is held too. Nil for a gate that nothing holds, and for a work
  # item at no gate.
  @doc false
  @spec gate_hold(WorkItem.t()) ::
          %{run: pos_integer, workspace_id: Ecto.UUID.t(), workflow: String.t() | nil} | nil
  def gate_hold(%WorkItem{} = work_item) do
    with %DispatchRun{} = run <- approve_run(work_item),
         {:ok, version, stage} <- placed(work_item),
         :ok <- at_gate(work_item, stage) do
      entry = note_reader(work_item, version, stage, run)

      %{
        run: run_number(run),
        workspace_id: run.workspace_id,
        workflow: entry && entry["workflow"]
      }
    else
      _none -> nil
    end
  end

  # comment_offer/1 is what a member's Run another round on a comment from outside does
  # now (`comment_round/4`), for the box under the comment, read with no lock and writing
  # nothing: `{:ok, workflow}`, the workflow that reads the comment, nil where its note
  # goes to the stage as a note of Request changes; else the refusal of the act that
  # does not depend on the comment: `:not_live`, `:not_placed`, `:paused`,
  # `:waits_for_person`, `{:run_active, number}` or `:not_waiting`.
  @doc false
  @spec comment_offer(WorkItem.t()) :: {:ok, String.t() | nil} | {:error, refusal}
  def comment_offer(%WorkItem{} = work_item) do
    with :ok <- live(work_item),
         {:ok, version, stage} <- placed_or_refused(work_item),
         :ok <- not_paused(work_item, :act),
         {:ok, goes} <- comment_goes(work_item, version, stage),
         :ok <- list_run_waits(work_item, goes) do
      {:ok, offered_workflow(work_item, version, stage, goes)}
    end
  end

  # run_goes_on?/1 is whether the stage of the work item runs, or a run of the work item
  # goes on beside it (`gate_run/1`): a comment that comes now and that the run does not
  # read waits for the next run.
  @doc false
  @spec run_goes_on?(WorkItem.t()) :: boolean
  def run_goes_on?(%WorkItem{} = work_item),
    do: work_item.stage_state == :running or gate_run(work_item) != nil

  # reading_comments/1 is the number of the run that reads now each comment from outside
  # that no member acted on, by the comment's id: the run's open session, or the run where
  # it kept none (`reading_since/1`), reads feedback and started after the comment was
  # stored. A comment stored since waits for the next run
  # (`Apiary.Facts.Comments.read_by/3`).
  @doc false
  @spec reading_comments(WorkItem.t()) :: %{Ecto.UUID.t() => pos_integer}
  def reading_comments(%WorkItem{} = work_item) do
    for %DispatchRun{state: state} = run when state != :waiting <- active_runs(work_item),
        {reader, %DateTime{} = at} <- [reading_since(run)],
        reads_feedback?(run, reader),
        note <- Comments.unread(work_item, run),
        not DateTime.after?(note.inserted_at, at),
        into: %{},
        do: {note.fact_id, run_number(run)}
  end

  # The open session of `run` and when it started; the run and its claim for a run that
  # kept no session; nil between two sessions.
  defp reading_since(run) do
    case {newest_session(run), open_session(run)} do
      {nil, nil} -> {run, claimed_at(run)}
      {_newest, nil} -> nil
      {_newest, session} -> {session, session.inserted_at}
    end
  end

  defp reading_run(work_item, %{id: fact_id}) do
    case reading_comments(work_item) do
      %{^fact_id => number} -> {:error, {:run_active, number}}
      _none -> nil
    end
  end

  # asked_comments/1 is the ids of the comments from outside that a run read whose
  # question still waits for a member's answer, in any process row: a run that a member's
  # act on one starts would stop at that question, so the member answers it instead. None
  # where the questions cannot be read.
  @doc false
  @spec asked_comments(WorkItem.t()) :: [Ecto.UUID.t()]
  def asked_comments(%WorkItem{id: id, take_in: take_in} = work_item) do
    alias Apiary.Explore.Questions

    with {:ok, {_version, document}} <- Questions.current(work_item),
         counted = Questions.counted_take_in_runs(id, take_in),
         [_ | _] = open <- Questions.open_in_take_in(document, counted) do
      numbers = MapSet.to_list(Questions.asking_runs(%{"questions" => open}))

      from(d in DispatchRun,
        join: r in Run,
        on: r.dispatch_run_id == d.id,
        where: d.work_item_id == ^id and d.take_in == ^take_in and r.number in ^numbers,
        distinct: true
      )
      |> Repo.all()
      |> Enum.flat_map(fn run ->
        case feedback_read_at(run) do
          nil -> []
          at -> Comments.stored_by(work_item, run, at)
        end
      end)
      |> Enum.uniq()
    else
      _none -> []
    end
  end

  # When the newest session of `run` that reads feedback started, the claim of a run that
  # kept no session; nil for none.
  defp feedback_read_at(run) do
    sessions =
      Repo.all(
        from s in Session,
          where: s.dispatch_run_id == ^run.id and s.sequence >= 1,
          order_by: [desc: s.sequence]
      )

    case Enum.find(sessions, &reads_feedback?(run, &1)) do
      %Session{inserted_at: at} -> at
      nil -> if sessions == [] and reads_feedback?(run, run), do: claimed_at(run)
    end
  end

  # feedback_reader/1 is the name of what reads a comment from outside that no member acts
  # on: the stage whose workflow entry has `{feedback: new}`, the work item's own stage
  # first, else the first such stage of the process file; else the process with a
  # `feedback` start that is in force (`feedback_entry/3`); nil for none, or for a work item
  # in no stage.
  @doc false
  @spec feedback_reader(WorkItem.t()) :: String.t() | nil
  def feedback_reader(%WorkItem{} = work_item) do
    case placed(work_item) do
      {:ok, version, stage} ->
        reader =
          Enum.find([stage | Processes.stages(version)], &Runner.feedback_stage?/1) ||
            feedback_entry(work_item, version, stage)

        reader && reader["name"]

      :not_placed ->
        nil
    end
  end

  # comment_starts/1 is the run that a member's Run another round on a comment from
  # outside starts now, for its spend dialog, read as `comment_offer/1` reads the act:
  # `{:run, workflow, stage}` as `starts_in/4` gives it, the stage nil for a run of a
  # process that starts besides at take in; `:none` where the note goes to a run that has
  # not ended, where the act starts nothing, or where it is refused.
  @doc false
  @spec comment_starts(WorkItem.t()) :: {:run, String.t(), String.t() | nil} | :none
  def comment_starts(%WorkItem{} = work_item) do
    with :ok <- live(work_item),
         {:ok, version, stage} <- placed_or_refused(work_item),
         {:ok, goes} <- comment_goes(work_item, version, stage),
         :ok <- list_run_waits(work_item, goes) do
      case goes do
        :escalation -> starts_in(work_item, :another_round, true)
        :stage -> starts_in(work_item, :request_changes, true)
        {:list, entry} -> {:run, entry["workflow"], nil}
        :run -> :none
      end
    else
      _refused -> :none
    end
  end

  # The checks of `queue_fact_run/3` that refuse a run of a process for the note, as
  # `comment_went/7` answers them; a run that a red base holds does not count, as the act
  # ends it first (`end_held/1`).
  defp list_run_waits(work_item, {:list, _entry}) do
    cond do
      work_item.stage_state == :running or gate_run(work_item) != nil ->
        {:error, :not_waiting}

      list_question(work_item, open_escalation(work_item)) ->
        {:error, :waits_for_person}

      true ->
        :ok
    end
  end

  defp list_run_waits(_work_item, _goes), do: :ok

  defp placed_or_refused(work_item) do
    case placed(work_item) do
      {:ok, _version, _stage} = placed -> placed
      :not_placed -> {:error, :not_placed}
    end
  end

  # An open escalation's another round runs the stage's next workflow, which reads the
  # comment as its feedback (`starts_in/4`).
  defp offered_workflow(work_item, _version, _stage, :escalation) do
    case starts_in(work_item, :another_round, true) do
      {:run, workflow, _stage_name} -> workflow
      :none -> nil
    end
  end

  defp offered_workflow(work_item, version, stage, :run) do
    case active_run(work_item) do
      nil -> nil
      run -> (note_reader(work_item, version, stage, run) || %{})["workflow"]
    end
  end

  defp offered_workflow(_work_item, _version, _stage, {:list, entry}), do: entry["workflow"]
  defp offered_workflow(_work_item, _version, _stage, :stage), do: nil

  # Today's confirmation, where Explore's proposal waits for it at the gate of Explore's
  # stage in `version` (`explore_stage_in/1`): the gate approves what a member confirms, so
  # the two are one act. The gate of any other stage confirms nothing. With `answered_at`,
  # the time of the answers that the approval saved, the proposal is that of the run that
  # asked.
  defp confirm_explore(scope, work_item, version, stage, answered_at) do
    if stage["id"] == explore_stage_in(version),
      do: confirm_today(scope, work_item, answered_at),
      else: {:ok, false}
  end

  defp confirm_today(scope, work_item, answered_at) do
    waits = if answered_at, do: :questions, else: :confirm

    case Explore.current(work_item, DateTime.utc_now()) do
      %{status: ^waits, step: %{attempt: attempt}} ->
        case Moves.confirm(scope, work_item, attempt, answered_at) do
          {:ok, _work_item} -> {:ok, true}
          {:error, _refusal} = refused -> refused
        end

      _other ->
        {:ok, false}
    end
  end

  # An approval; `audit?` false where the confirmation of today's proposal wrote the act's
  # one entry in the trail, and where the gate's change requests pass it, with a nil
  # `scope` (`pass_when_accepted/1`). It covers the versions `recorded_versions/4` gives,
  # which the work item page frames (`gate_frames/3`), and those of the types the process
  # delivers that runs of processes that start besides at take in made
  # (`delivered_versions/4`), and sends those of a type delivered after the gate
  # (`Apiary.Artifacts.Delivery.approved/2`): a file of one that cannot be read is
  # `{:error, :store_unavailable}`, and nothing is written; so is a questions file that
  # cannot be read, as its change records say which versions count (`links_read/1`). It is
  # refused while the stage owns an open blocking finding (`Apiary.Findings.gate/2`).
  # `answered_at` is the time of the answers it saved, nil for none (`approved_at/2`).
  defp approve_locked(
         scope,
         work_item,
         version,
         stage,
         note,
         audit?,
         track,
         answered_at \\ nil
       ) do
    artifacts = Artifacts.list(work_item)
    approvals = approvals_by_version(work_item)
    recorded = recorded_versions(stage, artifacts, approvals, true)
    delivered = delivered_versions(work_item, version, stage, artifacts)
    covered = Enum.map(highest_each(recorded ++ delivered), & &1.public_id)
    details = %{"stage_id" => stage["id"], "versions" => covered}

    with :ok <- links_read(artifacts),
         :ok <- Findings.gate(work_item, stage),
         {:ok, _decision} <-
           decide(scope, work_item, version, stage, :approve, covered, nil, note,
             track: track,
             at: approved_at(answered_at, DateTime.utc_now())
           ),
         {:ok, _entry} <-
           if(audit?, do: audit(scope, work_item, "approve", details), else: {:ok, nil}),
         :ok <- Delivery.approved(work_item, covered) do
      {work_item, _run} = advance(work_item, version, stage)
      :ok = process_then!(work_item, :passed, nil)
      {:ok, work_item}
    end
  end

  # request_changes/4 runs the stage's sequence again from its first loop, or from its
  # start, with the person's note, which may point at one artifact version of the work
  # item (`av_…`). At the gate of a stage with an entry that has a return key, the work
  # item enters that key's earlier stage at its first entry instead, and no return is
  # counted (`Apiary.Stages.Runner`). A note that is missing or blank returns
  # `{:error, :note_missing}` and changes nothing: the note is what the next run reads.
  # `criteria` in `opts` is the ids of the acceptance criteria the note changes
  # (`note_criteria/5`).
  #
  # With `comments` in `opts` the request stands for comments instead of a note: a function
  # that is given the work item under its lock, after the checks, and whether a run that is
  # going reads the note, writes the comments (`Apiary.WorkItems.Moves.with_changes/6`) and
  # returns the ids of the criteria that they let a run change, and the note, nil where the
  # comments alone are the feedback that the next run reads.
  #
  # Where a process with a `feedback` start reads the note (`note_goes/3`), the work item
  # stays at its gate: while a run of it has not ended, the note is stored and that run
  # reads it at its next request for a session; with no such run, a run of that process
  # starts. A run that reads no note refuses it with
  # `{:error, {:run_active, number}}`. `answered` in `opts` is the rows of the processes
  # that the same send answers: where one of them is that process's, its next run reads the
  # note, and no other starts (`answers_read_notes?/2`).
  @doc false
  @spec request_changes(Scope.t(), WorkItem.t(), String.t() | nil, String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def request_changes(
        %Scope{} = scope,
        %WorkItem{} = work_item,
        note,
        artifact_version_id,
        opts \\ []
      ) do
    by_member(fn ->
      transact(fn ->
        with {:ok, note} <- note(note),
             :ok <- if(is_nil(note || opts[:comments]), do: {:error, :note_missing}, else: :ok),
             {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
             :ok <- at_gate(work_item, stage),
             {:ok, goes} <- note_goes(work_item, version, stage),
             :ok <- if(goes == :run, do: :ok, else: draft_held(work_item)),
             :ok <- version_of(work_item, artifact_version_id),
             {:ok, opts, note} <- with_comments(work_item, goes == :run, opts, note),
             {:ok, criteria} <-
               note_criteria(work_item, note || opts[:comments], opts, version, stage["id"]),
             {:ok, _decision} <-
               decide(
                 scope,
                 work_item,
                 version,
                 stage,
                 :request_changes,
                 [],
                 artifact_version_id,
                 note,
                 criteria: criteria
               ),
             {:ok, _entry} <-
               audit(scope, work_item, "request_changes", %{
                 "stage_id" => stage["id"],
                 "artifact_version_id" => artifact_version_id
               }) do
          case goes do
            :stage ->
              {work_item, _run} =
                apply_event(work_item, version, stage, :request_changes, nil, %{
                  feedback_note: true
                })

              {:ok, work_item}

            {:list, entry} ->
              if not reads_notes?(entry, List.wrap(opts[:answered])) do
                %DispatchRun{} =
                  list_again!(work_item, version, stage, [entry["id"]], cause: {:feedback, nil})
              end

              {:ok, work_item}

            :run ->
              {:ok, work_item}
          end
        end
      end)
    end)
  end

  # answers_read_notes?/2 is whether a note of Request changes at the gate of `work_item`
  # goes to a process (`note_goes/3`) whose next run an answer at one of the process rows
  # `rows` starts, so that this run reads both.
  @doc false
  @spec answers_read_notes?(WorkItem.t(), [Ecto.UUID.t()]) :: boolean
  def answers_read_notes?(%WorkItem{}, []), do: false

  def answers_read_notes?(%WorkItem{} = work_item, rows) do
    by_member(fn ->
      with {:ok, version, stage} <- place(work_item),
           {:ok, {:list, entry}} <- note_goes(work_item, version, stage),
           do: reads_notes?(entry, rows),
           else: (_other -> false)
    end)
  end

  # Whether one of the process rows `rows` is at the first stage of the process `entry`,
  # whose start reads the notes.
  defp reads_notes?(_entry, []), do: false

  defp reads_notes?(%{"id" => id, "stage" => stage}, rows) do
    Repo.exists?(
      from p in WorkItemProcess,
        where: p.id in ^rows and p.process_id == ^id and p.stage_id == ^stage
    )
  end

  # The comments of `comments` in `opts` written, `criteria` with the ids they give, and
  # their note.
  defp with_comments(work_item, going?, opts, note) do
    case opts[:comments] do
      nil ->
        {:ok, opts, note}

      write ->
        with {:ok, criteria, note} <- write.(work_item, going?),
             do: {:ok, Keyword.put(opts, :criteria, criteria), note}
    end
  end

  # changes_possible/3 is whether the scope's person may Request changes at the gate of the
  # stage of `work_item` now, `{:ok, going?}`, `going?` whether a run that is going would read
  # the note, else the refusal: the checks of `request_changes/5`, with no lock, for the page.
  @doc false
  @spec changes_possible(Scope.t(), WorkItem.t(), expect) :: {:ok, boolean} | {:error, refusal}
  def changes_possible(%Scope{} = scope, %WorkItem{} = work_item, opts) do
    by_member(fn ->
      with :ok <- Access.authorize(scope, @action, work_item),
           :ok <- expected(work_item, opts),
           :ok <- live(work_item),
           {:ok, version, stage} <- place(work_item),
           :ok <- at_gate(work_item, stage),
           {:ok, goes} <- note_goes(work_item, version, stage),
           runs = if(goes == :run, do: [], else: draft_runs(work_item)),
           nil <- Enum.find(runs, &(not Base.held?(&1))) do
        {:ok, goes == :run}
      else
        %DispatchRun{} = run -> {:error, {:run_active, run_number(run)}}
        {:error, _reason} = refused -> refused
        _not_placed -> {:error, :not_placed}
      end
    end)
  end

  # later_gate?/1 is whether `work_item` is at the gate of a stage after Explore's.
  @doc false
  @spec later_gate?(WorkItem.t()) :: boolean
  def later_gate?(%WorkItem{} = work_item) do
    case placed(work_item) do
      {:ok, version, stage} ->
        stage["id"] != explore_stage_in(version) and at_gate(work_item, stage) == :ok

      :not_placed ->
        false
    end
  end

  # comment_round/4 is a member's Run another round on the comment from outside `fact_id`
  # (`Apiary.Facts.Comments`), an open `change.review_commented` record of the work item's
  # change requests. It asks what Request changes asks (`hold/3`), marks the record with
  # the member, which makes the comment a note that runs read as feedback, and then:
  #
  #   * with an open escalation, resolves it as another round (`resolve_escalation/5`),
  #     the comment its note;
  #   * else sends the note where Request changes sends one (`note_goes/3`), at a gate or
  #     not: to the run that has not ended and reads it at its next request for a session,
  #     queuing nothing; to a run of the process with a `feedback` start; or, at a gate
  #     only, to the stage, as Request changes with a note.
  #
  # Refused, with nothing written: `:not_found`, `:already_acted` and `:blank` for the
  # record (`Comments.held/2`); `:waits_for_person` while the stage waits for answers to
  # its questions, or for a comment of `asked_comments/1`; `{:run_active, number}` while a
  # run that reads no note has not ended; `:not_waiting` where the note would go to a stage
  # that is not at its gate, or where no run goes on while the stage runs. A comment that
  # the session of a run reads now is refused with `{:run_active, number}` too
  # (`reading_comments/1`): that session has it.
  @doc false
  @spec comment_round(Scope.t(), WorkItem.t(), term, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def comment_round(%Scope{} = scope, %WorkItem{} = work_item, fact_id, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
             {:ok, fact} <- Comments.held(work_item, fact_id),
             nil <- reading_run(work_item, fact),
             {:ok, goes} <- comment_goes(work_item, version, stage),
             :ok <- list_run_waits(work_item, goes),
             false <- fact.id in asked_comments(work_item) && {:error, :waits_for_person},
             :ok <- if(goes in [:run, :escalation], do: :ok, else: draft_held(work_item)),
             :ok <- Comments.mark(fact, scope.user.id, DateTime.utc_now(), work_item.id),
             trail = %{"fact_id" => fact.id},
             {:ok, work_item, run} <-
               comment_went(scope, work_item, version, stage, goes, trail, opts),
             :ok <- Comments.went_to(fact, run),
             {:ok, _entry} <- comment_trail(scope, work_item, stage, goes, trail) do
          {:ok, work_item}
        end
      end)
    end)
  end

  # named_round/4 is a member's Start a run on the comment from outside `fact_id`, on a
  # change request linked to the work item (`Apiary.Facts.Comments.held_linked/2`). It
  # asks what Request changes asks (`hold/3`), marks the record for the member and the work
  # item, and queues a run of a process that starts besides at take in that names that
  # change request (`queue_fact_run/3`, `named:`), for the process `named_entry/2` gives.
  # Only that run reads the comment (`Apiary.Facts.Comments.named_notes/2`). While a run
  # of the work item goes on, nothing is queued: the run starts once that run ends
  # (`read_named/1`). The change request is read from the record under its lock, never
  # from the request.
  #
  # Refused, with nothing written: `:not_found`, `:other_work_item`, `:already_acted` and
  # `:blank` for the record; `:waits_for_person` while an escalation or questions wait for
  # a person; `:no_entry` where no process in force is for the run or its workflow
  # is known not to push (`declared_access/2`); `:change_request_unwritable` where the run
  # could not push to the change request (`Apiary.Dispatches.WritableChanges.writable?/2`).
  @doc false
  @spec named_round(Scope.t(), WorkItem.t(), term, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def named_round(%Scope{} = scope, %WorkItem{} = work_item, fact_id, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, work_item, _version, stage} <- hold(scope, work_item, opts),
             :ok <- no_person_waits(work_item),
             {:ok, fact, row} <- Comments.held_linked(work_item, fact_id),
             {:ok, entry} <- named_start(work_item, row),
             :ok <- Comments.mark(fact, scope.user.id, DateTime.utc_now(), work_item.id),
             {:ok, _run} <- named_queue(work_item, entry, row),
             {:ok, _entry} <-
               audit(scope, work_item, "named_round", %{
                 "fact_id" => fact.id,
                 "change_request_id" => row.id,
                 "stage_id" => stage["id"]
               }) do
          {:ok, lock!(work_item.id)}
        end
      end)
    end)
  end

  # named_offer/2 is whether a member may click Start a run on a comment of the change
  # request `change_request`, linked to `work_item`, as `named_round/4` checks it but for
  # the record and the person: `{:ok, workflow}`, the workflow of the run it starts, or
  # its refusal; `:escalated` for an open escalation, which `named_round/4` refuses as
  # `:waits_for_person`.
  @doc false
  @spec named_offer(WorkItem.t(), Apiary.ChangeRequests.ChangeRequest.t()) ::
          {:ok, String.t()} | {:error, refusal}
  def named_offer(%WorkItem{} = work_item, change_request) do
    with :ok <- live(work_item),
         {:ok, _version, _stage} <- placed(work_item),
         :ok <- not_paused(work_item, :act),
         true <- work_item.stage_state != :escalated || {:error, :escalated},
         :ok <- no_person_waits(work_item),
         {:ok, entry} <- named_start(work_item, change_request) do
      {:ok, entry["workflow"]}
    else
      :not_placed -> {:error, :not_placed}
      {:error, _reason} = refused -> refused
    end
  end

  # named_wait/1 is what a Start a run that waits on `work_item` waits for: the run of it
  # that has not ended, `{:run, number}`, else, while a person's answer holds the stage,
  # `{:process, name}`, the name of the process that asks, else of the process of the
  # stage, the stage's for a process with none, as a v1 file's; nil for a work item in no
  # stage.
  # Of a `qory.process/v2` file, a start whose process has a run of the change request
  # `change_request_id` going on joins that run, `{:joins, number}` (`join_named!/2`), and
  # what it waits for is that process's: its run that goes on, else the run of its row
  # past its start, else, for a row that waits for a person, the process.
  @doc false
  @spec named_wait(WorkItem.t(), Ecto.UUID.t()) ::
          {:run | :joins, pos_integer | nil} | {:process, String.t()} | nil
  def named_wait(%WorkItem{} = work_item, change_request_id) do
    waits_for =
      if v2?(work_item),
        do:
          process_wait(
            work_item,
            named_entry(work_item, change_request_id),
            change_request_target(work_item, change_request_id)
          ),
        else: active_run(work_item)

    case {named_join(work_item, change_request_id), waits_for, placed(work_item)} do
      {%DispatchRun{} = run, _active, _placed} ->
        {:joins, run_number(run)}

      {nil, %DispatchRun{} = run, _placed} ->
        {:run, run_number(run)}

      {nil, {:process, _name} = process, _placed} ->
        process

      {nil, nil, {:ok, version, stage}} ->
        {:process, asking(work_item, version) || process_name(version, stage)}

      {nil, nil, :not_placed} ->
        nil
    end
  end

  # What a start of the process `entry_id` of a `qory.process/v2` file in the target
  # `target_id` waits for (`named_wait/2`): its run that goes on (`process_live_run/3`),
  # else the run of its row that goes on, else `{:process, name}` for its row, which waits
  # for a person or is at its gate; nil for none.
  defp process_wait(_work_item, nil, _target_id), do: nil

  defp process_wait(work_item, entry_id, target_id) do
    with nil <- process_live_run(work_item, entry_id, target_id),
         %WorkItemProcess{} <- live_row(work_item, entry_id) do
      row_live_run(work_item, entry_id) || {:process, process_title(work_item, entry_id)}
    end
  end

  # The run of the live row of the process `entry_id` on the work item that has not ended
  # and that no member cancelled; nil for none.
  defp row_live_run(work_item, entry_id) do
    with %WorkItemProcess{id: row_id} <- live_row(work_item, entry_id),
         %DispatchRun{} = run <-
           Repo.one(
             from r in DispatchRun,
               where: r.work_item_process_id == ^row_id and r.state != :ended,
               order_by: [desc: r.attempt],
               limit: 1
           ),
         false <- Cancel.dispatch_run_cancelled?(run) do
      run
    else
      _none -> nil
    end
  end

  defp process_title(work_item, entry_id) do
    {_version, entries} = file_entries(Repo.get!(Workspace, work_item.workspace_id))
    Enum.find_value(entries, &(&1["id"] == entry_id && &1["name"]))
  end

  # The run of the start of the process that a Start a run on a comment of the change
  # request `change_request_id` runs (`named_entry/2`), of a `qory.process/v2` file, in the
  # change request's target (`change_request_target/2`), that names that change request
  # and goes on (`process_live_run/3`): the start joins it. Nil for none.
  defp named_join(work_item, change_request_id) do
    target_id = change_request_target(work_item, change_request_id)

    with id when is_binary(id) <- named_entry(work_item, change_request_id),
         %DispatchRun{named_change_request_id: ^change_request_id} = run <-
           process_live_run(work_item, id, target_id),
         true <- process_run?(run) do
      run
    else
      _none -> nil
    end
  end

  # join_named!/2 is the start that joins `run`, a run of the start of a process that
  # names a change request (`named_join/2`), at its next session: each comment of that
  # change request whose Start a run waits for the work item and whose clicker may still
  # act goes with the run (`Apiary.Facts.Comments.went_with/3`), which reads it now.
  defp join_named!(work_item, %DispatchRun{id: run_id, named_change_request_id: id} = run)
       when is_binary(id) do
    if match?(%DispatchRun{id: ^run_id}, named_join(work_item, id)) do
      joined =
        work_item
        |> Comments.waiting()
        |> Enum.filter(&(&1.change_request_id == id and clicker_may?(&1, work_item)))

      :ok = Comments.went_with(work_item, joined, run)
    end

    :ok
  end

  defp join_named!(_work_item, _run), do: :ok

  # The name of the process of a v2 file whose question holds the work item, nil for a
  # question of the taken-in process.
  defp asking(work_item, version) do
    with %Escalation{points: [_ | _] = points} <- open_escalation(work_item),
         id when is_binary(id) <- Enum.find_value(points, & &1["side_workflow"]),
         entries when is_list(entries) <- Processes.start_entries(version),
         %{"name" => name} <- Enum.find(entries, &(&1["id"] == id)) do
      name
    else
      _other -> nil
    end
  end

  defp process_name(version, stage),
    do: (Processes.process_of(version, stage["id"]) || %{})["name"] || stage["name"]

  # named_changes_requested?/1 is whether the run `dispatch_run`, which named a change
  # request, ended and its newest verdict that counts is `changes-requested`. A verdict
  # whose file the store cannot read counts as none.
  @doc false
  @spec named_changes_requested?(DispatchRun.t()) :: boolean
  def named_changes_requested?(%DispatchRun{state: :ended} = run) do
    verdict =
      run
      |> sessions()
      |> Enum.filter(&(&1.source == :list and is_integer(&1.verdict_number)))
      |> List.last()

    with %Session{} = session <- verdict,
         {:verdict, :changes_requested, _points} <-
           run
           |> session_verdict_at(session.verdict_number, false)
           |> counted_verdict(session.state) do
      true
    else
      _other -> false
    end
  end

  def named_changes_requested?(%DispatchRun{}), do: false

  defp no_person_waits(%WorkItem{stage_state: state})
       when state in [:escalated, :waiting_answers],
       do: {:error, :waits_for_person}

  defp no_person_waits(%WorkItem{}), do: :ok

  # After a member's act on a stage that waited for a person, `held_state`, a Start a run
  # that waits starts as at a run's end (`read_named/1`), where nothing else waits.
  defp after_person({:ok, %WorkItem{id: id}}, held_state)
       when held_state in [:escalated, :waiting_answers] do
    _told = read_named(id)
    {:ok, lock!(id)}
  end

  defp after_person(result, _held_state), do: result

  # The process in force that a run naming `change_request` runs for
  # (`named_entry/2`), where such a run may push to it: `:no_entry` for none, or for an
  # entry whose workflow is known not to push, by the process or the harness;
  # `:change_request_unwritable` for a change request it may not push to.
  defp named_start(work_item, change_request) do
    with id when is_binary(id) <- named_entry(work_item, change_request.id),
         %{} = entry <- Enum.find(ranked_entries(work_item), &(&1["id"] == id)),
         false <- is_map_key(entry, "access"),
         level when level in [:write, nil] <- declared_access(work_item, entry["workflow"]) do
      if Apiary.Dispatches.WritableChanges.writable?(change_request, work_item),
        do: {:ok, entry},
        else: {:error, :change_request_unwritable}
    else
      _none -> {:error, :no_entry}
    end
  end

  # The run of `entry` that names `change_request`, which every comment of it whose start
  # waits for the work item goes with (`Apiary.Facts.Comments.went_with/3`), where its
  # clicker may still act (`clicker_may?/2`); the others lose their mark. Nil, and nothing
  # queued, while a run of the work item goes on: it starts at that run's end
  # (`read_named/1`). A process whose last run died or was refused before the click
  # (`since:`) goes on.
  defp named_queue(work_item, entry, change_request) do
    waiting =
      work_item
      |> Comments.waiting()
      |> Enum.filter(&(&1.change_request_id == change_request.id))

    opts = [
      named: change_request.id,
      cause: {:member, nil},
      since: latest(Enum.map(waiting, & &1.acted_at))
    ]

    case queue_fact_run(work_item, entry["id"], opts) do
      {:ok, run} ->
        {may, may_not} = Enum.split_with(waiting, &clicker_may?(&1, work_item))

        Enum.each(may_not, &(:ok = Comments.unmark(&1, work_item)))
        :ok = Comments.went_with(work_item, may, run)
        {:ok, run}

      {:error, reason} when reason in [:run_active, :row_active] ->
        {:ok, nil}

      refused ->
        refused
    end
  end

  # read_named/1 is the end of a run of the work item `id`: the oldest Start a run that
  # waits for it (`Apiary.Facts.Comments.waiting/1`) starts its run, after every check of
  # the click again, the member's right included. A start that fails a check is dropped,
  # and its comment's mark taken off, so a member may click again; the next one is tried.
  # One that waits for a person, or for another run, waits for the next end.
  defp read_named(id) do
    work_item = lock!(id)

    work_item
    |> Comments.waiting()
    |> start_waiting(work_item)
  end

  # start_again/1 is the end of `run` with no run queued in its place, in the caller's
  # transaction, which holds the work item `FOR UPDATE`: each Start a run that `run` was for
  # waits again (`Apiary.Facts.Comments.wait_again/2`) and starts as at any run's end
  # (`read_named/1`).
  @doc false
  @spec start_again(DispatchRun.t()) :: [Apiary.Dispatches.Settle.told()]
  def start_again(%DispatchRun{work_item_id: id} = run) do
    in_transaction!()
    :ok = Comments.wait_again(lock!(id), run)
    read_named(id)
  end

  defp start_waiting([], _work_item), do: []

  defp start_waiting([fact | rest], work_item) do
    case waiting_start(work_item, fact) do
      :started ->
        told(lock!(work_item.id))

      :waits ->
        []

      :dropped ->
        :ok = Comments.unmark(fact, work_item)
        start_waiting(rest, work_item)
    end
  end

  defp waiting_start(work_item, fact) do
    with :ok <- live(work_item),
         {:ok, _version, _stage} <- placed(work_item),
         true <- clicker_may?(fact, work_item),
         {:ok, _fact, change_request} <- Comments.held_linked(work_item, fact.id, :waiting),
         :ok <- no_person_waits(work_item),
         {:ok, entry} <- named_start(work_item, change_request),
         {:ok, %DispatchRun{}} <- named_queue(work_item, entry, change_request) do
      :started
    else
      {:ok, nil} -> :waits
      {:error, :waits_for_person} -> :waits
      _failed -> :dropped
    end
  end

  # Whether the member who clicked Start a run on `fact` may still take `gate.approve` on
  # the work item, in its workspace, as `hold/3` asks it at the click.
  defp clicker_may?(%Apiary.Facts.Fact{acted_by_id: user_id}, work_item)
       when is_binary(user_id) do
    workspace = Repo.preload(Repo.get!(Workspace, work_item.workspace_id), :organisation)

    with %Apiary.Accounts.User{} = user <- Repo.get(Apiary.Accounts.User, user_id),
         {:ok, scope} <-
           Apiary.Organisations.resolve_scope(
             Scope.for_user(user),
             workspace.organisation.slug,
             workspace.slug
           ),
         :ok <- Access.authorize(scope, @action, work_item) do
      true
    else
      _refused -> false
    end
  end

  defp clicker_may?(_fact, _work_item), do: false

  # member_start/4 is a member's start of the process `entry_id` of the work item's
  # `qory.process/v2` file, from its "..." menu. It asks what Request changes asks
  # (`hold/3`), opens a record of the start (`Apiary.Facts.MemberStart`), which the answer
  # order reads as a fact of that process alone, and writes the entry `member_start` in
  # the audit trail. Only a run of that process reads the start: it joins such a run that
  # goes on, which reads it at its next request, or whose end starts a run for it
  # (`Apiary.Facts.Starter.run_ended/1`); else the start gets a run of its own
  # (`member_run/2`).
  #
  # The process is one that a member may start (`member_starts/1`), and the start resets
  # the round count of the processes (`acted_at/1`). Refused, with
  # nothing written: `:waits_for_person` while the work item waits for a person's answer
  # (`waits_for_person?/1`); `{:run_active, number}` while a run that a member cancelled
  # has not ended, which would read the start no more; `:no_entry` for an entry that the
  # file does not have with a workflow; `:already_started` while a start of the
  # entry is open.
  @doc false
  @spec member_start(Scope.t(), WorkItem.t(), term, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def member_start(%Scope{} = scope, %WorkItem{} = work_item, entry_id, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, work_item, _version, stage} <- hold(scope, work_item, opts),
             :ok <-
               if(waits_for_person?(work_item),
                 do: {:error, :waits_for_person},
                 else: :ok
               ),
             :ok <- not_cancelling(work_item),
             {:ok, entry} <- startable(work_item, entry_id),
             :ok <- MemberStart.open(work_item, entry["id"], scope.user.id, DateTime.utc_now()),
             {:ok, _entry} <-
               audit(scope, work_item, "member_start", %{
                 "stage_id" => stage["id"],
                 "list_entry_id" => entry["id"]
               }),
             :ok <- member_run(work_item, entry["id"]) do
          {:ok, work_item}
        end
      end)
    end)
  end

  # A run that has not ended reads the start; else a run of its process starts for it.
  # Of a `qory.process/v2` file, only a run of that process reads it (`queue_fact_run/3`),
  # and a start that its process's row holds waits for the row (`not_running/2`).
  defp member_run(work_item, entry_id) do
    cond do
      v2?(work_item) ->
        case queue_fact_run(work_item, entry_id, cause: {:member, nil}, since: DateTime.utc_now()) do
          {:error, reason} when reason not in [:run_active, :row_active, :no_entry] ->
            {:error, reason}

          _queued_or_joined ->
            :ok
        end

      member_start_queues?(work_item) ->
        with {:ok, _run} <- queue_fact_run(work_item, entry_id, cause: {:member, nil}), do: :ok

      true ->
        :ok
    end
  end

  # Whether the current version of the work item's workspace is a `qory.process/v2` file.
  defp v2?(work_item), do: file_entries(Repo.get!(Workspace, work_item.workspace_id)) != nil

  defp not_cancelling(work_item) do
    run = active_run(work_item)

    if Cancel.dispatch_run_cancelled?(run),
      do: {:error, {:run_active, run_number(run)}},
      else: :ok
  end

  defp startable(work_item, entry_id) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    case Enum.find(newest_entries(workspace), &(&1["id"] == entry_id)) do
      %{} = entry -> if member_entry?(entry), do: {:ok, entry}, else: {:error, :no_entry}
      nil -> {:error, :no_entry}
    end
  end

  # Whether the work item waits for a person's answer: its stage is escalated or waits for
  # answers, an escalation of it is open, or a question of a run of a process that starts
  # besides at take in is.
  defp waits_for_person?(work_item) do
    escalation = open_escalation(work_item)

    work_item.stage_state in [:escalated, :waiting_answers] or escalation != nil or
      list_question(work_item, escalation) != nil
  end

  # member_starts/1 is the processes of the work item's `qory.process/v2` file that a
  # member may start on it now (`member_start/4`), read with no lock and writing nothing:
  # each process whose start has `member: true` and whose first stage has a workflow, in
  # file order, as `%{id:, name:, open:}`, `name` the process's name. `open` is nil with
  # no open start of it; `:queued` while the process's run waits for a machine; `:running`
  # while a session of the process that began after the start runs; else `:next`, a run of
  # the process that goes on reads it at its next session. None for a file of any other
  # schema, a work item that ended, is in no stage, or waits for a person, or whose run a
  # member cancelled and that has not ended, and with the workflow model off. Who may
  # start is the caller's check (`gate.approve`).
  @doc false
  @spec member_starts(WorkItem.t()) :: [
          %{id: String.t(), name: String.t(), open: nil | :queued | :running | :next}
        ]
  def member_starts(%WorkItem{} = work_item) do
    with true <- on?(),
         :ok <- live(work_item),
         {:ok, _version, _stage} <- placed(work_item),
         false <- waits_for_person?(work_item) or paused?(work_item),
         runs = active_runs(work_item),
         false <- Cancel.dispatch_run_cancelled?(List.first(runs)),
         {_version, entries} <- file_entries(Repo.get!(Workspace, work_item.workspace_id)) do
      opened = MemberStart.opened(work_item.id)

      for %{"id" => id, "name" => name} = entry <- entries, member_entry?(entry) do
        run = Enum.find(runs, &(&1.list_entry_id == id))
        session = if run, do: newest_session(run)
        %{id: id, name: name, open: open_state(opened[id], id, run, session)}
      end
    else
      _none -> []
    end
  end

  # How the start of the process `id`, opened at `opened` (nil for no open start), stands
  # with the process's run `run` that has not ended and that run's newest session
  # `session`.
  defp open_state(nil, _id, _run, _session), do: nil

  defp open_state(_opened, id, %DispatchRun{list_entry_id: id, state: :waiting}, _session),
    do: :queued

  defp open_state(opened, id, _run, %Session{list_entry_id: id, forager_session: nil} = session) do
    if DateTime.before?(session.inserted_at, opened), do: :next, else: :running
  end

  defp open_state(_opened, _id, _run, _session), do: :next

  # member_start_queues?/1 is whether a member's start queues a run now (`member_start/4`):
  # no run of the work item goes on, and its stage acts on no run's end.
  @doc false
  @spec member_start_queues?(WorkItem.t()) :: boolean
  def member_start_queues?(%WorkItem{} = work_item),
    do: work_item.stage_state != :running and is_nil(active_run(work_item))

  defp comment_goes(%WorkItem{stage_state: :escalated}, _version, _stage),
    do: {:ok, :escalation}

  defp comment_goes(%WorkItem{stage_state: :waiting_answers}, _version, _stage),
    do: {:error, :waits_for_person}

  defp comment_goes(work_item, version, stage) do
    with {:ok, :stage} <- note_goes(work_item, version, stage) do
      case at_gate(work_item, stage) do
        :ok -> {:ok, :stage}
        {:error, :not_at_gate} -> {:error, :not_waiting}
        refused -> refused
      end
    end
  end

  # The record is marked before this, so the round reads the comment as feedback. Each
  # answers `{:ok, work_item, run}`, with the run the comment went to, which the record
  # keeps (`Apiary.Facts.Comments.went_to/2`): the run of the `feedback` entry or the
  # escalation's next round that the act queued, or the run that had not ended, which reads
  # it. Request changes keeps none, whatever it starts, so the comment's line is that of
  # Request changes. The escalation's trail entry has the record's id (`trail`).
  defp comment_went(scope, work_item, _version, _stage, :escalation, trail, opts),
    do: escalation_resolved(scope, work_item, :another_round, nil, [{:trail, trail} | opts])

  defp comment_went(_scope, work_item, version, stage, :stage, _trail, _opts) do
    {work_item, _run} =
      apply_event(work_item, version, stage, :request_changes, nil, %{feedback_note: true})

    {:ok, work_item, nil}
  end

  # Away from a gate the stage may not have stepped on a run's end yet: `queue_fact_run/3`
  # then starts nothing.
  defp comment_went(_scope, work_item, _version, _stage, {:list, entry}, _trail, _opts) do
    case queue_fact_run(work_item, entry["id"],
           cause: {:feedback, nil},
           since: DateTime.utc_now()
         ) do
      {:ok, run} -> {:ok, work_item, run}
      {:error, :run_active} -> {:error, :not_waiting}
      refused -> refused
    end
  end

  defp comment_went(_scope, work_item, _version, _stage, :run, _trail, _opts),
    do: {:ok, work_item, active_run(work_item)}

  # The trail's entry of the act, but where the escalation's entry stands for it.
  defp comment_trail(_scope, _work_item, _stage, :escalation, _trail), do: {:ok, nil}

  defp comment_trail(scope, work_item, stage, _goes, trail),
    do: audit(scope, work_item, "another_round", Map.put(trail, "stage_id", stage["id"]))

  # Where the note of Request changes at the gate of `stage` goes: `:run`, to the run of
  # the work item that has not ended, which reads it (`note_reader/4`); `{:list, entry}`, to
  # a run of the process `entry`, which has a `feedback` start; `:stage`, to the stage,
  # which starts again or returns the work item, where no such process reads the notes of
  # this stage (`feedback_entry/3`). A run that reads no note and
  # holds Approve (`approve_run/1`) is `{:error, {:run_active, number}}`. Else the note
  # goes as with no run: Request changes ends a run that a red base holds in the queue
  # where it would write the draft, and passes a run that does not write it
  # (`draft_held/1`).
  defp note_goes(work_item, version, stage) do
    case active_run(work_item) do
      nil ->
        no_run_goes(work_item, version, stage)

      run ->
        cond do
          note_reader(work_item, version, stage, run) -> {:ok, :run}
          held = approve_run(work_item) -> {:error, {:run_active, run_number(held)}}
          true -> no_run_goes(work_item, version, stage)
        end
    end
  end

  defp no_run_goes(work_item, version, stage) do
    case feedback_entry(work_item, version, stage) do
      nil -> {:ok, :stage}
      entry -> {:ok, {:list, entry}}
    end
  end

  # The process of a `qory.process/v2` version that starts on `feedback: new`, with a
  # workflow, whose `when` holds for the work item (`entries_in_force/2`); nil for none, and
  # for any other version, whose notes go to the stage.
  defp feedback_entry(work_item, version, stage) do
    if not side?(work_item) and stage["id"] != explore_stage_in(version) and
         Processes.start_entries(version) != nil,
       do: work_item |> ranked_entries() |> Enum.find(&feedback_entry?/1)
  end

  defp feedback_entry?(%{"when" => %{"feedback" => _new}, "workflow" => name}),
    do: is_binary(name)

  defp feedback_entry?(_entry), do: false

  # The process with a `feedback` start that reads a note given now in the run `run` of
  # the work item, at `stage`, which has not ended; nil for none: no such process reads
  # the notes of the stage (`feedback_entry/3`), the run is of another process
  # (`own_entries/2`), the run is of another stage or is not the work item's newest, a
  # member cancelled it, its last answer was the end, it does not answer by the answer
  # order, its claim kept no settings for the process, or the process's workflow has
  # another access level than the run's. Before its claim, a run reads the notes where it
  # answers by the answer order.
  defp note_reader(work_item, version, stage, run) do
    entry = feedback_entry(work_item, version, stage)
    entry = if entry && own_entries([entry], run) != [], do: entry

    if entry && run.take_in == work_item.take_in && run.stage_id == work_item.stage_id &&
         newest_run?(run) &&
         not Cancel.dispatch_run_cancelled?(run) && reads_note?(run, entry),
       do: entry
  end

  defp reads_note?(run, entry) do
    case {sessions(run), session_settings(run)} do
      {[_ | _] = sessions, {:ok, settings}} ->
        answered =
          [first_answer(run) | sessions]
          |> Enum.filter(&(&1 && &1.forager_session))
          |> List.last()

        not match?(%{response: %{"next" => "end"}}, answered) and list_run?(run, settings) and
          kept?(entry, settings) and at_level([entry], run) != []

      _not_claimed ->
        list_run?(run)
    end
  end

  # resolve_escalation/5 acts on the work item's open escalation: accept it as it is, run
  # another round with the person's note, move the work item back to an earlier stage or
  # to the escalated stage's first entry (`back_target/5`), or switch it to another track
  # of the gate that recorded its track (`{:switch, track}`, `switch_tracks/1`). A close is
  # the work item's (`close_escalation/2`). A work item that is offered a switch
  # (`switch_tracks/1` is not empty) is offered no accept: it is refused with `:invalid`.
  # A switch to a track that skips a stage the work item already entered in its take in is
  # refused with `{:track_skips_entered, track_name, stage_name}`.
  # An accept that would take the stage to its gate returns `{:error, :invalid}` too while
  # a required output of the stage is missing (`accept_needs/4`), and one that would start
  # an entry that only runs after another in one run (`accept_joins?/3`). An accept also
  # accepts, as the person, every open finding the stage owns
  # (`Apiary.Findings.accept_open/3`) and the findings that the card listed of the later
  # stage that returned the work item (`returned` of `start` in `opts`,
  # `returned_findings/3`), in the same transaction, before the gate reads them.
  # `criteria` in `opts` is the ids of the acceptance criteria the note changes
  # (`note_criteria/5`), which the escalation keeps. Another round of a paused escalation,
  # one that a fault in Qory raised (`Apiary.Stages.StopCause.paused_stage?/2`), keeps no
  # note and no criteria, whatever the request sends (`paused_round/4`).
  # `{:beside, row_id}` is another round of the stopped process beside the stage that the
  # page showed (`beside_stopped/1`), with no note: the stage stays as it is. It is refused
  # with `:not_escalated` once that process is stopped no more, or its cause is gone.
  @doc false
  @spec resolve_escalation(Scope.t(), WorkItem.t(), resolution, String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def resolve_escalation(%Scope{} = scope, %WorkItem{} = work_item, resolution, note, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, work_item, _run} <-
               escalation_resolved(scope, work_item, resolution, note, opts),
             do: after_person({:ok, work_item}, :escalated)
      end)
    end)
  end

  # The body of `resolve_escalation/5`, in its transaction: `{:ok, work_item, run}`, with
  # the run that the resolution queued, nil for none.
  defp escalation_resolved(scope, work_item, {:beside, row_id}, _note, opts) do
    with {:ok, work_item, version, stage} <- hold(scope, work_item, opts, :beside) do
      case beside_stopped(work_item) do
        %{entry: entry, row: %{id: ^row_id} = row} ->
          beside_again(scope, work_item, {version, stage}, entry, row)

        _another_or_none ->
          {:error, :not_escalated}
      end
    end
  end

  defp escalation_resolved(scope, work_item, resolution, note, opts) do
    act = if resolution == :another_round, do: :again, else: :act

    with {:ok, note} <- note(note),
         {:ok, work_item, version, stage} <- hold(scope, work_item, opts, act),
         %Escalation{} = escalation <- escalation!(work_item, version, stage),
         {note, opts} = paused_round(escalation, resolution, note, opts),
         # Kept for an accept that approves the stage too: its note stays open for the rest
         # of the take in (`open?/3`), so the runs of the next stages read the ticks.
         {:ok, criteria} <- note_criteria(work_item, note, opts, version, stage["id"]),
         escalation = %{escalation | criteria: criteria},
         :ok <- shown_start(work_item, stage, escalation, resolution, opts),
         :ok <- resolution_checks(work_item, version, stage, resolution),
         :ok <- accept_findings(scope, work_item, stage, resolution, opts),
         {:ok, work_item, run} <-
           resolve(scope, work_item, version, stage, escalation, resolution, note),
         {:ok, _entry} <-
           audit(
             scope,
             work_item,
             "escalation_#{resolution_name(resolution)}",
             %{"stage_id" => stage["id"], "cause" => Atom.to_string(escalation.cause)}
             |> Map.merge(switched(resolution))
             |> Map.merge(Keyword.get(opts, :trail, %{}))
           ) do
      {:ok, work_item, run}
    end
  end

  # Run another round of `row`, a stopped process beside the stage (`beside_stopped/1`): the
  # stage keeps its place. A question on the stage that a run of that process asked is
  # answered with it (`list_question/2`); any other question of the stage waits on.
  defp beside_again(scope, work_item, {version, stage}, entry, row) do
    escalation = open_escalation(work_item)
    question = list_question(work_item, escalation)

    {work_item, run} =
      if question &&
           match?(%{"id" => id} when id == row.process_id, asked_entry(work_item, question)) do
        {:ok, work_item, run} =
          resolve(scope, work_item, version, stage, escalation, :another_round, nil)

        {work_item, run}
      else
        {work_item, nil}
      end

    opts = [cause: {:member, nil}, by: scope]

    run =
      if Repo.reload!(row).stage_state == :escalated,
        do: row_again!(work_item, row, {version, stage}, entry, opts),
        else: run

    with {:ok, _entry} <-
           audit(scope, work_item, "escalation_another_round", %{"stage_id" => row.stage_id}),
         do: {:ok, work_item, run}
  end

  defp asked_entry(work_item, %{entries: entries}), do: list_run_entry(work_item, entries)

  @doc false
  # paused_work_items/1 is the ids of the work items of `ids` whose page has the pause line,
  # for a list that shows many work items: those whose stage paused (`paused_stages/1`),
  # but where the page shows a stopped process beside the stage (`stopped_beside/1`), that
  # stop decides.
  @spec paused_work_items([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def paused_work_items([]), do: MapSet.new()

  def paused_work_items(ids) do
    for {id, %{paused: stopped?}} <- stopped_beside(ids), reduce: paused_stages(ids) do
      paused -> if stopped?, do: MapSet.put(paused, id), else: MapSet.delete(paused, id)
    end
  end

  @doc false
  # stopped_beside/1 is, by the work item's id, the stopped process beside the stage that
  # the page of each work item of `ids` shows (`beside_stopped/1`): the id of its `row`, and
  # whether a fault in Qory stopped it (`paused`). The work items with a stopped row are
  # read in one query.
  #
  # shortcut: `beside_stopped/1` then reads each of those alone, so the reads grow with the
  # number of work items with a stopped process beside their stage; batch it when a workspace
  # has more than a few.
  @spec stopped_beside([Ecto.UUID.t()]) ::
          %{Ecto.UUID.t() => %{row: Ecto.UUID.t(), paused: boolean}}
  def stopped_beside(ids) do
    beside =
      Repo.all(
        from w in WorkItem,
          join: p in WorkItemProcess,
          on: p.work_item_id == w.id and p.id != w.taken_in_work_item_process_id,
          where: w.id in ^ids and is_nil(p.ended_at) and p.stage_state == :escalated,
          distinct: true
      )

    for work_item <- at_row(beside), shown = beside_stopped(work_item), into: %{} do
      {work_item.id, %{row: shown.row.id, paused: qory_stopped?(at_row(work_item, shown.row))}}
    end
  end

  @doc false
  # works_beside/1 is, by the work item's id, the run that works in place of a stop: for
  # each live work item of `ids` whose stage is escalated, or whose page shows a stopped
  # process beside it (`beside_stopped/1`), the run of a process beside the stage that runs,
  # else the newest that waits. The page, the lists and the counts then ask no decision on
  # the stop. No act is refused for it: this is only what a person is shown.
  #
  # Only a run that goes on without a person counts (`goes_on?/2`): one that a red base or
  # a conflict holds in the queue may wait for this very decision, and one that waits for
  # another act of a person may wait for long. Of one process its newest run counts, and one
  # that is handed over counts no more once its process stopped or waits: the run only ends
  # then.
  @spec works_beside([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => DispatchRun.t()}
  def works_beside([]), do: %{}

  def works_beside(ids) do
    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id in ^ids and r.state != :ended,
          order_by: [desc: r.take_in, desc: r.attempt]
      )
      |> Enum.group_by(& &1.work_item_id)

    work_items =
      if runs == %{},
        do: [],
        else:
          Repo.all(from w in WorkItem, where: w.id in ^Map.keys(runs) and w.state == :exploring)

    rows =
      if work_items == [],
        do: %{},
        else:
          Repo.all(
            from p in WorkItemProcess,
              join: w in WorkItem,
              on: w.id == p.work_item_id,
              where: w.id in ^Enum.map(work_items, & &1.id) and is_nil(p.ended_at),
              where: p.id != w.taken_in_work_item_process_id
          )
          |> Enum.group_by(& &1.work_item_id)

    for work_item <- at_row(work_items),
        beside = rows[work_item.id] || [],
        Enum.any?([work_item | beside], &(&1.stage_state == :escalated)),
        run = work_beside(work_item, runs[work_item.id], beside),
        work_item.stage_state == :escalated or beside_stopped(work_item) != nil,
        into: %{},
        do: {work_item.id, run}
  end

  # The run of `runs`, the work item's, the newest first, that works for a process beside
  # the stage, whose live rows are `rows` (`works_beside/1`); nil for none.
  defp work_beside(work_item, runs, rows) do
    process = fn run ->
      row = Enum.find(rows, &(&1.id == run.work_item_process_id))
      if row, do: row.process_id, else: run.list_entry_id
    end

    newest = runs |> Enum.map(&{process.(&1), &1}) |> Enum.uniq_by(&elem(&1, 0))
    states = Map.new(rows, &{&1.process_id, &1.stage_state})

    works =
      for {id, run} when is_binary(id) <- newest,
          if(run.state == :handed_over,
            do: Map.get(states, id, :running) == :running,
            else: goes_on?(run, work_item)
          ),
          do: run

    Enum.find(works, List.first(works), &(&1.state == :handed_over))
  end

  # Whether the run, claimed or in the queue, starts without an act of a person: no red
  # base or conflict holds it, it waits for no variables, no member has its work item in
  # their program, no model key needs a person before the end of its time limit
  # (`Apiary.Runs.Waiting.needs_key?/1`), and a pool that is ready, that can take it and that
  # is heard from serves it (`Apiary.WorkItems.Standing.run_holds/3`).
  defp goes_on?(%DispatchRun{state: :waiting} = run, work_item) do
    is_nil(run.waits_for_variables) and not WorkItem.with_member?(work_item) and
      not queue_held?(run) and not Apiary.Runs.Waiting.needs_key?(run) and
      Standing.run_holds(Repo.get!(Workspace, run.workspace_id), [run], DateTime.utc_now()) ==
        %{}
  end

  defp goes_on?(%DispatchRun{}, _work_item), do: true

  @doc false
  # paused_stages/1 is the ids of the work items of `ids` whose stage is escalated and
  # whose open escalation paused it (`stage_paused?/1`), read in one query and those of
  # `Apiary.Stages.StopCause.paused_stages/1`.
  @spec paused_stages([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def paused_stages(ids) do
    rows =
      Repo.all(
        from e in Escalation,
          join: w in WorkItem,
          on: w.id == e.work_item_id,
          join: p in WorkItemProcess,
          on: p.id == w.taken_in_work_item_process_id and p.stage_state == :escalated,
          join: d in DispatchRun,
          on: d.id == e.run_id,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: e.work_item_id in ^ids and is_nil(e.resolved_at),
          where: is_nil(e.work_item_process_id) or e.work_item_process_id == p.id,
          where: e.cause in [:run_stopped, :check_failed],
          select: {e, d, r}
      )

    paused =
      StopCause.paused_stages(
        for {escalation, run, registered} <- rows, do: {escalation, registered, run}
      )

    for {escalation, run, _registered} <- rows,
        MapSet.member?(paused, run.id),
        into: MapSet.new(),
        do: escalation.work_item_id
  end

  @doc false
  # paused?/1 is whether the work item is paused (`pause/1`).
  @spec paused?(WorkItem.t()) :: boolean
  def paused?(%WorkItem{} = work_item), do: pause(work_item) != nil

  # pause/1 is the row that a fault in Qory paused the work item at, `{:row, id}`: nil as
  # the id for the taken-in row, whose stage it stopped, first; else the row of a process
  # beside the stage (`beside_paused/1`). Nil for a work item that is not paused.
  defp pause(work_item) do
    taken_in =
      if side?(work_item), do: at_row(Repo.get!(WorkItem, work_item.id)), else: work_item

    if stage_paused?(taken_in),
      do: {:row, nil},
      else: with(%WorkItemProcess{id: id} <- beside_paused(taken_in), do: {:row, id})
  end

  defp stage_paused?(%WorkItem{stage_state: :escalated} = work_item) do
    escalation = open_escalation(work_item)
    escalation != nil and paused_escalation?(escalation)
  end

  defp stage_paused?(%WorkItem{}), do: false

  # The row of the stopped process beside the stage that the page shows
  # (`beside_stopped/1`), where a fault in Qory stopped it; nil for none.
  defp beside_paused(work_item) do
    with %{row: row} <- beside_stopped(work_item),
         true <- qory_stopped?(at_row(work_item, row)) do
      row
    else
      _none -> nil
    end
  end

  # not_paused/2 is `:ok` where a member's act on `work_item`, at the row whose place it
  # carries, may go on, else `{:error, :paused}`. While the work item is paused only
  # another round of a stop may: of the process beside the stage that the page shows
  # (`act` `:beside`, `escalation_resolved/5`), and of the paused row itself (`:again`).
  defp not_paused(_work_item, :beside), do: :ok

  defp not_paused(work_item, act) do
    case pause(work_item) do
      nil ->
        :ok

      {:row, row} when act == :again ->
        if process_row(work_item) == row, do: :ok, else: {:error, :paused}

      {:row, _row} ->
        {:error, :paused}
    end
  end

  # The note and `opts` that another round of `escalation` keeps: none of either for a
  # paused escalation (`paused_escalation?/1`), where the round carries no note.
  defp paused_round(escalation, :another_round, note, opts) do
    if paused_escalation?(escalation),
      do: {nil, Keyword.delete(opts, :criteria)},
      else: {note, opts}
  end

  defp paused_round(_escalation, _resolution, note, opts), do: {note, opts}

  # Whether `escalation` paused its stage: a fault in Qory, not in the work item
  # (`Apiary.Stages.StopCause.paused_stage?/2`). Another round of it carries no note and
  # counts the round once (`Runner.step/4` with `facts.paused`).
  defp paused_escalation?(%Escalation{run_id: id} = escalation) when is_binary(id),
    do: StopCause.paused_stage?(escalation, Repo.get(DispatchRun, id))

  defp paused_escalation?(_escalation), do: false

  # The stage's open findings, and those of `returned_findings/3` that the person was shown.
  defp accept_findings(scope, work_item, stage, :accept, opts) do
    :ok = Findings.accept_open(work_item, stage["id"], scope.user.id)
    Findings.accept_listed(work_item, opts[:start][:returned] || [], scope.user.id)
  end

  defp accept_findings(_scope, _work_item, _stage, _resolution, _opts), do: :ok

  # An accept starts and accepts only what the person was shown: `start` is the
  # version, the entry and the run that `accept_starts/1` gave for the card or the spend
  # dialog (`ApiaryWeb.WorkItemLive.Workflow`), and the findings that the card listed
  # (`returned_findings/3`). Read again now, under the work item's lock, in the act's
  # version; where any of them differs, also the version after another became current,
  # nothing changes and the page reads the stage again. An act whose person was shown no
  # read (version nil) is not checked, and neither is one whose read now finds no accept,
  # which the checks after it refuse.
  defp shown_start(%WorkItem{} = work_item, stage, escalation, :accept, opts) do
    with {:ok, %{version: shown_version} = shown} when is_binary(shown_version) <-
           Keyword.fetch(opts, :start),
         %{version: version} = now when is_binary(version) <- accept_starts(work_item),
         returned = for(%{id: id} <- returned_findings(work_item, stage, escalation), do: id),
         now = now |> Map.take([:version, :entry, :run]) |> Map.put(:returned, returned),
         true <- now != Map.take(shown, [:version, :entry, :run, :returned]) do
      {:error, :stage_changed}
    else
      _same -> :ok
    end
  end

  defp shown_start(_work_item, _stage, _escalation, _resolution, _opts), do: :ok

  # returned_findings/3 is the findings that sent the work item back to the escalated
  # `stage`, which the card of `escalation` lists and an accept of it accepts. The newest
  # return from another stage names that stage, where the work item has not left `stage`
  # since (`left_since?/3`): the findings are the open blocking ones that the runs of all
  # its returns to `stage` in the take in wrote, as one that an earlier return raised still
  # stops it. Those answered as fixed are not listed: the later stage checks them. A return
  # by the `then` of another process has no findings and is passed over. A
  # member's Move back is no return. [] for none; for a paused stage, whose card
  # lists none (`paused_escalation?/1`); and for a question of a run of a process that
  # starts besides at take in, which offers no accept.
  defp returned_findings(
         %WorkItem{stage_state: :escalated} = work_item,
         %{"id" => stage_id} = stage,
         %Escalation{points: points} = escalation
       ) do
    with false <- Points.side_workflow?(points || []),
         false <- paused_escalation?(escalation),
         [{%{stage_id: from}, at} | _] = returned <-
           work_item
           |> returned_runs(stage)
           |> Enum.reject(fn {run, _at} ->
             run.stage_id == stage_id or process_run_of?(run)
           end),
         false <- left_since?(work_item, stage, at) do
      run_ids =
        for {%{stage_id: ^from} = run, _at} <- returned, id <- continued_ids(run), do: id

      Findings.open_of_runs(work_item, from, run_ids)
    else
      _none -> []
    end
  end

  defp returned_findings(_work_item, _stage, _escalation), do: []

  # sent_back/1 is why the work item's stage runs again after a later stage, or the `then`
  # of another process with a `go_back` point (`then_move!/5`), returned the
  # work item to it, for the page of a stage that runs: the returns that the stage's round
  # answers, those since the round before it ended (`round_ended_at/3`). Each run of the
  # stage counts for them, a retry and a later entry of its sequence too. `from` is the ids
  # of the stages that returned the work item, the newest return first; `reasons` each
  # finding and point of them, `%{severity, text}`; and `attempt` the newest returning
  # run's. nil for none.
  #
  # The findings are those of `returned_findings/3`, and those that the stage answered as
  # fixed since the return too: they are why the stage runs, not what is left. A returning
  # run with none of them has the points of its verdict, with no severity.
  @doc false
  @spec sent_back(WorkItem.t()) ::
          %{from: [String.t(), ...], reasons: [map], attempt: pos_integer} | nil
  def sent_back(%WorkItem{stage_id: stage_id} = work_item) when is_binary(stage_id) do
    stage = %{"id" => stage_id}

    returned =
      for {run, at} <- returned_runs(work_item, stage),
          from = process_stage_id(run),
          from != stage_id,
          do: %{run: run, at: at, stage_id: from, ids: continued_ids(run)}

    with [_ | _] <- returned,
         ended_at = round_ended_at(work_item, stage, List.last(returned).at),
         [_ | _] = answers <-
           Enum.filter(returned, &(is_nil(ended_at) or DateTime.after?(&1.at, ended_at))) do
      newest = Enum.uniq_by(answers, & &1.stage_id)

      findings =
        Enum.flat_map(newest, fn %{stage_id: from, at: at} ->
          ids = for %{stage_id: ^from, ids: ids} <- returned, id <- ids, do: id
          Findings.open_of_runs(work_item, from, ids, at)
        end)

      points =
        for %{run: run, ids: ids} <- answers,
            not Enum.any?(findings, fn finding -> Enum.any?(finding.runs, &(&1 in ids)) end),
            reason <- verdict_reasons(run),
            uniq: true,
            do: reason

      %{
        from: Enum.map(newest, & &1.stage_id),
        reasons: finding_reasons(findings) ++ points,
        attempt: answers |> Enum.map(& &1.run.attempt) |> Enum.max()
      }
    else
      _none -> nil
    end
  end

  def sent_back(%WorkItem{}), do: nil

  # run_sent_back/1 is the stage that the registered run `run` returned its work item to,
  # by its name, and what the run found (`Apiary.Findings.of_run/1`), whatever became of it
  # since, with the points of its verdict where no finding of it blocks:
  # `%{stage, reasons}`, as `sent_back/1` has the reasons. nil for a run that returned it to
  # no other stage, also where a member moved it back.
  @doc false
  @spec run_sent_back(Run.t()) :: %{stage: String.t(), reasons: [map]} | nil
  def run_sent_back(%Run{id: id, dispatch_run_id: dispatch_run_id})
      when is_binary(dispatch_run_id) do
    row =
      Repo.one(
        from d in DispatchRun,
          join: v in Processes.Version,
          on: v.id == d.process_version_id,
          where: d.id == ^dispatch_run_id and not is_nil(d.returned_to),
          select: {d, v}
      )

    with {run, version} <- row,
         true <- run.returned_to != process_stage_id(run),
         %{"name" => name} <- Processes.stage(version, run.returned_to) do
      findings = Findings.of_run(id)
      blocking? = Enum.any?(findings, &(&1.severity == "blocking"))
      points = if blocking?, do: [], else: verdict_reasons(run)
      %{stage: name, reasons: finding_reasons(findings) ++ points}
    else
      _none -> nil
    end
  end

  def run_sent_back(%Run{}), do: nil

  # When the round of `stage` before the one that runs ended, after `since`, nil for none:
  # its gate was approved, or a person asked for changes there, ran another round there on a
  # comment from outside (`Apiary.Facts.Comments.last_round/3`), moved the work item out of
  # the stage or into it, or resolved its escalation. Another round of a stage that stopped
  # is the same round, tried again.
  defp round_ended_at(work_item, %{"id" => stage_id}, since) do
    %WorkItem{id: id, take_in: take_in} = work_item

    decided =
      Repo.one(
        from d in GateDecision,
          where: d.work_item_id == ^id and d.take_in == ^take_in and d.inserted_at > ^since,
          where:
            (d.stage_id == ^stage_id and d.kind in [:approve, :request_changes]) or
              (d.kind == :move and not d.automatic and
                 (d.stage_id == ^stage_id or d.to_stage_id == ^stage_id)),
          select: max(d.inserted_at)
      )

    resolved =
      Repo.all(
        from e in Escalation,
          where: e.work_item_id == ^id and e.stage_id == ^stage_id and e.resolved_at > ^since,
          where: not is_nil(e.resolved_by_id),
          order_by: [desc: e.resolved_at]
      )
      |> Enum.find(&(not Points.side_workflow?(&1.points || []) and not tried_again?(&1)))

    commented = Comments.last_round(work_item, stage_id, since)

    [decided, commented, resolved && resolved.resolved_at]
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  defp tried_again?(%Escalation{resolution: :another_round, cause: :run_stopped}), do: true

  defp tried_again?(%Escalation{resolution: :another_round, cause: :check_failed} = escalation),
    do: paused_escalation?(escalation)

  defp tried_again?(%Escalation{}), do: false

  defp finding_reasons(findings) do
    for {finding, text} <- Enum.zip(findings, Findings.texts(findings)),
        do: %{severity: finding.severity, text: text}
  end

  # The points of the newest verdict of the run of the queue `run`, of a run whose `then`
  # returned the work item the verdict that did (`then_verdict/2`); [] for none, and where
  # the store cannot read the verdict.
  defp verdict_reasons(run) do
    returned = if process_run_of?(run), do: then_verdict(run, verdict_versions([run.id]))

    verdict =
      if returned,
        do: session_verdict_at(run, returned.number, false),
        else: newest_verdict(run)

    case verdict do
      {:verdict, _kind, [_ | _] = points} ->
        for %{"text" => text} when is_binary(text) and text != "" <- points,
            do: %{severity: nil, text: Findings.sentence(text)}

      _none ->
        []
    end
  end

  # An accept passes the stage, so it is refused while the stage owns an open blocking
  # finding. One that passes a gate `none` is the approval, recorded with the member
  # (`approve_none!/4`).
  defp resolve(scope, work_item, version, stage, escalation, resolution, note)
       when resolution in [:accept, :another_round] do
    with :ok <- if(resolution == :accept, do: Findings.gate(work_item, stage), else: :ok) do
      paused = resolution == :another_round and paused_escalation?(escalation)

      question =
        if resolution == :another_round, do: list_question(work_item, escalation)

      :ok = resolve!(escalation, resolution, scope, note)
      :ok = accepted_comments!(work_item, escalation, resolution)
      event = {resolution, escalation.cause}
      by = if resolution == :accept, do: scope && scope.user && scope.user.id

      {work_item, run} =
        if question,
          do: go_on(work_item, version, stage, Map.put(question, :by, scope)),
          else: apply_event(work_item, version, stage, event, nil, %{paused: paused}, by)

      if resolution == :accept, do: :ok = process_then!(work_item, :passed, nil)
      {:ok, work_item, run}
    end
  end

  # A switch: the track is recorded as a move's decision out of `stage`, to the stage after
  # the gate that recorded the work item's track, for the escalation it resolves, so
  # `track/1` reads it as it reads an approval's and the departure lists `stage`'s outputs
  # as inputs (`inputs/1`). Then that stage is entered as a stage that no person moved the
  # work item into (`forced` false): the runner passes over each stage that does not run
  # on the new track and starts the first that does.
  defp resolve(scope, work_item, version, stage, escalation, {:switch, track}, note)
       when is_binary(track) do
    with {:ok, _gate, next} <- switch_target(work_item, version, stage, track),
         :ok <- resolve!(escalation, :switch, scope, note),
         {:ok, _decision} <-
           decide(scope, work_item, version, stage, :move, [], nil, nil,
             track: track,
             to_stage_id: next["id"],
             escalation_id: escalation.id
           ) do
      {work_item, run} = enter_locked(work_item, version, next, false)
      {:ok, work_item, run}
    end
  end

  defp resolve(scope, work_item, version, stage, escalation, {:move_back, stage_id}, note) do
    with {:ok, target} <- back_target(work_item, version, stage, escalation, stage_id),
         {:ok, _decision} <-
           decide(scope, work_item, version, stage, :move, [], nil, nil,
             to_stage_id: target["id"],
             escalation_id: escalation.id
           ) do
      :ok = resolve!(escalation, :move_back, scope, note)
      {work_item, run} = enter_locked(work_item, version, target, true)
      {:ok, work_item, run}
    end
  end

  defp resolve(_scope, _work_item, _version, _stage, _escalation, _resolution, _note),
    do: {:error, :invalid}

  # The question of runs of processes that start besides at take in that Run another
  # round answers now, before `escalation`, the open one, is resolved: `entries`, the ids
  # of the processes it is about. Nil for a question of the stage, also one that points
  # of such runs joined: the stage's step answers it. A question of a process other than
  # the taken-in one, and the questions a session of its run left open, are on its row,
  # and its stage answers them.
  defp list_question(%WorkItem{} = work_item, _escalation)
       when is_binary(work_item.process_row_id) and
              work_item.process_row_id != work_item.taken_in_work_item_process_id,
       do: nil

  defp list_question(work_item, escalation) do
    points = if escalation, do: escalation.points, else: []
    marked = for %{"side_workflow" => id} <- points, is_binary(id), do: id

    if work_item.stage_state == :escalated and Points.side_workflow?(points) do
      %{
        entries: Enum.uniq(marked),
        chain:
          for(
            %{"chain" => %{} = started_by, "side_workflow" => id} = point <- points,
            not is_map_key(point, "move"),
            do: {id, started_by}
          ),
        moves:
          for(
            %{"chain" => %{"run" => run_id}, "side_workflow" => id, "move" => stage_id} <-
              points,
            %WorkItemProcess{} = row <- [live_row(work_item, id)],
            %DispatchRun{} = run <- [Repo.get_by(DispatchRun, run_id: run_id)],
            do: %{row: row, stage_id: stage_id, run: run}
          )
      }
    end
  end

  # The work goes on once a person answered a question of a run of a process that starts
  # besides at take in. The answer to the chain question of a move (`then_start/7`) makes
  # the move, its count again from 0, in place of the stage's resume where it moves the
  # row that asked.
  defp go_on(work_item, version, stage, %{moves: [_ | _] = moves} = question) do
    for %{row: row, stage_id: stage_id, run: run} <- moves do
      :ok = chained!(row, 0)
      nil = then_move!(work_item, row, version, stage_id, run)
    end

    if Enum.any?(moves, &(&1.row.id == work_item.process_row_id)) do
      cause = chain_go_on(work_item, question)
      :ok = chain_runs!(work_item, question, cause)
      moved = at_row(Repo.get!(WorkItem, work_item.id), work_item.process_row_id)
      {moved, row_run(moved)}
    else
      go_on(work_item, version, stage, %{question | moves: []})
    end
  end

  # The work goes on once a person answered a question of a run of a process that starts
  # besides at take in (`list_question/2`): the stage starts the entry it is at, its place
  # in a loop kept; else, at the end of its sequence, the work item is at its gate again,
  # and a run of a process the question is about starts (`list_again!/5`). A stage with no
  # workflow has no entry to start: it checks its inputs and its gate as after a wait, and
  # that run starts only at its gate.
  defp go_on(work_item, version, stage, %{entries: entries} = question) do
    position = position(work_item, stage)
    cause = chain_go_on(work_item, question)
    opts = [cause: cause, by: question[:by]]

    cond do
      Runner.people?(stage) ->
        {work_item, run} = apply_event(work_item, version, stage, :resume)

        if work_item.stage_id == stage["id"] and work_item.stage_state == :at_gate,
          do: {work_item, list_again!(work_item, version, stage, entries, opts)},
          else: {work_item, run}

      Runner.at_end?(stage, position) ->
        work_item = place!(work_item, version, stage, :at_gate, position)
        {work_item, list_again!(work_item, version, stage, entries, opts)}

      true ->
        resumed = apply_event(work_item, version, stage, :resume)
        :ok = chain_runs!(work_item, question, cause)
        resumed
    end
  end

  # The runs of the processes that the answer to a chain question started
  # (`chain_go_on/2`), where the stage resumes and queues no other run for them: each
  # gets a run of its own, or joins one of its process (`queue_fact_run/3`).
  defp chain_runs!(work_item, %{chain: [_ | _] = chain}, cause) do
    for {id, _started_by} <- chain, do: queue_fact_run(work_item, id, cause: cause)
    :ok
  end

  defp chain_runs!(_work_item, _question, _cause), do: :ok

  # queue_fact_run/3 starts a run of the process `entry_id` that starts besides at take
  # in, in force, at the stage of the work item, which an open fact belongs to; for a
  # process with no workflow, for that process, whose run merges the base alone
  # (`list_run_entry/2`). With `named:`, the id of a change request that a member chose,
  # the run may write to it (`Apiary.Dispatches.WritableChanges`, which checks it at
  # the run's claim): no other caller gives one, and nothing that an adapter or a person
  # outside the organisation wrote decides it. Its entry is `named_entry/2`'s. Inside the
  # run, the change request's open records are the run's facts (`Apiary.Facts.Reader`), a
  # red base of its collection holds the run (`Apiary.Facts.Base`), and no result of the
  # run moves the work item. The run runs in the target `target:`, the place of the event
  # that started it, where given and not nil; else in the target of the change request
  # `named:` (`change_request_target/2`); else in the work item's first target
  # (`first_target/1`). Inside the caller's transaction. Refused:
  #
  #   * `:not_live`, `:not_placed` - the work item ended, or is in no stage;
  #   * `:run_active` - a run of it has not ended, or its stage still acts on one's end;
  #     for a process of a `qory.process/v2` file, a run of the start of that process in
  #     that target has not ended, and the start joins it (`process_live_run/3`): the run
  #     reads it at its next session, or its end starts a run for it
  #     (`Apiary.Facts.Starter`). A run of another process, or in another target, waits
  #     for no run: runs that write one place go one after another
  #     (`Apiary.Dispatches.WritePlace.take/1`);
  #   * `:waits_for_person` - it waits for a person's answer (`waits_for_person?/1`);
  #   * `:row_active` - of a `qory.process/v2` file, the process's row is past its start:
  #     the start joins that row (`not_running/2`). A row that stopped goes on
  #     instead, with another round (`row_again!/5`), for a start that came, by `since:`,
  #     after its last run read the starts (`new_since/3`), until the process's rounds are
  #     used up: then only a person starts it. A run with `named:` needs a row whose run
  #     died or was refused at its start (`named_again?/2`);
  #   * `:no_entry` - no such process in force can run (`list_run_entry/2`).
  @doc false
  @spec queue_fact_run(WorkItem.t(), String.t(),
          named: Ecto.UUID.t(),
          cause: cause,
          target: Ecto.UUID.t() | nil,
          since: DateTime.t()
        ) ::
          {:ok, DispatchRun.t()}
          | {:error,
             :not_live | :not_placed | :run_active | :row_active | :waits_for_person | :no_entry}
  def queue_fact_run(%WorkItem{id: id}, entry_id, opts \\ []) when is_binary(entry_id) do
    in_transaction!()
    work_item = lock!(id)

    with :ok <- live(work_item),
         {:ok, version, stage} <- placed(work_item) do
      v2? = Processes.start_entries(version) != nil
      target_id = fact_target(work_item, opts)
      opts = Keyword.put(opts, :target, target_id)

      cond do
        v2? and process_live_run(work_item, entry_id, target_id) != nil ->
          {:error, :run_active}

        v2? and not_running([%{"start" => true, "id" => entry_id}], work_item) == [] ->
          with %{} = entry <- list_run_entry(work_item, [entry_id]),
               %WorkItemProcess{} = row <- new_since(work_item, entry, opts[:since]),
               nil <- list_question(work_item, open_escalation(work_item)),
               true <- opts[:named] == nil or named_again?(work_item, row),
               %DispatchRun{} = run <-
                 row_again!(work_item, row, {version, stage}, entry, opts) do
            {:ok, run}
          else
            _holds -> {:error, :row_active}
          end

        list_question(work_item, open_escalation(work_item)) ->
          {:error, :waits_for_person}

        ids = fact_entries(work_item, entry_id) ->
          case list_run!(work_item, version, stage, ids, opts) do
            nil -> {:error, :no_entry}
            run -> {:ok, run}
          end

        true ->
          {:error, :no_entry}
      end
    else
      :not_placed -> {:error, :not_placed}
      {:error, :not_live} = refused -> refused
    end
  end

  # The stopped row of the process `entry` (`stopped_row/2`) that a start of `since` lets go
  # on: one after its newest run was queued and after the newest session of its runs began,
  # which read the older ones, while its rounds are not used up (`rounds_used?/3`). So a
  # process that fails again and again starts no run without end. Nil for none.
  defp new_since(_work_item, _entry, nil), do: nil

  defp new_since(work_item, %{"id" => entry_id} = entry, since) do
    with %WorkItemProcess{id: id} = row <- stopped_row(work_item, entry_id),
         {queued, began} =
           Repo.one(
             from r in DispatchRun,
               left_join: s in Session,
               on: s.dispatch_run_id == r.id,
               where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
               where: r.work_item_process_id == ^id or r.list_entry_id == ^entry_id,
               select: {max(r.queued_at), max(s.inserted_at)}
           ),
         false <- Enum.any?([queued, began], &(&1 && not DateTime.after?(since, &1))),
         false <- rounds_used?(work_item, entry, row) do
      row
    else
      _none -> nil
    end
  end

  # Whether the process `entry`, stopped at `row`, used up its `round_limit` since a person's
  # newest act (`acted_at/1`): by the stops of the row, a run that ended before its session
  # reported among them, or by the round count of the answer order (`Order.count/2`), which
  # asks a person on the stage at the limit.
  defp rounds_used?(work_item, %{"id" => entry_id, "round_limit" => limit}, row) do
    since = acted_at(work_item)

    stops =
      from(e in Escalation, where: e.work_item_process_id == ^row.id, select: e.inserted_at)
      |> Repo.all()
      |> Enum.count(&started_after?(&1, since))

    stops >= limit or Order.count(round_sessions(work_item, nil), entry_id) >= limit
  end

  # The target that a run of `queue_fact_run/3` runs in, by its `opts` (`queue_fact_run/3`).
  defp fact_target(work_item, opts) do
    cond do
      opts[:target] -> opts[:target]
      opts[:named] -> change_request_target(work_item, opts[:named])
      true -> first_target(work_item)
    end
  end

  # The work item's first target (`WorkItemTarget.run_targets/1`), where a run that no
  # event and no change request started runs.
  defp first_target(work_item), do: hd(WorkItemTarget.run_targets(work_item))

  # change_request_target/2 is the id of the target that a run started by the change
  # request `change_request_id` runs in: the target of its live collection that the work
  # item's workspace has (`Apiary.Adapters.Collection.target/1`), else the work item's
  # first target.
  @doc false
  @spec change_request_target(WorkItem.t(), Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def change_request_target(%WorkItem{} = work_item, change_request_id) do
    collection =
      Repo.one(
        from c in Apiary.ChangeRequests.ChangeRequest,
          join: s in Apiary.Adapters.Collection,
          on:
            s.organisation_id == c.organisation_id and s.adapter_id == c.adapter_id and
              s.external_ref == c.collection and is_nil(s.ended_at),
          where: c.id == ^change_request_id and s.workspace_id == ^work_item.workspace_id,
          select: s
      )

    case collection && Apiary.Adapters.Collection.target(collection) do
      nil ->
        first_target(work_item)

      target ->
        Apiary.Runs.Target.id_of(work_item.organisation_id, work_item.workspace_id, target)
    end
  end

  # process_live_run/3 is the run of the start of the process `entry_id`, of a
  # `qory.process/v2` file, on the work item, in the target `target_id`, that has not
  # ended and that no member cancelled (`process_run?/1`): a start of that process in that
  # target joins it. Nil for none.
  @doc false
  @spec process_live_run(WorkItem.t(), String.t(), Ecto.UUID.t() | nil) ::
          DispatchRun.t() | nil
  def process_live_run(%WorkItem{id: id, take_in: take_in}, entry_id, target_id) do
    from(r in DispatchRun,
      where: r.work_item_id == ^id and r.take_in == ^take_in,
      where: r.list_entry_id == ^entry_id and is_nil(r.work_item_process_id),
      where: r.state != :ended,
      where: ^in_target(target_id),
      order_by: [desc: r.attempt]
    )
    |> Repo.all()
    |> Enum.find(&(not Cancel.dispatch_run_cancelled?(&1)))
  end

  # named_entry/2 is the id of the process that a run naming the change request
  # `change_request_id` is queued for (`queue_fact_run/3`, `named:`), which its documents'
  # `workflow` runs: of the change request's open records that no session handled
  # (`Apiary.Facts.Reader.named/2`), the first process in force, in the file's order,
  # that has a workflow and one of them; else the process that starts on `feedback: new`;
  # nil for none.
  @doc false
  @spec named_entry(WorkItem.t(), Ecto.UUID.t()) :: String.t() | nil
  def named_entry(%WorkItem{} = work_item, change_request_id) do
    open =
      for %{handled_on: nil, entry_id: id} <-
            Apiary.Facts.Reader.named(work_item, change_request_id),
          is_binary(id),
          do: id

    entries =
      for %{"workflow" => name} = e when is_binary(name) <- ranked_entries(work_item), do: e

    entry =
      Enum.find(entries, &(&1["id"] in open)) ||
        Enum.find(entries, &(&1["when"] == %{"feedback" => "new"}))

    entry && entry["id"]
  end

  # fact_run_entry/2 is the id of the entry that a run of `queue_fact_run/2` for the entry
  # `entry_id` has as its `list_entry_id`; nil where it starts none.
  @doc false
  @spec fact_run_entry(WorkItem.t(), String.t()) :: String.t() | nil
  def fact_run_entry(work_item, entry_id) do
    with ids when ids != nil <- fact_entries(work_item, entry_id),
         %{"id" => id} <- list_run_entry(work_item, ids),
         do: id,
         else: (_none -> nil)
  end

  # The process `entry_id` as `list_run!/4` takes it: `[entry_id]` for one with a
  # workflow, `{:merge, entry}` for one with none; nil for a process not in force.
  defp fact_entries(work_item, entry_id) do
    case work_item
         |> ranked_entries()
         |> not_running(work_item)
         |> Enum.find(&(&1["id"] == entry_id)) do
      nil -> nil
      %{"workflow" => name} when is_binary(name) -> [entry_id]
      %{"start" => _start} = entry -> {:merge, entry}
      _merge_alone -> []
    end
  end

  # A run of a process that starts besides at take in, queued at the stage of the work
  # item: of the first of `ids` in force with a workflow; of a process with no workflow,
  # with the workflow of the process that starts on a conflict (`list_run_entry/2`); nil
  # where there is none. `named` is the change request that a member named for the run.
  defp list_run!(work_item, version, stage, ids, opts) do
    if entry = list_run_entry(work_item, ids),
      do: queue_entry!(work_item, version, stage["id"], entry, opts)
  end

  # `list_run!/5` where the process may have a live row that stopped (`stopped_row/2`):
  # that row goes on (`row_again!/5`), as it holds each new start of its process
  # (`not_running/2`).
  defp list_again!(work_item, version, stage, ids, opts) do
    entry = list_run_entry(work_item, ids)

    case entry && stopped_row(work_item, entry["id"]) do
      nil -> list_run!(work_item, version, stage, ids, opts)
      row -> row_again!(work_item, row, {version, stage}, entry, opts)
    end
  end

  # The live row of the process `process_id`, one that starts besides at take in, where it
  # stopped, in a stage that the file still has, and that a new start lets go on
  # (`queue_fact_run/3`); nil for none. Its open escalation asks only for another round: its
  # run stopped or gave no result, or its verdict was `escalate`. A row that waits for a
  # person is not one: at its gate, with open questions, with a point that asks for an
  # answer, or at the limit of its rounds, its returns or the starts in a row.
  defp stopped_row(work_item, process_id) do
    with %WorkItemProcess{} = row <- escalated_row(work_item, process_id),
         side = at_row(work_item, row),
         {:ok, version, stage} = placed(side),
         %Escalation{cause: cause, points: points}
         when cause in [:run_stopped, :check_failed, :escalate] <-
           escalation_now(side, version, stage),
         false <- Enum.any?(points, &(&1["action"] == "answer" or is_map_key(&1, "chain"))) do
      row
    else
      _none -> nil
    end
  end

  defp escalated_row(work_item, process_id) do
    with %WorkItemProcess{stage_state: :escalated} = row <- live_row(work_item, process_id),
         side = at_row(work_item, row),
         true <- side?(side),
         {:ok, _version, _stage} <- placed(side) do
      row
    else
      _none -> nil
    end
  end

  # beside_stopped/1 is the process that starts besides at take in that the work item page
  # shows in place of the work item's stage, `%{entry:, row:}`: the first, in the order of
  # the file, whose row stopped and whose cause is still open; nil for none, and while a run
  # of the stage works (`rests?/1`). The stage keeps its place, its gate or its question:
  # the page alone shows the stop (`beside_escalation/3`), and Run another round of it runs
  # the process again (`resolve_escalation/5`, `{:beside, row_id}`).
  #
  # The cause, of a process that an event starts, is a record of that event still open on
  # the work item and not handled (`Apiary.Facts.Reader`), which the adapter clears once the
  # checks pass or the conflict is gone. Failed checks that start no run now are none
  # (`checks_held?/1`): the stage's question comes first. Any other start has no such end.
  @doc false
  @spec beside_stopped(WorkItem.t()) :: %{entry: map, row: WorkItemProcess.t()} | nil
  def beside_stopped(%WorkItem{state: :exploring} = work_item) do
    if not side?(work_item) and stopped_beside?(work_item) and rests?(work_item) do
      facts = for %{handled_on: nil} = fact <- Apiary.Facts.Reader.open(work_item), do: fact
      {checks, others} = Enum.split_with(facts, &(&1.kind == "change.checks_failed"))
      facts = if checks != [] and checks_held?(work_item), do: others, else: facts
      open = Enum.map(facts, & &1.entry_id)

      work_item
      |> ranked_entries()
      |> Enum.find_value(fn %{"id" => id} = entry ->
        with true <- not event_start?(entry) or id in open,
             %WorkItemProcess{} = row <- escalated_row(work_item, id),
             %{} = entry <- list_run_entry(work_item, [id]) do
          %{entry: entry, row: row}
        else
          _none -> nil
        end
      end)
    end
  end

  def beside_stopped(%WorkItem{}), do: nil

  # beside_escalation/3 is the stop of `row`, a row of `beside_stopped/1`, as `status/2` has
  # the open escalation of a stage, with the row's id as `beside`. `paused` is whether a
  # fault in Qory stopped it (`qory_stopped?/1`): then it has no points.
  @doc false
  @spec beside_escalation(WorkItem.t(), WorkItemProcess.t(), Scope.t() | nil) :: map
  def beside_escalation(%WorkItem{} = work_item, %WorkItemProcess{} = row, scope) do
    side = at_row(work_item, row)
    shown = %{beside: row.id, side_workflow: true, side_reads_note: false}

    if qory_stopped?(side) do
      Map.merge(shown, %{cause: :run_stopped, points: [], paused: true})
    else
      {:ok, version, stage} = placed(side)
      artifacts = Artifacts.list(work_item)

      side
      |> escalation_now(version, stage)
      |> escalation_map(side, version, stage, [], artifacts, scope)
      |> Map.merge(shown)
    end
  end

  defp event_start?(entry), do: match?(%{"when" => %{"event" => _kind}}, entry)

  # Whether no run of the stage works: the stage waits, or each run of it waits in the queue
  # for the process that starts on a conflict (`WritePlace.conflict_held?/2`).
  defp rests?(%WorkItem{stage_state: :running} = work_item) do
    runs =
      for %{work_item_process_id: nil, list_entry_id: nil} = run <- active_runs(work_item),
          do: run

    runs != [] and Enum.all?(runs, &(&1.state == :waiting and WritePlace.conflict_held?(&1)))
  end

  defp rests?(%WorkItem{}), do: true

  # Whether a live row beside the taken-in one is escalated: the usual work item has none,
  # and nothing more is read.
  defp stopped_beside?(%WorkItem{id: id}) do
    Repo.exists?(
      from p in WorkItemProcess,
        where: p.work_item_id == ^id and is_nil(p.ended_at) and p.stage_state == :escalated
    )
  end

  # Whether a fault in Qory stopped the row that `side` carries
  # (`Apiary.Stages.StopCause.paused_beside?/2`). Another stop has a fix that a person makes.
  defp qory_stopped?(side) do
    case open_escalation(side) do
      %Escalation{run_id: id} = escalation when is_binary(id) ->
        StopCause.paused_beside?(escalation, Repo.get(DispatchRun, id))

      _none ->
        false
    end
  end

  # row_again!/5: another round of `row`, a live row of the process `entry` that stopped
  # (`stopped_row/2`), in the target of the row, as Run another round on the row runs it: a
  # person's button, with the person's scope as `by:`, and a new event of the process's start
  # both call it: only a person's resolves the row's escalation as another round, which
  # starts the round count again (`acted_at/1`); an event's closes it. Where that round
  # runs the process from its start, its run is one of the start, queued at the stage
  # `stage` of the work item's taken-in process, as the first was: it runs the process only
  # while something is left for it, and steps the row (`process_step/5`, `start_ended!/2`).
  # The run queued; nil for none.
  defp row_again!(work_item, row, {version, stage}, entry, opts) do
    %{side: side, version: at, stage: row_stage, event: event} = round = row_round(work_item, row)
    by = opts[:by]
    resolution = if by, do: :another_round, else: :close
    if round.escalation, do: :ok = resolve!(round.escalation, resolution, by, nil)

    if start_again?(row, round) do
      target_id = opts[:target] || row_target(side)
      if by && not event_start?(entry), do: :ok = person_starts!(work_item, entry, by)
      _side = place!(side, at, row_stage, round.outcome.state, round.outcome.position)
      run = queue_entry!(work_item, version, stage["id"], entry, [{:target, target_id} | opts])

      {1, _rows} =
        Repo.update_all(from(p in WorkItemProcess, where: p.id == ^row.id),
          set: [start_run_id: run.id]
        )

      run
    else
      {_side, run} = apply_event(side, at, row_stage, event, nil, round.more)
      run
    end
  end

  # Whether a start that names a change request lets `row`, which stopped, go on: its run
  # died or was refused. A row whose run escalated waits for a person's answer, whose run
  # takes the start.
  defp named_again?(work_item, row) do
    round = row_round(work_item, row)
    start_again?(row, round) and match?(%Escalation{cause: :run_stopped}, round.escalation)
  end

  # Whether another round of `row` queues a run of its process's start.
  defp start_again?(row, round), do: from_start?(round) and not queued_run?(row)

  # A member's start of the process `entry`, which its run reads: the session that stopped
  # closed the start that queued it (`MemberStart.session_ended/4`), and no event opens one.
  defp person_starts!(work_item, entry, scope) do
    case MemberStart.open(work_item, entry["id"], scope.user.id, DateTime.utc_now()) do
      :ok -> :ok
      {:error, :already_started} -> :ok
    end
  end

  # Whether a run of the row was ever queued: such a row holds each start of its process
  # (`not_running/2`), so its next run is one of the row too.
  defp queued_run?(%WorkItemProcess{id: id}),
    do: Repo.exists?(from r in DispatchRun, where: r.work_item_process_id == ^id)

  # What another round of `row` (`row_again!/5`) steps, with nothing written: the work item
  # at the row (`side`), the row's version and stage, the event, the open escalation it
  # resolves, the facts of the event (`more`) and the step's outcome.
  defp row_round(work_item, row) do
    side = at_row(work_item, row)
    {:ok, version, stage} = placed(side)
    {event, escalation} = next_event(side)
    more = %{paused: escalation != nil and paused_escalation?(escalation)}
    outcome = step(side, stage, event, side |> facts(version, stage) |> Map.merge(more))

    %{
      side: side,
      version: version,
      stage: stage,
      event: event,
      escalation: escalation,
      more: more,
      outcome: outcome
    }
  end

  # Whether the round `round` (`row_round/2`) runs the row's process from its start.
  defp from_start?(%{version: version, stage: %{"id" => id} = stage, outcome: outcome}) do
    match?([%{"id" => ^id} | _rest], process_stages(version, stage)) and
      Enum.any?(outcome.actions, fn
        {:queue, spec} -> {spec.entry, spec.loop_entry} == Place.start(stage)
        _action -> false
      end)
  end

  # start_ended!/2: the end of `run`, a run of a process's start, that left the process's row
  # as it was: running, with no run that steps it. A run that died in its session, as on a
  # lost machine, or before it stops the row, as the end of a stage's run stops the stage; a
  # run that died before the process had a row makes one, whatever started it: an event, a
  # note or a member. A note that the run did not read stays unread, for the row's next run.
  # A run that a member named a change request for makes none, as the row does not keep
  # that change request. With the end as the answer to the run's first request, nothing was
  # left to do, and the row ends, so that a new start makes a new one. So does the row of a
  # start that no event made, once a member cancelled its run: the cancel closes that start,
  # and makes no row.
  # A newer run of the start goes on for the row.
  defp start_ended!(work_item, %DispatchRun{list_entry_id: id, work_item_process_id: nil} = run)
       when is_binary(id) do
    with false <- run.end_cause in @ignored_ends or run.held_by_base,
         # Its end is read again once its outcome is stored.
         false <- run.end_cause == :run_ended and is_nil(run.result_outcome),
         true <- run.take_in == work_item.take_in,
         false <- Enum.any?(active_runs(work_item), &start_run_of?(&1, id)),
         answer = first_answer(run),
         %WorkItemProcess{stage_state: :running} = row <- started_row(work_item, run, answer),
         false <- queued_run?(row),
         side = at_row(work_item, row),
         {:ok, version, stage} <- placed(side) do
      entry =
        Enum.find(newest_entries(Repo.get!(Workspace, work_item.workspace_id)), &(&1["id"] == id))

      cond do
        answer && answer.response["next"] == "end" ->
          end_row!(side, version, stage)

        not event_start?(entry) and Cancel.dispatch_run_cancelled?(run) ->
          end_row!(side, version, stage)

        true ->
          result = {:stopped, stopped_points(run, side)}
          apply_event(side, version, stage, {:run, result}, run.id)
      end

      :ok
    else
      _none -> :ok
    end
  end

  defp start_ended!(_work_item, _run), do: :ok

  defp start_run_of?(run, id),
    do: run.list_entry_id == id and is_nil(run.work_item_process_id)

  defp started_row(work_item, %{list_entry_id: id} = run, answer) do
    with nil <- answer,
         nil <- run.named_change_request_id,
         nil <- live_row(work_item, id),
         true <- stopped?(run),
         %{} = entry <- list_run_entry(work_item, [id]),
         true <- event_start?(entry) or not Cancel.dispatch_run_cancelled?(run),
         do: :ok = process_started!(work_item, entry, start_run_id: run.id)

    live_row(work_item, id)
  end

  # row_goes_on!/2: a live row that `run`, a run of a process's start, was to run again
  # (`row_again!/5`) goes on with `next`, the run queued in its place.
  @doc false
  @spec row_goes_on!(DispatchRun.t(), DispatchRun.t()) :: :ok
  def row_goes_on!(%DispatchRun{id: id}, %DispatchRun{id: next_id}) do
    Repo.update_all(
      from(p in WorkItemProcess, where: p.start_run_id == ^id and is_nil(p.ended_at)),
      set: [start_run_id: next_id]
    )

    :ok
  end

  # A run of the process `entry`, queued at the stage
  # `stage_id`, nil for a start run (`start_run/3`), with the change request `named:` that
  # a member named for it, what started its process, `cause:` (`t:cause/0`), and the
  # target it runs in, `target:`, none for either where left out: then it runs in the
  # work item's first target.
  defp queue_entry!(work_item, version, stage_id, entry, opts \\ []) do
    {trigger, started_by} = opts[:cause] || {nil, nil}

    stage =
      Map.merge(entry_fields(version, entry), %{
        stage_id: stage_id,
        round: max(work_item.stage_round || 1, 1),
        list_entry_id: entry["id"],
        named_change_request_id: opts[:named],
        trigger: trigger,
        started_by: started_by
      })

    stage =
      if Keyword.has_key?(opts, :target),
        do: Map.put(stage, :target_id, opts[:target]),
        else: stage

    {:ok, run} =
      Dispatches.queue_stage(work_item.id, work_item.take_in, %{rounds_left: 0, stage: stage})

    run
  end

  # What a run of the process `entry` has of `version`, at its queue (`queue_entry!/5`) and
  # when it moves to that version (`renew_process_run/2`).
  defp entry_fields(version, entry) do
    %{
      process_version_id: version.id,
      workflow: entry["workflow"],
      machine_type: MachineTypes.run_key(entry["machine"], version.document["machine"])
    }
  end

  # A process with no workflow runs as itself, with the workflow of the entry for a
  # conflict with the base, so that qory takes its documents: its run merges the base and
  # runs no session of it.
  defp list_run_entry(work_item, {:merge, entry}),
    do: merge_entry(entry, list_run_entry(work_item, []))

  defp list_run_entry(work_item, ids) do
    entries =
      for %{"workflow" => name} = e when is_binary(name) <- ranked_entries(work_item), do: e

    if ids == [],
      do: Enum.find(entries, &(&1["when"] == %{"event" => "change.conflicted"})),
      else: Enum.find(entries, &(&1["id"] in ids))
  end

  # `entry`, a process with no workflow, with the workflow of `conflict`, the entry for a
  # conflict with the base; nil where there is none.
  defp merge_entry(_entry, nil), do: nil
  defp merge_entry(entry, %{"workflow" => name}), do: Map.put(entry, "workflow", name)

  # close_escalation/2 resolves the open escalation of `work_item`, which the caller holds
  # under its lock in its transaction, as a close by the person, with no note, and records
  # `escalation_close` as `resolve_escalation/5` records its acts: for
  # `Apiary.WorkItems.Moves.close/2`, which then closes the work item. A work item in a
  # stage that its process no longer has resolves its open escalation all the same. A work
  # item that is not escalated is left as it is.
  @doc false
  @spec close_escalation(Scope.t(), WorkItem.t()) :: :ok
  def close_escalation(%Scope{} = scope, %WorkItem{stage_state: :escalated} = work_item) do
    by_member(fn ->
      escalation =
        case place(work_item) do
          {:ok, version, stage} -> escalation!(work_item, version, stage)
          _removed_or_not_placed -> open_escalation(work_item)
        end

      case escalation do
        %Escalation{} = escalation ->
          :ok = resolve!(escalation, :close, scope, nil)

          {:ok, _entry} =
            audit(scope, work_item, "escalation_close", %{
              "stage_id" => escalation.stage_id,
              "cause" => Atom.to_string(escalation.cause)
            })

          :ok

        _not_escalated ->
          :ok
      end
    end)
  end

  def close_escalation(_scope, _work_item), do: :ok

  defp resolution_name({:move_back, _stage_id}), do: "move_back"
  defp resolution_name({:switch, _track}), do: "switch"
  defp resolution_name(resolution) when is_atom(resolution), do: Atom.to_string(resolution)

  defp switched({:switch, track}), do: %{"track" => track}
  defp switched(_resolution), do: %{}

  # The checks of `resolve_escalation/5` once it read the escalation and the note, which
  # the reads of its acts share (`escalation_checks/4`): a question of a run of a process
  # that starts besides at take in has no answer but another round; a work item offered a
  # switch has no accept, and an accept needs every required output and an entry that a new
  # run can start at.
  defp resolution_checks(work_item, version, stage, resolution) do
    with :ok <- list_answer(work_item, resolution),
         :ok <- switch_only(work_item, version, stage, resolution),
         do: accept_outputs(work_item, version, stage, resolution)
  end

  # The checks of `resolve_escalation/5` before it writes, as the read of its act makes
  # them, with nothing stored: the open escalation (`escalation_now/3`), then
  # `resolution_checks/4`. A read has no note, so no note's criteria to check.
  defp escalation_checks(work_item, version, stage, resolution) do
    with %Escalation{} = escalation <- escalation_now(work_item, version, stage),
         :ok <- resolution_checks(work_item, version, stage, resolution),
         do: {:ok, escalation}
  end

  defp list_answer(_work_item, :another_round), do: :ok

  defp list_answer(%WorkItem{stage_state: :escalated} = work_item, _resolution) do
    case open_escalation(work_item) do
      %Escalation{points: points} ->
        if Points.side_workflow?(points), do: {:error, :invalid}, else: :ok

      nil ->
        :ok
    end
  end

  defp list_answer(_work_item, _resolution), do: :ok

  # A work item that is offered a switch has no accept.
  defp switch_only(work_item, version, stage, :accept) do
    if switch_offers(work_item, version, stage), do: {:error, :invalid}, else: :ok
  end

  defp switch_only(_work_item, _version, _stage, _resolution), do: :ok

  # An accept that takes the stage to its gate passes it as it is, so it needs every
  # required output, as an approval does (`accept_needs/4`). One that starts an entry needs
  # an entry that a new run can start at (`accept_joins?/3`).
  defp accept_outputs(work_item, version, stage, :accept) do
    facts = facts(work_item, version, stage)

    if accept_needs(work_item, stage, facts, facts.failed_checks) == [] and
         not accept_joins?(work_item, stage, facts),
       do: :ok,
       else: {:error, :invalid}
  end

  defp accept_outputs(_work_item, _version, _stage, _resolution), do: :ok

  # The gate that recorded the work item's track, and the stage that a switch enters, the
  # stage after that gate, for `track`: `{:error, {:track_skips_entered, track_name,
  # stage_name}}` for a track that skips a stage the work item already entered in its take
  # in (`skipping/4`), `{:error, {:track_not_offered, track, gate_name}}` for a track the gate
  # does not offer, `{:error, {:already_on, track_name}}` for the one the work item is on,
  # `{:error, :invalid}` where the gate offers no switch.
  defp switch_target(work_item, version, stage, track) do
    case switch_gate(work_item, version, stage) do
      {gate, others, skipping} ->
        cond do
          Map.has_key?(skipping, track) ->
            {:error, {:track_skips_entered, track_name(version, track), skipping[track]}}

          Enum.any?(others, &(&1.id == track)) ->
            {:ok, gate, next_stage(version, gate)}

          track(work_item) == track ->
            {:error, {:already_on, track_name(version, track)}}

          true ->
            {:error, {:track_not_offered, track, gate["name"]}}
        end

      nil ->
        {:error, :invalid}
    end
  end

  # `{gate, tracks}`: the gate that recorded the work item's track (`switch_gate/3`) and the
  # other tracks it offers that skip no stage the work item already entered in its take in;
  # nil where it offers none.
  defp switch_offers(work_item, version, stage) do
    with {gate, others, skipping} <- switch_gate(work_item, version, stage),
         [_ | _] = allowed <- Enum.reject(others, &Map.has_key?(skipping, &1.id)) do
      {gate, allowed}
    else
      _none -> nil
    end
  end

  # `{gate, tracks, skipping}`: the gate that recorded the work item's current track
  # (`track/1`), the other tracks it offers, and those of them that skip a stage the work
  # item already entered in its take in (`skipping/4`), where the gate offers tracks, the
  # work item is not on the gate's first track, and the gate is before `stage`; nil
  # otherwise. The gate is the stage of the newest decision with a track whose gate offers
  # the current track, not `stage`, whose gate may offer none: a switch is a move out of the
  # stage it resolves in, so its decision is not at a gate that offers tracks, and the gate
  # is the one before it.
  defp switch_gate(work_item, version, stage) do
    ids = Enum.map(process_stages(version, stage), & &1["id"])

    with [%{track: current} | _older] = decisions <- track_decisions(work_item),
         {gate, [%{id: first} | _] = offered} <- recording_gate(decisions, current, version),
         true <- current != first,
         gate_at when is_integer(gate_at) <- Enum.find_index(ids, &(&1 == gate["id"])),
         stage_at when is_integer(stage_at) <- Enum.find_index(ids, &(&1 == stage["id"])),
         true <- gate_at < stage_at,
         [_ | _] = others <- Enum.reject(offered, &(&1.id == current)) do
      {gate, others, skipping(work_item, version, gate, Enum.map(others, & &1.id))}
    else
      _none -> nil
    end
  end

  # The newest of `decisions` made at a stage whose gate offers `current`, with that gate's
  # tracks; nil for none. The gate is read from the process version the decision was made
  # under, as another version may be current since; `version`, the work item's, stands for a
  # decision that kept none. A switch is left
  # out: it is made out of the stage it resolves in, which may have a gate that offers the
  # same tracks, and records no gate's offer.
  defp recording_gate(decisions, current, version) do
    decisions
    |> Enum.filter(&is_nil(&1.escalation_id))
    |> Enum.find_value(fn %{stage_id: stage_id, process_version_id: version_id} ->
      recorded = recorded_version(version_id, version)

      with %{} = gate <- Processes.run_stage(recorded, stage_id),
           [_ | _] = offered <- gate_tracks(recorded, gate),
           true <- Enum.any?(offered, &(&1.id == current)) do
        {gate, offered}
      else
        _none -> nil
      end
    end)
  end

  defp recorded_version(nil, version), do: version
  defp recorded_version(id, %{id: id} = version), do: version
  defp recorded_version(id, version), do: Repo.get(Processes.Version, id) || version

  # move/4 moves the work item to the stage `stage_id` of its version, forward past a
  # stage or back, with the person's note, and starts that stage. A move forward records the
  # track that an approval at the gate it passes would record with none chosen
  # (`moved_track/4`), on the move's gate decision, so `track/1` reads it as it reads an
  # approval's. A move resolves an open escalation of the stage as `:move_back` with no
  # note: the move's decision keeps the note, so the next run reads it once (`notes/1`),
  # with `criteria` in `opts`, the ids of the acceptance criteria it changes
  # (`note_criteria/5`).
  @doc false
  @spec move(Scope.t(), WorkItem.t(), String.t(), String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def move(%Scope{} = scope, %WorkItem{} = work_item, stage_id, note, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, note} <- note(note),
             {:ok, work_item, version, stage} <- hold(scope, work_item, opts, :move),
             held_state = work_item.stage_state,
             target when is_map(target) <-
               Processes.run_stage(version, stage_id) || {:error, :unknown_stage},
             {:ok, track} <- move_checks(work_item, version, stage, target),
             {:ok, criteria} <- note_criteria(work_item, note, opts, version, target["id"]),
             {:ok, _decision} <-
               decide(scope, work_item, version, stage, :move, [], nil, note,
                 track: track,
                 to_stage_id: target["id"],
                 criteria: criteria
               ),
             {:ok, _entry} <-
               audit(scope, work_item, "move", %{
                 "from" => stage["id"],
                 "to" => target["id"],
                 "note" => note
               }) do
          :ok = close_open(work_item, :move_back, scope, nil)
          {work_item, _run} = enter_locked(work_item, version, target, true)
          after_person({:ok, work_item}, held_state)
        end
      end)
    end)
  end

  # The checks of a move into `target` before it writes, which its read shares
  # (`starts_in/4`): the track it records. A question of a run of a process that starts
  # besides at take in refuses every move, as it offers none (`list_answer/2`).
  defp move_checks(work_item, version, stage, target) do
    with :ok <- list_answer(work_item, :move),
         :ok <- back_on_switch(work_item, version, stage, target),
         :ok <- moved_forward(work_item, version, stage, target),
         do: moved_track(work_item, version, stage, target)
  end

  # The track a move records: forward past the gate of `stage`, the track an approval there
  # would record with none chosen (`chosen_track/4`); nil for a move back or to the same
  # stage, which passes no gate.
  defp moved_track(work_item, version, stage, target) do
    if forward?(version, stage, target),
      do: chosen_track(work_item, version, stage, []),
      else: {:ok, nil}
  end

  # An open escalation that is offered a switch leaves the switch and Move back, so every
  # other move, forward or to the same stage, is refused there.
  defp back_on_switch(%WorkItem{stage_state: :escalated} = work_item, version, stage, target) do
    cond do
      back?(version, stage, target) -> :ok
      switch_offers(work_item, version, stage) -> {:error, :invalid}
      true -> :ok
    end
  end

  defp back_on_switch(_work_item, _version, _stage, _target), do: :ok

  # A move forward passes the stage, so it is refused while the stage owns an open blocking
  # finding. It is refused too while a run of the work item holds the gate it would pass
  # (`no_gate_run/1`).
  # A move back is not refused.
  defp moved_forward(work_item, version, stage, target) do
    if forward?(version, stage, target) do
      with :ok <- if(work_item.stage_state == :at_gate, do: no_gate_run(work_item), else: :ok),
           do: Findings.gate(work_item, stage)
    else
      :ok
    end
  end

  # Whether `target` comes after `stage`, and before it, in the process. Neither for a
  # `stage` that the process has no more.
  defp forward?(version, stage, target) do
    at = stage_index(version, stage)
    is_integer(at) and stage_index(version, target) > at
  end

  defp back?(version, stage, target) do
    at = stage_index(version, stage)
    is_integer(at) and stage_index(version, target) < at
  end

  defp stage_index(version, stage),
    do: Enum.find_index(process_stages(version, stage), &(&1["id"] == stage["id"]))

  ## What an act would start

  # starts_in/4 is the run that `act` would queue for the work item, by the runner's rules
  # (`Runner.step/4`) on the facts read now, with nothing written: `{:run, workflow,
  # stage_name}`, with the name of the stage the run is in, nil for the run of a process
  # that starts besides at take in that reads a note of Request changes, or `:none` where
  # `act` queues no run, or the work item is not `:exploring` or not placed. For Approve
  # the stage is the next stage, or a later one where the next passes on; for Run another
  # round, the same stage. A page reads it at a click, to confirm the spend first
  # (`ApiaryWeb.SpendDialog`). It reads no access: the act checks that. `act` is one of:
  #
  #   * `:approve` - the gate approved, at the gate, with the track that the act records
  #     (`chosen_track/4` on the `track` of `opts`): the next stage entered (`approve/4`),
  #     while the stage waits for answers with the `answers` of `opts` that it saves first;
  #   * `:confirm` - the same, by the checks of Confirm (`confirm_checks/5`), for the
  #     proposal of the run `attempt` of `opts` (`Apiary.WorkItems.confirm/4`);
  #   * `:request_changes` - at the gate (`request_changes/5`), with `noted` true: with
  #     no note, Request changes fails and starts nothing;
  #   * `:accept`, `:another_round` - the open escalation resolved so
  #     (`resolve_escalation/5`);
  #   * `{:beside, row_id}` - the stopped process beside the stage run again
  #     (`resolve_escalation/5`);
  #   * `{:move, stage_id}` - that stage of the version entered (`move/5`);
  #   * `{:move_back, stage_id}` - that earlier stage, or the escalated stage at its first
  #     entry, entered by the Move back of the open escalation (`resolve_escalation/5`);
  #   * `{:switch, track}` - the stage after the gate that recorded the work item's
  #     track entered on `track` (`resolve_escalation/5`);
  #   * `:found` - a stage that waits for a workflow, once the harness lists it
  #     (`check_workflows/3`);
  #   * `:next_run` - the next round of the stage (`next_run/2`).
  #
  # `noted` is whether the act comes with a note or a comment that is not blank, which is
  # stored as feedback before the step (`feedback_facts/5`): the note of Request changes,
  # Run another round, a switch or a move, or the comment sent with answers (`:next_run`).
  # At the row of another process (`at_row/2`), it is the run of that row.
  #
  # Each read writes nothing, so it steps on the facts as the act's writes would change
  # them: the stages the act approves (`approving`), the track it records (`track`), its
  # note, and `forced` for a stage a person moves the work item into (`stepped/8`).
  @doc false
  @spec starts_in(WorkItem.t(), term, boolean, [
          {:track, String.t() | nil}
          | {:attempt, pos_integer | nil}
          | {:answers, [%{String.t() => String.t() | nil}] | nil}
        ]) :: {:run, String.t(), String.t() | nil} | :none
  def starts_in(%WorkItem{id: id} = given, act, noted \\ false, opts \\ []) do
    by_member(fn ->
      act =
        if act in [:approve, :confirm],
          do: {act, Keyword.take(opts, [:track, :attempt, :answers])},
          else: act

      act = if noted, do: {:noted, act}, else: act

      with %WorkItem{state: :exploring} = work_item <- at_row(Repo.get(WorkItem, id)),
           work_item = at_row(work_item, process_row(given)),
           {found, version, stage} <- place(work_item),
           true <- found == :ok or match?({:move, _}, act) or match?({:noted, {:move, _}}, act) do
        would_start(work_item, version, stage, act)
      else
        _other -> :none
      end
    end)
  rescue
    # The act itself is refused, with the store's error, when the person confirms it.
    Apiary.Stages.QuestionsUnreadable -> :none
  end

  # at_stage?/2 is whether the work item, read now, is open and in the stage with
  # `stage_id`: a page reads it at a click, so a click on a stage the work item has left
  # confirms no spend.
  @doc false
  @spec at_stage?(WorkItem.t(), String.t() | nil) :: boolean
  def at_stage?(%WorkItem{id: id}, stage_id) when is_binary(stage_id),
    do: match?(%WorkItem{state: :exploring, stage_id: ^stage_id}, at_row(Repo.get(WorkItem, id)))

  def at_stage?(%WorkItem{}, nil), do: false

  # rests_after_gate/1 is the id of the stage that the approval at the gate of the work
  # item's stage, already written, moves it to: the next stage, or the first after it
  # that the runner does not pass at once when it is entered. A stage passes at once when
  # its outcome passes it over (`{:skip_stage, spec}`) or approves its gate `none` and
  # advances (`:approve, :advance`); the approval of such a gate counts for the later
  # stages, as `queued/7` reads it. The last stage where every later one passes at once.
  # It steps each stage on the facts that the advance reads (`advance/3`). Nil for a work
  # item not placed.
  @doc false
  @spec rests_after_gate(WorkItem.t()) :: String.t() | nil
  def rests_after_gate(%WorkItem{} = work_item) do
    case placed(work_item) do
      {:ok, version, stage} ->
        rests_in(work_item, version, next_stage(version, stage), stage, {& &1, []})

      :not_placed ->
        nil
    end
  end

  defp rests_in(_work_item, _version, nil, last, _approved), do: last["id"]

  defp rests_in(work_item, version, stage, _last, {later, approving} = approved) do
    facts = later.(facts(work_item, version, stage, approving: approving))
    %{actions: actions} = Runner.step(stage, nil, :enter, facts)
    next = next_stage(version, stage)

    cond do
      match?([{:skip_stage, _spec} | _rest], actions) ->
        rests_in(work_item, version, next, stage, approved)

      Enum.take(actions, -2) == [:approve, :advance] ->
        approved = {approved(work_item, stage, :none, later), [stage["id"] | approving]}
        rests_in(work_item, version, next, stage, approved)

      true ->
        stage["id"]
    end
  end

  # The approval covers the versions the stage's gate shows (`approve_locked/7`), which
  # each later stage then reads as its inputs of those types: the next stage, and each
  # stage that a stage passing on enters. Each of them reads the track the approval
  # records.
  defp would_start(work_item, version, stage, {:approve, opts}) do
    at =
      if answers = opts[:answers],
        do: gate_on(work_item, version, stage, answers),
        else: {:ok, %{at: work_item}}

    with {:ok, %{at: work_item}} <- at,
         {:ok, track} <- approve_checks(work_item, version, stage, opts),
         do: approved_starts(work_item, version, stage, track),
         else: (_no_run -> :none)
  end

  # Confirm has the checks of `confirm_checks/5`, in the stage of the confirmed run, as
  # `Apiary.WorkItems.confirm/4` passes it (`confirmed_stage_id/2`); none for no run.
  defp would_start(work_item, version, stage, {:confirm, opts}) do
    attempt = Keyword.get(opts, :attempt)
    expect = if is_integer(attempt), do: confirmed_stage_id(work_item, attempt)
    opts = [expect_stage: expect] ++ opts

    with {:ok, track} <- confirm_checks(work_item, version, stage, opts, fn -> :ok end),
         do: approved_starts(work_item, version, stage, track),
         else: (_no_run -> :none)
  end

  # Request changes has a note (`request_changes/5`), which is feedback, for this stage
  # and for the stage that a return enters. With no note it starts nothing.
  defp would_start(work_item, version, stage, {:noted, :request_changes}) do
    read = [noted: {%{kind: :request_changes, stage_id: stage["id"]}, %{feedback_note: true}}]

    with :ok <- at_gate(work_item, stage),
         {:ok, goes} <- note_goes(work_item, version, stage) do
      case goes do
        :stage -> stepped(work_item, version, stage, :request_changes, & &1, & &1, & &1, read)
        {:list, entry} -> {:run, entry["workflow"], nil}
        :run -> :none
      end
    else
      _refused -> :none
    end
  end

  # With a note, Run another round is feedback for the stage's next round.
  defp would_start(work_item, version, stage, {:noted, :another_round}),
    do: resolved_starts(work_item, version, stage, :another_round, &noted/1)

  # With a note, a move, a Move back and a switch are feedback for each stage they enter.
  defp would_start(work_item, version, stage, {:noted, {kind, _id} = act})
       when kind in [:move, :move_back, :switch],
       do: moved_starts(work_item, version, stage, act, noted: {act_note(stage, act), %{}})

  defp would_start(work_item, version, stage, {:noted, :next_run}),
    do: next_run_starts(work_item, version, stage, %{feedback_comment: true})

  defp would_start(work_item, version, stage, {:noted, act}),
    do: would_start(work_item, version, stage, act)

  # An accept accepts the stage's open findings before the step.
  defp would_start(work_item, version, stage, :accept),
    do: resolved_starts(work_item, version, stage, :accept, &findings_accepted/1)

  defp would_start(work_item, version, stage, :another_round),
    do: resolved_starts(work_item, version, stage, :another_round, & &1)

  defp would_start(work_item, _version, stage, {:beside, row_id}) do
    case beside_stopped(work_item) do
      %{row: %{id: ^row_id} = row} -> row_starts(row_round(work_item, row), stage)
      _another_or_none -> :none
    end
  end

  defp would_start(work_item, version, stage, {kind, _id} = act)
       when kind in [:move, :move_back, :switch],
       do: moved_starts(work_item, version, stage, act, [])

  # Once the harness lists the stage's workflows.
  defp would_start(work_item, version, stage, :found) do
    found = &%{&1 | undeclared: []}

    case on_found(work_item, fn -> found.(facts(work_item, version, stage)) end) do
      :resume -> stepped(work_item, version, stage, :resume, found)
      _no_run -> :none
    end
  end

  defp would_start(work_item, version, stage, :next_run),
    do: next_run_starts(work_item, version, stage, %{})

  defp would_start(_work_item, _version, _stage, _act), do: :none

  # What an approval of the gate with `track` starts, once the act's checks passed: it is
  # refused while the stage owns an open blocking finding (`approve_locked/7`).
  defp approved_starts(work_item, version, stage, track) do
    with :ok <- Findings.gate(work_item, stage),
         %{} = next <- next_stage(version, stage) do
      approved = approved(work_item, stage, :person, & &1)
      read = on_track([approving: [stage["id"]]], track)
      stepped(work_item, version, next, :enter, approved, approved, & &1, read)
    else
      _no_run -> :none
    end
  end

  # What Accept as it is and Run another round of the open escalation start, on the facts
  # as `adjust` changes them, once the checks of `resolve_escalation/5` pass
  # (`escalation_checks/4`).
  defp resolved_starts(work_item, version, stage, resolution, adjust)
       when resolution in [:accept, :another_round] do
    case escalation_checks(work_item, version, stage, resolution) do
      {:ok, %Escalation{cause: cause} = escalation} ->
        question =
          if resolution == :another_round, do: list_question(work_item, escalation)

        read =
          if resolution == :accept, do: returned_read(work_item, stage, escalation), else: []

        if question,
          do: goes_on(work_item, version, stage, question, adjust),
          else:
            stepped(
              work_item,
              version,
              stage,
              {resolution, cause},
              adjust,
              & &1,
              & &1,
              read
            )

      _refused ->
        :none
    end
  end

  # Each of `returned_findings/3` with its text (`Apiary.Findings.texts/2`) and the name of
  # its stage.
  defp returned(work_item, version, stage, escalation) do
    findings = returned_findings(work_item, stage, escalation)

    for {finding, text} <- Enum.zip(findings, Findings.texts(findings)) do
      %{
        id: finding.id,
        severity: finding.severity,
        text: text,
        stage: Processes.run_stage(version, finding.stage_id)["name"]
      }
    end
  end

  # What an accept of `escalation` closes at a later stage, as `stepped/8` reads it.
  defp returned_read(work_item, stage, escalation),
    do: [accepted: for(f <- returned_findings(work_item, stage, escalation), do: f.number)]

  # list_question?/1 is whether Run another round, or the answers, of the work item as it
  # is answers a question of a run of a process that starts besides at take in
  # (`list_question/2`).
  @doc false
  @spec list_question?(WorkItem.t()) :: boolean
  def list_question?(%WorkItem{} = work_item) do
    with {:ok, _version, _stage} <- placed(work_item) do
      list_question(work_item, open_escalation(work_item)) != nil
    else
      :not_placed -> false
    end
  end

  # What the answer to a question of a run of a process that starts besides at take in
  # starts (`go_on/4`).
  defp goes_on(work_item, version, stage, %{entries: entries}, adjust) do
    position = position(work_item, stage)

    gate? =
      if Runner.people?(stage) do
        facts = work_item |> facts(version, stage) |> adjust.()
        Runner.step(stage, position, :resume, facts).state == :at_gate
      else
        Runner.at_end?(stage, position)
      end

    entry = if gate?, do: list_run_entry(work_item, entries)
    row = entry && stopped_row(work_item, entry["id"])

    cond do
      row -> row_starts(row_round(work_item, row), stage)
      entry -> {:run, entry["workflow"], stage["name"]}
      gate? -> :none
      true -> stepped(work_item, version, stage, :resume, adjust)
    end
  end

  # The run that another round of a row starts (`row_again!/5`).
  defp row_starts(%{outcome: %{actions: actions}}, stage) do
    Enum.find_value(actions, :none, fn
      {:queue, %{workflow: workflow}} -> {:run, workflow, stage["name"]}
      _action -> nil
    end)
  end

  # What a move, the Move back of the open escalation and a switch start, with `read`
  # (`stepped/8`). Each writes a move to the stage it enters, which withdraws decisions
  # (`withdrawn_by/2`). A move forward records the track of `moved_track/4`.
  defp moved_starts(work_item, version, stage, {:move, stage_id}, read)
       when is_binary(stage_id) do
    with %{} = target <- Processes.run_stage(version, stage_id),
         {:ok, track} <- move_checks(work_item, version, stage, target) do
      moved_in(work_item, version, target, read |> on_track(track) |> withdrawn_by(stage_id))
    else
      _no_run -> :none
    end
  end

  # The Move back and a switch resolve the open escalation (`escalation_checks/4`).
  defp moved_starts(work_item, version, stage, {:move_back, stage_id} = act, read)
       when is_binary(stage_id) do
    with {:ok, escalation} <- escalation_checks(work_item, version, stage, act),
         {:ok, target} <- back_target(work_item, version, stage, escalation, stage_id) do
      moved_in(work_item, version, target, withdrawn_by(read, stage_id))
    else
      _refused -> :none
    end
  end

  # A switch enters the stage after the gate that recorded the track, on the new track.
  defp moved_starts(work_item, version, stage, {:switch, track} = act, read)
       when is_binary(track) do
    with {:ok, _escalation} <- escalation_checks(work_item, version, stage, act),
         {:ok, _gate, next} <- switch_target(work_item, version, stage, track) do
      read = read |> on_track(track) |> withdrawn_by(next["id"])
      entered(work_item, version, next, & &1, read)
    else
      _refused -> :none
    end
  end

  defp moved_starts(_work_item, _version, _stage, _act, _read), do: :none

  # A stage a person moves the work item into (`move/5`, `resolve/7`) steps with `forced`
  # (`enter_locked/4`): its condition does not pass it over. A stage it then enters does
  # not.
  defp moved_in(work_item, version, target, read),
    do: stepped(work_item, version, target, :enter, &Map.put(&1, :forced, true), & &1, & &1, read)

  # The note an act stores, as `open?/2` reads it: a move's closes at the stage it goes to,
  # the note of an escalation's Move back or switch at the escalation's stage.
  defp act_note(_stage, {:move, stage_id}), do: %{kind: :move, to_stage_id: stage_id}
  defp act_note(stage, _escalation_act), do: %{kind: :escalation, stage_id: stage["id"]}

  # `read` with the move to `stage_id` that an act writes, which withdraws the decisions
  # at that stage or a later one (`Apiary.Stages.Withdrawals.counted/3`).
  defp withdrawn_by(read, stage_id),
    do: Keyword.update(read, :withdrawn_by, [stage_id], &[stage_id | &1])

  # The moves of `read` (`withdrawn_by/2`) under `version`, as `counted/3` takes them.
  defp moves_of(read, version),
    do: for(stage_id <- Keyword.get(read, :withdrawn_by, []), do: {version.id, stage_id})

  # `read` with the track an act records; as it is for none, as `track/1` then reads the
  # track of an older decision.
  defp on_track(read, nil), do: read
  defp on_track(read, track), do: Keyword.put(read, :track, track)

  # The next round of the stage, as `next_run/2` steps it: answers that resolve an open
  # escalation are feedback, as is a comment sent with them (`comment`, with
  # `feedback_comment`).
  defp next_run_starts(work_item, version, stage, comment) do
    {event, escalation} = next_event(work_item)
    answer = escalation_answer?(event, escalation)

    adjust = fn facts ->
      facts = Map.merge(facts, Map.put(comment, :escalation_answer, answer))
      if answer or comment != %{}, do: noted(facts), else: facts
    end

    case list_question(work_item, escalation) do
      nil -> stepped(work_item, version, stage, event, adjust)
      question -> goes_on(work_item, version, stage, question, adjust)
    end
  end

  # The facts with a note or a comment of the act stored as feedback that no run handled
  # (`feedback_facts/5`), and `extra`.
  defp noted(facts, extra \\ %{}),
    do: facts |> Map.merge(%{feedback: true, feedback_noted: true}) |> Map.merge(extra)

  # The facts once the stage's open findings are accepted.
  defp findings_accepted(facts),
    do:
      Map.merge(facts, %{
        open_blocking: [],
        open_findings: [],
        limit_findings: []
      })

  # The versions that a condition `{input: T, changed: true}` reads (`stored`), with the
  # versions of the stage's outputs that an approval covers, `approved_at`, a list of
  # `{type, stored_at}`, read as the stage's inputs of those types.
  defp stored_as_approved(%{stored: stored} = facts, approved_at) do
    stored =
      Enum.reduce(approved_at, stored, fn {type, at}, stored ->
        if Map.has_key?(stored, type),
          do: Map.update!(stored, type, &(&1 ++ [%{at: at, by: nil}])),
          else: stored
      end)

    %{facts | stored: stored}
  end

  defp stored_as_approved(facts, _approved_at), do: facts

  # The run that entering `stage` queues, on the facts read now as `later` changes them,
  # with `read` (`stepped/8`); none for no stage.
  defp entered(work_item, version, stage, later \\ & &1, read \\ [])
  defp entered(_work_item, _version, nil, _later, _read), do: :none

  defp entered(work_item, version, stage, later, read),
    do: stepped(work_item, version, stage, :enter, later, later, & &1, read)

  # The run that the runner's outcome of `event` queues, on the facts read now as `adjust`
  # changes them: its first `:queue`, or what its `:advance` enters, in the order
  # `apply_outcome/6` applies them. Each stage that an `:advance` enters reads its facts
  # as `later` changes them, and as an `:approve` before it does: the approval's outputs
  # count as approved, then `own` changes them, the change of the version added in this
  # stage, which that approval covers (`approved/5`). `read` has what the act writes
  # before the step:
  #
  #   * `approving` - the stages approved in this read before `stage`, whose notes read
  #     as closed, as the act's approval closes them before the next stage steps
  #     (`open_notes/2`);
  #   * `track` - the track the act records, which the conditions read in place of
  #     `track/1`;
  #   * `noted` - `{note, extra}`, the act's note, stored as feedback (`noted/2`) while
  #     the stage that closes it (`closing_stage/1`) is not in `approving`;
  #   * `withdrawn_by` - the stages that the act's moves go to, each of which withdraws
  #     the approvals and tracks at it or a later stage (`withdrawn_by/2`);
  #   * `accepted` - the numbers of the findings of a later stage that the act accepts
  #     (`returned_findings/3`), which each step reads as closed.
  defp stepped(
         work_item,
         version,
         stage,
         event,
         adjust,
         later \\ & &1,
         own \\ & &1,
         read \\ []
       ) do
    facts =
      work_item
      |> facts(version, stage, Keyword.take(read, [:approving, :track, :withdrawn_by, :accepted]))
      |> noted_open(read)
      |> adjust.()

    %{actions: actions} = step(work_item, stage, event, facts)
    queued(work_item, version, stage, actions, later, own, read)
  end

  defp noted_open(facts, read) do
    with {note, extra} <- Keyword.get(read, :noted),
         false <- closing_stage(note) in Keyword.get(read, :approving, []) do
      noted(facts, extra)
    else
      _closed_or_none -> facts
    end
  end

  # The run that the runner's `actions` for `stage` queue: their first `:queue`, or what
  # their `:advance` or `{:return, _}` enters, in the order `apply_outcome/6` applies them
  # (`stepped/8`), with the name of the stage it runs in: `{:run, workflow, stage_name}`.
  # An `:approve` adds `stage` to `approving` of `read`.
  defp queued(work_item, version, stage, actions, later, own, read) do
    Enum.reduce_while(actions, {:none, later, read}, fn
      {:queue, %{workflow: workflow}}, acc ->
        {:halt, put_elem(acc, 0, {:run, workflow, stage["name"]})}

      :approve, {none, later, read} ->
        approving = [stage["id"] | Keyword.get(read, :approving, [])]

        {:cont,
         {none, approved(work_item, stage, :none, later, own),
          Keyword.put(read, :approving, approving)}}

      :advance, {_none, later, read} = acc ->
        next = next_stage(version, stage)
        {:halt, put_elem(acc, 0, entered(work_item, version, next, later, read))}

      {:return, stage_id}, {_none, later, read} = acc ->
        # The return writes a move (`runner_move!/4`).
        back = Processes.run_stage(version, stage_id)
        read = withdrawn_by(read, stage_id)
        {:halt, put_elem(acc, 0, entered(work_item, version, back, later, read))}

      _other, acc ->
        {:cont, acc}
    end)
    |> elem(0)
  end

  # `later`, then the types of the versions an approval of the stage covers taken out of
  # the missing inputs: with `gate` `:person`, the versions its gate shows
  # (`approve_locked/7`, `gate_versions/3`); with `:none`, its newest outputs
  # (`approve_none!/4`); with each, the stage's versions of the types the process delivers
  # (`delivered_versions/4`). Each later stage reads them as its inputs of those types. Of
  # those types, each whose covered version has a file of more than 0 bytes counts for a later
  # stage's conditions, and the others do not (`counted/5`). Then `own`. `later` holds the
  # approvals of earlier stages: applied first, so the nearest approval wins, as a stage
  # reads its inputs (`read_version/7`).
  defp approved(work_item, stage, gate, later, own \\ & &1) do
    artifacts = Artifacts.list(work_item)

    version = Processes.version_for(work_item)

    shown =
      case gate do
        :person ->
          delivered = delivered_versions(work_item, version, stage, artifacts)
          gate_versions(stage, artifacts, approvals_by_version(work_item)) ++ delivered

        :none ->
          passed_versions(work_item, version, stage, artifacts)
      end

    ids = shown |> highest_each() |> Enum.map(& &1.public_id)
    covered = for a <- artifacts, v <- a.versions, v.public_id in ids, uniq: true, do: a.type

    counting =
      for a <- artifacts, v <- a.versions, v.public_id in ids, counts?(v), uniq: true, do: a.type

    approved_at =
      for a <- artifacts, v <- a.versions, v.public_id in ids, do: {a.type, v.inserted_at}

    fn facts ->
      facts = later.(facts)

      own.(%{
        facts
        | missing_inputs: facts.missing_inputs -- covered,
          counted: Enum.uniq((facts.counted -- covered) ++ counting)
      })
      |> stored_as_approved(approved_at)
    end
  end

  ## Reading

  # status/2 is where the work item stands in its stage, as the work item page draws it;
  # nil for a work item the runner has not placed. `scope` decides whether its person may
  # approve the gate; with none, `approvable?` is false. So it is while the gate's change
  # requests pass it (`AcceptedGate.read/3`); `change_requests` is those that count there,
  # `[]` at any other gate, and `passes` who passes the gate. Each of `outputs` has
  # `names`, the version of each name of its type that the gate shows, which a person's
  # approval records (`gate_names/4`). `missing_outputs` is the required output types
  # whose Exists check fails (`missing_outputs/1`); while it has one, the gate of the
  # stage is not approvable. `accept_needs` is the missing required output types that
  # Accept as it is requires (`accept_needs/4`). `accept_entry` is the entry that an
  # accept of the open escalation starts, where the accept does not take the stage to its
  # gate (`accept_entry/5`), else nil. `accept_joins` is whether no accept is offered, as
  # that entry only runs after another in one run (`accept_joins?/3`). `loop` is whether
  # the work item is in a loop of its stage: `rounds` is that loop's limit, or, past the
  # last loop, the limit of the loop it left, which a later entry's runs do not count by.
  # `escalation` is the open escalation, also while the stage waits for answers, with its
  # `points` (`shown_points/5`), a run's stop with the action of the scope's person in
  # place of its fix (`with_reader_action/5`), and `paused`, true for an escalation that a
  # fault in Qory raised (`Apiary.Stages.StopCause.paused_stage?/2`); `gaps` is why a
  # stage waits for a workflow, else the failed checks that started its round, nil with an
  # escalation. `version_id` is the process version to read the stage in, a run's, where
  # it has the stage; else the workspace's current one. `target` is the target of the run
  # that reads it, nil for none: of a delivered type, it reads only that target's versions
  # (`of_target/3`).
  @doc false
  @spec status(WorkItem.t(), Scope.t() | nil, Ecto.UUID.t() | nil, map | nil) :: map | nil
  def status(%WorkItem{} = work_item, scope \\ nil, version_id \\ nil, target \\ nil) do
    work_item = at_row(Repo.get(WorkItem, work_item.id))

    with %WorkItem{} <- work_item,
         {found, version, stage} <- place(work_item, version_id) do
      artifacts = work_item |> Artifacts.list() |> of_target(version, target)
      escalation = open_escalation(work_item) || placed_escalation(work_item, version, stage)
      # Read once: the shown state, the inputs and the condition inputs that count use them.
      approvals = approvals_by_version(work_item)
      removed = found == :removed and removed?(work_item)

      state =
        if removed, do: :waiting_inputs, else: shown_state(work_item, stage, artifacts, approvals)

      facts = condition_facts(work_item, version, stage, artifacts, false, approvals)
      outputs = outputs(work_item, version, stage, artifacts, facts, approvals)
      missing = missing(outputs)
      acted = acted_stage(work_item, version, stage)
      read = [strict: false, artifacts: artifacts, approvals: approvals, conditions: facts]

      {passes, counted} =
        if state == :at_gate,
          do: AcceptedGate.read(work_item, version, stage),
          else: {:person, []}

      %{
        stage: %{id: stage["id"], name: stage["name"]},
        version: %{id: version.public_id, number: version.number},
        # Only the trial the work item is in has its stage: a member acts in the current
        # version, and in that trial where they may pick it (`pick/2`).
        only_trial: version.status == :trial and is_nil(acted),
        # What it read once, which `held_entries/3` takes: the approvals and the stage's
        # condition facts.
        read: %{approvals: approvals, facts: {stage["id"], facts}},
        round: work_item.stage_round,
        rounds: shown_rounds(stage, entry(work_item, stage)),
        loop: match?(%{loop_entry: at} when is_integer(at), position(work_item, stage)),
        state: state,
        # The work item waits in a stage that the process has no more (`removed?/1`).
        removed: removed,
        gaps: shown_gaps(escalation, work_item, stage, artifacts, facts),
        outputs: outputs,
        missing_outputs: missing,
        accept_needs: accept_needs(work_item, stage, facts, missing),
        accept_entry: accept_entry(work_item, version, stage, escalation, read),
        accept_joins:
          work_item.stage_state == :escalated and Processes.shared_run?(stage) and
            accept_joins?(work_item, stage, facts(work_item, version, stage, read)),
        inputs: inputs(work_item, version, stage, artifacts, facts, approvals),
        escalation:
          escalation_map(escalation, work_item, version, stage, outputs, artifacts, scope),
        waiting_workflow: waiting_workflow(work_item, stage, facts),
        gate: %{
          kind: get_in(stage, ["gate", "kind"]) || "person",
          approvers: Approvers.listed(acted || stage),
          approvable?:
            state == :at_gate and passes == :person and
              Approvers.listed?(scope, acted || stage) and missing == [],
          passes: passes,
          change_requests: AcceptedGate.groups(work_item, counted),
          approvals: approvals(work_item, stage, artifacts),
          # The findings left unfixed (`Apiary.Findings.unfixed/2`).
          unfixed: if(state == :at_gate, do: Findings.unfixed(work_item, [stage["id"]]), else: [])
        }
      }
    else
      _other -> nil
    end
  end

  @doc false
  # Whether a work item in a stage that the process has no more waits there.
  def removed?(%WorkItem{state: state, stage_state: stage_state}),
    do: state == :exploring and stage_state not in [:running, :done]

  # The stage as a person acts in it: a trial's `stage` is the current version's, nil where
  # only the trial has it.
  defp acted_stage(work_item, %{status: :trial}, stage) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)
    Processes.run_stage(Processes.current(workspace), stage["id"])
  end

  defp acted_stage(_work_item, _version, stage), do: stage

  # The round limit of the loop the work item is in, else of the last loop it left.
  defp shown_rounds(stage, entry) do
    last = Runner.last_loop(stage)

    cond do
      rounds = Runner.rounds(stage, entry) -> rounds
      is_integer(last) and is_integer(entry) and entry > last -> Runner.rounds(stage, last)
      true -> nil
    end
  end

  # inputs/1 is, for each input of the work item's stage, the version it reads: a
  # person's change to it that no approval lists yet, else the version the gate of the
  # stage that made it approved; nil for none (`read_version/7`). A name whose newest
  # version is a withdrawal is left out (`Apiary.Artifacts.withdrawn?/1`).
  #
  # After a person moved the work item to an earlier stage, it ends with one entry for each
  # output of each stage the work item left that way (`moved_inputs/5`), marked
  # `from: :move`. After a return (`returned_inputs/4`), it ends with the newest `verdict`
  # and `verification` that each returning run made, marked `from: :return`: one run for
  # each stage a return came from, newest return first. No other entry
  # has `from`, and the entries `status/1` and the stage's checks read are the unmarked ones.
  # A questions file that cannot be read raises `Apiary.Stages.QuestionsUnreadable`
  # (`links_read!/1`), so a run never reads the version before a change as its input.
  # `version_id` and `target` are as `status/4` has them.
  @doc false
  @spec inputs(WorkItem.t(), Ecto.UUID.t() | nil, map | nil) :: [map]
  def inputs(%WorkItem{} = work_item, version_id \\ nil, target \\ nil) do
    work_item = at_row(Repo.get!(WorkItem, work_item.id))

    case place(work_item, version_id) do
      {:ok, version, stage} ->
        artifacts = work_item |> Artifacts.list() |> of_target(version, target) |> links_read!()
        approvals = approvals_by_version(work_item)
        facts = condition_facts(work_item, version, stage, artifacts, false, approvals)
        read = inputs(work_item, version, stage, artifacts, facts, approvals)
        moved = moved_inputs(work_item, version, stage, artifacts, read)
        read ++ moved ++ returned_inputs(work_item, stage, artifacts, read ++ moved)

      _other ->
        []
    end
  end

  # moved_inputs/5 is, for each stage that a person moved the work item out of to an earlier
  # stage in the take in, that is after the work item's stage and whose gate has not passed
  # since (`departures/2`): the newest version of each of its outputs made in it from the
  # time the work item last entered it to the time it left, marked `from: :move` and not
  # required. Newest departure first, outputs in the stage's order. An output whose version
  # `read` has already is left out. No approval lists such a version, unless it has a
  # `decision`: then it is a change.
  #
  # The read of what an act starts (`starts_in/4`) does not count the move the act would
  # write here, as it never reads these entries: only `inputs/1`, the inputs a run fetches,
  # lists them. The runner steps on `facts/4`, whose inputs (`inputs/7`) have none, and an
  # entry here is not required and no condition reads it (`counted/6`, `changed_facts/8`).
  # So that move changes the inputs the run fetches, not the run the act starts.
  defp moved_inputs(work_item, version, stage, artifacts, read) do
    ids = Enum.map(process_stages(version, stage), & &1["id"])

    case departures(work_item, ids) do
      [] -> []
      departures -> moved_inputs(work_item, version, stage, artifacts, read, ids, departures)
    end
  end

  defp moved_inputs(work_item, version, stage, artifacts, read, ids, departures) do
    here = Enum.find_index(ids, &(&1 == stage["id"]))
    approvals = approvals_by_version(work_item)
    read_ids = for %{version: %{id: id}} <- read, do: id

    found =
      for departure <- departures,
          left = Processes.run_stage(version, departure.stage_id),
          Enum.find_index(ids, &(&1 == departure.stage_id)) > here,
          output <- Map.get(left, "outputs", []),
          found =
            newest_made_in(artifacts, output["type"], left["id"], &made_during?(&1, departure)),
          found.public_id not in read_ids,
          do: {output["type"], found}

    times = decision_times(work_item, for({_type, version} <- found, do: version))

    for {type, version} <- found do
      %{
        type: type,
        required: false,
        version: version_map(version, approvals, times),
        from: :move
      }
    end
  end

  # returned_inputs/4 is, for a work item whose stage was entered by a return of a run
  # (`returned!/3`), or by a member's Move back from an escalation of a run, since the
  # work item last left the stage (`returning_runs/2`, `left_since?/3`): for each such
  # run, the newest version of `verdict` and then of
  # `verification` that run made (`run_id`; the sessions of a shared run are one run),
  # or a run it continues after a pause (`continued_ids/1`), marked `from: :return` and not
  # required; a type none of them made has no entry, so a verification of an earlier round
  # never stands in for it. The run of the newest return comes first. Of the runs of one
  # stage (`stage_id` of the run), only the one that returned newest is listed: a second
  # go-back of a stage replaces the first, and the return of another stage stays beside
  # it. No verdict of a `:list` session is listed (`list_spans/1`), but the one on which
  # the `then` of its process sent the work item back with a `go_back` point
  # (`then_verdict/2`): its stage is that process's (`process_stage_id/1`), whose gate ends
  # nothing here.
  # A version in `listed` (the entries already there) or of a newer return is left out.
  # The entries last until the stage's gate passes again or the
  # work item leaves the stage by a move: an approval of the stage, or a person's move out
  # of it, made after the return (`left_since?/3`). A Request changes at the gate, a move
  # that the stage runner writes, and a decision in another stage end nothing.
  # They are not the stage's outputs, so no approval
  # lists them, and they are no person's note (`{feedback: new}` stays false).
  defp returned_inputs(%WorkItem{take_in: take_in} = work_item, stage, artifacts, listed)
       when is_integer(take_in) do
    # `left_since?/3` is true for every return older than one it is true for.
    runs =
      work_item
      |> returning_runs(stage)
      |> Enum.take_while(fn {_run, at} -> not left_since?(work_item, stage, at) end)
      |> Enum.uniq_by(fn {run, _at} -> process_stage_id(run) end)

    listed_ids = for %{version: %{id: id}} <- listed, do: id

    {found, _listed_ids} =
      Enum.flat_map_reduce(runs, listed_ids, fn {run, _at}, listed_ids ->
        run_ids = continued_ids(run)

        found =
          for type <- @returned_types,
              found = returned_version(artifacts, type, run, run_ids),
              found.public_id not in listed_ids,
              do: {type, found}

        {found, listed_ids ++ for({_type, version} <- found, do: version.public_id)}
      end)

    approvals = approvals_by_version(work_item)
    times = decision_times(work_item, for({_type, version} <- found, do: version))

    for {type, version} <- found do
      %{
        type: type,
        required: false,
        version: version_map(version, approvals, times),
        from: :return
      }
    end
  end

  defp returned_inputs(%WorkItem{}, _stage, _artifacts, _listed), do: []

  # The version of `type` that the return of `run` lists: the newest that it, or a run it
  # continues (`run_ids`), made; of a run of another process, its verdict alone.
  defp returned_version(artifacts, type, run, run_ids) do
    cond do
      not process_run_of?(run) ->
        newest_made_in(artifacts, type, run.stage_id, &(&1.run_id in run_ids))

      type == "verdict" ->
        versions =
          for %{type: ^type, name: "main", versions: versions} <- artifacts,
              version <- versions,
              version.run_id == run.id and not Artifacts.cancelled?(version),
              do: {{run.id, version.number}, version}

        then_verdict(run, versions)

      true ->
        nil
    end
  end

  # The verdict on which the `then` of the process of `run` returned the work item, of
  # `versions`, its verdicts by run and number: the newest that `run` stored by then, as a
  # later session of the run may store another. Nil for a run that returned nothing.
  defp then_verdict(%DispatchRun{returned_at: nil}, _versions), do: nil

  defp then_verdict(%DispatchRun{returned_at: at}, versions) do
    versions
    |> Enum.map(&elem(&1, 1))
    |> Enum.reject(&DateTime.after?(&1.inserted_at, at))
    |> Enum.max_by(& &1.number, fn -> nil end)
  end

  # process_stage_id/1 is the stage whose work `run` does: its `stage_id`, but for a run of
  # a process's start, which is queued at the work item's stage (`queue_entry!/5`), the
  # first stage of that process.
  @doc false
  @spec process_stage_id(DispatchRun.t()) :: String.t() | nil
  def process_stage_id(%DispatchRun{list_entry_id: id, process_version_id: version_id} = run)
      when is_binary(id) and is_binary(version_id) do
    (Processes.start_entries(Processes.get_version!(version_id)) || [])
    |> Enum.find_value(run.stage_id, &(&1["id"] == id && &1["stage"]))
  end

  def process_stage_id(%DispatchRun{stage_id: stage_id}), do: stage_id

  # start_run_stages/1 is `process_stage_id/1` of each run of a process's start among the
  # runs of the queue `ids`, by the run's id.
  @doc false
  @spec start_run_stages([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => String.t() | nil}
  def start_run_stages(ids) do
    from(r in DispatchRun, where: r.id in ^ids and not is_nil(r.list_entry_id))
    |> Repo.all()
    |> Map.new(&{&1.id, process_stage_id(&1)})
  end

  # continued_ids/1 is the id of `run` and of each run of its work item that it continues,
  # back to the first: the run its `continues_id` links to, that run's, and so on, at most
  # 256 links, as `Apiary.Runs.Transcript.continued_runs/1` follows them. Only a pause and
  # a verdict that asks for variables set `continues_id`
  # (`Apiary.Dispatches.requeue_for_pause/3`, `requeue_for_variables/2`), and the
  # continuation keeps the earlier run's place, so the stage runner reads them as one run.
  defp continued_ids(%DispatchRun{id: id, continues_id: nil}), do: [id]

  defp continued_ids(%DispatchRun{id: id, continues_id: paused_id, work_item_id: work_item_id}) do
    first =
      from(d in DispatchRun,
        where: d.id == ^paused_id and d.work_item_id == ^work_item_id,
        select: %{id: d.id, continues_id: d.continues_id, depth: type(^1, :integer)}
      )

    next =
      from(d in DispatchRun,
        join: c in "continued",
        on: d.id == c.continues_id,
        where: c.depth < 256 and d.work_item_id == ^work_item_id,
        select: %{id: d.id, continues_id: d.continues_id, depth: c.depth + 1}
      )

    continued =
      from(c in "continued", select: type(c.id, Ecto.UUID))
      |> recursive_ctes(true)
      |> with_cte("continued", as: ^union_all(first, ^next))
      |> Repo.all()

    [id | continued]
  end

  # The runs whose verdict and verification `stage` may list after a return, each with
  # when the work item entered `stage` that way, `{run, at}`, newest first: each run of
  # the work item's take in that returned it to `stage` (`returned_to`), at `returned_at`,
  # but for a return by the `then` of a process whose verdict has no `go_back` point, which
  # has no `returned_entry` and whose feedback the notes hold;
  # and the run of each escalation whose Move back to `stage` a member made in the take
  # in, at the time of the move's decision. A Move back counts no return, as it marks no
  # run.
  defp returning_runs(%WorkItem{id: id, take_in: take_in} = work_item, stage) do
    moved =
      Repo.all(
        from m in GateDecision,
          join: e in Escalation,
          on: e.id == m.escalation_id,
          join: d in DispatchRun,
          on: d.id == e.run_id,
          where: m.work_item_id == ^id and m.take_in == ^take_in and m.kind == :move,
          where: m.to_stage_id == ^stage["id"] and e.resolution == :move_back,
          order_by: [desc: m.inserted_at, desc: m.id],
          select: {d, m.inserted_at}
      )

    # The sort is stable: a Move back made at the time of a return comes first.
    Enum.sort_by(
      moved ++ returned_runs(work_item, stage),
      fn {_run, at} -> at end,
      {:desc, DateTime}
    )
  end

  # The runs of `returning_runs/2` that returned the work item, with no member's Move back.
  defp returned_runs(%WorkItem{id: id, take_in: take_in}, stage) do
    Repo.all(
      from d in DispatchRun,
        where: d.work_item_id == ^id and d.take_in == ^take_in and d.returned_to == ^stage["id"],
        where: not is_nil(d.returned_at) and not is_nil(d.returned_entry),
        order_by: [desc: d.returned_at, desc: d.id],
        select: {d, d.returned_at}
    )
  end

  # Whether the work item's take in has, after `at`, when a return or a Move back entered
  # `stage`, an approval of `stage`, or a move out of it that is not the stage runner's
  # (`runner_move!/4`), as `departures/2` reads moves. A member's Move back from an
  # escalation of `stage` to `stage` (`back_target/5`) is no move out of it: it ends
  # nothing, and from an escalation with no run it lists nothing (`returning_runs/2`
  # joins the escalation's run). An approval
  # ends the findings whether or not it still counts (`Apiary.Stages.Withdrawals`): a later
  # move back does not list them again.
  defp left_since?(%WorkItem{id: id, take_in: take_in}, stage, at) do
    Repo.exists?(
      from d in GateDecision,
        where:
          d.work_item_id == ^id and d.take_in == ^take_in and d.stage_id == ^stage["id"] and
            d.inserted_at > ^at and
            (d.kind == :approve or
               (d.kind == :move and not d.automatic and
                  (is_nil(d.to_stage_id) or d.to_stage_id != ^stage["id"])))
    )
  end

  # departures/2 is the decisions of the work item's take in that moved it out of a stage to
  # an earlier one (`move/5`, the move back of an escalation, a switch), by the stage left,
  # the newest of each, newest first, that nothing has ended: no approval of the stage, by
  # a person or automatic, and no move to a stage after it (`stage_ids` is the stages of the
  # process in order), made after it. A move with no `to_stage_id` counts as a move back and
  # ends nothing. A move of the stage runner (`runner_move!/4`) is none of them: a return
  # lists its findings through `returned_inputs/4`, and a take in starts again. An approval
  # ends a departure whether or not it still counts (`Apiary.Stages.Withdrawals`): the
  # approval resolved the departure for the version it covered, and a later move back that
  # withdraws the approval does not reopen it.
  defp departures(%WorkItem{id: id, take_in: take_in}, stage_ids) when is_integer(take_in) do
    decisions =
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^id and d.take_in == ^take_in and d.kind in [:approve, :move],
          order_by: [desc: d.inserted_at, desc: d.id]
      )

    index = &Enum.find_index(stage_ids, fn id -> id == &1 end)

    decisions
    |> Enum.filter(&(&1.kind == :move and not &1.automatic and moved_back?(&1, index)))
    |> Enum.uniq_by(& &1.stage_id)
    |> Enum.reject(fn departure ->
      Enum.any?(decisions, fn later ->
        DateTime.compare(later.inserted_at, departure.inserted_at) == :gt and
          ((later.kind == :approve and later.stage_id == departure.stage_id) or
             (later.kind == :move and moved_past?(later, departure.stage_id, index)))
      end)
    end)
  end

  defp departures(%WorkItem{}, _stage_ids), do: []

  defp moved_back?(%GateDecision{to_stage_id: nil}, _index), do: true

  defp moved_back?(%GateDecision{stage_id: left, to_stage_id: to}, index),
    do: is_integer(index.(to)) and is_integer(index.(left)) and index.(to) < index.(left)

  # Whether the move `decision` went to a stage after `stage_id`.
  defp moved_past?(%GateDecision{to_stage_id: to}, stage_id, index),
    do: is_binary(to) and is_integer(index.(to)) and index.(to) > index.(stage_id)

  # A version made from the time the work item last entered the stage (any time, for a
  # decision that kept none) to the time it left.
  defp made_during?(version, %GateDecision{left_stage_entered_at: entered, inserted_at: left}) do
    DateTime.compare(version.inserted_at, left) != :gt and
      (is_nil(entered) or DateTime.compare(version.inserted_at, entered) != :lt)
  end

  # artifact_index/1 is every artifact of the work item with its versions, newest first,
  # their writers, the approvals that cover each, whether it does not count, as a member
  # cancelled the run that wrote it or its push failed (`Apiary.Artifacts.cancelled?/1`),
  # and whether it is a withdrawal (`Apiary.Artifacts.withdraw/4`), a withdrawn name
  # included: for each artifact, the public id of
  # the newest approved version, and whether a version of an earlier stage's artifact was
  # made after that approval ("changed after approval"). Each version has `decision` and
  # `decision_at`: the person's note that asked for it and the note's time, nil for none.
  # A version a cancelled run wrote stays in `versions`, and the artifact's stage and its
  # changed mark leave it out. `newest` is the public id of the newest version that
  # counts, nil for none: no cancelled run's. `run_version` is the public id of the version
  # a run builds to, which `GET artifacts` gives as `approved_version`: the artifact's
  # change, a version a person's note or a run's change record links that no approval lists
  # yet (`artifact_change/2`), else the approved version; nil for none.
  #
  # With no `artifacts`, as a run reads the index, a questions file that cannot be read
  # raises `Apiary.Stages.QuestionsUnreadable` (`links_read!/1`), as `inputs/1` does, so
  # a run is never given the version before a change as the approved one. A page passes
  # the artifacts it read and gets the index with no change record, so it still draws.
  @doc false
  @spec artifact_index(WorkItem.t(), [Artifacts.Artifact.t()] | nil) :: [map]
  def artifact_index(%WorkItem{} = work_item, artifacts \\ nil) do
    work_item = at_row(Repo.get!(WorkItem, work_item.id))
    approvals = approvals_by_version(work_item)
    artifacts = artifacts || work_item |> Artifacts.list() |> links_read!()
    times = decision_times(work_item, Enum.flat_map(artifacts, & &1.versions))

    listed = listed(approvals)

    for artifact <- artifacts do
      versions = Enum.map(artifact.versions, &version_map(&1, approvals, times))
      change = artifact_change(artifact, listed)

      newest = Artifacts.newest_counted(%{versions: versions})

      approved_version = Enum.find(versions, &(&1.approvals != []))

      newer? =
        approved_version != nil and newest != nil and newest.number > approved_version.number

      # A name that only cancelled runs wrote keeps the stage of its newest version.
      staged = newest || List.first(versions)

      %{
        type: artifact.type,
        name: artifact.name,
        stage_id: staged && staged.stage_id,
        approved_version: approved_version && approved_version.id,
        run_version:
          if(change, do: change.public_id, else: approved_version && approved_version.id),
        changed_after_approval: newer? and newest.stage_id != work_item.stage_id,
        newest: newest && newest.id,
        versions: versions
      }
    end
  end

  # runs/1 is the work item's runs of stages, newest first: each with the public id of its
  # registered run (`rn_…`, nil before a claim registers it), its workflow, stage, round,
  # `take_in` and `attempt` (its place in the take in, from 1), `of` (the attempts its
  # take in may reach), `status` (the state of the run of the
  # queue: waiting, claimed, handed_over or ended), `end_cause` (why the run of the queue
  # ended, nil while it has not), `verdict` from its verdict artifact
  # (`:passed`; `:failed` for changes-requested or escalate; nil for none), and when it
  # started and ended, nil for not yet. A run of Explore with no verdict whose outcome is
  # its proposal (`Apiary.Explore.Outcome`) has the verdict `:passed`, as the work item
  # page showed it when Core wrote that verdict for it. A run that an escalation
  # `run_stopped` came from has none, whatever it pushed, nor does a run that a member
  # cancelled, nor a run that ended other than by its exit, but for an escalate from a run
  # that ended for a cause the stage runner ignores, which shows as `:failed`. Nor does a
  # run that stopped (`run_stop/2`) with a verdict other than escalate
  # (`shown_verdict/3`): such a verdict does not count, and one run never reads as passed
  # and stopped. `paused` is true for a run that an escalation `run_stopped` came from and
  # that stopped on a fault in Qory (`Apiary.Stages.StopCause.paused?/1`). `stopped` is true
  # for a run that ended and did not end normally: an escalation `run_stopped` came from
  # it, or it stopped as `run_stop/2` says (a member cancelled it, it ended for another
  # cause than its exit, or it ended by its exit and stopped). `proposal` is true for a run
  # of Explore whose verdict `:passed` is its proposal, with no verdict stored.
  # `stage_entry` and `loop_entry` are the run's place in its stage's sequence (nil for
  # none), in the sequence of its process version (`process_version_id`). `stored_verdict` is the verdict the run stored, as it stored it
  # (`stored_verdict/1`), whatever the run did after it. `waits` is true for a run whose
  # stored verdict is escalate while the stage waits for a person on it: the open
  # escalation came from it, or, with none stored, it is the newest run of a work item
  # that waits for a person or for answers. `dispatch_run_id` is the run of the queue's id,
  # `continues` is true for a run that continues a run that paused or asked for variables
  # (`continues_id`), `queued_at` is when the run was queued, `returned` the stage it
  # returned the work item to and when, `%{to, at}`, nil for none (`returned_runs/2`), and
  # `exit_state` is the registered run's, nil for none. `work_item_process_id` is the row of
  # the process the run is of, nil for the taken-in one. `stage_session` is `:none` for a
  # run that ended or ends with none of the stage's sessions, and nil for any other.
  @doc false
  @spec runs(WorkItem.t()) :: [map]
  def runs(%WorkItem{} = work_item), do: runs(work_item, :stage)

  # list_runs/1 is the runs of processes that start besides at take in, at a stage of the
  # work item (`queue_entry!/5`), such as the run a comment's Run another round queues for
  # the process with a `feedback` start, newest first, as `runs/1` has a run, with no
  # `stage_session`. A stage reads none of them as its run.
  @doc false
  @spec list_runs(WorkItem.t()) :: [map]
  def list_runs(%WorkItem{} = work_item), do: runs(work_item, :list)

  # start_runs/1 is the start runs (`start_run/3`) of a work item taken in from a change
  # request, newest first, as `runs/1` has a run, with no `stage_session`; [] for any
  # other work item.
  @doc false
  @spec start_runs(WorkItem.t()) :: [map]
  def start_runs(%WorkItem{source_change_request_id: id} = work_item) when is_binary(id),
    do: runs(work_item, :start)

  def start_runs(%WorkItem{}), do: []

  defp runs(%WorkItem{id: id} = work_item, kind) do
    verdicts = run_verdicts(work_item)
    stopped = stopped_runs(work_item)

    rows =
      Repo.all(
        from d in DispatchRun,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^id,
          where: ^runs_of(kind),
          order_by: [desc: d.take_in, desc: d.attempt],
          select: {d, r}
      )

    ids = Enum.map(rows, fn {dispatch_run, _run} -> dispatch_run.id end)
    states = reported_states(ids)
    sessions = answer_rows(ids)
    waits_on = waits_on(work_item, rows)

    paused =
      StopCause.paused_all(
        for {dispatch_run, run} <- rows,
            MapSet.member?(stopped, dispatch_run.id),
            do: {run, dispatch_run}
      )

    Enum.map(rows, fn {dispatch_run, run} ->
      stage_session =
        if kind == :stage,
          do: stage_session(dispatch_run, Map.get(sessions, dispatch_run.id, []))

      registered = %{
        exit_state: run && run.exit_state,
        cancel_requested_at: run && run.cancel_requested_at,
        session_state: states[dispatch_run.id]
      }

      end_cause = dispatch_run.end_cause

      escalated = MapSet.member?(stopped, dispatch_run.id)

      %{
        id: run && run.public_id,
        dispatch_run_id: dispatch_run.id,
        continues: not is_nil(dispatch_run.continues_id),
        queued_at: dispatch_run.inserted_at,
        returned: returned_to(dispatch_run),
        exit_state: registered.exit_state,
        workflow: dispatch_run.workflow,
        stage_id: dispatch_run.stage_id,
        round: dispatch_run.round,
        take_in: dispatch_run.take_in,
        attempt: dispatch_run.attempt,
        of: dispatch_run.of,
        status: dispatch_run.state,
        end_cause: dispatch_run.end_cause,
        verdict:
          unless escalated do
            shown_verdict(
              verdicts[dispatch_run.id] || proposed(dispatch_run),
              end_cause,
              registered
            )
          end,
        stopped:
          dispatch_run.state == :ended and
            (escalated or run_stop(end_cause, registered) != nil),
        proposal: is_nil(verdicts[dispatch_run.id]) and proposed(dispatch_run) == :passed,
        paused: MapSet.member?(paused, dispatch_run.id),
        stage_entry: dispatch_run.stage_entry,
        loop_entry: dispatch_run.loop_entry,
        process_version_id: dispatch_run.process_version_id,
        stored_verdict: verdicts[dispatch_run.id],
        waits: verdicts[dispatch_run.id] == :escalate and dispatch_run.id == waits_on,
        stage_session: stage_session,
        work_item_process_id: dispatch_run.work_item_process_id,
        started_at: run && run.started_at,
        ended_at: ended_at(dispatch_run, run)
      }
    end)
  end

  defp returned_to(%DispatchRun{returned_at: %DateTime{} = at, returned_entry: entry} = run)
       when is_integer(entry),
       do: %{to: run.returned_to, at: at}

  defp returned_to(%DispatchRun{}), do: nil

  # The runs of stages: a run of a process that starts besides at take in is none of its
  # stage. Else the runs of such processes at a stage, or the start runs, of such a
  # process with no stage.
  defp runs_of(:stage), do: dynamic([d], not is_nil(d.stage_id) and is_nil(d.list_entry_id))
  defp runs_of(:list), do: dynamic([d], not is_nil(d.stage_id) and not is_nil(d.list_entry_id))
  defp runs_of(:start), do: dynamic([d], is_nil(d.stage_id) and not is_nil(d.list_entry_id))

  # The rows of the sessions and of the first answers of the runs of the queue `ids`, in
  # order, by run.
  defp answer_rows([]), do: %{}

  defp answer_rows(ids) do
    Repo.all(from s in Session, where: s.dispatch_run_id in ^ids, order_by: s.sequence)
    |> Enum.group_by(& &1.dispatch_run_id)
  end

  # The `stage_session` of a run of the queue with the rows `rows` (`runs/1`).
  defp stage_session(%DispatchRun{state: state}, rows) do
    {first, sessions} = Enum.split_with(rows, &(&1.sequence == 0))
    ends? = &match?(%{response: %{"next" => "end"}}, &1)
    ran = if Enum.any?(first, ends?), do: [], else: started(sessions)

    if rows != [] and ran == [] and (state == :ended or Enum.any?(rows, ends?)), do: :none
  end

  # The id of the run of the queue the work item waits for a person on: that of its open
  # escalation, else, where it waits for a person or for answers with none stored, its
  # newest run (`rows`, newest first); nil for none, and while a run of a process beside
  # the stage works in place of its stop (`works_beside/1`).
  defp waits_on(%WorkItem{stage_state: state} = work_item, rows)
       when state in [:escalated, :waiting_answers],
       do: if(works_beside([work_item.id]) == %{}, do: asks_on(work_item, rows))

  defp waits_on(_work_item, _rows), do: nil

  defp asks_on(work_item, rows) do
    case open_escalation(work_item) do
      %Escalation{run_id: run_id} when is_binary(run_id) ->
        run_id

      _none ->
        case rows do
          [{dispatch_run, _run} | _rest] -> dispatch_run.id
          [] -> nil
        end
    end
  end

  # skips/1 is the workflow entries the stage runner passed over in the work item's
  # current take in, because their condition was not met (`Apiary.Stages.Skip`), oldest
  # first: each with its stage, workflow, the condition that held it back as `input` (a
  # type) or `track` (an id, with `track_name`), `negated` (true for an `unless` that was
  # met), `changed` (true for a condition `{input: T, changed: true}`) and `after_attempt`,
  # the newest attempt of the take in when the runner passed it over (0 for none); for an
  # entry a first attempt passed over, `reason` is
  # `first_attempt_passed` and `cause_entry` is the first attempt's name, else its
  # workflow (both nil for a condition); with its `round`, `stage_entry` and `loop_entry`
  # (the entry's place, `loop_entry` nil outside a loop) and when it was passed over
  # (`inserted_at`). `stage_skips/1` is the stages passed over whole in the current take
  # in (`skip_records/1`).
  @doc false
  @spec skips(WorkItem.t()) :: [map]
  def skips(%WorkItem{} = work_item), do: skip_records(work_item).skips

  @doc false
  @spec stage_skips(WorkItem.t()) :: [map]
  def stage_skips(%WorkItem{} = work_item), do: skip_records(work_item).stage_skips

  # skip_records/1 is `%{skips:, stage_skips:, track:}`, the first two as the function of
  # its name returns it, read with one read of the work item's skips and one of its
  # approvals with a track that count (`Apiary.Stages.Withdrawals`). A stage passed over
  # whole has no workflow: its entry in `stage_skips` has its `stage_id`, the condition as
  # `input` (a type) or `track` (an id, with `track_name`), `negated` (true for an `unless`
  # that was met), `reason`, `started_later` for a stage before the one where the take in
  # started (`start_at/4`) and nil for a condition, when it was passed over, and
  # `approved`, the approval that put the work
  # item on the track that passed it over: the newest approval with a track that counts,
  # made before the stage was passed over, as `%{kind, track_id, track_name, stage_id,
  # user_id, at}`, `kind` `:approve` or `:move`; nil for none, and for a condition that is
  # no track's. `track_name` is the name the process version declares, else the id. `track`
  # is the id of the track the work item is on, as `track/1` reads it, nil for none. A
  # stage's record is deleted when the stage is entered again (`enter_locked/4`), so a
  # stage has at most one, and none once it ran or waits at its gate.
  @doc false
  @spec skip_records(WorkItem.t()) :: %{
          skips: [map],
          stage_skips: [map],
          track: String.t() | nil
        }
  def skip_records(%WorkItem{id: id, take_in: take_in} = work_item) when is_integer(take_in) do
    names = track_names(work_item)

    rows =
      Repo.all(
        from s in Skip,
          where: s.work_item_id == ^id and s.take_in == ^take_in,
          order_by: [s.take_in, s.after_attempt, s.inserted_at, s.id]
      )
      # The runs of several targets each pass over the same entry.
      |> Enum.uniq_by(
        &{&1.stage_id, &1.stage_entry, &1.loop_entry, &1.round, &1.workflow, &1.reason,
         &1.after_attempt}
      )

    approvals =
      from(d in GateDecision,
        as: :decision,
        where: d.work_item_id == ^id and d.kind in [:approve, :move] and not is_nil(d.track),
        order_by: [d.inserted_at, d.id]
      )
      |> Withdrawals.counted(work_item)
      |> Repo.all()

    {stages, entries} = Enum.split_with(rows, &is_nil(&1.workflow))

    entry = fn skip ->
      %{
        stage_id: skip.stage_id,
        workflow: skip.workflow,
        input: skip.input,
        track: skip.track,
        track_name: names[skip.track] || skip.track,
        negated: skip.negated,
        changed: skip.changed,
        reason: skip.reason,
        cause_entry: skip.cause_entry,
        round: skip.round,
        stage_entry: skip.stage_entry,
        loop_entry: skip.loop_entry,
        take_in: skip.take_in,
        after_attempt: skip.after_attempt,
        inserted_at: skip.inserted_at
      }
    end

    %{
      track: newest_track(approvals),
      skips: Enum.map(entries, entry),
      stage_skips:
        for skip <- Enum.sort_by(stages, &{DateTime.to_unix(&1.inserted_at, :microsecond), &1.id}) do
          %{
            stage_id: skip.stage_id,
            input: skip.input,
            track: skip.track,
            track_name: names[skip.track] || skip.track,
            negated: skip.negated,
            changed: skip.changed,
            reason: skip.reason,
            inserted_at: skip.inserted_at,
            approved: skip.track && approval_before(approvals, skip.inserted_at, names)
          }
        end
    }
  end

  def skip_records(%WorkItem{}), do: %{skips: [], stage_skips: [], track: nil}

  # The track of the newest of `approvals`, oldest first; nil for none.
  defp newest_track(approvals) do
    case List.last(approvals) do
      nil -> nil
      decision -> decision.track
    end
  end

  # The newest of `approvals`, oldest first, made at or before `at`, as a map of the
  # approval; nil for none.
  defp approval_before(approvals, at, names) do
    case approvals
         |> Enum.filter(&(DateTime.compare(&1.inserted_at, at) != :gt))
         |> List.last() do
      nil ->
        nil

      decision ->
        %{
          kind: decision.kind,
          track_id: decision.track,
          track_name: names[decision.track] || decision.track,
          stage_id: decision.stage_id,
          user_id: decision.user_id,
          switch: decision.kind == :move and not is_nil(decision.escalation_id),
          at: decision.inserted_at
        }
    end
  end

  # The name of the track `id` that `version` declares; the id for a track it does not.
  defp track_name(version, id) do
    Enum.find_value(version.document["tracks"] || [], id, &(&1["id"] == id && &1["name"]))
  end

  # The names of the tracks that the version the work item is in declares, by id.
  defp track_names(work_item),
    do:
      Map.new(Processes.version_for(work_item).document["tracks"] || [], &{&1["id"], &1["name"]})

  defp proposed(%DispatchRun{result_outcome: :proposal} = run),
    do: if(explore_run?(run), do: :passed)

  defp proposed(%DispatchRun{}), do: nil

  # The runs of the queue of the work item that an escalation `run_stopped` came from,
  # resolved or not.
  defp stopped_runs(%WorkItem{id: id}) do
    Repo.all(
      from e in Escalation,
        where: e.work_item_id == ^id and e.cause == :run_stopped and not is_nil(e.run_id),
        select: e.run_id
    )
    |> MapSet.new()
  end

  defp ended_at(%DispatchRun{state: :ended}, %Run{exited_at: %DateTime{} = at}), do: at
  defp ended_at(%DispatchRun{state: :ended, updated_at: at}, _run), do: at
  defp ended_at(_dispatch_run, _run), do: nil

  # The verdict of each run that stored one, by the id of the run of the queue, which a
  # version's `run_id` is: the newest of its versions, as `stored_verdict/1` reads it,
  # but for those a `:list` session stored (`list_spans/1`).
  defp run_verdicts(work_item) do
    versions =
      for artifact <- Artifacts.list(work_item),
          artifact.type == "verdict" and artifact.name == "main",
          version <- Enum.reverse(artifact.versions),
          is_binary(version.run_id),
          do: version

    for version <- unlisted(versions), into: %{}, do: {version.run_id, stored_verdict(version)}
  end

  # The verdict a version of `verdict` stores: `:passed`, `:failed` for changes-requested,
  # or `:escalate`, also for a kind `verdict/1` reads as escalate; nil for none, and for a
  # file the store cannot read. A page shows escalate as `:failed` (`shown_verdict/3`).
  defp stored_verdict(version) do
    case verdict((Artifacts.read_json(version) || %{})["verdict"]) do
      :changes_requested -> :failed
      verdict -> verdict
    end
  end

  # list_spans/1 is, by id, for each run of the queue of `ids` that started a `:list`
  # session, the numbers of the `verdict` versions that those
  # sessions stored, as `{after, up_to}` for each session, `up_to` nil for one no report
  # ended: every version above `after` is its (`listed?/2`). The stage counts none of them.
  defp list_spans([]), do: %{}

  defp list_spans(ids) do
    listed =
      from s in Session,
        where: s.dispatch_run_id in ^ids and s.source == :list,
        select: s.dispatch_run_id

    Repo.all(
      from s in Session,
        where: s.dispatch_run_id in ^ids and s.sequence >= 1,
        where: s.dispatch_run_id in subquery(listed),
        order_by: [s.dispatch_run_id, s.sequence]
    )
    |> Enum.group_by(& &1.dispatch_run_id)
    |> Map.new(fn {id, sessions} ->
      {spans, _seen} =
        Enum.flat_map_reduce(started(sessions), 0, fn
          %{source: :list, forager_session: nil}, seen ->
            {[{seen, nil}], seen}

          %{source: :list, verdict_number: number}, seen ->
            {[{seen, number || seen}], number || seen}

          %{verdict_number: number}, seen ->
            {[], number || seen}
        end)

      {id, spans}
    end)
  end

  # `versions`, the versions of an artifact `verdict` named `main`, without those that a
  # `:list` session stored (`list_spans/1`).
  defp unlisted(versions) do
    ids = for %{run_id: id} when is_binary(id) <- versions, uniq: true, do: id
    spans = list_spans(ids)
    Enum.reject(versions, &listed?(&1.number, spans[&1.run_id]))
  end

  # The versions of `artifact` that the stage each was made in reads as its: `unlisted/1`
  # of a verdict, all of any other.
  defp stage_versions(%{type: "verdict", name: "main", versions: versions}),
    do: unlisted(versions)

  defp stage_versions(%{versions: versions}), do: versions

  defp listed?(_number, nil), do: false

  defp listed?(number, spans),
    do: Enum.any?(spans, fn {from, to} -> number > from and (is_nil(to) or number <= to) end)

  # shown_verdict/3 is `verdict` (`stored_verdict/1`) of a run of the queue with the end
  # cause `end_cause` and the registered run `registered`, as `run_stop/2` takes them, as
  # `runs/1` shows it: nil where it does not count, as a member cancelled the run, the run
  # ended other than by its exit, or the run stopped and the verdict is not escalate;
  # else `:failed` for escalate, which counts from a run that ended by its exit and
  # stopped too. A run that ended for a cause the stage runner ignores shows its escalate
  # as `:failed` all the same.
  defp shown_verdict(verdict, end_cause, registered),
    do: stop_verdict(verdict, run_stop(end_cause, registered))

  defp stop_verdict(:escalate, stop) when stop in [nil, :stopped, :ignored], do: :failed
  defp stop_verdict(verdict, nil), do: verdict
  defp stop_verdict(_verdict, _stop), do: nil

  # run_sessions/1 is the sessions of each of the registered runs `ids` (their public ids,
  # `rn_…`) that ran as one run of a stage with `shared_run: true` (`Apiary.Stages.Session`),
  # in the order they ran, by the run's public id; a run with no session has no entry. A
  # session that did not start, as the run's last answer was the end, is left out.
  # Each is `%{sequence:, workflow:, round:, stage_entry:, loop_entry:, state:, verdict:,
  # own_verdict:, forager_session:, session_before:, stopped:, started_at:, ended_at:,
  # stamped_from:, stamped_to:}`:
  #
  #   * `state` is the end the run reported for the session ("succeeded", "failed" or
  #     "cancelled"), nil for a session no report ended: the one the run is in, or was in
  #     when it stopped;
  #   * `verdict` is that of the run's `verdict` version that the session stored, read as
  #     `runs/1` reads a run's (`:passed`, `:failed` or nil): the version the step on the
  #     session's end read (`verdict_number`), or for a session no report ended the run's
  #     newest, where it is newer than the one the session before read; else nil. It is
  #     shown as `runs/1` shows a run's verdict (`stop_verdict/2`), where the run stopped
  #     as `run_stop/2` says. No session of a run that a member cancelled or that ended
  #     other than by its exit has one, but for an escalate in a run that ended for a cause
  #     the stage runner ignores, shown as `:failed`. In a run that stopped, such as one
  #     that ended by its exit and stopped, or whose newest reported session failed or was
  #     cancelled, only escalate counts, as `:failed`;
  #   * `own_verdict` is the verdict the session stored, as it stored it (`:passed`,
  #     `:failed` for changes-requested, `:escalate`, or nil), whatever the run did after
  #     it: what a page that shows each session's own result reads, where `verdict` is what
  #     the stage runner counts;
  #   * `forager_session` is the session's number in its run (`session` of its start
  #     event), nil before the run gave it one, and `session_before` that of the run's
  #     session before it, nil for none;
  #   * `stopped` is whether the run stopped as `run_stop/2` says, so that no verdict of
  #     it counts but escalate;
  #   * `started_at` and `ended_at` are those of the session's `Apiary.Runs.SessionRecord`;
  #     with no record, or none of that time, when the row was written and, for a session a
  #     report ended, when the report was recorded. `ended_at` is nil for no end. With a
  #     record they are the machine's times, shown as they are; without
  #     one, they fall back to the row's stamps;
  #   * `stamped_from` and `stamped_to` are Qory Apiary's clock: when the row was written,
  #     and for a session a report ended, when the report was recorded (the row's
  #     `updated_at`); `stamped_to` is nil for a session no report ended. A version or a
  #     skip, which Qory Apiary also stamps, is compared with these, never with
  #     `started_at` and `ended_at`.
  @doc false
  @spec run_sessions([String.t()]) :: %{String.t() => [map]}
  def run_sessions([]), do: %{}

  def run_sessions(ids) when is_list(ids) do
    rows =
      Repo.all(
        from s in Session,
          as: :session,
          join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == s.dispatch_run_id,
          join: d in DispatchRun,
          on: d.id == s.dispatch_run_id,
          where: r.public_id in ^ids and s.sequence >= 1,
          where: not (is_nil(s.forager_session) and exists(end_answer(:session))),
          order_by: [s.dispatch_run_id, s.sequence],
          select:
            {r.public_id, s,
             {d.end_cause,
              %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}, d}
      )
      |> of_shared_stages(fn row -> elem(row, 3) end)
      |> Enum.map(&Tuple.delete_at(&1, 3))

    # How each run stopped (`run_stop/2`), by public id.
    stops =
      rows
      |> Enum.group_by(fn {id, _session, _stop} -> id end)
      |> Map.new(fn {id, [{_id, _session, {end_cause, registered}} | _rest] = sessions} ->
        sessions = Enum.map(sessions, fn {_id, session, _stop} -> session end)
        {id, sessions_stop(sessions, end_cause, registered)}
      end)

    rows =
      rows
      |> Enum.map(fn {id, session, _stop} -> {id, session} end)
      |> Enum.group_by(fn {id, _session} -> id end, fn {_id, session} -> session end)
      |> Enum.flat_map(fn {id, sessions} -> Enum.map(started(sessions), &{id, &1}) end)

    run_ids = rows |> Enum.map(fn {_id, session} -> session.dispatch_run_id end) |> Enum.uniq()
    records = session_records(run_ids)
    versions = verdict_versions(run_ids)

    # Each session with the number of the verdict version it stored, nil for none.
    numbered =
      rows
      |> Enum.group_by(fn {id, _session} -> id end, fn {_id, session} -> session end)
      |> Map.new(fn {id, sessions} ->
        {numbered, _seen} =
          Enum.map_reduce(sessions, {nil, nil}, fn session, {seen, before} ->
            # A session no report ended has the run's newest verdict, where it is newer
            # than the one the session before read, as the step on the run's end reads it.
            number = session.verdict_number || unreported(session, versions, seen)
            stored = if is_integer(number) and number != seen, do: number

            {{session, stored, before}, {number || seen, session.forager_session || before}}
          end)

        {id,
         Enum.filter(numbered, fn {session, _stored, _before} -> session.source == :stage end)}
      end)
      |> Map.reject(fn {_id, sessions} -> sessions == [] end)

    verdicts =
      for {_id, sessions} <- numbered,
          {session, number, _before} <- sessions,
          version = number && versions[{session.dispatch_run_id, number}],
          version != nil,
          uniq: true,
          do: version

    read =
      verdicts |> Repo.preload(:files) |> Map.new(&{{&1.run_id, &1.number}, stored_verdict(&1)})

    Map.new(numbered, fn {id, sessions} ->
      {id,
       for {session, number, before} <- sessions do
         record = records[{session.dispatch_run_id, session.forager_session}]
         verdict = number && read[{session.dispatch_run_id, number}]

         session
         |> shown_session(record, stop_verdict(verdict, stops[id]))
         |> Map.merge(%{
           own_verdict: verdict,
           forager_session: session.forager_session,
           session_before: before,
           stopped: stops[id] != nil
         })
       end}
    end)
  end

  # The `rows` of the runs of a stage with `shared_run: true` (`shared_stage/1`), `run`
  # giving a row's run of the queue: the sessions that the pages and the stage's counts
  # read. A run of any other stage has rows only for its next-session requests
  # (`list_run?/2`), and reads as a run with no sessions.
  defp of_shared_stages(rows, run) do
    {kept, _shared} =
      Enum.reduce(rows, {[], %{}}, fn row, {kept, shared} ->
        dispatch_run = run.(row)
        key = {dispatch_run.process_version_id, dispatch_run.stage_id}
        shared = Map.put_new_lazy(shared, key, fn -> shared_stage(dispatch_run) != nil end)
        {if(shared[key], do: [row | kept], else: kept), shared}
      end)

    Enum.reverse(kept)
  end

  # shared_sequences/1 is, by public id, the sequence of the stage of each of the
  # registered runs `ids` whose stage has `shared_run: true` in the run's process version.
  # The stage is read from the version's document by the run's `process_version_id` and
  # `stage_id`, so a later change of the work item's process changes nothing for a run.
  @doc false
  @spec shared_sequences([String.t()]) :: %{String.t() => list}
  def shared_sequences([]), do: %{}

  def shared_sequences(ids) when is_list(ids) do
    rows =
      Repo.all(
        from d in DispatchRun,
          join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: r.public_id in ^ids,
          where: not is_nil(d.process_version_id) and not is_nil(d.stage_id),
          select: {r.public_id, d.process_version_id, d.stage_id}
      )

    versions = rows |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    documents =
      if versions == [],
        do: %{},
        else:
          Repo.all(
            from v in Processes.Version, where: v.id in ^versions, select: {v.id, v.document}
          )
          |> Map.new()

    for {id, version_id, stage_id} <- rows,
        stage = Processes.run_stage(documents[version_id], stage_id),
        Processes.shared_run?(stage),
        into: %{},
        do: {id, stage["sequence"] || []}
  end

  defp unreported(%Session{state: nil, dispatch_run_id: id}, versions, seen) do
    newest =
      for({{^id, number}, _version} <- versions, do: number) |> Enum.max(fn -> nil end)

    if newest && (is_nil(seen) or newest > seen), do: newest
  end

  defp unreported(_session, _versions, _seen), do: nil

  defp shown_session(session, record, verdict) do
    ended? = not is_nil(session.state)

    %{
      sequence: session.sequence,
      workflow: session.workflow,
      round: session.round,
      stage_entry: session.stage_entry,
      loop_entry: session.loop_entry,
      state: session.state,
      verdict: verdict,
      started_at: (record && record.started_at) || session.inserted_at,
      ended_at: if(ended?, do: (record && record.ended_at) || session.updated_at),
      stamped_from: session.inserted_at,
      stamped_to: if(ended?, do: session.updated_at)
    }
  end

  # The session records of the runs of the queue `run_ids`, by run and session number.
  defp session_records([]), do: %{}

  defp session_records(run_ids) do
    Repo.all(
      from r in SessionRecord,
        where: r.dispatch_run_id in ^run_ids,
        select: {{r.dispatch_run_id, r.session_number}, r}
    )
    |> Map.new()
  end

  # The `verdict` versions the runs of the queue `run_ids` stored, without their files, by
  # run and version number; `run_sessions/1` reads the files of those it shows.
  defp verdict_versions([]), do: %{}

  defp verdict_versions(run_ids) do
    Repo.all(
      from v in Apiary.Artifacts.Version,
        join: a in assoc(v, :artifact),
        where: v.run_id in ^run_ids and a.type == "verdict" and a.name == "main"
    )
    |> Map.new(&{{&1.run_id, &1.number}, &1})
  end

  # notes/1 is what the work item's next run reads as work item data, oldest first: what
  # people wrote (requests for changes, escalations resolved with a note, moves and the
  # answers to a run's questions), each escalation a member accepted, with `resolution`
  # `:accept` and its note or none, and the gaps of failed checks that started a round
  # (`:check`, with no person). What members gave Explore (`Apiary.Explore.Given`) are
  # notes of kind `:answer`: an answer, a review comment or a reply, the last two with
  # `comment` true. The page labels a comment by it; the run API does not send it. A
  # comment and a reply also have `comment_id`, the comment's id in the review comments, and
  # `on`, what the comment is on. A request for changes, a move, an escalation, an answer to a question, the
  # comment of Run another round and a comment sent with a round or with Request changes
  # have `id`, their public id (`gd_…`, `es_…`, `an_…`, `rc_…`); a run
  # sends it as `decision` in a push (`Apiary.Stages.Notes`). Every other review comment,
  # a reply and a check have `id` nil. A request for changes, a move and an escalation
  # have `criteria`, the ids of the acceptance criteria the note changes, in the order of
  # the criteria (`Apiary.Stages.NoteCriteria`), as long as the ticks last
  # (`current_criteria/2`); [] after that.
  #
  # Only open notes are listed. An escalation a member accepted stays open until the take
  # in ends. Any other note closes once its stage has an approval after it,
  # and a move once the stage it went to has one: a person's, or the automatic approval
  # of a gate `none`. A move kept with no `to_stage_id`, and an answer given at a run
  # with no stage, stay open. A closed note keeps its id, and a push may still send it as
  # `decision`: `Apiary.Stages.Notes.find/2` reads every note, open or closed.
  @doc false
  @spec notes(WorkItem.t()) :: [map]
  def notes(%WorkItem{} = work_item) do
    work_item
    |> open_notes()
    |> current_criteria(work_item)
    |> Enum.map(&(&1 |> Map.delete(:take_in) |> accepted()))
  end

  # run_notes/1 is `notes/1` as a run of the work item gets them: with, for a work item
  # taken in from a change request, what it was taken in with, oldest first. `:take_in` is
  # what the person who took it in wrote, with that person, left out where they wrote
  # nothing. `:comment` is the comment on the change request for which it was taken in,
  # with `author`, the name of its author in the other system, and no person. Both have
  # no stage and no `id`, and close once any stage has an approval after the take in.
  # `:comment` is also each comment from outside that a member ran another round on
  # (`comment_notes/2`), and, for `run`, a run that names a change request, each comment
  # on it that a member started a run on from this work item (`named_notes/3`). A `run`
  # that reads feedback (`reads_feedback?/2`) also gets the comments that no member acted
  # on and no run read (`Apiary.Facts.Comments.unread/2`), which no approval closes. A
  # `:comment` has `acted_by_id`, the member who acted on it, nil for none, and `at`, when
  # Qory Apiary stored it.
  @doc false
  @spec run_notes(WorkItem.t(), DispatchRun.t() | nil) :: [map]
  def run_notes(%WorkItem{} = work_item, run \\ nil),
    do:
      Enum.sort_by(
        take_in_notes(work_item) ++
          notes(work_item) ++
          comment_notes(work_item) ++ named_notes(work_item, run) ++ unread_notes(work_item, run),
        & &1.inserted_at,
        DateTime
      )

  defp unread_notes(_work_item, nil), do: []

  defp unread_notes(work_item, run),
    do: if(reads_feedback?(run), do: Comments.unread(work_item, run), else: [])

  defp take_in_notes(%WorkItem{source_change_request_id: id, taken_in_at: at} = work_item)
       when is_binary(id) do
    if Enum.any?(passed_at(work_item.id), fn {_stage, passed} -> DateTime.after?(passed, at) end),
      do: [],
      else: first_note(work_item) ++ source_note(work_item)
  end

  defp take_in_notes(%WorkItem{}), do: []

  defp first_note(%WorkItem{first_instruction: text} = work_item) do
    if String.trim(text) == "",
      do: [],
      else: [
        %{
          id: nil,
          kind: :take_in,
          stage_id: nil,
          user_id: work_item.taken_in_by_id,
          note: text,
          artifact_version_id: nil,
          inserted_at: work_item.taken_in_at
        }
      ]
  end

  defp source_note(%WorkItem{source_comment: nil}), do: []

  defp source_note(%WorkItem{} = work_item) do
    [
      %{
        id: nil,
        kind: :comment,
        stage_id: nil,
        user_id: nil,
        author: work_item.source_comment_author,
        acted_by_id: nil,
        note: work_item.source_comment,
        artifact_version_id: nil,
        at: Comments.source_stored_at(work_item),
        inserted_at: work_item.source_comment_at
      }
    ]
  end

  # An escalation's note keeps `resolution` only where a member accepted it.
  defp accepted(%{kind: :escalation, resolution: :accept} = note), do: note
  defp accepted(note), do: Map.delete(note, :resolution)

  # A note's ticks last until a run delivers on them, and never beyond the take in they
  # were written in. A note keeps its `criteria` only where it was written in the work
  # item's current take in and after the newest run of the work item's current stage that
  # ended with a result started (`handled_at/5`: a verdict `passed` or
  # `changes-requested`; a run that stopped, escalated, asked questions or gave no
  # verdict delivered nothing). For an escalation a member accepted, which every later
  # stage reads (`open?/3`), that is the newest such run of any stage of the process.
  # Every other note keeps its text and gets `criteria` [].
  # A note written at the same time as that run's start was the one that started it, so
  # it gets [] too. A verdict whose file cannot be read counts as no result. The rows
  # stay as they are: this is a rule of the read.
  defp current_criteria(notes, work_item) do
    {accepted, others} =
      notes
      |> Enum.filter(&(Map.get(&1, :criteria, []) != []))
      |> Enum.split_with(&accept?/1)

    if accepted == [] and others == [] do
      notes
    else
      {own, any} = delivered_at(work_item, accepted != [])

      Enum.map(notes, fn
        %{criteria: [_ | _]} = note ->
          if this_take_in?(note, work_item) and
               after?(note, if(accept?(note), do: any, else: own)),
             do: note,
             else: %{note | criteria: []}

        note ->
          note
      end)
    end
  end

  # When the newest run that ended with a result started: of the work item's stage, and,
  # where `any?`, of any stage of its process. Each is nil for none.
  defp delivered_at(work_item, any?) do
    case placed(work_item) do
      {:ok, version, stage} ->
        own = handled_at(work_item, stage, false, nil, nil)

        others =
          if any?,
            do:
              for(
                other <- process_stages(version, stage),
                other["id"] != stage["id"],
                do: handled_at(work_item, other, false, nil, nil)
              ),
            else: []

        {own, latest([own | others])}

      :not_placed ->
        {nil, nil}
    end
  end

  defp accept?(%{kind: :escalation, resolution: :accept}), do: true
  defp accept?(_note), do: false

  # A gate decision keeps its take in. An escalation has the take in of the run it came
  # from; one with no run (an output check's) belongs to the current take in where it was
  # resolved after the work item was last taken in.
  defp this_take_in?(%{kind: :escalation, take_in: nil} = note, %WorkItem{taken_in_at: at}),
    do: is_nil(at) or not DateTime.before?(note.inserted_at, at)

  defp this_take_in?(%{take_in: take_in}, %WorkItem{take_in: current}),
    do: is_integer(take_in) and take_in == current

  # open_notes/2 is `notes/1` with the `resolution` of each escalation's note, which
  # `feedback_facts/5` reads. A read of what an act would start passes `approving`, the
  # ids of the stages the act would approve: each counts as approved now, after every
  # note, so their notes read as closed, as they are once the act writes the approval.
  defp open_notes(%WorkItem{id: id} = work_item, approving \\ []) do
    now = DateTime.utc_now()
    passed = Enum.reduce(approving, passed_at(id), &Map.put(&2, &1, now))

    decisions =
      Repo.all(
        from d in Notes.gate_decisions(id),
          select: %{
            id: d.public_id,
            kind: d.kind,
            stage_id: d.stage_id,
            to_stage_id: d.to_stage_id,
            user_id: d.user_id,
            note: d.note,
            criteria: d.criteria,
            artifact_version_id: d.artifact_version_id,
            inserted_at: d.inserted_at,
            take_in: d.take_in
          }
      )

    escalations =
      Repo.all(
        from e in Notes.escalations(id),
          left_join: r in DispatchRun,
          on: r.id == e.run_id,
          select: %{
            id: e.public_id,
            kind: :escalation,
            stage_id: e.stage_id,
            user_id: e.resolved_by_id,
            note: e.note,
            criteria: e.criteria,
            artifact_version_id: nil,
            inserted_at: e.resolved_at,
            resolution: e.resolution,
            take_in: r.take_in
          }
      )

    checks =
      Repo.all(
        from c in Check,
          where: c.work_item_id == ^id,
          select: %{
            id: nil,
            kind: :check,
            stage_id: c.stage_id,
            user_id: nil,
            note: c.gaps,
            artifact_version_id: nil,
            inserted_at: c.inserted_at
          }
      )

    (decisions ++ escalations ++ checks ++ given_notes(work_item))
    |> Enum.filter(&open?(&1, passed, work_item))
    |> Enum.map(&Map.delete(&1, :to_stage_id))
    |> Enum.sort_by(& &1.inserted_at, DateTime)
  end

  # The notes that feedback reads: `open_notes/2` and `comment_notes/2`, oldest first;
  # in `run`, also `named_notes/3`.
  defp feedback_notes(work_item, approving, run \\ nil),
    do:
      Enum.sort_by(
        open_notes(work_item, approving) ++
          comment_notes(work_item, approving) ++ named_notes(work_item, run, approving),
        & &1.inserted_at,
        DateTime
      )

  # The open comments from outside that a member ran another round on
  # (`Apiary.Facts.Comments.notes/1`), with the stages of `approving` approved now, as
  # `open_notes/2` reads them. Only an approval of a stage of the taken-in process closes
  # one: the gate of another process, such as one that passes by itself, closes none. Not
  # in `notes/1`: the work item's page shows them in its Thread, not among the stage's
  # notes.
  defp comment_notes(%WorkItem{} = work_item, approving \\ []),
    do: open_comments(Comments.notes(work_item), work_item, approving)

  # The comments `notes` that are still open, with the stages of `approving` approved now:
  # those of the taken-in process alone count (`comment_notes/2`).
  defp open_comments([], _work_item, _approving), do: []

  defp open_comments(notes, work_item, approving) do
    now = DateTime.utc_now()

    passed =
      approving
      |> Enum.reduce(passed_at(work_item.id), &Map.put(&2, &1, now))
      |> Map.take(taken_in_stages(work_item))

    Enum.filter(notes, &open?(&1, passed, work_item))
  end

  # The ids of the stages of the taken-in process of the version `work_item` runs.
  defp taken_in_stages(work_item) do
    case Processes.take_in_process(Processes.version_for(work_item)) do
      %{"stages" => stages} -> for %{"id" => id} <- stages, do: id
      _none -> []
    end
  end

  # The open comments from outside that only `run` reads: on the change request that a
  # member named for it, those that a member started a run on from this work item
  # (`Apiary.Facts.Comments.named_notes/2`), with the stages of `approving` approved now,
  # as `comment_notes/2` reads them: only an approval of a stage of the taken-in process
  # closes one.
  defp named_notes(work_item, run, approving \\ []),
    do: open_comments(Comments.named_notes(work_item, run), work_item, approving)

  # The time of each stage's newest approval on the work item, by stage id. Every approval
  # counts here, also one a later move back withdrew (`Apiary.Stages.Withdrawals`): the
  # approval resolved the notes before it for the version it covered, and the withdrawal
  # does not reopen them.
  defp passed_at(work_item_id) do
    Repo.all(
      from d in GateDecision,
        where: d.work_item_id == ^work_item_id and d.kind == :approve,
        group_by: d.stage_id,
        select: {d.stage_id, max(d.inserted_at)}
    )
    |> Map.new()
  end

  # Whether a note is still open: the stage that closes it (`closing_stage/1`) has no
  # approval since. Each row's `inserted_at`, written under the work item's lock, orders a
  # note and an approval; a note and an approval with the same time leave the note open.
  # An escalation a member accepted stays open for the whole take in it was written in,
  # whatever the approvals after it, so a run of a later stage also reads what the member
  # accepted and does not raise it again; a later take in ends it (`this_take_in?/2`).
  defp open?(%{kind: :escalation, resolution: :accept} = note, _passed, work_item),
    do: this_take_in?(note, work_item)

  # A comment from outside has no stage: an approval after the member acted of any stage
  # in `passed`, those of the taken-in process (`comment_notes/2`), closes it.
  defp open?(%{kind: :comment} = note, passed, _work_item),
    do: not Enum.any?(passed, fn {_stage_id, at} -> DateTime.after?(at, note.inserted_at) end)

  defp open?(note, passed, _work_item) do
    case closing_stage(note) do
      nil -> true
      stage_id -> not passed_after?(passed, stage_id, note.inserted_at)
    end
  end

  # The stage whose approval closes a note: a move's is the stage it went to, nil for none;
  # every other note's, its stage.
  defp closing_stage(%{kind: :move, to_stage_id: stage_id}), do: stage_id
  defp closing_stage(%{stage_id: stage_id}), do: stage_id

  defp passed_after?(passed, stage_id, at) do
    case passed do
      %{^stage_id => %DateTime{} = last} -> DateTime.after?(last, at)
      _never -> false
    end
  end

  # What members gave Explore as notes, each with the stage of the run it was given at.
  defp given_notes(work_item) do
    case Apiary.Explore.Given.all(work_item) do
      [] ->
        []

      given ->
        stages =
          Map.new(
            Repo.all(
              from r in DispatchRun,
                where: r.work_item_id == ^work_item.id,
                select: {{r.take_in, r.attempt}, r.stage_id}
            )
          )

        for entry <- given do
          Map.merge(
            %{
              id: entry.note_id,
              kind: :answer,
              comment: entry.kind != :answer,
              stage_id: entry.stage_id || Map.get(stages, {entry.take_in, entry.attempt}),
              user_id: entry.by_id,
              note: entry.text,
              artifact_version_id: nil,
              inserted_at: entry.at
            },
            comment_place(entry)
          )
        end
    end
  end

  # For a review comment, or a reply to one, the comment's id among the review comments and
  # what the comment is on.
  defp comment_place(%{kind: kind, id: id, on: on}) when kind in [:comment, :reply],
    do: %{comment_id: id, on: on}

  defp comment_place(_entry), do: %{}

  # A version of an artifact as the reads return it, with the approvals that cover it,
  # `decision`, the id of the person's note that asked for it, with `decision_at`, the
  # time of that note from `times` (`Apiary.Stages.Notes.times/2`), nil for none, and
  # `workflow`, the workflow of the run's session that stored it, nil for none.
  defp version_map(version, approvals, times) do
    decision = Map.get(version, :decision_id)

    %{
      id: version.public_id,
      number: version.number,
      writer: version.writer,
      run_id: version.run_id,
      user_id: version.user_id,
      stage_id: version.stage_id,
      note: Map.get(version, :note),
      inserted_at: version.inserted_at,
      files: Map.get(version, :files, []),
      approvals: Map.get(approvals, version.public_id, []),
      cancelled: Artifacts.cancelled?(version),
      withdrawn: Map.get(version, :withdrawn) == true,
      decision: decision,
      decision_at: decision && Map.get(times, decision),
      workflow: Map.get(version, :workflow)
    }
  end

  # The time of the note each of `versions` has as its `decision`.
  defp decision_times(work_item, versions),
    do: Notes.times(work_item.id, Enum.map(versions, &Map.get(&1, :decision_id)))

  # The approvals of the work item that count (`Apiary.Stages.Withdrawals`) by the public
  # id of each version they cover, oldest first: those of its take in that no later move
  # withdrew. `gate_none` is whether the stage's gate was `none` in the process version the
  # approval was recorded under, which a later version may change. The query reads only
  # that stage's gate kind, not the process document. `moves` are moves an act would write
  # (`Apiary.Stages.Withdrawals.counted/3`).
  defp approvals_by_version(work_item, moves \\ []) do
    from(d in GateDecision,
      as: :decision,
      join: v in Processes.Version,
      on: v.id == d.process_version_id,
      where: d.work_item_id == ^work_item.id and d.kind == :approve,
      order_by: d.inserted_at,
      select:
        {d,
         fragment(
           """
           COALESCE((SELECT s -> 'gate' ->> 'kind' = 'none'
                     FROM jsonb_array_elements(COALESCE(? -> 'stages',
                       jsonb_path_query_array(?, '$.processes[*].stages[*]'))) AS s
                     WHERE s ->> 'id' = ? LIMIT 1), false)
           """,
           v.document,
           v.document,
           d.stage_id
         )}
    )
    |> Withdrawals.counted(work_item, moves)
    |> Repo.all()
    |> Enum.flat_map(fn {decision, gate_none} ->
      approval = %{
        user_id: decision.user_id,
        automatic: decision.automatic,
        gate_none: gate_none,
        stage_id: decision.stage_id,
        inserted_at: decision.inserted_at
      }

      for id <- decision.versions, do: {id, approval}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  ## Applying the runner's rules

  # `forced` is true where a person moved the work item into `stage`: the stage's own
  # condition then does not pass it over (`Runner`, `facts.forced`).
  defp enter_locked(work_item, version, stage, forced? \\ false) do
    # A stage entered again is no longer the stage that was passed over: its record of the
    # pass-over goes, and a new pass-over writes a new one. So do the records of the entries
    # a first attempt passed over. The records of entries passed over for a condition,
    # `{feedback: new}` among them, stay.
    Repo.delete_all(
      from s in Skip,
        where:
          s.work_item_id == ^work_item.id and s.stage_id == ^stage["id"] and
            s.take_in == ^work_item.take_in and
            (is_nil(s.workflow) or s.reason == "first_attempt_passed")
    )

    now = DateTime.utc_now()
    :ok = end_left(work_item, stage, now)

    # The event's place (`apply_outcome/7`) stores the time with the stage.
    {work_item, run} =
      apply_event(%{work_item | stage_entered_at: now}, version, stage, :enter, nil, %{
        forced: forced?
      })

    {pass_entered(work_item, version, stage), run}
  end

  # The work item after it entered `stage`: where that took it to the stage's gate, and
  # the change requests there are accepted already, they pass it at once
  # (`pass_when_accepted/1`). A row of another process than the taken-in one then ended
  # and started its `then`, so the work item is read at its taken-in row: the caller's
  # `process_then!/3` starts none again.
  defp pass_entered(%WorkItem{stage_id: id} = work_item, version, %{"id" => id} = stage) do
    case pass_accepted(work_item, version, stage) do
      {:passed, passed} -> if side?(passed), do: lock!(passed.id), else: passed
      :held -> work_item
    end
  end

  defp pass_entered(work_item, _version, _stage), do: work_item

  # The runs of the stage that the work item leaves for `stage` that still wait for a
  # machine end. One that a claim took goes on.
  defp end_left(%WorkItem{stage_id: left}, %{"id" => id}, _now) when left in [nil, id], do: :ok

  defp end_left(work_item, _stage, now), do: end_waiting_at(work_item, true, now)

  # Ends the runs at the stage of `work_item` that `which` keeps and that still wait for a
  # machine.
  defp end_waiting_at(%WorkItem{id: id, stage_id: left}, which, now \\ DateTime.utc_now()) do
    # Locked, as a claimed run may go back to the queue now (`Dispatches.end_left/2`). A
    # run whose row a claim holds is being claimed: it is passed over and goes on, so the
    # move never waits on the claim (`Apiary.Dispatches.Slots`).
    from(r in DispatchRun,
      where: r.work_item_id == ^id and r.stage_id == ^left,
      where: r.state in [:waiting, :claimed],
      where: ^which,
      order_by: r.id,
      lock: "FOR UPDATE SKIP LOCKED",
      select: r.id
    )
    |> Repo.all()
    |> Dispatches.end_waiting(now)

    :ok
  end

  # end_fact_runs/2 ends those of the runs `run_ids` of `work_item`, runs of a process's
  # start whose event is open no more (`Apiary.Facts.Starter.cleared/1`), that still wait
  # for a machine, inside the caller's transaction, which holds the work item: whether one
  # ended. One that a claim took, or is taking, goes on, as in `end_left/3`. A claim also
  # locks a waiting run that it looks at and passes over, as where another run holds its
  # place: that run stays in the queue, and the next event that changes a record of the
  # change request ends it. Such a run has run no session, so no row of its process ends
  # with it. A Start a run that waited for one starts (`read_named/1`).
  @doc false
  @spec end_fact_runs(WorkItem.t(), [Ecto.UUID.t()]) :: boolean
  def end_fact_runs(%WorkItem{id: id} = work_item, run_ids) do
    in_transaction!()
    ended? = end_start_runs(work_item, run_ids)
    if ended?, do: read_named(id)
    ended?
  end

  # `end_fact_runs/2` without the comments that wait.
  defp end_start_runs(%WorkItem{id: id}, run_ids) do
    ended =
      from(r in DispatchRun,
        where: r.id in ^run_ids and r.state == :waiting,
        order_by: r.id,
        lock: "FOR UPDATE SKIP LOCKED",
        select: r.id
      )
      |> Repo.all()
      |> Dispatches.end_waiting(DateTime.utc_now())

    # A row that such a run was to run again (`row_again!/5`) has nothing left to do.
    for %WorkItemProcess{} = row <-
          Repo.all(
            from p in WorkItemProcess,
              where: p.start_run_id in ^ended and is_nil(p.ended_at) and p.stage_state == :running
          ),
        side = at_row(Repo.get!(WorkItem, id), row),
        {:ok, version, stage} <- [placed(side)],
        do: end_row!(side, version, stage)

    ended != []
  end

  # `more` is facts of the run that ended, beside the stage's (`facts/3`). `by` is the
  # member who accepted an escalation, for the approval at a gate `none`; nil for none.
  # `:returned_runs` in `more` are the runs of other targets that return with `run_id`
  # (`with_targets/4`), and `:asked` the only targets in which the event queues runs, as
  # `asked_place/2` returns them.
  defp apply_event(work_item, version, stage, event, run_id \\ nil, more \\ %{}, by \\ nil) do
    {returned, more} = Map.pop(more, :returned_runs, [])
    {only, more} = Map.pop(more, :asked)
    facts = Map.merge(facts(work_item, version, stage), more)
    delete_first_attempt_skips(work_item, stage, event, facts)
    outcome = step(work_item, stage, event, facts)

    asked =
      if event == :answered and not Runner.feedback_entry?(stage, event, facts),
        do: asked_place(work_item, stage),
        else: only

    apply_outcome(
      work_item,
      version,
      stage,
      Map.merge(outcome, %{returned_runs: returned, asked: asked}),
      run_id,
      by
    )
  end

  # The place `{entry, loop_entry}` of the stage of `work_item`, which waits for answers,
  # with the targets whose newest run there, in any place of a stage with
  # `shared_run: true`, asked or reopened a question
  # (`Apiary.Explore.Questions.asking_runs/1`): the answers run that place again in those
  # targets alone (`queue!/5`). Nil where no run there asked one.
  defp asked_place(%WorkItem{stage_entry: entry, loop_entry: loop_entry} = work_item, stage)
       when is_integer(entry) do
    with {:ok, {_version, document}} <- Apiary.Explore.Questions.current(work_item),
         numbers = document |> Apiary.Explore.Questions.asking_runs() |> MapSet.to_list(),
         newest = newest_at(work_item, stage, entry, loop_entry),
         shared? = Processes.shared_run?(stage),
         asked =
           Repo.all(
             from r in Run,
               where: r.dispatch_run_id in ^Map.keys(newest) and r.number in ^numbers,
               select: r.dispatch_run_id
           ),
         asked = newest |> Map.take(asked) |> Map.values(),
         [_ | _] = targets <- Enum.filter(WorkItemTarget.run_targets(work_item), &(&1 in asked)) do
      {if(shared?, do: :stage, else: {entry, loop_entry}), targets}
    else
      _none -> nil
    end
  end

  defp asked_place(_work_item, _stage), do: nil

  # The newest run of each target of the taken-in row at the place `entry`, `loop_entry`
  # of `stage` in the take in, `%{run id => target id}`; of a stage with `shared_run:
  # true`, whose runs run every place, the newest run of the stage.
  defp newest_at(work_item, stage, entry, loop_entry) do
    at =
      if Processes.shared_run?(stage),
        do: true,
        else:
          dynamic(
            [d],
            d.stage_entry == ^entry and
              fragment("? IS NOT DISTINCT FROM ?", d.loop_entry, type(^loop_entry, :integer))
          )

    from(d in DispatchRun,
      where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
      where: is_nil(d.work_item_process_id) and d.stage_id == ^stage["id"],
      where: not is_nil(d.stage_entry),
      where: ^at,
      distinct: d.target_id,
      order_by: [asc: d.target_id, desc: d.attempt],
      select: {d.id, d.target_id}
    )
    |> Repo.all()
    |> Map.new()
  end

  # `mode` `:session`, for a step on a session of a shared run (`next_session/2`): a
  # workflow of the stage runs as the run's next session, `{:session, spec}` in place of a
  # run queued. The next stage's run is queued as for any mode.
  defp apply_outcome(work_item, version, stage, outcome, run_id, by, mode \\ :queue) do
    %{state: state, position: position, actions: actions} = outcome
    work_item = place!(work_item, version, stage, state, position)

    Enum.reduce(actions, {work_item, nil}, fn
      {:queue, spec}, {work_item, _run} when mode == :session ->
        {work_item, {:session, spec}}

      {:queue, spec}, {work_item, _run} ->
        queue!(work_item, version, stage, spec, Map.get(outcome, :asked))

      {:skip, spec}, {work_item, run} ->
        skip!(work_item, version, stage, spec)
        {work_item, run}

      {:skip_stage, spec}, {work_item, run} ->
        skip!(
          work_item,
          version,
          stage,
          Map.merge(spec, %{
            workflow: nil,
            entry: nil,
            loop_entry: nil,
            round: 1
          })
        )

        {work_item, run}

      {:escalate, cause, points}, {work_item, run} ->
        :ok = escalate!(work_item, version, stage, position, cause, points, run_id)
        {work_item, run}

      {:checks_failed, round, gaps}, {work_item, run} ->
        %Check{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          stage_id: stage["id"],
          process_version_id: version.id,
          round: round,
          gaps: gaps,
          inserted_at: DateTime.utc_now()
        }
        |> Repo.insert!()

        {work_item, run}

      :approve, {work_item, run} ->
        :ok = approve_none!(work_item, version, stage, by)
        {work_item, run}

      {:return, stage_id}, {work_item, _run} ->
        returned = [run_id | Map.get(outcome, :returned_runs, [])]
        returned!(work_item, returned, stage_id, version, stage, position)
        :ok = runner_move!(work_item, version, stage["id"], stage_id)
        enter_locked(work_item, version, Processes.run_stage(version, stage_id))

      :advance, {work_item, _run} ->
        advance(work_item, version, stage)
    end)
  end

  # A gate `none` records the approval of the stage's newest outputs that a workflow of the
  # stage wrote (`newest_outputs/2`): with no member, `automatic`, when the stage passed its
  # gate; with the member `by` who accepted the escalation that ended the stage. The accept
  # approves the newest such versions that exist, as the stage's checks did not run. It
  # also records the versions of the types the process delivers (`delivered_versions/4`),
  # as a person's approval does, so that a later stage reads them. A
  # version with a `decision` is left out: only a person's approval at a gate lists it. The
  # versions of a type delivered after the gate are sent
  # (`Apiary.Artifacts.Delivery.approved/2`); a file of one that cannot be read raises
  # `Apiary.Stages.DeliveryUnreadable`, and the caller's transaction rolls back. So does a
  # questions file that cannot be read, with `Apiary.Stages.QuestionsUnreadable`
  # (`links_read!/1`): its change records say which versions have a `decision`.
  defp approve_none!(work_item, version, stage, by) do
    artifacts = work_item |> Artifacts.list() |> links_read!()

    versions =
      for v <- passed_versions(work_item, version, stage, artifacts),
          not linked?(v),
          do: v.public_id

    %GateDecision{
      public_id: PublicId.generate(GateDecision.prefix()),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: stage["id"],
      process_version_id: version.id,
      user_id: by,
      automatic: is_nil(by),
      kind: :approve,
      take_in: work_item.take_in,
      versions: versions,
      inserted_at: DateTime.utc_now()
    }
    |> PublicId.Insert.insert!()

    case Delivery.approved(work_item, versions) do
      :ok -> :ok
      {:error, :store_unavailable} -> raise Apiary.Stages.DeliveryUnreadable
    end
  end

  # The run whose end returned the work item to the stage `stage_id` keeps it, with the
  # sequence position `entry` of the workflow entry that returned it, so the stage runner
  # counts each entry's returns (`returns/3`). A session of a shared run returns at its
  # entry, which is not the run's `stage_entry`. A return from a loop's body keeps the
  # loop's position; the body's entry is read from the run (`returned_places/1`). A
  # person's Request changes has no run, and counts none. The `then` of another process has
  # no `stage`, and a `position` only where its verdict has a `go_back` point
  # (`then_move!/5`): it counts for none (`returns/3`). The runs of other targets that did
  # not pass with it (`with_targets/4`) return with it, at the same time: one return
  # (`stage_targets/3`). Each such run of a shared run returns at its place.
  defp returned!(_work_item, [nil | _others], _stage_id, _version, _stage, _position), do: :ok

  defp returned!(work_item, [first | _others] = run_ids, stage_id, version, stage, position) do
    now = DateTime.utc_now()

    for run_id <- run_ids do
      run = Repo.get!(DispatchRun, run_id)

      at =
        if run_id != first and shared_stage(run),
          do: work_item |> at_run_place(run) |> position(stage),
          else: position

      entry = at && entry_in_run(run, version, stage, at)

      run
      |> Ecto.Changeset.change(
        if(entry, do: [returned_entry: entry], else: []) ++
          [returned_to: stage_id, returned_at: now]
      )
      |> Repo.update!()
    end

    :ok
  end

  # The sequence position of `position`, a place in `stage` of `version`, in the version
  # `run` ran under, as `returns/3` reads it.
  defp entry_in_run(%DispatchRun{process_version_id: id}, version, stage, position) do
    at = {position.entry, position.loop_entry}

    with %{id: other} = ran <- recorded_version(id, version),
         true <- other != version.id,
         %{} = ran_stage <- Processes.run_stage(ran, stage["id"]),
         {entry, _loop_entry} <- Place.find(ran_stage, at, Place.workflow(stage, at)) do
      entry
    else
      _same -> position.entry
    end
  end

  # The move the stage runner writes where no person moved the work item: a run's return
  # and a return of Request changes, out of `from` to `to` (the person stays on the
  # request for changes), and a take in again, out of the stage the work item was in to
  # the first stage. It is `automatic`, with no member, so that the notes and the inputs
  # of a move leave it out (`Apiary.Stages.Notes`, `departures/2`); it counts only for
  # what a move back withdraws (`Apiary.Stages.Withdrawals`). It is written before the
  # stage is entered, so an approval the entry writes comes after it. A first take in, with
  # no stage to leave, writes none.
  defp runner_move!(_work_item, _version, nil, _to), do: :ok

  defp runner_move!(work_item, version, from, to) do
    %GateDecision{
      public_id: PublicId.generate(GateDecision.prefix()),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: from,
      process_version_id: version.id,
      automatic: true,
      kind: :move,
      take_in: work_item.take_in,
      to_stage_id: to,
      left_stage_entered_at: work_item.stage_entered_at,
      inserted_at: DateTime.utc_now()
    }
    |> PublicId.Insert.insert!()

    :ok
  end

  @doc """
  held_entries/3 is, for each stage of `stage_ids` in the version the work item is in, the
  places of its workflow entries whose condition is not met now (`Runner.unmet/3`), read
  from today's data as the stage runner reads them at the stage (`condition_facts/7`): a
  `MapSet` of `{stage_id, entry, loop_entry}`, `loop_entry` nil outside a loop. Every
  entry of a loop whose own condition is not met is in it. A condition on a track is
  left out: a page draws each track's entries apart. A work item that is not placed has
  none. A stage with no condition but on a track reads nothing.

  `read` has what the caller already read, which it does not read again: `artifacts`
  (`Apiary.Artifacts.list/1`), and `status/2`'s `read`, its `approvals` and the condition
  `facts` of the work item's stage.
  """
  @spec held_entries(WorkItem.t(), [String.t()], map) :: MapSet.t()
  def held_entries(%WorkItem{} = work_item, stage_ids, read \\ %{}) do
    with [_ | _] <- stage_ids,
         {:ok, version, _stage} <- placed(work_item) do
      stages =
        for id <- stage_ids, stage = Processes.run_stage(version, id), stage != nil, do: stage

      conditioned = Enum.filter(stages, &conditioned?/1)

      artifacts =
        if conditioned != [],
          do: Map.get_lazy(read, :artifacts, fn -> Artifacts.list(work_item) end)

      approvals =
        if conditioned != [],
          do: Map.get_lazy(read, :approvals, fn -> approvals_by_version(work_item) end)

      for stage <- conditioned,
          facts = held_facts(work_item, version, stage, artifacts, approvals, read),
          place <- held_places(stage, facts),
          into: MapSet.new(),
          do: Tuple.insert_at(place, 0, stage["id"])
    else
      _none -> MapSet.new()
    end
  end

  # The condition facts of `stage`: those `status/2` read for the work item's stage, else
  # read now, with no track, which `held_places/2` leaves out.
  defp held_facts(work_item, version, stage, artifacts, approvals, read) do
    id = stage["id"]

    case read do
      %{facts: {^id, facts}} ->
        facts

      _other ->
        condition_facts(work_item, version, stage, artifacts, false, approvals, track: nil)
    end
  end

  # Whether an entry or a loop of `stage` has a condition but on a track.
  defp conditioned?(stage) do
    Enum.any?(stage["sequence"] || [], fn
      %{"loop" => %{"body" => body}} = item ->
        condition?(item) or Enum.any?(body, &condition?/1)

      item ->
        condition?(item)
    end)
  end

  defp condition?(item), do: off_track(item) |> Map.take(["when", "unless"]) |> map_size() > 0

  defp held_places(stage, facts) do
    for {item, i} <- Enum.with_index(stage["sequence"] || []),
        place <- held_at(item, i, facts),
        do: place
  end

  defp held_at(%{"loop" => %{"body" => body}} = item, i, facts) do
    held? = Runner.unmet(off_track(item), facts) != nil

    for {entry, j} <- Enum.with_index(body),
        held? or Runner.unmet(off_track(entry), facts, {i, j, entry["workflow"]}) != nil,
        do: {i, j}
  end

  defp held_at(%{"workflow" => workflow} = item, i, facts) do
    if Runner.unmet(off_track(item), facts, {i, nil, workflow}) != nil,
      do: [{i, nil}],
      else: []
  end

  defp held_at(_item, _i, _facts), do: []

  # The item without its conditions on a track.
  defp off_track(item) do
    Enum.reduce(["when", "unless"], item, fn kind, item ->
      case item do
        %{^kind => %{"track" => _id}} -> Map.delete(item, kind)
        item -> item
      end
    end)
  end

  @doc """
  gate_approved?/2 is whether an approval at the gate of the stage `stage_id` passed it in
  the work item's current take in: a member's, or one a gate `none` recorded.
  """
  @spec gate_approved?(WorkItem.t(), String.t()) :: boolean
  def gate_approved?(%WorkItem{id: id, take_in: take_in}, stage_id) when is_binary(stage_id) do
    Repo.exists?(
      from d in GateDecision,
        where:
          d.work_item_id == ^id and d.stage_id == ^stage_id and d.kind == :approve and
            d.take_in == ^take_in
    )
  end

  ## Tracks

  @doc """
  track/1 is the id of the track `work_item` is on: the track of its newest approval, or move
  forward past a gate, that has one and still counts, at any stage, made in its current take
  in, or nil where none chose a track (a process with no tracks, or no approval yet). A later
  approval with another track changes it. A move back that withdraws that decision
  (`Apiary.Stages.Withdrawals`) leaves the track of the newest older one that counts, or
  none. A work item taken in again starts with none.
  """
  @spec track(WorkItem.t()) :: String.t() | nil
  def track(%WorkItem{} = work_item), do: track_of(track_decisions(work_item))

  defp track_of([%{track: track} | _older]), do: track
  defp track_of([]), do: nil

  # input_track/2 is the `track` of the inputs of the run of the queue `run` of
  # `work_item` (`Apiary.Dispatches.Inputs.explore/4`): the work item's track
  # (`track/1`) for a run of any stage but Explore's, nil for a run of Explore's stage,
  # whose input schema has no `track`, and for a work item with no track. A run of
  # Explore's stage is a run of Explore (`explore_run?/1`), which covers a run with no
  # stage, or a run of a later workflow in the first stage of the run's process version
  # (`dispatch_runs.process_version_id`, `explore_stage_in/1`), as `explore_at_queue/4`
  # places it, so a version made current after the claim changes nothing for the run. Only
  # a run with no process version is placed in the work item's (`explore_stage_id/1`).
  @doc false
  @spec input_track(DispatchRun.t(), WorkItem.t()) :: String.t() | nil
  def input_track(%DispatchRun{} = run, %WorkItem{} = work_item) do
    if explore_stage_run?(run, work_item), do: nil, else: track(work_item)
  end

  defp explore_stage_run?(%DispatchRun{stage_id: stage_id} = run, work_item) do
    explore_run?(run) or
      (is_binary(stage_id) and stage_id == run_explore_stage_id(run, work_item))
  end

  defp run_explore_stage_id(%DispatchRun{process_version_id: id}, _work_item) when is_binary(id),
    do: explore_stage_in(Processes.get_version!(id))

  defp run_explore_stage_id(%DispatchRun{}, work_item), do: explore_stage_id(work_item)

  # The approvals and moves of the work item that have a track and count
  # (`Apiary.Stages.Withdrawals`), newest first: each `track`, the `stage_id` the decision
  # was made at, the `process_version_id` it was made under and, for a switch, the
  # `escalation_id` it resolves; `[]` for none. `moves` are moves an act would write
  # (`Apiary.Stages.Withdrawals.counted/3`).
  defp track_decisions(work_item, moves \\ [])
  defp track_decisions(%WorkItem{take_in: nil}, _moves), do: []

  defp track_decisions(%WorkItem{id: id} = work_item, moves) do
    from(d in GateDecision,
      as: :decision,
      where: d.work_item_id == ^id and d.kind in [:approve, :move] and not is_nil(d.track),
      order_by: [desc: d.inserted_at, desc: d.id],
      select: %{
        track: d.track,
        stage_id: d.stage_id,
        escalation_id: d.escalation_id,
        process_version_id: d.process_version_id
      }
    )
    |> Withdrawals.counted(work_item, moves)
    |> Repo.all()
  end

  @doc """
  offered_tracks/1 is the tracks the gate of `work_item`'s stage offers, in the gate's
  order, each `%{id, name, description, hint}` as the process declares it (`description`
  and `hint` nil for none). A track that skips a stage the work item already entered in its current take in is
  left out (`track_offers/2`). `[]` where the gate offers none, the process declares no
  tracks, or the work item is in no stage.
  """
  @spec offered_tracks(WorkItem.t()) :: [
          %{
            id: String.t(),
            name: String.t(),
            description: String.t() | nil,
            hint: String.t() | nil
          }
        ]
  def offered_tracks(%WorkItem{} = work_item) do
    case placed(work_item) do
      {:ok, version, stage} -> track_offers(work_item, version, stage).offered
      :not_placed -> []
    end
  end

  @doc """
  switch_tracks/1 is the tracks that an escalation of `work_item` offers a switch to, each
  `%{id, name, description, gate}`: the other tracks of the gate that recorded
  the track the work item is on (`track/1`), where that gate offers tracks, the work item is
  not on its first track, and the gate is before the work item's stage, less each track that
  skips a stage the work item already entered in its take in. `gate` is the name
  of that gate's stage. `[]` otherwise, and where the work item is in no stage. A work item
  offered a switch is offered no accept (`resolve_escalation/5`).
  """
  @spec switch_tracks(WorkItem.t()) :: [
          %{
            id: String.t(),
            name: String.t(),
            description: String.t() | nil,
            gate: String.t()
          }
        ]
  def switch_tracks(%WorkItem{} = work_item) do
    with {:ok, version, stage} <- placed(work_item),
         {gate, others} <- switch_offers(work_item, version, stage) do
      for track <- others, do: Map.put(track, :gate, gate["name"])
    else
      _none -> []
    end
  end

  @doc false
  # offered_tracks/2 is `offered_tracks/1` for a caller that has read the work item's
  # process version (`Apiary.Processes.version_for/1`): it reads no version.
  @spec offered_tracks(WorkItem.t(), Processes.Version.t()) :: [
          %{
            id: String.t(),
            name: String.t(),
            description: String.t() | nil,
            hint: String.t() | nil
          }
        ]
  def offered_tracks(%WorkItem{} = work_item, version),
    do: track_offers(work_item, version).offered

  @doc false
  # track_offers/2 is the tracks the gate of `work_item`'s stage in `version` offers, in the
  # gate's order: `offered`, those the work item may take (`offered_tracks/2`), and
  # `skipped`, each `%{id, name, stage}` that skips a stage the work item already entered in
  # its current take in, with the name of the first such stage. Both are `[]` where the
  # gate offers none or the work item is in no stage.
  @spec track_offers(WorkItem.t(), Processes.Version.t()) :: %{
          offered: [
            %{
              id: String.t(),
              name: String.t(),
              description: String.t() | nil,
              hint: String.t() | nil
            }
          ],
          skipped: [%{id: String.t(), name: String.t(), stage: String.t()}]
        }
  def track_offers(%WorkItem{stage_id: stage_id} = work_item, version)
      when is_binary(stage_id) do
    case Processes.run_stage(version, stage_id) do
      nil -> %{offered: [], skipped: []}
      stage -> track_offers(work_item, version, stage)
    end
  end

  def track_offers(%WorkItem{}, _version), do: %{offered: [], skipped: []}

  defp track_offers(work_item, version, stage) do
    tracks = gate_tracks(version, stage)
    skipping = skipping(work_item, version, stage, Enum.map(tracks, & &1.id))

    %{
      offered: Enum.reject(tracks, &Map.has_key?(skipping, &1.id)),
      skipped:
        for(
          %{id: id, name: name} <- tracks,
          stage_name = skipping[id],
          do: %{id: id, name: name, stage: stage_name}
        )
    }
  end

  # The tracks among `ids`, offered at the gate of `stage`, that skip a stage the work item
  # entered in its current take in, each with the name of the first such stage after
  # `stage` in `version`. A take in again chooses afresh: the stages of an earlier take in
  # do not count. The entered stages are read only where `ids` has a track.
  defp skipping(_work_item, _version, _stage, []), do: %{}

  defp skipping(work_item, version, stage, ids) do
    entered = entered_stage_ids(work_item)

    later =
      process_stages(version, stage)
      |> Enum.drop_while(&(&1["id"] != stage["id"]))
      |> Enum.drop(1)
      |> Enum.filter(&MapSet.member?(entered, &1["id"]))

    for id <- ids,
        name = Enum.find_value(later, &(skips?(&1, id) && &1["name"])),
        into: %{},
        do: {id, name}
  end

  # Whether the stage's track condition passes the stage over on the track `track`
  # (`Runner.unmet/2` on its `when` and `unless` with a track). A condition on an input is
  # not read: the track does not decide it.
  defp skips?(stage, track) do
    conditions = %{
      "when" => track_condition(stage["when"]),
      "unless" => track_condition(stage["unless"])
    }

    Runner.unmet(conditions, %{track: track}) != nil
  end

  defp track_condition(%{"track" => id} = condition) when is_binary(id), do: condition
  defp track_condition(_condition), do: nil

  # The ids of the stages the work item entered in its current take in: its stage, and the
  # stage of each run and of each decision of the take in. A move's target is not read: the
  # runner may pass it over, and a stage that a move enters is the work item's stage until a
  # run or a decision leaves it. The stage that an automatic move left is not read: a take
  # in again writes one out of the stage of the take in before, and a run's return or a
  # return of Request changes leaves a run or a request for changes in the stage it left. A
  # decision that a move back withdrew still counts (`Apiary.Stages.Withdrawals` is not
  # read): the work item went through its stage all the same.
  defp entered_stage_ids(%WorkItem{id: id, take_in: take_in, stage_id: current})
       when is_binary(id) and is_integer(take_in) do
    runs =
      Repo.all(
        from d in DispatchRun,
          where: d.work_item_id == ^id and d.take_in == ^take_in and not is_nil(d.stage_id),
          distinct: true,
          select: d.stage_id
      )

    decisions =
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^id and d.take_in == ^take_in,
          select: {d.kind, d.automatic, d.stage_id}
      )

    left = for {kind, automatic, from} <- decisions, kind != :move or not automatic, do: from

    MapSet.new(for(stage_id <- [current | runs ++ left], is_binary(stage_id), do: stage_id))
  end

  defp entered_stage_ids(%WorkItem{stage_id: current}),
    do: MapSet.new(for(stage_id <- [current], is_binary(stage_id), do: stage_id))

  defp gate_tracks(version, stage) do
    declared = Map.new(version.document["tracks"] || [], &{&1["id"], &1})

    for id <- stage["gate"]["tracks"] || [], track = declared[id] do
      %{id: id, name: track["name"], description: track["description"], hint: track["hint"]}
    end
  end

  @doc """
  proposed_track/1 is the track that the runs of `work_item`'s stage proposed since the
  work item last entered the stage (`work_item_processes.stage_entered_at`; all the runs
  of the take in for a work item with none): the `track.id` of the newest `verdict` named
  `main` with a track that any of those runs pushed from a workflow that judges in that
  run's harness. A verdict that a workflow with `judges: false` pushed proposes no track.
  nil where the stage has no such run, no run pushed such a verdict with a track, or the
  artifact store cannot be read. The track is not checked against the gate:
  `chosen_track/3` does that, and refuses the approval where the store cannot be read.
  """
  @spec proposed_track(WorkItem.t(), [Artifacts.Artifact.t()] | nil) :: String.t() | nil
  def proposed_track(%WorkItem{} = work_item, artifacts \\ nil) do
    case proposed_track_with_reason(work_item, artifacts) do
      %{id: id} -> id
      nil -> nil
    end
  end

  @doc false
  # proposed_track_with_reason/2 is `proposed_track/2` with the reason that the same verdict
  # gives for the track (`track.reason`): `%{id:, reason:}`, `reason` nil where the verdict
  # has none or a blank one; nil where `proposed_track/2` is nil. `artifacts`, the work
  # item's artifacts (`Apiary.Artifacts.list/1`) where the caller has read them, spare that
  # read.
  @spec proposed_track_with_reason(WorkItem.t(), [Artifacts.Artifact.t()] | nil) ::
          %{id: String.t(), reason: String.t() | nil} | nil
  def proposed_track_with_reason(%WorkItem{} = work_item, artifacts \\ nil) do
    case proposal(work_item, artifacts) do
      {:ok, found} -> found
      {:error, :store_unavailable} -> nil
    end
  end

  # `{:ok, %{id:, reason:}}` or `{:ok, nil}` for the track proposed; `{:error,
  # :store_unavailable}` where a verdict's file cannot be read from the store. A verdict
  # version whose workflow (`artifact_versions.workflow`) does not judge in its run's
  # harness (`judges?/2`) proposes none: no person checks such a run's verdict. Nor does a
  # version of a run that stopped after it (`run_stop/2`), or that a member cancelled
  # while it runs, or of a shared run whose newest reported session failed or was
  # cancelled, as its verdict does not count. A version that a `:list` session stored
  # proposes none either (`counted_verdict_versions/1`).
  defp proposal(work_item, artifacts \\ nil)

  defp proposal(%WorkItem{stage_id: stage_id} = work_item, artifacts) when is_binary(stage_id) do
    runs =
      from d in DispatchRun,
        left_join: r in subquery(Run.registered()),
        on: r.dispatch_run_id == d.id,
        left_join: h in Apiary.Harnesses.RunHarness,
        on: h.dispatch_run_id == d.id,
        where:
          d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in and
            d.stage_id == ^stage_id,
        # Each field by name: `map/2` on a subquery reads a timestamp untyped, as a
        # NaiveDateTime, which `Run.cancel_requested?/1` does not take.
        select:
          {d.id, h.non_judging_workflows, d.end_cause,
           %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}

    runs =
      case work_item.stage_entered_at do
        nil -> runs
        entered -> from d in runs, where: d.inserted_at >= ^entered
      end

    runs = Repo.all(runs)
    ids = Enum.map(runs, &elem(&1, 0))
    sessions = session_rows_by_dispatch_run(ids)
    spans = list_spans(ids)

    # Each id of the stage's runs that did not stop, with the workflows that do not judge
    # in its harness. A version's `run_id` is that of the run of the queue.
    non_judging =
      for {dispatch_run_id, names, end_cause, registered} <- runs,
          rows = sessions |> Map.get(dispatch_run_id, []) |> Enum.reverse(),
          is_nil(sessions_stop(rows, end_cause, registered)),
          into: %{},
          do: {dispatch_run_id, names}

    # The versions are newest first: the first with a track is the newest, and the rest are
    # not read.
    (artifacts || Artifacts.list(work_item))
    |> Stream.filter(&(&1.type == "verdict" and &1.name == "main"))
    |> Stream.flat_map(& &1.versions)
    |> Stream.filter(fn version ->
      case Map.fetch(non_judging, version.run_id) do
        {:ok, names} ->
          judges?(version.workflow, names) and
            not listed?(version.number, spans[version.run_id])

        :error ->
          false
      end
    end)
    |> Enum.reduce_while({:ok, nil}, fn version, found ->
      case Artifacts.stored_json(version) do
        {:ok, %{"track" => %{"id" => id} = track}} when is_binary(id) ->
          {:halt, {:ok, %{id: id, reason: track_reason(track["reason"])}}}

        {:ok, _none} ->
          {:cont, found}

        {:error, :store_unavailable} = unavailable ->
          {:halt, unavailable}
      end
    end)
  end

  defp proposal(%WorkItem{}, _artifacts), do: {:ok, nil}

  defp track_reason(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> nil
      reason -> reason
    end
  end

  defp track_reason(_reason), do: nil

  # The track an approval at `stage`'s gate records: the `track` of `opts` where the gate
  # offers it, else `{:error, {:track_not_offered, track}}`; a track that skips a stage the
  # work item already entered in its current take in (`skipping/4`) is
  # `{:error, {:track_skips_entered, track_name, stage_name}}`. With no `track`: the track
  # the stage's runs proposed (`proposed_track/1`) where the gate offers it, else the track
  # the work item is on (`track/1`) where the gate offers it, else the gate's first track,
  # else nil, each leaving out a track that skips such a stage. A gate that offers none
  # refuses a track that `opts` names and records none otherwise. Where a verdict of the
  # stage cannot be read from the artifact store, the choice is
  # `{:error, :store_unavailable}`: no track is guessed.
  defp chosen_track(work_item, version, stage, opts) do
    offered = for id <- stage["gate"]["tracks"] || [], do: id
    skipping = skipping(work_item, version, stage, offered)
    allowed = Enum.reject(offered, &Map.has_key?(skipping, &1))

    case Keyword.get(opts, :track) do
      nil ->
        with {:ok, found} <- proposal(work_item) do
          proposed = found && found.id
          current = track(work_item)

          {:ok,
           cond do
             proposed in allowed -> proposed
             current in allowed -> current
             true -> List.first(allowed)
           end}
        end

      track when is_binary(track) ->
        cond do
          track not in offered ->
            {:error, {:track_not_offered, track}}

          stage_name = skipping[track] ->
            {:error, {:track_skips_entered, track_name(version, track), stage_name}}

          true ->
            {:ok, track}
        end

      _other ->
        {:error, :invalid}
    end
  end

  # The next stage of the version after `stage`, entered; after the last, the stage is
  # done and the work item closes.
  defp advance(work_item, version, stage) do
    case next_stage(version, stage) do
      nil -> {finish(work_item, version, stage), nil}
      next -> enter_locked(work_item, version, next)
    end
  end

  # The stages of the process of `version` that has `stage`, in order: all the stages of a
  # v1 document, [] where no process has it.
  defp process_stages(%{document: %{"stages" => stages}}, _stage), do: stages

  defp process_stages(version, stage),
    do: Processes.run_stages(Processes.process_of(version, stage["id"]) || %{})

  # The stage of the version after `stage` in its process; nil after the process's last.
  defp next_stage(version, stage) do
    stages = process_stages(version, stage)
    index = Enum.find_index(stages, &(&1["id"] == stage["id"]))
    Enum.at(stages, index + 1)
  end

  # The last stage is done: in the same transaction the instance closes the work item,
  # which the caller holds, and `stage_state` stays `:done` (`Apiary.WorkItems.Finished`).
  # The close ends the other processes as it ends them: their runs that wait or are
  # claimed end, a run handed over goes on to an end that steps nothing, as the work item
  # is no longer live (`run_ended/1`), and their questions are resolved. The step tells
  # the workspace's queue once it commits (`told/1`). The last stage of a process other
  # than the taken-in one ends that process's row alone (`end_row!/3`).
  defp finish(work_item, version, stage) do
    if side?(work_item),
      do: end_row!(work_item, version, stage),
      else: close_finished(work_item, version, stage)
  end

  # The row of a process other than the taken-in one that `work_item` carries ends, done
  # at its place in `stage`, and its open escalation closes: a new start of the process
  # makes a new row, and a fact or a Start a run on a comment that waited for the end
  # starts one (`Apiary.Facts.Starter.row_ended/1`, `read_named/1`).
  defp end_row!(work_item, version, stage) do
    work_item = place!(work_item, version, stage, :done, position(work_item, stage))
    :ok = close_open(work_item, :close, nil, nil)
    now = DateTime.utc_now()

    {1, _rows} =
      Repo.update_all(from(p in WorkItemProcess, where: p.id == ^work_item.process_row_id),
        set: [ended_at: now, updated_at: now]
      )

    _started = Apiary.Facts.Starter.row_ended(work_item.id)
    _told = read_named(work_item.id)
    work_item
  end

  defp close_finished(work_item, version, stage) do
    work_item = place!(work_item, version, stage, :done, position(work_item, stage))
    now = DateTime.utc_now()

    # The close ends the taken-in process, at its last stage; a take in again starts it
    # anew.
    {:ok, _workspace_ids} =
      WorkItems.close_locked([work_item], {:instance, "last_stage_done"}, now)

    %{work_item | state: :closed, closed_at: now}
  end

  # The facts the stage runner steps on (`Runner.step/4`). `read` has what the caller has
  # read already: `artifacts` (`Artifacts.list/1`), `approvals`
  # (`approvals_by_version/1`) and `conditions`, the condition facts (`condition_facts/7`)
  # read with `strict`, which is true by default; a page reads them with false, so the
  # read does not raise. `approving` is the ids of the stages that an act would approve
  # before this step, whose notes the condition facts read as closed (`open_notes/2`);
  # `track` is the track the act would record, which they read in place of `track/1`;
  # `withdrawn_by` is the stages its moves go to (`withdrawn_by/2`); `accepted` is the
  # numbers of the findings it accepts, which read as closed. A strict read raises
  # `Apiary.Stages.QuestionsUnreadable` where the newest questions cannot be read.
  defp facts(work_item, version, stage, read \\ []) do
    # The whole row: `Apiary.Processes.workflow_declaration/2` reads its stack.
    workspace = Repo.get!(Workspace, work_item.workspace_id)
    artifacts = Keyword.get_lazy(read, :artifacts, fn -> Artifacts.list(work_item) end)

    declarations =
      Map.new(Runner.workflows(stage), &{&1, Processes.workflow_declaration(workspace, &1)})

    moves = moves_of(read, version)

    # Read once per event: the outputs' checks and the runner both use it.
    approvals =
      Keyword.get_lazy(read, :approvals, fn -> approvals_by_version(work_item, moves) end)

    strict? = Keyword.get(read, :strict, true)

    # The version of each input and of each condition's input may be one that a run's
    # change record links (`read_version/7`), so a strict read refuses a questions file
    # that cannot be read, as it refuses an unreadable verdict.
    if strict?, do: links_read!(artifacts)

    blocking =
      for %{severity: "blocking"} = finding <-
            Findings.open(work_item, stage["id"], read[:target_id]),
          finding.number not in Keyword.get(read, :accepted, []),
          do: finding

    conditions =
      Keyword.get_lazy(read, :conditions, fn ->
        condition_facts(work_item, version, stage, artifacts, strict?, approvals, read)
      end)

    Map.merge(conditions, %{
      missing_inputs:
        for(
          %{required: true, version: nil, type: type} <-
            inputs(work_item, version, stage, artifacts, conditions, approvals, moves),
          do: type
        ),
      undeclared:
        undeclared(
          workspace,
          Map.take(declarations, Runner.workflows_met(stage, conditions))
        ),
      declarations: declarations,
      failed_checks:
        missing(outputs(work_item, version, stage, artifacts, conditions, approvals)),
      machine: version.document["machine"],
      test: work_item.test,
      earlier: earlier_names(version, stage),
      returns: returns(work_item, version, stage),
      open_blocking: for(%{number: number} <- blocking, do: number),
      open_findings: with_severity(blocking, Findings.texts(blocking)),
      limit_findings: with_severity(blocking, Findings.texts(blocking, true)),
      shared_run: newest_run_shared?(work_item, stage),
      levels:
        if(Processes.shared_run?(stage), do: Processes.declared_access(workspace), else: %{})
    })
  end

  # Each of `findings` as a stop lists it (`Apiary.Stages.Points.finding/0`): its severity
  # and its text in `texts` (`Apiary.Findings.texts/2`), in their order.
  defp with_severity(findings, texts),
    do: for({f, text} <- Enum.zip(findings, texts), do: %{severity: f.severity, text: text})

  # Whether the newest run of `stage` in the work item's take in ran the stage's workflows
  # as sessions of one run (`shared_stage/1`): false for a stage without `shared_run:
  # true`, and for a stage with no run in the take in.
  defp newest_run_shared?(%WorkItem{id: id, take_in: take_in}, stage)
       when is_binary(id) and is_integer(take_in) do
    Processes.shared_run?(stage) and
      case Repo.one(
             from d in DispatchRun,
               where: d.work_item_id == ^id and d.take_in == ^take_in,
               where: d.stage_id == ^stage["id"] and is_nil(d.list_entry_id),
               order_by: [desc: d.attempt, desc: d.inserted_at],
               limit: 1
           ) do
        nil -> false
        run -> shared_stage(run) != nil
      end
  end

  defp newest_run_shared?(_work_item, _stage), do: false

  # The stages of the version before `stage` in its process, in order.
  defp earlier_stages(version, stage),
    do: version |> process_stages(stage) |> Enum.take_while(&(&1["id"] != stage["id"]))

  # The name of each stage before `stage`, by its id: the runner's `facts.earlier`.
  defp earlier_names(version, stage),
    do: Map.new(earlier_stages(version, stage), &{&1["id"], &1["name"]})

  # The runs of `stage` in the work item's take in that the workflow entry at the work
  # item's position returned (`returned!/3`), outside a loop or in a loop's body; 0 at an
  # entry with no return key. A run
  # counts where its entry, in the process version it ran under, holds the workflow of the
  # work item's entry: the same entry under `version`, and the same workflow under another
  # version, so a workflow that a version moved keeps its count and another workflow at
  # its old place starts from 0. In a loop's body the entry is the body's entry: two
  # entries of one loop count apart (`returned_places/1`). Only the returns after the
  # newest escalation of the stage
  # that a member resolved in the take in count (`answered_at/2`): after an answer, the
  # entry has its full limit again. Each target counts its runs' returns: the count is
  # that of the target with the most.
  defp returns(work_item, version, stage) do
    with %{entry: entry, loop_entry: loop_entry} <- position(work_item, stage),
         true <- work_item.stage_id == stage["id"],
         %{"return" => %{}, "workflow" => workflow} <- placed_entry(stage, entry, loop_entry) do
      rows =
        from(d in DispatchRun,
          where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
          where: d.stage_id == ^stage["id"] and not is_nil(d.returned_entry),
          # A run of a process's start is queued at this stage, and is none of its entries.
          where: is_nil(d.list_entry_id),
          select: {{d.id, d.process_version_id, d.returned_entry, d.loop_entry}, d.target_id}
        )
        |> after_answer(answered_at(work_item, stage))
        |> Repo.all()

      rows
      |> Enum.map(&elem(&1, 0))
      |> returned_places()
      |> Enum.zip(rows)
      |> Enum.filter(fn {{version_id, at, loop_at}, _row} ->
        returned_from?(version_id, {at, loop_at}, version, stage, {entry, loop_entry}, workflow)
      end)
      |> Enum.frequencies_by(fn {_place, {_run, target_id}} -> target_id end)
      |> Map.values()
      |> Enum.max(fn -> 0 end)
    else
      _other -> 0
    end
  end

  # Where each returning run returned, `{process_version_id, entry, loop_entry}`, from the
  # rows `{id, process_version_id, returned_entry, loop_entry}` of `returns/3`. The run
  # keeps the sequence position (`returned_entry`); the place in a loop's body, nil outside
  # one, is that of the last session of the stage in a shared run (`Apiary.Stages.Session`),
  # which is the session that returned, and of the run for any other run, which ran one entry.
  defp returned_places(rows) do
    ids = for {id, _version_id, _at, _loop_at} <- rows, do: id

    ended_in =
      from(s in Session,
        where: s.dispatch_run_id in ^ids and s.sequence >= 1 and s.source == :stage,
        distinct: s.dispatch_run_id,
        order_by: [asc: s.dispatch_run_id, desc: s.sequence],
        select: {s.dispatch_run_id, s.loop_entry}
      )
      |> Repo.all()
      |> Map.new()

    for {id, version_id, at, loop_at} <- rows,
        do: {version_id, at, Map.get(ended_in, id, loop_at)}
  end

  # The workflow entry of `stage` at the sequence position `at` and, in a loop, the body
  # position `loop_at`; nil where the stage has a loop at `at` and `loop_at` is nil, or a
  # workflow there and `loop_at` is a number.
  defp placed_entry(stage, at, loop_at) do
    case {Enum.at((stage || %{})["sequence"] || [], at), loop_at} do
      {%{"workflow" => _name} = entry, nil} -> entry
      {%{"loop" => %{"body" => body}}, j} when is_integer(j) -> Enum.at(body, j)
      _other -> nil
    end
  end

  defp after_answer(query, nil), do: query
  defp after_answer(query, at), do: from(d in query, where: d.returned_at > ^at)

  # When a member last resolved an escalation of `stage` in the work item's take in; nil for
  # none. One with the resolution `close` is no answer: another process, a new take in or a
  # new escalation closed it, or the work item ended (`decided_at/1`). A question of runs of processes that start besides at take
  # in, alone, is no escalation of the stage.
  defp answered_at(%WorkItem{id: id, taken_in_at: taken_in_at}, stage) do
    from(e in Escalation,
      where: e.work_item_id == ^id and e.stage_id == ^stage["id"],
      where: not is_nil(e.resolved_at) and e.resolution != :close,
      select: {e.resolved_at, e.points}
    )
    |> then(&if(taken_in_at, do: from(e in &1, where: e.resolved_at >= ^taken_in_at), else: &1))
    |> Repo.all()
    |> Enum.reject(fn {_at, points} -> Points.side_workflow?(points) end)
    |> Enum.map(&elem(&1, 0))
    |> latest()
  end

  defp returned_from?(version_id, {at, loop_at} = place, version, stage, entry, workflow) do
    case recorded_version(version_id, version) do
      %{id: id} when id == version.id ->
        place == entry

      recorded ->
        match?(
          %{"workflow" => ^workflow},
          placed_entry(Processes.run_stage(recorded, stage["id"]), at, loop_at)
        )
    end
  end

  # The stage's workflows that hold it back: with a snapshot of the names the workspace's
  # harness listed, each that is in neither it nor the declarations
  # (`Apiary.Processes.workflow_declaration/2`: the Qory harness's and the saved workflow);
  # with no snapshot, none, and the run starts.
  defp undeclared(workspace, declarations) do
    case Processes.declared_snapshot(workspace) do
      %{names: names} -> for {name, nil} <- declarations, name not in names, do: name
      nil -> []
    end
  end

  # The outcome of `event` for `stage` at the work item's place (`Runner.step/4`). Where
  # the stage runs the workflow at that place no more, the stage starts again in place of
  # the entry after it.
  defp step(work_item, stage, event, facts) do
    event = if kept_place?(work_item, stage), do: event, else: start_event(event)
    Runner.step(stage, position(work_item, stage), event, facts)
  end

  defp start_event({:run, {:verdict, verdict, _points}}) when verdict != :escalate, do: :resume
  defp start_event({:accept, _cause}), do: :resume
  defp start_event(event), do: event

  # Whether `stage` still runs the workflow at the work item's place.
  defp kept_place?(work_item, stage), do: found_place(work_item, stage) != :none

  # The work item's place in `stage`, its stage in one version of the process, which can
  # be another one than the version the place was written in (`Apiary.Stages.Place`): the
  # stage's start where the stage does not run the workflow of that place. nil for a work
  # item with no place.
  defp position(%WorkItem{stage_entry: entry, loop_entry: loop_entry} = w, stage)
       when is_integer(entry) do
    rounds = loop_rounds(w.stage_loop_rounds)
    round = max(w.stage_round || 1, 1)

    case found_place(w, stage) do
      {^entry, ^loop_entry} ->
        %{entry: entry, loop_entry: loop_entry, round: round, loop_rounds: rounds}

      {at, loop_at} when is_integer(loop_at) and is_integer(loop_entry) ->
        kept = for {^entry, kept} <- rounds, into: %{}, do: {at, kept}
        %{entry: at, loop_entry: loop_at, round: round, loop_rounds: kept}

      {at, loop_at} ->
        %{entry: at, loop_entry: loop_at, round: 1, loop_rounds: %{}}

      :none ->
        {at, loop_at} = Place.start(stage)
        %{entry: at, loop_entry: loop_at, round: 1, loop_rounds: %{}}
    end
  end

  defp position(%WorkItem{}, _stage), do: nil

  defp found_place(%WorkItem{} = w, stage),
    do: Place.find(stage, {w.stage_entry, w.loop_entry}, w.stage_workflow)

  # The index in the sequence of the work item's place in `stage`; nil for none.
  defp entry(work_item, stage) do
    case position(work_item, stage) do
      %{entry: entry} -> entry
      nil -> nil
    end
  end

  # The stored `stage_loop_rounds`, whose keys the database returns as strings.
  defp loop_rounds(%{} = rounds) do
    Map.new(rounds, fn
      {index, round} when is_integer(index) -> {index, round}
      {index, round} when is_binary(index) -> {String.to_integer(index), round}
    end)
  end

  defp loop_rounds(_none), do: %{}

  defp place!(work_item, version, stage, state, position) do
    store_place!(work_item, version,
      stage_id: stage["id"],
      stage_state: state,
      stage_round: position.round,
      stage_entry: position.entry,
      loop_entry: position.loop_entry,
      stage_loop_rounds: Map.get(position, :loop_rounds, %{}),
      stage_workflow: Place.workflow(stage, {position.entry, position.loop_entry})
    )
  end

  # The work item in a stage that the process has no more: it waits there.
  defp wait_removed!(work_item, version),
    do: store_place!(work_item, version, stage_state: :waiting_inputs)

  # store_place!/3 writes the work item's place, changed by `fields`, to the row whose
  # place it carries (`place_row!/2`), where the runner and the pages read it.
  defp store_place!(work_item, version, fields) do
    work_item = struct!(work_item, fields)
    :ok = place_row!(work_item, Processes.process_id(version, work_item.stage_id))
    :ok = Apiary.Artifacts.Handover.sync(work_item.id)
    work_item
  end

  # The runs of the entry of `spec`, one for each target the stage runs in now
  # (`stage_targets/3`) for a stage after Explore of the taken-in row (`per_target?/2`),
  # but for answers to questions, only in the targets whose run of the entry asked
  # (`asked`, `asked_place/2`), and after a conflict, only in the target of the run that it
  # ended (`again!/5`); else one, in the target of the row of another process
  # (`row_target/1`) or in the work item's first target. A work item with no target gets
  # its targets first, for a stage after Explore (`settled!/3`). `{work_item, run}`, the
  # work item with them and the first run queued. A run's `of`: in a loop, the attempt plus
  # the rounds left; outside a loop, the runs its entry may have in one round in its
  # target, as many as a take in of today's Explore (`@question_runs`), so a workflow may
  # ask questions and run again with the answers.
  defp queue!(work_item, version, stage, spec, asked) do
    per_target? = not side?(work_item) and per_target?(version, stage)
    work_item = if per_target?, do: settled!(work_item, version, stage), else: work_item

    targets =
      cond do
        per_target? -> asked_targets(asked, spec) || stage_targets(work_item, version, stage)
        side?(work_item) -> [row_target(work_item)]
        true -> [first_target(work_item)]
      end

    runs =
      for target_id <- targets do
        {:ok, run} =
          Dispatches.queue_stage(work_item.id, work_item.take_in, %{
            rounds_left: rounds_left(work_item, stage, spec, per_target?, target_id),
            stage: %{
              process_version_id: version.id,
              stage_id: stage["id"],
              round: spec.round,
              stage_entry: spec.entry,
              loop_entry: spec.loop_entry,
              workflow: spec.workflow,
              work_item_process_id: if(side?(work_item), do: work_item.process_row_id),
              machine_type: MachineTypes.run_key(spec.machine_type, version.document["machine"]),
              target_id: target_id
            }
          })

        run
      end

    {work_item, hd(runs)}
  end

  # The work item with its targets settled for a run of `stage`, a stage after Explore
  # (`WorkItemTarget.settled/2`). A `targets.json` that the store cannot read raises
  # `Apiary.Stages.DeliveryUnreadable`, so that no run is queued without its target.
  defp settled!(work_item, version, stage) do
    [%{"id" => explore_id} | _rest] = process_stages(version, stage)

    case WorkItemTarget.settled(work_item, explore_id) do
      {:ok, work_item} -> work_item
      {:error, :store_unavailable} -> raise Apiary.Stages.DeliveryUnreadable
    end
  end

  # The runs that the entry of `spec` may still have after the one it queues (`queue!/5`).
  defp rounds_left(work_item, stage, spec, per_target?, target_id) do
    case Runner.rounds(stage, spec.entry) do
      nil -> @question_runs - 1 - runs_of_entry(work_item, stage, spec, per_target?, target_id)
      rounds -> rounds - spec.round
    end
  end

  defp asked_targets({{entry, loop_entry}, targets}, %{entry: entry, loop_entry: loop_entry}),
    do: targets

  defp asked_targets({:stage, targets}, _spec), do: targets
  defp asked_targets(_asked, _spec), do: nil

  # The target of the runs of the row of another process that `work_item` carries: that of
  # the run of the start that started the row (`start_run_id`), else of the newest run of
  # the start of its process, which a `then` or a start that waited queued
  # (`Apiary.Facts.Starter`); else the work item's first target.
  defp row_target(work_item) do
    row = Repo.get!(WorkItemProcess, work_item.process_row_id)

    started =
      if row.start_run_id do
        Repo.get(DispatchRun, row.start_run_id)
      else
        Repo.one(
          from r in DispatchRun,
            where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
            where: r.list_entry_id == ^row.process_id and is_nil(r.work_item_process_id),
            order_by: [desc: r.attempt],
            limit: 1
        )
      end

    case started do
      %DispatchRun{target_id: target_id} -> target_id
      nil -> first_target(work_item)
    end
  end

  # The runs queued before for the entry of `spec`, in its round, in the take in, and,
  # with `per_target?`, in the target `target_id`. A run that continues a paused run
  # (`Apiary.Dispatches.requeue_for_pause/2`) is no new run, and neither is one queued
  # again for its image (`Apiary.Dispatches.requeue_for_image/1`). One that a member gave
  # back is not counted, as the run queued in its place is (`given_back/1`).
  defp runs_of_entry(work_item, stage, spec, per_target?, target_id) do
    from(d in DispatchRun,
      where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
      where: d.stage_id == ^stage["id"] and d.workflow == ^spec.workflow,
      where: d.round == ^spec.round and is_nil(d.continues_id) and not d.image_requeue,
      where: not is_nil(d.stage_entry) and d.id not in subquery(given_back(work_item))
    )
    |> then(&if(per_target?, do: from(d in &1, where: ^in_target(target_id)), else: &1))
    |> Repo.all()
    |> Enum.count(&(entry_key(stage, &1) == {spec.entry, spec.loop_entry, spec.workflow}))
  end

  # The runs of the queue of `work_item` that a member had and handed back, or that were
  # taken back from them (`Apiary.Dispatches.RunEnd.member_left/3`). A run on a machine that
  # ended `released` is none of them.
  defp given_back(%WorkItem{id: id}) do
    from r in Run,
      join: d in DispatchRun,
      on: d.id == r.dispatch_run_id,
      where: d.work_item_id == ^id and d.end_cause == :released,
      where: not is_nil(r.member_since),
      select: d.id
  end

  # The runs in the target `target_id`, those with no target for nil.
  defp in_target(target_id),
    do:
      dynamic(
        [d],
        fragment("? IS NOT DISTINCT FROM ?", d.target_id, type(^target_id, :binary_id))
      )

  # per_target?/2 is whether the runs of `stage` of `version` run once for each target of
  # the work item: a stage after Explore, the process's first stage.
  defp per_target?(version, stage) do
    case process_stages(version, stage) do
      [%{"id" => first} | _rest] -> is_map(stage) and stage["id"] != first
      [] -> false
    end
  end

  # The targets that the runs of `stage` run in now, in the order of the work item's
  # targets (`WorkItemTarget.run_targets/1`): each target, but after a return to an
  # earlier stage that only some targets' runs asked for, only those targets, from the
  # stage they returned to up to the stage they returned from. A target whose run passed
  # keeps its version and runs nothing there. Once a run of another target is queued
  # after the return, as when the work item passes the stage it returned from, each
  # target runs again.
  defp stage_targets(work_item, version, stage) do
    all = WorkItemTarget.run_targets(work_item)

    case returned_targets(work_item, version, stage) do
      nil -> all
      returned -> Enum.filter(all, &(&1 in returned)) |> then(&if(&1 == [], do: all, else: &1))
    end
  end

  # The targets of the newest return of the take in, where it narrows the runs at
  # `stage` (`stage_targets/3`); nil where it does not, and after a person's Request
  # changes or move since that return (`moved_since?/2`).
  defp returned_targets(work_item, version, stage) do
    runs =
      Repo.all(
        from d in DispatchRun,
          where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
          where: is_nil(d.work_item_process_id) and not is_nil(d.stage_entry),
          select: struct(d, [:target_id, :stage_id, :returned_to, :returned_at, :inserted_at])
      )

    index =
      version
      |> process_stages(stage)
      |> Enum.with_index()
      |> Map.new(&{elem(&1, 0)["id"], elem(&1, 1)})

    with [_ | _] = returning <- Enum.filter(runs, & &1.returned_at),
         at = Enum.max(Enum.map(returning, & &1.returned_at), DateTime),
         [%{stage_id: from, returned_to: to} | _] = newest <-
           Enum.filter(returning, &(DateTime.compare(&1.returned_at, at) == :eq)),
         ids = Enum.map(newest, & &1.target_id),
         [back, here, ahead] = [index[to], index[stage["id"]], index[from]],
         true <- Enum.all?([back, here, ahead], &is_integer/1),
         true <- back < ahead and back <= here and here <= ahead,
         false <-
           Enum.any?(runs, &(&1.target_id not in ids and DateTime.after?(&1.inserted_at, at))),
         false <- moved_since?(work_item, at) do
      ids
    else
      _none -> nil
    end
  end

  # Whether a person asked for changes at a gate of the take in, or moved the work item,
  # after `at`: every target runs again from there.
  defp moved_since?(work_item, at) do
    Repo.exists?(
      from g in GateDecision,
        where: g.work_item_id == ^work_item.id and g.take_in == ^work_item.take_in,
        where: g.kind in [:request_changes, :move] and not g.automatic,
        where: g.inserted_at > ^at
    )
  end

  # The records of the entries a first attempt passed over (`Runner`), in the stage and the
  # take in, go when the stage runs those entries again: Request changes runs the sequence
  # from its start, so all of them go, and so does feedback that enters the stage again at
  # its first entry (`Runner.feedback_entry?/3`). Another round at the end of the sequence
  # runs only the stage's last loop, so only the records of that loop's body go and the
  # entries before it, which still do not run, keep theirs. Another round with no loop runs
  # the sequence from its start.
  defp delete_first_attempt_skips(work_item, stage, event, facts) do
    query =
      from s in Skip,
        where:
          s.work_item_id == ^work_item.id and s.stage_id == ^stage["id"] and
            s.take_in == ^work_item.take_in and s.reason == "first_attempt_passed"

    case {event, Runner.feedback_entry?(stage, event, facts)} do
      {:request_changes, _feedback} ->
        Repo.delete_all(query)

      {_event, true} ->
        Repo.delete_all(query)

      {{:another_round, _cause}, false} ->
        loop = List.last(Runner.loops(stage, facts))

        if loop && Runner.at_end?(stage, position(work_item, stage)),
          do: Repo.delete_all(from s in query, where: s.stage_entry == ^loop),
          else: Repo.delete_all(query)

      _other ->
        :ok
    end
  end

  # A workflow entry the runner passed over, after the newest run of the take in in the
  # process row, or after its run `newest`.
  defp skip!(work_item, version, stage, spec, newest \\ nil) do
    newest =
      newest ||
        Repo.one(
          from r in DispatchRun,
            where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
            where: ^row_runs(work_item),
            select: max(r.attempt)
        )

    %Skip{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: stage["id"],
      process_version_id: version.id,
      take_in: work_item.take_in,
      stage_entry: spec.entry,
      loop_entry: spec.loop_entry,
      round: spec.round,
      workflow: spec.workflow,
      input: spec.input,
      track: spec.track,
      negated: spec.negated,
      changed: Map.get(spec, :changed, false),
      reason: Map.get(spec, :reason),
      cause_entry: Map.get(spec, :cause_entry),
      after_attempt: newest || 0,
      inserted_at: DateTime.utc_now()
    }
    |> Repo.insert!()
  end

  defp escalate!(work_item, version, stage, position, cause, points, run_id) do
    :ok = close_open(work_item, :close, nil, nil)

    %Escalation{
      public_id: PublicId.generate(Escalation.prefix()),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: stage["id"],
      process_version_id: version.id,
      round: position.round,
      cause: cause,
      points: points,
      run_id: run_id,
      work_item_process_id: escalation_row(work_item),
      inserted_at: DateTime.utc_now()
    }
    |> PublicId.Insert.insert!()

    :ok
  end

  ## A run's end

  # The run is the newest of the work item's take in, of its stage, while that stage runs;
  # a run of a stage after Explore, the newest in its target (`newest_run?/1`). A run with
  # no stage is one queued before the work item was placed (the migration that placed the
  # open work items): it counts for the stage the work item is in. A start run
  # (`start_run/3`) is no stage's.
  defp current_run?(work_item, run) do
    work_item.state == :exploring and work_item.stage_state == :running and
      run.stage_id in [nil, work_item.stage_id] and not start_run?(run) and
      not process_run?(run) and work_item.take_in == run.take_in and newest_run?(run)
  end

  # Whether `run` is the newest of its work item's take in, of its process row: the
  # taken-in row's runs have none (`dispatch_runs.work_item_process_id`). A run of
  # the start of a process (`process_run?/1`) is the newest of the runs of that start
  # alone, and no run of the taken-in row. A run of a stage after Explore is the newest of
  # the runs in its target (`target_run?/1`): each target's run of an entry runs beside
  # the others.
  defp newest_run?(%DispatchRun{work_item_id: id, take_in: take_in} = run) do
    row =
      case run.work_item_process_id do
        nil -> dynamic([r], is_nil(r.work_item_process_id))
        row_id -> dynamic([r], r.work_item_process_id == ^row_id)
      end

    target = if target_run?(run), do: in_target(run.target_id), else: dynamic(true)

    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          where: ^row,
          where: ^target,
          select:
            struct(r, [
              :attempt,
              :list_entry_id,
              :work_item_process_id,
              :process_version_id
            ])
      )

    v2 = v2_versions(runs)

    same =
      if start_of?(run, v2),
        do: &(&1.list_entry_id == run.list_entry_id and start_of?(&1, v2)),
        else: &(not start_of?(&1, v2))

    run.attempt == runs |> Enum.filter(same) |> Enum.map(& &1.attempt) |> Enum.max(fn -> nil end)
  end

  # target_run?/1 is whether `run` is a run of a stage after Explore of the taken-in row:
  # its entry has one run in each target (`queue!/4`).
  defp target_run?(%DispatchRun{
         stage_id: stage_id,
         process_version_id: version_id,
         work_item_process_id: nil,
         list_entry_id: nil
       })
       when is_binary(stage_id) and is_binary(version_id) do
    version = Processes.get_version!(version_id)
    per_target?(version, Processes.run_stage(version, stage_id))
  end

  defp target_run?(%DispatchRun{}), do: false

  # place_order/1 is what decides between runs that write one place
  # (`Apiary.Dispatches.WritePlace.take/1`) in the workspace `workspace_id` with a current
  # `qory.process/v2` file: the rank of each process by its id, its place in
  # `processes[]`, and the id of the process that starts on a conflict, whose run goes
  # first (`conflict_entry/1`), nil for none. Nil for a workspace with any other file.
  @doc false
  @spec place_order(Ecto.UUID.t()) ::
          {%{String.t() => non_neg_integer}, String.t() | nil} | nil
  def place_order(workspace_id) do
    with %Workspace{} = workspace <- Repo.get(Workspace, workspace_id),
         {version, entries} <- file_entries(workspace) do
      ranks =
        for {%{"id" => id}, rank} <- Enum.with_index(Processes.processes(version)),
            into: %{},
            do: {id, rank}

      {ranks, with(%{"id" => id} <- conflict_entry(entries), do: id)}
    end
  end

  # The process of `entries`, the start entries of a `qory.process/v2` file, that starts on
  # a conflict with the base and has a workflow; nil for none.
  defp conflict_entry(entries),
    do:
      Enum.find(
        entries,
        &(&1["when"] == %{"event" => "change.conflicted"} and is_binary(&1["workflow"]))
      )

  # run_process/1 is the id of the process of `run`, a run of the queue of a work item:
  # its row's, the process whose start it runs (`process_run?/1`), else the work item's
  # taken-in process's. Nil for none.
  @doc false
  @spec run_process(DispatchRun.t()) :: String.t() | nil
  def run_process(%DispatchRun{id: id} = run), do: run_processes([run])[id]

  # run_processes/1 is the process of each run of `runs` (`run_process/1`), by the run's
  # id, read in one query for each kind of run.
  @doc false
  @spec run_processes([DispatchRun.t()]) :: %{Ecto.UUID.t() => String.t() | nil}
  def run_processes(runs) do
    rows = for %{work_item_process_id: row} <- runs, is_binary(row), uniq: true, do: row
    items = for %{work_item_id: id} <- runs, is_binary(id), uniq: true, do: id
    v2 = v2_versions(runs)

    of_rows =
      Map.new(
        Repo.all(from p in WorkItemProcess, where: p.id in ^rows, select: {p.id, p.process_id})
      )

    taken_in =
      Map.new(
        Repo.all(
          from w in WorkItem,
            join: p in WorkItemProcess,
            on: p.id == w.taken_in_work_item_process_id,
            where: w.id in ^items,
            select: {w.id, p.process_id}
        )
      )

    Map.new(runs, fn run ->
      process =
        cond do
          is_binary(run.work_item_process_id) -> of_rows[run.work_item_process_id]
          start_of?(run, v2) -> run.list_entry_id
          is_binary(run.work_item_id) -> taken_in[run.work_item_id]
          true -> nil
        end

      {run.id, process}
    end)
  end

  # The ids of the `qory.process/v2` versions that the runs of `runs` are of, read once.
  defp v2_versions(runs) do
    ids = for %{process_version_id: id} <- runs, is_binary(id), uniq: true, do: id

    from(v in Processes.Version, where: v.id in ^ids)
    |> Repo.all()
    |> Enum.filter(&(Processes.start_entries(&1) != nil))
    |> MapSet.new(& &1.id)
  end

  # process_run?/1 of `run`, with `v2` the ids of its versions of a `qory.process/v2` file.
  defp start_of?(run, v2) do
    is_binary(run.list_entry_id) and is_nil(run.work_item_process_id) and
      MapSet.member?(v2, run.process_version_id)
  end

  # process_run?/1 is whether `run`, a run of the queue, is a run for the start of a
  # process of a `qory.process/v2` file that starts besides at take in
  # (`queue_fact_run/3`): it runs that process alone, beside the runs of the work item's
  # other processes, and steps that process's row, never the taken-in one. The start run
  # (`start_run/3`) is one too; `row_run?/1` counts it among the taken-in row's runs.
  @doc false
  @spec process_run?(DispatchRun.t()) :: boolean
  def process_run?(%DispatchRun{
        list_entry_id: id,
        work_item_process_id: nil,
        process_version_id: version_id
      })
      when is_binary(id) and is_binary(version_id),
      do: Processes.start_entries(Processes.get_version!(version_id)) != nil

  def process_run?(%DispatchRun{}), do: false

  # What the run gave, as the runner reads it, with the facts of the run for the runner
  # (`Apiary.Stages.Runner.facts/0`); `:unsettled` while a run ended by its exit has no
  # outcome stored yet (`Apiary.Dispatches.Settle`). A run that ended by its exit has
  # `judges`, whether the workflow it ran last judges (`run_judges?/2`): its newest
  # stage session's for a run of a stage with `shared_run: true`. With `answered?`, the
  # result is read as with no question open (`answered_end/3`).
  defp run_result(work_item, run, answered? \\ false)

  defp run_result(
         _work_item,
         %DispatchRun{end_cause: :run_ended, result_outcome: nil},
         _answered?
       ),
       do: :unsettled

  defp run_result(_work_item, %DispatchRun{end_cause: cause}, _answered?)
       when cause in @ignored_ends,
       do: :ignored

  defp run_result(work_item, %DispatchRun{} = run, answered?) do
    if Repo.exists?(from s in ended_before_first(), where: s.dispatch_run_id == ^run.id),
      do: :ignored,
      else: read_result(work_item, %{run | explore: explore_run?(run)}, answered?)
  end

  # The rows of the runs whose answer to the request before the first session was the
  # end (`next_session/2`): no session of such a run ran, so its end has no result, and
  # the stage runner ignores it as it does an end of `@ignored_ends`. What that answer
  # started or asked is done when it is given.
  defp ended_before_first do
    from s in Session,
      where: s.sequence == 0 and fragment("?->>'next'", s.response) == "end"
  end

  # The rows with the answer `end` of the run of the row named `row` in the query around it.
  defp end_answer(row) do
    from e in Session,
      where: e.dispatch_run_id == parent_as(^row).dispatch_run_id,
      where: fragment("?->>'next'", e.response) == "end"
  end

  defp read_result(work_item, %DispatchRun{} = run, answered? \\ false) do
    case {run, entry_session(run)} do
      {%DispatchRun{explore: true}, _session} ->
        explore_result(work_item, run, answered?)

      {run, %Session{} = session} ->
        {pushed, _seen} =
          session_verdict(run, seen_before(run, session), newest_verdict_version(run))

        open = if answered?, do: [], else: entry_questions(work_item, run)
        result = session.state |> session_result(pushed, open) |> paused_escalate(run, work_item)
        {:ok, result, %{judges: run_judges?(run.id, session.workflow)}}

      {%DispatchRun{end_cause: :run_ended}, nil} ->
        workflow = (newest_stage_session(run) || run).workflow
        open = if answered?, do: [], else: open_questions(work_item, run)
        {:ok, reported_result(work_item, run, open), %{judges: run_judges?(run.id, workflow)}}

      {run, nil} ->
        {:ok, {:stopped, stopped_points(run, work_item)}, %{}}
    end
  end

  # The questions that the entry of `run`, a run of a stage without `shared_run`, left
  # open (`open_questions/2`).
  defp entry_questions(%WorkItem{} = work_item, %DispatchRun{id: id} = run) do
    open = open_questions(work_item, run)

    case open != [] && asker(work_item) do
      %Session{dispatch_run_id: ^id, inserted_at: since} ->
        before = MapSet.new(open_before(work_item, run, since), & &1["id"])
        Enum.filter(open, &(&1["id"] in before))

      _other ->
        open
    end
  end

  # The open questions of the newest version of the work item's questions from before
  # `since`.
  defp open_before(%WorkItem{id: id} = work_item, %DispatchRun{take_in: take_in}, since) do
    alias Apiary.Explore.Questions

    number =
      Repo.one(
        from v in Apiary.Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.work_item_id == ^id and v.inserted_at < ^since,
          where: a.type == ^Questions.type_name() and a.name == ^Questions.name(),
          select: max(v.number)
      )

    with %{} = version <-
           number &&
             Apiary.Artifacts.numbered(work_item, Questions.type_name(), Questions.name(), number),
         {:ok, document} <- Questions.loaded(version) do
      Questions.open_in_take_in(document, Questions.counted_take_in_runs(id, take_in))
    else
      nil -> []
      {:error, :store_unavailable} -> raise Apiary.Stages.QuestionsUnreadable
    end
  end

  # entry_ended?/1 is whether `run`, a run of the queue of a stage without `shared_run`,
  # ran its entry and the entry's row has an answer (`entry_session/1`), or whether the
  # sessions of a run of a later stage with `shared_run: true` ended: its end steps the
  # stage by that result, however it ended.
  @doc false
  @spec entry_ended?(DispatchRun.t()) :: boolean
  def entry_ended?(%DispatchRun{} = run), do: entry_session(run) != nil

  # The session that ran the entry of `run`, a run of a stage without `shared_run`, where
  # its row has an answer (`entry_ended/3`); for a run of a stage after Explore with
  # `shared_run: true`, its last session, where its answer is the end (`stage_step/3`). Nil
  # for any other run.
  defp entry_session(run) do
    if shared_stage(run) == nil do
      Enum.find(sessions(run), &(&1.source == :stage and &1.response != nil))
    else
      with true <- target_run?(run),
           %Session{response: %{"next" => "end"}} = last <- newest_stage_session(run) do
        last
      else
        _goes_on -> nil
      end
    end
  end

  # The number of the newest verdict version that the steps on the sessions before
  # `session` of `run`, a run of a stage with `shared_run: true`, saw: the verdict of
  # `session` is newer. Nil for none, and for any other run.
  defp seen_before(run, session) do
    if shared_stage(run) do
      Repo.one(
        from s in Session,
          where: s.dispatch_run_id == ^run.id and s.sequence >= 1,
          where: s.sequence < ^session.sequence,
          select: max(s.verdict_number)
      )
    end
  end

  # The newest version of the verdict named `main` that `run` stored, but for those a
  # `:list` session stored (`list_spans/1`); nil for none.
  defp newest_verdict_version(run) do
    case list_spans([run.id]) do
      %{} = none when none == %{} ->
        Artifacts.newest_of_run(run, "verdict", "main")

      %{} = spans ->
        [run.id]
        |> verdict_versions()
        |> Enum.map(fn {{_id, number}, _version} -> number end)
        |> Enum.reject(&listed?(&1, spans[run.id]))
        |> Enum.max(fn -> nil end)
        |> then(&(&1 && Artifacts.version_of_run(run, "verdict", "main", &1)))
    end
  end

  # run_judges?/2 is whether `workflow` judges in the harness of the run of the queue `id`
  # (`judges?/2`).
  defp run_judges?(id, workflow) do
    non_judging =
      Repo.one(
        from h in Apiary.Harnesses.RunHarness,
          where: h.dispatch_run_id == ^id,
          select: h.non_judging_workflows
      )

    judges?(workflow, non_judging)
  end

  # judges?/2 is whether `workflow` judges, given `non_judging`, the workflows that do not
  # judge in a run's harness (`Apiary.Harnesses.RunHarness`, `non_judging_workflows`):
  # false for a workflow in that list, which the stack the run's walk read sets
  # `judges: false` for; true for any other workflow, for a walk with nil there, and for a
  # run with no walk.
  defp judges?(workflow, non_judging), do: workflow not in (non_judging || [])

  # Whether `run` is a run of Explore whose take in has a proposal, or that left open
  # questions, as Settle stored its outcome (`Apiary.Explore.Outcome` returns these only
  # for a run of Explore).
  defp explore_result?(%DispatchRun{result_outcome: outcome}),
    do: outcome in [:proposal, :questions]

  # explore_run?/1 is whether the run of the queue `run` is a run of Explore, as its
  # record keeps it from when it was queued (`Apiary.Dispatches.DispatchRun`), else as
  # `explore_at_queue/4` reads it for the run's process version, with nothing written.
  @doc false
  @spec explore_run?(DispatchRun.t()) :: boolean
  def explore_run?(%DispatchRun{explore: explore}) when is_boolean(explore), do: explore

  def explore_run?(%DispatchRun{process_version_id: id} = run) do
    version = if id, do: Processes.get_version!(id)
    explore_at_queue(run.step, run.stage_id, run.workflow, version)
  end

  # explore_at_queue/4 is whether a run of `step`, in the stage `stage_id` with `workflow`,
  # queued under the process version `version`, is a run of Explore, as the run keeps it
  # (`Apiary.Dispatches.DispatchRun`): a run of the step `workflow` in the version's first
  # stage that starts its first workflow (`first_workflow/1`). A later stage's run of the
  # same workflow is none, and so is a run with no workflow. A run with neither a stage
  # nor a process version, queued with the workflow model off or before it, has no place
  # in a process: it is the take in's run, a run of Explore.
  @doc false
  @spec explore_at_queue(String.t(), String.t() | nil, String.t() | nil, map | nil) :: boolean
  def explore_at_queue("workflow", nil, _workflow, nil), do: true

  def explore_at_queue("workflow", stage_id, workflow, version)
      when is_binary(stage_id) and is_binary(workflow),
      do: stage_id == explore_stage_in(version) and workflow == first_workflow(version)

  def explore_at_queue(_step, _stage_id, _workflow, _version), do: false

  # Explore: open questions first, with the points of the verdict `escalate` where the run
  # pushed one, then the verdict `escalate` of a run that ended by its exit
  # (`ended_verdict!/1`: a verdict that a session's step of a shared run used does not
  # count again), then a run that stopped, else a run with no verdict. A verdict other
  # than `escalate` counts as none. A run whose registered run failed after it pushed a
  # proposal stopped, and its cause shows the proposal's version
  # (`StopCause.failed_after_proposal/3`); where the run pushed none, it reads as any
  # stopped run. Beside it, the facts of the run for the runner: whether its take in has a
  # proposal or it left open questions (`explore_result?/1`), and whether it pushed
  # `passed` or `changes-requested`, so that a run with neither stops its stage. In a loop,
  # a run whose take in has a proposal, or that pushed `passed`, leaves the loop
  # (`explore_passed`). Open questions and `escalate` of a run that stopped on a fault in
  # Qory read as its stop (`paused_escalate/3`). With `answered?`, as `run_result/3` has it.
  defp explore_result(work_item, run, answered?) do
    {open, verdict} = explore_ended(work_item, run)
    open = if answered?, do: [], else: open

    result =
      cond do
        open != [] ->
          {:questions, question_texts(open), escalate_points(verdict, open)}
          |> paused_escalate(run, work_item)

        match?({:verdict, :escalate, _points}, verdict) ->
          verdict |> open_points(open) |> paused_escalate(run, work_item)

        stopped?(run) ->
          case failed_proposal(run) do
            nil ->
              {:stopped, stopped_points(run, work_item)}

            version ->
              {:stopped,
               Points.run_stopped(StopCause.failed_after_proposal(run, work_item, version), nil)}
          end

        true ->
          {:verdict, nil, nil}
      end

    pushed =
      open == [] and
        match?({:verdict, value, _points} when value in [:passed, :changes_requested], verdict)

    passed =
      run.result_outcome == :proposal or
        (open == [] and match?({:verdict, :passed, _points}, verdict))

    {:ok, result,
     %{explore_result: explore_result?(run), explore_verdict: pushed, explore_passed: passed}}
  end

  # The open questions and the verdict of the end of `run`, a run of Explore. Where
  # Explore's session has an answer (`entry_session/1`), Explore's: its verdict, and the
  # questions it left open, as `read_result/2` reads an entry's (`entry_questions/2`).
  # Else those of the run's end (`ended_verdict!/1`).
  defp explore_ended(work_item, run) do
    case entry_session(run) do
      %Session{} ->
        {verdict, _number} = session_verdict(run, nil, newest_verdict_version(run))
        {entry_questions(work_item, run), verdict}

      nil ->
        {open_questions(work_item, run), ended_verdict!(run)}
    end
  end

  # The open questions of the work item's newest questions that are of the run's take in
  # (`Apiary.Explore.Questions.open_in_take_in/2`), asked by a run no member cancelled
  # (`Apiary.Explore.Questions.counted_take_in_runs/2`); a newest version whose file
  # cannot be read raises, so the end is not read as one with no open question.
  # Of those, the questions of the row whose place `work_item` carries
  # (`row_questions/2`), but for those of other targets' runs (`target_questions/2`).
  defp open_questions(work_item, %DispatchRun{take_in: take_in} = run) do
    case Apiary.Explore.Questions.current(work_item) do
      {:ok, {_version, document}} ->
        runs = Apiary.Explore.Questions.counted_take_in_runs(work_item.id, take_in)

        work_item
        |> row_questions(Apiary.Explore.Questions.open_in_take_in(document, runs))
        |> target_questions(run)

      {:ok, nil} ->
        []

      {:error, :store_unavailable} ->
        raise Apiary.Stages.QuestionsUnreadable
    end
  end

  # `open` without the questions that only runs of the stage in other targets asked, for a
  # run of a stage after Explore with `shared_run: true`: the run goes on with its sessions
  # while another target's run waits for answers.
  defp target_questions([_ | _] = open, run) do
    if run.target_id != nil and shared_stage(run) != nil and target_run?(run) do
      others =
        from(r in Run,
          join: d in DispatchRun,
          on: d.id == r.dispatch_run_id,
          where: d.work_item_id == ^run.work_item_id and d.take_in == ^run.take_in,
          where: d.stage_id == ^run.stage_id and d.target_id != ^run.target_id,
          select: r.number
        )
        |> Repo.all()
        |> MapSet.new()

      Enum.reject(open, fn question ->
        askers = Apiary.Explore.Questions.asking_runs(%{"questions" => [question]})
        MapSet.size(askers) > 0 and MapSet.subset?(askers, others)
      end)
    else
      open
    end
  end

  defp target_questions([], _run), do: []

  # stopped?/1 is whether the run of the queue `run` stopped: it ended before its exit,
  # or its registered run failed, was lost or was cancelled; or a member cancelled it,
  # whatever its exit (`Apiary.Runs.Cancel`). `Apiary.Explore.Outcome` reads it too.
  @stopped_exits ~w(failed lost cancelled)

  @doc false
  @spec stopped?(DispatchRun.t()) :: boolean
  def stopped?(%DispatchRun{end_cause: :run_ended} = run),
    do:
      ended_stopped?(
        :run_ended,
        Repo.one(from r in Run.registered(), where: r.dispatch_run_id == ^run.id)
      )

  def stopped?(%DispatchRun{}), do: true

  # `stopped?/1` of a run of the queue with the end cause `end_cause`, whose registered run
  # is `registered`, a map with its `exit_state` and `cancel_requested_at`, or nil for
  # none. A run that has not ended (a nil `end_cause`) has not stopped.
  defp ended_stopped?(nil, _registered), do: false

  defp ended_stopped?(:run_ended, %{exit_state: state}) when state in @stopped_exits,
    do: true

  defp ended_stopped?(:run_ended, %{} = registered), do: Run.cancel_requested?(registered)
  defp ended_stopped?(:run_ended, nil), do: false
  defp ended_stopped?(_end_cause, _registered), do: true

  # run_stop/2 is how a run of the queue with the end cause `end_cause` and the registered
  # run `registered` (as `ended_stopped?/2` takes it) stopped, for the verdicts it pushed.
  # For a shared run, `registered` also has `session_state`, the state of the run's newest
  # session that a report ended (`reported_state/1`), nil for none.
  #
  #   * `:cancelled`, a member cancelled it: no verdict of it counts;
  #   * nil too, a shared run that its member handed back, `released`, after a session of
  #     it succeeded: the run queued after it goes on after that session
  #     (`Apiary.Dispatches.requeue_for_hand_back/1`), so the verdicts of the sessions
  #     before it count;
  #   * `:ignored`, it ended for a cause the stage runner ignores (`@ignored_ends`): no
  #     verdict of it counts, but a page shows its escalate as did not pass;
  #   * `:before_exit`, it ended for any other cause but its exit: no verdict of it
  #     counts, as the stage reads it stopped, whatever it pushed (`run_result/2`);
  #   * `:stopped`, it ended by its exit and stopped (`ended_stopped?/2`), or it is a
  #     shared run whose newest reported session failed or was cancelled: only its
  #     escalate counts (`counted_verdict/2`). The step on that session's report ends the
  #     run, so the run reads as stopped from that step on, before its exit and after it;
  #   * nil, it did not stop, or has not ended: each verdict counts.
  defp run_stop(end_cause, registered) do
    cond do
      Run.cancel_requested?(registered) -> :cancelled
      end_cause == :released and registered[:session_state] == "succeeded" -> nil
      end_cause in @ignored_ends -> :ignored
      end_cause not in [nil, :run_ended] -> :before_exit
      ended_stopped?(end_cause, registered) -> :stopped
      session_stopped?(registered) -> :stopped
      true -> nil
    end
  end

  defp session_stopped?(%{session_state: state}), do: state in ["failed", "cancelled"]
  defp session_stopped?(_registered), do: false

  # The state of the newest of `sessions`, a shared run's sessions in order, that ran an
  # entry of the stage and that a report ended: "succeeded", "failed" or "cancelled"; nil
  # for none.
  defp reported_state(sessions) do
    sessions |> Enum.reverse() |> Enum.find_value(&(&1.source == :stage && stage_state(&1)))
  end

  # The state of a session as its stage reads it. A row with a state and no answer is one
  # that a step on a shared run writes before the answer, or that of a member's run of a
  # stage without `shared_run` (`entry_ended/3`), whose exit alone says how it ended: nil.
  defp stage_state(%Session{response: nil, state: state, dispatch_run_id: id})
       when is_binary(state) do
    if DispatchRun |> Repo.get!(id) |> shared_stage(), do: state
  end

  defp stage_state(%Session{state: state}), do: state

  # Whether a member has the run of the queue in a program on their computer
  # (`Apiary.Runs.Run.member?/1`).
  defp member_run?(%DispatchRun{id: id}),
    do:
      Repo.exists?(from r in Run, where: r.dispatch_run_id == ^id and not is_nil(r.member_since))

  # sessions_stop/3 is `run_stop/2` for the sessions of a shared run that ran an entry of
  # the stage, from `sessions`, the run's sessions in order.
  defp sessions_stop(sessions, end_cause, registered) do
    case sessions |> started() |> List.last() do
      %{source: :list} -> nil
      _stage -> run_stop(end_cause, Map.put(registered, :session_state, reported_state(sessions)))
    end
  end

  # reported_states/1 is `reported_state/1` of each run of the queue of `ids`, by its id,
  # in one read; a run with no session that a report ended has no entry.
  defp reported_states([]), do: %{}

  defp reported_states(ids) do
    Repo.all(
      from s in Session,
        where: s.dispatch_run_id in ^ids and not is_nil(s.state) and s.sequence >= 1,
        where: s.source == :stage,
        distinct: s.dispatch_run_id,
        order_by: [desc: s.sequence]
    )
    |> Map.new(&{&1.dispatch_run_id, stage_state(&1)})
  end

  # sessions_count?/1 is whether a verdict of a session of a shared run can count, from
  # `chunk`, the run's sessions in order, each `{run, session, registered}` with the
  # fields of its registered run that `run_stop/2` reads: the run did not stop
  # (`run_stop/2`). A run that has not ended has not stopped, so its sessions count while
  # it goes on, until the step on a session that failed or was cancelled ends it. Where
  # the run stopped, no session's verdict counts, not even one that succeeded; only its
  # escalate, which passes nothing and handles no feedback, would. A run whose newest
  # reported session succeeded stops only by its exit: where that exit is failed, lost or
  # cancelled, its sessions count before the exit and not after it.
  defp sessions_count?([{run, _session, registered} | _rest] = chunk) do
    sessions = Enum.map(chunk, fn {_run, session, _registered} -> session end)
    is_nil(sessions_stop(sessions, run.end_cause, registered))
  end

  # The sessions of shared runs, `{run, session, registered}` by run and sequence, as
  # `{run, sessions}`, the sessions that started (`started/1`), without the runs whose
  # sessions do not count (`sessions_count?/1`).
  defp counted_sessions(sessions) do
    sessions
    |> Enum.chunk_by(fn {run, _session, _registered} -> run.id end)
    |> Enum.filter(&sessions_count?/1)
    |> started_sessions()
  end

  # Each run of `chunks`, with its sessions that started (`started/1`).
  defp started_sessions(chunks) do
    Enum.map(chunks, fn [{run, _session, _registered} | _rest] = chunk ->
      {run, chunk |> Enum.map(fn {_run, session, _registered} -> session end) |> started()}
    end)
  end

  # The number of the newest version of the proposal named `main` that `run`, which ended
  # by its exit, pushed before its registered run failed; nil for none, and for a run a
  # member cancelled, whose proposal does not count.
  defp failed_proposal(%DispatchRun{id: id, end_cause: :run_ended}) do
    Repo.one(
      from v in Apiary.Artifacts.Version,
        join: a in Apiary.Artifacts.Artifact,
        on: a.id == v.artifact_id,
        join: r in subquery(Run.registered()),
        on: r.dispatch_run_id == v.run_id,
        where: v.run_id == ^id and a.type == "proposal" and a.name == "main",
        where: r.exit_state == "failed" and is_nil(r.cancel_requested_at),
        select: max(v.number)
    )
  end

  defp failed_proposal(%DispatchRun{}), do: nil

  # A run of a workflow other than Explore: `open`, the open questions of the run's take in
  # (`open_questions/2`), with the points of its verdict `escalate` where it pushed one,
  # else the newest verdict named `main` that the run pushed (`ended_verdict!/1`) where it
  # counts (`counted_verdict/2`); else stopped when its registered run failed, was lost or
  # was cancelled, or a member cancelled it (`stopped?/1`), with its cause. A run that
  # pushed `escalate` and then stopped with a cause has the point of that cause after the
  # points of `escalate` (`stopped_escalate/3`). A run that pushed a verdict that does not
  # count has the point of a run with no verdict where its cause would be that it ended
  # without a result (`pushed_points/2`). A run that pushed `escalate`, or left open
  # questions, and stopped on a fault in Qory stopped, with its cause alone
  # (`paused_escalate/3`).
  defp reported_result(work_item, run, open) do
    pushed = ended_verdict!(run)
    verdict = counted_verdict(pushed, run)

    cond do
      open != [] ->
        {:questions, question_texts(open), escalate_points(verdict, open)}
        |> paused_escalate(run, work_item)

      verdict ->
        verdict |> open_points(open) |> stopped_escalate(run, work_item)

      pushed ->
        {:stopped, pushed_points(run, work_item)}

      stopped?(run) ->
        {:stopped, stopped_points(run, work_item)}

      true ->
        {:verdict, nil, nil}
    end
  end

  # The point of a run that pushed a verdict that does not count: its stop cause where it
  # stopped with one, else "The agent stopped before it finished." (`Points.no_verdict/0`).
  defp pushed_points(run, work_item) do
    case stop_parts(run, work_item) do
      nil -> Points.no_verdict()
      parts -> Points.stopped(parts)
    end
  end

  # The verdict `escalate` of a run that stopped with a cause, with the point of that cause
  # after its points: the run's work may not have been sent. A run that stopped on a fault
  # in Qory stops the stage instead (`paused_escalate/3`). Any other verdict as it is.
  defp stopped_escalate({:verdict, :escalate, points} = verdict, run, work_item)
       when is_list(points) do
    with {:verdict, :escalate, _points} <- paused_escalate(verdict, run, work_item),
         parts when parts != nil <- stop_parts(run, work_item) do
      {:verdict, :escalate, points ++ Points.stopped(parts)}
    else
      {:stopped, _points} = stopped -> stopped
      nil -> verdict
    end
  end

  defp stopped_escalate(verdict, _run, _work_item), do: verdict

  # The verdict `escalate`, or the open questions, of a run that stopped on a fault in
  # Qory (`Apiary.Stages.StopCause.in_qory?/1`) read as the run's stop, so the stage stops
  # as `run_stopped` and pauses: its points and its questions wait for the next run, which
  # meets the same fault first. The questions stay open, so that run has them. Any other
  # result as it is.
  defp paused_escalate({:verdict, :escalate, _points} = verdict, run, work_item),
    do: paused(verdict, run, work_item)

  defp paused_escalate({:questions, _texts, _points} = questions, run, work_item),
    do: paused(questions, run, work_item)

  defp paused_escalate(result, _run, _work_item), do: result

  defp paused(result, run, work_item) do
    if StopCause.in_qory?(run),
      do: {:stopped, stopped_points(run, work_item)},
      else: result
  end

  # The parts of why `run` stopped (`Apiary.Stages.StopCause.parts/2`); nil for a run that
  # did not stop, and for one whose cause is that it ended without a result.
  defp stop_parts(run, work_item) do
    no_result = {StopCause.no_result(), nil}

    with true <- stopped?(run),
         parts when parts != no_result <- StopCause.parts(run, work_item) do
      parts
    else
      _no_cause -> nil
    end
  end

  # counted_verdict/2 is `verdict`, a verdict that a run pushed, where it counts for the
  # stage's next step: `escalate` from any run that ended by its exit and any session, as
  # Explore reads it (`explore_result/3`); any other verdict only from a run that did not
  # stop, as Explore counts a proposal (`Apiary.Explore.Outcome`). A run that ended other
  # than by its exit has no verdict that counts (`reported_verdict/1`), and its stage
  # reads it stopped (`run_result/2`). `stop` is the run of the queue (`stopped?/1`), or
  # the state of a session of a shared run (`session_result/4`), which stopped when it is
  # `failed` or `cancelled`. nil for a verdict that does not count, for none, and for a
  # verdict whose file the store cannot read.
  defp counted_verdict({:verdict, :escalate, _points} = verdict, _stop), do: verdict

  defp counted_verdict({:verdict, _verdict, _points} = verdict, stop),
    do: if(stopped_at?(stop), do: nil, else: verdict)

  defp counted_verdict(_none, _stop), do: nil

  defp stopped_at?(%DispatchRun{} = run), do: stopped?(run)
  defp stopped_at?(state), do: state in ["failed", "cancelled"]

  # counted_verdict_versions/1 is, for each workflow, the newest version of the work item's
  # `verdict` named `main` that counts, with its files, the newest first, as the run API
  # serves them to a run. The versions with no workflow have one too, so the first is the
  # newest of all that count. A version counts where it is a person's, or a run's where no
  # member cancelled the run (`reported_verdict/1`), the run did not end other than by its
  # exit (`run_stop/2`), and, but for `escalate` (`counted_verdict/2`), the run did not
  # stop: it did not end stopped (`ended_stopped?/2`), and, for a shared run, its newest
  # reported session did not fail and was not cancelled. A run that has not ended has not
  # stopped, so its later sessions read its verdict. A version that a `:list` session
  # stored does not count (`list_spans/1`). [] for none.
  @doc false
  @spec counted_verdict_versions(WorkItem.t()) :: [Apiary.Artifacts.Version.t()]
  def counted_verdict_versions(%WorkItem{id: id} = work_item) do
    runs =
      Repo.all(
        from d in DispatchRun,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^id,
          select:
            {d.id, d.end_cause,
             %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}
      )

    ids = Enum.map(runs, &elem(&1, 0))
    sessions = session_rows_by_dispatch_run(ids)
    spans = list_spans(ids)

    # How each of the work item's runs of the queue stopped, by its id, which a version's
    # `run_id` is.
    stops =
      Map.new(runs, fn {dispatch_run_id, end_cause, registered} ->
        sessions = sessions |> Map.get(dispatch_run_id, []) |> Enum.reverse()
        {dispatch_run_id, sessions_stop(sessions, end_cause, registered)}
      end)

    work_item
    |> Artifacts.versions("verdict", "main")
    |> Enum.reject(&listed?(&1.number, spans[&1.run_id]))
    |> Enum.group_by(& &1.workflow)
    |> Enum.flat_map(fn {_workflow, versions} ->
      versions
      |> Enum.find(&verdict_counts?(&1, Map.fetch(stops, &1.run_id)))
      |> List.wrap()
    end)
    |> Enum.sort_by(& &1.number, :desc)
  end

  # A version that no run wrote, or whose run is gone, counts. None counts from a run that
  # a member cancelled or that ended other than by its exit, a cause the stage runner
  # ignores too (`run_stop/2`). For a run that the stage did not step during the run, the
  # stage did not act on that version either. A shared run is stepped at each session's
  # end: where a session pushed `escalate`, the stage escalated with its points, and the
  # escalation keeps them, though the version does not count.
  defp verdict_counts?(_version, :error), do: true

  defp verdict_counts?(_version, {:ok, stop}) when stop in [:cancelled, :ignored, :before_exit],
    do: false

  defp verdict_counts?(version, {:ok, :stopped}), do: escalate_or_unread?(version)
  defp verdict_counts?(_version, {:ok, nil}), do: true

  # Whether `version` is escalate, or its file cannot be read from the store: such a
  # version counts, so that the run API serves the newest version, with no content, and
  # not an older one in its place.
  defp escalate_or_unread?(version) do
    case Artifacts.stored_json(version) do
      {:ok, %{"verdict" => value}} -> verdict(value) == :escalate
      {:ok, _none} -> false
      {:error, :store_unavailable} -> true
    end
  end

  # reported_verdict/1 is the newest version of the `verdict` named `main` that `run`
  # pushed, where `run` ended by its exit, as the stage runner reads it, which counts none
  # that a `:list` session pushed:
  # `{:verdict, verdict, points}`, where a kind that a later format adds reads as
  # `escalate`, with a nil verdict for a kind that is missing or not text, or for a file
  # that is not a JSON object;
  # `{:error, :store_unavailable}` when the store cannot read its file; nil where the run
  # pushed none, ended another way, or a member cancelled it (`Apiary.Runs.Cancel`),
  # whose verdict does not count. `Apiary.Explore.Outcome` reads it for Explore's
  # `escalate`.
  @doc false
  @spec reported_verdict(DispatchRun.t()) ::
          Runner.run_result() | {:error, :store_unavailable} | nil
  def reported_verdict(%DispatchRun{end_cause: :run_ended} = run) do
    if Cancel.dispatch_run_cancelled?(run), do: nil, else: newest_verdict(run)
  end

  def reported_verdict(%DispatchRun{}), do: nil

  # escalated_at_exit?/1 is whether the registered run `run`, as the projection folds its
  # exit, ends with the verdict `escalate`: the newest verdict of its run of the queue,
  # posted with that kind (`posted_escalate/1`), before that run of the queue has ended or
  # as it ended by its run's end (`run_ended`). False where a member cancelled `run`, where
  # the newest questions its run of the queue pushed have a question open that `run` asked
  # or reopened (`Apiary.Explore.Questions.open_in_take_in/2`), and where the store cannot
  # read a file: the run then reads as its exit says (`Apiary.Runs.Fold.settle/1`). The
  # questions as the run pushed them, not as members answered them since, so a rebuild
  # reads the same.
  @doc false
  @spec escalated_at_exit?(Run.t()) :: boolean
  def escalated_at_exit?(%Run{dispatch_run_id: id, cancel_requested_at: nil} = run)
      when is_binary(id) do
    with %DispatchRun{end_cause: cause} = dispatch_run when cause in [nil, :run_ended] <-
           Repo.get(DispatchRun, id),
         {:ok, _points} <- posted_escalate(dispatch_run),
         {:ok, questions} <- pushed_questions(dispatch_run) do
      Apiary.Explore.Questions.open_in_take_in(questions, MapSet.new([run.number])) == []
    else
      _other -> false
    end
  end

  def escalated_at_exit?(%Run{}), do: false

  defp pushed_questions(dispatch_run) do
    case Artifacts.newest_of_run(dispatch_run, "questions", "main") do
      nil -> {:ok, nil}
      version -> Apiary.Explore.Questions.loaded(version)
    end
  end

  # escalate_point/1 is the text of the first point of the verdict `escalate` that failed
  # the registered run `run` (`escalated_at_exit?/1`), as `posted_escalate/1` reads it: a
  # run that failed so (`Run.escalated_end?/1`). Nil for any other run, and where the
  # store cannot read the verdict.
  @doc false
  @spec escalate_point(Run.t()) :: String.t() | nil
  def escalate_point(%Run{dispatch_run_id: id} = run) when is_binary(id) do
    with true <- Run.escalated_end?(run),
         %DispatchRun{} = dispatch_run <- Repo.get(DispatchRun, id),
         {:ok, [%{"text" => text} | _points]} when is_binary(text) <-
           posted_escalate(dispatch_run) do
      text
    else
      _other -> nil
    end
  end

  def escalate_point(%Run{}), do: nil

  # escalate_variables/1 is what the verdict `escalate` that failed the registered run
  # `run` asks a person to add, as `escalate_point/1` reads that verdict: the names of its
  # first point with `variables` (`Points.variables/1`) and the target of the run, whose
  # variables they go to, `%{names: names, target: target}`. Nil for any other run, for a
  # run with no target, and where the store cannot read the verdict.
  @doc false
  @spec escalate_variables(Run.t()) :: %{names: [String.t()], target: Target.t()} | nil
  def escalate_variables(%Run{dispatch_run_id: id} = run) when is_binary(id) do
    with true <- Run.escalated_end?(run),
         %DispatchRun{} = dispatch_run <- Repo.get(DispatchRun, id) do
      variables_asked(dispatch_run)
    else
      _other -> nil
    end
  end

  def escalate_variables(%Run{}), do: nil

  # variables_asked/1 is `escalate_variables/1` of the run of the queue `run`, whatever
  # its registered run's state: for its end (`Apiary.Dispatches.RunEnd`), which reads it
  # before that state is folded.
  @doc false
  @spec variables_asked(DispatchRun.t()) :: %{names: [String.t()], target: Target.t()} | nil
  def variables_asked(%DispatchRun{target_id: target_id} = run) when is_binary(target_id) do
    with {:ok, points} <- posted_escalate(run),
         [_ | _] = names <- Enum.find_value(points, &Points.variables/1),
         %Target{} = target <- Repo.get(Target, target_id) do
      %{names: names, target: target}
    else
      _other -> nil
    end
  end

  def variables_asked(%DispatchRun{}), do: nil

  # The points of the newest verdict of the run of the queue `run`, where its kind is
  # `escalate` as posted, `{:ok, points}`; nil for any other kind, a kind a later format
  # adds among them, which `verdict/1` reads as escalate, for none, and where the store
  # cannot read its file.
  defp posted_escalate(run) do
    with %{} = version <- newest_verdict_version(run),
         {:ok, %{"verdict" => "escalate"} = document} <- Artifacts.stored_json(version) do
      {:ok, points(document["points"])}
    else
      _other -> nil
    end
  end

  defp newest_verdict(run) do
    case newest_verdict_version(run) do
      nil ->
        nil

      version ->
        with {:ok, document} <- Artifacts.stored_json(version) do
          document = document || %{}
          {:verdict, verdict(document["verdict"]), points(document["points"])}
        end
    end
  end

  # The verdict of a run of any workflow as `reported_verdict/1` reads it; a verdict whose
  # file the store cannot read raises, so the end is not read as one with no verdict.
  defp verdict!(run) do
    case reported_verdict(run) do
      {:error, :store_unavailable} -> raise Apiary.Stages.VerdictUnreadable
      verdict -> verdict
    end
  end

  # The verdict of a run's end as `verdict!/1` reads it; for a run of a stage with
  # `shared_run: true` whose sessions stepped the stage runner (`next_session/2`), only a
  # verdict newer than the newest one those steps saw, as a session's step reads it: a
  # verdict that a session's step used does not count again.
  defp ended_verdict!(run) do
    seen =
      Repo.one(
        from s in Session,
          where: s.dispatch_run_id == ^run.id and not is_nil(s.response),
          where: s.sequence >= 1,
          select: max(s.verdict_number)
      )

    if is_integer(seen) and not Cancel.dispatch_run_cancelled?(run),
      do: run |> session_verdict(seen, newest_verdict_version(run)) |> elem(0),
      else: verdict!(run)
  end

  # The points of a verdict `escalate`, with the open questions `open` (`open_points/2`);
  # nil for any other verdict and for none.
  defp escalate_points(verdict, open) do
    case open_points(verdict, open) do
      {:verdict, :escalate, points} -> points
      _other -> nil
    end
  end

  # The verdict `escalate` with each `answer` point whose question is not among the open
  # questions `open` turned into a `run_again` point with the same sentence: a question
  # withdrawn after the verdict can no longer be answered. No point is dropped.
  defp open_points({:verdict, :escalate, points}, open) when is_list(points) do
    ids = MapSet.new(open, & &1["id"])

    {:verdict, :escalate,
     for point <- points do
       if point["action"] == "answer" and not MapSet.member?(ids, point["question"]),
         do: point |> Map.delete("question") |> Map.put("action", "run_again"),
         else: point
     end}
  end

  defp open_points(verdict, _open), do: verdict

  # The points of a verdict's file: its list of point objects, nil for none. A `run_again`
  # point may have `fix`, which the page shows after its text
  # (`Apiary.Stages.Points`).
  defp points(points) when is_list(points),
    do: for(%{} = point <- points, do: Map.take(point, ~w(text action question fix variables)))

  defp points(_none), do: nil

  # A kind that a later verdict format adds reads as `escalate`: a person decides
  # (`unknown_kind/1`).
  defp verdict("passed"), do: :passed
  defp verdict("changes-requested"), do: :changes_requested
  defp verdict("escalate"), do: :escalate
  defp verdict(kind) when is_binary(kind) and kind != "", do: :escalate
  defp verdict(_none), do: nil

  # unknown_kind/1 is the kind of a verdict's `document` where it is none of passed,
  # changes-requested and escalate, which `verdict/1` reads as escalate; nil otherwise.
  defp unknown_kind(%{"verdict" => kind}) when is_binary(kind) and kind != "",
    do: if(kind in ["passed", "changes-requested", "escalate"], do: nil, else: kind)

  defp unknown_kind(_document), do: nil

  # The point of why `run` stopped, with its fix where it has one
  # (`Apiary.Stages.StopCause.parts/2`, `Apiary.Stages.Points.stopped/1`).
  # A run of a process's start is queued at the stage of the taken-in process: on the row of
  # its process, the words have the row's stage.
  defp stopped_points(run, work_item),
    do: run |> in_row(work_item) |> StopCause.parts(work_item) |> Points.stopped()

  defp in_row(%DispatchRun{list_entry_id: id} = run, work_item) when is_binary(id),
    do: if(side?(work_item), do: %{run | stage_id: work_item.stage_id}, else: run)

  defp in_row(run, _work_item), do: run

  # The questions of a `questions` version that wait for an answer, as the questions a
  # stage waits on show them: the text of each, one after the other.
  defp question_texts(questions) do
    questions
    |> List.wrap()
    |> Enum.flat_map(fn
      %{"question" => text} when is_binary(text) -> [text]
      text when is_binary(text) -> [text]
      _other -> []
    end)
    |> Enum.join("\n")
  end

  ## Gates

  # The work item in the scope's workspace, locked, with its version and stage, once the
  # scope may take `gate.approve` on it (`Apiary.Access`): asked before the lock, so a
  # person Access refuses never holds the row, and again of the locked row, so the
  # approvers of the stage the row is in under its lock decide. A stage that the process
  # has no more is held for a move alone, `act` `:move`. The work item is held at the row
  # whose stage the person acted on (`expected_row/2`). While it is paused, it is held for
  # another round of the stop alone (`not_paused/2`), and for a move out of a stage that
  # the process has no more.
  defp hold(scope, %WorkItem{id: id}, opts, act \\ :act) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} = found <- in_workspace(workspace, id),
         found = expected_row(found, opts),
         :ok <- Access.authorize(scope, @action, found),
         work_item = expected_row(lock!(found.id), opts),
         :ok <- Access.authorize(scope, @action, work_item),
         :ok <- expected(work_item, opts),
         :ok <- live(work_item),
         {found, version, stage} when found == :ok or act == :move <- place(work_item),
         :ok <- if(found == :removed, do: :ok, else: not_paused(work_item, act)) do
      {:ok, work_item, version, stage}
    else
      :error -> {:error, :not_found}
      {:removed, _version, _stage} -> {:error, :not_placed}
      nil -> {:error, :not_found}
      :not_placed -> {:error, :not_placed}
      {:error, _reason} = refused -> refused
    end
  end

  defp live(%WorkItem{state: :exploring}), do: :ok
  defp live(%WorkItem{}), do: {:error, :not_live}

  # expected_row/2 is the work item at the row whose stage the person's page showed
  # (`expect_stage`): its taken-in row where that row is at the stage, else the live row
  # of another process that is; else as it is.
  @doc false
  @spec expected_row(WorkItem.t(), expect()) :: WorkItem.t()
  def expected_row(work_item, opts) do
    expected = Keyword.get(opts, :expect_stage)

    with true <- is_binary(expected) and work_item.stage_id != expected,
         %WorkItemProcess{} = row <-
           Repo.one(
             from p in WorkItemProcess,
               where: p.work_item_id == ^work_item.id and p.stage_id == ^expected,
               where: is_nil(p.ended_at),
               limit: 1
           ) do
      at_row(work_item, row)
    else
      _taken_in -> work_item
    end
  end

  # A person's action applies only to the stage their page showed: a work item that moved
  # on since, or an action that names no stage, is refused (`t:expect/0`).
  defp expected(%WorkItem{stage_id: stage_id}, opts) do
    case Keyword.get(opts, :expect_stage) do
      expected when is_binary(expected) and expected == stage_id -> :ok
      _other -> {:error, :stage_changed}
    end
  end

  defp workspace(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{organisation_id: organisation_id} = workspace,
         user: %{id: user_id}
       })
       when is_binary(user_id),
       do: {:ok, workspace}

  defp workspace(%Scope{}), do: {:error, :not_found}

  defp in_workspace(%Workspace{id: workspace_id, organisation_id: organisation_id}, id) do
    at_row(
      Repo.one(
        from w in WorkItem,
          where:
            w.id == ^id and w.organisation_id == ^organisation_id and
              w.workspace_id == ^workspace_id
      )
    )
  end

  # Whether the stage is at its gate for an act of a person. A gate that a gate `none`
  # passed is at its gate again by the versions no change record links (`reopened?/4`),
  # so with a questions file that cannot be read the act is refused, `store_unavailable`,
  # and writes nothing (`links_read/1`).
  defp at_gate(work_item, stage) do
    artifacts = Artifacts.list(work_item)

    with :ok <- links_read(artifacts) do
      if shown_state(work_item, stage, artifacts) == :at_gate,
        do: :ok,
        else: {:error, :not_at_gate}
    end
  end

  # The state as a person sees it: a stage done whose output has a version newer than its
  # last approval is at its gate again. `approvals` is `approvals_by_version/1`, read where
  # needed for nil.
  defp shown_state(work_item, stage, artifacts, approvals \\ nil)

  defp shown_state(%WorkItem{stage_state: :done} = work_item, stage, artifacts, approvals) do
    if reopened?(work_item, stage, artifacts, approvals), do: :at_gate, else: :done
  end

  defp shown_state(%WorkItem{stage_state: state}, _stage, _artifacts, _approvals), do: state

  # A withdrawal is a version too: a name the last approval covered whose newest version is
  # now a withdrawal reopens the gate. Where another name of the type is left, its version
  # is not among `covered`, so `newest -- covered` reopens the gate already;
  # `withdrawn_since?/2` matters only when no other name of the type is left. After a
  # person's approval, the gate compares the versions it shows (`gate_versions/3`), which
  # that approval covered. After a gate `none` approval, it compares the newest outputs,
  # where one with a `decision` does not reopen the gate: `approve_none!/4` leaves such a
  # version out, and only a person's approval lists it.
  # `approvals` is `approvals_by_version/1`, read here for nil.
  defp reopened?(work_item, stage, artifacts, approvals) do
    case last_approval(work_item, stage["id"]) do
      %GateDecision{versions: covered} = approval ->
        newest =
          if gate_none_approval?(approval) do
            for v <- newest_outputs(stage, artifacts),
                not linked?(v),
                do: v.public_id
          else
            Enum.map(
              gate_versions(stage, artifacts, approvals || approvals_by_version(work_item)),
              & &1.public_id
            )
          end

        newest -- covered != [] or withdrawn_since?(artifacts, covered)

      nil ->
        false
    end
  end

  # Whether `approve_none!/4` wrote `approval`: one at a stage whose gate was `none` in
  # the process version the approval was recorded under.
  defp gate_none_approval?(%GateDecision{} = approval) do
    case Repo.get(Processes.Version, approval.process_version_id) do
      nil ->
        false

      version ->
        get_in(Processes.run_stage(version, approval.stage_id) || %{}, ["gate", "kind"]) == "none"
    end
  end

  # Whether an artifact with a version among `covered` now has a withdrawal as its newest
  # version (`Artifacts.withdrawn?/1`).
  defp withdrawn_since?(artifacts, covered) do
    Enum.any?(artifacts, fn artifact ->
      Artifacts.withdrawn?(artifact) and Enum.any?(artifact.versions, &(&1.public_id in covered))
    end)
  end

  # The newest approval of the stage `stage_id` that counts (`Apiary.Stages.Withdrawals`),
  # and that `moves`, the moves of a read (`moves_of/2`), do not withdraw; nil for none.
  defp last_approval(work_item, stage_id, moves \\ []) do
    from(d in GateDecision,
      as: :decision,
      where: d.work_item_id == ^work_item.id and d.stage_id == ^stage_id and d.kind == :approve,
      order_by: [desc: d.inserted_at],
      limit: 1
    )
    |> Withdrawals.counted(work_item, moves)
    |> Repo.one()
  end

  # A nil `scope` is an approval that the gate's change requests gave
  # (`pass_when_accepted/1`): it is `automatic`, with no member. `track` is the track an
  # approval or a move forward records, nil for the other kinds. `to_stage_id` is the
  # stage a move goes to, nil for the other kinds. `criteria` is the checked ids of the
  # acceptance criteria a note changes (`note_criteria/5`), [] for none.
  defp decide(
         scope,
         work_item,
         version,
         stage,
         kind,
         covered,
         artifact_version_id,
         note,
         fields
       ) do
    %GateDecision{
      public_id: PublicId.generate(GateDecision.prefix()),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: stage["id"],
      process_version_id: version.id,
      user_id: scope && scope.user.id,
      automatic: is_nil(scope),
      kind: kind,
      take_in: work_item.take_in,
      versions: covered,
      artifact_version_id: artifact_version_id,
      note: note,
      criteria: Keyword.get(fields, :criteria, []),
      track: fields[:track],
      left_stage_entered_at: if(kind == :move, do: work_item.stage_entered_at),
      to_stage_id: fields[:to_stage_id],
      escalation_id: fields[:escalation_id],
      inserted_at: fields[:at] || DateTime.utc_now()
    }
    |> PublicId.Insert.insert()
  end

  # The ids of the acceptance criteria that a person's note changes, `criteria` in
  # `opts`, checked and put in the order of the criteria (`NoteCriteria.checked/2`): an
  # id that is not one of the live criteria of the work item's newest acceptance criteria
  # is `{:error, {:invalid, :criteria}}`. With no note, and no comments that stand for one,
  # there is none to change, so the record keeps no criteria. The note goes to the run of the stage `reader_id` of
  # `version`: a move's target, else the current stage. Where the criteria are not locked
  # there (`NoteCriteria.locked?/2`), the page offers no boxes, and the record keeps no
  # criteria whatever `opts` has.
  defp note_criteria(_work_item, nil, _opts, _version, _reader_id), do: {:ok, []}

  defp note_criteria(work_item, _note, opts, version, reader_id) do
    if NoteCriteria.locked?(version.document, reader_id),
      do: NoteCriteria.checked(work_item, Keyword.get(opts, :criteria, [])),
      else: {:ok, []}
  end

  defp version_of(_work_item, nil), do: :ok

  defp version_of(work_item, id) when is_binary(id) do
    known? =
      work_item
      |> Artifacts.list()
      |> Enum.any?(fn artifact -> Enum.any?(artifact.versions, &(&1.public_id == id)) end)

    if known?, do: :ok, else: {:error, :not_found}
  end

  defp version_of(_work_item, _id), do: {:error, :not_found}

  # The stage a Move back of `escalation` enters: an earlier stage (`earlier/3`), or the
  # escalated stage, which starts again at its first entry, where the stage has an earlier
  # stage or the return of the entry at the work item's position names it (`return_to/3`).
  # Any other stage is `:not_earlier`.
  defp back_target(work_item, version, stage, escalation, stage_id) do
    restart? =
      stage_id == stage["id"] and
        (stage_index(version, stage) != 0 or
           return_to(escalation, work_item, stage) == stage_id)

    if restart?, do: {:ok, stage}, else: earlier(version, stage, stage_id)
  end

  defp earlier(version, stage, stage_id) do
    ids = Enum.map(process_stages(version, stage), & &1["id"])
    here = Enum.find_index(ids, &(&1 == stage["id"]))
    there = Enum.find_index(ids, &(&1 == stage_id))

    if is_integer(there) and there < here,
      do: {:ok, Processes.run_stage(version, stage_id)},
      else: {:error, :not_earlier}
  end

  ## Escalations

  # accepted/2 is the newest escalation of the work item at the stage `stage_id` that a
  # member accepted as it is: `%{by:, at:}`, the member's account id and when the member
  # accepted it; nil for none.
  @doc false
  @spec accepted(WorkItem.t(), String.t()) :: %{by: Ecto.UUID.t() | nil, at: DateTime.t()} | nil
  def accepted(%WorkItem{id: id}, stage_id) when is_binary(stage_id) do
    Repo.one(
      from e in Escalation,
        where: e.work_item_id == ^id and e.stage_id == ^stage_id and e.resolution == :accept,
        order_by: [desc: e.resolved_at],
        limit: 1,
        select: %{by: e.resolved_by_id, at: e.resolved_at}
    )
  end

  # The open escalation of the row whose place `work_item` carries; one with no row
  # counts for the taken-in row.
  defp open_escalation(work_item) do
    row =
      case {side?(work_item), work_item.taken_in_work_item_process_id} do
        {true, _taken_in} ->
          dynamic([e], e.work_item_process_id == ^work_item.process_row_id)

        {false, nil} ->
          dynamic([e], is_nil(e.work_item_process_id))

        {false, taken_in} ->
          dynamic([e], is_nil(e.work_item_process_id) or e.work_item_process_id == ^taken_in)
      end

    Repo.one(
      from e in Escalation,
        where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at),
        where: ^row
    )
  end

  # The row that an escalation of `work_item` asks for (`escalations.work_item_process_id`).
  defp escalation_row(%WorkItem{} = work_item),
    do: work_item.process_row_id || work_item.taken_in_work_item_process_id

  # The open escalation of the work item, stored now for a work item that the migration
  # placing open work items placed as escalated without one; else `{:error, :not_escalated}`,
  # as for a stage that waits for answers with an escalation open: open questions come
  # first.
  defp escalation!(work_item, version, stage) do
    case escalation_now(work_item, version, stage) do
      %Escalation{id: nil} = placed -> PublicId.Insert.insert!(placed)
      %Escalation{} = open -> open
      nil -> {:error, :not_escalated}
    end
  end

  # The open escalation of an escalated work item, else the one that stands for it, not
  # stored (`placed_escalation/3`); nil for a work item that is not escalated.
  # `escalation!/3` stores the second; a read of an act reads it as it is.
  defp escalation_now(%WorkItem{stage_state: :escalated} = work_item, version, stage),
    do: open_escalation(work_item) || placed_escalation(work_item, version, stage)

  defp escalation_now(_work_item, _version, _stage), do: nil

  # An escalated work item with no open escalation: its run stopped before the stage runner
  # placed it. The escalation that stands for it, not stored.
  defp placed_escalation(%WorkItem{stage_state: :escalated} = work_item, version, stage) do
    run =
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
          where: ^row_runs(work_item),
          order_by: [desc: r.attempt],
          limit: 1
      )

    %Escalation{
      public_id: PublicId.generate(Escalation.prefix()),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      stage_id: stage["id"],
      process_version_id: version.id,
      round: work_item.stage_round || 0,
      cause: :run_stopped,
      run_id: run && run.id,
      work_item_process_id: escalation_row(work_item),
      inserted_at: DateTime.utc_now()
    }
  end

  defp placed_escalation(_work_item, _version, _stage), do: nil

  # Resolves an open escalation of the work item, if one is open, with `resolution`.
  defp close_open(work_item, resolution, scope, note) do
    case open_escalation(work_item) do
      nil -> :ok
      escalation -> resolve!(escalation, resolution, scope, note)
    end
  end

  defp resolve!(escalation, resolution, scope, note) do
    {1, _rows} =
      Repo.update_all(from(e in Escalation, where: e.id == ^escalation.id),
        set: [
          resolution: resolution,
          resolved_by_id: scope && scope.user && scope.user.id,
          resolved_at: DateTime.utc_now(),
          note: note,
          criteria: escalation.criteria
        ]
      )

    :ok
  end

  defp escalation_map(nil, _work_item, _version, _stage, _outputs, _artifacts, _scope), do: nil

  defp escalation_map(
         %Escalation{} = escalation,
         work_item,
         version,
         stage,
         outputs,
         artifacts,
         scope
       ) do
    run = escalation.run_id && Repo.get(DispatchRun, escalation.run_id)
    # A run whose record keeps no answer reads whether it is a run of Explore as
    # `explore_run?/1` does, with nothing written.
    run = run && in_row(%{run | explore: explore_run?(run)}, work_item)
    stopped = run_stopped?(run, artifacts)

    %{
      cause: escalation.cause,
      points:
        escalation
        |> shown_points(run, stopped, work_item, stage, outputs)
        |> with_reader_action(escalation, run, work_item, scope),
      # What sent the work item back to the stage (`returned_findings/3`), each with the
      # name of the stage it comes from.
      returned: returned(work_item, version, stage, escalation),
      no_verdict: escalation.cause == :run_stopped and is_struct(run) and not stopped,
      paused: StopCause.paused_stage?(escalation, run),
      round: escalation.round,
      run: run && %{id: run.id, attempt: run.attempt, workflow: run.workflow},
      build_run: build_run(run, escalation),
      set_up_step: StopCause.set_up_step(run),
      return_to: return_to(escalation, work_item, stage),
      # Whether it is a question of runs of processes that start besides at take in alone.
      side_workflow: Points.side_workflow?(escalation.points || []),
      # Whether a process that such a question is about reads feedback, so its note.
      side_reads_note: side_reads_note?(escalation, work_item),
      # Whether it asks at a file's chain limit (`Apiary.Stages.Points.chain_limit/4`).
      chain: Enum.any?(escalation.points || [], &match?(%{"chain" => _}, &1)),
      unknown_kind: escalated_kind(escalation, run),
      inserted_at: escalation.inserted_at
    }
  end

  defp side_reads_note?(%Escalation{points: points}, work_item) do
    ids = for %{"side_workflow" => id} when is_binary(id) <- points || [], do: id

    ids != [] and
      Repo.get!(Workspace, work_item.workspace_id)
      |> newest_entries()
      |> Enum.any?(&(&1["id"] in ids and match?(%{"feedback" => _new}, &1["when"])))
  end

  # The kind of the verdict that escalated, where Qory Apiary does not know it
  # (`unknown_kind/1`): the newest verdict of the escalation's run, for cause `escalate`;
  # nil otherwise, and for a file the store cannot read.
  defp escalated_kind(%Escalation{cause: :escalate}, %DispatchRun{} = run) do
    with %{} = version <- Artifacts.newest_of_run(run, "verdict", "main"),
         {:ok, document} <- Artifacts.stored_json(version) do
      unknown_kind(document)
    else
      _none -> nil
    end
  end

  defp escalated_kind(_escalation, _run), do: nil

  # The stage that the return key at the work item's entry, outside a loop or in a loop's
  # body, is set to (choice 10), for an
  # escalation at the return limit, so Move back stands for that stage; nil otherwise.
  defp return_to(%Escalation{cause: :return_limit}, work_item, stage) do
    with %{entry: entry, loop_entry: loop_entry} <- position(work_item, stage),
         %{"return" => %{"stage" => stage_id}} <- placed_entry(stage, entry, loop_entry) do
      stage_id
    else
      _other -> nil
    end
  end

  defp return_to(_escalation, _work_item, _stage), do: nil

  # The escalation's points. An escalation with none (one open when points replaced its
  # gaps, or `placed_escalation/3`) shows the points the stage runner writes for its cause
  # (`Apiary.Stages.Runner`), from what the stage reads now: the round limit, with the
  # failed checks where the work item is past the sequence's end; the failed checks (none
  # where every output exists now, as the failed types are not kept); why the run stopped
  # (`run_stopped?/2`, `stopped_run_points/2`); else no verdict, also with no run. A
  # run's `escalate` with no points shows none.
  defp shown_points(
         %Escalation{points: [_ | _] = points},
         _run,
         _stopped,
         _work_item,
         _stage,
         _outputs
       ),
       do: points

  defp shown_points(
         %Escalation{cause: :round_limit, round: round},
         _run,
         _stopped,
         work_item,
         stage,
         outputs
       )
       when is_integer(round) and round > 0 do
    rounds = shown_rounds(stage, entry(work_item, stage)) || round
    checks = if past_end?(stage, work_item), do: missing(outputs), else: []

    Points.round_limit(round, rounds, []) ++
      Points.check_failed(checks, stage["name"])
  end

  defp shown_points(
         %Escalation{cause: :check_failed},
         _run,
         _stopped,
         _work_item,
         stage,
         outputs
       ),
       do: Points.check_failed(missing(outputs), stage["name"])

  # A run that pushed a verdict that does not count shows its stop cause where it has one,
  # as its end wrote it (`pushed_points/2`).
  defp shown_points(%Escalation{cause: :run_stopped}, run, stopped, work_item, _stage, _outputs) do
    cond do
      stopped ->
        stopped_run_points(run, work_item)

      match?(%DispatchRun{explore: false, end_cause: c} when c != nil, run) ->
        pushed_points(run, work_item)

      true ->
        Points.no_verdict()
    end
  end

  defp shown_points(_escalation, _run, _stopped, _work_item, _stage, _outputs), do: []

  # The point of a run that stopped with the action of the page's reader in place of its
  # stored fix (`StopCause.action/4`), read from the run's end code as the page is shown:
  # the stored fix is the same for every reader. An action that says what to do if the run
  # fails again keeps the stored fix before it, and marks the point `after_round`, so that
  # Run another round stays the first thing to do (`StopCause.follows_fix?/1`). A point
  # whose reader's action is the same as everyone's, and a page with no scope, keep the
  # stored fix.
  defp with_reader_action(
         [%{} = point],
         %Escalation{cause: :run_stopped},
         %DispatchRun{} = run,
         work_item,
         %Scope{} = scope
       ) do
    case StopCause.action(:read, run, work_item, StopCause.reader(scope)) do
      nil ->
        [point]

      action ->
        if StopCause.follows_fix?(run) do
          fix =
            case point["fix"] do
              stored when is_binary(stored) and stored != "" -> stored <> " " <> action
              _none -> action
            end

          [point |> Map.put("fix", fix) |> Map.put("after_round", true)]
        else
          [Map.put(point, "fix", action)]
        end
    end
  end

  defp with_reader_action(points, _escalation, _run, _work_item, _scope), do: points

  # Whether the work item is past its sequence's last entry, where the stage runner runs
  # the checks (`Runner.at_end?/2`): a loop that reaches its round limit there writes the
  # failed checks with it, one that reaches it in its body does not.
  defp past_end?(stage, work_item) do
    case position(work_item, stage) do
      %{} = position -> Runner.at_end?(stage, position)
      nil -> false
    end
  end

  # Whether the escalation's run stopped as the stage runner read its end: a run with no
  # end did not; a run of a workflow other than Explore that ended by its exit and pushed
  # a verdict named `main` ended with that verdict (`reported_result/3`), so its
  # `run_stopped` is one of no verdict; else `stopped?/1`. `artifacts` is the work item's
  # artifacts with their versions (`Artifacts.list/1`).
  defp run_stopped?(%DispatchRun{end_cause: nil}, _artifacts), do: false

  defp run_stopped?(%DispatchRun{explore: false, end_cause: :run_ended} = run, artifacts),
    do:
      (Cancel.dispatch_run_cancelled?(run) or not pushed_verdict?(run, artifacts)) and
        stopped?(run)

  defp run_stopped?(%DispatchRun{} = run, _artifacts), do: stopped?(run)
  defp run_stopped?(nil, _artifacts), do: false

  defp pushed_verdict?(%DispatchRun{id: id}, artifacts) do
    Enum.any?(artifacts, fn artifact ->
      artifact.type == "verdict" and artifact.name == "main" and
        artifact.versions |> Enum.filter(&(&1.run_id == id)) |> unlisted() != []
    end)
  end

  # The point of why `run` stopped, as its end wrote it: for a run of Explore that pushed a
  # proposal before its registered run failed, the proposal's version
  # (`explore_result/3`); else its stop cause (`stopped_points/2`).
  defp stopped_run_points(%DispatchRun{explore: true} = run, work_item) do
    case failed_proposal(run) do
      nil -> stopped_points(run, work_item)
      version -> Points.run_stopped(StopCause.failed_after_proposal(run, work_item, version), nil)
    end
  end

  defp stopped_run_points(run, work_item), do: stopped_points(run, work_item)

  # For a run that stopped because its environment's build failed, the public id of the
  # run whose end ended it, whose page has the build's log (`StopCause.build_run/2`); nil
  # otherwise.
  defp build_run(%DispatchRun{end_cause: :build_failed} = run, %Escalation{work_item_id: id}) do
    case StopCause.build_run(run, at_row(Repo.get!(WorkItem, id))) do
      %{public_id: public_id} -> public_id
      nil -> nil
    end
  end

  defp build_run(_run, _escalation), do: nil

  ## Outputs, inputs and approvals

  # The newest version of each name of each output type made in the stage by a session of
  # a workflow of the stage, in the stage's order of types and `Artifacts.name_order/1`
  # within a type: what an approval at a gate `none` covers (`passed_versions/4`), so each
  # scenario's film keeps its version beside the others. A version's `workflow` is that of
  # the session that pushed it; the stage's workflows are those of its sequence (`Processes.workflows/1`),
  # which its runs and sessions are queued with. A version of another workflow, of a
  # person, or with no workflow is left out; a name with only such versions has none.
  # A workflow of the stage may still write any of its output types: in the software
  # factory, the harness's push check of `build-plan` refuses a build plan from any
  # workflow but the one that plans the build before the push reaches Qory Apiary, and
  # qory reads the build plan by its writer's workflow.
  defp newest_outputs(stage, artifacts) do
    workflows = Processes.workflows(stage)
    by_stage? = &(is_binary(&1.workflow) and &1.workflow in workflows)

    for output <- Map.get(stage, "outputs", []),
        {_name, version} <- newest_names(artifacts, output["type"], stage["id"], by_stage?),
        do: version
  end

  # The version of each name of each output type of `stage` that its gate shows, in the
  # stage's order of types and `Artifacts.name_order/1` within a type (`gate_names/4`).
  # `approvals` is `approvals_by_version/1`.
  defp gate_versions(stage, artifacts, approvals) do
    for output <- Map.get(stage, "outputs", []),
        {_name, version} <- gate_names(artifacts, output["type"], stage["id"], approvals),
        do: version
  end

  # The version of each name of `type` that the gate of `stage_id` shows, as `{name,
  # version}` in `Artifacts.name_order/1`: the newest version of the name made in the
  # stage (`newest_names/3`), or a higher-numbered version of that artifact that a
  # person's approval that counts lists or that is its change (`listed_higher/3`), which
  # every later run reads (`read_version/7`). So a person approves the text the runs use.
  # After a move back, an approval of the stage moved to or of a later one no longer counts
  # (`Apiary.Stages.Withdrawals`): a version it listed is shown only as a change.
  defp gate_names(artifacts, type, stage_id, approvals) do
    for {name, start} <- newest_names(artifacts, type, stage_id) do
      artifact = Enum.find(artifacts, &(&1.id == start.artifact_id))
      {name, listed_higher(artifact, start, approvals)}
    end
  end

  # The version of `type` that the gate shows for the output as a whole: that of the name
  # whose newest version made in the stage is the newest (`newest_made_in/3`), taken as
  # `gate_names/4` takes it.
  defp gate_version(artifacts, type, stage_id, approvals) do
    case newest_made_in(artifacts, type, stage_id) do
      nil ->
        nil

      start ->
        artifacts |> Enum.find(&(&1.id == start.artifact_id)) |> listed_higher(start, approvals)
    end
  end

  # The highest-numbered version of `artifact` above `start` that a person's approval in
  # `approvals` lists (`person_approval?/1`; only approvals that count,
  # `approvals_by_version/1`), or that is the artifact's change, which no approval lists yet
  # (`artifact_change/2`); else `start`. A withdrawal and a version that does not count
  # (`Artifacts.cancelled?/1`) are never taken.
  defp listed_higher(artifact, start, approvals) do
    change = artifact_change(artifact, listed(approvals))

    artifact.versions
    |> Enum.filter(fn v ->
      v.number > start.number and not v.withdrawn and not Artifacts.cancelled?(v) and
        ((change != nil and v.public_id == change.public_id) or
           Enum.any?(Map.get(approvals, v.public_id, []), &person_approval?/1))
    end)
    |> Enum.max_by(& &1.number, fn -> start end)
  end

  # Whether an approval of `approvals_by_version/1` is one at a person's gate, which lists
  # each version the gate showed: a person's, or that of the gate's change requests
  # (`pass_when_accepted/1`). One at a gate `none` is not, also where a member accepted
  # the escalation that ended such a stage (`approve_none!/4`).
  defp person_approval?(approval), do: not approval.gate_none

  # The versions an approval of `stage` records, in the order the gate shows them: the
  # versions its gate shows (`gate_versions/3`), then, with `changes?`, each version a
  # person's change made that no approval lists yet (`changed_versions/2`), as a person's
  # approval is the one that lists such a version. An approval is made only at the work
  # item's stage, so only there are the changes the gate's. Of two versions of one
  # artifact, such as a run's version at the gate and a change after it, the
  # higher-numbered one is taken, in the place of the first.
  defp recorded_versions(stage, artifacts, approvals, changes?) do
    changed = if changes?, do: changed_versions(artifacts, listed(approvals)), else: []
    highest_each(gate_versions(stage, artifacts, approvals) ++ changed)
  end

  # `versions` with one version of each artifact, its highest-numbered one, in the place
  # of the artifact's first.
  defp highest_each(versions) do
    highest =
      versions
      |> Enum.group_by(& &1.artifact_id)
      |> Map.new(fn {id, of_artifact} -> {id, Enum.max_by(of_artifact, & &1.number)} end)

    versions |> Enum.uniq_by(& &1.artifact_id) |> Enum.map(&highest[&1.artifact_id])
  end

  # The versions of the types the process delivers (`Processes.delivered_entries/1`) that
  # runs of processes that start besides at take in made in `stage` in the work item's
  # take in, newest first of each artifact. Such a run goes on at the stage's gate, so an
  # approval covers the newest of each artifact, and the gate lists those made since the
  # reader last saw it asking (`changes_since/4`). None of an artifact whose newest version
  # that counts is another, as one that an earlier stage made after a move back. A run of
  # another process row of the work item than the one `work_item` carries
  # (`dispatch_runs.work_item_process_id`) goes on in that process's own stages: its
  # versions count at any stage.
  defp delivered_versions(%WorkItem{take_in: take_in} = work_item, version, stage, artifacts) do
    types = delivered_types(version)
    row = if side?(work_item), do: work_item.process_row_id

    made =
      for artifact <- artifacts,
          artifact.type in types and not Artifacts.withdrawn?(artifact),
          %{run: %DispatchRun{take_in: ^take_in}} = made <- artifact.versions,
          made.stage_id == stage["id"] or other_row?(made.run, row),
          not made.withdrawn and not Artifacts.cancelled?(made),
          do: made

    made = Enum.filter(made, &(other_row?(&1.run, row) or is_binary(&1.run.list_entry_id)))

    newest = for a <- artifacts, v = Artifacts.newest_counted(a), v in made, do: v.artifact_id
    Enum.filter(made, &(&1.artifact_id in newest))
  end

  # gate_delivered/3 is the versions of `delivered_versions/4` that an approval of the work
  # item's stage records (`approve_locked/7`), the newest of each artifact, for the work
  # item page's input frames (`ApiaryWeb.WorkItemLive.StageTab.input_frames/5`).
  @doc false
  @spec gate_delivered(WorkItem.t(), Processes.Version.t(), [map]) :: [map]
  def gate_delivered(%WorkItem{stage_id: id} = work_item, version, artifacts),
    do: work_item |> delivered_versions(version, %{"id" => id}, artifacts) |> highest_each()

  # Whether `run` steps a process row other than `row`, nil for the taken-in one.
  defp other_row?(%DispatchRun{work_item_process_id: id}, row),
    do: is_binary(id) and id != row

  # gate_frames/3 is the versions the work item page frames on the tab of the stage
  # `stage_id` of the process version `version`, the work item's
  # (`ApiaryWeb.WorkItemLive.StageTab.frames/1`), each with its artifact's type and name.
  # At the work item's stage, until its last stage is done, they are the versions an
  # approval would record now (`recorded_versions/4`, the set `approve_locked/7` lists).
  # At any other stage with a person's approval that counts, they are the versions the
  # newest such approval recorded, in its order; with none, the versions its gate shows. []
  # for a stage the version does not have.
  @doc false
  @spec gate_frames(WorkItem.t(), Processes.Version.t(), String.t()) :: [
          %{type: String.t(), name: String.t(), version: Artifacts.Version.t()}
        ]
  def gate_frames(%WorkItem{} = work_item, %Processes.Version{} = version, stage_id)
      when is_binary(stage_id) do
    case Processes.run_stage(version, stage_id) do
      nil ->
        []

      stage ->
        artifacts = Artifacts.list(work_item)
        by_id = Map.new(artifacts, &{&1.id, &1})

        for version <- framed_versions(work_item, stage, artifacts) do
          %{
            type: by_id[version.artifact_id].type,
            name: by_id[version.artifact_id].name,
            version: version
          }
        end
    end
  end

  defp framed_versions(work_item, stage, artifacts) do
    here? = work_item.stage_id == stage["id"]

    approval =
      if not here? or work_item.stage_state == :done,
        do: last_person_approval(work_item, stage["id"])

    if approval do
      by_public_id = for a <- artifacts, v <- a.versions, into: %{}, do: {v.public_id, v}
      for id <- approval.versions, version = by_public_id[id], version != nil, do: version
    else
      recorded_versions(stage, artifacts, approvals_by_version(work_item), here?)
    end
  end

  # What an approval at a gate `none` covers: the stage's newest outputs
  # (`newest_outputs/2`), and its versions of the types the process delivers that runs of
  # processes that start besides at take in made (`delivered_versions/4`).
  defp passed_versions(work_item, version, stage, artifacts) do
    highest_each(
      newest_outputs(stage, artifacts) ++
        delivered_versions(work_item, version, stage, artifacts)
    )
  end

  # The artifacts that a run in `target` reads: of a type that `version` delivers
  # (`delivered_types/1`), only the one named for the target's collection
  # (`Apiary.Artifacts.Delivery.name/1`); all of them for no target.
  defp of_target(artifacts, _version, nil), do: artifacts

  defp of_target(artifacts, version, %{collection_external_ref: collection}) do
    types = delivered_types(version)
    name = Delivery.name(collection)
    Enum.reject(artifacts, &(&1.type in types and &1.name != name))
  end

  # The types the process delivers, as the harness of `version` declares them.
  defp delivered_types(version) do
    for entry <- version |> Processes.harness_template() |> Processes.delivered_entries(),
        do: entry["name"]
  end

  # The newest approval that counts (`Apiary.Stages.Withdrawals`) at a gate that was not
  # `none` in the process version it was recorded under, as `approvals_by_version/1` reads
  # it: of the stage `stage_id`, a person's or that of its change requests
  # (`pass_when_accepted/1`); for nil, of any stage, a person's alone, as only a person
  # saw the gate. nil for none.
  defp last_person_approval(work_item, stage_id \\ nil)
  defp last_person_approval(%WorkItem{take_in: nil}, _stage_id), do: nil

  defp last_person_approval(work_item, stage_id) do
    which =
      if stage_id, do: dynamic([d], d.stage_id == ^stage_id), else: dynamic([d], not d.automatic)

    from(d in GateDecision,
      as: :decision,
      join: v in Processes.Version,
      on: v.id == d.process_version_id,
      where: ^which,
      where:
        d.work_item_id == ^work_item.id and d.kind == :approve and
          not fragment(
            """
            COALESCE((SELECT s -> 'gate' ->> 'kind' = 'none'
                      FROM jsonb_array_elements(COALESCE(? -> 'stages',
                        jsonb_path_query_array(?, '$.processes[*].stages[*]'))) AS s
                      WHERE s ->> 'id' = ? LIMIT 1), false)
            """,
            v.document,
            v.document,
            d.stage_id
          ),
      order_by: [desc: d.inserted_at],
      limit: 1
    )
    |> Withdrawals.counted(work_item)
    |> Repo.one()
  end

  # The newest version of each name of `type` made in `stage_id` for which `keep` is true,
  # as `newest_made_in/4` takes one: `{name, version}`, in `Artifacts.name_order/1`.
  defp newest_names(artifacts, type, stage_id, keep \\ fn _version -> true end) do
    for artifact <- Enum.sort_by(artifacts, &Artifacts.name_order(&1.name)),
        artifact.type == type,
        version = newest_made_in([artifact], type, stage_id, keep),
        version != nil,
        do: {artifact.name, version}
  end

  # A version that does not count is never taken (`Artifacts.cancelled?/1`),
  # and neither is a withdrawal, a version of a withdrawn name (`Artifacts.withdrawn?/1`),
  # or a verdict of a `:list` session (`stage_versions/1`).
  defp newest_made_in(artifacts, type, stage_id, keep \\ fn _version -> true end) do
    artifacts
    |> Enum.filter(&(&1.type == type and not Artifacts.withdrawn?(&1)))
    |> Enum.flat_map(&stage_versions/1)
    |> Enum.filter(
      &(&1.stage_id == stage_id and not &1.withdrawn and not Artifacts.cancelled?(&1) and
          keep.(&1))
    )
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.number}, fn -> nil end)
  end

  # An output with a condition is required only while its condition does not hold it back
  # (`Runner.required?/2`), with `facts` as `condition_facts/6` reads them, read here for
  # nil. Each output's `version` is the one the gate shows (`gate_versions/3`).
  # `approvals` is `approvals_by_version/1`, read here for nil. A type of
  # `Delivery.undelivered/2` is not required, nor, while the work item waits at the
  # stage's gate or the stage is escalated, is a type that no run of a stage with a
  # workflow was asked to make (`asked_outputs/3`).
  defp outputs(work_item, version, stage, artifacts, facts \\ nil, approvals \\ nil) do
    approvals = approvals || approvals_by_version(work_item)
    facts = facts || condition_facts(work_item, version, stage, artifacts, true, approvals)

    undelivered = Delivery.undelivered(work_item, version)
    asked = if stopped_at?(work_item, stage), do: asked_outputs(work_item, version, stage)

    for output <- Map.get(stage, "outputs", []) do
      type = output["type"]
      version = gate_version(artifacts, type, stage["id"], approvals)

      check =
        cond do
          reported?(output) -> :not_checked
          type == "verdict" and is_nil(newest_made_in(artifacts, type, stage["id"])) -> :missing
          Artifacts.exists?(work_item, stage["id"], type) -> :passed
          true -> :missing
        end

      %{
        type: type,
        required:
          Runner.required?(output, facts) and type not in undelivered and
            asked?(asked, type, facts),
        version: version && %{id: version.public_id, number: version.number},
        names:
          for(
            {name, named} <- gate_names(artifacts, type, stage["id"], approvals),
            do: %{name: name, id: named.public_id, number: named.number}
          ),
        check: check
      }
    end
  end

  # The output entries of `stage` that its runs in the work item's take in were asked to
  # make: the stage's outputs in the process version each run was queued on, `version`'s
  # for a run with none. So a process changed under a waiting work item asks nothing new
  # of runs that ended. Nil for a stage with no workflow, whose people make its outputs,
  # and for a work item with no take in.
  defp asked_outputs(%WorkItem{take_in: nil}, _version, _stage), do: nil

  defp asked_outputs(work_item, version, stage) do
    if Runner.people?(stage) do
      nil
    else
      explore? = explore_stage_in(version) == stage["id"]

      ids =
        Repo.all(
          from d in DispatchRun,
            as: :dispatch,
            where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
            where: ^Explore.at_stage(stage["id"], explore?),
            distinct: true,
            select: d.process_version_id
        )

      documents =
        Repo.all(
          from v in Processes.Version,
            where: v.id in ^Enum.reject(ids, &is_nil/1),
            select: v.document
        )

      documents = if nil in ids, do: [version.document | documents], else: documents
      for document <- documents, output <- outputs_of(document, stage["id"]), do: output
    end
  end

  defp outputs_of(document, stage_id) do
    case Processes.run_stage(document, stage_id) do
      %{} = stage -> Map.get(stage, "outputs", [])
      nil -> []
    end
  end

  # Whether the work item waits at the gate of `stage`, or `stage` is escalated.
  defp stopped_at?(%WorkItem{stage_id: id, stage_state: state}, %{"id" => id})
       when state in [:at_gate, :escalated],
       do: true

  defp stopped_at?(_work_item, _stage), do: false

  defp asked?(nil, _type, _facts), do: true

  defp asked?(asked, type, facts),
    do: Enum.any?(asked, &(&1["type"] == type and Runner.required?(&1, facts)))

  # missing_outputs/1 is the required output types of the work item's stage whose Exists
  # check fails, in the stage's order (`outputs/6`); [] for a work item the runner has not
  # placed.
  @doc false
  @spec missing_outputs(WorkItem.t()) :: [String.t()]
  def missing_outputs(%WorkItem{} = work_item) do
    work_item = at_row(Repo.get!(WorkItem, work_item.id))

    case placed(work_item) do
      {:ok, version, stage} ->
        missing(outputs(work_item, version, stage, Artifacts.list(work_item)))

      :not_placed ->
        []
    end
  end

  defp missing(outputs), do: for(%{required: true, check: :missing, type: t} <- outputs, do: t)

  # The required output types that Accept as it is requires: `missing`, where an accept
  # at the work item's place takes the stage to its gate (`Runner.accept_to_gate?/3`, on
  # `facts`); none where it starts the next entry, as the checks run at the sequence's
  # end. A work item with no place in the sequence, as the migration placed some, counts
  # as at its gate.
  defp accept_needs(_work_item, _stage, _facts, []), do: []

  defp accept_needs(work_item, stage, facts, missing) do
    case position(work_item, stage) do
      nil -> missing
      at -> if accept_to_gate?(work_item, stage, at, facts), do: missing, else: []
    end
  end

  # Whether an accept takes the work item's stage to its gate. Where the stage runs the
  # workflow at the work item's place no more, an accept starts the stage (`step/4`).
  defp accept_to_gate?(work_item, stage, position, facts),
    do: kept_place?(work_item, stage) and Runner.accept_to_gate?(stage, position, facts)

  # Whether the entry that an accept starts only runs after another in one run
  # (`Runner.accept_joins?/3`, on `facts/4`): such an accept is not offered (`status/2`) and
  # is refused (`accept_outputs/4`).
  defp accept_joins?(work_item, stage, facts) do
    case position(work_item, stage) do
      nil -> false
      at -> kept_place?(work_item, stage) and Runner.accept_joins?(stage, at, facts)
    end
  end

  # accept_entry/5 is the name of the entry of the stage that an accept of the open
  # escalation `escalation` starts, else its workflow (`Runner.entry_name/2`), where the
  # accept does not take the stage to its gate (`Runner.accept_to_gate?/3`); else nil.
  # The entry is the one whose run the runner's step queues in the stage, after loops and
  # `when`/`unless` conditions, or whose workflow the stage then waits for
  # (`started_entry/2`). `read` is what `status/2` has read (`facts/4`): the gate test
  # reads only the condition facts, and the other facts are read only where the accept
  # does not go to the gate. It is in the version the work item is in
  # (`Processes.version_for/1`); the accept button of an escalation reads the name of the
  # entry of `accept_starts/1`, in the version the accept runs in.
  defp accept_entry(
         %WorkItem{stage_state: :escalated} = work_item,
         version,
         stage,
         %Escalation{cause: cause},
         read
       ) do
    with %{} = position <- position(work_item, stage),
         false <- accept_to_gate?(work_item, stage, position, Keyword.fetch!(read, :conditions)) do
      facts = findings_accepted(facts(work_item, version, stage, read))
      work_item |> step(stage, {:accept, cause}, facts) |> started_entry(stage)
    else
      _gate -> nil
    end
  end

  defp accept_entry(_work_item, _version, _stage, _escalation, _read), do: nil

  # The entry of `stage` that the runner's `outcome` of an accept starts: the entry of its
  # first `:queue`, where no `:advance` or `{:return, _}` comes first, as those enter
  # another stage; with none, the entry whose workflow the stage waits for
  # (`:waiting_workflow`), which the accept starts once the harness lists it. nil for
  # none.
  defp started_entry(%{actions: actions} = outcome, stage) do
    first =
      Enum.find(actions, fn action ->
        match?({:queue, _spec}, action) or action == :advance or
          match?({:return, _stage_id}, action)
      end)

    case {first, outcome} do
      {{:queue, spec}, _outcome} -> Runner.entry_name(stage, spec)
      {nil, %{state: :waiting_workflow, position: at}} -> Runner.entry_name(stage, at)
      _other -> nil
    end
  end

  # accept_starts/1 is what an accept of the work item's open escalation starts, read
  # in one step, by the runner's rules on the facts read now: `entry`, the entry
  # whose name the accept button shows (`accept_entry/5`), nil where the accept takes the
  # stage to its gate; `run`, the run it queues, with the name of the stage it runs in, as
  # `starts_in/4` finds it, from the same step; and `version`, the id of the version whose
  # escalation it read, nil where it read none: the work item is not in a stage of that
  # version, the checks before the runner's step refuse the accept (`escalation_checks/4`),
  # or its questions cannot be read. The spend dialog reads them, so its title, its button
  # and its line come from one step, and the accept button reads `entry`.
  @doc false
  @spec accept_starts(WorkItem.t()) :: %{
          entry: String.t() | nil,
          run: {:run, String.t(), String.t()} | :none,
          version: Ecto.UUID.t() | nil
        }
  def accept_starts(%WorkItem{id: id} = work_item) do
    by_member(fn ->
      with %WorkItem{state: :exploring} = work_item <- at_row(Repo.get(WorkItem, id)),
           {:ok, version, stage} <- placed(work_item),
           {:ok, %Escalation{cause: cause} = escalation} <-
             escalation_checks(work_item, version, stage, :accept),
           %{} = position <- position(work_item, stage) do
        facts = findings_accepted(facts(work_item, version, stage))

        if accept_needs(work_item, stage, facts, facts.failed_checks) == [] do
          outcome = step(work_item, stage, {:accept, cause}, facts)

          entry =
            if accept_to_gate?(work_item, stage, position, facts),
              do: nil,
              else: started_entry(outcome, stage)

          %{
            entry: entry,
            run:
              queued(
                work_item,
                version,
                stage,
                outcome.actions,
                & &1,
                & &1,
                returned_read(work_item, stage, escalation)
              ),
            version: version.id
          }
        else
          %{entry: nil, run: :none, version: version.id}
        end
      else
        _other ->
          %{entry: nil, run: starts_in(work_item, :accept), version: nil}
      end
    end)
  rescue
    # The accept itself is refused, with the store's error, when the person confirms it.
    Apiary.Stages.QuestionsUnreadable -> %{entry: nil, run: :none, version: nil}
  end

  # A stage is approved only once every required output exists. The refusal is set by
  # who makes the outputs: people (a stage with no workflow, § 4) or the stage's runs.
  defp outputs_exist(work_item, version, stage) do
    case missing(outputs(work_item, version, stage, Artifacts.list(work_item))) do
      [] ->
        :ok

      types ->
        cond do
          Runner.people?(stage) ->
            {:error, {:outputs_missing, types}}

          to = changes_return(version, stage) ->
            {:error, {:outputs_not_written, types, to}}

          true ->
            {:error, {:outputs_not_written, types}}
        end
    end
  end

  # The name of the stage that Request changes at the gate returns the work item to
  # (`gate_return_id/2`); nil where it runs the stage again.
  defp changes_return(version, stage) do
    case gate_return_id(version, stage) do
      nil -> nil
      stage_id -> Processes.run_stage(version, stage_id)["name"]
    end
  end

  # The id of the stage that Request changes at `stage`'s gate returns the work item to,
  # as `request_changes/5` steps it (`Runner.step/4`, whose first case is
  # `Runner.gate_return/2`): the stage of the first entry with a return key to an earlier
  # stage, which is all that read needs of the facts. nil for none.
  defp gate_return_id(version, stage) do
    Runner.gate_return(stage, %{earlier: earlier_names(version, stage)})
  end

  # D6: a `reported` check is stored and not checked in this version.
  defp reported?(%{"check" => %{"reported" => _outcome}}), do: true
  defp reported?(_output), do: false

  # `required` is false for an input whose condition holds it back (`Runner.unmet/2`), for
  # a type of `Delivery.undelivered/2` or of `waived/3`, and for one that Qory Apiary alone writes
  # (`Type.input_only/0`) that the work item has no version of, as a work item with a ticket: the stage does not wait for it. `facts` are those of `condition_facts/6`. `approvals` is
  # `approvals_by_version/1`, and `moves` the moves of a read (`moves_of/2`), as
  # `read_version/7` takes them.
  defp inputs(work_item, version, stage, artifacts, facts, approvals, moves \\ []) do
    chosen =
      for input <- Map.get(stage, "inputs", []),
          do:
            {input,
             read_version(work_item, version, stage, artifacts, input["type"], approvals, moves)}

    times = decision_times(work_item, for({_input, v} <- chosen, v != nil, do: v))
    undelivered = Delivery.undelivered(work_item, version) ++ waived(work_item, version, stage)

    for {input, version} <- chosen do
      %{
        type: input["type"],
        required:
          Runner.input_required?(input, facts) and input["type"] not in undelivered and
            (version != nil or input["type"] not in Type.input_only()),
        version: version && version_map(version, approvals, times)
      }
    end
  end

  # waived/3 is the types that only a stage that the take in passed over as it started at
  # a later stage makes as outputs (`start_at/4`: a stage skip `started_later` of the take
  # in, which a move into that stage deletes), which `stage` of `version` does not require
  # as inputs: the outputs of such stages before `stage`, but those that another stage
  # before it makes. [] for a take in with no such stage, and for a work item not taken in.
  # A work item with no `start_stage_id` started at the first stage, so it has no such
  # stage and the skips are not read.
  defp waived(%WorkItem{start_stage_id: nil}, _version, _stage), do: []
  defp waived(%WorkItem{take_in: nil}, _version, _stage), do: []

  defp waived(%WorkItem{id: id, take_in: take_in}, version, stage) do
    skipped =
      Repo.all(
        from s in Skip,
          where: s.work_item_id == ^id and s.take_in == ^take_in and s.reason == "started_later",
          select: s.stage_id
      )

    {before_skipped, made} =
      process_stages(version, stage)
      |> Enum.take_while(&(&1["id"] != stage["id"]))
      |> Enum.split_with(&(&1["id"] in skipped))

    for t <- output_types(before_skipped), t not in output_types(made), uniq: true, do: t
  end

  defp output_types(stages),
    do: for(stage <- stages, %{"type" => type} <- Map.get(stage, "outputs", []), do: type)

  # The version of `type` that `stage` reads, whether or not the stage lists it as an
  # input: a person's change to it that no approval lists yet (`changed_version/3`), else
  # the approved version:
  # what the gate of the nearest earlier stage that approved one approved, and what the
  # newest person's approval at this stage or a later one listed (`listed_later/4`). Of
  # those two, the higher-numbered where both are versions of one name, else the newer
  # version (`newest_listed/1`); nil for none. Where an approval lists several versions
  # of one artifact, as a person's approval that lists a change beside an older output
  # does, the read is the highest-numbered of them (`approved_version/3`). A withdrawn
  # name is never read (`Artifacts.withdrawn?/1`): neither a change nor an approved
  # version of it. `approvals` is `approvals_by_version/1`. `moves` is the moves of a read
  # (`moves_of/2`): an approval they withdraw is not read, as it is not after the act. Of a
  # type that Qory Apiary alone writes (`Type.input_only/0`), which no gate approves, it is
  # the newest version.
  defp read_version(work_item, version, stage, artifacts, type, approvals, moves) do
    if type in Type.input_only(),
      do: newest_version(artifacts, type),
      else: chosen_version(work_item, version, stage, artifacts, type, approvals, moves)
  end

  defp newest_version(artifacts, type) do
    case Enum.find(artifacts, &(&1.type == type)) do
      %{versions: [newest | _older]} -> newest
      nil -> nil
    end
  end

  defp chosen_version(work_item, version, stage, artifacts, type, approvals, moves) do
    changed = changed_version(artifacts, type, listed(approvals))
    artifacts = Enum.reject(artifacts, &Artifacts.withdrawn?/1)

    by_id =
      for a <- artifacts, v <- a.versions, into: %{}, do: {v.public_id, {a.type, a.name, v}}

    earlier = earlier_stage_ids(version, stage)

    gated =
      Enum.find_value(earlier, fn stage_id ->
        case last_approval(work_item, stage_id, moves) do
          %GateDecision{versions: covered} -> approved_version(covered, by_id, type)
          nil -> nil
        end
      end)

    later = listed_later(approvals, earlier, by_id, type)

    approved =
      newest_listed(for v <- [gated, later], v != nil, do: {elem(by_id[v.public_id], 1), v})

    changed || approved
  end

  # The version of `type` that the newest person's approval at a stage not in `earlier`
  # (this stage or a later one) listed, read from `approvals` (`approvals_by_version/1`), as
  # `approved_version/3` reads an approval; nil for none. Such a version is the approved
  # version for every run after that approval, until a move back to the approval's stage or
  # an earlier one withdraws it (`approvals_by_version/1`, `Apiary.Stages.Withdrawals`). An
  # approval at a gate `none` is no person's approval, also where a member accepted the
  # escalation that ended the stage (`approve_none!/4`). The approval's time tells one
  # approval from another: approvals of one work item are written under its lock.
  defp listed_later(approvals, earlier, by_id, type) do
    found =
      for {id, {^type, name, v}} <- by_id,
          approval <- Map.get(approvals, id, []),
          person_approval?(approval) and approval.stage_id not in earlier,
          do: {approval.inserted_at, {name, v}}

    case found do
      [] ->
        nil

      found ->
        at = found |> Enum.map(&elem(&1, 0)) |> Enum.max(DateTime)
        newest_listed(for {^at, pair} <- found, do: pair)
    end
  end

  # The version of `type` that an approval covering `covered` approved (`newest_listed/1`);
  # nil for none.
  defp approved_version(covered, by_id, type) do
    newest_listed(for id <- covered, {^type, name, v} <- [by_id[id]], do: {name, v})
  end

  # Of `{name, version}` pairs of one type: of each name, its highest-numbered version, and
  # of those the newest by time, as `changed_version/3` reads the changes; nil for none.
  defp newest_listed(pairs) do
    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {_name, versions} -> Enum.max_by(versions, & &1.number) end)
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.number}, fn -> nil end)
  end

  # A person's change to an output: a version that has a `decision`, a person's note that
  # contains the change asked for, or that a run's change record links (`linked?/1`), in
  # any stage, that no approval lists (`listed`), and whose number is higher than that of
  # every version of its artifact that an approval lists. A push numbers its version under
  # the work item's lock, as an approval reads the versions it lists, so the numbers order
  # the two where a time taken before the lock would not. A version of a withdrawn name, a
  # withdrawal and a version that does not count (`Artifacts.cancelled?/1`) are never one.
  # Nor is a version of the questions or the review comments, which a person writes as an
  # answer or a review comment (`Artifacts.member_types/0`), not as a change.
  #
  # Each artifact's change is its highest-numbered one (`artifact_change/2`). The version of
  # `type` that every later run reads is the newest of those changes by time, across the
  # names of `type`; nil for none, and today's rule then applies (`read_version/7`).
  defp changed_version(artifacts, type, listed) do
    artifacts
    |> Enum.filter(&(&1.type == type))
    |> Enum.map(&artifact_change(&1, listed))
    |> Enum.reject(&is_nil/1)
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.number}, fn -> nil end)
  end

  # The highest-numbered version of `artifact` that is a person's change
  # (`changed_version/3`), nil for none.
  defp artifact_change(artifact, listed) do
    artifact
    |> changes(listed)
    |> Enum.max_by(& &1.number, fn -> nil end)
  end

  # The versions of `artifact` that are a person's change (`changed_version/3`).
  defp changes(artifact, listed) do
    if artifact.type in Artifacts.member_types() or Artifacts.withdrawn?(artifact) do
      []
    else
      highest =
        artifact.versions
        |> Enum.filter(&MapSet.member?(listed, &1.public_id))
        |> Enum.map(& &1.number)
        |> Enum.max(fn -> 0 end)

      Enum.filter(artifact.versions, fn version ->
        linked?(version) and version.number > highest and not version.withdrawn and
          not Artifacts.cancelled?(version)
      end)
    end
  end

  # Whether `version` is linked to what asked for it: a person's note (`decision_id`) or a
  # run's change record (`linked`, `Apiary.Explore.Questions.linked/1`). A version whose
  # `linked` was not read counts as not linked, which is what a page shows; a write and
  # the inputs a run fetches check first that it was read (`links_read!/1`).
  defp linked?(version), do: is_binary(version.decision_id) or Map.get(version, :linked) == true

  # links_read/1 is `:ok` where `Apiary.Artifacts.list/1` read the change records of
  # `artifacts`, and `{:error, :store_unavailable}` where the questions file could not be
  # read (a version's `linked` is nil).
  defp links_read(artifacts) do
    if Enum.any?(artifacts, fn artifact -> Enum.any?(artifact.versions, &is_nil(&1.linked)) end),
      do: {:error, :store_unavailable},
      else: :ok
  end

  # links_read!/1 is `artifacts`, or raises `Apiary.Stages.QuestionsUnreadable` where
  # `links_read/1` is an error.
  defp links_read!(artifacts) do
    case links_read(artifacts) do
      :ok -> artifacts
      {:error, :store_unavailable} -> raise Apiary.Stages.QuestionsUnreadable
    end
  end

  # The change of each artifact (`artifact_change/2`), every name of a type included, in
  # the order of the types and then the names.
  defp changed_versions(artifacts, listed) do
    artifacts
    |> Enum.sort_by(&{&1.type, &1.name})
    |> Enum.map(&artifact_change(&1, listed))
    |> Enum.reject(&is_nil/1)
  end

  # The public ids of the versions that the approvals `approvals_by_version/1` returns list.
  defp listed(approvals), do: MapSet.new(Map.keys(approvals))

  # changes_since/4 is what runs changed since `mark`, when the reader last saw the gate
  # asking (`gate_mark/2`), nil for never; with no mark, since the newest approval of the
  # work item's take in that counts and that a person gave at a gate, of any stage
  # (`last_person_approval/2`). It has that approval's stage and the account id of the
  # person, nil for none; whether `mark` is the basis (`marked`); and each run, oldest
  # first, that made a version after the basis that an approval now covers
  # (`delivered_versions/4`), of `artifacts`, the work item's (`Artifacts.list/1`), by the
  # process version `version` (`Processes.version_for/1`). Each run has its number
  # (`number`), the public id of the newest such version (`version`), its `:list`
  # sessions (`sessions`), each with its process's `when` in force, nil for a process not
  # in force, and the process's name (`process`); and whether it merged the base
  # (`merged`). `sessions` leaves out one that started after the version; `merged` is read
  # for a run of a process that starts besides at take in. A run of
  # another process row than the taken-in one has one session, the process's entry. A
  # version that does not count (`Artifacts.cancelled?/1`) is left out. nil for no basis,
  # or no such run.
  @doc false
  @spec changes_since(WorkItem.t(), [map], DateTime.t() | nil, Processes.Version.t() | nil) ::
          %{
            stage_id: String.t() | nil,
            user_id: Ecto.UUID.t() | nil,
            marked: boolean,
            runs: [
              %{number: pos_integer, version: String.t(), sessions: [map], merged: boolean}
            ]
          }
          | nil
  def changes_since(%WorkItem{} = work_item, artifacts, mark, version) do
    approval = last_person_approval(work_item)

    with %DateTime{} = since <- mark || (approval && approval.inserted_at),
         [_ | _] = made <- made_since(work_item, version, artifacts, since) do
      %{
        stage_id: approval && approval.stage_id,
        user_id: approval && approval.user_id,
        marked: mark != nil,
        runs: changed_runs(work_item, made)
      }
    else
      _none -> nil
    end
  end

  # gate_mark/2 is when the person with the account id `user_id` last saw the gate of the
  # work item's taken-in process row at its stage asking (`mark_gate/2`); nil for never.
  @doc false
  @spec gate_mark(WorkItem.t(), Ecto.UUID.t()) :: DateTime.t() | nil
  def gate_mark(%WorkItem{id: id, stage_id: stage_id}, user_id) do
    Repo.one(
      from v in GateView,
        join: p in WorkItemProcess,
        on: p.id == v.work_item_process_id,
        join: w in WorkItem,
        on: w.taken_in_work_item_process_id == p.id,
        where: w.id == ^id and p.stage_id == ^stage_id and v.user_id == ^user_id,
        select: v.seen_at
    )
  end

  # mark_gate/2 marks that the person with the account id `user_id` sees the gate of the
  # work item's taken-in process row at its stage asking now (`gate_mark/2`).
  @doc false
  @spec mark_gate(WorkItem.t(), Ecto.UUID.t()) :: :ok
  def mark_gate(%WorkItem{id: id, stage_id: stage_id}, user_id) when is_binary(stage_id) do
    now = DateTime.utc_now()

    rows =
      from p in WorkItemProcess,
        join: w in WorkItem,
        on: w.taken_in_work_item_process_id == p.id,
        where: w.id == ^id and p.stage_id == ^stage_id,
        select: %{
          work_item_process_id: p.id,
          user_id: type(^user_id, :binary_id),
          seen_at: type(^now, :utc_datetime_usec)
        }

    Repo.insert_all(GateView, rows,
      on_conflict: {:replace, [:seen_at]},
      conflict_target: [:work_item_process_id, :user_id]
    )

    :ok
  end

  # The newest version that each run made after `since` of those that an approval now covers
  # (`delivered_versions/4`), oldest first.
  defp made_since(work_item, version, artifacts, since) do
    stage = %{"id" => work_item.stage_id}

    for(
      made <- delivered_versions(work_item, version, stage, artifacts),
      DateTime.after?(made.inserted_at, since),
      match?(%{run: %{run: %{number: _number}}}, made),
      do: made
    )
    |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime})
    |> Enum.uniq_by(& &1.run_id)
    |> Enum.reverse()
  end

  defp changed_runs(work_item, versions) do
    entries = Map.new(ranked_entries(work_item), &{&1["id"], &1})
    ids = Enum.map(versions, & &1.run_id)

    sessions =
      from(s in Session, where: s.dispatch_run_id in ^ids, order_by: s.sequence)
      |> Repo.all()
      |> Enum.group_by(& &1.dispatch_run_id)

    row_ids = for v <- versions, id = v.run.work_item_process_id, is_binary(id), do: id

    processes =
      Map.new(
        Repo.all(from p in WorkItemProcess, where: p.id in ^row_ids, select: {p.id, p.process_id})
      )

    for version <- versions, rows = Map.get(sessions, version.run_id, []) do
      %{
        number: version.run.run.number,
        version: version.public_id,
        sessions:
          case processes[version.run.work_item_process_id] do
            nil -> list_sessions(rows, version, entries)
            id -> [process_session(version.run.workflow, id, entries)]
          end,
        merged: version.run.list_entry_id != nil and Enum.any?(rows, &(&1.base == "merged"))
      }
    end
  end

  defp list_sessions(rows, version, entries) do
    rows
    |> Enum.filter(&(&1.sequence >= 1))
    |> started()
    |> Enum.reverse()
    |> Enum.take_while(&(&1.source == :list))
    |> Enum.reverse()
    |> Enum.reject(&DateTime.after?(&1.inserted_at, version.inserted_at))
    |> Enum.map(&process_session(&1.workflow, &1.list_entry_id, entries))
  end

  defp process_session(workflow, id, entries),
    do: %{
      workflow: workflow,
      list_entry_id: id,
      when: entries[id]["when"],
      process: entries[id]["name"]
    }

  @doc false
  # unapproved_changes/2 is each version of `artifacts`, the work item's
  # (`Artifacts.list/1`), that is a person's change (`changes/2`, by the approvals that
  # `listed/1` reads, as for the version that later runs read), by its public id, as
  # `%{type:, name:, version:, by:}`. `by` is the account id of the person who wrote the
  # note that asked for the version (`Apiary.Stages.Notes.writers/2`), nil for none. The
  # work item page marks each such version until an approval lists it or a later version of
  # its artifact. A gate `none` lists no version with a `decision`, so the mark stays
  # through it.
  @spec unapproved_changes(WorkItem.t(), [map]) :: %{String.t() => map}
  def unapproved_changes(%WorkItem{} = work_item, artifacts) do
    if Enum.any?(artifacts, fn a -> Enum.any?(a.versions, &is_binary(&1.decision_id)) end) do
      listed = work_item |> approvals_by_version() |> listed()

      # A change a run's record links is in What Qory changed by its record
      # (`ApiaryWeb.WorkItemLive.GateChanges.note/1`), not here.
      found =
        for artifact <- artifacts,
            version <- changes(artifact, listed),
            is_binary(version.decision_id),
            do: {artifact, version}

      writers = Notes.writers(work_item.id, Enum.map(found, &elem(&1, 1).decision_id))

      Map.new(found, fn {artifact, version} ->
        {version.public_id,
         %{
           type: artifact.type,
           name: artifact.name,
           version: version,
           by: Map.get(writers, version.decision_id)
         }}
      end)
    else
      %{}
    end
  end

  @doc false
  # approved_and_newest/2 is `{approved, newest}` for `artifact`, one of the work item's
  # (`Artifacts.list/1`): `newest`, its newest version that no cancelled run wrote, and
  # `approved`, the version below it that a person approved last, else the last that any
  # approval lists (`approved_before/4`), the text the work item page compares the
  # changes with; nil for none.
  @spec approved_and_newest(WorkItem.t(), map) :: {map | nil, map | nil}
  def approved_and_newest(%WorkItem{} = work_item, artifact) do
    case Artifacts.newest_counted(artifact) do
      nil ->
        {nil, nil}

      newest ->
        approvals = approvals_by_version(work_item)

        {approved_before(artifact, newest, person_listed(approvals), listed(approvals)), newest}
    end
  end

  @doc false
  # person_approved/1 is the public ids of the work item's versions that a person's approval
  # lists. A version that counts as approved because a record links it is not one.
  @spec person_approved(WorkItem.t()) :: MapSet.t(String.t())
  def person_approved(%WorkItem{} = work_item),
    do: work_item |> approvals_by_version() |> person_listed()

  @doc false
  # runs_since_approval/1 is the numbers of the registered runs of the work item's take in
  # whose run of the queue was made after the last approval a person made in that take in
  # at a gate with a person, of any stage, a withdrawn one included; with no such
  # approval, every run of the take in. So a later stage's gate does not count again what
  # a person approved at an earlier gate. An automatic approval does not count, and
  # neither does the one a member's Accept as it is writes at a gate `none`
  # (`approve_none!/4`), as no gate showed a member the changes. A run a member cancelled is
  # left out. The tab of the stage lists the changes these runs recorded, under What Qory
  # changed (`ApiaryWeb.WorkItemLive.GateChanges.note/1`).
  @spec runs_since_approval(WorkItem.t()) :: MapSet.t(pos_integer)
  def runs_since_approval(%WorkItem{id: id, take_in: take_in}) when is_integer(take_in) do
    since =
      Repo.one(
        from d in GateDecision,
          join: v in Processes.Version,
          on: v.id == d.process_version_id,
          where:
            d.work_item_id == ^id and d.take_in == ^take_in and d.kind == :approve and
              not d.automatic,
          # The stage's gate in the process version the approval was recorded under, as
          # `approvals_by_version/2` reads it.
          where:
            fragment(
              """
              NOT COALESCE((SELECT s -> 'gate' ->> 'kind' = 'none'
                            FROM jsonb_array_elements(COALESCE(? -> 'stages',
                              jsonb_path_query_array(?, '$.processes[*].stages[*]'))) AS s
                            WHERE s ->> 'id' = ? LIMIT 1), false)
              """,
              v.document,
              v.document,
              d.stage_id
            ),
          select: max(d.inserted_at)
      )

    query =
      from r in Run.registered(),
        join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^id and d.take_in == ^take_in,
        where: is_nil(r.cancel_requested_at),
        select: r.number

    query = if since, do: from([_r, d] in query, where: d.inserted_at > ^since), else: query
    query |> Repo.all() |> MapSet.new()
  end

  def runs_since_approval(_work_item), do: MapSet.new()

  # The public ids of the versions that a person's approval (`person_approval?/1`) of
  # `approvals` (`approvals_by_version/1`) lists: the versions a person approved.
  defp person_listed(approvals) do
    for {public_id, list} <- approvals,
        Enum.any?(list, &person_approval?/1),
        into: MapSet.new(),
        do: public_id
  end

  # The text approved before `version`: the highest-numbered version of `artifact` below it
  # that a person's approval lists (`by_person`, `person_listed/1`), else the highest below
  # it that any approval lists (`listed`, `listed/1`), a gate `none`'s included; nil for
  # none.
  defp approved_before(artifact, version, by_person, listed) do
    highest_below(artifact, version, by_person) || highest_below(artifact, version, listed)
  end

  defp highest_below(artifact, version, ids) do
    artifact.versions
    |> Enum.filter(&(&1.number < version.number and MapSet.member?(ids, &1.public_id)))
    |> Enum.max_by(& &1.number, fn -> nil end)
  end

  # The input types of the conditions of `stage` that count: each whose version the stage
  # reads has a file of more than 0 bytes (`Runner.condition_inputs/1`).
  # `approvals` is `approvals_by_version/1`, and `moves` the moves of a read (`moves_of/2`).
  defp counted(work_item, version, stage, artifacts, approvals, moves) do
    for type <- Runner.condition_inputs(stage),
        read = read_version(work_item, version, stage, artifacts, type, approvals, moves),
        read != nil and counts?(read),
        do: type
  end

  defp counts?(version), do: Enum.any?(version.files, &(&1.size > 0))

  # The facts of the conditions of `stage` (`Runner.facts/0`): the input types that count,
  # the track, and, for a stage whose workflow entry has a condition `{input: T, changed:
  # true}`, `stored` and `passed` (`changed_facts/8`), which a stage with none does not read.
  # A verdict whose file the store cannot read raises, as the runner's read of an end does,
  # unless `strict?` is false, as for a page: the run then does not count as passed.
  # `approvals` is `approvals_by_version/1`. `read` has what an act would write before
  # the step: the notes of the stages in its `approving` read as closed
  # (`feedback_facts/5`), and its `track` is read in place of `track/1`, which reads the
  # tracks that its moves (`withdrawn_by`) do not withdraw.
  #
  # The version a condition reads may be one a run's change record links
  # (`read_version/7`). So where the questions file cannot be read, a read with `strict?`
  # raises `Apiary.Stages.QuestionsUnreadable`, as for an unreadable verdict: a run's end
  # rolls back and is stepped again later, with the version the change made. `facts/4`
  # raises so at every stage; a caller that reads only the conditions is refused here, at
  # a stage whose condition or `changed` check names an input. Without `strict?` the
  # conditions read the version before the change.
  defp condition_facts(work_item, version, stage, artifacts, strict?, approvals, read \\ []) do
    moves = moves_of(read, version)

    if strict? and (Runner.condition_inputs(stage) != [] or Runner.changed_inputs(stage) != []),
      do: links_read!(artifacts)

    facts = %{
      counted: counted(work_item, version, stage, artifacts, approvals, moves),
      track: Keyword.get_lazy(read, :track, fn -> track_of(track_decisions(work_item, moves)) end)
    }

    approving = Keyword.get(read, :approving, [])

    facts =
      if Runner.feedback_stage?(stage),
        do: Map.merge(facts, feedback_facts(work_item, version, stage, strict?, approving)),
        else: facts

    case Runner.changed_inputs(stage) do
      [] ->
        facts

      types ->
        Map.merge(
          facts,
          changed_facts(work_item, version, stage, artifacts, types, strict?, approvals, moves)
        )
    end
  end

  # feedback_facts/5 is, for the condition `{feedback: new}` (`Apiary.Stages.Runner`),
  # `feedback`: whether the work item has an open note (`open_notes/2`, with the notes of
  # the stages in `approving` closed) that is feedback (`feedback?/1`) and that no run
  # handled. A return or a Move back with no note is no feedback. `feedback_noted`: the same
  # for feedback other than a plain answer; and `feedback_comment`: the same for a comment
  # from outside, a review comment or a reply alone. A run of an entry with `{feedback:
  # new}`, or of a process with a `feedback` start, handles each such
  # note older than its start, and a member's accept of an escalation of the
  # stage in the take in handles each one older than the accept, or, for a run of such a
  # process, older than the session that raised it (`feedback_handled_at/5`). A plain
  # answer, given while no escalation of the work item was open, is the answer a run's
  # question waited for: any run of the stage handles it. A comment from outside that no
  # member acted on is feedback in all three until a run read it
  # (`Apiary.Facts.Comments.unread/2`).
  defp feedback_facts(work_item, version, stage, strict?, approving) do
    keys = for %{"id" => id} <- feedback_starts(version), do: {:list, id}
    handled = feedback_handled_at(work_item, stage, keys, strict?, :stage)
    unread? = Comments.unread(work_item) != []

    unhandled =
      for note <- feedback_notes(work_item, approving),
          feedback?(note),
          after?(note, handled),
          do: note

    spans = escalation_spans(work_item)
    {plain, others} = Enum.split_with(unhandled, &plain_answer?(&1, spans))
    noted = unread? or others != []

    %{
      feedback: noted or unhandled_plain(work_item, stage, strict?, plain) != [],
      feedback_noted: noted,
      feedback_comment:
        unread? or Enum.any?(others, &(&1.kind == :comment or &1[:comment] == true))
    }
  end

  defp unhandled_plain(_work_item, _stage, _strict?, []), do: []

  defp unhandled_plain(work_item, stage, strict?, plain) do
    oldest = plain |> Enum.map(& &1.inserted_at) |> Enum.min(DateTime)
    handled = handled_at(work_item, stage, strict?, nil, oldest)
    Enum.filter(plain, &after?(&1, handled))
  end

  defp after?(_note, nil), do: true
  defp after?(note, handled), do: DateTime.after?(note.inserted_at, handled)

  # When each escalation of the work item was open: from its start to its resolution, nil
  # while it is open.
  defp escalation_spans(work_item) do
    Repo.all(
      from e in Escalation,
        where: e.work_item_id == ^work_item.id,
        select: {e.inserted_at, e.resolved_at}
    )
  end

  # An answer to a question, not a comment or a reply, given while no escalation was open.
  defp plain_answer?(%{kind: :answer} = note, spans) do
    note[:comment] != true and
      not Enum.any?(spans, fn {from, to} ->
        not DateTime.after?(from, note.inserted_at) and
          (is_nil(to) or not DateTime.before?(to, note.inserted_at))
      end)
  end

  defp plain_answer?(_note, _spans), do: false

  # The notes that are feedback: Request changes, with a note or with comments, and a move
  # with a note; an answer, a review comment or a reply (kind `answer`), the comment of Run
  # another round among them; and the note of an escalation resolved otherwise than by an
  # accept.
  defp feedback?(%{kind: :move, note: note}), do: is_binary(note) and String.trim(note) != ""
  defp feedback?(%{kind: :request_changes}), do: true
  defp feedback?(%{kind: :answer}), do: true
  defp feedback?(%{kind: :comment}), do: true
  defp feedback?(%{kind: :escalation, resolution: resolution}), do: resolution != :accept
  defp feedback?(_note), do: false

  # handled_at/5 is when the newest run that handled feedback started, nil for none: a run
  # of `stage` at the position of one of `keys` (`{entry, loop_entry, workflow}`, every
  # position for nil) that started after `since` (any time for nil) and ended with a
  # verdict `passed` or `changes-requested` that counts (`counted_verdict/2`). A run that
  # stopped, escalated or gave no verdict handled nothing. A run's start is when it was
  # queued; in a run of a stage with `shared_run: true`, each session counts separately,
  # from when it started, unless the run stopped (`handling_sessions/4`). A verdict whose
  # file the store cannot read raises with `strict?`, as `verdict!/1` does, and handles
  # nothing without it. For the entries of `{feedback: new}` (`keys` given), a member's
  # accept of an escalation of `stage` in the work item's take in handles the feedback
  # older than its `resolved_at` too (`accepted_at/2`). The runs, sessions and accepts are
  # read newest first, and the read stops at the first that handled feedback.
  defp handled_at(work_item, stage, strict?, keys, since) do
    sessions =
      Repo.all(
        from s in Session,
          join: d in DispatchRun,
          on: d.id == s.dispatch_run_id,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"],
          where: s.sequence >= 1,
          order_by: [s.dispatch_run_id, s.sequence],
          select: {d, s, %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}
      )

    {sessions, shared, entries} = split_sessions(sessions)

    ended =
      from d in DispatchRun,
        as: :run,
        where:
          d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"] and
            d.state == :ended and
            (d.end_cause == :run_ended or d.id in ^Map.keys(entries)) and
            not is_nil(d.stage_entry)

    runs =
      for run <- Repo.all(of_workflows(ended, keys)),
          not MapSet.member?(shared, run.id),
          at?(entry_key(stage, run), keys),
          started_after?(run.queued_at, since),
          do: {run.queued_at, fn -> handled?(handled_verdict(run, strict?, entries[run.id])) end}

    accepts =
      for at <- accepted_at(work_item, stage, keys),
          started_after?(at, since),
          do: {at, fn -> true end}

    newest_handled(
      runs ++
        handling_sessions(counted_sessions(sessions), stage, keys, since, strict?) ++ accepts
    )
  end

  # The newest time of `{at, handled?}` pairs whose `handled?` is true; nil for none.
  defp newest_handled(pairs) do
    pairs
    |> Enum.sort_by(&elem(&1, 0), {:desc, DateTime})
    |> Enum.find_value(fn {at, handled?} -> if handled?.(), do: at end)
  end

  # When a member accepted each escalation of `stage` in the work item's take in
  # (`resolved_at` at or after `taken_in_at`); none where `keys` is nil, a read other than
  # the feedback's. For an escalation of a run of a process with a `feedback` start, when
  # the session that raised it started instead (`escalate_read_at/1`): a note given since,
  # which that session did not read, stays unhandled.
  defp accepted_at(_work_item, _stage, nil), do: []

  defp accepted_at(%WorkItem{id: id, taken_in_at: taken_in_at} = work_item, stage, _keys) do
    accepted =
      from(e in Escalation,
        where: e.work_item_id == ^id and e.stage_id == ^stage["id"] and e.resolution == :accept,
        where: not is_nil(e.resolved_at)
      )
      |> then(&if(taken_in_at, do: from(e in &1, where: e.resolved_at >= ^taken_in_at), else: &1))
      |> Repo.all()

    version = Processes.version_for(work_item)
    process? = feedback_places(version, stage, :stage) != []

    Enum.flat_map(accepted, fn escalation ->
      if process? or feedback_run?(version, escalation) do
        for {_run, at} <- [escalate_read_at(escalation)], do: at
      else
        [escalation.resolved_at]
      end
    end)
  end

  defp feedback_run?(version, %Escalation{run_id: id}) when is_binary(id) do
    %DispatchRun{list_entry_id: entry_id} = Repo.get!(DispatchRun, id)
    is_binary(entry_id) and Enum.any?(feedback_starts(version), &(&1["id"] == entry_id))
  end

  defp feedback_run?(_version, _escalation), do: false

  defp of_workflows(query, nil), do: query

  defp of_workflows(query, keys) do
    workflows = Enum.map(keys, fn {_entry, _loop_entry, workflow} -> workflow end)

    from d in query,
      where: d.workflow in ^workflows,
      where: not exists(Run.not_counted_dispatch_run(:run, :id))
  end

  # The place in `stage` of the entry that `at`, a run of the queue or a session, ran, with
  # its workflow: where the stage has that workflow now (`Apiary.Stages.Place.find/3`).
  defp entry_key(stage, %{stage_entry: entry, loop_entry: loop_entry, workflow: workflow}) do
    place = {entry, loop_entry}

    case Place.find(stage, place, workflow) do
      :none -> Tuple.insert_at(place, 2, workflow)
      found -> Tuple.insert_at(found, 2, workflow)
    end
  end

  defp at?({:list, _id}, nil), do: false
  defp at?(_key, nil), do: true
  defp at?(key, keys), do: key in keys

  defp started_after?(_at, nil), do: true
  defp started_after?(at, since), do: DateTime.after?(at, since)

  # The sessions at a position of `keys`, after `since`, that stored a verdict: one newer
  # than the verdict the session before it saw (`verdict_number`). Each is its start and
  # a function that reads whether that verdict is `passed` or `changes-requested`, as the
  # step reads it (`session_verdict/2`), and counts: the session did not end `failed` or
  # `cancelled` (`counted_verdict/2`). `runs` is runs with their sessions, `{run, sessions}`
  # (`counted_sessions/1`), and `stage` the stage they ran in, nil for sessions of several
  # stages.
  defp handling_sessions(runs, stage, keys, since, strict?) do
    Enum.flat_map(runs, fn {run, sessions} ->
      {found, _seen} =
        Enum.reduce(sessions, {[], nil}, fn session, {found, seen} ->
          number = session.verdict_number
          key = session_key(stage, session)

          found =
            if ended?(session) and is_integer(number) and number != seen and
                 at?(key, keys) and started_after?(session.inserted_at, since),
               do: [
                 {session.inserted_at,
                  fn ->
                    verdict =
                      run
                      |> session_verdict_at(number, strict?)
                      |> counted_verdict(session.state)

                    handled?(verdict)
                  end}
                 | found
               ],
               else: found

          {found, number || seen}
        end)

      found
    end)
  end

  # Whether a step read the end of `session`: its row has the answer to the request. The
  # answer after a `:list` session comes from this read too, so its row may have none
  # yet.
  defp ended?(%Session{source: :list, forager_session: number}), do: not is_nil(number)
  defp ended?(%Session{response: response}), do: not is_nil(response)

  # The key of `session` among the keys of `handled_at/5`: the id of its process for a
  # `:list` session, or its place in `stage` (`entry_key/2`), as it ran where `stage` is
  # nil.
  defp session_key(_stage, %Session{source: :list, list_entry_id: id}), do: {:list, id}

  defp session_key(nil, %Session{} = session),
    do: {session.stage_entry, session.loop_entry, session.workflow}

  defp session_key(stage, %Session{} = session), do: entry_key(stage, session)

  defp handled?({:verdict, verdict, _points}), do: verdict in [:passed, :changes_requested]
  defp handled?(_result), do: false

  # The verdict of `run`, a run of a stage without `shared_run`, that counts
  # (`counted_verdict/2`). `entry` is the session that ran its entry where its row has an
  # answer (`entry_session/1`), nil for none: the run's end then reads the entry's
  # result, however it ended (`read_result/2`).
  defp handled_verdict(run, strict?, %Session{state: state}) do
    case newest_verdict(run) do
      {:error, :store_unavailable} when strict? -> raise Apiary.Stages.VerdictUnreadable
      verdict -> counted_verdict(verdict, state)
    end
  end

  defp handled_verdict(run, true, nil), do: run |> verdict!() |> counted_verdict(run)
  defp handled_verdict(run, false, nil), do: run |> reported_verdict() |> counted_verdict(run)

  # `rows`, sessions of runs as `{run, session, registered}`, split: those of the runs of
  # stages with `shared_run: true`, the ids of these runs, and, by run, the session that
  # ran the entry of each other run where its row has an answer (`entry_session/1`).
  defp split_sessions(rows) do
    sessions = of_shared_stages(rows, &elem(&1, 0))
    shared = MapSet.new(sessions, fn {run, _session, _registered} -> run.id end)

    entries =
      for {run, %Session{source: :stage, response: %{}} = session, _registered} <- rows,
          not MapSet.member?(shared, run.id),
          into: %{},
          do: {run.id, session}

    {sessions, shared, entries}
  end

  # The verdict of the version `number` of the verdict named `main` that `run` stored.
  defp session_verdict_at(run, number, strict?) do
    with %{} = version <- Artifacts.version_of_run(run, "verdict", "main", number) do
      case Artifacts.stored_json(version) do
        {:ok, document} ->
          document = document || %{}
          {:verdict, verdict(document["verdict"]), points(document["points"])}

        {:error, :store_unavailable} when strict? ->
          raise Apiary.Stages.VerdictUnreadable

        {:error, :store_unavailable} ->
          nil
      end
    end
  end

  # `stored`: for each type, the versions of it that a condition `{input: T, changed: true}`
  # reads: the version the stage reads (`read_version/7`, whatever the size of its files),
  # and each version that a run of the stage stored, so a version that an earlier entry of
  # the stage stored counts (a workflow that sorts review feedback, for one). Each has when it was stored and the
  # place of the run that stored it (`Runner.stored_version/0`). `passed`: the runs of the
  # stage on the work item, in every take in, that ended `passed` as the runner reads the
  # end (`reported_verdict/1`), each with its place and when it was queued.
  defp changed_facts(work_item, version, stage, artifacts, types, strict?, approvals, moves) do
    live = Enum.reject(artifacts, &Artifacts.withdrawn?/1)

    stored =
      for type <- types, into: %{} do
        read = read_version(work_item, version, stage, artifacts, type, approvals, moves)

        made =
          for artifact <- live,
              artifact.type == type,
              v <- stage_versions(artifact),
              v.writer == :run and v.stage_id == stage["id"] and not v.withdrawn and
                not Artifacts.cancelled?(v),
              do: %{at: v.inserted_at, by: run_place(stage, v)}

        {type, if(read, do: [%{at: read.inserted_at, by: nil}], else: []) ++ made}
      end

    %{stored: stored, passed: passed_runs(work_item, stage, strict?)}
  end

  defp run_place(stage, %{run: %DispatchRun{stage_entry: entry, workflow: workflow} = run})
       when is_integer(entry) and is_binary(workflow),
       do: entry_key(stage, run)

  defp run_place(_stage, _version), do: nil

  # The runs of `stage` on the work item that ended `passed`, as the runner reads the end:
  # a run that ended by its exit, which no member cancelled, whose newest verdict `main` says
  # `passed` and counts (`reported_verdict/1`, `counted_verdict/2`); a verdict whose file the store cannot read raises, as
  # `verdict!/1` does, with `strict?`, and is no pass without it. Only the runs of the
  # workflows of the entries that have a changed condition are read
  # (`Runner.changed_workflows/1`), each at its position in the stage. In a run of a stage
  # with `shared_run: true`, each session counts at its place, from when it started
  # (`passed_sessions/3`), as the run's columns keep only its first session's place.
  defp passed_runs(work_item, stage, strict?) do
    workflows = Runner.changed_workflows(stage)

    sessions =
      Repo.all(
        from s in Session,
          join: d in DispatchRun,
          on: d.id == s.dispatch_run_id,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"],
          where: s.sequence >= 1,
          order_by: [s.dispatch_run_id, s.sequence],
          select: {d, s, %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}
      )

    {sessions, shared, entries} = split_sessions(sessions)

    runs =
      for run <-
            Repo.all(
              from d in DispatchRun,
                where:
                  d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"] and
                    d.state == :ended and
                    (d.end_cause == :run_ended or d.id in ^Map.keys(entries)) and
                    not is_nil(d.stage_entry) and d.workflow in ^workflows,
                order_by: [d.queued_at, d.id]
            ),
          not MapSet.member?(shared, run.id),
          passed?(run, strict?, entries[run.id]),
          do: {run, run.queued_at}

    for {at, queued_at} <- runs ++ passed_sessions(sessions, workflows, strict?) do
      {entry, loop_entry, workflow} = entry_key(stage, at)
      %{entry: entry, loop_entry: loop_entry, workflow: workflow, queued_at: queued_at}
    end
  end

  defp passed?(run, strict?, entry),
    do: match?({:verdict, :passed, _points}, handled_verdict(run, strict?, entry))

  # The sessions of shared runs, `{run, session, registered}` by run and sequence, of
  # `workflows`, whose verdict says `passed` and counts (`counted_verdict/2`): a session
  # whose step read a verdict newer than the one the session before it saw
  # (`session_verdict_at/3`), and that did not end `failed` or `cancelled`; and the
  # session no report ended in a run that ended by its exit, whose end read a newer
  # verdict (`ended_verdict!/1`), where the run did not stop. The sessions of a run that a
  # member cancelled, or that stopped, do not count (`sessions_count?/1`).
  defp passed_sessions(sessions, workflows, strict?) do
    sessions
    |> counted_sessions()
    |> Enum.flat_map(fn {run, sessions} ->
      {passed, seen} =
        Enum.reduce(sessions, {[], nil}, fn session, {passed, seen} ->
          number = session.verdict_number

          passed =
            if not is_nil(session.response) and is_integer(number) and number != seen and
                 session.source == :stage and session.workflow in workflows and
                 session_passed?(run, number, strict?, session.state),
               do: [{session, session.inserted_at} | passed],
               else: passed

          {passed, number || seen}
        end)

      unreported_pass(run, List.last(sessions), seen, workflows, strict?) ++ passed
    end)
  end

  defp unreported_pass(
         %DispatchRun{state: :ended, end_cause: :run_ended} = run,
         %Session{source: :stage, response: nil} = session,
         seen,
         workflows,
         strict?
       ) do
    with true <- session.workflow in workflows,
         %{number: number} when is_nil(seen) or number > seen <-
           Artifacts.newest_of_run(run, "verdict", "main"),
         true <- session_passed?(run, number, strict?, run) do
      [{session, session.inserted_at}]
    else
      _other -> []
    end
  end

  defp unreported_pass(_run, _last, _seen, _workflows, _strict?), do: []

  # Whether the version `number` of the run's verdict says `passed` and counts from `stop`,
  # the session's state or the run of the queue (`counted_verdict/2`).
  defp session_passed?(run, number, strict?, stop) do
    verdict = run |> session_verdict_at(number, strict?) |> counted_verdict(stop)
    match?({:verdict, :passed, _points}, verdict)
  end

  # The ids of the stages before `stage` in its process, nearest first.
  defp earlier_stage_ids(version, stage) do
    version
    |> process_stages(stage)
    |> Enum.map(& &1["id"])
    |> Enum.take_while(&(&1 != stage["id"]))
    |> Enum.reverse()
  end

  # The approvals of `stage` that count (`Apiary.Stages.Withdrawals`), newest first, each
  # with the versions it covers. A version is `newer?` where its artifact's newest version
  # that no cancelled run wrote (`Artifacts.newest_counted/1`) has a higher number.
  defp approvals(work_item, stage, artifacts) do
    by_id =
      for a <- artifacts,
          newest = counted_number(a),
          v <- a.versions,
          into: %{},
          do: {v.public_id, %{type: a.type, name: a.name, number: v.number, newest: newest}}

    from(d in GateDecision,
      as: :decision,
      where:
        d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"] and d.kind == :approve,
      order_by: [desc: d.inserted_at]
    )
    |> Withdrawals.counted(work_item)
    |> Repo.all()
    |> Enum.map(fn decision ->
      %{
        user_id: decision.user_id,
        automatic: decision.automatic,
        note: decision.note,
        inserted_at: decision.inserted_at,
        versions:
          for id <- decision.versions, version = by_id[id], version != nil do
            Map.merge(version, %{id: id, newer?: version.newest > version.number})
          end
      }
    end)
  end

  # The number of the newest version of `artifact` that no cancelled run wrote, 0 for none.
  defp counted_number(artifact) do
    case Artifacts.newest_counted(artifact) do
      %{number: number} -> number
      nil -> 0
    end
  end

  # A stage that waits for a workflow shows why; any other with no escalation, the gaps
  # of the failed checks that started its round. An escalation has its points instead.
  defp shown_gaps(
         nil,
         %WorkItem{stage_state: :waiting_workflow} = work_item,
         stage,
         artifacts,
         facts
       ) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    case {waiting_workflow(work_item, stage, facts), Processes.declared_snapshot(workspace)} do
      {workflow, %{read_at: read_at}} when is_binary(workflow) ->
        case Sources.chosen(workspace) do
          %{choice: :qory} -> not_in_qory(stage["name"], workflow)
          _repository -> not_listed(stage["name"], workflow, workspace.name, read_at)
        end

      _none ->
        gaps(nil, work_item, stage, artifacts)
    end
  end

  defp shown_gaps(escalation, work_item, stage, artifacts, _facts),
    do: gaps(escalation, work_item, stage, artifacts)

  # not_listed/4 is why a stage waits for a workflow its harness did not list.
  @doc false
  @spec not_listed(String.t(), String.t(), String.t(), DateTime.t()) :: String.t()
  def not_listed(stage, workflow, workspace, %DateTime{} = read_at) do
    time = Calendar.strftime(read_at, "%Y-%m-%d %H:%M UTC")

    "Choose another workflow for #{stage}, or add #{workflow} to the harness, then click " <>
      "Check the harness again. The harness of #{workspace} did not list #{workflow} at #{time}."
  end

  # not_in_qory/2 is why a stage waits for a workflow on the Qory harness, which is never
  # read: its workflows are fixed (`Apiary.Processes.qory_workflows/1`).
  @doc false
  @spec not_in_qory(String.t(), String.t()) :: String.t()
  def not_in_qory(stage, workflow) do
    "Choose another workflow for #{stage} in Workspace settings › Workflows. " <>
      "To keep #{workflow}, change the harness in Workspace settings › Harness to one " <>
      "that lists it under workflows. #{stage} uses #{workflow}, which the Qory harness " <>
      "does not list."
  end

  defp gaps(%Escalation{}, _work_item, _stage, _artifacts), do: nil

  # With no escalation, the failed checks that started the round, unless the stage made
  # a verdict after them.
  defp gaps(nil, work_item, stage, artifacts) do
    check =
      Repo.one(
        from c in Check,
          where: c.work_item_id == ^work_item.id and c.stage_id == ^stage["id"],
          where: c.round == ^(work_item.stage_round || 0),
          order_by: [desc: c.inserted_at],
          limit: 1
      )

    verdict = newest_made_in(artifacts, "verdict", stage["id"])

    if check &&
         (is_nil(verdict) or DateTime.compare(check.inserted_at, verdict.inserted_at) == :gt),
       do: check.gaps
  end

  # The first undeclared workflow of the stage whose condition is met, with `facts`.
  defp waiting_workflow(%WorkItem{stage_state: :waiting_workflow} = work_item, stage, facts) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    declarations =
      Map.new(
        Runner.workflows_met(stage, facts),
        &{&1, Processes.workflow_declaration(workspace, &1)}
      )

    workspace |> undeclared(declarations) |> List.first()
  end

  defp waiting_workflow(_work_item, _stage, _facts), do: nil

  ## Helpers

  # `fun`, a member's act that can start a run, or a read of what it starts: in the version
  # the member picked (`in_version/2`), else in the workspace's current one.
  defp by_member(fun) do
    if Processes.in_act?(), do: fun.(), else: in_version(:current, fun)
  end

  # The version the work item is in (`Apiary.Processes.version_for/1`), in a member's act
  # the one picked for it, and the work item's stage in it, once the runner placed it;
  # `:not_placed` also for a stage that the version does not have.
  defp placed(work_item) do
    case place(work_item) do
      {:ok, _version, _stage} = placed -> placed
      _none -> :not_placed
    end
  end

  # As `place/1`, in the process version `version_id` where that is not nil and has the
  # work item's stage.
  defp place(%WorkItem{stage_id: stage_id} = work_item, version_id)
       when is_binary(stage_id) and is_binary(version_id) do
    version = Processes.get_version!(version_id)

    case Processes.run_stage(version, stage_id) do
      nil -> place(work_item)
      stage -> {:ok, version, stage}
    end
  end

  defp place(work_item, _version_id), do: place(work_item)

  # As `placed/1`, with a stage that the version has no more as `{:removed, version,
  # stage}`: `stage` has its `id`, and its `name` in the newest version that has it.
  defp place(%WorkItem{stage_id: stage_id} = work_item) when is_binary(stage_id) do
    version = Processes.version_for(work_item)

    case Processes.run_stage(version, stage_id) do
      nil -> {:removed, version, removed_stage(work_item)}
      stage -> {:ok, version, stage}
    end
  end

  defp place(%WorkItem{}), do: :not_placed

  defp in_removed_stage?(work_item), do: match?({:removed, _version, _stage}, place(work_item))

  defp removed_stage(%WorkItem{workspace_id: workspace_id, stage_id: stage_id}) do
    name =
      Repo.one(
        from v in Processes.Version,
          where: v.workspace_id == ^workspace_id,
          cross_lateral_join:
            s in fragment(
              """
              SELECT jsonb_array_elements(COALESCE((?)->'stages',
                jsonb_path_query_array(?, '$.processes[*].stages[*]'))) AS stage
              """,
              v.document,
              v.document
            ),
          where: fragment("?->>'id'", s.stage) == ^stage_id,
          order_by: [desc: v.number],
          limit: 1,
          select: fragment("?->>'name'", s.stage)
      )

    %{"id" => stage_id, "name" => name || stage_id}
  end

  # `placed/1` for a work item in no stage, the stage nil, in the process version that its
  # start run `run` runs on: the stage the run picks is checked at the push in that version
  # (`Apiary.Artifacts`), so a version made current since changes nothing for the run.
  defp unplaced(%WorkItem{stage_id: nil} = work_item, %DispatchRun{process_version_id: id}),
    do: {:ok, if(id, do: Processes.get_version!(id), else: Processes.version_for(work_item)), nil}

  defp unplaced(%WorkItem{}, _run), do: :placed

  defp lock!(id),
    do: at_row(Repo.one!(from w in WorkItem, where: w.id == ^id, lock: "FOR UPDATE"))

  # The work item `id` locked at its row `row_id` (`at_row/2`), the row of a run of a
  # process other than the taken-in one (`dispatch_runs.work_item_process_id`); at its
  # taken-in row for nil.
  defp lock!(id, row_id), do: id |> lock!() |> at_row(row_id)

  # The work item locked again, at the row whose place it carries.
  defp relock!(%WorkItem{} = work_item),
    do: lock!(work_item.id, if(side?(work_item), do: work_item.process_row_id))

  # at_row/1 is the work item, or each of a list, with the place of the row of its
  # taken-in process (`Apiary.WorkItems.WorkItemProcess`,
  # `taken_in_work_item_process_id`), where the runner and the pages read it; with no row,
  # in no place; nil for none.
  @doc false
  @spec at_row(WorkItem.t()) :: WorkItem.t()
  @spec at_row(nil) :: nil
  @spec at_row([WorkItem.t()]) :: [WorkItem.t()]
  def at_row(nil), do: nil
  def at_row(%WorkItem{} = work_item), do: hd(at_row([work_item]))
  def at_row([]), do: []

  def at_row(work_items) when is_list(work_items) do
    ids = Enum.map(work_items, & &1.id)

    rows =
      Map.new(
        Repo.all(
          from w in WorkItem,
            join: p in WorkItemProcess,
            on: p.id == w.taken_in_work_item_process_id,
            where: w.id in ^ids,
            select: {w.id, p}
        )
      )

    for work_item <- work_items do
      row = Map.get(rows, work_item.id, %WorkItemProcess{})

      work_item
      |> struct!(Map.take(row, WorkItemProcess.place_fields()))
      |> struct!(taken_in_work_item_process_id: row.id, process_row_id: row.id)
    end
  end

  # at_row/2 is `work_item`, read at its taken-in row, at the place of its row `row`, or
  # the row with the id `row`, of a process other than the taken-in one, where the runner
  # steps that process (`process_row_id`). An ended row reads as done. nil leaves it at
  # its taken-in row.
  @doc false
  @spec at_row(WorkItem.t(), WorkItemProcess.t() | Ecto.UUID.t() | nil) :: WorkItem.t()
  def at_row(%WorkItem{} = work_item, row) when is_binary(row),
    do: at_row(work_item, Repo.get(WorkItemProcess, row))

  def at_row(%WorkItem{id: id} = work_item, %WorkItemProcess{work_item_id: id} = row) do
    state = if row.ended_at, do: :done, else: row.stage_state

    work_item
    |> struct!(Map.take(row, WorkItemProcess.place_fields()))
    |> struct!(stage_state: state, process_row_id: row.id)
  end

  def at_row(%WorkItem{} = work_item, nil), do: work_item

  # The runs of the process row whose place `work_item` carries: those with its id, or
  # with none for the taken-in row.
  defp row_runs(work_item) do
    if side?(work_item),
      do: dynamic([r], r.work_item_process_id == ^work_item.process_row_id),
      else: dynamic([r], is_nil(r.work_item_process_id))
  end

  # asks_beside?/1 is whether a process other than the taken-in one waits on its row for
  # answers to its questions.
  @doc false
  @spec asks_beside?(WorkItem.t()) :: boolean
  def asks_beside?(%WorkItem{id: id, taken_in_work_item_process_id: taken_in})
      when is_binary(taken_in) do
    Repo.exists?(
      from p in WorkItemProcess,
        where: p.work_item_id == ^id and p.id != ^taken_in and is_nil(p.ended_at),
        where: p.stage_state == :waiting_answers
    )
  end

  def asks_beside?(%WorkItem{}), do: false

  # process_row/1 is the id of the row of a process other than the taken-in one whose
  # place `work_item` carries (`at_row/2`); nil for the taken-in row.
  @doc false
  @spec process_row(WorkItem.t()) :: Ecto.UUID.t() | nil
  def process_row(%WorkItem{} = work_item),
    do: if(side?(work_item), do: work_item.process_row_id)

  # row_questions/2 is those of `questions`, the work item's, that the row whose place
  # `work_item` carries waits on: a question that a row's first session asked (`asked`)
  # is that row's; else one that a run of a row asked (`dispatch_runs.work_item_process_id`)
  # is that row's; any other is the taken-in row's.
  @doc false
  @spec row_questions(WorkItem.t(), [map]) :: [map]
  def row_questions(%WorkItem{}, []), do: []

  def row_questions(%WorkItem{} = work_item, questions) do
    owners = question_rows(work_item, Enum.map(questions, & &1["id"]), questions)
    row = process_row(work_item)
    Enum.filter(questions, &(Map.get(owners, &1["id"]) == row))
  end

  # question_rows/2 is the row whose questions the questions of the work item with the
  # ids `ids` are, by id, as `row_questions/2` reads it: a row's id, or nil for the
  # taken-in row.
  @doc false
  @spec question_rows(WorkItem.t(), [String.t()]) :: %{String.t() => Ecto.UUID.t() | nil}
  def question_rows(%WorkItem{} = work_item, ids) do
    questions =
      case Apiary.Explore.Questions.current(work_item) do
        {:ok, {_version, %{"questions" => questions}}} when is_list(questions) -> questions
        _none -> []
      end

    question_rows(work_item, ids, Enum.filter(questions, &(&1["id"] in ids)))
  end

  defp question_rows(%WorkItem{id: id}, ids, questions) do
    asked =
      for {row, ids} <-
            Repo.all(
              from p in WorkItemProcess, where: p.work_item_id == ^id, select: {p.id, p.asked}
            ),
          question <- ids,
          into: %{},
          do: {question, row}

    by_run =
      Map.new(
        Repo.all(
          from r in Run,
            join: d in DispatchRun,
            on: d.id == r.dispatch_run_id,
            where: d.work_item_id == ^id and not is_nil(d.work_item_process_id),
            select: {r.number, d.work_item_process_id}
        )
      )

    runs = Map.new(questions, &{&1["id"], get_in(&1, ["asked", "run"])})
    Map.new(ids, &{&1, Map.get(asked, &1) || by_run[runs[&1]]})
  end

  # running_beside/2 is the name of the stage that a run goes on in, on the first such row
  # of `rows`, ids of rows of the work item (nil for the taken-in row), other than the one
  # whose place it carries; nil where none has a run that has not ended. A round of such a
  # row is refused as `:running` (`Apiary.Dispatches.queue_next/3`).
  @doc false
  @spec running_beside(WorkItem.t(), [Ecto.UUID.t() | nil]) :: String.t() | nil
  def running_beside(%WorkItem{} = work_item, rows) do
    going = MapSet.new(active_runs(work_item), & &1.work_item_process_id)

    with row when is_binary(row) <-
           Enum.find(rows, &(&1 != process_row(work_item) and is_binary(&1) and &1 in going)) do
      at = at_row(work_item, row)
      Processes.run_stage(Processes.version_for(at), at.stage_id)["name"]
    end
  end

  # row_run?/1 is whether a run of the queue is one of the row whose place `work_item`
  # carries, as a function of the run: of another process's row, its runs; of the
  # taken-in row, the runs of no other row but a run of the start of another process
  # (`process_run?/1`).
  @doc false
  @spec row_run?(WorkItem.t()) :: (DispatchRun.t() -> boolean)
  def row_run?(%WorkItem{} = work_item) do
    case process_row(work_item) do
      nil -> &(is_nil(&1.work_item_process_id) and (start_run?(&1) or not process_run?(&1)))
      row -> &(&1.work_item_process_id == row)
    end
  end

  # Whether `work_item` carries the place of a row of a process other than its taken-in
  # one (`at_row/2`).
  defp side?(%WorkItem{process_row_id: row, taken_in_work_item_process_id: taken_in}),
    do: is_binary(row) and row != taken_in

  defp note(nil), do: {:ok, nil}

  defp note(note) when is_binary(note) do
    case String.trim(note) do
      "" ->
        {:ok, nil}

      trimmed ->
        # Counted in code points, as the database's `char_length` counts them.
        if String.valid?(trimmed) and length(String.codepoints(trimmed)) <= @max_note,
          do: {:ok, trimmed},
          else: {:error, {:invalid, :note}}
    end
  end

  defp note(_note), do: {:error, {:invalid, :note}}

  defp audit(scope, work_item, change, details) do
    Audit.record(Repo, scope, @action, work_item, %{details: Map.put(details, "change", change)})
  end

  # A work item a step closed tells its workspace's queue too: the close ended the runs
  # of the work item that waited, which are of that workspace (`close_finished/3`).
  defp told(%WorkItem{state: :closed, workspace_id: workspace_id, public_id: public_id}),
    do: [workspace_id, {:work_item, workspace_id, public_id}]

  defp told(%WorkItem{workspace_id: workspace_id, public_id: public_id}),
    do: [{:work_item, workspace_id, public_id}]

  # A hand-over inside a caller's transaction: the caller tells the work item changed once
  # it commits (`{:work_items_changed, ids}`), and this tells its stage changed, before the
  # commit, which a reader of the stage may see before the change.
  defp tell_now(%WorkItem{public_id: public_id}), do: tell_stage(public_id)

  # tell_stage/1 tells the work item `public_id` that its stage changed, on its topic.
  @doc false
  @spec tell_stage(String.t()) :: :ok | {:error, term}
  def tell_stage(public_id) when is_binary(public_id),
    do: Phoenix.PubSub.broadcast(Apiary.PubSub, topic(public_id), {:stage_changed, public_id})

  defp transact(fun) do
    case Repo.transact(fun) do
      {:ok, %WorkItem{} = work_item} = ok ->
        Dispatches.broadcast(told(work_item))
        ok

      other ->
        other
    end
  rescue
    # A gate `none` that a member's action passes, whose send cannot read a version's file:
    # nothing is written, and the member gets the store's error. The same where the
    # questions file cannot be read (`links_read!/1`), or the `targets.json` of a proposal
    # (`settled!/3`), or the verdict of a `then` that Continue makes (`then_move!/5`).
    _unreadable in [
      Apiary.Stages.DeliveryUnreadable,
      Apiary.Stages.QuestionsUnreadable,
      Apiary.Stages.VerdictUnreadable
    ] ->
      {:error, :store_unavailable}
  end

  defp in_transaction! do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Apiary.Stages runs this inside the caller's transaction")
  end
end

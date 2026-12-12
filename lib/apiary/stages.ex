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
  # stage's sequence (`work_items.stage_id`, `stage_state`, `stage_round`, `stage_entry`,
  # `loop_entry`), with the workflow at that position (`stage_workflow`,
  # `Apiary.Stages.Place`) and the round that each loop it left in this pass of the
  # sequence ended with (`stage_loop_rounds`, the runner's `loop_rounds`). It keeps no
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
  # (`run_ended_or_later/2`), and the stage sweep acts on the end later (`sweep/3`). Any
  # other workflow reports with artifacts: the open questions of the run's take in, else
  # the verdict `escalate` the run pushed, else stopped when its registered run failed, was
  # lost or was cancelled, else the newest `verdict` the run pushed (`reported_result/2`).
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
  # A member's move that runs the stage's next round (`member_round/3`: an answer, a send
  # of the review comments, Run another round and Explore again) asks the same of the work item where the round resolves an open
  # escalation of the stage, while the stage is escalated or waits for answers beside it,
  # and where it runs a stage after Explore's again from its gate. The escalation then has
  # the person as `resolved_by`, and the trail the entry `escalation_another_round`; a run
  # again from the gate, the entry `another_round`.
  #
  # A stage waits at its gate while a required output is missing (`missing_outputs/1`);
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

  # The ends of a run the stage runner ignores (`run_result/3`).
  @ignored_ends [:closed, :undone, :released, :superseded]
  # The ends one stage sweep reads at most (`sweep/3`).
  @stage_batch 100
  # The most bytes a session's result takes, encoded (`session_answer_limit/0`).
  @session_answer_bytes 1_048_576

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
  alias Apiary.Artifacts.Delivery
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.{Cancel, Run, SessionRecord}
  alias Apiary.Stacks.Sources
  alias Apiary.Stages.{Approvers, Artifacts, Check, Escalation, GateDecision, NoteCriteria}
  alias Apiary.Stages.{Notes, Place, Points}
  alias Apiary.Stages.{Runner, Session, Skip, Withdrawals}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems
  alias Apiary.WorkItems.{Explore, Moves, WorkItem}

  # The runs a workflow outside a loop may have in one round of its entry: its first,
  # and one after each set of answers, as today's Explore has in one take in.
  @question_runs 3
  # The types of a stage's run that a return lists as inputs (`returned_inputs/4`).
  @returned_types ["verdict", "verification"]
  @action :"gate.approve"
  @max_note 4000

  @typedoc "A resolution of an escalation."
  @type resolution ::
          :accept | :another_round | {:move_back, String.t()} | {:switch, String.t()}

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
          | Findings.refusal()
          | :store_unavailable
          | {:invalid, :note}
          | :note_missing
          | term

  @typedoc """
  What a person was shown that an accept starts: `version`, `entry` and `run` of
  `accept_starts/1`.
  """
  @type shown_start :: %{
          version: Ecto.UUID.t() | nil,
          entry: String.t() | nil,
          run: {:run, String.t(), String.t()} | :none
        }

  @typedoc """
  The stage the person acted on, as their page showed it: `expect_stage: stage_id`,
  required. An action on a work item that is no longer in that stage, or that names
  none, changes nothing and returns `{:error, :stage_changed}`. `track` is the id of the
  track an approval chooses (`approve/4`, `confirmed/3`); nil, or no `track`, for the
  default. `start` is what the person was shown that the accept starts: `version`,
  `entry` and `run` of `accept_starts/1` (`t:shown_start/0`). An accept that now reads
  another of them is refused with `{:error, :stage_changed}` (`resolve_escalation/5`).
  A `version` of nil, where the person was shown no accept read, is not checked.
  """
  @type expect :: [
          expect_stage: String.t(),
          track: String.t() | nil,
          criteria: [String.t()],
          start: shown_start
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
  # `take_in` in the first stage of `version`, and starts it: `{:ok, run}`, nil when the
  # stage waits. `version` is the one `take_in_version/1` read for the take in, so the
  # check and the take in read one version; nil reads the workspace's current version.
  # The caller holds the table of machine types from before it reads the version
  # (`Apiary.MachineTypes.hold/0`), so no key change commits between that read and the
  # commit.
  @doc false
  @spec take_in(Ecto.UUID.t(), pos_integer, Processes.Version.t() | nil) ::
          {:ok, DispatchRun.t() | nil} | {:error, :store_unavailable}
  def take_in(id, take_in, version \\ nil) when is_binary(id) and is_integer(take_in) do
    in_transaction!()
    work_item = %{lock!(id) | take_in: take_in}
    version = version || Processes.current(Repo.get!(Workspace, work_item.workspace_id))
    [first | _rest] = version.document["stages"]
    :ok = close_open(work_item, :close, nil, nil)
    :ok = runner_move!(work_item, version, work_item.stage_id, first["id"])
    {work_item, run} = enter_locked(work_item, version, first)
    tell_now(work_item)
    {:ok, run}
  rescue
    Apiary.Stages.QuestionsUnreadable -> questions_unreadable()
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
  # waits for a workflow, so the member's feedback is kept; `{:error, :not_waiting}` when
  # any other round waits for a workflow, and where the process has the stage no more;
  # `:not_placed` for a work item the runner did not place.
  @doc false
  @spec next_run(Ecto.UUID.t(), pos_integer) ::
          {:ok, DispatchRun.t() | nil}
          | {:error, :not_waiting | :store_unavailable}
          | :not_placed
  def next_run(id, take_in) when is_binary(id) and is_integer(take_in) do
    by_member(fn ->
      in_transaction!()
      work_item = %{lock!(id) | take_in: take_in}

      with {:ok, version, stage} <- placed(work_item) do
        {event, escalation} = next_event(work_item)
        paused = match?({:another_round, _cause}, event) and paused_escalation?(escalation)
        if escalation, do: :ok = resolve!(escalation, :another_round, nil, nil)
        answer = %{escalation_answer: event == :answered and not is_nil(escalation)}

        {work_item, run} =
          apply_event(work_item, version, stage, event, nil, Map.put(answer, :paused, paused))

        tell_now(work_item)

        cond do
          run ->
            {:ok, run}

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
        :not_placed -> if work_item.stage_id, do: {:error, :not_waiting}, else: :not_placed
      end
    end)
  rescue
    Apiary.Stages.QuestionsUnreadable -> questions_unreadable()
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

  # findings_closed/1 checks the gate again of the stage of the work item `id`, inside the
  # caller's transaction (`Apiary.Findings.post/3`), once a run closed a finding: a stage
  # that waits at its gate `none` and owns no open blocking finding passes it, as at the end
  # of its sequence (`Runner.step/4` with `:findings_closed`), unless it owns an open
  # finding that needs approval, which only a member's approval accepts. The work items to
  # tell once the transaction commits (`Apiary.Dispatches.broadcast/1`); none for a stage in
  # any other state, at a person's gate, or with an open blocking finding.
  @doc false
  @spec findings_closed(Ecto.UUID.t()) :: [Apiary.Dispatches.Settle.told()]
  def findings_closed(id) when is_binary(id) do
    in_transaction!()
    work_item = lock!(id)

    with :ok <- live(work_item),
         :at_gate <- work_item.stage_state,
         {:ok, version, stage} <- placed(work_item),
         "none" <- get_in(stage, ["gate", "kind"]),
         [] <- Findings.open_blocking(work_item, stage["id"]) do
      {work_item, _run} = apply_event(work_item, version, stage, :findings_closed)
      tell_now(work_item)
      told(work_item)
    else
      _other -> []
    end
  end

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

  # run_ended/2 acts on the end of the run of the queue `run`, or its id, inside the
  # caller's transaction, which locked its work item `FOR UPDATE` before the run of the
  # queue (`hold_work_item/1`, or `Apiary.Dispatches.RunEnd.hold/1`, or
  # `Apiary.Environments.hold_build/4` for the runs a build held), with `context` what a
  # claim knew (`StopCause.context/0`): when the run is the newest of its work
  # item's stage, the stage is running, and what the run gave is known. The work items to
  # tell once the transaction commits (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec run_ended(DispatchRun.t() | Ecto.UUID.t(), StopCause.context()) ::
          [Apiary.Dispatches.Settle.told()]
  def run_ended(run, context \\ %{})
  def run_ended(%DispatchRun{id: id}, context), do: run_ended(id, context)

  def run_ended(id, context) when is_binary(id) do
    in_transaction!()

    with %DispatchRun{state: :ended, step: "workflow", work_item_id: work_item_id} = run
         when is_binary(work_item_id) <- Repo.get(DispatchRun, id),
         %WorkItem{} = work_item <- lock!(work_item_id),
         true <- current_run?(work_item, run),
         true <- is_binary(work_item.stage_id),
         {:ok, result, run_facts} <- run_result(work_item, run, context) do
      work_item |> ended({:run, result}, run.id, run_facts) |> told()
    else
      _other -> []
    end
  end

  # The work item after its newest run ended, with `event`, what the run gave: the stage
  # goes on in the workspace's current version, whichever version the run ran under. Where
  # that version has no such stage, nothing runs, and the work item waits for a person to
  # move it.
  defp ended(work_item, event, run_id, run_facts) do
    case place(work_item) do
      {:ok, version, stage} ->
        {work_item, _run} = apply_event(work_item, version, stage, event, run_id, run_facts)
        work_item

      {:removed, _version, _stage} ->
        wait_removed!(work_item)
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
          where: w.workspace_id == ^workspace_id and w.state == :exploring,
          where: not is_nil(w.stage_id),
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
  # it. `:ok`.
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

  defp renew_waiting(%WorkItem{} = work_item) do
    run =
      Repo.one(
        from r in DispatchRun,
          join: v in Processes.Version,
          on: v.id == r.process_version_id,
          where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
          where: r.state == :waiting and r.stage_id == ^work_item.stage_id,
          where: v.status in [:past, :dropped],
          order_by: [desc: r.attempt],
          limit: 1,
          lock: fragment("FOR UPDATE OF ?", r)
      )

    if run, do: renew_waiting(work_item, run), else: :ok
  end

  # The work item is placed at its run's place only while its stage runs that run: a run
  # that waits beside a stage that waits for a person, such as the continuation of a
  # paused run, moves only itself, and where the version does not run its workflow it is
  # superseded, with the stage left as it is.
  defp renew_waiting(work_item, run) do
    running? = work_item.stage_state == :running

    at_run = %{
      work_item
      | stage_entry: run.stage_entry,
        loop_entry: run.loop_entry,
        stage_workflow: run.workflow
    }

    with {:ok, version, stage} <- place(at_run),
         true <- kept_place?(at_run, stage) do
      %{entry: entry, loop_entry: loop_entry, round: round} =
        position = position(at_run, stage)

      machine = Runner.entry_at(stage, position)["machine"]
      if running?, do: place!(at_run, stage, at_run.stage_state, position)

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
    else
      false when running? ->
        {:ok, version, stage} = place(at_run)
        restart(at_run, run, version, stage)

      false ->
        :ok = Dispatches.supersede(run)

      {:removed, _version, _stage} ->
        :ok = Dispatches.supersede(run)
        work_item |> wait_removed!() |> tell_now()
    end

    :ok
  end

  # The stage again, in place of `run`, whose workflow it runs no more. The facts are read
  # before anything is written: where a questions file cannot be read, the run waits on,
  # and the next claim renews it (`renew_run/1`).
  defp restart(work_item, run, version, stage) do
    case readable_facts(work_item, version, stage) do
      nil ->
        :ok

      facts ->
        :ok = Dispatches.supersede(run)
        {work_item, _run} = apply_event(work_item, version, stage, :resume, nil, facts)
        tell_now(work_item)
    end
  end

  defp readable_facts(work_item, version, stage) do
    facts(work_item, version, stage)
  rescue
    Apiary.Stages.QuestionsUnreadable -> nil
  end

  # run_ended_or_later/2 is `run_ended/2` for an end that is stored whatever the stage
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
  @spec run_ended_or_later(Ecto.UUID.t(), StopCause.context()) ::
          [Apiary.Dispatches.Settle.told()]
  def run_ended_or_later(id, context \\ %{}) when is_binary(id) do
    run_ended(id, context)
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

  # session_flags/2 is what the documents of `run`, a run of the queue of a stage, have of
  # its stage and its entry (`Apiary.Dispatches.Handover`), for the access level the claim
  # computed for it (`level`, `Apiary.Runs.RunCredentials.run_access/1`): `shared_run`,
  # true where the stage has `shared_run: true`, the rule that `next_session/2` takes
  # requests by; and `type_settings`, the type settings of the workspace's domain for the
  # run's entry (`type_settings/4`), nil for a domain whose runs have none. False and nil
  # for a run the stage runner did not queue.
  @doc false
  @spec session_flags(DispatchRun.t(), :read | :write_no_push | :write) :: %{
          shared_run: boolean,
          type_settings: map | nil
        }
  def session_flags(
        %DispatchRun{stage_id: stage_id, process_version_id: version_id, stage_entry: entry} =
          run,
        level
      )
      when is_binary(stage_id) and is_binary(version_id) and is_integer(entry) do
    case Processes.stage(Processes.get_version!(version_id), stage_id) do
      nil ->
        %{shared_run: false, type_settings: nil}

      stage ->
        workspace = Repo.get!(Workspace, run.workspace_id)

        %{
          shared_run: shared_stage(run) != nil,
          type_settings:
            type_settings(workspace, Enum.at(stage["sequence"] || [], entry), nil, level)
        }
    end
  end

  def session_flags(%DispatchRun{}, _level), do: %{shared_run: false, type_settings: nil}

  # claim_sessions!/3 keeps, at the claim of `run`, a run of the queue of a stage with
  # `shared_run: true` (`shared_stage/1`), what its later sessions read, inside the
  # caller's transaction, which holds the run and wrote its run record
  # (`Apiary.Dispatches.Handover`):
  #
  #   * on its run record, `session_settings` (`Apiary.Runs.Run`): for each workflow entry
  #     of the stage, those in a loop's body included, by its place, its `workflow`, its
  #     `time_limit_minutes` (the workflow's minutes in `limits`, the time limits as the
  #     claim read them, `Apiary.Dispatches.RunSettings.hold/1`, else read now; none with
  #     `factory` off), `type_settings` (`type_settings/4`, with the run's access level,
  #     which every session of the run has, a `read` entry's in a `write` run included; nil
  #     for a domain whose runs have none), and
  #     `model_choice`, the workflow's runtime and
  #     model in `models` as the claim formed them
  #     (`Apiary.Dispatches.RunSettings.build/2`, `sessions`), present for every entry of
  #     a claimed run, and `model_provider_credential_name`, the key the session starts
  #     on, for a session on a provider other than the default model provider credential's;
  #     without it, the session joins the group of the run's default model provider
  #     credential.
  #     `next_session/2` reads these, so a change to the time limits or the model choices
  #     after the claim changes nothing for the run;
  #   * its first session (`Apiary.Stages.Session`), sequence 1, at the run's position,
  #     with the run's workflow. The sessions of an earlier claim of the run that no
  #     report reached are replaced, as a run whose lease lapsed is claimed again.
  #
  # Nothing for any other run.
  @doc false
  @spec claim_sessions!(
          DispatchRun.t(),
          %{optional(String.t()) => pos_integer},
          %{optional(String.t()) => %{String.t() => map | String.t()}}
        ) :: :ok
  def claim_sessions!(%DispatchRun{} = run, limits, models \\ %{})
      when is_map(limits) and is_map(models) do
    case claimed_entries(run, models) do
      {[], _models} ->
        :ok

      {entries, models} ->
        level = Apiary.Runs.RunCredentials.run_access(run)
        workspace = Repo.get!(Workspace, run.workspace_id)

        settings =
          Map.new(entries, fn {place, workflow, entry, loop_entry} ->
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
             )}
          end)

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
            round: run.round
          },
          on_conflict: :nothing,
          conflict_target: [:dispatch_run_id, :sequence]
        )

        :ok
    end
  end

  # The workflow entries whose settings the claim of `run` keeps, each `{place, workflow,
  # entry, loop_entry}`, with the models of their workflows: those of a stage with
  # `shared_run: true`, with `models`; else none.
  defp claimed_entries(run, models) do
    case shared_stage(run) do
      nil ->
        {[], models}

      stage ->
        {for(
           {place, entry, loop_entry} <- workflow_entries(stage),
           do: {place, entry["workflow"], entry, loop_entry}
         ), models}
    end
  end

  # session_seconds/3 is the seconds of the most sessions that `run`, a run of the queue,
  # can run, each session's setup, limit and margin
  # (`Apiary.Dispatches.RunEnd.session_seconds/1`), from the limits its claim reads: for a
  # run of a stage with `shared_run: true`, the sessions of the stage's heaviest count
  # (`Apiary.Stages.Runner.heaviest/3`), each limit as `claim_sessions!/3` keeps it from
  # `limits`; for any other run, the one session of `limit`. At most the seconds of the
  # contract's most lifetime
  # (`Apiary.Dispatches.DispatchRun.max_machine_lifetime_minutes/0`). Nil when a limit is
  # missing, as with `factory` off, or the stage has no workflow.
  @doc false
  @spec session_seconds(DispatchRun.t(), pos_integer | nil, %{
          optional(String.t()) => pos_integer
        }) :: pos_integer | nil
  def session_seconds(%DispatchRun{} = run, limit, limits) when is_map(limits) do
    cap = DispatchRun.max_machine_lifetime_minutes() * 60

    case shared_stage(run) do
      nil ->
        if is_integer(limit), do: min(weight(limit), cap)

      stage ->
        minutes = Map.new(Runner.workflows(stage), &{&1, session_minutes(run, limits, &1)})

        if minutes != %{} and Enum.all?(Map.values(minutes), &is_integer/1),
          do: Runner.heaviest(stage, &weight(Map.fetch!(minutes, &1)), cap)
    end
  end

  # The weight of a session whose limit is `minutes`: the seconds it may take.
  defp weight(minutes), do: Apiary.Dispatches.RunEnd.session_seconds(minutes)

  # The minutes of a session of `workflow` of `run`: its limit in `limits`, as the claim
  # read them, else read now.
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

  # type_settings/4: the type settings of a session of `entry`, a workflow entry, or a loop
  # entry for a run placed at a loop, of a run of `workspace` with the access level
  # `level`: those of the workspace's domain (`Apiary.Lingo.Domain.type_settings/2`).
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
  # it continues; nil for a run that continues none.
  defp start_provider_ids(%DispatchRun{continues_id: id}) when is_binary(id) do
    case Repo.one(from r in Run, where: r.dispatch_run_id == ^id, limit: 1) do
      %Run{} = paused -> Run.session_provider_ids(paused, paused.paused_session)
      nil -> nil
    end
  end

  defp start_provider_ids(_run), do: nil

  # The stage of `run`, a run of the queue, where the stage has `shared_run: true`; nil for
  # any other run. A run of Explore shares its run as any other.
  defp shared_stage(%DispatchRun{
         step: "workflow",
         work_item_id: work_item_id,
         stage_id: stage_id,
         process_version_id: version_id
       })
       when is_binary(work_item_id) and is_binary(stage_id) and is_binary(version_id) do
    stage = Processes.stage(Processes.get_version!(version_id), stage_id)
    if stage && Processes.shared_run?(stage), do: stage
  end

  defp shared_stage(%DispatchRun{}), do: nil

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
  # claim kept them, `claim_sessions!/3`), `inputs` (the run's inputs,
  # `Apiary.Dispatches.Inputs.explore/4`, with the work item's track at the step,
  # `input_track/2`), and `model_choice` and
  # `model_provider_credential_name`, the runtime and model of the entry's workflow and
  # the credential the session joins with, as the claim kept them (`claim_sessions!/3`);
  # each nil where the claim kept none. With no `model_provider_credential_name`, the
  # session joins with the group of the run's default model provider credential.
  #
  # A `report` with `session` 0, and `state` and `reason` nil, is the request before the
  # first session: its result is `{:session, first}`, the session the claim recorded, and
  # nothing steps (`first_session/5`). A `report` may have `draft_version`, `base` and
  # `base_version`, which are kept with the session; `draft_version` is also kept on the
  # verdict that the session pushed.
  #
  # The step is recorded with its result, and a repeat for the same `session` returns
  # that result and steps nothing. A step that queues the next session moves the run's
  # backstop to the time the result was recorded and the next session's setup, time limit
  # and margin, under the work item's lock (`Apiary.Dispatches.RunEnd.extend/3`).
  # Errors, with nothing written:
  # `{:error, :not_found}` for an unknown run, a run the stage runner did not queue, and a
  # run that no claim kept sessions for (`claim_sessions!/3`): one of a stage without
  # `shared_run`;
  # `{:error, :invalid_request}` for a report of another form, and
  # `{:error, :invalid_request, "base_version"}` for a `base_version` that does not fit
  # the stored base of the findings (`base_fits?/1`);
  # `{:error, :run_ended}` for a run that ended, that the stage no longer runs, whose work
  # item is at another place of the stage than the session, whose next entry has no
  # settings the claim kept, or whose last step returned `:end`;
  # `{:error, :run_cancelled}` for a run that a member cancelled;
  # `{:error, :session_mismatch}` for a `session` lower than the newest the run reported,
  # but a repeat of an answered request before the first session;
  # `{:error, :unavailable}` when the store cannot read the verdict's or the questions'
  # file; and `{:error, :ticket_gone}` or `{:error, :inputs_invalid}` for inputs that
  # cannot be formed (`Apiary.Dispatches.Inputs.explore/4`), or that do not fit the
  # result's 1 MiB with every comment left out (`session_response/5`).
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

    cond do
      not (is_nil(reason) or (is_binary(reason) and number >= 1)) ->
        {:error, :invalid_request}

      not base_fits?(report[:base_version]) ->
        {:error, :invalid_request, "base_version"}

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

  # Whether `base_version` of a next-session request fits the stored base of the findings
  # (`ApiaryWeb.Contract.RunApi.FindingsBody`): 1 to 255 of the letters, digits, `.`, `_`,
  # `/` and `-` of the documents' `target_version`. The request's reader takes any version
  # of 1 to 256 characters, as the request's schema does.
  defp base_fits?(nil), do: true

  defp base_fits?(version),
    do: is_binary(version) and Regex.match?(~r/\A[A-Za-z0-9._\/-]{1,255}\z/, version)

  # next_session_check/1 runs the checks of the run of a next-session request of `run`, a
  # run of the queue (or its id), which come before its body is read, in the run
  # contract's order: `{:error, :not_found}` for an unknown run, a run the stage runner did
  # not queue, and a run that no claim kept sessions for (`claim_sessions!/3`);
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
      work_item = Repo.get!(WorkItem, run.work_item_id)

      with %Session{} = pending <- Enum.find(sessions, &is_nil(&1.forager_session)),
           {:ok, _version, stage} <- session_stage(work_item, run),
           {:ok, _pending} <- pending_session(pending, work_item, stage) do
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
         work_item = lock!(run.work_item_id),
         run = Repo.get!(DispatchRun, id),
         :ok <- run_live(run),
         {:ok, settings} <- session_settings(run),
         sessions = sessions(run),
         {:step, pending} <- reported(sessions, number, first_answer(run)),
         {:ok, version, stage} <- session_stage(work_item, run),
         {:ok, pending} <- pending_session(pending, work_item, stage) do
      :ok = merged_base(work_item, run, report)

      cond do
        number == 0 -> first_session(work_item, run, settings, pending, report)
        true -> stage_step(work_item, run, {version, stage}, settings, pending, report)
      end
    else
      {:stored, stored} -> {:ok, %{result: response(stored)}}
      {:error, _reason} = refused -> refused
    end
  end

  # A request with `base` `merged` reports that the run merged the base into its work
  # branch: its `base_version` replaces the base of the findings of the work item's take in
  # on the run's target (`Apiary.Findings.replace_base/3`), so the run's next findings
  # request, which sends the merged base, is not refused as `base_changed`.
  defp merged_base(work_item, run, %{base: "merged", base_version: base})
       when is_binary(base) do
    target_id = Apiary.Runs.Target.dispatched_id(work_item.workspace_id, run.id)
    Apiary.Findings.replace_base(work_item, target_id, base)
  end

  defp merged_base(_work_item, _run, _report), do: :ok

  # The request before the first session: the answer is the session the claim recorded,
  # with the settings of its entry as the claim kept them, so the run starts on the
  # workflow of its documents. Nothing steps, and the run's backstop stays the claim's.
  # The answer is kept with the request's `base` and `base_version` on a row of its own,
  # `sequence` 0 (`Apiary.Stages.Session`), which is no session of the run.
  defp first_session(work_item, run, settings, pending, report) do
    spec = %{
      workflow: pending.workflow,
      entry: pending.stage_entry,
      loop_entry: pending.loop_entry,
      round: pending.round
    }

    with {:ok, entry} <- entry_settings(settings, spec),
         {:ok, stored} <- session_answer(work_item, run, pending.sequence, spec, entry) do
      run
      |> insert_session!(0, spec)
      |> Ecto.Changeset.change(
        forager_session: 0,
        base: report[:base],
        base_version: report[:base_version],
        response: stored
      )
      |> Repo.update!()

      {:ok, %{result: response(stored)}}
    end
  end

  defp stage_step(work_item, run, {version, stage}, settings, pending, report) do
    sessions = sessions(run)
    previous = sessions |> Enum.map(& &1.verdict_number) |> Enum.reject(&is_nil/1)

    newest = Enum.max(previous, fn -> nil end)
    {result, seen} = session_result(work_item, run, report.state, newest)
    :ok = verdict_draft(run, seen, newest, report[:draft_version])

    judges = %{judges: run_judges?(run.id, pending.workflow)}
    event = {:run, result}
    outcome = step(work_item, stage, event, Map.merge(facts(work_item, version, stage), judges))

    # A run goes on, session after session, in the version it was claimed on. Once its
    # sessions end, the workspace's current version decides.
    {work_item, next} =
      if Enum.any?(outcome.actions, &match?({:queue, _spec}, &1)),
        do: apply_outcome(work_item, version, stage, outcome, run.id, nil, :session),
        else: {ended(work_item, event, run.id, judges), nil}

    with {:ok, stored} <- session_response(next, work_item, run, settings, pending) do
      answered =
        pending
        |> Ecto.Changeset.change(
          Keyword.merge(reported(report), verdict_number: seen, response: stored)
        )
        |> Repo.update!()

      if next_session = session_spec(next) do
        insert_session!(run, pending.sequence + 1, next_session)

        :ok =
          Apiary.Dispatches.RunEnd.extend(
            run.id,
            stored["time_limit_minutes"],
            answered.updated_at
          )
      end

      {:ok, %{result: response(stored), told: told(work_item)}}
    end
  end

  # The verdict that the session pushed, the run's verdict `seen` when it is newer than
  # `newest`, keeps the version of the change request that the session worked on, as the
  # request that reports the session's end has it.
  defp verdict_draft(run, seen, newest, draft)
       when is_integer(seen) and seen != newest and is_binary(draft),
       do: Apiary.Stages.Artifacts.keep_draft_version(run, seen, draft)

  defp verdict_draft(_run, _seen, _newest, _draft), do: :ok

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

  # The run of the queue `id`, once a claim kept sessions for it (`claim_sessions!/3`): a
  # run of a stage with `shared_run: true`.
  defp session_run(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %DispatchRun{} = run <- Repo.get(DispatchRun, id),
         %{} <- shared_stage(run) do
      {:ok, run}
    else
      _other -> {:error, :not_found}
    end
  end

  # The settings of the entries of the run's stage, as its claim kept them on its run
  # record (`claim_sessions!/3`); `:not_found` for a run no such claim registered.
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
  # (`first_session/5`); nil for a run that sent none.
  defp first_answer(%DispatchRun{id: id}),
    do: Repo.one(from s in Session, where: s.dispatch_run_id == ^id and s.sequence == 0)

  # newest_session/1 is the newest session of `run`, a run of the queue of a stage with
  # `shared_run: true` (`Apiary.Stages.Session`): the session the run is in, or ended
  # last; nil for a run with none. Its `workflow`, `stage_entry`, `loop_entry` and `round`
  # are the run's place now, as the run's columns keep only its first session's.
  @doc false
  @spec newest_session(DispatchRun.t()) :: Session.t() | nil
  def newest_session(%DispatchRun{id: id}) when is_binary(id) do
    Repo.one(
      from s in Session,
        where: s.dispatch_run_id == ^id and s.sequence >= 1,
        order_by: [desc: s.sequence],
        limit: 1
    )
  end

  def newest_session(%DispatchRun{}), do: nil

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
    open = later? && sessions |> Enum.reverse() |> Enum.find(&is_nil(&1.forager_session))

    sent || open || List.last(sessions)
  end

  def request_session(%DispatchRun{} = run, _number), do: newest_session(run)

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

  # session_workflow/2 is the workflow of the session of `run` that sent a run API request
  # with the query `session=number` (`request_session/2`), else the run's.
  @doc false
  @spec session_workflow(DispatchRun.t(), non_neg_integer | nil) :: String.t() | nil
  def session_workflow(%DispatchRun{} = run, number) do
    case request_session(run, number) do
      nil -> run.workflow
      session -> session.workflow
    end
  end

  # session_credential/2 is the `model_provider_credential_name` that the claim of `run`,
  # a registered run of a stage with `shared_run: true`, kept for its session number
  # `session` (`claim_sessions!/3`): the key whose group that session starts on. The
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
    sessions = Map.get(session_rows_by_dispatch_run([dispatch_run_id]), dispatch_run_id, [])

    case Enum.find(sessions, &(&1.forager_session == session)) ||
           Enum.find(sessions, &is_nil(&1.forager_session)) do
      %Session{stage_entry: entry, loop_entry: loop_entry} when is_integer(entry) ->
        get_in(settings, [session_place(entry, loop_entry), "model_provider_credential_name"])

      _none ->
        nil
    end
  end

  def session_credential(_run, _session), do: nil

  # session_rows_by_dispatch_run/1 is the stored `Session` rows of the runs of the queue
  # `dispatch_run_ids`, by run of the queue, each run's newest first: one read for every
  # run. Unlike `run_sessions/1`, which a page reads by public id, it keeps
  # `forager_session` and reads no session records or verdicts.
  @doc false
  @spec session_rows_by_dispatch_run([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [Session.t()]}
  def session_rows_by_dispatch_run([]), do: %{}

  def session_rows_by_dispatch_run(dispatch_run_ids) when is_list(dispatch_run_ids) do
    Repo.all(
      from s in Session,
        where: s.dispatch_run_id in ^Enum.uniq(dispatch_run_ids) and s.sequence >= 1,
        order_by: [asc: s.dispatch_run_id, desc: s.sequence]
    )
    |> Enum.group_by(& &1.dispatch_run_id)
  end

  # open_session/1 is the newest session of `run` that no report ended
  # (`newest_session/1`): the session a run that paused was in; nil for none.
  @doc false
  @spec open_session(DispatchRun.t()) :: Session.t() | nil
  def open_session(%DispatchRun{id: id}) when is_binary(id) do
    Repo.one(
      from s in Session,
        where: s.dispatch_run_id == ^id and is_nil(s.forager_session),
        order_by: [desc: s.sequence],
        limit: 1
    )
  end

  def open_session(%DispatchRun{}), do: nil

  # ended_after_session/1 is the number of the session after which `run` ended, for a run
  # that ran a session: one whose dispatch was handed over or whose run record registered
  # a start, and that has a session (`newest_session/1`). Nil for any other run, such as
  # one a claim ended, whose sessions an earlier claim that lapsed kept. The number is the
  # run's, as the next-session request and the run page have it: the newest agent session
  # the run's events started, else the newest session record once retention deleted the
  # events, else Qory Apiary's `sequence` of the newest session whose end the run
  # reported, for a run with neither. An agent hook's session takes a number with no
  # request, so the numbers and `sequence` can differ. Nil too for a run that started,
  # recorded and reported no session: it ended before its first session
  # (`awaited_first_session?/1`).
  @doc false
  @spec ended_after_session(DispatchRun.t()) :: pos_integer | nil
  def ended_after_session(%DispatchRun{} = run) do
    case last_session(run) do
      {:kept, number} -> number
      :none -> nil
    end
  end

  # awaited_first_session?/1 says whether `run` ran, kept a session and ended before it
  # reported or started one: its request before the first session is the only one it can
  # have sent (`next_session/2`, session 0). `ended_after_session/1` is nil for it, as for
  # a run that kept no session.
  @doc false
  @spec awaited_first_session?(DispatchRun.t()) :: boolean
  def awaited_first_session?(%DispatchRun{} = run), do: last_session(run) == {:kept, nil}

  # Whether `run` ran and kept a session, and the number of the last session it ran:
  # `{:kept, number}`, `number` nil for a run that neither started a session in its
  # events, has a session record nor reported a session's end; `:none` for any other run.
  defp last_session(%DispatchRun{id: id} = run) when is_binary(id) do
    ran? =
      Repo.exists?(
        from d in Apiary.Dispatches.Dispatch,
          where: d.dispatch_run_id == ^id and not is_nil(d.handed_over_at)
      ) or
        Repo.exists?(from r in Run, where: r.dispatch_run_id == ^id and not is_nil(r.started_at))

    if ran? and newest_session(run) != nil,
      do: {:kept, started_session(id) || recorded_session(id) || reported_sequence(id)},
      else: :none
  end

  defp last_session(%DispatchRun{}), do: :none

  # Qory Apiary's `sequence` of the newest session of the run of the queue `id` whose end
  # the run reported; nil for none.
  defp reported_sequence(id),
    do:
      Repo.one(
        from s in Session,
          where: s.dispatch_run_id == ^id and s.sequence >= 1 and not is_nil(s.forager_session),
          select: max(s.sequence)
      )

  # The number of the newest agent session that the events of the run of the queue `id`
  # started (`dev.qory.session.started` with no `bare: true`); nil for none.
  defp started_session(id) do
    from(e in Apiary.Runs.Event,
      join: r in Run,
      on: r.id == e.run_id,
      where: r.dispatch_run_id == ^id and e.type == "dev.qory.session.started",
      select: e.data
    )
    |> Repo.all()
    |> Enum.reject(&(&1["bare"] == true))
    |> Enum.map(& &1["session"])
    |> Enum.filter(&(is_integer(&1) and &1 >= 1))
    |> Enum.max(fn -> nil end)
  end

  # The newest session number of the records of the run of the queue `id`; nil for none.
  defp recorded_session(id),
    do:
      Repo.one(
        from r in SessionRecord, where: r.dispatch_run_id == ^id, select: max(r.session_number)
      )

  # What a report of the session `number` does: a repeat of the newest session the run
  # reported returns that step's result; an older one is a mismatch; a newer one steps on
  # the session the run is in, the first with no report recorded yet. A run with no
  # session recorded is one that no claim registered. The request before the first
  # session, `number` 0, gets the answer it got before (`first`, `first_answer/1`); with
  # none, it is a mismatch once the run reported a session, else it steps on the claim's
  # session.
  defp reported(sessions, number, first) do
    newest = newest_reported(sessions)

    cond do
      number == 0 and first != nil ->
        {:stored, first.response}

      newest && number == newest.forager_session ->
        {:stored, newest.response}

      newest && number < newest.forager_session ->
        {:error, :session_mismatch}

      sessions == [] ->
        {:error, :not_found}

      true ->
        case Enum.find(sessions, &is_nil(&1.forager_session)) do
          nil -> {:error, :run_ended}
          pending -> {:step, pending}
        end
    end
  end

  # The newest session of `sessions` that the run reported, nil for none.
  defp newest_reported(sessions) do
    sessions
    |> Enum.filter(& &1.forager_session)
    |> Enum.max_by(& &1.forager_session, fn -> nil end)
  end

  # The run's stage, in the process version the run was claimed on, while the run is the
  # newest of the work item's stage and the stage runs. The settings the claim kept are
  # that version's (`claim_sessions!/3`), so a newer version changes nothing for the run.
  defp session_stage(work_item, %DispatchRun{process_version_id: version_id} = run) do
    with true <- current_run?(work_item, run),
         %{} = version <-
           if(version_id,
             do: Processes.get_version!(version_id),
             else: Processes.version_for(work_item)
           ),
         %{} = stage <- Processes.stage(version, work_item.stage_id) do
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
      workflow: spec.workflow
    }
    |> Repo.insert!(opts)
  end

  # The result of the session, as `reported_result/2` reads a run's end, with the number of the
  # run's newest verdict version: a verdict counts only when it is newer than `previous`,
  # the number the previous step saw, and, other than `escalate`, only from a session that
  # did not end `failed` or `cancelled` (`counted_verdict/2`).
  defp session_result(work_item, run, state, previous) do
    open = open_questions(work_item, run)
    {pushed, seen} = session_verdict(run, previous)
    verdict = counted_verdict(pushed, state)

    result =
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

    {result, seen}
  end

  defp session_verdict(run, previous) do
    case Artifacts.newest_of_run(run, "verdict", "main") do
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

  # The step's result as a session records it, with string keys: the next session, with
  # the settings of its entry as the claim kept them (`settings`), or the end of the run.
  # The session's inputs take the bytes of `session_answer_limit/0` that the rest of the
  # result leaves, with the oldest comments left out first (`Apiary.Dispatches.Inputs`);
  # inputs that cannot fit with every comment left out are `{:error, :inputs_invalid}`.
  defp session_response({:session, spec}, work_item, run, settings, pending) do
    with {:ok, entry} <- entry_settings(settings, spec),
         do: session_answer(work_item, run, pending.sequence + 1, spec, entry)
  end

  defp session_response(_end, _work_item, _run, _settings, _pending),
    do: {:ok, %{"next" => "end"}}

  # The settings the claim kept for the entry of `spec`; a place the claim kept none for,
  # as of a version the claim did not read, ends the run as a stage that no longer runs
  # it does.
  defp entry_settings(settings, spec) do
    case Map.fetch(settings, session_place(spec.entry, spec.loop_entry)) do
      {:ok, %{"time_limit_minutes" => _minutes} = entry} ->
        {:ok, entry}

      _other ->
        {:error, :run_ended}
    end
  end

  defp session_answer(work_item, run, sequence, spec, entry) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)

    target = WorkItem.target(work_item)

    stored = %{
      "next" => "session",
      "session" => sequence,
      "workflow" => spec.workflow,
      "model_choice" => entry["model_choice"],
      "model_provider_credential_name" => entry["model_provider_credential_name"],
      "time_limit_minutes" => entry["time_limit_minutes"],
      "type_settings" => entry["type_settings"],
      "inputs" => %{}
    }

    rest = byte_size(Jason.encode!(stored)) - byte_size("{}")

    case Apiary.Dispatches.Inputs.explore(
           work_item,
           run,
           %{
             domain: Apiary.Lingo.Domain.name(workspace),
             target: target,
             track: input_track(run, work_item)
           },
           max(session_answer_limit() - rest, 1)
         ) do
      {:ok, inputs} ->
        {:ok, Map.put(stored, "inputs", inputs |> Jason.encode!() |> Jason.decode!())}

      {:error, :answer_too_large} ->
        {:error, :inputs_invalid}

      {:error, _cause} = unformed ->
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
    {:session,
     %{
       session: stored["session"],
       workflow: stored["workflow"],
       model_choice: stored["model_choice"],
       model_provider_credential_name: stored["model_provider_credential_name"],
       time_limit_minutes: stored["time_limit_minutes"],
       type_settings: stored["type_settings"],
       inputs: stored["inputs"]
     }}
  end

  defp response(%{"next" => "end"}), do: :end

  # sweep/3 acts on the ends the stage runner has not read: each run of Explore that is
  # the newest of its work item's take in, ended, with its work item exploring and the
  # stage running, but a run ended `run_ended` with no outcome stored, which Settle stores
  # first (`Apiary.Dispatches.Settle`), and a run whose end the runner ignores. Such an
  # end is one that `run_ended_or_later/2` left, or whose act failed after the end was
  # stored. Every act of the runner on a run's end moves the stage or queues a newer run,
  # so an end acted on is not read again. At most `limit`, `@stage_batch` by default, by
  # id after `after_id`, or from the first for nil, each in a transaction that locks the
  # work item, then reads the run with no lock, with the context a claim gives
  # (`claim_context/1`); one that raises is logged in one line by its id and the
  # exception's module. `{told, next}`: the work items to tell, and the `after_id` of the
  # next sweep, the last id read when it read `limit`, nil when it read fewer. With the
  # workflow model off, none.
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
          select: max(r.attempt)

      ids =
        from(r in DispatchRun,
          as: :run,
          join: w in WorkItem,
          on: w.id == r.work_item_id,
          where: r.state == :ended and r.step == "workflow",
          where: r.end_cause not in ^@ignored_ends,
          where: not (r.end_cause == :run_ended and is_nil(r.result_outcome)),
          where:
            not exists(
              from s in ended_before_first(), where: s.dispatch_run_id == parent_as(:run).id
            ),
          # Read through the partial index `work_items_exploring_running_index`.
          where: w.state == :exploring and w.stage_state == :running,
          where: w.take_in == r.take_in and (is_nil(r.stage_id) or r.stage_id == w.stage_id),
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
        {:ok, run_ended(id, claim_context(id))}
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

  # The context a claim gives its ends (`claim_ended/2`), made again for the run of the
  # queue `id`: the gateway and the keys of the pool of the run's newest dispatch, as
  # `Apiary.Dispatches.Handover.gateway/1` reads them now, in the shape the claim passes.
  # A run with no dispatch, or whose pool no longer resolves to a gateway, has none.
  @doc false
  @spec claim_context(Ecto.UUID.t()) :: StopCause.context()
  def claim_context(id) when is_binary(id) do
    pool =
      Repo.one(
        from d in Dispatches.Dispatch,
          join: n in Apiary.Nodes.Node,
          on: n.id == d.pool_id,
          where: d.dispatch_run_id == ^id,
          order_by: [desc: d.claimed_at],
          limit: 1,
          select: n
      )

    with %Apiary.Nodes.Node{} <- pool,
         {:ok, gateway, keys} <- Dispatches.Handover.gateway(pool) do
      %{gateway: gateway, keys: keys}
    else
      _none -> %{}
    end
  end

  # claim_ended/1 acts on the end of each run of the queue in `dispatch_run_ids`, which a
  # claim ended before they started, once the claim committed: each in a transaction that
  # locks its work item, then reads the run with no lock (`run_ended_or_later/2`). A
  # failure is logged, and the run's work item stays as it was until the stage sweep acts
  # on the run's end (`sweep/3`). The work items to tell (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec claim_ended([Ecto.UUID.t()], StopCause.context()) :: [Apiary.Dispatches.Settle.told()]
  def claim_ended(dispatch_run_ids, context \\ %{}) when is_list(dispatch_run_ids),
    do: Enum.flat_map(dispatch_run_ids, &claim_ended_one(&1, context))

  defp claim_ended_one(id, context) do
    {:ok, told} =
      Repo.transact(fn ->
        :ok = hold_work_item(id)
        {:ok, run_ended_or_later(id, context)}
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
      stage = Processes.stage(version, stage_id) || %{}
      workspace = Repo.get!(Workspace, run.workspace_id)
      declaration = run.workflow && Processes.workflow_declaration(workspace, run.workflow)
      position = %{entry: run.stage_entry, loop_entry: run.loop_entry, round: run.round}
      Runner.limits(stage, position, declaration, run_workflow(run))
    else
      _none -> nil
    end
  end

  def limits(%DispatchRun{}), do: nil

  # run_access/2 is the access level of the run of the queue `run` whose harness walk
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
  # loop with a `write` entry writes, so the next session of the `write` entry can push. A run moved onto another workflow's entry, or
  # onto no entry, keeps `:read`.
  #
  # The claim computes the level once: the run's documents and its work credential row
  # keep it (`Apiary.Dispatches.Handover`, `Apiary.Runs.RunCredentials`). A run claimed as
  # write keeps renewing write tokens after a later process version lowers its entry, and
  # a waiting run gets the level of the entry of its process version (`process_version_id`)
  # when it is claimed.
  @doc false
  @spec run_access(:read | :write_no_push | :write, DispatchRun.t()) ::
          :read | :write_no_push | :write
  def run_access(walk, %DispatchRun{stage_id: stage_id} = run) when is_binary(stage_id) do
    # A read walk gives more than `:read` only to a run of a shared stage with the workflow
    # model on (`limits/1` is nil with it off). Any other read run is `:read` without a
    # read of its stage's limits, whose queries depend on the workspace's harness.
    stage = if walk != :read or on?(), do: shared_stage(run)

    case {walk, stage} do
      {:read, nil} -> :read
      _other -> entry_access(walk, run, stage)
    end
  end

  def run_access(walk, %DispatchRun{}), do: walk

  # entry_access/3 is `run_access/2` with the stage's limits: `stage` is the run's shared
  # stage (`shared_stage/1`), nil for none.
  defp entry_access(walk, run, stage) do
    case {limits(run), stage} do
      {nil, _stage} ->
        :read

      {_limits, %{} = stage} ->
        if at_own_entry?(stage, run), do: shared_level(walk, run, stage), else: :read

      {%{access: entry}, nil} when entry in [:read, :write_no_push] ->
        lower_level(walk, entry)

      {_no_level, nil} ->
        walk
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

  # shared_level/3 is the level of `run`, a run of the queue of `stage`, a stage with
  # `shared_run: true`, whose walk resolved `walk`: the highest level of the stage's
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

  # harness_levels/3 is the level the harness of `run`, a run of the queue of `stage`, a
  # stage with `shared_run: true`, resolves for each workflow of the stage, as a walk of
  # that workflow in that harness would resolve it. The run's workflow has `walk`, the
  # level its walk resolved. Any other workflow has the level that the stack file the
  # run's walk read declares for it (`Apiary.Harnesses.RunHarness`, `workflow_levels`),
  # `:read` for one it does not list and for a walk that kept no levels, lowered to
  # `:read` where the stacks record `read` for it at the run's target
  # (`Apiary.Stacks.recorded_access/3`).
  defp harness_levels(%DispatchRun{id: id, workflow: own} = run, stage, walk) do
    workspace = Repo.get!(Workspace, run.workspace_id)
    target = WorkItem.target(Repo.get!(WorkItem, run.work_item_id))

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
  # model choice are read by. nil for a run the stage runner did not queue, or with the
  # workflow model off, which keep the workflow the Harness page saved
  # (`Apiary.Stacks.workflow/2`).
  @doc false
  @spec run_workflow(DispatchRun.t()) :: String.t() | nil
  def run_workflow(%DispatchRun{stage_id: stage_id, workflow: workflow})
      when is_binary(stage_id) and is_binary(workflow),
      do: if(on?(), do: workflow)

  def run_workflow(%DispatchRun{}), do: nil

  # first_workflow/1 is the workflow a take in starts under the process version
  # `version`: the first workflow of its first stage (`Apiary.Stages.Runner.workflows/1`).
  # That stage is Explore's in a software factory. Nil for a version whose first stage
  # has no workflow.
  @doc false
  @spec first_workflow(map | nil) :: String.t() | nil
  def first_workflow(%{document: %{"stages" => [first | _rest]}}),
    do: first |> Runner.workflows() |> List.first()

  def first_workflow(_version), do: nil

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

      case version.document["stages"] do
        [first | _rest] ->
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
  # (`ApiaryWeb.SpendDialog.take_in_line/4`). It follows the take in's rule
  # (`Apiary.Dispatches.queue/3`). It writes nothing but, with the workflow model, the
  # version `Apiary.Processes.current/1` makes for a workspace with none. With the
  # workflow model, the take in enters the first stage of the workspace's current version
  # (`take_in/3`): the runner's step on that entry, on the facts of the ticket's work
  # item, which Take in again and Take in here bring back, or of a new one with no
  # artifacts. `{:run, workflow}`, or `:none` where
  # the stage waits, as for a required input with no version. Without it, a run of the
  # workflow the run's walk reads (`Apiary.Stacks.workflow_for/2`), at the ticket's
  # target: the one row with a workflow at the workspace and that target, else the first
  # workflow of the current version, nil for none.
  @doc false
  @spec take_in_starts(Workspace.t(), String.t()) :: {:run, String.t() | nil} | :none
  def take_in_starts(%Workspace{} = workspace, item_id) when is_binary(item_id) do
    if on?() do
      version = Processes.act_version(workspace.id) || Processes.current(workspace)

      case version.document["stages"] do
        [first | _rest] ->
          %{taken_in(workspace, item_id) | workspace_id: workspace.id}
          |> entered(version, first)
          |> without_stage()

        _none ->
          :none
      end
    else
      {:run, Apiary.Stacks.workflow_for(workspace, ticket_target(workspace, item_id))}
    end
  end

  defp without_stage({:run, workflow, _stage}), do: {:run, workflow}
  defp without_stage(:none), do: :none

  # The target that a take in of the ticket `item_id` sets on its work item, as
  # `Apiary.WorkItems.Moves` reads it: the ticket's, else its collection's; nil for none.
  # It reads only the adapter and the ref, which is all a target's row is found by
  # (`Apiary.Stacks.workflow_for/2`), and writes no target row.
  defp ticket_target(%Workspace{organisation_id: organisation_id}, item_id) do
    Repo.one(
      from i in Apiary.Sources.Item,
        join: c in Apiary.Adapters.Collection,
        on: c.id == i.collection_id and c.organisation_id == i.organisation_id,
        where: i.public_id == ^item_id and i.organisation_id == ^organisation_id,
        select: %{
          adapter_id: c.adapter_id,
          item_ref: i.target_collection_external_ref,
          collection_ref: c.target_collection_external_ref
        }
    )
    |> case do
      %{adapter_id: adapter_id, item_ref: ref} when is_binary(ref) ->
        %{adapter_id: adapter_id, collection_external_ref: ref}

      %{adapter_id: adapter_id, collection_ref: ref} when is_binary(ref) ->
        %{adapter_id: adapter_id, collection_external_ref: ref}

      _none ->
        nil
    end
  end

  # The work item of the ticket `item_id` in the organisation of `workspace`, in any of
  # its workspaces and states; for a ticket with none, a work item whose id no row has, so
  # that every artifact, decision and check the runner reads of it is none.
  defp taken_in(%Workspace{organisation_id: organisation_id}, item_id) do
    Repo.one(
      from i in Apiary.Sources.Item,
        join: w in WorkItem,
        on:
          w.organisation_id == i.organisation_id and w.adapter_id == i.adapter_id and
            w.external_ref == i.external_ref,
        where: i.public_id == ^item_id and i.organisation_id == ^organisation_id,
        limit: 1,
        select: w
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

  # member_round/3 runs `move`, a member's move that queues the next round of the work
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
  @doc false
  @spec member_round(Scope.t(), WorkItem.t(), (-> {:ok, WorkItem.t()} | {:error, term})) ::
          {:ok, WorkItem.t()} | {:error, term}
  def member_round(%Scope{} = scope, %WorkItem{id: id} = work_item, move) do
    by_member(fn ->
      transact(fn ->
        case lock_scoped(scope, id) do
          %WorkItem{} = row -> round_locked(scope, work_item, row, move)
          nil -> move.()
        end
      end)
    end)
  end

  # The work item `id` of the scope's workspace, locked `FOR UPDATE`; nil for none, whose
  # move then refuses it, holding no row.
  defp lock_scoped(scope, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} <- in_workspace(workspace, uuid) do
      lock!(uuid)
    else
      _none -> nil
    end
  end

  # An escalated stage with no open escalation stored, as the migration placed it, has
  # one stored first (`escalation!/3`), so the round resolves it.
  defp round_locked(scope, work_item, %WorkItem{stage_state: :escalated} = row, move) do
    with {:ok, held, version, stage} <- hold(scope, work_item, expect_stage: row.stage_id),
         %Escalation{} = escalation <- escalation!(held, version, stage),
         do: resolved_by(scope, work_item, escalation, move)
  end

  defp round_locked(scope, work_item, %WorkItem{stage_state: :waiting_answers} = row, move) do
    case open_escalation(row) do
      %Escalation{} = escalation ->
        with {:ok, _work_item, _version, _stage} <-
               hold(scope, work_item, expect_stage: escalation.stage_id),
             do: resolved_by(scope, work_item, escalation, move)

      nil ->
        move.()
    end
  end

  defp round_locked(scope, work_item, %WorkItem{stage_state: state} = row, move) do
    explore = explore_stage_id(row)

    cond do
      is_nil(row.stage_id) or row.stage_id == explore or state == :running ->
        move.()

      state == :at_gate ->
        with {:ok, _work_item, _version, _stage} <-
               hold(scope, work_item, expect_stage: row.stage_id),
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
      {0, _rows} -> {:ok, Repo.get!(WorkItem, work_item.id)}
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
  # :not_placed}` in a stage the process has no more.
  @doc false
  @spec confirmable(WorkItem.t(), pos_integer) ::
          :ok | {:error, Findings.refusal() | :store_unavailable | :not_placed}
  def confirmable(%WorkItem{} = work_item, attempt) do
    if on?() and in_removed_stage?(work_item),
      do: {:error, :not_placed},
      else: gate_passable(work_item, attempt)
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

  # explore_stage_in/1 is the id of Explore's stage in the process version `version`: its
  # first stage, which a take in enters (`first_workflow/1`); nil for none.
  @doc false
  @spec explore_stage_in(map | nil) :: String.t() | nil
  def explore_stage_in(%{document: %{"stages" => [%{"id" => id} | _rest]}}), do: id
  def explore_stage_in(_version), do: nil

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
             Processes.stage(version, stage_id) || {:error, :unknown_stage} do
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
  @doc false
  @spec approve(Scope.t(), WorkItem.t(), String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def approve(%Scope{} = scope, %WorkItem{} = work_item, note, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, note} <- note(note),
             {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
             {:ok, track} <- approve_checks(work_item, version, stage, opts),
             {:ok, confirmed?} <- confirm_explore(scope, work_item, version, stage) do
          # A confirmation already wrote the act's entry in the audit trail.
          approve_locked(scope, lock!(work_item.id), version, stage, note, not confirmed?, track)
        end
      end)
    end)
  end

  # The checks of Approve before it writes, which its read shares (`starts_in/4`): the
  # track it records.
  defp approve_checks(work_item, version, stage, opts) do
    with :ok <- at_gate(work_item, stage),
         :ok <- outputs_exist(work_item, version, stage),
         do: chosen_track(work_item, version, stage, opts)
  end

  # Today's confirmation, where Explore's proposal waits for it at the gate of Explore's
  # stage in `version` (`explore_stage_in/1`): the gate approves what a member confirms, so
  # the two are one act. The gate of any other stage confirms nothing.
  defp confirm_explore(scope, work_item, version, stage) do
    if stage["id"] == explore_stage_in(version),
      do: confirm_today(scope, work_item),
      else: {:ok, false}
  end

  defp confirm_today(scope, work_item) do
    case Explore.current(work_item, DateTime.utc_now()) do
      %{status: :confirm, step: %{attempt: attempt}} ->
        case Moves.confirm(scope, work_item, attempt) do
          {:ok, _work_item} -> {:ok, true}
          {:error, _refusal} = refused -> refused
        end

      _other ->
        {:ok, false}
    end
  end

  # An approval; `audit?` false where the confirmation of today's proposal wrote the act's
  # one entry in the trail. It covers the versions `recorded_versions/4` gives, which the
  # work item page frames (`gate_frames/3`), and sends those of a type delivered after the
  # gate (`Apiary.Artifacts.Delivery.approved/2`): a file of one that cannot be read is
  # `{:error, :store_unavailable}`, and nothing is written; so is a questions file that
  # cannot be read, as its change records say which versions count (`links_read/1`). It
  # is refused while the stage owns an open blocking finding (`Apiary.Findings.gate/2`).
  # It accepts the stage's open findings that need approval as the member
  # (`Apiary.Findings.accept_approval/3`).
  defp approve_locked(scope, work_item, version, stage, note, audit?, track) do
    artifacts = Artifacts.list(work_item)
    approvals = approvals_by_version(work_item)
    covered = Enum.map(recorded_versions(stage, artifacts, approvals, true), & &1.public_id)
    details = %{"stage_id" => stage["id"], "versions" => covered}

    with :ok <- links_read(artifacts),
         :ok <- Findings.gate(work_item, stage),
         :ok <- Findings.accept_approval(work_item, stage["id"], scope.user.id),
         {:ok, _decision} <-
           decide(scope, work_item, version, stage, :approve, covered, nil, note, track: track),
         {:ok, _entry} <-
           if(audit?, do: audit(scope, work_item, "approve", details), else: {:ok, nil}),
         :ok <- Delivery.approved(work_item, covered) do
      {work_item, _run} = advance(work_item, version, stage)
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
             :ok <- if(is_nil(note), do: {:error, :note_missing}, else: :ok),
             {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
             :ok <- at_gate(work_item, stage),
             :ok <- version_of(work_item, artifact_version_id),
             {:ok, criteria} <- note_criteria(work_item, note, opts, version, stage["id"]),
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
          {work_item, _run} =
            apply_event(work_item, version, stage, :request_changes, nil, %{feedback_note: true})

          {:ok, work_item}
        end
      end)
    end)
  end

  # resolve_escalation/5 acts on the work item's open escalation: accept it as it is, run
  # another round with the person's note, move the work item back to an earlier stage,
  # or switch it to another track of the gate that recorded its track (`{:switch, track}`,
  # `switch_tracks/1`). A close is the work item's (`close_escalation/2`). A work item that is offered a switch (`switch_tracks/1`
  # is not empty) is offered no accept: it is refused with `:invalid`.
  # A switch to a track that skips a stage the work item already entered in its take in is
  # refused with `{:track_skips_entered, track_name, stage_name}`.
  # An accept that would take the stage to its gate returns `{:error, :invalid}` too while
  # a required output of the stage is missing (`accept_needs/4`). An accept also accepts,
  # as the person, every open finding the stage owns (`Apiary.Findings.accept_open/3`), in
  # the same transaction, before the gate reads them. `criteria` in `opts` is the ids of
  # the acceptance criteria the note changes (`note_criteria/5`), which the escalation
  # keeps; none for an accept that approves the stage (`escalation_criteria/7`). Another
  # round of a paused escalation, a `run_stopped` whose run stopped on a fault in Qory
  # (`Apiary.Stages.StopCause.paused?/1`), keeps no note and no criteria, whatever the
  # request sends (`paused_round/4`).
  @doc false
  @spec resolve_escalation(Scope.t(), WorkItem.t(), resolution, String.t() | nil, expect) ::
          {:ok, WorkItem.t()} | {:error, refusal}
  def resolve_escalation(%Scope{} = scope, %WorkItem{} = work_item, resolution, note, opts \\ []) do
    by_member(fn ->
      transact(fn ->
        with {:ok, note} <- note(note),
             {:ok, work_item, version, stage} <- hold(scope, work_item, opts),
             %Escalation{} = escalation <- escalation!(work_item, version, stage),
             {note, opts} = paused_round(escalation, resolution, note, opts),
             {:ok, criteria} <-
               escalation_criteria(work_item, note, opts, version, stage, escalation, resolution),
             escalation = %{escalation | criteria: criteria},
             :ok <- shown_start(work_item, resolution, opts),
             :ok <- resolution_checks(work_item, version, stage, resolution),
             :ok <- accept_findings(scope, work_item, stage, resolution),
             {:ok, work_item} <-
               resolve(scope, work_item, version, stage, escalation, resolution, note),
             {:ok, _entry} <-
               audit(
                 scope,
                 work_item,
                 "escalation_#{resolution_name(resolution)}",
                 Map.merge(
                   %{"stage_id" => stage["id"], "cause" => Atom.to_string(escalation.cause)},
                   switched(resolution)
                 )
               ) do
          {:ok, work_item}
        end
      end)
    end)
  end

  @doc false
  # paused_work_items/1 is the ids of the work items of `ids` whose open escalation paused
  # their stage (`paused_escalation?/1`), read in one query and those of
  # `Apiary.Stages.StopCause.paused_all/1`, for a list that shows many work items.
  @spec paused_work_items([Ecto.UUID.t()]) :: MapSet.t(Ecto.UUID.t())
  def paused_work_items([]), do: MapSet.new()

  def paused_work_items(ids) do
    rows =
      Repo.all(
        from e in Escalation,
          join: d in DispatchRun,
          on: d.id == e.run_id,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: e.work_item_id in ^ids and is_nil(e.resolved_at) and e.cause == :run_stopped,
          select: {e.work_item_id, d, r}
      )

    paused = StopCause.paused_all(for {_id, run, registered} <- rows, do: {registered, run})
    for {id, run, _registered} <- rows, MapSet.member?(paused, run.id), into: MapSet.new(), do: id
  end

  # The note and `opts` that another round of `escalation` keeps: none of either for a
  # paused escalation (`paused_escalation?/1`), where the round carries no note.
  defp paused_round(escalation, :another_round, note, opts) do
    if paused_escalation?(escalation),
      do: {nil, Keyword.delete(opts, :criteria)},
      else: {note, opts}
  end

  defp paused_round(_escalation, _resolution, note, opts), do: {note, opts}

  # Whether `escalation` paused its stage: a `run_stopped` whose run stopped on a fault in
  # Qory (`Apiary.Stages.StopCause.paused?/1`). Another round of it carries no note and
  # counts the round once (`Runner.step/4` with `facts.paused`).
  defp paused_escalation?(%Escalation{cause: :run_stopped, run_id: id}) when is_binary(id),
    do: StopCause.paused?(Repo.get(DispatchRun, id))

  defp paused_escalation?(_escalation), do: false

  # The ticks the escalation keeps (`note_criteria/5`), checked first, so an id that is not
  # a live criterion is refused for every act. An accept that approves the stage, at a gate
  # `none` it passes, closes the note with that approval (`closing_stage/1`) before any run
  # reads it, so it keeps none; that step is read only where there are ticks to keep.
  defp escalation_criteria(work_item, note, opts, version, stage, escalation, resolution) do
    case note_criteria(work_item, note, opts, version, stage["id"]) do
      {:ok, [_ | _]} = checked when resolution == :accept ->
        if accept_approves?(work_item, version, stage, escalation), do: {:ok, []}, else: checked

      checked ->
        checked
    end
  end

  # Whether an accept of `escalation` approves the stage as the runner steps it
  # (`Runner.step/4`, as `accept_starts/1` reads it), with the stage's open findings
  # accepted as the accept accepts them.
  defp accept_approves?(work_item, version, stage, %Escalation{cause: cause}) do
    if position(work_item, stage) do
      facts = findings_accepted(facts(work_item, version, stage))
      :approve in step(work_item, stage, {:accept, cause}, facts).actions
    else
      false
    end
  end

  defp accept_findings(scope, work_item, stage, :accept),
    do: Findings.accept_open(work_item, stage["id"], scope.user.id)

  defp accept_findings(_scope, _work_item, _stage, _resolution), do: :ok

  # An accept starts only what the person was shown that it starts: `start` is the
  # version, the entry and the run that `accept_starts/1` gave for the card or the spend
  # dialog (`ApiaryWeb.WorkItemLive.Workflow`). Read again now, under the work item's
  # lock, in the act's version; where any of them differs, also the version after another
  # became current, nothing changes and the page reads the stage again. An act whose
  # person was shown no read (version nil) is not checked, and neither is one whose
  # read now finds no accept, which the checks after it refuse.
  defp shown_start(%WorkItem{} = work_item, :accept, opts) do
    with {:ok, %{version: shown_version} = shown} when is_binary(shown_version) <-
           Keyword.fetch(opts, :start),
         %{version: version} = now when is_binary(version) <- accept_starts(work_item),
         true <-
           Map.take(now, [:version, :entry, :run]) != Map.take(shown, [:version, :entry, :run]) do
      {:error, :stage_changed}
    else
      _same -> :ok
    end
  end

  defp shown_start(_work_item, _resolution, _opts), do: :ok

  # An accept passes the stage, so it is refused while the stage owns an open blocking
  # finding. One that passes a gate `none` is the approval, recorded with the member
  # (`approve_none!/4`).
  defp resolve(scope, work_item, version, stage, escalation, resolution, note)
       when resolution in [:accept, :another_round] do
    with :ok <- if(resolution == :accept, do: Findings.gate(work_item, stage), else: :ok) do
      paused = resolution == :another_round and paused_escalation?(escalation)
      :ok = resolve!(escalation, resolution, scope, note)
      event = {resolution, escalation.cause}
      by = if resolution == :accept, do: scope && scope.user && scope.user.id

      {work_item, _run} =
        apply_event(work_item, version, stage, event, nil, %{paused: paused}, by)

      {:ok, work_item}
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
      {work_item, _run} = enter_locked(work_item, version, next, false)
      {:ok, work_item}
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
      {work_item, _run} = enter_locked(work_item, version, target, true)
      {:ok, work_item}
    end
  end

  defp resolve(_scope, _work_item, _version, _stage, _escalation, _resolution, _note),
    do: {:error, :invalid}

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
  # the reads of its acts share (`escalation_checks/4`): a work item offered a switch has
  # no accept, and an accept needs every required output.
  defp resolution_checks(work_item, version, stage, resolution) do
    with :ok <- switch_only(work_item, version, stage, resolution),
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

  # A work item that is offered a switch has no accept.
  defp switch_only(work_item, version, stage, :accept) do
    if switch_offers(work_item, version, stage), do: {:error, :invalid}, else: :ok
  end

  defp switch_only(_work_item, _version, _stage, _resolution), do: :ok

  # An accept that takes the stage to its gate passes it as it is, so it needs every
  # required output, as an approval does (`accept_needs/4`).
  defp accept_outputs(work_item, version, stage, :accept) do
    facts = facts(work_item, version, stage)

    case accept_needs(work_item, stage, facts, facts.failed_checks) do
      [] -> :ok
      _missing -> {:error, :invalid}
    end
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
    ids = Enum.map(version.document["stages"], & &1["id"])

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

      with %{} = gate <- Processes.stage(recorded, stage_id),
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
             target when is_map(target) <-
               Processes.stage(version, stage_id) || {:error, :unknown_stage},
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
          {:ok, work_item}
        end
      end)
    end)
  end

  # The checks of a move into `target` before it writes, which its read shares
  # (`starts_in/4`): the track it records.
  defp move_checks(work_item, version, stage, target) do
    with :ok <- back_on_switch(work_item, version, stage, target),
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
  # finding, or one that needs approval: a move skips the gate card, so no member sees it.
  # A move back is not refused.
  defp moved_forward(work_item, version, stage, target) do
    if forward?(version, stage, target) do
      with :ok <- Findings.gate(work_item, stage), do: Findings.approval_refusal(work_item, stage)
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
    do: Enum.find_index(version.document["stages"], &(&1["id"] == stage["id"]))

  ## What an act would start

  # starts_in/4 is the run that `act` would queue for the work item, by the runner's rules
  # (`Runner.step/4`) on the facts read now, with nothing written: `{:run, workflow,
  # stage_name}`, with the name of the stage the run is in, or `:none` where `act` queues
  # no run, or the work item is not `:exploring` or not placed. For Approve the stage is
  # the next stage, or a later one where the next passes on; for Run another round, the
  # same stage. A page reads it at a click, to confirm the spend first
  # (`ApiaryWeb.SpendDialog`). It reads no access: the act checks that. `act` is one of:
  #
  #   * `:approve` - the gate approved, at the gate, with the track that the act records
  #     (`chosen_track/4` on the `track` of `opts`): the next stage entered (`approve/4`);
  #   * `:confirm` - the same, by the checks of Confirm (`confirm_checks/5`), for the
  #     proposal of the run `attempt` of `opts` (`Apiary.WorkItems.confirm/4`);
  #   * `:request_changes` - at the gate (`request_changes/5`), with `noted` true: with
  #     no note, Request changes fails and starts nothing;
  #   * `:accept`, `:another_round` - the open escalation resolved so
  #     (`resolve_escalation/5`);
  #   * `{:move, stage_id}` - that stage of the version entered (`move/5`);
  #   * `{:move_back, stage_id}` - that earlier stage entered by the Move back of the open
  #     escalation (`resolve_escalation/5`);
  #   * `{:switch, track}` - the stage after the gate that recorded the work item's
  #     track entered on `track` (`resolve_escalation/5`);
  #   * `:found` - a stage that waits for a workflow, once the harness lists it
  #     (`check_workflows/3`);
  #   * `:next_run` - the next round of the stage (`next_run/2`).
  #
  # `noted` is whether the act comes with a note or a comment that is not blank, which is
  # stored as feedback before the step (`feedback_facts/4`): the note of Request changes,
  # Run another round, a switch or a move, or the comment sent with answers (`:next_run`).
  #
  # Each read writes nothing, so it steps on the facts as the act's writes would change
  # them: the stages the act approves (`approving`), the track it records (`track`), its
  # note, and `forced` for a stage a person moves the work item into (`stepped/8`).
  @doc false
  @spec starts_in(WorkItem.t(), term, boolean, [
          {:track, String.t() | nil} | {:attempt, pos_integer | nil}
        ]) :: {:run, String.t(), String.t()} | :none
  def starts_in(%WorkItem{id: id}, act, noted \\ false, opts \\ []) do
    by_member(fn ->
      act =
        if act in [:approve, :confirm],
          do: {act, Keyword.take(opts, [:track, :attempt])},
          else: act

      act = if noted, do: {:noted, act}, else: act

      with %WorkItem{state: :exploring} = work_item <- Repo.get(WorkItem, id),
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
    do: match?(%WorkItem{state: :exploring, stage_id: ^stage_id}, Repo.get(WorkItem, id))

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
    with {:ok, track} <- approve_checks(work_item, version, stage, opts),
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

    if at_gate(work_item, stage) == :ok,
      do: stepped(work_item, version, stage, :request_changes, & &1, & &1, & &1, read),
      else: :none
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
      {:ok, %Escalation{cause: cause}} ->
        stepped(work_item, version, stage, {resolution, cause}, adjust)

      _refused ->
        :none
    end
  end

  # What a move, the Move back of the open escalation and a switch start, with `read`
  # (`stepped/8`). Each writes a move to the stage it enters, which withdraws decisions
  # (`withdrawn_by/2`). A move forward records the track of `moved_track/4`.
  defp moved_starts(work_item, version, stage, {:move, stage_id}, read)
       when is_binary(stage_id) do
    with %{} = target <- Processes.stage(version, stage_id),
         {:ok, track} <- move_checks(work_item, version, stage, target) do
      moved_in(work_item, version, target, read |> on_track(track) |> withdrawn_by(stage_id))
    else
      _no_run -> :none
    end
  end

  # The Move back and a switch resolve the open escalation (`escalation_checks/4`).
  defp moved_starts(work_item, version, stage, {:move_back, stage_id} = act, read)
       when is_binary(stage_id) do
    with {:ok, _escalation} <- escalation_checks(work_item, version, stage, act),
         {:ok, target} <- earlier(version, stage, stage_id) do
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
    answer = event == :answered and not is_nil(escalation)

    adjust = fn facts ->
      facts = Map.merge(facts, Map.put(comment, :escalation_answer, answer))
      if answer or comment != %{}, do: noted(facts), else: facts
    end

    stepped(work_item, version, stage, event, adjust)
  end

  # The facts with a note or a comment of the act stored as feedback that no run handled
  # (`feedback_facts/4`), and `extra`.
  defp noted(facts, extra \\ %{}),
    do: facts |> Map.merge(%{feedback: true, feedback_noted: true}) |> Map.merge(extra)

  # The facts once the stage's open findings are accepted.
  defp findings_accepted(facts),
    do:
      Map.merge(facts, %{
        open_blocking: [],
        open_approval: [],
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
  #     the approvals and tracks at it or a later stage (`withdrawn_by/2`).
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
      |> facts(version, stage, Keyword.take(read, [:approving, :track, :withdrawn_by]))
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
  defp queued(work_item, version, stage, actions, later \\ & &1, own \\ & &1, read \\ []) do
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
        back = Processes.stage(version, stage_id)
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
  # (`approve_none!/4`). Each later stage reads them as its inputs of those types. Of those
  # types, each whose covered version has a file of more than 0 bytes counts for a later
  # stage's conditions, and the others do not (`counted/5`). Then `own`. `later` holds the
  # approvals of earlier stages: applied first, so the nearest approval wins, as a stage
  # reads its inputs (`read_version/7`).
  defp approved(work_item, stage, gate, later, own \\ & &1) do
    artifacts = Artifacts.list(work_item)

    shown =
      case gate do
        :person -> gate_versions(stage, artifacts, approvals_by_version(work_item))
        :none -> newest_outputs(stage, artifacts)
      end

    ids = Enum.map(shown, & &1.public_id)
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
  # approve the gate; with none, `approvable?` is false. Each of `outputs` has `names`,
  # the version of each name of its type that the gate shows, which a person's approval
  # records (`gate_names/4`). `missing_outputs` is the
  # required output types whose Exists check fails (`missing_outputs/1`); while it has
  # one, the gate of the stage is not approvable. `accept_needs` is the missing required
  # output types that Accept as it is requires (`accept_needs/4`). `accept_entry` is the
  # entry that an accept of the open escalation starts, where the accept does not take
  # the stage to its gate (`accept_entry/5`), else nil. `loop` is whether the work item is
  # in a loop of its stage: `rounds` is that loop's limit, or, past the last loop, the
  # limit of the loop it left, which a later entry's runs do not count by.
  # `escalation` is the open escalation, also while the stage waits for answers, with its
  # `points` (`shown_points/5`) and `paused`, true for a `run_stopped` whose run stopped on
  # a fault in Qory (`Apiary.Stages.StopCause.paused?/1`); `gaps` is why a stage waits for
  # a workflow, else the failed checks that started its round, nil with an escalation.
  # `version_id` is the process version to read the stage in, a run's, where it has the
  # stage; else the workspace's current one.
  @doc false
  @spec status(WorkItem.t(), Scope.t() | nil, Ecto.UUID.t() | nil) :: map | nil
  def status(%WorkItem{} = work_item, scope \\ nil, version_id \\ nil) do
    work_item = Repo.get(WorkItem, work_item.id)

    with %WorkItem{} <- work_item,
         {found, version, stage} <- place(work_item, version_id) do
      artifacts = Artifacts.list(work_item)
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
        accept_entry:
          accept_entry(work_item, version, stage, escalation,
            strict: false,
            artifacts: artifacts,
            approvals: approvals,
            conditions: facts
          ),
        inputs: inputs(work_item, version, stage, artifacts, facts, approvals),
        escalation: escalation_map(escalation, work_item, stage, outputs, artifacts),
        waiting_workflow: waiting_workflow(work_item, stage, facts),
        gate: %{
          kind: get_in(stage, ["gate", "kind"]) || "person",
          approvers: Approvers.listed(acted || stage),
          approvable?:
            state == :at_gate and Approvers.listed?(scope, acted || stage) and missing == [],
          approvals: approvals(work_item, stage, artifacts),
          # The open findings that Approve accepts (`Apiary.Findings.open_approval/2`).
          approval:
            if(state == :at_gate, do: Findings.open_approval(work_item, stage["id"]), else: [])
        }
      }
    else
      _other -> nil
    end
  end

  # Whether a work item in a stage that the process has no more waits there.
  defp removed?(%WorkItem{state: state, stage_state: stage_state}),
    do: state == :exploring and stage_state not in [:running, :done]

  # The stage as a person acts in it: a trial's `stage` is the current version's, nil where
  # only the trial has it.
  defp acted_stage(work_item, %{status: :trial}, stage) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)
    Processes.stage(Processes.current(workspace), stage["id"])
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
  # and `verification` that the returning run made, marked `from: :return`. No other entry
  # has `from`, and the entries `status/1` and the stage's checks read are the unmarked ones.
  # A questions file that cannot be read raises `Apiary.Stages.QuestionsUnreadable`
  # (`links_read!/1`), so a run never reads the version before a change as its input.
  # `version_id` is as `status/3` has it.
  @doc false
  @spec inputs(WorkItem.t(), Ecto.UUID.t() | nil) :: [map]
  def inputs(%WorkItem{} = work_item, version_id \\ nil) do
    work_item = Repo.get!(WorkItem, work_item.id)

    case place(work_item, version_id) do
      {:ok, version, stage} ->
        artifacts = work_item |> Artifacts.list() |> links_read!()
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
    ids = Enum.map(version.document["stages"], & &1["id"])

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
          left = Processes.stage(version, departure.stage_id),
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

  # returned_inputs/4 is, for a work item whose stage was last entered by a return of a
  # run (`returned!/3`), or by a member's Move back from an escalation of a run
  # (`returning_run/2`), the newest version of `verdict` and then of
  # `verification` that run made (`run_id`; the sessions of a shared run are one run),
  # or a run it continues after a pause (`continued_ids/1`), marked `from: :return` and not
  # required; a type none of them made has no entry, so a verification of an earlier round
  # never stands in for it. A version in `listed` (the entries
  # already there) is left out. The entries last until the stage's gate passes again or the
  # work item leaves the stage by a move: an approval of the stage, or a person's move out
  # of it, made after the return (`left_since?/3`). A Request changes at the gate, a move
  # that the stage runner writes, and a decision in another stage end nothing. A newer
  # return or Move back replaces them. They are not the stage's outputs, so no approval
  # lists them, and they are no person's note (`{feedback: new}` stays false).
  defp returned_inputs(%WorkItem{take_in: take_in} = work_item, stage, artifacts, listed)
       when is_integer(take_in) do
    with {%DispatchRun{} = run, at} <- returning_run(work_item, stage),
         false <- left_since?(work_item, stage, at) do
      listed_ids = for %{version: %{id: id}} <- listed, do: id
      approvals = approvals_by_version(work_item)
      run_ids = continued_ids(run)

      found =
        for type <- @returned_types,
            found = newest_made_in(artifacts, type, run.stage_id, &(&1.run_id in run_ids)),
            found.public_id not in listed_ids,
            do: {type, found}

      times = decision_times(work_item, for({_type, version} <- found, do: version))

      for {type, version} <- found do
        %{
          type: type,
          required: false,
          version: version_map(version, approvals, times),
          from: :return
        }
      end
    else
      _none -> []
    end
  end

  defp returned_inputs(%WorkItem{}, _stage, _artifacts, _listed), do: []

  # continued_ids/1 is the id of `run` and of each run of its work item that it continues,
  # back to the first: the run its `continues_id` links to, that run's, and so on, at most
  # 256 links, as `Apiary.Runs.Transcript.continued_runs/1` follows them. Only a pause sets
  # `continues_id` (`Apiary.Dispatches.requeue_for_pause/3`), and the continuation keeps
  # the paused run's place, so the stage runner reads them as one run.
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

  # The run whose verdict and verification `stage` lists after a return, with when the
  # work item entered `stage` that way, `{run, at}`, the newer of two, nil for none: the
  # newest run of the work item's take in that returned it to `stage` (`returned_to`), by
  # `returned_at`; and the run of the escalation whose Move back to `stage` a member made
  # newest in the take in, at the time of the move's decision. A Move back counts no return,
  # as it marks no run.
  defp returning_run(%WorkItem{id: id, take_in: take_in}, stage) do
    returned =
      Repo.one(
        from d in DispatchRun,
          where:
            d.work_item_id == ^id and d.take_in == ^take_in and d.returned_to == ^stage["id"],
          where: not is_nil(d.returned_at),
          order_by: [desc: d.returned_at, desc: d.id],
          limit: 1,
          select: {d, d.returned_at}
      )

    moved =
      Repo.one(
        from m in GateDecision,
          join: e in Escalation,
          on: e.id == m.escalation_id,
          join: d in DispatchRun,
          on: d.id == e.run_id,
          where: m.work_item_id == ^id and m.take_in == ^take_in and m.kind == :move,
          where: m.to_stage_id == ^stage["id"] and e.resolution == :move_back,
          order_by: [desc: m.inserted_at, desc: m.id],
          limit: 1,
          select: {d, m.inserted_at}
      )

    case {returned, moved} do
      {{_run, at} = returned, {_moved_run, moved_at}} ->
        if DateTime.after?(at, moved_at), do: returned, else: moved

      {returned, nil} ->
        returned

      {nil, moved} ->
        moved
    end
  end

  # Whether the work item's take in has, after `at`, when a return or a Move back entered
  # `stage`, an approval of `stage`, or a move out of it that is not the stage runner's
  # (`runner_move!/4`), as `departures/2` reads moves. An approval ends the findings whether
  # or not it still counts (`Apiary.Stages.Withdrawals`): a later move back does not list
  # them again.
  defp left_since?(%WorkItem{id: id, take_in: take_in}, stage, at) do
    Repo.exists?(
      from d in GateDecision,
        where:
          d.work_item_id == ^id and d.take_in == ^take_in and d.stage_id == ^stage["id"] and
            d.inserted_at > ^at and
            (d.kind == :approve or (d.kind == :move and not d.automatic))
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
  # their writers, the approvals that cover each, whether a run a member cancelled
  # wrote it (`Apiary.Artifacts.cancelled?/1`) and whether it is a withdrawal
  # (`Apiary.Artifacts.withdraw/4`), a withdrawn name included: for each artifact, the public id of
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
    work_item = Repo.get!(WorkItem, work_item.id)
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
  # `continues` is true for a run that continues a run that paused (`continues_id`), and
  # `exit_state` is the registered run's, nil for none.
  @doc false
  @spec runs(WorkItem.t()) :: [map]
  def runs(%WorkItem{id: id} = work_item) do
    verdicts = run_verdicts(work_item)
    stopped = stopped_runs(work_item)

    rows =
      Repo.all(
        from d in DispatchRun,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^id and not is_nil(d.stage_id),
          order_by: [desc: d.take_in, desc: d.attempt],
          select: {d, r}
      )

    states = reported_states(Enum.map(rows, fn {dispatch_run, _run} -> dispatch_run.id end))
    waits_on = waits_on(work_item, rows)

    paused =
      StopCause.paused_all(
        for {dispatch_run, run} <- rows,
            MapSet.member?(stopped, dispatch_run.id),
            do: {run, dispatch_run}
      )

    Enum.map(rows, fn {dispatch_run, run} ->
      registered = %{
        exit_state: run && run.exit_state,
        cancel_requested_at: run && run.cancel_requested_at,
        session_state: states[dispatch_run.id]
      }

      escalated = MapSet.member?(stopped, dispatch_run.id)

      %{
        id: run && run.public_id,
        dispatch_run_id: dispatch_run.id,
        continues: not is_nil(dispatch_run.continues_id),
        exit_state: run && run.exit_state,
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
              dispatch_run.end_cause,
              registered
            )
          end,
        stopped:
          dispatch_run.state == :ended and
            (escalated or run_stop(dispatch_run.end_cause, registered) != nil),
        proposal: is_nil(verdicts[dispatch_run.id]) and proposed(dispatch_run) == :passed,
        paused: MapSet.member?(paused, dispatch_run.id),
        stage_entry: dispatch_run.stage_entry,
        loop_entry: dispatch_run.loop_entry,
        process_version_id: dispatch_run.process_version_id,
        stored_verdict: verdicts[dispatch_run.id],
        waits: verdicts[dispatch_run.id] == :escalate and dispatch_run.id == waits_on,
        started_at: run && run.started_at,
        ended_at: ended_at(dispatch_run, run)
      }
    end)
  end

  # The id of the run of the queue the work item waits for a person on: that of its open
  # escalation, else, where it waits for a person or for answers with none stored, its
  # newest run (`rows`, newest first); nil for none.
  defp waits_on(%WorkItem{stage_state: state} = work_item, rows)
       when state in [:escalated, :waiting_answers] do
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

  defp waits_on(_work_item, _rows), do: nil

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
  # that was met), when it was passed over, and `approved`, the approval that put the work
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
  # version's `run_id` is: the newest of its versions, as `stored_verdict/1` reads it.
  defp run_verdicts(work_item) do
    for artifact <- Artifacts.list(work_item),
        artifact.type == "verdict" and artifact.name == "main",
        version <- Enum.reverse(artifact.versions),
        is_binary(version.run_id),
        into: %{} do
      {version.run_id, stored_verdict(version)}
    end
  end

  # The verdict a version of `verdict` stores: `:passed`, `:failed` for changes-requested,
  # or `:escalate`; nil for none, and for a file the store cannot read. A page shows
  # escalate as `:failed` (`shown_verdict/3`).
  defp stored_verdict(version) do
    case (Artifacts.read_json(version) || %{})["verdict"] do
      "passed" -> :passed
      "changes-requested" -> :failed
      "escalate" -> :escalate
      _none -> nil
    end
  end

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
  # in the order they ran, by the run's public id; a run with no session has no entry. Each
  # is `%{sequence:, workflow:, round:, stage_entry:, loop_entry:, state:, verdict:,
  # own_verdict:, forager_session:, stopped:, started_at:, ended_at:, stamped_from:,
  # stamped_to:}`:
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
  #     event), nil before the run gave it one;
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
          join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == s.dispatch_run_id,
          join: d in DispatchRun,
          on: d.id == s.dispatch_run_id,
          where: r.public_id in ^ids and s.sequence >= 1,
          order_by: [s.dispatch_run_id, s.sequence],
          select:
            {r.public_id, s,
             {d.end_cause,
              %{exit_state: r.exit_state, cancel_requested_at: r.cancel_requested_at}}, d}
      )
      |> of_shared_stages(&elem(&1, 3))
      |> Enum.map(&Tuple.delete_at(&1, 3))

    # How each run stopped (`run_stop/2`), by public id.
    stops =
      rows
      |> Enum.group_by(fn {id, _session, _stop} -> id end)
      |> Map.new(fn {id, [{_id, _session, {end_cause, registered}} | _rest] = sessions} ->
        state = sessions |> Enum.map(fn {_id, session, _stop} -> session end) |> reported_state()
        {id, run_stop(end_cause, Map.put(registered, :session_state, state))}
      end)

    rows = Enum.map(rows, fn {id, session, _stop} -> {id, session} end)
    run_ids = rows |> Enum.map(fn {_id, session} -> session.dispatch_run_id end) |> Enum.uniq()
    records = session_records(run_ids)
    versions = verdict_versions(run_ids)

    # Each session with the number of the verdict version it stored, nil for none.
    numbered =
      rows
      |> Enum.group_by(fn {id, _session} -> id end, fn {_id, session} -> session end)
      |> Map.new(fn {id, sessions} ->
        {numbered, _seen} =
          Enum.map_reduce(sessions, nil, fn session, seen ->
            # A session no report ended has the run's newest verdict, where it is newer
            # than the one the session before read, as the step on the run's end reads it.
            number = session.verdict_number || unreported(session, versions, seen)
            stored = if is_integer(number) and number != seen, do: number
            {{session, stored}, number || seen}
          end)

        {id, numbered}
      end)

    verdicts =
      for {_id, sessions} <- numbered,
          {session, number} <- sessions,
          version = number && versions[{session.dispatch_run_id, number}],
          version != nil,
          uniq: true,
          do: version

    read =
      verdicts |> Repo.preload(:files) |> Map.new(&{{&1.run_id, &1.number}, stored_verdict(&1)})

    Map.new(numbered, fn {id, sessions} ->
      {id,
       for {session, number} <- sessions do
         record = records[{session.dispatch_run_id, session.forager_session}]
         verdict = number && read[{session.dispatch_run_id, number}]

         session
         |> shown_session(record, stop_verdict(verdict, stops[id]))
         |> Map.merge(%{
           own_verdict: verdict,
           forager_session: session.forager_session,
           stopped: stops[id] != nil
         })
       end}
    end)
  end

  # The `rows` of the runs of a stage with `shared_run: true` (`shared_stage/1`), `run`
  # giving a row's run of the queue: the sessions that the pages and the stage's counts
  # read. A run of any other stage reads as a run with no sessions.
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
        stage = Processes.stage(documents[version_id], stage_id),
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
  # `comment` true. The page labels a comment by it; the run API sends no `comment`. A
  # request for changes, a move, an escalation, an answer to a question and the comment of
  # Run another round have `id`, their public id (`gd_…`, `es_…`, `an_…`, `rc_…`); a run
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

  # An escalation's note keeps `resolution` only where a member accepted it.
  defp accepted(%{kind: :escalation, resolution: :accept} = note), do: note
  defp accepted(note), do: Map.delete(note, :resolution)

  # A note's ticks last until a run delivers on them, and never beyond the take in they
  # were written in. A note keeps its `criteria` only where it was written in the work
  # item's current take in and after the newest run of the work item's current stage that
  # ended with a result started (`handled_at/5`: a verdict `passed` or
  # `changes-requested`; a run that stopped, escalated, asked questions or gave no
  # verdict delivered nothing). Every other note keeps its text and gets `criteria` [].
  # A note written at the same time as that run's start was the one that started it, so
  # it gets [] too. A verdict whose file cannot be read counts as no result. The rows
  # stay as they are: this is a rule of the read.
  defp current_criteria(notes, work_item) do
    if Enum.any?(notes, &(Map.get(&1, :criteria, []) != [])) do
      delivered =
        case placed(work_item) do
          {:ok, _version, stage} -> handled_at(work_item, stage, false, nil, nil)
          :not_placed -> nil
        end

      Enum.map(notes, fn
        %{criteria: [_ | _]} = note ->
          if this_take_in?(note, work_item) and after?(note, delivered),
            do: note,
            else: %{note | criteria: []}

        note ->
          note
      end)
    else
      notes
    end
  end

  # A gate decision keeps its take in. An escalation has the take in of the run it came
  # from; one with no run (an output check's) belongs to the current take in where it was
  # resolved after the work item was last taken in.
  defp this_take_in?(%{kind: :escalation, take_in: nil} = note, %WorkItem{taken_in_at: at}),
    do: is_nil(at) or not DateTime.before?(note.inserted_at, at)

  defp this_take_in?(%{take_in: take_in}, %WorkItem{take_in: current}),
    do: is_integer(take_in) and take_in == current

  # open_notes/2 is `notes/1` with the `resolution` of each escalation's note, which
  # `feedback_facts/4` reads. A read of what an act would start passes `approving`, the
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
          %{
            id: entry.note_id,
            kind: :answer,
            comment: entry.kind != :answer,
            stage_id: Map.get(stages, {entry.take_in, entry.attempt}),
            user_id: entry.by_id,
            note: entry.text,
            artifact_version_id: nil,
            inserted_at: entry.at
          }
        end
    end
  end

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
                     FROM jsonb_array_elements(? -> 'stages') AS s
                     WHERE s ->> 'id' = ? LIMIT 1), false)
           """,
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

    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [stage_entered_at: now]
      )

    apply_event(%{work_item | stage_entered_at: now}, version, stage, :enter, nil, %{
      forced: forced?
    })
  end

  # `more` is facts of the run that ended, beside the stage's (`facts/3`). `by` is the
  # member who accepted an escalation, for the approval at a gate `none`; nil for none.
  defp apply_event(work_item, version, stage, event, run_id \\ nil, more \\ %{}, by \\ nil) do
    facts = Map.merge(facts(work_item, version, stage), more)
    delete_first_attempt_skips(work_item, stage, event, facts)
    outcome = step(work_item, stage, event, facts)
    apply_outcome(work_item, version, stage, outcome, run_id, by)
  end

  # `mode` `:session`, for a step on a session of a shared run (`next_session/2`): a
  # workflow of the stage runs as the run's next session, `{:session, spec}` in place of a
  # run queued. The next stage's run is queued as for any mode.
  defp apply_outcome(work_item, version, stage, outcome, run_id, by, mode \\ :queue) do
    %{state: state, position: position, actions: actions} = outcome
    work_item = place!(work_item, stage, state, position)

    Enum.reduce(actions, {work_item, nil}, fn
      {:queue, spec}, {work_item, _run} when mode == :session ->
        {work_item, {:session, spec}}

      {:queue, spec}, {work_item, _run} ->
        {:ok, run} = queue!(work_item, version, stage, spec)
        {work_item, run}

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
        returned!(run_id, stage_id, version, stage, position)
        :ok = runner_move!(work_item, version, stage["id"], stage_id)
        enter_locked(work_item, version, Processes.stage(version, stage_id))

      :advance, {work_item, _run} ->
        advance(work_item, version, stage)
    end)
  end

  # A gate `none` records the approval of the stage's newest outputs that a workflow of the
  # stage wrote (`newest_outputs/2`): with no member, `automatic`, when the stage passed its
  # gate; with the member `by` who accepted the escalation that ended the stage. The accept
  # approves the newest such versions that exist, as the stage's checks did not run. A
  # version with a `decision` is left out: only a person's approval at a gate lists it. The
  # versions of a type delivered after the gate are sent
  # (`Apiary.Artifacts.Delivery.approved/2`); a file of one that cannot be read raises
  # `Apiary.Stages.DeliveryUnreadable`, and the caller's transaction rolls back. So does a
  # questions file that cannot be read, with `Apiary.Stages.QuestionsUnreadable`
  # (`links_read!/1`): its change records say which versions have a `decision`.
  defp approve_none!(work_item, version, stage, by) do
    versions =
      for v <- newest_outputs(stage, work_item |> Artifacts.list() |> links_read!()),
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
  # person's Request changes has no run, and counts none.
  defp returned!(nil, _stage_id, _version, _stage, _position), do: :ok

  defp returned!(run_id, stage_id, version, stage, position) do
    run = Repo.get!(DispatchRun, run_id)

    run
    |> Ecto.Changeset.change(
      returned_to: stage_id,
      returned_entry: entry_in_run(run, version, stage, position),
      returned_at: DateTime.utc_now()
    )
    |> Repo.update!()

    :ok
  end

  # The sequence position of `position`, a place in `stage` of `version`, in the version
  # `run` ran under, as `returns/3` reads it.
  defp entry_in_run(%DispatchRun{process_version_id: id}, version, stage, position) do
    at = {position.entry, position.loop_entry}

    with %{id: other} = ran <- recorded_version(id, version),
         true <- other != version.id,
         %{} = ran_stage <- Processes.stage(ran, stage["id"]),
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
      stages = for id <- stage_ids, stage = Processes.stage(version, id), stage != nil, do: stage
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
  order, each `%{id, name, description}` as the process declares it (`description` nil for
  none). A track that skips a stage the work item already entered in its current take in is
  left out (`track_offers/2`). `[]` where the gate offers none, the process declares no
  tracks, or the work item is in no stage.
  """
  @spec offered_tracks(WorkItem.t()) :: [
          %{id: String.t(), name: String.t(), description: String.t() | nil}
        ]
  def offered_tracks(%WorkItem{} = work_item) do
    case placed(work_item) do
      {:ok, version, stage} -> track_offers(work_item, version, stage).offered
      :not_placed -> []
    end
  end

  @doc """
  switch_tracks/1 is the tracks that an escalation of `work_item` offers a switch to, each
  `%{id, name, description, gate, first, later}`: the other tracks of the gate that recorded
  the track the work item is on (`track/1`), where that gate offers tracks, the work item is
  not on its first track, and the gate is before the work item's stage, less each track that
  skips a stage the work item already entered in its take in. `gate` is the name
  of that gate's stage, `first` the name of the stage a switch to the track starts and
  `later` the names of the stages after it that run on the track (`nil` and `[]` where none
  runs). `[]` otherwise, and where the work item is in no stage. A work item offered a switch
  is offered no accept (`resolve_escalation/5`).
  """
  @spec switch_tracks(WorkItem.t()) :: [
          %{
            id: String.t(),
            name: String.t(),
            description: String.t() | nil,
            gate: String.t(),
            first: String.t() | nil,
            later: [String.t()]
          }
        ]
  def switch_tracks(%WorkItem{} = work_item) do
    with {:ok, version, stage} <- placed(work_item),
         {gate, others} <- switch_offers(work_item, version, stage) do
      artifacts = Artifacts.list(work_item)

      for track <- others do
        {first, later} = switch_plan(work_item, version, gate, track.id, artifacts)
        Map.merge(track, %{gate: gate["name"], first: first, later: later})
      end
    else
      _none -> []
    end
  end

  # The names of the stage a switch to `track` starts and of the stages after it that run
  # on `track`: from the stage after `gate`, the stages whose condition holds on the track
  # and that have a workflow to run there. `{nil, []}` where none does.
  defp switch_plan(work_item, version, gate, track, artifacts) do
    stages = version.document["stages"]
    at = Enum.find_index(stages, &(&1["id"] == gate["id"]))
    approvals = approvals_by_version(work_item)

    running =
      for stage <- Enum.drop(stages, at + 1),
          counted = counted(work_item, version, stage, artifacts, approvals),
          is_nil(Runner.unmet(stage, %{track: track, counted: counted})),
          Runner.workflows(stage, counted, track) != [],
          do: stage["name"]

    case running do
      [first | later] -> {first, later}
      [] -> {nil, []}
    end
  end

  @doc false
  # offered_tracks/2 is `offered_tracks/1` for a caller that has read the work item's
  # process version (`Apiary.Processes.version_for/1`): it reads no version.
  @spec offered_tracks(WorkItem.t(), Processes.Version.t()) :: [
          %{id: String.t(), name: String.t(), description: String.t() | nil}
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
          offered: [%{id: String.t(), name: String.t(), description: String.t() | nil}],
          skipped: [%{id: String.t(), name: String.t(), stage: String.t()}]
        }
  def track_offers(%WorkItem{stage_id: stage_id} = work_item, version)
      when is_binary(stage_id) do
    case Processes.stage(version, stage_id) do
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
      (version.document["stages"] || [])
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
      %{id: id, name: track["name"], description: track["description"]}
    end
  end

  @doc """
  proposed_track/1 is the track that the runs of `work_item`'s stage proposed since the work
  item last entered the stage (`work_items.stage_entered_at`; all the runs of the take in for
  a work item with none): the `track.id` of the newest `verdict` named `main` with a track
  that any of those runs pushed from a workflow that judges in that run's harness. A
  verdict that a workflow with `judges: false` pushed proposes no track. nil where the
  stage has no such run, no run pushed such a verdict with a track, or the artifact store
  cannot be read. The track is not checked against the gate: `chosen_track/3` does that,
  and refuses the approval where the store cannot be read.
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

  @doc false
  # full_suite_versions/2 is the verdict versions that belong to the build report version
  # `number` among `artifacts` (the work item's artifacts, `Apiary.Artifacts.list/1`), newest
  # first: the versions of the artifact `verdict`, name `main`, that the run which wrote the
  # report wrote, that are no withdrawal and that no cancelled run wrote
  # (`Artifacts.cancelled?/1`). [] where the report has no run, or that run pushed no
  # verdict. A verdict of another run or another stage is never the result of the work the
  # report is about.
  @spec full_suite_versions([Artifacts.Artifact.t()], pos_integer) :: [map]
  def full_suite_versions(artifacts, number) do
    with %{run_id: run_id} when is_binary(run_id) <- report_version(artifacts, number) do
      artifacts
      |> Stream.filter(&(&1.type == "verdict" and &1.name == "main"))
      |> Stream.flat_map(& &1.versions)
      |> Enum.filter(
        &(&1.run_id == run_id and not Map.get(&1, :withdrawn, false) and
            not Artifacts.cancelled?(&1))
      )
    else
      _none -> []
    end
  end

  defp report_version(artifacts, number) do
    artifacts
    |> Stream.filter(&(&1.type == "build-report" and &1.name == "main"))
    |> Stream.flat_map(& &1.versions)
    |> Enum.find(&(&1.number == number and not Artifacts.cancelled?(&1)))
  end

  @doc false
  # full_suite_read/1 is the full test suite result in the file of the verdict version
  # `version` (one of `full_suite_versions/2`): `{:ok, result}` with `%{state:, passed:,
  # failed:, skipped:, minutes:, reason:}`; `:none` for a file that has no result (no
  # version, no `full_suite`, or a result that is not whole); `{:error, :store_unavailable}`
  # where the store cannot read the file. `state` is `:passed`, `:failed` or `:not_run`.
  # `:passed` and `:failed` have `minutes`, a number, and the three counts, whole numbers
  # (12.0 is 12), or nil for all three where the file has none; `reason` is nil. `:not_run`
  # has `reason` and nil for the others: the reason with white space trimmed and one final
  # full stop dropped, which is a line of text, so a reason of no text is no result. The
  # version's file does not change, so `{:ok, _}` and `:none` may be kept by the version's
  # public id; the error may not.
  @spec full_suite_read(map | nil) ::
          {:ok,
           %{
             state: :passed | :failed | :not_run,
             passed: non_neg_integer | nil,
             failed: non_neg_integer | nil,
             skipped: non_neg_integer | nil,
             minutes: number | nil,
             reason: String.t() | nil
           }}
          | :none
          | {:error, :store_unavailable}
  def full_suite_read(nil), do: :none

  def full_suite_read(version) do
    case Artifacts.stored_json(version) do
      {:ok, %{"full_suite" => %{} = suite}} ->
        case suite_result(suite) do
          nil -> :none
          result -> {:ok, result}
        end

      {:ok, _no_suite} ->
        :none

      {:error, :store_unavailable} = unavailable ->
        unavailable
    end
  end

  @doc false
  # full_suite/3 is the result of the full test suite of the build report version `number`
  # among `artifacts`: the result in the newest of the report's verdicts
  # (`full_suite_versions/2`) that has one, so a later verdict of the run with no result does
  # not hide an earlier one. Returns `{result, reads}`, `result` as in `{:ok, result}` of
  # `full_suite_read/1` or nil for none. `reads` is the reads of verdict files kept by the
  # version's public id, `%{id => {:ok, result} | :none}`: a version in it is not read again,
  # and a file the store cannot read is not kept, so it is read again at the next call; it
  # ends the search with no result.
  @spec full_suite([Artifacts.Artifact.t()], pos_integer, map) :: {map | nil, map}
  def full_suite(artifacts, number, reads \\ %{}) do
    artifacts
    |> full_suite_versions(number)
    |> Enum.reduce_while({nil, reads}, fn version, {nil, reads} ->
      read = Map.get_lazy(reads, version.public_id, fn -> full_suite_read(version) end)

      case read do
        {:ok, result} -> {:halt, {result, Map.put(reads, version.public_id, read)}}
        :none -> {:cont, {nil, Map.put(reads, version.public_id, read)}}
        {:error, :store_unavailable} -> {:halt, {nil, reads}}
      end
    end)
  end

  defp suite_result(%{"state" => state} = suite) when state in ~w(passed failed) do
    keys = ~w(passed failed skipped)
    minutes = suite["minutes"]

    # The three counts come together or not at all; a count that is there is a whole number.
    counts =
      case Enum.filter(keys, &Map.has_key?(suite, &1)) do
        [] ->
          {:ok, [nil, nil, nil]}

        ^keys ->
          if Enum.all?(keys, &(suite_count(suite[&1]) != nil)),
            do: {:ok, Enum.map(keys, &suite_count(suite[&1]))}

        _some ->
          nil
      end

    with {:ok, [passed, failed, skipped]} <- counts,
         true <- is_number(minutes) and not Map.has_key?(suite, "reason") do
      %{
        state: String.to_existing_atom(state),
        passed: passed,
        failed: failed,
        skipped: skipped,
        minutes: minutes,
        reason: nil
      }
    else
      _not_whole -> nil
    end
  end

  defp suite_result(%{"state" => "not_run", "reason" => reason}) when is_binary(reason) do
    case reason |> String.trim() |> String.replace_suffix(".", "") do
      "" ->
        nil

      reason ->
        %{state: :not_run, passed: nil, failed: nil, skipped: nil, minutes: nil, reason: reason}
    end
  end

  defp suite_result(_suite), do: nil

  # A count the file has as 12.0 is the whole number 12.
  defp suite_count(count) when is_integer(count) and count >= 0, do: count

  defp suite_count(count) when is_float(count) and count >= 0 and count == trunc(count),
    do: trunc(count)

  defp suite_count(_count), do: nil

  # `{:ok, %{id:, reason:}}` or `{:ok, nil}` for the track proposed; `{:error,
  # :store_unavailable}` where a verdict's file cannot be read from the store. A verdict
  # version whose workflow (`artifact_versions.workflow`) does not judge in its run's
  # harness (`judges?/2`) proposes none: no person checks such a run's verdict. Nor does a
  # version of a run that stopped after it (`run_stop/2`), or that a member cancelled
  # while it runs, or of a shared run whose newest reported session failed or was
  # cancelled, as its verdict does not count.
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
    states = reported_states(Enum.map(runs, &elem(&1, 0)))

    # Each id of the stage's runs that did not stop, with the workflows that do not judge
    # in its harness. A version's `run_id` is that of the run of the queue.
    non_judging =
      for {dispatch_run_id, names, end_cause, registered} <- runs,
          registered = Map.put(registered, :session_state, states[dispatch_run_id]),
          is_nil(run_stop(end_cause, registered)),
          into: %{},
          do: {dispatch_run_id, names}

    # The versions are newest first: the first with a track is the newest, and the rest are
    # not read.
    (artifacts || Artifacts.list(work_item))
    |> Stream.filter(&(&1.type == "verdict" and &1.name == "main"))
    |> Stream.flat_map(& &1.versions)
    |> Stream.filter(fn version ->
      case Map.fetch(non_judging, version.run_id) do
        {:ok, names} -> judges?(version.workflow, names)
        :error -> false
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
      nil -> {finish(work_item, stage), nil}
      next -> enter_locked(work_item, version, next)
    end
  end

  # The stage of the version after `stage`; nil after the last.
  defp next_stage(version, stage) do
    stages = version.document["stages"]
    index = Enum.find_index(stages, &(&1["id"] == stage["id"]))
    Enum.at(stages, index + 1)
  end

  # The last stage is done: in the same transaction the instance closes the work item,
  # which the caller holds, and `stage_state` stays `:done` (`Apiary.WorkItems.Finished`).
  # The stage's runs have ended, so the close changes no queue.
  defp finish(work_item, stage) do
    work_item = place!(work_item, stage, :done, position(work_item, stage))
    now = DateTime.utc_now()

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
  # `withdrawn_by` is the stages its moves go to (`withdrawn_by/2`). A strict read raises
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

    findings = Findings.open(work_item, stage["id"])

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
      earlier: Map.new(earlier_stages(version, stage), &{&1["id"], &1["name"]}),
      returns: returns(work_item, version, stage),
      open_blocking: for(%{severity: "blocking", number: number} <- findings, do: number),
      open_approval: for(%{severity: "needs-approval", number: number} <- findings, do: number),
      open_findings: Findings.texts(findings),
      limit_findings: Findings.texts(findings, true),
      shared_run: newest_run_shared?(work_item, stage)
    })
  end

  # Whether the newest run of `stage` in the work item's take in ran the stage's workflows
  # as sessions of one run (`shared_stage/1`): false for a stage without `shared_run:
  # true`, and for a stage with no run in the take in.
  defp newest_run_shared?(%WorkItem{id: id, take_in: take_in}, stage)
       when is_binary(id) and is_integer(take_in) do
    Processes.shared_run?(stage) and
      case Repo.one(
             from d in DispatchRun,
               where: d.work_item_id == ^id and d.take_in == ^take_in,
               where: d.stage_id == ^stage["id"],
               order_by: [desc: d.attempt, desc: d.inserted_at],
               limit: 1
           ) do
        nil -> false
        run -> shared_stage(run) != nil
      end
  end

  defp newest_run_shared?(_work_item, _stage), do: false

  # The stages of the version before `stage`, in order.
  defp earlier_stages(version, stage) do
    stages = version.document["stages"] || []
    Enum.take_while(stages, &(&1["id"] != stage["id"]))
  end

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
  # entry has its full limit again.
  defp returns(work_item, version, stage) do
    with %{entry: entry, loop_entry: loop_entry} <- position(work_item, stage),
         true <- work_item.stage_id == stage["id"],
         %{"return" => %{}, "workflow" => workflow} <- placed_entry(stage, entry, loop_entry) do
      from(d in DispatchRun,
        where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
        where: d.stage_id == ^stage["id"] and not is_nil(d.returned_entry),
        select: {d.id, d.process_version_id, d.returned_entry, d.loop_entry}
      )
      |> after_answer(answered_at(work_item, stage))
      |> Repo.all()
      |> returned_places()
      |> Enum.count(fn {version_id, at, loop_at} ->
        returned_from?(version_id, {at, loop_at}, version, stage, {entry, loop_entry}, workflow)
      end)
    else
      _other -> 0
    end
  end

  # Where each returning run returned, `{process_version_id, entry, loop_entry}`, from the
  # rows `{id, process_version_id, returned_entry, loop_entry}` of `returns/3`. The run
  # keeps the sequence position (`returned_entry`); the place in a loop's body, nil outside
  # one, is that of the session a shared run ended in (`Apiary.Stages.Session`), which is
  # the session that returned, and of the run for any other run, which ran one entry.
  defp returned_places(rows) do
    ids = for {id, _version_id, _at, _loop_at} <- rows, do: id

    ended_in =
      from(s in Session,
        where: s.dispatch_run_id in ^ids and s.sequence >= 1,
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

  # When a member last resolved an escalation of `stage` in the work item's take in, any
  # resolution; nil for none.
  defp answered_at(%WorkItem{id: id, taken_in_at: taken_in_at}, stage) do
    from(e in Escalation,
      where: e.work_item_id == ^id and e.stage_id == ^stage["id"],
      where: not is_nil(e.resolved_at),
      select: max(e.resolved_at)
    )
    |> then(&if(taken_in_at, do: from(e in &1, where: e.resolved_at >= ^taken_in_at), else: &1))
    |> Repo.one()
  end

  defp returned_from?(version_id, {at, loop_at} = place, version, stage, entry, workflow) do
    case recorded_version(version_id, version) do
      %{id: id} when id == version.id ->
        place == entry

      recorded ->
        match?(
          %{"workflow" => ^workflow},
          placed_entry(Processes.stage(recorded, stage["id"]), at, loop_at)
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

  defp place!(work_item, stage, state, position) do
    store_place!(work_item,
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
  defp wait_removed!(work_item), do: store_place!(work_item, stage_state: :waiting_inputs)

  defp store_place!(work_item, fields) do
    {1, _rows} = Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: fields)
    :ok = Apiary.Artifacts.Handover.sync(work_item.id)
    struct!(work_item, fields)
  end

  # A run's `of`: in a loop, the attempt plus the rounds left; outside a loop, the runs
  # its entry may have in one round, as many as a take in of today's Explore
  # (`@question_runs`), so a workflow may ask questions and run again with the answers.
  defp queue!(work_item, version, stage, spec) do
    rounds_left =
      case Runner.rounds(stage, spec.entry) do
        nil -> @question_runs - 1 - runs_of_entry(work_item, stage, spec)
        rounds -> rounds - spec.round
      end

    Dispatches.queue_stage(work_item.id, work_item.take_in, %{
      rounds_left: rounds_left,
      stage: %{
        process_version_id: version.id,
        stage_id: stage["id"],
        round: spec.round,
        stage_entry: spec.entry,
        loop_entry: spec.loop_entry,
        workflow: spec.workflow,
        machine_type: MachineTypes.run_key(spec.machine_type, version.document["machine"])
      }
    })
  end

  # The runs queued before for the entry of `spec`, in its round, in the take in. A run
  # that continues a paused run (`Apiary.Dispatches.requeue_for_pause/2`) is no new run.
  defp runs_of_entry(work_item, stage, spec) do
    from(d in DispatchRun,
      where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
      where: d.stage_id == ^stage["id"] and d.workflow == ^spec.workflow,
      where: d.round == ^spec.round and is_nil(d.continues_id) and not is_nil(d.stage_entry)
    )
    |> Repo.all()
    |> Enum.count(&(entry_key(stage, &1) == {spec.entry, spec.loop_entry, spec.workflow}))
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

  # A workflow entry the runner passed over, after the newest run of the take in.
  defp skip!(work_item, version, stage, spec) do
    newest =
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.take_in == ^work_item.take_in,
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
      inserted_at: DateTime.utc_now()
    }
    |> PublicId.Insert.insert!()

    :ok
  end

  ## A run's end

  # The run is the newest of the work item's take in, of its stage, while that stage runs.
  # A run with no stage is one queued before the work item was placed (the migration that
  # placed the open work items): it counts for the stage the work item is in.
  defp current_run?(work_item, run) do
    newest =
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.take_in == ^run.take_in,
          select: max(r.attempt)
      )

    work_item.state == :exploring and work_item.stage_state == :running and
      run.stage_id in [nil, work_item.stage_id] and work_item.take_in == run.take_in and
      newest == run.attempt
  end

  # What the run gave, as the runner reads it, with the facts of the run for the runner
  # (`Apiary.Stages.Runner.facts/0`); `:unsettled` while a run ended by its exit has no
  # outcome stored yet (`Apiary.Dispatches.Settle`). A run that ended by its exit has
  # `judges`, whether the workflow it ran last judges (`run_judges?/2`): its newest
  # session's for a run of a stage with `shared_run: true`.
  defp run_result(_work_item, %DispatchRun{end_cause: :run_ended, result_outcome: nil}, _ctx),
    do: :unsettled

  defp run_result(_work_item, %DispatchRun{end_cause: cause}, _context)
       when cause in @ignored_ends,
       do: :ignored

  defp run_result(work_item, %DispatchRun{} = run, context) do
    if Repo.exists?(from s in ended_before_first(), where: s.dispatch_run_id == ^run.id),
      do: :ignored,
      else: read_result(work_item, %{run | explore: explore_run?(run)}, context)
  end

  # The rows of the runs whose answer to the request before the first session was the
  # end (`next_session/2`): no session of such a run ran, so its end has no result, and
  # the stage runner ignores it as it does an end of `@ignored_ends`.
  defp ended_before_first do
    from s in Session,
      where: s.sequence == 0 and fragment("?->>'next'", s.response) == "end"
  end

  defp read_result(work_item, %DispatchRun{} = run, context) do
    case run do
      %DispatchRun{explore: true} ->
        explore_result(work_item, run, context)

      %DispatchRun{end_cause: :run_ended} ->
        judges = run_judges?(run.id, session_workflow(run))
        {:ok, reported_result(work_item, run), %{judges: judges}}

      run ->
        {:ok, {:stopped, stopped_points(run, work_item, context)}, %{}}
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
  # (`StopCause.failed_after_proposal/1`); where the run pushed none, it reads as any
  # stopped run. Beside it, the facts of the run for the runner: whether its take in has a
  # proposal or it left open questions (`explore_result?/1`), and whether it pushed
  # `passed` or `changes-requested`, so that a run with neither stops its stage. In a loop,
  # a run whose take in has a proposal, or that pushed `passed`, leaves the loop
  # (`explore_passed`).
  defp explore_result(work_item, run, context) do
    open = open_questions(work_item, run)
    verdict = ended_verdict!(run)

    result =
      cond do
        open != [] ->
          {:questions, question_texts(open), escalate_points(verdict, open)}

        match?({:verdict, :escalate, _points}, verdict) ->
          open_points(verdict, open)

        stopped?(run) ->
          case failed_proposal(run) do
            nil ->
              {:stopped, stopped_points(run, work_item, context)}

            version ->
              {:stopped, Points.run_stopped(StopCause.failed_after_proposal(version), nil)}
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

  # The open questions of the work item's newest questions that are of the run's take in
  # (`Apiary.Explore.Questions.open_in_take_in/2`), asked by a run no member cancelled
  # (`Apiary.Explore.Questions.counted_take_in_runs/2`); a newest version whose file
  # cannot be read raises, so the end is not read as one with no open question.
  defp open_questions(work_item, %DispatchRun{take_in: take_in}) do
    case Apiary.Explore.Questions.current(work_item) do
      {:ok, {_version, document}} ->
        runs = Apiary.Explore.Questions.counted_take_in_runs(work_item.id, take_in)
        Apiary.Explore.Questions.open_in_take_in(document, runs)

      {:ok, nil} ->
        []

      {:error, :store_unavailable} ->
        raise Apiary.Stages.QuestionsUnreadable
    end
  end

  # stopped?/1 is whether the run of the queue `run` stopped: it ended before its exit,
  # or its registered run failed, was lost or was cancelled; or a member cancelled it,
  # whatever its exit (`Apiary.Runs.Cancel`). `Apiary.Explore.Outcome` reads it too.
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

  defp ended_stopped?(:run_ended, %{exit_state: state})
       when state in ["failed", "lost", "cancelled"],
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
  #   * `:ignored`, it ended for a cause the stage runner ignores (`@ignored_ends`): no
  #     verdict of it counts, but a page shows its escalate as did not pass;
  #   * `:before_exit`, it ended for any other cause but its exit: no verdict of it
  #     counts, as the stage reads it stopped, whatever it pushed (`run_result/3`);
  #   * `:stopped`, it ended by its exit and stopped (`ended_stopped?/2`), or it is a
  #     shared run whose newest reported session failed or was cancelled: only its
  #     escalate counts (`counted_verdict/2`). The step on that session's report ends the
  #     run, so the run reads as stopped from that step on, before its exit and after it;
  #   * nil, it did not stop, or has not ended: each verdict counts.
  defp run_stop(end_cause, registered) do
    cond do
      Run.cancel_requested?(registered) -> :cancelled
      end_cause in @ignored_ends -> :ignored
      end_cause not in [nil, :run_ended] -> :before_exit
      ended_stopped?(end_cause, registered) -> :stopped
      session_stopped?(registered) -> :stopped
      true -> nil
    end
  end

  defp session_stopped?(%{session_state: state}), do: state in ["failed", "cancelled"]
  defp session_stopped?(_registered), do: false

  # The state of the newest of `sessions`, a shared run's sessions in order, that a report
  # ended: "succeeded", "failed" or "cancelled"; nil for none.
  defp reported_state(sessions), do: sessions |> Enum.reverse() |> Enum.find_value(& &1.state)

  # reported_states/1 is `reported_state/1` of each run of the queue of `ids`, by its id,
  # in one read; a run with no session that a report ended has no entry.
  defp reported_states([]), do: %{}

  defp reported_states(ids) do
    Repo.all(
      from s in Session,
        where: s.dispatch_run_id in ^ids and not is_nil(s.state),
        distinct: s.dispatch_run_id,
        order_by: [desc: s.sequence],
        select: {s.dispatch_run_id, s.state}
    )
    |> Map.new()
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
    state = chunk |> Enum.map(fn {_run, session, _registered} -> session end) |> reported_state()
    is_nil(run_stop(run.end_cause, Map.put(registered, :session_state, state)))
  end

  # The sessions of shared runs, `{run, session, registered}` by run and sequence, as
  # `{run, session}` by run, without the runs whose sessions do not count
  # (`sessions_count?/1`).
  defp counted_session_chunks(sessions) do
    sessions
    |> Enum.chunk_by(fn {run, _session, _registered} -> run.id end)
    |> Enum.filter(&sessions_count?/1)
    |> Enum.map(fn chunk ->
      Enum.map(chunk, fn {run, session, _registered} -> {run, session} end)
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

  # A run of a workflow other than Explore: the open questions of the run's take in
  # (`open_questions/2`), with the points of its verdict `escalate` where it pushed one,
  # else the newest verdict named `main` that the run pushed (`ended_verdict!/1`) where it
  # counts (`counted_verdict/2`); else stopped when its registered run failed, was lost or
  # was cancelled, or a member cancelled it (`stopped?/1`), with its cause. A run that
  # pushed a verdict that does not count has the point of a run with no verdict where its
  # cause would be that it ended without a result (`pushed_points/2`).
  defp reported_result(work_item, run) do
    open = open_questions(work_item, run)
    pushed = ended_verdict!(run)
    verdict = counted_verdict(pushed, run)

    cond do
      open != [] ->
        {:questions, question_texts(open), escalate_points(verdict, open)}

      verdict ->
        open_points(verdict, open)

      pushed ->
        {:stopped, pushed_points(run, work_item)}

      stopped?(run) ->
        {:stopped, stopped_points(run, work_item, %{})}

      true ->
        {:verdict, nil, nil}
    end
  end

  # The point of a run that pushed a verdict that does not count: its stop cause where it
  # stopped with one, else "The run stopped before its verdict." (`Points.no_verdict/0`).
  defp pushed_points(run, work_item) do
    no_result = {StopCause.no_result(), nil}

    with true <- stopped?(run),
         parts when parts != no_result <- StopCause.parts(run, work_item, %{}) do
      Points.stopped(parts)
    else
      _no_cause -> Points.no_verdict()
    end
  end

  # counted_verdict/2 is `verdict`, a verdict that a run pushed, where it counts for the
  # stage's next step: `escalate` from any run that ended by its exit and any session, as
  # Explore reads it (`explore_result/3`); any other verdict only from a run that did not
  # stop, as Explore counts a proposal (`Apiary.Explore.Outcome`). A run that ended other
  # than by its exit has no verdict that counts (`reported_verdict/1`), and its stage
  # reads it stopped (`run_result/3`). `stop` is the run of the queue (`stopped?/1`), or
  # the state of a session of a shared run (`session_result/4`), which stopped when it is
  # `failed` or `cancelled`. nil for a verdict that does not count, for none, and for a
  # verdict whose file the store cannot read.
  defp counted_verdict({:verdict, :escalate, _points} = verdict, _stop), do: verdict

  defp counted_verdict({:verdict, _verdict, _points} = verdict, stop),
    do: if(stopped_at?(stop), do: nil, else: verdict)

  defp counted_verdict(_none, _stop), do: nil

  defp stopped_at?(%DispatchRun{} = run), do: stopped?(run)
  defp stopped_at?(state), do: state in ["failed", "cancelled"]

  # counted_verdict_version/1 is the newest version of the work item's `verdict` named
  # `main` that counts, with its files, as the run API serves it to a run: a person's
  # version, or a run's where no member cancelled the run (`reported_verdict/1`), the run
  # did not end other than by its exit (`run_stop/2`), and, but for `escalate`
  # (`counted_verdict/2`), the run did not stop: it did not end stopped
  # (`ended_stopped?/2`), and, for a shared run, its newest reported session did not fail
  # and was not cancelled. A run that has not ended has not stopped, so its later
  # sessions read its verdict. nil for none.
  @doc false
  @spec counted_verdict_version(WorkItem.t()) :: Apiary.Artifacts.Version.t() | nil
  def counted_verdict_version(%WorkItem{id: id} = work_item) do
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

    states = reported_states(Enum.map(runs, &elem(&1, 0)))

    # How each of the work item's runs of the queue stopped, by its id, which a version's
    # `run_id` is.
    stops =
      Map.new(runs, fn {dispatch_run_id, end_cause, registered} ->
        registered = Map.put(registered, :session_state, states[dispatch_run_id])
        {dispatch_run_id, run_stop(end_cause, registered)}
      end)

    work_item
    |> Artifacts.versions("verdict", "main")
    |> Enum.find(&verdict_counts?(&1, Map.fetch(stops, &1.run_id)))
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
  # pushed, where `run` ended by its exit, as the stage runner reads it:
  # `{:verdict, verdict, points}`, with a nil verdict for a value other than `passed`,
  # `changes-requested` or `escalate`, or for a file that is not a JSON object;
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

  defp newest_verdict(run) do
    case Artifacts.newest_of_run(run, "verdict", "main") do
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
          select: max(s.verdict_number)
      )

    if is_integer(seen) and not Cancel.dispatch_run_cancelled?(run),
      do: run |> session_verdict(seen) |> elem(0),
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
    do: for(%{} = point <- points, do: Map.take(point, ~w(text action question fix)))

  defp points(_none), do: nil

  defp verdict("passed"), do: :passed
  defp verdict("changes-requested"), do: :changes_requested
  defp verdict("escalate"), do: :escalate
  defp verdict(_none), do: nil

  # The point of why `run` stopped, with its fix where it has one
  # (`Apiary.Stages.StopCause.parts/3`, `Apiary.Stages.Points.stopped/1`).
  defp stopped_points(run, work_item, context),
    do: run |> StopCause.parts(work_item, context) |> Points.stopped()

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
  # has no more is held for a move alone, `act` `:move`.
  defp hold(scope, %WorkItem{id: id}, opts, act \\ :act) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} = found <- in_workspace(workspace, id),
         :ok <- Access.authorize(scope, @action, found),
         work_item = lock!(found.id),
         :ok <- Access.authorize(scope, @action, work_item),
         :ok <- expected(work_item, opts),
         :ok <- live(work_item),
         {found, version, stage} when found == :ok or act == :move <- place(work_item) do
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
    Repo.one(
      from w in WorkItem,
        where:
          w.id == ^id and w.organisation_id == ^organisation_id and
            w.workspace_id == ^workspace_id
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

  # Whether `approve_none!/4` wrote `approval`: an automatic one, or one at a stage whose
  # gate was `none` in the process version the approval was recorded under.
  defp gate_none_approval?(%GateDecision{automatic: true}), do: true

  defp gate_none_approval?(%GateDecision{} = approval) do
    case Repo.get(Processes.Version, approval.process_version_id) do
      nil ->
        false

      version ->
        get_in(Processes.stage(version, approval.stage_id) || %{}, ["gate", "kind"]) == "none"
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

  # `track` is the track an approval or a move forward records, nil for the other kinds.
  # `to_stage_id` is the stage a move goes to, nil for the other kinds. `criteria` is the
  # checked ids of the acceptance criteria a note changes (`note_criteria/5`), [] for none.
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
      user_id: scope.user.id,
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
      inserted_at: DateTime.utc_now()
    }
    |> PublicId.Insert.insert()
  end

  # The ids of the acceptance criteria that a person's note changes, `criteria` in
  # `opts`, checked and put in the order of the criteria (`NoteCriteria.checked/2`): an
  # id that is not one of the live criteria of the work item's newest acceptance criteria
  # is `{:error, {:invalid, :criteria}}`. With no note there is none to change, so the
  # record keeps no criteria. The note goes to the run of the stage `reader_id` of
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
  # escalated stage where the return of the entry at the work item's position names it
  # (`return_to/3`), which starts that stage again at its first entry. Any other stage is
  # `:not_earlier`.
  defp back_target(work_item, version, stage, escalation, stage_id) do
    if stage_id == stage["id"] and return_to(escalation, work_item, stage) == stage_id,
      do: {:ok, stage},
      else: earlier(version, stage, stage_id)
  end

  defp earlier(version, stage, stage_id) do
    ids = Enum.map(version.document["stages"], & &1["id"])
    here = Enum.find_index(ids, &(&1 == stage["id"]))
    there = Enum.find_index(ids, &(&1 == stage_id))

    if is_integer(there) and there < here,
      do: {:ok, Processes.stage(version, stage_id)},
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

  # accepted_findings/2 is each escalation of the work item at a stage of `stage_ids` that
  # it reached at the round limit and that a member accepted as it is in the current take in
  # (`resolved_at` at or after the work item's `taken_in_at`), oldest first:
  # `%{stage_id:, by:, at:, findings:}`, `by` the member's account id, `at` when the member
  # accepted it, and `findings` the `text` of each point of the verdict that the
  # escalation's run pushed last before the escalation, in the verdict's order, where that
  # verdict is `changes-requested`, a `go_back` point included, as the round limit's point
  # counts it (`Apiary.Stages.Runner`). A shared run pushes a verdict each round, so the
  # newest before the escalation is the one that reached the limit. `findings` is empty
  # where that verdict is missing, cannot be read, or is another verdict: a round limit
  # reached by failed checks after a `passed` verdict has no findings to accept.
  @doc false
  @spec accepted_findings(WorkItem.t(), [String.t()]) :: [
          %{
            stage_id: String.t(),
            by: Ecto.UUID.t() | nil,
            at: DateTime.t(),
            findings: [String.t()]
          }
        ]
  def accepted_findings(%WorkItem{id: id, taken_in_at: since}, stage_ids)
      when is_list(stage_ids) do
    query =
      from e in Escalation,
        where:
          e.work_item_id == ^id and e.stage_id in ^stage_ids and e.cause == :round_limit and
            e.resolution == :accept and not is_nil(e.resolved_at),
        order_by: [asc: e.resolved_at]

    accepts =
      if since,
        do: Repo.all(from e in query, where: e.resolved_at >= ^since),
        else: Repo.all(query)

    for escalation <- accepts do
      %{
        stage_id: escalation.stage_id,
        by: escalation.resolved_by_id,
        at: escalation.resolved_at,
        findings: findings(escalation)
      }
    end
  end

  defp findings(%Escalation{run_id: nil}), do: []

  defp findings(%Escalation{run_id: run_id, inserted_at: at}) do
    verdict =
      Repo.one(
        from v in Apiary.Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: v.run_id == ^run_id and a.type == "verdict" and v.inserted_at <= ^at,
          order_by: [desc: v.inserted_at, desc: v.number],
          limit: 1,
          preload: [files: ^from(f in Apiary.Artifacts.ArtifactFile, order_by: f.filename)]
      )

    case verdict && Artifacts.stored_json(verdict) do
      {:ok, %{"verdict" => "changes-requested", "points" => points}} when is_list(points) ->
        for %{"text" => text} <- points, is_binary(text), do: text

      _none ->
        []
    end
  end

  defp open_escalation(work_item) do
    Repo.one(
      from e in Escalation, where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
    )
  end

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

  defp escalation_map(nil, _work_item, _stage, _outputs, _artifacts), do: nil

  defp escalation_map(%Escalation{} = escalation, work_item, stage, outputs, artifacts) do
    run = escalation.run_id && Repo.get(DispatchRun, escalation.run_id)
    # A run whose record keeps no answer reads whether it is a run of Explore as
    # `explore_run?/1` does, with nothing written.
    run = run && %{run | explore: explore_run?(run)}
    stopped = run_stopped?(run, artifacts)

    %{
      cause: escalation.cause,
      points: shown_points(escalation, run, stopped, work_item, stage, outputs),
      no_verdict: escalation.cause == :run_stopped and is_struct(run) and not stopped,
      paused: escalation.cause == :run_stopped and StopCause.paused?(run),
      round: escalation.round,
      run: run && %{id: run.id, attempt: run.attempt, workflow: run.workflow},
      build_run: build_run(run, escalation),
      set_up_step: StopCause.set_up_step(run),
      return_to: return_to(escalation, work_item, stage),
      inserted_at: escalation.inserted_at
    }
  end

  # The stage that the return key at the work item's entry, outside a loop or in a loop's
  # body, is set to (choice 10), for an
  # escalation at the return limit, so Move back offers that stage first; nil otherwise.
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
  # (`run_stopped?/2`), with no claim context (`stopped_run_points/2`); else no verdict,
  # also with no run. A run's `escalate` with no points shows none.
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
    Points.round_limit(round, rounds) ++ Points.check_failed(checks)
  end

  defp shown_points(
         %Escalation{cause: :check_failed},
         _run,
         _stopped,
         _work_item,
         _stage,
         outputs
       ),
       do: Points.check_failed(missing(outputs))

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
  # a verdict named `main` ended with that verdict (`reported_result/2`), so its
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
        Enum.any?(artifact.versions, &(&1.run_id == id))
    end)
  end

  # The point of why `run` stopped, as its end wrote it: for a run of Explore that pushed a
  # proposal before its registered run failed, the proposal's version
  # (`explore_result/3`); else its stop cause, without the claim's gateway and keys, which
  # the run does not keep (`stopped_points/3`).
  defp stopped_run_points(%DispatchRun{explore: true} = run, work_item) do
    case failed_proposal(run) do
      nil -> stopped_points(run, work_item, %{})
      version -> Points.run_stopped(StopCause.failed_after_proposal(version), nil)
    end
  end

  defp stopped_run_points(run, work_item), do: stopped_points(run, work_item, %{})

  # For a run that stopped because its environment's build failed, the public id of the
  # run whose end ended it, whose page has the build's log (`StopCause.build_run/2`); nil
  # otherwise.
  defp build_run(%DispatchRun{end_cause: :build_failed} = run, %Escalation{work_item_id: id}) do
    case StopCause.build_run(run, Repo.get!(WorkItem, id)) do
      %{public_id: public_id} -> public_id
      nil -> nil
    end
  end

  defp build_run(_run, _escalation), do: nil

  ## Outputs, inputs and approvals

  # The newest version of each name of each output type made in the stage by a session of
  # a workflow of the stage, in the stage's order of types and `Artifacts.name_order/1`
  # within a type: what an approval at a gate `none` covers, so each scenario's film keeps
  # its version beside the others. A version's `workflow` is that of the session that
  # pushed it; the stage's workflows are those of its sequence (`Processes.workflows/1`),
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
  # (`artifact_change/2`); else `start`. A withdrawal and a version by a run a member
  # cancelled are never taken.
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

  # Whether an approval of `approvals_by_version/1` is a person's: neither automatic nor at
  # a gate `none`, also where a member accepted the escalation that ended such a stage
  # (`approve_none!/4`).
  defp person_approval?(approval), do: not approval.automatic and not approval.gate_none

  # The versions an approval of `stage` records, in the order the gate shows them: the
  # versions its gate shows (`gate_versions/3`), then, with `changes?`, each version a
  # person's change made that no approval lists yet (`changed_versions/2`), as a person's
  # approval is the one that lists such a version. An approval is made only at the work
  # item's stage, so only there are the changes the gate's. Of two versions of one
  # artifact, such as a run's version at the gate and a change after it, the
  # higher-numbered one is taken, in the place of the first.
  defp recorded_versions(stage, artifacts, approvals, changes?) do
    changed = if changes?, do: changed_versions(artifacts, listed(approvals)), else: []
    versions = gate_versions(stage, artifacts, approvals) ++ changed

    highest =
      versions
      |> Enum.group_by(& &1.artifact_id)
      |> Map.new(fn {id, of_artifact} -> {id, Enum.max_by(of_artifact, & &1.number)} end)

    versions |> Enum.uniq_by(& &1.artifact_id) |> Enum.map(&highest[&1.artifact_id])
  end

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
    case Processes.stage(version, stage_id) do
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

  # The newest approval of the stage `stage_id` that counts (`Apiary.Stages.Withdrawals`)
  # and that a person gave at the gate: not automatic, and at a gate that was not `none` in
  # the process version it was recorded under, as `approvals_by_version/1` reads it; nil
  # for none.
  defp last_person_approval(%WorkItem{take_in: nil}, _stage_id), do: nil

  defp last_person_approval(work_item, stage_id) do
    from(d in GateDecision,
      as: :decision,
      join: v in Processes.Version,
      on: v.id == d.process_version_id,
      where:
        d.work_item_id == ^work_item.id and d.stage_id == ^stage_id and d.kind == :approve and
          not d.automatic and
          not fragment(
            """
            COALESCE((SELECT s -> 'gate' ->> 'kind' = 'none'
                      FROM jsonb_array_elements(? -> 'stages') AS s
                      WHERE s ->> 'id' = ? LIMIT 1), false)
            """,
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

  # A version a run a member cancelled wrote is never taken (`Artifacts.cancelled?/1`),
  # and neither is a withdrawal or a version of a withdrawn name (`Artifacts.withdrawn?/1`).
  defp newest_made_in(artifacts, type, stage_id, keep \\ fn _version -> true end) do
    artifacts
    |> Enum.filter(&(&1.type == type and not Artifacts.withdrawn?(&1)))
    |> Enum.flat_map(& &1.versions)
    |> Enum.filter(
      &(&1.stage_id == stage_id and not &1.withdrawn and not Artifacts.cancelled?(&1) and
          keep.(&1))
    )
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.number}, fn -> nil end)
  end

  # An output with a condition is required only while its condition does not hold it back
  # (`Runner.required?/2`), with `facts` as `condition_facts/6` reads them, read here for
  # nil. Each output's `version` is the one the gate shows (`gate_versions/3`).
  # `approvals` is `approvals_by_version/1`, read here for nil.
  defp outputs(work_item, version, stage, artifacts, facts \\ nil, approvals \\ nil) do
    approvals = approvals || approvals_by_version(work_item)
    facts = facts || condition_facts(work_item, version, stage, artifacts, true, approvals)

    for output <- Map.get(stage, "outputs", []) do
      type = output["type"]
      version = gate_version(artifacts, type, stage["id"], approvals)

      check =
        cond do
          reported?(output) -> :not_checked
          Artifacts.exists?(work_item, stage["id"], type) -> :passed
          true -> :missing
        end

      %{
        type: type,
        required: Runner.required?(output, facts),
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

  # missing_outputs/1 is the required output types of the work item's stage whose Exists
  # check fails, in the stage's order; [] for a work item the runner has not placed.
  @doc false
  @spec missing_outputs(WorkItem.t()) :: [String.t()]
  def missing_outputs(%WorkItem{} = work_item) do
    work_item = Repo.get!(WorkItem, work_item.id)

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

  # accept_entry/5 is the name of the entry of the stage that an accept of the open
  # escalation `escalation` starts, else its workflow (`Runner.entry_name/2`), where the
  # accept does not take the stage to its gate (`Runner.accept_to_gate?/3`); else nil.
  # The entry is the one whose run the runner's step queues in the stage, after loops and
  # `when`/`unless` conditions, or whose workflow the stage then waits for
  # (`started_entry/2`). `read` is what `status/2` has read (`facts/4`): the gate test
  # reads only the condition facts, and the other facts are read only where the accept
  # does not go to the gate. It is in the version the work item is in
  # (`Processes.version_for/1`); the escalation card's accept button reads the name of the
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
  # stage to its gate; and `run`, the run it queues, with the name of the stage it runs
  # in, as `starts_in/4` finds it, from the same step; and `approves`, whether that step
  # approves the stage, which closes the escalation's note (`escalation_criteria/7`); and
  # `version`, the id of the version whose escalation it read, nil where it read none:
  # the work item is not in a stage of that version, the checks before the runner's step
  # refuse the accept (`escalation_checks/4`), or its questions cannot be read. The
  # spend dialog reads them, so its title, its button, its line and its boxes come from
  # one step, and the card's accept button reads `entry`.
  @doc false
  @spec accept_starts(WorkItem.t()) :: %{
          entry: String.t() | nil,
          run: {:run, String.t(), String.t()} | :none,
          approves: boolean,
          version: Ecto.UUID.t() | nil
        }
  def accept_starts(%WorkItem{id: id} = work_item) do
    by_member(fn ->
      with %WorkItem{state: :exploring} = work_item <- Repo.get(WorkItem, id),
           {:ok, version, stage} <- placed(work_item),
           {:ok, %Escalation{cause: cause}} <-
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
            run: queued(work_item, version, stage, outcome.actions),
            approves: :approve in outcome.actions,
            version: version.id
          }
        else
          %{entry: nil, run: :none, approves: false, version: version.id}
        end
      else
        _other ->
          %{entry: nil, run: starts_in(work_item, :accept), approves: false, version: nil}
      end
    end)
  rescue
    # The accept itself is refused, with the store's error, when the person confirms it.
    Apiary.Stages.QuestionsUnreadable -> %{entry: nil, run: :none, approves: false, version: nil}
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
      stage_id -> Processes.stage(version, stage_id)["name"]
    end
  end

  # The id of the stage that Request changes at `stage`'s gate returns the work item to,
  # as `request_changes/5` steps it (`Runner.step/4`, whose first case is
  # `Runner.gate_return/2`): the stage of the first entry with a return key to an earlier
  # stage, which is all that read needs of the facts. nil for none.
  defp gate_return_id(version, stage) do
    earlier = Map.new(earlier_stages(version, stage), &{&1["id"], &1["name"]})
    Runner.gate_return(stage, %{earlier: earlier})
  end

  # D6: a `reported` check is stored and not checked in this version.
  defp reported?(%{"check" => %{"reported" => _outcome}}), do: true
  defp reported?(_output), do: false

  # `required` is false for an input whose condition holds it back (`Runner.unmet/2`): the
  # stage does not wait for it. `facts` are those of `condition_facts/6`. `approvals` is
  # `approvals_by_version/1`, and `moves` the moves of a read (`moves_of/2`), as
  # `read_version/7` takes them.
  defp inputs(work_item, version, stage, artifacts, facts, approvals, moves \\ []) do
    chosen =
      for input <- Map.get(stage, "inputs", []),
          do:
            {input,
             read_version(work_item, version, stage, artifacts, input["type"], approvals, moves)}

    times = decision_times(work_item, for({_input, v} <- chosen, v != nil, do: v))

    for {input, version} <- chosen do
      %{
        type: input["type"],
        required: Runner.input_required?(input, facts),
        version: version && version_map(version, approvals, times)
      }
    end
  end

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
  # (`moves_of/2`): an approval they withdraw is not read, as it is not after the act.
  defp read_version(work_item, version, stage, artifacts, type, approvals, moves) do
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
  # any stage, that no approval lists (`listed`), and
  # whose number is higher than that of every version of its artifact that an approval
  # lists. A push numbers its version under the work item's lock, as an approval reads the
  # versions it lists, so the numbers order the two where a time taken before the lock
  # would not. A version of a withdrawn name, a withdrawal and a version by a run a member
  # cancelled are never one. Nor is a version of the questions or the review comments,
  # which a person writes as an answer or a review comment (`Artifacts.member_types/0`),
  # not as a change.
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

  @doc false
  # unapproved_changes/2 is each version of `artifacts`, the work item's
  # (`Artifacts.list/1`), that is a person's change (`changes/2`, by the approvals that
  # `listed/1` reads, as for the version that later runs read), by its public id, as
  # `%{type:, name:, version:, by:, earlier:}`. `by` is the account id of the person who
  # wrote the note that asked for the version (`Apiary.Stages.Notes.writers/2`), nil for
  # none. `earlier` is the version of the same artifact, below this one, that was approved
  # before the change (`approved_before/4`), nil for none. The work item page marks each
  # such version until an approval lists it or a later version of its artifact. A gate
  # `none` lists no version with a `decision`, so the mark stays through it.
  @spec unapproved_changes(WorkItem.t(), [map]) :: %{String.t() => map}
  def unapproved_changes(%WorkItem{} = work_item, artifacts) do
    if Enum.any?(artifacts, fn a -> Enum.any?(a.versions, &is_binary(&1.decision_id)) end) do
      approvals = approvals_by_version(work_item)
      listed = listed(approvals)
      by_person = person_listed(approvals)

      # A change a run's record links is listed on the gate card by its record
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
           by: Map.get(writers, version.decision_id),
           earlier: approved_before(artifact, version, by_person, listed)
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
  # approval lists (`approved_before/4`), the text the gate card compares a run's change
  # with; nil for none.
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
  # runs_since_approval/1 is the numbers of the registered runs of the work item's take in
  # whose run of the queue was made after the last approval a person made in that take in
  # at a gate with a person, of any stage, a withdrawn one included; with no such
  # approval, every run of the take in. So a later stage's gate does not count again what
  # a person approved at an earlier gate. An approval at a gate `none` does not count:
  # not the automatic one, and not the one a member's Accept as it is writes there
  # (`approve_none!/4`), as no gate card showed that member the changes. A run a member
  # cancelled is left out. The gate card lists the changes these runs recorded
  # (`ApiaryWeb.WorkItemLive.GateChanges.note/1`).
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
                            FROM jsonb_array_elements(? -> 'stages') AS s
                            WHERE s ->> 'id' = ? LIMIT 1), false)
              """,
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
  defp counted(work_item, version, stage, artifacts, approvals, moves \\ []) do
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
  # (`feedback_facts/4`), and its `track` is read in place of `track/1`, which reads the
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
        do: Map.merge(facts, feedback_facts(work_item, stage, strict?, approving)),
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

  # feedback_facts/4 is, for the condition `{feedback: new}` (`Apiary.Stages.Runner`),
  # `feedback`: whether the work item has an open note (`open_notes/2`, with the notes of
  # the stages in `approving` closed) that is feedback
  # (`feedback?/1`), or a run of its take in returned it to the stage (`returned_to`), or a
  # member's Move back from an escalation of its take in moved it there, which counts as a
  # return of the escalated stage's run, and no run handled it; `feedback_noted`: the same
  # for feedback other than a plain answer; and `feedback_comment`: the same for a review
  # comment or a reply alone. A run of an entry with `{feedback: new}` handles each such
  # note or return older than its start, and a member's accept of an escalation of the
  # stage in the take in handles each one older than the accept (`handled_at/5`). A plain answer, given while no escalation of the work item was
  # open, is the answer a run's question waited for: any run of the stage handles it.
  defp feedback_facts(work_item, stage, strict?, approving) do
    handled = handled_at(work_item, stage, strict?, Runner.feedback_keys(stage), nil)

    unhandled =
      for note <- open_notes(work_item, approving),
          feedback?(note),
          after?(note, handled),
          do: note

    returns =
      for at <- returned_at(work_item, stage), after?(%{inserted_at: at}, handled), do: at

    spans = escalation_spans(work_item)
    {plain, others} = Enum.split_with(unhandled, &plain_answer?(&1, spans))
    noted = others != [] or returns != []

    %{
      feedback: noted or unhandled_plain(work_item, stage, strict?, plain) != [],
      feedback_noted: noted,
      feedback_comment: Enum.any?(others, &(&1.kind == :answer and &1[:comment] == true))
    }
  end

  # When each run of the work item's take in returned it to `stage`, and when each Move
  # back from an escalation of the take in moved it there.
  defp returned_at(%WorkItem{id: id, take_in: take_in}, stage) do
    returns =
      Repo.all(
        from d in DispatchRun,
          where:
            d.work_item_id == ^id and d.take_in == ^take_in and
              d.returned_to == ^stage["id"] and not is_nil(d.returned_at),
          select: d.returned_at
      )

    moved_back =
      Repo.all(
        from d in GateDecision,
          join: e in Escalation,
          on: e.id == d.escalation_id,
          where:
            d.work_item_id == ^id and d.take_in == ^take_in and d.kind == :move and
              d.to_stage_id == ^stage["id"] and e.resolution == :move_back,
          select: d.inserted_at
      )

    returns ++ moved_back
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

  # The notes that are feedback: Request changes and a move with a note; an answer, a
  # review comment or a reply (kind `answer`), the comment of Run another round among
  # them; and the note of an escalation resolved otherwise than by an accept.
  defp feedback?(%{kind: kind, note: note}) when kind in [:request_changes, :move],
    do: is_binary(note) and String.trim(note) != ""

  defp feedback?(%{kind: :answer}), do: true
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
      |> of_shared_stages(&elem(&1, 0))

    shared = MapSet.new(sessions, fn {run, _session, _registered} -> run.id end)

    ended =
      from d in DispatchRun,
        where:
          d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"] and
            d.state == :ended and d.end_cause == :run_ended and
            not is_nil(d.stage_entry)

    runs =
      for run <- Repo.all(of_workflows(ended, keys)),
          not MapSet.member?(shared, run.id),
          at?(entry_key(stage, run), keys),
          started_after?(run.queued_at, since),
          do: {run.queued_at, fn -> handled?(handled_verdict(run, strict?)) end}

    accepts =
      for at <- accepted_at(work_item, stage, keys),
          started_after?(at, since),
          do: {at, fn -> true end}

    (runs ++ handling_sessions(sessions, stage, keys, since, strict?) ++ accepts)
    |> Enum.sort_by(&elem(&1, 0), {:desc, DateTime})
    |> Enum.find_value(fn {at, handled?} -> if handled?.(), do: at end)
  end

  # When a member accepted each escalation of `stage` in the work item's take in
  # (`resolved_at` at or after `taken_in_at`); none where `keys` is nil, a read other than
  # the feedback's.
  defp accepted_at(_work_item, _stage, nil), do: []

  defp accepted_at(%WorkItem{id: id, taken_in_at: taken_in_at}, stage, _keys) do
    from(e in Escalation,
      where: e.work_item_id == ^id and e.stage_id == ^stage["id"] and e.resolution == :accept,
      where: not is_nil(e.resolved_at),
      select: e.resolved_at
    )
    |> then(&if(taken_in_at, do: from(e in &1, where: e.resolved_at >= ^taken_in_at), else: &1))
    |> Repo.all()
  end

  defp of_workflows(query, nil), do: query

  defp of_workflows(query, keys) do
    workflows = Enum.map(keys, fn {_entry, _loop_entry, workflow} -> workflow end)
    from d in query, where: d.workflow in ^workflows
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

  defp at?(_key, nil), do: true
  defp at?(key, keys), do: key in keys

  defp started_after?(_at, nil), do: true
  defp started_after?(at, since), do: DateTime.after?(at, since)

  # The sessions at a position of `keys`, after `since`, that stored a verdict: one newer
  # than the verdict the session before it saw (`verdict_number`). Each is its start and
  # a function that reads whether that verdict is `passed` or `changes-requested`, as the
  # step reads it (`session_verdict/2`), and counts: the session did not end `failed` or
  # `cancelled` (`counted_verdict/2`). The sessions are `{run, session, registered}`, by
  # run and sequence. The sessions of a run that a member cancelled, or that stopped, do
  # not count (`sessions_count?/1`).
  defp handling_sessions(sessions, stage, keys, since, strict?) do
    sessions
    |> counted_session_chunks()
    |> Enum.flat_map(fn [{run, _first} | _rest] = chunk ->
      {found, _seen} =
        Enum.reduce(chunk, {[], nil}, fn {_run, session}, {found, seen} ->
          number = session.verdict_number
          key = entry_key(stage, session)

          found =
            if not is_nil(session.response) and is_integer(number) and number != seen and
                 at?(key, keys) and started_after?(session.inserted_at, since),
               do: [
                 {session.inserted_at,
                  fn ->
                    run
                    |> session_verdict_at(number, strict?)
                    |> counted_verdict(session.state)
                    |> handled?()
                  end}
                 | found
               ],
               else: found

          {found, number || seen}
        end)

      found
    end)
  end

  defp handled?({:verdict, verdict, _points}), do: verdict in [:passed, :changes_requested]
  defp handled?(_result), do: false

  defp handled_verdict(run, true), do: run |> verdict!() |> counted_verdict(run)
  defp handled_verdict(run, false), do: run |> reported_verdict() |> counted_verdict(run)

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
              v <- artifact.versions,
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
      |> of_shared_stages(&elem(&1, 0))

    shared = MapSet.new(sessions, fn {run, _session, _registered} -> run.id end)

    runs =
      for run <-
            Repo.all(
              from d in DispatchRun,
                where:
                  d.work_item_id == ^work_item.id and d.stage_id == ^stage["id"] and
                    d.state == :ended and d.end_cause == :run_ended and
                    not is_nil(d.stage_entry) and d.workflow in ^workflows,
                order_by: [d.queued_at, d.id]
            ),
          not MapSet.member?(shared, run.id),
          passed?(run, strict?),
          do: {run, run.queued_at}

    for {at, queued_at} <- runs ++ passed_sessions(sessions, workflows, strict?) do
      {entry, loop_entry, workflow} = entry_key(stage, at)
      %{entry: entry, loop_entry: loop_entry, workflow: workflow, queued_at: queued_at}
    end
  end

  defp passed?(run, strict?),
    do: match?({:verdict, :passed, _points}, handled_verdict(run, strict?))

  # The sessions of shared runs, `{run, session, registered}` by run and sequence, of
  # `workflows`, whose verdict says `passed` and counts (`counted_verdict/2`): a session
  # whose step read a verdict newer than the one the session before it saw
  # (`session_verdict_at/3`), and that did not end `failed` or `cancelled`; and the
  # session no report ended in a run that ended by its exit, whose end read a newer
  # verdict (`ended_verdict!/1`), where the run did not stop. The sessions of a run that a
  # member cancelled, or that stopped, do not count (`sessions_count?/1`).
  defp passed_sessions(sessions, workflows, strict?) do
    sessions
    |> counted_session_chunks()
    |> Enum.flat_map(fn [{run, _first} | _rest] = chunk ->
      {passed, seen} =
        Enum.reduce(chunk, {[], nil}, fn {_run, session}, {passed, seen} ->
          number = session.verdict_number

          passed =
            if not is_nil(session.response) and is_integer(number) and number != seen and
                 session.workflow in workflows and
                 session_passed?(run, number, strict?, session.state),
               do: [{session, session.inserted_at} | passed],
               else: passed

          {passed, number || seen}
        end)

      unreported_pass(run, List.last(chunk), seen, workflows, strict?) ++ passed
    end)
  end

  defp unreported_pass(
         %DispatchRun{state: :ended, end_cause: :run_ended} = run,
         {_run, %Session{response: nil} = session},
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

  # The ids of the stages before `stage`, nearest first.
  defp earlier_stage_ids(version, stage) do
    version.document["stages"]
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

    "#{stage} uses #{workflow}, which #{workspace}'s harness did not list at #{time}. " <>
      "Check again, or choose another workflow for #{stage}."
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

    case Processes.stage(version, stage_id) do
      nil -> place(work_item)
      stage -> {:ok, version, stage}
    end
  end

  defp place(work_item, _version_id), do: place(work_item)

  # As `placed/1`, with a stage that the version has no more as `{:removed, version,
  # stage}`: `stage` has its `id`, and its `name` in the newest version that has it.
  defp place(%WorkItem{stage_id: stage_id} = work_item) when is_binary(stage_id) do
    version = Processes.version_for(work_item)

    case Processes.stage(version, stage_id) do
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
            s in fragment("SELECT jsonb_array_elements((?)->'stages') AS stage", v.document),
          where: fragment("?->>'id'", s.stage) == ^stage_id,
          order_by: [desc: v.number],
          limit: 1,
          select: fragment("?->>'name'", s.stage)
      )

    %{"id" => stage_id, "name" => name || stage_id}
  end

  defp lock!(id),
    do: Repo.one!(from w in WorkItem, where: w.id == ^id, lock: "FOR UPDATE")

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
    # questions file cannot be read (`links_read!/1`).
    _unreadable in [Apiary.Stages.DeliveryUnreadable, Apiary.Stages.QuestionsUnreadable] ->
      {:error, :store_unavailable}
  end

  defp in_transaction! do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Apiary.Stages runs this inside the caller's transaction")
  end
end

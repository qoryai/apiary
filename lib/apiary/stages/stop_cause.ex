defmodule Apiary.Stages.StopCause do
  # StopCause is why a run of a stage stopped, as an escalation's point shows it
  # (`Apiary.Stages.Points.run_stopped/2`): the cause and, where one exists, its fix; for a
  # run that ended before it started, two lines, the cause, then who fixes it and on which
  # page (`text/2`). The text is written once, when the run ends, from what
  # the end left: the run of the queue and its work item.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query

  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests
  alias Apiary.Dispatches.{Dispatch, DispatchRun, RunEnd}
  alias Apiary.Harnesses.{Qory, RunHarness, Walk, WorkflowGap}
  alias Apiary.Integrations.ApplyTemplates
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Processes
  alias Apiary.Processes.Version
  alias Apiary.Repo
  alias Apiary.Runs.{ReadNeeds, Run, RunVariables, StartRefusal, Target, WriteNeeds}
  alias Apiary.Stages.{Escalation, Points}
  alias Apiary.Targets
  alias Apiary.Variables.Resolution
  alias Apiary.WorkItems.WorkItem

  # Why a run stopped that sent no result, and a session of a shared run that failed or
  # was cancelled with no verdict (`no_result/0`).
  @no_result "The stage ended without a result."

  # Forager's reasons for a run whose pull of an image failed (`Apiary.Runs.Outcome`).
  @image_reasons ~w(image_registry_unreachable image_access_denied image_rate_limited image_missing)

  # The kinds of the host's steps around the agent sessions, no part of the preparation:
  # the commit, the merge of the base, the push of the run's work, and its copy back from
  # the wall, and qory's other host work, such as a hook (`Apiary.Runs.Preparation`).
  @after_kinds ~w(commit merge push copy host)

  # The end codes qory closes a run with whose cause the work item and Explore's tab say
  # (`end_code_words/3`).
  @end_codes ~w(push_credential_missing push_not_recorded run_documents_invalid
                machine_setup_invalid target_fetch_failed forge_unreachable
                repository_check_failed push_scope_refused push_key_found history_rewritten
                push_head_changed push_refused harness_invalid runtime_install_failed
                step_out_of_disk)

  # The end codes whose cause names the work item's target.
  @target_codes ~w(push_not_recorded target_fetch_failed forge_unreachable
                   repository_check_failed push_head_changed push_refused)

  @doc false
  # target_codes/0 is the end codes whose cause names the work item's target.
  @spec target_codes() :: [String.t()]
  def target_codes, do: @target_codes

  # The end codes whose cause lies on the machine of the run's pool, so that who acts
  # depends on where the pool is (`end_code_place/4`).
  @pooled_codes ~w(machine_setup_invalid forge_unreachable repository_check_failed
                   run_api_failed runtime_install_failed step_out_of_disk)

  # The end codes of a cause in Qory, wherever the run's harness and pool are.
  @qory_codes ~w(run_documents_invalid push_credential_missing push_not_recorded
                 run_api_failed next_session_failed)

  # The end codes of a cause in Qory on the pool shared with every workspace
  # (`stopped_by/2`, place `:instance`).
  @qory_pool_codes ~w(machine_setup_invalid runtime_install_failed step_out_of_disk
                      forge_unreachable)

  # The ends of a run of the queue that `lines/2` has no text for: Qory Apiary cannot
  # describe the cause.
  @no_text_ends ~w(released closed undone collection_ended superseded prebuilt)a

  # The end codes, and the code of a build, whose action differs by the reader
  # (`end_code_action/4`).
  @action_codes ~w(push_refused target_fetch_failed history_rewritten harness_invalid
                   prebuilt_image_too_large) ++ @pooled_codes

  # The end codes of the pool whose action says what to do if the run fails again, so that
  # it follows the point's stored fix (`follows_fix?/1`).
  @follows_fix_codes ~w(forge_unreachable repository_check_failed run_api_failed
                        runtime_install_failed step_out_of_disk)

  # The walk failures whose fix is on the set-up step Harness.
  @harness_step_failures ~w(no_harness scp_form credential_in_address too_many ref_missing)

  # text/2 is why `run` stopped: one line for a run that started, two for one that ended
  # before it started.
  @doc false
  @spec text(DispatchRun.t(), WorkItem.t()) :: String.t()
  def text(run, work_item) do
    case split(run, work_item) do
      {:one, cause} -> cause
      {:whole, line} -> line
      {:then, cause, fix} -> cause <> " " <> fix
      {:lines, cause, fix} -> cause <> "\n" <> fix
      {:fix_first, fix, cause} -> fix <> " " <> cause
    end
  end

  # parts/2 is why `run` stopped as an escalation's point takes it
  # (`Apiary.Stages.Points.stopped/1`): the cause, and what fixes it, nil where only
  # running the stage again does; or `{:whole, line}`, a line that is the whole point.
  @doc false
  @spec parts(DispatchRun.t(), WorkItem.t()) ::
          {String.t(), String.t() | nil} | {:whole, String.t()}
  def parts(run, work_item) do
    case split(run, work_item) do
      {:one, cause} -> {cause, nil}
      {:whole, line} -> {:whole, line}
      {:then, cause, fix} -> {cause, fix}
      {:lines, cause, fix} -> {cause, fix}
      {:fix_first, fix, cause} -> {cause, fix}
    end
  end

  # The cause and its fix: `{:one, cause}` with no fix; `{:whole, line}` for a line that
  # is the stop line and the whole point, such as for a harness file with hooks and no
  # `extends`; `{:then, cause, fix}` for a cause whose second sentence follows on the same line;
  # `{:lines, cause, fix}` for a run that ended before it started; and
  # `{:fix_first, fix, cause}` for a read-only run that could not go on, or a run that writes
  # and has no wall, whose text has the fix first.
  #
  # A run a member cancelled (`Apiary.Runs.Cancel`) stopped because they did, whatever it
  # ended by: "<person> cancelled <stage>.".
  defp split(%DispatchRun{} = run, work_item) do
    work_item = at_run_target(work_item, run)

    case Apiary.Runs.Cancel.cancelled_run(run) do
      nil -> stopped_split(run, work_item)
      cancelled -> {:one, cancelled(cancelled, cancelled_stage(run, work_item))}
    end
  end

  defp cancelled_stage(run, %WorkItem{} = work_item), do: stage_name(run, work_item)
  defp cancelled_stage(_run, _work_item), do: "the stage"

  # cancelled/1 is the cause of a run a member cancelled, in the default locale's words
  # (`ApiaryWeb.Lingo.default_locale/0`) whatever the calling process's locale, as the
  # escalation stores it.
  defp cancelled(run, stage) do
    in_default_locale(fn ->
      gettext("%{person} cancelled %{stage}.",
        person: Apiary.Runs.Cancel.canceller(run),
        stage: stage
      )
    end)
  end

  defp stopped_split(
         %DispatchRun{end_cause: :run_ended, result_outcome: :error},
         _work_item
       ),
       do: {:one, "The stage ended with an error."}

  # A run that qory closed: with `workflow_not_in_harness` when the harness it composed
  # has no skill for the run's workflow (`Apiary.Harnesses.WorkflowGap`),
  # and with a `read_needs_*` reason when a read-only run could not go on
  # (`Apiary.Runs.ReadNeeds`), or `write_needs_wall` when a run that writes has no wall
  # (`Apiary.Runs.WriteNeeds`), or `timeout` when it reached its time limit; or with
  # `next_session_failed`, `outputs_invalid` or `run_api_failed` (`end_code/3`).
  defp stopped_split(%DispatchRun{end_cause: :run_ended} = run, %WorkItem{} = work_item) do
    case WorkflowGap.of_dispatch_run(run) do
      %{} = facts -> workflow_gap(facts, work_item)
      nil -> no_gap(run, work_item)
    end
  end

  defp stopped_split(%DispatchRun{end_cause: :run_ended}, _work_item),
    do: {:one, @no_result}

  # A run the lost-run check ended for its silence: its machine stopped responding
  # (`stopped_by/2`). Any other run it ended lost keeps the line of a lost run.
  defp stopped_split(%DispatchRun{end_cause: :lost} = run, %WorkItem{} = work_item) do
    case stopped_by(registered_run(run), run) do
      :machine_lost -> stopped_by_words(:machine_lost, nil, names(work_item))
      _other -> lost_split()
    end
  end

  defp stopped_split(%DispatchRun{end_cause: :lost}, _work_item), do: lost_split()

  defp stopped_split(%DispatchRun{} = run, %WorkItem{} = work_item) do
    n = work_item |> names() |> Map.merge(%{run: run, stage: stage_name(run, work_item)})

    case lines(run, n) do
      {:whole, line} -> {:whole, line}
      {:one, cause} -> {:one, cause}
      {cause, fix} -> {:lines, cause, fix}
    end
  end

  # no_result/0 is why a run stopped that ended without a result: the cause of a session
  # of a shared run that failed or was cancelled (`Apiary.Stages.next_session/2`), as for
  # a run that ended so.
  @doc false
  @spec no_result() :: String.t()
  def no_result, do: @no_result

  defp lost_split, do: {:one, "The stage stopped reporting."}

  @doc false
  # stopped_by/2 is how the registered run `registered` of the run of the queue `run`
  # stopped, where the work item and Explore's tab say it in the words the run page uses:
  #
  #   * `:machine_lost`, its machine stopped responding: its exit is `lost` with the
  #     reason `session_lost`, or the lost-run check ended it for its silence
  #     (`silenced_at`, `Apiary.Dispatches.RunEnd`);
  #   * `{:agent_did_not_start, what, place}`, no agent started: its exit is `failed`
  #     with one of Forager's image reasons, `what` `:image`; or with `no_session`, where
  #     the first failed step of its preparation is the pull of the images (`:image`) or
  #     the start of the agent or of the wall (`:agent`). `place` is where the pool of
  #     the run's dispatch is, as the run page reads it (`Apiary.Runs.Preparation`):
  #     `:instance` for the pool shared with every workspace, `:workspace` for a pool of
  #     the workspace and for none found;
  #   * `{:end_code, code, place}`, its exit is `failed` with one of the end codes qory
  #     closes a run with for a cause it knows (`end_code_words/3`). `place` says the side
  #     where the code does not: for a cause on the pool's machine, `machine_setup_invalid`,
  #     `forge_unreachable`, `repository_check_failed`, `runtime_install_failed` or
  #     `step_out_of_disk`, the pool as above; for `harness_invalid`, the side of the
  #     module that wrote the run's fault where the exit names it (`exit_fault_from`),
  #     `:instance` for `qory` and `:workspace` for `workspace`; else `:instance` for a
  #     harness shared with every workspace, the one built into Qory Apiary
  #     (`Apiary.Harnesses.Builtin`), the Qory harness of the workspace's type, or a
  #     stack that extends the Qory harness and adds nothing to it, and `:workspace` for the
  #     workspace's; nil for the others.
  #
  # Nil for any other run, and for no registered run. `registered` has the columns
  # `registered_run/1` selects, or is the registered run.
  @spec stopped_by(map | nil, DispatchRun.t()) :: stopped_by()
  def stopped_by(registered, run), do: stopped_by(registered, run, facts([{registered, run}]))

  @typedoc "How a run stopped, as `stopped_by/2` says it."
  @type stopped_by ::
          :machine_lost
          | {:agent_did_not_start, :image | :agent, :instance | :workspace}
          | {:end_code, String.t(), :instance | :workspace | nil}
          | nil

  @doc false
  # stopped_by_all/1 is `stopped_by/2` of each `{registered, run}` of `pairs`, by the id of
  # the run of the queue `run`, with what it reads of all of them taken in at most four
  # queries (`facts/1`), for a page that shows many runs.
  @spec stopped_by_all([{map | nil, DispatchRun.t()}]) :: %{Ecto.UUID.t() => stopped_by()}
  def stopped_by_all(pairs) do
    facts = facts(pairs)
    Map.new(pairs, fn {registered, run} -> {run.id, stopped_by(registered, run, facts)} end)
  end

  @doc false
  # paused?/1 is whether the run of the queue `run` reads Stopped on the runs' pages, as a
  # fault in Qory's harness stopped it. That is a run that ended by its exit, sent no
  # result with an error and may pause (`may_pause?/1`), whose exit is the end code
  # `harness_invalid`
  # on a harness shared with every workspace (`stopped_by/2`, place `:instance`): the run
  # whose stop cause is "a problem in the harness." A
  # `harness_invalid` on the workspace's harness, which its maintainer can fix, does not
  # pause. An escalation pauses its stage on more stops than this one (`qory_stop?/3`);
  # the runs' pages read this one alone. paused?/2 is the same for `run` with its
  # registered run `registered`, as `stopped_by/2` takes it with `cancel_requested_at`;
  # paused_all/1 is the ids of the runs of the queue of `pairs` that paused, read as
  # `stopped_by_all/1` reads them.
  @spec paused?(DispatchRun.t() | nil) :: boolean
  def paused?(%DispatchRun{} = run), do: paused?(registered_run(run), run)
  def paused?(nil), do: false

  @doc false
  @spec paused?(map | nil, DispatchRun.t()) :: boolean
  def paused?(registered, %DispatchRun{} = run),
    do: paused?(registered, run, stopped_by(registered, run))

  @doc false
  @spec paused_all([{map | nil, DispatchRun.t()}]) :: MapSet.t(Ecto.UUID.t())
  def paused_all(pairs) do
    by = stopped_by_all(pairs)

    for {registered, run} <- pairs,
        paused?(registered, run, by[run.id]),
        into: MapSet.new(),
        do: run.id
  end

  @doc false
  # paused_stage?/2 is whether the escalation `escalation` from the run of the queue `run`
  # paused its stage: a fault in Qory, not in the work item, so the work item page shows
  # the pause line and Run <stage> again alone, in place of the points, and the server
  # takes no other act on the work item (`Apiary.Stages`). The run may pause it
  # (`may_pause?/1`), and
  #
  #   * the cause is `run_stopped`, and the run stopped on a fault in Qory (`in_qory?/1`);
  #   * the cause is `run_stopped` with the point of a run with no verdict ("The agent
  #     stopped before it finished.", `Apiary.Stages.Points.no_verdict/0`), or it is
  #     `check_failed`, as the stage wrote no version of a required output, and the run ran
  #     on a harness shared with every workspace.
  #
  # False for no run, for any other cause and for any other stop: their points have a fix
  # that a member, an admin, a pool's owner or the forge makes. paused_stages/1 is the ids
  # of the runs of the queue of `rows`, each `{escalation, registered, run}`, whose
  # escalation paused its stage, read in at most four queries, and up to two more for each
  # run whose gateway refused it.
  @spec paused_stage?(Escalation.t(), DispatchRun.t() | nil) :: boolean
  def paused_stage?(%Escalation{cause: cause} = escalation, %DispatchRun{} = run)
      when cause in [:run_stopped, :check_failed] do
    registered = registered_run(run)
    paused_stage?(escalation, registered, run, facts([{registered, run}], [run.id]))
  end

  def paused_stage?(_escalation, _run), do: false

  @doc false
  @spec paused_stages([{Escalation.t(), map | nil, DispatchRun.t()}]) ::
          MapSet.t(Ecto.UUID.t())
  def paused_stages(rows) do
    pairs = for {_escalation, registered, run} <- rows, do: {registered, run}
    facts = facts(pairs, for({_registered, run} <- pairs, do: run.id))

    for {escalation, registered, run} <- rows,
        paused_stage?(escalation, registered, run, facts),
        into: MapSet.new(),
        do: run.id
  end

  @doc false
  # paused_beside?/2 is `paused_stage?/2` for the escalation of the row of a process beside
  # the stage. Its verdict `escalate` pauses too where the run ran on a harness shared with
  # every workspace and each of its points only offers to run again: none asks for an answer
  # or a variable, or has a fix.
  @spec paused_beside?(Escalation.t(), DispatchRun.t() | nil) :: boolean
  def paused_beside?(%Escalation{cause: :escalate, points: points}, %DispatchRun{} = run) do
    registered = registered_run(run)

    Enum.all?(points || [], &only_again?/1) and may_pause?(registered) and
      harness_place(registered, run, facts([], [run.id])) == :instance
  end

  def paused_beside?(escalation, run), do: paused_stage?(escalation, run)

  defp only_again?(%{"action" => "run_again"} = point),
    do: is_nil(Points.variables(point)) and is_nil(point["fix"])

  defp only_again?(_point), do: false

  @doc false
  # in_qory?/1 is whether the run of the queue `run` stopped on a fault in Qory, by how it
  # ended alone (`qory_stop?/3`), and may pause (`may_pause?/1`).
  @spec in_qory?(DispatchRun.t()) :: boolean
  def in_qory?(%DispatchRun{} = run) do
    registered = registered_run(run)

    may_pause?(registered) and
      qory_stop?(registered, run, facts([{registered, run}], [run.id]))
  end

  # may_pause?/1 is whether the stop of the registered run `registered` may be a fault in
  # Qory at all: no member cancelled the run, and none has it in a program on their computer,
  # whose stop can lie in their session or their computer. may_pause/0 is the same as a
  # condition, on a registered run bound as `:run`. Never null. Every rule of a pause here
  # asks one of the two.
  defp may_pause?(registered),
    do: not Run.member?(registered) and not Run.cancel_requested?(registered)

  defp may_pause, do: dynamic([run: r], is_nil(r.member_since) and is_nil(r.cancel_requested_at))

  defp paused_stage?(escalation, registered, run, facts),
    do: may_pause?(registered) and qory_fault?(escalation, registered, run, facts)

  defp qory_fault?(%Escalation{cause: :check_failed}, registered, run, facts),
    do: harness_place(registered, run, facts) == :instance

  defp qory_fault?(%Escalation{cause: :run_stopped, points: points}, registered, run, facts),
    do:
      qory_stop?(registered, run, facts) or
        (points == Points.no_verdict() and harness_place(registered, run, facts) == :instance)

  defp qory_fault?(_escalation, _registered, _run, _facts), do: false

  # qory_stop?/3 is the one list of the ends of a run that are a fault in Qory:
  #
  #   * on a harness shared with every workspace, one that ended with an error ("The stage
  #     ended with an error."), stopped reporting ("The stage stopped reporting."), or
  #     stopped with `harness_invalid`;
  #   * with one of `@qory_codes`, anywhere;
  #   * on the pool shared with every workspace, one whose agent did not start, whose
  #     machine stopped responding, or that ended with one of `@qory_pool_codes`;
  #   * before it started, one that writes and has no work item, one that was refused with a
  #     code that no person fixes (`StartRefusal.person_fixes?/1`), such as `internal`, or
  #     one that ended another way that Qory Apiary cannot describe (`unknown/3`).
  defp qory_stop?(
         registered,
         %DispatchRun{end_cause: :run_ended, result_outcome: :error} = run,
         facts
       ),
       do: harness_place(registered, run, facts) == :instance

  defp qory_stop?(
         %{exit_state: "failed", exit_reason: code},
         %DispatchRun{end_cause: :run_ended},
         _facts
       )
       when code in @qory_codes,
       do: true

  defp qory_stop?(registered, %DispatchRun{end_cause: cause} = run, facts)
       when cause in [:run_ended, :lost] do
    case stopped_by(registered, run, facts) do
      :machine_lost -> pool_place(registered, run, facts) == :instance
      {:agent_did_not_start, _what, place} -> place == :instance
      {:end_code, "harness_invalid", place} -> place == :instance
      {:end_code, code, place} -> code in @qory_pool_codes and place == :instance
      nil -> cause == :lost and harness_place(registered, run, facts) == :instance
    end
  end

  defp qory_stop?(_registered, %DispatchRun{end_cause: :run_refused, end_detail: code}, _facts),
    do: not StartRefusal.person_fixes?(code)

  defp qory_stop?(_registered, %DispatchRun{end_cause: cause}, _facts),
    do: cause == :write_without_work_item or cause in @no_text_ends

  @doc false
  # paused_condition/0 is the condition, on a registered run bound as `:run`, that a run
  # stored failed reads Stopped. It is never null, so `not` of it keeps every other run.
  # Two kinds of run meet it:
  #
  #   * A run that stopped on a fault in Qory, `paused?/2` as a condition: it exited
  #     failed with `harness_invalid`, was not lost for its silence, and may pause
  #     (`may_pause/0`); its run of the queue ended by its exit with no result with an
  #     error; and its exit names a fault from a module of Qory's (`exit_fault_from`
  #     `qory`), or names no fault and its harness walk is the built-in harness, or the
  #     Qory harness resolved from the setting: with no stack and not hidden, or a stack
  #     whose document only extends the Qory harness's address (`qory_stack?/1`). A test
  #     compares this part with `paused?/2` on the same runs.
  #   * A run whose provider refused every model key it had (`refused_condition/0`). Its
  #     stage does not pause, since the fault is not in Qory, so `paused?/2` is false.
  @spec paused_condition() :: Ecto.Query.dynamic_expr()
  def paused_condition do
    dynamic(
      [run: r],
      ^refused_condition() or
        (coalesce(r.exit_state, "") == "failed" and
           ^may_pause() and
           not (r.state == "lost" and not is_nil(r.silenced_at)) and
           (coalesce(r.exit_reason, "") == "harness_invalid" and
              (not is_nil(r.registered_at) or not is_nil(r.node_id)) and
              exists(
                from d in DispatchRun,
                  where:
                    d.id == parent_as(:run).dispatch_run_id and d.end_cause == :run_ended and
                      (is_nil(d.result_outcome) or d.result_outcome != :error),
                  select: 1
              ) and
              (coalesce(r.exit_fault_from, "") == "qory" or
                 (is_nil(r.exit_fault_from) and
                    exists(
                      from h in RunHarness,
                        where:
                          h.dispatch_run_id == parent_as(:run).dispatch_run_id and
                            (h.origin == :builtin or
                               (h.state == :resolved and h.origin == :setting and
                                  ((is_nil(h.stack_id) and not h.harness_hidden) or
                                     (fragment(
                                        "(? - '{extends,name,description}'::text[]) = '{}'::jsonb",
                                        h.document
                                      ) and
                                        fragment("?->'extends'->>'git'", h.document) ==
                                          ^Qory.git())))),
                        select: 1
                    )))))
    )
  end

  @doc false
  # refused_condition/0 is the condition, on a registered run bound as `:run`, that the
  # run stopped as its provider refused every model key it had: it exited failed with
  # `model_key_unauthorized`, was not lost for its silence, and may pause (`may_pause/0`).
  # Never null. `refused?/1` is the same of a run that is read; a test compares the two.
  @spec refused_condition() :: Ecto.Query.dynamic_expr()
  def refused_condition do
    dynamic(
      [run: r],
      coalesce(r.exit_state, "") == "failed" and
        coalesce(r.exit_reason, "") == "model_key_unauthorized" and
        ^may_pause() and not (r.state == "lost" and not is_nil(r.silenced_at))
    )
  end

  @doc false
  # refused?/1 is whether the registered run `registered` stopped as the provider refused
  # every model key it had, the second kind of run of `paused_condition/0`, from the run's
  # columns alone: for a list that has the runs and reads only the word Stopped.
  @spec refused?(map | nil) :: boolean
  def refused?(%{exit_state: "failed", exit_reason: "model_key_unauthorized"} = registered),
    do:
      may_pause?(registered) and
        not (registered.state == "lost" and not is_nil(registered.silenced_at))

  def refused?(_registered), do: false

  @doc false
  # run_paused?/1 is `paused_condition/0` of the registered run `run`, in one read, for a
  # page that shows one run.
  @spec run_paused?(Run.t()) :: boolean
  def run_paused?(%Run{id: id}) when is_binary(id),
    do: Repo.exists?(from(r in Run, as: :run, where: r.id == ^id, where: ^paused_condition()))

  def run_paused?(_run), do: false

  defp paused?(
         registered,
         %DispatchRun{end_cause: :run_ended, result_outcome: outcome},
         {:end_code, "harness_invalid", :instance}
       )
       when outcome != :error,
       do: may_pause?(registered)

  defp paused?(_registered, _run, _by), do: false

  defp stopped_by(nil, _run, _facts), do: nil

  defp stopped_by(%{state: "lost", exit_reason: "session_lost"}, _run, _facts),
    do: :machine_lost

  defp stopped_by(%{state: "lost", silenced_at: %DateTime{}}, _run, _facts), do: :machine_lost

  defp stopped_by(%{exit_state: "failed", exit_reason: reason} = registered, run, facts)
       when reason in @image_reasons,
       do: {:agent_did_not_start, :image, pool_place(registered, run, facts)}

  defp stopped_by(
         %{exit_state: "failed", exit_reason: "no_session", id: id} = registered,
         run,
         facts
       ) do
    case facts.kinds[id] do
      "image" ->
        {:agent_did_not_start, :image, pool_place(registered, run, facts)}

      kind when kind in ["join", "wall"] ->
        {:agent_did_not_start, :agent, pool_place(registered, run, facts)}

      _other ->
        nil
    end
  end

  defp stopped_by(%{exit_state: "failed", exit_reason: code} = registered, run, facts)
       when code in @end_codes,
       do: {:end_code, code, end_code_place(code, registered, run, facts)}

  defp stopped_by(_registered, _run, _facts), do: nil

  defp end_code_place(code, registered, run, facts) when code in @pooled_codes,
    do: pool_place(registered, run, facts)

  defp end_code_place("harness_invalid", registered, run, facts),
    do: harness_place(registered, run, facts)

  defp end_code_place(_code, _registered, _run, _facts), do: nil

  # Where the module that wrote the run's fault is, as its exit names it
  # (`exit_fault_from`): `:instance` for a module of Qory's, `:workspace` for one the target
  # or the workspace adds. Its exit names none, then where the harness of the run's walk is
  # (`facts/2`): `:instance` for the harness shared
  # with every workspace, the one built into Qory Apiary, the Qory harness of the
  # workspace's type, which a walk takes where the workspace chose none
  # (`Apiary.Harnesses.WorkflowGap.source/2`), or a stack that extends the Qory harness and
  # adds nothing to it (`qory_stack?/1`); `:workspace` for any other, and for no walk.
  defp harness_place(%{exit_fault_from: "qory"}, _run, _facts), do: :instance
  defp harness_place(%{exit_fault_from: "workspace"}, _run, _facts), do: :workspace

  defp harness_place(_registered, %DispatchRun{id: id}, facts) do
    case facts.walks[id] do
      %RunHarness{origin: :builtin} ->
        :instance

      %RunHarness{} = walk ->
        if WorkflowGap.source(walk, nil) == :qory or qory_stack?(walk),
          do: :instance,
          else: :workspace

      nil ->
        :workspace
    end
  end

  # Whether the walk read a stack whose document only extends the Qory harness, at the
  # address the instance sets (`Apiary.Harnesses.Qory.git/0`): a choice of the Qory
  # harness, at a version or because the organisation shares another harness. All of its
  # harness is Qory's, so a stop in it is a fault in Qory, hidden or not: a choice an
  # instance admin saved is owned by the instance's organisation, so its walk reads hidden,
  # but the Qory harness has nothing to hide. A name and a description add nothing; a
  # document that adds modules, extensions, bindings or workflows is the workspace's.
  defp qory_stack?(%RunHarness{
         state: :resolved,
         origin: :setting,
         document: %{"extends" => %{"git" => git}} = document
       }),
       do: map_size(Map.drop(document, ~w(name description))) == 1 and git == Qory.git()

  defp qory_stack?(_walk), do: false

  # Where the pool of the run's dispatch is (`facts/1`).
  defp pool_place(registered, run, facts),
    do: Map.get(facts.places, place_key(registered, run), :workspace)

  # The dispatch whose pool says where a run ran: the one the registered run keeps where
  # it has one, else the newest dispatch of the run of the queue.
  defp place_key(%{dispatch_id: id}, _run) when is_binary(id), do: {:dispatch, id}
  defp place_key(_registered, %DispatchRun{id: id}), do: {:run, id}

  # What `stopped_by/3` reads of the runs of `pairs`, each in one query for all of them
  # and only where a run needs it: `kinds`, the kind of the first failed step of the
  # preparation of each registered run that ended `no_session`, by its id (a run with no
  # session has no helper step, `Apiary.Runs.Preparation`, so its first failed step before
  # a push is the step the run page's cause line is under); `places`, where the pool of
  # each run's dispatch is (`place_key/2`), `:instance` for the pool shared with every
  # workspace, else `:workspace`, as for a dispatch with no pool found; `walks`, the
  # harness walk of each run of the queue that ended `harness_invalid`, by its id; for
  # facts/2, of each run of the queue whose id is in `walked`.
  defp facts(pairs) do
    facts(
      pairs,
      for({%{exit_state: "failed", exit_reason: "harness_invalid"}, run} <- pairs, do: run.id)
    )
  end

  defp facts(pairs, walked) do
    failed =
      for {%{exit_state: "failed", exit_reason: reason} = registered, run} <- pairs,
          do: {reason, registered, run}

    pooled =
      for {reason, registered, run} <- failed,
          reason in @image_reasons or reason == "no_session" or reason in @pooled_codes,
          do: place_key(registered, run)

    silent =
      for {%{state: "lost"} = registered, run} <- pairs, do: place_key(registered, run)

    %{
      kinds: failed_step_kinds(for {"no_session", registered, _run} <- failed, do: registered.id),
      places: pool_places(pooled ++ silent),
      walks: walks(walked)
    }
  end

  defp failed_step_kinds([]), do: %{}

  defp failed_step_kinds(ids) do
    from(s in Apiary.Runs.Step,
      where: s.run_id in ^ids and s.state == "failed" and s.kind not in @after_kinds,
      distinct: s.run_id,
      order_by: s.step,
      select: {s.run_id, s.kind}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp pool_places(keys) do
    dispatches = for {:dispatch, id} <- keys, uniq: true, do: id
    runs = for {:run, id} <- keys, uniq: true, do: id

    by_dispatch =
      if dispatches == [],
        do: [],
        else: places(from(d in Dispatch, where: d.id in ^dispatches), &{:dispatch, &1.id})

    by_run =
      if runs == [],
        do: [],
        else:
          places(
            from(d in Dispatch,
              where: d.dispatch_run_id in ^runs,
              distinct: d.dispatch_run_id,
              order_by: [desc: d.claimed_at, desc: d.id]
            ),
            &{:run, &1.dispatch_run_id}
          )

    Map.new(by_dispatch ++ by_run)
  end

  # Each dispatch of `dispatches` by its `key`, with where its pool is.
  defp places(dispatches, key) do
    from(d in dispatches,
      left_join: p in Node,
      on: p.id == d.pool_id,
      select: {d.id, d.dispatch_run_id, not is_nil(p.id) and is_nil(p.organisation_id)}
    )
    |> Repo.all()
    |> Enum.map(fn {id, dispatch_run_id, instance?} ->
      {key.(%{id: id, dispatch_run_id: dispatch_run_id}),
       if(instance?, do: :instance, else: :workspace)}
    end)
  end

  defp walks([]), do: %{}

  defp walks(ids) do
    from(h in RunHarness, where: h.dispatch_run_id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.dispatch_run_id, &1})
  end

  # failed_after_proposal/3 is why a run of Explore stopped whose registered run failed
  # after it pushed version `version` of its proposal: one line, in the default locale's
  # words (`ApiaryWeb.Lingo.default_locale/0`) whatever the calling process's locale, as
  # the escalation stores it.
  @doc false
  @spec failed_after_proposal(DispatchRun.t(), WorkItem.t(), pos_integer) :: String.t()
  def failed_after_proposal(run, work_item, version) when is_integer(version) do
    stage = run |> stage_name(work_item) |> capitalised()

    in_default_locale(fn ->
      gettext("%{stage} failed after it wrote proposal version %{version}.",
        version: version,
        stage: stage
      )
    end)
  end

  # set_up_step/1 is the step of the workspace's set-up whose page has the fix for why
  # `run` stopped, `/:org/:workspace/set-up/<step>`, which the fix line names as "the
  # set-up step Harness", "the set-up step Model" or "the set-up step Destinations":
  # `:harness` for a harness walk that failed on the workspace's harness choice, `:model`
  # for a missing or removed model key, `:destinations` for a target path the access
  # rules refuse a part of; nil otherwise.
  @doc false
  @spec set_up_step(DispatchRun.t() | nil) :: :harness | :model | :destinations | nil
  def set_up_step(%DispatchRun{end_cause: :run_refused, end_detail: "model_key_missing"}),
    do: :model

  def set_up_step(%DispatchRun{end_cause: :key_gone}), do: :model

  def set_up_step(%DispatchRun{end_cause: :target_access_gone, work_item_id: id} = run)
      when is_binary(id) do
    case at_run_target(Repo.get(WorkItem, id), run) do
      # A work item with no target: its Explore run ended for a destination whose path
      # the templates refuse (`Apiary.Runs.RunCredentials.form_destinations/1`).
      %WorkItem{target_path: nil} ->
        if Apiary.Runs.RunCredentials.refused_destination(run), do: :destinations

      %WorkItem{} = work_item ->
        case reach(run, %{work_item: work_item}) do
          {:path_refused, _integration} ->
            if ApplyTemplates.refused_in(work_item.target_path), do: :destinations

          _other ->
            nil
        end

      nil ->
        nil
    end
  end

  def set_up_step(%DispatchRun{end_cause: :harness_unresolved, id: id}) do
    case Repo.get_by(RunHarness, dispatch_run_id: id) do
      # The built-in harness is set on no step (`Apiary.Harnesses.Builtin`).
      %RunHarness{failure_rule: %{"values" => %{"builtin" => true}}} -> nil
      %RunHarness{failure: failure} when failure in @harness_step_failures -> :harness
      _other -> nil
    end
  end

  def set_up_step(_run), do: nil

  # build_run/2 is the registered run whose end ended `run`, a run held on the build of its
  # target that ended `build_failed`: the run that built that target's
  # environment in the work item's workspace, and failed, ended at the held run's end
  # (`Apiary.Dispatches.RunEnd` ends both with one time, and a dispatch keeps its
  # `ended_at`). Its page has the build's log. Its public id, number and exit; nil for none.
  # The match holds as long as nothing writes an ended run of the queue after its end:
  # the held run's `updated_at` is the time its end wrote
  # (`Apiary.Dispatches.end_held/5`). Two builds ended in one sweep both match; the one
  # with the highest id is taken, the same on every read.
  @doc false
  @spec build_run(DispatchRun.t(), WorkItem.t()) ::
          %{
            public_id: String.t(),
            number: pos_integer,
            exit_state: String.t() | nil,
            exit_reason: String.t() | nil
          }
          | nil
  def build_run(%DispatchRun{} = run, %WorkItem{} = work_item),
    do: build_run_at(run, at_run_target(work_item, run))

  def build_run(_run, _work_item), do: nil

  defp build_run_at(
         %DispatchRun{end_cause: :build_failed, updated_at: %DateTime{} = ended_at},
         %WorkItem{target_system: system, target_path: path} = work_item
       )
       when is_binary(system) and is_binary(path) do
    Repo.one(
      from d in DispatchRun,
        as: :build,
        join: c in Collection,
        on: c.id == d.source_collection_id,
        join: r in subquery(Run.registered()),
        on: r.dispatch_run_id == d.id,
        where: d.workspace_id == ^work_item.workspace_id and not is_nil(d.environment_ref),
        where: d.state == :ended and d.end_cause in [:lost, :run_ended],
        where: is_nil(d.build_over_at),
        where: c.target_system == ^system and c.target_path == ^path,
        where:
          exists(
            from x in Dispatch,
              where: x.dispatch_run_id == parent_as(:build).id and x.ended_at == ^ended_at
          ),
        order_by: [desc: d.id],
        limit: 1,
        select: %{
          public_id: r.public_id,
          number: r.number,
          exit_state: r.exit_state,
          exit_reason: r.exit_reason
        }
    )
  end

  defp build_run_at(_run, _work_item), do: nil

  ## The reader's action

  @typedoc """
  The reader of a stop cause, by what their role lets them do (`reader/1`): an instance
  admin; whether they may change the organisation's connections (`connection_write`),
  save the workspace's harness (`harness_save`), and change the workspace's machines and
  pools (`node_edit`). A member may do none of them.
  """
  @type reader :: %{
          instance_admin: boolean,
          connection_write: boolean,
          harness_save: boolean,
          node_edit: boolean
        }

  @doc false
  # reader/1 is the person of `scope` as `end_code_action/4` reads them, in the scope's
  # organisation and workspace. With no scope, a member.
  @spec reader(Apiary.Accounts.Scope.t() | nil) :: reader
  def reader(%Apiary.Accounts.Scope{organisation: organisation, workspace: workspace} = scope),
    do: %{
      instance_admin: Apiary.Access.instance_admin?(scope),
      connection_write:
        is_struct(organisation, Organisation) and
          Apiary.Access.can?(scope, :"connection.write", organisation),
      harness_save:
        is_struct(workspace, Workspace) and
          Apiary.Access.can?(scope, :"harness.save", workspace),
      node_edit:
        is_struct(workspace, Workspace) and
          Apiary.Access.can?(scope, :"node.edit", workspace)
    }

  def reader(_scope),
    do: %{
      instance_admin: false,
      connection_write: false,
      harness_save: false,
      node_edit: false
    }

  @doc false
  # action/4 is what `reader` (`reader/1`) does about why the run of the queue `run`
  # stopped, by the end code of its registered run `registered` (`end_code_action/4`),
  # in the words of the workspace's domain: for a run that ended by its exit with no
  # error result and that no member cancelled, or for a run held on the build of its
  # target's environment, by the code of the run that built (`build_run/2`). `registered`
  # has the columns `registered_run/1` selects, or is the registered run; `:read` reads
  # it. Nil for any other run, and where the reader's action is the same as everyone's.
  @spec action(map | :read | nil, DispatchRun.t(), WorkItem.t(), reader) :: String.t() | nil
  def action(:read, %DispatchRun{} = run, work_item, reader),
    do: action(registered_run(run), run, work_item, reader)

  def action(registered, %DispatchRun{} = run, %WorkItem{} = work_item, reader),
    do: action_at(registered, run, at_run_target(work_item, run), reader)

  def action(_registered, _run, _work_item, _reader), do: nil

  defp action_at(_registered, %DispatchRun{end_cause: :build_failed} = run, work_item, reader) do
    case build_run_at(run, work_item) do
      %{exit_state: "failed", exit_reason: "prebuilt_image_too_large"} ->
        n = names(work_item)

        in_domain_words(n, fn ->
          end_code_action("prebuilt_image_too_large", nil, %{n | target: nil}, reader)
        end)

      _other ->
        nil
    end
  end

  defp action_at(
         %{exit_state: "failed", exit_reason: code} = registered,
         %DispatchRun{end_cause: :run_ended, result_outcome: outcome} = run,
         %WorkItem{} = work_item,
         reader
       )
       when code in @action_codes and outcome != :error do
    if Run.cancel_requested?(registered) do
      nil
    else
      place = end_code_place(code, registered, run, facts([{registered, run}]))

      n =
        work_item
        |> names()
        |> Map.merge(%{
          target: work_item.target_path,
          run: Run.number_ref(registered.number),
          stage: stage_name(run, work_item)
        })

      in_domain_words(n, fn -> end_code_action(code, place, n, reader) end)
    end
  end

  defp action_at(_registered, _run, _work_item, _reader), do: nil

  @doc false
  # action_code?/1 is whether a run that ended with the code `code` may have an action
  # that differs by its reader (`action/4`).
  @spec action_code?(String.t() | nil) :: boolean
  def action_code?(code), do: code in @action_codes

  # Whether the reader's action of `run` says what to do if the run fails again, so that
  # it follows the point's stored fix rather than taking its place, and leaves Run another
  # round the first thing to do: an end code of a pool of the workspace
  # (`@follows_fix_codes`).
  @doc false
  @spec follows_fix?(DispatchRun.t()) :: boolean
  def follows_fix?(%DispatchRun{} = run) do
    case registered_run(run) do
      %{exit_reason: code} = registered when code in @follows_fix_codes ->
        end_code_place(code, registered, run, facts([{registered, run}])) == :workspace

      _other ->
        false
    end
  end

  @doc false
  # end_code_action/4 is what `reader` does about a run that ended with the code `code`,
  # at `place` (`stopped_by/2`), in the calling process's locale; nil where the reader's
  # action is the same as everyone's, which the cause, or its stored fix, says. `names`
  # has the work item's `target`, nil for none, the names of the `organisation`, the
  # `workspace` and the run's `stage`, and the run's number as `run`, "#19". A code whose
  # cause names the target has no action for a work item with no target, whose cause is a
  # run with no result.
  #
  #   * Whoever may change the organisation's connections checks its connection to the
  #     target; anyone else asks an admin of the organisation to.
  #   * Whoever may save the workspace's harness corrects it, or checks its workflow;
  #     anyone else asks an admin of the workspace to.
  #   * Whoever may change the workspace's machines and pools sees the cause of a failure
  #     on the machine of a pool of the workspace on the run's page; anyone else asks an
  #     admin of the workspace to.
  #   * An instance admin sees the cause of a failure on the machine of the pool shared
  #     with every workspace on the run's page, and changes the largest environment image
  #     Qory Apiary keeps.
  @spec end_code_action(String.t(), :instance | :workspace | nil, map, reader) ::
          String.t() | nil
  def end_code_action(code, _place, %{target: nil}, _reader) when code in @target_codes, do: nil

  # Whoever may change the connections reads the fix that the work item stores for
  # everyone.
  def end_code_action("push_refused", place, n, %{connection_write: true}),
    do: end_code_words("push_refused", place, n).fix

  def end_code_action("push_refused", _place, n, _reader),
    do:
      gettext(
        "Ask an admin of %{organisation} to check that the connection for %{target} may change it.",
        organisation: n.organisation,
        target: n.target
      )

  def end_code_action("target_fetch_failed", _place, n, %{connection_write: true}),
    do:
      gettext(
        "Check that the connection for %{target} still reaches it.",
        target: n.target
      )

  def end_code_action("target_fetch_failed", _place, n, _reader),
    do:
      gettext(
        "Ask an admin of %{organisation} to check that the connection for %{target} still reaches it.",
        organisation: n.organisation,
        target: n.target
      )

  def end_code_action(code, :instance, n, %{instance_admin: true}) when code in @pooled_codes,
    do: sees_cause(n)

  def end_code_action("machine_setup_invalid", :workspace, n, %{node_edit: true}),
    do: sees_cause(n)

  def end_code_action("machine_setup_invalid", :workspace, n, _reader),
    do:
      gettext("Ask an admin of %{workspace} to see the cause on the page of run %{run}.",
        workspace: n.workspace,
        run: n.run
      )

  def end_code_action(code, :workspace, n, %{node_edit: true}) when code in @pooled_codes,
    do: gettext("If it fails again, see the cause on the page of run %{run}.", run: n.run)

  def end_code_action(code, :workspace, n, _reader) when code in @pooled_codes,
    do:
      gettext(
        "If it fails again, ask an admin of %{workspace} to see the cause on the page of run %{run}.",
        workspace: n.workspace,
        run: n.run
      )

  def end_code_action("harness_invalid", :workspace, n, %{harness_save: true}),
    do: correct_harness(n.target)

  def end_code_action("harness_invalid", :workspace, n, _reader),
    do: gettext("Ask an admin of %{workspace} to correct the harness.", workspace: n.workspace)

  def end_code_action("history_rewritten", _place, _n, %{harness_save: true}),
    do:
      gettext(
        "If it happens again, check that the harness's workflow does not change the work that the run started from."
      )

  def end_code_action("history_rewritten", _place, n, _reader),
    do:
      gettext(
        "If it happens again, ask an admin of %{workspace} to check the harness's workflow.",
        workspace: n.workspace
      )

  def end_code_action("prebuilt_image_too_large", _place, _n, %{instance_admin: true}),
    do:
      gettext(
        "Make the image smaller, or raise Largest environment image in Instance settings › Configuration."
      )

  def end_code_action(_code, _place, _n, _reader), do: nil

  defp sees_cause(n), do: gettext("See the cause on the page of run %{run}.", run: n.run)

  # The admin's fix of the workspace's harness. A software workspace's words name the
  # target's harness file, so with no target the line has the default domain's words.
  defp correct_harness(nil),
    do:
      Gettext.with_locale(ApiaryWeb.Gettext, "en", fn ->
        gettext("Correct the harness on the set-up step Harness.")
      end)

  defp correct_harness(target),
    do: gettext("Correct the harness on the set-up step Harness.", target: target)

  ## The causes

  # The registered run is read once; ReadNeeds and WriteNeeds read their facts from it.
  defp no_gap(run, work_item) do
    registered = registered_run(run)

    case ReadNeeds.of_run(registered) do
      %{} = facts -> read_needs(facts, work_item, stage_name(run, work_item))
      nil -> no_read_needs(registered, run, work_item)
    end
  end

  defp no_read_needs(registered, run, work_item) do
    case WriteNeeds.of_run(registered) do
      %{} = facts -> write_needs(facts, stage_name(run, work_item))
      nil -> timed_out_or_no_result(registered, run, work_item)
    end
  end

  # The reason and the node of the dispatch run's registered run, with what
  # `stopped_by/2` and `paused?/2` read and the outputs its exit named; nil for none.
  defp registered_run(%DispatchRun{id: id}) do
    Repo.one(
      from r in Run.registered(),
        where: r.dispatch_run_id == ^id,
        select:
          map(r, [
            :id,
            :reason,
            :node_id,
            :number,
            :state,
            :exit_state,
            :exit_reason,
            :exit_outputs,
            :exit_fault_from,
            :silenced_at,
            :dispatch_id,
            :cancel_requested_at,
            :member_since
          ])
    )
  end

  # A run whose registered run ended with the reason `timeout` reached its time limit. The
  # words follow "Attempt 2 ended with an error, so Build has no result"
  # (`ApiaryWeb.WorkItemComponents`); no fix, only another round helps.
  defp timed_out_or_no_result(%{reason: "timeout"}, run, work_item),
    do:
      {:one,
       "Attempt #{run.attempt} reached its time limit, so #{stage_name(run, work_item)} has no result."}

  # A run whose end names the output that failed qory's check (`exit_outputs`): that
  # output. A run whose end names none reads the stage's outputs (`end_code/3`).
  defp timed_out_or_no_result(
         %{reason: "outputs_invalid", exit_outputs: [name]},
         run,
         work_item
       ),
       do:
         {:whole,
          in_default_locale(fn ->
            capitalised(
              gettext(
                "%{stage} stopped: the output %{name} does not meet its output type.",
                stage: stage_name(run, work_item),
                name: name
              )
            )
          end)}

  defp timed_out_or_no_result(%{reason: reason}, run, work_item)
       when reason in ~w(next_session_failed outputs_invalid run_api_failed),
       do: end_code(reason, run, work_item)

  # A run whose provider refused every model key it had: the keys by their names
  # (`Apiary.Runs.Waiting.key_names/2`), and what a person does, or, with no name to show,
  # only that access was refused. The line is the whole point.
  defp timed_out_or_no_result(
         %{exit_state: "failed", exit_reason: "model_key_unauthorized", id: id},
         run,
         _work_item
       ) do
    names = Apiary.Runs.Waiting.key_names(id, run.organisation_id)

    {:whole,
     in_default_locale(fn ->
       if names == [],
         do: gettext("Access was refused."),
         else: gettext("Not valid: %{names}.", names: Enum.join(names, ", "))
     end)}
  end

  # The run that built its target's environment, and failed (`failed_build?/2`): the line
  # of the runs held on it (`build_failed/2`), with this run's number. A run whose agent
  # did not start, or whose machine stopped responding: that, as the run page says it
  # (`stopped_by/2`).
  defp timed_out_or_no_result(registered, run, work_item) do
    cond do
      failed_build?(registered, run) ->
        {:one, build_failed(registered, names(work_item))}

      by = stopped_by(registered, run) ->
        stopped_by_words(by, registered, stage_names(run, work_item))

      true ->
        {:one, @no_result}
    end
  end

  # The cause, and its fix where it is not another round, of a run `stopped_by/2` reads,
  # in the words of the workspace's domain, stored once. A cause on the pool shared with
  # every workspace, or a machine that stopped responding, asks the member for nothing:
  # nothing in the target needs to change. On a pool of the workspace, its admin can see
  # the cause on the run's page.
  defp stopped_by_words(:machine_lost, _registered, n),
    do: {:whole, in_domain_words(n, fn -> machine_lost(n.work_item) end)}

  defp stopped_by_words({:agent_did_not_start, what, :instance}, _registered, n),
    do: {:one, in_domain_words(n, fn -> unchanged(not_started(what), n.work_item) end)}

  defp stopped_by_words({:agent_did_not_start, what, :workspace}, registered, n),
    do:
      {:then, in_domain_words(n, fn -> not_started(what) end),
       in_domain_words(n, fn ->
         gettext("An admin of %{workspace} can see the cause on the page of run %{run}.",
           workspace: n.workspace,
           run: Run.number_ref(registered.number)
         )
       end)}

  # A cause that names the target reads as a run with no result for a work item with no
  # target.
  defp stopped_by_words({:end_code, code, _place}, _registered, %{
         work_item: %WorkItem{target_path: nil}
       })
       when code in @target_codes,
       do: {:one, @no_result}

  defp stopped_by_words({:end_code, code, place}, registered, n) do
    words =
      in_domain_words(n, fn ->
        end_code_words(code, place, %{
          target: n.target,
          workspace: n.workspace,
          run: Run.number_ref(registered.number),
          stage: n.stage
        })
      end)

    cause = in_domain_words(n, fn -> point_cause(code, words.cause) end)

    case words do
      %{who: :nothing} -> {:one, in_domain_words(n, fn -> unchanged(cause, n.work_item) end)}
      %{who: :admin} -> {:then, cause, in_domain_words(n, fn -> admin_reads(n, registered) end)}
      %{fix: nil} -> {:one, cause}
      %{fix: fix} -> {:then, cause, fix}
    end
  end

  # The cause of an end code as the point says it: a harness that stopped the run reads
  # "The stage stopped: a problem in the harness.", where Explore's tab says "The harness
  # stopped this run."
  defp point_cause("harness_invalid", _cause),
    do: gettext("The stage stopped: a problem in the harness.")

  defp point_cause(_code, cause), do: cause

  defp admin_reads(n, registered),
    do:
      gettext("An admin of %{workspace} can see the cause on the page of run %{run}.",
        workspace: n.workspace,
        run: Run.number_ref(registered.number)
      )

  @doc false
  # end_code_words/3 is what the work item and Explore's tab say of a run that ended with
  # the end code `code` (`stopped_by/2`), at `place`, in the calling process's locale:
  #
  #   * `cause`, one sentence, as Explore's tab shows it;
  #   * `who` acts: `:nothing` for a cause on our side, so nothing in the target needs to
  #     change; `:admin` for a cause an admin of the workspace reads on the run's page;
  #     nil where the code does not say;
  #   * `fix`, what the work item shows after the point, nil for none.
  #
  # `facts` has the work item's `target`, the workspace's name, `workspace`, and the
  # stage's name, `stage`.
  # `push_refused` has causes on several sides; its fix holds only where the workspace's
  # rules refused the work, and says so as a condition.
  @spec end_code_words(String.t(), :instance | :workspace | nil, map) :: %{
          cause: String.t(),
          who: :nothing | :admin | nil,
          fix: String.t() | nil
        }
  def end_code_words(code, place, facts) do
    {cause, who, fix} = end_code_parts(code, place, facts)
    %{cause: cause, who: who, fix: fix}
  end

  defp end_code_parts("push_credential_missing", _place, _facts),
    do:
      {gettext(
         "The stage's work could not be sent, because the stage had no permission to send it."
       ), :nothing, nil}

  defp end_code_parts("push_not_recorded", _place, facts),
    do:
      {gettext("The stage sent its work to %{target}, but the sending was not recorded.",
         target: facts.target
       ), :nothing, nil}

  defp end_code_parts("run_documents_invalid", _place, _facts),
    do: {gettext("The machine could not read the run's settings."), :nothing, nil}

  defp end_code_parts("machine_setup_invalid", place, _facts),
    do:
      {gettext("The machine was not set up for this run."),
       if(place == :instance, do: :nothing, else: :admin), nil}

  defp end_code_parts("target_fetch_failed", _place, facts),
    do: {gettext("The machine could not fetch %{target}.", target: facts.target), nil, nil}

  defp end_code_parts("forge_unreachable", _place, facts),
    do: {gettext("The machine could not reach %{target}.", target: facts.target), nil, nil}

  defp end_code_parts("repository_check_failed", _place, facts),
    do:
      {gettext("A step on the files of %{target} failed on the machine.", target: facts.target),
       nil, nil}

  defp end_code_parts("runtime_install_failed", _place, _facts),
    do: {gettext("The machine could not install the runtime."), nil, nil}

  defp end_code_parts("step_out_of_disk", _place, _facts),
    do: {gettext("A step ran out of disk space."), nil, nil}

  defp end_code_parts("push_scope_refused", _place, _facts),
    do:
      {gettext(
         "The agent changed files that this step may not change, for example a file outside its plan, so the run's work was not sent."
       ), nil, nil}

  defp end_code_parts("push_key_found", _place, _facts),
    do:
      {gettext(
         "The stage's work contains the value of a secret, or is too large to check, so not all of it was sent."
       ), nil, nil}

  defp end_code_parts("history_rewritten", _place, _facts),
    do:
      {gettext(
         "The agent changed the work that the run started from, so the run's work was not sent."
       ), nil, nil}

  defp end_code_parts("push_head_changed", _place, facts),
    do:
      {gettext(
         "%{target} has changes to this work item that Qory Apiary has no record of, so the run's work was not sent.",
         target: facts.target
       ), nil, gettext("Undo those changes in %{target}.", target: facts.target)}

  defp end_code_parts("push_refused", _place, facts),
    do:
      {gettext("%{target} did not allow the run's work.", target: facts.target), nil,
       gettext(
         "Check that the connection for %{target} may change it, for example that no rule in %{target} blocks the change.",
         target: facts.target
       )}

  # Every place that shows this cause also shows Run another round or Run Explore again,
  # so it has no fix.
  defp end_code_parts("harness_invalid", :instance, _facts),
    do: {gettext("The harness stopped this run."), :nothing, nil}

  defp end_code_parts("harness_invalid", _place, _facts),
    do: {gettext("The harness stopped this run."), nil, nil}

  defp not_started(:image),
    do: gettext("The agent did not start, because the machine could not pull the image.")

  defp not_started(:agent), do: gettext("The agent did not start on the machine.")

  # The whole line of a run whose machine stopped responding, with "The stage stopped:"
  # inside it, and that nothing in the work item's target needs to change.
  defp machine_lost(%WorkItem{target_path: target}) when is_binary(target),
    do:
      gettext(
        "The stage stopped: it was lost, because its machine stopped responding. Nothing in %{target} needs to change.",
        target: target
      )

  defp machine_lost(_work_item),
    do: gettext("The stage stopped: it was lost, because its machine stopped responding.")

  # `cause`, then that nothing in the work item's target needs to change; `cause` alone
  # for a work item with no target.
  defp unchanged(cause, %WorkItem{target_path: target}) when is_binary(target),
    do: cause <> " " <> gettext("Nothing in %{target} needs to change.", target: target)

  defp unchanged(cause, _work_item), do: cause

  @doc false
  # failed_build?/2 is whether `run`, a run of the queue, built its target's environment
  # and the build failed, by `registered`, its registered run: a `failed` exit with one of
  # the reasons of a build (`Apiary.Dispatches.RunEnd.build_failures/0`). A run whose build
  # was over before its end recorded its image, so its end is its work's.
  @spec failed_build?(map | nil, DispatchRun.t()) :: boolean
  def failed_build?(
        %{exit_state: "failed", exit_reason: reason},
        %DispatchRun{environment_ref: ref, build_over_at: nil}
      )
      when is_binary(ref),
      do: reason in RunEnd.build_failures()

  def failed_build?(_registered, _run), do: false

  @doc false
  # build_failure/1 is the line of a failed build of a target's environment, by the exit
  # of the run that built it, `build` (`build_run/2`), nil where none is found. Each code
  # of a build (`Apiary.Dispatches.RunEnd.build_failures/0`) has a clause:
  # - the repository's: `:config_missing`, no development container configuration;
  #   `:config_refused`, a configuration the build does not take; `:commands_failed`, a
  #   build command of the configuration failed; `:too_large`, an image too large;
  # - Qory's, `:qory`: a failed step of Qory's, or a missing image to build from;
  # - `:failed`, the line of `prebuild_failed`, a build recorded before the codes above.
  # `Apiary.Stages.StopCauseTest` fails for a code of a build without its clause here.
  @spec build_failure(map | nil) ::
          :config_missing | :config_refused | :commands_failed | :too_large | :qory | :failed
  def build_failure(%{exit_state: "failed", exit_reason: "build_config_missing"}),
    do: :config_missing

  def build_failure(%{exit_state: "failed", exit_reason: "build_config_refused"}),
    do: :config_refused

  def build_failure(%{exit_state: "failed", exit_reason: "build_commands_failed"}),
    do: :commands_failed

  def build_failure(%{exit_state: "failed", exit_reason: "prebuilt_image_too_large"}),
    do: :too_large

  def build_failure(%{exit_state: "failed", exit_reason: "build_platform_failed"}), do: :qory
  def build_failure(%{exit_state: "failed", exit_reason: "environment_image_missing"}), do: :qory
  def build_failure(%{exit_state: "failed", exit_reason: "prebuild_failed"}), do: :failed

  # A failed exit with a code that is no build's, such as an exit that arrived after the
  # build was lost: Qory's line, as a cause that cannot be placed is Qory's.
  def build_failure(%{exit_state: "failed", exit_reason: _code}), do: :qory

  # Qory's line, too, for a build with no failed exit, a loss or a time out, and for no
  # run found.
  def build_failure(_build), do: :qory

  # The end codes qory closes a run with for a cause it knows, each a whole line
  # (`stopped_line/1`); no fix, only running the stage again helps.
  defp end_code("next_session_failed", run, work_item) do
    case Apiary.Stages.ended_after_session_named(run) do
      nil ->
        # The request before the first session failed: no session ran.
        if Apiary.Stages.awaited_first_session?(run) do
          {:whole,
           stopped_line(
             in_default_locale(fn ->
               gettext("its first session did not start.")
             end)
           )}
        else
          {:one, @no_result}
        end

      # A session with no workflow, which the run page names by its number: a session
      # with no session row (each row has a workflow) in a run with no `workflow`.
      {n, nil} ->
        {:whole,
         in_default_locale(fn ->
           capitalised(
             gettext(
               "%{stage} stopped after session %{n}: session %{next} did not start.",
               stage: stage_name(run, work_item),
               n: n,
               next: n + 1
             )
           )
         end)}

      {_n, session} ->
        {:whole,
         in_default_locale(fn ->
           capitalised(
             gettext(
               "%{stage} stopped after the session %{session}: the next session did not start.",
               stage: stage_name(run, work_item),
               session: session
             )
           )
         end)}
    end
  end

  # A run whose end names no output that failed qory's check: the outputs are those the
  # stage declares, which qory checks.
  defp end_code("outputs_invalid", run, work_item) do
    types =
      for %{"type" => type} when is_binary(type) <- stage_outputs(run, work_item), do: type

    {:whole,
     stopped_line(
       in_default_locale(fn ->
         case types do
           [name] ->
             gettext(
               "the output %{name} does not meet its output type.",
               name: name
             )

           [] ->
             gettext("an output does not meet its output type.")

           names ->
             gettext(
               "one of its outputs (%{names}) does not meet its output type.",
               names: Enum.join(names, ", ")
             )
         end
       end)
     )}
  end

  defp end_code("run_api_failed", run, work_item),
    do:
      {:whole,
       in_default_locale(fn ->
         capitalised(
           gettext(
             "%{stage} stopped, because Qory had a fault.",
             stage: stage_name(run, work_item)
           )
         )
       end)}

  # stopped_line/1 is `cause`, a cause that opens in lower case, after "The run stopped:",
  # in the default locale, as one line.
  defp stopped_line(cause),
    do: in_default_locale(fn -> gettext("The run stopped: %{cause}", cause: cause) end)

  # The names of the work item (`names/1`), with the name of the stage the run was in.
  defp stage_names(run, work_item),
    do: work_item |> names() |> Map.put(:stage, stage_name(run, work_item))

  # A line that opens with "the stage", the name `stage_name/2` gives a run placed in no
  # stage, opens with a capital.
  defp capitalised("the stage" <> rest), do: "The stage" <> rest
  defp capitalised(line), do: line

  # The words of `fun` in the default locale (`ApiaryWeb.Lingo.default_locale/0`) whatever
  # the calling process's locale, as the escalation stores them.
  defp in_default_locale(fun),
    do: Gettext.with_locale(ApiaryWeb.Gettext, ApiaryWeb.Lingo.default_locale(), fun)

  # The name of the stage the run was in (`run_stage/2`); "the stage" for a run placed in
  # no stage or no version.
  defp stage_name(run, work_item) do
    case run_stage(run, work_item) do
      %{"name" => name} when is_binary(name) and name != "" -> name
      _none -> "the stage"
    end
  end

  # The outputs the stage the run was in declares (`run_stage/2`); [] for none.
  defp stage_outputs(run, work_item) do
    case run_stage(run, work_item) do
      %{"outputs" => outputs} when is_list(outputs) -> outputs
      _none -> []
    end
  end

  # The stage the run was in, from the process version the run started under, else the
  # workspace's current one; nil for a run placed in no stage. Only the version's document
  # is read.
  defp run_stage(run, work_item) do
    stage_id = run.stage_id || work_item.stage_id

    document =
      case run.process_version_id do
        id when is_binary(id) ->
          Repo.one(from v in Version, where: v.id == ^id, select: v.document)

        nil ->
          Processes.version_for(work_item).document
      end

    document && Processes.stage(document, stage_id)
  end

  # The words of `read_needs_words/1` in `ApiaryWeb.WorkItemComponents`, stored once in
  # English, the fix first: the target is a repository in a software workspace. A person
  # in an organisation cannot edit the forager.yaml of the instance's pool, so that pool's
  # run has "Contact support." in place of the fix.
  defp read_needs(%{code: "read_needs_wall", installed: true}, _work_item, _stage),
    do: {:fix_first, "Contact support.", "This stage only reads, and the machine has no wall."}

  defp read_needs(%{code: "read_needs_wall"}, _work_item, stage),
    do:
      {:fix_first,
       "Ask the admin of your machines to set a wall in forager.yaml, then run #{stage} again.",
       "This stage only reads, and the machine has no wall."}

  defp read_needs(%{code: "read_needs_setup_outside", installed: true}, _work_item, _stage),
    do:
      {:fix_first, "Contact support.",
       "This stage only reads, and the machine runs its setup inside the agent's container."}

  defp read_needs(%{code: "read_needs_setup_outside"}, _work_item, stage),
    do:
      {:fix_first,
       "Ask the admin of your machines to set wall.setup to outside in forager.yaml, or remove it, then run #{stage} again.",
       "This stage only reads, and the machine runs its setup inside the agent's container."}

  defp read_needs(%{code: "read_needs_no_nested_docker"}, work_item, stage) do
    word = Domain.target_noun(Repo.get!(Workspace, work_item.workspace_id))

    {:fix_first,
     "Ask the admin of your machines to choose an image without nested Docker in the #{word}'s environment, then run #{stage} again.",
     "This stage only reads, and its environment image uses nested Docker."}
  end

  defp read_needs(%{code: "read_needs_setup_removed"}, _work_item, stage),
    do:
      {:fix_first, "Run #{stage} again.",
       "The machine did not remove the setup container, so a process in it could still write the files."}

  # What a person does about a run that writes and has no wall, in the stage named
  # `stage`. A person in an organisation cannot edit the forager.yaml of the instance's
  # pool, so that pool's run has "Contact support.".
  defp write_needs(%{installed: installed}, stage) do
    cause = "This stage writes, and the machine has no wall."

    if installed,
      do: {:fix_first, "Contact support.", cause},
      else:
        {:fix_first,
         "Ask the admin of your machines to set a wall in forager.yaml, then run #{stage} again.",
         cause}
  end

  # The words of `ApiaryWeb.HarnessComponents.workflow_gap_words/1`, stored once in
  # English: the target is a repository in a software workspace.
  defp workflow_gap(%{workflow: workflow, source: source}, work_item) do
    missing =
      if workflow,
        do: "The harness has no skill for workflow #{workflow}.",
        else: "The harness has no skill for this workflow."

    case gap_source(source, work_item) do
      nil -> {:one, missing}
      from -> {:then, missing, from}
    end
  end

  defp gap_source({:target, target}, work_item) do
    word = Domain.target_noun(Repo.get!(Workspace, work_item.workspace_id))
    "The harness comes from the harness file at the root of #{word} #{target}."
  end

  defp gap_source({:repository, address, {:stack, stack}}, _work_item),
    do: "The harness comes from #{address}, stack #{stack}."

  defp gap_source({:repository, address, {:path, path}}, _work_item),
    do: "The harness comes from #{address}, folder #{path}."

  defp gap_source({:repository, address, nil}, _work_item),
    do: "The harness comes from #{address}."

  defp gap_source(:section, _work_item), do: "The harness is the workspace's harness."
  defp gap_source(:qory, _work_item), do: "The harness is the Qory harness."
  defp gap_source(nil, _work_item), do: nil

  defp lines(%DispatchRun{end_cause: :run_refused, end_detail: "model_key_missing"}, n),
    do:
      {"The stage did not start, because no model key is set.",
       "Owners and admins of #{n.workspace} add a model key on the set-up step Model."}

  # A run its gateway refused at the start, for the codes `Apiary.Runs.StartRefusal`
  # reads: a run that needs a wall on a machine without one, by where its pool is; one its
  # machine could not start; and two credentials that sign in to one host, as the person
  # knows them. A conflict the lines cannot name reads as a code they do not know.
  defp lines(%DispatchRun{end_cause: :run_refused, end_detail: code} = run, n) do
    case StartRefusal.of(run) do
      :wall_required ->
        wall_required(run, n)

      :internal ->
        {gettext("The stage did not start: its machine could not start it."), support(n)}

      {:credential_conflict, first, second} ->
        credential_conflict(first, second, n)

      nil ->
        unknown("The stage did not start.", code, n)
    end
  end

  # A run held on the build of its target's environment, which failed: the line of the
  # run that built (`build_run/2`), with no fix, so the card asks for another round, which
  # builds again. With no such run, a run lost before a claim registered it, Qory's line.
  defp lines(%DispatchRun{end_cause: :build_failed} = run, n),
    do: {:one, build_failed(build_run(run, n.work_item), n)}

  defp lines(%DispatchRun{end_cause: :harness_unresolved} = run, n),
    do: harness(Repo.get_by(RunHarness, dispatch_run_id: run.id), n)

  defp lines(%DispatchRun{end_cause: :variables_invalid} = run, n), do: variables(run, n)

  # Neither cause can come from a change request, so a work item taken in from one has the
  # bare line.
  defp lines(
         %DispatchRun{end_cause: cause} = run,
         %{work_item: %{source_change_request_id: source}}
       )
       when cause in [:ticket_gone, :inputs_invalid] and is_binary(source) do
    case Apiary.Stages.ended_after_session_named(run) do
      nil ->
        {:one, gettext("The stage did not start.")}

      # A session with no workflow, which the run page names by its number.
      {n, nil} ->
        {:one, gettext("The stage ended after session %{number}.", number: n)}

      {_n, session} ->
        {:one, gettext("The stage ended after the session %{session}.", session: session)}
    end
  end

  # A run of a stage with `shared_run: true` also ends `ticket_gone` or `inputs_invalid`
  # after a session, when the input of its next session cannot be formed
  # (`Apiary.Stages.next_session/2`); `Apiary.Stages.ended_after_session/1` is then the
  # session that ended.
  defp lines(%DispatchRun{end_cause: :ticket_gone} = run, _n) do
    cause =
      case Apiary.Stages.ended_after_session(run) do
        nil ->
          "The stage did not start, because the work item's ticket is no longer in Qory Apiary."

        _session ->
          "The work item's ticket is no longer in Qory Apiary, so the stage stopped partway."
      end

    {cause, "Close the work item, or take the ticket in again."}
  end

  defp lines(%DispatchRun{end_cause: :inputs_invalid} = run, _n) do
    cause =
      case Apiary.Stages.ended_after_session(run) do
        nil ->
          "The stage did not start, because a value in the ticket or the work item breaks a rule for the agent's input, such as its size limit."

        _session ->
          "A value in the ticket or the work item breaks a rule for the agent's input, such as its size limit, so the stage stopped partway."
      end

    {cause,
     "Whoever can edit the ticket where it comes from shortens or corrects it, then takes it in again."}
  end

  defp lines(%DispatchRun{end_cause: :provider_gone}, n),
    do:
      {"The stage did not start, because the model provider of its model choice was removed, or no longer applies to #{n.workspace}.",
       "Owners and admins of #{n.workspace} choose another model provider in Workspace settings › Model."}

  # A run of a stage whose workflows share one run, whose model choices did not fit the
  # one run at its claim. While the fault remains, the fix has the values of the check run
  # again (`Apiary.Stages.shared_models/1`); once it is fixed, or the check finds the other
  # fault, the fix is to run the round again.
  defp lines(%DispatchRun{end_cause: cause} = run, _n)
       when cause in [:model_choice_missing, :too_many_providers, :session_key_missing] do
    {stage, detail} = shared_models(run)

    {shared_models_cause(cause, stage),
     shared_models_fix(cause, named_detail(detail, run), stage)}
  end

  defp lines(%DispatchRun{end_cause: :runtime_unserved}, n),
    do:
      {"The stage did not start, because the chosen model provider no longer serves the chosen runtime.",
       "Owners and admins of #{n.workspace} choose another runtime or model provider in Workspace settings › Model."}

  defp lines(%DispatchRun{end_cause: :key_gone}, n),
    do:
      {"The stage did not start, because the chosen model provider has no key.",
       "Owners and admins of #{n.workspace} choose another provider on the set-up step Model, or add a key to that provider in Organisation settings › Model provider keys."}

  defp lines(%DispatchRun{end_cause: :model_gone}, n),
    do:
      {"The stage did not start, because the model provider has no model for the stage.",
       "Owners and admins of #{n.workspace} choose another model in Workspace settings › Model."}

  defp lines(%DispatchRun{end_cause: :secrets_not_allowed}, n),
    do:
      {"The stage did not start, because its gateway is not allowed to receive the secrets of this stage.",
       support(n)}

  # An Explore run of a work item with no target ended for a destination whose path the
  # templates refuse (`Apiary.Runs.RunCredentials.form_destinations/1`), as that
  # destination is now; without one now, the run ended without a result.
  defp lines(
         %DispatchRun{end_cause: :target_access_gone} = run,
         %{work_item: %WorkItem{target_path: nil}} = n
       ) do
    case Apiary.Runs.RunCredentials.refused_destination(run) do
      {path, _adapter} -> path_refused(%{n | target: path}, nil)
      nil -> {:one, @no_result}
    end
  end

  defp lines(%DispatchRun{end_cause: :target_access_gone} = run, n) do
    case reach(run, n) do
      {:path_refused, title} ->
        path_refused(n, title)

      {_gone, title} ->
        integration = "the integration " <> title

        {"The stage did not start, because #{integration} no longer reaches target #{n.target}.",
         "Owners and admins of #{n.organisation} check #{integration} in Organisation settings › Integrations."}

      nil ->
        {"The stage did not start, because no integration of #{n.organisation} reaches target #{n.target}.",
         "Owners and admins of #{n.organisation} connect one in Organisation settings › Integrations."}
    end
  end

  defp lines(%DispatchRun{end_cause: :write_without_work_item}, _n),
    do:
      {"The stage did not start, because it writes and has no work item to take its branch from.",
       "Contact support."}

  # A run that may not write to the change request a member named for it, or that its
  # work item was taken in from (`Apiary.Dispatches.WritableChanges.unwritable/1`): one
  # line, with no fix, as the page says it (`ApiaryWeb.ChangeRequestListComponents`).
  defp lines(%DispatchRun{end_cause: :change_request_unwritable} = run, _n) do
    in_default_locale(fn ->
      noun =
        run
        |> Apiary.Dispatches.WritableChanges.unwritable()
        |> ChangeRequests.noun()
        |> ApiaryWeb.SourceComponents.change_request()

      {:one, gettext("Qory can't change this %{noun}.", noun: noun)}
    end)
  end

  defp lines(%DispatchRun{end_cause: :shared_access_differs} = run, _n) do
    {stage, detail} = shared_access(run)

    case named_detail(detail, run) do
      {:access, workflow, level, other} ->
        {"The stage did not start, because the workflows of #{stage} mix access levels that cannot share one run. #{workflow} runs with #{level} access, because its harness sets #{level}.",
         shared_access_fix(workflow, other, stage)}

      :access ->
        {"The stage did not start, because the workflows of #{stage} mix access levels that cannot share one run.",
         "Move one of the workflows to a separate stage in Workspace settings › Workflows, then run #{stage} again."}

      nil ->
        {"The stage did not start, because the workflows of #{stage} mix access levels that cannot share one run.",
         "Run #{stage} again."}
    end
  end

  # The ends with no text (`@no_text_ends`, which a test compares with this).
  defp lines(%DispatchRun{end_cause: cause}, n),
    do: unknown("The stage ended before it started.", cause, n)

  # build_failed/2 is why a run stopped whose target's environment was not built, by the
  # exit of the run that built it, `build`, nil for none found (`build_failure/1`). In
  # the words of the workspace's domain, stored once.
  defp build_failed(build, n) do
    in_domain_words(n, fn ->
      case build_failure(build) do
        :config_missing ->
          gettext(
            "The stage did not start, because %{target} has no development container configuration. Add one on its default version, for example .devcontainer/devcontainer.json.",
            target: n.target
          )

        :config_refused ->
          gettext(
            "The stage did not start, because the development container configuration of %{target} asks for something Qory does not build, for example dockerComposeFile. Change it; run %{run}'s log shows what was refused.",
            target: n.target,
            run: Run.number_ref(build)
          )

        :commands_failed ->
          gettext(
            "The stage did not start, because a build command in the development container configuration of %{target} failed. Fix it; run %{run}'s log shows which command and why.",
            target: n.target,
            run: Run.number_ref(build)
          )

        :too_large ->
          gettext(
            "The stage did not start, because the environment image of %{target} is larger than Qory accepts. Make it smaller, for example with a smaller base image in .devcontainer/devcontainer.json, or ask support to accept a larger image.",
            target: n.target
          )

        :failed ->
          gettext(
            "The stage did not start, because the environment for %{target} could not be built. Its development container configuration, for example .devcontainer/devcontainer.json, may need a change; run %{run}'s log shows why.",
            target: n.target,
            run: Run.number_ref(build)
          )

        :qory ->
          gettext(
            "The stage did not start, because Qory could not prepare the environment for target %{target}. Nothing in %{target} needs to change.",
            target: n.target
          )
      end
    end)
  end

  @doc false
  # place/1 is where the pool of the newest dispatch of `run` is: `:instance` for the pool
  # shared with every workspace, else `:workspace`.
  @spec place(DispatchRun.t()) :: :instance | :workspace
  def place(%DispatchRun{} = run) do
    key = place_key(nil, run)
    [key] |> pool_places() |> Map.get(key, :workspace)
  end

  defp wall_required(%DispatchRun{} = run, n) do
    first = gettext("The stage did not start: it needs a wall, and the machine has none.")

    case place(run) do
      :instance ->
        {first, gettext("Contact support.")}

      :workspace ->
        {first,
         gettext(
           "Ask the admin of your machines to set a wall in forager.yaml, then run %{stage} again.",
           stage: n.stage
         )}
    end
  end

  defp credential_conflict({:secret, first}, {:secret, second}, n),
    do:
      {gettext("The stage did not start: %{first} and %{second} sign in to the same host.",
         first: first,
         second: second
       ),
       gettext(
         "Give each its own paths, or remove one, on the Secrets and variables page, then run %{stage} again.",
         stage: n.stage
       )}

  defp credential_conflict({:secret, secret}, other, n),
    do:
      {gettext("The stage did not start: %{secret} signs in to the same host as %{other}.",
         secret: secret,
         other: conflict_other(other)
       ),
       gettext(
         "Change %{secret}'s hosts or paths on the Secrets and variables page, then run %{stage} again.",
         secret: secret,
         stage: n.stage
       )}

  defp conflict_other({:model_key, name}), do: gettext("the model key %{name}", name: name)

  defp conflict_other({:integration, title}),
    do: gettext("the integration %{title}", title: title)

  defp unknown(first, code, n),
    do: {"#{first} Qory Apiary cannot describe the cause (code #{code}).", support(n)}

  # Contact support, with the reference the person can give: the registered run's number,
  # or, for a run that ended before a claim registered it, the work item's number. The
  # run's page has its Run id, which support finds the details by.
  defp support(%{run: %DispatchRun{id: id}} = n) when is_binary(id) do
    case Repo.one(from r in Run.registered(), where: r.dispatch_run_id == ^id, select: r.number) do
      nil -> support(Map.delete(n, :run))
      number -> "Contact support with run #{Run.number_ref(number)}."
    end
  end

  defp support(%{work_item: %WorkItem{number: number}}),
    do: "Contact support with work item ##{number}."

  # How the run reached its target, as the claim's work entry did
  # (`Apiary.Runs.RunCredentials.reach/3`), read when the run ends: the state, and the
  # title of the adapter of the collection the entry comes from; nil for no
  # collection.
  defp reach(run, %{work_item: work_item}) do
    target = %{system: work_item.target_system, path: work_item.target_path}

    case Apiary.Runs.RunCredentials.reach(run, work_item, target) do
      {state, %Node{} = adapter} -> {state, Apiary.Adapters.title(adapter)}
      nil -> nil
    end
  end

  # A target path the access rules do not take, by the first part of it they refuse
  # (`Apiary.Integrations.ApplyTemplates.refused_in/1`).
  defp path_refused(%{target: path} = n, _title) do
    fix = fn without ->
      "Whoever manages #{path} where it is kept renames it without #{without}, or owners and admins of #{n.workspace} remove it on the set-up step Destinations."
    end

    case ApplyTemplates.refused_in(path) do
      {:character, char} ->
        {"The stage did not start, because target #{path} has the character #{shown(char)} in its path, which Qory Apiary does not put in an access rule.",
         fix.("that character")}

      {:sequence, sequence} ->
        words = if sequence == "..", do: "two dots in a row", else: "two slashes in a row"

        {"The stage did not start, because target #{path} has #{words} in its path, which Qory Apiary does not put in an access rule.",
         fix.(words)}

      {:form, form} ->
        words = refused_form(form)

        {"The stage did not start, because target #{path} has #{words} in its path, which Qory Apiary does not put in an access rule.",
         fix.(words)}

      # The path has no refused part, so the adapter's apply items made a path out of
      # the grammar, which the check of its description refuses at its start.
      nil ->
        {"The stage did not start, because Qory Apiary could not grant the stage access to target #{path}.",
         support(n)}
    end
  end

  # The words for a form of a path the access rules do not take
  # (`Apiary.Integrations.ApplyTemplates.refused_in/1`).
  defp refused_form(:dot_segment), do: "a . segment"
  defp refused_form(:edge_slash), do: "a / at the start or end"
  defp refused_form(:semicolon_segment), do: "a segment that starts with ; or .;"

  # A character as a text shows it: in quotes, or a space character by its code point.
  defp shown(<<code::utf8>> = char) do
    if Regex.match?(~r/\A[\x{21}-\x{7E}]\z/u, char),
      do: ~s("#{char}"),
      else: "U+" <> String.pad_leading(Integer.to_string(code, 16), 4, "0")
  end

  # A run variable that breaks its rule, found again from the work item's target as the
  # claim formed it (`Apiary.Dispatches.Handover`).
  defp variables(%DispatchRun{end_detail: "names_" <> count} = run, n),
    do: variables_over(count, run, n, &too_many_names/1)

  defp variables(%DispatchRun{end_detail: "bytes_" <> bytes} = run, n),
    do: variables_over(bytes, run, n, &too_large/1)

  # More secrets with hosts than the run's credentials leave room for
  # (`Apiary.Dispatches.Handover`, `hosts_<count>_<room>`).
  defp variables(%DispatchRun{end_detail: "hosts_" <> _}, _n),
    do:
      {gettext("The stage did not start: it has too many secrets with hosts."),
       gettext("Remove some on the Secrets and variables page.")}

  defp variables(run, n) do
    case variable_rule(run, n) do
      {:system_invalid, target} ->
        {in_domain_words(n, fn ->
           gettext(
             "The stage did not start, because the address of target %{target} is not a host name: use a-z, 0-9, dots and dashes, with no dot at either end and no two dots in a row.",
             target: target.path
           )
         end), in_domain_words(n, fn -> address_fix(reach(run, n), n) end)}

      {:not_a_collection, _target} ->
        {in_domain_words(n, fn ->
           gettext(
             "The stage did not start, because the runs of target %{target} also read a target that its integration does not list.",
             target: n.target
           )
         end), further_fix(n)}

      {:itself, _target} ->
        {in_domain_words(n, fn ->
           gettext(
             "The stage did not start, because target %{target} is among the targets its runs also read.",
             target: n.target
           )
         end), further_fix(n)}

      {:repositories_invalid, _target} ->
        {in_domain_words(n, fn ->
           gettext(
             "The stage did not start, because the list of targets that %{target} also reads is not valid: each entry owner/name, from one owner, none twice, and at most 256 bytes together.",
             target: n.target
           )
         end), further_fix(n)}

      # Another reason of the domain's (`c:Apiary.Lingo.Domain.run_variables/2`), or none.
      _other ->
        rule_broken(n)
    end
  end

  defp rule_broken(n),
    do:
      {in_domain_words(n, fn ->
         gettext("The stage did not start, because one of its variables breaks its rule.")
       end), support(n)}

  # Who corrects an address that is no host name, and where: the integration the run's
  # target is reached through (`reach/2`), by its title when it is known.
  defp address_fix({_state, title}, n),
    do:
      gettext(
        "Owners and admins of %{organisation} check the integration %{integration} in Organisation settings › Integrations.",
        organisation: n.organisation,
        integration: title
      )

  defp address_fix(nil, n),
    do:
      gettext(
        "Owners and admins of %{organisation} check the integration that brings in target %{target} in Organisation settings › Integrations.",
        organisation: n.organisation,
        target: n.target
      )

  # `fun` in English, in the words of the domain of the run's workspace: the text is
  # written once. The software catalogue (`priv/gettext/en@software`) has "repository"
  # where a source string has "target".
  defp in_domain_words(n, fun),
    do: Gettext.with_locale(ApiaryWeb.Gettext, "en@" <> Domain.name(n.workspace_struct), fun)

  defp further_fix(n) do
    in_domain_words(n, fn ->
      gettext(
        "Owners and admins of %{workspace} correct the targets its runs also read, on the page of target %{target}, under Targets.",
        workspace: n.workspace,
        target: n.target
      )
    end)
  end

  # The variables of the run's workspace and target that a run takes no more of: the
  # claim kept their count, or their size in bytes, as the end's detail
  # (`Apiary.Dispatches.Handover`); a detail that is no number reads as a rule broken.
  defp variables_over(number, run, n, words) do
    case Integer.parse(number) do
      {number, ""} when number > 0 ->
        {words.(number), variables_fix(run, n)}

      _none ->
        rule_broken(n)
    end
  end

  # A run with no target, whatever its work item's: the workspace and its organisation
  # alone, as Explore's line chooses (`ApiaryWeb.WorkItemComponents`).
  defp variables_fix(%DispatchRun{target_id: nil, target: target}, n)
       when not is_struct(target, Target),
       do:
         gettext(
           "Owners and admins of %{workspace} remove variables or secrets on the Secrets and variables page of the workspace or its organisation, then run %{stage} again.",
           workspace: n.workspace,
           stage: n.stage
         )

  defp variables_fix(_run, n) do
    in_domain_words(n, fn ->
      gettext(
        "Owners and admins of %{workspace} remove variables or secrets on Secrets and variables of the target, its workspace or its organisation, then run %{stage} again.",
        workspace: n.workspace,
        stage: n.stage
      )
    end)
  end

  defp too_many_names(_count),
    do:
      gettext("The stage did not start: a stage takes at most %{limit} variables and secrets.",
        limit: RunVariables.max_resolved()
      )

  # The size in whole KiB, rounded up, so a size over the limit never reads as the limit.
  defp too_large(bytes),
    do:
      "The stage did not start: its variables take #{div(bytes + 1023, 1024)} KiB, and a stage takes at most #{div(Resolution.max_bytes(), 1024)} KiB."

  # The rule a run variable of the target `run` runs in breaks (`run_target/1`), with the
  # target row it was read from, nil for none: a run without a target, or whose target has
  # no address, has no run variables to break one. As the claim does, the further paths
  # are checked first (`Apiary.Targets.further_collections/2`): `:not_a_collection` or
  # `:itself` where one of them breaks that check.
  defp variable_rule(%DispatchRun{} = run, %{work_item: %WorkItem{}} = n) do
    with %Target{} = target <- run_target(run) do
      found = Repo.one(Target.by_key(n.workspace_struct.id, target))

      picked =
        if found && Domain.paths_label(n.workspace_struct),
          do: Targets.further_repositories(found),
          else: []

      with :ok <- further_collections(found, picked),
           {:ok, _variables} <- Domain.run_variables(n.workspace_struct, target, picked) do
        nil
      else
        {:error, {rule, _n}} when rule in [:not_a_collection, :itself] -> {rule, target}
        {:error, rule} -> {rule, target}
      end
    end
  end

  defp variable_rule(_run, _n), do: nil

  defp further_collections(_found, []), do: :ok

  defp further_collections(%Target{} = found, picked),
    do: Targets.further_collections(found, picked)

  # A harness walk that failed: what Qory Apiary could not read, and why, then the fix.
  defp harness(%RunHarness{} = walk, n) do
    walk = Repo.preload(walk, :failed_adapter)
    source = walk.failed_source || "of #{n.workspace}"

    case harness_reason(walk.failure, walk, n) do
      {:whole, line} -> {:whole, line}
      {:line, cause, fix} -> {cause, fix}
      {reason, fix} -> {"Qory Apiary could not read the harness #{source} (#{reason}).", fix}
    end
  end

  defp harness(nil, n), do: harness(%RunHarness{failure: nil}, n)

  defp harness_reason("no_harness", _walk, n),
    do:
      {in_domain_words(n, fn ->
         gettext("the target has no harness file, and the workspace sets no harness")
       end), "Owners and admins of #{n.workspace} choose a harness on the set-up step Harness."}

  # A harness file with hooks and no `extends`: the fix first, then the cause after
  # "<Stage> stopped:", as one line of plain text.
  defp harness_reason(
         "invalid",
         %RunHarness{
           failure_rule: %{"rule" => "hooks_without_extends", "values" => %{"file" => file}}
         },
         n
       ),
       do:
         {:whole,
          "Add extends: with the workspace's stack to #{file}. #{capitalised(n.stage)} stopped: hooks run only in a harness file that extends a stack."}

  defp harness_reason("invalid", _walk, _n),
    do:
      {"it breaks the harness format",
       "Whoever maintains the harness corrects it where it is kept."}

  # Its host serves the source to no one, and no connection reaches it: a public source
  # is read with no integration, so both are the cause.
  defp harness_reason("not_covered", walk, n) do
    source = walk.failed_source || "the harness of #{n.workspace}"
    subject = walk.failed_source || "The harness of #{n.workspace}"

    {:line,
     "#{subject} is not public, or does not exist, and no connection of #{n.organisation} reaches it.",
     "Owners and admins of #{n.organisation} connect an integration that covers #{source} in Organisation settings › Integrations."}
  end

  defp harness_reason("not_allowed", _walk, n),
    do:
      {"another owner keeps it and has not assigned it to #{n.organisation}",
       "The owner of the harness assigns it to #{n.organisation}."}

  defp harness_reason("scp_form", _walk, n),
    do:
      {"its address isn't https",
       "Owners and admins of #{n.workspace} write it as an https address on the set-up step Harness."}

  defp harness_reason("credential_in_address", _walk, n),
    do:
      {"its address contains a user name or a password",
       "Owners and admins of #{n.workspace} remove them from the address on the set-up step Harness."}

  defp harness_reason("too_many", _walk, _n), do: {:whole, too_many_words(:take_in)}

  defp harness_reason(code, walk, _n) when code in ["assigned_without_token", "assigned_gateway"],
    do: {:whole, harness_token_words(String.to_existing_atom(code), walk.failed_source)}

  defp harness_reason(
         "source_case",
         %RunHarness{failure_rule: %{"values" => %{"canonical" => canonical}}},
         _n
       )
       when is_binary(canonical),
       do: {:whole, source_case_words(canonical)}

  defp harness_reason("source_case", _walk, n),
    do: {:whole, hidden_source_case_words(n.workspace)}

  defp harness_reason(
         "source_moved",
         %RunHarness{failure_rule: %{"values" => %{"canonical" => canonical}}},
         _n
       )
       when is_binary(canonical),
       do: {:whole, source_moved_words(canonical)}

  defp harness_reason("source_moved", _walk, n),
    do: {:whole, hidden_address_words(n.workspace)}

  defp harness_reason("integration_hosts", walk, _n),
    do: {:whole, integration_words(integration_host(walk.failure_rule))}

  # Entries the run configuration cannot take: by the reason, or with the code for a
  # reason with no words.
  defp harness_reason("harness_entries" = code, walk, n) do
    case harness_entries_words(walk.failure_rule, walk.failed_source, n.workspace) do
      nil -> unknown_reason(code, n)
      words -> {:whole, words}
    end
  end

  defp harness_reason("adapter_unavailable", _walk, n),
    do: {"three calls to read it failed", support(n)}

  # The claim's read of the Qory harness, or of the built-in one, failed
  # (`Apiary.Dispatches.Handover`): the words of the run's page, cause first.
  defp harness_reason(
         "ref_missing",
         %RunHarness{failure_rule: %{"values" => %{"builtin" => true} = values}},
         n
       ),
       do:
         {:line,
          in_domain_words(n, fn ->
            gettext(
              "Reading the harness from %{url} failed: the source has no version %{ref}.",
              url: values["url"],
              ref: values["ref"]
            )
          end), "Contact support."}

  defp harness_reason("ref_missing", %RunHarness{failure_rule: %{"values" => values}}, n),
    do:
      {:line,
       in_domain_words(n, fn ->
         gettext("%{url} has no %{ref}.", url: values["url"], ref: values["ref"])
       end),
       in_domain_words(n, fn ->
         gettext("Set a version that exists in the workspace's harness settings.")
       end)}

  defp harness_reason("harness_unreadable", %RunHarness{failure_rule: %{"values" => values}}, n),
    do:
      {:line,
       in_domain_words(n, fn ->
         gettext("Reading the harness from %{url} failed: %{cause}.",
           url: values["url"],
           cause: Qory.cause_words(Qory.cause_of(values["cause"]))
         )
       end), "Run #{n.stage} again later. If it fails again, contact support."}

  defp harness_reason("walk_error", _walk, n),
    do: {"reading the harness stopped on an error in Qory Apiary", support(n)}

  # A run with no workflow, ended when it was queued (`Apiary.Harnesses.WalkJob.queue/2`):
  # the words of the run's page.
  defp harness_reason("many_stacks", _walk, _n),
    do:
      {:whole,
       "No workflow to start: more than one stack has a workflow. Keep the workflow in one stack."}

  defp harness_reason("no_stage_run", _walk, _n),
    do:
      {:whole,
       "No workflow to start: no stage started this run, and no stack has a workflow. Add a workflow to a stack, or start the work item from a stage."}

  defp harness_reason("no_process", _walk, _n),
    do:
      {:whole,
       "No workflow to start: the workspace has no process. Set up a process for the workspace."}

  defp harness_reason("no_first_workflow", _walk, _n),
    do:
      {:whole,
       "No workflow to start: the first stage of the process has no workflow. Add a workflow to that stage."}

  defp harness_reason(code, _walk, n), do: unknown_reason(code, n)

  defp unknown_reason(code, n),
    do:
      {"a failure Qory Apiary has no description for#{if code, do: ", with the code #{code}", else: ""}",
       support(n)}

  # The fixes of a harness walk that failed below end with the action of their surface,
  # `ending`: `:take_in` on the stop cause, taking the work item in again;
  # `{:explore, stage}`, with the name of the first stage of the work item's process, on
  # the Explore tab, whose harness lines all end with running Explore again.

  @doc false
  # harness_token_words/3 is the fix of a walk that failed because the run gets no read
  # token for the assigned private harness source `source`, nil for a hidden harness:
  # `:assigned_without_token`, whose adapter gives one token for its whole grant, and
  # `:assigned_gateway`, on a gateway or a node pool the run's organisation controls
  # (`Apiary.Dispatches.Handover`), ending with `ending`.
  @spec harness_token_words(
          :assigned_without_token | :assigned_gateway,
          String.t() | nil,
          :take_in | {:explore, String.t()}
        ) :: String.t()
  def harness_token_words(code, source, ending \\ :take_in)

  def harness_token_words(_code, nil, :take_in),
    do:
      gettext(
        "Connect an account that can read the workspace's private harness sources to this organisation, then take the work item in again."
      )

  def harness_token_words(_code, nil, {:explore, stage}),
    do:
      gettext(
        "Connect an account that can read the workspace's private harness sources to this organisation, then run %{stage} again.",
        stage: stage
      )

  def harness_token_words(:assigned_without_token, source, :take_in),
    do:
      gettext(
        "Connect an account that can read %{source} to this organisation, then take the work item in again. %{source} is a private harness source, and the access assigned to this organisation gives runs no read token for it.",
        source: source
      )

  def harness_token_words(:assigned_without_token, source, {:explore, stage}),
    do:
      gettext(
        "Connect an account that can read %{source} to this organisation, then run %{stage} again. %{source} is a private harness source, and the access assigned to this organisation gives runs no read token for it.",
        source: source,
        stage: stage
      )

  def harness_token_words(:assigned_gateway, source, :take_in),
    do:
      gettext(
        "Connect an account that can read %{source} to this organisation, then take the work item in again.",
        source: source
      )

  def harness_token_words(:assigned_gateway, source, {:explore, stage}),
    do:
      gettext(
        "Connect an account that can read %{source} to this organisation, then run %{stage} again.",
        source: source,
        stage: stage
      )

  @doc false
  # hidden_source_case_words/2 is the fix of a walk that failed `source_case` for a hidden
  # harness, which shows no address: owners and admins of `workspace` write the sources,
  # ending with `ending`.
  @spec hidden_source_case_words(String.t(), :take_in | {:explore, String.t()}) :: String.t()
  def hidden_source_case_words(workspace, ending \\ :take_in)

  def hidden_source_case_words(workspace, :take_in),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to write the harness sources in the case the system names them, then take the work item in again.",
        workspace: workspace
      )

  def hidden_source_case_words(workspace, {:explore, stage}),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to write the harness sources in the case the system names them, then run %{stage} again.",
        workspace: workspace,
        stage: stage
      )

  @doc false
  # too_many_words/1 is the fix of a walk that failed `too_many`, more entries than a run
  # takes (`Apiary.Harnesses.Walk.max_links/0`): an account of the organisation counts
  # once, and an account through an assignment once for each assigned repository,
  # ending with `ending`.
  @spec too_many_words(:take_in | {:explore, String.t()}) :: String.t()
  def too_many_words(:take_in),
    do:
      gettext(
        "Take the private harness sources from at most %{n} accounts and assigned targets, then take the work item in again.",
        n: Walk.max_links()
      )

  def too_many_words({:explore, stage}),
    do:
      gettext(
        "Take the private harness sources from at most %{n} accounts and assigned targets, then run %{stage} again.",
        n: Walk.max_links(),
        stage: stage
      )

  @doc false
  # harness_entries_words/4 is the fix of a walk that failed `harness_entries` at the
  # claim (`Apiary.Dispatches.Handover`), by the reason in its rule's values, ending with
  # `ending`: `overlap` and `too_many_paths` with the host, or, with none (a hidden
  # harness), what owners and admins of `workspace` do; `path_refused` with `source`, the
  # source the walk kept, or with none the same; `nested_sources` with the host and the
  # two nested sources, or with none the same; `integration_overlap`, which the
  # integration of the host causes, with the host, or with none the integration for the
  # workspace's harness sources. Nil for any other rule.
  @spec harness_entries_words(
          map | nil,
          String.t() | nil,
          String.t(),
          :take_in | {:explore, String.t()}
        ) ::
          String.t() | nil
  def harness_entries_words(rule, source, workspace, ending \\ :take_in)

  def harness_entries_words(
        %{
          "values" => %{
            "reason" => "nested_sources",
            "host" => host,
            "first" => first,
            "second" => second
          }
        },
        _source,
        _ws,
        ending
      )
      when is_binary(host) and is_binary(first) and is_binary(second),
      do: nested_words(host, first, second, ending)

  def harness_entries_words(%{"values" => %{"reason" => reason} = values}, source, ws, ending) do
    entries_words(reason, values["host"], source, ws, ending)
  end

  def harness_entries_words(_rule, _source, _workspace, _ending), do: nil

  defp entries_words("overlap", host, _source, _ws, :take_in) when is_binary(host),
    do:
      gettext(
        "Take the private harness sources on %{host} through one account, then take the work item in again. A run reads each system through one account.",
        host: host
      )

  defp entries_words("overlap", host, _source, _ws, {:explore, stage}) when is_binary(host),
    do:
      gettext(
        "Take the private harness sources on %{host} through one account, then run %{stage} again. A run reads each system through one account.",
        host: host,
        stage: stage
      )

  defp entries_words("overlap", nil, _source, ws, :take_in),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take the private harness sources on each system through one account, then take the work item in again.",
        workspace: ws
      )

  defp entries_words("overlap", nil, _source, ws, {:explore, stage}),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take the private harness sources on each system through one account, then run %{stage} again.",
        workspace: ws,
        stage: stage
      )

  defp entries_words("too_many_paths", host, _source, _ws, :take_in) when is_binary(host),
    do:
      gettext(
        "Take fewer private harness sources from %{host}, then take the work item in again.",
        host: host
      )

  defp entries_words("too_many_paths", host, _source, _ws, {:explore, stage})
       when is_binary(host),
       do:
         gettext("Take fewer private harness sources from %{host}, then run %{stage} again.",
           host: host,
           stage: stage
         )

  defp entries_words("too_many_paths", nil, _source, ws, :take_in),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take fewer private harness sources from one system, then take the work item in again.",
        workspace: ws
      )

  defp entries_words("too_many_paths", nil, _source, ws, {:explore, stage}),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take fewer private harness sources from one system, then run %{stage} again.",
        workspace: ws,
        stage: stage
      )

  defp entries_words("path_refused", _host, source, _ws, :take_in) when is_binary(source),
    do:
      gettext(
        "Write the path of %{source} without spaces or any of * ? # { } // .., then take the work item in again.",
        source: source
      )

  defp entries_words("path_refused", _host, source, _ws, {:explore, stage})
       when is_binary(source),
       do:
         gettext(
           "Write the path of %{source} without spaces or any of * ? # { } // .., then run %{stage} again.",
           source: source,
           stage: stage
         )

  defp entries_words("path_refused", _host, nil, ws, ending),
    do: hidden_address_words(ws, ending)

  defp entries_words("integration_overlap", host, _source, _ws, ending),
    do: integration_words(host, ending)

  defp entries_words("nested_sources", _host, _source, ws, :take_in),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take only one of the nested private harness sources on each system, then take the work item in again.",
        workspace: ws
      )

  defp entries_words("nested_sources", _host, _source, ws, {:explore, stage}),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to take only one of the nested private harness sources on each system, then run %{stage} again.",
        workspace: ws,
        stage: stage
      )

  defp entries_words(_reason, _host, _source, _ws, _ending), do: nil

  defp nested_words(host, first, second, :take_in),
    do:
      gettext(
        "Take only one of %{first} and %{second}, which nest on %{host}, then take the work item in again.",
        first: first,
        second: second,
        host: host
      )

  defp nested_words(host, first, second, {:explore, stage}),
    do:
      gettext(
        "Take only one of %{first} and %{second}, which nest on %{host}, then run %{stage} again.",
        first: first,
        second: second,
        host: host,
        stage: stage
      )

  @doc false
  # hidden_address_words/2 is the fix of a walk whose harness source addresses need
  # correcting, for a hidden harness or a rule with no address: what owners and admins of
  # `workspace` do, ending with `ending`.
  @spec hidden_address_words(String.t(), :take_in | {:explore, String.t()}) :: String.t()
  def hidden_address_words(workspace, ending \\ :take_in)

  def hidden_address_words(workspace, :take_in),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to correct the harness source addresses, then take the work item in again.",
        workspace: workspace
      )

  def hidden_address_words(workspace, {:explore, stage}),
    do:
      gettext(
        "Ask an owner or admin of %{workspace} to correct the harness source addresses, then run %{stage} again.",
        workspace: workspace,
        stage: stage
      )

  @doc false
  # integration_host/1 is the host in the values of the rule `rule`, nil for none.
  @spec integration_host(map | nil) :: String.t() | nil
  def integration_host(%{"values" => %{"host" => host}}) when is_binary(host), do: host
  def integration_host(_rule), do: nil

  @doc false
  # integration_words/2 is the fix of a walk whose harness sources the integration of
  # `host` gives the run no token for as they are, nil for a hidden harness or a rule with
  # no host, ending with `ending`: an overlap the adapter's items cause (`harness_entries`,
  # `integration_overlap`), and an item the run's harness entry drops
  # (`integration_hosts`).
  @spec integration_words(String.t() | nil, :take_in | {:explore, String.t()}) :: String.t()
  def integration_words(host, ending \\ :take_in)

  def integration_words(host, :take_in) when is_binary(host),
    do:
      gettext(
        "Ask your Qory Apiary admin to update the %{host} integration, then take the work item in again.",
        host: host
      )

  def integration_words(host, {:explore, stage}) when is_binary(host),
    do:
      gettext(
        "Ask your Qory Apiary admin to update the %{host} integration, then run %{stage} again.",
        host: host,
        stage: stage
      )

  def integration_words(nil, :take_in),
    do:
      gettext(
        "Ask your Qory Apiary admin to update the integration for this workspace's harness sources, then take the work item in again."
      )

  def integration_words(nil, {:explore, stage}),
    do:
      gettext(
        "Ask your Qory Apiary admin to update the integration for this workspace's harness sources, then run %{stage} again.",
        stage: stage
      )

  @doc false
  # source_moved_words/2 is the fix of a walk that failed `source_moved`: a harness source
  # whose address is not the current one of its repository, `canonical`, ending with
  # `ending`. The run's page and its stop cause show the same words.
  @spec source_moved_words(String.t(), :take_in | {:explore, String.t()}) :: String.t()
  def source_moved_words(canonical, ending \\ :take_in)

  def source_moved_words(canonical, :take_in),
    do:
      gettext(
        "Write the harness source as %{canonical}, its current address on the system, then take the work item in again.",
        canonical: canonical
      )

  def source_moved_words(canonical, {:explore, stage}),
    do:
      gettext(
        "Write the harness source as %{canonical}, its current address on the system, then run %{stage} again.",
        canonical: canonical,
        stage: stage
      )

  @doc false
  # source_case_words/2 is the fix of a walk that failed `source_case`: a harness source
  # written in another letter case than the forge names it, `canonical`, ending with
  # `ending`. The run's page and its stop cause show the same words.
  @spec source_case_words(String.t(), :take_in | {:explore, String.t()}) :: String.t()
  def source_case_words(canonical, ending \\ :take_in)

  def source_case_words(canonical, :take_in),
    do:
      gettext(
        "Write the harness source as %{canonical}, the case the system names it in, then take the work item in again.",
        canonical: canonical
      )

  def source_case_words(canonical, {:explore, stage}),
    do:
      gettext(
        "Write the harness source as %{canonical}, the case the system names it in, then run %{stage} again.",
        canonical: canonical,
        stage: stage
      )

  ## Names

  # The name of the stage of `run`, a run whose stage's workflows would run with access
  # levels that one run cannot have, and the difference as the run's harness resolves the
  # levels (`Apiary.Stages.shared_access/1`); nil where the levels fit one run.
  defp shared_access(%DispatchRun{} = run) do
    case Apiary.Stages.shared_access(run) do
      {:error, %{stage: stage, detail: detail}} ->
        {stage, detail}

      :ok ->
        stage =
          run.process_version_id &&
            Apiary.Processes.stage(
              Apiary.Processes.get_version!(run.process_version_id),
              run.stage_id
            )

        {(stage && stage["name"]) || "the stage", nil}
    end
  end

  defp shared_models(%DispatchRun{} = run) do
    case Apiary.Stages.shared_models(run) do
      {:error, %{stage: stage, detail: detail}} -> {stage, detail}
      :ok -> {elem(shared_access(run), 0), nil}
    end
  end

  defp shared_models_cause(:model_choice_missing, stage),
    do:
      "The stage did not start, because a workflow of #{stage} had no model, and that workflow's runtime could not use the provider that the stage would start on."

  defp shared_models_cause(:session_key_missing, stage),
    do:
      "The stage did not start, because a workflow of #{stage} would run on a provider that has no key for the stage, or on a second API of a provider that an earlier workflow uses."

  defp shared_models_cause(:too_many_providers, stage),
    do:
      "The stage did not start, because the workflows of #{stage} used more than 6 model providers."

  defp shared_models_fix(
         :model_choice_missing,
         {:model_choice_missing, workflow, runtime, provider},
         _stage
       ),
       do:
         "Choose a model for #{workflow}. Without one, it runs on #{runtime}, and this stage can start on #{provider}, which #{runtime} cannot use."

  defp shared_models_fix(:too_many_providers, {:too_many_providers, count, providers}, _stage),
    do:
      "Use at most 6 model providers in one stage. Its workflows use #{count}: #{Enum.join(providers, ", ")}."

  defp shared_models_fix(:session_key_missing, {:session_key_missing, :machine, first}, _stage),
    do:
      "Choose a model for #{first}, or remove the model choices of the later workflows. Without a model, #{first} runs on the machine's local model provider credential, so later workflows get no model provider credential."

  defp shared_models_fix(
         :session_key_missing,
         {:session_key_missing, :no_key, workflow, provider},
         _stage
       ),
       do:
         "Add a model key to #{provider}, or choose a model of another provider for #{workflow}. #{provider} has no model key."

  defp shared_models_fix(
         :session_key_missing,
         {:session_key_missing, :other_api, workflow, api, provider, earlier},
         _stage
       ),
       do:
         "Choose a model for #{workflow} that uses the #{api} API of #{provider}, as #{earlier} does, or a model of another provider. One run uses one API of each provider."

  defp shared_models_fix(_cause, _fixed_or_other, stage), do: "Run #{stage} again."

  @doc false
  # named_detail/2 is `detail` of a shared run's check (`Apiary.Stages.shared_access/1`,
  # `Apiary.Stages.shared_models/1`) with each workflow's id replaced by its name in the
  # workspace of `run` (`Apiary.Stages.workflow_name/2`); any other value as it is.
  @spec named_detail(term, term) :: term
  def named_detail(detail, %DispatchRun{workspace_id: id}) when is_tuple(detail) do
    names =
      case id && Repo.get(Workspace, id) do
        %Workspace{} = workspace -> Apiary.Stages.workflow_names(workspace)
        nil -> %{}
      end

    name = &Apiary.Stages.workflow_name(names, &1)

    case detail do
      {:access, workflow, level, other} ->
        {:access, name.(workflow), level, other}

      {:model_choice_missing, workflow, runtime, provider} ->
        {:model_choice_missing, name.(workflow), runtime, provider}

      {:session_key_missing, :machine, first} ->
        {:session_key_missing, :machine, name.(first)}

      {:session_key_missing, :no_key, workflow, provider} ->
        {:session_key_missing, :no_key, name.(workflow), provider}

      {:session_key_missing, :other_api, workflow, api, provider, earlier} ->
        {:session_key_missing, :other_api, name.(workflow), api, provider, name.(earlier)}

      other ->
        other
    end
  end

  def named_detail(detail, _run), do: detail

  # The fix for a run whose stage's workflows would run with access levels that one run
  # cannot have, because the harness sets `workflow` a lower level than `other`, the level
  # another workflow of the stage runs with.
  defp shared_access_fix(workflow, other, stage),
    do:
      "Move #{workflow} to a separate stage in Workspace settings › Workflows, or ask whoever keeps the harness to give it #{other} access, then run #{stage} again."

  # The work item with the target columns of the target `run` runs in
  # (`dispatch_runs.target_id`, or the loaded `target`), none for a run with none: each
  # run of a stage after Explore runs in one target of its work item, which the words
  # name.
  defp at_run_target(%WorkItem{} = work_item, %DispatchRun{} = run) do
    target = run_target(run)

    %{
      work_item
      | target_collection_external_ref: target && target.collection_external_ref,
        target_system: target && target.system,
        target_path: target && target.path
    }
  end

  defp at_run_target(work_item, _run), do: work_item

  # The target `run` runs in (`dispatch_runs.target_id`, or the loaded `target`), nil for
  # none.
  defp run_target(%DispatchRun{target: %Target{} = target}), do: target
  defp run_target(%DispatchRun{target_id: id}) when is_binary(id), do: Repo.get(Target, id)
  defp run_target(%DispatchRun{}), do: nil

  defp names(%WorkItem{} = work_item) do
    workspace = Repo.get!(Workspace, work_item.workspace_id)
    organisation = Repo.get!(Organisation, work_item.organisation_id)

    %{
      work_item: work_item,
      workspace_struct: workspace,
      workspace: workspace.name,
      organisation: organisation.name,
      target: work_item.target_path || "of the work item"
    }
  end
end

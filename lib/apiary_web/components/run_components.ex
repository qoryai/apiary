defmodule ApiaryWeb.RunComponents do
  @moduledoc """
  The components the runs list, the run page and Network access share: the run
  state badge and the state's mark in a row, durations and times that tick in the
  browser, the key and value strip, label chips, the alive indicator, what a list of runs
  adds to `CoreComponents`' list controls (a Filter menu section's options, the rail of
  targets, the pager; docs/ui.md, Lists), a target's one notation, the runs table and the
  preview beside it, the filter chips the Activity page keeps, tabs, the connection row
  with its reason, the connections tables (the content of Network access, with a row's
  Allow and Deny icons and its host's copy icon) and the new-items pill.

  Everything rendered here is a field of an event or a count of events; what the record
  lacks reads "n/a". Event data is untrusted: it is only ever interpolated, never `raw/1`.

  A connection is the record, and what the policy made of it is not: on an instance
  without `security` the pages pass `security={false}`, and a connection says what
  Forager reported, allowed or denied, the host, the tool and the outcome, with no rule, no
  mode and no rule action. The components do not ask `Apiary.Features` themselves: the
  page asks with its scope and says so.

  Times tick in the browser (`docs/ui.md`): every `<time data-tick=…>` is re-rendered once
  a second by the `Ticker` hook's one interval (`assets/js/hooks/ticker.js`), in the same
  words the server rendered, so the server never re-renders for a clock. The browser's
  clock is never trusted: every ticking element carries the server's now at render
  (`data-now`), the hook learns its offset from the server from it, and counts on the
  server's time.
  """
  use Phoenix.Component
  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText
  import ApiaryWeb.ExternalText, only: [external_text: 1]

  import ApiaryWeb.CoreComponents, only: [avatar: 1, badge: 1, mono: 1, term: 1]
  import QoryUI.Core, only: [button: 1, icon: 1, notice: 1]

  alias ApiaryWeb.Format
  # Called by its full name below: `PolicyComponents` imports this module.
  alias ApiaryWeb.PolicyComponents
  alias ApiaryWeb.TranscriptComponents
  alias ApiaryWeb.VariablesWords

  alias Apiary.Runs
  alias Apiary.Dispatches.{Dispatch, Queued}
  alias Apiary.Harnesses.WorkflowGap
  alias Apiary.Runs.Cancel
  alias Apiary.Runs.Run
  alias Apiary.Runs.RunApi
  alias Phoenix.LiveView.JS

  @at_least_tip gettext_noop(
                  "Elapsed at the last heartbeat. The clock stops counting when heartbeats stop."
                )

  # Where an element sits in a translated sentence: the binding's value, which `spliced/1`
  # cuts the sentence at. It never reaches the page.
  @hole "\u0000"

  # The run API's rule, which heads of `shown_host/2` and `reason_kind/1` match on. A
  # function head cannot call `RunApi.rule/0`, so the rule is set here at compile time.
  @run_api_rule RunApi.rule()

  ## Run state

  @doc """
  The badge of a run's state, one word, mark and colour for each of the six states.
  `quiet_for` (seconds since the last heartbeat, set by the server once it
  is over one interval) turns a running badge amber and adds the note beside it.
  """
  attr :state, :string, required: true, values: Apiary.Runs.Run.shown_states()
  attr :exit_code, :integer, default: nil, doc: "after Failed when not 0 and not -1"
  attr :signal, :string, default: nil, doc: "shown instead of the exit code"
  attr :quiet_for, :integer, default: nil
  attr :quiet_since, :any, default: nil, doc: "the last heartbeat, so the seconds tick"
  attr :interval, :integer, default: nil, doc: "heartbeat_interval_seconds, for the tooltip"
  attr :note, :boolean, default: true, doc: "false drops the amber note, for tight rows"
  attr :class, :any, default: nil

  def run_state(assigns) do
    assigns = assign(assigns, :state, state_name(assigns.state))
    quiet? = assigns.state == "running" and is_integer(assigns.quiet_for)

    assigns =
      assigns
      |> assign(:quiet?, quiet?)
      |> assign(:color, state_color(assigns.state, quiet?))
      |> assign(:glyph, state_glyph(assigns.state))
      |> assign(:code, exit_word(with_shown_signal(assigns)))

    ~H"""
    <span class={["inline-flex items-center gap-2 align-middle", @class]}>
      <.badge
        color={@color}
        class={[
          "q-state",
          @state in ["pending", "queued"] && "q-state-pending",
          @state == "running" && !@quiet? && "q-state-running"
        ]}
      >
        <.icon :if={@glyph} name={@glyph} class="size-3" />
        <i :if={!@glyph} aria-hidden="true"></i>
        <span>{state_label(@state)}</span>
        <span :if={@code} class="font-mono text-[11px]">{@code}</span>
      </.badge>
      <span
        :if={@quiet? && @note}
        class="q-quiet tooltip q-tip-wide"
        tabindex="0"
        data-tip={quiet_tip(@interval)}
      >
        <.icon name="hero-exclamation-triangle-micro" class="size-3" />
        <.spliced text={gettext("No heartbeat for %{duration}", duration: hole())}>
          <time
            :if={@quiet_since}
            data-tick="seconds"
            data-time-zone={Format.time_zone()}
            data-since={iso(@quiet_since)}
            data-now={iso(DateTime.utc_now())}
            aria-live="off"
            class="tabular-nums"
          >{format_seconds(@quiet_for)}</time>
          <span :if={!@quiet_since} class="tabular-nums">{format_seconds(@quiet_for)}</span>
        </.spliced>
        <span class="sr-only">. {quiet_tip(@interval)}</span>
      </span>
    </span>
    """
  end

  # A state's name as a string.
  defp state_name(state) when is_atom(state) and not is_nil(state), do: Atom.to_string(state)
  defp state_name(state), do: state

  @doc """
  The word of a state, as the badge says it, for its name as a string or an atom, and the
  word of `cancelling`, the state filter's state of a cancelling run
  (`ApiaryWeb.RunCancelComponents.cancelling?/1`).
  """
  @spec state_label(String.t() | atom()) :: String.t()
  def state_label(state) do
    case state_name(state) do
      "queued" -> gettext("Queued")
      "pending" -> gettext("Pending")
      "running" -> gettext("Running")
      "cancelling" -> gettext("Cancelling")
      "completed" -> gettext("Completed")
      "failed" -> gettext("Failed")
      "cancelled" -> gettext("Cancelled")
      "lost" -> gettext("Lost")
      "paused" -> gettext("Stopped")
    end
  end

  @doc """
  `state_label/1`, where a failed run that stopped on a fault in Qory (`qory_paused`,
  Apiary.Stages.StopCause.paused_condition/0) reads "Stopped", as a paused run does.
  """
  @spec state_label(String.t() | atom(), boolean) :: String.t()
  def state_label(state, true) do
    if state_name(state) == "failed", do: state_label("paused"), else: state_label(state)
  end

  def state_label(state, _qory_paused), do: state_label(state)

  # An end reason as the contract has it: a lower-case letter, then lower-case letters, digits
  # and _, up to 64 characters.
  @reason_code ~r/\A[a-z][a-z0-9_]{0,63}\z/

  # The refusal codes of a check of the run's settings on the machine
  # (`refusal_cause/1`).
  @settings_checks Apiary.Runs.StartRefusal.settings_checks()

  # The names Forager gave three of its own reasons before `stopped`,
  # `credential_check_unreachable` and `credential_check_invalid`. It writes them no more, and
  # no starter can send them; exits stored with them read as the new names.
  @earlier_reasons %{
    "run_ended_at_issuer" => "stopped",
    "issuer_unreachable" => "credential_check_unreachable",
    "issuer_answer_invalid" => "credential_check_invalid"
  }

  @doc """
  Why the run ended, in words: the one line the run page's header and rail say after the
  state, its timeline's last item and the runs list's preview. `run` is a run or an exit:
  its `reason`, and `state` when it has one, as a string or an atom.

  Forager's reasons have these words, none naming who or what ended the run:
  "time limit reached", "permission to run expired",
  "stopped, no outcome given", "interrupted", "stopped responding", "end unknown",
  "events refused", "couldn't check whether the run may go on: no answer". A reason stored
  under its earlier name reads as the new one. A run whose starter sent its outcome with
  no state, stored as cancelled and `stopped`, reads "the starter gave no outcome".
  `workflow_not_in_harness`, which qory gives when the harness it composed for the run
  has no skill for the run's workflow, reads two sentences: "The run's harness has no
  skill for the workflow triage-an-issue.", then where the harness came from, such as
  "The harness is the Qory harness.", none for a hidden harness. They need the run's
  run of the queue with its harness walk and work item loaded, as
  `Apiary.Runs.Record.fetch_run/2` loads them; without them the first sentence reads "the
  run's workflow". qory's four codes for a read-only run it closed read
  "read-only run with no wall", "setup runs inside the agent's container", "image has
  nested Docker" and "setup container not removed". `write_needs_wall`, which it gives a
  run that writes on a machine with no wall, reads "write run with no wall".
  `superseded`, of a run that ended while it waited, as its work item left its stage or its
  event cleared, reads "no longer needed". Any other
  code is the one the run's starter gave, shown as given with spaces for underscores:
  `no_longer_needed` reads "no longer needed".

  A run refused at its start is given as `%{refused: code}`, the code of its
  `dev.qory.run.refused`, an earlier name read as the new one. A code of a check of the
  run's settings on the machine (`refusal_cause/1`) reads "The run's settings did not pass
  a check on the machine (image_unknown).", `engine_unreachable` "The machine could not
  check an earlier run's container (engine_unreachable).", any other code "did not start"
  and the code, and no code "did not start". A run the fold stored as refused (`Apiary.Runs.Run.refused?/1`),
  failed with no exit and the refusal's code as its reason, reads the same.

  A run a node pool's claim registered whose machine never started it reads its cause
  (`start_words/1`): "No machine was made: <the starter's reason>.", "The pool did not
  start a machine within 10 minutes.", "The machine stopped before it started the run.",
  and, for a run lost with its run code never redeemed, "The machine did not start the run
  within 15 minutes of the request."

  A run of the queue that ended before its handover because of a fault, such as a harness
  that could not be read, reads "The run did not start."; the run page has the cause under
  "How it ended".

  A run that failed as its agent ended it with the verdict `escalate`, and that has no
  reason, reads "Add NAME to <target>'s variables." where that verdict asks for variables
  (`escalate_variables`), else the first point of that verdict as the agent wrote it, where
  `Apiary.Runs.Record.fetch_run/2` loaded it (`escalate_point`).

  Nil when there is no reason, for `run_closed`, and for a value that is no code.
  """
  @spec reason_words(map()) :: String.t() | nil
  def reason_words(%Run{} = run) do
    cond do
      words = start_words(run) -> words
      Run.refused?(run) -> refusal_words(run.reason)
      true -> given_words(run)
    end
  end

  def reason_words(%{refused: code}), do: refusal_words(code)
  def reason_words(run), do: given_words(run)

  # Why a run never started, as its cause line, for a run a node pool's claim registered
  # (`Apiary.Runs.Run.start_failure`). A release reads with the starter's reason, through the secret
  # filter (`Apiary.SecretLogFilter.filter_text/1`), shown as a text an external system
  # sent (`Apiary.ExternalText.line/1`) and its one closing full stop
  # left out for the sentence's, from the run's dispatch when it is loaded and still has it; without it, the run reads as refused, "did not
  # start: machine_not_made". A run lost through a gateway that never attached it, whose
  # run code was never redeemed, did not start within the code's 15 minutes
  # (`Apiary.Runs.RunCode.ttl_seconds/0`). A run that ended before its handover because of
  # a fault says only that it did not start. Nil for any other run.
  defp start_words(%Run{start_failure: "machine_not_made", dispatch: %Dispatch{} = dispatch})
       when is_binary(dispatch.release_reason),
       do:
         gettext("No machine was made: %{reason}.",
           reason:
             dispatch.release_reason
             |> Apiary.SecretLogFilter.filter_text()
             |> Apiary.ExternalText.line()
             |> String.replace_suffix(".", "")
         )

  defp start_words(%Run{start_failure: "lease_lapsed"}),
    do: gettext("The pool did not start a machine within 10 minutes.")

  defp start_words(%Run{start_failure: "machine_stopped"}),
    do: gettext("The machine stopped before it started the run.")

  defp start_words(
         %Run{state: "lost", attached_at: nil, exited_at: nil, outcome_state: nil} = run
       )
       when not is_nil(run.run_code_expires_at) and is_nil(run.run_code_public_key),
       do: gettext("The machine did not start the run within 15 minutes of the request.")

  defp start_words(%Run{reason: reason} = run) do
    if Run.refused?(run) and reason in Queued.not_started(),
      do: gettext("The run did not start.")
  end

  defp refusal_words(code) do
    case refusal_code(code) do
      nil -> gettext("did not start")
      code -> refusal_sentence(code, code)
    end
  end

  # The words of a refusal with `code`, `shown` in the place of the code.
  defp refusal_sentence(code, shown) do
    case refusal_cause(code) do
      :settings_check ->
        gettext("The run's settings did not pass a check on the machine (%{code}).",
          code: shown
        )

      :engine_unreachable ->
        gettext("The machine could not check an earlier run's container (%{code}).",
          code: shown
        )

      nil ->
        gettext("did not start: %{code}", code: shown)
    end
  end

  @doc """
  The cause a refusal's code has words for: `:settings_check`, a check of the run's
  settings on the machine, for the codes of `#{inspect(@settings_checks)}`;
  `:engine_unreachable` for `engine_unreachable`, the machine's check of an earlier run's
  container; nil for any other code, which reads "did not start" and the code.
  """
  @spec refusal_cause(String.t()) :: :settings_check | :engine_unreachable | nil
  def refusal_cause(code) when code in @settings_checks, do: :settings_check
  def refusal_cause("engine_unreachable"), do: :engine_unreachable
  def refusal_cause(_code), do: nil

  # An outcome its starter sent with no state, stored as cancelled with the reason `stopped`
  # (`Apiary.Runs.Outcome`), which no starter may give itself.
  defp given_words(%{outcome_state: "cancelled", outcome_reason: "stopped"}),
    do: gettext("the starter gave no outcome")

  # The starter's end under the earlier name came with no outcome, whatever the state the
  # exit said.
  defp given_words(%{reason: "run_ended_at_issuer"}), do: gettext("stopped, no outcome given")

  # The run of a member who handed the work item back ends with the reason of the next
  # clause.
  defp given_words(%{reason: "released", member_since: %DateTime{}}), do: gettext("handed back")

  # The run of a member whose work item another person freed (`Apiary.Runs.Run.freed?/1`),
  # by that person's name, which the page set.
  defp given_words(%{reason: nil, freed_by: name}) when is_binary(name),
    do: gettext("freed by %{person}", person: name)

  # A run its starter released after a workspace's queue handed it over, which Qory
  # recorded as cancelled with the reason `released`, no outcome given
  # (`Apiary.Runs.Fold.settle/1`), reads "the starter released it". An outcome after it
  # decides the state and the reason. Of the `factory` feature, which the documentation
  # leaves out.
  defp given_words(%{reason: "released", released_at: %DateTime{}, outcome_state: nil}),
    do: gettext("the starter released it")

  # The run's harness had no skill for the run's workflow: the workflow and where the
  # harness came from, read from the run of the queue the caller loaded
  # (`Apiary.Harnesses.WorkflowGap.preload/1`), else the sentence with neither.
  defp given_words(%{reason: "workflow_not_in_harness"} = run) do
    facts = WorkflowGap.of_run(run) || %{workflow: nil, source: nil}
    ApiaryWeb.HarnessComponents.workflow_gap_words(facts)
  end

  defp given_words(%{reason: reason} = run) when is_binary(reason) do
    if reason =~ @reason_code, do: words_of(Map.get(@earlier_reasons, reason, reason), run)
  end

  # A run that failed as its agent ended it with the verdict `escalate` reads the variables
  # that verdict asks a person to add, where it asks for some (`ApiaryWeb.VariablesWords`),
  # else the first point of that verdict, loaded with the run (`Apiary.Runs.Record`),
  # through the secret filter and shown as a run's report (`Apiary.ExternalText.line/1`).
  defp given_words(%{reason: nil, escalate_variables: %{names: names, target: target}}),
    do: names |> VariablesWords.line(target, nil) |> plain_text()

  defp given_words(%{reason: nil, escalate_point: point}) when is_binary(point),
    do: point |> Apiary.SecretLogFilter.filter_text() |> Apiary.ExternalText.line()

  # The lost-run check ended a run for its silence (`silenced_at`): its machine stopped
  # responding, as an exit `session_lost` says it.
  defp given_words(%{reason: nil, state: "lost", silenced_at: %DateTime{}}),
    do: words_of("session_lost", nil)

  defp given_words(_run), do: nil

  @doc """
  A run's end reason as the run page's header and rail show it, `reason_words/1` in a span,
  with the refusal's code of a run that did not start in mono, as the timeline's item has
  it: "The run's settings did not pass a check on the machine (`image_unknown`)." A run
  whose verdict asks for variables reads "Add NAME to <target>'s variables.", the
  target's name a link to its Variables tab in `scope`'s workspace. Nothing when there is
  no reason.
  """
  attr :run, :map, required: true
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :scope, :any, default: nil, doc: "the reader's scope, for the link to the target"

  def end_reason(
        %{run: %{reason: nil, escalate_variables: %{names: names, target: target}}} = assigns
      ) do
    path =
      case assigns.scope do
        %{organisation: %{} = organisation, workspace: %{} = workspace} ->
          VariablesWords.path(organisation, workspace, target)

        _none ->
          nil
      end

    assigns = assign(assigns, line: VariablesWords.line(names, target, path))

    ~H"""
    <span id={@id} class={@class}><.rich text={@line} /></span>
    """
  end

  def end_reason(assigns) do
    code = shown_refusal_code(assigns.run)

    {before, rest} =
      if code,
        do: split_at_hole(refusal_sentence(code, hole())),
        else: {reason_words(assigns.run), ""}

    assigns = assign(assigns, before: before, code: code, rest: rest)

    ~H"""
    <span :if={@before} id={@id} class={@class}>{@before}<span
      :if={@code}
      class="font-mono"
    >{@code}</span>{@rest}</span>
    """
  end

  @doc """
  The refusal's code a run's end reason shows in place of words (`end_reason/1`): the code
  of a run refused at its start (`Apiary.Runs.Run.refused?/1`) whose machine did not fail
  to start it (`start_words/1`). Nil for any other run, and for a reason that is no code.
  """
  @spec shown_refusal_code(Run.t()) :: String.t() | nil
  def shown_refusal_code(%Run{} = run) do
    if Run.refused?(run) and is_nil(start_words(run)), do: refusal_code(run.reason)
  end

  @doc """
  The code of a `dev.qory.run.refused` as the run page shows it, an earlier name read as the
  new one: `image_unknown`, and `stopped` for `run_ended_at_issuer`. Nil for a value that is
  no code.
  """
  @spec refusal_code(term()) :: String.t() | nil
  def refusal_code(code) when is_binary(code) do
    if code =~ @reason_code, do: Map.get(@earlier_reasons, code, code)
  end

  def refusal_code(_code), do: nil

  defp words_of("timeout", _run), do: gettext("time limit reached")

  defp words_of("credential_expired", _run), do: gettext("permission to run expired")

  # Forager writes `stopped` only with cancelled, when the starter gave no outcome; beside an
  # outcome it says only that the run was stopped.
  defp words_of("stopped", run) do
    if state_name(Map.get(run, :state)) in ~w(completed failed),
      do: gettext("stopped"),
      else: gettext("stopped, no outcome given")
  end

  # Forager writes `interrupted` only with cancelled, for a session's run stopped where it was
  # started (a Ctrl-C, or a signal to `qory run`).
  defp words_of("interrupted", _run), do: gettext("interrupted")
  defp words_of("session_lost", _run), do: gettext("machine stopped responding")
  defp words_of("gateway_lost", _run), do: gettext("end unknown")
  defp words_of("batch_refused", _run), do: gettext("events refused")

  defp words_of("credential_check_unreachable", _run),
    do: gettext("couldn't check whether the run may go on: no answer")

  defp words_of("credential_check_invalid", _run),
    do: gettext("couldn't check whether the run may go on: unreadable answer")

  # qory closes a run of a read-only workflow with one of these four, before a session joins
  # it (`Apiary.Runs.ReadNeeds`). The work item has the fix.
  defp words_of("read_needs_wall", _run), do: gettext("read-only run with no wall")

  defp words_of("read_needs_setup_outside", _run),
    do: gettext("setup runs inside the agent's container")

  defp words_of("read_needs_no_nested_docker", _run), do: gettext("image has nested Docker")
  defp words_of("read_needs_setup_removed", _run), do: gettext("setup container not removed")

  # qory closes a run that writes with this one when the machine has no wall
  # (`Apiary.Runs.WriteNeeds`). The work item has the fix.
  defp words_of("write_needs_wall", _run), do: gettext("write run with no wall")

  # A run that builds its environment image fails with one of these
  # (`Apiary.Dispatches.RunEnd.build_failures/0`); `prebuild_failed` is the code of builds
  # recorded before the four codes that say on whose side the cause is.
  defp words_of("build_config_missing", _run),
    do: gettext("no development container configuration")

  defp words_of("build_config_refused", _run),
    do: gettext("development container configuration not accepted")

  defp words_of("build_commands_failed", _run), do: gettext("a build command failed")
  defp words_of("build_platform_failed", _run), do: gettext("environment could not be prepared")
  defp words_of("prebuild_failed", _run), do: gettext("environment image build failed")

  defp words_of("prebuilt_image_too_large", _run), do: gettext("environment image too large")

  defp words_of("environment_image_missing", _run), do: gettext("image to build from not found")

  # A run that stopped before its agent started: Forager's `no_session`, and its codes of
  # a failed pull of an image.
  defp words_of("no_session", _run), do: gettext("agent did not start")
  defp words_of("image_registry_unreachable", _run), do: gettext("image registry not reachable")
  defp words_of("image_access_denied", _run), do: gettext("no access to the image")
  defp words_of("image_rate_limited", _run), do: gettext("too many image pulls")
  defp words_of("image_missing", _run), do: gettext("image not found")

  # qory closes a run with one of these end codes for a cause it knows. The work item says
  # the cause and the fix (`Apiary.Stages.StopCause.end_code_words/3`).
  defp words_of("push_credential_missing", _run), do: gettext("work could not be sent")
  defp words_of("push_not_recorded", _run), do: gettext("sent work not recorded")
  defp words_of("run_documents_invalid", _run), do: gettext("run settings could not be read")
  defp words_of("machine_setup_invalid", _run), do: gettext("machine not set up for the run")
  defp words_of("target_fetch_failed", _run), do: gettext("target could not be fetched")
  defp words_of("forge_unreachable", _run), do: gettext("target not reachable")

  defp words_of("repository_check_failed", _run),
    do: gettext("a step on the target's files failed")

  defp words_of("runtime_install_failed", _run), do: gettext("runtime could not be installed")
  defp words_of("step_out_of_disk", _run), do: gettext("a step ran out of disk space")
  defp words_of("push_scope_refused", _run), do: gettext("files changed outside the plan")
  defp words_of("push_key_found", _run), do: gettext("work contains a secret")
  defp words_of("history_rewritten", _run), do: gettext("earlier work changed")
  defp words_of("push_head_changed", _run), do: gettext("changed outside the run")
  defp words_of("push_refused", _run), do: gettext("target did not allow the work")
  defp words_of("harness_invalid", _run), do: gettext("harness stopped the run")

  defp words_of("outputs_invalid", _run),
    do: gettext("an output does not meet its output type")

  defp words_of("run_api_failed", _run), do: gettext("lost contact")

  # A paused run's gateway ended it at its model keys' limit, or as the provider refused a
  # key that the run still has or whose sign-in is renewing
  # (`Apiary.Runs.Run.paused_states/0`). A run whose every key the provider refused is
  # stored failed and reads Stopped (`Apiary.Stages.StopCause.paused_condition/0`).
  defp words_of("model_key_limit", _run), do: gettext("usage limit")

  defp words_of(reason, _run) when reason in ~w(model_key_switch model_key_unauthorized),
    do: gettext("key not valid")

  # A run that ended while it waited, as its work item left the stage or its event is open
  # no more (`Apiary.Dispatches.end_waiting/2`).
  defp words_of("superseded", _run), do: gettext("no longer needed")
  defp words_of("run_closed", _run), do: nil
  defp words_of(code, _run), do: String.replace(code, "_", " ")

  # A translated sentence with one element in it. `text` is the sentence, translated with the
  # element's binding set to `hole/0`; the slot is rendered where the binding stood.
  attr :text, :string, required: true
  slot :inner_block, required: true

  defp spliced(assigns) do
    {before, rest} = split_at_hole(assigns.text)
    assigns = assign(assigns, before: before, rest: rest)

    ~H"{@before}{render_slot(@inner_block)}{@rest}"
  end

  defp split_at_hole(text) do
    case String.split(text, @hole, parts: 2) do
      [before, rest] -> {before, rest}
      [before] -> {before, ""}
    end
  end

  defp hole, do: @hole

  defp state_color("running", true), do: "warning"
  defp state_color("running", false), do: "info"
  defp state_color("completed", _), do: "success"
  defp state_color("failed", _), do: "error"
  defp state_color("lost", _), do: "warning"
  defp state_color(_state, _), do: "neutral"

  defp state_glyph("completed"), do: "hero-check-micro"
  defp state_glyph("failed"), do: "hero-x-mark-micro"
  defp state_glyph("cancelled"), do: "hero-stop-micro"
  defp state_glyph("lost"), do: "hero-signal-slash-micro"
  defp state_glyph("paused"), do: "hero-stop-micro"
  defp state_glyph(_state), do: nil

  defp exit_word(%{state: "failed", signal: signal}) when is_binary(signal), do: signal

  defp exit_word(%{state: "failed", exit_code: code})
       when is_integer(code) and code not in [0, -1],
       do: gettext("exit %{code}", code: code)

  defp exit_word(_assigns), do: nil

  @doc """
  The signal that ended a run, shown as a text an external system sent is
  (`Apiary.ExternalText.present/1`): nil where the run's report gave none, or one with
  nothing left to show, or only whitespace, which is no signal, so the run's exit code is
  said instead.
  """
  @spec shown_signal(map) :: String.t() | nil
  def shown_signal(run), do: Apiary.ExternalText.present(Map.get(run, :signal))

  # The run, or a component's assigns, with its signal as a page shows it
  # (`shown_signal/1`), so that the clauses that say a signal say it, and one that is none
  # gives way to those of the exit code.
  defp with_shown_signal(%{} = run), do: Map.put(run, :signal, shown_signal(run))
  defp with_shown_signal(run), do: run

  defp quiet_tip(interval) when is_integer(interval) do
    gettext(
      "Heartbeats are due every %{interval}. After %{silence} of silence the run is marked lost.",
      interval: format_seconds(interval),
      silence: format_seconds(interval * 3)
    )
  end

  defp quiet_tip(_interval),
    do: gettext("Heartbeats have stopped. After three missed intervals the run is marked lost.")

  # What `Apiary.Runs.Liveness` holds a run to when it announced no interval, and its bounds.
  @default_beat 30
  @max_beat 3600

  @doc """
  The seconds a running run has been quiet for, or nil: set once the workspace has heard
  no heartbeat for more than one interval. The server decides this, never the browser, and
  by the rule of `Apiary.Runs.Liveness`: silence is measured on the server's clock from
  when the last heartbeat counts as heard, or, for a run that has not beaten yet, from when
  the workspace first heard of it; a run that announced no valid interval is held to 30
  seconds.
  """
  # A run that a member has (`Apiary.Runs.Run.member?/1`) sends nothing, and is never quiet.
  def quiet_for(run, now \\ DateTime.utc_now())

  def quiet_for(%{member_since: %DateTime{}}, _now), do: nil

  def quiet_for(%{state: "running"} = run, now) do
    case heard_at(run) do
      %DateTime{} = at ->
        seconds = DateTime.diff(now, at, :second)
        if seconds > beat(run), do: seconds

      nil ->
        nil
    end
  end

  def quiet_for(_run, _now), do: nil

  @doc "When the server last heard the run is alive: its last heartbeat, else its first event."
  def heard_at(run), do: Map.get(run, :last_heartbeat_at) || Map.get(run, :inserted_at)

  @doc """
  The heartbeat interval the run is held to, in seconds: the one its registration stated,
  or for a run through a gateway its attach, else its heartbeats', within bounds, else 30.
  """
  def beat(run) do
    case Map.get(run, :registration_interval_seconds) || Map.get(run, :attach_interval_seconds) ||
           Map.get(run, :heartbeat_interval_seconds) do
      interval when is_integer(interval) -> interval |> max(1) |> min(@max_beat)
      _ -> @default_beat
    end
  end

  @doc """
  What a running run's clock counts from, `{elapsed_seconds, elapsed_at}`: Forager's
  `elapsed_seconds` of its last heartbeat and the server time that heartbeat counts as heard;
  before the first heartbeat, zero at the moment the workspace first heard of the run.
  Never Forager's `started_at`: its clock may be anywhere.
  """
  # A run that a member has counts from the take, as nothing reports a heartbeat for it.
  def elapsed(%{member_since: %DateTime{} = at}), do: {0, at}

  def elapsed(%{last_heartbeat_at: %DateTime{} = at, elapsed_seconds: seconds})
      when is_integer(seconds),
      do: {seconds, at}

  def elapsed(%{inserted_at: %DateTime{} = at}), do: {0, at}
  def elapsed(_run), do: {nil, nil}

  ## The time columns

  @doc """
  The legend over a list of rows whose right-hand values sit in two columns (`.q-tc1`,
  `.q-tc2`), wide enough for the rail to stand beside them; `app.css` shows it from 1280 px.
  """
  attr :first, :string, required: true
  attr :second, :string, required: true

  def time_legend(assigns) do
    ~H"""
    <div class="q-tlegend" aria-hidden="true">
      <span class="q-tc1">{@first}</span>
      <span class="q-tc2">{@second}</span>
    </div>
    """
  end

  ## Duration

  @doc """
  A duration. `ms` for what has ended; `elapsed_seconds` with `elapsed_at` (the server time
  at which that value was true, see `elapsed/1`) for a clock that counts in the browser;
  `at_least_seconds` for a run whose heartbeats stopped. Nothing given: "n/a".
  """
  attr :id, :string, default: nil
  attr :ms, :integer, default: nil
  attr :elapsed_seconds, :integer, default: nil
  attr :elapsed_at, :any, default: nil, doc: "the server time at which elapsed_seconds was true"
  attr :running_since, :any, default: nil, doc: "deprecated and ignored: Forager's clock"
  attr :at_least_seconds, :integer, default: nil
  attr :precise, :boolean, default: false, doc: "tenths of a second under a minute, for tools"
  attr :so_far, :boolean, default: false, doc: "the run header adds the words"
  attr :class, :any, default: nil

  def duration(%{ms: ms} = assigns) when is_integer(ms) do
    ~H"""
    <span id={@id} class={["tabular-nums", @class]}>{format_duration_ms(@ms, @precise)}</span>
    """
  end

  def duration(%{elapsed_seconds: seconds, elapsed_at: %DateTime{}} = assigns)
      when is_integer(seconds) do
    assigns = assign(assigns, :now, DateTime.utc_now())

    ~H"""
    <span class={["tabular-nums", @class]}>
      <time
        id={@id}
        phx-hook={@id && "Ticker"}
        data-tick="duration"
        data-time-zone={Format.time_zone()}
        data-base={@elapsed_seconds}
        data-since={iso(@elapsed_at)}
        data-now={iso(@now)}
        aria-live="off"
      >{format_seconds(@elapsed_seconds + max(DateTime.diff(@now, @elapsed_at, :second), 0))}</time>
      <small :if={@so_far} class="text-xs text-faint">{gettext("so far")}</small>
    </span>
    """
  end

  def duration(%{at_least_seconds: seconds} = assigns) when is_integer(seconds) do
    assigns = assign(assigns, :tip, Gettext.gettext(ApiaryWeb.Gettext, @at_least_tip))

    ~H"""
    <span
      id={@id}
      class={["tooltip tooltip-left q-tip-wide tabular-nums", @class]}
      tabindex="0"
      data-tip={@tip}
    >
      {gettext("at least %{duration}", duration: format_seconds(@at_least_seconds))}<span class="sr-only">. {@tip}</span>
    </span>
    """
  end

  def duration(assigns) do
    ~H"""
    <span id={@id} class={["text-faint", @class]}>{gettext("n/a")}</span>
    """
  end

  @doc "\"41 ms\", \"48 s\" (or \"3.4 s\" when precise), \"6 m 51 s\", \"1 h 00 m\"."
  def format_duration_ms(ms, precise \\ false)
  def format_duration_ms(ms, _precise) when ms < 1000, do: gettext("%{ms} ms", ms: ms)

  def format_duration_ms(ms, true) when ms < 60_000,
    do: gettext("%{seconds} s", seconds: Format.number(ms / 1000, digits: 1))

  def format_duration_ms(ms, _precise), do: format_seconds(div(ms, 1000))

  @doc "\"48 s\", \"6 m 51 s\", \"1 h 00 m\"."
  def format_seconds(seconds) when seconds < 60,
    do: gettext("%{seconds} s", seconds: max(seconds, 0))

  def format_seconds(seconds) when seconds < 3600,
    do:
      gettext("%{minutes} m %{seconds} s",
        minutes: div(seconds, 60),
        seconds: pad(rem(seconds, 60))
      )

  def format_seconds(seconds),
    do:
      gettext("%{hours} h %{minutes} m",
        hours: div(seconds, 3600),
        minutes: pad(div(rem(seconds, 3600), 60))
      )

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  ## Relative time and the offset

  @doc """
  A time across runs: relative up to yesterday ("2 minutes ago", "Yesterday, 16:40"), then
  "17 Sept, 09:30" (`ApiaryWeb.Format.relative/2`). `clock` gives "Today, 14:02:11"
  (`ApiaryWeb.Format.clock/2`). The full time with its zone is the `title`.
  """
  attr :id, :string, default: nil
  attr :at, :any, required: true
  attr :format, :string, default: "relative", values: ~w(relative clock)
  attr :class, :any, default: nil

  def relative_time(%{at: %DateTime{}} = assigns) do
    ~H"""
    <time
      id={@id}
      phx-hook={@id && "Ticker"}
      datetime={iso(@at)}
      data-tick={@format}
      data-time-zone={Format.time_zone()}
      data-now={iso(DateTime.utc_now())}
      title={Format.datetime(@at, seconds: true, zone: true)}
      aria-live="off"
      class={["tabular-nums", @class]}
    >{if @format == "clock", do: Format.clock(@at), else: Format.relative(@at)}</time>
    """
  end

  def relative_time(assigns) do
    ~H"""
    <span id={@id} class={["text-faint", @class]}>{gettext("n/a")}</span>
    """
  end

  @doc """
  The words the browser's clocks tick in (`assets/js/hooks/ticker.js`), in the reader's
  language, so the script holds none: every "N seconds ago" up to a minute, every "N
  minutes ago" up to an hour and every "N hours ago" up to a day of 25 hours, as
  `ApiaryWeb.Format.ago/2` writes them; the templates of `format_seconds/1` and of the
  days. The dates and times themselves the script formats with `Intl.DateTimeFormat`, in
  the locale and the time zone of `ApiaryWeb.Format`, which the root layout puts on the
  body beside these.
  """
  def clock_words do
    %{
      justNow: gettext("Just now"),
      secondsAgo: for(n <- 0..59, do: Format.ago(n, :second)),
      minutesAgo: for(n <- 0..59, do: Format.ago(n, :minute)),
      # Up to 24: the day summer time ends has 25 hours.
      hoursAgo: for(n <- 0..24, do: Format.ago(n, :hour)),
      today: gettext("Today, %{time}", time: "%{time}"),
      yesterday: gettext("Yesterday, %{time}", time: "%{time}"),
      seconds: gettext("%{seconds} s", seconds: "%{seconds}"),
      minutesSeconds:
        gettext("%{minutes} m %{seconds} s", minutes: "%{minutes}", seconds: "%{seconds}"),
      hoursMinutes: gettext("%{hours} h %{minutes} m", hours: "%{hours}", minutes: "%{minutes}")
    }
  end

  @doc """
  An event's time inside a run, as an offset from `run.started`: "+0:08.1", "+1:02:08"
  past an hour, "before start" for an event timed before it (the ping).
  """
  attr :at, :any, required: true
  attr :from, :any, required: true
  attr :class, :any, default: nil

  def offset(assigns) do
    ~H"""
    <span
      class={["font-mono text-[11.5px] text-faint tabular-nums whitespace-nowrap", @class]}
      title={Format.datetime(@at, milliseconds: true, zone: true)}
    >{format_offset(@at, @from)}</span>
    """
  end

  @doc """
  An event's time inside a run, as the run page's **Run** list shows it: a `<time>`, as a
  step's clock is, of the time of day to the second, "22:14:29", in the same face as
  `offset/1`, with the date and time to the millisecond in its title.
  """
  attr :at, :any, required: true
  attr :class, :any, default: nil

  def event_time(assigns) do
    ~H"""
    <time
      datetime={match?(%DateTime{}, @at) && DateTime.to_iso8601(@at)}
      class={["font-mono text-[11.5px] text-faint tabular-nums whitespace-nowrap", @class]}
      title={Format.datetime(@at, milliseconds: true, zone: true)}
    >{Format.time(@at, seconds: true)}</time>
    """
  end

  @doc false
  def format_offset(%DateTime{} = at, %DateTime{} = from) do
    ms = DateTime.diff(at, from, :millisecond)

    cond do
      ms < 0 ->
        gettext("before start")

      ms >= 3_600_000 ->
        s = div(ms, 1000)
        "+#{div(s, 3600)}:#{pad(div(rem(s, 3600), 60))}:#{pad(rem(s, 60))}"

      true ->
        tenths = div(ms, 100)
        "+#{div(tenths, 600)}:#{pad(div(rem(tenths, 600), 10))}.#{rem(tenths, 10)}"
    end
  end

  def format_offset(_at, _from), do: gettext("n/a")

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(_at), do: nil

  ## Key and value strip

  @doc "The run header's facts as one bordered object."
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def kvs(assigns) do
    ~H"""
    <dl id={@id} class={["q-kvs", @class]}>{render_slot(@inner_block)}</dl>
    """
  end

  attr :label, :string, required: true
  attr :tip, :string, default: nil, doc: "turns the label into a term hover"
  attr :mono, :boolean, default: false
  attr :title, :string, default: nil, doc: "the full value, when the cell may truncate it"
  attr :class, :any, default: nil
  slot :inner_block, required: true
  slot :sub, doc: "a faint second value on the same line"

  def kv(assigns) do
    ~H"""
    <div class={["q-kv", @class]}>
      <dt>
        <.term :if={@tip} word={@label} standard={@tip} class="q-tip-wide tooltip-right" />
        <span :if={!@tip}>{@label}</span>
      </dt>
      <dd class={@mono && "font-mono !text-[12.5px]"} title={@title}>
        {render_slot(@inner_block)}
        <small :if={@sub != []} class="font-mono">{render_slot(@sub)}</small>
      </dd>
    </div>
    """
  end

  ## Label chip

  @doc """
  One label of a run: the key on a tinted ground, the value beside it, each shown as a
  text an external system sent is (`Apiary.ExternalText.line/1`).
  """
  attr :key, :string, required: true
  attr :value, :string, required: true
  attr :navigate, :string, default: nil

  def label_chip(assigns) do
    value = Apiary.ExternalText.line(assigns.value)
    assigns = assign(assigns, value: value, shown: middle(value, 32))

    ~H"""
    <.link :if={@navigate} navigate={@navigate} class="q-label q-label-link" title={@value}>
      <i><.external_text text={@key} /></i><b><bdi>{@shown}</bdi></b>
    </.link>
    <span :if={!@navigate} class="q-label" title={@value}><i><.external_text text={@key} /></i><b><bdi>{@shown}</bdi></b></span>
    """
  end

  @doc """
  A run's labels in the record's order: first the labels that name a target in the
  workspace's domain (`Apiary.Lingo.Domain.target_labels/1`), then the rest by name.
  """
  def ordered_labels(%{} = labels, workspace) do
    keys = Apiary.Lingo.Domain.target_labels(workspace)
    first = for key <- keys, value = labels[key], do: {key, value}
    first ++ (labels |> Map.drop(keys) |> Enum.sort())
  end

  def ordered_labels(_labels, _workspace), do: []

  @doc "Cuts a long value in the middle: both ends tell more than the start alone."
  def middle(value, max) when is_binary(value) do
    if String.length(value) <= max do
      value
    else
      head = div(max - 1, 2)
      tail = max - 1 - head
      String.slice(value, 0, head) <> "…" <> String.slice(value, -tail, tail)
    end
  end

  def middle(value, _max), do: value

  # `middle/2` of a text Forager sent, as a row shows it (`shown_sent/1`).
  defp shown_middle(value, max), do: value |> shown_sent() |> middle(max)

  @doc "A run's `public_id` short: `rn_` and its first eight characters."
  def short_id(public_id) when is_binary(public_id), do: String.slice(public_id, 0, 11)
  def short_id(_public_id), do: gettext("n/a")

  ## A run's title

  @doc """
  A run's name: "Run" and its number ("Run 14"), whether or not it gave a title. Every page
  that names a run calls it this; the title it gave, when it gave one, is
  `shown_run_title/1`.
  """
  def run_title(run), do: gettext("Run %{run}", run: run.number)

  @doc "The title a run gave in its `about`, as sent, or nil when it gave none."
  def given_title(%{about_title: title}) when is_binary(title) and title != "", do: title
  def given_title(_run), do: nil

  @doc """
  The title a run gave (`given_title/1`), shown as a text an external system sent is
  (`Apiary.ExternalText.present/1`): plain text, for a tooltip, a label or a page's title.
  Nil where it gave none, or one with nothing left to show, or only whitespace, which is
  no title.
  """
  @spec shown_run_title(map) :: String.t() | nil
  def shown_run_title(run), do: Apiary.ExternalText.present(given_title(run))

  @doc """
  A run's name in a row, as markup: "Run" and its number (`run_title/1`), whether or not it
  gave a title. A tooltip takes the title it gave, `shown_run_title/1`, as plain text.
  """
  attr :run, :map, required: true

  def run_name(assigns) do
    ~H"""
    {run_title(@run)}
    """
  end

  @doc """
  What a run is about in one line of a list, as text: its kind (`about_kind/3`), then its
  first two subjects, each its type and ref as given ("incident INC-5"), then how many
  more there are, joined by " · "; nil when it gave neither a kind nor a subject. The
  kind and the subjects are shown as a text an external system sent is
  (`Apiary.ExternalText.line/1`), and a kind with nothing left to show is none. `limit`
  is how many subjects are named; `names` and `workflow` as for `about_kind/3`.
  """
  def about_line(run, limit \\ 2, names \\ %{}, workflow \\ nil) do
    case about_parts(run, limit, names, workflow) do
      [] -> nil
      parts -> parts |> Enum.map(&part_text/1) |> Enum.join(" · ")
    end
  end

  @doc """
  The kind a page shows for `run`: the workflow's name where the kind is the id of a
  workflow that `names` names (the workspace's names, Apiary.Stages.workflow_names/1),
  else the kind as the run sent it. nil for none.

  The kind a run of several workflows sent is its first workflow, for its whole life, so
  `workflow`, the id of the one it runs now, or ran last (`Apiary.Runs.workflow/2`), is
  shown in its place. A run that sent no kind shows none, but for one that a member has or
  had, which sends nothing.
  """
  def about_kind(run, names, workflow \\ nil) do
    kind = Map.get(run, :about_kind)
    kind = if workflow && (kind || Run.member?(run)), do: workflow, else: kind
    if is_binary(kind), do: Apiary.Stages.workflow_name(names, kind)
  end

  # The kind as `{:kind, kind}`, each subject as `{:subject, subject}`, the "+N more" as text.
  defp about_parts(run, limit, names, workflow) do
    subjects = Map.get(run, :about_subjects) || []
    more = length(subjects) - limit

    [Apiary.ExternalText.line(about_kind(run, names, workflow))]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.map(&{:kind, &1})
    |> Kernel.++(Enum.map(Enum.take(subjects, limit), &{:subject, &1}))
    |> Kernel.++(if(more > 0, do: [more_text(more)], else: []))
  end

  defp part_text({:kind, kind}), do: kind
  defp part_text({:subject, subject}), do: subject_words(subject)
  defp part_text(text), do: text

  @doc """
  A subject in words, as text: its type and ref as given, "incident INC-5", for a
  tooltip, shown as a text an external system sent is (`Apiary.ExternalText.line/1`).
  Qory Apiary knows no subject types, so neither is mapped or translated.
  `subject_name/1` is the same words as markup.
  """
  def subject_words(subject),
    do: Apiary.ExternalText.line("#{subject["type"]} #{subject["ref"]}")

  @doc """
  A subject in words, as markup: its type and its ref, each isolated in a `<bdi>`
  (`ApiaryWeb.ExternalText.external_text/1`), so a bidirectional character in one (U+202E,
  say) reorders neither the other nor the words around them.
  """
  attr :subject, :map, required: true

  def subject_name(assigns) do
    ~H"""
    <.external_text text={@subject["type"]} /> <.external_text text={@subject["ref"]} />
    """
  end

  @doc """
  The tooltip of a subject's link: its title and the host its url leads to, as the url
  parses, "Login redirects to a blank page · tracker.example.com", or the host alone. A
  subject whose url may not be a link (`ApiaryWeb.CoreComponents.external_url?/1`) has its
  title alone, or nil. Plain text: a tooltip holds no markup. Both are shown as a text
  an external system sent is (`Apiary.ExternalText.present/1`), and one with nothing
  left to show, or only whitespace, is none.
  """
  def subject_tip(subject) do
    url = subject["url"]
    host = if ApiaryWeb.CoreComponents.external_url?(url), do: URI.parse(url).host

    shown =
      [subject["title"], host]
      |> Enum.map(&Apiary.ExternalText.present/1)
      |> Enum.reject(&is_nil/1)

    case shown do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  defp more_text(n),
    do: ngettext("+%{number} more", "+%{number} more", n, number: Format.number(n))

  ## Alive indicator

  @doc """
  The line at the right of a run's title: whether the record is still being written, and
  when it last was. Ticking text is not a live region; the page's announcer says the change.
  """
  attr :id, :string, default: "run-alive"
  attr :state, :string, required: true
  attr :last_heartbeat_at, :any, default: nil
  attr :last_event_at, :any, default: nil
  attr :interval, :integer, default: nil
  attr :quiet, :boolean, default: false

  attr :run, :any,
    default: nil,
    doc: "the run, for the sentences of the ended states and the count of a quiet run"

  attr :class, :any, default: nil

  def alive(assigns) do
    since = assigns.last_heartbeat_at || assigns.last_event_at

    # `quiet_for/2` counts from `heard_at/1`, so a quiet run with no heartbeat counts from
    # when the workspace first heard of it, whatever its events.
    quiet_since = (assigns.run && heard_at(assigns.run)) || since
    assigns = assign(assigns, since: since, quiet_since: quiet_since)

    ~H"""
    <span
      id={@id}
      role="status"
      aria-live="off"
      class={["q-alive", @state == "running" && @quiet && "q-alive-amber", @class]}
    >
      <%= cond do %>
        <% @state == "running" and @quiet and @quiet_since -> %>
          <span class="q-dot" aria-hidden="true"></span>
          <span class="tooltip tooltip-left q-tip-wide" tabindex="0" data-tip={quiet_tip(@interval)}>
            <.spliced text={gettext("No heartbeat for %{duration}", duration: hole())}>
              <.seconds_since at={@quiet_since} />
            </.spliced><span class="sr-only">. {quiet_tip(@interval)}</span>
          </span>
        <% @state == "running" and @since -> %>
          <span class="q-dot q-ripple" aria-hidden="true"></span>
          <span class="q-alive-on">
            <.spliced text={
              if is_nil(@last_heartbeat_at),
                do: gettext("Alive, last event %{duration} ago", duration: hole()),
                else: gettext("Alive, %{duration} ago", duration: hole())
            }>
              <.seconds_since at={@since} />
            </.spliced>
          </span>
          <span class="q-alive-off">{gettext("Reconnecting")}</span>
        <% @state == "running" -> %>
          <span>{gettext("Alive")}</span>
        <% true -> %>
          <span>{outcome_sentence(@run) ||
            ended_sentence(state_name(@state), with_shown_signal(@run))}</span>
      <% end %>
    </span>
    """
  end

  attr :at, :any, required: true

  defp seconds_since(assigns) do
    assigns = assign(assigns, :now, DateTime.utc_now())

    ~H"""
    <time
      data-tick="seconds"
      data-time-zone={Format.time_zone()}
      data-since={iso(@at)}
      data-now={iso(@now)}
      aria-live="off"
      class="tabular-nums"
    >{format_seconds(max(DateTime.diff(@now, @at, :second), 0))}</time>
    """
  end

  @doc """
  The sentence of a run whose state is its starter's outcome and differs from what its exit
  said (`Apiary.Runs.Run.outcome_differs?/1`): the outcome's state, then what the runtime
  did. "Succeeded, as its starter said; the runtime exited 1"; with a signal, "Failed, as
  its starter said; the runtime ended with SIGKILL"; before any exit, "Cancelled, as its
  starter said; the runtime has not exited yet"; an exit with no code, "...; the
  runtime's exit was not recorded". A run refused at its start (`refused_at`) never
  started a runtime: it says the outcome's state alone, "Succeeded, as its starter said". Nil for an outcome sent with no state, stored as cancelled with the
  reason `stopped`: the starter said no state, and the run reads as any cancelled run, its
  reason "the starter gave no outcome" (`reason_words/1`). Nil for any other run, which
  reads as it always has.
  """
  @spec outcome_sentence(map() | nil) :: String.t() | nil
  def outcome_sentence(%{outcome_state: "cancelled", outcome_reason: "stopped"}), do: nil

  def outcome_sentence(%{outcome_state: state} = run) when is_binary(state) do
    if Run.outcome_differs?(run), do: outcome_sentence(state, runtime_exit(run))
  end

  def outcome_sentence(_run), do: nil

  # What the runtime did, as the outcome's sentence says it; nothing for a run refused at
  # its start, which never started one.
  defp runtime_exit(run) do
    if not is_nil(Map.get(run, :refused_at)),
      do: :no_runtime,
      else: exit_of(with_shown_signal(run))
  end

  defp exit_of(%{exited_at: nil}), do: :running

  defp exit_of(%{signal: signal}) when is_binary(signal), do: {:signal, signal}

  defp exit_of(%{exit_code: code}) when is_integer(code) and code != -1,
    do: {:code, code}

  defp exit_of(_run), do: :not_recorded

  defp outcome_sentence("succeeded", :no_runtime), do: gettext("Succeeded, as its starter said")
  defp outcome_sentence("failed", :no_runtime), do: gettext("Failed, as its starter said")
  defp outcome_sentence("cancelled", :no_runtime), do: gettext("Cancelled, as its starter said")

  defp outcome_sentence("succeeded", {:code, code}),
    do: gettext("Succeeded, as its starter said; the runtime exited %{code}", code: code)

  defp outcome_sentence("failed", {:code, code}),
    do: gettext("Failed, as its starter said; the runtime exited %{code}", code: code)

  defp outcome_sentence("cancelled", {:code, code}),
    do: gettext("Cancelled, as its starter said; the runtime exited %{code}", code: code)

  defp outcome_sentence("succeeded", {:signal, signal}),
    do:
      gettext("Succeeded, as its starter said; the runtime ended with %{signal}", signal: signal)

  defp outcome_sentence("failed", {:signal, signal}),
    do: gettext("Failed, as its starter said; the runtime ended with %{signal}", signal: signal)

  defp outcome_sentence("cancelled", {:signal, signal}),
    do:
      gettext("Cancelled, as its starter said; the runtime ended with %{signal}", signal: signal)

  defp outcome_sentence("succeeded", :running),
    do: gettext("Succeeded, as its starter said; the runtime has not exited yet")

  defp outcome_sentence("failed", :running),
    do: gettext("Failed, as its starter said; the runtime has not exited yet")

  defp outcome_sentence("cancelled", :running),
    do: gettext("Cancelled, as its starter said; the runtime has not exited yet")

  defp outcome_sentence("succeeded", :not_recorded),
    do: gettext("Succeeded, as its starter said; the runtime's exit was not recorded")

  defp outcome_sentence("failed", :not_recorded),
    do: gettext("Failed, as its starter said; the runtime's exit was not recorded")

  defp outcome_sentence("cancelled", :not_recorded),
    do: gettext("Cancelled, as its starter said; the runtime's exit was not recorded")

  # A run that registered and posted nothing yet, or, stored before the registration
  # replaced the ping, one that pinged and posted nothing else.
  defp ended_sentence("pending", %{registered_at: %DateTime{}}), do: gettext("Registered only")
  defp ended_sentence("pending", _run), do: gettext("Ping only")

  defp ended_sentence("completed", %{duration_ms: ms}) when is_integer(ms),
    do: gettext("Completed %{duration} after it started", duration: format_duration_ms(ms))

  defp ended_sentence("completed", _run), do: gettext("Completed")

  defp ended_sentence("failed", %{signal: signal}) when is_binary(signal),
    do: gettext("Failed with %{signal}", signal: signal)

  defp ended_sentence("failed", %{exit_code: code}) when is_integer(code) and code != -1,
    do: gettext("Failed with exit %{code}", code: code)

  defp ended_sentence("failed", _run), do: gettext("Failed")

  defp ended_sentence("cancelled", %{duration_ms: ms}) when is_integer(ms),
    do: gettext("Cancelled after %{duration}", duration: format_duration_ms(ms))

  defp ended_sentence("cancelled", _run), do: gettext("Cancelled")

  defp ended_sentence("lost", %{} = run) do
    case Map.get(run, :last_heartbeat_at) || Map.get(run, :last_event_at) do
      %DateTime{} = at ->
        gettext("Lost. Last heard %{time}", time: Format.datetime(at))

      _ ->
        gettext("Lost")
    end
  end

  defp ended_sentence("lost", _run), do: gettext("Lost")

  defp ended_sentence("paused", %{duration_ms: ms}) when is_integer(ms),
    do: gettext("Stopped after %{duration}", duration: format_duration_ms(ms))

  defp ended_sentence("paused", _run), do: gettext("Stopped")

  ## Filter bar

  @doc """
  The row of filter chips. Every chip is a query parameter; the LiveView patches the URL.
  """
  attr :id, :string, required: true
  attr :clear, :string, default: nil, doc: "patch target with no filters; shows Clear"
  attr :label, :string, default: nil, doc: "the group's accessible name; nil says Filters"
  slot :inner_block, required: true
  slot :trailing, doc: "the group-by control, the summary"

  def filter_bar(assigns) do
    ~H"""
    <div id={@id} class="q-filters" role="group" aria-label={@label || gettext("Filters")}>
      {render_slot(@inner_block)}
      <.link :if={@clear} id={"#{@id}-clear"} patch={@clear} class="q-filters-clear">
        {gettext("Clear")}
      </.link>
      <span class="q-filters-grow"></span>
      {render_slot(@trailing)}
    </div>
    """
  end

  @doc """
  One filter: a dashed chip while unset, a solid one with its value and a remove button once
  set. What opens is a small dialog, not a menu: it holds a form of checkboxes or radios
  (and dates), and is named as one. A change sends `event` with the form's fields (`name` or
  `name[]`, and `from` and `to` when `dates` is given), and the LiveView patches.
  """
  attr :id, :string, default: nil
  attr :name, :string, required: true, doc: "the query parameter"
  attr :label, :string, required: true
  attr :value, :any, default: nil, doc: "nil is unset; a string or a list"
  attr :options, :list, required: true, doc: "[{label, value, count}]"
  attr :multiple, :boolean, default: false
  attr :remove, :string, default: nil, doc: "patch target without this filter"
  attr :event, :string, default: "filter"

  attr :dates, :map,
    default: nil,
    doc: "%{from: iso date or nil, to: …}: adds the two date inputs"

  attr :value_label, :string, default: nil, doc: "overrides the words of the set value"
  attr :total, :integer, default: nil, doc: "how many values there are, when not all are options"
  attr :query, :string, default: nil, doc: "what the reader typed to narrow the options"
  attr :narrow, :string, default: "narrow", doc: "the event of the narrowing box"

  attr :search_label, :string,
    default: nil,
    doc: "the narrowing box's name; nil says Find a <label>"

  attr :groups, :list,
    default: [],
    doc: """
    with `multiple`, the options under headings: `[%{key:, label:, name:, states: [values]}]`
    in the order shown. Each heading is a checkbox named `family_<key>` (value `1`), named
    `name` for a screen reader and reading `label`, checked when every one of its values is
    chosen and mixed when some are; its values follow it, indented, each looked up in
    `options`, which therefore holds one for every value of every group
    """

  def filter(assigns) do
    values = assigns.value |> List.wrap() |> Enum.map(&to_string/1)
    id = assigns.id || "filter-#{assigns.name}"

    assigns =
      assigns
      |> assign(:id, id)
      |> assign(:values, values)
      |> assign(:set?, values != [])
      |> assign(:shown, assigns.value_label || shown_value(values, assigns.options))

    ~H"""
    <div
      id={@id}
      class="q-filter dropdown"
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <span class={["q-chip", @set? && "q-chip-on"]}>
        <button
          id={"#{@id}-button"}
          type="button"
          class="q-chip-main"
          aria-controls={"#{@id}-panel"}
          aria-expanded="false"
          aria-label={
            if @set?,
              do: gettext("%{filter}: %{value}, change", filter: @label, value: @shown),
              else: gettext("Filter by %{filter}", filter: String.downcase(@label))
          }
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        >
          <.icon :if={!@set?} name="hero-plus-micro" class="size-4 text-faint" />
          {@label}
          <b :if={@set?}>{@shown}</b>
        </button>
        <.link
          :if={@set? && @remove}
          id={"#{@id}-remove"}
          patch={@remove}
          class="q-chip-x"
          aria-label={
            gettext("Remove filter: %{filter} %{value}",
              filter: String.downcase(@label),
              value: @shown
            )
          }
        >
          <.icon name="hero-x-mark-micro" class="size-3" />
        </.link>
      </span>
      <div
        id={"#{@id}-panel"}
        role="group"
        aria-label={gettext("Filter by %{filter}", filter: String.downcase(@label))}
        class="dropdown-content q-filter-menu left-0 top-full mt-1.5"
      >
        <.filter_options
          id={@id}
          name={@name}
          label={@label}
          values={@values}
          options={@options}
          multiple={@multiple}
          event={@event}
          dates={@dates}
          total={@total}
          query={@query}
          narrow={@narrow}
          search_label={@search_label}
          groups={@groups}
        />
      </div>
    </div>
    """
  end

  @doc """
  What a filter offers, inside the chip's dialog or a section of the Filter menu: a box that
  narrows the options on the server once there are more than eight, or always with
  `always_find` (`narrow` is its event), the options as a form of checkboxes or radios
  (and dates), which sends `event` on a change with the filter's name in `_filter`, and
  "Show more" (`more`, its event, with the name as `name`) while the values outnumber the
  options. The ids start with `id`: `<id>-form`, `<id>-narrow`, `<id>-search`,
  `<id>-more`.

  `tile` is an optional mark before each option's words where the options have no
  `groups`, such as a mark beside a name: it is given the option, `{label, value,
  count}`, and may draw nothing for it. Without it, an option is its box, its words and
  its count alone.
  """
  # The Backlog's Filed by filter marks a bot's name with its tile
  # (`ApiaryWeb.BacklogLive.Index`), a page of the `factory` feature.
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :values, :list, required: true, doc: "the chosen values, as strings"
  attr :options, :list, required: true
  attr :multiple, :boolean, default: false
  attr :event, :string, default: "filter"
  attr :dates, :map, default: nil
  attr :total, :integer, default: nil
  attr :query, :string, default: nil
  attr :narrow, :string, default: "narrow"
  attr :more, :string, default: nil, doc: "the event that asks for more options"
  attr :groups, :list, default: []

  attr :search_label, :string,
    default: nil,
    doc: "the narrowing box's name; nil says Find a <label>"

  attr :always_find, :boolean,
    default: false,
    doc: "draws the narrowing box whatever the number of options"

  slot :tile, doc: "a mark before an option's words, given the option; none by default"

  def filter_options(assigns) do
    assigns =
      assigns
      |> assign(:grouped?, assigns.multiple and assigns.groups != [])
      |> assign(
        :search_label,
        assigns.search_label ||
          gettext("Find a %{filter}", filter: String.downcase(assigns.label))
      )

    ~H"""
    <form
      :if={@always_find or @query not in [nil, ""] or (@total || length(@options)) > 8}
      id={"#{@id}-narrow"}
      phx-change={@narrow}
      phx-submit={@narrow}
      novalidate
    >
      <input type="hidden" name="_filter" value={@name} />
      <input
        id={"#{@id}-search"}
        type="search"
        name="q"
        value={@query}
        class="input input-sm q-filter-search"
        placeholder={@search_label}
        aria-label={@search_label}
        phx-debounce="250"
        autocomplete="off"
      />
    </form>
    <p
      :if={@total && @total > length(@options)}
      id={"#{@id}-more"}
      class="px-2 pb-1 text-xs text-faint"
    >
      {gettext("Showing %{shown} of %{total}: type to narrow",
        shown: Format.number(length(@options)),
        total: Format.number(@total)
      )}
    </p>
    <form
      id={"#{@id}-form"}
      phx-change={@event}
      phx-submit={@event}
      phx-hook={@grouped? && "FamilyBoxes"}
      novalidate
    >
      <input type="hidden" name="_filter" value={@name} />
      <ul :if={!@grouped?} class="q-filter-options" aria-label={@label}>
        <li :if={@options == []} class="px-2 py-1.5 text-xs text-faint">
          {if @query in [nil, ""],
            do: gettext("Nothing to filter by yet"),
            else: gettext("Nothing matches")}
        </li>
        <li :for={{label, value, count} = option <- @options}>
          <label class="q-filter-option" data-menu-close={!@multiple}>
            <input
              type={if @multiple, do: "checkbox", else: "radio"}
              name={if @multiple, do: "#{@name}[]", else: @name}
              value={value}
              checked={to_string(value) in @values}
              class={if @multiple, do: "checkbox checkbox-xs", else: "radio radio-xs"}
            />
            <%= if @tile != [] do %>
              {render_slot(@tile, option)}
            <% end %>
            <span class="min-w-0 flex-1 truncate" title={shown_option(label)}>
              <bdi>{shown_option(label)}</bdi>
            </span>
            <span :if={count} class="flex-none font-mono text-[11.5px] text-faint tabular-nums">
              {count_label(count)}
            </span>
          </label>
        </li>
      </ul>
      <%!-- Grouped: a heading per family, itself a checkbox over the family's values. The
          checked and mixed states are rendered here; the FamilyBoxes hook mirrors mixed into
          the `indeterminate` property and ticks the family's boxes before a heading's change
          reaches the server, and Filters.change/2 reads the heading when the script did not. --%>
      <ul :if={@grouped?} class="q-filter-options" aria-label={@label}>
        <li :for={group <- @groups} class="q-filter-group">
          <label class="q-filter-option q-filter-family">
            <input
              type="checkbox"
              name={"family_#{group.key}"}
              value="1"
              checked={family_state(group, @values) == :all}
              aria-checked={family_state(group, @values) == :some && "mixed"}
              aria-label={group.name}
              class="checkbox checkbox-xs"
              data-family={group.key}
            />
            <span class="min-w-0 flex-1 truncate">{group.label}</span>
          </label>
          <ul class="q-filter-states" aria-label={group.label}>
            <li :for={{label, value, count} <- group_options(group, @options)}>
              <label class="q-filter-option">
                <input
                  type="checkbox"
                  name={"#{@name}[]"}
                  value={value}
                  checked={to_string(value) in @values}
                  class="checkbox checkbox-xs"
                  data-family={group.key}
                />
                <span class="min-w-0 flex-1 truncate" title={label}>{label}</span>
                <span :if={count} class="flex-none font-mono text-[11.5px] text-faint tabular-nums">
                  {count_label(count)}
                </span>
              </label>
            </li>
          </ul>
        </li>
      </ul>
      <div :if={@dates} class="q-filter-dates">
        <label>
          <span>{gettext("From")}</span>
          <input
            type="date"
            name="from"
            value={@dates[:from]}
            class="input input-sm"
            phx-debounce="blur"
          />
        </label>
        <label>
          <span>{gettext("To")}</span>
          <input
            type="date"
            name="to"
            value={@dates[:to]}
            class="input input-sm"
            phx-debounce="blur"
          />
        </label>
      </div>
    </form>
    <button
      :if={@more && @total && @total > length(@options)}
      id={"#{@id}-show-more"}
      type="button"
      class="q-filter-showmore"
      phx-click={@more}
      phx-value-name={@name}
    >
      {gettext("Show more")}
    </button>
    """
  end

  # Whether every, some or none of the group's values is chosen.
  defp family_state(%{states: states}, values) do
    case Enum.count(states, &(to_string(&1) in values)) do
      0 -> :none
      n when n == length(states) -> :all
      _some -> :some
    end
  end

  # The group's values as options, in the group's order; a value without an option is left
  # out, so the caller passes one for every value it wants shown.
  defp group_options(%{states: states}, options) do
    for value <- states,
        option =
          Enum.find(options, fn {_label, v, _count} -> to_string(v) == to_string(value) end),
        do: option
  end

  defp shown_value([one], options), do: option_label(one, options)

  defp shown_value([a, b], options),
    do: "#{option_label(a, options)}, #{option_label(b, options)}"

  defp shown_value(values, _options),
    do:
      ngettext("%{number} selected", "%{number} selected", length(values),
        number: Format.number(length(values))
      )

  defp option_label(value, options) do
    options
    |> Enum.find_value(value, fn {label, v, _count} ->
      if to_string(v) == value, do: to_string(label)
    end)
    |> shown_option()
  end

  @doc "A chip that is on or off, such as \"Has denials\"."
  attr :id, :string, default: nil
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :pressed, :boolean, default: false
  attr :patch, :string, required: true

  # A real button that patches: it answers Space as well as Enter, which a link dressed as
  # a button does not.
  def filter_toggle(assigns) do
    ~H"""
    <button
      id={@id || "filter-#{@name}"}
      type="button"
      phx-click={JS.patch(@patch)}
      aria-pressed={to_string(@pressed)}
      class="q-chip q-chip-toggle"
    >
      <.icon :if={@icon} name={@icon} class="size-4" />{@label}
    </button>
    """
  end

  @doc """
  The segmented control of the theme menu: the group-by control and the decision filter.
  Every segment is a button that patches, so the URL changes and Space works.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true

  slot :segment, required: true do
    attr :patch, :string, required: true
    attr :pressed, :boolean
    attr :count, :any
  end

  def segments(assigns) do
    ~H"""
    <div id={@id} class="q-seg" role="group" aria-label={@label}>
      <button
        :for={segment <- @segment}
        type="button"
        phx-click={JS.patch(segment.patch)}
        aria-pressed={to_string(segment[:pressed] == true)}
      >
        {render_slot(segment)}
        <span :if={segment[:count]} class="font-mono text-[11px] text-faint tabular-nums">
          {count_label(segment[:count])}
        </span>
      </button>
    </div>
    """
  end

  # A count beside a label, grouped as the reader's language groups it.
  defp count_label(n) when is_number(n), do: Format.number(n)
  defp count_label(other), do: other

  ## The controls of a list

  # A list is narrowed one way (docs/ui.md, Lists), with `CoreComponents`' views, search,
  # Filter menu, Sort and tokens. What a list of runs adds is here: the content of a
  # Filter menu's section (`filter_options/1`, `filter_check/1`), the rail of targets
  # beside the list from 1280 px, and the pager.

  @doc """
  A form of one checkbox, for a filter that is on or off (With denials, Tool invocations):
  it sends `event` with `_filter` set to `name`, and the box as `name` when it is ticked.
  """
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :checked, :boolean, default: false
  attr :event, :string, default: "filter"

  def filter_check(assigns) do
    ~H"""
    <form id={"#{@id}-form"} phx-change={@event} phx-submit={@event} novalidate>
      <input type="hidden" name="_filter" value={@name} />
      <label class="q-filter-option">
        <input
          type="checkbox"
          name={@name}
          value="1"
          checked={@checked}
          class="checkbox checkbox-xs"
        />
        <span class="min-w-0 flex-1">{@label}</span>
      </label>
    </form>
    """
  end

  @doc """
  A target as every page writes it: its path in mono, and its system faint before it only
  where its address carries the system too (`ApiaryWeb.TargetComponents.with_system?/3`).
  Given `shared` (`Apiary.Runs.shared_paths/2`, or the boolean of a target's page) the
  component decides; without it the caller has, and a `system` given is shown. The whole
  `system/path` is its title. A system and a path may be texts an external system sent:
  they are shown as a page shows one (`Apiary.ExternalText.present/1`), or marked
  (`Apiary.ExternalText.marked/1`) where nothing is left of one, while what decides
  whether the system is shown is the path as sent.
  """
  attr :path, :string, required: true
  attr :system, :string, default: nil

  attr :shared, :any,
    default: nil,
    doc: "the paths on more than one system (a MapSet), or whether this one's is (a boolean)"

  attr :class, :any, default: nil
  attr :rest, :global

  def target_name(assigns) do
    %{system: system, path: path, shared: shared} = assigns

    shown? =
      if is_nil(shared),
        do: is_binary(system),
        else: ApiaryWeb.TargetComponents.with_system?(system, path, shared)

    assigns =
      assign(assigns,
        shown: shown? && shown_sent(system),
        path: shown_sent(path),
        title: target_title(system, path)
      )

    ~H"""
    <span class={["q-tname", @class]} title={@title} {@rest}><span :if={@shown} class="q-tname-sys">{@shown}<span class="q-tname-sep">/</span></span>{@path}</span>
    """
  end

  # A target's `system/path` as `target_name/1` writes it in its title.
  defp target_title(system, path), do: shown_target_label(system, path, true)

  @doc """
  A target's name in words, as `ApiaryWeb.TargetComponents.target_label/3` writes it,
  with its system and its path shown as `target_name/1` shows them: what decides whether
  the system is written is the path as sent.
  """
  @spec shown_target_label(String.t() | nil, String.t(), term) :: String.t()
  def shown_target_label(system, path, shared) do
    if ApiaryWeb.TargetComponents.with_system?(system, path, shared),
      do: "#{shown_sent(system)}/#{shown_sent(path)}",
      else: shown_sent(path)
  end

  attr :run, :map, required: true
  attr :shared, :any, default: nil, doc: "as `target_name/1` takes it"
  attr :class, :any, default: nil

  # A run's target as a row names it (`target_name/1`): nothing for a run with no target
  # (`shown_target/1`). A path Forager sent with nothing left to show is marked.
  defp run_target(assigns) do
    ~H"""
    <.target_name
      :if={shown_target(@run)}
      class={@class}
      system={@run.target_system}
      path={@run.target_path}
      shared={@shared}
    />
    """
  end

  # A run's target path as a page shows it (`shown_sent/1`): as an external system's text
  # is, or marked where nothing is left of it, since it was sent; nil for a run with no
  # target.
  defp shown_target(%{target_system: system, target_path: path}) when is_binary(system),
    do: shown_sent(path)

  defp shown_target(_run), do: nil

  # An option's words in `filter_options/1` and `filter_menu/1`, which may be a text an
  # external system sent, a host or a filer's name: as a page shows one
  # (`Apiary.ExternalText.present/1`), or marked (`Apiary.ExternalText.marked/1`) where
  # nothing is left of one, since what it picks is the value as sent.
  defp shown_option(label) when is_binary(label) and label != "",
    do: Apiary.ExternalText.present(label) || Apiary.ExternalText.marked(label)

  defp shown_option(label), do: label

  @doc """
  The rail of a list from 1280 px: the targets of what the list holds under every filter
  but the target, with their counts in the list's unit (runs, or destinations, which
  `heading` names). A search on the server at its top; every run; the
  pinned targets (`rail.pinned`) first; then the targets with the most, `rail.more` more
  behind a button that asks for them; the runs without a target last. Choosing one is a
  link that sets the target (`path`, a function of its ids, nil for every one). Below
  1280 px the rail is not shown and the Filter menu's section does its work.

  The chosen target (`chosen`, one target's entry) is marked as the page's. Where it is
  neither pinned nor among the targets listed, as one of 150 can be, it comes first,
  under every run, with its count (`chosen_count`: what the list holds with it), so the
  rail always shows what the list is narrowed to.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :rail, :map, default: nil, doc: "`Apiary.Runs.target_counts/3`; nil while it loads"

  attr :chosen, :any,
    default: nil,
    doc:
      "the targets the filters hold, as `ApiaryWeb.Narrowing.chosen/2` gives them: `%{public_id:, system:, path:}` each, `:none`, or nil"

  attr :chosen_count, :integer,
    default: nil,
    doc: "how many the list holds with the chosen target, for it where the rail misses it"

  attr :shared, :any, default: nil, doc: "the paths on more than one system (a MapSet)"

  attr :path, :any,
    required: true,
    doc: "the list's path narrowed to a target: a function of its ids (`[tg_…]`), `:none` or nil"

  attr :query, :string, default: nil
  attr :search, :string, default: "rail_search"
  attr :more, :string, default: "rail_more"

  attr :heading, :string,
    default: nil,
    doc: "the heading of the busiest targets, by what is counted; \"Most runs\" by default"

  def target_rail(assigns) do
    assigns =
      assigns
      |> assign(:shared, assigns.shared || MapSet.new())
      |> assign(:heading, assigns.heading || gettext("Most runs"))
      |> assign_missing_chosen()

    ~H"""
    <nav id={@id} class="q-rail" aria-label={@label}>
      <%!-- The rail's own headings (Pinned, Most runs) are h3s under this one. --%>
      <h2 class="sr-only">{@label}</h2>
      <form
        id={"#{@id}-search"}
        class="q-rail-find"
        phx-change={@search}
        phx-submit={@search}
        novalidate
      >
        <.icon name="hero-magnifying-glass" class="size-4" />
        <input
          id={"#{@id}-q"}
          type="text"
          name="q"
          value={@query}
          placeholder={gettext("Find a target")}
          aria-label={gettext("Find a target")}
          phx-debounce="200"
          autocomplete="off"
          spellcheck="false"
        />
      </form>
      <div :if={!@rail} class="q-rail-list" aria-busy="true">
        <span :for={n <- 1..8} class={["skeleton q-skel q-rail-skel", rem(n, 3) == 0 && "w-2/3"]}></span>
      </div>
      <div :if={@rail} class="q-rail-list">
        <.link
          id={"#{@id}-all"}
          patch={@path.(nil)}
          aria-current={is_nil(@chosen) && "true"}
        >
          <span class="q-rail-name q-rail-plain">{gettext("All targets")}</span>
          <span class="q-rail-n">{Format.number(@rail.all)}</span>
        </.link>
        <.rail_target
          :if={@missing}
          id={@id}
          target={@missing}
          chosen={@chosen}
          shared={@shared}
          path={@path}
        />
      </div>
      <%= if @rail && @rail.pinned != [] do %>
        <h3 class="q-rail-h">{gettext("Pinned")}</h3>
        <div class="q-rail-list">
          <.rail_target
            :for={target <- @rail.pinned}
            id={@id}
            target={target}
            chosen={@chosen}
            shared={@shared}
            path={@path}
          />
        </div>
      <% end %>
      <%= if @rail do %>
        <h3 :if={@rail.targets != []} class="q-rail-h">
          {if @query in [nil, ""], do: @heading, else: gettext("Matches")}
        </h3>
        <p :if={@rail.targets == [] && @query not in [nil, ""]} class="q-rail-none">
          {gettext("No target matches.")}
        </p>
        <div class="q-rail-list">
          <.rail_target
            :for={target <- @rail.targets}
            id={@id}
            target={target}
            chosen={@chosen}
            shared={@shared}
            path={@path}
          />
          <.link
            :if={@rail.unassigned > 0 && @query in [nil, ""] && @rail.more == 0}
            id={"#{@id}-none"}
            patch={@path.(:none)}
            aria-current={@chosen == :none && "true"}
          >
            <span class="q-rail-name q-rail-plain">{gettext("Unassigned")}</span>
            <span class="q-rail-n">{Format.number(@rail.unassigned)}</span>
          </.link>
        </div>
        <button
          :if={@rail.more > 0}
          id={"#{@id}-more"}
          type="button"
          class="q-rail-more"
          phx-click={@more}
        >
          {ngettext("%{number} more", "%{number} more", @rail.more, number: Format.number(@rail.more))}
        </button>
      <% end %>
    </nav>
    """
  end

  # The chosen target where the rail misses it (`target_rail/1`): neither pinned nor
  # listed, and no search narrowing the rail. It is one of the `more` no longer behind the
  # button, when the list holds any of it.
  defp assign_missing_chosen(%{rail: %{} = rail, chosen: [%{public_id: id} = chosen]} = assigns)
       when is_integer(assigns.chosen_count) do
    listed? = Enum.any?(rail.pinned ++ rail.targets, &(&1.public_id == id))

    if listed? or assigns.query not in [nil, ""] do
      assign(assigns, :missing, nil)
    else
      count = assigns.chosen_count
      more = if count > 0, do: max(rail.more - 1, 0), else: rail.more

      assigns
      |> assign(:missing, Map.put(chosen, :runs, count))
      |> assign(:rail, %{rail | more: more})
    end
  end

  defp assign_missing_chosen(assigns), do: assign(assigns, :missing, nil)

  attr :id, :string, required: true
  attr :target, :map, required: true
  attr :chosen, :any, required: true
  attr :shared, :any, required: true
  attr :path, :any, required: true

  defp rail_target(assigns) do
    id = assigns.target.public_id

    assigns =
      assign(assigns,
        pair: {assigns.target.system, assigns.target.path},
        current: match?([%{public_id: ^id}], assigns.chosen)
      )

    ~H"""
    <.link
      id={"#{@id}-t-#{dom_token(@pair)}"}
      patch={@path.([@target.public_id])}
      aria-current={@current && "true"}
      title={target_title(@target.system, @target.path)}
    >
      <.target_name
        class="q-rail-name"
        system={@target.system}
        path={@target.path}
        shared={@shared}
      />
      <span class={["q-rail-n", @target.runs == 0 && "q-rail-n0"]}>
        {Format.number(@target.runs)}
      </span>
    </.link>
    """
  end

  @doc """
  The foot of a paged list: where the page is ("1–50 of 3,137"), the way to the page
  before and after (`previous` and `next`, nil at an end, named by the list's order), and
  what else the list offers there (the slot: the page size, Jump to date).
  """
  attr :id, :string, required: true
  attr :first, :integer, required: true
  attr :last, :integer, required: true
  attr :total, :integer, required: true

  attr :previous, :any,
    default: nil,
    doc: "the path of the page before; nil or false at the first"

  attr :next, :any, default: nil, doc: "the path of the page after; nil or false at the last"
  attr :previous_label, :string, required: true
  attr :next_label, :string, required: true
  attr :prefix, :string, required: true, doc: "the start of the buttons' ids"
  slot :inner_block

  def pager(assigns) do
    ~H"""
    <div id={@id} class="q-pager">
      <p id={"#{@prefix}-footer"} class="q-pager-count">
        {gettext("%{first}–%{last} of %{total}",
          first: Format.number(@first),
          last: Format.number(@last),
          total: Format.number(@total)
        )}
      </p>
      {render_slot(@inner_block)}
      <span :if={@previous || @next} class="q-pager-go">
        <.button
          id={"#{@prefix}-previous"}
          size="sm"
          patch={@previous || nil}
          disabled={!@previous}
        >
          <.icon name="hero-arrow-left-micro" class="size-3.5" />{@previous_label}
        </.button>
        <.button id={"#{@prefix}-next"} size="sm" patch={@next || nil} disabled={!@next}>
          {@next_label}<.icon name="hero-arrow-right-micro" class="size-3.5" />
        </.button>
      </span>
    </div>
    """
  end

  ## The runs list

  @doc """
  A run's state as a row of a list says it: a dot, and its word where the state needs a
  look (pending, running, failed, lost) and for a run that was cancelled, in grey; a run
  that completed is its dot, its word for a screen reader only, unless `word` asks for it.
  `quiet_for` turns a running run's dot amber and adds the note, as `run_state/1` does;
  `code` follows the word (why it ended, or its exit, for the preview). A run that is
  `cancelling` (`ApiaryWeb.RunCancelComponents.cancelling?/1`) has "Cancelling" for its word.
  A failed run that stopped on a fault in Qory (`qory_paused`) reads "Stopped", in the
  look of a failed run.
  """
  attr :state, :string, required: true, values: Apiary.Runs.Run.shown_states()
  attr :qory_paused, :boolean, default: false
  attr :quiet_for, :integer, default: nil
  attr :quiet_since, :any, default: nil
  attr :interval, :integer, default: nil
  attr :word, :boolean, default: false
  attr :cancelling, :boolean, default: false
  attr :code, :any, default: nil, doc: "text or rich text"
  attr :class, :any, default: nil

  def run_mark(assigns) do
    assigns =
      assign(assigns,
        quiet?: assigns.state == "running" and is_integer(assigns.quiet_for),
        completed?: state_name(assigns.state) == "completed"
      )

    ~H"""
    <span class={["q-st", "q-st-#{@state}", @quiet? && "q-st-quiet", @class]}>
      <i aria-hidden="true"></i>
      <span class={["q-st-w", @completed? && !@word && "sr-only"]}>{if @cancelling,
        do: gettext("Cancelling"),
        else: state_label(@state, @qory_paused)}</span>
      <span :if={@code} class="q-st-code"><.rich text={@code} /></span>
      <span
        :if={@quiet?}
        class="q-quiet tooltip q-tip-wide"
        tabindex="0"
        data-tip={quiet_tip(@interval)}
      >
        <.spliced text={gettext("No heartbeat for %{duration}", duration: hole())}>
          <time
            :if={@quiet_since}
            data-tick="seconds"
            data-time-zone={Format.time_zone()}
            data-since={iso(@quiet_since)}
            data-now={iso(DateTime.utc_now())}
            aria-live="off"
            class="tabular-nums"
          >{format_seconds(@quiet_for)}</time>
          <span :if={!@quiet_since} class="tabular-nums">{format_seconds(@quiet_for)}</span>
        </.spliced>
        <span class="sr-only">. {quiet_tip(@interval)}</span>
      </span>
    </span>
    """
  end

  @doc """
  A run's end as the preview says it after the state: why it ended (`reason_words/1`), else
  its exit, "exit 1", "SIGKILL", for a run that completed or failed; nil otherwise.
  """
  def exit_note(run) do
    reason_words(run) || exit_code_note(state_name(run.state), with_shown_signal(run))
  end

  defp exit_code_note(state, %{signal: signal})
       when state in ~w(completed failed) and is_binary(signal),
       do: signal

  defp exit_code_note(state, %{exit_code: code})
       when state in ~w(completed failed) and is_integer(code) and code != -1,
       do: gettext("exit %{code}", code: code)

  defp exit_code_note(_state, _run), do: nil

  @doc """
  The runs of a list, one row each: the state as a mark, the run's title (`given_title/1`,
  else its short id) the only strong text, its target after it until the table is 1000 px
  wide and then in a separate column, what the run is about in a muted line under them
  (`about_line/4`) when it said, the runtime and the host faint from 1150 px, when it
  started, how long it ran from 720 px, and its denials, red when there are any. The
  columns join by the table's width (a container query), so a table beside a rail or a
  preview reflows as a narrower screen would.

  Every row's id is the run's (`run-<public_id>`); its title is a link to the run's page that
  covers the row. `selected` marks the row a preview beside the list shows
  (`aria-current`). `target={false}` leaves the target out, for a list of one target.
  `nodes`, the nodes the runs ran on by id (`Apiary.Nodes.names/2`), adds the Node column
  from 1300 px; without it there is none, as for a workspace that has no node.

  With `facts` (`Apiary.Runs.list_facts/2` of the runs), the table is the runs list's: the
  run's number, the link to its page, the state with its word, the workflow it ran (in
  the mono font, an empty cell for none) with the stage that placed it muted under it where the stage adds to it, the work item ("#3 Say hello", a link where `work_items`
  allows one, else the run's title, else "No work item") with what the run is about under
  it, the target where `target` asks for it, how it started (`people`, the names by
  account id, as `ApiaryWeb.People.accounts/1` gives them), the runtime, the Machine or
  pool column, when it started, how long it ran and its denials. Where the table is
  narrow the columns give way in this order: the runtime below 1100 px, the target below
  1000 px, how it started below 900 px, which then shows muted under the work item. Below
  640 px a row is a card: the number and the workflow, then the state; the work item; when
  it started and how long it ran; its denials.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the accessible name of the scroll region"
  attr :runs, :list, required: true

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :quiet_ids, :any, default: nil
  attr :selected, :string, default: nil, doc: "the number of the run whose row the preview shows"
  attr :loading, :boolean, default: false
  attr :shared, :any, default: nil, doc: "the paths on more than one system (a MapSet)"
  attr :target, :boolean, default: true
  attr :nodes, :map, default: nil, doc: "the runs' nodes by id, for the Node column"
  attr :facts, :map, default: nil, doc: "`Apiary.Runs.list_facts/2` of the runs"
  attr :people, :map, default: %{}, doc: "names by account id, for how a run started"
  attr :work_items, :boolean, default: false, doc: "whether a work item is a link to its page"

  attr :names, :map,
    default: %{},
    doc: "the workspace's workflow names (Apiary.Stages.workflow_names/1), for a run's kind"

  attr :workflows, :map,
    default: %{},
    doc: "`Apiary.Runs.workflows/2` of the runs, for a run's kind in a table without `facts`"

  attr :rest, :global

  def runs_table(%{facts: %{}} = assigns) do
    assigns =
      assigns
      |> assign(:shared, assigns.shared || MapSet.new())
      |> assign(:quiet_ids, assigns.quiet_ids || MapSet.new())

    ~H"""
    <div
      id={"#{@id}-region"}
      class="q-rl-wrap"
      tabindex="0"
      role="region"
      aria-label={@label}
      aria-busy={to_string(@loading)}
      {@rest}
    >
      <table id={@id} class="q-rl q-rl-list" role="table">
        <thead role="rowgroup">
          <tr role="row">
            <th scope="col" role="columnheader" class="q-rl-rn">{gettext("Run")}</th>
            <th scope="col" role="columnheader" class="q-rl-st">{gettext("State")}</th>
            <th scope="col" role="columnheader" class="q-rl-wf">{gettext("Workflow")}</th>
            <th scope="col" role="columnheader" class="q-rl-wi">{gettext("Work item")}</th>
            <th :if={@target} scope="col" role="columnheader" class="q-rl-tg">
              {gettext("Target")}
            </th>
            <th scope="col" role="columnheader" class="q-rl-sb">{gettext("Started by")}</th>
            <th scope="col" role="columnheader" class="q-rl-rt">{gettext("Runtime")}</th>
            <th :if={@nodes} scope="col" role="columnheader" class="q-rl-c5">
              {gettext("Machine or pool")}
            </th>
            <th scope="col" role="columnheader">{gettext("Started")}</th>
            <th scope="col" role="columnheader" class="q-num">{gettext("Duration")}</th>
            <th scope="col" role="columnheader" class="q-num">{gettext("Denied")}</th>
          </tr>
        </thead>
        <tbody :if={@loading} id={"#{@id}-loading"} role="rowgroup">
          <tr :for={n <- 1..10} role="row" class="q-skel-row" aria-hidden="true">
            <td role="cell"><span class="skeleton q-skel w-8"></span></td>
            <td role="cell"><span class="skeleton q-skel w-3"></span></td>
            <td role="cell" class="q-rl-wf"><span class="skeleton q-skel w-24"></span></td>
            <td role="cell" class="q-rl-wi">
              <span class={["skeleton q-skel", if(rem(n, 2) == 0, do: "w-56", else: "w-40")]}></span>
            </td>
            <td :if={@target} role="cell" class="q-rl-tg">
              <span class="skeleton q-skel w-24"></span>
            </td>
            <td role="cell" class="q-rl-sb"><span class="skeleton q-skel w-24"></span></td>
            <td role="cell" class="q-rl-rt"><span class="skeleton q-skel w-20"></span></td>
            <td :if={@nodes} role="cell" class="q-rl-c5">
              <span class="skeleton q-skel w-20"></span>
            </td>
            <td role="cell"><span class="skeleton q-skel w-20"></span></td>
            <td role="cell"><span class="skeleton q-skel ml-auto w-14"></span></td>
            <td role="cell"><span class="skeleton q-skel ml-auto w-5"></span></td>
          </tr>
        </tbody>
        <tbody :if={!@loading} id={"#{@id}-rows"} role="rowgroup">
          <.list_row
            :for={run <- @runs}
            :key={run.id}
            scope={@scope}
            run={run}
            facts={Map.get(@facts, run.id, %{})}
            people={@people}
            names={@names}
            work_items={@work_items}
            target={@target}
            shared={@shared}
            nodes={@nodes}
            quiet={MapSet.member?(@quiet_ids, run.id)}
            selected={@selected == Integer.to_string(run.number)}
          />
        </tbody>
      </table>
    </div>
    """
  end

  def runs_table(assigns) do
    assigns =
      assigns
      |> assign(:shared, assigns.shared || MapSet.new())
      |> assign(:quiet_ids, assigns.quiet_ids || MapSet.new())

    ~H"""
    <div
      id={"#{@id}-region"}
      class="q-rl-wrap"
      tabindex="0"
      role="region"
      aria-label={@label}
      aria-busy={to_string(@loading)}
      {@rest}
    >
      <table id={@id} class="q-rl" role="table">
        <thead role="rowgroup">
          <tr role="row">
            <th scope="col" role="columnheader" class="q-rl-st">{gettext("State")}</th>
            <th scope="col" role="columnheader" class="q-rl-run">{gettext("Run")}</th>
            <th :if={@target} scope="col" role="columnheader" class="q-rl-c3">
              {gettext("Target")}
            </th>
            <th scope="col" role="columnheader" class="q-rl-c4">{gettext("Runtime")}</th>
            <th scope="col" role="columnheader" class="q-rl-c4">{gettext("Host")}</th>
            <th :if={@nodes} scope="col" role="columnheader" class="q-rl-c5">
              {gettext("Machine or pool")}
            </th>
            <th scope="col" role="columnheader">{gettext("Started")}</th>
            <th scope="col" role="columnheader" class="q-rl-c2 q-num">{gettext("Duration")}</th>
            <th scope="col" role="columnheader" class="q-num">{gettext("Denied")}</th>
          </tr>
        </thead>
        <tbody :if={@loading} id={"#{@id}-loading"} role="rowgroup">
          <tr :for={n <- 1..10} role="row" class="q-skel-row" aria-hidden="true">
            <td role="cell"><span class="skeleton q-skel w-3"></span></td>
            <td role="cell">
              <span class={["skeleton q-skel", if(rem(n, 2) == 0, do: "w-56", else: "w-40")]}></span>
            </td>
            <td :if={@target} role="cell" class="q-rl-c3">
              <span class="skeleton q-skel w-32"></span>
            </td>
            <td role="cell" class="q-rl-c4"><span class="skeleton q-skel w-20"></span></td>
            <td role="cell" class="q-rl-c4"><span class="skeleton q-skel w-20"></span></td>
            <td :if={@nodes} role="cell" class="q-rl-c5">
              <span class="skeleton q-skel w-20"></span>
            </td>
            <td role="cell"><span class="skeleton q-skel w-20"></span></td>
            <td role="cell" class="q-rl-c2"><span class="skeleton q-skel ml-auto w-14"></span></td>
            <td role="cell"><span class="skeleton q-skel ml-auto w-5"></span></td>
          </tr>
        </tbody>
        <tbody :if={!@loading} id={"#{@id}-rows"} role="rowgroup">
          <.run_row
            :for={run <- @runs}
            :key={run.id}
            scope={@scope}
            run={run}
            target={@target}
            shared={@shared}
            nodes={@nodes}
            names={@names}
            workflow={@workflows[run.id]}
            quiet={MapSet.member?(@quiet_ids, run.id)}
            selected={@selected == Integer.to_string(run.number)}
          />
        </tbody>
      </table>
    </div>
    """
  end

  # What the run is about, one muted line under its title: `about_line/4`, text and never a
  # link, since the title's link covers the row. Below 640 px the line is cut at the
  # screen's width, so it names one subject fewer and keeps its count in sight.
  attr :run, :map, required: true
  attr :names, :map, required: true
  attr :workflow, :string, default: nil

  defp row_about(assigns) do
    %{run: run, names: names, workflow: workflow} = assigns

    assigns =
      assign(assigns,
        line: about_line(run, 2, names, workflow),
        phone: about_line(run, 1, names, workflow),
        wide_parts: about_parts(run, 2, names, workflow),
        phone_parts: about_parts(run, 1, names, workflow)
      )

    ~H"""
    <span :if={@line && @line == @phone} class="q-rl-about" title={@line}>
      <.about_words parts={@wide_parts} />
    </span>
    <span :if={@line && @line != @phone} class="q-rl-about q-rl-about-wide" title={@line}>
      <.about_words parts={@wide_parts} />
    </span>
    <span :if={@line && @line != @phone} class="q-rl-about q-rl-about-phone" title={@line}>
      <.about_words parts={@phone_parts} />
    </span>
    """
  end

  # The parts of `about_line/4` as markup, the kind and each subject isolated.
  attr :parts, :list, required: true

  defp about_words(assigns) do
    ~H"""
    <span phx-no-format><%= for {part, index} <- Enum.with_index(@parts) do %>{if index > 0, do: " · "}<%= case part do %><% {:kind, kind} -> %><.external_text text={kind} /><% {:subject, subject} -> %><.subject_name subject={subject} /><% text -> %>{text}<% end %><% end %></span>
    """
  end

  attr :scope, :map, required: true
  attr :run, :map, required: true
  attr :facts, :map, required: true
  attr :people, :map, required: true
  attr :names, :map, required: true
  attr :work_items, :boolean, required: true
  attr :target, :boolean, required: true
  attr :shared, :any, required: true
  attr :nodes, :map, default: nil
  attr :quiet, :boolean, default: false
  attr :selected, :boolean, default: false

  # A row of the runs list (`runs_table/1` with `facts`). The run's number is the link that
  # covers the row; a work item's link sits above it. A queued run that waits on its model
  # keys has when it starts after its state, "Queued · Starts at 14:00" (`starts`), only
  # while it is queued: the facts are read with the page, and the run changes in place.
  defp list_row(assigns) do
    facts = assigns.facts

    assigns =
      assign(assigns,
        workflow: facts[:workflow],
        stage: facts[:stage],
        work_item: facts[:work_item],
        starts: facts[:starts],
        started_by: row_started_by(facts[:started_by], assigns.people, assigns.scope.user)
      )

    ~H"""
    <tr
      id={"run-#{@run.public_id}"}
      class="q-rl-row"
      role="row"
      data-run={@run.number}
      aria-current={@selected && "true"}
    >
      <td class="q-rl-rn" role="cell">
        <.link
          navigate={run_page(@scope, @run)}
          class="q-rowlink q-rl-title"
          aria-label={run_title(@run)}
        >
          {@run.number}
        </.link>
      </td>
      <td class="q-rl-st" role="cell">
        <.run_mark
          state={Run.shown_state(@run)}
          qory_paused={@run.qory_paused}
          cancelling={Cancel.cancelling?(@run)}
          quiet_for={if @quiet, do: quiet_for(@run) || 0}
          quiet_since={heard_at(@run)}
          interval={beat(@run)}
          code={if Run.queued?(@run) && @starts, do: ["· ", @starts]}
          word
        />
      </td>
      <td class={["q-rl-wf", is_nil(@workflow) && "q-rl-wf-none"]} role="cell">
        <span :if={@workflow} class="q-rl-wf-name">
          <.external_text text={shown_sent(@workflow)} />
        </span>
        <span :if={@stage} class="q-rl-stage">{stage_words(@stage)}</span>
      </td>
      <td class="q-rl-wi" role="cell">
        <.work_item_cell
          scope={@scope}
          run={@run}
          work_item={@work_item}
          link={@work_items}
        />
        <.row_about :if={!@work_item} run={@run} names={@names} />
        <span :if={@started_by} class="q-rl-sb-under">{@started_by}</span>
      </td>
      <td :if={@target} class="q-rl-tg" role="cell">
        <%= cond do %>
          <% shown_target(@run) -> %>
            <.run_target run={@run} shared={@shared} />
          <% @work_item && shown_target(@work_item) -> %>
            <.target_name
              system={@work_item.target_system}
              path={@work_item.target_path}
              shared={@shared}
            />
          <% true -> %>
            <span class="q-rl-faint">{gettext("n/a")}</span>
        <% end %>
      </td>
      <td class="q-rl-sb" role="cell">
        <span :if={@started_by}>{@started_by}</span>
        <span :if={!@started_by} class="q-rl-faint">{gettext("n/a")}</span>
      </td>
      <td class="q-rl-rt q-rl-faint" role="cell">
        <%= cond do %>
          <% @run.runtime -> %>
            <span><.external_text text={shown_sent(@run.runtime)} />
            <.external_text text={shown_sent(@run.runtime_version)} /></span>
          <% true -> %>
            <span>{gettext("n/a")}</span>
        <% end %>
      </td>
      <td :if={@nodes} class="q-rl-c5 q-rl-faint" role="cell">
        <.node_name :if={@run.node_id} scope={@scope} node={Map.get(@nodes, @run.node_id)} />
        <span :if={!@run.node_id}>{gettext("n/a")}</span>
      </td>
      <td class="q-rl-when" role="cell">
        <.relative_time at={@run.started_at || @run.inserted_at} />
      </td>
      <td class="q-rl-dur q-num" role="cell">
        <.run_length :if={!Run.refused?(@run)} run={@run} quiet={@quiet} />
      </td>
      <td class="q-rl-den q-num" role="cell">
        <span :if={@run.denied_count > 0} class="q-rl-denied">
          <.icon name="hero-no-symbol-micro" class="size-3" />{Format.number(@run.denied_count)}
          <span class="sr-only">{gettext("denied")}</span>
        </span>
      </td>
    </tr>
    """
  end

  # The work item of a row of the runs list (`work_item_name/1`); for a run with none, the
  # title the run gave (`shown_run_title/1`), else "No work item".
  attr :scope, :map, required: true
  attr :run, :map, required: true
  attr :work_item, :map, default: nil
  attr :link, :boolean, required: true

  defp work_item_cell(%{work_item: %{}} = assigns) do
    ~H"""
    <.work_item_name
      scope={@scope}
      work_item={@work_item}
      link={@link}
      link_class="q-rl-wi-link"
      text_class="q-rl-wi-text"
    />
    """
  end

  defp work_item_cell(assigns) do
    assigns = assign(assigns, :title, shown_run_title(assigns.run))

    ~H"""
    <span :if={@title} class="q-rl-wi-text" title={@title}><.external_text text={@title} /></span>
    <span :if={!@title} class="q-rl-wi-none">{gettext("No work item")}</span>
    """
  end

  @doc """
  A run's work item, as the runs list and the run page's header show it
  (`Apiary.Runs.list_facts/2`'s `work_item`): "#3 Say hello", a link to its page where
  `link` is set, else text; its title alone, with no number and no link, where it moved to
  another workspace, whose number it has now. The words are its tooltip too. The inner
  block, an icon, say, comes first, inside the link.
  """
  attr :scope, :map, required: true
  attr :work_item, :map, required: true
  attr :link, :boolean, required: true, doc: "whether the reader may read the work item"
  attr :id, :string, default: nil
  attr :link_class, :any, default: nil
  attr :text_class, :any, default: nil
  slot :inner_block

  def work_item_name(%{work_item: %{here: false} = work_item} = assigns) do
    assigns = assign(assigns, :title, shown_sent(work_item.title))

    ~H"""
    <span id={@id} class={@text_class} title={@title}>
      {render_slot(@inner_block)}
      <.external_text text={@title} />
    </span>
    """
  end

  def work_item_name(%{work_item: work_item} = assigns) do
    assigns =
      assign(assigns,
        text: gettext("#%{number} %{title}", number: work_item.number, title: hole()),
        title: shown_sent(work_item.title),
        full:
          gettext("#%{number} %{title}",
            number: work_item.number,
            title: shown_sent(work_item.title) || ""
          ),
        path:
          assigns.link &&
            ~p"/#{assigns.scope.organisation}/#{assigns.scope.workspace}/work/#{work_item.number}"
      )

    ~H"""
    <.link :if={@path} id={@id} navigate={@path} class={@link_class} title={@full}>
      {render_slot(@inner_block)}
      <.spliced text={@text}><.external_text text={@title} /></.spliced>
    </.link>
    <span :if={!@path} id={@id} class={@text_class} title={@full}>
      {render_slot(@inner_block)}
      <.spliced text={@text}><.external_text text={@title} /></.spliced>
    </span>
    """
  end

  # How a row's run started, for the list's reader: the run of a member has that member,
  # "With sam", or "With you" where that is the reader.
  defp row_started_by({:member, id}, people, reader) do
    member = %{name: person(people, id), you: reader != nil and reader.id == id}
    ApiaryWeb.PreparationComponents.with_member(member)
  end

  defp row_started_by(started_by, people, _reader), do: started_by_words(started_by, people)

  # The stage under a run's workflow: its name, and its round inside a loop.
  defp stage_words(%{name: name, round: round}) when is_integer(round),
    do: gettext("%{stage} · round %{round}", stage: name, round: round)

  defp stage_words(%{name: name}), do: name

  @doc """
  How a run started, as the runs list says it (`Apiary.Runs.list_facts/2`'s
  `started_by`), each person by `people`, the names by account id
  (`ApiaryWeb.People.accounts/1`), in their short form; "Former member" for an account no
  longer there. nil where no record says, and for the run of a member, which the list
  names for its reader (`row_started_by/3`).
  """
  @spec started_by_words(term, map) :: String.t() | nil
  def started_by_words(:direct, _people), do: gettext("qory run on a machine")
  def started_by_words(:image_requeue, _people), do: gettext("Queued again after a missing image")
  def started_by_words(:process, _people), do: gettext("The workspace's process")

  def started_by_words({:test_run, id}, people),
    do: gettext("Test run by %{name}", name: person(people, id))

  def started_by_words({:taken_in, id}, people),
    do: gettext("Taken in by %{name}", name: person(people, id))

  def started_by_words({:taken_in_again, id}, people),
    do: gettext("Taken in again by %{name}", name: person(people, id))

  def started_by_words({:explore_again, id, stage}, people),
    do:
      gettext("%{stage} again by %{name}",
        stage: stage || gettext("Explore"),
        name: person(people, id)
      )

  def started_by_words({:answers, attempt, of, id}, people),
    do:
      gettext("Attempt %{attempt} of %{of}, after answers from %{name}",
        attempt: attempt,
        of: of,
        name: person(people, id)
      )

  def started_by_words({:comment, attempt, of, id}, people),
    do:
      gettext("Attempt %{attempt} of %{of}, after a comment from %{name}",
        attempt: attempt,
        of: of,
        name: person(people, id)
      )

  def started_by_words(_none, _people), do: nil

  defp person(_people, nil), do: ApiaryWeb.People.former_member()
  defp person(people, id), do: people |> ApiaryWeb.People.account(id) |> ApiaryWeb.People.short()

  attr :scope, :map, required: true
  attr :run, :map, required: true
  attr :target, :boolean, required: true
  attr :shared, :any, required: true
  attr :nodes, :map, default: nil
  attr :names, :map, required: true
  attr :workflow, :string, default: nil
  attr :quiet, :boolean, default: false
  attr :selected, :boolean, default: false

  defp run_row(assigns) do
    ~H"""
    <tr
      id={"run-#{@run.public_id}"}
      class="q-rl-row"
      role="row"
      data-run={@run.number}
      aria-current={@selected && "true"}
    >
      <td class="q-rl-st" role="cell">
        <.run_mark
          state={Run.shown_state(@run)}
          qory_paused={@run.qory_paused}
          cancelling={Cancel.cancelling?(@run)}
          quiet_for={if @quiet, do: quiet_for(@run) || 0}
          quiet_since={heard_at(@run)}
          interval={beat(@run)}
        />
      </td>
      <td class="q-rl-run" role="cell">
        <span class="q-rl-tt">
          <.link
            navigate={run_page(@scope, @run)}
            class="q-rowlink q-rl-title"
            title={shown_run_title(@run)}
          >
            <.run_name run={@run} />
          </.link>
          <.run_target :if={@target} class="q-rl-inl" run={@run} shared={@shared} />
        </span>
        <.row_about run={@run} names={@names} workflow={@workflow} />
      </td>
      <td :if={@target} class="q-rl-c3" role="cell">
        <.run_target run={@run} shared={@shared} />
        <span :if={!shown_target(@run)} class="q-rl-faint">
          {gettext("n/a")}
        </span>
      </td>
      <td class="q-rl-c4 q-rl-faint" role="cell">
        <%= cond do %>
          <% @run.runtime -> %>
            <span><.external_text text={shown_sent(@run.runtime)} />
            <.external_text text={shown_sent(@run.runtime_version)} /></span>
          <% true -> %>
            <span>{gettext("n/a")}</span>
        <% end %>
      </td>
      <td class="q-rl-c4 q-rl-faint q-rl-host" role="cell">
        <%= case place_of(@run, @nodes && @nodes[@run.node_id]) do %>
          <% {:pool, name} -> %>
            {name}
          <% {:host, host} -> %>
            <.external_text text={shown_sent(host)} />
          <% nil -> %>
            {gettext("n/a")}
        <% end %>
      </td>
      <td :if={@nodes} class="q-rl-c5 q-rl-faint" role="cell">
        <.node_name :if={@run.node_id} scope={@scope} node={Map.get(@nodes, @run.node_id)} />
        <span :if={!@run.node_id}>{gettext("n/a")}</span>
      </td>
      <td class="q-rl-when" role="cell">
        <.relative_time at={@run.started_at || @run.inserted_at} />
      </td>
      <td class="q-rl-c2 q-rl-dur q-num" role="cell">
        <.run_length :if={!Run.refused?(@run)} run={@run} quiet={@quiet} />
      </td>
      <td class="q-rl-den q-num" role="cell">
        <span :if={@run.denied_count > 0} class="q-rl-denied">
          <.icon name="hero-no-symbol-micro" class="size-3" />{Format.number(@run.denied_count)}
          <span class="sr-only">{gettext("denied")}</span>
        </span>
      </td>
    </tr>
    """
  end

  attr :run, :map, required: true
  attr :quiet, :boolean, required: true

  @doc """
  How long a run ran, as its row and its preview say it: the duration its exit gave, as the
  run page says it, also for a run its exit said was lost; for a running run the time since
  it started, ticking; for a quiet one, or one Qory Apiary marked lost, "at least" what it last
  reported; nothing for a run that has only registered. A run that did not start
  (`Apiary.Runs.Run.refused?/1`) never ran: the row leaves its cell empty and the preview
  leaves out its Duration.
  """
  def run_length(%{run: %{state: state}} = assigns)
      when state in ~w(completed failed cancelled paused) do
    ~H"""
    <.duration ms={@run.duration_ms} />
    """
  end

  def run_length(%{run: %{state: "lost", duration_ms: ms}} = assigns) when is_integer(ms) do
    ~H"""
    <.duration ms={@run.duration_ms} />
    """
  end

  def run_length(%{run: %{state: "running"}, quiet: false} = assigns) do
    {seconds, at} = elapsed(assigns.run)
    assigns = assign(assigns, seconds: seconds, at: at)

    ~H"""
    <.duration elapsed_seconds={@seconds} elapsed_at={@at} />
    """
  end

  def run_length(%{run: %{state: "pending"}} = assigns) do
    ~H"""
    <.duration />
    """
  end

  def run_length(assigns) do
    ~H"""
    <.duration at_least_seconds={@run.elapsed_seconds} />
    """
  end

  @doc """
  The preview of a run beside the runs list, from 1920 px: one pane with a rule at its
  left and no card, the run's state and its title, a line of what it ran on, when it
  started and for how long, its denials, and the end of its log in the terminal's dark box,
  the one box in it, for a reader who may read the log (`run.read_log`, `log?`); Open run
  leads to its page. `preview` is nil while it loads.

  The end of the log is drawn as the run page's Terminal tab opens: the last lines of the
  Transcript (`transcript`, `ApiaryWeb.TranscriptComponents.line/1`) where that tab opens
  in the Transcript, with no button and no link to Raw, and wrapped; else the last lines
  of the log as plain text (`lines`).
  """
  attr :id, :string, required: true
  attr :scope, :map, required: true

  attr :preview, :map,
    default: nil,
    doc:
      "%{run:, log?:, transcript:, results:, lines:, denials:, quiet:}, and for a run that a member has or had, `with:`, their name, and `process:`, its process version's number"

  attr :shared, :any, default: nil

  def run_preview(assigns) do
    assigns = assign(assigns, :shared, assigns.shared || MapSet.new())

    ~H"""
    <aside id={@id} class="q-pv" aria-label={gettext("Run preview")} aria-busy={to_string(!@preview)}>
      <div :if={!@preview} class="q-pv-skel">
        <span class="skeleton q-skel w-28"></span>
        <span class="skeleton q-skel h-5 w-3/4"></span>
        <span class="skeleton q-skel w-1/2"></span>
        <span class="skeleton q-skel mt-4 h-64 w-full"></span>
      </div>
      <%= if @preview do %>
        <div class="q-pv-h">
          <.run_mark
            state={Run.shown_state(@preview.run)}
            qory_paused={@preview.run.qory_paused}
            cancelling={Cancel.cancelling?(@preview.run)}
            word
            code={exit_note(@preview.run)}
            quiet_for={if @preview.quiet, do: quiet_for(@preview.run) || 0}
            quiet_since={heard_at(@preview.run)}
            interval={beat(@preview.run)}
          />
          <span class="flex-1"></span>
          <.button
            id={"#{@id}-open"}
            size="sm"
            navigate={run_page(@scope, @preview.run)}
          >
            {gettext("Open run")}<.icon name="hero-arrow-right-micro" class="size-3.5" />
          </.button>
        </div>
        <h2 class="q-pv-t"><.run_name run={@preview.run} /></h2>
        <p class="q-pv-m">
          <span :if={@preview[:with]}>{ApiaryWeb.PreparationComponents.with_member(@preview.with)}</span>
          <.run_target :if={!@preview[:with]} run={@preview.run} shared={@shared} />
          <span :if={@preview.run.runtime}>
            <.external_text text={@preview.run.runtime} />
            <.external_text text={@preview.run.runtime_version} />
          </span>
          <.ran_on :if={!@preview[:with]} run={@preview.run} class="font-mono text-[12px]" />
          <span :if={shown_run_title(@preview.run)}>
            <.external_text text={shown_run_title(@preview.run)} />
          </span>
        </p>
        <dl class="q-pv-kv">
          <dt>{gettext("Started")}</dt>
          <dd>
            <.relative_time
              :if={@preview.run.started_at || @preview.run.inserted_at}
              at={@preview.run.started_at || @preview.run.inserted_at}
            />
          </dd>
          <dt :if={!Run.refused?(@preview.run)}>{gettext("Duration")}</dt>
          <dd :if={!Run.refused?(@preview.run)} class="tabular-nums">
            <.run_length run={@preview.run} quiet={@preview.quiet} />
          </dd>
          <dt :if={@preview.run.denied_count > 0}>{gettext("Denied")}</dt>
          <dd :if={@preview.run.denied_count > 0} id={"#{@id}-denials"}>
            <span class="q-rl-denied">
              <.icon name="hero-no-symbol-micro" class="size-3" />{Format.number(
                @preview.run.denied_count
              )}
            </span>
            <span
              :for={d <- @preview.denials}
              class="q-pv-dest"
            ><bdi>{shown_host(d.host, d[:rule])}</bdi>{if !RunApi.run_api?(d[:rule]), do: ":#{d.port}"}</span>
            <span :if={@preview.more_denials > 0} class="q-pv-more">
              {ngettext("and %{number} more", "and %{number} more", @preview.more_denials,
                number: Format.number(@preview.more_denials)
              )}
            </span>
          </dd>
          <dt :if={@preview[:process]}>{gettext("Process")}</dt>
          <dd :if={@preview[:process]}>
            {gettext("Version %{version}", version: Format.number(@preview.process))}
          </dd>
          <dt :if={!@preview[:with] && key_label(@scope, @preview.run)}>{gettext("Access key")}</dt>
          <dd
            :if={!@preview[:with] && key_label(@scope, @preview.run)}
            class="font-mono text-[12px]"
          >
            {key_label(@scope, @preview.run)}
          </dd>
          <dt :if={@preview.run.node_id}>{gettext("Machine or pool")}</dt>
          <dd :if={@preview.run.node_id} id={"#{@id}-node"}>
            <.node_name
              scope={@scope}
              node={Ecto.assoc_loaded?(@preview.run.node) && @preview.run.node}
            />
          </dd>
          <dt :if={@preview.run.node_instance_id}>{gettext("Machine id")}</dt>
          <dd :if={@preview.run.node_instance_id} id={"#{@id}-instance"} class="font-mono text-[12px]">
            <.external_text text={@preview.run.node_instance_id} />
          </dd>
          <dt>{gettext("Run id")}</dt>
          <dd id={"#{@id}-run-id"} class="font-mono text-[12px]">{@preview.run.public_id}</dd>
          <dt :if={@preview.run.cost_usd}>{gettext("Cost")}</dt>
          <dd :if={@preview.run.cost_usd} class="tabular-nums">
            {cost_words(@preview.run.cost_usd)}
          </dd>
        </dl>
        <div :if={@preview.log?} class="q-pv-term">
          <div class="q-pv-bar">
            <span class="flex-1">
              {if @preview.run.state in Apiary.Runs.Run.alive_states(),
                do: gettext("Terminal, live"),
                else: gettext("Terminal, last lines")}
            </span>
            <.link navigate={"#{run_page(@scope, @preview.run)}/terminal"}>{gettext("Full log")}</.link>
          </div>
          <div
            :if={@preview.transcript != []}
            id={"#{@id}-log"}
            class="q-term-tr"
            role="log"
            aria-live="off"
            aria-label={gettext("The last lines of the log")}
          >
            <ol class="q-tr">
              <TranscriptComponents.line
                :for={item <- @preview.transcript}
                id={"#{@id}-#{item.id}"}
                item={item}
                raw={false}
                result_text={not @preview.results}
                controls={false}
              />
            </ol>
          </div>
          <pre
            :if={@preview.transcript == [] and @preview.lines != []}
            id={"#{@id}-log"}
            class="q-pv-log"
            role="log"
            aria-live="off"
            aria-label={gettext("The last lines of the log")}
          >{Enum.map_join(@preview.lines, "\n", &Apiary.ExternalText.lines/1)}</pre>
          <p
            :if={@preview.transcript == [] and @preview.lines == []}
            id={"#{@id}-log"}
            class="q-pv-nolog"
          >
            {if @preview.run.log_pruned_at,
              do: gettext("The log was pruned."),
              else: gettext("No log recorded.")}
          </p>
        </div>
      <% end %>
    </aside>
    """
  end

  # The run's access key's label, where the reader is shown the nodes: their keys are the
  # part `nodes` an edition may hide (`Apiary.Features.visible?/2`).
  defp key_label(scope, %{access_key: %{label: label}}),
    do: if(Apiary.Features.visible?(scope, :nodes), do: label)

  defp key_label(_scope, _run), do: nil

  @doc """
  place_of/1 is where a run ran, as the pages show it in place of a host: `{:pool, name}`,
  the name of the node pool whose dispatch handed the run over, or claimed it for a run
  whose start failed (`dispatch_id`), "Qory Pool" for the instance's pool
  (`ApiaryWeb.NodeComponents.shown_name/1`); `{:host, host}`, the host
  the run's `run.started` reported, for every other run; nil for a run with neither. A
  pool's run whose node was not read is nil, so that the host, one of the pool's
  machines, is not shown in the pool's name's place. `Apiary.Runs.Place` is the same in a
  query. place_of/2 is the same with the run's node given, for a page that reads the
  nodes apart from the runs.
  """
  @spec place_of(map) :: {:pool, String.t()} | {:host, String.t()} | nil
  def place_of(run), do: place_of(run, Map.get(run, :node))

  @spec place_of(map, map | nil) :: {:pool, String.t()} | {:host, String.t()} | nil
  def place_of(%{dispatch_run_id: id}, node) when is_binary(id), do: pool_place(node)

  # A run whose start failed left its run of the queue, and keeps its dispatch.
  def place_of(%{dispatch_id: id}, node) when is_binary(id), do: pool_place(node)

  def place_of(%{host: host}, _node) when is_binary(host), do: {:host, host}
  def place_of(_run, _node), do: nil

  defp pool_place(%{kind: :pool} = pool), do: {:pool, ApiaryWeb.NodeComponents.shown_name(pool)}
  defp pool_place(_not_read), do: nil

  @doc """
  Where a run ran (`place_of/1`), in one span: a pool's name as text, a host in `class`;
  nothing for a run with neither.
  """
  attr :run, :map, required: true
  attr :id, :string, default: nil
  attr :class, :string, default: nil, doc: "the classes of a host's span"

  def ran_on(assigns) do
    assigns = assign(assigns, :place, place_of(assigns.run))

    ~H"""
    <%= case @place do %>
      <% {:pool, name} -> %>
        <span id={@id}>{name}</span>
      <% {:host, host} -> %>
        <span id={@id} class={@class}><.external_text text={host} /></span>
      <% nil -> %>
    <% end %>
    """
  end

  @doc """
  The node a run ran on, by name: a link to its page while it is in use and the reader may
  open it (`node.read`; an edition may hide the nodes from them), else its name alone; its
  name and "(deleted)" once it is deleted, n/a when the run's node was not read.
  """
  attr :scope, :map, required: true
  attr :node, :any, required: true, doc: "the run's node, or nil or false when not read"

  def node_name(assigns) do
    ~H"""
    <%= cond do %>
      <% @node && is_nil(@node.deleted_at) && Apiary.Access.can?(@scope, :"node.read", @node) -> %>
        <.link navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/machines/#{@node}"}>
          {ApiaryWeb.NodeComponents.shown_name(@node)}
        </.link>
      <% @node && is_nil(@node.deleted_at) -> %>
        {ApiaryWeb.NodeComponents.shown_name(@node)}
      <% @node -> %>
        {gettext("%{name} (deleted)", name: ApiaryWeb.NodeComponents.shown_name(@node))}
      <% true -> %>
        <span class="text-faint">{gettext("n/a")}</span>
    <% end %>
    """
  end

  # Reported in dollars, as the overview writes it: a cent's fraction to four places.
  defp cost_words(%Decimal{} = cost) do
    if Decimal.compare(cost, Decimal.new("0.01")) == :lt and Decimal.compare(cost, 0) == :gt,
      do: "$" <> Format.number(cost, digits: 4),
      else: "$" <> Format.number(cost, digits: 2)
  end

  defp run_page(scope, run),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

  ## Tabs

  @doc """
  The tabs of a second-level page. Links, not an ARIA tablist: each tab is a URL, a patch
  within the page's LiveView, or a navigation to another page's (`navigate`). A tab
  marked `end` sits at the bar's right end, set apart, as a page's Settings does.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true

  slot :tab, required: true do
    attr :id, :string
    attr :patch, :string
    attr :navigate, :string
    attr :icon, :string
    attr :current, :boolean
    attr :count, :any
    attr :tone, :string
    attr :end, :boolean
  end

  def tabs(assigns) do
    ~H"""
    <nav id={@id} class="q-tabs" aria-label={@label}>
      <.link
        :for={tab <- @tab}
        id={tab[:id]}
        patch={tab[:patch]}
        navigate={tab[:navigate]}
        aria-current={tab[:current] == true && "page"}
        class={tab[:end] && "q-tabs-end"}
      >
        <.icon :if={tab[:icon]} name={tab[:icon]} class="size-4" />
        {render_slot(tab)}
        <span :if={tab[:count]} class={["q-tabs-n", tab[:tone] == "error" && "q-tabs-bad"]}>
          {count_label(tab[:count])}
        </span>
      </.link>
    </nav>
    """
  end

  ## Connection row and mark

  @doc "The 18 px mark of a decision: allowed is soft with a check, denied is solid with a bar."
  attr :decision, :string, required: true
  attr :class, :any, default: nil

  def decision_mark(assigns) do
    ~H"""
    <span
      class={["q-mark", if(@decision == "denied", do: "q-mark-no", else: "q-mark-ok"), @class]}
      title={decision_word(@decision)}
    >
      <.icon
        name={if @decision == "denied", do: "hero-no-symbol-micro", else: "hero-check-micro"}
        class="size-3"
      />
      <span class="sr-only">{decision_word(@decision)}</span>
    </span>
    """
  end

  defp decision_word("denied"), do: gettext("Denied")
  defp decision_word("allowed"), do: gettext("Allowed")
  defp decision_word(_other), do: gettext("Unknown decision")

  @doc """
  The name of a tool as a connection leads with it: the wrench, "Tool" for a screen reader,
  and the name. Every surface that shows a tool invocation (`Apiary.Runs.tool_invocation?/2`)
  names the tool with this; a request refused before it reached the tool never does. The
  name is a text Forager sent, shown as one where it was sent (`Apiary.ExternalText.sent/1`).
  """
  attr :name, :string, required: true

  def tool_mark(assigns) do
    ~H"""
    <.icon name="hero-wrench-screwdriver-micro" class="q-tool-icon size-3.5" /><span class="sr-only">{gettext(
      "Tool"
    )}</span>
    <b class="q-tool-name">{Apiary.ExternalText.sent(@name)}</b>
    """
  end

  @doc """
  One connection, the same wherever it appears. `inline` is the 32 px row of the timeline;
  `table` a host of a run's Network access and `workspace` a host of the workspace's, each
  with the disclosure of the host's paths.

  The `table` and `workspace` rows are on the row spec (docs/ui.md, Lists): one line, no
  tint and no mark; the host in mono is the only strong text; the runs and the attempts are
  muted numbers; allowed and denied are a thin split with their numbers, the denied one
  red only when there is one; the reason is the last attempt's, one muted line, whole on
  hover, and folds under the host below 600 px of table. Columns join as the table widens
  (`connections_table/1`). The host has a copy icon beside it (`<id>-copy`, it copies the
  host); a row's acts are `rule_actions/1`, Allow and Deny as icons, for the host on
  every path, made from the host's last attempt's connection; what they open (`panel`, `rule_panel/1`) is a separate
  row right under the row, in the table's flow. Where the rule in force is the rule the
  reason names, its name links to it (`<id>-rule`). The chevron (`<id>-toggle`) of a host
  with paths opens them (`open`, `<id>-paths`): each pattern
  (`Apiary.Runs.PathPattern`) with its attempts, and with the act's `patterns`
  (`ApiaryWeb.ConnectionLive.Rules.pattern_acts/3`) Allow and Deny of the path its rule
  writes, whose panel (`path_panel`) opens under it.

  The requests to the run API are one host, named as the product is
  (`Apiary.ProductName.name/0`), with no copy icon, and with a reason, the wall's, only while
  a path's last attempt was denied (`run_api_refused`).

  `connection` is a projection row (`last_decision`, `last_rule`, …) or a map read from one
  egress event (`decision`, `rule`, …); both spellings are read.

  A `table` row of the stack proxy's channel (`channel` `stack`, `Apiary.Runs.Connection`)
  says "Harness fetch" under its host: the request fetched the run's harness definition
  before its first session joined.

  A tool invocation, a connection whose `tool` (or `last_tool`) is named and whose decision
  is allowed (`Apiary.Runs.tool_invocation?/2`), reads inline as a call to that tool: the
  tool's name first, then the request line, the host after them; the reason says it was
  handed to the tool, and the outcome what the tool answered. A request to a tool's host
  that a path rule refused never reached the tool and reads as any denial, host first, its
  reason saying which tool's host it was for. `q-dest-tool` marks the destination of a
  tool invocation, and only of one, for the tests and the pages that look for one.
  """
  attr :id, :string, required: true
  attr :connection, :map, required: true
  attr :variant, :string, default: "table", values: ~w(inline table workspace)

  attr :started_at, :any,
    default: nil,
    doc:
      "inside a run, the run's start: an inline row then has its time of day (`event_time/1`), a table row its offset (`offset/1`)"

  attr :caption, :string, default: nil, doc: "inline: \"while 2 calls were open\""

  attr :open, :any,
    default: nil,
    doc: "table and workspace: nil when closed, else the paths, `[{pattern, attempts}]`"

  attr :toggle, :string, default: "toggle_destination"

  attr :act, :map,
    default: nil,
    doc: "table and workspace: what the row may ask of the policy, see `rule_actions/1`"

  attr :security, :boolean,
    default: true,
    doc: "false: the record alone, without the reason, the rule actions or the slot"

  attr :panel, :map,
    default: nil,
    doc:
      "table and workspace: the row's open panel (`rule_panel/1`), shown under it; nil for none"

  attr :path_panel, :map,
    default: nil,
    doc: "table and workspace: the open panel of one of the row's patterns, shown under it"

  slot :trailing, doc: "what the slot holds when `act` is not given"

  def connection_row(%{variant: "inline"} = assigns) do
    assigns = assign(assigns, :c, normalise(assigns.connection))

    ~H"""
    <div
      id={@id}
      class={["q-cx", @c.decision == "denied" && "q-cx-denied"]}
      data-decision={@c.decision}
    >
      <.decision_mark decision={@c.decision} />
      <.destination c={@c} />
      <span class="q-why"><.reason c={@c} variant="inline" security={@security} /><span
        :if={@caption}
        class="text-faint"
      > · {@caption}</span></span>
      <.outcome value={@c.outcome} invocation={@c.invocation} status={@c.status} />
      <.event_time :if={@started_at && @c.last_seen_at} at={@c.last_seen_at} class="q-cx-at" />
      <span :if={!(@started_at && @c.last_seen_at)} class="q-cx-at"></span>
      <span class="q-slot">{render_slot(@trailing)}</span>
    </div>
    """
  end

  # A run's row is the workspace's row spec without the runs: the host the title, the
  # attempts, the split, the reason and when, inside the run, it was last seen; no mark
  # and no tint.
  def connection_row(%{variant: "table"} = assigns) do
    c = normalise(assigns.connection)

    assigns =
      assigns
      |> assign(:c, c)
      |> assign(:share, share(c.allowed, c.denied))
      |> assign(:mixed, c.allowed > 0 and c.denied > 0 and not c.run_api)
      |> assign(:past, past?(assigns.act))

    ~H"""
    <tr
      id={@id}
      class={["q-row q-cxr", @c.decision == "denied" && "q-denied"]}
      data-decision={@c.decision}
    >
      <td class="q-cx-ex">
        <.paths_toggle :if={@c.paths} id={@id} c={@c} open={@open != nil} toggle={@toggle} />
      </td>
      <td class="q-cx-d">
        <.host_title c={@c} copy_id={"#{@id}-copy"} />
        <span :if={@c.stack} id={"#{@id}-stack"} class="q-cx-path">{gettext("Harness fetch")}</span>
        <span :if={@security && reason?(@c)} class="q-cx-fold">
          <.reason c={@c} variant="workspace" rule_path={rule_link(@act, @c)} past={@past} />
        </span>
      </td>
      <td class="q-num q-from-sm">{Format.number(@c.attempts)}</td>
      <td class="q-cx-nw">
        <.split allowed={@c.allowed} denied={@c.denied} share={@share} />
      </td>
      <td :if={@security} class="q-why q-from-sm">
        <span
          :if={reason?(@c) && !elsewhere?(@act)}
          class="q-why-l"
          title={reason_title(@c, @mixed, @past)}
        >
          <.reason
            c={@c}
            variant="workspace"
            rule_path={rule_link(@act, @c)}
            rule_id={"#{@id}-rule"}
            past={@past}
          />
        </span>
        <span
          :if={!@c.run_api && elsewhere?(@act)}
          class="q-why-l q-above-why"
          id={"#{@id}-elsewhere"}
          title={reason_title(@c, @mixed, @past)}
        >
          <span class="q-tile" aria-hidden="true">{String.first(@act.allow_elsewhere.name)}</span>
          {gettext("%{name} allows only the hosts on its list", name: @act.allow_elsewhere.name)}
        </span>
        <.after_line
          :if={@act && @act[:after]}
          id={"#{@id}-after"}
          line={@act.after}
          rule_path={@act[:rule_path]}
          rule_id={"#{@id}-after-rule"}
        />
      </td>
      <td class="q-meta q-cx-nw q-cx-seen"><.seen c={@c} started_at={@started_at} /></td>
      <td :if={@security} class="q-cx-acts">
        <.rule_actions
          :if={@act}
          id={@id}
          connection={@c}
          controls={"#{@id}-panel"}
          {rule_action_attrs(@act)}
        />
        {if !@act, do: render_slot(@trailing)}
      </td>
    </tr>
    <tr :if={@security && @panel} id={"#{@id}-panel"} class="q-rule-sub">
      <td colspan="7"><.rule_panel panel={@panel} /></td>
    </tr>
    <.paths_row
      :if={@open}
      id={@id}
      paths={@open}
      colspan={if @security, do: 7, else: 5}
      acts={@security && @act && @act[:patterns]}
      panel={@path_panel}
    />
    """
  end

  def connection_row(%{variant: "workspace"} = assigns) do
    c = normalise(assigns.connection)

    assigns =
      assigns
      |> assign(:c, c)
      |> assign(:share, share(c.allowed, c.denied))
      |> assign(:mixed, c.allowed > 0 and c.denied > 0 and not c.run_api)
      |> assign(:past, past?(assigns.act))

    ~H"""
    <tr
      id={@id}
      class={["q-row q-cxr", @c.decision == "denied" && "q-denied"]}
      data-decision={@c.decision}
    >
      <td class="q-cx-ex">
        <.paths_toggle :if={@c.paths} id={@id} c={@c} open={@open != nil} toggle={@toggle} />
      </td>
      <td class="q-cx-d">
        <.host_title c={@c} copy_id={"#{@id}-copy"} />
        <span :if={@security && reason?(@c)} class="q-cx-fold">
          <.reason c={@c} variant="workspace" rule_path={rule_link(@act, @c)} past={@past} />
        </span>
      </td>
      <td class="q-num q-cx-runs">{Format.number(@c.runs)}</td>
      <td class="q-num q-from-sm">{Format.number(@c.attempts)}</td>
      <td class="q-cx-nw">
        <.split allowed={@c.allowed} denied={@c.denied} share={@share} />
      </td>
      <td :if={@security} class="q-why q-from-sm">
        <%!-- The level above's rule: "Main · denied", which leads to the rule there. --%>
        <span :if={@act && @act[:above]} class="q-why-l q-above-why" id={"#{@id}-above"}>
          <span class="q-tile" aria-hidden="true">{String.first(@act.above.name)}</span>
          <.link
            :if={@act[:rule_path]}
            id={"#{@id}-rule"}
            navigate={@act.rule_path}
            class="q-rule-a"
          >
            {@act.above.name} · {if @act.above.action == :deny,
              do: gettext("denied"),
              else: gettext("allowed")}
          </.link>
          <span :if={!@act[:rule_path]}>
            {@act.above.name} · {if @act.above.action == :deny,
              do: gettext("denied"),
              else: gettext("allowed")}
          </span>
        </span>
        <%!-- What holds is the level above's: only it allows a host here, which the row says
             where it can be read, not in a tooltip alone; the record's reason is the title. --%>
        <span
          :if={!(@act && @act[:above]) && !@c.run_api && elsewhere?(@act)}
          class="q-why-l q-above-why"
          id={"#{@id}-elsewhere"}
          title={reason_title(@c, @mixed, @past)}
        >
          <span class="q-tile" aria-hidden="true">{String.first(@act.allow_elsewhere.name)}</span>
          {gettext("%{name} allows only the hosts on its list", name: @act.allow_elsewhere.name)}
        </span>
        <span
          :if={!(@act && @act[:above]) && reason?(@c) && !elsewhere?(@act)}
          class="q-why-l"
          title={reason_title(@c, @mixed, @past)}
        >
          <.reason
            c={@c}
            variant="workspace"
            rule_path={rule_link(@act, @c)}
            rule_id={"#{@id}-rule"}
            past={@past}
          /><span
            :if={@mixed}
            class="text-faint"
          > · {gettext("last attempt")}</span>
        </span>
        <.after_line
          :if={@act && @act[:after]}
          id={"#{@id}-after"}
          line={@act.after}
          rule_path={@act[:rule_path]}
          rule_id={"#{@id}-after-rule"}
        />
      </td>
      <td class="q-meta q-cx-nw q-cx-seen"><.relative_time at={@c.last_seen_at} /></td>
      <td :if={@security} class="q-cx-acts">
        <.rule_actions
          :if={@act}
          id={@id}
          connection={@c}
          controls={"#{@id}-panel"}
          {rule_action_attrs(@act)}
        />
        {if !@act, do: render_slot(@trailing)}
      </td>
    </tr>
    <tr :if={@security && @panel} id={"#{@id}-panel"} class="q-rule-sub">
      <td colspan="8"><.rule_panel panel={@panel} /></td>
    </tr>
    <.paths_row
      :if={@open}
      id={@id}
      paths={@open}
      colspan={if @security, do: 8, else: 6}
      acts={@security && @act && @act[:patterns]}
      panel={@path_panel}
    />
    """
  end

  attr :id, :string, required: true
  attr :c, :map, required: true
  attr :open, :boolean, required: true
  attr :toggle, :string, required: true

  # The chevron that opens a host's paths: it names the host as it is counted
  # (`destination_key/1`), its channel and its host.
  defp paths_toggle(assigns) do
    ~H"""
    <button
      type="button"
      id={"#{@id}-toggle"}
      class="q-expander"
      phx-click={@toggle}
      phx-value-host={@c.raw_host}
      phx-value-channel={@c.channel}
      aria-expanded={to_string(@open)}
      aria-controls={"#{@id}-paths"}
      aria-label={gettext("Paths of %{host}", host: host_name(@c))}
    >
      <.icon name="hero-chevron-right-micro" class="size-3.5" />
    </button>
    """
  end

  attr :id, :string, required: true
  attr :paths, :list, required: true
  attr :colspan, :integer, required: true
  attr :acts, :any, default: nil, doc: "pattern => its act (`Rules.pattern_acts/3`); nil: none"
  attr :panel, :map, default: nil, doc: "the open panel of one of the patterns"

  # An open host's paths, each pattern and its attempts, with no heading. A path is a text
  # Forager sent, shown as one is (`shown_sent/1`); a `{name}` that stands for ids is faint.
  # With `acts`, each pattern has the slots of a row's acts, Allow and Deny of the path its
  # rule writes, and its panel opens under it.
  defp paths_row(assigns) do
    ~H"""
    <tr id={"#{@id}-paths"} class="q-sub">
      <td colspan={@colspan}>
        <div class="q-sub-in">
          <div class={["q-pats", is_map(@acts) && "q-pats-acts"]}>
            <%= for {pattern, attempts} <- @paths do %>
              <div id={pattern_id(@id, pattern)} class="q-pat">
                <span class="q-pat-p" phx-no-format><%= for {part, i} <- Enum.with_index(pattern_parts(pattern)) do %><i :if={rem(i, 2) == 1}>{part}</i><span :if={rem(i, 2) == 0}>{part}</span><% end %></span>
                <span class="q-pat-n">{Format.number(attempts)}</span>
                <span :if={is_map(@acts)} class="q-pat-a">
                  <.pattern_actions
                    :if={@acts[pattern]}
                    id={pattern_id(@id, pattern)}
                    act={@acts[pattern]}
                    panel={@panel}
                  />
                </span>
              </div>
              <div
                :if={panel_of(@panel, pattern_id(@id, pattern))}
                id={pattern_id(@id, pattern) <> "-panel"}
                class="q-pat-panel"
              >
                <.rule_panel panel={@panel} />
              </div>
            <% end %>
          </div>
        </div>
      </td>
    </tr>
    """
  end

  attr :id, :string, required: true
  attr :act, :map, required: true
  attr :panel, :map, default: nil

  # A pattern's Allow and Deny: a row's, named by the path the rule writes.
  defp pattern_actions(assigns) do
    open = panel_of(assigns.panel, assigns.id) != nil
    assigns = assign(assigns, open: open, action: open && assigns.panel[:action])

    ~H"""
    <.rule_actions
      id={@id}
      connection={%{host: @act.path}}
      rule_option={@act.rule_option}
      values={@act.values}
      expanded={@open}
      expanded_action={@action}
      controls={"#{@id}-panel"}
      deny={@act[:deny] == true}
    />
    """
  end

  # A pattern as it shows, cut at each `{name}`: the parts between them, then a name, in
  # turn.
  defp pattern_parts(pattern),
    do: Regex.split(~r/(\{[^\/{}]*\})/, shown_sent(pattern) || "", include_captures: true)

  attr :c, :map, required: true
  attr :copy_id, :string, default: nil

  # A host as a row's title, in mono, with its copy icon; the run API's requests as the
  # product's name.
  defp host_title(assigns) do
    ~H"""
    <span
      class={["q-dest q-cx-t", @c.run_api && "q-cx-qory"]}
      title={host_name(@c)}
    >
      <span class="q-cx-h"><bdi>{host_name(@c)}</bdi><.host_copy
        :if={@copy_id && !@c.run_api}
        id={@copy_id}
        c={@c}
      /></span>
    </span>
    """
  end

  defp host_name(%{run_api: true}), do: Apiary.ProductName.name()
  defp host_name(c), do: c.host

  # A row only the level above can allow: the reason a reader needs is that level's.
  defp elsewhere?(%{rule_option: :can_allow, allow_elsewhere: %{}}), do: true
  defp elsewhere?(_act), do: false

  # Whether a host's row gives a reason: the run API's requests only while a path's last
  # attempt was denied.
  defp reason?(c), do: not c.run_api or c.run_api_refused

  # A row with an after line (`after_line/1`) is a record of what held before what holds
  # now: its reason is told in the past tense.
  defp past?(act), do: !!(act && act[:after])

  # The rule the reason names links to the rule in force only when they are one: a record
  # that names a rule since replaced is about the past. A rule just added has the after
  # line's link, and a locked one its refusal's.
  defp rule_link(
         %{rule_option: option, rule_path: path, entry_host: host},
         %{raw_rule: host}
       )
       when option in [:can_allow, :can_deny, :above_deny] and is_binary(path) and
              is_binary(host),
       do: path

  defp rule_link(_act, _c), do: nil

  # Both spellings of a connection, as one map with every key present. Its host, path,
  # tool, rules, secret and methods are texts Forager sent, shown as an external system's
  # text is
  # (`shown_sent/1`). A host the wall refused for its form, and a path it refused as one
  # that reads two ways, are marked (`Apiary.ExternalText.marked/1`), since what is wrong
  # with them is the reason the row gives. What a row is found by, acted on and copied as
  # is its host, path and rule as sent (`raw_host`, `raw_path`, `raw_rule`), and so is
  # which case a row is and which words it says: its reason, its tool and whether it is a
  # tool invocation are decided by what was sent (`raw_path_rule`, `raw_tool`), never by
  # what is left to show. A request to the run API shows the instance's host, with no port
  # (`port` nil), and copies it (`copy_host`); it is still found and acted on by what was
  # sent (`raw_host`, `raw_port`). A host of a Network access table (`run_api`,
  # `run_api_refused`, `paths`, `channel`) is read too.
  defp normalise(connection) do
    get = fn keys -> Enum.find_value(keys, &Map.get(connection, &1)) end
    tool = blank(get.([:tool, :last_tool]))
    decision = get.([:decision, :last_decision])
    host = get.([:host])
    path = get.([:path]) || ""
    rule = blank(get.([:rule, :last_rule]))
    path_rule = blank(get.([:path_rule, :last_path_rule]))
    run_api = RunApi.run_api?(rule) or Map.get(connection, :run_api) == true

    %{
      host: shown_host(host, rule),
      raw_host: host,
      copy_host: if(run_api, do: RunApi.host(), else: host),
      run_api: run_api,
      run_api_refused: Map.get(connection, :run_api_refused) == true,
      port: if(run_api, do: nil, else: get.([:port])),
      raw_port: get.([:port]),
      path: shown_path(path, path_rule),
      raw_path: path,
      method: shown_sent(get.([:method])),
      request_method: shown_sent(get.([:request_method, :last_request_method])),
      decision: decision,
      rule: shown_sent(rule),
      raw_rule: rule,
      path_rule: shown_sent(path_rule),
      raw_path_rule: path_rule,
      credential: shown_sent(get.([:credential, :last_credential])),
      outcome: get.([:outcome, :last_outcome]),
      mode: get.([:mode, :last_mode]),
      tool: shown_sent(tool),
      raw_tool: tool,
      invocation: Runs.tool_invocation?(tool, decision),
      status: get.([:status, :last_status]),
      request_id: get.([:request_id]),
      stack: get.([:channel]) == "stack",
      channel: get.([:channel]) || "session",
      paths: Map.get(connection, :paths) == true,
      attempts: get.([:attempts]) || 0,
      allowed: get.([:allowed]) || 0,
      denied: get.([:denied]) || 0,
      runs: get.([:runs]) || 0,
      first_seen_at: get.([:first_seen_at, :at]),
      last_seen_at: get.([:last_seen_at, :at])
    }
  end

  defp blank(""), do: nil
  defp blank(value), do: value

  # A text Forager sent, as a row shows it: as an external system's text is
  # (`Apiary.ExternalText.present/1`), or marked (`Apiary.ExternalText.marked/1`) where
  # nothing is left of it to show, since the row's case follows what was sent; nil where
  # it sent none.
  defp shown_sent(nil), do: nil
  defp shown_sent(""), do: nil

  defp shown_sent(text),
    do: Apiary.ExternalText.present(text) || Apiary.ExternalText.marked(text)

  # A connection's host as a row shows it, in `<bdi>` (`shown_sent/1`), marked where the
  # wall refused it for its form, and the instance's for a request to the run API.
  defp shown_host(host, "wall:host-form"), do: Apiary.ExternalText.marked(host)
  defp shown_host(_host, @run_api_rule), do: RunApi.host()
  defp shown_host(host, _rule), do: shown_sent(host)

  # Its path the same, marked where the wall refused it as one that reads two ways; ""
  # for none.
  defp shown_path("", _path_rule), do: ""
  defp shown_path(path, "wall:ambiguous-path"), do: Apiary.ExternalText.marked(path)
  defp shown_path(path, _path_rule), do: shown_sent(path)

  defp share(allowed, denied) when allowed + denied > 0,
    do: round(allowed * 100 / (allowed + denied))

  defp share(_allowed, _denied), do: 100

  attr :allowed, :integer, required: true
  attr :denied, :integer, required: true
  attr :share, :integer, required: true

  # Allowed and denied as a thin split and its two numbers: a zero faint, the denied
  # number red only when there is one. The words are the title and a screen reader's.
  defp split(assigns) do
    assigns =
      assign(
        assigns,
        :words,
        gettext("%{allowed} allowed, %{denied} denied",
          allowed: Format.number(assigns.allowed),
          denied: Format.number(assigns.denied)
        )
      )

    ~H"""
    <span class="q-cx-split" title={@words}>
      <span class="q-split" aria-hidden="true"><i style={"width:#{@share}%"}></i><u style={"width:#{100 - @share}%"}></u></span>
      <span aria-hidden="true"><span class={@allowed == 0 && "q-zero"}>{Format.number(@allowed)}</span><span class="q-cx-sl">/</span><span class={
        if(@denied > 0, do: "q-cx-bad", else: "q-zero")
      }>{Format.number(@denied)}</span></span>
      <span class="sr-only">{@words}</span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :c, :map, required: true

  # The host's copy icon, on its line. It copies the host the `host:` filter finds the
  # row by: the host as sent, which Allow and Deny act on too, or, for a request to the
  # run API, the instance's host, which the row shows (`copy_host`). Its name and hint
  # have the host as the row shows it. "Copied" is said in the shell's one announcer,
  # never in a live region of each row (docs/ui.md). Its empty title keeps the
  # destination's title from showing over its hint.
  defp host_copy(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      phx-hook="CopyToClipboard"
      class="copy-btn q-cx-copy row-reveal tooltip tooltip-right"
      data-copy={@c.copy_host}
      data-copied-words={gettext("Copied")}
      data-tip={gettext("Copy %{host}", host: @c.host)}
      aria-label={gettext("Copy %{host}", host: @c.host)}
      title=""
    >
      <span class="copy-idle"><.icon name="hero-clipboard-document-micro" class="size-3.5" /></span>
      <span class="copy-done"><.icon name="hero-check-micro" class="size-3.5" /></span>
    </button>
    """
  end

  # The reason as words alone, for the title that shows a cut reason whole: the sentences
  # `reason/1` shows for a row of the workspace, in the same order and the same tense.
  defp reason_title(c, mixed, past) do
    parts = %{rule: c.rule || "", path: c.path_rule || ""}

    main =
      case reason_kind(c) do
        :own_address ->
          [
            gettext("The wall refuses link-local addresses and the machine's addresses,"),
            gettext("in either mode.")
          ]

        :host_form ->
          [
            gettext(
              "Forager refuses a host that is neither a name nor an address in canonical form,"
            ),
            gettext("in either mode.")
          ]

        :ambiguous_path ->
          [
            gettext("The path can be read two ways."),
            gettext("The wall denies it in either mode.")
          ]

        :run_api ->
          [rule_words(c) <> ".", gettext("The wall denies it in either mode.")]

        :denied_no_rule ->
          [no_rule_sentence(past), mode_sentence(c.mode, :denies, past)]

        :denied_no_path_rule ->
          [no_path_rule_sentence(past), mode_sentence(c.mode, :denies, past)]

        :tool_by_rule ->
          [plain_text(handed_sentence(c), parts)]

        :tool_no_rule ->
          [
            no_rule_sentence(past),
            mode_sentence(c.mode, :lets_through, past),
            plain_text(handed_sentence(c), parts)
          ]

        :allowed_no_rule ->
          [no_rule_sentence(past), mode_sentence(c.mode, :lets_through, past)]

        kind when kind in [:denied_by_rule, :allowed_by_rule] ->
          [rule_words(c)]

        :unknown ->
          [gettext("n/a")]
      end

    closed =
      c.decision == "allowed" && c.outcome == "refused" &&
        gettext("Closed when a new policy denied the host.")

    tool =
      c.decision == "denied" && c.raw_tool &&
        plain_text(rich_gettext("Refused before reaching the tool %{tool}.", tool: {:b, c.tool}))

    words = [main, closed, tool] |> List.flatten() |> Enum.reject(&(&1 in [nil, false, ""]))
    Enum.join(words, " ") <> if(mixed, do: " · " <> gettext("last attempt"), else: "")
  end

  # "Rule api.example, path /v1/*, secret model-key", as the row shows it.
  defp rule_words(c) do
    [
      gettext("Rule") <> " " <> (c.rule || ""),
      c.raw_path_rule && gettext("path") <> " " <> (c.path_rule || ""),
      c.decision == "allowed" && c.credential && gettext("secret") <> " " <> c.credential
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(", ")
  end

  # The request line on a terminated host, else the proxy's method.
  defp request_line(%{path: path} = c) when path != "" do
    "#{c.request_method || c.method} #{path}"
  end

  defp request_line(c), do: c.method

  attr :c, :map, required: true

  # A tool invocation is named by its tool: the request line follows, and the host, which
  # may be a name that exists only on Forager's machine, comes last and faint. A
  # request refused before it reached the tool is named by its host, as any denial.
  defp destination(%{c: %{invocation: true}} = assigns) do
    assigns = assign(assigns, :line, request_line(assigns.c))

    ~H"""
    <span
      class="q-dest q-dest-tool"
      title={destination_title(@c, @line)}
      data-request-id={@c.request_id}
    >
      <.tool_mark name={@c.tool} />
      <span :if={@line} class="q-rq text-muted">{middle(@line, 56)}</span>
      <span class="q-on"><bdi>{@c.host}</bdi>{@c.port && ":#{@c.port}"}</span>
    </span>
    """
  end

  defp destination(assigns) do
    assigns = assign(assigns, :line, request_line(assigns.c))

    ~H"""
    <span class="q-dest" title={destination_title(@c, @line)} data-request-id={@c.request_id}>
      <bdi>{@c.host}</bdi><span :if={@c.port} class="text-faint">:{@c.port}</span>
      <span :if={@line} class="q-rq text-muted">{middle(@line, 56)}</span>
    </span>
    """
  end

  # The host and its port as a row shows them: no port for a request to the run API.
  defp host_port(%{port: nil} = c), do: "#{c.host}"
  defp host_port(c), do: "#{c.host}:#{c.port}"

  # The whole destination, for the hover a cut cell needs; one request's id with it, where
  # the row is one request (the timeline's).
  defp destination_title(c, line) do
    whole =
      [c.invocation && c.tool, host_port(c), line]
      |> Enum.reject(&(&1 in [nil, false, ""]))
      |> Enum.join(" ")

    if c.request_id,
      do:
        gettext("%{destination}, request %{id}",
          destination: whole,
          id: shown_sent(c.request_id)
        ),
      else: whole
  end

  attr :c, :map, required: true
  attr :variant, :string, required: true
  attr :security, :boolean, default: true
  attr :rule_path, :string, default: nil, doc: "where the rule the reason names is, to link it"
  attr :rule_id, :string, default: nil, doc: "the id of that link"
  attr :past, :boolean, default: false, doc: "the row has an after line: the past tense"

  # Without security only the inline row has a reason, and it is the record's: the
  # decision, and the tool a request was for. Which rule matched, and in which mode, is
  # what the policy made of it.
  defp reason(%{security: false} = assigns) do
    ~H"""
    <b :if={@c.decision == "denied"}>{gettext("Denied.")}</b>
    <.rich :if={@c.decision == "allowed" && @c.invocation} text={handed_sentence(@c, false)} />
    <b :if={@c.decision == "allowed" && !@c.invocation}>{gettext("Allowed.")}</b>
    <span :if={@c.decision == "denied" && @c.raw_tool} class="q-for-tool">
      <.rich text={rich_gettext("Refused before reaching the tool %{tool}.", tool: {:b, @c.tool})} />
    </span>
    """
  end

  # C3: one sentence from the decision, the rule, the path rule and the mode of the last
  # attempt. The strings are rf's.
  defp reason(assigns) do
    assigns = assign(assigns, :kind, reason_kind(assigns.c))

    ~H"""
    <b :if={@variant == "inline" && @c.decision == "denied"}>{gettext("Denied.")}</b>
    <%= case @kind do %>
      <% :own_address -> %>
        <b>{gettext("The wall refuses link-local addresses and the machine's addresses,")}</b> {gettext(
          "in either mode."
        )}
      <% :host_form -> %>
        <b>{gettext("Forager refuses a host that is neither a name nor an address in canonical form,")}</b> {gettext(
          "in either mode."
        )}
      <% :ambiguous_path -> %>
        <b>{gettext("The path can be read two ways.")}</b> {gettext(
          "The wall denies it in either mode."
        )}
      <% :denied_no_rule -> %>
        <b>{no_rule_sentence(@past)}</b> {mode_sentence(@c.mode, :denies, @past)}
      <% :denied_no_path_rule -> %>
        <b>{no_path_rule_sentence(@past)}</b> {mode_sentence(@c.mode, :denies, @past)}
      <% :denied_by_rule -> %>
        {gettext("Rule")}
        <.rule value={@c.rule} path={@rule_path} id={@rule_id} /><span :if={@c.raw_path_rule}>, {gettext(
          "path"
        )}
        <.rule value={@c.path_rule} /></span>
      <% :run_api -> %>
        {gettext("Rule")}
        <.rule value={@c.rule} path={@rule_path} id={@rule_id} /><span :if={@c.raw_path_rule}>, {gettext(
          "path"
        )}
        <.rule value={@c.path_rule} /></span>. {gettext(
          "The wall denies it in either mode."
        )}
      <% :tool_by_rule -> %>
        <.rich text={handed_sentence(@c)}>
          <:part name={:rule}><.rule value={@c.rule} path={@rule_path} id={@rule_id} /></:part>
          <:part name={:path}><.rule value={@c.path_rule || ""} /></:part>
        </.rich>
      <% :tool_no_rule -> %>
        <b>{no_rule_sentence(@past)}</b> {mode_sentence(@c.mode, :lets_through, @past)}
        <.rich text={handed_sentence(@c)}>
          <:part name={:path}><.rule value={@c.path_rule || ""} /></:part>
        </.rich>
      <% :allowed_no_rule -> %>
        <b>{no_rule_sentence(@past)}</b> {mode_sentence(@c.mode, :lets_through, @past)}
      <% :allowed_by_rule -> %>
        <span :if={@variant == "inline"}><b>{gettext("Allowed")}</b> {gettext("by rule")}</span><span :if={
          @variant != "inline"
        }>{gettext("Rule")}</span>
        <.rule value={@c.rule} path={@rule_path} id={@rule_id} /><span :if={@c.raw_path_rule}>, {gettext(
          "path"
        )}
        <.rule value={@c.path_rule} /></span><span :if={@c.credential}>, {gettext("secret")}
        <.rule value={@c.credential} /></span>
      <% :unknown -> %>
        <span class="text-faint">{gettext("n/a")}</span>
    <% end %>
    <span :if={@c.decision == "allowed" && @c.outcome == "refused"}>
      {gettext("Closed when a new policy denied the host.")}
    </span>
    <span :if={@c.decision == "denied" && @c.raw_tool} class="q-for-tool">
      <.rich text={rich_gettext("Refused before reaching the tool %{tool}.", tool: {:b, @c.tool})} />
    </span>
    """
  end

  # A host's row of the run API's requests gives the reason of the denied path, not of the
  # host's last attempt (`reason?/1`).
  defp reason_kind(%{run_api_refused: true}), do: :run_api

  defp reason_kind(%{decision: "denied", raw_rule: "wall:own-address"}), do: :own_address
  defp reason_kind(%{decision: "denied", raw_rule: "wall:host-form"}), do: :host_form

  defp reason_kind(%{decision: "denied", raw_path_rule: "wall:ambiguous-path"}),
    do: :ambiguous_path

  # A request to the run API the wall kept, outside the run API's route, or a tunnel to
  # its host: the wall's rule, in either mode, never a missing path rule.
  defp reason_kind(%{decision: "denied", raw_rule: @run_api_rule}), do: :run_api

  defp reason_kind(%{decision: "denied", raw_rule: nil}), do: :denied_no_rule

  # A request inside a terminated tunnel was denied on its path: the row names the path,
  # the host's rule let the connection in, and no path entry matched. A denial without a
  # path is the host's, by a deny entry, and the rule is that entry.
  defp reason_kind(%{decision: "denied", raw_path: path, raw_path_rule: path_rule})
       when is_binary(path) and path != "" and path_rule in [nil, ""],
       do: :denied_no_path_rule

  defp reason_kind(%{decision: "denied"}), do: :denied_by_rule

  # A tool invocation was for the tool: that is what the reason says, and whether it
  # reached the tool (`handed_sentence/1`). A request a path rule refused is no tool
  # invocation and took a denial's reason above; `reason/1` adds whose host it was for.
  defp reason_kind(%{invocation: true, raw_rule: nil}), do: :tool_no_rule
  defp reason_kind(%{invocation: true}), do: :tool_by_rule
  defp reason_kind(%{decision: "allowed", raw_rule: nil}), do: :allowed_no_rule
  defp reason_kind(%{decision: "allowed"}), do: :allowed_by_rule
  defp reason_kind(_c), do: :unknown

  # Handed to the tool, by the host's rule and the path rule when either matched, when the
  # request reached it. One that did not (the tool was not running, or a reload closed
  # the connection) was only for the tool: the outcome says what became of it.
  defp handed_sentence(c, rules? \\ true)
  defp handed_sentence(%{outcome: "connected"} = c, true), do: handed(c)
  defp handed_sentence(c, true), do: meant(c)

  # The same, of the record alone: no rule is named.
  defp handed_sentence(%{outcome: "connected"} = c, false),
    do: rich_gettext("Handed to %{tool}", tool: {:b, c.tool})

  defp handed_sentence(c, false), do: rich_gettext("For %{tool}", tool: {:b, c.tool})

  defp handed(%{raw_rule: nil, raw_path_rule: nil} = c),
    do: rich_gettext("Handed to %{tool}", tool: {:b, c.tool})

  defp handed(%{raw_rule: nil} = c),
    do: rich_gettext("Handed to %{tool}, path %{path}", tool: {:b, c.tool}, path: {:part, :path})

  defp handed(%{raw_path_rule: nil} = c),
    do:
      rich_gettext("Handed to %{tool} by rule %{rule}", tool: {:b, c.tool}, rule: {:part, :rule})

  defp handed(c) do
    rich_gettext("Handed to %{tool} by rule %{rule}, path %{path}",
      tool: {:b, c.tool},
      rule: {:part, :rule},
      path: {:part, :path}
    )
  end

  defp meant(%{raw_rule: nil, raw_path_rule: nil} = c),
    do: rich_gettext("For %{tool}", tool: {:b, c.tool})

  defp meant(%{raw_rule: nil} = c),
    do: rich_gettext("For %{tool}, path %{path}", tool: {:b, c.tool}, path: {:part, :path})

  defp meant(%{raw_path_rule: nil} = c),
    do: rich_gettext("For %{tool} by rule %{rule}", tool: {:b, c.tool}, rule: {:part, :rule})

  defp meant(c) do
    rich_gettext("For %{tool} by rule %{rule}, path %{path}",
      tool: {:b, c.tool},
      rule: {:part, :rule},
      path: {:part, :path}
    )
  end

  defp no_rule_sentence(false), do: gettext("No rule matches.")
  defp no_rule_sentence(true), do: gettext("No rule matched.")

  defp no_path_rule_sentence(false), do: gettext("Host allowed, no path rule matches.")
  defp no_path_rule_sentence(true), do: gettext("Host allowed, no path rule matched.")

  # The mode is the event's; an event that names neither mode says only what it knows.
  defp mode_sentence("enforce", :denies, false), do: gettext("Enforce mode denies it.")
  defp mode_sentence("enforce", :denies, true), do: gettext("Enforce mode denied it.")

  defp mode_sentence("observe", :lets_through, false),
    do: gettext("Observe mode lets it through.")

  defp mode_sentence("observe", :lets_through, true), do: gettext("Observe mode let it through.")
  defp mode_sentence(_mode, :denies, false), do: gettext("The policy denies it.")
  defp mode_sentence(_mode, :denies, true), do: gettext("The policy denied it.")
  defp mode_sentence(_mode, :lets_through, _past), do: gettext("It was let through.")

  attr :value, :string, required: true
  attr :path, :string, default: nil, doc: "the rule's page, where the name links to it"
  attr :id, :string, default: nil

  defp rule(%{path: path} = assigns) when is_binary(path) do
    ~H"""
    <.link id={@id} navigate={@path} class="q-rule-a"><.mono class="q-rule" bare>{@value}</.mono></.link>
    """
  end

  defp rule(assigns) do
    ~H"""
    <.mono class="q-rule" bare>{@value}</.mono>
    """
  end

  attr :value, :string, default: nil
  attr :invocation, :boolean, default: false, doc: "whether the request was a tool invocation"
  attr :status, :integer, default: nil, doc: "what the host or the tool answered"

  # One element whatever the value: the inline row places it in a grid cell of its own. An
  # answer of 400 or more and a failed dial look as any other: the run went on from them.
  defp outcome(assigns) do
    ~H"""
    <span
      :if={@value == "connected" && @invocation}
      class="q-outcome"
      title={@status && gettext("The tool answered %{status}.", status: @status)}
    >
      {if @status,
        do: gettext("Answered %{status}", status: @status),
        else: gettext("Handed over")}
    </span>
    <span :if={@value == "connected" && !@invocation} class="q-outcome">
      {gettext("Connected")}<span
        :if={@status}
        class="q-outcome-code"
        title={gettext("The host answered %{status}.", status: @status)}
      >{@status}</span>
    </span>
    <span :if={@value == "dial_failed"} class="q-outcome">{gettext("Dial failed")}</span>
    <span :if={@value == "refused"} class="q-outcome q-outcome-refused">{gettext("Refused")}</span>
    <span :if={@value not in ~w(connected dial_failed refused)} class="text-xs text-faint">
      {shown_sent(@value) || gettext("n/a")}
    </span>
    """
  end

  attr :c, :map, required: true
  attr :started_at, :any, default: nil

  defp seen(%{started_at: %DateTime{}} = assigns) do
    ~H"""
    <.offset at={@c.last_seen_at} from={@started_at} class="!text-[12.5px] !text-muted" />
    """
  end

  defp seen(assigns) do
    ~H"""
    <.relative_time at={@c.last_seen_at} />
    """
  end

  ## Connections tables

  @doc """
  The table of a run's hosts (`variant="table"`, C1, `Apiary.Runs.Record.hosts/3`) or of
  the workspace's across runs (`variant="workspace"`, C2,
  `Apiary.Runs.page_destinations/3`), the content of a Network access page or tab. `rows`
  are hosts as `<.connection_row>` reads them; `row_id` gives each its DOM id (`"cx-<id>"`
  for a run's row, `"dst-<hash>"` for the workspace's).

  Both are one row spec, with no tint and no mark, and fit their width: columns join as the
  table's width grows (a container query, as `CoreComponents.table/1`'s `from`), so
  nothing is cut at the right. The reason and the attempts from 600 px (below it, the
  reason is a line under the host), the last seen from 780, the runs from 840; the host
  and its split never go, and the host is never cut. A run's is the same without the runs,
  its times the offsets inside the run. A host opens to its paths (`open`).
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the accessible name of the scroll region"
  attr :rows, :list, required: true
  attr :variant, :string, default: "table", values: ~w(table workspace)
  attr :started_at, :any, default: nil
  attr :row_id, :any, default: nil

  attr :open, :map,
    default: %{},
    doc: "`destination_key/1` of an open host => its paths, `[{pattern, attempts}]`"

  attr :acts, :map,
    default: nil,
    doc:
      "a row's DOM id => what it may ask of the policy (`rule_actions/1`); nil leaves the slots empty"

  attr :security, :boolean,
    default: true,
    doc: "false: no Reason column, no column of rule actions, and `acts` is not read"

  attr :panel, :map,
    default: nil,
    doc: "the page's open panel of a row's Allow or Deny (`rule_panel/1`), shown under its row"

  attr :class, :any, default: nil

  def connections_table(assigns) do
    assigns = assign(assigns, :row_id, assigns.row_id || (&default_row_id/1))

    ~H"""
    <div
      class={["q-tbl overflow-x-auto rounded-box border border-line bg-base-100 shadow-xs", @class]}
      tabindex="0"
      role="region"
      aria-label={@label}
    >
      <table class={[
        "table q-cxt q-cxt-ws",
        @variant == "table" && "q-cxt-run"
      ]}>
        <thead>
          <tr>
            <th scope="col" class="q-cx-ex"><span class="sr-only">{gettext("Open")}</span></th>
            <th scope="col">{gettext("Host")}</th>
            <th :if={@variant == "workspace"} scope="col" class="q-num q-cx-runs">
              {gettext("Runs")}
            </th>
            <th scope="col" class="q-num q-from-sm">{gettext("Attempts")}</th>
            <th scope="col">{gettext("Allowed / denied")}</th>
            <th :if={@security} scope="col" class="q-from-sm">{gettext("Reason")}</th>
            <th scope="col" class="q-cx-seen">{gettext("Last seen")}</th>
            <th :if={@security} scope="col" class="q-cx-acts">
              <span class="sr-only">{gettext("Rule actions")}</span>
            </th>
          </tr>
        </thead>
        <tbody id={@id}>
          <.connection_row
            :for={row <- @rows}
            id={@row_id.(row)}
            connection={row}
            variant={@variant}
            started_at={@started_at}
            open={@open[destination_key(row)]}
            act={@security && @acts && @acts[@row_id.(row)]}
            panel={@security && panel_of(@panel, @row_id.(row))}
            path_panel={@security && path_panel_of(@panel, @row_id.(row))}
            security={@security}
          />
        </tbody>
      </table>
    </div>
    """
  end

  # The panel is of the row whose Allow, Deny or lock opened it.
  defp panel_of(%{anchor: anchor} = panel, id), do: if(row_of_anchor(anchor) == id, do: panel)
  defp panel_of(_panel, _id), do: nil

  # The panel of one of the row's patterns.
  defp path_panel_of(%{anchor: anchor} = panel, id) do
    if String.starts_with?(row_of_anchor(anchor) || "", id <> "-p-"), do: panel
  end

  defp path_panel_of(_panel, _id), do: nil

  @doc """
  The DOM id of a pattern of an open host's paths, under the host's row `row_id`
  (`dom_token/1` of the pattern). Its Allow and Deny are `<id>-allow` and `<id>-deny`, its
  panel `<id>-panel`.
  """
  def pattern_id(row_id, pattern), do: "#{row_id}-p-" <> dom_token(pattern)

  @doc """
  The row a panel's anchor is of: the anchor is the id of the control that opened the
  panel, `<row>-allow`, `<row>-deny` or `<row>-lock`; nil for any other id.
  """
  def row_of_anchor(anchor) when is_binary(anchor) do
    Enum.find_value(~w(-allow -deny -lock), fn suffix ->
      if String.ends_with?(anchor, suffix), do: String.replace_suffix(anchor, suffix, "")
    end)
  end

  def row_of_anchor(_anchor), do: nil

  defp default_row_id(%{id: id}) when is_binary(id), do: "cx-#{id}"
  defp default_row_id(row), do: destination_id(row)

  @doc """
  The DOM id of a host across runs. Never an index, and not a short hash either: the host
  is Forager's string, and two of them must not be made to share an id. See
  `dom_token/1`.
  """
  def destination_id(row), do: "dst-" <> dom_token(destination_key(row))

  @doc """
  What a row of a Network access table is: `{channel, host}`, its channel the row's
  (`Apiary.Runs.Record.hosts/3`). What a page opens a row by.
  """
  def destination_key(%{host: host} = row), do: {Map.get(row, :channel) || "session", host}

  @doc """
  A token for a DOM id made from strings the page does not control: the first 16
  characters of the lower-case Base32 of the SHA-256 of the term, 80 bits of it, so a
  collision cannot be arranged.
  """
  def dom_token(term) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(term))
    |> Base.encode32(case: :lower, padding: false)
    |> binary_part(0, 16)
  end

  ## What a connection's row may ask of the policy

  defp rule_action_attrs(act) do
    %{
      rule_option: act.rule_option,
      values: act[:values] || %{},
      rule_path: act[:rule_path],
      entry_host: act[:entry_host],
      expanded: act[:expanded] == true,
      expanded_action: act[:expanded_action],
      deny: act[:deny] == true,
      above: act[:above],
      allow_elsewhere: act[:allow_elsewhere],
      allow_path: act[:allow_path],
      locked: act[:locked]
    }
  end

  @doc """
  A row's acts (docs/ui.md, Lists): two fixed slots, Allow then Deny, so every Deny sits in
  one column; a slot whose act does not apply holds an empty 24 px gap, and nothing is ever
  a disabled control. Allow (a check in a circle) and Deny (the deny mark) are icons, each
  with a hint and the host in its name, shown on hover, on focus inside the row and while
  the row's panel is open, always on a touch screen, at every width; each opens the row's
  panel (`rule_panel/1`) under the row, and says whether it is open (`aria-expanded`). Only
  the act that would change something shows: Allow on a `:can_allow` row, Deny on a
  `:can_deny` one, both on a `:can_allow` row no rule decides (`deny`). Where only the
  level above the workspace allows a host (`allow_elsewhere`), Allow opens a panel that
  leads there, for a reader who may change it there (`allow_path`); the rest see a lock.

  Where no rule here can change the row, the Allow slot holds a faint lock whose hint says
  why, reachable by the keyboard: a deny of the level above (`:above_deny`), the wall
  (`:wall`, `wall_tip/1`), a host no rule can name (`:unnameable`, `unnameable_tip/0`), a
  host enforce lets through whatever the rules say (`:required`, on Network access). A
  locked rule of the workspace (`:locked_deny`, `:locked_allow`) is a lock button whose
  hint says who locked it and when, where known (`locked`), and which opens the refusal
  in place. A row a rule answers (`{:rule_added, _}`) has its way to the rule in its
  after line (`after_line/1`). The controls are `<id>-allow`, `<id>-deny` and `<id>-lock`,
  `id` being the row's.

  `values` ride on the `rule_open` event; they name the row and are looked up among the
  rows the page holds, never trusted.
  """
  attr :id, :string, required: true, doc: "the row's id"
  attr :connection, :map, required: true
  attr :rule_option, :any, required: true
  attr :values, :map, default: %{}
  attr :rule_path, :string, default: nil
  attr :entry_host, :string, default: nil, doc: "the host of the rule that decides the row"
  attr :expanded, :boolean, default: false
  attr :expanded_action, :atom, default: nil, doc: "which of two actions the open panel is of"
  attr :controls, :string, default: nil, doc: "the id of the row's panel, which the acts open"
  attr :deny, :boolean, default: false, doc: "a `:can_allow` row no rule decides: Deny too"
  attr :locked, :any, default: nil, doc: "`%{by:, at:}` of a locked rule, where known"

  attr :above, :any,
    default: nil,
    doc: "`%{name:, action:}` where a rule of the level above the workspace decides the row"

  attr :allow_elsewhere, :any,
    default: nil,
    doc: "`%{name:}` where only the level above the workspace allows a host"

  attr :allow_path, :string,
    default: nil,
    doc: "the level above's New rule page with the host, to allow it there"

  def rule_actions(%{rule_option: option} = assigns) when option in [:can_allow, :can_deny] do
    host = assigns.connection.host
    elsewhere = assigns.allow_elsewhere

    assigns =
      assign(assigns,
        allow: option == :can_allow,
        deny: option == :can_deny or assigns.deny,
        allow_open: assigns.expanded and assigns.expanded_action == :allow,
        deny_open: assigns.expanded and assigns.expanded_action == :deny,
        allow_tip:
          if(elsewhere,
            do: gettext("Allow %{host} in %{name}'s policy", host: host, name: elsewhere.name),
            else: gettext("Allow %{host}", host: host)
          ),
        elsewhere_lock:
          elsewhere && !assigns.allow_path &&
            gettext("Only %{name}'s policy allows a host here", name: elsewhere.name)
      )

    ~H"""
    <span class="q-acts-pair">
      <.act_icon
        :if={@allow && !@elsewhere_lock}
        id={"#{@id}-allow"}
        action="allow"
        tip={@allow_tip}
        label={@allow_tip}
        open={@allow_open}
        controls={@controls}
        values={@values}
      />
      <.act_lock :if={@allow && @elsewhere_lock} id={"#{@id}-lock"} tip={@elsewhere_lock} />
      <.act_gap :if={!@allow} />
      <.act_icon
        :if={@deny}
        id={"#{@id}-deny"}
        action="deny"
        tip={gettext("Deny %{host}", host: @connection.host)}
        label={gettext("Deny %{host}", host: @connection.host)}
        open={@deny_open}
        controls={@controls}
        values={@values}
      />
      <.act_gap :if={!@deny} />
    </span>
    """
  end

  def rule_actions(%{rule_option: option} = assigns)
      when option in [:locked_deny, :locked_allow] do
    host = assigns.entry_host || assigns.connection.host
    assigns = assign(assigns, :tip, locked_tip(option, host, assigns.locked))

    ~H"""
    <span class="q-acts-pair">
      <button
        type="button"
        id={"#{@id}-lock"}
        class="q-act-lock tooltip tooltip-left"
        data-tip={@tip}
        phx-click={
          JS.push("rule_open",
            value:
              Map.put(@values, "action", if(@rule_option == :locked_deny, do: "allow", else: "deny"))
          )
        }
        aria-controls={@controls}
        aria-expanded={to_string(@expanded)}
        aria-label={@tip}
      >
        <.icon name="hero-lock-closed-micro" class="size-3.5" />
      </button>
      <.act_gap />
    </span>
    """
  end

  def rule_actions(%{rule_option: :above_deny} = assigns) do
    name = (assigns.above && assigns.above.name) || "?"
    host = assigns.entry_host || assigns.connection.host

    assigns =
      assign(
        assigns,
        :tip,
        gettext("%{name}'s policy denies %{host}", name: name, host: host) <>
          ". " <> gettext("No workspace or target rule can allow it.")
      )

    ~H"""
    <span class="q-acts-pair"><.act_lock id={"#{@id}-lock"} tip={@tip} /><.act_gap /></span>
    """
  end

  # The hint sits above the lock: to its left it would cover the row's reason.
  def rule_actions(%{rule_option: :required} = assigns) do
    ~H"""
    <span class="q-acts-pair">
      <.act_lock
        id={"#{@id}-lock"}
        tip={gettext("Allowed for every run")}
        placement="tooltip-top q-tip-inset"
      />
      <.act_gap />
    </span>
    """
  end

  def rule_actions(%{rule_option: :wall} = assigns) do
    c = assigns.connection

    # Which wall it was is read from what Forager sent (`normalise/1`'s `raw_rule`).
    get = fn keys -> Enum.find_value(keys, &Map.get(c, &1)) end

    reason = %{
      rule: get.([:raw_rule, :rule, :last_rule]),
      path_rule: get.([:raw_path_rule, :path_rule, :last_path_rule])
    }

    assigns = assign(assigns, :tip, wall_tip(reason) || gettext("No rule changes this"))

    ~H"""
    <span class="q-acts-pair"><.act_lock id={"#{@id}-lock"} tip={@tip} /><.act_gap /></span>
    """
  end

  def rule_actions(%{rule_option: {:rule_added, _action}} = assigns) do
    ~H"""
    <span class="q-acts-pair"><.act_gap /><.act_gap /></span>
    """
  end

  def rule_actions(assigns) do
    ~H"""
    <span class="q-acts-pair">
      <.act_lock id={"#{@id}-lock"} tip={unnameable_tip()} /><.act_gap />
    </span>
    """
  end

  @doc """
  wall_tip/1 is the hint of the lock on a row the wall refused, from the row's `rule` and
  `path_rule`: the wall refused the host as the machine's address (`wall:own-address`)
  or for its form (`wall:host-form`), or the request for its path
  (`wall:ambiguous-path`). nil for any other.
  """
  @spec wall_tip(map) :: String.t() | nil
  def wall_tip(%{rule: "wall:own-address"}),
    do:
      gettext(
        "The wall refused this, not a rule. A rule naming this exact host opens the machine's addresses to it; link-local addresses never open."
      )

  def wall_tip(%{rule: "wall:host-form"}),
    do: gettext("The wall refused this, not a rule: no rule can name a host written this way.")

  def wall_tip(%{path_rule: "wall:ambiguous-path"}),
    do:
      gettext(
        "The wall refused this, not a rule: the request's path reads two ways. A request with a plain path gets through."
      )

  def wall_tip(_reason), do: nil

  @doc "unnameable_tip/0 is the hint of the lock on a row whose host no rule can name."
  @spec unnameable_tip() :: String.t()
  def unnameable_tip, do: gettext("No rule can name this host.")

  attr :id, :string, required: true
  attr :action, :string, required: true, values: ~w(allow deny)
  attr :tip, :string, required: true
  attr :label, :string, required: true
  attr :open, :boolean, default: false
  attr :controls, :string, default: nil
  attr :values, :map, default: %{}

  # Allow or Deny: an icon in a 24 px box, its hint the console's tooltip, its name the
  # host's.
  defp act_icon(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      class="q-act-i q-hov tooltip tooltip-left"
      data-action={@action}
      data-tip={@tip}
      aria-label={@label}
      aria-controls={@controls}
      aria-expanded={to_string(@open)}
      phx-click={JS.push("rule_open", value: Map.put(@values, "action", @action))}
    >
      <.icon
        name={if @action == "deny", do: "hero-no-symbol-micro", else: "hero-check-circle-micro"}
        class="size-4"
      />
    </button>
    """
  end

  attr :id, :string, required: true
  attr :tip, :string, required: true
  attr :placement, :string, default: "tooltip-left"

  @doc """
  Why no rule here changes the row: a faint lock, its hint (`data-tip`) reachable by the
  keyboard.
  """
  def act_lock(assigns) do
    ~H"""
    <span
      id={@id}
      class={["q-act-lock tooltip", @placement]}
      tabindex="0"
      role="img"
      aria-label={@tip}
      data-tip={@tip}
    >
      <.icon name="hero-lock-closed-micro" class="size-3.5" />
    </span>
    """
  end

  defp act_gap(assigns) do
    ~H"""
    <span class="q-act-gap" aria-hidden="true"></span>
    """
  end

  # The locked rule, and who locked it and when where the newest history says so.
  defp locked_tip(option, host, locked) do
    rule =
      if option == :locked_deny,
        do: gettext("A locked workspace rule denies %{rule}.", rule: host),
        else: gettext("A locked workspace rule allows %{rule}.", rule: host)

    case locked do
      %{by: by, at: %DateTime{} = at} when is_binary(by) ->
        rule <> " " <> gettext("Locked by %{name} on %{date}.", name: by, date: Format.date(at))

      %{by: by} when is_binary(by) ->
        rule <> " " <> gettext("Locked by %{name}.", name: by)

      _unknown ->
        rule
    end
  end

  @doc """
  The line a row gains once a rule answers it. The row above it is the record and stays as
  it was. `line` is `%{action, level, version, by, at, state, reloaded_at}`, `reloaded_at`
  the time of the policy the run applied once it is the one in force, with
  `changed?` true when the rule was changed rather than added, and `by` the address of
  who made it, `:you` for the reader, or nil; `state` is
  `:pending` (the run is alive and has not reported the digest in force), `:in_force` (it
  has: claimed from the record, never after a timer), `:ended`, `:machine` (the run takes
  no policy from this server) or `:workspace` (the workspace's page, which says nothing of
  a run).
  """
  attr :id, :string, required: true
  attr :line, :map, required: true
  attr :rule_path, :string, default: nil, doc: "the rule's page: the line ends with Show the rule"
  attr :rule_id, :string, default: nil, doc: "the id of that link"

  def after_line(assigns) do
    ~H"""
    <div id={@id} class="q-after" data-state={@line.state}>
      <.badge color={after_color(@line.state)}>
        <.icon name="hero-shield-check-micro" class="size-3" />{after_badge(@line)}
      </.badge>
      <span>
        <.rich text={after_head(@line)}>
          <:part name={:version}><.scoped_version version={@line.version} class="text-xs" /></:part>
        </.rich><span :if={@line.state != :in_force && @line.by}>{" "}<.rich text={by_words(@line)} /></span><span :if={
          @line.state != :in_force && @line.at
        }> · <.relative_time at={@line.at} /></span>. {after_sentence(@line)}
        <.link :if={@rule_path} id={@rule_id} navigate={@rule_path} class="q-after-rule">
          {gettext("Show the rule")}
        </.link>
      </span>
    </div>
    """
  end

  # Who made the rule, in the after line: "you" for the reader; anyone else their first
  # letter, with the address as its tooltip (`ApiaryWeb.CoreComponents.avatar/1`).
  defp by_words(line), do: rich_gettext("by %{name}", name: by_letter(line.by))

  defp by_letter(:you), do: gettext("you")

  defp by_letter(email) do
    assigns = %{email: email}
    ~H|<.avatar email={@email} size="xs" />|
  end

  # Who locked the rule, in a refusal: their first letter, with the address as its
  # tooltip (`ApiaryWeb.CoreComponents.avatar/1`).
  defp locker(refusal) do
    assigns = %{email: refusal.locked_by, reader: refusal[:reader]}
    ~H|<.avatar email={@email} reader={@reader} size="xs" />|
  end

  defp after_badge(%{state: :in_force}), do: gettext("In force in this run")
  defp after_badge(%{changed?: true}), do: gettext("Rule changed")
  defp after_badge(_line), do: gettext("Rule added")

  defp after_color(:in_force), do: "success"
  defp after_color(:pending), do: "info"
  defp after_color(:workspace), do: "info"
  defp after_color(_state), do: "neutral"

  # The head of the line, with the version the rule is in when it is known.
  defp after_head(%{version: nil} = line), do: after_head_alone(line)

  defp after_head(%{action: :deny, level: :target}),
    do: rich_gettext("Denied for this target in %{version}", version: {:part, :version})

  defp after_head(%{action: :deny}),
    do: rich_gettext("Denied for the workspace in %{version}", version: {:part, :version})

  defp after_head(%{level: :target}),
    do: rich_gettext("Allowed for this target in %{version}", version: {:part, :version})

  defp after_head(_line),
    do: rich_gettext("Allowed for the workspace in %{version}", version: {:part, :version})

  defp after_head_alone(%{action: :deny, level: :target}), do: gettext("Denied for this target")
  defp after_head_alone(%{action: :deny}), do: gettext("Denied for the workspace")
  defp after_head_alone(%{level: :target}), do: gettext("Allowed for this target")
  defp after_head_alone(_line), do: gettext("Allowed for the workspace")

  defp after_sentence(%{state: :pending}), do: gettext("The run has not reloaded yet.")

  defp after_sentence(%{state: :in_force, reloaded_at: %DateTime{} = at}),
    do: gettext("The run reloaded at %{time}.", time: Format.time(at, seconds: true))

  defp after_sentence(%{state: :in_force}), do: gettext("The run has reported it.")

  defp after_sentence(%{state: :ended}),
    do: gettext("This run has ended; the next run of the target has it.")

  defp after_sentence(%{state: :machine}),
    do: gettext("This run uses its machine's policy and does not take this one.")

  defp after_sentence(_line), do: nil

  @doc """
  What a row's Allow or Deny opens: a panel in place, in the page's flow under the row it
  is of (`connection_row/1`'s `panel`), never an overlay. `panel`
  is the page's state of it:

      %{anchor:, action: :allow | :deny, host:, path:, pattern:, page: :run | :workspace, level:,
        target: %{label:} | nil, targets: [%{id, label, runs}], choice:,
        what: %{target:, workspace:}, own_rule:, workspace:, alive:, fetched:, interval:, consequence:, error:,
        refusal: nil | %{rule_option:, rule:, locked_by:, locked_at:, owner:, who:, rule_path:,
          reader:}}

  A host row's panel is of the host on every path (`path` empty); a pattern's
  (`pattern` true) of the path its rule writes, which it names.

  Or, where only the level above the workspace allows the host, `%{anchor:, host:,
  elsewhere: %{name:, path:}}`. A refusal's `who` is the edition's sentence of who may
  change a locked rule (`c:ApiaryWeb.Edition.who_may_sentence/2`), said to a reader who
  may not (`owner` false), or nil for the core's. Its `locked_by` is the address of who
  locked the rule, and `reader` the reader's.

  The form changes with `rule_change` and is sent with `rule_submit`: Enter sends it once
  its button says what it does. Cancel and Escape send `rule_cancel`. A refusal, and the
  way to the level above, have no form. The `RulePanel` hook moves the focus into the
  panel as it opens and back to the control that opened it (`anchor`) as it goes.
  """
  attr :id, :string, default: "rule-panel"
  attr :panel, :map, required: true

  def rule_panel(%{panel: %{elsewhere: %{}}} = assigns) do
    ~H"""
    <.rule_frame
      id={@id}
      anchor={@panel.anchor}
      kind="elsewhere"
      aria-describedby={"#{@id}-elsewhere"}
    >
      <header class="q-rp-head">
        <h3 id={"#{@id}-title"}>
          <.spliced text={gettext("Allow %{host}", host: hole())}>
            <span class="q-rp-host"><bdi>{shown_middle(@panel.host, 40)}</bdi></span>
          </.spliced>
        </h3>
      </header>
      <p id={"#{@id}-elsewhere"}>
        {gettext(
          "%{name} allows only the hosts on its list, so an allow of this workspace would not be in force. Add it to %{name}'s policy, for every workspace?",
          name: @panel.elsewhere.name
        )}
      </p>
      <div class="q-rp-act">
        <.button
          id={"#{@id}-elsewhere-open"}
          variant="primary"
          navigate={@panel.elsewhere.path}
          data-autofocus
        >
          {gettext("Open %{name}'s policy", name: @panel.elsewhere.name)}
        </.button>
        <.button id={"#{@id}-close"} phx-click="rule_cancel">{gettext("Cancel")}</.button>
      </div>
    </.rule_frame>
    """
  end

  def rule_panel(%{panel: %{refusal: %{}}} = assigns) do
    ~H"""
    <.rule_frame id={@id} anchor={@panel.anchor} kind="refusal">
      <header class="q-rp-head">
        <.icon name="hero-lock-closed-micro" class="size-4 text-faint" />
        <h3 id={"#{@id}-title"}>
          <.spliced text={
            if @panel.refusal.rule_option == :locked_deny,
              do: gettext("%{host} stays denied", host: hole()),
              else: gettext("%{host} stays allowed", host: hole())
          }>
            <span class="q-rp-host"><bdi>{shown_middle(@panel.host, 40)}</bdi></span>
          </.spliced>
        </h3>
      </header>
      <.notice kind={:warning}>
        <span id={"#{@id}-refusal"}>
          <.spliced text={
            if @panel.refusal.rule_option == :locked_deny,
              do: gettext("A locked workspace rule denies %{rule}.", rule: hole()),
              else: gettext("A locked workspace rule allows %{rule}.", rule: hole())
          }>
            <.mono bare>{@panel.refusal.rule}</.mono>
          </.spliced>
          {if @panel.refusal.rule_option == :locked_deny,
            do:
              gettext(
                "It holds against every target, so no rule added here would change what happens."
              ),
            else: gettext("It holds against every target, so a deny added here would change nothing.")}
          <span :if={@panel.refusal.locked_by}>
            <.rich text={
              if @panel.refusal.locked_at,
                do:
                  rich_gettext("Locked by %{name} on %{date}.",
                    name: locker(@panel.refusal),
                    date: Format.date(@panel.refusal.locked_at)
                  ),
                else: rich_gettext("Locked by %{name}.", name: locker(@panel.refusal))
            } />
          </span>
          {if @panel.refusal.owner,
            do: gettext("You can change or unlock it on the workspace's policy page."),
            else: @panel.refusal[:who] || gettext("Only an owner can change or unlock it.")}
        </span>
      </.notice>
      <div class="q-rp-act">
        <.button id={"#{@id}-locked-rule"} navigate={@panel.refusal.rule_path}>
          {gettext("Show the locked rule")}
        </.button>
        <.button id={"#{@id}-close"} phx-click="rule_cancel" data-autofocus>
          {gettext("Close")}
        </.button>
      </div>
    </.rule_frame>
    """
  end

  def rule_panel(assigns) do
    panel = assigns.panel

    # A target option is offered where there is one to name.
    target? =
      (panel.page == :run and panel.target != nil) or
        (panel.page == :workspace and panel.targets != [])

    assigns =
      assigns
      |> assign(:deny, panel.action == :deny)
      |> assign(:what, panel_what(panel))
      |> assign(:ready, panel_ready?(panel))
      # The focus lands on the option chosen, else on the first.
      |> assign(:first, if(target? and panel.level != :workspace, do: :target, else: :workspace))

    ~H"""
    <.rule_frame id={@id} anchor={@panel.anchor} kind={Atom.to_string(@panel.action)}>
      <form
        id={"#{@id}-form"}
        class="q-rp-form"
        phx-change="rule_change"
        phx-submit="rule_submit"
        novalidate
      >
        <header class="q-rp-head">
          <PolicyComponents.rule_mark action={if @deny, do: "deny", else: "allow"} />
          <h3 id={"#{@id}-title"}>
            <.spliced text={panel_title(@deny, @panel[:pattern] || (@what && @what.kind == :path))}>
              <span
                class="q-rp-host"
                title={shown_sent(@panel.host)}
              ><bdi>{shown_middle(@panel.host, 40)}</bdi></span>
            </.spliced>
          </h3>
        </header>
        <div :if={@panel.error} id={"#{@id}-error"} role="alert">
          <.notice kind={:error}>{@panel.error}</.notice>
        </div>

        <fieldset
          :if={@panel[:pattern] || (@what && @what.kind == :path)}
          id={"#{@id}-what-set"}
        >
          <legend :if={@what && is_list(@what.paths)}>
            {gettext("What. This host has path rules:")}
            <.mono :for={path <- Enum.take(@what.paths, 6)} bare class="q-rule">
              {middle(path, 40)}
            </.mono>
            <span :if={length(@what.paths) > 6}>
              {ngettext("and %{number} more", "and %{number} more", length(@what.paths) - 6,
                number: Format.number(length(@what.paths) - 6)
              )}
            </span>
            <span :if={@what.paths == []}>{gettext("none, so no path is allowed")}</span>
          </legend>
          <p id={"#{@id}-what"} class="q-rp-what">
            <b>{gettext("This path")}</b>
            <.mono bare class="q-rule">{shown_middle(@panel.path, 64)}</.mono>
            {if @deny,
              do: gettext("is taken out of the paths in force for the host."),
              else: gettext("is added to the paths in force for the host.")}
          </p>
        </fieldset>

        <fieldset>
          <legend>{gettext("For")}</legend>
          <label :if={@panel.page == :run and @panel.target} class="q-rp-opt">
            <input
              type="radio"
              name="for"
              value="target"
              checked={@panel.level == :target}
              data-autofocus={@first == :target}
            />
            <span>
              <b>{gettext("This target")}</b>
              <span class="font-mono text-xs text-muted">{middle(@panel.target.label, 48)}</span>
            </span>
            <small :if={@deny && @panel.consequence[:target]}>
              {@panel.consequence.target}
            </small>
          </label>
          <label :if={@panel.page == :workspace and @panel.targets != []} class="q-rp-opt">
            <input
              type="radio"
              name="for"
              value="target"
              checked={@panel.level == :target}
              data-autofocus={@first == :target}
            />
            <span><b>{gettext("One target")}</b></span>
            <small :if={@deny && @panel.consequence[:target]}>
              {@panel.consequence.target}
            </small>
          </label>
          <%!-- Outside the label: inside it, every option would be part of the radio's name. --%>
          <div :if={@panel.page == :workspace and @panel.targets != []} class="q-rp-more">
            <select
              name="target"
              id={"#{@id}-target"}
              class="select select-sm q-rp-select"
              aria-label={gettext("Target")}
            >
              <option value="" selected={is_nil(@panel.choice)}>
                {gettext("Choose a target")}
              </option>
              <option
                :for={target <- @panel.targets}
                value={target.id}
                selected={@panel.choice == target.id}
              >
                {middle(target.label, 56)} · {ngettext(
                  "%{number} run",
                  "%{number} runs",
                  target.runs,
                  number: Format.number(target.runs)
                )}
              </option>
            </select>
          </div>
          <label class="q-rp-opt">
            <input
              type="radio"
              name="for"
              value="workspace"
              checked={@panel.level == :workspace}
              data-autofocus={@first == :workspace}
            />
            <span><b>{gettext("The whole workspace")}</b></span>
            <small>
              {gettext("Every target of %{workspace}.", workspace: @panel.workspace)} {if @deny,
                do: @panel.consequence[:workspace]}
            </small>
            <small :if={@panel[:own_rule]} id={"#{@id}-own-rule"}>
              {if @panel.page == :run,
                do: gettext("A rule on this target still decides here."),
                else: gettext("A target rule for this host still decides there.")}
            </small>
          </label>
        </fieldset>

        <p class="q-rp-next">
          <.icon name="hero-arrow-path-micro" class="size-3.5" />
          <span id={"#{@id}-next"}>
            {gettext("Takes effect in running sessions within a heartbeat, about %{seconds} s.",
              seconds: Format.number(@panel.interval)
            )} {next_sentence(@panel)}
          </span>
        </p>
        <div class="q-rp-act">
          <.button
            id={"#{@id}-submit"}
            type="submit"
            variant={if @deny, do: "danger", else: "primary"}
            disabled={!@ready}
          >
            {submit_label(@deny, @panel)}
          </.button>
          <.button id={"#{@id}-cancel"} type="button" phx-click="rule_cancel">
            {gettext("Cancel")}
          </.button>
        </div>
      </form>
    </.rule_frame>
    """
  end

  # The panel's own element: a group named by its title, in the page's flow. Escape
  # cancels it wherever the focus is, as an inline confirmation does. The focus goes back
  # to the control that opened it (`anchor`), or where that is gone, to the row's rule
  # link, its after line's Show the rule or its copy icon (`data-back`). One panel keeps its id from row to row, so the hook tells a new one by its anchor and
  # its kind (`data-kind`: allow, deny, refusal or elsewhere).
  attr :id, :string, required: true
  attr :anchor, :string, required: true
  attr :kind, :string, required: true
  attr :rest, :global
  slot :inner_block, required: true

  defp rule_frame(assigns) do
    ~H"""
    <div
      id={@id}
      class="q-rp"
      role="group"
      aria-labelledby={"#{@id}-title"}
      phx-hook="RulePanel"
      data-anchor={@anchor}
      data-kind={@kind}
      data-back={back_of(@anchor)}
      phx-window-keydown="rule_cancel"
      phx-key="Escape"
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp back_of(anchor) do
    if row = row_of_anchor(anchor), do: "#{row}-rule #{row}-after-rule #{row}-copy"
  end

  # What the domain will do is said for the level chosen, and for no other.
  defp panel_what(%{level: level, what: what}) when is_map(what), do: what[level]
  defp panel_what(_panel), do: nil

  defp panel_ready?(%{level: :workspace}), do: true
  defp panel_ready?(%{level: :target, page: :run}), do: true
  defp panel_ready?(%{level: :target, choice: choice}) when is_binary(choice), do: true
  defp panel_ready?(_panel), do: false

  # Under observe an allow changes what the record says, not what the run does: the
  # connection is let through already. A deny holds in either mode, so its sentence is
  # the same under observe as under enforce.
  defp next_sentence(%{action: :allow, mode: "observe"}),
    do:
      gettext(
        "This run observes, so the connection is already let through: the rule records that it may be."
      )

  defp next_sentence(%{action: :deny}),
    do: gettext("Open connections to the host are closed at the reload.")

  defp next_sentence(%{page: :run, alive: true, fetched: true}),
    do: gettext("This run is alive: its next attempt can succeed.")

  defp next_sentence(%{page: :run, alive: true}),
    do: gettext("This run uses its machine's policy and does not take this one.")

  defp next_sentence(_panel), do: nil

  # The panel's title, with the host's element where `hole/0` stands.
  defp panel_title(true = _deny, true = _path), do: gettext("Deny on %{host}", host: hole())
  defp panel_title(true, _path), do: gettext("Deny %{host}", host: hole())
  defp panel_title(_deny, true), do: gettext("Allow on %{host}", host: hole())
  defp panel_title(_deny, _path), do: gettext("Allow %{host}", host: hole())

  defp submit_label(true = _deny, %{level: :workspace}), do: gettext("Deny for the workspace")
  defp submit_label(true, %{level: :target, page: :run}), do: gettext("Deny for this target")
  defp submit_label(true, %{level: :target}), do: gettext("Deny for the target")
  defp submit_label(true, _panel), do: gettext("Deny for …")
  defp submit_label(_deny, %{level: :workspace}), do: gettext("Allow for the workspace")
  defp submit_label(_deny, %{level: :target, page: :run}), do: gettext("Allow for this target")
  defp submit_label(_deny, %{level: :target}), do: gettext("Allow for the target")
  defp submit_label(_deny, _panel), do: gettext("Allow for …")

  @doc """
  A version named on a run's pages: the version link and, since versions count per holder
  (the baseline's apart from each target's), the words that say whose it is. `version` is
  `%{n, path, label}`; a missing label says nothing.
  """
  attr :version, :map, required: true
  attr :class, :any, default: nil
  attr :title, :string, default: nil

  def scoped_version(assigns) do
    ~H"""
    <span class={["q-sver", @class]}>
      <PolicyComponents.version_link
        version={@version.n}
        navigate={@version[:path]}
        title={@title || version_title(@version)}
      /><small :if={@version[:label]} class="q-sver-of" title={@version.label}><span aria-hidden="true"> · </span><span class="sr-only"> {gettext("of")} </span>{middle(
        @version.label,
        32
      )}</small>
    </span>
    """
  end

  defp version_title(%{n: n, label: label}) when is_binary(label),
    do: gettext("Version %{n} of %{holder}. Open the exact document.", n: n, holder: label)

  defp version_title(%{n: n}), do: gettext("Version %{n}. Open the exact document.", n: n)

  @doc "A version in a sentence: \"the workspace baseline's v3\", \"acme/shop's v1\"."
  def version_words(%{n: n, label: label}) when is_binary(label) do
    if baseline?(label),
      do: gettext("v%{n} of the workspace's policy", n: n),
      else: gettext("%{holder}'s v%{n}", holder: middle(label, 40), n: n)
  end

  def version_words(%{n: n}), do: gettext("v%{n}", n: n)
  def version_words(_version), do: gettext("another configuration")

  # The baseline's label is made elsewhere, in engine words or already in the domain's.
  defp baseline?(label),
    do:
      label in ["workspace baseline", "the workspace's policy", gettext("the workspace's policy")]

  ## The drift mark

  @doc """
  The mark of a run that is alive and last reported a run configuration other than the one
  in force for its target: an amber badge, a triangle and words, never a pulse. It is
  a comparison of two digests of the record; no timer decides it.
  """
  attr :id, :string, default: "run-drift"

  attr :reported, :any,
    default: nil,
    doc: "%{n, …} of the version the run last reported, when known"

  attr :in_force, :map, required: true, doc: "%{n, rendered_at, …} of the version in force"
  attr :last_at, :any, default: nil, doc: "the time of the run's last event, when known"
  attr :class, :any, default: nil

  def drift(assigns) do
    ~H"""
    <span
      id={@id}
      class={["q-drift tooltip tooltip-left q-tip-wide", @class]}
      tabindex="0"
      data-tip={drift_tip(@reported, @in_force, @last_at)}
    >
      <.icon name="hero-exclamation-triangle-micro" class="size-[11px]" />{gettext("Behind v%{n}",
        n: @in_force.n
      )}<span
        :if={@in_force[:label]}
        class="q-drift-of"
      > · {middle(@in_force.label, 24)}</span>
    </span>
    """
  end

  defp drift_tip(reported, in_force, last_at) do
    [
      if(match?(%DateTime{}, last_at),
        do:
          gettext("The run last reported %{version} at %{time}.",
            version: version_words(reported),
            time: Format.time(last_at, seconds: true)
          ),
        else: gettext("The run last reported %{version}.", version: version_words(reported))
      ),
      gettext("%{version} has been in force since %{time}.",
        version: String.capitalize(version_words(in_force)),
        time: Format.clock(in_force.rendered_at)
      ),
      gettext("A run reloads at its next heartbeat.")
    ]
    |> Enum.join(" ")
  end

  ## New items pill

  @doc """
  The pill that counts what arrived while the reader was away from the live end. A button,
  not a live region. Hidden at zero. `on_click` is an event name or a `JS` command; the
  scroll container's selector rides on `data-target` for the hook that scrolls.
  """
  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :noun, :string, default: "event", values: ~w(event run line)
  attr :target, :string, required: true
  attr :on_click, :any, default: nil
  attr :rest, :global

  def new_items(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class={["q-newpill", @count > 0 && "q-newpill-show"]}
      data-target={@target}
      data-count={@count}
      phx-click={@on_click}
      tabindex={if @count > 0, do: "0", else: "-1"}
      aria-hidden={to_string(@count == 0)}
      {@rest}
    >
      <.icon name="hero-arrow-down-micro" class="size-4" />
      <span>{new_words(@count, @noun)}</span>
    </button>
    """
  end

  defp new_words(count, "run"),
    do: ngettext("%{number} new run", "%{number} new runs", count, number: Format.number(count))

  defp new_words(count, "line"),
    do: ngettext("%{number} new line", "%{number} new lines", count, number: Format.number(count))

  defp new_words(count, _event),
    do:
      ngettext("%{number} new event", "%{number} new events", count, number: Format.number(count))
end

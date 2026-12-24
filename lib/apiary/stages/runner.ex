defmodule Apiary.Stages.Runner do
  # Runner is the stage runner's rules as pure functions: given a stage of a process
  # document (`Apiary.Processes`), where a work item is in it, an event and the facts the
  # caller read, it says the stage's next state, the new position and the actions to take.
  # It reads no database; `Apiary.Stages` reads the facts and applies the actions.
  #
  # ## The position
  #
  # A position is `%{entry: i, loop_entry: j, round: r, loop_rounds: m}`: `i` the index in
  # the stage's sequence, `j` the index in the body of the loop at `i` (nil when the entry
  # at `i` is a workflow), `r` the round, and `m` the round that each loop the sequence left
  # in this pass ended with, by the loop's index, 0 for a loop left by a member's accept.
  # Entering a loop starts its round 1; a workflow outside a loop keeps the round it found.
  # An `entry` equal to the sequence's length is the end of the sequence: the output
  # checks, then the gate. A position with no `loop_rounds` reads as one with none.
  #
  # ## The rules (the workflow model, § 4 to § 7, and its additions 1, 4 and 10)
  #
  #   * Entering a stage starts its sequence at once. A stage waits first while a required
  #     input is missing (`:waiting_inputs`), or while a workflow of its sequence is not
  #     declared by the workspace's harness (`:waiting_workflow`).
  #   * In a loop, `passed` from any workflow leaves the loop at once. `changes-requested`,
  #     or a run with no verdict, runs the next workflow of the ring; after the last one the
  #     ring goes back to the first, which starts the next round. At the round limit the
  #     stage escalates, `round_limit`, while it owns an open blocking finding
  #     (`facts.open_blocking`), with a point that says so (`Apiary.Stages.Points`): their
  #     number, and each with its severity and its text, followed by its fix where it has
  #     one (`facts.limit_findings`). With none open, the loop is left as `passed` leaves
  #     it, whatever the verdict and its points.
  #     A run of Explore whose take in has a proposal, or that pushed `passed`, which
  #     Explore counts as no verdict, leaves the loop as `passed` does
  #     (`facts.explore_passed`). A run of Explore with neither runs the next workflow of
  #     the ring.
  #   * A workflow entry in a loop may have a return key to its stage (`return`). Its run
  #     that ends `changes-requested` with at least one point whose action is `go_back`
  #     returns the work item to the stage, which it enters at its first entry
  #     (`{:return, stage_id}`), from any entry of the loop's body and in any round, as an
  #     entry outside a loop returns to its stage (below). The entry's returns count
  #     against the key's `limit` (`facts.returns`). At the limit the stage escalates,
  #     `return_limit`, with the count of returns, then the verdict's points, or, where
  #     the stage has open blocking findings, the verdict's `go_back` points and then a
  #     point for each of them, with its severity (`facts.open_findings`). Any other
  #     `changes-requested` of the entry goes on round the
  #     ring, and so does a `go_back` point of an entry with no key, which counts as a
  #     `run_again` point.
  #   * A workflow entry outside a loop with `first_attempt: true` ends the sequence when its
  #     run ends `passed`: each workflow after it is passed over (`{:skip, spec}` with the
  #     reason `first_attempt_passed`, those in a loop's body included), and the Exists
  #     checks and the gate follow. Another verdict acts as for any entry.
  #   * Outside a loop, the sequence goes on after a run with `passed` or
  #     `changes-requested`, except on an entry with a return key (`return`, choice 10):
  #     its `changes-requested` returns the work item to the key's stage, an earlier stage
  #     (`facts.earlier`) or the entry's stage, which it enters at its first entry
  #     (`{:return, stage_id}`).
  #     Its run returns whatever the actions of the verdict's points.
  #     The earlier returns of the same entry in this take in count (`facts.returns`);
  #     another entry with a return key counts its returns apart. At the key's `limit`,
  #     2 by default, the stage escalates,
  #     `return_limit`, with a point with the count of returns, then a point for each open
  #     blocking finding of the stage, else the verdict's points.
  #     A run with no verdict escalates, `run_stopped`, with a point
  #     that says so (on Qory's harness it pauses the stage, below), on a first run and on
  #     a rerun, unless its workflow sets
  #     `judges: false` in the stack its harness walk read, a stack file at the run's
  #     harness commit or a harness section without `extends` (`facts.judges`), and a
  #     later entry of the sequence runs: such a run goes on to the next entry, as
  #     `passed` does. At the sequence's last entry, and where no later entry runs, it
  #     stops the stage as before. A test work item's
  #     run with no verdict goes on (`facts.test`): the built-in `hello` writes no verdict
  #     (`Apiary.Harnesses.Builtin`). So does a run of Explore whose take in has a
  #     proposal, or that left open questions (`facts.explore_result`), and a run of
  #     Explore that pushed `passed` or `changes-requested`, which Explore counts as no
  #     verdict (`facts.explore_verdict`): the stage's checks then read its outputs.
  #   * `escalate` escalates, `escalate`, with the verdict's points; a run that stopped
  #     escalates, `run_stopped`, with a point of its cause, or, where it stopped after it
  #     pushed another verdict, which does not count, with the point of a run with no
  #     verdict (`Apiary.Stages`). A run that pushed `escalate` and stopped on a fault in
  #     Qory escalates `run_stopped` with its cause alone: its points wait for the next run.
  #   * An escalation that a fault in Qory raised pauses the stage, on Qory's harness
  #     (`Apiary.Stages.StopCause.paused_stage?/2`): a `check_failed`, a run with no
  #     verdict, and a `run_stopped` whose run stopped on the harness, ended with an error,
  #     stopped reporting or could not read its settings. The member sees a pause line and
  #     Run <stage> again in place of the points. `round_limit` and `return_limit` stay
  #     points, with any failed checks in them.
  #   * Questions wait for answers (`:waiting_answers`), in any round and at any count of
  #     runs; the answers run the same workflow again, as the loop's next round, unless
  #     they are feedback (below). Open questions come first, but for a run that stopped
  #     on a fault in Qory, which pauses: a run that asked them and escalated waits for
  #     answers, and its escalation is kept with its points (`{:questions, texts,
  #     points}`); the answers that resolve it run the workflow at the loop's round 1,
  #     with its full rounds, as Another round does.
  #   * At the end of the sequence the Exists checks run. When every required output
  #     passes, a stage that owns an open blocking finding escalates, `round_limit`, as a
  #     loop of one round does, with the point of 1 of 1 round and its open blocking
  #     findings, a gate `none` too. Else a person gate waits (`:at_gate`) and a gate
  #     `none` records its approval (`:approve`) and passes on (`:advance`).
  #     On a failure, a stage with a loop starts another round of its last loop, with the
  #     failed checks as the gaps of that round (`{:checks_failed, round, gaps}`), and the
  #     round counts: the restart is the round after the one that loop ended with in this
  #     pass of the sequence (`loop_rounds`), else after the position's round; at the limit
  #     it escalates, `round_limit`, with the point of that loop's rounds and one point for
  #     each failed check. A stage with workflows and no loop escalates, `check_failed`,
  #     with the points of the failed checks.
  #   * A stage passes only while it owns no open blocking finding (`facts.open_blocking`,
  #     `Apiary.Findings`). `Apiary.Artifacts` refuses a run's `passed` verdict where no
  #     later entry of the sequence would run (`goes_on_after_passed?/3`), and
  #     `Apiary.Stages` a member's approval, accept and move forward. A stage never waits
  #     at its gate with one open: its sequence's end escalates (above).
  #   * A stage with no workflow is worked by people (§ 4): with a required output
  #     missing, it waits at its gate, a gate `none` too, and escalates nothing.
  #   * Request changes runs the sequence again from its first loop, round 1, or from its
  #     start when it has no loop; with a note, it is feedback (below). At the gate of a
  #     stage with an entry that has a return key to an earlier stage, it returns the work
  #     item to that key's stage instead, at its first entry, with a note too, and counts
  #     no return.
  #   * An escalation accepted counts the loop as passed: the sequence goes on with its
  #     next workflow, or, after its last, to the gate; an escalation at the end of the
  #     sequence goes to the gate too. The runner runs no Exists checks there.
  #     `Apiary.Stages` returns an error for an accept that would take the stage to its
  #     gate while a required output is missing (`accept_to_gate?/3`); an accept that
  #     starts the next entry needs no output, as the checks run at the sequence's end.
  #     At a gate `none` the accept is the approval: `Apiary.Stages`
  #     records it with the member who accepted. Another round starts the loop again at
  #     its round 1, with its full rounds, as the member answered: the same workflow for a
  #     stopped run, the loop's first workflow for a stopped run in a loop that ran the
  #     stage's workflows as sessions of one run (`facts.shared_run`) and after any other
  #     escalation in a loop, the last loop for an escalation at the end, or the sequence
  #     from its start for a stage with no loop. Each reads the condition of the entry it
  #     starts again. Another round of a stage paused by a fault in Qory (`facts.paused`)
  #     runs the same workflow again, also at round 1 with full rounds; after a paused
  #     `check_failed` it runs the last loop, or the sequence, as for any escalation at the
  #     end.
  #   * In a stage with `shared_run: true`, some entries only run after another in one run:
  #     one with access `read` where another entry of the stage has a higher level, such as
  #     a review of what the run wrote (`Apiary.Processes.joins_run?/3`). Resume, answers,
  #     Request changes and Another round never start a run at such an entry: they start at
  #     the nearest earlier entry that can start one (`start_run/3`). An accept that would
  #     start such an entry is not offered, and `Apiary.Stages` returns an error for it
  #     (`accept_joins?/3`). The end of a run or of a session (`{:run, result}`) starts the
  #     next entry, whatever its access.
  #   * Feedback starts the stage again at its first entry, round 1, with no check of its
  #     inputs or workflows first, as Request changes does, in a stage with a workflow
  #     entry whose condition is `{feedback: new}` (`feedback_stage?/1`), while
  #     `facts.feedback` is true: Another round while feedback other than a plain answer is
  #     unhandled (`facts.feedback_noted`); answers that resolve an open escalation
  #     (`facts.escalation_answer`) or come with a comment or a reply that no run handled,
  #     a comment from outside among them (`facts.feedback_comment`); and Request changes
  #     with a note (`facts.feedback_note`).
  #     A plain answer, one given while no escalation was open, starts nothing again: it
  #     stays unhandled until a run of the stage handles it. Another round with no such
  #     feedback, and every such event in a stage without that condition, runs as the rules
  #     before this one, and answers as the rule of questions (`feedback_entry?/3`).
  #   * A queued run's access level is the lower of the entry's and the workflow's
  #     declaration (addition 10); its machine type is the entry's, else the document's.
  #     An entry has no time limit: the runs of a workflow take its limit in
  #     `Apiary.TimeLimits`, which `Apiary.Dispatches.RunSettings` reads at the claim.
  #   * A stage, a loop, a workflow entry, an input and an output take `when` and `unless`,
  #     each with one condition: `{input: T}`, met while `T` counts (the version of `T`
  #     that the stage reads has a file of more than 0 bytes, `facts.counted`), or
  #     `{input: T, changed: true}`, met while `T` has a version and the workflow entry has no
  #     run on the work item that ended `passed`, or that version was stored after the newest
  #     such run was queued (`facts.stored`, `facts.passed`, `changed?/3`); on any other item
  #     it is met while `T` has a version; or `{feedback: new}`, met on a workflow entry
  #     while a member's feedback, or a comment from outside, is unhandled
  #     (`facts.feedback`), and on any other item never; or
  #     `{track: ID}`, met while the work item is on the track `ID`
  #     (`facts.track`, `Apiary.Stages.track/1`). `when`
  #     holds the item back while its condition is not met, `unless` while it is met
  #     (`unmet/2` is the reason, or nil). A stage whose condition holds it back is passed
  #     over when it is entered, before it waits for anything, with no run
  #     (`{:skip_stage, spec}`, then `:advance`), unless a person moved the work item into
  #     it (`facts.forced`). An input whose condition holds it back is not waited for.
  #   * A workflow entry whose condition holds it back starts no run and is passed over
  #     (`{:skip, spec}`):
  #     outside a loop the sequence goes on with its next entry; in a loop the ring goes
  #     on, as after a run with no verdict. A loop whose every entry is passed over is
  #     passed over too: once, with no round counted, and Request changes, Run another
  #     round and a failed check never start it again. A loop that a failed check starts
  #     again counts that start as its next round (Run another round starts it at round 1),
  #     also after a later loop with `{input: T, changed: true}` ran again on a new
  #     version of `T`, so two such loops reach the round limit of the loop that starts
  #     again. A stage does not wait for an undeclared workflow whose condition holds it
  #     back. An output whose condition holds it back is not required (`required?/2`, by
  #     `unmet/2` as for any item), so the stage goes on to its gate. A loop with a
  #     condition that holds it back is passed over whole, each of its entries with that
  #     reason.
  @moduledoc false

  alias Apiary.Artifacts.Type
  alias Apiary.Processes
  alias Apiary.Stages.Points

  @default_rounds 2
  @default_returns 2

  @typedoc "Where a work item is in its stage's sequence."
  @type position :: %{
          :entry => non_neg_integer,
          :loop_entry => non_neg_integer | nil,
          :round => pos_integer,
          optional(:loop_rounds) => %{optional(non_neg_integer) => non_neg_integer}
        }

  @typedoc "A stage's state, as `work_item_processes.stage_state` keeps it."
  @type state ::
          :running
          | :waiting_inputs
          | :waiting_answers
          | :waiting_workflow
          | :escalated
          | :at_gate
          | :done

  @typedoc "Why a stage escalates."
  @type cause ::
          :round_limit
          | :escalate
          | :check_failed
          | :run_stopped
          | :return_limit

  @typedoc "A point of an escalation (`Apiary.Stages.Points`)."
  @type point :: %{required(String.t()) => String.t()}

  @typedoc """
  What a run gave: its newest verdict with its points (nil verdict for none), its
  questions, with the points of an `escalate` verdict where it has one, or the point of
  why it stopped.
  """
  @type run_result ::
          {:verdict, :passed | :changes_requested | :escalate | nil, [point] | nil}
          | {:questions, String.t(), [point] | nil}
          | {:stopped, [point]}

  @typedoc "What happened to the stage."
  @type event ::
          :enter
          | :resume
          | {:run, run_result}
          | :answered
          | :request_changes
          | {:accept, cause}
          | {:another_round, cause}

  @typedoc """
  What the caller read: the stage's required input types with no version
  (`missing_inputs`), the stage's workflow names the harness does not declare
  (`undeclared`), the required output types whose Exists check fails (`failed_checks`),
  the document's machine type (`machine`), the harness's declarations by workflow name
  (`declarations`), whether the work item is a test work item (`test`) and, at a run's
  end, whether the run is a run of Explore whose take in has a proposal, or that left open
  questions (`explore_result`), whether it is a run of Explore that pushed `passed` or
  `changes-requested` (`explore_verdict`), whether it is a run of Explore whose take in has
  a proposal, or that pushed `passed` (`explore_passed`), and whether the workflow of the
  run or session
  that ended judges (`judges`, true where absent): false where the stack its harness walk
  read, a stack file at the run's harness commit or a harness section without `extends`,
  sets `judges: false` for it; the stages before this one in the document, by id with
  their names (`earlier`), the count of the earlier returns of the
  workflow entry at the position, in the work item's take in (`returns`), the numbers of
  the open blocking findings the stage owns (`open_blocking`), each of them as
  `%{severity:, text:}` (`open_findings`) and the same with the text followed by the
  finding's fix where it has one, for a round limit (`limit_findings`), whether
  the stage's newest run ran its workflows as sessions of one run (`shared_run`), for a
  stage with `shared_run: true` the access levels its harness declares, by workflow name
  (`levels`, `Apiary.Processes.declared_access/1`), whether
  Another round resolves an escalation that a fault in Qory raised
  (`paused`, `Apiary.Stages.StopCause.paused_stage?/2`), and the input types
  of the stage's conditions that count, each whose version the stage reads has a file of
  more than 0 bytes (`counted`); the id of the track the work item is on (`track`, nil for
  none); and, for an entry of a stage that a person moved the work item into, `forced`,
  true: the condition on the stage then does not pass it over. For a stage with
  `{feedback: new}` (`feedback_stage?/1`): `feedback`, true while a member's note that is
  feedback, or a comment from outside, is open, and no run handled it (a return or a Move
  back with no note is no feedback): no run of an entry with that condition or of a
  process with a `feedback` start, or of any entry for an answer given while no
  escalation was open, was queued after the note and ended with a verdict
  `passed` or `changes-requested`, and no member accepted an escalation of the stage
  after it (`Apiary.Stages`); `feedback_noted`, the same for
  feedback other than such a plain answer; `feedback_comment`, the same for a comment, one
  from outside too, or a reply alone; `escalation_answer`, true for answers that resolve
  an open escalation; and `feedback_note`, true for Request changes with a note. For the conditions
  `{input: T, changed: true}` of the stage's workflow entries (`changed?/3`): `stored`,
  the versions of each such `T` as `%{at:, by:}`, when each was stored and the entry key
  `{entry, loop_entry, workflow}` of the run that stored it, nil for a version that no
  run of the stage stored; and `passed`, the runs of those entries' workflows on the
  work item that ended `passed`, each session of a shared run as a run, as
  `%{entry:, loop_entry:, workflow:, queued_at:}`.
  """
  @type facts :: %{
          optional(:missing_inputs) => [String.t()],
          optional(:counted) => [String.t()],
          optional(:track) => String.t() | nil,
          optional(:stored) => %{String.t() => [stored_version]},
          optional(:passed) => [passed_run],
          optional(:feedback) => boolean,
          optional(:feedback_noted) => boolean,
          optional(:feedback_comment) => boolean,
          optional(:escalation_answer) => boolean,
          optional(:feedback_note) => boolean,
          optional(:forced) => boolean,
          optional(:undeclared) => [String.t()],
          optional(:failed_checks) => [String.t()],
          optional(:machine) => String.t() | nil,
          optional(:declarations) => %{String.t() => map | nil},
          optional(:test) => boolean,
          optional(:explore_result) => boolean,
          optional(:explore_verdict) => boolean,
          optional(:explore_passed) => boolean,
          optional(:judges) => boolean,
          optional(:earlier) => %{String.t() => String.t()},
          optional(:returns) => non_neg_integer,
          optional(:open_blocking) => [pos_integer],
          optional(:open_findings) => [Points.finding()],
          optional(:limit_findings) => [Points.finding()],
          optional(:shared_run) => boolean,
          optional(:levels) => %{String.t() => :read | :write_no_push | :write},
          optional(:paused) => boolean
        }

  @typedoc "A version of an input type, for `{input: T, changed: true}`."
  @type stored_version :: %{at: DateTime.t(), by: entry_key | nil}

  @typedoc "A run of the stage that ended `passed`, at the place it ran."
  @type passed_run :: %{
          entry: non_neg_integer,
          loop_entry: non_neg_integer | nil,
          workflow: String.t(),
          queued_at: DateTime.t()
        }

  @typedoc """
  Why an item is held back: the condition that holds it, `{input: T}` as `kind: :input` with
  the type, `{input: T, changed: true}` as `kind: :input` with the type and `changed` true,
  `{track: ID}` as `kind: :track` with the id, or `{feedback: new}` as `kind: :feedback`
  with the value `new`, and `negated` true where the condition is an `unless` that is met.
  """
  @type reason ::
          %{
            :kind => :input | :track | :feedback,
            :value => String.t(),
            :negated => boolean,
            optional(:changed) => true
          }

  @typedoc """
  A workflow entry passed over, at the position it would run at: its workflow and the condition
  that held it back, as `input` (a type) or `track` (an id), exactly one of them, with `negated`
  for an `unless`, and `changed` true for the condition `{input: T, changed: true}` (no key for
  any other); or, with neither, `reason` `feedback` for the condition `{feedback: new}`, with
  `negated`, or `reason` `first_attempt_passed` and `cause_entry`, the name of the first
  attempt's entry, else its workflow.
  """
  @type skip_spec :: %{
          :workflow => String.t(),
          :input => String.t() | nil,
          :track => String.t() | nil,
          :negated => boolean,
          optional(:changed) => true,
          optional(:reason) => String.t(),
          optional(:cause_entry) => String.t(),
          :entry => non_neg_integer,
          :loop_entry => non_neg_integer | nil,
          :round => pos_integer
        }

  @typedoc "A run to queue, at the position it runs at."
  @type run_spec :: %{
          workflow: String.t(),
          machine_type: String.t(),
          access: :read | :write_no_push | :write | nil,
          entry: non_neg_integer,
          loop_entry: non_neg_integer | nil,
          round: pos_integer
        }

  @typedoc "A stage passed over whole: the condition that held it back."
  @type stage_skip_spec :: %{
          :input => String.t() | nil,
          :track => String.t() | nil,
          :negated => boolean
        }

  @typedoc "An action for `Apiary.Stages` to apply."
  @type action ::
          {:queue, run_spec}
          | {:skip, skip_spec}
          | {:skip_stage, stage_skip_spec}
          | {:escalate, cause, [point]}
          | {:checks_failed, pos_integer, String.t()}
          | {:return, String.t()}
          | :approve
          | :advance

  @typedoc "The stage's next state, its position and the actions to apply."
  @type outcome :: %{state: state, position: position, actions: [action]}

  # step/4 is the outcome of `event` for `stage`, a stage of a process document, at
  # `position` (nil before the stage is entered), with `facts`.
  @doc false
  @spec step(map, position | nil, event, facts) :: outcome
  def step(stage, position, event, facts \\ %{})

  def step(stage, _position, :enter, facts) do
    case if(Map.get(facts, :forced, false), do: nil, else: unmet(stage, facts)) do
      nil -> enter(stage, facts)
      reason -> skip_stage(stage, reason, facts)
    end
  end

  # A stage waiting for inputs or for a workflow tries again from where it waits. Its own
  # condition was met, or a person moved the work item in, when it was entered.
  def step(stage, position, :resume, facts) do
    cond do
      missing_inputs(facts) != [] -> enter(stage, facts)
      position == nil -> enter(stage, facts)
      true -> start_checked(stage, position, facts)
    end
  end

  def step(stage, position, {:run, result}, facts), do: run_ended(stage, position, result, facts)

  def step(stage, position, :answered, facts) do
    cond do
      feedback_entry?(stage, :answered, facts) ->
        restart(stage, facts)

      in_loop?(position) ->
        start_run(stage, %{position | round: answered_round(position, facts)}, facts)

      true ->
        start_run(stage, position, facts)
    end
  end

  def step(stage, position, :request_changes, facts) do
    cond do
      stage_id = gate_return(stage, facts) -> leave(position, stage_id)
      feedback_entry?(stage, :request_changes, facts) -> restart(stage, facts)
      index = List.first(loops(stage, facts)) -> start_run(stage, first_round(index), facts)
      true -> restart(stage, facts)
    end
  end

  def step(stage, position, {:accept, _cause}, facts) do
    case accepted(stage, position, facts) do
      {:gate, at} -> gate(stage, at, facts)
      {:start, next} -> start(stage, next, facts)
    end
  end

  def step(stage, position, {:another_round, cause} = event, facts) do
    cond do
      feedback_entry?(stage, event, facts) ->
        restart(stage, facts)

      at_end?(stage, position) ->
        case List.last(loops(stage, facts)) do
          nil ->
            start_run(stage, at(stage, 0, position.round, facts), facts)

          index ->
            start_run(stage, restarted(position, index, 1), facts)
        end

      in_loop?(position) and cause == :run_stopped and Map.get(facts, :paused, false) ->
        start_run(stage, paused_round(position, facts), facts)

      in_loop?(position) and cause == :run_stopped and not Map.get(facts, :shared_run, false) ->
        start_run(stage, %{position | round: 1}, facts)

      in_loop?(position) ->
        start_run(stage, %{position | loop_entry: 0, round: 1}, facts)

      true ->
        start_run(stage, position, facts)
    end
  end

  # Answers that resolve an escalation start the loop at round 1; others run its next round.
  defp answered_round(position, facts),
    do: if(Map.get(facts, :escalation_answer, false), do: 1, else: position.round + 1)

  # Another round of a paused stage (`facts.paused`) runs the round again as the loop's
  # round 1, with its full rounds: the same workflow, or the loop's first for a shared run.
  defp paused_round(position, facts) do
    if Map.get(facts, :shared_run, false),
      do: %{position | loop_entry: 0, round: 1},
      else: %{position | round: 1}
  end

  # feedback_entry?/3 is whether `event` starts `stage` again at its first entry, round 1:
  # Another round while feedback other than a plain answer is unhandled
  # (`facts.feedback_noted`); answers that resolve an open escalation
  # (`facts.escalation_answer`) or come with a comment or a reply that no run handled
  # (`facts.feedback_comment`), a comment from outside among them; or Request changes with
  # a note (`facts.feedback_note`); in a stage with a workflow entry whose condition is
  # `{feedback: new}`, while feedback is unhandled (`facts.feedback`).
  @doc false
  @spec feedback_entry?(map, event, map) :: boolean
  def feedback_entry?(stage, event, facts) do
    feedback_event?(event, facts) and Map.get(facts, :feedback, false) == true and
      feedback_stage?(stage)
  end

  defp feedback_event?({:another_round, _cause}, facts),
    do: Map.get(facts, :feedback_noted, false) == true

  defp feedback_event?(:answered, facts),
    do:
      Map.get(facts, :escalation_answer, false) == true or
        Map.get(facts, :feedback_comment, false) == true

  defp feedback_event?(:request_changes, facts),
    do: Map.get(facts, :feedback_note, false) == true

  defp feedback_event?(_event, _facts), do: false

  # feedback_stage?/1 is whether a workflow entry of `stage`, one in a loop's body included,
  # has the condition `{feedback: new}` in its `when` or `unless`: only such a stage reads
  # `facts.feedback`.
  @doc false
  @spec feedback_stage?(map) :: boolean
  def feedback_stage?(stage), do: feedback_keys(stage) != []

  # feedback_keys/1 is the entry key `{entry, loop_entry, workflow}` of each workflow entry
  # of `stage` with the condition `{feedback: new}` in its `when` or `unless`, `loop_entry`
  # nil outside a loop: a run at one of them handles the feedback it read
  # (`Apiary.Stages`).
  @doc false
  @spec feedback_keys(map) :: [{non_neg_integer, non_neg_integer | nil, String.t()}]
  def feedback_keys(stage) do
    stage
    |> sequence()
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"loop" => %{"body" => body}}, i} ->
        for {entry, j} <- Enum.with_index(body), feedback?(entry), do: {i, j, entry["workflow"]}

      {entry, i} ->
        if feedback?(entry), do: [{i, nil, entry["workflow"]}], else: []
    end)
  end

  defp feedback?(%{"workflow" => workflow} = entry) when is_binary(workflow),
    do: Enum.any?(["when", "unless"], &match?(%{"feedback" => "new"}, entry[&1]))

  defp feedback?(_entry), do: false

  # first/2 is `stage` started at its first entry whose condition is met, round 1, as
  # feedback starts it: the claim picks the entry of a run that waits at the stage's start
  # again by it (`Apiary.Stages.pick_first/1`).
  @doc false
  @spec first(map, facts) :: outcome
  def first(stage, facts), do: restart(stage, facts)

  ## Entering and starting

  defp enter(stage, facts) do
    position = at(stage, 0, 1, facts)
    start_checked(stage, position, facts)
  end

  # The sequence again from its start, round 1, with no check of the inputs and workflows
  # first: Request changes and feedback.
  defp restart(stage, facts), do: start_run(stage, at(stage, 0, 1, facts), facts)

  defp first_round(index), do: %{entry: index, loop_entry: 0, round: 1, loop_rounds: %{}}

  # The loop at `index` started again at `round`, with the rounds of the loops `position`
  # left.
  defp restarted(position, index, round),
    do: %{entry: index, loop_entry: 0, round: round, loop_rounds: loop_rounds(position)}

  defp loop_rounds(position), do: Map.get(position, :loop_rounds, %{})

  # The round the loop at `index` ended with in this pass of the sequence, else the round
  # of `position`: a restart of that loop counts from it.
  defp loop_round(position, index), do: Map.get(loop_rounds(position), index, position.round)

  # A stage whose condition holds it back is passed over whole: no run, no wait, no gate.
  # The work item goes on to the next stage, or the work item ends after the last.
  defp skip_stage(stage, reason, facts) do
    spec = Map.take(reason_spec(reason), [:input, :track, :negated])

    %{
      state: :done,
      position: at(stage, 0, 1, facts),
      actions: [{:skip_stage, spec}, :advance]
    }
  end

  # Starts at `position` once every required input exists and every workflow of the
  # stage whose condition is met is declared.
  defp start_checked(stage, position, facts) do
    cond do
      missing_inputs(facts) != [] ->
        %{state: :waiting_inputs, position: position, actions: []}

      Enum.any?(
        workflows_met(stage, facts),
        &(&1 in undeclared(facts))
      ) ->
        %{state: :waiting_workflow, position: position, actions: []}

      true ->
        start_run(stage, position, facts)
    end
  end

  # Starts at `position` in a new run (`start/3`). In a stage with `shared_run: true`,
  # where the entry that would start only runs after another in one run
  # (`Apiary.Processes.joins_run?/3`), the run starts at the nearest earlier entry that can
  # start one: in the loop at `position`, in the same round, then before it, an earlier
  # loop at its round 1. With no such entry, it starts at `position`.
  defp start_run(stage, position, facts) do
    outcome = start(stage, position, facts)

    if joins_run?(stage, outcome, facts) do
      stage
      |> earlier_positions(outcome.position, facts)
      |> Stream.map(&start(stage, &1, facts))
      |> Enum.find(outcome, &(not joins_run?(stage, &1, facts)))
    else
      outcome
    end
  end

  defp joins_run?(stage, %{state: :running, position: position}, facts),
    do: joins_entry?(stage, position, facts)

  defp joins_run?(_stage, _outcome, _facts), do: false

  defp joins_entry?(stage, position, facts),
    do: Processes.joins_run?(stage, entry_at(stage, position), Map.get(facts, :levels, %{}))

  # The positions before `position`, the nearest first.
  defp earlier_positions(stage, position, facts) do
    in_body =
      if in_loop?(position),
        do: for(j <- (position.loop_entry - 1)..0//-1, do: %{position | loop_entry: j}),
        else: []

    in_body ++
      for i <- (position.entry - 1)..0//-1,
          do: at(stage, i, position.round, facts, loop_rounds(position))
  end

  # Runs what is at `position`: a workflow, the workflow of a loop's body, or, past the
  # sequence's end, the checks. A workflow whose condition is not met is passed over.
  defp start(stage, position, facts) do
    case entry_at(stage, position) do
      nil ->
        finish(stage, %{position | entry: length(sequence(stage)), loop_entry: nil}, facts)

      entry ->
        if held_back(stage, position, facts),
          do: pass_over(stage, position, facts),
          else: queue(entry, position, facts)
    end
  end

  # The reason the entry at `position` is held back: its loop's condition, else its own;
  # nil for none.
  defp held_back(stage, position, facts) do
    loop_reason =
      if in_loop?(position),
        do: unmet(Enum.at(sequence(stage), position.entry), facts)

    entry = entry_at(stage, position)
    loop_reason || unmet(entry, facts, {position.entry, position.loop_entry, entry["workflow"]})
  end

  # Passes over the workflow at `position`, whose condition is not met: outside a loop the
  # sequence goes on with its next entry; in a loop the ring goes on, as after a run with
  # no verdict. A loop whose every workflow is passed over is passed over whole, so a
  # ring of skips never counts its rounds.
  defp pass_over(stage, position, facts) do
    cond do
      not in_loop?(position) ->
        skipped([skip(stage, position, facts)], start(stage, next(stage, position, facts), facts))

      passed_over?(stage, position.entry, facts) ->
        skips =
          for j <- 0..(length(body(stage, position.entry)) - 1),
              do: skip(stage, %{position | loop_entry: j}, facts)

        skipped(skips, start(stage, next(stage, position, facts), facts))

      true ->
        skipped([skip(stage, position, facts)], ring(stage, position, facts))
    end
  end

  defp skip(stage, position, facts) do
    entry = entry_at(stage, position)

    {:skip,
     Map.merge(reason_spec(held_back(stage, position, facts)), %{
       workflow: entry["workflow"],
       entry: position.entry,
       loop_entry: position.loop_entry,
       round: position.round
     })}
  end

  # A reason as the fields a record keeps: `input` or `track`, `negated`, and `changed` for
  # the condition `{input: T, changed: true}`.
  defp reason_spec(%{kind: :input, value: type, negated: negated, changed: true}),
    do: %{input: type, track: nil, negated: negated, changed: true}

  defp reason_spec(%{kind: :input, value: type, negated: negated}),
    do: %{input: type, track: nil, negated: negated}

  defp reason_spec(%{kind: :track, value: id, negated: negated}),
    do: %{input: nil, track: id, negated: negated}

  defp reason_spec(%{kind: :feedback, negated: negated}),
    do: %{input: nil, track: nil, negated: negated, reason: "feedback"}

  defp skipped(skips, outcome), do: %{outcome | actions: skips ++ outcome.actions}

  # unmet/2 is the reason `item` is held back with `facts`, `t:reason/0`; nil for an item that
  # nothing holds back. `item` is a stage, a loop entry, a workflow entry, an input or an
  # output. Its `when` holds it back while that condition is not met, its `unless` while that
  # condition is met. A condition of another form holds nothing back. `key` is the entry key
  # of a workflow entry, which `{input: T, changed: true}` reads the runs of; for any other
  # item it is nil, and that condition holds nothing back (a save refuses it,
  # `:condition_changed_entry_only`).
  @doc false
  @spec unmet(map, map, entry_key | nil) :: reason | nil
  def unmet(item, facts, key \\ nil) do
    held(item["when"], false, facts, key) || held(item["unless"], true, facts, key)
  end

  @typedoc """
  A workflow entry of a stage: its position in the sequence, its position in the loop's body
  (nil outside a loop) and its workflow. The runs of that workflow at that position are the
  entry's runs.
  """
  @type entry_key :: {non_neg_integer, non_neg_integer | nil, String.t()}

  # `negated` is false for `when`, which holds the item back when its condition is not met,
  # and true for `unless`, which holds it back when it is met.
  defp held(%{"input" => type, "changed" => true}, negated, facts, {_, _, _} = key)
       when is_binary(type),
       do: hold(changed?(type, key, facts), :input, type, negated, %{changed: true})

  defp held(%{"input" => _type, "changed" => true}, _negated, _facts, nil), do: nil

  defp held(%{"input" => type}, negated, facts, _key) when is_binary(type),
    do: hold(type in Map.get(facts, :counted, []), :input, type, negated)

  defp held(%{"track" => id}, negated, facts, _key) when is_binary(id),
    do: hold(Map.get(facts, :track) == id, :track, id, negated)

  defp held(%{"feedback" => "new"}, negated, facts, {_, _, _}),
    do: hold(Map.get(facts, :feedback, false) == true, :feedback, "new", negated)

  defp held(_condition, _negated, _facts, _key), do: nil

  defp hold(met?, kind, value, negated, extra \\ %{}),
    do: if(met? == negated, do: Map.merge(%{kind: kind, value: value, negated: negated}, extra))

  # changed?/3 is whether `{input: T, changed: true}` is met for the workflow entry `key`:
  # `T` has a version, and the entry has no run on the work item that ended `passed`
  # (`facts.passed`), or that version was stored after the newest such run was queued. A
  # version that a run of that entry stored is the entry's output and is left out. A version
  # counts whatever the size of its files.
  @doc false
  @spec changed?(String.t(), entry_key, map) :: boolean
  def changed?(type, {_entry, _loop_entry, _workflow} = key, facts) do
    stored =
      for %{at: at, by: by} <- Map.get(Map.get(facts, :stored, %{}), type, []),
          by == nil or by != key,
          do: at

    newest =
      for %{entry: entry, loop_entry: loop_entry, workflow: workflow, queued_at: queued_at} <-
            Map.get(facts, :passed, []),
          {entry, loop_entry, workflow} == key,
          reduce: nil do
        nil -> queued_at
        newest -> if DateTime.compare(queued_at, newest) == :gt, do: queued_at, else: newest
      end

    case Enum.max(stored, DateTime, fn -> nil end) do
      nil -> false
      at -> is_nil(newest) or DateTime.compare(at, newest) == :gt
    end
  end

  # input_required?/2 is whether the stage waits for `input`, an input of a stage: its
  # `required`, while nothing holds the input back with `facts` (`unmet/2`).
  @doc false
  @spec input_required?(map, map) :: boolean
  def input_required?(input, facts),
    do: input["required"] == true and is_nil(unmet(input, facts))

  # condition_inputs/1 is the input types that the conditions `{input: T}` of `stage` name,
  # on the stage, its inputs, its loops, its workflow entries, those in a loop included, and
  # its outputs, each once.
  @doc false
  @spec condition_inputs(map) :: [String.t()]
  def condition_inputs(stage) do
    items =
      [stage] ++
        (Map.get(stage, "inputs") || []) ++
        Enum.filter(sequence(stage), &Map.has_key?(&1, "loop")) ++
        entries(stage) ++ (Map.get(stage, "outputs") || [])

    for item <- items,
        key <- ["when", "unless"],
        %{"input" => type} = condition <- [item[key]],
        is_binary(type),
        condition["changed"] != true,
        uniq: true,
        do: type
  end

  # changed_inputs/1 is the input types of the conditions `{input: T, changed: true}` on the
  # workflow entries of `stage`, each once; changed_workflows/1 is the workflows of those
  # entries, each once. A stage with none has no use for the runs of its workflows.
  @doc false
  @spec changed_inputs(map) :: [String.t()]
  def changed_inputs(stage),
    do: Enum.uniq(for {_workflow, type} <- changed_conditions(stage), do: type)

  @doc false
  @spec changed_workflows(map) :: [String.t()]
  def changed_workflows(stage),
    do: Enum.uniq(for {workflow, _type} <- changed_conditions(stage), do: workflow)

  defp changed_conditions(stage) do
    for %{"workflow" => workflow} = entry <- entries(stage),
        key <- ["when", "unless"],
        %{"input" => type, "changed" => true} <- [entry[key]],
        is_binary(type),
        do: {workflow, type}
  end

  # required?/2 is whether `output`, an output of a stage, is required, with the facts of
  # `unmet/2` (the input types that count, `counted`, and the work item's `track`): its
  # `required`, while nothing holds the output back, as it does a stage, a loop, an entry
  # and an input.
  @doc false
  @spec required?(map, map) :: boolean
  def required?(output, facts),
    do: output["required"] == true and is_nil(unmet(output, facts))

  defp queue(%{"workflow" => workflow} = entry, position, facts) do
    if workflow in undeclared(facts) do
      %{state: :waiting_workflow, position: position, actions: []}
    else
      declaration = Map.get(Map.get(facts, :declarations, %{}), workflow)
      %{access: access} = lowered(entry, declaration)

      spec = %{
        workflow: workflow,
        machine_type: entry["machine"] || Map.get(facts, :machine) || "default",
        access: access,
        entry: position.entry,
        loop_entry: position.loop_entry,
        round: position.round
      }

      %{state: :running, position: position, actions: [{:queue, spec}]}
    end
  end

  # limits/4 is the access level of a run of the entry at `position` of `stage`, given the
  # harness's declaration of its workflow (nil for none): the lower of the entry's and the
  # declaration's (addition 10). nil where the position has no workflow entry.
  #
  # `workflow` is the workflow of a stage's run (`Apiary.Stages.run_workflow/1`), nil for
  # any other run. Where the stage has another workflow at the run's position, or no
  # entry, the level of that entry does not apply to the run, so its access level is
  # `:read`.
  @doc false
  @spec limits(map, position, map | nil, String.t() | nil) ::
          %{access: :read | :write_no_push | :write | nil} | nil
  def limits(stage, position, declaration, workflow \\ nil) do
    case entry_at(stage, position) do
      %{"workflow" => name} = entry when workflow in [nil, name] -> lowered(entry, declaration)
      %{"workflow" => _other} = entry -> %{lowered(entry, declaration) | access: :read}
      _none when is_nil(workflow) -> nil
      _none -> %{access: :read}
    end
  end

  defp lowered(entry, declaration),
    do: %{access: lower_access(entry["access"], declared(declaration, :access))}

  ## A run's end

  # `passed` from a first attempt (an entry outside a loop with `first_attempt: true`) ends
  # the sequence: the rest of it is passed over, and the checks and the gate follow. In a
  # loop `passed` already leaves the loop.
  defp run_ended(stage, position, {:verdict, :passed, _points}, facts) do
    if first_attempt?(stage, position) do
      end_position = %{position | entry: length(sequence(stage)), loop_entry: nil}
      outcome = finish(stage, end_position, facts, false)
      skipped(first_attempt_skips(stage, position), outcome)
    else
      start(stage, next(stage, position, facts), facts)
    end
  end

  defp run_ended(_stage, position, {:verdict, :escalate, points}, _facts),
    do: escalate(:escalate, points || [], position)

  defp run_ended(stage, position, {:verdict, verdict, points}, facts) do
    key = return_key(stage, position, facts)

    asked = if verdict == :changes_requested, do: go_back(points), else: []

    cond do
      # Explore's `passed` reads as no verdict, and so does its proposal: either leaves the
      # loop, as `passed` from any other workflow does.
      in_loop?(position) and is_nil(verdict) and Map.get(facts, :explore_passed, false) ->
        start(stage, next(stage, position, facts), facts)

      # In a loop only a request to go back returns: any other `changes-requested` is the
      # loop's next workflow or round.
      in_loop?(position) and key != nil and asked != [] ->
        return_or_escalate(stage, position, key, points, facts, asked)

      in_loop?(position) ->
        ring(stage, position, facts)

      verdict == :changes_requested and key != nil ->
        return_or_escalate(stage, position, key, points, facts)

      is_nil(verdict) and not no_verdict_goes_on?(stage, position, facts) ->
        escalate(:run_stopped, Points.no_verdict(), position)

      true ->
        start(stage, next(stage, position, facts), facts)
    end
  end

  defp run_ended(_stage, position, {:stopped, points}, _facts),
    do: escalate(:run_stopped, points, position)

  # Open questions first: the stage waits for answers, and the escalation is kept.
  defp run_ended(_stage, position, {:questions, _questions, [_ | _] = points}, _facts),
    do: %{state: :waiting_answers, position: position, actions: [{:escalate, :escalate, points}]}

  defp run_ended(_stage, position, {:questions, _questions, _none}, _facts),
    do: %{state: :waiting_answers, position: position, actions: []}

  # Whether a run with no verdict outside a loop goes on: a test work item's run, a run of
  # Explore whose take in has a proposal, or that left open questions, as Explore's result
  # is its proposal or its questions, a run of Explore that pushed `passed` or
  # `changes-requested`, and a run of a workflow that does not judge (`facts.judges`
  # false) where a later entry of the sequence runs (`later_entry_runs?/3`). At the
  # sequence's last entry, and where no later entry runs, such a run stops the stage, so
  # this run does not take the stage to its checks and gate.
  defp no_verdict_goes_on?(stage, position, facts) do
    Map.get(facts, :test, false) or Map.get(facts, :explore_result, false) or
      Map.get(facts, :explore_verdict, false) or
      (Map.get(facts, :judges, true) == false and later_entry_runs?(stage, position, facts))
  end

  # goes_on_after_passed?/3 is whether the sequence goes on to a later entry when the run at
  # `position` ends `passed`: a later entry runs with the condition facts `facts`
  # (`later_entry_runs?/3`), and the entry is no first attempt, whose `passed` ends the
  # sequence. A caller that gives no `undeclared` counts an entry that the stage would wait
  # for as one that runs.
  @doc false
  @spec goes_on_after_passed?(
          map,
          %{entry: non_neg_integer, loop_entry: non_neg_integer | nil},
          facts
        ) :: boolean
  def goes_on_after_passed?(stage, position, facts),
    do: not first_attempt?(stage, position) and later_entry_runs?(stage, position, facts)

  # Whether the entry that the sequence starts after `position` with `facts` runs: the first
  # later workflow that no `when` or `unless` holds back, or, in the first later loop that
  # its condition does not hold back, the first such workflow of its body, as `start/3`
  # starts it. At a position in a loop, the later entries of that loop do not count, as
  # `passed` leaves the loop. The entry runs only when the harness declares its workflow:
  # the stage waits for an undeclared workflow, and reads its condition again at the resume.
  defp later_entry_runs?(stage, position, facts) do
    stage
    |> sequence()
    |> Enum.with_index()
    |> Enum.drop(position.entry + 1)
    |> Enum.find_value(fn
      {%{"loop" => _loop} = loop, index} ->
        if is_nil(unmet(loop, facts)) do
          stage
          |> body(index)
          |> Enum.with_index()
          |> Enum.find_value(fn {entry, j} ->
            first_runs(entry, facts, {index, j, entry["workflow"]})
          end)
        end

      {entry, index} ->
        first_runs(entry, facts, {index, nil, entry["workflow"]})
    end) == :declared
  end

  # nil for an entry that a condition holds back, so the search goes on to the next one.
  defp first_runs(entry, facts, key) do
    if is_nil(unmet(entry, facts, key)),
      do: if(entry["workflow"] in undeclared(facts), do: :undeclared, else: :declared)
  end

  # The next workflow of the loop's ring, or the next round from its first. At the round
  # limit the stage escalates while it owns an open blocking finding, with those findings
  # in the point (`limit_findings/1`); with none, the loop is left as `passed` leaves it.
  defp ring(stage, position, facts) do
    body = body(stage, position.entry)
    rounds = rounds(stage, position.entry)

    cond do
      position.loop_entry + 1 < length(body) ->
        start(stage, %{position | loop_entry: position.loop_entry + 1}, facts)

      position.round < rounds ->
        start(stage, %{position | loop_entry: 0, round: position.round + 1}, facts)

      Map.get(facts, :open_blocking, []) != [] ->
        escalate(
          :round_limit,
          Points.round_limit(position.round, rounds, limit_findings(facts)),
          position
        )

      true ->
        start(stage, next(stage, position, facts), facts)
    end
  end

  # The points of a verdict whose action is `go_back`, as the run wrote them.
  defp go_back(points), do: for(%{"action" => "go_back"} = point <- points || [], do: point)

  # The open blocking findings of the stage as a stop lists them, each with its severity
  # and its text followed by its fix (`facts.limit_findings`).
  defp limit_findings(facts), do: Map.get(facts, :limit_findings, [])

  ## The return to a stage (choice 10)

  # A return while the stage's runs returned the work item fewer times than its limit;
  # else the escalation. `asked` is the `go_back` points of a run in a loop, none outside
  # one: where the stage's open blocking findings take the place of the verdict's points,
  # they come first, so a person reads why the run asked to go back.
  defp return_or_escalate(stage, position, key, points, facts, asked \\ []) do
    %{"stage" => stage_id} = key
    returns = Map.get(facts, :returns, 0)

    findings =
      case Map.get(facts, :open_findings, []) do
        [] -> points || []
        open -> asked ++ Points.findings(open)
      end

    cond do
      returns < returns_limit(key) ->
        leave(position, stage_id)

      true ->
        to =
          if stage_id == stage["id"],
            do: stage["name"],
            else: Map.fetch!(earlier(facts), stage_id)

        point = Points.return_limit(returns, returns_limit(key), to)
        escalate(:return_limit, point ++ findings, position)
    end
  end

  # The stage is left for the stage `stage_id`, an earlier stage or this one, which
  # `Apiary.Stages` enters at its first entry.
  defp leave(position, stage_id),
    do: %{state: :done, position: position, actions: [{:return, stage_id}]}

  # return_key/3 is the return key of the workflow entry at `position`: outside a loop,
  # where its stage is one of the earlier stages (`facts.earlier`) or `stage`; in a loop,
  # where its stage is `stage`; nil otherwise. `Apiary.Processes.validate/1` returns an
  # error for a key to a later stage, and for a key in a loop's body to another stage.
  @doc false
  @spec return_key(map, position | nil, facts) :: map | nil
  def return_key(stage, %{entry: _index, loop_entry: loop_entry} = position, _facts)
      when is_integer(loop_entry) do
    case entry_at(stage, position) do
      %{"workflow" => _name, "return" => %{"stage" => stage_id} = key} ->
        if stage_id == stage["id"], do: key

      _other ->
        nil
    end
  end

  def return_key(stage, %{entry: index, loop_entry: nil}, facts) do
    case Enum.at(sequence(stage), index) do
      %{"workflow" => _name, "return" => %{"stage" => stage_id} = key} ->
        if stage_id == stage["id"] or Map.has_key?(earlier(facts), stage_id), do: key

      _other ->
        nil
    end
  end

  def return_key(_stage, _position, _facts), do: nil

  # gate_return/2 is the stage that Request changes at the gate returns the work item to
  # (`step/4` with `:request_changes`): the stage of the first entry with a return key to
  # an earlier stage, nil for none. A key to the entry's stage is left out: Request changes
  # runs the stage again as for a stage with no key.
  @doc false
  @spec gate_return(map, facts) :: String.t() | nil
  def gate_return(stage, facts) do
    stage
    |> sequence()
    |> Enum.with_index()
    |> Enum.find_value(fn {_entry, index} ->
      case return_key(stage, %{entry: index, loop_entry: nil}, facts) do
        %{"stage" => stage_id} -> if Map.has_key?(earlier(facts), stage_id), do: stage_id
        nil -> nil
      end
    end)
  end

  # returns_limit/1 is the most returns of a return key, 2 by default (choice 22).
  @doc false
  @spec returns_limit(map) :: pos_integer
  def returns_limit(key), do: Map.get(key, "limit") || @default_returns

  defp earlier(facts), do: Map.get(facts, :earlier, %{})

  ## The end of the sequence

  # `restart?` is false after a passed first attempt: a failed check then escalates
  # `check_failed` at once, since a loop that starts again would run entries the first
  # attempt passed over.
  defp finish(stage, position, facts, restart? \\ true) do
    failed = Map.get(facts, :failed_checks, [])

    cond do
      failed == [] ->
        gate(stage, position, facts)

      # No run makes the outputs of a stage with no workflow, so it waits at its gate:
      # Approve needs them, and only a workflow's run can write them (`Apiary.Stages`).
      people?(stage) ->
        %{state: :at_gate, position: position, actions: []}

      true ->
        gaps = check_gaps(failed, stage["name"])

        case restart? && List.last(loops(stage, facts)) do
          falsy when falsy in [nil, false] ->
            escalate(:check_failed, Points.check_failed(failed, stage["name"]), position)

          index ->
            round = loop_round(position, index)
            rounds = rounds(stage, index)

            if round >= rounds do
              escalate(
                :round_limit,
                Points.round_limit(round, rounds, limit_findings(facts)) ++
                  Points.check_failed(failed, stage["name"]),
                %{position | round: round}
              )
            else
              round = round + 1
              outcome = start(stage, restarted(position, index, round), facts)
              %{outcome | actions: [{:checks_failed, round, gaps} | outcome.actions]}
            end
        end
    end
  end

  # A stage whose sequence ends with an open blocking finding escalates, `round_limit`, as
  # a loop of one round, a gate `none` too; it never waits at its gate with one open.
  # Else a person gate waits, and a gate `none` records its approval and passes on.
  defp gate(stage, position, facts) do
    cond do
      Map.get(facts, :open_blocking, []) != [] ->
        escalate(:round_limit, Points.round_limit(1, 1, limit_findings(facts)), position)

      get_in(stage, ["gate", "kind"]) == "none" ->
        %{state: :done, position: position, actions: [:approve, :advance]}

      true ->
        %{state: :at_gate, position: position, actions: []}
    end
  end

  defp escalate(cause, points, position),
    do: %{state: :escalated, position: position, actions: [{:escalate, cause, points}]}

  # check_gaps/2 is the gaps of failed Exists checks of the stage named `stage`, one line
  # per output type.
  @doc false
  @spec check_gaps([String.t()], String.t()) :: String.t()
  def check_gaps(types, stage),
    do: Enum.map_join(types, "\n", &"#{stage} wrote no #{Type.words(&1)}.")

  ## The document

  # The position that starts the entry at `index`: a loop at its round 1 and its first
  # workflow, a workflow or the end at `round`, each with `loop_rounds`. A loop passed over
  # with `facts` (`passed_over?/3`) keeps `round`, so the round of the loop before it
  # reaches the sequence's end, where a failed check counts it against that loop's limit.
  defp at(stage, index, round, facts, loop_rounds \\ %{}) do
    case Enum.at(sequence(stage), index) do
      %{"loop" => _loop} ->
        if passed_over?(stage, index, facts),
          do: %{entry: index, loop_entry: 0, round: round, loop_rounds: loop_rounds},
          else: %{entry: index, loop_entry: 0, round: 1, loop_rounds: loop_rounds}

      _workflow_or_end ->
        %{entry: index, loop_entry: nil, round: round, loop_rounds: loop_rounds}
    end
  end

  # The entry after `position`. A loop left records the round it ended with.
  defp next(stage, position, facts) do
    loop_rounds =
      if in_loop?(position),
        do: Map.put(loop_rounds(position), position.entry, position.round),
        else: loop_rounds(position)

    at(stage, position.entry + 1, position.round, facts, loop_rounds)
  end

  # A skip for each workflow after the first attempt at `position`, those in a loop's body
  # included, with the reason `first_attempt_passed` and the name of the first attempt's
  # entry, else its workflow, as `cause_entry`. No condition holds them back.
  defp first_attempt_skips(stage, position) do
    entry = entry_at(stage, position)
    cause = entry["name"] || entry["workflow"]

    for {item, i} <- Enum.with_index(sequence(stage)),
        i > position.entry,
        {workflow, j} <- later_workflows(item),
        do:
          {:skip,
           %{
             workflow: workflow,
             input: nil,
             track: nil,
             negated: false,
             reason: "first_attempt_passed",
             cause_entry: cause,
             entry: i,
             loop_entry: j,
             round: 1
           }}
  end

  defp later_workflows(%{"loop" => %{"body" => body}}),
    do: for({%{"workflow" => name}, j} <- Enum.with_index(body), do: {name, j})

  defp later_workflows(%{"workflow" => name}), do: [{name, nil}]

  defp first_attempt?(stage, position),
    do:
      not in_loop?(position) and
        Map.get(entry_at(stage, position) || %{}, "first_attempt") == true

  # entry_at/2 is the workflow entry of `stage` at `position` (its `entry` and
  # `loop_entry`), nil where the stage has none there.
  @doc false
  @spec entry_at(map, %{entry: non_neg_integer, loop_entry: non_neg_integer | nil}) ::
          map | nil
  def entry_at(stage, %{entry: index, loop_entry: loop_entry}) do
    case Enum.at(sequence(stage), index) do
      %{"loop" => %{"body" => body}} -> Enum.at(body, loop_entry || 0)
      %{"workflow" => _name} = entry -> entry
      _end -> nil
    end
  end

  defp sequence(stage), do: Map.get(stage, "sequence") || []

  defp body(stage, index), do: get_in(Enum.at(sequence(stage), index), ["loop", "body"]) || []

  # rounds/2 is the round limit of the loop at `index`, 2 by default.
  @doc false
  @spec rounds(map, non_neg_integer | nil) :: pos_integer | nil
  def rounds(stage, index) when is_integer(index) do
    case Enum.at(sequence(stage), index) do
      %{"loop" => loop} -> Map.get(loop, "rounds") || @default_rounds
      _other -> nil
    end
  end

  def rounds(_stage, nil), do: nil

  # first_loop/1 and last_loop/1 are the index of the stage's first and last loop, nil
  # for none.
  @doc false
  @spec first_loop(map) :: non_neg_integer | nil
  def first_loop(stage), do: Enum.find_index(sequence(stage), &match?(%{"loop" => _}, &1))

  @doc false
  @spec last_loop(map) :: non_neg_integer | nil
  def last_loop(stage) do
    case first_loop(Map.put(stage, "sequence", Enum.reverse(sequence(stage)))) do
      nil -> nil
      from_end -> length(sequence(stage)) - 1 - from_end
    end
  end

  # heaviest/3 is the weight of the most sessions that one shared run of the stage can
  # run, each session weighed by `weight`, a workflow's weight (the seconds of its
  # session), and at most `cap`. A failed output check starts another round of the last
  # loop that conditions do not pass over, so on some work items an earlier loop restarts,
  # and a later loop whose condition a session meets starts at round 1 and restarts in
  # turn. Each loop counts in turn as the loop that restarts: the entries before it once,
  # an earlier loop's body once per round, then, once per round of that loop, its body and
  # the heaviest count of the entries after it, taken as a stage of their own. The heaviest
  # count of each such suffix is worked out once, from the end of the sequence, and every
  # sum stops at `cap`, so the work grows with the square of the entries, not with the
  # rounds. A stage with no loop counts each entry once. Conditions are not read: an entry
  # they may hold back still counts. A restart counts as a round of the loop it restarts
  # (`loop_rounds`), so a loop runs at most its round limit of rounds, each followed by at
  # most one pass of the entries after it, and this count covers every run.
  @doc false
  @spec heaviest(map, (String.t() -> non_neg_integer), non_neg_integer) :: non_neg_integer
  def heaviest(stage, weight, cap) do
    entries = stage |> sequence() |> Enum.with_index()

    once =
      Map.new(entries, fn {entry, index} -> {index, once(stage, entry, index, weight, cap)} end)

    entries
    |> Enum.reverse()
    |> Enum.reduce(%{length(entries) => 0}, fn {_entry, index}, best ->
      Map.put(best, index, best_from(stage, entries, index, once, best, weight, cap))
    end)
    |> Map.fetch!(0)
  end

  # The heaviest count of the entries from `from` on, taken as a stage of their own: each
  # entry once, or a loop at or after `from` as the loop that restarts, the heaviest of
  # these, from `best`, the counts of the suffixes after `from`.
  defp best_from(stage, entries, from, once, best, weight, cap) do
    suffix = Enum.drop(entries, from)

    {plain, restarts} =
      Enum.reduce(suffix, {0, []}, fn
        {%{"loop" => _loop}, index}, {before, restarts} ->
          body = body_weight(stage, index, weight, cap)
          round = capped(body + Map.fetch!(best, index + 1), cap)
          restart = capped(before + capped(rounds(stage, index) * round, cap), cap)
          {capped(before + Map.fetch!(once, index), cap), [restart | restarts]}

        {_entry, index}, {before, restarts} ->
          {capped(before + Map.fetch!(once, index), cap), restarts}
      end)

    Enum.max([plain | restarts])
  end

  # The weight of an entry run once: a workflow's, or a loop's body once per round.
  defp once(stage, %{"loop" => _loop}, index, weight, cap),
    do: capped(rounds(stage, index) * body_weight(stage, index, weight, cap), cap)

  defp once(_stage, entry, _index, weight, cap),
    do: entry |> List.wrap() |> names_of() |> weigh(weight, cap)

  defp body_weight(stage, index, weight, cap),
    do: stage |> body(index) |> names_of() |> weigh(weight, cap)

  defp weigh(names, weight, cap),
    do: Enum.reduce(names, 0, &capped(&2 + weight.(&1), cap))

  defp capped(sum, cap), do: min(sum, cap)

  defp names_of(entries), do: for(%{"workflow" => name} <- entries, do: name)

  # loops/2 is the indexes of the stage's loops that are not passed over with `facts`
  # (`passed_over?/3`), in order.
  @doc false
  @spec loops(map, map) :: [non_neg_integer]
  def loops(stage, facts) do
    for {%{"loop" => _loop}, index} <- Enum.with_index(sequence(stage)),
        not passed_over?(stage, index, facts),
        do: index
  end

  # Whether the loop at `index` is passed over: its own condition holds it back, or the
  # condition of every entry of its body does.
  defp passed_over?(stage, index, facts) do
    body = body(stage, index)

    body != [] and
      (unmet(Enum.at(sequence(stage), index), facts) != nil or
         body
         |> Enum.with_index()
         |> Enum.all?(fn {entry, j} -> unmet(entry, facts, {index, j, entry["workflow"]}) end))
  end

  # workflows/1 is the stage's workflow names, in order, each once; workflows/3 those of
  # its entries that nothing holds back (`unmet/2`) with the input types that count,
  # `counted`, and the work item's track.
  @doc false
  @spec workflows(map) :: [String.t()]
  def workflows(stage), do: names(entries(stage))

  @doc false
  @spec workflows(map, [String.t()], String.t() | nil) :: [String.t()]
  def workflows(stage, counted, track \\ nil),
    do: workflows_met(stage, %{counted: counted, track: track})

  # workflows_met/2 is the workflows of the entries of `stage` that nothing holds back
  # with `facts`, each entry read with the runs of its workflow at its position (`unmet/3`).
  @doc false
  @spec workflows_met(map, map) :: [String.t()]
  def workflows_met(stage, facts) do
    sequence(stage)
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"loop" => %{"body" => body}} = loop, index} ->
        if unmet(loop, facts),
          do: [],
          else:
            body
            |> Enum.with_index()
            |> Enum.map(fn {entry, j} -> {entry, {index, j, entry["workflow"]}} end)

      {entry, index} ->
        [{entry, {index, nil, entry["workflow"]}}]
    end)
    |> Enum.filter(fn {entry, key} -> is_nil(unmet(entry, facts, key)) end)
    |> Enum.map(&elem(&1, 0))
    |> names()
  end

  defp entries(stage) do
    Enum.flat_map(sequence(stage), fn
      %{"loop" => %{"body" => body}} -> body
      entry -> [entry]
    end)
  end

  defp names(entries) do
    entries
    |> Enum.map(& &1["workflow"])
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  # people?/1 is whether the stage has no workflow, so people make its outputs (§ 4).
  @doc false
  @spec people?(map) :: boolean
  def people?(stage), do: workflows(stage) == []

  # Where an accept at `position` goes: the gate, at the sequence's end or where no entry
  # follows, else the start of the next entry. An accept in a loop leaves it with no round
  # counted, so a failed check starts it again at its round 1, with its full rounds.
  defp accepted(stage, position, facts) do
    next = stage |> next(position, facts) |> accepted_loop(position)

    cond do
      at_end?(stage, position) -> {:gate, position}
      entry_at(stage, next) == nil -> {:gate, %{next | loop_entry: nil}}
      true -> {:start, next}
    end
  end

  defp accepted_loop(next, %{loop_entry: loop_entry, entry: entry})
       when is_integer(loop_entry),
       do: Map.update(next, :loop_rounds, %{entry => 0}, &Map.put(&1, entry, 0))

  defp accepted_loop(next, _position), do: next

  # accept_to_gate?/3 is whether an accept at `position` takes the stage to its gate
  # (`step/4` with `{:accept, cause}`), rather than starting the next entry.
  @doc false
  @spec accept_to_gate?(map, position, facts) :: boolean
  def accept_to_gate?(stage, position, facts),
    do: match?({:gate, _at}, accepted(stage, position, facts))

  # accept_joins?/3 is whether the entry that an accept at `position` starts, or whose
  # workflow the stage then waits for, only runs after another in one run
  # (`Apiary.Processes.joins_run?/3`), so no new run can start at it.
  @doc false
  @spec accept_joins?(map, position, facts) :: boolean
  def accept_joins?(stage, position, facts) do
    with {:start, next} <- accepted(stage, position, facts),
         %{state: state, position: at} when state in [:running, :waiting_workflow] <-
           start(stage, next, facts) do
      joins_entry?(stage, at, facts)
    else
      _gate -> false
    end
  end

  # entry_name/2 is the name of the workflow entry at `position` of `stage`, from the
  # process, else its workflow; nil where `position` has no workflow entry.
  @doc false
  @spec entry_name(map, %{entry: non_neg_integer, loop_entry: non_neg_integer | nil}) ::
          String.t() | nil
  def entry_name(stage, position) do
    case entry_at(stage, position) do
      %{"workflow" => workflow} = entry -> entry["name"] || workflow
      _none -> nil
    end
  end

  # at_end?/2 is whether `position` is past the sequence's last entry.
  @doc false
  @spec at_end?(map, position) :: boolean
  def at_end?(stage, %{entry: entry}), do: entry >= length(sequence(stage))

  defp in_loop?(%{loop_entry: loop_entry}), do: is_integer(loop_entry)

  defp missing_inputs(facts), do: Map.get(facts, :missing_inputs, [])
  defp undeclared(facts), do: Map.get(facts, :undeclared, [])

  ## Limits (addition 10)

  defp declared(nil, _key), do: nil
  defp declared(declaration, key), do: Map.get(declaration, key)

  # The lower of two access levels, from lowest to highest read, write-no-push (a writable
  # checkout that has no push credential) and write: read when either is read, then
  # write-no-push when the entry's or the declared one is. An entry value other than `read`
  # or `write-no-push` counts as read. nil where neither sets a level.
  defp lower_access(entry, declared) do
    cond do
      read?(declared) -> :read
      entry == "write-no-push" -> :write_no_push
      not is_nil(entry) -> :read
      declared in [:write_no_push, "write-no-push"] -> :write_no_push
      declared in [:write, "write"] -> :write
      true -> nil
    end
  end

  defp read?(level), do: level in [:read, "read"]
end

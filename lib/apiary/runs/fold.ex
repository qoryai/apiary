defmodule Apiary.Runs.Fold do
  @moduledoc """
  The pure part of the projection: events in, the run's fields and the rows beside it out.

  `Apiary.Runs.Projector` reads a run's unprojected events in `sequence` order, hands them
  to `fold/3` with the run as it is and writes what comes back. Nothing here touches the
  database, so the rules are testable on plain maps.

  Events are stored as received, so `data` is not trusted to follow its schema: a field of
  the wrong type is read as absent, and an event never makes the fold raise.

  The fold is total. Every integer is read within the range of its column and of its
  meaning (a port, an interval of 1 to 3600 seconds) and every string is cut to a sane
  length; a value outside is read as absent, so nothing the fold returns can fail to be
  written.

  The fold tolerates any order of arrival. What decides between two events is always the
  sequence, never a clock and never the order in which they were folded, but for one
  revive (Times, below): `latest` carries,
  per rank, the highest sequence already projected. A rank is a type where one event wins
  (`ranks/0`); `run.started` and `ping` also share the rank of the `forager_version`, which
  the later of the two decides. What a run's sessions decide has no rank, because one late
  start can change what every other start and resize counts for: a pass with a session's
  start or a resize reads those of the run already projected and works it out again
  (`Sessions`, next).

  Sessions: a run is opened once, `run.started` (`opened_by` `run`, which `Apiary.Runs.Batch`
  requires), and each session that joins it has a `session.started` and a
  `session.exited`. What the run runs, `runtime`, `runtime_version`, `command`, `args`,
  `dir`, `interactive` and `image`, is one session's, whole, chosen by sequence alone: the
  `session.started` with the highest sequence of those without `bare`, else, in a run
  whose sessions are all bare, the one with the lowest sequence. A session is bare when
  its start has `bare` set to `true`, Forager's mark of a session with no runtime, and any
  other value is no mark. So a short helper session never replaces the agent, whichever
  of the two has the higher sequence or arrives first. `terminal_cols` and `terminal_rows`
  are the later by sequence of the `terminal` of that one session's start, which on pipes
  leaves both null, and the last resize that counts. A resize counts unless its `session`
  is a bare session other than the one chosen, so a helper's resize leaves the agent's
  size; a resize with no `session` counts, and one that is not a size changes nothing.
  How a session ended is not folded, as how the run ended is its `run.exited`, but for
  a pause: `paused_session` is the number of the session whose `session.exited` paused
  at the model keys' limit, its state and reason read by the rule of the run's exit
  (`exit_state/2`). Forager pauses only the last session of a run, so of two such exits
  the higher number stays, in any order of arrival. An exit with another state, or with
  no session number, changes nothing. What a
  session used, measured over everything behind its wall, is: `peak_memory_bytes`, the
  highest peak memory that a `session.exited` reported, and `cpu_time_ms`, the sum of
  the CPU time the `session.exited` events reported, each an integer from 0 to the
  largest `bigint`, or absent. A value outside that range, or of another type, is
  absent; a sum that would pass the largest `bigint` stays at it. Each is null while no
  session reported it, and neither depends on the order in which the events arrive.

  A run's cost, `cost_usd`, is the sum, over the run's sessions, of each session's cost,
  and a session's cost is the `cost_usd` of its last `dev.qory.runtime.result` that has
  one, since each line's cost is the launch's total so far (`Apiary.Runs.Sessions`).
  It is read from all the run's results, the pass's and the ones
  already projected (`projected`, below), and a pass with no result leaves it as it is.

  The steps of the run's host work and joins (`Apiary.Runs.Step`) are folded by `step`,
  their number, an integer from 1: `steps` has one delta per number, the start's `name`,
  `kind`, sequence and time from its `run.step_started`, the time its `started_at` when
  that is an RFC 3339 time from 1970 to 9999, else the event's, and the exit's `state`,
  `exit_code`, `duration_ms` and sequence from its `run.step_exited`. Of two starts, or
  two exits, with one number, which the contract forbids, the lower sequence decides, in
  this pass and against what is stored (`Apiary.Runs.Projector`). A `kind` outside
  `Apiary.Runs.Step.kinds/0` is absent. An exit's `state` other than `succeeded`, `failed`
  and `cancelled`, or none, is `failed`, the rule of a run's exit without a state
  (`exit_state/2`), and so is `cancelled` with the reason `out_of_disk`. A step
  event whose `step` is not such an integer is folded into nothing. A log chunk keeps its
  event's `step`, read the same way.

  A write the run sent to a place in another system (`Apiary.Runs.TargetWrite`) is folded
  from each `run.target_write` into `target_writes`, one entry per event in sequence
  order: its sequence, time, `system`, `path`, `state` and `request_id`. `system` and
  `path` must each be a label that can name a target (`Apiary.Runs.Target.label/1`) and
  `state` one of `started`, `changed`, `refused` and `cut`, or the event is folded into
  nothing. A `request_id` that is not 32 lower-case hexadecimal digits is absent.

  An egress event is folded into the connection of its destination (host, port and path)
  and its channel: `channel` `stack` for the stack proxy, which fetches the run's harness
  definition, and `session` for any other value or none, the run's proxy. One destination
  reached on both channels is two connections.

  An egress event names a `tool` when the proxy decided the request by its path for a host
  the tool serves. It is folded into the destination's connection like any other, and the
  connection's `last_tool` and `last_status` say the tool whose host the last attempt was
  for and what answered it. The attempt is a tool invocation only when it was also
  allowed (`Apiary.Runs.tool_invocation?/2`); one a path rule refused keeps its tool, and
  never reached it.

  What a run is about is `about` of its `run.started`, read member by member
  (`Apiary.Runs.About.read/1`). No string of it, key or value, may hold a control
  character (U+0000 to U+001F, U+007F to U+009F, U+2028, U+2029). `kind` (1 to 64 bytes), `title` (1 to 256) and `details` are each kept
  whole or dropped whole. `details` is an object of at most 8192 bytes as the event carries
  it (compact, with `<`, `>` and `&` written as `\\u003c`, `\\u003e` and `\\u0026`), nested
  at most 4 levels deep, each key at any level 1 to 64 bytes; a key or a string that
  breaks a rule anywhere in it drops it whole. A member name given twice in `details`
  cannot be seen once the event is decoded, which keeps the last; Forager refuses it
  before it sends. A subject is kept when its `type` matches `^[a-z0-9]+([ _.-][a-z0-9]+)*$`
  in at most 64 bytes and its `ref` is 1 to 256 bytes; its `title` (1 to 256 bytes) and
  `url` (at most 2048 bytes, absolute `http` or `https` with a host and no user name or
  password) are dropped from it alone when they break their rules. Of the subjects kept,
  the first of each type and ref stays, at most 16 in the order given. An `about` that is
  not an object says nothing.

  How the run ended is its exit's `state` and `reason` (`exit_state/2`). The state is `succeeded`, `failed` or `cancelled`, and
  any other value is absent; the reason is a code, a lower-case letter then up to 63
  lower-case letters, digits and `_`, and anything else is absent. An exit that maps to
  lost sets `lost_at` to the exit's time. A run that did not start, `dev.qory.run.refused`,
  is failed, its `reason` the refusal's code, and has no exit time; an exit decides over
  it. Either is final: no start or heartbeat folded after it changes the state. The state
  and reason the exit means are kept as `exit_state` and `exit_reason` too, and the
  refusal's time as `refused_at`, nil once an exit decides over it, in either order. An
  exit with the reason `outputs_invalid` may name the outputs that failed qory's check:
  `exit_outputs`, 1 to 32 names, each a lower-case letter then lower-case letters and
  digits in groups joined by single hyphens, up to 64 characters, kept whole or not at
  all. An exit may name the side of the harness module that wrote the run's fault:
  `exit_fault_from`, its `fault`'s `from`, `qory` or `workspace`, kept only from a `fault`
  whose `module` is a string of 1 to 64 code points; nil for any other value. The fold
  reads an exit's `state`, `exit_code`, `signal`, `reason`, `duration_ms`, `outputs` and
  `fault`, and ignores its other members. An exit whose `must_understand` lists any
  other member, or breaks the contract's bounds, is read for none of them: the run ended
  `failed` at the exit's time, with the reason `batch_refused`, as when the gateway
  refuses a batch.

  The run's starter's outcome (`Apiary.Runs.Outcome`), stored on the run and not folded,
  decides over all of them whenever it arrives (`outcome/1`): the last step of every fold
  applies it, so its state and reason are the run's, and the exit's stay beside them. A
  run of a workspace's queue takes no outcome; one stored on it before that rule is
  applied as any other. A run whose end Qory recorded without an outcome (`released_at`,
  not folded either) is cancelled with the reason `released`, whatever its exit said;
  that step comes just before the outcome's, so an outcome stored before decides over
  it. A run whose machine never started it (`start_failure`, not folded either) is
  failed, its reason that cause, in a step before both.

  Times: `started_at`, `exited_at` and a connection's first and last seen are Forager's,
  the record. `last_heartbeat_at` is when the heartbeat with the highest sequence
  counts as heard (`Apiary.Runs.Liveness.heard_at/3`): the heartbeat's time corrected by the run's
  clock offset, within a tolerance, and never after this server received it, because the
  lost-run check compares it with the server's clock and Forager's clock may be anywhere.
  The offset, `clock_offset_ms`, is the smallest of arrival less the heartbeat's time over every
  heartbeat of the run, whatever its sequence: a minimum, so it is the same in any order.
  A session's heartbeats are on the session's machine's clock, which behind a separate
  gateway is not the gateway's. Whenever a pass folds a later heartbeat or
  lowers the offset, the heartbeat with the highest sequence is counted again by the
  offset as the pass leaves it, from its time and arrival (the projector hands them over
  when that heartbeat was projected before), so `last_heartbeat_at` is the same in any
  order of arrival and after a rebuild. A heartbeat a pass folds revives a lost or pending
  run only when it counts as heard within three intervals of its arrival, and, for a run
  whose attach set a deadline for its end (`backstop_at`, `Apiary.Runs.Liveness`), only
  when it arrived by then, as does a start. Neither revives a run the lost-run check ended
  for its silence (`silenced_at`), whenever it arrived: that end freed the run's slot, and
  only its exit changes the run then, as a run of the queue takes no outcome. A lower
  offset alone revives nothing and undoes no revive. So the one order that can show is a
  revive by a heartbeat that a lower offset, folded after it, would have kept from
  reviving: from an earlier heartbeat delivered after it across a clock set back between
  the two. The next lost-run check settles it.

  A run through a gateway counts the starts and heartbeats of the instance that attached
  it alone (`liveness_instance/1`), by the instance id each event was delivered with
  (`events.node_instance_id`): after a loss, only the attaching instance's heartbeat makes
  the run live again. Another instance's heartbeat is folded into nothing, neither the last
  heartbeat, nor the offset, nor the elapsed time, and its start revives nothing. An
  event stored before its instance was kept counts, and so does every event of a run
  whose attaching instance is not known, and of a direct run. The instance ids are stored
  with the events and the run's attaching instance, once known, does not change, so a
  rebuild folds the same, except heartbeats another instance sent before a run attached
  with none took its instance, which a rebuild no longer counts.
  """

  require Logger

  alias Apiary.Contract.MustUnderstand

  alias Apiary.Runs.{
    About,
    Batch,
    Liveness,
    Run,
    RunApi,
    Sessions,
    Target,
    TargetWrite,
    Transcript
  }

  @ping "dev.qory.ping"
  @started "dev.qory.run.started"
  @session_started "dev.qory.session.started"
  @session_exited "dev.qory.session.exited"
  @policy_applied "dev.qory.run.policy_applied"
  @heartbeat "dev.qory.run.heartbeat"
  @log "dev.qory.run.log"
  @transcript "dev.qory.session.transcript"
  @resized "dev.qory.run.resized"
  @egress "dev.qory.run.egress"
  @exited "dev.qory.run.exited"
  @refused "dev.qory.run.refused"
  @result "dev.qory.runtime.result"
  @step_started "dev.qory.run.step_started"
  @step_exited "dev.qory.run.step_exited"
  @target_write "dev.qory.run.target_write"

  # The most bytes of a connection's host, and what ends one cut to fit (`host/1`).
  @host_max 255
  @cut_mark "…"

  @forager_version "forager_version"

  @doc """
  The ranks an event of `type` competes in, which the projector seeds `latest` with; none
  for a type that is folded without ranking.
  """
  def ranks(@ping), do: [@ping, @forager_version]
  def ranks(@started), do: [@started, @forager_version]
  def ranks(type) when type in [@policy_applied, @heartbeat, @exited, @refused], do: [type]
  def ranks(_type), do: []

  @doc "The types whose highest projected sequence seeds a rank."
  def rank_types(@forager_version), do: [@ping, @started]
  def rank_types(type), do: [type]

  @doc """
  The numbers of the sessions whose resizes do not count, from all the run's session starts
  (maps with `sequence` and `data`): the bare sessions, less the one the run shows.
  """
  @spec uncounted_sessions([map()]) :: MapSet.t(pos_integer())
  def uncounted_sessions(starts) do
    shown = shown_start(starts)
    shown_number = if shown && bare?(shown.data), do: session_number(shown.data)

    for %{data: %{"bare" => true} = data} <- starts,
        number = session_number(data),
        number != shown_number,
        into: MapSet.new(),
        do: number
  end

  @doc """
  The size a resize's `data` sets, given `uncounted_sessions/1`: nil when it is not a size,
  or when it comes from a session that does not count.
  """
  @spec resize_size(map(), MapSet.t(pos_integer())) :: {pos_integer(), pos_integer()} | nil
  def resize_size(data, uncounted) do
    if session_number(data) not in uncounted, do: size(data)
  end

  @int4 2_147_483_647
  @int8 9_223_372_036_854_775_807
  @max_interval 3600
  @text 1024
  @long_text 4096
  @max_args 1024
  @max_labels 64
  @max_cells 65_535
  @statuses 100..599

  # The states no start or heartbeat folded later changes.
  @terminal Run.ended_states()
  # A reason: an open code of Forager's or of the run's starter.
  @reason ~r/\A[a-z][a-z0-9_]{0,63}\z/
  # The reasons of a failed exit that say nobody knows how the run ended: the session went
  # silent, or the end was never recorded.
  @lost_reasons ~w(session_lost gateway_lost)
  # The reason of an exit at the run's model keys' limit: with the state `paused`, the run
  # paused (`exit_state/2`). So did a run that Forager ended `paused` with
  # `model_key_switch`: the provider refused a key, and another key of the run is usable
  # or the key's sign-in is renewing.
  @paused_reason "model_key_limit"
  @switch_reason "model_key_switch"
  @paused_reasons [@paused_reason, @switch_reason]
  # The members of an exit's data that the fold reads, as a `must_understand` names them,
  # and the reason of a run whose exit lists any other.
  @exit_reads Enum.map(~w(state exit_code signal reason duration_ms), &[&1]) ++
                [
                  ["outputs"],
                  ["outputs", :index],
                  ["fault"],
                  ["fault", "module"],
                  ["fault", "from"]
                ]
  @exit_refused "batch_refused"
  # An output's name in an exit's `outputs`: an artifact type's name, up to 64 characters.
  @output_name ~r/\A[a-z][a-z0-9]*(-[a-z0-9]+)*\z/
  @max_outputs 32
  # The sides a fault's module comes from: the Qory harness, or the target or workspace.
  @fault_sides ~w(qory workspace)
  @streams ~w(terminal stdout stderr)
  # The states a run's starter may give as its outcome (`Apiary.Runs.Outcome`).
  @outcome_states ~w(succeeded failed cancelled)
  # The states a step's exit can have, and the kinds of step kept (`Apiary.Runs.Step`).
  @step_states ~w(succeeded failed cancelled)
  @step_kinds Apiary.Runs.Step.kinds()

  defstruct run: %{},
            latest: %{},
            beat: nil,
            recount: false,
            beaten: false,
            connections: %{},
            steps: %{},
            target_writes: [],
            log_chunks: [],
            skipped_log_chunks: 0,
            transcript_chunks: [],
            skipped_transcript_chunks: 0,
            refused_transcript_paths: 0

  @type t :: %__MODULE__{
          run: map(),
          latest: %{optional(String.t()) => integer()},
          beat: %{time: DateTime.t(), received_at: DateTime.t()} | nil,
          recount: boolean(),
          beaten: boolean(),
          connections: %{optional({String.t(), integer(), String.t(), String.t()}) => map()},
          steps: %{optional(pos_integer()) => map()},
          target_writes: [map()],
          log_chunks: [map()],
          skipped_log_chunks: non_neg_integer(),
          transcript_chunks: [map()],
          skipped_transcript_chunks: non_neg_integer(),
          refused_transcript_paths: non_neg_integer()
        }

  @doc """
  Folds `events` (maps with `type`, `time`, `sequence`, `data`, and `received_at`, else
  `time` stands for it) into `run` (any map with the run's fields, the schema struct
  included). `latest` maps a type of `ranked_types/0` to the highest sequence of it
  already projected. `projected` says what the fold needs of the events already projected:
  `beat`, the `time` and `received_at` of the heartbeat with the highest sequence, `starts`,
  the run's session starts as maps with `sequence` and `data`, `resize`, the `sequence`
  and `size` of the last resize that counts, given the starts of `events` too, and
  `results`, the run's `dev.qory.runtime.result` events already projected as maps with
  `type`, `sequence` and `data`; each absent or nil when there is none.

  Returns the accumulator: `run` with the new field values, `connections` as one delta per
  (host, port, path, channel), `steps` as one delta per step number, `target_writes` in
  sequence order, `log_chunks` in sequence order
  and the count of log events skipped because their bytes were not base64, and
  `transcript_chunks`, the chunks of `dev.qory.session.transcript` events in sequence
  order (`Apiary.Runs.Transcript.parse/1`), with the count of those events whose data is
  no chunk, and the count of the chunks refused for their path
  (`Apiary.Runs.Transcript.resumable_path?/2`).
  """
  @spec fold(map(), Enumerable.t(), map(), map()) :: t()
  def fold(run, events, latest \\ %{}, projected \\ %{}) do
    acc = %__MODULE__{
      run: run,
      latest: latest,
      beat: projected[:beat]
    }

    events = Enum.sort_by(events, & &1.sequence)

    acc =
      events
      |> Enum.reduce(acc, &event(&2, &1))
      |> count_beat()
      |> sessions(events, projected)
      |> costs(events, projected)

    %{
      acc
      | run: settle(acc.run),
        target_writes: Enum.reverse(acc.target_writes),
        log_chunks: Enum.reverse(acc.log_chunks),
        transcript_chunks: Enum.reverse(acc.transcript_chunks)
    }
  end

  # settle/1 is the last step of every fold, and what a rebuild's reset and an end Qory
  # records apply: a run its starter released after a queue handed it over
  # (`released_at`, `Apiary.Dispatches.RunEnd`) is cancelled with the reason `released`,
  # whatever its exit said, and not lost; then its outcome, should one have been stored
  # before a run of the queue was refused one, decides over that as over all the rest
  # (`outcome/1`). No outcome is recorded for a release. A run whose machine never
  # started it (`start_failure`, `Apiary.Dispatches.Handover.fail_start/3`) is failed,
  # its reason that cause, and not lost, before both. A run that paused after it pushed
  # its questions or a proposal in this run (`result_pushed`, which the projector reads)
  # is completed, with no reason, between the release and the outcome: it finished, and
  # no run continues it. A completed run whose run of the queue ended it with the verdict
  # `escalate` (`escalated`, which the projector reads) is failed after that, with no
  # reason: its agent stopped without finishing its work. Its exit stays as it was. Every
  # other run is `outcome/1` alone.
  @doc false
  @spec settle(map()) :: map()
  def settle(run),
    do: run |> start_failed() |> released() |> finished() |> escalated() |> outcome()

  defp start_failed(%{start_failure: failure} = run) when is_binary(failure),
    do: Map.merge(run, %{state: "failed", reason: failure, lost_at: nil})

  defp start_failed(run), do: run

  defp released(%{released_at: %DateTime{}} = run) do
    if Map.get(run, :outcome_state) in @outcome_states,
      do: run,
      else: Map.merge(run, %{state: "cancelled", reason: "released", lost_at: nil})
  end

  defp released(run), do: run

  defp finished(%{state: "paused", result_pushed: true} = run),
    do: Map.merge(run, %{state: "completed", reason: nil})

  defp finished(run), do: run

  defp escalated(%{state: "completed", escalated: true} = run),
    do: Map.merge(run, %{state: "failed", reason: nil})

  defp escalated(run), do: run

  @doc """
  `run` with its starter's outcome applied: given an outcome (`outcome_state`, from
  `Apiary.Runs.Outcome`), its state decides the run's (`succeeded` is completed, `failed`
  failed, `cancelled` cancelled), its reason the run's `reason` (nil when it gave none),
  and the run is not lost; with none, `run` as it is. What the exit said stays beside it:
  `exit_state`, `exit_reason`, `exit_code`, `signal` and `exited_at`, and so does a
  refusal's `refused_at`.

  The last step of every fold, and what the outcome's write and a rebuild's reset
  apply, so the outcome decides whenever it arrives, before the exit or after it, and a
  rebuild gives the same run.
  """
  @spec outcome(map()) :: map()
  def outcome(%{outcome_state: outcome} = run) when outcome in @outcome_states do
    Map.merge(run, %{
      state: outcome_run_state(outcome),
      reason: Map.get(run, :outcome_reason),
      lost_at: nil
    })
  end

  def outcome(run), do: run

  defp outcome_run_state("succeeded"), do: "completed"
  defp outcome_run_state("failed"), do: "failed"
  defp outcome_run_state("cancelled"), do: "cancelled"

  defp event(acc, %{type: @ping, data: data} = event) do
    acc
    |> ranked(event, &%{&1 | contract_version: integer(data, "contract_version", 0..@int4)})
    |> forager_version(event)
  end

  defp event(acc, %{type: @started, data: data} = event) do
    acc
    |> forager_version(event)
    |> ranked(event, fn run ->
      labels = labels(data)
      target = target(run, data)

      run
      |> Map.merge(%{
        host: string(data, "host"),
        wall: string(data, "wall"),
        qory_version: string(data, "qory_version", 255),
        labels: labels,
        target_system: target && target.system,
        target_path: target && target.path,
        started_at: event.time
      })
      |> Map.merge(about(data))
      |> started_state(event)
    end)
  end

  # How one session ended is folded into nothing, but for a pause. A refused join, which
  # has no `session.started`, is folded into nothing too. The number of a session that
  # paused, and what the session used, are folded into the run's (the moduledoc): an
  # event that reported none of them changes nothing.
  defp event(acc, %{type: @session_exited, data: data}) do
    run =
      acc.run
      |> used(:paused_session, paused_session(data), &max/2)
      |> used(:peak_memory_bytes, integer(data, "peak_memory_bytes", 0..@int8), &max/2)
      |> used(:cpu_time_ms, integer(data, "cpu_time_ms", 0..@int8), &min(&1 + &2, @int8))

    %{acc | run: run}
  end

  defp event(acc, %{type: @policy_applied, data: data} = event) do
    ranked(acc, event, fn run ->
      %{
        run
        | policy_digest: string(data, "digest"),
          run_configuration_digest: string(data, "run_configuration")
      }
    end)
  end

  # Ordered by sequence, timed by its own time within the run's clock offset: see the
  # moduledoc. Every heartbeat lowers the offset; the one with the highest sequence decides
  # the rest, and is counted once the pass is folded (`count_beat/1`). A heartbeat from
  # another instance than the one that attached the run is folded into nothing.
  defp event(acc, %{type: @heartbeat} = event) do
    if attaching_instance?(acc.run, event), do: heartbeat(acc, event), else: acc
  end

  defp event(acc, %{type: @log, data: data, sequence: sequence}) do
    with stream when stream in @streams <- string(data, "stream"),
         encoded when is_binary(encoded) <- string(data, "bytes", :infinity),
         {:ok, bytes} <- Base.decode64(encoded) do
      chunk = %{sequence: sequence, stream: stream, bytes: bytes, step: step_number(data)}
      %{acc | log_chunks: [chunk | acc.log_chunks]}
    else
      _ -> %{acc | skipped_log_chunks: acc.skipped_log_chunks + 1}
    end
  end

  defp event(acc, %{type: @transcript, data: data, sequence: sequence}) do
    with {:ok, chunk} <- Transcript.parse(data),
         true <- Transcript.resumable_path?(chunk.path, chunk.session_id) do
      %{acc | transcript_chunks: [Map.put(chunk, :sequence, sequence) | acc.transcript_chunks]}
    else
      false -> %{acc | refused_transcript_paths: acc.refused_transcript_paths + 1}
      :error -> %{acc | skipped_transcript_chunks: acc.skipped_transcript_chunks + 1}
    end
  end

  defp event(acc, %{type: @egress, data: data, time: time, sequence: sequence}) do
    with host when is_binary(host) <- host(string(data, "host", :infinity)),
         port when is_integer(port) <- integer(data, "port", 0..65_535) do
      key = {host, port, string(data, "path", @text) || "", channel(data)}
      decision = string(data, "decision", 64)
      rule = string(data, "rule")
      status = integer(data, "status", @statuses)
      decision = if RunApi.wait?(rule, decision, status), do: nil, else: decision

      # Events come in sequence order, so within a pass the last one folded is the last.
      seen = %{
        method: string(data, "method", 64),
        last_decision: decision,
        last_rule: rule,
        last_outcome: string(data, "outcome", 64),
        last_mode: string(data, "mode", 64),
        last_path_rule: string(data, "path_rule"),
        last_credential: string(data, "credential"),
        last_request_method: string(data, "request_method", 64),
        last_tool: tool(data),
        last_status: status,
        last_sequence: sequence
      }

      delta =
        case acc.connections[key] do
          nil ->
            Map.merge(seen, %{
              attempts: 0,
              allowed: 0,
              denied: 0,
              first_seen_at: time,
              last_seen_at: time
            })

          delta ->
            delta
            |> Map.merge(seen)
            |> Map.merge(%{
              first_seen_at: earliest(delta.first_seen_at, time),
              last_seen_at: latest_time(delta.last_seen_at, time)
            })
        end

      delta = %{
        delta
        | attempts: delta.attempts + 1,
          allowed: delta.allowed + if(decision == "allowed", do: 1, else: 0),
          denied: delta.denied + if(decision == "denied", do: 1, else: 0)
      }

      %{acc | connections: Map.put(acc.connections, key, delta)}
    else
      _ -> acc
    end
  end

  defp event(acc, %{type: @exited, data: data} = event) do
    ranked(acc, event, fn run ->
      if MustUnderstand.check(Map.get(data, "must_understand", :absent), @exit_reads) == :ok,
        do: exited(run, data, event.time),
        else: exit_refused(run, event.time)
    end)
  end

  # A run that did not start is failed, with the refusal's code, and keeps when it was
  # refused; an exit decides over it, in whichever order the two are folded. The outcome,
  # applied after, sets the state and reason, and leaves `refused_at`.
  defp event(acc, %{type: @refused, data: data} = event) do
    ranked(acc, event, fn run ->
      if exited?(run),
        do: run,
        else:
          Map.merge(run, %{
            state: "failed",
            reason: code(data, "code"),
            lost_at: nil,
            refused_at: event.time
          })
    end)
  end

  # A step's start: the lowest sequence of its number decides, so the first by sequence
  # in this pass is kept (events come in sequence order).
  defp event(acc, %{type: @step_started, data: data, time: time, sequence: sequence}) do
    case step_number(data) do
      nil ->
        acc

      step ->
        start = %{
          name: string(data, "name"),
          kind: step_kind(data),
          started_sequence: sequence,
          started_at: step_started_at(data, time)
        }

        put_step(acc, step, :started_sequence, start)
    end
  end

  # A step's exit, the same way: the lowest sequence of its number decides.
  defp event(acc, %{type: @step_exited, data: data, time: time, sequence: sequence}) do
    case step_number(data) do
      nil ->
        acc

      step ->
        exit = %{
          state: step_state(data),
          exit_code: integer(data, "exit_code", -@int4..@int4),
          duration_ms: integer(data, "duration_ms", 0..@int8),
          exited_sequence: sequence,
          exited_at: time
        }

        put_step(acc, step, :exited_sequence, exit)
    end
  end

  # A write to a place in another system: kept whole, or not at all.
  defp event(acc, %{type: @target_write, data: data, time: time, sequence: sequence})
       when is_map(data) do
    with system when is_binary(system) <- Target.label(data["system"]),
         path when is_binary(path) <- Target.label(data["path"]),
         state when is_binary(state) <- target_write_state(data["state"]) do
      write = %{
        sequence: sequence,
        at: time,
        system: system,
        path: path,
        state: state,
        request_id: request_id(data["request_id"])
      }

      %{acc | target_writes: [write | acc.target_writes]}
    else
      _ -> acc
    end
  end

  # A session's results are read whole after the pass's events (`costs/3`): a run's cost is
  # the sum, over its sessions, of each session's last result line, which a pass that has
  # one of a session's lines cannot know without the lines of the passes before.
  defp event(acc, %{type: @result}), do: acc

  # Session events and types this revision does not know: kept in `events`, marked
  # projected by the projector, nothing folded. A session's start and a resize are read
  # after the pass's events (`sessions/3`).
  defp event(acc, _event), do: acc

  # The fields of a step's delta. A delta has every one, nil where its events said
  # nothing, so that the projector writes all its rows alike.
  @step_delta %{
    name: nil,
    kind: nil,
    started_sequence: nil,
    started_at: nil,
    state: nil,
    exit_code: nil,
    duration_ms: nil,
    exited_sequence: nil,
    exited_at: nil
  }

  # Merges a start or an exit into the step's delta unless the delta has one already,
  # which then has the lower sequence.
  defp put_step(acc, step, sequence_key, fields) do
    delta = Map.get(acc.steps, step, @step_delta)

    if delta[sequence_key],
      do: acc,
      else: %{acc | steps: Map.put(acc.steps, step, Map.merge(delta, fields))}
  end

  # When a step started: its `started_at`, given when the step began before its event was
  # written, such as the start of the machine, else the event's time.
  defp step_started_at(%{"started_at" => value}, time) do
    case Batch.time(value) do
      {:ok, started_at} -> started_at
      :error -> time
    end
  end

  defp step_started_at(_data, time), do: time

  # A step's number: an integer from 1 that the column holds, else absent.
  defp step_number(data), do: integer(data, "step", 1..@int4)

  defp step_kind(data) do
    case string(data, "kind") do
      kind when kind in @step_kinds -> kind
      _ -> nil
    end
  end

  # The names of the outputs that failed qory's check, as an exit with the reason
  # `outputs_invalid` gives them: 1 to 32 names, kept whole or not at all; nil with any
  # other reason.
  defp outputs(%{"outputs" => names}, "outputs_invalid")
       when is_list(names) and names != [] do
    if length(Enum.take(names, @max_outputs + 1)) <= @max_outputs and
         Enum.all?(names, &output_name?/1),
       do: names
  end

  defp outputs(_data, _reason), do: nil

  # The side of the module that wrote the run's fault, as an exit's `fault` gives it:
  # `from`, `qory` or `workspace`, beside a `module` of 1 to 64 code points, as the
  # contract counts them; nil for no fault and for any other value, which leaves the run
  # to its harness walk.
  defp fault_from(%{"fault" => %{"module" => module, "from" => from}})
       when is_binary(module) and from in @fault_sides do
    if length(String.codepoints(module)) in 1..64, do: from
  end

  defp fault_from(_data), do: nil

  defp output_name?(name),
    do: is_binary(name) and byte_size(name) <= 64 and Regex.match?(@output_name, name)

  defp target_write_state(state) do
    if state in TargetWrite.states(), do: state
  end

  defp request_id(id) when is_binary(id) do
    if Regex.match?(~r/\A[0-9a-f]{32}\z/, id), do: id
  end

  defp request_id(_id), do: nil

  # An exit that says no state of the three ended badly, as a run's does (`exit_state/2`).
  # So did a step that Forager stopped for disk space: the run ends for that cause.
  defp step_state(%{"state" => "cancelled", "reason" => "out_of_disk"}), do: "failed"

  defp step_state(data) do
    case string(data, "state") do
      state when state in @step_states -> state
      _ -> "failed"
    end
  end

  # The channel of an egress event: `stack` for the stack proxy's, `session` for any
  # other.
  defp channel(%{"channel" => "stack"}), do: "stack"
  defp channel(_data), do: "session"

  # The destination's host, at most 255 bytes. A longer one is kept, so the attempt is
  # counted and shown: its first 252 bytes, cut on a character boundary, then "…" (3
  # bytes), which the grammar of a rule's host refuses, so no rule can be made from it.
  # Two hosts that share the first 252 bytes, the port and the path fold into one row. A
  # longer host that is not valid UTF-8 has no character boundary to cut on, and is not a
  # connection. The run's timeline shows an egress event's host with it, so a long host
  # reads there as on its connection's row (`Apiary.Runs.Record.Timeline.egress_host/1`).
  @doc false
  def host(host) when is_binary(host) and byte_size(host) <= @host_max, do: host

  def host(host) when is_binary(host) do
    if String.valid?(host), do: cut(host, @host_max - byte_size(@cut_mark)) <> @cut_mark
  end

  def host(_host), do: nil

  # The tool whose host a request was for: a name, never empty. Kept whatever the
  # decision; with the decision it says whether the request was a tool invocation.
  defp tool(data) do
    case string(data, "tool", 255) do
      "" -> nil
      tool -> tool
    end
  end

  # `run` with `field` set to `value`, or to `value` and the field's value combined by
  # `combine` when it has one; `run` as it is for no value.
  defp used(run, _field, nil, _combine), do: run

  defp used(run, field, value, combine) do
    case Map.get(run, field) do
      nil -> Map.put(run, field, value)
      before -> Map.put(run, field, combine.(before, value))
    end
  end

  @doc """
  The run state a `dev.qory.run.exited` with this `state` and `reason` means, the first rule
  that applies:

    1. `paused` with `model_key_limit` is paused: the run's gateway ended it at its model
       keys' limit, and a continuation goes on with its work. So is `cancelled` with
       `model_key_limit`, the shape a gateway sent before the contract had `paused`. The
       contract allows `model_key_limit` with `paused` alone, and `paused` with
       `model_key_limit` alone: with another state the reason changes nothing, as an
       unknown reason does, and `paused` with another reason, or none, is read as an
       unknown state; the fold logs one line for each. `paused` with `model_key_switch`
       is paused too: Forager ended a session whose key the provider refused, while
       another key of the run is usable or the key's sign-in is renewing, and a
       continuation goes on with the run's work.
    2. `failed` with `session_lost` or `gateway_lost` is lost: nobody knows how it ended.
    3. The state decides: `succeeded` is completed, `failed` failed, `cancelled` cancelled.
    4. Without a state, which the contract requires, `session_lost` and `gateway_lost` are
       lost, and any other reason, or none, failed.

  A state other than the three, and `paused` without `model_key_limit` or
  `model_key_switch`, is read as absent.
  """
  @spec exit_state(String.t() | nil, String.t() | nil) :: String.t()
  def exit_state("paused", reason) when reason in @paused_reasons, do: "paused"
  # The shape of a pause from a gateway built with qoryai/forager#53 and before #54,
  # which ends a paused run `cancelled`: read as Paused while such gateways run.
  def exit_state("cancelled", @paused_reason), do: "paused"
  def exit_state("failed", reason) when reason in @lost_reasons, do: "lost"
  def exit_state("succeeded", _reason), do: "completed"
  def exit_state("failed", _reason), do: "failed"
  def exit_state("cancelled", _reason), do: "cancelled"
  def exit_state(_state, reason) when reason in @lost_reasons, do: "lost"
  def exit_state(_state, _reason), do: "failed"

  # member_end/3 is what the end of a run that a member has changes of it: `data`, the
  # members of an exit that its program sent at `time`, as an exit's event changes a run,
  # and what every fold ends with (`settle/1`).
  @doc false
  @spec member_end(Apiary.Runs.Run.t(), map, DateTime.t()) :: map
  def member_end(%Apiary.Runs.Run{started_at: started_at} = run, data, %DateTime{} = time) do
    duration = max(DateTime.diff(time, started_at, :millisecond), 0)

    run
    |> exited(Map.put(data, "duration_ms", duration), time)
    |> settle()
    |> Map.take(~w(state exit_state exited_at exit_code signal reason exit_reason exit_outputs
         exit_fault_from refused_at duration_ms lost_at)a)
  end

  # The run as its exit, `data` at `time`, says it ended (`exit_state/2`).
  defp exited(run, data, time) do
    reason = code(data, "reason")
    given = string(data, "state")
    state = exit_state(given, reason)

    cond do
      reason in @paused_reasons and state != "paused" ->
        Logger.warning(
          "a run's exit has the reason #{reason} with a state other than paused; " <>
            "the run ends #{state}, without a pause"
        )

      given == "paused" and state != "paused" ->
        Logger.warning(
          "a run's exit has the state paused without the reason model_key_limit or " <>
            "model_key_switch; the run ends #{state}, without a pause"
        )

      true ->
        :ok
    end

    Map.merge(run, %{
      state: state,
      exit_state: state,
      exited_at: time,
      exit_code: integer(data, "exit_code", -@int4..@int4),
      signal: string(data, "signal", 64),
      reason: reason,
      exit_reason: reason,
      exit_outputs: outputs(data, reason),
      exit_fault_from: fault_from(data),
      refused_at: nil,
      duration_ms: integer(data, "duration_ms", 0..@int8),
      lost_at: if(state == "lost", do: time)
    })
  end

  # The run of an exit at `time` whose `must_understand` lists a member the fold does not
  # read: nothing of the exit is read, and the run ended failed, `batch_refused`, so it
  # does not wait for its backstop.
  defp exit_refused(run, time) do
    Logger.warning(
      "a run's exit lists in must_understand a member Qory Apiary does not read; " <>
        "the run ends failed, #{@exit_refused}"
    )

    Map.merge(run, %{
      state: "failed",
      exit_state: "failed",
      exited_at: time,
      exit_code: nil,
      signal: nil,
      reason: @exit_refused,
      exit_reason: @exit_refused,
      exit_outputs: nil,
      exit_fault_from: nil,
      refused_at: nil,
      duration_ms: nil,
      lost_at: nil
    })
  end

  # A start revives the run as a heartbeat does, from the attaching instance alone, not
  # past the run's backstop, and not once its silence ended it.
  defp started_state(run, event) do
    if ended?(run) or not attaching_instance?(run, event) or
         Run.lost_for_good?(run, received_at(event)),
       do: run,
       else: %{run | state: "running", lost_at: nil}
  end

  @doc """
  The instance whose starts and heartbeats count towards `run`'s liveness: the instance
  that attached it (`gateway_instance_id`), for a run through a gateway that has one; nil
  for any other run, whose events count from whoever sent them.
  """
  @spec liveness_instance(map()) :: String.t() | nil
  def liveness_instance(run) do
    if Map.get(run, :run_key_payload), do: Map.get(run, :gateway_instance_id)
  end

  # An event stored before its instance was kept, with none, counts as it did.
  defp attaching_instance?(run, event) do
    case liveness_instance(run) do
      nil -> true
      instance_id -> Map.get(event, :node_instance_id) in [nil, instance_id]
    end
  end

  # A run with an exit or a refusal, which records how it ended. A run that Qory Apiary
  # marked lost after its keep-alive stopped has neither, and a start or a heartbeat
  # revives it.
  defp ended?(%{state: state}) when state in @terminal, do: true
  defp ended?(run), do: exited?(run)

  defp exited?(run), do: Map.get(run, :exited_at) != nil

  # A code, as the contract writes a reason: anything else is absent.
  defp code(data, key) do
    case string(data, key, :infinity) do
      code when is_binary(code) -> if Regex.match?(@reason, code), do: code
      nil -> nil
    end
  end

  # `ping` and `run.started` both say Forager's version: the later of the two decides.
  defp forager_version(acc, %{sequence: sequence, data: data}) do
    if sequence > Map.get(acc.latest, @forager_version, 0) do
      %{
        acc
        | run: %{acc.run | forager_version: string(data, "forager_version", 255)},
          latest: Map.put(acc.latest, @forager_version, sequence)
      }
    else
      acc
    end
  end

  # What the run runs and the terminal's size, from every session's start and resize of the
  # run, projected or in this pass: see the moduledoc. Read again whole, because one start
  # can change what every other start and resize counts for, whichever arrives last.
  defp sessions(acc, events, projected) do
    starts = Enum.filter(events, &(&1.type == @session_started))
    resizes = Enum.filter(events, &(&1.type == @resized))

    if starts == [] and resizes == [] do
      acc
    else
      starts = List.wrap(projected[:starts]) ++ starts
      shown = shown_start(starts)
      uncounted = uncounted_sessions(starts)

      sizes =
        for %{sequence: sequence, data: data} <- resizes,
            size = resize_size(data, uncounted),
            do: {sequence, size}

      sizes = if shown, do: [{shown.sequence, terminal(shown.data)} | sizes], else: sizes

      sizes =
        case projected[:resize] do
          %{sequence: sequence, size: size} -> [{sequence, size} | sizes]
          nil -> sizes
        end

      run = if shown, do: session_members(acc.run, shown.data), else: acc.run
      %{acc | run: put_size(run, sizes)}
    end
  end

  # The run's cost, from every result of the run, projected or in this pass
  # (`Apiary.Runs.Sessions.cost/1`): the sum, over its sessions, of each session's last
  # result line, because each line's `cost_usd` is the launch's total so far, subagents
  # included (`docs/contract-assumptions.md`). Read again whole, so the passes a run's
  # results come in, and a rebuild, give one cost. A pass with no result leaves the cost
  # as it is; a result without a cost adds nothing, and a run whose results carried none
  # keeps a null cost: unrecorded, not free.
  defp costs(acc, events, projected) do
    case Enum.filter(events, &(&1.type == @result)) do
      [] ->
        acc

      results ->
        cost = Sessions.cost(List.wrap(projected[:results]) ++ results)
        %{acc | run: %{acc.run | cost_usd: cost}}
    end
  end

  # The session the run shows: the highest sequence of the starts that are not bare, else
  # the lowest of the bare ones.
  defp shown_start(starts) do
    case Enum.reject(starts, &bare?(&1.data)) do
      [] -> Enum.min_by(starts, & &1.sequence, fn -> nil end)
      others -> Enum.max_by(others, & &1.sequence)
    end
  end

  defp bare?(data), do: match?(%{"bare" => true}, data)

  defp session_number(data), do: integer(data, "session", 1..@int4)

  # The number of the session a `session.exited` ended at the model keys' limit, by the
  # rule of the run's exit (`exit_state/2`); nil for any other end.
  defp paused_session(data) do
    if exit_state(string(data, "state"), code(data, "reason")) == "paused",
      do: session_number(data)
  end

  # The later of the sizes. With none, such as a resize that is not a size, the run keeps
  # the size it had.
  defp put_size(run, []), do: run

  defp put_size(run, sizes) do
    {_sequence, {cols, rows}} = Enum.max_by(sizes, &elem(&1, 0))
    %{run | terminal_cols: cols, terminal_rows: rows}
  end

  defp session_members(run, data) do
    Map.merge(run, %{
      runtime: string(data, "runtime"),
      runtime_version: string(data, "runtime_version"),
      command: string(data, "command", @long_text),
      args: strings(data, "args"),
      dir: string(data, "dir", @long_text),
      interactive: boolean(data, "interactive"),
      image: string(data, "image")
    })
  end

  # The size a session's start reports: `terminal`, or none on pipes.
  defp terminal(%{"terminal" => %{} = terminal}), do: size(terminal) || {nil, nil}
  defp terminal(_data), do: {nil, nil}

  # Both of `cols` and `rows`, each an integer a terminal can be, or nil.
  defp size(data) do
    with cols when is_integer(cols) <- integer(data, "cols", 1..@max_cells),
         rows when is_integer(rows) <- integer(data, "rows", 1..@max_cells) do
      {cols, rows}
    else
      _ -> nil
    end
  end

  defp heartbeat(acc, %{data: data, sequence: sequence} = event) do
    received_at = received_at(event)
    acc = put_offset(acc, Liveness.clock_offset(received_at, event.time))

    if sequence > Map.get(acc.latest, @heartbeat, 0) do
      run =
        Map.merge(acc.run, %{
          elapsed_seconds: integer(data, "elapsed_seconds", 0..@int4),
          heartbeat_interval_seconds: integer(data, "interval_seconds", 1..@max_interval)
        })

      %{
        acc
        | run: run,
          latest: Map.put(acc.latest, @heartbeat, sequence),
          beat: %{time: event.time, received_at: received_at},
          recount: true,
          beaten: true
      }
    else
      acc
    end
  end

  # The heartbeat with the highest sequence, counted by the offset as the pass leaves it,
  # whenever the pass folded a later heartbeat or lowered the offset: so the last heartbeat
  # is that heartbeat's by the smallest offset, whatever the order the events were folded
  # in. A heartbeat this pass folded and heard within three intervals of its arrival says
  # the run is alive: a lost run runs again, and so does a run whose `run.started` has not
  # arrived yet, but not past its backstop or once its silence ended it. An exit is not
  # undone. A lower offset alone revives nothing.
  defp count_beat(%{recount: true, beat: %{time: time, received_at: received_at}} = acc) do
    heard_at = Liveness.heard_at(received_at, time, Map.get(acc.run, :clock_offset_ms))
    run = Map.put(acc.run, :last_heartbeat_at, heard_at)
    # The registration's interval, else the attach's, else the heartbeats': the rule of the
    # lost-run check.
    interval =
      Map.get(run, :registration_interval_seconds) || Map.get(run, :attach_interval_seconds) ||
        Map.get(run, :heartbeat_interval_seconds)

    if acc.beaten and Liveness.heard_within?(heard_at, interval, received_at) and
         not Run.lost_for_good?(run, received_at),
       do: %{acc | run: revive(run)},
       else: %{acc | run: run}
  end

  defp count_beat(acc), do: acc

  defp revive(%{state: state} = run) when state in ["lost", "pending"] do
    if exited?(run), do: run, else: %{run | state: "running", lost_at: nil}
  end

  defp revive(run), do: run

  # When this server received the event; an event that does not say is taken at its time.
  defp received_at(event), do: Map.get(event, :received_at) || event.time

  # A lower offset counts the last heartbeat again.
  defp put_offset(%{run: run} = acc, offset) do
    current = Map.get(run, :clock_offset_ms)

    case lower(current, offset) do
      ^current -> acc
      lowered -> %{acc | run: Map.put(run, :clock_offset_ms, lowered), recount: true}
    end
  end

  defp lower(offset, nil), do: offset
  defp lower(nil, offset), do: offset
  defp lower(current, offset), do: min(current, offset)

  # Only the event of its type with the highest sequence decides.
  defp ranked(acc, %{type: type, sequence: sequence}, fun) do
    if sequence > Map.get(acc.latest, type, 0) do
      %{acc | run: fun.(acc.run), latest: Map.put(acc.latest, type, sequence)}
    else
      acc
    end
  end

  defp earliest(a, b), do: if(DateTime.compare(b, a) == :lt, do: b, else: a)
  defp latest_time(a, b), do: if(DateTime.compare(b, a) == :gt, do: b, else: a)

  # `max` is a count of bytes, or `:infinity`, which every integer is below.
  defp string(data, key, max \\ @text) do
    case data do
      %{^key => value} when is_binary(value) -> cut(value, max)
      _ -> nil
    end
  end

  # Cut by bytes, on a character boundary.
  defp cut(value, max) when byte_size(value) <= max, do: value

  defp cut(value, max) do
    value |> binary_part(0, max) |> String.chunk(:valid) |> List.first("")
  end

  defp integer(data, key, range) do
    case data do
      %{^key => value} when is_integer(value) -> if value in range, do: value
      _ -> nil
    end
  end

  defp boolean(data, key) do
    case data do
      %{^key => value} when is_boolean(value) -> value
      _ -> nil
    end
  end

  defp strings(data, key) do
    case data do
      %{^key => values} when is_list(values) ->
        values
        |> Stream.filter(&is_binary/1)
        |> Stream.map(&cut(&1, @long_text))
        |> Enum.take(@max_args)

      _ ->
        []
    end
  end

  # The four fields of what the run is about, from `about` (`Apiary.Runs.About.read/1`).
  defp about(%{"about" => about}), do: About.read(about)
  defp about(_data), do: About.read(nil)

  # The target the labels as sent name, whole, by the workspace's domain
  # (`Apiary.Lingo.Domain`), or nil. Labels that name no target stay in `labels` (cut like
  # the others) and the run is unassigned.
  defp target(run, %{"labels" => labels}) do
    case Apiary.Lingo.Domain.target(workspace(run), labels) do
      {:ok, target} -> target
      :none -> nil
    end
  end

  defp target(_run, _data), do: nil

  # The projector hands the run in with its workspace loaded, which carries the domain, so
  # the fold reads no database. A run without it reads the default domain.
  defp workspace(%{workspace: %Apiary.Organisations.Workspace{} = workspace}), do: workspace
  defp workspace(_run), do: nil

  defp labels(data) do
    case data do
      %{"labels" => %{} = labels} ->
        labels
        |> Enum.filter(fn {key, value} ->
          is_binary(key) and is_binary(value) and byte_size(key) <= 64
        end)
        |> Enum.sort()
        |> Enum.take(@max_labels)
        |> Map.new(fn {key, value} -> {key, cut(value, 256)} end)

      _ ->
        %{}
    end
  end
end

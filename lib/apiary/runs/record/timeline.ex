defmodule Apiary.Runs.Record.Timeline do
  @moduledoc """
  The session timeline of one run, folded from its events. Pure: no query is made here.

  It works in two steps, because a run may hold thousands of events and a page shows a
  window of them:

    * `index/2` and `extend/3` read events in a light form (sequence, type, time and the
      few ids that pair events up) and lay the run out: which events make one item, which
      lane an item sits on, which rails pass it, where a connection goes, which background
      tasks are outstanding. The layout is of the run, not of a window, so rails are right
      at a window's edge. The index keeps the state of the fold, so a run that is still
      being written is extended by the events of the new range alone.
    * `build/3` makes the items of a window from slim events: rows whose every payload was
      already cut by the query that read them (`Apiary.Runs.Record`), or by `slim/2` from
      a whole event.

  Pairing uses ids only: `tool_use_id` for the five tool events, `agent_id` for the two
  subagent events. A call's item is its start, its end (finished, failed or denied) and
  the result the runtime gave the model, in whatever order they arrive; a result whose
  call the record lacks makes no item. A text event makes a text item, a thinking block
  with text a thinking item, and an empty block none. Order is the events' `sequence`, never a clock. A connection is placed
  inside a tool call only when exactly one call is open at its sequence; that says
  *while*, never *because*. A call whose end the record lacks stops being open when its
  agent's turn ends, its subagent finishes, the session ends or starts again, or the run
  exits: from there on a connection is a separate item. Heartbeats, log chunks, the
  ping, a session's start and end, and types this module has not heard of are not
  items; the run's start shows the runtime of the session that the fold takes the run's
  runtime from: the last start without `bare`, else the first bare one
  (`Apiary.Runs.Fold`).

  Everything that comes out of an event is Forager's input and is treated as such:
  strings are bounded, what one item loads is bounded (#{100} connections inside a call),
  every pass is linear in the events whatever ids they carry, nothing becomes an atom,
  and nothing here is marked safe.
  """

  use Gettext, backend: ApiaryWeb.Gettext

  alias Apiary.Kinds.Runtimes
  alias Apiary.Runs
  alias Apiary.Runs.Fold

  @prefix "dev.qory."

  @kinds %{
    "run.started" => :run_started,
    "run.policy_applied" => :policy_applied,
    "run.exited" => :run_exited,
    "run.refused" => :run_refused,
    "run.egress" => :connection,
    "runtime.started" => :session_started,
    "runtime.prompt_submitted" => :prompt,
    "runtime.tool_started" => :tool,
    "runtime.tool_finished" => :tool,
    "runtime.tool_failed" => :tool,
    "runtime.tool_result" => :tool,
    "runtime.tool_denied" => :tool,
    "runtime.text" => :text,
    "runtime.subagent_started" => :subagent_started,
    "runtime.subagent_finished" => :subagent_finished,
    "runtime.notification" => :notification,
    "runtime.turn_finished" => :turn_finished,
    "runtime.turn_failed" => :turn_failed,
    "runtime.result" => :result,
    "runtime.ended" => :session_ended
  }

  # A session's start makes no item: the run's start reads what the run runs from the
  # last one (`run_started/2`).
  @session_started "session.started"

  # A step's start and exit make no item: they reach the run page in the rows of an
  # extension, and the page reads the steps again (`ApiaryWeb.RunLive.Show`).
  @steps ~w(run.step_started run.step_exited)

  # Behind a wall that cuts off a runtime's hooks, a session can still have these from the
  # runtime's output. Every other `runtime.` event of a runtime with hooks (`hooks?/1`)
  # counts as a hook event, whatever sent it: with a Codex session's start or turn end, from
  # its output, the run has session events, and the note that it has none is not shown.
  @not_from_a_hook ~w(runtime.result runtime.text runtime.tool_result runtime.tool_denied)

  @max_rails 4
  @colors [:a, :b, :c]
  @main %{index: 0, id: "main", type: nil, rail: 0, color: :main, overflow: false}
  # The run's own events: on the main lane, but no agent's. A connection group is made from
  # a connection after it is placed (`standalone/2`).
  @run_kinds [
    :run_started,
    :policy_applied,
    :run_exited,
    :run_refused,
    :connection,
    :connection_group
  ]

  @well_limit 8 * 1024
  @full_limit 512 * 1024
  @summary_limit 400
  @max_inner 100
  @max_tasks 20
  @max_listed 50
  @max_open_lanes 1_000
  @max_delta 3
  @max_allow 200
  @max_argument 256
  # The code points of a tool's argument its item's summary line shows; the rest is in the
  # argument's title.
  @shown_argument 64

  @doc "The bytes of a payload a well shows before \"Show all\"."
  def well_limit, do: @well_limit

  @doc "The bytes of a payload \"Show all\" shows."
  def full_limit, do: @full_limit

  @doc "How many connections one item loads and shows, at most."
  def max_inner, do: @max_inner

  @doc "How many tasks of one list are read, at most."
  def max_listed, do: @max_listed

  @doc "How many hosts of a policy applied event's allow list, and of its deny list, are read, at most."
  def max_allow, do: @max_allow

  @doc """
  How many code points of a tool's argument the timeline reads, at most. A longer one is
  cut there and ends in `…`.
  """
  def max_argument, do: @max_argument

  @doc "The event types the index needs, with the `dev.qory.` prefix."
  def types, do: Enum.map([@session_started | @steps] ++ Map.keys(@kinds), &(@prefix <> &1))

  @doc "The kind of item an event type makes, or nil when it makes none."
  def kind(@prefix <> type), do: Map.get(@kinds, type)
  def kind(_type), do: nil

  ## The index

  @doc """
  Lays the run out. `events` are light events in sequence order, maps with `:sequence`,
  `:type`, `:time` and, where the event has them, `:tool_use_id`, `:agent_id`,
  `:agent_type`, `:text_kind` (on a text event: its `kind`, `"prompt"` for a text whose
  `role` is `user`, or `"empty"` for a block with no text), `:bare` (true on a session's
  start whose `bare` is `true`), `:runtime` (on a session's start: the runtime it names),
  `:session` (the number of the session that sent the
  event, nil without one), `:background_tasks` (a list,
  or nil when the event has none), `:host`, `:port`, `:decision` and, on an egress event
  that has one, `:tool`, the tool whose host it was for; with `:decision` allowed it is a
  tool invocation (`Apiary.Runs.tool_invocation?/2`). `alive:` is whether the record
  is still being written: it fades the rails of the last item, and a call without an end is
  open only while it is.

  Returns a map:

    * `:items`: the light items in order, each `%{seq, kind, at, seqs, end_seq, inner,
      inner_count, tool_state, lane, rails, link, who, open_calls, session}`; `seq` is the
      item's id, the sequence of its first event, `at` that event's time, `session` that
      event's session number, nil without one, and `seqs` the sequences `build/3` needs
      for it, at most #{@max_inner + 2}. A tool call's item
      also has `end_type`, the type of the call's end: `:finished`, `:failed` or
      `:denied`, nil while the record has no end;
    * `:by_seq`: every sequence that belongs to an item, to that item's `seq`;
    * `:lane_count`: how many subagents have a lane; `lane/2` finds any lane, and
      `kinds/1` lists the kinds of agent;
    * `:rails`: how many rails the gutter needs, one to four;
    * `:session_items`: how many items are the session's (not Forager's, not egress);
    * `:hook_events`: how many `runtime.` events of a runtime with hooks (`hooks?/1`) count
      as hook events (`@not_from_a_hook`), by the runtime that the event's session named at
      its start;
    * `:texts`: how many text items there are: none in a run recorded before the runtime
      reported its text, whose Transcript then takes the text of each turn's end;
    * `:background`: `%{tasks: [...], count: n}`, the tasks of the last list the runtime
      gave, each with the sequence it was first listed at;
    * `:through`: the highest sequence folded, and `:through_at` that event's time;
    * `:alive`: the `alive:` it was folded with.
  """
  def index(events, opts \\ []), do: extend(new(), events, opts)

  @doc """
  Whether a runtime's session events come from hooks: those of a runtime whose `sources` in
  the catalogue (`Apiary.Kinds.Runtimes`) have `hooks`, and those of a session that names no
  runtime. A runtime without hooks sends its events from its output, so none of them counts
  as `:hook_events`.
  """
  def hooks?(nil), do: true

  def hooks?(runtime) do
    case Runtimes.fetch(runtime) do
      {:ok, %{sources: sources}} -> "hooks" in sources
      :error -> false
    end
  end

  @doc "The index of a run with no events."
  def new, do: finalize(new_state(), false)

  @doc """
  The index with `events` folded in after what it holds. They must be in sequence order
  and all after `index.through`: an event that arrives below it changes what came
  before, and the run is indexed again.
  """
  def extend(%{state: state}, events, opts \\ []) do
    state =
      Enum.reduce(events, state, fn event, state ->
        state =
          if event.sequence > state.through,
            do: %{state | through: event.sequence, through_at: event[:time]},
            else: state

        state = state |> background(event) |> run_started(event) |> session_runtime(event)

        case kind(event.type) do
          nil -> state
          kind -> state |> count(event) |> close_calls(kind, event) |> place(kind, event)
        end
      end)

    finalize(state, Keyword.get(opts, :alive, false))
  end

  @doc "The index again, for a run whose record has or has not stopped being written."
  def alive(%{state: state}, alive?), do: finalize(state, alive?)

  @doc "Whether an item of this kind is the run's own event, which no agent made."
  def run_kind?(kind), do: kind in @run_kinds

  @doc "The lane with this id (the last one, when an agent id came twice), or nil."
  def lane(_index, "main"), do: Map.merge(@main, %{started_seq: nil, finished_seq: nil})

  def lane(%{state: state}, id) when is_binary(id) do
    case state.lane_by_id[id] do
      nil -> nil
      index -> public_lane(state.lanes[index])
    end
  end

  def lane(_index, _id), do: nil

  @doc """
  The kinds of agent the run's subagents are, in the order each kind first started:
  `%{kind, name, count, first}`. `name` is the agent's type in plain words
  ("harness:proposal-writer" is "Proposal writer"), nil for an agent with no type; agents
  whose types read the same are one kind. `first` is the id of the kind's first agent. A
  lane has its kind's `kind`, and `nth`, its place among the kind's agents by start.
  """
  def kinds(%{state: state}),
    do: state.kinds |> Map.values() |> Enum.sort_by(& &1.kind)

  @doc """
  Sets the outstanding background tasks from what was read beside the light events: the
  tasks of the last list the runtime gave, `%{id, type, status, what, listed_at,
  listed_time}`: the sequence of the first list that named a task, and that list's time.
  """
  def put_background(%{state: state} = index, tasks) when is_list(tasks) do
    state = %{state | tasks: Enum.take(tasks, @max_listed)}
    %{index | state: state, background: outstanding(state)}
  end

  defp new_state do
    %{
      # item seq => raw item, and the item seqs, newest first
      items: %{},
      order: [],
      by_seq: %{},
      # tool_use_id => item seq, while the call is open; agent key => its open ids
      open_tools: %{},
      open_by_agent: %{},
      # tool_use_id => item seq, for a call closed without its end: a late end finds it
      closed_tools: %{},
      # tool_use_id => item seq, for every call: a result, or a start after its end, finds it
      calls: %{},
      # agent_id => lane index, while the agent is open and tracked
      open_lanes: %{},
      # rail => lane index, for the lanes that hold a rail (three at most)
      rail_lanes: %{},
      lanes: %{},
      lane_by_id: %{},
      lane_count: 0,
      # kind => %{kind, name, count, first}, and a kind's name => its kind (`kinds/1`)
      kinds: %{},
      kind_by_name: %{},
      rails: 1,
      session_items: 0,
      hook_events: 0,
      texts: 0,
      # the tasks of the last list given
      tasks: [],
      # the sequence of the last policy applied, for the reload that follows it
      policy_seq: nil,
      # the item seq of the run's start, and the sequence of the session's start it shows
      run_started_seq: nil,
      session_seq: nil,
      # session number => the runtime its start named, and the runtime of the last start
      session_runtimes: %{},
      last_runtime: nil,
      through: 0,
      through_at: nil
    }
  end

  defp finalize(state, alive?) do
    last = List.first(state.order)
    first = List.last(state.order)

    items =
      Enum.reduce(state.order, [], fn seq, items ->
        [finish_item(state.items[seq], seq == first, seq == last, alive?) | items]
      end)

    %{
      state: state,
      items: items,
      by_seq: state.by_seq,
      lane_count: state.lane_count,
      rails: state.rails,
      session_items: state.session_items,
      hook_events: state.hook_events,
      texts: state.texts,
      background: outstanding(state),
      through: state.through,
      through_at: state.through_at,
      alive: alive?
    }
  end

  defp public_lane(lane),
    do:
      Map.take(lane, [:index, :id, :type, :kind, :nth, :rail, :color, :started_seq, :finished_seq])

  defp count(state, %{type: @prefix <> "runtime." <> name} = event) do
    if ("runtime." <> name) in @not_from_a_hook or
         not hooks?(event_runtime(state, event)),
       do: state,
       else: %{state | hook_events: state.hook_events + 1}
  end

  defp count(state, _event), do: state

  # The runtime a session's start named, kept by the session's number; an event with no
  # number, or of a session whose start is not in the record, takes the runtime of the last
  # start.
  defp session_runtime(state, %{type: @prefix <> @session_started} = event) do
    runtime = event[:runtime]

    %{
      state
      | last_runtime: runtime,
        session_runtimes:
          if(is_integer(event[:session]),
            do: Map.put(state.session_runtimes, event[:session], runtime),
            else: state.session_runtimes
          )
    }
  end

  defp session_runtime(state, _event), do: state

  defp event_runtime(state, event),
    do: Map.get(state.session_runtimes, event[:session], state.last_runtime)

  ## Calls

  # Where the record says a call cannot still be open, it is closed without an end.
  defp close_calls(state, kind, event)
       when kind in [:turn_finished, :turn_failed, :subagent_finished],
       do: close_agent(state, agent_key(event))

  defp close_calls(state, kind, _event)
       when kind in [:session_ended, :session_started, :run_exited] do
    state.open_by_agent |> Map.keys() |> Enum.reduce(state, &close_agent(&2, &1))
  end

  defp close_calls(state, _kind, _event), do: state

  defp close_agent(state, agent) do
    case Map.pop(state.open_by_agent, agent) do
      {nil, _} ->
        state

      {ids, open_by_agent} ->
        Enum.reduce(ids, %{state | open_by_agent: open_by_agent}, fn id, state ->
          case Map.pop(state.open_tools, id) do
            {nil, _} ->
              state

            {seq, open_tools} ->
              %{
                state
                | open_tools: open_tools,
                  closed_tools: Map.put(state.closed_tools, id, seq),
                  items: Map.update!(state.items, seq, &%{&1 | no_end: true})
              }
          end
        end)
    end
  end

  defp agent_key(event), do: event[:agent_id] || :main

  defp place(state, :tool, %{type: @prefix <> "runtime.tool_started"} = event) do
    id = event[:tool_use_id]

    cond do
      not is_binary(id) ->
        # Nothing can end a call without an id: it is an item, and never open.
        state
        |> push(:tool, event, %{end_type: nil})
        |> update_item(event.sequence, &%{&1 | no_end: true})

      is_map_key(state.open_tools, id) ->
        # The same call started twice: one item, not a second that nothing would close.
        also(state, state.open_tools[id], event.sequence)

      is_map_key(state.calls, id) ->
        # The call's end came first: the start joins its item.
        seq = state.calls[id]

        state
        |> update_item(seq, &%{&1 | start_seq: &1.start_seq || event.sequence})
        |> also(seq, event.sequence)

      true ->
        agent = agent_key(event)
        state = push(state, :tool, event, %{start_seq: event.sequence, end_type: nil})

        %{
          state
          | open_tools: Map.put(state.open_tools, id, event.sequence),
            open_by_agent: Map.update(state.open_by_agent, agent, [id], &[id | &1]),
            calls: Map.put(state.calls, id, event.sequence)
        }
    end
  end

  # What the runtime gave the model for a call: it neither opens nor closes the call.
  defp place(state, :tool, %{type: @prefix <> "runtime.tool_result"} = event) do
    case state.calls[event[:tool_use_id]] do
      nil ->
        state

      seq ->
        state
        |> update_item(seq, &%{&1 | result_seq: &1.result_seq || event.sequence})
        |> also(seq, event.sequence)
    end
  end

  # A call's end: finished, failed, or denied, which ends a call that never ran.
  defp place(state, :tool, event) do
    id = event[:tool_use_id]

    case Map.pop(state.open_tools, id) do
      {nil, _open} ->
        case Map.pop(state.closed_tools, id) do
          {nil, _} ->
            case is_binary(id) && state.calls[id] do
              seq when is_integer(seq) ->
                # A second end of a call, or the end of a call whose end came first.
                if state.items[seq].end_seq,
                  do: also(state, seq, event.sequence),
                  else: end_call(state, seq, event)

              _ ->
                # An end without its start: the record lacks it, so the item is the end
                # alone, and a later start or result joins it.
                state
                |> push(:tool, event, %{end_seq: event.sequence, end_type: end_type(event)})
                |> then(fn state ->
                  if is_binary(id),
                    do: %{state | calls: Map.put(state.calls, id, event.sequence)},
                    else: state
                end)
            end

          {seq, closed} ->
            end_call(%{state | closed_tools: closed}, seq, event)
        end

      {seq, open} ->
        end_call(%{state | open_tools: open}, seq, event)
    end
  end

  # A text block. A thinking block with text is a `:thinking` item, which only the
  # Transcript shows; a user's text, such as a subagent's prompt, is a `:prompt` item; an
  # empty block, of any kind, is none.
  defp place(state, :text, event) do
    case event[:text_kind] do
      "empty" ->
        state

      "prompt" ->
        push(state, :prompt, event)

      "thinking" ->
        push(state, :thinking, event)

      _text ->
        state |> push(:text, event) |> Map.update!(:texts, &(&1 + 1))
    end
  end

  defp place(state, :connection, event) do
    if map_size(state.open_tools) == 1 do
      [{_id, seq}] = Map.to_list(state.open_tools)
      denied? = event[:decision] == "denied"

      state
      |> update_item(seq, fn item ->
        %{
          item
          | inner:
              if(item.inner_count < @max_inner,
                do: [event.sequence | item.inner],
                else: item.inner
              ),
            inner_count: item.inner_count + 1,
            denied_inside: item.denied_inside or denied?
        }
      end)
      |> also(seq, event.sequence)
    else
      standalone(state, event)
    end
  end

  defp place(state, :subagent_started, event) do
    agent_id = event[:agent_id]

    if is_binary(agent_id) and not is_map_key(state.open_lanes, agent_id) do
      free = Enum.find(1..(@max_rails - 1), &(not is_map_key(state.rail_lanes, &1)))
      index = state.lane_count + 1
      {kind, state} = add_to_kind(state, event[:agent_type], agent_id)

      lane = %{
        index: index,
        id: agent_id,
        type: event[:agent_type],
        kind: kind.kind,
        nth: kind.count,
        rail: free || @max_rails - 1,
        color: Enum.at(@colors, rem(index - 1, length(@colors))),
        overflow: is_nil(free),
        started_seq: event.sequence,
        started_at: event.time,
        finished_seq: nil
      }

      # Past a thousand open agents Forager is not describing a session: the lane is
      # known by its id, and its items say who in words.
      tracked? = map_size(state.open_lanes) < @max_open_lanes

      state = %{
        state
        | lanes: Map.put(state.lanes, index, lane),
          lane_by_id: Map.put(state.lane_by_id, agent_id, index),
          lane_count: index,
          open_lanes:
            if(tracked?, do: Map.put(state.open_lanes, agent_id, index), else: state.open_lanes),
          rail_lanes:
            if(free, do: Map.put(state.rail_lanes, free, index), else: state.rail_lanes),
          rails: if(free, do: max(state.rails, free + 1), else: state.rails)
      }

      push(state, :subagent_started, event, %{opens: not is_nil(free)})
    else
      push(state, :subagent_started, event)
    end
  end

  defp place(state, :subagent_finished, event) do
    agent_id = event[:agent_id]

    case state.open_lanes[agent_id] do
      nil ->
        push(state, :subagent_finished, event)

      index ->
        lane = state.lanes[index]

        state =
          push(state, :subagent_finished, event, %{
            closes: not lane.overflow,
            started_seq: lane.started_seq
          })

        %{
          state
          | open_lanes: Map.delete(state.open_lanes, agent_id),
            rail_lanes:
              if(lane.overflow,
                do: state.rail_lanes,
                else: Map.delete(state.rail_lanes, lane.rail)
              ),
            lanes: Map.put(state.lanes, index, %{lane | finished_seq: event.sequence})
        }
    end
  end

  # The run's start, with the session's start it shows so far: a later one can replace it
  # (`run_started/2`).
  defp place(state, :run_started, event) do
    state
    |> push(:run_started, event, %{session_seq: state.session_seq})
    |> Map.put(:run_started_seq, event.sequence)
  end

  # A policy applied after the first is a reload: it remembers the one before it, which is
  # what its delta is taken against.
  defp place(state, :policy_applied, event) do
    state
    |> push(:policy_applied, event, %{previous_seq: Map.get(state, :policy_seq)})
    |> Map.put(:policy_seq, event.sequence)
  end

  defp place(state, kind, event), do: push(state, kind, event)

  # The kind of an agent that starts, with the agent counted in it.
  defp add_to_kind(state, type, agent_id) do
    name = plain_name(type)

    kind =
      case state.kind_by_name do
        %{^name => kind} ->
          %{state.kinds[kind] | count: state.kinds[kind].count + 1}

        _none ->
          %{kind: map_size(state.kinds) + 1, name: name, count: 1, first: agent_id}
      end

    {kind,
     %{
       state
       | kinds: Map.put(state.kinds, kind.kind, kind),
         kind_by_name: Map.put(state.kind_by_name, name, kind.kind)
     }}
  end

  @doc """
  An agent's type in plain words: without its namespace, - and _ as spaces, and a capital
  first letter. "harness:proposal-writer" is "Proposal writer"; nil for no type.
  """
  def plain_name(type) when is_binary(type) do
    words = type |> String.split(":") |> List.last() |> String.replace(["-", "_"], " ")

    case String.next_grapheme(words) do
      {first, rest} -> String.upcase(first) <> rest
      nil -> nil
    end
  end

  def plain_name(_type), do: nil

  defp end_call(state, seq, event) do
    state
    |> update_item(
      seq,
      &%{&1 | end_seq: event.sequence, end_type: end_type(event), no_end: false}
    )
    |> also(seq, event.sequence)
  end

  defp end_type(%{type: @prefix <> "runtime.tool_failed"}), do: :failed
  defp end_type(%{type: @prefix <> "runtime.tool_denied"}), do: :denied
  defp end_type(%{type: @prefix <> "runtime.tool_finished"}), do: :finished

  # Runs of allowed connections to one host with nothing between them read as one row.
  # A denied connection is never folded away, a request refused before it reached a tool
  # included: it is no tool invocation, and its item holds no tool. Tool invocations group
  # only with calls to the same tool, so a group says whose calls it holds.
  defp standalone(state, event) do
    open_calls = map_size(state.open_tools)
    previous = state.order |> List.first() |> then(&(&1 && state.items[&1]))

    if event[:decision] == "allowed" and groups_with?(previous, event, open_calls) do
      state
      |> update_item(previous.seq, fn item ->
        %{
          item
          | kind: :connection_group,
            inner:
              if(item.inner_count < @max_inner,
                do: [event.sequence | item.inner],
                else: item.inner
              ),
            inner_count: item.inner_count + 1,
            last_at: event.time
        }
      end)
      |> also(previous.seq, event.sequence)
    else
      push(state, :connection, event, %{
        open_calls: open_calls,
        host: event[:host],
        port: event[:port],
        tool: if(Runs.tool_invocation?(event[:tool], event[:decision]), do: event[:tool]),
        decision: event[:decision],
        inner: [event.sequence],
        inner_count: 1,
        first_at: event.time,
        last_at: event.time
      })
    end
  end

  defp groups_with?(%{kind: kind, decision: "allowed"} = item, event, open_calls)
       when kind in [:connection, :connection_group] do
    item.host == event[:host] and item.port == event[:port] and item[:tool] == event[:tool] and
      item.open_calls == open_calls
  end

  defp groups_with?(_item, _event, _open_calls), do: false

  defp push(state, kind, event, extra \\ %{}) do
    lane = lane_of(state, kind, event)

    rails =
      [{0, :main} | for({rail, index} <- state.rail_lanes, do: {rail, state.lanes[index].color})]
      |> Enum.sort()

    item =
      Map.merge(
        %{
          seq: event.sequence,
          kind: kind,
          at: event[:time],
          end_seq: nil,
          no_end: false,
          inner: [],
          inner_count: 0,
          denied_inside: false,
          start_seq: nil,
          result_seq: nil,
          started_seq: nil,
          previous_seq: nil,
          session_seq: nil,
          session: event[:session],
          lane: lane,
          open_rails: rails,
          opens: false,
          closes: false,
          open_calls: 0,
          # Who is said in words when the rail cannot say it.
          who:
            kind in [:subagent_started, :subagent_finished] or lane.overflow or
              lane[:unknown] == true
        },
        extra
      )

    %{
      state
      | items: Map.put(state.items, event.sequence, item),
        order: [event.sequence | state.order],
        by_seq: Map.put(state.by_seq, event.sequence, event.sequence),
        session_items: state.session_items + if(session_kind?(kind), do: 1, else: 0)
    }
  end

  defp update_item(state, seq, fun), do: %{state | items: Map.update!(state.items, seq, fun)}
  defp also(state, item_seq, seq), do: %{state | by_seq: Map.put(state.by_seq, seq, item_seq)}

  defp lane_of(_state, kind, _event) when kind in @run_kinds, do: @main

  defp lane_of(state, _kind, event) do
    case event[:agent_id] do
      nil ->
        @main

      agent_id ->
        case state.open_lanes[agent_id] do
          nil ->
            # An agent whose lane is closed, or the record opened none for: the item says
            # who in words.
            Map.merge(
              %{
                index: nil,
                id: agent_id,
                type: event[:agent_type],
                kind: nil,
                rail: shared_rail(state),
                color: :main,
                overflow: false,
                unknown: true
              },
              kind_of(state, agent_id)
            )

          index ->
            lane = state.lanes[index]
            lane = if lane.overflow, do: %{lane | rail: shared_rail(state)}, else: lane
            Map.take(lane, [:index, :id, :type, :kind, :nth, :rail, :color, :overflow])
        end
    end
  end

  # The kind and `nth` of the agent with this id, none for an agent the record opened no
  # lane for.
  defp kind_of(state, agent_id) do
    case state.lane_by_id[agent_id] do
      nil -> %{}
      index -> Map.take(state.lanes[index], [:kind, :nth])
    end
  end

  # Agents without a rail of their own sit on the last rail while it is drawn, else on main.
  defp shared_rail(state),
    do: if(is_map_key(state.rail_lanes, @max_rails - 1), do: @max_rails - 1, else: 0)

  defp finish_item(item, first?, last?, alive?) do
    rails =
      for {rail, color} <- item.open_rails do
        part =
          cond do
            item.opens and rail == item.lane.rail -> :from
            item.closes and rail == item.lane.rail -> :to
            last? and alive? -> :live
            rail != 0 -> :through
            first? -> :from
            last? -> :to
            true -> :through
          end

        %{rail: rail, color: color, part: part}
      end

    inner = Enum.reverse(item.inner)

    tool_state =
      cond do
        item.kind != :tool -> nil
        item.end_seq -> :ended
        item.no_end or not alive? -> :no_end
        true -> :open
      end

    load =
      case item.kind do
        kind when kind in [:connection, :connection_group] ->
          inner

        _ ->
          [item.seq | inner] ++
            List.wrap(item.end_seq) ++
            List.wrap(item.start_seq) ++
            List.wrap(item.result_seq) ++
            List.wrap(item.started_seq) ++
            List.wrap(item.previous_seq) ++ List.wrap(item.session_seq)
      end

    item
    |> Map.drop([:open_rails, :opens, :closes, :no_end])
    |> Map.merge(%{
      inner: inner,
      seqs: load |> Enum.uniq() |> Enum.sort(),
      rails: rails,
      tool_state: tool_state,
      link: if(item.opens or item.closes, do: %{rail: item.lane.rail, color: item.lane.color})
    })
  end

  defp session_kind?(kind),
    do:
      kind not in [
        :thinking,
        :run_started,
        :policy_applied,
        :run_exited,
        :run_refused,
        :connection,
        :connection_group
      ]

  ## Background tasks

  # The contract's rule: a task is running from the first list that names it until the
  # first later list that leaves it out. So what is outstanding is the last list given,
  # and each of its tasks keeps the sequence it was first listed at, and its time.
  defp background(state, %{background_tasks: tasks} = event) when is_list(tasks) do
    known = Map.new(state.tasks, &{&1.id, {&1.listed_at, &1[:listed_time]}})

    listed =
      for task <- Enum.take(tasks, @max_listed), is_map(task), id = task_id(task) do
        {listed_at, listed_time} = Map.get(known, id, {event.sequence, event[:time]})

        %{
          id: id,
          type: string(task, "type"),
          status: string(task, "status"),
          what: task_what(task),
          listed_at: listed_at,
          listed_time: listed_time
        }
      end

    %{state | tasks: Enum.uniq_by(listed, & &1.id)}
  end

  defp background(state, _event), do: state

  ## The run's start

  # A session's start is kept as the one to show, and the run's start item, when there is
  # one, links to it: the item changes, so a page that shows it builds it again. Events come
  # in sequence order, so a bare start replaces nothing that a start before it set, and a
  # start that is not bare replaces every one before it (`Apiary.Runs.Fold`).
  defp run_started(%{session_seq: seq} = state, %{type: @prefix <> @session_started, bare: true})
       when not is_nil(seq),
       do: state

  defp run_started(state, %{type: @prefix <> @session_started, sequence: sequence}) do
    state = %{state | session_seq: sequence}

    case state.run_started_seq do
      nil -> state
      seq -> update_item(state, seq, &%{&1 | session_seq: sequence})
    end
  end

  defp run_started(state, _event), do: state

  defp task_id(task) do
    case task["id"] do
      id when is_binary(id) and id != "" -> bound(id, 64)
      id when is_integer(id) -> Integer.to_string(id)
      _ -> nil
    end
  end

  defp task_what(task) do
    string(task, "what") || string(task, "command") || string(task, "agent_type") ||
      string(task, "subagent_type") || string(task, "description")
  end

  defp outstanding(state) do
    tasks = Enum.sort_by(state.tasks, &{&1.listed_at, &1.id})
    %{tasks: Enum.take(tasks, @max_tasks), count: length(tasks)}
  end

  ## Items

  @doc """
  The full items of `light` items, from `events`, a map of sequence to the slim event
  (see `slim/2`). An item whose first event is missing is left out. A light item's
  `:part`, which the Transcript sets on a call drawn apart from its result
  (`ApiaryWeb.TranscriptComponents.lines/2`), is kept, and so are the `:sub` and `:group`
  of its subagents' groups (`ApiaryWeb.TranscriptComponents.arrange/4`).

  `full:` is a list of item sequences whose events were read with the larger cap.

  `run:` is the run: a paused end of a run that is `completed` is the end of a completed
  run, with no reason.
  """
  def build(light, events, opts \\ []) when is_list(light) do
    full = opts |> Keyword.get(:full, []) |> MapSet.new()

    for item <- light, event = events[first_sequence(item)], is_map(event) do
      limit = if item.seq in full, do: @full_limit, else: @well_limit

      item
      |> Map.take([
        :seq,
        :kind,
        :lane,
        :rails,
        :link,
        :who,
        :open_calls,
        :end_seq,
        :tool_state,
        :part,
        :sub,
        :group
      ])
      |> Map.merge(%{
        id: "e-#{item.seq}",
        sequence: item.seq,
        time: event.time,
        full: item.seq in full,
        line: event[:line],
        session: event[:session]
      })
      |> Map.merge(body(item, event, events, limit))
      |> settled(opts[:run])
    end
  end

  defp first_sequence(%{seq: seq}), do: seq

  # The end of a run that paused after it pushed its questions or a proposal, which ended
  # completed (`Apiary.Runs.Fold.settle/1`), reads as a completed run's end, with no
  # reason. A run that paused and is continued keeps its paused end.
  defp settled(%{kind: :run_exited, state: "paused"} = item, %{state: "completed"}),
    do: Map.merge(item, %{state: "completed", reason: nil})

  # The end of a run whose exit the fold refused for its `must_understand` reads as the run
  # ended, failed with `batch_refused`, with nothing the exit said (`Apiary.Runs.Fold`). A
  # gateway's exit that says so itself keeps what it said.
  defp settled(%{kind: :run_exited, state: "failed", reason: "batch_refused"} = item, _run),
    do: item

  defp settled(%{kind: :run_exited} = item, %{exit_reason: "batch_refused"}) do
    Map.merge(item, %{
      state: "failed",
      reason: "batch_refused",
      exit_code: nil,
      signal: nil,
      duration_ms: nil
    })
  end

  # The end of a run that completed and ended failed, as its agent ended it with the
  # verdict `escalate` (`Apiary.Runs.Run.escalated_end?/1`), reads as a failed run's end, with
  # the first point of that verdict where the run has it loaded (`Apiary.Runs.Record`).
  defp settled(%{kind: :run_exited, state: "completed"} = item, run) do
    if Apiary.Runs.Run.escalated_end?(run),
      do:
        Map.merge(item, %{
          state: "failed",
          escalate_point: Map.get(run, :escalate_point),
          escalate_variables: Map.get(run, :escalate_variables)
        }),
      else: item
  end

  defp settled(item, _run), do: item

  @doc "The sequences `build/3` needs for these light items: at most #{@max_inner + 2} each."
  def needed(light), do: light |> Enum.flat_map(& &1.seqs) |> Enum.uniq()

  # The host and the wall are the run's start's; the runtime and its version are those of
  # the session's start it shows (`run_started/2`), nil before a session started.
  defp body(%{kind: :run_started} = item, event, events, _limit) do
    session = (item.session_seq && events[item.session_seq]) || %{}

    event
    |> Map.take([:host, :wall])
    |> Map.merge(%{runtime: session[:runtime], runtime_version: session[:runtime_version]})
  end

  defp body(%{kind: :policy_applied} = item, event, events, _limit) do
    previous = item[:previous_seq] && events[item.previous_seq]

    %{
      mode: event.mode,
      source: event.source,
      digest: event[:run_configuration],
      allowed_hosts: event.allow_count || 0,
      denied_hosts: event.deny_count || 0,
      terminated: event.terminated || [],
      terminated_count: event.terminated_count || 0,
      tools:
        for(
          tool <- event.tools || [],
          do: %{
            name: tool["name"],
            argument: tool["argument"],
            argument_shown:
              tool["argument"] && bound_codepoints(tool["argument"], @shown_argument),
            hosts: tool["hosts"]
          }
        ),
      again: is_integer(item[:previous_seq]),
      previous_seq: item[:previous_seq],
      previous_at: is_map(previous) && previous[:time],
      previous_digest: is_map(previous) && previous[:run_configuration],
      was_mode: if(is_map(previous) and previous.mode != event.mode, do: previous.mode),
      delta: if(is_map(previous), do: delta(previous, event))
    }
  end

  defp body(%{kind: :session_started}, event, _events, _limit),
    do: Map.take(event, [:model, :source, :cwd])

  defp body(%{kind: :prompt}, event, _events, limit), do: text(event, limit)

  defp body(%{kind: :tool} = item, event, events, limit) do
    # An item made of an end alone has no start: the one event is both.
    started = item[:start_seq] && events[item.start_seq]
    source = started || event
    ended = if item.end_seq, do: events[item.end_seq]
    result = item[:result_seq] && events[item.result_seq]

    status =
      cond do
        is_nil(ended) and item.tool_state == :open -> :open
        is_nil(ended) -> :no_end
        failed?(ended) -> :failed
        denied?(ended) -> :denied
        true -> :finished
      end

    connections =
      for seq <- item.inner, egress = events[seq], is_map(egress), do: connection(egress)

    %{
      tool: source.tool || (ended && ended.tool) || gettext("tool"),
      summary: source.summary || (ended && ended.summary),
      status: status,
      interrupted: status == :failed and ended.interrupted == true,
      duration_ms: call_ms(started, ended, status),
      in_background: source.in_background == true,
      connections: connections,
      connections_count: item.inner_count,
      denied_inside: item.denied_inside,
      wells: wells(source, ended, status, limit),
      # The tool line's place in the session's output: the start's when it was read from
      # the output, else the denial's, else the result's.
      line:
        Enum.find_value([source, status == :denied && ended, result, ended], fn
          %{line: line} when is_integer(line) -> line
          _ -> nil
        end),
      reason: if(status == :denied, do: ended.text),
      error: if(status == :failed, do: ended.error),
      error_bytes: if(status == :failed, do: ended.error_bytes),
      result: result_of(result, limit),
      # A run recorded before the runtime reported a call's result: what the tool returned,
      # as JSON, for the Transcript to show in its place.
      response:
        if(is_nil(result) and status == :finished,
          do: response_of(ended, limit)
        )
    }
  end

  defp body(%{kind: kind}, event, _events, limit) when kind in [:text, :thinking] do
    event
    |> text(limit)
    |> Map.merge(%{
      truncated: event.truncated == true,
      first_line: first_line(event.text)
    })
  end

  defp body(%{kind: kind} = item, event, events, limit)
       when kind in [:subagent_started, :subagent_finished] do
    started = item.started_seq && events[item.started_seq]
    # For a start that heads its subagent's lines in the Transcript, the body reads the
    # finish event too.
    finished = get_in(item, [:sub, :finished_seq]) |> then(&(&1 && events[&1]))

    %{
      agent_id: event.agent_id,
      agent_type: event.agent_type,
      # The lane's length, from the two events' times.
      duration_ms:
        cond do
          started -> DateTime.diff(event.time, started.time, :millisecond)
          is_map(finished) -> DateTime.diff(finished.time, event.time, :millisecond)
          true -> nil
        end
    }
    |> Map.merge(
      cond do
        kind == :subagent_finished -> text(event, limit)
        is_map(finished) -> text(finished, limit)
        true -> %{}
      end
    )
  end

  defp body(%{kind: :notification}, event, _events, _limit),
    do: %{notification_kind: event.kind, message: event.text && bound(event.text, @summary_limit)}

  defp body(%{kind: :turn_finished}, event, _events, limit), do: text(event, limit)

  defp body(%{kind: :turn_failed}, event, _events, limit) do
    %{
      error: event.error && bound(event.error, @summary_limit),
      message: event.text && bound(event.text, @summary_limit),
      wells:
        List.wrap(
          well(
            gettext("details"),
            :text,
            event.details,
            event.details_bytes,
            event.details_lines,
            limit,
            :error
          )
        )
    }
  end

  defp body(%{kind: :result}, event, _events, limit) do
    event
    |> Map.take([:outcome, :turns, :duration_ms, :cost_usd])
    |> Map.merge(text(event, limit))
  end

  defp body(%{kind: :session_ended}, event, _events, _limit), do: %{reason: event.reason}

  # The state the exit's `state` and `reason` mean (`Apiary.Runs.Fold.exit_state/2`), which
  # the item's mark and words follow.
  defp body(%{kind: :run_exited}, event, _events, _limit) do
    event
    |> Map.take([:exit_code, :signal, :reason, :duration_ms])
    |> Map.put(:state, Fold.exit_state(event.state, event.reason))
  end

  defp body(%{kind: :run_refused}, event, _events, _limit), do: %{code: event.code}

  defp body(%{kind: :connection}, event, _events, _limit), do: %{connection: connection(event)}

  defp body(%{kind: :connection_group} = item, event, events, _limit) do
    %{
      host: event.host || gettext("n/a"),
      tool: event.tool,
      port: event.port,
      connections:
        for(seq <- item.inner, egress = events[seq], is_map(egress), do: connection(egress)),
      connections_count: item.inner_count,
      first_at: item.first_at,
      last_at: item.last_at
    }
  end

  @doc """
  What a reload changed in the allow list and in the deny list, from the two events alone:
  `%{added:, removed:, added_count:, removed_count:, deny_added:, deny_removed:,
  deny_added_count:, deny_removed_count:}`, the hosts at most #{@max_delta} each side. nil
  when either event listed more hosts than were read (#{@max_allow}) in either list: half
  a list says nothing of what was added.
  """
  def delta(previous, event) do
    with {:ok, allow} <- list_delta(previous, event, :allow, :allow_count),
         {:ok, deny} <- list_delta(previous, event, :deny, :deny_count) do
      Map.merge(allow, %{
        deny_added: deny.added,
        deny_removed: deny.removed,
        deny_added_count: deny.added_count,
        deny_removed_count: deny.removed_count
      })
    else
      :unread -> nil
    end
  end

  defp list_delta(previous, event, key, count) do
    before = previous[key] || []
    now = event[key] || []

    if (previous[count] || 0) > length(before) or (event[count] || 0) > length(now) do
      :unread
    else
      added = Enum.uniq(now -- before)
      removed = Enum.uniq(before -- now)

      {:ok,
       %{
         added: Enum.take(added, @max_delta),
         removed: Enum.take(removed, @max_delta),
         added_count: length(added),
         removed_count: length(removed)
       }}
    end
  end

  @doc """
  One slim egress event as the connection row reads it. `tool` names the tool whose host
  the request was for, and is nil when the event names none; the request is a tool
  invocation when it was also allowed (`Apiary.Runs.tool_invocation?/2`). `status` is what
  the host or the tool answered and `request_id` the proxy's id of the request, when the
  event says.
  """
  def connection(event) do
    %{
      sequence: event.sequence,
      at: event.time,
      host: event.host || gettext("n/a"),
      tool: event.tool,
      status: if(event.status in 100..599, do: event.status),
      request_id: event.request_id,
      port: event.port,
      method: event.method,
      request_method: event.request_method,
      path: event.path || "",
      decision: event.decision,
      rule: event.rule,
      path_rule: event.path_rule,
      credential: event.credential,
      outcome: event.outcome,
      mode: event.mode
    }
  end

  # How long a call took: what its end reports, else the time between its two events. A
  # denied call never ran.
  defp call_ms(_started, %{duration_ms: ms}, _status) when is_integer(ms), do: ms

  defp call_ms(%{time: from}, %{time: to}, status) when status in [:finished, :failed],
    do: max(DateTime.diff(to, from, :millisecond), 0)

  defp call_ms(_started, _ended, _status), do: nil

  defp failed?(%{type: type}), do: type == @prefix <> "runtime.tool_failed"
  defp denied?(%{type: type}), do: type == @prefix <> "runtime.tool_denied"

  # The content the runtime gave the model, as the Transcript shows it: the text, cut at
  # `limit`, how many lines and bytes it has whole, and whether the session cut it at
  # 64 KiB. Nil without a result, or with an empty one.
  defp result_of(%{content: content} = result, limit) when is_binary(content) do
    {shown, cut?} = cap(content, limit)
    bytes = result.content_bytes || byte_size(content)

    %{
      text: shown,
      bytes: bytes,
      lines: result.content_lines || lines(content),
      cut: cut? or bytes > byte_size(shown),
      truncated: result.truncated == true,
      line: result.line
    }
  end

  defp result_of(_result, _limit), do: nil

  defp response_of(%{} = ended, limit) do
    {text, bytes} =
      cond do
        is_binary(ended.response_json) -> {ended.response_json, ended.response_json_bytes}
        is_binary(ended.response) -> {ended.response, ended.response_bytes}
        is_binary(ended.stdout) -> {ended.stdout, ended.stdout_bytes}
        true -> {nil, nil}
      end

    if text do
      {shown, cut?} = cap(text, limit)
      bytes = bytes || byte_size(text)
      %{text: shown, bytes: bytes, lines: lines(text), cut: cut? or bytes > byte_size(shown)}
    end
  end

  @markdown_marks ~r/\A(?:\s{0,3}(?:[#]{1,6}\s+|>\s?|[-*+]\s+|\d{1,9}[.)]\s+))+/u

  @doc """
  The first line of a text that has words, without its Markdown marks: a heading's `#`,
  a quote's `>`, a list's bullet or number, emphasis, code and a link's address. One
  line, at most #{400} characters; nil for a text with none.
  """
  def first_line(text) when is_binary(text) do
    text
    |> String.split(["\r\n", "\n", "\r"])
    |> Enum.find_value(fn line ->
      plain =
        line
        |> String.replace(@markdown_marks, "")
        |> String.replace(~r/!?\[([^\]]*)\]\([^)]*\)/u, "\\1")
        |> String.replace(~r/(\*\*|__|~~|`)/u, "")
        |> String.replace(~r/(?<![\w*])[*_](?=\S)|(?<=\S)[*_](?![\w*])/u, "")
        |> String.trim()

      if plain != "", do: bound(plain, @summary_limit)
    end)
  end

  def first_line(_text), do: nil

  defp wells(source, ended, status, limit) do
    input = well(gettext("input"), :json, source.input, source.input_bytes, nil, limit)

    result =
      case status do
        :failed ->
          [
            well(
              gettext("error"),
              :text,
              ended.error,
              ended.error_bytes,
              ended.error_lines,
              limit,
              :error
            )
          ]

        :finished ->
          [
            well(
              gettext("response"),
              :text,
              ended.response,
              ended.response_bytes,
              ended.response_lines,
              limit
            ),
            well("stdout", :text, ended.stdout, ended.stdout_bytes, ended.stdout_lines, limit),
            well(
              "stderr",
              :text,
              ended.stderr,
              ended.stderr_bytes,
              ended.stderr_lines,
              limit,
              :error
            ),
            well(
              gettext("response"),
              :json,
              ended.response_json,
              ended.response_json_bytes,
              nil,
              limit
            )
          ]

        _open ->
          []
      end

    Enum.reject([input | result], &is_nil/1)
  end

  defp well(label, format, text, bytes, lines, limit, tone \\ nil)
  defp well(_label, _format, nil, _bytes, _lines, _limit, _tone), do: nil
  defp well(_label, _format, "", _bytes, _lines, _limit, _tone), do: nil

  defp well(label, format, text, bytes, lines, limit, tone) do
    {shown, cut?} = cap(text, limit)
    bytes = bytes || byte_size(text)

    %{
      label: label,
      format: format,
      text: shown,
      bytes: bytes,
      lines: if(format == :text, do: lines),
      cut: cut? or bytes > byte_size(shown),
      tone: tone
    }
  end

  defp text(%{text: text} = event, limit) when is_binary(text) and text != "" do
    {shown, cut?} = cap(text, limit)
    bytes = event[:text_bytes] || byte_size(text)
    %{text: shown, text_bytes: bytes, text_cut: cut? or bytes > byte_size(shown)}
  end

  defp text(_event, _limit), do: %{text: nil, text_bytes: 0, text_cut: false}

  @doc "Cuts `text` at `limit` bytes without splitting a character. `{shown, cut?}`."
  def cap(text, limit) when byte_size(text) <= limit, do: {text, false}
  def cap(text, limit), do: {text |> binary_part(0, limit) |> whole_characters(3), true}

  defp whole_characters(binary, 0), do: binary

  defp whole_characters(binary, tries) do
    if String.valid?(binary) or byte_size(binary) == 0,
      do: binary,
      else: whole_characters(binary_part(binary, 0, byte_size(binary) - 1), tries - 1)
  end

  ## Slim events

  @slim_keys ~w(sequence type time tool agent_id agent_type runtime runtime_version host wall
    mode source model cwd kind outcome reason state code signal method request_method path decision rule
    path_rule credential request_id port exit_code duration_ms turns status line session cost_usd interrupted in_background truncated allow
    allow_count allow_first allow_first_count credentials deny deny_count run_configuration terminated terminated_count tools summary text
    text_bytes error error_bytes error_lines details details_bytes details_lines input input_bytes response response_bytes response_lines stdout stdout_bytes
    stdout_lines stderr stderr_bytes stderr_lines response_json response_json_bytes content content_bytes content_lines)a

  @doc "The keys of a slim event."
  def slim_keys, do: @slim_keys

  @doc """
  A whole event (`%{sequence, type, time, data}`) as a slim one: the shape the query of
  `Apiary.Runs.Record` answers, every payload cut at `limit` characters. For events that
  are already in memory, and the statement of what that query must answer.

  The input leaves out a `content` that is a cut copy of the input's `message`: a string
  that ends in `…` and whose text before the `…` starts `message`. Claude Code adds that
  copy to the input of a SendMessage call; the whole text is in `message`.
  """
  def slim(%{data: data} = event, limit \\ @well_limit) do
    data = if is_map(data), do: data, else: %{}
    input = if is_map(data["input"]), do: data["input"], else: %{}
    response = data["response"]

    body =
      case event.type do
        @prefix <> "runtime.prompt_submitted" -> data["prompt"]
        @prefix <> "runtime.result" -> data["result"]
        @prefix <> "runtime.text" -> data["text"]
        _ -> data["message"]
      end

    plain =
      cond do
        is_binary(response) ->
          response

        is_map(response) and is_map(response["file"]) and is_binary(response["file"]["content"]) ->
          response["file"]["content"]

        true ->
          nil
      end

    stdout = is_map(response) && is_binary(response["stdout"]) && response["stdout"]
    stderr = is_map(response) && is_binary(response["stderr"]) && response["stderr"]
    shown? = Enum.any?([plain, stdout, stderr], &(is_binary(&1) and &1 != ""))

    json =
      if not is_nil(response) and not is_binary(response) and not shown? and response != %{},
        do: Jason.encode!(response, pretty: true)

    terminated = if is_list(data["terminated"]), do: data["terminated"], else: []

    Map.new(@slim_keys, &{&1, nil})
    |> Map.merge(%{sequence: event.sequence, type: event.type, time: event.time})
    |> Map.merge(
      for key <-
            ~w(tool agent_id agent_type runtime runtime_version host wall mode source model
            cwd kind outcome reason state code signal method request_method path decision rule
            path_rule credential request_id),
          into: %{} do
        {String.to_existing_atom(key), string(data, key)}
      end
    )
    |> Map.merge(
      for key <- ~w(port exit_code duration_ms turns status line session)a,
          into: %{},
          do: {key, integer(data, Atom.to_string(key))}
    )
    |> Map.merge(%{
      cost_usd: if(is_number(data["cost_usd"]), do: data["cost_usd"]),
      interrupted: data["interrupted"] == true,
      truncated: data["truncated"] == true,
      in_background: input["run_in_background"] == true,
      allow: hosts(data["allow"]),
      allow_count: if(is_list(data["allow"]), do: length(data["allow"]), else: 0),
      allow_first: hosts(data["allow_first"]),
      allow_first_count:
        if(is_list(data["allow_first"]), do: length(data["allow_first"]), else: 0),
      deny: hosts(data["deny"]),
      deny_count: if(is_list(data["deny"]), do: length(data["deny"]), else: 0),
      credentials:
        if(event.type == @prefix <> "run.policy_applied",
          do: named_hosts(data["credentials"], true),
          else: []
        ),
      run_configuration: string(data, "run_configuration"),
      terminated:
        terminated |> Enum.filter(&is_binary/1) |> Enum.take(5) |> Enum.map(&bound(&1, 120)),
      terminated_count: length(terminated),
      tools:
        if(event.type == @prefix <> "run.policy_applied",
          do: named_hosts(data["tools"]),
          else: []
        ),
      summary: tool_summary(data["summary"])
    })
    |> Map.merge(slim_text(:text, body, limit, false))
    |> Map.merge(slim_text(:error, data["error"], limit, true))
    |> Map.merge(slim_text(:details, data["details"], limit, true))
    |> Map.merge(
      slim_text(
        :input,
        if(input != %{}, do: input |> without_preview() |> Jason.encode!(pretty: true)),
        limit,
        false
      )
    )
    |> Map.merge(slim_text(:response, plain, limit, true))
    |> Map.merge(slim_text(:stdout, stdout || nil, limit, true))
    |> Map.merge(slim_text(:stderr, stderr || nil, limit, true))
    |> Map.merge(slim_text(:response_json, json, limit, false))
    |> Map.merge(slim_text(:content, content_text(data["content"]), limit, true))
    |> egress_host()
  end

  @doc false
  # An egress event's host as its connection keeps it (`Apiary.Runs.Fold.host/1`): at most
  # 255 bytes, and a longer one its first 252 bytes, cut on a character boundary, then
  # "…", so a long host reads the same in the timeline as on its connection's row. Any
  # other event's is as it is.
  def egress_host(%{type: @prefix <> "run.egress", host: host} = event) when is_binary(host),
    do: %{event | host: Fold.host(host)}

  def egress_host(event), do: event

  defp slim_text(key, text, limit, lines?) when is_binary(text) and text != "" do
    base = %{key => String.slice(text, 0, limit), :"#{key}_bytes" => byte_size(text)}
    if lines?, do: Map.put(base, :"#{key}_lines", lines(text)), else: base
  end

  defp slim_text(_key, _text, _limit, _lines?), do: %{}

  defp lines(text) do
    breaks = text |> :binary.matches("\n") |> length()
    if String.ends_with?(text, "\n"), do: breaks, else: breaks + 1
  end

  # An input without a `content` that is a cut copy of its `message` (`slim/2`). Byte
  # prefixes, as the query's `starts_with/2` compares them.
  defp without_preview(%{"content" => content, "message" => message} = input)
       when is_binary(content) and is_binary(message) do
    cut = byte_size(content) - byte_size("…")

    if String.ends_with?(content, "…") and
         String.starts_with?(message, binary_part(content, 0, cut)),
       do: Map.delete(input, "content"),
       else: input
  end

  defp without_preview(input), do: input

  @doc """
  The one-line summary of a tool call: the first line of the event's `summary`, the one
  member of the input that Forager's descriptor chose for the tool, copied, never
  rewritten. Nil without one, as for a call recorded before Forager sent summaries: the
  call shows its tool alone. No tool's name changes what is read.
  """
  def tool_summary(summary) when is_binary(summary) do
    case summary |> String.split(["\r\n", "\n", "\r"], parts: 2) |> hd() |> String.trim() do
      "" -> nil
      line -> bound(line, @summary_limit)
    end
  end

  def tool_summary(_summary), do: nil

  @doc """
  The content of a `runtime.tool_result` as text: a string as it is; an array of blocks as
  the `text` of each text block, and `[type]` for any other block, one per line. Nil for
  anything else.
  """
  def content_text(content) when is_binary(content), do: content

  def content_text(content) when is_list(content) do
    content
    |> Enum.map(fn
      %{"type" => "text", "text" => text} when is_binary(text) -> text
      %{"type" => type} when is_binary(type) -> "[" <> String.slice(type, 0, 40) <> "]"
      _ -> "[?]"
    end)
    |> Enum.join("\n")
  end

  def content_text(_content), do: nil

  ## Reading untrusted data

  # The allow or deny list of a policy applied event, bounded like everything Forager sends.
  defp hosts(list) when is_list(list) do
    # Cut as the query cuts them (`left(v, 255)`), so a delta is the same either way.
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.take(@max_allow)
    |> Enum.map(&String.slice(&1, 0, 255))
  end

  defp hosts(_other), do: []

  # The tools or credentials of a policy applied event as the query reads them: the first
  # twenty objects with a string name, each `%{"name", "argument", "hosts"}`, the name cut
  # at 120 characters, the argument at 256 code points with `…` (nil when there is none)
  # and the first ten string hosts at 255. With `purpose?`, a credential's, also
  # `"purpose"`: `harness` where the entry says so, else `work`.
  defp named_hosts(list, purpose? \\ false)

  defp named_hosts(list, purpose?) when is_list(list) do
    for item <- list, is_map(item), is_binary(item["name"]) do
      hosts = if is_list(item["hosts"]), do: item["hosts"], else: []

      %{
        "name" => String.slice(item["name"], 0, 120),
        "argument" =>
          case item["argument"] do
            argument when is_binary(argument) and argument != "" ->
              bound_codepoints(argument, @max_argument)

            _ ->
              nil
          end,
        "hosts" =>
          hosts
          |> Enum.filter(&is_binary/1)
          |> Enum.take(10)
          |> Enum.map(&String.slice(&1, 0, 255))
      }
      |> then(fn read ->
        if purpose?,
          do:
            Map.put(
              read,
              "purpose",
              if(item["purpose"] == "harness", do: "harness", else: "work")
            ),
          else: read
      end)
    end
    |> Enum.take(20)
  end

  defp named_hosts(_other, _purpose?), do: []

  defp string(data, key) when is_map(data) do
    case data[key] do
      value when is_binary(value) and value != "" -> String.slice(value, 0, @summary_limit)
      _ -> nil
    end
  end

  defp string(_data, _key), do: nil

  defp integer(data, key) do
    case data[key] do
      value when is_integer(value) -> value
      _ -> nil
    end
  end

  defp bound(value, limit) do
    if String.length(value) > limit, do: String.slice(value, 0, limit) <> "…", else: value
  end

  # Cut at `limit` code points, as the database's `left/2` counts, with `…` when cut.
  defp bound_codepoints(value, limit) do
    case skip_codepoints(value, limit) do
      "" -> value
      rest -> binary_part(value, 0, byte_size(value) - byte_size(rest)) <> "…"
    end
  end

  defp skip_codepoints(rest, 0), do: rest
  defp skip_codepoints(<<_::utf8, rest::binary>>, n), do: skip_codepoints(rest, n - 1)
  defp skip_codepoints(<<_, rest::binary>>, n), do: skip_codepoints(rest, n - 1)
  defp skip_codepoints(<<>>, _n), do: <<>>
end

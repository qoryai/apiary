defmodule Apiary.Runs.Record.TimelineTest do
  use ExUnit.Case, async: true

  alias Apiary.Kinds.Runtimes
  alias Apiary.Runs.Record.Timeline

  @t0 ~U[2026-09-16 12:00:00.000000Z]

  defp at(seconds), do: DateTime.add(@t0, round(seconds * 1000), :millisecond)

  # A full event; the light form the index reads is made from it the way the query does.
  defp event(sequence, type, data \\ %{}) do
    %{sequence: sequence, type: "dev.qory." <> type, time: at(sequence), data: data}
  end

  defp light(events) do
    for %{data: data} = event <- events do
      %{
        sequence: event.sequence,
        type: event.type,
        time: event.time,
        tool_use_id: data["tool_use_id"],
        agent_id: data["agent_id"],
        agent_type: data["agent_type"],
        bare: data["bare"] == true,
        runtime: if(String.ends_with?(event.type, "session.started"), do: data["runtime"]),
        session: data["session"],
        host: data["host"],
        port: data["port"] && to_string(data["port"]),
        decision: data["decision"],
        tool: data["tool"],
        background_tasks: data["background_tasks"],
        text_kind: text_kind(event.type, data)
      }
    end
  end

  # As the light query reads it: "empty" for a text event without text, "prompt" for a
  # user's text, else its kind.
  defp text_kind("dev.qory.runtime.text", data) do
    cond do
      data["text"] in [nil, ""] -> "empty"
      data["role"] == "user" -> "prompt"
      true -> data["kind"]
    end
  end

  defp text_kind(_type, _data), do: nil

  defp index(events, opts \\ []), do: events |> light() |> Timeline.index(opts)

  defp build(events, opts \\ []) do
    index = index(events)
    limit = if opts[:full], do: Timeline.full_limit(), else: Timeline.well_limit()
    Timeline.build(index.items, Map.new(events, &{&1.sequence, Timeline.slim(&1, limit)}), opts)
  end

  defp egress(sequence, extra \\ %{}) do
    event(
      sequence,
      "run.egress",
      Map.merge(
        %{
          "host" => "api.example",
          "port" => 443,
          "method" => "CONNECT",
          "decision" => "allowed",
          "outcome" => "connected",
          "mode" => "enforce",
          "rule" => "api.example"
        },
        extra
      )
    )
  end

  defp tool(sequence, phase, id, extra \\ %{}) do
    event(
      sequence,
      "runtime.tool_" <> phase,
      Map.merge(%{"tool" => "Bash", "tool_use_id" => id}, extra)
    )
  end

  defp subagent(sequence, phase, id, type, extra \\ %{}) do
    event(
      sequence,
      "runtime.subagent_" <> phase,
      Map.merge(%{"agent_id" => id, "agent_type" => type}, extra)
    )
  end

  describe "index/2: items" do
    test "heartbeats, log chunks, resizes, the ping and unknown types are not items" do
      index =
        index([
          event(1, "ping"),
          event(2, "run.started"),
          event(3, "run.log", %{"stream" => "stdout", "bytes" => ""}),
          event(4, "run.heartbeat"),
          event(5, "something.unheard_of"),
          event(6, "runtime.prompt_submitted", %{"prompt" => "hello"}),
          event(7, "run.resized", %{"cols" => 100, "rows" => 30})
        ])

      assert Enum.map(index.items, &{&1.seq, &1.kind}) == [{2, :run_started}, {6, :prompt}]
      assert Timeline.kind("dev.qory.run.resized") == nil
      assert index.session_items == 1
      assert index.hook_events == 1
    end

    test "a tool's three events pair up by tool_use_id into one item at the start's sequence" do
      index =
        index([
          tool(1, "started", "a"),
          tool(2, "started", "b"),
          tool(3, "failed", "b"),
          tool(4, "finished", "a")
        ])

      assert [%{seq: 1, end_seq: 4, seqs: [1, 4]}, %{seq: 2, end_seq: 3, seqs: [2, 3]}] =
               index.items

      assert index.by_seq == %{1 => 1, 4 => 1, 2 => 2, 3 => 2}
    end

    test "an item's at is the time of the event at its seq" do
      index =
        index([
          tool(1, "started", "a"),
          tool(2, "finished", "a"),
          tool(3, "finished", "b"),
          tool(4, "started", "b")
        ])

      # The second call's end came first: its item is at the end's sequence and time.
      assert [%{seq: 1, at: first}, %{seq: 3, at: second}] = index.items
      assert first == at(1)
      assert second == at(3)
    end

    test "an end without its start is an item of its own; a start without an end is open only while the run is alive" do
      events = [tool(1, "finished", "lost"), tool(2, "started", "open")]

      assert [
               %{seq: 1, end_seq: 1, tool_state: :ended},
               %{seq: 2, end_seq: nil, tool_state: :open}
             ] =
               index(events, alive: true).items

      assert [%{tool_state: :ended}, %{tool_state: :no_end}] = index(events).items
      assert [%{status: :finished}, %{status: :no_end}] = build(events)
    end

    test "the same call started twice is one item, which its end closes" do
      index =
        index([tool(1, "started", "a"), tool(2, "started", "a"), tool(3, "finished", "a")],
          alive: true
        )

      assert [%{seq: 1, end_seq: 3, tool_state: :ended}] = index.items
      assert index.by_seq == %{1 => 1, 2 => 1, 3 => 1}
    end

    test "a call without an id is an item that is never open" do
      index =
        index([event(1, "runtime.tool_started", %{"tool" => "Bash"}), egress(2)], alive: true)

      assert [%{seq: 1, tool_state: :no_end, inner: []}, %{seq: 2, kind: :connection}] =
               index.items
    end

    test "a call's item has the type of its end, nil while it has none" do
      index =
        index(
          [
            tool(1, "started", "a"),
            tool(2, "started", "b"),
            tool(3, "started", "c"),
            tool(4, "started", "d"),
            tool(5, "finished", "a"),
            tool(6, "failed", "b"),
            event(7, "runtime.tool_denied", %{"tool" => "Bash", "tool_use_id" => "c"})
          ],
          alive: true
        )

      assert [
               %{seq: 1, end_type: :finished},
               %{seq: 2, end_type: :failed},
               %{seq: 3, end_type: :denied},
               %{seq: 4, end_type: nil, tool_state: :open}
             ] = index.items
    end

    test "a call's item has the type of its first end, and no tool" do
      index =
        index([
          tool(1, "started", "a", %{"tool" => "Read"}),
          tool(2, "failed", "a", %{"tool" => "Write"}),
          tool(3, "finished", "a"),
          event(4, "runtime.tool_started", %{"tool" => "Grep"})
        ])

      assert [%{seq: 1, end_type: :failed}, %{seq: 4, end_type: nil}] = index.items
      refute Enum.any?(index.items, &Map.has_key?(&1, :tool))
    end

    test "an end without its start has its type; the start, when it comes, joins it" do
      events = [
        tool(1, "failed", "lost"),
        event(2, "runtime.tool_denied", %{"tool" => "Bash", "tool_use_id" => "never"}),
        tool(3, "finished", "late"),
        tool(4, "started", "late", %{"tool" => "Read"})
      ]

      assert [
               %{seq: 1, end_type: :failed},
               %{seq: 2, end_type: :denied},
               %{seq: 3, end_type: :finished, start_seq: 4}
             ] = index(events).items

      assert [%{status: :failed}, %{status: :denied}, %{status: :finished, tool: "Read"}] =
               build(events)
    end

    test "a call the record ends late has the late end's type" do
      index =
        index([
          tool(1, "started", "t", %{"tool" => "Read"}),
          event(2, "runtime.turn_finished"),
          tool(3, "denied", "t")
        ])

      assert [%{seq: 1, end_type: :denied}, %{seq: 2}] = index.items
    end

    test "a Codex session's start and turn ends count as hook events; its texts and result do not" do
      index =
        index([
          event(1, "session.started", %{"session" => 1, "runtime" => "codex"}),
          event(2, "runtime.started", %{"session" => 1, "line" => 1}),
          text(3, "Done.", %{"session" => 1, "line" => 5}),
          event(4, "runtime.turn_finished", %{"session" => 1, "line" => 9}),
          event(5, "runtime.result", %{"session" => 1, "outcome" => "success"})
        ])

      assert index.hook_events == 2
    end

    test "Claude Code and Codex have hooks, and so has a session that names no runtime" do
      assert Timeline.hooks?("claude") and Timeline.hooks?("codex") and Timeline.hooks?(nil)
    end

    test "a runtime of the catalogue has hooks when its sources list them; another name has none" do
      {:ok, claude} = Runtimes.fetch("claude")

      :ok =
        Runtimes.put_test_list([
          %{claude | name: "hooked", sources: ["hooks"]},
          %{claude | name: "printing", sources: ["output"]}
        ])

      assert Timeline.hooks?("hooked")
      refute Timeline.hooks?("printing")
      refute Timeline.hooks?("aider")
    end

    test "an event of a session whose start is not in the record takes the runtime of the last start" do
      index =
        index([
          event(1, "session.started", %{"runtime" => "aider"}),
          event(2, "runtime.started", %{})
        ])

      assert index.hook_events == 0
    end

    test "runtime.result is the session's but not a hook's" do
      index = index([event(1, "runtime.result", %{"outcome" => "success"})])
      assert index.session_items == 1
      assert index.hook_events == 0
    end
  end

  describe "index/2: connections by sequence" do
    test "inside the one open call, between items when none or several are open" do
      index =
        index([
          egress(1),
          tool(2, "started", "a"),
          egress(3, %{"decision" => "denied"}),
          tool(4, "started", "b"),
          egress(5),
          tool(6, "finished", "b"),
          egress(7),
          tool(8, "finished", "a"),
          egress(9, %{"host" => "other.example"})
        ])

      assert [
               %{seq: 1, kind: :connection, open_calls: 0},
               %{seq: 2, kind: :tool, inner: [3, 7], seqs: [2, 3, 7, 8]},
               %{seq: 4, kind: :tool, inner: []},
               %{seq: 5, kind: :connection, open_calls: 2},
               %{seq: 9, kind: :connection, open_calls: 0}
             ] = index.items

      assert index.by_seq[7] == 2
    end

    test "a run of allowed connections to one host collapses; a denied one never does" do
      index =
        index([
          egress(1),
          egress(2),
          egress(3),
          egress(4, %{"decision" => "denied"}),
          egress(5, %{"decision" => "denied"}),
          egress(6),
          egress(7, %{"host" => "other.example"}),
          event(8, "runtime.notification"),
          egress(9, %{"host" => "other.example"})
        ])

      assert [
               %{seq: 1, kind: :connection_group, seqs: [1, 2, 3]},
               %{seq: 4, kind: :connection},
               %{seq: 5, kind: :connection},
               %{seq: 6, kind: :connection},
               %{seq: 7, kind: :connection},
               %{seq: 8, kind: :notification},
               %{seq: 9, kind: :connection}
             ] = index.items

      assert [
               %{
                 kind: :connection_group,
                 connections_count: 3,
                 host: "api.example",
                 first_at: first,
                 last_at: last
               }
               | _
             ] =
               build([egress(1), egress(2), egress(3)])

      assert first == at(1) and last == at(3)
    end
  end

  describe "index/2: tool invocations" do
    test "allowed requests to a tool group as its calls; one a path rule refused is a denial" do
      call = %{"host" => "files.tools.internal", "tool" => "files", "path" => "/media/a.png"}
      refused = Map.merge(call, %{"decision" => "denied", "path_rule" => ""})

      index =
        index([
          egress(1, call),
          egress(2, call),
          egress(3, refused),
          egress(4, call),
          egress(5, refused)
        ])

      assert [
               %{seq: 1, kind: :connection_group, seqs: [1, 2], tool: "files"},
               %{seq: 3, kind: :connection, decision: "denied", tool: nil},
               %{seq: 4, kind: :connection, decision: "allowed", tool: "files"},
               %{seq: 5, kind: :connection, decision: "denied", tool: nil}
             ] = index.items
    end
  end

  describe "index/2: lanes" do
    test "one rail per agent, bracketed by its start and finish; a rail is reused, the hue cycles" do
      index =
        index([
          event(1, "runtime.prompt_submitted"),
          subagent(2, "started", "a1", "Explore"),
          subagent(3, "started", "a2", "general-purpose"),
          tool(4, "started", "t1", %{"agent_id" => "a2", "agent_type" => "general-purpose"}),
          subagent(5, "finished", "a1", "Explore"),
          subagent(6, "started", "a3", "Plan"),
          subagent(7, "finished", "a2", "general-purpose"),
          subagent(8, "finished", "a3", "Plan"),
          event(9, "runtime.turn_finished")
        ])

      assert [
               %{id: "main", rail: 0, color: :main},
               %{id: "a1", type: "Explore", rail: 1, color: :a, started_seq: 2, finished_seq: 5},
               %{id: "a2", rail: 2, color: :b, started_seq: 3, finished_seq: 7},
               %{id: "a3", rail: 1, color: :c, started_seq: 6, finished_seq: 8}
             ] = Enum.map(~w(main a1 a2 a3), &Timeline.lane(index, &1))

      assert index.rails == 3

      rails = Map.new(index.items, &{&1.seq, Enum.map(&1.rails, fn r -> {r.rail, r.part} end)})

      assert rails[1] == [{0, :from}]
      assert rails[2] == [{0, :through}, {1, :from}]
      assert rails[4] == [{0, :through}, {1, :through}, {2, :through}]
      assert rails[5] == [{0, :through}, {1, :to}, {2, :through}]
      assert rails[6] == [{0, :through}, {1, :from}, {2, :through}]
      assert rails[9] == [{0, :to}]

      items = Map.new(index.items, &{&1.seq, &1})
      assert items[4].lane.id == "a2" and items[4].lane.rail == 2
      assert items[2].link == %{rail: 1, color: :a}
      assert items[2].who and items[5].who
      refute items[4].who
    end

    test "agents are grouped by kind: their type in plain words, numbered by start" do
      index =
        index([
          subagent(1, "started", "w1", "harness:proposal-writer"),
          subagent(2, "started", "r1", "API_reviewer"),
          subagent(3, "started", "w2", "other:proposal-writer"),
          subagent(4, "started", "n1", nil),
          subagent(5, "started", "w3", "proposal-writer"),
          tool(6, "started", "t1", %{"agent_id" => "w2", "agent_type" => "other:proposal-writer"})
        ])

      assert Timeline.kinds(index) == [
               %{kind: 1, name: "Proposal writer", count: 3, first: "w1"},
               %{kind: 2, name: "API reviewer", count: 1, first: "r1"},
               %{kind: 3, name: nil, count: 1, first: "n1"}
             ]

      assert %{kind: 1, nth: 2} = Timeline.lane(index, "w2")
      assert %{kind: 1, nth: 3} = Timeline.lane(index, "w3")
      assert %{kind: 3, nth: 1} = Timeline.lane(index, "n1")
      assert %{lane: %{id: "w2", kind: 1, nth: 2}} = List.last(index.items)
    end

    test "past four rails an agent sits on the last rail and says who in words" do
      started = for n <- 1..4, do: subagent(n, "started", "a#{n}", "Explore")

      index =
        index(
          started ++ [tool(5, "started", "t", %{"agent_id" => "a4", "agent_type" => "Explore"})]
        )

      assert index.rails == 4
      assert %{rail: 3, index: 4} = Timeline.lane(index, "a4")
      assert %{who: true, lane: %{rail: 3, overflow: true}} = List.last(index.items)
      assert %{link: nil} = Enum.at(index.items, 3)
    end

    test "an agent the record opened no lane for sits on the main rail and says who" do
      assert [%{who: true, lane: %{rail: 0, id: "ghost", kind: nil}}] =
               index([
                 tool(1, "started", "t", %{"agent_id" => "ghost", "agent_type" => "Explore"})
               ]).items
    end

    test "an item of an agent whose lane closed keeps the agent's kind and place in it" do
      index =
        index([
          subagent(1, "started", "w1", "harness:proposal-writer"),
          subagent(2, "started", "w2", "harness:proposal-writer"),
          subagent(3, "finished", "w1", "harness:proposal-writer"),
          tool(4, "started", "t", %{"agent_id" => "w1", "agent_type" => "harness:proposal-writer"})
        ])

      assert %{who: true, lane: %{id: "w1", unknown: true, kind: 1, nth: 1}} =
               List.last(index.items)
    end

    test "an agent's type in plain words" do
      assert Timeline.plain_name("harness:proposal-writer") == "Proposal writer"
      assert Timeline.plain_name("code_explorer") == "Code explorer"
      assert Timeline.plain_name("API-reviewer") == "API reviewer"
      assert Timeline.plain_name(nil) == nil
    end

    test "the last item's rails fade while the record is still being written" do
      events = [event(1, "runtime.prompt_submitted"), event(2, "runtime.turn_finished")]

      assert [_, %{rails: [%{part: :live}]}] = index(events, alive: true).items
      assert [_, %{rails: [%{part: :to}]}] = index(events, alive: false).items
    end
  end

  describe "index/2: background tasks" do
    test "a task runs from the first list that names it to the first later list that leaves it out" do
      task = fn id ->
        %{"id" => id, "type" => "shell", "status" => "running", "command" => "pytest -q"}
      end

      events = [
        event(1, "runtime.turn_finished", %{"background_tasks" => [task.("b1")]}),
        subagent(2, "finished", "a1", "Explore", %{
          "background_tasks" => [task.("b1"), task.("b2")]
        }),
        event(3, "runtime.turn_finished", %{}),
        event(4, "runtime.turn_finished", %{"background_tasks" => [task.("b2")]})
      ]

      assert %{
               count: 2,
               tasks: [%{id: "b1", listed_at: 1, what: "pytest -q"}, %{id: "b2", listed_at: 2}]
             } =
               index(Enum.take(events, 3)).background

      assert %{count: 1, tasks: [%{id: "b2", listed_at: 2, type: "shell"}]} =
               index(events).background

      assert %{count: 0, tasks: []} =
               index(events ++ [event(5, "runtime.turn_finished", %{"background_tasks" => []})]).background
    end

    test "a list is read fifty tasks deep, and what was read beside the events can be put in" do
      tasks = for n <- 1..80, do: %{"id" => "b#{n}", "type" => "shell"}

      assert %{count: 50} =
               index([event(1, "runtime.turn_finished", %{"background_tasks" => tasks})]).background

      index =
        Timeline.put_background(index([]), [
          %{id: "x", type: "shell", status: nil, what: "sleep 9", listed_at: 7}
        ])

      assert %{count: 1, tasks: [%{id: "x", listed_at: 7}]} = index.background

      # a later list of the run still ends it
      assert %{count: 0} =
               Timeline.extend(
                 index,
                 light([event(9, "runtime.turn_finished", %{"background_tasks" => []})])
               ).background
    end

    test "an entry that is not an object with an id is ignored" do
      events = [
        event(1, "runtime.turn_finished", %{"background_tasks" => ["x", %{"type" => "shell"}, 7]})
      ]

      assert %{count: 0} = index(events).background
    end
  end

  describe "a call the record never ends" do
    test "stops being open where the record says it cannot be: later connections are their own items" do
      events = [
        tool(1, "started", "t"),
        event(2, "runtime.turn_finished", %{"message" => "done"}),
        event(3, "runtime.ended", %{"reason" => "other"}),
        event(4, "runtime.started", %{"source" => "resume"}),
        egress(5, %{"decision" => "denied", "rule" => ""}),
        egress(6)
      ]

      index = index(events, alive: true)

      assert %{seq: 5, kind: :connection, open_calls: 0} = Enum.find(index.items, &(&1.seq == 5))
      assert index.by_seq[5] == 5
      assert %{seq: 1, inner: [], tool_state: :no_end} = hd(index.items)
      assert [%{status: :no_end, connections: []} | _] = build(events)
    end

    test "each of turn finished or failed, the subagent's finish, session ended or started and run exited closes it" do
      for closing <- [
            event(2, "runtime.turn_finished"),
            event(2, "runtime.turn_failed"),
            event(2, "runtime.ended"),
            event(2, "runtime.started"),
            event(2, "run.exited", %{"exit_code" => 0})
          ] do
        index = index([tool(1, "started", "t"), closing, egress(3)], alive: true)
        assert %{kind: :connection} = Enum.find(index.items, &(&1.seq == 3)), closing.type
      end

      # a subagent's finish closes the subagent's calls, not the main session's
      index =
        index(
          [
            subagent(1, "started", "a1", "Explore"),
            tool(2, "started", "main-call"),
            tool(3, "started", "sub-call", %{"agent_id" => "a1"}),
            subagent(4, "finished", "a1", "Explore"),
            egress(5)
          ],
          alive: true
        )

      assert %{seq: 2, inner: [5], tool_state: :open} = Enum.find(index.items, &(&1.seq == 2))
      assert %{seq: 3, tool_state: :no_end} = Enum.find(index.items, &(&1.seq == 3))
    end

    test "an end that arrives after all still belongs to its call" do
      index =
        index([
          tool(1, "started", "t"),
          event(2, "runtime.turn_finished"),
          tool(3, "finished", "t")
        ])

      assert [%{seq: 1, end_seq: 3, tool_state: :ended}, %{seq: 2}] = index.items
    end
  end

  describe "what one item holds is bounded" do
    test "a call keeps the first hundred connections inside it and counts the rest" do
      events = [
        tool(1, "started", "t")
        | for(n <- 2..5_001, do: egress(n, %{"host" => "h#{rem(n, 7)}.example"}))
      ]

      index = index(events, alive: true)

      assert [%{seq: 1, inner: inner, inner_count: 5_000, seqs: seqs}] = index.items
      assert length(inner) == Timeline.max_inner()
      assert length(seqs) == Timeline.max_inner() + 1
      assert index.by_seq[5_001] == 1
      assert length(Timeline.needed(index.items)) <= 102
    end

    test "a run of allowed connections keeps the first hundred and counts the rest" do
      index = index(for n <- 1..1_000, do: egress(n))

      assert [
               %{
                 kind: :connection_group,
                 inner_count: 1_000,
                 seqs: seqs,
                 first_at: first,
                 last_at: last
               }
             ] = index.items

      assert length(seqs) == Timeline.max_inner()
      assert first == at(1) and last == at(1_000)
    end
  end

  describe "extend/3" do
    test "folding a run in pieces gives what folding it whole gives" do
      events =
        light([
          event(1, "runtime.prompt_submitted"),
          subagent(2, "started", "a1", "Explore"),
          tool(3, "started", "t1", %{"agent_id" => "a1"}),
          egress(4),
          egress(5),
          tool(6, "finished", "t1", %{"agent_id" => "a1"}),
          egress(7),
          egress(8),
          subagent(9, "finished", "a1", "Explore"),
          event(10, "runtime.turn_finished", %{
            "background_tasks" => [%{"id" => "b", "type" => "shell"}]
          })
        ])

      whole = Timeline.index(events, alive: true)

      for cut <- 1..9 do
        {head, tail} = Enum.split(events, cut)
        pieces = head |> Timeline.index(alive: true) |> Timeline.extend(tail, alive: true)
        assert Map.delete(pieces, :state) == Map.delete(whole, :state), "cut at #{cut}"
      end

      assert whole.through == 10
    end
  end

  describe "linear in what Forager sends" do
    # The work is counted in reductions, which the machine's load does not change, where
    # a wall-clock budget failed whenever the suite was busy. Four times the events is
    # about four times the work for an index that is linear and about sixteen times for
    # one that is quadratic: under eight says which it is. Garbage is collected before
    # the first reading, so that a collection's work is not counted.
    defp reductions(fun) do
      task =
        Task.async(fn ->
          :erlang.garbage_collect()
          {:reductions, before} = Process.info(self(), :reductions)
          result = fun.()
          {:reductions, after_} = Process.info(self(), :reductions)
          {after_ - before, result}
        end)

      Task.await(task, 120_000)
    end

    defp assert_linear(events_of) do
      {small, _index} = reductions(fn -> Timeline.index(events_of.(12_500), alive: true) end)
      {large, index} = reductions(fn -> Timeline.index(events_of.(50_000), alive: true) end)

      assert large / small < 8,
             "four times the events took #{Float.round(large / small, 1)} times the work"

      index
    end

    @tag timeout: 300_000
    test "50,000 subagents that never finish, and as many notifications, are indexed in linear work" do
      index =
        assert_linear(fn n ->
          light(
            for(i <- 1..n, do: subagent(i, "started", "agent-#{i}", "Explore")) ++
              for(
                i <- (n + 1)..(2 * n),
                do: event(i, "runtime.notification", %{"agent_id" => "agent-#{i - n}"})
              )
          )
        end)

      assert index.lane_count == 50_000
      assert index.rails == 4
      # one kind of agent; any lane can still be found
      assert [%{kind: 1, name: "Explore", count: 50_000, first: "agent-1"}] =
               Timeline.kinds(index)

      assert %{id: "agent-49999", index: 49_999} = Timeline.lane(index, "agent-49999")
      assert Timeline.lane(index, "nobody") == nil
    end

    @tag timeout: 300_000
    test "50,000 calls that never end and as many connections" do
      assert_linear(fn n ->
        light(
          for(i <- 1..n, do: tool(i, "started", "t#{i}")) ++
            for(i <- (n + 1)..(2 * n), do: egress(i))
        )
      end)
    end
  end

  defp text(sequence, text, extra \\ %{}) do
    event(
      sequence,
      "runtime.text",
      Map.merge(%{"session_id" => "s1", "text" => text, "kind" => "text"}, extra)
    )
  end

  defp result(sequence, id, content, extra \\ %{}) do
    event(
      sequence,
      "runtime.tool_result",
      Map.merge(%{"session_id" => "s1", "tool_use_id" => id, "content" => content}, extra)
    )
  end

  describe "runtime texts, results and denials" do
    test "a text is an item, thinking with text is one the list of events leaves out, empty is none" do
      index =
        index([
          text(1, "Hello, Dana"),
          text(2, "Weighing it", %{"kind" => "thinking"}),
          text(3, "", %{"kind" => "thinking"}),
          event(4, "runtime.text", %{"session_id" => "s1", "kind" => "text"})
        ])

      assert Enum.map(index.items, &{&1.seq, &1.kind}) == [{1, :text}, {2, :thinking}]
      assert index.texts == 1
      assert index.session_items == 1
      # Read from the output, not from a hook.
      assert index.hook_events == 0
    end

    test "a text's first line has words and no Markdown marks; its line and session are kept" do
      [item] =
        build([
          text(1, "\n# Hello, **Dana**\n\nThe [shop](https://shop.example) is `up`.", %{
            "line" => 7,
            "session" => 1
          })
        ])

      assert %{kind: :text, first_line: "Hello, Dana", line: 7, session: 1, truncated: false} =
               item

      assert Timeline.first_line("> - 1. _Web shop_ ready") == "Web shop ready"
      assert Timeline.first_line("![logo](a.png) Acme") == "logo Acme"
      assert Timeline.first_line("  \n\n") == nil
    end

    test "a result joins its call, with its lines and line number; a call may have none" do
      [with_result, without] =
        build([
          tool(1, "started", "a", %{"line" => 3, "session" => 1}),
          result(2, "a", "one\ntwo\nthree\nfour\nfive\n", %{"line" => 4}),
          tool(3, "finished", "a"),
          tool(4, "started", "b"),
          tool(5, "finished", "b")
        ])

      assert %{
               status: :finished,
               line: 3,
               session: 1,
               result: %{text: "one\ntwo\nthree\nfour\nfive\n", lines: 5, line: 4}
             } = with_result

      assert %{status: :finished, result: nil, response: nil} = without
    end

    test "a result of blocks shows each text block, and any other block as its type" do
      [item] =
        build([
          tool(1, "started", "a"),
          result(
            2,
            "a",
            [
              %{"type" => "text", "text" => "Launching skill: harness:greet"},
              %{"type" => "image", "source" => %{}},
              %{"type" => "text", "text" => "done"}
            ],
            %{"truncated" => true}
          )
        ])

      assert %{
               result: %{
                 text: "Launching skill: harness:greet\n[image]\ndone",
                 lines: 3,
                 truncated: true
               }
             } = item
    end

    test "a denial ends its call: no end follows, the reason is the denial's message" do
      index =
        index([
          tool(1, "started", "a"),
          event(2, "runtime.tool_denied", %{
            "session_id" => "s1",
            "tool" => "Bash",
            "tool_use_id" => "a",
            "message" => "Quoted text in this command can't be checked before it runs",
            "line" => 9
          })
        ])

      assert [%{seq: 1, kind: :tool, end_seq: 2}] = index.items

      [item] =
        build([
          tool(1, "started", "a"),
          event(2, "runtime.tool_denied", %{
            "session_id" => "s1",
            "tool" => "Bash",
            "tool_use_id" => "a",
            "message" => "Quoted text in this command can't be checked before it runs",
            "line" => 9
          })
        ])

      assert %{
               status: :denied,
               reason: "Quoted text in this command can't be checked before it runs",
               line: 9,
               result: nil
             } = item
    end

    test "a denial alone is a call that was never run" do
      assert [%{kind: :tool, status: :denied, tool: "Bash", reason: nil}] =
               build([
                 event(1, "runtime.tool_denied", %{
                   "session_id" => "s1",
                   "tool" => "Bash",
                   "tool_use_id" => "a"
                 })
               ])
    end

    test "a user's text is a prompt on its agent's lane, and no text" do
      index =
        index([
          subagent(1, "started", "a1", "Explore"),
          text(2, "Report the kernel release", %{"agent_id" => "a1", "role" => "user"})
        ])

      assert [_started, %{seq: 2, kind: :prompt, lane: %{id: "a1"}}] = index.items
      assert index.texts == 0

      [_started, prompt] =
        build([
          subagent(1, "started", "a1", "Explore"),
          text(2, "Report the kernel release", %{"agent_id" => "a1", "role" => "user"})
        ])

      assert %{kind: :prompt, text: "Report the kernel release"} = prompt
    end

    test "a subagent's lines are on its lane by agent_id alone, with no type" do
      [call, inside] =
        build([
          tool(1, "started", "t", %{"tool" => "Agent", "summary" => "Explore the shop"}),
          text(2, "Reading", %{"agent_id" => "a1"})
        ])

      assert %{kind: :tool, lane: %{id: "main"}, summary: "Explore the shop"} = call
      assert %{kind: :text, lane: %{id: "a1", type: nil}} = inside
    end
  end

  describe "build/3" do
    test "a run's end carries the state its exit means; a refusal is an item with its code" do
      for {data, state} <- [
            {%{"state" => "succeeded", "exit_code" => 0}, "completed"},
            {%{"state" => "failed", "exit_code" => 1}, "failed"},
            {%{"state" => "cancelled", "reason" => "no_longer_needed"}, "cancelled"},
            {%{"state" => "failed", "reason" => "session_lost"}, "lost"},
            {%{"state" => "other"}, "failed"}
          ] do
        assert [%{kind: :run_started}, %{kind: :run_exited, state: ^state}] =
                 build([event(1, "run.started"), event(2, "run.exited", data)]),
               inspect(data)
      end

      assert [
               %{kind: :run_started},
               %{kind: :run_refused, code: "image_unknown", lane: %{id: "main"}}
             ] =
               build([
                 event(1, "run.started"),
                 event(2, "run.refused", %{"code" => "image_unknown"})
               ])
    end

    test "a paused end of a completed run reads as a completed run's end, with no reason" do
      events = [
        event(1, "run.started"),
        event(2, "run.exited", %{"state" => "paused", "reason" => "model_key_limit"})
      ]

      # The run pushed its result before the limit, so it ended completed.
      assert [_started, %{kind: :run_exited, state: "completed", reason: nil}] =
               build(events, run: %{state: "completed"})

      # A run that paused and is continued keeps its paused end.
      assert [_started, %{kind: :run_exited, state: "paused", reason: "model_key_limit"}] =
               build(events, run: %{state: "paused"})
    end

    test "an exit the fold refused for its must_understand reads as the run ended" do
      events = [
        event(1, "run.started"),
        event(2, "run.exited", %{
          "state" => "succeeded",
          "exit_code" => 0,
          "duration_ms" => 1200,
          "must_understand" => ["/zz"]
        })
      ]

      assert [
               _started,
               %{
                 kind: :run_exited,
                 state: "failed",
                 reason: "batch_refused",
                 exit_code: nil,
                 duration_ms: nil
               }
             ] = build(events, run: %{state: "failed", exit_reason: "batch_refused"})

      # A gateway's exit that says batch_refused itself keeps its code and duration.
      gateway = [
        event(1, "run.started"),
        event(2, "run.exited", %{
          "state" => "failed",
          "reason" => "batch_refused",
          "exit_code" => -1,
          "duration_ms" => 1200
        })
      ]

      assert [
               _started,
               %{
                 kind: :run_exited,
                 state: "failed",
                 reason: "batch_refused",
                 exit_code: -1,
                 duration_ms: 1200
               }
             ] = build(gateway, run: %{state: "failed", exit_reason: "batch_refused"})
    end

    test "a tool: the summary is Forager's, the wells are its input and its response" do
      input = %{
        "command" => "npm test",
        "description" => "Run the tests",
        "run_in_background" => true
      }

      [item] =
        build([
          tool(1, "started", "a", %{"input" => input, "summary" => "npm test\nand more"}),
          egress(2, %{"decision" => "denied", "rule" => ""}),
          tool(3, "finished", "a", %{
            "input" => input,
            "response" => %{"stdout" => "ok\n", "stderr" => "warn"},
            "duration_ms" => 3400
          })
        ])

      assert %{
               id: "e-1",
               kind: :tool,
               tool: "Bash",
               summary: "npm test",
               status: :finished,
               duration_ms: 3400,
               in_background: true,
               denied_inside: true,
               connections: [%{sequence: 2, decision: "denied", rule: nil, host: "api.example"}],
               wells: [
                 %{label: "input", format: :json},
                 %{label: "stdout", format: :text, text: "ok\n", lines: 1, cut: false},
                 %{label: "stderr", tone: :error}
               ]
             } = item
    end

    test "a summary is the first line of Forager's, whatever the tool; none without one" do
      summary = fn events ->
        [item] = build(events)
        item.summary
      end

      # The tool's name and input change nothing: only `summary` is read.
      for name <- ~w(Task Agent Read Custom) do
        assert summary.([
                 tool(1, "started", "x", %{
                   "tool" => name,
                   "input" => %{"description" => "Explore", "file_path" => "/work/a.py"}
                 })
               ]) == nil

        assert summary.([
                 tool(1, "started", "x", %{"tool" => name, "summary" => "  Explore  \nrest"})
               ]) == "Explore"
      end

      # A call reported only at its end, as opencode reports tools, has its end's summary.
      assert summary.([tool(1, "finished", "x", %{"summary" => "harness:greet"})]) ==
               "harness:greet"

      # A start without one takes its end's.
      assert summary.([
               tool(1, "started", "x"),
               tool(2, "finished", "x", %{"summary" => "harness:greet"})
             ]) == "harness:greet"

      assert summary.([tool(1, "started", "x", %{"summary" => "\n"})]) == nil
      long = tool(1, "started", "x", %{"summary" => String.duplicate("a", 1024)})
      assert summary.([long]) == String.duplicate("a", 400) <> "…"
    end

    test "the input well leaves out a content that is a cut copy of the message" do
      input = fn input ->
        [item] = build([tool(1, "started", "x", %{"tool" => "SendMessage", "input" => input})])
        [%{label: "input", format: :json, text: text}] = item.wells
        Jason.decode!(text)
      end

      message = "Your report at /workspace/.reports/explorer-1.md failed the report check."
      preview = String.slice(message, 0, 49) <> "…"
      base = %{"message" => message, "to" => "agent-1", "summary" => "Shorten the report"}

      assert input.(Map.put(base, "content", preview)) == base
      assert input.(Map.put(base, "content", "…")) == base

      # A content that is not a cut copy of the message stays, as does one with no message.
      for content <- [message, "Other text…", String.slice(message, 0, 49), 42] do
        assert input.(Map.put(base, "content", content))["content"] == content
      end

      write = %{"file_path" => "/work/a.md", "content" => "Draft…"}
      assert input.(write) == write
    end

    test "a failed tool carries the error and whether it was interrupted" do
      [item] =
        build([
          tool(1, "started", "a"),
          tool(2, "failed", "a", %{"error" => "Exit code 1", "interrupted" => true})
        ])

      assert %{
               status: :failed,
               interrupted: true,
               wells: [%{label: "error", tone: :error, text: "Exit code 1"}]
             } = item
    end

    test "a call took what its end reports, else the time between its start and its end" do
      took = fn events ->
        [item] = build(events)
        item.duration_ms
      end

      start = tool(1, "started", "a")
      assert took.([start, tool(3, "finished", "a", %{"duration_ms" => 1200})]) == 1200
      assert took.([start, tool(3, "finished", "a")]) == 2000
      assert took.([start, tool(3, "failed", "a", %{"error" => "Exit code 1"})]) == 2000

      # A denied call never ran, and an end alone has no start to count from.
      assert took.([start, tool(3, "denied", "a")]) == nil
      assert took.([tool(3, "finished", "a")]) == nil
    end

    test "a payload over the cap is cut on a character, and given whole when asked" do
      big = String.duplicate("é", 5000)
      events = [tool(1, "started", "a"), tool(2, "finished", "a", %{"response" => big})]

      assert [%{full: false, wells: [%{cut: true, bytes: 10_000, text: text}]}] = build(events)
      assert byte_size(text) <= Timeline.well_limit()
      assert String.valid?(text)

      assert [%{full: true, wells: [%{cut: false, text: ^big}]}] = build(events, full: [1])
    end

    test "a file the tool read shows its content; any other object is JSON" do
      read = %{"type" => "text", "file" => %{"content" => "line 1\nline 2", "numLines" => 2}}

      assert [%{wells: [%{format: :text, text: "line 1\nline 2", lines: 2}]}] =
               build([tool(1, "started", "a"), tool(2, "finished", "a", %{"response" => read})])

      assert [%{wells: [%{format: :json, text: json}]}] =
               build([
                 tool(1, "started", "a"),
                 tool(2, "finished", "a", %{"response" => %{"numFiles" => 4}})
               ])

      assert json =~ ~s("numFiles": 4)
    end

    test "a subagent's finish carries the lane's length, from the two events' times" do
      events = [
        subagent(2, "started", "a1", "Explore"),
        subagent(8, "finished", "a1", "Explore", %{"message" => "done"})
      ]

      index = index(events)

      assert Timeline.needed([List.last(index.items)]) |> Enum.sort() == [2, 8]

      assert [
               _,
               %{kind: :subagent_finished, duration_ms: 6000, text: "done", agent_type: "Explore"}
             ] = build(events)
    end

    test "Forager's own items and the session's simple ones" do
      items =
        build([
          event(1, "run.started", %{"host" => "build-01", "wall" => "docker"}),
          event(2, "session.started", %{"runtime" => "claude", "runtime_version" => "2.1"}),
          event(3, "run.policy_applied", %{
            "mode" => "enforce",
            "allow" => ["a", "b"],
            "source" => "fetched",
            "terminated" => ["a"]
          }),
          event(4, "runtime.started", %{"model" => "m", "source" => "startup", "cwd" => "/work"}),
          event(5, "runtime.notification", %{
            "kind" => "permission_prompt",
            "message" => "needs permission"
          }),
          event(6, "runtime.turn_failed", %{"error" => "rate_limit", "details" => "429"}),
          event(7, "runtime.result", %{
            "outcome" => "success",
            "turns" => 7,
            "duration_ms" => 161_000,
            "cost_usd" => 0.42,
            "result" => "ok"
          }),
          event(8, "runtime.ended", %{"reason" => "other"}),
          event(9, "run.exited", %{
            "state" => "failed",
            "exit_code" => -1,
            "signal" => "SIGKILL",
            "duration_ms" => 5
          })
        ])

      assert [
               %{
                 kind: :run_started,
                 runtime: "claude",
                 runtime_version: "2.1",
                 host: "build-01",
                 wall: "docker"
               },
               %{
                 kind: :policy_applied,
                 mode: "enforce",
                 allowed_hosts: 2,
                 terminated: ["a"],
                 source: "fetched"
               },
               %{kind: :session_started, model: "m", cwd: "/work"},
               %{kind: :notification, notification_kind: "permission_prompt"},
               %{
                 kind: :turn_failed,
                 error: "rate_limit",
                 wells: [%{label: "details", tone: :error}]
               },
               %{kind: :result, outcome: "success", turns: 7, cost_usd: 0.42, text: "ok"},
               %{kind: :session_ended, reason: "other"},
               %{kind: :run_exited, exit_code: -1, signal: "SIGKILL"}
             ] = items
    end

    test "the run's start shows the last session's runtime, and changes when one starts" do
      started = event(1, "run.started", %{"host" => "build-01"})
      first = event(2, "session.started", %{"runtime" => "claude", "runtime_version" => "2.1"})
      second = event(5, "session.started", %{"runtime" => "codex", "runtime_version" => "0.52.0"})
      slim = Map.new([started, first, second], &{&1.sequence, Timeline.slim(&1, 400)})

      # No session yet: the runtime is not known.
      index = index([started])
      assert [%{kind: :run_started, session_seq: nil}] = index.items

      assert [%{kind: :run_started, runtime: nil, runtime_version: nil, host: "build-01"}] =
               Timeline.build(index.items, slim)

      # Each session's start is no item; the run's start item links to the last one, and is
      # changed, so a page builds it again.
      index = Timeline.extend(index, light([first]))
      assert [%{kind: :run_started, session_seq: 2, seqs: [1, 2]}] = index.items
      assert [%{runtime: "claude", runtime_version: "2.1"}] = Timeline.build(index.items, slim)

      index = Timeline.extend(index, light([second]))
      assert [%{kind: :run_started, session_seq: 5, seqs: [1, 5]}] = index.items
      assert Timeline.needed(index.items) == [1, 5]
      assert [%{runtime: "codex", runtime_version: "0.52.0"}] = Timeline.build(index.items, slim)
      assert "dev.qory.session.started" in Timeline.types()
      assert Timeline.kind("dev.qory.session.started") == nil
    end

    test "the run's start shows the session the fold takes the run's runtime from" do
      started = event(1, "run.started", %{"host" => "build-01"})
      agent = event(2, "session.started", %{"runtime" => "claude", "runtime_version" => "2.1"})
      helper = event(4, "session.started", %{"runtime" => "git", "bare" => true})
      other = event(6, "session.started", %{"runtime" => "sh", "bare" => true})
      later = event(8, "session.started", %{"runtime" => "codex", "bare" => false})

      shows = fn events ->
        [%{session_seq: _} = item] = index([started | events]).items
        item.session_seq
      end

      # A bare session after an agent's leaves it.
      assert shows.([agent, helper]) == 2
      # Only bare sessions: the first of them.
      assert shows.([helper, other]) == 4
      # An agent's session replaces a bare one, and `false` is no mark.
      assert shows.([helper, agent]) == 2
      assert shows.([helper, later]) == 8
      assert shows.([agent, helper, later]) == 8
      assert shows.([helper, agent, other]) == 2

      # By `extend/3` too, as a live page reads it.
      extended = index([started, agent]) |> Timeline.extend(light([helper]))
      assert [%{session_seq: 2, seqs: [1, 2]}] = extended.items
    end

    test "a step's start and exit are read and make no item" do
      for type <- ~w(dev.qory.run.step_started dev.qory.run.step_exited) do
        assert type in Timeline.types()
        assert Timeline.kind(type) == nil
      end
    end

    test "data of the wrong shape reads as absent, never as a crash" do
      assert [%{kind: :tool, tool: "tool", summary: nil, wells: []}] =
               build([
                 event(1, "runtime.tool_started", %{
                   "tool" => 7,
                   "input" => "not a map",
                   "tool_use_id" => []
                 })
               ])

      assert [%{kind: :result, turns: nil, cost_usd: nil, text: nil}] =
               build([
                 event(1, "runtime.result", %{
                   "turns" => "many",
                   "cost_usd" => "free",
                   "result" => 5
                 })
               ])
    end
  end

  describe "a policy applied again" do
    defp applied(sequence, allow, extra \\ %{}) do
      event(
        sequence,
        "run.policy_applied",
        Map.merge(%{"mode" => "enforce", "allow" => allow, "source" => "fetched"}, extra)
      )
    end

    test "the first is the policy applied; a later one carries the delta of the two events" do
      [first, again] =
        build([
          applied(3, ["api.example", "gitlab.example"], %{
            "run_configuration" => "sha256=" <> String.duplicate("a", 64)
          }),
          applied(46, ["api.example", "files.cdn.example"], %{
            "run_configuration" => "sha256=" <> String.duplicate("b", 64)
          })
        ])

      assert %{again: false, previous_seq: nil, delta: nil, was_mode: nil} = first
      assert first.digest == "sha256=" <> String.duplicate("a", 64)

      assert %{
               again: true,
               previous_seq: 3,
               was_mode: nil,
               allowed_hosts: 2,
               delta: %{
                 added: ["files.cdn.example"],
                 removed: ["gitlab.example"],
                 added_count: 1,
                 removed_count: 1
               }
             } = again

      assert again.previous_digest == "sha256=" <> String.duplicate("a", 64)
    end

    test "the deny list has a delta of its own, beside the allow list's" do
      [_, again] =
        build([
          applied(3, ["a"], %{"deny" => ["t.example", "u.example"]}),
          applied(9, ["a", "b"], %{"deny" => ["u.example", "v.example"]})
        ])

      assert again.denied_hosts == 2

      assert %{
               added: ["b"],
               removed: [],
               deny_added: ["v.example"],
               deny_removed: ["t.example"],
               deny_added_count: 1,
               deny_removed_count: 1
             } = again.delta

      # An event without a deny list has an empty one: nothing to compare, nothing added.
      [_, again] = build([applied(3, ["a"]), applied(9, ["a"], %{"deny" => ["t.example"]})])
      assert %{deny_added: ["t.example"], deny_removed: [], added_count: 0} = again.delta
      [first, _] = build([applied(3, ["a"]), applied(9, ["a"])])
      assert first.denied_hosts == 0

      # A deny list longer than what is read gives no delta at all, as the allow list does.
      long = for n <- 1..(Timeline.max_allow() + 1), do: "h#{n}.example"
      [_, again] = build([applied(3, ["a"]), applied(9, ["a"], %{"deny" => long})])
      assert again.delta == nil
      assert again.denied_hosts == Timeline.max_allow() + 1
    end

    test "each reload is compared with the one before it, not with the first" do
      [_, _, third] = build([applied(3, ["a"]), applied(10, ["a", "b"]), applied(20, ["b"])])
      assert %{previous_seq: 10, delta: %{added: [], removed: ["a"]}} = third
    end

    test "a reload that changed only the mode says what the mode was" do
      [_, again] = build([applied(3, ["a"]), applied(9, ["a"], %{"mode" => "observe"})])
      assert %{mode: "observe", was_mode: "enforce"} = again
      assert %{added_count: 0, removed_count: 0} = again.delta
    end

    test "the chips are capped at three a side, and the counts say how many there were" do
      many = for n <- 1..7, do: "h#{n}.example"
      [_, again] = build([applied(3, []), applied(9, many)])
      assert %{added: [_, _, _] = shown, added_count: 7, removed: []} = again.delta
      assert shown == Enum.take(many, 3)
    end

    test "a list longer than what is read gives no delta: half a list says nothing" do
      long = for n <- 1..(Timeline.max_allow() + 5), do: "h#{n}.example"
      [_, again] = build([applied(3, ["a"]), applied(9, long)])
      assert again.again
      assert again.delta == nil
      assert again.allowed_hosts == Timeline.max_allow() + 5
    end

    test "a long host is cut, and a list that holds what is not a string gives no delta" do
      long = String.duplicate("x", 400) <> ".example"
      [_, again] = build([applied(3, []), applied(9, [long])])
      assert [host] = again.delta.added
      assert String.length(host) == 255

      [_, again] = build([applied(3, []), applied(9, [1, %{"a" => 1}, nil, "a.example"])])
      assert again.delta == nil
    end

    test "an index extended by a later range still knows the policy before it" do
      first = [applied(3, ["a"])]
      later = [applied(9, ["a", "b"])]
      index = first |> light() |> Timeline.index()
      index = Timeline.extend(index, light(later))
      events = Map.new(first ++ later, &{&1.sequence, Timeline.slim(&1)})
      assert [_, %{again: true, previous_seq: 3}] = Timeline.build(index.items, events)
      assert 3 in List.last(index.items).seqs
    end
  end
end

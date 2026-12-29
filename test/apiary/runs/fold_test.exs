defmodule Apiary.Runs.FoldTest do
  use ExUnit.Case, async: true

  alias Apiary.Runs.Fold

  @run %{
    state: "pending",
    forager_version: nil,
    contract_version: nil,
    runtime: nil,
    runtime_version: nil,
    command: nil,
    args: [],
    dir: nil,
    interactive: nil,
    host: nil,
    wall: nil,
    image: nil,
    labels: %{},
    about_kind: nil,
    about_title: nil,
    about_subjects: [],
    about_details: nil,
    target_system: nil,
    target_path: nil,
    started_at: nil,
    exited_at: nil,
    exit_code: nil,
    signal: nil,
    reason: nil,
    duration_ms: nil,
    last_heartbeat_at: nil,
    elapsed_seconds: nil,
    heartbeat_interval_seconds: nil,
    policy_digest: nil,
    run_configuration_digest: nil,
    lost_at: nil,
    refused_at: nil,
    cost_usd: nil,
    peak_memory_bytes: nil,
    cpu_time_ms: nil,
    paused_session: nil,
    terminal_cols: nil,
    terminal_rows: nil
  }

  @t0 ~U[2026-09-16 12:00:00.000000Z]

  defp at(seconds), do: DateTime.add(@t0, seconds, :second)

  # Received a hundred seconds after it was sent: the two clocks are told apart.
  defp event(sequence, type, data, seconds \\ nil) do
    seconds = seconds || sequence

    %{
      sequence: sequence,
      type: "dev.qory." <> type,
      data: data,
      time: at(seconds),
      received_at: at(seconds + 100)
    }
  end

  defp started(sequence, extra \\ %{}) do
    event(
      sequence,
      "run.started",
      Map.merge(
        %{
          "opened_by" => "run",
          "credential" => "none",
          "forager_version" => "v0.4.0",
          "host" => "dev-laptop",
          "wall" => "docker",
          "labels" => %{
            "forge" => "git.example.com",
            "repository" => "acme/shop",
            "task" => "issue-12"
          }
        },
        extra
      )
    )
  end

  defp session_started(sequence, extra \\ %{}) do
    event(
      sequence,
      "session.started",
      Map.merge(
        %{
          "session" => 1,
          "runtime" => "claude",
          "runtime_version" => "2.1.0",
          "command" => "claude",
          "args" => ["-p", "fix the build"],
          "dir" => "/work",
          "interactive" => false,
          "image" => "example/agent:1"
        },
        extra
      )
    )
  end

  defp pty(cols, rows),
    do: %{"interactive" => true, "terminal" => %{"cols" => cols, "rows" => rows}}

  defp resized(sequence, cols, rows),
    do: event(sequence, "run.resized", %{"cols" => cols, "rows" => rows})

  defp resized(sequence, cols, rows, session),
    do: event(sequence, "run.resized", %{"cols" => cols, "rows" => rows, "session" => session})

  defp permutations([]), do: [[]]

  defp permutations(list),
    do: for(item <- list, rest <- permutations(list -- [item]), do: [item | rest])

  defp heartbeat(sequence, elapsed, interval \\ 30, seconds \\ nil),
    do:
      event(
        sequence,
        "run.heartbeat",
        %{"elapsed_seconds" => elapsed, "interval_seconds" => interval},
        seconds
      )

  defp exited(sequence, data),
    do: event(sequence, "run.exited", Map.merge(%{"exit_code" => 0, "duration_ms" => 1200}, data))

  defp egress(sequence, data, seconds \\ nil) do
    event(
      sequence,
      "run.egress",
      Map.merge(
        %{
          "host" => "api.example.com",
          "port" => 443,
          "method" => "CONNECT",
          "decision" => "allowed",
          "outcome" => "connected",
          "mode" => "enforce",
          "rule" => "api.example.com"
        },
        data
      ),
      seconds
    )
  end

  describe "dev.qory.ping" do
    test "records the versions and leaves the run pending" do
      data = %{"forager_version" => "v0.4.0", "contract_version" => 1, "events" => []}
      %{run: run} = Fold.fold(@run, [event(1, "ping", data)])

      assert run.forager_version == "v0.4.0"
      assert run.contract_version == 1
      assert run.state == "pending"
    end

    test "fields of the wrong type are read as absent" do
      data = %{"forager_version" => 4, "contract_version" => "1"}
      assert %{run: @run} = Fold.fold(@run, [event(1, "ping", data)])
    end

    test "the later of ping and run.started says Forager's version, in any order" do
      ping = event(1, "ping", %{"forager_version" => "v0.4.0", "contract_version" => 1})
      start = started(2, %{"forager_version" => "v0.4.1"})

      assert Fold.fold(@run, [ping, start]).run.forager_version == "v0.4.1"

      %{run: run, latest: latest} = Fold.fold(@run, [start])
      %{run: run} = Fold.fold(run, [ping], latest)
      assert run.forager_version == "v0.4.1"
      assert run.contract_version == 1
    end

    test "the ping with the highest sequence decides" do
      first = event(1, "ping", %{"forager_version" => "v1", "contract_version" => 1})
      second = event(9, "ping", %{"forager_version" => "v2", "contract_version" => 1})

      %{run: run, latest: latest} = Fold.fold(@run, [second])
      %{run: run} = Fold.fold(run, [first], latest)

      assert {run.forager_version, run.contract_version} == {"v2", 1}
    end
  end

  describe "dev.qory.run.started" do
    test "fills the header, the labels and what is read from them, and the run is running" do
      %{run: run} = Fold.fold(@run, [started(2)])

      assert run.state == "running"
      assert run.started_at == at(2)
      assert run.forager_version == "v0.4.0"
      assert run.qory_version == nil
      assert run.host == "dev-laptop"
      assert run.wall == "docker"
      assert run.target_system == "git.example.com"
      assert run.target_path == "acme/shop"
      assert run.labels["task"] == "issue-12"
    end

    test "keeps qory's version beside Forager's, cut to 255 bytes" do
      assert Fold.fold(@run, [started(2, %{"qory_version" => "v0.9.0"})]).run.qory_version ==
               "v0.9.0"

      long = String.duplicate("é", 200)
      version = Fold.fold(@run, [started(2, %{"qory_version" => long})]).run.qory_version
      assert version == String.duplicate("é", 127)
      assert Fold.fold(@run, [started(2, %{"qory_version" => 9})]).run.qory_version == nil
    end

    test "says nothing of what the run runs: that is a session's start" do
      runtime = %{
        "runtime" => "claude",
        "command" => "claude",
        "args" => ["-p", "fix the build"],
        "dir" => "/work",
        "interactive" => true,
        "terminal" => %{"cols" => 120, "rows" => 40},
        "image" => "example/agent:1"
      }

      %{run: run, latest: latest} = Fold.fold(@run, [started(2, runtime)])

      assert {run.runtime, run.command, run.args, run.dir, run.interactive, run.image} ==
               {nil, nil, [], nil, nil, nil}

      assert {run.terminal_cols, run.terminal_rows} == {nil, nil}
      refute Map.has_key?(latest, "terminal")
    end

    test "the workspace's domain names the target, by its own labels" do
      workspace = %Apiary.Organisations.Workspace{domain: "example"}
      labels = %{"platform" => "ads.example", "account" => "42", "forge" => "git.example.com"}

      %{run: run} =
        Fold.fold(Map.put(@run, :workspace, workspace), [started(2, %{"labels" => labels})])

      assert {run.target_system, run.target_path} == {"ads.example", "42"}
    end

    test "a run without labels has none" do
      %{run: run} = Fold.fold(@run, [started(2, %{"labels" => nil})])
      assert run.labels == %{}
      assert run.target_system == nil
    end

    test "arriving after the exit, it fills the header and leaves the state" do
      %{run: run} = Fold.fold(@run, [exited(9, %{"state" => "succeeded"})])
      %{run: run} = Fold.fold(run, [started(2)], %{"dev.qory.run.exited" => 9})

      assert run.state == "completed"
      assert run.host == "dev-laptop"
    end

    test "arriving for a lost run, the run is running and no longer lost" do
      %{run: run} = Fold.fold(%{@run | state: "lost", lost_at: at(100)}, [started(2)])
      assert {run.state, run.lost_at} == {"running", nil}
    end
  end

  describe "dev.qory.session.started" do
    test "fills what the run runs, and leaves the state" do
      %{run: run} = Fold.fold(@run, [session_started(3)])

      assert run.state == "pending"
      assert run.started_at == nil
      assert run.runtime == "claude"
      assert run.runtime_version == "2.1.0"
      assert run.command == "claude"
      assert run.args == ["-p", "fix the build"]
      assert run.dir == "/work"
      assert run.interactive == false
      assert run.image == "example/agent:1"
    end

    test "of two sessions, the last by sequence decides every member, in any order" do
      first = session_started(3, pty(120, 40))

      second =
        session_started(8, %{
          "session" => 2,
          "runtime" => "codex",
          "runtime_version" => "0.52.0",
          "command" => "codex",
          "args" => ["exec", "fix the build"],
          "dir" => "/work/api"
        })
        |> Map.update!(:data, &Map.delete(&1, "image"))

      events = [started(2), first, second]

      for order <- [events, Enum.reverse(events)] do
        %{run: run} = Fold.fold(@run, order)

        assert {run.runtime, run.runtime_version, run.command, run.args, run.dir} ==
                 {"codex", "0.52.0", "codex", ["exec", "fix the build"], "/work/api"}

        assert {run.interactive, run.image, run.terminal_cols, run.terminal_rows} ==
                 {false, nil, nil, nil}

        assert run.host == "dev-laptop"
      end

      %{run: run} = Fold.fold(@run, [started(2), second])
      %{run: run} = Fold.fold(run, [first], %{}, %{starts: [second]})
      assert run.runtime == "codex"
    end

    test "on a pseudo-terminal it says the terminal's size; on pipes there is none" do
      %{run: run} = Fold.fold(@run, [session_started(3, pty(120, 40))])
      assert {run.interactive, run.terminal_cols, run.terminal_rows} == {true, 120, 40}

      %{run: run} = Fold.fold(@run, [session_started(3)])
      assert {run.terminal_cols, run.terminal_rows} == {nil, nil}
    end

    test "a size that is not one is read as absent" do
      for terminal <- [
            %{"cols" => 0, "rows" => 40},
            %{"cols" => 120, "rows" => 65_536},
            %{"cols" => "120", "rows" => 40},
            %{"cols" => 120},
            "120x40"
          ] do
        %{run: run} = Fold.fold(@run, [session_started(3, %{"terminal" => terminal})])
        assert {run.terminal_cols, run.terminal_rows} == {nil, nil}
      end
    end

    test "it has no rank, and started events have theirs" do
      assert Fold.ranks("dev.qory.session.started") == []
      assert Fold.ranks("dev.qory.run.started") == ["dev.qory.run.started", "forager_version"]
    end
  end

  describe "a bare dev.qory.session.started" do
    # A session the shape of Forager's `fixtures/link/link-batch-session-bare.json`.
    defp bare(sequence, extra \\ %{}) do
      event(
        sequence,
        "session.started",
        Map.merge(
          %{
            "session" => 2,
            "runtime" => "git",
            "bare" => true,
            "command" => "git",
            "args" => ["status"],
            "dir" => "/home/dev/app",
            "interactive" => false
          },
          extra
        )
      )
    end

    defp agent(sequence, name \\ "claude", extra \\ %{}) do
      session_started(sequence, Map.merge(%{"runtime" => name, "command" => name}, extra))
    end

    defp shown(run),
      do:
        {run.runtime, run.runtime_version, run.command, run.args, run.dir, run.interactive,
         run.image}

    defp shown_as(event) do
      %{run: run} = Fold.fold(@run, [%{event | data: Map.delete(event.data, "bare")}])
      shown(run)
    end

    defp size(run), do: {run.terminal_cols, run.terminal_rows}

    # Folds each pass in turn, with what the projector reads for it from the events of the
    # passes before it.
    defp arrive(passes) do
      {run, _projected} =
        Enum.reduce(passes, {@run, []}, fn pass, {run, projected} ->
          starts = Enum.filter(projected, &(&1.type == "dev.qory.session.started"))
          in_pass = Enum.filter(pass, &(&1.type == "dev.qory.session.started"))
          uncounted = Fold.uncounted_sessions(starts ++ in_pass)

          resize =
            projected
            |> Enum.filter(&(&1.type == "dev.qory.run.resized"))
            |> Enum.filter(&Fold.resize_size(&1.data, uncounted))
            |> Enum.max_by(& &1.sequence, fn -> nil end)

          resize =
            resize &&
              %{sequence: resize.sequence, size: Fold.resize_size(resize.data, uncounted)}

          %{run: run} = Fold.fold(run, pass, %{}, %{starts: starts, resize: resize})
          {run, pass ++ projected}
        end)

      run
    end

    # Every order of arrival, as one pass each, and split into two passes at every point.
    defp every_arrival(events) do
      for order <- permutations(events),
          passes <- [
            Enum.map(order, &[&1])
            | for(at <- 0..length(order), do: Enum.split(order, at) |> Tuple.to_list())
          ],
          do: passes
    end

    defp assert_every_arrival(events, members, terminal) do
      for passes <- every_arrival(events) do
        run = arrive(passes)
        order = passes |> Enum.map(fn pass -> Enum.map(pass, & &1.sequence) end) |> inspect()
        assert shown(run) == members, "members after #{order}"
        assert size(run) == terminal, "terminal after #{order}"
      end
    end

    test "an agent's session, then a bare one: the agent's fields stay" do
      agent = agent(2, "claude", pty(120, 40))
      assert_every_arrival([agent, bare(5, pty(80, 24))], shown_as(agent), {120, 40})
    end

    test "a bare session, then an agent's with a higher sequence: the agent's fields win" do
      agent = agent(5, "claude", pty(120, 40))
      assert_every_arrival([bare(2, pty(80, 24)), agent], shown_as(agent), {120, 40})
    end

    test "a bare session arrives first with the higher sequence: the agent's fields show" do
      agent = agent(2, "claude", pty(120, 40))
      helper = bare(5, pty(80, 24))
      %{run: run} = Fold.fold(@run, [helper])
      assert run.runtime == "git"
      assert size(run) == {80, 24}

      %{run: run} = Fold.fold(run, [agent], %{}, %{starts: [helper]})
      assert shown(run) == shown_as(agent)
      assert size(run) == {120, 40}
    end

    test "a bare session on pipes leaves an agent's terminal, and the other way round" do
      on_pty = agent(2, "claude", pty(120, 40))
      assert_every_arrival([on_pty, bare(5)], shown_as(on_pty), {120, 40})

      on_pipes = agent(2)
      assert_every_arrival([on_pipes, bare(5, pty(80, 24))], shown_as(on_pipes), {nil, nil})
    end

    test "a run whose only session is bare shows it" do
      event = bare(3, pty(80, 24))
      %{run: run} = Fold.fold(@run, [event])
      assert shown(run) == {"git", nil, "git", ["status"], "/home/dev/app", true, nil}
      assert size(run) == {80, 24}

      assert shown_as(event) == shown(run)
    end

    test "of two bare sessions, the first by sequence shows" do
      first = bare(2, pty(80, 24)) |> put_in([:data, "command"], "sh")
      second = bare(5, pty(100, 30))
      assert_every_arrival([first, second], shown_as(first), {80, 24})
    end

    test "of two agents' sessions, the last shows, as without a bare one" do
      first = agent(2, "claude", pty(120, 40))
      last = agent(5, "codex", pty(100, 30))
      assert_every_arrival([first, last], shown_as(last), {100, 30})
      assert_every_arrival([first, bare(3, pty(80, 24)), last], shown_as(last), {100, 30})
      assert_every_arrival([first, last, bare(7, pty(80, 24))], shown_as(last), {100, 30})
      assert_every_arrival([bare(1, pty(80, 24)), first, last], shown_as(last), {100, 30})
    end

    test "a resize competes with the start that counts, and never with one that does not" do
      on_pty = agent(2, "claude", pty(120, 40))

      # The agent's, a resize, then the bare start.
      assert_every_arrival([on_pty, resized(3, 90, 30), bare(5, pty(80, 24))], shown_as(on_pty), {
        90,
        30
      })

      # The bare start has the highest sequence and does not count, and a resize below it
      # still beats the agent's start below that.
      assert_every_arrival([on_pty, resized(4, 90, 30), bare(5, pty(80, 24))], shown_as(on_pty), {
        90,
        30
      })

      # The agent's start after the resize: its size, in any order.
      later = agent(6, "claude", pty(120, 40))

      assert_every_arrival([bare(2, pty(80, 24)), resized(4, 90, 30), later], shown_as(later), {
        120,
        40
      })

      # A bare start replaced by a lower one, with a resize between the two.
      lower = bare(2, pty(80, 24))

      assert_every_arrival([lower, resized(3, 90, 30), bare(5, pty(100, 30))], shown_as(lower), {
        90,
        30
      })

      # A bare start replaced by a lower one, with a resize below both.
      assert_every_arrival([resized(1, 90, 30), lower, bare(5, pty(100, 30))], shown_as(lower), {
        80,
        24
      })

      # Only a bare session: it counts against a resize, whichever is later.
      assert_every_arrival([resized(1, 90, 30), lower], shown_as(lower), {80, 24})
      assert_every_arrival([lower, resized(3, 90, 30)], shown_as(lower), {90, 30})
    end

    test "a resize that is not a size takes no part when a start replaces a bare one" do
      on_pty = agent(2, "claude", pty(120, 40))
      invalid = event(6, "run.resized", %{"cols" => 0, "rows" => 24})
      assert_every_arrival([on_pty, invalid, bare(5, pty(80, 24))], shown_as(on_pty), {120, 40})
    end

    test "any other value of bare is no mark: the highest sequence decides, as without it" do
      for value <- [false, "true", 1, nil, %{}, [true]] do
        first = agent(2, "claude", pty(120, 40))
        last = agent(5, "git", Map.merge(pty(80, 24), %{"bare" => value}))
        assert_every_arrival([first, last], shown_as(last), {80, 24})
        assert_every_arrival([bare(1), first, last], shown_as(last), {80, 24})
      end
    end

    test "a helper's resize leaves the agent's size, in any order of arrival" do
      on_pty = agent(2, "claude", pty(120, 40))
      helper = bare(5, pty(80, 24))
      assert_every_arrival([on_pty, helper, resized(6, 100, 30, 2)], shown_as(on_pty), {120, 40})

      # The agent's resize stands, before the helper and after it.
      assert_every_arrival(
        [on_pty, resized(3, 90, 30, 1), helper, resized(6, 100, 30, 2)],
        shown_as(on_pty),
        {90, 30}
      )

      assert_every_arrival(
        [on_pty, helper, resized(6, 100, 30, 2), resized(7, 90, 30, 1)],
        shown_as(on_pty),
        {90, 30}
      )

      # A resize with no `session` counts.
      assert_every_arrival([on_pty, helper, resized(6, 100, 30)], shown_as(on_pty), {100, 30})
    end

    test "a helper's resize shows no size on an agent on pipes" do
      on_pipes = agent(2)

      assert_every_arrival(
        [on_pipes, bare(5, pty(80, 24)), resized(6, 100, 30, 2)],
        shown_as(on_pipes),
        {nil, nil}
      )
    end

    test "with only helpers, the resizes of the one the run shows count" do
      first = bare(2, Map.merge(pty(80, 24), %{"session" => 1}))
      second = bare(5, Map.merge(pty(100, 30), %{"session" => 2}))

      assert_every_arrival(
        [first, resized(3, 90, 30, 1), second, resized(6, 70, 20, 2)],
        shown_as(first),
        {90, 30}
      )

      assert_every_arrival([first, second, resized(6, 70, 20, 2)], shown_as(first), {80, 24})
      assert_every_arrival([first, second, resized(6, 70, 20, 1)], shown_as(first), {70, 20})
      assert_every_arrival([first, second, resized(6, 70, 20)], shown_as(first), {70, 20})

      # An agent replaces the first helper: its resizes then count no more.
      on_pty = agent(9, "claude", Map.merge(pty(120, 40), %{"session" => 3}))
      assert_every_arrival([first, resized(10, 90, 30, 1), on_pty], shown_as(on_pty), {120, 40})
    end

    test "a `session` that is not a number is no session: the resize counts" do
      on_pty = agent(2, "claude", pty(120, 40))

      for session <- ["2", 0, 2.0, nil] do
        resize = event(6, "run.resized", %{"cols" => 100, "rows" => 30, "session" => session})
        assert_every_arrival([on_pty, bare(5), resize], shown_as(on_pty), {100, 30})
      end

      # With the same value on the bare start, the fold sets no number for that start.
      for session <- ["2", 0, 2.0] do
        helper = bare(5, %{"session" => session})
        resize = event(6, "run.resized", %{"cols" => 100, "rows" => 30, "session" => session})
        assert_every_arrival([on_pty, helper, resize], shown_as(on_pty), {100, 30})
      end
    end

    test "the sessions whose resizes do not count" do
      start = fn sequence, data -> %{sequence: sequence, data: data} end

      assert Fold.uncounted_sessions([]) == MapSet.new()

      assert Fold.uncounted_sessions([
               start.(2, %{"session" => 1}),
               start.(5, %{"session" => 2, "bare" => true}),
               start.(7, %{"session" => 3, "bare" => true}),
               start.(8, %{"bare" => true})
             ]) == MapSet.new([2, 3])

      assert Fold.uncounted_sessions([
               start.(5, %{"session" => 2, "bare" => true}),
               start.(7, %{"session" => 3, "bare" => true})
             ]) == MapSet.new([3])

      assert Fold.uncounted_sessions([start.(5, %{"session" => 2, "bare" => "true"})]) ==
               MapSet.new()
    end
  end

  describe "dev.qory.session.exited" do
    test "without what the session used is folded into nothing, a refused join's included" do
      refused = %{
        "session" => 1,
        "state" => "failed",
        "exit_code" => -1,
        "reason" => "image_unknown",
        "duration_ms" => 0
      }

      ended = %{"session" => 1, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 900}

      for data <- [refused, ended] do
        acc = Fold.fold(@run, [event(4, "session.exited", data)])

        assert acc.run == @run
        assert acc.latest == %{}
        assert {acc.connections, acc.log_chunks} == {%{}, []}
        assert Fold.ranks("dev.qory.session.exited") == []
      end

      %{run: run} =
        Fold.fold(@run, [started(2), session_started(3), event(9, "session.exited", ended)])

      assert {run.state, run.exited_at, run.exit_code, run.reason} ==
               {"running", nil, nil, nil}
    end

    defp used(sequence, extra) do
      data = %{"session" => sequence, "state" => "succeeded", "exit_code" => 0}
      event(sequence, "session.exited", Map.merge(data, extra))
    end

    test "keeps the highest peak memory and the sum of the CPU time, in any order" do
      events = [
        used(4, %{"peak_memory_bytes" => 10_522_669_875, "cpu_time_ms" => 2_460_000}),
        used(7, %{"peak_memory_bytes" => 4_294_967_296, "cpu_time_ms" => 60_000}),
        used(9, %{"cpu_time_ms" => 1})
      ]

      for order <- [events, Enum.reverse(events)] do
        %{run: run} = Fold.fold(@run, order)
        assert {run.peak_memory_bytes, run.cpu_time_ms} == {10_522_669_875, 2_520_001}
      end

      # One pass or three, the values are the same: an event is folded once.
      run =
        Enum.reduce(events, @run, fn event, run -> Fold.fold(run, [event]).run end)

      assert {run.peak_memory_bytes, run.cpu_time_ms} == {10_522_669_875, 2_520_001}
    end

    test "a zero is a value that was reported; a session that reported none changes nothing" do
      %{run: run} =
        Fold.fold(@run, [used(4, %{"peak_memory_bytes" => 0, "cpu_time_ms" => 0}), used(5, %{})])

      assert {run.peak_memory_bytes, run.cpu_time_ms} == {0, 0}

      %{run: run} = Fold.fold(@run, [used(4, %{"cpu_time_ms" => 12})])
      assert {run.peak_memory_bytes, run.cpu_time_ms} == {nil, 12}
    end

    test "a value that is not an integer from 0 to the largest bigint is absent" do
      for value <- [-1, 9_223_372_036_854_775_808, 1.5, "1024", nil, true, %{}] do
        %{run: run} =
          Fold.fold(@run, [used(4, %{"peak_memory_bytes" => value, "cpu_time_ms" => value})])

        assert {run.peak_memory_bytes, run.cpu_time_ms} == {nil, nil}, inspect(value)
      end
    end

    test "a sum of CPU time past the largest bigint stays at it" do
      largest = 9_223_372_036_854_775_807

      %{run: run} =
        Fold.fold(@run, [
          used(4, %{"cpu_time_ms" => largest}),
          used(5, %{"cpu_time_ms" => 1})
        ])

      assert run.cpu_time_ms == largest
    end

    defp session_end(session, state, reason) do
      data = %{"session" => session, "state" => state, "exit_code" => 1, "reason" => reason}
      event(session + 3, "session.exited", data)
    end

    test "keeps the number of the session that paused at the model keys' limit" do
      events = [
        session_end(1, "succeeded", nil),
        session_end(2, "paused", "model_key_limit")
      ]

      for order <- [events, Enum.reverse(events)] do
        assert Fold.fold(@run, order).run.paused_session == 2
      end

      # The shape of a pause from a gateway of the earlier contract counts too.
      assert Fold.fold(@run, [session_end(3, "cancelled", "model_key_limit")]).run.paused_session ==
               3
    end

    test "of two sessions that paused keeps the higher number, in any order and pass" do
      events = [
        session_end(2, "paused", "model_key_limit"),
        session_end(3, "paused", "model_key_limit")
      ]

      for order <- [events, Enum.reverse(events)] do
        assert Fold.fold(@run, order).run.paused_session == 3
        run = Enum.reduce(order, @run, fn event, run -> Fold.fold(run, [event]).run end)
        assert run.paused_session == 3
      end
    end

    test "an end that is no pause, or that has no session number, keeps no session" do
      ends = [
        session_end(2, "failed", "model_key_limit"),
        session_end(2, "paused", nil),
        session_end(2, "paused", "stopped"),
        session_end(2, "succeeded", "model_key_limit"),
        event(5, "session.exited", %{"state" => "paused", "reason" => "model_key_limit"}),
        event(5, "session.exited", %{
          "session" => 0,
          "state" => "paused",
          "reason" => "model_key_limit"
        })
      ]

      for event <- ends do
        assert Fold.fold(@run, [event]).run.paused_session == nil, inspect(event.data)
      end
    end
  end

  describe "about of dev.qory.run.started" do
    defp about(about), do: Fold.fold(@run, [started(2, %{"about" => about})]).run

    defp subject(type, ref, extra \\ %{}),
      do: Map.merge(%{"type" => type, "ref" => ref}, extra)

    # `n` bytes, of characters of two bytes and one more of one when `n` is odd.
    defp bytes(n), do: String.duplicate("é", div(n, 2)) <> String.duplicate("a", rem(n, 2))

    defp subject_refs(run), do: Enum.map(run.about_subjects, &{&1["type"], &1["ref"]})

    test "keeps the kind, the title, the subjects and the details as sent" do
      run =
        about(%{
          "kind" => "implementation",
          "title" => "Fix the login redirect",
          "subjects" => [
            subject("ticket", "ENG-17", %{
              "url" => "https://tracker.example.com/ENG-17",
              "title" => "Login redirects to the wrong page"
            }),
            subject("pull request", "#412")
          ],
          "details" => %{"ticket" => %{"priority" => "high"}, "attempt" => 2}
        })

      assert run.about_kind == "implementation"
      assert run.about_title == "Fix the login redirect"

      assert run.about_subjects == [
               %{
                 "type" => "ticket",
                 "ref" => "ENG-17",
                 "url" => "https://tracker.example.com/ENG-17",
                 "title" => "Login redirects to the wrong page"
               },
               %{"type" => "pull request", "ref" => "#412"}
             ]

      assert run.about_details == %{"ticket" => %{"priority" => "high"}, "attempt" => 2}
    end

    test "a start without about says nothing about the run" do
      %{run: run} = Fold.fold(@run, [started(2)])

      assert {run.about_kind, run.about_title, run.about_subjects, run.about_details} ==
               {nil, nil, [], nil}
    end

    test "an about that is not an object is ignored" do
      for about <- ["Fix the login redirect", ["implementation"], 3, true, nil] do
        run = about(about)

        assert {run.about_kind, run.about_title, run.about_subjects, run.about_details} ==
                 {nil, nil, [], nil}

        assert run.host == "dev-laptop"
      end
    end

    test "the kind is kept up to 64 bytes and dropped whole past them" do
      assert about(%{"kind" => bytes(64)}).about_kind == bytes(64)
      assert about(%{"kind" => "a"}).about_kind == "a"

      for kind <- [bytes(65), "", 64, ["implementation"]] do
        run = about(%{"kind" => kind, "title" => "Fix the login redirect"})
        assert {run.about_kind, run.about_title} == {nil, "Fix the login redirect"}
      end
    end

    test "the title is kept up to 256 bytes and dropped whole past them" do
      assert about(%{"title" => bytes(256)}).about_title == bytes(256)
      assert about(%{"title" => "a"}).about_title == "a"

      for title <- [bytes(257), "", 256, %{"text" => "Fix"}] do
        run = about(%{"title" => title, "kind" => "implementation"})
        assert {run.about_title, run.about_kind} == {nil, "implementation"}
      end
    end

    test "details are kept up to 8192 bytes encoded and dropped whole past them" do
      # `{"k":"` and `"}` are eight bytes around the value.
      fits = %{"k" => String.duplicate("a", 8184)}
      assert byte_size(Jason.encode!(fits)) == 8192
      assert about(%{"details" => fits}).about_details == fits

      over = %{"k" => String.duplicate("a", 8185)}
      run = about(%{"details" => over, "kind" => "implementation"})
      assert {run.about_details, run.about_kind} == {nil, "implementation"}

      # Counted in bytes, not characters.
      wide = %{"k" => String.duplicate("é", 4093)}
      assert byte_size(Jason.encode!(wide)) == 8194
      assert about(%{"details" => wide}).about_details == nil

      assert about(%{"details" => %{}}).about_details == %{}
    end

    test "details nested deeper than 4 levels are dropped whole, an array counting as a level" do
      for details <- [
            %{"a" => %{"b" => %{"c" => 1}}},
            %{"a" => %{"b" => %{"c" => %{"d" => 1}}}},
            %{"a" => [%{"b" => [1, 2]}]},
            %{"a" => [[["x"]]]},
            %{"a" => [[[]]]}
          ] do
        assert about(%{"details" => details}).about_details == details
      end

      for details <- [
            %{"a" => %{"b" => %{"c" => %{"d" => %{"e" => 1}}}}},
            %{"a" => [%{"b" => [[1]]}]},
            %{"a" => [[[[]]]]},
            %{"shallow" => 1, "deep" => [[[%{}]]]}
          ] do
        run = about(%{"details" => details, "title" => "Fix the login redirect"})
        assert {run.about_details, run.about_title} == {nil, "Fix the login redirect"}
      end
    end

    test "details are measured as the event carries them, <, > and & six bytes each" do
      # `{"k":"` and `"}` are eight bytes around the value, and `<`, `>` and `&` are written
      # `\u003c`, `\u003e` and `\u0026` in the event: five bytes more each.
      fits = %{"k" => "<>&" <> String.duplicate("a", 8184 - 18)}
      assert about(%{"details" => fits}).about_details == fits

      over = %{"k" => "<>&" <> String.duplicate("a", 8184 - 17)}
      assert byte_size(Jason.encode!(over)) < 8192
      assert about(%{"details" => over}).about_details == nil
    end

    test "a details key is 1 to 64 bytes at every level, or the details are dropped whole" do
      key = String.duplicate("k", 64)

      for details <- [%{key => 1}, %{"a" => %{key => [%{key => true}]}}] do
        assert about(%{"details" => details}).about_details == details
      end

      for details <- [
            %{(key <> "k") => 1},
            %{"" => 1},
            %{"a" => %{(key <> "k") => 1}},
            %{"a" => [%{"" => 1}]}
          ] do
        run = about(%{"details" => details, "kind" => "implementation"})
        assert {run.about_details, run.about_kind} == {nil, "implementation"}
      end
    end

    test "a string with a control character drops what holds it" do
      for bad <- ["\u0000", "\a", "\n", "\u007F", "\u0085", "\u009F", "\u2028", "\u2029"] do
        run = about(%{"kind" => "imple#{bad}mentation", "title" => "Fix the#{bad} build"})
        assert {run.about_kind, run.about_title} == {nil, nil}

        run =
          about(%{
            "subjects" => [
              subject("ticket", "ENG-1#{bad}"),
              subject("ticket", "ENG-2", %{
                "url" => "https://example.com/ENG-2#{bad}",
                "title" => "Login#{bad}"
              })
            ]
          })

        assert run.about_subjects == [%{"type" => "ticket", "ref" => "ENG-2"}]

        for details <- [
              %{"a#{bad}" => 1},
              %{"a" => "b#{bad}"},
              %{"a" => [%{"b" => ["c#{bad}"]}]},
              %{"a" => %{"b#{bad}" => 1}}
            ] do
          assert about(%{"details" => details}).about_details == nil
        end
      end

      kept = %{"a" => "é and a no-break space,\u00A0are fine"}
      assert about(%{"details" => kept, "title" => "é \u00A0"}).about_details == kept
    end

    test "details that are not an object are dropped" do
      for details <- [[%{"a" => 1}], "priority: high", 1, nil] do
        assert about(%{"details" => details}).about_details == nil
      end
    end

    test "a subject without a valid type or ref is dropped on its own" do
      run =
        about(%{
          "subjects" => [
            subject("ticket", "ENG-17"),
            "ticket ENG-18",
            %{"type" => "ticket"},
            %{"ref" => "ENG-19"},
            subject("Ticket", "ENG-20"),
            subject("pull  request", "#1"),
            subject("pull request ", "#2"),
            subject("-ticket", "ENG-21"),
            subject("", "ENG-22"),
            subject(String.duplicate("a", 65), "ENG-23"),
            subject(String.duplicate("a", 64), "ENG-24"),
            subject("ticket", ""),
            subject("ticket", 25),
            subject("ticket", bytes(257)),
            subject("ticket", bytes(256)),
            subject(7, "ENG-26"),
            subject("work_item.v2", "a"),
            subject("pull request", "#412")
          ]
        })

      assert subject_refs(run) == [
               {"ticket", "ENG-17"},
               {String.duplicate("a", 64), "ENG-24"},
               {"ticket", bytes(256)},
               {"work_item.v2", "a"},
               {"pull request", "#412"}
             ]
    end

    test "subjects that are not a list are none" do
      for subjects <- [subject("ticket", "ENG-17"), "ENG-17", nil] do
        assert about(%{"subjects" => subjects}).about_subjects == []
      end
    end

    test "a subject's title is kept up to 256 bytes and dropped from that subject alone" do
      run =
        about(%{
          "subjects" => [
            subject("ticket", "ENG-1", %{"title" => bytes(256)}),
            subject("ticket", "ENG-2", %{"title" => bytes(257)}),
            subject("ticket", "ENG-3", %{"title" => ""}),
            subject("ticket", "ENG-4", %{"title" => 4}),
            subject("ticket", "ENG-5", %{"title" => "a"})
          ]
        })

      assert run.about_subjects == [
               %{"type" => "ticket", "ref" => "ENG-1", "title" => bytes(256)},
               %{"type" => "ticket", "ref" => "ENG-2"},
               %{"type" => "ticket", "ref" => "ENG-3"},
               %{"type" => "ticket", "ref" => "ENG-4"},
               %{"type" => "ticket", "ref" => "ENG-5", "title" => "a"}
             ]
    end

    test "a url is kept only when absolute http or https with a host and no user, up to 2048 bytes" do
      long = "https://example.com/" <> String.duplicate("a", 2028)
      assert byte_size(long) == 2048

      kept = [long, "http://example.com", "https://tracker.example.com/ENG-17?tab=1#top"]

      dropped = [
        long <> "a",
        "javascript:alert(1)",
        "ftp://x",
        "/ENG-17",
        "ENG-17",
        "tracker.example.com/ENG-17",
        "//tracker.example.com/ENG-17",
        "http:///ENG-17",
        "https://",
        "mailto:someone@example.com",
        "https://user@tracker.example.com/ENG-17",
        "https://user:secret@tracker.example.com/ENG-17",
        "https://example.com/a b",
        "",
        17
      ]

      for url <- kept do
        assert [%{"url" => ^url}] =
                 about(%{"subjects" => [subject("ticket", "1", %{"url" => url})]}).about_subjects
      end

      for url <- dropped do
        assert about(%{"subjects" => [subject("ticket", "1", %{"url" => url, "title" => "t"})]}).about_subjects ==
                 [%{"type" => "ticket", "ref" => "1", "title" => "t"}]
      end
    end

    test "a url with a user name, or a user name and password, is dropped; the subject stays" do
      for url <- [
            "https://user@tracker.example.com/ENG-17",
            "https://user:secret@tracker.example.com/ENG-17"
          ] do
        run = about(%{"subjects" => [subject("ticket", "ENG-17", %{"url" => url})]})
        assert run.about_subjects == [%{"type" => "ticket", "ref" => "ENG-17"}]
      end
    end

    test "subjects are de-duplicated by type and ref, the first winning, then cut to 16" do
      subjects =
        [
          subject("ticket", "ENG-0", %{"title" => "first"}),
          subject("ticket", "invalid", %{"type" => "Ticket"}),
          subject("ticket", "ENG-0", %{"title" => "second"}),
          subject("pull request", "ENG-0")
        ] ++ for(n <- 1..20, do: subject("ticket", "ENG-#{n}"))

      run = about(%{"subjects" => subjects})

      assert length(run.about_subjects) == 16
      assert hd(run.about_subjects) == %{"type" => "ticket", "ref" => "ENG-0", "title" => "first"}

      assert subject_refs(run) ==
               [{"ticket", "ENG-0"}, {"pull request", "ENG-0"}] ++
                 for(n <- 1..14, do: {"ticket", "ENG-#{n}"})
    end

    test "a later run.started replaces it, member by member; an earlier one does not" do
      first = %{
        "kind" => "implementation",
        "title" => "Fix the login redirect",
        "subjects" => [subject("ticket", "ENG-17")],
        "details" => %{"attempt" => 1}
      }

      second = %{
        "title" => "Fix the login redirect again",
        "subjects" => [subject("pull request", "#412")]
      }

      %{run: run, latest: latest} = Fold.fold(@run, [started(2, %{"about" => first})])
      %{run: run} = Fold.fold(run, [started(5, %{"about" => second})], latest)

      assert {run.about_kind, run.about_title, subject_refs(run), run.about_details} ==
               {nil, "Fix the login redirect again", [{"pull request", "#412"}], nil}

      %{run: run, latest: latest} = Fold.fold(@run, [started(5, %{"about" => second})])
      %{run: run} = Fold.fold(run, [started(2, %{"about" => first})], latest)
      assert run.about_title == "Fix the login redirect again"

      %{run: run} = Fold.fold(@run, [started(2, %{"about" => first}), started(5)])

      assert {run.about_kind, run.about_title, run.about_subjects, run.about_details} ==
               {nil, nil, [], nil}
    end
  end

  describe "dev.qory.run.resized" do
    test "moves the run to the new size, the later by sequence deciding in any order" do
      events = [session_started(2, pty(120, 40)), resized(6, 100, 30), resized(9, 80, 24)]

      for order <- [
            events,
            Enum.reverse(events),
            [Enum.at(events, 1) | [hd(events), List.last(events)]]
          ] do
        %{run: run} = Fold.fold(@run, order)
        assert {run.terminal_cols, run.terminal_rows} == {80, 24}
      end
    end

    test "across passes, the sequence already projected decides" do
      %{run: run} = Fold.fold(@run, [resized(9, 80, 24)])
      assert {run.terminal_cols, run.terminal_rows} == {80, 24}

      # The session's start and an earlier resize arrive after: neither takes the size back.
      %{run: run} =
        Fold.fold(run, [session_started(2, pty(120, 40)), resized(6, 100, 30)], %{}, %{
          resize: %{sequence: 9, size: {80, 24}}
        })

      assert {run.terminal_cols, run.terminal_rows} == {80, 24}
      assert run.interactive == true
    end

    test "a resize that is not a size changes nothing" do
      %{run: run} =
        Fold.fold(@run, [
          session_started(2, pty(120, 40)),
          resized(6, 0, 30),
          event(7, "run.resized", %{})
        ])

      assert {run.terminal_cols, run.terminal_rows} == {120, 40}

      assert %{run: ^run} = Fold.fold(run, [resized(8, 0, 30)], %{}, %{starts: []})
    end

    test "it has no rank" do
      assert Fold.ranks("dev.qory.run.resized") == []
    end
  end

  describe "dev.qory.run.policy_applied" do
    @digest String.duplicate("ab", 32)

    test "keeps both digests" do
      data = %{"digest" => @digest, "run_configuration" => "sha256=" <> @digest}
      %{run: run} = Fold.fold(@run, [event(3, "run.policy_applied", data)])

      assert run.policy_digest == @digest
      assert run.run_configuration_digest == "sha256=" <> @digest
    end

    test "the highest sequence decides, in whatever order they come" do
      early = event(3, "run.policy_applied", %{"digest" => "early"})
      late = event(8, "run.policy_applied", %{"digest" => "late"})

      assert Fold.fold(@run, [late, early]).run.policy_digest == "late"

      %{run: run, latest: latest} = Fold.fold(@run, [late])
      assert Fold.fold(run, [early], latest).run.policy_digest == "late"
    end
  end

  describe "dev.qory.run.heartbeat" do
    test "records the beat at the time this server received it" do
      %{run: run} = Fold.fold(%{@run | state: "running"}, [heartbeat(5, 30)])

      assert run.last_heartbeat_at == at(105)
      assert run.elapsed_seconds == 30
      assert run.heartbeat_interval_seconds == 30
      assert run.state == "running"
    end

    test "the highest sequence decides, whatever Forager's clock says" do
      # The later beat is dated before the earlier one: a clock that was set back.
      later = heartbeat(9, 60, 30, 3)
      earlier = heartbeat(5, 30, 15, 50)

      %{run: run, latest: latest} = Fold.fold(@run, [later])
      %{run: run} = Fold.fold(run, [earlier], latest)

      assert run.last_heartbeat_at == later.received_at
      assert run.elapsed_seconds == 60
      assert run.heartbeat_interval_seconds == 30
      assert Fold.fold(@run, [earlier, later]).run == run
    end

    test "a beat dated in the future does not mask the beats after it" do
      future = heartbeat(5, 30, 30, 86_400 * 365)
      next = heartbeat(6, 60)

      %{run: run} = Fold.fold(@run, [future, next])
      assert run.last_heartbeat_at == next.received_at
      assert run.elapsed_seconds == 60
    end

    test "an interval outside 1..3600 is read as absent" do
      for interval <- [0, -5, 3601, 2_000_000_000, "30"] do
        %{run: run} = Fold.fold(@run, [heartbeat(5, 30, interval)])
        assert run.heartbeat_interval_seconds == nil
        assert run.last_heartbeat_at == at(105)
      end

      assert Fold.fold(@run, [heartbeat(5, 30, 3600)]).run.heartbeat_interval_seconds == 3600
    end

    test "a lost run that beats again is running again" do
      lost = %{@run | state: "lost", lost_at: at(100), last_heartbeat_at: at(10)}
      %{run: run} = Fold.fold(lost, [heartbeat(7, 120)], %{"dev.qory.run.heartbeat" => 4})

      assert run.state == "running"
      assert run.lost_at == nil
    end

    test "through a gateway, only the attaching instance's beat or start revives a lost run" do
      lost =
        Map.merge(@run, %{
          state: "lost",
          lost_at: at(100),
          last_heartbeat_at: at(10),
          run_key_payload: "{}",
          gateway_instance_id: "i_attaching"
        })

      latest = %{"dev.qory.run.heartbeat" => 4}
      other = fn event -> Map.put(event, :node_instance_id, "i_other") end

      # Another instance's beat or start changes nothing of the run's liveness: no revive,
      # no heartbeat, no offset, so a refold of it gives the same.
      for events <- [[other.(heartbeat(7, 120))], [other.(started(8))]] do
        %{run: run, beat: beat} = Fold.fold(lost, events, latest)
        assert {run.state, run.lost_at, run.last_heartbeat_at} == {"lost", at(100), at(10)}
        assert Map.get(run, :clock_offset_ms) == Map.get(lost, :clock_offset_ms)
        assert beat == nil
      end

      # The attaching instance's beat revives it, after another's or alone, and so does one
      # stored before its instance was kept.
      for events <- [
            [
              other.(heartbeat(7, 120)),
              Map.put(heartbeat(8, 150), :node_instance_id, "i_attaching")
            ],
            [heartbeat(7, 120)]
          ] do
        assert %{state: "running", lost_at: nil} = Fold.fold(lost, events, latest).run
      end

      # A run with no instance kept, and a direct run, take any instance's beat.
      for run <- [%{lost | gateway_instance_id: nil}, Map.delete(lost, :run_key_payload)] do
        assert Fold.fold(run, [other.(heartbeat(7, 120))], latest).run.state == "running"
      end
    end

    test "a beat revives by the registration's interval, before its own" do
      # The run's beats arrive 100 s after their time; this one 550 s after, so it counts as
      # heard at 407 s (its time, the offset and the tolerance), 150 s before its arrival:
      # within three intervals of 100 s, not of 30 or 10.
      lost =
        %{@run | state: "lost", lost_at: at(100), last_heartbeat_at: at(10)}
        |> Map.put(:clock_offset_ms, 100_000)

      late = fn interval -> %{heartbeat(7, 120, interval) | received_at: at(557)} end
      latest = %{"dev.qory.run.heartbeat" => 4}
      registered = Map.put(lost, :registration_interval_seconds, 100)

      assert %{state: "lost", last_heartbeat_at: heard} = Fold.fold(lost, [late.(0)], latest).run
      assert heard == at(407)
      assert Fold.fold(registered, [late.(0)], latest).run.state == "running"
      assert Fold.fold(registered, [late.(30)], latest).run.state == "running"

      # The registration's interval wins when it is the shorter too.
      short = Map.put(lost, :registration_interval_seconds, 10)
      assert Fold.fold(short, [late.(100)], latest).run.state == "lost"

      # Without a registration, the beat's own interval decides.
      assert Fold.fold(lost, [late.(100)], latest).run.state == "running"
    end

    test "an earlier beat arriving late does not revive a lost run" do
      lost = %{@run | state: "lost", lost_at: at(100), last_heartbeat_at: at(10)}
      %{run: run} = Fold.fold(lost, [heartbeat(3, 5)], %{"dev.qory.run.heartbeat" => 4})

      assert run.state == "lost"
      assert run.lost_at == at(100)
      assert run.last_heartbeat_at == at(10)
    end

    test "a run that ended is not revived" do
      for state <- ~w(completed failed cancelled) do
        %{run: run} = Fold.fold(%{@run | state: state}, [heartbeat(5, 30)])
        assert run.state == state
      end
    end

    test "a beat counts by its own time within the run's clock offset, never after its arrival" do
      # The offset the run's beats set: received 100 s after their time.
      run = %{@run | state: "running"} |> Map.put(:clock_offset_ms, 100_000)

      # Received on time, a little faster than the others, or an hour late.
      fast = %{heartbeat(5, 30) | received_at: at(95)}
      late = %{heartbeat(6, 60) | received_at: at(3606)}

      assert %{last_heartbeat_at: heard, clock_offset_ms: 90_000} = Fold.fold(run, [fast]).run
      assert heard == at(95)

      assert %{last_heartbeat_at: heard, clock_offset_ms: 100_000} = Fold.fold(run, [late]).run
      assert heard == at(6 + 100 + 300)
    end

    test "the offset is the smallest over every beat, whatever its sequence or order" do
      beats = [
        %{heartbeat(5, 30) | received_at: at(120)},
        %{heartbeat(6, 60) | received_at: at(70)},
        %{heartbeat(7, 90) | received_at: at(500)}
      ]

      offsets =
        for order <- [beats, Enum.reverse(beats), [Enum.at(beats, 2), Enum.at(beats, 0)]] do
          Enum.reduce(order, {@run, %{}}, fn beat, {run, latest} ->
            %{run: run, latest: latest} = Fold.fold(run, [beat], latest)
            {run, latest}
          end)
          |> elem(0)
          |> Map.get(:clock_offset_ms)
        end

      assert offsets == [64_000, 64_000, 115_000]
    end

    test "a replayed beat never moves the offset, and revives no lost run" do
      lost =
        %{@run | state: "lost", lost_at: at(400), last_heartbeat_at: at(105)}
        |> Map.put(:clock_offset_ms, 100_000)

      # Recorded at 200 s, sent at 3600 s.
      replayed = %{heartbeat(9, 200, 30, 200) | received_at: at(3600)}
      %{run: run} = Fold.fold(lost, [replayed], %{"dev.qory.run.heartbeat" => 4})

      assert run.clock_offset_ms == 100_000
      assert run.last_heartbeat_at == at(600)
      assert run.state == "lost"
      assert run.lost_at == at(400)

      # Nor a run whose start has not arrived.
      pending = Map.put(@run, :clock_offset_ms, 100_000)
      assert Fold.fold(pending, [replayed]).run.state == "pending"
    end

    test "a lost run revives on a beat heard within three of its intervals of its arrival" do
      lost = %{@run | state: "lost", lost_at: at(10)} |> Map.put(:clock_offset_ms, 100_000)

      # Heard at 3 × 30 s before its arrival, then a moment earlier.
      within = %{heartbeat(7, 120, 30, 3000) | received_at: at(3490)}
      without = %{within | received_at: at(3491)}

      assert Fold.fold(lost, [within]).run.state == "running"
      assert Fold.fold(lost, [without]).run.state == "lost"
    end

    test "a lower offset counts the last beat again, from what was projected" do
      # A beat folded alone counted at its arrival and revived the run; an earlier beat
      # that brings a lower offset comes after it.
      run = %{@run | state: "running", last_heartbeat_at: at(3600)}
      run = Map.put(run, :clock_offset_ms, 3_000_000)
      beat = %{time: at(600), received_at: at(3600)}
      projected = %{beat: beat}
      latest = %{"dev.qory.run.heartbeat" => 9}
      earlier = %{heartbeat(5, 30, 30, 100) | received_at: at(200)}

      %{run: counted} = Fold.fold(run, [earlier], latest, projected)

      assert counted.clock_offset_ms == 100_000
      assert counted.last_heartbeat_at == at(600 + 100 + 300)

      # The same beat folded with the lower offset already there counts the same.
      %{run: direct} =
        Fold.fold(
          %{@run | state: "lost"} |> Map.put(:clock_offset_ms, 100_000),
          [%{heartbeat(9, 270, 30, 600) | received_at: at(3600)}]
        )

      assert direct.last_heartbeat_at == counted.last_heartbeat_at
      assert direct.state == "lost"
    end

    test "a ping's clock offset is never the run's" do
      ping =
        event(
          1,
          "ping",
          %{"forager_version" => "v0.6.0", "contract_version" => 1, "interval_seconds" => 30}
        )

      ping = %{ping | received_at: at(51)}
      assert Map.get(Fold.fold(@run, [ping, started(2)]).run, :clock_offset_ms) == nil
    end
  end

  describe "dev.qory.run.log" do
    test "decodes the bytes, in sequence order" do
      events = [
        event(7, "run.log", %{"stream" => "stderr", "bytes" => Base.encode64("two\n")}),
        event(5, "run.log", %{"stream" => "stdout", "bytes" => Base.encode64(<<0, 255>>)})
      ]

      assert %{log_chunks: chunks, skipped_log_chunks: 0} = Fold.fold(@run, events)

      assert chunks == [
               %{sequence: 5, stream: "stdout", bytes: <<0, 255>>, step: nil},
               %{sequence: 7, stream: "stderr", bytes: "two\n", step: nil}
             ]
    end

    test "a session's chunk, resize and runtime event fold as without their session" do
      plain = [
        event(5, "run.log", %{"stream" => "stdout", "bytes" => Base.encode64("hi\n")}),
        event(6, "run.resized", %{"cols" => 100, "rows" => 30}),
        event(7, "runtime.started", %{"session_id" => "s", "source" => "startup"})
      ]

      of_a_session = Enum.map(plain, &put_in(&1, [:data, "session"], 1))

      assert Fold.fold(@run, of_a_session) == Fold.fold(@run, plain)
    end

    test "bytes that are not base64 are skipped and counted" do
      events = [
        event(5, "run.log", %{"stream" => "stdout", "bytes" => "not base64!"}),
        event(6, "run.log", %{"stream" => "stdout"}),
        event(7, "run.log", %{"stream" => "elsewhere", "bytes" => ""})
      ]

      assert %{log_chunks: [], skipped_log_chunks: 3} = Fold.fold(@run, events)
    end
  end

  describe "dev.qory.run.step_started and dev.qory.run.step_exited" do
    defp step_started(sequence, step, extra \\ %{}) do
      event(
        sequence,
        "run.step_started",
        Map.merge(
          %{"step" => step, "name" => "fetch git.example.com/acme/shop", "kind" => "fetch"},
          extra
        )
      )
    end

    defp step_exited(sequence, step, extra \\ %{}) do
      event(
        sequence,
        "run.step_exited",
        Map.merge(
          %{"step" => step, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 1840},
          extra
        )
      )
    end

    test "a start and its exit are one step; its log lines keep its number" do
      events = [
        step_started(3, 1),
        event(4, "run.log", %{"stream" => "stderr", "bytes" => Base.encode64("ok\n"), "step" => 1}),
        step_exited(5, 1),
        event(6, "run.log", %{"stream" => "stderr", "bytes" => Base.encode64("host\n")})
      ]

      assert %Fold{run: @run, steps: steps, log_chunks: chunks} = Fold.fold(@run, events)

      assert steps == %{
               1 => %{
                 name: "fetch git.example.com/acme/shop",
                 kind: "fetch",
                 started_sequence: 3,
                 started_at: at(3),
                 state: "succeeded",
                 exit_code: 0,
                 duration_ms: 1840,
                 exited_sequence: 5,
                 exited_at: at(5)
               }
             }

      assert Enum.map(chunks, &{&1.sequence, &1.step}) == [{4, 1}, {6, nil}]
    end

    test "a start's started_at is the step's start; without a valid one, the event's time" do
      machine = %{"name" => "start machine", "kind" => "machine"}

      steps =
        Fold.fold(@run, [
          step_started(3, 1, Map.put(machine, "started_at", "2026-10-01T09:58:41.600Z")),
          step_started(4, 2, %{"started_at" => "yesterday"}),
          step_started(5, 3, %{"started_at" => 1_700_000_000}),
          step_started(6, 4),
          step_started(7, 5, %{"started_at" => "2026-10-01T11:58:41.600+02:00"}),
          step_started(8, 6, %{"started_at" => "0999-10-01T09:58:41Z"})
        ]).steps

      assert steps[1].started_at == ~U[2026-10-01 09:58:41.600000Z]
      assert steps[1].started_sequence == 3
      assert steps[2].started_at == at(4)
      assert steps[3].started_at == at(5)
      assert steps[4].started_at == at(6)
      # Another offset is the same moment, kept in UTC.
      assert steps[5].started_at == ~U[2026-10-01 09:58:41.600000Z]
      # A year outside 1970 to 9999 is no start.
      assert steps[6].started_at == at(8)
    end

    test "a step without an exit has no state, which the projector writes as running" do
      assert %{1 => %{state: nil, exited_sequence: nil, started_sequence: 3}} =
               Fold.fold(@run, [step_started(3, 1)]).steps
    end

    test "an exit before its start is kept, and the start fills the rest" do
      assert %{1 => %{state: "failed", exit_code: 128, name: "compose", kind: "compose"}} =
               Fold.fold(@run, [
                 step_exited(9, 1, %{"state" => "failed", "exit_code" => 128}),
                 step_started(2, 1, %{"name" => "compose", "kind" => "compose"})
               ]).steps
    end

    test "of two starts or two exits with one number, the lower sequence decides, in any order" do
      events = [
        step_started(7, 1, %{"name" => "later"}),
        step_started(3, 1, %{"name" => "earlier"}),
        step_exited(9, 1, %{"state" => "cancelled", "exit_code" => -1}),
        step_exited(8, 1, %{"state" => "failed", "exit_code" => 2})
      ]

      for order <- [events, Enum.reverse(events)] do
        assert %{
                 1 => %{
                   name: "earlier",
                   started_sequence: 3,
                   state: "failed",
                   exit_code: 2,
                   exited_sequence: 8
                 }
               } = Fold.fold(@run, order).steps
      end
    end

    test "a step event whose step is not an integer from 1 folds nothing; such a log line has no step" do
      for step <- [0, -1, "1", 1.5, nil, 2_147_483_648] do
        assert Fold.fold(@run, [step_started(3, step), step_exited(4, step)]).steps == %{}

        log = event(5, "run.log", %{"stream" => "stderr", "bytes" => "", "step" => step})
        assert [%{step: nil}] = Fold.fold(@run, [log]).log_chunks
      end
    end

    test "a kind outside the eight is absent, and an exit's state outside the three, or none, is failed" do
      steps =
        Fold.fold(@run, [
          step_started(2, 1, %{"kind" => "deploy"}),
          step_exited(3, 1, %{"state" => "skipped"}),
          step_started(4, 2, %{"kind" => 7}),
          step_exited(5, 2, %{"state" => nil}),
          step_exited(6, 3) |> update_in([:data], &Map.delete(&1, "state"))
        ]).steps

      assert %{1 => %{kind: nil, state: "failed"}, 2 => %{kind: nil, state: "failed"}} = steps
      assert %{3 => %{state: "failed"}} = steps

      for kind <-
            ~w(fetch compose image build setup join wall push machine copy build_join merge commit after app host) do
        assert %{1 => %{kind: ^kind}} =
                 Fold.fold(@run, [step_started(2, 1, %{"kind" => kind})]).steps
      end
    end

    test "a cancelled exit is failed with the reason out_of_disk, and cancelled with any other or none" do
      for {reason, state} <- [
            {%{"reason" => "out_of_disk"}, "failed"},
            {%{"reason" => "timeout"}, "cancelled"},
            {%{}, "cancelled"}
          ] do
        exit = Map.merge(%{"state" => "cancelled", "exit_code" => 143}, reason)

        assert %{1 => %{state: ^state, exit_code: 143}} =
                 Fold.fold(@run, [step_started(2, 1), step_exited(3, 1, exit)]).steps
      end
    end

    test "integers outside their columns are absent, and a long name is cut" do
      steps =
        Fold.fold(@run, [
          step_started(2, 1, %{"name" => String.duplicate("é", 600)}),
          step_exited(3, 1, %{"exit_code" => 2_147_483_648, "duration_ms" => -1}),
          step_started(4, 2, %{"name" => 12}),
          step_exited(5, 2, %{"exit_code" => "0", "duration_ms" => 1.5})
        ]).steps

      assert byte_size(steps[1].name) == 1024
      assert %{exit_code: nil, duration_ms: nil} = steps[1]
      assert %{name: nil, exit_code: nil, duration_ms: nil} = steps[2]
    end

    test "steps leave the run as it is" do
      assert Fold.fold(@run, [step_started(2, 1), step_exited(3, 1)]).run == @run
    end
  end

  describe "dev.qory.run.egress" do
    test "one host on both channels is two deltas; a stack record may lack a path" do
      events = [
        egress(6, %{}),
        egress(7, %{"channel" => "stack", "rule" => "api.example.com"}),
        egress(8, %{"channel" => "stack", "decision" => "denied", "rule" => ""}),
        # Under a hidden harness, a stack request has no path and no path rule.
        egress(9, %{"channel" => "stack", "method" => "HTTPS", "credential" => "harness-1"}),
        # A channel the contract does not define is the run's proxy's.
        egress(10, %{"channel" => "other"}),
        egress(11, %{"channel" => 7})
      ]

      %{connections: connections} = Fold.fold(@run, events)

      assert map_size(connections) == 2

      assert %{attempts: 3, allowed: 3, denied: 0, last_sequence: 11} =
               connections[{"api.example.com", 443, "", "session"}]

      assert %{
               attempts: 3,
               allowed: 2,
               denied: 1,
               last_sequence: 9,
               last_credential: "harness-1",
               last_path_rule: nil
             } = connections[{"api.example.com", 443, "", "stack"}]
    end

    test "one delta per host, port and path, counting every attempt once" do
      events = [
        egress(6, %{}),
        egress(7, %{"decision" => "denied", "outcome" => "refused", "rule" => ""}),
        egress(8, %{
          "method" => "HTTPS",
          "path" => "/v1/messages",
          "request_method" => "POST"
        }),
        egress(9, %{"port" => 8443})
      ]

      %{connections: connections} = Fold.fold(@run, events)

      assert map_size(connections) == 3

      assert connections[{"api.example.com", 443, "", "session"}] == %{
               method: "CONNECT",
               attempts: 2,
               allowed: 1,
               denied: 1,
               last_decision: "denied",
               last_rule: "",
               last_outcome: "refused",
               last_mode: "enforce",
               last_path_rule: nil,
               last_credential: nil,
               last_request_method: nil,
               last_tool: nil,
               last_status: nil,
               last_sequence: 7,
               first_seen_at: at(6),
               last_seen_at: at(7)
             }

      assert %{attempts: 1, method: "HTTPS", last_request_method: "POST"} =
               connections[{"api.example.com", 443, "/v1/messages", "session"}]

      assert %{attempts: 1} = connections[{"api.example.com", 8443, "", "session"}]
    end

    test "a walled session's refusal of a run API request no session sent is a denied request to the run API" do
      refused =
        egress(6, %{
          "host" => "run-api.qory.invalid",
          "port" => 80,
          "method" => "HTTP",
          "channel" => "run_api",
          "rule" => "wall:run-api",
          "decision" => "denied",
          "outcome" => "refused",
          "status" => 403,
          "request_id" => "6f1c2a9e0b7d4e85",
          "request_method" => "POST",
          "path" => "/v1/runs/0193b1c2/verdict"
        })

      # It folds with the run proxy's requests to the run API, as each of them does.
      %{connections: connections} = Fold.fold(@run, [refused])

      assert %{
               attempts: 1,
               denied: 1,
               last_decision: "denied",
               last_outcome: "refused",
               last_rule: "wall:run-api",
               last_status: 403,
               last_request_method: "POST"
             } = connections[{"run-api.qory.invalid", 80, "/v1/runs/0193b1c2/verdict", "session"}]
    end

    test "a request to the run API that was asked to wait is an attempt, neither allowed nor denied" do
      api = fn sequence, status, decision ->
        egress(sequence, %{
          "host" => "run-api.qory.invalid",
          "port" => 80,
          "method" => "HTTP",
          "rule" => "wall:run-api",
          "decision" => decision,
          "status" => status,
          "path" => "/v1/runs/0193b1c2/work-item"
        })
      end

      counted = fn events ->
        [connection] = Map.values(Fold.fold(@run, events).connections)

        Map.take(connection, [:attempts, :allowed, :denied, :last_decision, :last_rule])
        |> Map.put(:status, connection.last_status)
      end

      assert counted.([api.(6, 429, "denied"), api.(7, 429, "denied")]) == %{
               attempts: 2,
               allowed: 0,
               denied: 0,
               last_decision: nil,
               last_rule: "wall:run-api",
               status: 429
             }

      assert %{attempts: 2, allowed: 1, denied: 0, last_decision: "allowed", status: 200} =
               counted.([api.(6, 429, "denied"), api.(7, 200, "allowed")])

      assert %{attempts: 3, allowed: 1, denied: 1, last_decision: nil, status: 429} =
               counted.([
                 api.(6, 200, "allowed"),
                 api.(7, 403, "denied"),
                 api.(8, 429, "denied")
               ])

      # Sent on, and answered with a 429: allowed, as any host's.
      assert %{attempts: 1, allowed: 1, last_decision: "allowed", status: 429} =
               counted.([api.(6, 429, "allowed")])
    end

    test "a 429 of another host counts by its decision" do
      %{connections: connections} =
        Fold.fold(@run, [
          egress(6, %{"status" => 429}),
          egress(7, %{"status" => 429, "decision" => "denied"})
        ])

      assert [%{attempts: 2, allowed: 1, denied: 1, last_decision: "denied"}] =
               Map.values(connections)
    end

    test "the highest sequence is the last, at equal times and against the clock" do
      events = [
        egress(6, %{"outcome" => "connected"}, 50),
        egress(7, %{"outcome" => "dial_failed"}, 50),
        egress(8, %{"outcome" => "refused", "decision" => "denied"}, 10)
      ]

      for order <- [events, Enum.reverse(events)] do
        %{connections: connections} = Fold.fold(@run, order)

        assert %{
                 last_sequence: 8,
                 last_outcome: "refused",
                 last_decision: "denied",
                 attempts: 3,
                 first_seen_at: first,
                 last_seen_at: last
               } = connections[{"api.example.com", 443, "", "session"}]

        assert {first, last} == {at(10), at(50)}
      end
    end

    test "a port outside 0..65535 is not a connection, and long names are cut" do
      path = "/" <> String.duplicate("é", 4000)

      %{connections: connections} =
        Fold.fold(@run, [
          egress(6, %{"port" => 65_536}),
          egress(7, %{"port" => -1}),
          egress(8, %{"port" => 9_999_999_999_999_999_999}),
          egress(9, %{"path" => path, "host" => String.duplicate("h", 300)})
        ])

      assert [{{host, 443, cut, "session"}, %{attempts: 1}}] = Map.to_list(connections)
      assert host == String.duplicate("h", 252) <> "…"
      assert byte_size(cut) <= 1024
      assert String.valid?(cut)
    end

    test "a host longer than 255 bytes is kept, cut to 252 bytes and marked with …" do
      long = String.duplicate("abcdefgh.", 33) <> "example"
      assert byte_size(long) == 304

      %{connections: connections} =
        Fold.fold(@run, [egress(6, %{"host" => long, "decision" => "denied", "rule" => ""})])

      assert [{{host, 443, "", "session"}, %{attempts: 1, allowed: 0, denied: 1}}] =
               Map.to_list(connections)

      assert host == binary_part(long, 0, 252) <> "…"
      assert byte_size(host) == 255
      assert String.ends_with?(host, "…")
    end

    test "a host of 255 bytes is kept whole, and one of 256 is cut" do
      exact = String.duplicate("a", 255)
      over = String.duplicate("b", 256)

      %{connections: connections} =
        Fold.fold(@run, [egress(6, %{"host" => exact}), egress(7, %{"host" => over})])

      assert connections |> Map.keys() |> Enum.sort() == [
               {exact, 443, "", "session"},
               {String.duplicate("b", 252) <> "…", 443, "", "session"}
             ]
    end

    test "a long host is cut on a character boundary" do
      # 301 bytes: the 252nd byte is the first half of an "é", which the cut leaves out.
      long = "a" <> String.duplicate("é", 150)

      %{connections: connections} = Fold.fold(@run, [egress(6, %{"host" => long})])

      assert [{host, 443, "", "session"}] = Map.keys(connections)
      assert String.valid?(host)
      assert host == "a" <> String.duplicate("é", 125) <> "…"
      assert byte_size(host) == 254
    end

    test "two long hosts that share the first 252 bytes fold into one row" do
      prefix = String.duplicate("p", 252)
      cut = prefix <> "…"

      %{connections: connections} =
        Fold.fold(@run, [
          egress(6, %{"host" => prefix <> ".one.example", "decision" => "denied", "rule" => ""}),
          egress(7, %{"host" => prefix <> ".two.example"}),
          egress(8, %{"host" => prefix <> ".two.example", "port" => 8443})
        ])

      assert %{
               {^cut, 443, "", "session"} => %{
                 attempts: 2,
                 allowed: 1,
                 denied: 1,
                 last_sequence: 7
               },
               {^cut, 8443, "", "session"} => %{attempts: 1}
             } = connections

      assert map_size(connections) == 2
    end

    test "a host that is not a string, or a long one that is not UTF-8, is not a connection" do
      invalid = String.duplicate("a", 100) <> <<0xFF>> <> String.duplicate("a", 200)

      %{connections: connections} =
        Fold.fold(@run, [
          egress(6, %{"host" => invalid}),
          egress(7, %{"host" => <<0xFF, 0xFE>> <> String.duplicate("a", 300)}),
          egress(8, %{"host" => nil}),
          egress(9, %{"host" => 7})
        ])

      assert connections == %{}
    end

    test "a tool invocation is a connection that names its tool and what the tool answered" do
      invocation = %{
        "host" => "files.tools.internal",
        "method" => "HTTPS",
        "request_method" => "PUT",
        "path" => "/media/acme/shop/checkout.png",
        "path_rule" => "/media/acme/shop/*",
        "tool" => "files",
        "request_id" => "8d0c3f6a1b2e4d5f9a7c6b5e4d3c2b1a",
        "status" => 200,
        "rule" => "files.tools.internal"
      }

      %{connections: connections} =
        Fold.fold(@run, [
          egress(6, invocation),
          egress(7, %{"host" => "api.example.com", "method" => "HTTPS", "status" => 503})
        ])

      assert %{
               attempts: 1,
               allowed: 1,
               method: "HTTPS",
               last_request_method: "PUT",
               last_path_rule: "/media/acme/shop/*",
               last_tool: "files",
               last_status: 200,
               last_outcome: "connected"
             } =
               connections[
                 {"files.tools.internal", 443, "/media/acme/shop/checkout.png", "session"}
               ]

      # A plain host that answered: a status and no tool.
      assert %{last_tool: nil, last_status: 503} =
               connections[{"api.example.com", 443, "", "session"}]
    end

    test "the last attempt's tool and status win; a refused one clears the status" do
      base = %{"host" => "files.tools.internal", "method" => "HTTPS", "path" => "/a"}

      events = [
        egress(6, Map.merge(base, %{"tool" => "files", "status" => 201})),
        egress(
          7,
          Map.merge(base, %{
            "tool" => "files",
            "decision" => "denied",
            "outcome" => "refused",
            "path_rule" => ""
          })
        )
      ]

      for order <- [events, Enum.reverse(events)] do
        %{connections: %{{"files.tools.internal", 443, "/a", "session"} => connection}} =
          Fold.fold(@run, order)

        assert %{last_sequence: 7, last_tool: "files", last_status: nil, denied: 1, allowed: 1} =
                 connection
      end
    end

    test "a later attempt that names no tool clears the tool, within one pass" do
      base = %{"host" => "files.tools.internal", "method" => "HTTPS", "path" => "/a"}

      events = [
        egress(6, Map.merge(base, %{"tool" => "files", "status" => 200})),
        egress(7, base)
      ]

      for order <- [events, Enum.reverse(events)] do
        %{connections: %{{"files.tools.internal", 443, "/a", "session"} => connection}} =
          Fold.fold(@run, order)

        assert %{last_sequence: 7, last_tool: nil, last_status: nil, attempts: 2} = connection
      end
    end

    test "a tool or a status of the wrong shape reads as absent" do
      for {tool, status} <- [{"", 99}, {7, 600}, {nil, "200"}, {["files"], 200.0}] do
        %{connections: connections} =
          Fold.fold(@run, [egress(6, %{"tool" => tool, "status" => status})])

        assert %{last_tool: nil, last_status: nil} =
                 connections[{"api.example.com", 443, "", "session"}]
      end

      %{connections: connections} =
        Fold.fold(@run, [egress(6, %{"tool" => String.duplicate("t", 300)})])

      assert byte_size(connections[{"api.example.com", 443, "", "session"}].last_tool) == 255
    end

    test "an event without a host or a port is not a connection" do
      assert %{connections: connections} =
               Fold.fold(@run, [egress(6, %{"host" => nil}), egress(7, %{"port" => "443"})])

      assert connections == %{}
    end
  end

  describe "dev.qory.run.exited" do
    # The run as a session opened it, with its exit.
    defp session_exit(data, sequence \\ 18),
      do: Fold.fold(@run, [started(2), exited(sequence, Map.put_new(data, "exit_code", -1))]).run

    test "maps the contract's states onto the run's" do
      for {data, state} <- [
            {%{"state" => "succeeded"}, "completed"},
            {%{"state" => "failed", "exit_code" => 2}, "failed"},
            {%{"state" => "cancelled", "exit_code" => -1, "signal" => "SIGTERM"}, "cancelled"}
          ] do
        %{run: run} = Fold.fold(%{@run | state: "running"}, [exited(18, data)])

        assert run.state == state
        assert run.exited_at == at(18)
        assert run.reason == data["reason"]
        assert run.exit_code == Map.get(data, "exit_code", 0)
        assert run.duration_ms == 1200
        assert run.lost_at == nil
      end
    end

    test "one rule, the first step that applies" do
      for {data, state} <- [
            # 1. Nobody knows how it ended.
            {%{"state" => "failed", "reason" => "session_lost"}, "lost"},
            {%{"state" => "failed", "reason" => "gateway_lost"}, "lost"},
            # 2. The state decides, whatever the reason.
            {%{"state" => "succeeded"}, "completed"},
            {%{"state" => "succeeded", "reason" => "all_checks_passed"}, "completed"},
            {%{"state" => "succeeded", "reason" => "session_lost"}, "completed"},
            {%{"state" => "failed"}, "failed"},
            {%{"state" => "failed", "reason" => "checks_failed"}, "failed"},
            {%{"state" => "failed", "reason" => "batch_refused"}, "failed"},
            {%{"state" => "failed", "reason" => "credential_check_unreachable"}, "failed"},
            {%{"state" => "failed", "reason" => "credential_check_invalid"}, "failed"},
            {%{"state" => "failed", "reason" => "issuer_unreachable"}, "failed"},
            {%{"state" => "failed", "reason" => "issuer_answer_invalid"}, "failed"},
            {%{"state" => "failed", "reason" => "run_closed"}, "failed"},
            {%{"state" => "cancelled"}, "cancelled"},
            {%{"state" => "cancelled", "reason" => "no_longer_needed"}, "cancelled"},
            {%{"state" => "cancelled", "reason" => "stopped"}, "cancelled"},
            {%{"state" => "cancelled", "reason" => "interrupted"}, "cancelled"},
            {%{"state" => "failed", "reason" => "interrupted"}, "failed"},
            {%{"state" => "succeeded", "reason" => "interrupted"}, "completed"},
            {%{"state" => "cancelled", "reason" => "timeout"}, "cancelled"},
            {%{"state" => "cancelled", "reason" => "credential_expired"}, "cancelled"},
            {%{"state" => "cancelled", "reason" => "gateway_lost"}, "cancelled"},
            # 3. No state, which the contract requires: lost or failed.
            {%{"reason" => "session_lost"}, "lost"},
            {%{"reason" => "gateway_lost"}, "lost"},
            {%{"reason" => "issuer_unreachable"}, "failed"},
            {%{"reason" => "run_closed"}, "failed"},
            {%{"reason" => "interrupted"}, "failed"},
            {%{"reason" => "example_reason"}, "failed"},
            {%{}, "failed"}
          ] do
        run = session_exit(data)
        assert run.state == state, inspect(data)
        assert run.reason == data["reason"], inspect(data)
        assert run.exited_at == at(18)
        assert run.lost_at == if(state == "lost", do: at(18)), inspect(data)
        assert run.exit_code == -1
      end
    end

    test "no_session: a run closed with no session started is failed, with that reason" do
      exit = exited(9, %{"state" => "failed", "reason" => "no_session", "exit_code" => -1})
      %{run: run} = Fold.fold(@run, [started(2), exit])

      assert {run.state, run.reason, run.exit_state, run.exit_reason} ==
               {"failed", "no_session", "failed", "no_session"}

      assert {run.exit_code, run.exited_at, run.lost_at} == {-1, at(9), nil}
      assert {run.runtime, run.command} == {nil, nil}
      assert Fold.exit_state("failed", "no_session") == "failed"
    end

    test "outputs_invalid: the outputs the exit names are kept whole, or not at all" do
      exit = fn outputs, reason ->
        data = %{"state" => "failed", "reason" => reason, "exit_code" => 1, "outputs" => outputs}
        %{run: run} = Fold.fold(@run, [started(2), exited(9, data)])
        run.exit_outputs
      end

      assert exit.(["release-notes"], "outputs_invalid") == ["release-notes"]

      assert exit.(["walkthrough", "decision-record"], "outputs_invalid") ==
               ["walkthrough", "decision-record"]

      many = for n <- 1..33, do: "output-#{n}"
      assert exit.(Enum.take(many, 32), "outputs_invalid") == Enum.take(many, 32)

      for outputs <- [
            [],
            many,
            ["Release-notes"],
            ["release_notes"],
            ["release-notes", 1],
            ["a" <> String.duplicate("b", 64)],
            "release-notes"
          ] do
        assert exit.(outputs, "outputs_invalid") == nil, inspect(outputs)
      end

      assert exit.(["release-notes"], "timeout") == nil

      %{run: run} =
        Fold.fold(@run, [
          started(2),
          exited(9, %{"state" => "failed", "reason" => "outputs_invalid"})
        ])

      assert run.exit_outputs == nil
    end

    test "fault: the side of the module that wrote it is kept, or nothing" do
      exit = fn fault ->
        data = %{"state" => "failed", "reason" => "harness_invalid", "exit_code" => 1}
        data = if fault == :none, do: data, else: Map.put(data, "fault", fault)
        %{run: run} = Fold.fold(@run, [started(2), exited(9, data)])
        {run.exit_reason, run.exit_fault_from}
      end

      assert exit.(%{"module" => "core", "from" => "qory"}) == {"harness_invalid", "qory"}

      assert exit.(%{"module" => "acme-checks", "from" => "workspace"}) ==
               {"harness_invalid", "workspace"}

      assert exit.(%{"module" => String.duplicate("m", 64), "from" => "qory"}) ==
               {"harness_invalid", "qory"}

      for fault <- [
            :none,
            nil,
            "core",
            %{"module" => "core"},
            %{"from" => "qory"},
            %{"module" => "core", "from" => "target"},
            %{"module" => "core", "from" => "Qory"},
            %{"module" => "", "from" => "qory"},
            %{"module" => String.duplicate("m", 65), "from" => "qory"},
            # 64 characters of 128 code points.
            %{"module" => String.duplicate("e\u0301", 64), "from" => "qory"},
            %{"module" => 1, "from" => "workspace"}
          ] do
        assert exit.(fault) == {"harness_invalid", nil}, inspect(fault)
      end
    end

    test "model_key_limit: a run its keys' limit ended is paused" do
      data = %{"state" => "paused", "reason" => "model_key_limit", "exit_code" => 0}

      {%{run: run}, log} =
        ExUnit.CaptureLog.with_log(fn -> Fold.fold(@run, [started(2), exited(9, data)]) end)

      assert {run.state, run.exit_state, run.exit_reason, run.exit_code} ==
               {"paused", "paused", "model_key_limit", 0}

      assert {run.exited_at, run.lost_at} == {at(9), nil}
      assert Fold.exit_state("paused", "model_key_limit") == "paused"
      refute log =~ "model_key_limit"
    end

    test "model_key_limit: the earlier contract's cancelled exit is paused too" do
      data = %{"state" => "cancelled", "reason" => "model_key_limit", "exit_code" => -1}

      {%{run: run}, log} =
        ExUnit.CaptureLog.with_log(fn -> Fold.fold(@run, [started(2), exited(9, data)]) end)

      assert {run.state, run.exit_state, run.exit_reason} ==
               {"paused", "paused", "model_key_limit"}

      assert Fold.exit_state("cancelled", "model_key_limit") == "paused"
      refute log =~ "model_key_limit"
    end

    test "paused without model_key_limit is read as an unknown state, with one log line" do
      for {reason, expected} <- [{nil, "failed"}, {"timeout", "failed"}, {"session_lost", "lost"}] do
        data = %{"state" => "paused", "reason" => reason, "exit_code" => -1}

        {%{run: run}, log} =
          ExUnit.CaptureLog.with_log(fn -> Fold.fold(@run, [started(2), exited(9, data)]) end)

        assert {run.state, run.exit_state} == {expected, expected}, inspect(reason)
        assert Fold.exit_state("paused", reason) == expected
        assert [_line] = Regex.scan(~r/state paused without the reason model_key_limit/, log)
      end
    end

    test "model_key_limit with another state is read as that state, with one log line" do
      for {state, expected} <- [
            {"failed", "failed"},
            {"succeeded", "completed"},
            {nil, "failed"},
            {"evaporated", "failed"}
          ] do
        data = %{"state" => state, "reason" => "model_key_limit", "exit_code" => -1}

        {%{run: run}, log} =
          ExUnit.CaptureLog.with_log(fn -> Fold.fold(@run, [started(2), exited(9, data)]) end)

        assert {run.state, run.exit_state, run.exit_reason} ==
                 {expected, expected, "model_key_limit"},
               inspect(state)

        assert Fold.exit_state(state, "model_key_limit") == expected
        assert [_line] = Regex.scan(~r/model_key_limit with a state other than paused/, log)
      end
    end

    test "a state other than the three, and a reason that is not a code, read as absent" do
      long = "a" <> String.duplicate("b", 63)

      for {data, state, reason} <- [
            {%{"state" => "evaporated", "reason" => "session_lost"}, "lost", "session_lost"},
            {%{"state" => "Succeeded"}, "failed", nil},
            {%{"state" => 1, "reason" => "timeout"}, "failed", "timeout"},
            {%{"state" => "failed", "reason" => "unheard of"}, "failed", nil},
            {%{"state" => "cancelled", "reason" => "no-longer-needed"}, "cancelled", nil},
            {%{"reason" => "Timeout"}, "failed", nil},
            {%{"reason" => "timeout\n"}, "failed", nil},
            {%{"reason" => "_quiet"}, "failed", nil},
            {%{"reason" => "1st_reason"}, "failed", nil},
            {%{"reason" => 5}, "failed", nil},
            {%{"state" => "failed", "reason" => long}, "failed", long},
            {%{"state" => "failed", "reason" => long <> "c"}, "failed", nil},
            {%{"state" => "failed", "reason" => "session_lost" <> String.duplicate("x", 60)},
             "failed", nil}
          ] do
        run = session_exit(data)
        assert {run.state, run.reason} == {state, reason}, inspect(data)
      end
    end

    test "integers outside their columns are read as absent" do
      huge = 9_999_999_999_999_999_999

      for data <- [
            %{"exit_code" => huge, "duration_ms" => huge},
            %{"exit_code" => 2_147_483_648, "duration_ms" => -1},
            %{"exit_code" => 1.5, "duration_ms" => "long"}
          ] do
        %{run: run} = Fold.fold(@run, [exited(18, Map.put(data, "state", "failed"))])
        assert {run.state, run.exit_code, run.duration_ms} == {"failed", nil, nil}
      end

      ping = event(1, "ping", %{"contract_version" => huge, "forager_version" => "v"})
      assert Fold.fold(@run, [ping]).run.contract_version == nil

      assert Fold.fold(@run, [heartbeat(5, huge)]).run.elapsed_seconds == nil
    end

    test "keeps the signal" do
      data = %{"state" => "failed", "exit_code" => -1, "signal" => "SIGKILL"}
      assert Fold.fold(@run, [exited(18, data)]).run.signal == "SIGKILL"
    end

    test "wins over lost, and the run is no longer lost" do
      lost = %{@run | state: "lost", lost_at: at(100)}
      %{run: run} = Fold.fold(lost, [exited(18, %{"state" => "succeeded"})])

      assert run.state == "completed"
      assert run.lost_at == nil

      # An exit that is lost itself is lost from the exit's time.
      %{run: run} =
        Fold.fold(lost, [exited(18, %{"state" => "failed", "reason" => "gateway_lost"})])

      assert {run.state, run.lost_at} == {"lost", at(18)}
    end

    test "a lost exit is final: no later start or heartbeat revives it" do
      for data <- [
            %{"state" => "failed", "reason" => "session_lost"},
            %{"state" => "failed", "reason" => "gateway_lost"},
            %{"reason" => "gateway_lost"}
          ] do
        %{run: run, latest: latest} =
          Fold.fold(%{@run | state: "running"}, [heartbeat(10, 300), exited(18, data)])

        assert {run.state, run.lost_at} == {"lost", at(18)}

        # A heartbeat heard at once, which revives a run Apiary marked lost itself.
        beat = %{heartbeat(20, 600) | received_at: at(20)}
        %{run: run} = Fold.fold(run, [beat], latest)
        assert {run.state, run.lost_at} == {"lost", at(18)}

        %{run: run} = Fold.fold(run, [started(2)], latest)
        assert {run.state, run.lost_at} == {"lost", at(18)}
      end
    end

    test "a session's run stopped where it was started is Cancelled, interrupted, with its exit as observed" do
      for exit <- [
            %{"exit_code" => 0},
            %{"exit_code" => 130},
            %{"exit_code" => -1, "signal" => "SIGINT"},
            %{"exit_code" => -1, "signal" => "SIGTERM"},
            %{"exit_code" => -1, "signal" => "SIGKILL"}
          ] do
        data = Map.merge(%{"state" => "cancelled", "reason" => "interrupted"}, exit)
        %{run: run} = Fold.fold(%{@run | state: "running"}, [started(2), exited(18, data)])

        assert run.state == "cancelled", inspect(exit)
        assert run.reason == "interrupted", inspect(exit)
        assert run.exit_code == exit["exit_code"], inspect(exit)
        assert run.signal == exit["signal"], inspect(exit)
        assert run.lost_at == nil
        assert run.state in Apiary.Runs.Filters.family_states("cancelled")
      end
    end

    test "a cancelled run is final: a later start or heartbeat does not undo it" do
      data = %{"state" => "cancelled", "reason" => "timeout", "duration_ms" => 5}
      %{run: run} = Fold.fold(%{@run | state: "running"}, [event(18, "run.exited", data)])
      assert run.state == "cancelled"

      %{run: run} = Fold.fold(run, [started(2)], %{"dev.qory.run.exited" => 18})
      assert run.state == "cancelled"

      %{run: run} = Fold.fold(run, [heartbeat(20, 600)], %{"dev.qory.run.exited" => 18})
      assert run.state == "cancelled"
    end

    # The contract's exits of a session's run, as the gateway writes them, and the exits it
    # names invalid: the receiver stores what it receives and the fold reads each, as
    # untrusted, by the same rule.
    @tag :contract
    test "the contract's exits fold by the rule, its invalid ones too" do
      for {file, state, reason} <- [
            {"invalid/link-batch-exited-credential-check-unreachable.json", "failed",
             "credential_check_unreachable"},
            {"invalid/link-batch-exited-credential-check-invalid.json", "failed",
             "credential_check_invalid"},
            {"invalid/link-batch-exited-batch-refused.json", "failed", "batch_refused"},
            {"invalid/link-batch-exited-run-closed.json", "failed", "run_closed"},
            {"invalid/link-batch-exited-credential-expired.json", "cancelled",
             "credential_expired"},
            {"invalid/link-batch-exited-stopped.json", "cancelled", "stopped"},
            {"invalid/link-batch-exited-run-ended-at-issuer.json", "cancelled",
             "run_ended_at_issuer"},
            {"invalid/link-batch-exited-quiet.json", "cancelled", "quiet"},
            {"invalid/link-batch-exited-session-lost.json", "lost", "session_lost"},
            {"invalid/link-batch-exited-gateway-lost.json", "lost", "gateway_lost"},
            {"invalid/link-batch-exited-timeout-succeeded.json", "completed", "timeout"},
            {"invalid/event-exited-without-state.json", "failed", nil},
            {"invalid/event-exited-unknown-state.json", "failed", nil},
            {"invalid/event-exited-reason-not-a-code.json", "failed", nil},
            {"invalid/event-exited-gateway-lost-cancelled.json", "cancelled", "gateway_lost"}
          ] do
        data =
          case Apiary.ContractFixtures.contract_json!(file) do
            %{"type" => "dev.qory.run.exited", "data" => data} ->
              data

            events ->
              Enum.find_value(events, &(&1["type"] == "dev.qory.run.exited" && &1["data"]))
          end

        %{run: run} = Fold.fold(%{@run | state: "running"}, [event(18, "run.exited", data)])
        assert {run.state, run.reason} == {state, reason}, file
      end
    end

    test "a member the fold does not read is ignored" do
      data = %{"state" => "failed", "exit_code" => 2, "zz" => %{"a" => 1}, "quiet_seconds" => 5}
      %{run: run} = Fold.fold(%{@run | state: "running"}, [exited(18, data)])

      assert {run.state, run.exit_code, run.duration_ms, run.reason} ==
               {"failed", 2, 1200, nil}
    end

    test "an exit whose must_understand lists only members the fold reads is read" do
      for list <- [
            [],
            ["/state", "/reason"],
            ["/exit_code", "/signal", "/duration_ms"]
          ] do
        data = %{"state" => "cancelled", "signal" => "SIGTERM", "must_understand" => list}
        %{run: run} = Fold.fold(%{@run | state: "running"}, [exited(18, data)])

        assert {run.state, run.signal, run.duration_ms} == {"cancelled", "SIGTERM", 1200},
               inspect(list)
      end
    end

    test "an outputs_invalid exit whose must_understand lists its outputs is read whole" do
      for list <- [["/outputs"], ["/outputs/0"], ["/state", "/reason", "/outputs", "/outputs/1"]] do
        data = %{
          "state" => "failed",
          "reason" => "outputs_invalid",
          "exit_code" => 1,
          "outputs" => ["release-notes", "walkthrough"],
          "must_understand" => list
        }

        %{run: run} = Fold.fold(%{@run | state: "running"}, [exited(18, data)])

        assert {run.state, run.reason, run.exit_reason, run.exit_code} ==
                 {"failed", "outputs_invalid", "outputs_invalid", 1},
               inspect(list)

        assert run.exit_outputs == ["release-notes", "walkthrough"], inspect(list)
      end
    end

    test "an exit whose must_understand lists its fault is read whole" do
      for list <- [["/fault"], ["/fault/from"], ["/reason", "/fault/module", "/fault/from"]] do
        data = %{
          "state" => "failed",
          "reason" => "harness_invalid",
          "exit_code" => 1,
          "fault" => %{"module" => "core", "from" => "qory"},
          "must_understand" => list
        }

        %{run: run} = Fold.fold(%{@run | state: "running"}, [exited(18, data)])

        assert {run.state, run.exit_reason, run.exit_fault_from} ==
                 {"failed", "harness_invalid", "qory"},
               inspect(list)
      end
    end

    # The contract's exit with a fault, whose must_understand lists /fault, and the exits
    # it names invalid for their fault: the side is kept from the first alone.
    @tag :contract
    test "the contract's exits with a fault fold into the fault's side, or nothing" do
      for {file, from} <- [
            {"link/link-batch-exited-fault.json", "qory"},
            {"invalid/event-exited-fault-from-other.json", nil},
            {"invalid/event-exited-fault-module-65.json", nil},
            {"invalid/event-exited-fault-module-empty.json", nil},
            {"invalid/event-exited-fault-no-from.json", nil},
            {"invalid/event-exited-fault-no-module.json", nil}
          ] do
        data =
          case Apiary.ContractFixtures.contract_json!(file) do
            %{"type" => "dev.qory.run.exited", "data" => data} ->
              data

            events ->
              Enum.find_value(events, &(&1["type"] == "dev.qory.run.exited" && &1["data"]))
          end

        %{run: run} = Fold.fold(%{@run | state: "running"}, [event(18, "run.exited", data)])

        assert {run.state, run.exit_reason, run.exit_fault_from} ==
                 {"failed", "harness_invalid", from},
               file
      end
    end

    test "an exit whose must_understand lists another member ends the run failed, batch_refused" do
      for list <- [
            ["/zz"],
            ["/quiet_seconds"],
            ["/must_understand"],
            ["/state", "/state"],
            ["/state/0"],
            ["/fault/reason"],
            "/state",
            nil
          ] do
        data = %{
          "state" => "succeeded",
          "signal" => "SIGTERM",
          "reason" => "outputs_invalid",
          "outputs" => ["release-notes"],
          "fault" => %{"module" => "core", "from" => "qory"},
          "must_understand" => list
        }

        {%{run: run}, log} =
          ExUnit.CaptureLog.with_log(fn ->
            Fold.fold(%{@run | state: "running"}, [exited(18, data)])
          end)

        assert log =~ "must_understand"
        refute log =~ "SIGTERM"

        # The run has its end, so it does not wait for its backstop
        # (`Apiary.Dispatches.RunEnd` reads `exited_at` and `exit_state`).
        assert {run.state, run.exit_state, run.exited_at} == {"failed", "failed", at(18)},
               inspect(list)

        assert {run.reason, run.exit_reason, run.exit_code, run.signal, run.duration_ms} ==
                 {"batch_refused", "batch_refused", nil, nil, nil},
               inspect(list)

        assert {run.exit_outputs, run.exit_fault_from} == {nil, nil}, inspect(list)
      end
    end
  end

  describe "dev.qory.run.refused" do
    test "a run that did not start is failed, with the refusal's code, and no exit" do
      for {data, reason} <- [
            {%{"code" => "image_unknown", "names" => ["example/agent:1"]}, "image_unknown"},
            {%{"code" => "not_found", "status" => 404}, "not_found"},
            {%{"code" => "example_server_code", "status" => 409}, "example_server_code"},
            {%{"code" => "Not a code"}, nil},
            {%{}, nil}
          ] do
        %{run: run} = Fold.fold(@run, [event(1, "ping", %{}), event(2, "run.refused", data)])

        assert {run.state, run.reason, run.exited_at, run.lost_at} == {"failed", reason, nil, nil}
      end
    end

    test "a refused run never turns lost, nor running" do
      refused = event(2, "run.refused", %{"code" => "image_unknown"})

      # Marked lost before the refusal arrived: the refusal decides.
      lost = %{@run | state: "lost", lost_at: at(100)}
      %{run: run, latest: latest} = Fold.fold(lost, [refused])
      assert {run.state, run.lost_at} == {"failed", nil}

      beat = %{heartbeat(3, 30) | received_at: at(3)}
      assert Fold.fold(run, [beat], latest).run.state == "failed"
      assert Fold.fold(run, [started(4)], latest).run.state == "failed"
    end

    test "an exit decides over a refusal, in either order" do
      refused = event(2, "run.refused", %{"code" => "run_configuration_invalid"})
      exit = exited(18, %{"state" => "cancelled", "reason" => "no_longer_needed"})

      for events <- [[refused, exit], [exit, refused]] do
        %{run: run} = Fold.fold(@run, events)
        assert {run.state, run.reason, run.exited_at} == {"cancelled", "no_longer_needed", at(18)}

        {run, _latest} =
          Enum.reduce(events, {@run, %{}}, fn event, {run, latest} ->
            %{run: run, latest: latest} = Fold.fold(run, [event], latest)
            {run, latest}
          end)

        assert {run.state, run.reason} == {"cancelled", "no_longer_needed"}
      end
    end

    test "keeps when the run was refused, until an exit decides over it, in either order" do
      refused = event(2, "run.refused", %{"code" => "image_unknown"})
      exit = exited(18, %{"state" => "cancelled", "reason" => "no_longer_needed"})

      assert Fold.fold(@run, [refused]).run.refused_at == at(2)

      for events <- [[refused, exit], [exit, refused]] do
        assert Fold.fold(@run, events).run.refused_at == nil

        {run, _latest} =
          Enum.reduce(events, {@run, %{}}, fn event, {run, latest} ->
            %{run: run, latest: latest} = Fold.fold(run, [event], latest)
            {run, latest}
          end)

        assert run.refused_at == nil
      end
    end

    test "the starter's outcome sets the state of a refused run and keeps its refusal" do
      refused = event(2, "run.refused", %{"code" => "image_unknown"})

      for {outcome, state} <- [
            {"succeeded", "completed"},
            {"failed", "failed"},
            {"cancelled", "cancelled"}
          ] do
        given = Map.merge(@run, %{outcome_state: outcome, outcome_reason: nil})

        # The outcome there before the refusal is folded, and given after it.
        before = Fold.fold(given, [refused]).run

        later =
          Fold.fold(@run, [refused]).run
          |> Map.merge(%{outcome_state: outcome, outcome_reason: nil})
          |> Fold.outcome()

        for run <- [before, later] do
          assert {run.state, run.reason, run.refused_at, run.exited_at} ==
                   {state, nil, at(2), nil}

          refute Apiary.Runs.Run.refused?(run)
        end
      end
    end

    test "ranks: the refusal with the highest sequence decides" do
      assert Fold.ranks("dev.qory.run.refused") == ["dev.qory.run.refused"]

      %{run: run} =
        Fold.fold(@run, [
          event(3, "run.refused", %{"code" => "image_unknown"}),
          event(2, "run.refused", %{"code" => "tool_unknown"})
        ])

      assert run.reason == "image_unknown"
    end
  end

  describe "the starter's outcome" do
    # Stored on the run, not folded: the fold applies it after every pass.
    defp given(state, reason),
      do: Map.merge(@run, %{outcome_state: state, outcome_reason: reason})

    test "decides the state and reason in any order, the exit's facts kept beside it" do
      started = event(2, "run.started", %{"opened_by" => "run"})
      beat = event(3, "run.heartbeat", %{"elapsed_seconds" => 1})

      exited =
        event(18, "run.exited", %{"state" => "failed", "exit_code" => 1, "reason" => "oom"})

      events = [started, beat, exited]
      run = given("succeeded", "all_checks_passed")

      # All at once, and one at a time in every order: the same run.
      whole = Fold.fold(run, events).run

      for order <- permutations(events) do
        stepped =
          Enum.reduce(order, {run, %{}}, fn event, {run, latest} ->
            %{run: run, latest: latest} = Fold.fold(run, [event], latest)
            {run, latest}
          end)
          |> elem(0)

        assert Map.take(stepped, ~w(state reason exit_state exit_reason exit_code lost_at)a) ==
                 Map.take(whole, ~w(state reason exit_state exit_reason exit_code lost_at)a)
      end

      assert {whole.state, whole.reason} == {"completed", "all_checks_passed"}
      assert {whole.exit_state, whole.exit_reason, whole.exit_code} == {"failed", "oom", 1}
    end

    test "maps its states, gives no reason when it gave none, and is never lost" do
      lost = event(18, "run.exited", %{"state" => "failed", "reason" => "session_lost"})

      for {state, run_state} <- [
            {"succeeded", "completed"},
            {"failed", "failed"},
            {"cancelled", "cancelled"}
          ] do
        run = Fold.fold(given(state, nil), [lost]).run
        assert {run.state, run.reason, run.lost_at} == {run_state, nil, nil}
        assert run.exit_state == "lost"
      end
    end

    test "with none, the exit decides as before, and the exit's state is kept" do
      exited = event(18, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
      run = Fold.fold(@run, [exited]).run

      assert {run.state, run.exit_state, run.reason, run.exit_reason} ==
               {"completed", "completed", nil, nil}

      assert Fold.outcome(@run) == @run
    end
  end

  describe "dev.qory.runtime.result" do
    test "a session's cost is its last result line's, and a run's the sum over its sessions" do
      # Each line's `cost_usd` is the launch's total so far: three lines of one session
      # are one cost, 0.0129, and not their sum.
      events = [
        event(4, "runtime.result", %{"session" => 1, "outcome" => "success", "cost_usd" => 0.0043}),
        event(5, "runtime.result", %{"session" => 1, "outcome" => "success", "cost_usd" => 0.0086}),
        event(6, "runtime.result", %{"session" => 1, "outcome" => "success", "cost_usd" => 0.0129}),
        event(9, "runtime.result", %{"session" => 2, "outcome" => "success", "cost_usd" => 0.005})
      ]

      %{run: run} = Fold.fold(@run, Enum.take(events, 3))
      assert Decimal.equal?(run.cost_usd, Decimal.new("0.0129"))

      %{run: run} = Fold.fold(@run, events)
      assert Decimal.equal?(run.cost_usd, Decimal.new("0.0179"))

      # A result with no session is of session 1.
      %{run: run} =
        Fold.fold(@run, [
          event(4, "runtime.result", %{"outcome" => "success", "cost_usd" => 0.8412}),
          event(9, "runtime.result", %{"outcome" => "error_max_turns", "cost_usd" => 1})
        ])

      assert Decimal.equal?(run.cost_usd, Decimal.new("1"))
    end

    test "the last line is the one with the highest line number, else the highest sequence" do
      # The lines arrived out of their order: the cost at line 12 is the total of the launch.
      events = [
        event(4, "runtime.result", %{"session" => 1, "line" => 12, "cost_usd" => 0.03}),
        event(5, "runtime.result", %{"session" => 1, "line" => 9, "cost_usd" => 0.02}),
        event(6, "runtime.result", %{"session" => 1, "cost_usd" => 0.01})
      ]

      %{run: run} = Fold.fold(@run, events)
      assert Decimal.equal?(run.cost_usd, Decimal.new("0.01"))

      %{run: run} = Fold.fold(@run, Enum.take(events, 2))
      assert Decimal.equal?(run.cost_usd, Decimal.new("0.03"))
    end

    test "one pass or two, and the same after a rebuild, the cost is the same" do
      events = [
        event(4, "runtime.result", %{"session" => 1, "cost_usd" => 0.0043}),
        event(5, "runtime.result", %{"session" => 1, "cost_usd" => 0.0129}),
        event(9, "runtime.result", %{"session" => 2, "cost_usd" => 0.005})
      ]

      %{run: whole} = Fold.fold(@run, events)

      # The second pass is given the results the first one projected, as the projector does.
      %{run: first, latest: latest} = Fold.fold(@run, Enum.take(events, 1))

      %{run: second} =
        Fold.fold(first, Enum.drop(events, 1), latest, %{results: Enum.take(events, 1)})

      assert Decimal.equal?(second.cost_usd, whole.cost_usd)
      assert Decimal.equal?(second.cost_usd, Decimal.new("0.0179"))

      # A pass with no result leaves the cost as it is.
      %{run: third} = Fold.fold(second, [event(10, "run.heartbeat", %{})])
      assert Decimal.equal?(third.cost_usd, whole.cost_usd)
    end

    test "a result without a cost, or with one that is not a number, leaves the run unrecorded" do
      for data <- [
            %{"outcome" => "success"},
            %{"cost_usd" => "free"},
            %{"cost_usd" => nil},
            %{"cost_usd" => -0.5},
            %{"cost_usd" => 1.0e12}
          ] do
        assert %{run: %{cost_usd: nil}} = Fold.fold(@run, [event(4, "runtime.result", data)])
      end

      # A zero is a cost that was reported: zero, not unrecorded.
      assert %{run: %{cost_usd: zero}} =
               Fold.fold(@run, [event(4, "runtime.result", %{"cost_usd" => 0})])

      assert Decimal.equal?(zero, 0)
    end
  end

  test "session events and unknown types fold nothing" do
    events = [
      event(4, "runtime.started", %{"session_id" => "s"}),
      event(5, "something.new", %{"anything" => 1}),
      %{sequence: 6, type: "com.example.other", data: %{}, time: at(6)}
    ]

    assert %Fold{run: @run, connections: %{}, steps: %{}, log_chunks: []} =
             Fold.fold(@run, events)
  end

  test "any order and any split into passes gives the same run" do
    events = [
      event(1, "ping", %{"forager_version" => "v0.4.0", "contract_version" => 1}),
      started(2),
      event(3, "run.policy_applied", %{"digest" => "first"}),
      # Every heartbeat at the same instant on both clocks: only the sequence can decide.
      heartbeat(4, 30, 30, 30),
      event(5, "run.policy_applied", %{"digest" => "second"}),
      heartbeat(6, 60, 15, 30),
      heartbeat(7, 90, 45, 30),
      event(8, "ping", %{"forager_version" => "v0.4.2", "contract_version" => 1}),
      exited(9, %{"state" => "cancelled", "reason" => "timeout"})
    ]

    expected = Fold.fold(@run, events).run

    for seed <- 1..50 do
      :rand.seed(:exsss, {seed, seed, seed})

      {run, _latest} =
        events
        |> Enum.shuffle()
        |> Enum.chunk_every(Enum.random(1..3))
        |> Enum.reduce({@run, %{}}, fn pass, {run, latest} ->
          %{run: run, latest: latest} = Fold.fold(run, pass, latest)
          {run, latest}
        end)

      assert run == expected
    end
  end
end

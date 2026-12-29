defmodule Apiary.Runs.ProjectorTest do
  use Apiary.DataCase, async: true

  import Apiary.NodesFixtures, only: [target_key: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import ExUnit.CaptureLog

  alias Apiary.Runs
  alias Apiary.Runs.{Connection, Event, LogChunk, Projector, Record, Target, Run}

  setup do
    scope = scope_fixture()
    %{scope: scope, run: run_fixture(scope)}
  end

  # Everything the projector writes, in a shape two runs can be compared by.
  defp projection(%Run{id: id}) do
    run = Repo.get!(Run, id)

    %{
      run:
        Map.drop(run, [
          :__meta__,
          :id,
          :public_id,
          :number,
          :node_run_id,
          :organisation_id,
          :workspace_id,
          :inserted_at,
          :updated_at,
          :organisation,
          :workspace,
          :access_key,
          :target,
          :events,
          :log_chunks,
          :connections
        ]),
      connections:
        Repo.all(
          from c in Connection,
            where: c.run_id == ^id,
            order_by: [c.host, c.port, c.path, c.channel],
            select:
              map(c, [
                :organisation_id,
                :workspace_id,
                :channel,
                :host,
                :port,
                :path,
                :method,
                :attempts,
                :allowed,
                :denied,
                :last_decision,
                :last_rule,
                :last_outcome,
                :last_mode,
                :last_path_rule,
                :last_credential,
                :last_request_method,
                :last_tool,
                :last_status,
                :last_sequence,
                :first_seen_at,
                :last_seen_at
              ])
        ),
      log_chunks:
        Repo.all(
          from l in LogChunk,
            where: l.run_id == ^id,
            order_by: l.sequence,
            select: {l.sequence, l.stream, l.bytes}
        ),
      unprojected:
        Repo.aggregate(from(e in Event, where: e.run_id == ^id), :count, :id) -
          Repo.aggregate(
            from(e in Event, where: e.run_id == ^id and not is_nil(e.projected_at)),
            :count,
            :id
          )
    }
  end

  describe "project/1" do
    test "folds the whole record", %{run: run} do
      events_fixture(run, record())

      assert {:ok, %Run{} = projected} = Projector.project(run)

      assert projected.state == "completed"
      assert projected.forager_version == "v0.4.0"
      assert projected.contract_version == 1
      assert projected.runtime == "claude"
      assert projected.args == ["-p", "fix the build"]
      assert projected.host == "dev-laptop"
      assert projected.target_system == "git.example.com"
      assert projected.target_path == "acme/shop"
      assert projected.labels["repository"] == "acme/shop"
      assert projected.started_at == at(2)
      assert projected.exited_at == at(61.5)
      assert projected.exit_code == 0
      assert projected.duration_ms == 61_500
      # The heartbeat with the highest sequence, at the time this server received it.
      assert projected.last_heartbeat_at == at(130)
      assert projected.elapsed_seconds == 60
      assert projected.heartbeat_interval_seconds == 20
      assert projected.policy_digest == String.duplicate("2b", 32)
      assert projected.run_configuration_digest == "sha256=" <> String.duplicate("3c", 32)
      assert projected.projected_sequence == 15

      assert %{unprojected: 0, log_chunks: chunks, connections: connections} = projection(run)
      assert chunks == [{6, "stdout", "building\n"}, {10, "stderr", <<255, 0, 10>>}]

      assert [
               %{
                 host: "api.example.com",
                 port: 443,
                 path: "",
                 attempts: 2,
                 allowed: 2,
                 denied: 0,
                 last_outcome: "dial_failed"
               } = api,
               %{host: "tracker.example.net", attempts: 1, allowed: 0, denied: 1}
             ] = connections

      assert api.first_seen_at == at(7)
      assert api.last_seen_at == at(7)
      assert api.last_sequence == 9
      assert api.workspace_id == run.workspace_id
      assert api.organisation_id == run.organisation_id
    end

    test "creates the target once per workspace, and only from both labels", %{
      scope: scope,
      run: run
    } do
      events_fixture(run, [{1, "run.started", started_data()}])
      {:ok, first} = Projector.project(run)

      again = run_fixture(scope)
      events_fixture(again, [{1, "run.started", started_data()}])
      {:ok, second} = Projector.project(again)

      assert first.target_id && first.target_id == second.target_id

      assert [%Target{system: "git.example.com", path: "acme/shop"} = target] =
               Repo.all(Target)

      assert target.workspace_id == run.workspace_id
      assert target.organisation_id == run.organisation_id

      half = run_fixture(scope)

      events_fixture(half, [
        {1, "run.started", started_data(%{"labels" => %{"repository" => "acme/other"}})}
      ])

      {:ok, half} = Projector.project(half)
      # One label names no target: the run keeps it among its labels, and nothing else.
      assert half.labels["repository"] == "acme/other"
      assert half.target_path == nil
      assert half.target_id == nil
      assert Repo.aggregate(Target, :count) == 1
    end

    test "a run outside the queue makes no target: it takes the one at its address, else none",
         %{scope: scope, run: run} do
      events_fixture(run, [{1, "run.started", started_data(), target: false}])

      assert {:ok, projected} = Projector.project(run)
      assert {projected.target_system, projected.target_path} == {"git.example.com", "acme/shop"}
      assert projected.target_id == nil
      assert Repo.aggregate(Target, :count) == 0

      at = %{system: "git.example.com", path: "acme/shop"}
      :ok = Target.insert_new(run.organisation_id, run.workspace_id, [target_key(at)])
      [one] = Repo.all(Target)

      second = run_fixture(scope)
      events_fixture(second, [{1, "run.started", started_data(), target: false}])
      assert {:ok, %Run{target_id: target_id}} = Projector.project(second)
      assert target_id == one.id

      :ok = Target.insert_new(run.organisation_id, run.workspace_id, [target_key(at)])
      third = run_fixture(scope)
      events_fixture(third, [{1, "run.started", started_data(), target: false}])
      assert {:ok, %Run{target_id: nil}} = Projector.project(third)
      assert Repo.aggregate(Target, :count) == 2
    end

    test "the workspace's stored domain names the target, by its labelling rule",
         %{run: run} do
      Repo.update_all(
        from(w in Apiary.Organisations.Workspace, where: w.id == ^run.workspace_id),
        set: [domain: "example"]
      )

      labels = %{"platform" => "ads.example", "account" => "42", "forge" => "git.example.com"}
      events_fixture(run, [{1, "run.started", started_data(%{"labels" => labels})}])

      assert {:ok, projected} = Projector.project(run)
      assert {projected.target_system, projected.target_path} == {"ads.example", "42"}
      assert [%Target{system: "ads.example", path: "42"}] = Repo.all(Target)
    end

    test "a label that cannot name a target leaves the run unassigned, its labels as sent",
         %{scope: scope, run: run} do
      bad = [
        "acme/shop\n# injected: true",
        "acme/shop\r",
        "acme/\tshop",
        "acme/shop\u0085",
        "acme/shop\u2028x",
        "acme/shop\u2029",
        "acme/shop\u007F",
        String.duplicate("a", 257),
        ""
      ]

      for {label, n} <- Enum.with_index(bad),
          {key, other} <- [{"repository", "forge"}, {"forge", "repository"}] do
        run = if n == 0 and key == "repository", do: run, else: run_fixture(scope)
        labels = %{key => label, other => "git.example.com"}
        events_fixture(run, [{1, "run.started", started_data(%{"labels" => labels})}])

        assert {:ok, projected} = Projector.project(run)
        assert projected.target_id == nil, inspect(label)
        field = %{"repository" => :target_path, "forge" => :target_system}[key]
        assert Map.get(projected, field) == nil
        # The run is kept, and what it said is kept.
        assert projected.state == "running"
        assert Map.has_key?(projected.labels, key)
      end

      assert Repo.aggregate(Target, :count) == 0
      assert Target.label("acme/shop") == "acme/shop"
      assert Target.label("äcme/shöp") == "äcme/shöp"
      assert Target.label(String.duplicate("a", 256))
      assert Target.label(<<255>>) == nil
      assert Target.label(7) == nil
      assert Target.label("acme/\u0000shop") == nil
    end

    test "the same system and path in another workspace is another target", %{run: run} do
      other = run_fixture(scope_fixture())

      for run <- [run, other] do
        events_fixture(run, [{1, "run.started", started_data()}])
        Projector.project(run)
      end

      assert Repo.aggregate(Target, :count) == 2
    end

    test "is idempotent: a second pass folds nothing", %{run: run} do
      events_fixture(run, record())
      {:ok, _run} = Projector.project(run)
      before = projection(run)

      assert {:ok, _run} = Projector.project(run)
      assert projection(run) == before
    end

    test "an egress event is counted exactly once, across passes", %{run: run} do
      event_fixture(run, 1, "run.egress", egress_data())
      {:ok, _} = Projector.project(run)
      event_fixture(run, 2, "run.egress", egress_data(%{"decision" => "denied"}))
      {:ok, _} = Projector.project(run)
      {:ok, _} = Projector.project(run)

      assert [%{attempts: 2, allowed: 1, denied: 1, last_decision: "denied"}] =
               projection(run).connections
    end

    test "a destination reached on both channels is two rows, across passes and a rebuild",
         %{run: run} do
      event_fixture(run, 1, "run.egress", egress_data())

      event_fixture(
        run,
        2,
        "run.egress",
        egress_data(%{"channel" => "stack", "decision" => "denied", "rule" => ""})
      )

      {:ok, _} = Projector.project(run)
      event_fixture(run, 3, "run.egress", egress_data(%{"channel" => "stack"}))
      {:ok, run} = Projector.project(run)

      assert [
               %{channel: "session", attempts: 1, allowed: 1, denied: 0},
               %{channel: "stack", attempts: 2, allowed: 1, denied: 1}
             ] = projection(run).connections

      assert run.denied_count == 1

      before = projection(run)
      {:ok, _rebuilt} = Projector.rebuild(run)
      assert projection(run) == before
    end

    test "writes what the sessions used, once each across passes, and a rebuild writes the same",
         %{run: run} do
      exited = %{"session" => 1, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 900}

      event_fixture(
        run,
        1,
        "session.exited",
        Map.merge(exited, %{"peak_memory_bytes" => 2_048, "cpu_time_ms" => 1_500})
      )

      {:ok, run} = Projector.project(run)
      assert {run.peak_memory_bytes, run.cpu_time_ms} == {2_048, 1_500}

      event_fixture(
        run,
        2,
        "session.exited",
        Map.merge(exited, %{"session" => 2, "peak_memory_bytes" => 1_024, "cpu_time_ms" => 500})
      )

      {:ok, run} = Projector.project(run)
      {:ok, run} = Projector.project(run)
      assert {run.peak_memory_bytes, run.cpu_time_ms} == {2_048, 2_000}

      {:ok, rebuilt} = Projector.rebuild(run)
      assert {rebuilt.peak_memory_bytes, rebuilt.cpu_time_ms} == {2_048, 2_000}
    end

    test "the run counts its denied egress events, once each, and a rebuild counts the same",
         %{run: run} do
      event_fixture(run, 1, "run.egress", egress_data(%{"decision" => "denied", "rule" => ""}))
      {:ok, run} = Projector.project(run)
      assert run.denied_count == 1

      events_fixture(run, [
        {2, "run.egress", egress_data()},
        {3, "run.egress", egress_data(%{"host" => "b.example", "decision" => "denied"})},
        {4, "run.egress", egress_data(%{"decision" => "denied", "rule" => ""})}
      ])

      {:ok, run} = Projector.project(run)
      {:ok, run} = Projector.project(run)
      assert run.denied_count == 3

      before = projection(run)
      {:ok, rebuilt} = Projector.rebuild(run)
      assert rebuilt.denied_count == 3
      assert projection(run) == before
    end

    test "a run API request that was asked to wait is no denial, live and after a rebuild",
         %{run: run} do
      api = fn status, decision ->
        egress_data(%{
          "host" => "run-api.qory.invalid",
          "port" => 80,
          "rule" => "wall:run-api",
          "status" => status,
          "decision" => decision
        })
      end

      events_fixture(run, [
        {1, "run.egress", api.(200, "allowed")},
        {2, "run.egress", api.(429, "denied")}
      ])

      {:ok, run} = Projector.project(run)
      assert run.denied_count == 0

      events_fixture(run, [
        {3, "run.egress", api.(403, "denied")},
        {4, "run.egress", api.(429, "denied")}
      ])

      {:ok, run} = Projector.project(run)
      assert run.denied_count == 1

      assert [%{attempts: 4, allowed: 1, denied: 1, last_decision: nil, last_status: 429}] =
               projection(run).connections

      before = projection(run)
      {:ok, rebuilt} = Projector.rebuild(run)
      assert rebuilt.denied_count == 1
      assert projection(run) == before
    end

    test "a denial to a host longer than 255 bytes is a row with the host cut, and counts",
         %{run: run} do
      prefix = String.duplicate("abcdefgh.", 28)
      denied = %{"decision" => "denied", "rule" => ""}

      event_fixture(
        run,
        1,
        "run.egress",
        egress_data(Map.put(denied, "host", prefix <> "one.example"))
      )

      {:ok, run} = Projector.project(run)
      assert run.denied_count == 1

      # Other hosts with the same first 252 bytes: the same row, from another pass and
      # from two events in one pass.
      event_fixture(
        run,
        2,
        "run.egress",
        egress_data(Map.put(denied, "host", prefix <> "two.example"))
      )

      {:ok, run} = Projector.project(run)

      events_fixture(run, [
        {3, "run.egress", egress_data(%{"host" => prefix <> "three.example"})},
        {4, "run.egress", egress_data(Map.put(denied, "host", prefix <> "four.example"))}
      ])

      {:ok, run} = Projector.project(run)
      assert run.denied_count == 3

      cut = prefix <> "…"
      assert byte_size(cut) == 255

      assert [%{host: ^cut, attempts: 4, allowed: 1, denied: 3, last_sequence: 4}] =
               projection(run).connections

      before = projection(run)
      {:ok, rebuilt} = Projector.rebuild(run)
      assert rebuilt.denied_count == 3
      assert projection(run) == before
    end

    test "the mode, path rule, credential and request method are the last attempt's", %{
      run: run
    } do
      terminated = %{
        "method" => "HTTPS",
        "path" => "/v1/messages",
        "request_method" => "POST",
        "path_rule" => "/v1/*",
        "credential" => "model-key"
      }

      event_fixture(run, 5, "run.egress", egress_data(terminated))
      {:ok, _} = Projector.project(run)

      # An earlier attempt arriving later changes none of them.
      event_fixture(
        run,
        2,
        "run.egress",
        egress_data(%{terminated | "request_method" => "GET", "credential" => "old-key"})
        |> Map.put("mode", "observe")
      )

      {:ok, _} = Projector.project(run)

      assert [connection] = projection(run).connections
      assert connection.attempts == 2
      assert connection.last_mode == "enforce"
      assert connection.last_path_rule == "/v1/*"
      assert connection.last_credential == "model-key"
      assert connection.last_request_method == "POST"

      # A later one without a credential clears it: the columns say the last attempt.
      event_fixture(
        run,
        9,
        "run.egress",
        egress_data(Map.drop(terminated, ["credential"]))
      )

      {:ok, _} = Projector.project(run)
      assert [%{last_credential: nil, last_sequence: 9}] = projection(run).connections

      before = projection(run)
      {:ok, _} = Projector.rebuild(run)
      assert projection(run) == before
    end

    test "a tool invocation's tool and status are the last attempt's, by sequence", %{
      run: run
    } do
      event_fixture(run, 5, "run.egress", tool_invocation_data(%{"status" => 201}))
      {:ok, _} = Projector.project(run)

      # An earlier attempt arriving later changes neither.
      event_fixture(run, 2, "run.egress", tool_invocation_data(%{"status" => 500}))
      {:ok, _} = Projector.project(run)

      assert [%{attempts: 2, last_tool: "files", last_status: 201, last_sequence: 5}] =
               projection(run).connections

      # A later refusal was answered by no one: the status is cleared, the tool stays.
      event_fixture(
        run,
        9,
        "run.egress",
        tool_invocation_data(%{"decision" => "denied", "outcome" => "refused"})
        |> Map.delete("status")
      )

      {:ok, _} = Projector.project(run)

      assert [%{attempts: 3, denied: 1, last_tool: "files", last_status: nil, last_sequence: 9}] =
               projection(run).connections

      before = projection(run)
      {:ok, _} = Projector.rebuild(run)
      assert projection(run) == before
    end

    test "a later attempt without a tool clears the tool across passes; an earlier one does not",
         %{run: run} do
      event_fixture(run, 5, "run.egress", tool_invocation_data(%{}))
      {:ok, _} = Projector.project(run)

      # An earlier attempt without a tool, arriving later, is not the last.
      event_fixture(
        run,
        3,
        "run.egress",
        tool_invocation_data(%{}) |> Map.drop(["tool", "status"])
      )

      {:ok, _} = Projector.project(run)

      assert [%{last_tool: "files", last_status: 200, last_sequence: 5}] =
               projection(run).connections

      # A later one is.
      event_fixture(
        run,
        8,
        "run.egress",
        tool_invocation_data(%{}) |> Map.drop(["tool", "status"])
      )

      {:ok, _} = Projector.project(run)

      assert [%{attempts: 3, last_tool: nil, last_status: nil, last_sequence: 8}] =
               projection(run).connections

      before = projection(run)
      {:ok, _} = Projector.rebuild(run)
      assert projection(run) == before
    end

    test "an earlier egress event arriving later does not take over the last columns", %{
      run: run
    } do
      event_fixture(run, 5, "run.egress", egress_data(%{"outcome" => "dial_failed"}))
      {:ok, _} = Projector.project(run)
      event_fixture(run, 2, "run.egress", egress_data())
      {:ok, _} = Projector.project(run)

      assert [connection] = projection(run).connections
      assert connection.attempts == 2
      assert connection.last_outcome == "dial_failed"
      assert connection.first_seen_at == at(2)
      assert connection.last_seen_at == at(5)
    end

    test "at equal times the higher sequence is the last, whichever arrives first", %{
      scope: scope
    } do
      events = [
        {4, "run.egress", egress_data(%{"outcome" => "connected"}), time: at(9)},
        {5, "run.egress", egress_data(%{"outcome" => "dial_failed"}), time: at(9)}
      ]

      for order <- [events, Enum.reverse(events)] do
        run = run_fixture(scope)

        for event <- order do
          events_fixture(run, [event])
          {:ok, _} = Projector.project(run)
        end

        assert [%{attempts: 2, last_outcome: "dial_failed", last_sequence: 5}] =
                 projection(run).connections
      end
    end

    test "the later of ping and run.started says Forager's version, in any order", %{
      scope: scope
    } do
      events = [
        {1, "ping", %{"forager_version" => "v0.4.0", "contract_version" => 1}},
        {2, "run.started", started_data(%{"forager_version" => "v0.4.1"})}
      ]

      for order <- [events, Enum.reverse(events)] do
        run = run_fixture(scope)

        for event <- order do
          events_fixture(run, [event])
          {:ok, _} = Projector.project(run)
        end

        assert Repo.get!(Run, run.id).forager_version == "v0.4.1"
      end
    end

    test "a late run.started revives a lost run and clears lost_at", %{scope: scope} do
      run = run_fixture(scope, %{state: "lost", lost_at: at(500)})
      events_fixture(run, [{2, "run.started", started_data()}])

      assert {:ok, %Run{state: "running", lost_at: nil}} = Projector.project(run)
    end

    test "a late lower sequence is projected and never regresses the run", %{run: run} do
      [ping, started, session_started | rest] = record()
      events_fixture(run, rest)
      {:ok, run} = Projector.project(run)

      assert run.state == "completed"
      assert run.projected_sequence == 0

      events_fixture(run, [started, session_started])
      {:ok, run} = Projector.project(run)

      assert run.state == "completed"
      assert {run.host, run.runtime} == {"dev-laptop", "claude"}
      assert run.projected_sequence == 0

      events_fixture(run, [ping])
      {:ok, run} = Projector.project(run)
      assert run.projected_sequence == 15
    end

    test "projected_sequence stops before a gap and moves on when it fills", %{run: run} do
      log = %{"stream" => "stdout", "bytes" => Base.encode64("x")}

      events_fixture(run, [{1, "run.log", log}, {2, "run.log", log}, {4, "run.log", log}])
      assert {:ok, %Run{projected_sequence: 2}} = Projector.project(run)

      events_fixture(run, [{6, "run.log", log}])
      assert {:ok, %Run{projected_sequence: 2}} = Projector.project(run)

      events_fixture(run, [{3, "run.log", log}])
      assert {:ok, %Run{projected_sequence: 4}} = Projector.project(run)

      events_fixture(run, [{5, "run.log", log}])
      assert {:ok, %Run{projected_sequence: 6}} = Projector.project(run)
    end

    test "any order of arrival, in any batching, gives the same projection", %{scope: scope} do
      in_order = run_fixture(scope)
      events_fixture(in_order, record())
      {:ok, _} = Projector.project(in_order)
      expected = projection(in_order)

      for seed <- 1..12 do
        :rand.seed(:exsss, {seed, seed + 1, seed + 2})
        run = run_fixture(scope)

        record()
        |> Enum.shuffle()
        |> Enum.chunk_every(Enum.random(1..5))
        |> Enum.each(fn batch ->
          events_fixture(run, batch)
          {:ok, _} = Projector.project(run)
        end)

        assert projection(run) == expected
      end
    end

    test "session events and unknown types are marked projected and fold nothing", %{run: run} do
      events_fixture(run, [
        {1, "runtime.started", %{"session_id" => "session-1"}},
        {2, "something.unheard_of", %{"anything" => true}}
      ])

      {:ok, projected} = Projector.project(run)

      assert projected.state == "pending"
      assert projected.projected_sequence == 2
      assert projection(run).unprojected == 0
    end

    test "log bytes that are not base64 are skipped, counted, and never logged", %{run: run} do
      events_fixture(run, [
        {1, "run.log", %{"stream" => "stdout", "bytes" => "%%not-base64-marker%%"}},
        {2, "run.log", %{"stream" => "stdout", "bytes" => Base.encode64("kept")}}
      ])

      log = capture_log(fn -> assert {:ok, _} = Projector.project(run) end)

      assert log =~ "log chunks skipped"
      assert log =~ "count=1"
      refute log =~ "not-base64-marker"
      assert [{2, "stdout", "kept"}] = projection(run).log_chunks
      assert projection(run).unprojected == 0
    end

    test "data that does not follow its schema never fails the projection", %{run: run} do
      events_fixture(run, [
        {1, "run.started", %{"args" => "not a list", "labels" => [1, 2], "runtime" => 7}},
        {2, "run.heartbeat", %{"elapsed_seconds" => "soon", "interval_seconds" => 0}},
        {3, "run.egress", %{"host" => "api.example.com", "port" => "https"}},
        {4, "run.exited", %{"state" => 1, "exit_code" => "zero"}}
      ])

      assert {:ok, %Run{state: "failed", args: [], labels: %{}, projected_sequence: 4}} =
               Projector.project(run)
    end

    test "integers no column can hold are read as absent and block nothing", %{run: run} do
      huge = 99_999_999_999_999_999_999

      events_fixture(run, [
        {1, "ping", %{"forager_version" => "v0.4.0", "contract_version" => huge}},
        {2, "run.started", started_data()},
        {3, "run.heartbeat", %{"elapsed_seconds" => huge, "interval_seconds" => 2_000_000_000}},
        {4, "run.egress", egress_data(%{"port" => huge})},
        {5, "run.egress", egress_data(%{"port" => 70_000})},
        {6, "run.egress", egress_data(%{"path" => "/" <> String.duplicate("a", 100_000)})},
        {7, "run.exited", %{"state" => "failed", "exit_code" => huge, "duration_ms" => huge}}
      ])

      assert {:ok, %Run{} = projected} = Projector.project(run)

      assert projected.state == "failed"
      assert projected.projected_sequence == 7
      assert projected.contract_version == nil
      assert projected.elapsed_seconds == nil
      assert projected.heartbeat_interval_seconds == nil
      assert projected.exit_code == nil
      assert projected.duration_ms == nil
      assert %{unprojected: 0, connections: [%{port: 443, attempts: 1}]} = projection(run)

      before = projection(run)
      assert {:ok, _} = Projector.rebuild(run)
      assert projection(run) == before
    end

    test "projected_sequence advances over more than a page of events", %{run: run} do
      now = DateTime.utc_now()

      rows =
        for sequence <- 1..2500 do
          %{
            id: Ecto.UUID.generate(),
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            run_id: run.id,
            sequence: sequence,
            node_event_id: Ecto.UUID.generate(),
            type: "dev.qory.runtime.started",
            time: now,
            data: %{},
            received_at: now
          }
        end

      Repo.insert_all(Event, rows)

      assert {:ok, %Run{projected_sequence: 2500}} = Projector.project(run)
    end

    test "broadcasts on the workspace's topic and the run's", %{scope: scope, run: run} do
      Runs.subscribe(scope)
      Runs.subscribe(scope, run)
      events_fixture(run, Enum.take(record(), 5))

      {:ok, _} = Projector.project(run)

      assert_receive {:run_changed, %Run{state: "running"}}
      assert_receive {:run_projected, %Run{state: "running"}, 1, 5}

      {:ok, _} = Projector.project(run)
      refute_receive {:run_changed, _}
      refute_receive {:run_projected, _, _, _}
    end

    test "a run that is gone is not found", %{run: run} do
      Repo.delete!(run)
      assert {:error, :not_found} = Projector.project(run)
    end
  end

  describe "a bare session" do
    @agent session_started_data(%{"terminal" => %{"cols" => 120, "rows" => 40}})
    # The members of Forager's `fixtures/link/link-batch-session-bare.json`.
    @helper %{
      "session" => 2,
      "runtime" => "git",
      "bare" => true,
      "command" => "git",
      "args" => ["status"],
      "dir" => "/home/dev/app",
      "interactive" => false
    }

    defp members(%Run{} = run) do
      {run.runtime, run.command, run.args, run.dir, run.interactive, run.image, run.terminal_cols,
       run.terminal_rows}
    end

    defp orders([]), do: [[]]
    defp orders(events), do: for(e <- events, rest <- orders(events -- [e]), do: [e | rest])

    # Every order of arrival, one pass per event, then a rebuild of the last run.
    defp assert_arrivals(scope, events, expected) do
      for order <- orders(events) do
        run = run_fixture(scope)

        for event <- order do
          events_fixture(run, [event])
          {:ok, _run} = Projector.project(run)
        end

        sequences = Enum.map(order, &elem(&1, 0))
        assert members(Repo.get!(Run, run.id)) == expected, "after #{inspect(sequences)}"

        {:ok, rebuilt} = Projector.rebuild(run)
        assert members(rebuilt) == expected, "rebuilt after #{inspect(sequences)}"
      end
    end

    @agent_members {"claude", "claude", ["-p", "fix the build"], "/work", false, nil, 120, 40}
    @helper_members {"git", "git", ["status"], "/home/dev/app", false, nil, nil, nil}

    test "leaves the agent's fields, in any order of arrival", %{scope: scope} do
      # The agent first by sequence, and last.
      assert_arrivals(
        scope,
        [{2, "session.started", @agent}, {5, "session.started", @helper}],
        @agent_members
      )

      assert_arrivals(
        scope,
        [{5, "session.started", @agent}, {2, "session.started", @helper}],
        @agent_members
      )
    end

    test "shows when it is the only session, and the first of two", %{scope: scope} do
      assert_arrivals(scope, [{3, "session.started", @helper}], @helper_members)

      sh = Map.merge(@helper, %{"runtime" => "sh", "command" => "sh", "args" => []})

      assert_arrivals(
        scope,
        [{3, "session.started", @helper}, {6, "session.started", sh}],
        @helper_members
      )
    end

    test "the last agent's session still wins", %{scope: scope} do
      codex = session_started_data(%{"runtime" => "codex", "command" => "codex"})

      assert_arrivals(
        scope,
        [
          {2, "session.started", @agent},
          {4, "session.started", @helper},
          {6, "session.started", codex}
        ],
        {"codex", "codex", ["-p", "fix the build"], "/work", false, nil, nil, nil}
      )
    end

    test "a projected resize stands when an agent's start replaces the bare one",
         %{scope: scope} do
      on_pty = Map.merge(@helper, %{"terminal" => %{"cols" => 80, "rows" => 24}})

      assert_arrivals(
        scope,
        [
          {2, "session.started", @agent},
          {3, "run.resized", %{"cols" => 100, "rows" => 30}},
          {5, "session.started", on_pty}
        ],
        put_elem(put_elem(@agent_members, 6, 100), 7, 30)
      )
    end

    test "a helper's resize leaves the agent's size, in any order of arrival", %{scope: scope} do
      on_pty = Map.merge(@helper, %{"terminal" => %{"cols" => 80, "rows" => 24}})

      assert_arrivals(
        scope,
        [
          {2, "session.started", @agent},
          {5, "session.started", on_pty},
          {6, "run.resized", %{"cols" => 100, "rows" => 30, "session" => 2}}
        ],
        @agent_members
      )

      # The resize before its bare start, as two arrivals alone, with the agent projected.
      for order <- [[:resize, :helper], [:helper, :resize]] do
        run = run_fixture(scope)
        events_fixture(run, [{2, "session.started", @agent}])
        {:ok, _run} = Projector.project(run)

        for step <- order do
          events_fixture(run, [
            case step do
              :helper -> {5, "session.started", on_pty}
              :resize -> {6, "run.resized", %{"cols" => 100, "rows" => 30, "session" => 2}}
            end
          ])

          {:ok, _run} = Projector.project(run)
        end

        assert members(Repo.get!(Run, run.id)) == @agent_members, inspect(order)
      end

      # The number of the agent, and no number, still count.
      for extra <- [%{"session" => 1}, %{}] do
        resize = Map.merge(%{"cols" => 100, "rows" => 30}, extra)

        assert_arrivals(
          scope,
          [
            {2, "session.started", @agent},
            {5, "session.started", on_pty},
            {6, "run.resized", resize}
          ],
          put_elem(put_elem(@agent_members, 6, 100), 7, 30)
        )
      end
    end

    test "an agent on pipes shows no size after a helper's resize", %{scope: scope} do
      on_pipes = Map.drop(@agent, ["terminal"])
      on_pty = Map.merge(@helper, %{"terminal" => %{"cols" => 80, "rows" => 24}})

      assert_arrivals(
        scope,
        [
          {2, "session.started", on_pipes},
          {5, "session.started", on_pty},
          {6, "run.resized", %{"cols" => 100, "rows" => 30, "session" => 2}}
        ],
        {"claude", "claude", ["-p", "fix the build"], "/work", false, nil, nil, nil}
      )
    end

    test "a helper with the run to show has its resizes count", %{scope: scope} do
      first = Map.merge(@helper, %{"session" => 1, "terminal" => %{"cols" => 80, "rows" => 24}})
      second = Map.merge(@helper, %{"session" => 2, "terminal" => %{"cols" => 70, "rows" => 20}})

      assert_arrivals(
        scope,
        [
          {2, "session.started", first},
          {3, "run.resized", %{"cols" => 100, "rows" => 30, "session" => 1}},
          {5, "session.started", second},
          {6, "run.resized", %{"cols" => 60, "rows" => 10, "session" => 2}}
        ],
        put_elem(put_elem(@helper_members, 6, 100), 7, 30)
      )
    end

    test "the last resize that counts is read past a malformed one", %{scope: scope} do
      on_pty = Map.merge(@helper, %{"terminal" => %{"cols" => 80, "rows" => 24}})
      run = run_fixture(scope)

      for event <- [
            {5, "session.started", on_pty},
            {3, "run.resized", %{"cols" => 100, "rows" => 30}},
            {4, "run.resized", %{"cols" => 0, "rows" => 30}},
            {2, "session.started", @agent}
          ] do
        events_fixture(run, [event])
        {:ok, _run} = Projector.project(run)
      end

      assert members(Repo.get!(Run, run.id)) == put_elem(put_elem(@agent_members, 6, 100), 7, 30)
    end

    test "the timeline reads a mark as the fold does: only `true`", %{scope: scope} do
      for {value, shown} <- [{true, 2}, {"true", 5}, {1, 5}, {false, 5}] do
        run = run_fixture(scope)

        events_fixture(run, [
          {1, "run.started", started_data()},
          {2, "session.started", @agent},
          {5, "session.started", Map.put(@helper, "bare", value)}
        ])

        {:ok, run} = Projector.project(run)
        assert [%{kind: :run_started, session_seq: ^shown}] = Record.timeline(scope, run).items
      end
    end

    test "a value of bare other than true is no mark", %{scope: scope} do
      for value <- [false, "true", 1] do
        marked = Map.put(@helper, "bare", value)

        assert_arrivals(
          scope,
          [{2, "session.started", @agent}, {5, "session.started", marked}],
          @helper_members
        )
      end
    end

    test "its log chunk is projected, and the timeline shows the agent", %{scope: scope} do
      run = run_fixture(scope)
      log = %{"stream" => "stdout", "bytes" => Base.encode64("x"), "session" => 2}

      events_fixture(run, [
        {1, "run.started", started_data()},
        {2, "session.started", @agent},
        {4, "session.started", @helper},
        {5, "run.log", log}
      ])

      {:ok, run} = Projector.project(run)

      assert run.runtime == "claude"
      assert Repo.get_by!(LogChunk, run_id: run.id).sequence == 5

      assert [%{sequence: 2, time: first, bare: false}, %{sequence: 4, bare: true}] =
               Record.session_starts(scope, run)

      assert first == at(2)
      assert [%{kind: :run_started, session_seq: 2}] = Record.timeline(scope, run).items
    end
  end

  # That it never raises and logs no event data is asked in `Apiary.Runs.ProjectorGuardTest`,
  # which is not async: a log captured here would hold other tests' lines too.
  describe "project_async/1" do
    test "projects", %{run: run} do
      events_fixture(run, record())
      assert :ok = Projector.project_async(run)
      assert Repo.get!(Run, run.id).state == "completed"
    end
  end

  describe "rebuild/1" do
    test "equals the incremental result", %{scope: scope, run: run} do
      record()
      |> Enum.chunk_every(3)
      |> Enum.each(fn batch ->
        events_fixture(run, batch)
        {:ok, _} = Projector.project(run)
      end)

      incremental = projection(run)

      assert {:ok, %Run{state: "completed"}} = Projector.rebuild(run)
      assert projection(run) == incremental

      # And it is a rebuild: projections that no event accounts for are gone.
      Repo.update_all(from(c in Connection, where: c.run_id == ^run.id), set: [attempts: 99])
      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [host: "elsewhere"])

      assert {:ok, _} = Projector.rebuild(run)
      assert projection(run) == incremental

      assert Runs.get_run!(scope, run.id).host == "dev-laptop"
    end

    test "keeps the registration's fields, which no event folds", %{run: run} do
      labels = %{"forge" => "git.example.com", "repository" => "acme/shop"}
      registered_at = DateTime.utc_now()
      digest = :crypto.hash(:sha256, "the registration's body")

      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [
          registered_at: registered_at,
          registration_labels: labels,
          registration_about: %{"kind" => "fix"},
          registration_digest: digest,
          registration_interval_seconds: 100,
          registration_answer_digest: "sha256=" <> String.duplicate("0", 64)
        ]
      )

      events_fixture(run, record())
      assert {:ok, _} = Projector.project(run)
      assert {:ok, _} = Projector.rebuild(run)

      rebuilt = Repo.get!(Run, run.id)
      assert rebuilt.registration_labels == labels
      assert rebuilt.registration_about == %{"kind" => "fix"}
      assert rebuilt.registered_at == registered_at
      assert rebuilt.registration_digest == digest
      assert rebuilt.registration_interval_seconds == 100
      assert rebuilt.registration_answer_digest == "sha256=" <> String.duplicate("0", 64)
    end

    test "what the run is about is stored and survives a rebuild", %{run: run} do
      about = %{
        "kind" => "implementation",
        "title" => "Fix the login redirect",
        "subjects" => [
          %{"type" => "ticket", "ref" => "ENG-17", "url" => "https://tracker.example.com/ENG-17"},
          %{"type" => "pull request", "ref" => "#412", "url" => "javascript:alert(1)"}
        ],
        "details" => %{"ticket" => %{"priority" => "high"}, "attempts" => [1, 2]}
      }

      event_fixture(run, 2, "run.started", started_data(%{"about" => about}))
      {:ok, _} = Projector.project(run)

      stored = Repo.get!(Run, run.id)
      assert stored.about_kind == "implementation"
      assert stored.about_title == "Fix the login redirect"

      assert stored.about_subjects == [
               %{
                 "type" => "ticket",
                 "ref" => "ENG-17",
                 "url" => "https://tracker.example.com/ENG-17"
               },
               %{"type" => "pull request", "ref" => "#412"}
             ]

      assert stored.about_details == about["details"]

      incremental = projection(run)

      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [about_kind: "other", about_title: nil, about_subjects: [], about_details: nil]
      )

      assert {:ok, _} = Projector.rebuild(run)
      assert projection(run) == incremental
    end

    test "a rebuild clears what no event says the run is about", %{run: run} do
      event_fixture(run, 2, "run.started", started_data())
      {:ok, _} = Projector.project(run)

      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [
          about_kind: "implementation",
          about_title: "Fix the login redirect",
          about_subjects: [%{"type" => "ticket", "ref" => "ENG-17"}],
          about_details: %{"attempt" => 1}
        ]
      )

      assert {:ok, rebuilt} = Projector.rebuild(run)

      assert {rebuilt.about_kind, rebuilt.about_title, rebuilt.about_subjects,
              rebuilt.about_details} == {nil, nil, [], nil}
    end

    # The record here stops before its exit: a lost run is rebuilt from its events alone,
    # and the next liveness check finds it lost again.
    test "rebuilds a lost run from its events alone", %{run: run} do
      events_fixture(run, Enum.drop(record(), -1))
      {:ok, %{state: "running"}} = Projector.project(run)

      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [state: "lost", lost_at: DateTime.utc_now()]
      )

      assert {:ok, rebuilt} = Projector.rebuild(run)
      assert rebuilt.state == "running"
      assert rebuilt.lost_at == nil
      assert rebuilt.runtime == "claude"
      assert rebuilt.elapsed_seconds == 60
    end
  end
end

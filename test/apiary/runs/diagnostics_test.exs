defmodule Apiary.Runs.DiagnosticsTest do
  # The run diagnostics document (`Apiary.Runs.Diagnostics`): every document it builds is
  # valid under the vendored contract (`priv/contract/diagnostics/v1/`), whose fixtures
  # are checked first; what each reader reads; every text as stored, a secret too, and the
  # secrets listed; the events' and the log's bounds; the size cap; a run whose events or
  # log the retention removed; the pages of a run's earlier events; and the run's model
  # keys. Not async: a test of an instance
  # admin hides the instance's organisation, a row every test shares.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccountsFixtures, only: [user_fixture: 0]
  import Apiary.DispatchedRunsFixtures

  import Apiary.ModelKeysFixtures,
    only: [device_login: 1, key_value!: 2, login_tokens: 1, run_keys!: 2]

  import Apiary.NodesFixtures, only: [target_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{Connections, DeliveryFixtures, DiagnosticsSchema, Dispatches, Repo}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Diagnostics, LogChunk, Run}
  alias Apiary.Secrets.Value

  # The document's schema refers to Forager's (`Apiary.DiagnosticsSchema`).
  @moduletag :contract

  @secret "qak_AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA"
  @code "qecn_7K3M9P2Q4R6S8T0V1W5X3Y9Z2A"
  @run_key "qrk_eyJ2ZXJzaW9uIjoxfQ.c2lnbmF0dXJlLWJ5dGVz"
  @github "ghp_" <> String.duplicate("c", 36)

  setup_all do
    %{schema: DiagnosticsSchema.root()}
  end

  defp valid!(schema, document) do
    decoded = document |> Jason.encode!() |> Jason.decode!()
    assert DiagnosticsSchema.validate(schema, decoded) == :ok
    decoded
  end

  defp chunk!(%Run{} = run, sequence, bytes, step \\ nil) do
    Repo.insert!(%LogChunk{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      run_id: run.id,
      sequence: sequence,
      stream: "terminal",
      bytes: bytes,
      step: step
    })
  end

  describe "the contract's fixtures" do
    test "each document is valid, and each invalid one refused", %{schema: schema} do
      dir = DiagnosticsSchema.fixtures_dir()
      valid = Path.wildcard(Path.join(dir, "diagnostics/*.json"))
      # The files of a page of events, `events-page-…`, are checked in the next describe,
      # those of the run list, `runs-…`, under its schemas
      # (`Apiary.Runs.RunListTest`), those of the variable list, `variables-…`, under
      # theirs (`ApiaryWeb.Contract.VariablesControllerTest`), and those of the set and the
      # unset, `variable-set-…` and `variable-unset-…`, under theirs
      # (`ApiaryWeb.Contract.MemberVariablesControllerTest`).
      invalid =
        dir
        |> Path.join("invalid/*.json")
        |> Path.wildcard()
        |> Enum.reject(
          &String.starts_with?(Path.basename(&1), [
            "events-page-",
            "runs-",
            "variables-",
            "variable-set-",
            "variable-unset-"
          ])
        )

      assert length(valid) == 11 and length(invalid) == 38

      for file <- valid do
        assert DiagnosticsSchema.validate(schema, file |> File.read!() |> Jason.decode!()) ==
                 :ok,
               file
      end

      for file <- invalid do
        assert {:error, _} =
                 DiagnosticsSchema.validate(schema, file |> File.read!() |> Jason.decode!()),
               file
      end
    end
  end

  describe "a page of a run's events" do
    setup do
      %{scope: scope} = sign_up_fixture()

      %{
        page: DiagnosticsSchema.events(),
        scope: scope,
        run: run_fixture(scope, %{public_id: Run.new_public_id()})
      }
    end

    # The page below `before`, valid under its schema and within the bound.
    defp page!(schema, run, before, opts \\ []) do
      json = Diagnostics.encode_events(run, before, opts)
      assert byte_size(json) <= Keyword.get(opts, :max_bytes, Diagnostics.max_bytes())
      page = Jason.decode!(json)
      assert DiagnosticsSchema.validate(schema, page) == :ok
      assert Enum.sort(Map.keys(page)) == ["events", "events_omitted", "version"]
      page
    end

    defp sequences(document), do: Enum.map(document["events"], & &1["sequence"])

    # The events of `document` and of every page below it, read as the contract says: as
    # long as `events_omitted` is above 0, the page below the first event. Each page is put
    # in front. Returns the events and the number of pages.
    defp every_event(schema, run, document, opts \\ []) do
      Stream.iterate({document, 0}, fn {read, pages} ->
        [oldest | _] = sequences(read)
        page = page!(schema, run, oldest, opts)
        assert length(page["events"]) + page["events_omitted"] == read["events_omitted"]
        {%{page | "events" => page["events"] ++ read["events"]}, pages + 1}
      end)
      |> Enum.find(fn {read, _pages} -> read["events_omitted"] == 0 end)
      |> then(fn {read, pages} -> {read["events"], pages} end)
    end

    defp heartbeats!(run, sequences, data) do
      now = DateTime.utc_now()

      sequences
      |> Enum.map(
        &%{
          id: Ecto.UUID.generate(),
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          sequence: &1,
          node_event_id: Ecto.UUID.generate(),
          type: "dev.qory.run.heartbeat",
          time: now,
          data: data,
          received_at: now
        }
      )
      |> Enum.chunk_every(500)
      |> Enum.each(&Repo.insert_all(Apiary.Runs.Event, &1))
    end

    test "each fixture is valid, and the invalid one refused", %{page: schema} do
      dir = DiagnosticsSchema.fixtures_dir()
      decode = &(&1 |> File.read!() |> Jason.decode!())

      assert [valid] = Path.wildcard(Path.join(dir, "events/*.json"))
      assert DiagnosticsSchema.validate(schema, decode.(valid)) == :ok

      assert [invalid] = Path.wildcard(Path.join(dir, "invalid/events-page-*.json"))
      assert {:error, _} = DiagnosticsSchema.validate(schema, decode.(invalid))
    end

    test "has the events below the sequence as the document has them, without the log and transcript events",
         %{page: schema, run: run} do
      events_fixture(run, [
        {1, "run.started", %{"note" => "key #{@secret}"}},
        {2, "run.log", %{"stream" => "terminal", "bytes" => Base.encode64("line\n")}},
        {3, "session.transcript", %{"session" => 1, "bytes" => Base.encode64("{}\n")}},
        {4, "run.heartbeat", %{}},
        {5, "run.exited", %{"exit_code" => 0}}
      ])

      document = Diagnostics.document(run, :instance)
      assert sequences(document) == [1, 4, 5]

      page = page!(schema, run, 5)
      assert page["events"] == Enum.take(document["events"], 2)
      assert page["events_omitted"] == 0

      assert sequences(page!(schema, run, 4)) == [1]
      assert sequences(page!(schema, run, 9_223_372_036_854_775_807)) == [1, 4, 5]

      assert page!(schema, run, 1) == %{"version" => 1, "events" => [], "events_omitted" => 0}
    end

    test "has the latest events below the sequence, at most 5,000, and counts the earlier ones",
         %{page: schema, run: run} do
      max = Diagnostics.max_events()
      heartbeats!(run, 1..(max + 7), %{})

      page = page!(schema, run, max + 6)
      assert sequences(page) == Enum.to_list(6..(max + 5))
      assert page["events_omitted"] == 5
    end

    test "read page by page, gives every event once, in order, from the document to the first event",
         %{page: schema, run: run} do
      # About 12 MiB of events: more than one answer has room for.
      stored = Enum.to_list(1..3_000)
      heartbeats!(run, stored, %{"text" => String.duplicate("x", 4_000)})

      document = Diagnostics.document(run, :instance)
      assert document["events_omitted"] > 0
      {events, pages} = every_event(schema, run, document)
      assert pages == 1
      assert Enum.map(events, & &1["sequence"]) == stored
    end

    test "read page by page, gives every event once, in order, over many pages",
         %{page: schema, run: run} do
      # The sequences between them are other events'.
      stored = Enum.to_list(3..300//3)
      heartbeats!(run, stored, %{"text" => String.duplicate("x", 100)})

      first = page!(schema, run, 1_000, max_bytes: 4_000)
      {events, pages} = every_event(schema, run, first, max_bytes: 4_000)
      assert pages > 5
      assert Enum.map(events, & &1["sequence"]) == stored
    end

    test "is empty, with 0 omitted, once the retention removed the events",
         %{page: schema, run: run} do
      events_fixture(run, [{1, "run.heartbeat", %{}}])
      assert sequences(page!(schema, run, 2)) == [1]

      pruned = run |> Ecto.Changeset.change(events_pruned_at: now()) |> Repo.update!()

      assert page!(schema, pruned, 2) ==
               %{"version" => 1, "events" => [], "events_omitted" => 0}
    end

    @tag needs: :factory
    test "is empty, with 0 omitted, for a run that a member has", %{page: schema, scope: scope} do
      %{run: run} = Apiary.MemberRunsFixtures.member_run_fixture(scope)
      events_fixture(run, [{1, "run.heartbeat", %{}}])

      assert page!(schema, run, 2) == %{"version" => 1, "events" => [], "events_omitted" => 0}
    end
  end

  describe "a run registered without a claim" do
    setup do
      %{scope: scope} = sign_up_fixture()
      %{scope: scope, run: run_fixture(scope, %{public_id: Run.new_public_id()})}
    end

    test "is valid, with no dispatch and no queue, its members from its columns",
         %{schema: schema, scope: scope, run: run} do
      events_fixture(run, [
        {1, "run.started", %{"about" => %{"kind" => "note"}}},
        {2, "run.exited", %{"exit_code" => 0}}
      ])

      target =
        target_fixture(%{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          collection_external_ref: "R_1001",
          system: "forge.example.com",
          path: "acme/example"
        })

      run =
        run
        |> Ecto.Changeset.change(
          state: "completed",
          exit_state: "completed",
          exit_code: 0,
          reason: "Not A Code",
          target_id: target.id,
          target_system: "forge.example.com",
          target_path: "acme/example",
          started_at: at(1),
          exited_at: at(2)
        )
        |> Repo.update!()

      now = ~U[2026-10-30 10:20:00.123456Z]
      document = valid!(schema, Diagnostics.document(run, :instance, now: now))

      assert document["version"] == 1
      assert document["time"] == "2026-10-30T10:20:00Z"
      assert document["instance"]["edition"] == "Qory Apiary"
      assert document["dispatches"] == []
      refute Map.has_key?(document, "queue")
      assert document["preparation"] == %{"steps" => []}
      assert document["machine_logs"] == []

      assert document["run"] == %{
               "id" => run.public_id,
               "state" => "completed",
               "exit_state" => "completed",
               "exit_code" => 0,
               "created_at" =>
                 run.inserted_at |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
               "started_at" => "2026-09-16T12:00:01Z",
               "exited_at" => "2026-09-16T12:00:02Z",
               "organisation" => %{"slug" => scope.organisation.slug},
               "workspace" => %{"id" => scope.workspace.public_id},
               "model_keys" => [],
               "target" => %{
                 "collection" => "R_1001",
                 "address" => %{"system" => "forge.example.com", "path" => "acme/example"},
                 "scope" =>
                   "#{scope.organisation.slug}/#{scope.workspace.slug}/#{target.public_id}",
                 "change_kinds" => []
               }
             }

      assert [%{"sequence" => 1, "type" => "dev.qory.run.started"}, %{"sequence" => 2}] =
               document["events"]

      assert document["events"] |> hd() |> Map.fetch!("time") == "2026-09-16T12:00:01.000000Z"
      assert document["events_omitted"] == 0
      assert document["log"] == %{"text" => "", "truncated" => false}
    end

    test "of a paused run is valid, with paused as its state and its exit",
         %{schema: schema, run: run} do
      run =
        run
        |> Ecto.Changeset.change(
          state: "paused",
          exit_state: "paused",
          exit_reason: "model_key_limit",
          started_at: at(1),
          exited_at: at(2)
        )
        |> Repo.update!()

      document = valid!(schema, Diagnostics.document(run, :instance))

      assert %{"state" => "paused", "exit_state" => "paused", "exit_reason" => "model_key_limit"} =
               document["run"]
    end

    test "has the target's collection and scope, and an address only where it matches the contract",
         %{schema: schema, scope: scope, run: run} do
      target =
        target_fixture(%{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          collection_external_ref: "Q_support"
        })

      target_of = fn system, path ->
        run
        |> Ecto.Changeset.change(target_id: target.id, target_system: system, target_path: path)
        |> Repo.update!()
        |> then(&valid!(schema, Diagnostics.document(&1, :instance)))
        |> get_in(["run", "target"])
      end

      target_scope = "#{scope.organisation.slug}/#{scope.workspace.slug}/#{target.public_id}"
      assert target_scope =~ ~r{/tg_}
      bare = %{"collection" => "Q_support", "scope" => target_scope, "change_kinds" => []}
      assert target_of.(nil, nil) == bare

      assert target_of.("forge.example.com", String.duplicate("p", 200)) == %{
               "collection" => "Q_support",
               "scope" => target_scope,
               "change_kinds" => [],
               "address" => %{
                 "system" => "forge.example.com",
                 "path" => String.duplicate("p", 200)
               }
             }

      for {system, path} <- [
            {"Forge.Example.com", "acme/shop"},
            {"forge.example.com:8443", "acme/shop"},
            {"forge.example.com", String.duplicate("p", 201)},
            {"forge.example.com", "acme\tshop"}
          ] do
        assert target_of.(system, path) == bare, inspect(path)
      end

      without =
        run
        |> Ecto.Changeset.change(target_id: nil, target_system: "forge.example.com")
        |> Repo.update!()

      refute Map.has_key?(
               valid!(schema, Diagnostics.document(without, :instance))["run"],
               "target"
             )
    end

    test "has the kinds of change the target's adapter lists, an empty list for none, and no outputs",
         %{schema: schema, run: run} do
      target =
        target_fixture(%{organisation_id: run.organisation_id, workspace_id: run.workspace_id})

      run = run |> Ecto.Changeset.change(target_id: target.id) |> Repo.update!()

      kinds_of = fn kinds ->
        {1, _rows} =
          Repo.update_all(from(n in Node, where: n.id == ^target.adapter_id),
            set: [change_kinds: kinds]
          )

        document = valid!(schema, Diagnostics.document(run, :instance))
        assert document["outputs"] == []
        document["run"]["target"]["change_kinds"]
      end

      assert kinds_of.(nil) == []
      assert kinds_of.(["pull-request", "reply"]) == ["pull-request", "reply"]
    end

    test "leaves out the machine logs for a person who is no instance admin",
         %{schema: schema, scope: scope, run: run} do
      %{scope: member} = join_fixture(scope, user_fixture())
      refute Apiary.Access.instance_admin?(member)

      document = valid!(schema, Diagnostics.document(run, member))
      refute Map.has_key?(document, "machine_logs")
      assert Map.has_key?(document, "log") and Map.has_key?(document, "events")
    end

    test "reads every event for a key, and the value of a leaked secret",
         %{schema: schema, run: run} do
      events_fixture(run, [
        {1, "run.started", %{"token" => @github}},
        {2, "run.exited", %{"exit_code" => 0}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)

      key = valid!(schema, Diagnostics.document(run, :instance))
      assert [%{"sequence" => 1}, %{"sequence" => 2}] = key["events"]
      assert key["events_omitted"] == 0
      assert [%{"place" => "event", "value" => @github}] = key["leaked_secrets"]
    end

    test "has the versions of qory and Forager, a step's start and the end of a connection, as the events say",
         %{schema: schema, run: run} do
      ended = %{
        "request_id" => "0123456789abcdef0123456789abc0c1",
        "sent_bytes" => 1830,
        "received_bytes" => 5214,
        "duration_ms" => 1050,
        "state" => "cut"
      }

      events_fixture(run, [
        {1, "run.started", %{"forager_version" => "0.7.0", "qory_version" => "0.9.0"}},
        {2, "run.step_started",
         %{
           "step" => 1,
           "name" => "start machine",
           "kind" => "machine",
           "started_at" => "2026-09-16T11:58:41.600Z"
         }},
        {3, "run.step_exited",
         %{"step" => 1, "state" => "succeeded", "exit_code" => -1, "duration_ms" => 58_400}},
        {4, "run.egress",
         %{
           "host" => "api.example",
           "port" => 443,
           "method" => "CONNECT",
           "outcome" => "connected",
           "request_id" => ended["request_id"]
         }},
        {5, "run.egress_ended", ended}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)
      document = valid!(schema, Diagnostics.document(run, :instance))

      assert %{"qory_version" => "0.9.0", "forager_version" => "0.7.0"} = document["run"]

      assert [
               %{"data" => %{"qory_version" => "0.9.0"}},
               _step_started,
               _step_exited,
               %{"data" => %{"request_id" => "0123456789abcdef0123456789abc0c1"}},
               %{"type" => "dev.qory.run.egress_ended", "data" => ^ended}
             ] = document["events"]

      assert [%{"started_at" => "2026-09-16T11:58:41Z", "duration_ms" => 58_400}] =
               document["preparation"]["steps"]
    end

    test "leaves out the log events, whose output is in the log, and counts none of them",
         %{schema: schema, run: run} do
      events_fixture(run, [
        {1, "run.log", %{"stream" => "terminal", "bytes" => Base.encode64("key #{@secret}\n")}},
        {2, "run.started", %{}},
        {3, "run.log", %{"stream" => "terminal", "bytes" => Base.encode64("again #{@secret}\n")}}
      ])

      chunk!(run, 1, "key #{@secret}\n")
      json = Jason.encode!(Diagnostics.document(run, :instance))
      document = valid!(schema, Jason.decode!(json))

      assert [%{"sequence" => 2}] = document["events"]
      assert document["events_omitted"] == 0
      refute json =~ binary_part(Base.encode64("key #{@secret}\n"), 4, 12)
      assert document["log"]["text"] == "key #{@secret}\n"
    end

    test "leaves out the transcript events, and counts none of them",
         %{schema: schema, run: run} do
      bytes = Base.encode64(~s({"type":"user","text":"line one"}\n))

      transcript = %{
        "session" => 1,
        "session_id" => "5d0c6a51-3b2e-4f7a-9c1d-8e6f4a2b0c37",
        "path" => "~/.claude/projects/-workspace/5d0c6a51-3b2e-4f7a-9c1d-8e6f4a2b0c37.jsonl",
        "offset" => 0,
        "bytes" => bytes
      }

      events_fixture(run, [
        {1, "session.transcript", transcript},
        {2, "run.started", %{}},
        {3, "session.transcript", %{transcript | "offset" => 33}}
      ])

      json = Jason.encode!(Diagnostics.document(run, :instance))
      document = valid!(schema, Jason.decode!(json))

      assert [%{"sequence" => 2}] = document["events"]
      assert document["events_omitted"] == 0
      refute json =~ bytes
    end

    test "keeps every text as stored, a secret too, and replaces U+0000 and bytes outside UTF-8",
         %{schema: schema, run: run} do
      events_fixture(run, [
        {1, "run.started", %{"note" => "key #{@secret}", @run_key => [%{"code" => @code}, 1]}}
      ])

      chunk!(run, 2, "token #{@run_key} and #{@code}\n")
      chunk!(run, 3, <<"nul ", 0, " and ", 0xFF, " end">>)

      json = Diagnostics.document(run, :instance) |> Jason.encode!()
      document = valid!(schema, Diagnostics.document(run, :instance))

      for secret <- [@secret, @run_key, @code], do: assert(json =~ secret)

      assert [%{"data" => data}] = document["events"]
      assert data == %{"note" => "key #{@secret}", @run_key => [%{"code" => @code}, 1]}

      assert document["log"]["text"] ==
               "token #{@run_key} and #{@code}\nnul \u{FFFD} and \u{FFFD} end"
    end

    test "has the last events, as many as it holds, and counts the earlier ones",
         %{schema: schema, run: run} do
      max = Diagnostics.max_events()
      now = DateTime.utc_now()

      rows =
        for sequence <- 1..(max + 7) do
          %{
            id: Ecto.UUID.generate(),
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            run_id: run.id,
            sequence: sequence,
            node_event_id: Ecto.UUID.generate(),
            type: "dev.qory.run.heartbeat",
            time: now,
            data: %{"n" => sequence},
            received_at: now
          }
        end

      for batch <- Enum.chunk_every(rows, 1_000), do: Repo.insert_all(Apiary.Runs.Event, batch)

      document = valid!(schema, Diagnostics.document(run, :instance))
      assert length(document["events"]) == max
      assert document["events_omitted"] == 7
      assert hd(document["events"])["sequence"] == 8
      assert List.last(document["events"])["sequence"] == max + 7
    end

    test "has the last 4 MiB of the output that belongs to no step, and says it cut it",
         %{schema: schema, run: run} do
      assert Diagnostics.max_log_bytes() == 4 * 1024 * 1024
      chunk!(run, 1, String.duplicate("a", 2_400_000))
      chunk!(run, 2, "step output\n", 1)
      chunk!(run, 3, String.duplicate("b", 2_400_000))
      chunk!(run, 4, "é" <> String.duplicate("c", 99_999))

      %{"log" => %{"text" => text, "truncated" => true}} =
        valid!(schema, Diagnostics.document(run, :instance))

      # 4,900,013 bytes of output, 12 of them a step's: the last 4,194,304 start in chunk 1.
      assert byte_size(text) == Diagnostics.max_log_bytes()
      refute text =~ "step output"
      assert String.ends_with?(text, "é" <> String.duplicate("c", 99_999))
      assert String.starts_with?(text, "a")
    end

    test "is at most 8 MiB: the oldest events are left out first",
         %{schema: schema, run: run} do
      now = DateTime.utc_now()
      big = String.duplicate("x", 4_000)

      rows =
        for sequence <- 1..3_000 do
          %{
            id: Ecto.UUID.generate(),
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            run_id: run.id,
            sequence: sequence,
            node_event_id: Ecto.UUID.generate(),
            type: "dev.qory.run.heartbeat",
            time: now,
            data: %{"text" => big},
            received_at: now
          }
        end

      for batch <- Enum.chunk_every(rows, 500), do: Repo.insert_all(Apiary.Runs.Event, batch)
      chunk!(run, 3_001, String.duplicate("\e[1m", 200_000))

      document = Diagnostics.document(run, :instance)
      assert byte_size(Jason.encode!(document)) <= Diagnostics.max_bytes()
      document = valid!(schema, document)

      kept = length(document["events"])
      assert kept > 0 and document["events_omitted"] == 3_000 - kept
      assert List.last(document["events"])["sequence"] == 3_000
      assert document["log"]["truncated"] == false
    end

    test "cuts the log's first part when the rest of the document is over the bound",
         %{schema: schema, run: run} do
      chunk!(run, 1, String.duplicate("\e", 100_000))

      document = Diagnostics.document(run, :instance, max_bytes: 200_000)
      assert byte_size(Jason.encode!(document)) <= 200_000
      document = valid!(schema, document)

      assert document["log"]["truncated"] == true
      assert document["events"] == [] and document["events_omitted"] == 0
    end

    test "leaves out what the retention removed", %{schema: schema, run: run} do
      events_fixture(run, [{1, "run.heartbeat", %{}}])
      chunk!(run, 2, "line\n")

      log_pruned = run |> Ecto.Changeset.change(log_pruned_at: now()) |> Repo.update!()
      document = valid!(schema, Diagnostics.document(log_pruned, :instance))
      refute Map.has_key?(document, "log")
      assert [_event] = document["events"]

      pruned =
        log_pruned |> Ecto.Changeset.change(events_pruned_at: now()) |> Repo.update!()

      document = valid!(schema, Diagnostics.document(pruned, :instance))
      refute Map.has_key?(document, "log")
      refute Map.has_key?(document, "events")
      refute Map.has_key?(document, "events_omitted")
    end
  end

  describe "a run's preparation" do
    setup do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, %{public_id: Run.new_public_id()})

      events_fixture(run, [
        {1, "run.started", started_data()},
        {2, "run.step_started", %{"step" => 1, "name" => "fetch acme/shop", "kind" => "fetch"}},
        {3, "run.log", step_log_data(1, "Cloning with #{@secret}\n")},
        {4, "run.step_exited",
         %{"step" => 1, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 100}},
        {5, "run.step_started", %{"step" => 2, "name" => "setup", "kind" => "setup"}},
        {6, "run.step_exited",
         %{"step" => 2, "state" => "failed", "exit_code" => 2, "duration_ms" => 50}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)
      %{scope: scope, run: run}
    end

    test "has the steps with their output as stored, and why it stopped",
         %{schema: schema, run: run} do
      document = valid!(schema, Diagnostics.document(run, :instance))

      assert %{
               "steps" => [
                 %{
                   "number" => 1,
                   "name" => "Fetch acme/shop",
                   "kind" => "fetch",
                   "state" => "succeeded",
                   "exit_code" => 0,
                   "duration_ms" => 100,
                   "output" => %{"text" => "Cloning with #{@secret}", "truncated" => false}
                 },
                 %{"number" => 2, "state" => "failed", "exit_code" => 2}
               ],
               "stopped" => %{
                 "cause" => "step_failed",
                 "step" => 2,
                 "fixer" => "workspace_admin",
                 "text" => text
               }
             } = document["preparation"]

      assert text =~ "Set up the dev container failed with exit code 2."
    end

    test "has no exit code for a run with no session",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, %{public_id: Run.new_public_id()})

      events_fixture(run, [
        {1, "run.started", started_data()},
        {2, "run.exited", %{"state" => "failed", "reason" => "no_session", "exit_code" => -1}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)
      assert run.exit_code == -1

      document = valid!(schema, Diagnostics.document(run, :instance))
      assert document["run"]["exit_reason"] == "no_session"
      refute Map.has_key?(document["run"], "exit_code")
    end

    test "has no exit code for a step with no process, and an image step's row name",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, %{public_id: Run.new_public_id()})
      reference = "registry.example/acme/app@sha256:" <> String.duplicate("0f1e2d3c", 8)

      events_fixture(run, [
        {1, "run.started", started_data()},
        {2, "run.step_started", %{"step" => 1, "name" => reference, "kind" => "image"}},
        {3, "run.step_exited",
         %{"step" => 1, "state" => "succeeded", "exit_code" => -1, "duration_ms" => 900}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)
      document = valid!(schema, Diagnostics.document(run, :instance))

      assert [step] = document["preparation"]["steps"]
      assert step["name"] == "Pull the images"
      refute Map.has_key?(step, "exit_code")
    end

    test "keeps a build's step as stored when the run ended with a code of its build",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()

      for reason <- ~w(prebuild_failed build_platform_failed) do
        run = ended_at_step!(scope, "build_join", {"succeeded", 0}, reason)
        document = valid!(schema, Diagnostics.document(run, :instance))

        assert [
                 %{
                   "number" => 1,
                   "kind" => "build_join",
                   "state" => "succeeded",
                   "exit_code" => 0
                 }
               ] = document["preparation"]["steps"]

        refute Map.has_key?(document["preparation"], "stopped")

        # The run page marks it failed.
        assert [%{state: "failed", exit_code: nil}] =
                 Apiary.Runs.Preparation.read(scope, run).steps
      end
    end

    test "names the instance admin for a build that failed on Qory's side, at the build's step or the fetch",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()

      for {kind, reason, fixer} <- [
            {"build_join", "build_platform_failed", "instance_admin"},
            {"fetch", "build_platform_failed", "instance_admin"},
            {"build_join", "environment_image_missing", "instance_admin"},
            {"build_join", "build_commands_failed", "workspace_admin"},
            {"fetch", "target_fetch_failed", "workspace_admin"}
          ] do
        run = ended_at_step!(scope, kind, {"failed", 1}, reason)
        document = valid!(schema, Diagnostics.document(run, :instance))

        assert %{"cause" => "step_failed", "step" => 1, "fixer" => ^fixer} =
                 document["preparation"]["stopped"]
      end
    end

    test "lists every step in number order, a push step too, and a failed push is no stop",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, %{public_id: Run.new_public_id()})

      step = fn sequence, number, name, kind, state ->
        [
          {sequence, "run.step_started", %{"step" => number, "name" => name, "kind" => kind}},
          {sequence + 1, "run.step_exited",
           %{"step" => number, "state" => state, "exit_code" => 0, "duration_ms" => 100}}
        ]
      end

      events_fixture(
        run,
        [{1, "run.started", started_data()}] ++
          step.(2, 1, "fetch acme/web-shop", "fetch", "succeeded") ++
          step.(4, 2, "push acme/web-shop", "push", "failed") ++
          step.(6, 3, "join session 2", "join", "succeeded")
      )

      {:ok, run} = Apiary.Runs.Projector.project(run)
      document = valid!(schema, Diagnostics.document(run, :instance))

      assert [
               %{"number" => 1, "kind" => "fetch"},
               %{"number" => 2, "kind" => "push", "state" => "failed"},
               %{"number" => 3, "kind" => "join"}
             ] = document["preparation"]["steps"]

      refute Map.has_key?(document["preparation"], "stopped")
    end

    test "has the time of the first session's start, also when that session's wall failed",
         %{schema: schema} do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, %{public_id: Run.new_public_id()})

      events_fixture(run, [
        {1, "run.started", started_data()},
        {2, "run.step_started", %{"step" => 1, "name" => "join session 1", "kind" => "join"}},
        {3, "run.step_exited",
         %{"step" => 1, "state" => "succeeded", "exit_code" => -1, "duration_ms" => 300}},
        {4, "session.started", session_started_data(), time: at(4.7)},
        {5, "run.step_started", %{"step" => 2, "name" => "start the wall", "kind" => "wall"}},
        {6, "run.step_exited",
         %{"step" => 2, "state" => "failed", "exit_code" => 125, "duration_ms" => 2700}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)
      document = valid!(schema, Diagnostics.document(run, :instance))

      assert document["preparation"]["session_started_at"] ==
               at(4) |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      assert %{"cause" => "step_failed", "step" => 2} = document["preparation"]["stopped"]
    end

    test "has a step's whole output, longer than 65,536 characters, as the page shows its lines",
         %{schema: schema} do
      run = steps_run!([1])
      lines = for n <- 1..5_000, do: "line #{n} of the step"

      # 50 chunks of 100 lines, each line with colour codes that the text leaves out.
      for {part, sequence} <- lines |> Enum.chunk_every(100) |> Enum.with_index(10) do
        chunk!(run, sequence, Enum.map_join(part, &"\e[32m#{&1}\e[0m\n"), 1)
      end

      document = valid!(schema, Diagnostics.document(run, :instance))
      [%{"output" => %{"text" => text, "truncated" => false}}] = document["preparation"]["steps"]

      assert String.length(text) > 65_536
      assert text == Enum.join(lines, "\n")
    end

    test "over its bound, cuts the log first, then the first step's start, and marks that step cut",
         %{schema: schema} do
      run = steps_run!([1, 2])
      first = Enum.map_join(1..4_000, "\n", &"first #{&1}")
      second = Enum.map_join(1..4_000, "\n", &"second #{&1}")
      chunk!(run, 10, String.duplicate("a", 100_000))
      chunk!(run, 11, first <> "\n", 1)
      chunk!(run, 12, second <> "\n", 2)

      # Cutting the log is enough: both steps are whole.
      document = Diagnostics.document(run, :instance, max_bytes: 150_000)
      assert byte_size(Jason.encode!(document)) <= 150_000
      document = valid!(schema, document)
      assert %{"text" => "a" <> _, "truncated" => true} = document["log"]

      assert [
               %{"output" => %{"text" => ^first, "truncated" => false}},
               %{"output" => %{"text" => ^second, "truncated" => false}}
             ] = document["preparation"]["steps"]

      # The log goes whole, then the first step's start; the second step stays whole.
      document = Diagnostics.document(run, :instance, max_bytes: 60_000)
      assert byte_size(Jason.encode!(document)) <= 60_000
      document = valid!(schema, document)
      assert document["log"] == %{"text" => "", "truncated" => true}

      assert [
               %{"output" => %{"text" => kept, "truncated" => true}},
               %{"output" => %{"text" => ^second, "truncated" => false}}
             ] = document["preparation"]["steps"]

      assert kept != "" and String.ends_with?(first, kept) and byte_size(kept) < byte_size(first)
    end
  end

  # A run that ended failed with `reason` after one step of `kind`, which exited with
  # `state` and `code`.
  defp ended_at_step!(scope, kind, {state, code}, reason) do
    run = run_fixture(scope, %{public_id: Run.new_public_id()})

    events_fixture(run, [
      {1, "run.started", started_data()},
      {2, "run.step_started", %{"step" => 1, "name" => "step", "kind" => kind}},
      {3, "run.step_exited",
       %{"step" => 1, "state" => state, "exit_code" => code, "duration_ms" => 100}},
      {4, "run.exited", %{"state" => "failed", "reason" => reason, "exit_code" => 1}}
    ])

    {:ok, run} = Apiary.Runs.Projector.project(run)
    run
  end

  # A run with a succeeded step of each number in `numbers`, and no output.
  defp steps_run!(numbers) do
    %{scope: scope} = sign_up_fixture()
    run = run_fixture(scope, %{public_id: Run.new_public_id()})

    steps =
      Enum.flat_map(numbers, fn number ->
        [
          {2 * number, "run.step_started",
           %{"step" => number, "name" => "step #{number}", "kind" => "setup"}},
          {2 * number + 1, "run.step_exited",
           %{"step" => number, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 100}}
        ]
      end)

    events_fixture(run, [{1, "run.started", started_data()} | steps])
    {:ok, run} = Apiary.Runs.Projector.project(run)
    run
  end

  describe "a run's model keys" do
    @describetag needs: [:factory, :secrets]

    # The value of the key of `provider!/3`: at least 12 characters, so the key has a
    # hint, its last 4 characters.
    @key_value "sk-ant-diagnostics-0123456789-q7Zw"
    @hint "q7Zw"

    setup do
      %{scope: scope} = sign_up_fixture()
      %{scope: scope, run: run_fixture(scope, %{public_id: Run.new_public_id()})}
    end

    # An Anthropic provider of the scope's organisation named `name`, with one key, and
    # the key's row; with `label`, the key has that label.
    defp provider!(scope, name, label \\ nil) do
      {:ok, provider} =
        Connections.create_provider(scope, %{
          provider: "anthropic",
          name: name,
          keys: [%{value_id: "main", value: @key_value}]
        })

      value = key_value!(provider, "main")
      value = if label, do: label!(value, label), else: value
      {provider, value}
    end

    defp label!(%Value{} = value, label),
      do: value |> Value.label_changeset(%{label: label}) |> Repo.update!()

    defp model_keys(schema, run, reader),
      do: valid!(schema, Diagnostics.document(run, reader))["run"]["model_keys"]

    test "is an empty list for a run given no key", %{schema: schema, scope: scope, run: run} do
      assert model_keys(schema, run, scope) == []
      assert model_keys(schema, run, :instance) == []
    end

    test "lists the keys in their order, with the default, and a name only for a key with a label",
         %{schema: schema, scope: scope, run: run} do
      {first, first_key} = provider!(scope, "Northwind keys")
      {second, second_key} = provider!(scope, "Checkout keys", "Team key")

      # Stored out of order: the document has them by `position`.
      run_keys!(run, [
        %{
          provider: second,
          secret_value_id: second_key.id,
          position: 2,
          name: "mp-second",
          default_credential: true
        },
        %{
          provider: first,
          secret_value_id: first_key.id,
          position: 1,
          name: "mp-first",
          default_credential: false
        }
      ])

      expected = [
        %{"credential" => "mp-first", "default" => false, "provider" => "Northwind keys"},
        %{
          "credential" => "mp-second",
          "default" => true,
          "provider" => "Checkout keys",
          "name" => "Team key"
        }
      ]

      assert model_keys(schema, run, scope) == expected
      assert model_keys(schema, run, :instance) == expected
      assert Jason.decode!(Diagnostics.encode(run, scope))["run"]["model_keys"] == expected
    end

    test "has no name for a blank label", %{schema: schema, scope: scope, run: run} do
      {provider, key} = provider!(scope, "Northwind keys")
      Repo.update_all(from(v in Value, where: v.id == ^key.id), set: [label: " \u200D "])
      run_keys!(run, [%{provider: provider, secret_value_id: key.id}])

      assert [%{"provider" => "Northwind keys"} = item] = model_keys(schema, run, :instance)
      refute Map.has_key?(item, "name")
    end

    test "keeps the provider and has no name once the key is deleted, and has neither once the provider is deleted, for either reader",
         %{schema: schema, scope: scope, run: run} do
      {kept, deleted_key} = provider!(scope, "Northwind keys", "Team key")
      {deleted, key} = provider!(scope, "Checkout keys", "Night runs")

      run_keys!(run, [
        %{provider: kept, secret_value_id: deleted_key.id, name: "mp-key-deleted"},
        %{provider: deleted, secret_value_id: key.id, name: "mp-provider-deleted"}
      ])

      {1, _} = Repo.delete_all(from v in Value, where: v.id == ^deleted_key.id)
      {1, _} = Repo.delete_all(from c in Connections.Connection, where: c.id == ^deleted.id)

      expected = [
        %{"credential" => "mp-key-deleted", "default" => true, "provider" => "Northwind keys"},
        %{"credential" => "mp-provider-deleted", "default" => false}
      ]

      # The deleted provider's key is still stored, with its label: it is read only as a
      # value of its provider's secret, so neither reader gets the label.
      assert Repo.get!(Value, key.id).label == "Night runs"
      assert model_keys(schema, run, scope) == expected
      assert model_keys(schema, run, :instance) == expected
    end

    # A provider of another organisation than the run's, left from when an operator
    # managed whole organisations.
    test "of another organisation's provider: a person, an instance admin too, reads the credential and the default alone, a diagnostics key all",
         %{schema: schema, scope: scope, run: run} do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: admin} = sign_up_fixture()
      assert Apiary.Access.instance_admin?(admin)
      admin_run = run_fixture(admin, %{public_id: Run.new_public_id()})

      {mine, my_key} = provider!(scope, "Northwind keys", "Team key")
      {theirs, their_key} = provider!(admin, "Other keys", "Operator key")

      for run <- [run, admin_run] do
        run_keys!(run, [
          %{provider: theirs, secret_value_id: their_key.id, name: "mp-theirs"},
          %{provider: mine, secret_value_id: my_key.id, name: "mp-mine"}
        ])
      end

      theirs_named = %{
        "credential" => "mp-theirs",
        "default" => true,
        "provider" => "Other keys",
        "name" => "Operator key"
      }

      mine_named = %{
        "credential" => "mp-mine",
        "default" => false,
        "provider" => "Northwind keys",
        "name" => "Team key"
      }

      assert model_keys(schema, run, scope) == [
               %{"credential" => "mp-theirs", "default" => true},
               mine_named
             ]

      # The instance admin's run is of the admin's organisation, so the provider of the
      # first organisation is the other organisation's one.
      assert model_keys(schema, admin_run, admin) == [
               theirs_named,
               %{"credential" => "mp-mine", "default" => false}
             ]

      assert model_keys(schema, run, :instance) == [theirs_named, mine_named]

      # The scope of a request signed with a diagnostics key
      # (`Apiary.AccessKeys.diagnostics_scope/1`), as the route makes it.
      key_scope = Scope.for_access_key(%AccessKey{node: %Node{kind: :diagnostics}})

      assert Jason.decode!(Diagnostics.encode(run, key_scope))["run"]["model_keys"] ==
               [theirs_named, mine_named]

      json = Diagnostics.encode(run, scope)
      refute json =~ "Other keys"
      refute json =~ "Operator key"
    end

    test "has no part of a key's value, no hint, no email and no account id, with or without a label",
         %{schema: schema, scope: scope, run: run} do
      {provider, key} = provider!(scope, "Northwind keys")
      assert Repo.get!(Value, key.id).hint == @hint

      tokens = login_tokens(tag: "x4Qd")

      {:ok, sign_in} =
        Connections.create_provider(scope, %{
          provider: "openai-subscription",
          name: "Sign-in keys",
          keys: [%{value: device_login(tokens: tokens)}]
        })

      sign_in_key = key_value!(sign_in, "key-1")
      login = Repo.get_by!(Apiary.ModelKeys.Login, secret_value_id: sign_in_key.id)
      assert login.email == "dana@example.com" and login.account_id == tokens.account_id

      # Each key has the credential name `run_keys!/2` gives it: the provider's public id
      # and the key's place, as a claim names a credential (`Apiary.Runs.ModelKey`).
      run_keys!(run, [
        %{provider: provider, secret_value_id: key.id},
        %{provider: sign_in, secret_value_id: sign_in_key.id}
      ])

      expected = [
        %{
          "credential" => "#{provider.public_id}-1",
          "default" => true,
          "provider" => "Northwind keys"
        },
        %{
          "credential" => "#{sign_in.public_id}-2",
          "default" => false,
          "provider" => "Sign-in keys"
        }
      ]

      leaks = [
        @key_value,
        @hint,
        "dana@example.com",
        tokens.account_id,
        "x4Qd",
        tokens.access_token,
        tokens.refresh_token,
        key.id,
        sign_in_key.id,
        provider.id,
        sign_in.id
      ]

      check = fn expected ->
        for reader <- [scope, :instance] do
          document = Diagnostics.document(run, reader)
          assert valid!(schema, document)["run"]["model_keys"] == expected
          json = Jason.encode!(document)
          for leak <- leaks, do: refute(json =~ leak, leak)
        end
      end

      check.(expected)

      label!(key, "Team key")
      label!(sign_in_key, "Night runs")

      check.([
        Map.put(Enum.at(expected, 0), "name", "Team key"),
        Map.put(Enum.at(expected, 1), "name", "Night runs")
      ])
    end
  end

  describe "a queued run" do
    @describetag needs: :factory

    test "has its row's target's change kinds, and its outputs: oldest first, withdrawn left out, each with its delivery",
         %{schema: schema} do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      run = Repo.one!(from r in Run, where: r.dispatch_run_id == ^queued.id)

      target =
        target_fixture(%{organisation_id: run.organisation_id, workspace_id: run.workspace_id})

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^target.adapter_id),
          set: [change_kinds: ["pull-request"]]
        )

      {1, _rows} =
        Repo.update_all(from(d in Dispatches.DispatchRun, where: d.id == ^queued.id),
          set: [target_id: target.id]
        )

      pull_request = DeliveryFixtures.artifact_fixture(work_item, "pull-request", "main")
      reply = DeliveryFixtures.artifact_fixture(work_item, "reply", "main")

      version = fn artifact, number, minute, attrs ->
        DeliveryFixtures.version_fixture(
          artifact,
          number,
          [
            writer: :run,
            run_id: queued.id,
            inserted_at: DateTime.add(~U[2026-11-20 09:00:00.000000Z], minute, :minute)
          ] ++ attrs
        )
      end

      # Stored out of order: the document lists them by when they were stored.
      failed =
        version.(pull_request, 3, 4,
          delivery: :failed,
          delivery_failure: :refused,
          delivery_detail: "The branch is protected."
        )

      unsent = version.(reply, 1, 0, [])
      sent = version.(pull_request, 1, 1, delivery: :sent)
      delivered = version.(pull_request, 2, 2, delivery: :delivered, delivery_reply: %{})
      _withdrawn = version.(reply, 2, 3, withdrawn: true)
      removed = version.(reply, 3, 5, delivery: :failed, delivery_failure: :target_removed)
      # A version the run did not store: a person's, on the same artifact.
      _by_person = DeliveryFixtures.version_fixture(reply, 4)

      document = valid!(schema, Diagnostics.document(run, :instance))

      assert document["run"]["target"]["change_kinds"] == ["pull-request"]

      assert document["outputs"] == [
               %{"id" => unsent.public_id, "type" => "reply"},
               %{"id" => sent.public_id, "type" => "pull-request", "delivery" => "sent"},
               %{
                 "id" => delivered.public_id,
                 "type" => "pull-request",
                 "delivery" => "delivered"
               },
               %{
                 "id" => failed.public_id,
                 "type" => "pull-request",
                 "delivery" => "failed",
                 "reason" => "refused",
                 "detail" => "The branch is protected."
               },
               %{
                 "id" => removed.public_id,
                 "type" => "reply",
                 "delivery" => "failed",
                 "reason" => "target_removed"
               }
             ]
    end

    test "is valid, pending, with its queue row waiting and no dispatch", %{schema: schema} do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      run = Repo.one!(from r in Run, where: r.dispatch_run_id == ^queued.id)

      document = valid!(schema, Diagnostics.document(run, :instance))

      assert %{"state" => "pending", "id" => id, "step" => "workflow"} = document["run"]
      assert id == run.public_id
      assert document["run"]["work_item"] == work_item.public_id
      assert document["queue"] == %{"state" => "waiting"}
      assert document["dispatches"] == []
    end

    test "that a member took has the member's session, and nothing of a machine's run", %{
      schema: schema
    } do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      workspace_gateway!(scope)
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)

      # A machine claimed the row before, and gave it back.
      %{dispatch_run: queued, run: claimed} = handed_over_fixture(scope, key)
      Repo.delete!(claimed)
      Repo.update!(Ecto.Changeset.change(queued, state: :waiting))

      {:ok, [_record]} =
        Repo.transact(fn ->
          {:ok, Dispatches.Queued.requeue!([queued.id], Dispatches.now())}
        end)

      work_item = Repo.get!(Apiary.WorkItems.WorkItem, queued.work_item_id)

      %{run: run} =
        Apiary.MemberRunsFixtures.member_run_fixture(scope, work_item: work_item, queued: queued)

      document = valid!(schema, Diagnostics.document(run, :instance))

      assert document["run"]["member_session"] == %{
               "since" => run.member_since |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
               "runtime" => "claude"
             }

      assert document["dispatches"] == []
      assert document["preparation"] == %{"steps" => []}
      refute Jason.encode!(document) =~ scope.user.email
      assert %{machine: nil, stopped: nil} = Apiary.Runs.Preparation.read(scope, run)

      for member <- ~w(gateway machine model_keys variables qory_version forager_version),
          do: refute(is_map_key(document["run"], member))

      for member <- ~w(log machine_logs events events_omitted),
          do: refute(is_map_key(document, member))
    end

    @tag needs: [:factory, :secrets]
    test "has the names its row waits for only while the row waits", %{schema: schema} do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      run = Repo.one!(from r in Run, where: r.dispatch_run_id == ^queued.id)

      target =
        target_fixture(%{organisation_id: run.organisation_id, workspace_id: run.workspace_id})

      queue_of = fn set ->
        {1, _rows} =
          Repo.update_all(from(d in Dispatches.DispatchRun, where: d.id == ^queued.id), set: set)

        valid!(schema, Diagnostics.document(run, :instance))["queue"]
      end

      # The queued row has a target from the start: without one, it waits for nothing.
      assert queue_of.(waits_for_variables: ["SITE_URL", "API_URL", "SITE_URL"], target_id: nil) ==
               %{"state" => "waiting"}

      assert queue_of.(target_id: target.id) ==
               %{"state" => "waiting", "waits_for_variables" => ["API_URL", "SITE_URL"]}

      assert queue_of.(state: :ended, end_cause: :closed) ==
               %{"state" => "ended", "end_cause" => "closed"}
    end
  end

  describe "a run that continues a paused run" do
    @describetag needs: [:factory, :secrets]

    @paused %{"state" => "paused", "reason" => "model_key_limit", "exit_code" => 143}

    test "names the paused run in continues, which the paused run has not",
         %{schema: schema} do
      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)
      keys = [%{value_id: "main", value: "sk-ant-fixture-main-0123456789"}]
      {:ok, provider} = Connections.create_provider(scope, %{provider: "anthropic", keys: keys})
      runtime = hd(Apiary.Kinds.Runtimes.list()).name

      %{dispatch_run: paused_row, run: paused} =
        handed_over_fixture(scope, key, %{
          provider_connection_id: provider.id,
          run_settings: %{"runtime" => runtime}
        })

      event_fixture(paused, 1, "session.started", session_started_data(%{"runtime" => runtime}))
      event_fixture(paused, 9, "run.exited", @paused)
      assert {:ok, %Run{state: "paused"}} = Apiary.Runs.Projector.project(paused)

      next =
        Repo.one!(
          from d in Dispatches.DispatchRun,
            where: d.continues_id == ^paused_row.id,
            join: r in Run,
            on: r.dispatch_run_id == d.id,
            select: r
        )

      document = valid!(schema, Diagnostics.document(next, :instance))
      assert document["queue"] == %{"state" => "waiting", "continues" => paused.public_id}

      queue = valid!(schema, Diagnostics.document(paused, :instance))["queue"]
      assert queue["state"] == "ended"
      refute Map.has_key?(queue, "continues") or Map.has_key?(queue, "waits_for_variables")
    end
  end

  describe "a run that continues a run whose agent asked for variables" do
    @describetag needs: [:factory, :secrets, :workflow_model]

    test "lists the names still missing, each set one leaving the list", %{schema: schema} do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)
      %{dispatch_run: asked_row, run: asked} = handed_over_fixture(scope, key)

      target =
        target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "forge.example.com",
          path: "example/site",
          first_seen_at: DateTime.utc_now()
        })

      {1, _rows} =
        Repo.update_all(from(d in Dispatches.DispatchRun, where: d.id == ^asked_row.id),
          set: [target_id: target.id]
        )

      work_item =
        Apiary.Stages.at_row(Repo.get!(Apiary.WorkItems.WorkItem, asked_row.work_item_id))

      point = %{
        "text" => "The build needs the site's address.",
        "action" => "run_again",
        "variables" => ["SITE_URL", "API_URL"]
      }

      {:ok, _version} =
        Apiary.Stages.Artifacts.push_json(
          {:run, asked_row},
          work_item,
          "verdict",
          %{"verdict" => "escalate", "points" => [point]},
          stage_id: asked_row.stage_id
        )

      event_fixture(asked, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
      assert {:ok, %Run{state: "failed"}} = Apiary.Runs.Projector.project(asked)

      next =
        Repo.one!(
          from d in Dispatches.DispatchRun,
            where: d.continues_id == ^asked_row.id,
            join: r in Run,
            on: r.dispatch_run_id == d.id,
            select: r
        )

      document_of = fn -> valid!(schema, Diagnostics.document(next, :instance)) end

      assert document_of.()["queue"] == %{
               "state" => "waiting",
               "waits_for_variables" => ["API_URL", "SITE_URL"],
               "continues" => asked.public_id
             }

      # The waiting run has no target of its own yet: run.target is its row's.
      assert document_of.()["run"]["target"] == %{
               "collection" => target.collection_external_ref,
               "scope" =>
                 "#{scope.organisation.slug}/#{scope.workspace.slug}/#{target.public_id}",
               "change_kinds" => []
             }

      set! = fn name ->
        {:ok, _variable} =
          Apiary.Variables.create_variable(scope, :workspace, %{name: name, value: "x"})
      end

      set!.("API_URL")

      assert document_of.()["queue"] == %{
               "state" => "waiting",
               "waits_for_variables" => ["SITE_URL"],
               "continues" => asked.public_id
             }

      set!.("AGENT_SITE_URL")
      assert document_of.()["queue"] == %{"state" => "waiting", "continues" => asked.public_id}
    end
  end

  describe "a run of a workspace's queue" do
    @describetag needs: :factory
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      before = Application.fetch_env(:apiary, :machine_logs_dir)
      Application.put_env(:apiary, :machine_logs_dir, Path.join(tmp_dir, "machine-logs"))

      on_exit(fn ->
        case before do
          {:ok, value} -> Application.put_env(:apiary, :machine_logs_dir, value)
          :error -> Application.delete_env(:apiary, :machine_logs_dir)
        end
      end)

      Apiary.EditionKit.hide_instance_organisation()
      %{scope: scope} = sign_up_fixture()
      place = handover_place_fixture(scope)
      handed = handed_over_fixture(scope, place.key)
      Map.merge(handed, %{scope: scope, key: place.key, seed: place.seed, pool: place.pool})
    end

    test "lists the secrets the run and its machine log printed, the machine log's for the instance alone",
         %{schema: schema, scope: scope, run: run, dispatch: dispatch} = ctx do
      secret = "qak_" <> Base.url_encode64(ctx.seed, padding: false)

      events_fixture(run, [
        {1, "run.step_started", %{"step" => 1, "name" => "fetch acme/shop", "kind" => "fetch"}},
        {2, "run.log", step_log_data(1, "key #{secret}\n")},
        {3, "run.started", %{"note" => @github}}
      ])

      {:ok, run} = Apiary.Runs.Projector.project(run)

      :ok =
        Dispatches.upload_machine_log(ctx.key, dispatch.public_id, %{
          log: "booted with #{secret}\n",
          truncated: false
        })

      document = valid!(schema, Diagnostics.document(run, :instance))
      key_id = ctx.key.key_id
      dispatch_id = dispatch.public_id

      assert [
               %{
                 "kind" => "access_key",
                 "place" => "step",
                 "step" => 1,
                 "id" => ^key_id,
                 "value" => ^secret,
                 "message" =>
                   "This secret is compromised: it was printed into the run's log. Replace it."
               },
               %{"kind" => "github_token", "place" => "event", "sequence" => 3} = event,
               %{
                 "kind" => "access_key",
                 "place" => "machine_log",
                 "dispatch" => ^dispatch_id,
                 "id" => ^key_id,
                 "value" => ^secret,
                 "message" =>
                   "This secret is compromised: it was printed into the machine log. Replace it."
               } = machine_log
             ] = document["leaked_secrets"]

      refute Map.has_key?(event, "id")
      assert event["value"] == @github
      assert document["leaked_secrets_omitted"] == 0
      refute Map.has_key?(machine_log, "step") or Map.has_key?(machine_log, "sequence")

      # Every text is the stored text, the secret in it.
      assert [%{"output" => %{"text" => "key " <> ^secret}} | _] =
               document["preparation"]["steps"]

      assert [%{"text" => "booted with " <> _}] = document["machine_logs"]

      # A member reads no machine log, and the secret in it is neither listed nor counted.
      %{scope: member} = join_fixture(scope, user_fixture())
      document = valid!(schema, Jason.decode!(Diagnostics.encode(run, member)))
      refute Map.has_key?(document, "machine_logs")
      assert ["step", "event"] = Enum.map(document["leaked_secrets"], & &1["place"])
      assert document["leaked_secrets_omitted"] == 0
    end

    test "keeps a machine log's secrets for an instance admin once the retention deleted it, without their value",
         %{schema: schema, scope: scope, run: run, dispatch: dispatch} = ctx do
      :ok =
        Dispatches.upload_machine_log(ctx.key, dispatch.public_id, %{
          log: "token #{@github}\n",
          truncated: false
        })

      {1, _} =
        Repo.delete_all(
          from l in Apiary.Dispatches.MachineLog, where: l.dispatch_id == ^dispatch.id
        )

      assert Apiary.Access.instance_admin?(scope)
      document = valid!(schema, Jason.decode!(Diagnostics.encode(run, scope)))
      assert document["machine_logs"] == []
      dispatch_id = dispatch.public_id

      assert [%{"place" => "machine_log", "dispatch" => ^dispatch_id} = leaked] =
               document["leaked_secrets"]

      refute Map.has_key?(leaked, "value")
    end

    test "lists a secret in the release reason of a run whose start failed",
         %{schema: schema, scope: scope} = ctx do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

      {:ok, %{dispatch: dispatch}} =
        Apiary.DispatchedRunsFixtures.walked_claim(ctx.key, Dispatches.now())

      assert :ok =
               Dispatches.release(ctx.key, dispatch.public_id, %{
                 reason: "Quota token #{@github} refused"
               })

      run = Repo.one!(from r in Run, where: r.dispatch_id == ^dispatch.id)
      document = valid!(schema, Diagnostics.document(run, :instance))
      dispatch_id = dispatch.public_id

      assert [
               %{
                 "kind" => "github_token",
                 "place" => "release_reason",
                 "dispatch" => ^dispatch_id,
                 "value" => @github,
                 "message" => message
               } = leaked
             ] = document["leaked_secrets"]

      refute Map.has_key?(leaked, "id")
      assert message =~ "This secret is compromised"
    end

    test "has its dispatch, its queue row, its variables by name and its machine log",
         %{schema: schema, scope: scope, run: run, dispatch: dispatch} = ctx do
      run =
        run
        |> Ecto.Changeset.change(
          registration_variables: %{"API_TOKEN" => "variable-value-7f3a", "LEVEL" => "1"}
        )
        |> Repo.update!()

      :ok =
        Dispatches.upload_machine_log(ctx.key, dispatch.public_id, %{
          log: "booted with #{@code}\n",
          truncated: false
        })

      json = Diagnostics.encode(run, scope)
      document = valid!(schema, Jason.decode!(json))

      assert document["run"]["variables"] == ["API_TOKEN", "LEVEL"]
      assert document["run"]["step"] == ctx.dispatch_run.step
      assert document["run"]["work_item"] =~ ~r/\Awi_/
      assert document["run"]["gateway"] =~ ~r/\Ang_/
      assert document["queue"] == %{"state" => "handed_over"}

      assert [
               %{
                 "id" => id,
                 "pool" => pool,
                 "claimed_at" => _,
                 "lease_until" => _,
                 "dispatched_at" => _,
                 "handed_over_at" => _
               }
             ] = document["dispatches"]

      assert id == dispatch.public_id and pool == ctx.pool.public_id

      assert [%{"dispatch" => ^id, "truncated" => false, "text" => "booted with #{@code}\n"}] =
               document["machine_logs"]

      refute json =~ "variable-value-7f3a"

      run_fields = Map.keys(document["run"])

      for redacted <- ~w(run_key run_key_payload run_code_sha256 registry_credential_sha256) do
        refute redacted in run_fields
      end

      assert document["run"]["model_keys"] == []
    end

    test "has the machine type: the claim's type, else the queued run's, with its name",
         %{schema: schema, scope: scope, run: run, dispatch: dispatch} = ctx do
      machine = fn ->
        valid!(schema, Jason.decode!(Diagnostics.encode(run, scope)))["run"]["machine"]
      end

      # The type Browser tests (`browser`) is seeded.
      set = fn schema_module, id, value ->
        {1, _rows} =
          Repo.update_all(from(r in schema_module, where: r.id == ^id),
            set: [machine_type: value]
          )
      end

      set.(Apiary.Dispatches.Dispatch, dispatch.id, "browser")
      set.(Apiary.Dispatches.DispatchRun, ctx.dispatch_run.id, "standard")
      assert machine.() == %{"type" => "browser", "name" => "Browser tests"}

      # A dispatch of an answer with no offers has no type; the queued run has one.
      set.(Apiary.Dispatches.Dispatch, dispatch.id, nil)
      assert machine.() == %{"type" => "standard", "name" => "Standard"}

      # A type that no machine type has today: the type alone.
      set.(Apiary.Dispatches.DispatchRun, ctx.dispatch_run.id, "gone")
      assert machine.() == %{"type" => "gone"}

      # A run queued before machine types: no record of the type.
      set.(Apiary.Dispatches.DispatchRun, ctx.dispatch_run.id, "default")
      assert machine.() == nil
    end

    test "has no machine log for a member, who is no instance admin",
         %{schema: schema, scope: scope, run: run} do
      %{scope: member} = join_fixture(scope, user_fixture())
      refute Apiary.Access.instance_admin?(member)

      document = valid!(schema, Jason.decode!(Diagnostics.encode(run, member)))
      refute Map.has_key?(document, "machine_logs")
      assert Map.has_key?(document, "log")
    end

    test "has the run's workflow up to 55 characters, and leaves out a longer one",
         %{schema: schema, scope: scope, run: run} = ctx do
      longest = "a" <> String.duplicate("b", 54)

      for {workflow, shown} <- [{longest, longest}, {longest <> "c", nil}] do
        {1, _} =
          Repo.update_all(
            from(h in RunHarness, where: h.dispatch_run_id == ^ctx.dispatch_run.id),
            set: [state: :resolved, workflow: workflow]
          )

        document = valid!(schema, Jason.decode!(Diagnostics.encode(run, scope)))
        assert document["run"]["workflow"] == shown
      end
    end

    test "a run whose start failed has the dispatch it keeps, with the release reason",
         %{schema: schema, run: run, dispatch: dispatch} do
      {1, _} =
        Repo.update_all(from(d in Apiary.Dispatches.Dispatch, where: d.id == ^dispatch.id),
          set: [release_reason: "Quota key #{@secret} refused"]
        )

      run =
        run
        |> Ecto.Changeset.change(
          dispatch_run_id: nil,
          dispatch_id: dispatch.id,
          state: "failed",
          reason: "machine_not_made",
          start_failure: "machine_not_made",
          start_failed_at: now()
        )
        |> Repo.update!()

      document = valid!(schema, Diagnostics.document(run, :instance))

      assert [%{"id" => id, "release_reason" => "Quota key #{@secret} refused"}] =
               document["dispatches"]

      assert id == dispatch.public_id
      refute Map.has_key?(document, "queue")

      # Why the preparation stopped, as the run page's Run list shows it.
      assert %{"cause" => "machine_not_made", "text" => text} =
               document["preparation"]["stopped"]

      assert text =~ "No machine was made: Quota key #{@secret} refused."
      refute Map.has_key?(document["preparation"]["stopped"], "step")
    end

    test "has no dispatch claimed after the run was registered",
         %{schema: schema, run: run, dispatch: dispatch} do
      earlier = DateTime.add(dispatch.claimed_at, -60, :second)

      {1, _} =
        Repo.update_all(from(r in Run, where: r.id == ^run.id),
          set: [inserted_at: earlier, registered_at: earlier]
        )

      run = Repo.get!(Run, run.id)

      document = valid!(schema, Diagnostics.document(run, :instance))
      assert document["dispatches"] == []
    end
  end

  defp now, do: DateTime.utc_now()
end

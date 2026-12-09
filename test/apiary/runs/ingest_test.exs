defmodule Apiary.Runs.IngestTest do
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Runs.{Batch, Delivery, Event, Ingest, Run}

  # What the gateway's request says beside its body: the revision of the contract.
  @meta %{contract_version: 1}

  setup do
    %{scope: scope} = sign_up_fixture()
    %{access_key: key} = access_key_fixture(scope)
    %{scope: scope, key: key}
  end

  defp batch!(events) do
    {:ok, batch} = events |> Jason.encode!() |> Batch.parse()
    batch
  end

  # A heartbeat of the run, before its start.
  defp beat(subject), do: wire_event(subject, 3, "run.heartbeat", %{"elapsed_seconds" => 30})

  test "counts what was new, what was held and what collided", %{key: key} do
    {subject, [started]} = first_events()
    beat = beat(subject)

    assert {:ok, %{status: 202, inserted: 1, duplicates: 0, conflicts: 0, repeated: false}} =
             Ingest.ingest(key, batch!([beat]), @meta)

    usurper = wire_event(subject, 3, "run.exited", %{"state" => "failed"})

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:ok, %{status: 202, inserted: 1, duplicates: 1, conflicts: 1, run: run}} =
               Ingest.ingest(key, batch!([beat, usurper, started]), @meta)

      assert run.event_count == 2
    end)
  end

  test "the run its first batch opens takes the workspace's next number", %{key: key} do
    {subject, _started} = first_events()
    {other, _started} = first_events()

    assert {:ok, %{run: %{number: 1}}} = Ingest.ingest(key, batch!([beat(subject)]), @meta)
    assert {:ok, %{run: %{number: 1}}} = Ingest.ingest(key, batch!([beat(subject)]), @meta)
    assert {:ok, %{run: %{number: 2}}} = Ingest.ingest(key, batch!([beat(other)]), @meta)
  end

  test "an event twice in one batch is stored once", %{key: key} do
    {_subject, [started]} = first_events()

    assert {:ok, %{inserted: 1, duplicates: 1, conflicts: 0}} =
             Ingest.ingest(key, batch!([started, started]), @meta)
  end

  test "a repeated delivery id is answered again and touches nothing", %{key: key} do
    {subject, [started]} = first_events()
    meta = %{contract_version: 1, delivery_id: Ecto.UUID.generate()}

    assert {:ok, %{status: 202, inserted: 1, repeated: false}} =
             Ingest.ingest(key, batch!([beat(subject)]), meta)

    # Even with another body: the delivery was answered, and that answer stands.
    assert {:ok, %{status: 202, inserted: 0, repeated: true}} =
             Ingest.ingest(key, batch!([started]), meta)

    assert Repo.aggregate(Event, :count) == 1
    assert [%Delivery{event_count: 1, inserted_count: 1}] = Repo.all(Delivery)
  end

  # The other key is of the same node: a run takes batches from its own node's keys alone.
  test "the same delivery id under another key is another delivery", %{scope: scope, key: key} do
    %{access_key: other} = access_key_fixture(scope, node: key.node)
    {subject, [started]} = first_events()
    meta = %{contract_version: 1, delivery_id: Ecto.UUID.generate()}

    assert {:ok, %{inserted: 1}} = Ingest.ingest(key, batch!([beat(subject)]), meta)
    assert {:ok, %{inserted: 1, repeated: false}} = Ingest.ingest(other, batch!([started]), meta)
  end

  test "the run keeps the key that first delivered it", %{scope: scope, key: key} do
    # A second key of the same node, as a key replaced while the run is live is.
    %{access_key: other} = access_key_fixture(scope, node: key.node)
    {subject, [started]} = first_events()

    assert {:ok, %{run: %Run{id: id}}} = Ingest.ingest(key, batch!([beat(subject)]), @meta)
    assert {:ok, %{run: %Run{id: ^id} = run}} = Ingest.ingest(other, batch!([started]), @meta)
    assert run.access_key_id == key.id
  end

  test "what the database refuses is {:error, :unavailable}, logged by its module only",
       %{key: key} do
    {_subject, events} = first_events()
    batch = batch!(events)
    # Past the parser on purpose: a NUL, which no text column holds.
    [event] = batch.events
    poisoned = %{batch | events: [%{event | type: "dev.qory.secret-looking\0payload"}]}

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert Ingest.ingest(key, poisoned, @meta) == {:error, :unavailable}
      end)

    assert log =~ "could not be stored: Postgrex.Error"
    refute log =~ "secret-looking"
    assert Repo.aggregate(Run, :count) == 0
    assert Repo.aggregate(Delivery, :count) == 0

    # And the connection is fine afterwards.
    assert {:ok, %{status: 202, inserted: 1}} = Ingest.ingest(key, batch, @meta)
  end

  test "events are inserted in sequence order, whatever the order of the batch", %{key: key} do
    subject = Ecto.UUID.generate()
    log = %{"stream" => "stdout", "bytes" => "aGk="}
    events = for n <- [3, 1, 2], do: wire_event(subject, n, "run.log", log)
    # As the parameters carry them: a UUID as text or as its sixteen bytes.
    ids =
      for event <- events, id <- [event["id"], Ecto.UUID.dump!(event["id"])], into: %{} do
        {id, String.to_integer(event["sequence"])}
      end

    test = self()
    handler = "ingest-order-#{System.unique_integer([:positive])}"

    # The insert is kept out of the log, not out of telemetry: its parameters say
    # in what order the rows went in.
    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        # Every test's queries pass here: only this test's insert is its own.
        if metadata.query =~ ~s(INSERT INTO "events") and
             Enum.any?(metadata.params, &is_map_key(ids, &1)),
           do: send(test, {:inserted, metadata.params})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, %{inserted: 3}} = Ingest.ingest(key, batch!(events), @meta)
    assert_received {:inserted, params}

    order = for param <- params, sequence = ids[param], do: sequence
    assert order == [1, 2, 3]
  end

  # Forager under a hidden harness: a harness credential listed by its name and purpose
  # alone, and a stack request with no path and no path rule. Intake stores `data` as
  # received, and the projection keeps the stack channel's row beside the session's.
  test "a hidden harness's records are stored and folded on their channel", %{key: key} do
    {subject, [started]} = first_events()

    applied =
      wire_event(subject, 3, "run.policy_applied", %{
        "mode" => "enforce",
        "credentials" => [
          %{"name" => "work-1", "purpose" => "work", "hosts" => ["git.example"]},
          %{"name" => "harness-1", "purpose" => "harness"}
        ]
      })

    egress = %{
      "host" => "git.example",
      "port" => 443,
      "method" => "HTTPS",
      "decision" => "allowed",
      "outcome" => "connected",
      "mode" => "enforce",
      "rule" => "git.example"
    }

    stack =
      wire_event(
        subject,
        4,
        "run.egress",
        Map.merge(egress, %{"channel" => "stack", "credential" => "harness-1"})
      )

    session = wire_event(subject, 5, "run.egress", Map.put(egress, "path", "/team/app.git"))

    assert {:ok, %{status: 202, inserted: 4, run: run}} =
             Ingest.ingest(key, batch!([started, applied, stack, session]), @meta)

    assert %Event{data: %{"credentials" => [_work, %{"name" => "harness-1"} = harness]}} =
             Repo.get_by!(Event, run_id: run.id, sequence: 3)

    assert harness == %{"name" => "harness-1", "purpose" => "harness"}

    {:ok, _run} = Apiary.Runs.Projector.project(Repo.get!(Run, run.id))

    assert [{"session", "/team/app.git"}, {"stack", ""}] =
             Repo.all(
               from c in Apiary.Runs.Connection,
                 where: c.run_id == ^run.id,
                 order_by: c.channel,
                 select: {c.channel, c.path}
             )
  end

  # The run 25 members of the contract: qory's version on the run's start, a step's
  # started_at, a CONNECT's request id and the end of its connection, each stored as
  # received and read by the projection; an end with a state outside the contract or no
  # request id is stored as received too, and folds into nothing.
  test "qory's version, a step's start, and the end of a connection", %{key: key} do
    subject = Ecto.UUID.generate()
    request_id = "0123456789abcdef0123456789abc0c1"

    started =
      wire_event(subject, 2, "run.started", %{
        "opened_by" => "run",
        "forager_version" => "0.7.0",
        "qory_version" => "0.9.0"
      })

    step =
      wire_event(subject, 3, "run.step_started", %{
        "step" => 1,
        "name" => "start machine",
        "kind" => "machine",
        "started_at" => "2026-09-16T11:58:41.600Z"
      })

    connect =
      wire_event(subject, 4, "run.egress", %{
        "host" => "api.example",
        "port" => 443,
        "method" => "CONNECT",
        "request_id" => request_id,
        "decision" => "allowed",
        "outcome" => "connected",
        "mode" => "enforce",
        "rule" => "api.example"
      })

    ended = %{
      "request_id" => request_id,
      "sent_bytes" => 1830,
      "received_bytes" => 5214,
      "duration_ms" => 1050,
      "state" => "closed"
    }

    malformed = [Map.put(ended, "state", "open"), Map.delete(ended, "request_id")]

    ends =
      for {data, sequence} <- Enum.with_index([ended | malformed], 5),
          do: wire_event(subject, sequence, "run.egress_ended", data)

    assert {:ok, %{status: 202, inserted: 6, run: run}} =
             Ingest.ingest(key, batch!([started, step, connect | ends]), @meta)

    assert Repo.get_by!(Event, run_id: run.id, sequence: 4).data["request_id"] == request_id

    assert for(sequence <- 5..7, do: Repo.get_by!(Event, run_id: run.id, sequence: sequence).data) ==
             [ended | malformed]

    {:ok, run} = Apiary.Runs.Projector.project(Repo.get!(Run, run.id))
    assert run.qory_version == "0.9.0" and run.forager_version == "0.7.0"

    assert [~U[2026-09-16 11:58:41.600000Z]] =
             Repo.all(
               from s in Apiary.Runs.Step, where: s.run_id == ^run.id, select: s.started_at
             )

    # One connection with its attempt; no end is folded into it.
    assert [%{attempts: 1, allowed: 1}] =
             Repo.all(from c in Apiary.Runs.Connection, where: c.run_id == ^run.id)
  end
end

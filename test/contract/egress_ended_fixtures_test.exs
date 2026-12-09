defmodule Apiary.Contract.EgressEndedFixturesTest do
  # The Forager contract's fixtures of `dev.qory.run.egress_ended`, vendored at the commit
  # in `.forager-contract-ref`: each end of the batch passes the vendored schema, and the
  # batch, ingested, is stored as received and reaches the run's diagnostics, the
  # `request_id` of a CONNECT's `dev.qory.run.egress` with it; each invalid end fails the
  # schema, and is stored as received with nothing folded from it, as any event is
  # (`Apiary.Runs.Batch`).
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{DiagnosticsSchema, ForagerSchemas, Repo}
  alias Apiary.Runs.{Batch, Connection, Diagnostics, Event, Ingest, Projector, Run}

  @moduletag :contract

  @root Path.expand("../..", __DIR__)
  @fixtures "test/fixtures/forager-contract/"
  @schema "events/run.egress_ended.schema.json"
  @type_name "dev.qory.run.egress_ended"

  setup do
    %{scope: scope} = sign_up_fixture()
    %{access_key: key} = access_key_fixture(scope)
    %{key: key}
  end

  defp fixture(path) do
    assert (@fixtures <> path) in Apiary.ContractFixtures.vendored(), path
    [@root, @fixtures, path] |> Path.join() |> File.read!() |> Jason.decode!()
  end

  # The events ingested as one batch of their run, then projected.
  defp ingested(key, events) do
    {:ok, batch} = events |> Jason.encode!() |> Batch.parse()
    {:ok, %{run: run}} = Ingest.ingest(key, batch, %{contract_version: 1})
    {:ok, run} = Projector.project(Repo.get!(Run, run.id))
    run
  end

  defp stored(run, type) do
    Repo.all(
      from e in Event,
        where: e.run_id == ^run.id and e.type == ^type,
        order_by: e.sequence,
        select: e.data
    )
  end

  test "each end of the batch passes the schema, is stored as received and is in the diagnostics",
       %{key: key} do
    events = fixture("batch/egress-ended.json")
    ends = for %{"type" => @type_name, "data" => data} <- events, do: data
    assert length(ends) == 3

    for data <- ends, do: assert(ForagerSchemas.validate(@schema, data) == :ok)

    run = ingested(key, events)
    assert stored(run, @type_name) == ends

    # A CONNECT's egress keeps its request id, which its end names.
    [connect | _] = stored(run, "dev.qory.run.egress")
    assert %{"method" => "CONNECT", "request_id" => "0123456789abcdef0123456789abc0c1"} = connect

    # The connections count attempts alone: no end becomes a count of bytes.
    assert Repo.aggregate(from(c in Connection, where: c.run_id == ^run.id), :count) == 3

    document = run |> Diagnostics.document(:instance) |> Jason.encode!() |> Jason.decode!()
    assert DiagnosticsSchema.validate(DiagnosticsSchema.root(), document) == :ok

    assert for(%{"type" => @type_name, "data" => data} <- document["events"], do: data) == ends

    assert %{"data" => %{"request_id" => "0123456789abcdef0123456789abc0c1"}} =
             Enum.find(document["events"], &(&1["type"] == "dev.qory.run.egress"))
  end

  test "each invalid end fails the schema, and is stored as received with nothing folded",
       %{key: key} do
    for file <- ~w(event-egress-ended-negative-bytes.json event-egress-ended-unknown-state.json
                   event-egress-ended-without-request-id.json
                   event-egress-ended-without-sent-bytes.json) do
      %{"data" => data} = event = fixture("invalid/" <> file)
      assert {:error, _} = ForagerSchemas.validate(@schema, data), file

      # Each with a new subject and a new id, as the fixtures share both.
      subject = Ecto.UUID.generate()

      run =
        ingested(key, [
          %{
            event
            | "id" => Ecto.UUID.generate(),
              "subject" => subject,
              "source" => "urn:qory:run:" <> subject
          }
        ])

      assert stored(run, @type_name) == [data], file
      assert Repo.aggregate(from(c in Connection, where: c.run_id == ^run.id), :count) == 0
    end
  end
end

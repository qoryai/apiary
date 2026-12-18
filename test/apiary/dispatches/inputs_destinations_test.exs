defmodule Apiary.Dispatches.InputsDestinationsTest do
  # The `destinations` of a run's explore inputs (`Apiary.Dispatches.Inputs.explore/4`):
  # every live destination of the run's workspace (`Apiary.Targets.destinations/1`), each
  # with its target's id and the target as the adapter wrote it, none of another
  # workspace, and all 250 of a full workspace within the inputs' 768 KiB.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{ExploreInputsSchema, Repo, Targets}
  alias Apiary.Adapters.Collection
  alias Apiary.Dispatches.Inputs
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  defp inputs(scope) do
    work_item = work_item_fixture(scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :waiting)

    {:ok, inputs} =
      Inputs.explore(work_item, run, %{
        domain: "software",
        target: WorkItem.target(work_item),
        destinations: Targets.destinations(scope.workspace.id)
      })

    inputs |> Jason.encode!() |> Jason.decode!()
  end

  defp document(target) do
    address =
      if target.system,
        do: %{"address" => %{"system" => target.system, "path" => target.path}},
        else: %{}

    %{
      "id" => target.public_id,
      "target" => Map.put(address, "collection", target.collection_external_ref)
    }
  end

  test "lists every live destination of the workspace, by path, and none of another", ctx do
    second = destination_fixture(ctx.scope, path: "acme/b")
    first = destination_fixture(ctx.scope, path: "acme/a")
    queue = destination_fixture(ctx.scope, system: :no_address, ref: "Q_1")

    ended = destination_fixture(ctx.scope, path: "acme/gone")

    {1, _rows} =
      Repo.update_all(
        from(c in Collection,
          where: c.target_collection_external_ref == ^ended.collection_external_ref
        ),
        set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
      )

    %{scope: other} = sign_up_fixture()
    destination_fixture(other, path: "acme/other")

    inputs = inputs(ctx.scope)

    assert inputs["destinations"] == Enum.map([first, second, queue], &document/1)
    assert ExploreInputsSchema.validate(inputs) == :ok
  end

  test "250 destinations of the longest addresses fit, with none cut", ctx do
    system = String.duplicate("s", 240) <> ".example.com"
    connection = ticket_connection_fixture(ctx.scope)

    for n <- 1..250 do
      destination_fixture(ctx.scope,
        connection: connection,
        system: system,
        path: "acme/" <> String.pad_leading("#{n}", 195, "p"),
        ref: String.pad_leading("#{n}", 200, "R")
      )
    end

    inputs = inputs(ctx.scope)

    assert length(inputs["destinations"]) == 250
    assert byte_size(Jason.encode!(inputs)) <= Inputs.max_bytes()
    assert ExploreInputsSchema.validate(inputs) == :ok
  end
end

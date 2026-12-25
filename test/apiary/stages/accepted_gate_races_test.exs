defmodule Apiary.Stages.AcceptedGateRacesTest do
  # The pass of a gate by its change requests (`Apiary.Stages.pass_when_accepted/1`),
  # where two writers accept or read them at once, each on a separate connection, outside
  # the SQL sandbox. Not async: what these tests commit is visible to every other test
  # while they run, and they delete it again before they end.
  #
  # The rule under test: each writer holds the work item before it reads the change
  # requests, so the last of two events sees both, and the gate passes once.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.DeliveryFixtures
  import Apiary.Races
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Facts, Processes, Repo, Stages, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Connection
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Stages.{AcceptedSweep, GateDecision}
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  # A list in `needs:` is read by this hook (`Apiary.TestSetup`).
  @before_compile Apiary.TestSetup
  @moduletag needs: [:workflow_model, :factory]

  @ship "st_r4sh1p0000"

  setup_all :clean_up_leftovers
  setup :setup_races

  # A work item at the gate of Ship, the last stage, which hands over, with two open
  # change requests that its run opened.
  setup do
    %{scope: scope} = sign_up()
    connection = ticket_connection_fixture(scope)

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^connection.adapter_id)
      Repo.delete_all(from n in Node, where: n.id == ^connection.adapter_id)
      Sandbox.checkin(Repo)
    end)

    {:ok, _version} = Processes.save(scope, scope.workspace, document())

    Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
      set: [event_kinds: [%{"kind" => "change.accepted", "label" => "Accepted"}]]
    )

    adapter = Repo.get!(Node, connection.adapter_id)
    ticket = backlog_ticket_fixture(scope, connection: connection)
    {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
    {:ok, _work_item} = Stages.enter(work_item, @ship, :test)
    artifact = artifact_fixture(work_item, "pull-request", "shop")
    run = newest_run(work_item)

    versions =
      for {collection, number} <- [{"R_shop", 1}, {"R_api", 2}] do
        place = [adapter_id: adapter.id, collection: collection]

        version_fixture(artifact, number,
          writer: :run,
          run_id: run.id,
          delivery: :delivered,
          delivery_adapter_id: adapter.id,
          delivery_collection_ref: collection,
          change_request_id: change_request_fixture(work_item, place).id
        )
      end

    %{
      scope: scope,
      work_item: work_item,
      versions: versions,
      key_scope: %Scope{access_key: %AccessKey{node_id: adapter.id, node: adapter}}
    }
  end

  defp document do
    gate = %{"kind" => "person", "approvers" => "members"}

    %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        %{
          "id" => "st_r79kph11eg",
          "name" => "Explore",
          "inputs" => [],
          "sequence" => [%{"workflow" => "explore-a-ticket"}],
          "outputs" => [%{"type" => "proposal", "required" => true}],
          "gate" => gate
        },
        %{
          "id" => @ship,
          "name" => "Ship",
          "inputs" => [],
          "sequence" => [],
          "outputs" => [],
          "gate" => gate,
          "hands_over" => true
        }
      ]
    }
  end

  defp accept(ctx, version) do
    Facts.report(ctx.key_scope, %{
      time: ~U[2026-12-01 09:30:00.000000Z],
      kind: "change.accepted",
      key: "k",
      state: :open,
      summary: "The change is accepted.",
      subject: {:change_request, version.public_id, version.delivery_collection_ref},
      comment: nil,
      url: nil
    })
  end

  defp state(ctx), do: Repo.get!(WorkItem, ctx.work_item.id).state

  defp approvals(ctx) do
    Repo.all(
      from d in GateDecision, where: d.work_item_id == ^ctx.work_item.id, select: d.automatic
    )
  end

  test "the last of two events at once passes the gate, once", ctx do
    [first, last] = ctx.versions

    {held, holder} = hold(fn -> accept(ctx, first) end)
    assert held.result == {:ok, :accepted}
    report = start(fn -> accept(ctx, last) end)
    await_blocked(report.backend, holder)
    assert state(ctx) == :exploring
    commit(held)

    assert Task.await(report.task, 15_000) == {:ok, :accepted}
    assert state(ctx) == :closed
    assert approvals(ctx) == [true]
  end

  test "an event and the sweep at once pass the gate once", ctx do
    [first, last] = ctx.versions
    {:ok, :accepted} = accept(ctx, first)

    {held, holder} = hold(fn -> accept(ctx, last) end)
    assert held.result == {:ok, :accepted}
    sweep = start(fn -> AcceptedSweep.perform(nil, %Oban.Job{}) end)
    await_blocked(sweep.backend, holder)
    commit(held)

    assert Task.await(sweep.task, 15_000) == :ok
    assert state(ctx) == :closed
    assert approvals(ctx) == [true]

    assert [:accepted, :accepted] =
             Repo.all(
               from c in ChangeRequest,
                 where: c.work_item_id == ^ctx.work_item.id,
                 select: c.state
             )
  end
end

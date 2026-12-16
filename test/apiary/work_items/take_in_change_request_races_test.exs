defmodule Apiary.WorkItems.TakeInChangeRequestRacesTest do
  # Two take ins of one change request at once
  # (`Apiary.WorkItems.take_in_change_request/3`): by two members of one workspace, and
  # from two workspaces that both have its collection. Each side runs on a separate
  # connection, outside the SQL sandbox, so each commits and each waits on the other's
  # locks as it would in production. Not async: what these tests commit is visible to
  # every other test while they run, and they delete it again before they end; the
  # adapter, which outlives an organisation, by what it made.
  #
  # The rule under test (`Apiary.WorkItems.Moves`): the second take in waits on the
  # change request's row, then finds the work item that the first made, and makes none.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.DeliveryFixtures, only: [seen_change_request_fixture: 2]
  import Apiary.OrganisationsFixtures, only: [workspace_fixture: 1, workspace_scope: 2]
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.Connection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: [:factory, :workflow_model]

  @await 60_000

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    connection = ticket_connection_fixture(scope)

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      title: "example/shop",
      target_system: "code.example.com",
      target_path: "example/shop"
    })

    ready!(scope)

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: "R_shop",
        external_ref: "#44",
        write_path: "fix-price"
      )

    # Registered after the setup of `Apiary.Races`, so it runs before that one: the
    # organisation and its rows first, then the adapter.
    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^connection.adapter_id)
      Repo.delete_all(from k in AccessKey, where: k.node_id == ^connection.adapter_id)
      Repo.delete_all(from n in Node, where: n.id == ^connection.adapter_id)
      Sandbox.checkin(Repo)
    end)

    %{scope: scope, connection: connection, row: row}
  end

  # A process whose second stage has a workflow, and a process that picks where the work
  # starts.
  defp ready!(scope) do
    [first | _rest] = Processes.default_document("software")["stages"]

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          first,
          %{
            "id" => "st_6ns22c4pav",
            "name" => "Build",
            "inputs" => [],
            "outputs" => [],
            "sequence" => [%{"workflow" => "implement-changes"}],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          }
        ]
      })

    Apiary.StagesFixtures.starts_fixture(
      scope.workspace,
      [%{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
      "triage"
    )
  end

  defp take_in(scope, row),
    do: fn -> WorkItems.take_in_change_request(scope, row.public_id, %{}) end

  defp await(%{task: task}), do: Task.await(task, @await)

  defp work_items(ctx),
    do: Repo.all(from w in WorkItem, where: w.organisation_id == ^ctx.scope.organisation.id)

  defp runs(ctx),
    do: Repo.all(from r in DispatchRun, where: r.organisation_id == ^ctx.scope.organisation.id)

  test "two members: the second waits on the row, then finds the work item taken in", ctx do
    %{scope: other} = member(ctx.scope)

    {first, first_pid} = hold(take_in(ctx.scope, ctx.row))
    assert {:ok, %WorkItem{id: id, number: number}} = first.result

    second = start(take_in(other, ctx.row))
    await_blocked(second.backend, first_pid)
    commit(first)

    assert await(second) == {:error, {:taken, number}}
    assert [%WorkItem{id: ^id}] = work_items(ctx)
    assert [%DispatchRun{work_item_id: ^id}] = runs(ctx)
  end

  test "two workspaces with the collection: the second finds it taken in elsewhere", ctx do
    workspace = workspace_fixture(ctx.scope.organisation)
    elsewhere = workspace_scope(ctx.scope.user, workspace)
    ready!(elsewhere)

    :ok =
      Target.insert_new(ctx.scope.organisation.id, workspace.id, [
        %{
          adapter_id: ctx.connection.adapter_id,
          collection_external_ref: "R_shop",
          system: nil,
          path: nil
        }
      ])

    {first, first_pid} = hold(take_in(elsewhere, ctx.row))
    assert {:ok, %WorkItem{id: id, workspace_id: workspace_id}} = first.result
    assert workspace_id == workspace.id

    second = start(take_in(ctx.scope, ctx.row))
    await_blocked(second.backend, first_pid)
    commit(first)

    assert await(second) == {:error, {:taken, nil}}
    assert [%WorkItem{id: ^id}] = work_items(ctx)
    assert [%DispatchRun{work_item_id: ^id}] = runs(ctx)
  end
end

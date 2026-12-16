defmodule Apiary.ChangeRequests.LinkRacesTest do
  # A member's acts on a work item's links to change requests
  # (`Apiary.ChangeRequests.Links`), racing another member's act or a close of the work
  # item. Each side runs on a separate connection, outside the SQL sandbox. Not async:
  # what these tests commit is visible to every other test while they run, and they delete
  # it again before they end.
  #
  # The rule under test: an act holds its work item, then the change request, `FOR
  # UPDATE`, and reads the work item, what the person may do and the link after it waited.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.DeliveryFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.Connection
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.{Link, Links}
  alias Apiary.Nodes.Node
  alias Apiary.{Organisations, Repo, WorkItems}
  alias Apiary.Organisations.Organisation
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  # Wide, so a slow machine fails no race by its clock.
  @await 60_000

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    connection = ticket_connection_fixture(scope)

    # Registered after the setup of `Apiary.Races`, so it runs before that one.
    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^connection.adapter_id)
      Repo.delete_all(from n in Node, where: n.id == ^connection.adapter_id)
      Sandbox.checkin(Repo)
    end)

    source_collection_fixture(scope, connection, %{external_ref: "R_code"})

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: "R_code"
      )

    %{
      scope: scope,
      connection: connection,
      work_item: work_item_fixture(scope, connection_id: connection.id),
      row: row,
      member: member(scope)
    }
  end

  defp await(%{task: task}), do: Task.await(task, @await)

  defp link(ctx, scope, work_item \\ nil),
    do: fn -> Links.link_by_member(scope, work_item || ctx.work_item, ctx.row) end

  defp remove(ctx, scope), do: fn -> Links.remove_link(scope, ctx.work_item, ctx.row) end

  # `second` waits for `first`, which is held open meanwhile; what each answered.
  defp race(first, second) do
    {held, holder} = hold(first)
    waiting = start(second)
    await_blocked(waiting.backend, holder)
    commit(held)
    {held.result, await(waiting)}
  end

  defp entries(ctx) do
    Repo.all(
      from e in Entry,
        where: e.action == "work_item.link_change",
        where: e.organisation_id == ^ctx.scope.organisation.id,
        order_by: e.id,
        select: {e.actor_id, e.details["linked"]}
    )
  end

  test "two members link one change request: the second waits, then finds it linked", ctx do
    assert {{:ok, %Link{id: id}}, {:error, :already_linked}} =
             race(link(ctx, ctx.member.scope), link(ctx, ctx.scope))

    assert %Link{added_by_id: added_by_id, removed_at: nil} = Repo.get!(Link, id)
    assert added_by_id == ctx.member.user.id
    assert length(entries(ctx)) == 1
  end

  test "two members remove one link: the second waits, then finds it removed", ctx do
    {:ok, %Link{id: id}} = link(ctx, ctx.scope).()

    assert {{:ok, %Link{}}, {:error, :not_linked}} =
             race(remove(ctx, ctx.member.scope), remove(ctx, ctx.scope))

    assert Repo.get!(Link, id).removed_by_id == ctx.member.user.id
    assert length(entries(ctx)) == 2
  end

  test "a link beside the removal: it waits, then links the change request again", ctx do
    {:ok, %Link{id: id}} = link(ctx, ctx.scope).()

    assert {{:ok, %Link{}}, {:ok, %Link{id: ^id}}} =
             race(remove(ctx, ctx.scope), link(ctx, ctx.member.scope))

    assert %Link{removed_at: nil, added_by_id: added_by_id} = Repo.get!(Link, id)
    assert added_by_id == ctx.member.user.id
  end

  test "two work items linked to one change request: the second waits for it", ctx do
    other =
      work_item_fixture(ctx.scope, connection_id: ctx.connection.id, external_ref: "acme/shop#13")

    assert {{:ok, %Link{}}, {:ok, %Link{}}} =
             race(link(ctx, ctx.scope), link(ctx, ctx.member.scope, other))
  end

  test "a member suspended while their act waits is refused", ctx do
    {held, holder} = hold(link(ctx, ctx.scope))
    removing = start(remove(ctx, ctx.member.scope))
    await_blocked(removing.backend, holder)
    assert {:ok, _membership} = Organisations.suspend_member(ctx.scope, ctx.member.membership.id)
    commit(held)

    assert await(removing) == {:error, :forbidden}
    assert {:ok, %Link{id: id}} = held.result
    assert Repo.get!(Link, id).removed_at == nil
    assert length(entries(ctx)) == 1
  end

  test "an act beside a close of the work item: it waits, then is refused", ctx do
    assert {{:ok, %WorkItem{state: :closed}}, {:error, :not_live}} =
             race(
               fn -> WorkItems.close(ctx.scope, ctx.work_item) end,
               link(ctx, ctx.member.scope)
             )

    refute Repo.get_by(Link, work_item_id: ctx.work_item.id)
    assert entries(ctx) == []
  end

  test "a close beside an act: it waits, and the link stays", ctx do
    assert {{:ok, %Link{id: id}}, {:ok, %WorkItem{state: :closed}}} =
             race(link(ctx, ctx.member.scope), fn ->
               WorkItems.close(ctx.scope, ctx.work_item)
             end)

    assert %Link{removed_at: nil} = Repo.get!(Link, id)
  end
end

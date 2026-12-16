defmodule Apiary.ChangeRequests.FoldRacesTest do
  # The fold of a seen change request into a run's (`Apiary.ChangeRequests.addressed/2`)
  # and the matching (`Apiary.ChangeRequests.Matching`), each racing another change of the
  # same rows on a separate connection, outside the SQL sandbox. Not async: what these
  # tests commit is visible to every other test while they run, and they delete it again
  # before they end.
  #
  # The rule under test: the work item is locked before the change request, then the links
  # in the order of their ids, then the adapter's feed counter, so none of these waits for
  # another that waits for it.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.DeliveryFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.Connection
  alias Apiary.{ChangeRequests, Facts, Repo, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Matching}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  @url "https://tickets.example.com/t/1"
  @reply %{"ref" => "34", "url" => "https://code.example.com/p/34"}

  setup_all :clean_up_leftovers
  setup :setup_races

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

    source_collection_fixture(scope, connection, %{external_ref: "R_code"})
    ticket = backlog_ticket_fixture(scope, connection: connection, url: @url)
    %{scope: scope, connection: connection, ticket: ticket}
  end

  defp take_in!(ctx) do
    {:ok, work_item} = WorkItems.take_in(ctx.scope, ctx.ticket.public_id)
    work_item
  end

  defp place(ctx), do: [adapter_id: ctx.connection.adapter_id, collection: "R_code"]

  defp seen!(ctx) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      [external_ref: "34", url: @reply["url"], links: [@url]] ++ place(ctx)
    )
  end

  test "a recompute of the seen row waits for the work item without holding the row", ctx do
    work_item = take_in!(ctx)
    run = change_request_fixture(work_item, place(ctx))
    seen = seen!(ctx)

    # The delivery of a reply holds the run's work item, which the seen row names.
    {held, holder} =
      hold(fn ->
        Repo.one!(from w in WorkItem, where: w.id == ^work_item.id, lock: "FOR UPDATE").id
      end)

    recompute = start(fn -> Matching.recompute(seen.id) end)
    await_blocked(recompute.backend, holder)

    assert continue(held, fn -> ChangeRequests.addressed(run.id, @reply) end) ==
             {:folded, run.id}

    commit(held)
    assert Task.await(recompute.task, 15_000) == :ok
    assert Repo.get(ChangeRequest, seen.id) == nil
    assert Repo.get!(ChangeRequest, run.id).external_ref == "34"
    assert Repo.all(from l in Link, where: l.change_request_id == ^run.id) == []
  end

  # A second work item of the workspace, with its ticket from the same adapter.
  defp second!(ctx) do
    ticket =
      backlog_ticket_fixture(ctx.scope,
        connection: ctx.connection,
        url: "https://tickets.example.com/t/2"
      )

    {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
    work_item
  end

  defp link!(work_item, change_request, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: change_request.id,
          evidence: :member
        },
        attrs
      )
    )
  end

  test "a recompute begins again where the evidence changed while it waited", ctx do
    first = take_in!(ctx)
    second = second!(ctx)
    seen = seen!(ctx)
    row = from c in ChangeRequest, where: c.id == ^seen.id

    {held, holder} = hold(fn -> Repo.one!(from c in row, lock: "FOR UPDATE").id end)
    recompute = start(fn -> Matching.recompute(seen.id) end)
    await_blocked(recompute.backend, holder)

    continue(held, fn ->
      Repo.update_all(row, set: [links: ["https://tickets.example.com/t/2"]])
    end)

    commit(held)
    assert Task.await(recompute.task, 15_000) == :ok
    assert Repo.get_by(Link, change_request_id: seen.id, work_item_id: first.id) == nil
    assert Repo.get_by!(Link, change_request_id: seen.id, work_item_id: second.id)
  end

  test "a fold waits for an undo of a linked work item, whose link is then gone", ctx do
    run = change_request_fixture(take_in!(ctx), place(ctx))
    linked = second!(ctx)
    link!(linked, seen!(ctx))

    {held, holder} = hold(fn -> WorkItems.undo(ctx.scope, linked) end)
    assert {:ok, %WorkItem{state: :undone}} = held.result
    fold = start(fn -> ChangeRequests.addressed(run.id, @reply) end)
    await_blocked(fold.backend, holder)
    commit(held)

    assert Task.await(fold.task, 15_000) == {:folded, run.id}
    assert Repo.all(from l in Link, where: l.work_item_id == ^linked.id) == []
  end

  test "an undo waits for a fold without holding the adapter's feed counter", ctx do
    run = change_request_fixture(take_in!(ctx), place(ctx))
    linked = second!(ctx)
    link!(linked, seen!(ctx))

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    assert held.result == {:folded, run.id}
    undo = start(fn -> WorkItems.undo(ctx.scope, linked) end)
    await_blocked(undo.backend, holder)

    # The delivery that folds writes to the adapter's feed next.
    adapter_id = Ecto.UUID.dump!(ctx.connection.adapter_id)

    assert continue(held, fn ->
             Repo.one!(
               from c in "adapter_feed_counters",
                 where: c.adapter_id == ^adapter_id,
                 lock: "FOR UPDATE",
                 select: 1
             )
           end) == 1

    commit(held)
    assert {:ok, %WorkItem{state: :undone}} = Task.await(undo.task, 15_000)
    assert Repo.all(from l in Link, where: l.work_item_id == ^linked.id) == []
  end

  test "a fold waits for a take in from the seen row, which then keeps it", ctx do
    run = change_request_fixture(take_in!(ctx), place(ctx))
    seen = seen!(ctx)

    {held, holder} = hold(fn -> source_work_item_fixture(ctx.scope, seen) end)
    fold = start(fn -> ChangeRequests.addressed(run.id, @reply) end)
    await_blocked(fold.backend, holder)
    commit(held)

    assert Task.await(fold.task, 15_000) == :ok

    assert Apiary.Stages.at_row(Repo.get!(WorkItem, held.result.id)).source_change_request_id ==
             seen.id

    assert Repo.get!(ChangeRequest, run.id).external_ref == nil
  end

  test "a take in from the seen row waits for a fold, which then has none to take in", ctx do
    run = change_request_fixture(take_in!(ctx), place(ctx))
    seen = seen!(ctx)

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    assert held.result == {:folded, run.id}

    take_in =
      start(fn ->
        catch_error(source_work_item_fixture(ctx.scope, seen))
      end)

    await_blocked(take_in.backend, holder)
    commit(held)

    assert %Ecto.InvalidChangesetError{changeset: %{errors: errors}} =
             Task.await(take_in.task, 15_000)

    assert [source_change_request_id: _gone] = errors
  end

  test "an undo locks the links of a work item in the order of their ids", ctx do
    linked = second!(ctx)
    [low, high] = Enum.sort(for _n <- 1..2, do: Ecto.UUID.generate())
    organisation_id = ctx.scope.organisation.id

    # The link with the higher id is stored first, and comes first by its change request.
    for id <- [low, high] do
      change_request = seen_change_request_fixture(organisation_id, [id: id] ++ place(ctx))
      link!(linked, change_request, id: if(id == low, do: high, else: low))
    end

    {held, holder} =
      hold(fn -> Repo.one!(from l in Link, where: l.id == ^low, lock: "FOR UPDATE").id end)

    undo = start(fn -> WorkItems.undo(ctx.scope, linked) end)
    await_blocked(undo.backend, holder)

    assert continue(held, fn ->
             Repo.one!(from l in Link, where: l.id == ^high, lock: "FOR UPDATE NOWAIT").id
           end) == high

    commit(held)
    assert {:ok, %WorkItem{state: :undone}} = Task.await(undo.task, 15_000)
  end

  test "an event of the seen row that waits for the fold is the run's", ctx do
    work_item = take_in!(ctx)
    run = change_request_fixture(work_item, place(ctx))
    seen!(ctx)

    Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
      set: [event_kinds: [%{"kind" => "change.accepted", "label" => "Accepted"}]]
    )

    adapter = Repo.get!(Node, ctx.connection.adapter_id)
    key_scope = %Scope{access_key: %AccessKey{node_id: adapter.id, node: adapter}}

    event = %{
      time: ~U[2026-12-01 09:30:00.000000Z],
      kind: "change.accepted",
      key: "34",
      state: :open,
      summary: "The change is accepted.",
      subject: {:change_ref, "R_code", "34"},
      comment: nil,
      url: nil
    }

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    assert held.result == {:folded, run.id}
    report = start(fn -> Facts.report(key_scope, event) end)
    await_blocked(report.backend, holder)
    commit(held)

    assert Task.await(report.task, 15_000) == {:ok, :accepted}
    assert Repo.get!(ChangeRequest, run.id).state == :accepted
    assert [fact] = Repo.all(from f in Fact, where: f.change_request_id == ^run.id)
    assert fact.work_item_id == work_item.id
  end

  test "a report and a take in at once link the work item, whichever commits first", ctx do
    [{:ok, work_item}, :ok] =
      together([
        fn -> WorkItems.take_in(ctx.scope, ctx.ticket.public_id) end,
        fn ->
          row = seen!(ctx)
          Matching.after_seen([row.id])
        end
      ])

    assert [%Link{evidence: :recorded}] =
             Repo.all(from l in Link, where: l.work_item_id == ^work_item.id)
  end
end

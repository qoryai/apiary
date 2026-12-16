defmodule Apiary.ChangeRequests.SeenRacesTest do
  # An adapter's report of change requests (`Apiary.ChangeRequests.Seen`) racing another
  # change of the same rows on a separate connection, outside the SQL sandbox. Not async:
  # what these tests commit is visible to every other test while they run, and they delete
  # it again before they end.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.DeliveryFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.{ChangeRequests, Repo, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Listing, Seen}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  @reply %{"ref" => "34", "url" => "https://code.example.com/reply/34"}

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    connection = ticket_connection_fixture(scope)

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from l in Listing, where: l.organisation_id == ^scope.organisation.id)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^connection.adapter_id)
      Repo.delete_all(from n in Node, where: n.id == ^connection.adapter_id)
      Sandbox.checkin(Repo)
    end)

    source_collection_fixture(scope, connection, %{external_ref: "R_code"})
    adapter = Repo.get!(Node, connection.adapter_id)

    %{
      scope: scope,
      connection: connection,
      place: [adapter_id: adapter.id, collection: "R_code"],
      key_scope: %Scope{access_key: %AccessKey{node_id: adapter.id, node: adapter}}
    }
  end

  defp report(refs, listing \\ nil) do
    %{
      time: ~U[2026-12-01 09:30:00Z],
      collection_ref: "R_code",
      listing: listing,
      changes:
        for ref <- refs do
          %{
            ref: ref,
            url: "https://code.example.com/p/#{ref}",
            change_kind: "pull-request",
            title: "Reported",
            links: [],
            urls: [],
            texts: [],
            write_path: nil
          }
        end
    }
  end

  # A run's change request, of a work item taken in from the same adapter.
  defp run!(ctx, attrs \\ []) do
    ticket = backlog_ticket_fixture(ctx.scope, connection: ctx.connection)
    {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
    change_request_fixture(work_item, attrs ++ ctx.place)
  end

  defp rows(ctx) do
    Repo.all(
      from c in ChangeRequest,
        where: c.organisation_id == ^ctx.scope.organisation.id,
        order_by: c.external_ref
    )
  end

  test "a report of a seen row that waits for its fold is the run's", ctx do
    run = run!(ctx)
    seen_change_request_fixture(ctx.scope.organisation.id, [external_ref: "34"] ++ ctx.place)

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    assert held.result == {:folded, run.id}
    report = start(fn -> Seen.post(ctx.key_scope, report(["34", "35"])) end)
    await_blocked(report.backend, holder)
    commit(held)

    assert Task.await(report.task, 15_000) == {:ok, :accepted}
    assert [%ChangeRequest{origin: :run} = row, %ChangeRequest{origin: :seen}] = rows(ctx)
    assert {row.id, row.external_ref, row.url} == {run.id, "34", @reply["url"]}
    assert {row.title, row.seen_at} == {"Reported", ~U[2026-12-01 09:30:00Z]}
  end

  test "a report of a new ref that waits for a reply with that ref is the run's", ctx do
    run = run!(ctx)

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    report = start(fn -> Seen.post(ctx.key_scope, report(["34"])) end)
    await_blocked(report.backend, holder)
    commit(held)

    assert Task.await(report.task, 15_000) == {:ok, :accepted}
    assert [%ChangeRequest{origin: :run, title: "Reported"} = row] = rows(ctx)
    assert {row.id, row.url} == {run.id, @reply["url"]}
  end

  test "a reply with a ref that a report is inserting folds the seen row", ctx do
    run = run!(ctx)

    # The report's transaction is held open by the one around it.
    {held, holder} = hold(fn -> Seen.post(ctx.key_scope, report(["34"])) end)
    assert held.result == {:ok, :accepted}
    reply = start(fn -> ChangeRequests.addressed(run.id, @reply) end)
    await_blocked(reply.backend, holder)
    commit(held)

    assert Task.await(reply.task, 15_000) == {:folded, run.id}
    assert [%ChangeRequest{origin: :run, title: "Reported", external_ref: "34"}] = rows(ctx)
  end

  # One report with the ref that a run's row has and the ref that a fold gives it.
  test "a report that waits for a fold of two of its refs writes each ref's row", ctx do
    run = run!(ctx, external_ref: "30")
    seen_change_request_fixture(ctx.scope.organisation.id, [external_ref: "34"] ++ ctx.place)

    {held, holder} = hold(fn -> ChangeRequests.addressed(run.id, @reply) end)
    assert held.result == {:folded, run.id}
    report = start(fn -> Seen.post(ctx.key_scope, report(["30", "34"])) end)
    await_blocked(report.backend, holder)
    commit(held)

    assert Task.await(report.task, 15_000) == {:ok, :accepted}
    assert [%ChangeRequest{external_ref: "30", origin: :seen}, row] = rows(ctx)
    assert {row.id, row.external_ref, row.url} == {run.id, "34", @reply["url"]}
    assert row.seen_at == ~U[2026-12-01 09:30:00Z]
  end

  test "a fold of two refs of a report waits for the report", ctx do
    run = run!(ctx, external_ref: "30")
    seen_change_request_fixture(ctx.scope.organisation.id, [external_ref: "34"] ++ ctx.place)

    {held, holder} = hold(fn -> Seen.post(ctx.key_scope, report(["30", "34"])) end)
    assert held.result == {:ok, :accepted}
    reply = start(fn -> ChangeRequests.addressed(run.id, @reply) end)
    await_blocked(reply.backend, holder)
    commit(held)

    assert Task.await(reply.task, 15_000) == {:folded, run.id}
    assert [%ChangeRequest{external_ref: "34", title: "Reported"} = row] = rows(ctx)
    assert row.id == run.id
  end

  # The collection as it is once another change of it, which the report waits for, commits.
  for {label, set, refusal} <- [
        {"is unlinked", [workspace_id: nil], :not_linked},
        {"ends with its connection",
         [ended_at: ~U[2026-12-01 09:00:00.000000Z], ended_reason: :connection_ended], :ended}
      ] do
    test "a report that waits while its collection #{label} is refused", ctx do
      collection =
        from c in Collection,
          where: c.organisation_id == ^ctx.scope.organisation.id and c.external_ref == "R_code"

      {held, holder} =
        hold(fn -> Repo.update_all(collection, set: unquote(Macro.escape(set))) end)

      assert held.result == {1, nil}
      report = start(fn -> Seen.post(ctx.key_scope, report(["34"])) end)
      await_blocked(report.backend, holder)
      commit(held)

      assert Task.await(report.task, 15_000) == {:error, unquote(refusal)}
      assert rows(ctx) == []
    end
  end

  test "two reports at once make one row of a ref, and two parts one listing", ctx do
    part = &%{id: "l-1", part: &1, started_at: ~U[2026-12-01 09:00:00Z], complete: &1 == 2}

    results =
      together([
        fn -> Seen.post(ctx.key_scope, report(["1", "2", "3"], part.(1))) end,
        fn -> Seen.post(ctx.key_scope, report(["1", "2", "3"], part.(2))) end
      ])

    assert results == [{:ok, :accepted}, {:ok, :accepted}]
    assert Enum.map(rows(ctx), & &1.external_ref) == ["1", "2", "3"]

    assert [%Listing{parts: [1, 2], completed_at: %DateTime{}}] =
             Repo.all(from l in Listing, where: l.organisation_id == ^ctx.scope.organisation.id)
  end
end

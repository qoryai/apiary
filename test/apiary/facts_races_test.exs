defmodule Apiary.FactsRacesTest do
  # An adapter's events of one subject, kind and key sent at once, each on a separate
  # connection, outside the SQL sandbox, so each commits and each waits on the others' locks
  # as it would in production. Not async: what these tests commit is visible to every other
  # test while they run, and they delete it again before they end.
  #
  # The rule under test (`Apiary.Facts.report/2`): one record for each subject, kind and
  # key. An event of a change request or of a work item holds the work item `FOR UPDATE`.
  # An event of a place holds no row: its insert adds nothing where another request made
  # the record first, and the event is judged against that record.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.DeliveryFixtures, only: [change_request_fixture: 2]
  import Apiary.Races
  import Apiary.WorkItemsFixtures, only: [work_item_fixture: 1]

  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.{Facts, Repo}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @kinds ~w(change.base_failed change.checks_failed change.closed change.conflicted case.replied)

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope, organisation: organisation} = sign_up()
    work_item = work_item_fixture(scope)

    Repo.update_all(from(n in Node, where: n.id == ^work_item.adapter_id),
      set: [event_kinds: Enum.map(@kinds, &%{"kind" => &1, "label" => &1})]
    )

    # The work item's ticket comes through an adapter of the instance, which outlives the
    # organisation: it goes after the organisation.
    on_exit(fn ->
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)

      Repo.delete_all(
        from o in Apiary.Organisations.Organisation, where: o.id == ^organisation.id
      )

      Repo.delete_all(from n in Node, where: n.id == ^work_item.adapter_id)
      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end)

    adapter = Repo.get!(Node, work_item.adapter_id)

    # The scope of a request under a key of the work item's adapter.
    key = %AccessKey{node_id: adapter.id, organisation_id: nil, workspace_id: nil, node: adapter}
    %{work_item: work_item, key_scope: %Scope{access_key: key}}
  end

  defp event(kind, subject, state \\ :open, time \\ ~U[2026-12-01 09:30:00.000000Z]) do
    %{
      time: time,
      kind: kind,
      key: "9a8b7c6d5e4f",
      state: state,
      summary: "The checks of the base fail.",
      subject: subject,
      comment: nil,
      url: nil
    }
  end

  defp at_once(key_scope, event) do
    sides = sides(6)
    results = together(for _n <- 1..sides, do: fn -> Facts.report(key_scope, event) end)
    assert results == List.duplicate({:ok, :accepted}, sides)
  end

  test "events of one key at once about a place keep one record", ctx do
    ref =
      Repo.one!(
        from c in Collection,
          where: c.adapter_id == ^ctx.work_item.adapter_id,
          select: c.external_ref
      )

    at_once(ctx.key_scope, event("change.base_failed", {:collection, ref}))
    assert [%Fact{state: :open, collection_id: id}] = Repo.all(Fact)
    assert is_binary(id)
  end

  test "events of one key at once about a work item keep one record", ctx do
    at_once(ctx.key_scope, event("case.replied", {:work_item, ctx.work_item.public_id}))

    assert [%Fact{state: :open}] =
             Repo.all(from f in Fact, where: f.work_item_id == ^ctx.work_item.id)
  end

  # A change request of the work item at the adapter's collection, and its subject.
  defp change_request(ctx) do
    row =
      change_request_fixture(ctx.work_item,
        adapter_id: ctx.work_item.adapter_id,
        collection: "R_1001",
        external_ref: "34"
      )

    Repo.update_all(from(c in Collection, where: c.adapter_id == ^ctx.work_item.adapter_id),
      set: [external_ref: "R_1001"]
    )

    {row, {:change_ref, "R_1001", "34"}}
  end

  test "an event of a work item, and one of a change request, wait for the work item's row",
       ctx do
    {_row, subject} = change_request(ctx)
    id = ctx.work_item.id

    for event <- [
          event("case.replied", {:work_item, ctx.work_item.public_id}),
          event("change.conflicted", subject)
        ] do
      # A lock that a record's key to the work item does not wait for, so only the
      # event's hold of the row does.
      {held, holder} =
        hold(fn ->
          Repo.one!(from w in WorkItem, where: w.id == ^id, select: w.id, lock: "FOR KEY SHARE")
        end)

      report = start(fn -> Facts.report(ctx.key_scope, event) end)
      await_blocked(report.backend, holder)
      commit(held)
      assert {:ok, :accepted} = Task.await(report.task, 15_000)
    end

    assert length(Repo.all(from f in Fact, where: f.work_item_id == ^id)) == 2
  end

  test "two events of failed checks at once leave the checks of the later one", ctx do
    {row, subject} = change_request(ctx)
    first = event("change.checks_failed", subject)
    later = event("change.checks_failed", subject, :open, ~U[2026-12-01 09:31:00.000000Z])

    results =
      together([
        fn -> Facts.report(ctx.key_scope, Map.put(first, :failed_checks, [%{"name" => "a"}])) end,
        fn -> Facts.report(ctx.key_scope, Map.put(later, :failed_checks, [%{"name" => "b"}])) end
      ])

    assert results == [{:ok, :accepted}, {:ok, :accepted}]

    assert [{:open, [%{"name" => "b"}]}] =
             Repo.all(
               from f in Fact,
                 where: f.change_request_id == ^row.id,
                 select: {f.state, f.failed_checks}
             )
  end

  test "a close and its end at once leave the change request and its record agreeing", ctx do
    {row, subject} = change_request(ctx)
    later = ~U[2026-12-01 09:31:00.000000Z]

    results =
      together([
        fn -> Facts.report(ctx.key_scope, event("change.closed", subject)) end,
        fn -> Facts.report(ctx.key_scope, event("change.closed", subject, :cleared, later)) end
      ])

    assert results == [{:ok, :accepted}, {:ok, :accepted}]

    # The end came first and found no record, or came second and opened it again.
    [fact] = Repo.all(from f in Fact, where: f.change_request_id == ^row.id)
    state = Repo.get!(ChangeRequest, row.id).state
    assert {fact.state, state} in [{:open, :closed}, {:cleared, :open}]
  end
end

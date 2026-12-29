defmodule Apiary.Dispatches.HeldWorkItemRacesTest do
  # A member takes a work item while a claim looks at its run (`Apiary.Dispatches.claim/5`),
  # each on a separate connection, outside the SQL sandbox, so each commits and each waits
  # on the other's locks as it would in production. A take locks the work item, then its
  # waiting runs, and gives the work item to the member. Not async: what these tests commit
  # is visible to every other test while they run, and they delete it again before they end;
  # the adapters and the keys' public halves, which outlive an organisation, by what they
  # made.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [walk_resolved!: 2, workspace_gateway!: 1]
  import Apiary.MemberRunsFixtures, only: [with_member!: 2]
  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.Connection
  alias Apiary.Dispatches.{DispatchRun, MemberRun, WritePlace}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    started = database_now()
    %{scope: scope} = sign_up()
    gateway = workspace_gateway!(scope)
    work_item = work_item_fixture(scope)
    key = enrolled_key_fixture(scope, pool_fixture(scope))

    public_keys =
      Repo.all(from k in AccessKey, where: k.node_id == ^gateway.id, select: k.public_key) ++
        [key.pair.public_key]

    # Before the clean up of `setup_races`: the organisation, then what outlives it, the
    # work item's adapter, the keys' public halves and the entries the adapter's key left
    # in the instance's trail.
    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      adapter = work_item.adapter_id
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      adapter_keys = Repo.all(from k in AccessKey, where: k.node_id == ^adapter, select: k.key_id)
      Repo.delete_all(from p in PublicKey, where: p.key_id in ^adapter_keys)
      Repo.delete_all(from p in PublicKey, where: p.public_key in ^public_keys)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^adapter)
      Repo.delete_all(from k in AccessKey, where: k.node_id == ^adapter)
      Repo.delete_all(from c in EnrolmentCode, where: c.node_id == ^adapter)
      Repo.delete_all(from n in Node, where: n.id == ^adapter)

      Repo.delete_all(
        from e in Apiary.Audit.Entry,
          where: e.organisation_id == ^Apiary.Edition.instance_organisation_id(),
          where: e.inserted_at >= ^started
      )

      Sandbox.checkin(Repo)
    end)

    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    walk_resolved!(run, access_level: :write)
    %{scope: scope, work_item: work_item, run: run, key: key.access_key}
  end

  # A take, up to its commit: the state of the work item's run, read once it is locked.
  defp take(ctx) do
    Repo.one!(from w in WorkItem, where: w.id == ^ctx.work_item.id, lock: "FOR UPDATE")
    run = Repo.one!(from r in DispatchRun, where: r.id == ^ctx.run.id, lock: "FOR UPDATE")
    with_member!(ctx.work_item, ctx.scope.user)
    run.state
  end

  defp claim(ctx), do: Dispatches.claim(ctx.key, Dispatches.now())
  defp stored(%{run: run}), do: Repo.get!(DispatchRun, run.id)

  test "a claim while a take is open passes the run without waiting", ctx do
    {held, held_backend} = hold(fn -> take(ctx) end)
    assert held.result == :waiting

    claim = start(fn -> claim(ctx) end)
    refute_blocked(claim.backend, held_backend)
    assert Task.await(claim.task, 15_000) == {:ok, :none}

    commit(held)
    assert claim(ctx) == {:ok, :none}
    assert %DispatchRun{state: :waiting} = stored(ctx)
  end

  test "a take while a claim is open waits, and finds the run claimed", ctx do
    {held, held_backend} = hold(fn -> claim(ctx) end)
    assert {:ok, %{run: %DispatchRun{}}} = held.result

    take = start(fn -> Repo.transact(fn -> {:ok, take(ctx)} end) end)
    await_blocked(take.backend, held_backend)
    commit(held)
    assert Task.await(take.task, 15_000) == {:ok, :claimed}
  end

  test "a claim that picked the run before the member got the work item leaves it waiting",
       ctx do
    # Another transaction holds the row of the run's place, so the claim waits after it
    # picked the run and before it reads the work item.
    [place] = WritePlace.of_run(ctx.run)

    {held, held_backend} =
      hold(fn ->
        Repo.insert_all(WritePlace, [
          %{
            id: Ecto.UUID.generate(),
            organisation_id: ctx.run.organisation_id,
            collection: place.collection,
            path: place.path
          }
        ])
      end)

    claim = start(fn -> claim(ctx) end)
    await_blocked(claim.backend, held_backend)
    with_member!(ctx.work_item, ctx.scope.user)
    commit(held)

    assert Task.await(claim.task, 15_000) == {:ok, :none}
    assert %DispatchRun{state: :waiting} = stored(ctx)
  end

  # The take of the scope's person as their request makes it. The key only marks the run.
  defp take_as(ctx, scope) do
    MemberRun.take(scope, ctx.work_item, ctx.key, %{
      runtime: "claude",
      address: nil,
      cancel_run: nil
    })
  end

  test "a second take of the same member waits, and gets the run of the first", ctx do
    {held, held_backend} = hold(fn -> take_as(ctx, ctx.scope) end)
    assert {:ok, %{run: %{id: id, member_since: since}}} = held.result

    second = start(fn -> take_as(ctx, ctx.scope) end)
    await_blocked(second.backend, held_backend)
    commit(held)

    assert {:ok, %{run: %{id: ^id, member_since: ^since}, waits_for: nil}} =
             Task.await(second.task, 15_000)
  end

  test "a take while another member's is open waits, and is refused", ctx do
    %{scope: other} = member(ctx.scope)
    {held, held_backend} = hold(fn -> take_as(ctx, ctx.scope) end)
    assert {:ok, %{run: %{}}} = held.result

    second = start(fn -> take_as(ctx, other) end)
    await_blocked(second.backend, held_backend)
    commit(held)

    assert {:error, {:work_item_taken, %WorkItem{member_id: id}}} =
             Task.await(second.task, 15_000)

    assert id == ctx.scope.user.id
  end

  test "a take while a claim is open waits, and names the machine's run", ctx do
    {held, held_backend} = hold(fn -> claim(ctx) end)
    assert {:ok, %{run: %DispatchRun{run_id: run_id}}} = held.result

    second = start(fn -> take_as(ctx, ctx.scope) end)
    await_blocked(second.backend, held_backend)
    commit(held)

    assert Task.await(second.task, 15_000) == {:error, {:run_active, run_id}}
    assert Repo.get!(WorkItem, ctx.work_item.id).member_id == nil
  end
end

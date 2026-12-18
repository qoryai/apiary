defmodule Apiary.Dispatches.OneRunPerPlaceRacesTest do
  # Two claims of two pools at once, each picking a run that writes one place
  # (`Apiary.Dispatches.claim/5`, `Apiary.Dispatches.WritePlace.take/1`), each on a separate
  # connection, outside the SQL sandbox, so each commits and each waits on the other's locks
  # as it would in production. Not async: what these tests commit is visible to every other
  # test while they run, and they delete it again before they end; the adapters and the
  # keys' public halves, which outlive an organisation, by what they made.
  #
  # The rule under test: the second claim does not see the first claim's run as claimed
  # until the first commits, so only the place's lock stops it; it passes its run without
  # waiting on the first, and the run stays waiting.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [walk_resolved!: 2, workspace_gateway!: 1]
  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.Connection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    started = database_now()
    %{scope: scope} = sign_up()
    gateway = workspace_gateway!(scope)
    work_item = work_item_fixture(scope)
    keys = for _pool <- 1..2, do: enrolled_key_fixture(scope, pool_fixture(scope))

    public_keys =
      Repo.all(from k in AccessKey, where: k.node_id == ^gateway.id, select: k.public_key) ++
        Enum.map(keys, & &1.pair.public_key)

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

    %{work_item: work_item, keys: Enum.map(keys, & &1.access_key)}
  end

  # A run of take in `take_in` of the work item that writes its place.
  defp queue!(work_item, take_in) do
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, take_in) end)
    walk_resolved!(run, access_level: :write)
    run
  end

  test "of two pools, the second while the first is open after it took a place's run: the second passes the place's other run without waiting, and the run stays waiting",
       ctx do
    [first, second] = ctx.keys
    taken = queue!(ctx.work_item, 1)
    waiting = queue!(ctx.work_item, 2)

    # The first claim took the work item's first run, and has not committed.
    {held, held_backend} = hold(fn -> Dispatches.claim(first, Dispatches.now()) end)
    assert {:ok, %{run: %DispatchRun{id: id}}} = held.result
    assert id == taken.id

    claim = start(fn -> Dispatches.claim(second, Dispatches.now()) end)
    refute_blocked(claim.backend, held_backend)
    assert Task.await(claim.task, 15_000) == {:ok, :none}
    assert %DispatchRun{state: :waiting, end_cause: nil} = Repo.get!(DispatchRun, waiting.id)

    commit(held)

    # Once the first commits, a claim reads its run as claimed and passes the other.
    assert Dispatches.claim(second, Dispatches.now()) == {:ok, :none}
    assert %DispatchRun{state: :waiting, end_cause: nil} = Repo.get!(DispatchRun, waiting.id)
    assert Repo.get!(DispatchRun, taken.id).state == :claimed
  end
end

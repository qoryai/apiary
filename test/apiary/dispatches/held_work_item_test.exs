defmodule Apiary.Dispatches.HeldWorkItemTest do
  # While a member has a work item (`Apiary.WorkItems.WorkItem.with_member?/1`), no claim
  # takes a run of it (`Apiary.Dispatches.claim/5`), of the workspace's pool or of the
  # instance's: its run stays waiting, no run waits behind it, and a claim takes it once no
  # member has the work item. A take and a claim at once: `HeldWorkItemRacesTest`. Not
  # async: the instance has one pool and one gateway in use.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [walk_resolved!: 2, walked_claim: 2, workspace_gateway!: 1]

  import Apiary.MemberRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Waiting

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  defp workspace_key!(scope) do
    workspace_gateway!(scope)
    enrolled_key_fixture(scope, pool_fixture(scope)).access_key
  end

  defp instance_key! do
    installed_key_fixture(instance_gateway_fixture())
    installed_key_fixture(instance_pool_fixture()).access_key
  end

  # A run that writes its place, of a fresh work item: `{work_item, run}`.
  defp queued!(scope) do
    work_item = work_item_fixture(scope)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    walk_resolved!(run, access_level: :write)
    {work_item, run}
  end

  defp claim(key), do: walked_claim(key, Dispatches.now())
  defp stored(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)

  for pool <- [:workspace, :instance] do
    test "the #{pool}'s pool passes its run, takes the next, and takes it once it is free",
         %{scope: scope} do
      key = if unquote(pool) == :workspace, do: workspace_key!(scope), else: instance_key!()
      {work_item, held} = queued!(scope)
      {_other, next} = queued!(scope)
      before = stored(held)
      work_item = with_member!(work_item, scope.user)

      assert {:ok, %{run: %{id: id}}} = claim(key)
      assert id == next.id
      assert claim(key) == {:ok, :none}
      assert stored(held) == before

      Repo.update!(Ecto.Changeset.change(work_item, member_id: nil, member_since: nil))
      assert {:ok, %{run: %{id: id}}} = claim(key)
      assert id == held.id
    end
  end

  test "a deleted account has no work item, also with the time of the take left", ctx do
    key = workspace_key!(ctx.scope)
    {work_item, held} = queued!(ctx.scope)
    work_item = with_member!(work_item, ctx.scope.user)
    Repo.update!(Ecto.Changeset.change(work_item, member_id: nil))

    assert {:ok, %{run: %{id: id}}} = claim(key)
    assert id == held.id
  end

  test "its waiting run is not counted before another run", %{scope: scope} do
    _key = workspace_key!(scope)
    {work_item, _held} = queued!(scope)
    {_other, next} = queued!(scope)

    assert Waiting.reason(stored(next)) == {:behind, 1}
    with_member!(work_item, scope.user)
    assert {:pool, _name} = Waiting.reason(stored(next))
  end

  test "the run that a member has keeps a machine's run of another work item off its place",
       %{scope: scope} do
    key = workspace_key!(scope)
    %{dispatch_run: held} = member_run_fixture(scope)
    walk_resolved!(held, access_level: :write)
    {_other, waiting} = queued!(scope)

    # Both write the change request that they name.
    change =
      Apiary.DeliveryFixtures.seen_change_request_fixture(scope.organisation.id,
        write_path: "sale-price"
      )

    {2, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id in ^[held.id, waiting.id]),
        set: [named_change_request_id: change.id]
      )

    assert {:ok, :ok} =
             Repo.transact(fn -> {:ok, Dispatches.WritePlace.take(stored(held))} end)

    assert claim(key) == {:ok, :none}
    assert stored(waiting).state == :waiting
  end
end

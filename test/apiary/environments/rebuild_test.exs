defmodule Apiary.Environments.RebuildTest do
  # A member's Rebuild of a target's environment (`Apiary.Environments.rebuild/2`): it
  # marks stale each record of the target's named collections that is not stale yet, with
  # an image or not, for each live node pool of the target's workspace, and answers how
  # many it marked; it queues no run. A stale image is given to no run, so the next claim of
  # the pool gives a run of the target the build again. One audit entry about the target
  # with how many it marked, none when it marked none; every member may, and a target
  # that names no environment there, a workspace without a pool, and a target of another
  # workspace are not found.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [registry_image: 2, target_work_item!: 2, walked_claim: 2, workspace_gateway!: 1]

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record

  @moduletag needs: :factory

  @system "code.example.com"
  @path "acme/shop"

  # Two node pools, then a target of the workspace and a collection assigned there with it
  # and the `environment_ref` `env-1`, made after the pools.
  setup do
    %{scope: scope} = sign_up_fixture()
    _gateway = workspace_gateway!(scope)
    mac = pool_fixture(scope, name: "mac-pool")
    linux = pool_fixture(scope, name: "linux-pool")
    shop = shop_collection(scope)

    %{scope: scope, mac: mac, linux: linux, shop: shop, target: target(scope)}
  end

  defp shop_collection(scope, attrs \\ []) do
    collection_fixture(
      scope,
      Keyword.merge(
        [
          external_ref: "SHOP",
          target_system: @system,
          target_path: @path,
          environment_ref: "env-1"
        ],
        attrs
      )
    )
  end

  defp target(scope) do
    Apiary.NodesFixtures.address_target!(
      scope.organisation.id,
      scope.workspace.id,
      @system,
      @path
    )
  end

  # The record of `collection` for `pool`, in the pool's workspace, with an image built
  # for the target from the collection's `environment_ref`, under the registry's place of
  # the organisation; `attrs` change it.
  defp recorded!(scope, pool, collection, attrs \\ []) do
    now = DateTime.utc_now()

    Repo.insert!(
      struct!(
        %Record{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          pool_id: pool.id,
          source_collection_id: collection.id,
          image: registry_image(scope.organisation.id, String.duplicate("3b9d", 16)),
          size: 734_003_200,
          commit: String.duplicate("4e1c9b0a", 5),
          built_at: now,
          reported_ref: collection.environment_ref,
          built_ref: collection.environment_ref,
          built_target_system: @system,
          built_target_path: @path,
          built_queued_at: now
        },
        attrs
      )
    )
  end

  # The record of `collection` for `pool` that keeps no build, as a claim makes it.
  defp bare!(scope, pool, collection) do
    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      pool_id: pool.id,
      source_collection_id: collection.id
    })
  end

  # The pools whose record of `collection` is stale, by id.
  defp stale(collection) do
    Repo.all(
      from r in Record,
        where: r.source_collection_id == ^collection.id and not is_nil(r.stale_at),
        order_by: r.pool_id,
        select: r.pool_id
    )
  end

  defp runs, do: Repo.aggregate(DispatchRun, :count)

  defp entries(target) do
    Repo.all(
      from e in Entry,
        where: e.action == "target.rebuild_environment" and e.subject_id == ^target.id,
        order_by: [asc: e.inserted_at, asc: e.id]
    )
  end

  defp sorted(pools), do: pools |> Enum.map(& &1.id) |> Enum.sort()

  @tag needs: [:factory, :registry]
  test "marks stale the record with an image of each node pool, answers how many, and queues no run",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    for pool <- [mac, linux], do: recorded!(scope, pool, shop)
    before = runs()

    assert Environments.rebuild(scope, target) == {:ok, 2}

    assert stale(shop) == sorted([mac, linux])

    # The image stays on the record: it is stale, not cleared.
    for pool <- [mac, linux] do
      assert %Record{image: image, stale_at: %DateTime{}} = Environments.fetch(pool.id, shop.id)
      assert is_binary(image)
    end

    assert runs() == before
  end

  @tag needs: [:factory, :registry]
  test "marks a record with no image too, and leaves out a record already stale and a deleted pool's record",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    gone = pool_fixture(scope, name: "gone-pool")
    _mac = recorded!(scope, mac, shop)
    _none = bare!(scope, linux, shop)
    _gone = recorded!(scope, gone, shop)
    {:ok, _deleted} = Apiary.Nodes.delete_node(scope, gone)

    assert Environments.rebuild(scope, target) == {:ok, 2}
    assert stale(shop) == Enum.sort([mac.id, linux.id])

    # With no run building, a second Rebuild marks nothing, and the record keeps the time
    # it was marked.
    %Record{stale_at: marked_at} = Environments.fetch(mac.id, shop.id)
    assert Environments.rebuild(scope, target) == {:ok, 0}
    assert %Record{stale_at: ^marked_at} = Environments.fetch(mac.id, shop.id)
    assert stale(shop) == Enum.sort([mac.id, linux.id])
  end

  @tag needs: [:factory, :registry]
  test "leaves one audit entry about the target, with how many it marked, and none when it marked none",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    for pool <- [mac, linux], do: recorded!(scope, pool, shop)
    {:ok, 2} = Environments.rebuild(scope, target)

    assert [entry] = entries(target)
    assert entry.subject_kind == "target"
    assert entry.workspace_id == scope.workspace.id
    assert entry.details == %{"count" => 2}

    assert Environments.rebuild(scope, target) == {:ok, 0}
    assert [^entry] = entries(target)
  end

  @tag needs: [:factory, :registry]
  test "with no image recorded it marks none, answers 0, and writes no audit entry and no run",
       %{scope: scope, shop: shop, target: target} do
    before = runs()

    assert Environments.rebuild(scope, target) == {:ok, 0}
    assert stale(shop) == []
    assert entries(target) == []
    assert runs() == before
  end

  @tag needs: [:factory, :registry]
  test "a stale image is given to no run, and a claim of the pool gives the target's next run the build",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    %Record{image: image} = recorded!(scope, mac, shop)
    assert Environments.image_for(mac, %{system: @system, path: @path}) == image

    assert Environments.rebuild(scope, target) == {:ok, 1}
    assert Environments.image_for(mac, %{system: @system, path: @path}) == nil

    work_item = target_work_item!(scope, shop)
    %{access_key: key} = enrolled_key_fixture(scope, mac)

    assert {:ok, %{run: %DispatchRun{work_item_id: work_item_id} = claimed}} =
             walked_claim(key, Dispatches.now())

    assert work_item_id == work_item.id
    assert DispatchRun.builds?(claimed)

    assert %DispatchRun{
             source_collection_id: source_id,
             pool_id: pool_id,
             environment_ref: "env-1"
           } = claimed

    assert {source_id, pool_id} == {shop.id, mac.id}

    # The claim leaves the stale record as it is: the build's report replaces it.
    assert %Record{image: ^image, stale_at: %DateTime{}} = Environments.fetch(mac.id, shop.id)
  end

  @tag needs: [:factory, :registry]
  test "marks the records of each collection of the target that names an environment, and leaves out the others",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    second = shop_collection(scope, external_ref: "SHOP2", environment_ref: "env-9")
    none = shop_collection(scope, external_ref: "SHOP3", environment_ref: nil)
    other = workspace_fixture(scope.organisation)
    elsewhere = shop_collection(scope, external_ref: "SHOP4", workspace_id: other.id)

    ended =
      shop_collection(scope, external_ref: "SHOP5")
      |> Ecto.Changeset.change(ended_at: DateTime.utc_now(), ended_reason: :disconnected)
      |> Repo.update!()

    for collection <- [shop, second, none, elsewhere, ended],
        pool <- [mac, linux],
        do: recorded!(scope, pool, collection, reported_ref: "env-1", built_ref: "env-1")

    assert Environments.rebuild(scope, target) == {:ok, 4}
    assert stale(shop) == sorted([mac, linux])
    assert stale(second) == sorted([mac, linux])

    for left_out <- [none, elsewhere, ended], do: assert(stale(left_out) == [])
  end

  @tag needs: [:factory, :registry]
  test "every member may", %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    for pool <- [mac, linux], do: recorded!(scope, pool, shop)
    %{scope: member} = member_fixture(scope, :member)
    assert Environments.rebuild(member, target) == {:ok, 2}
  end

  test "a person no longer a member is refused, and nothing is marked",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    recorded!(scope, mac, shop)
    %{scope: member, membership: membership} = member_fixture(scope, :member)
    {:ok, _removed} = Apiary.Organisations.remove_member(scope, membership.id)

    assert {:error, _refused} = Environments.rebuild(member, target)
    assert stale(shop) == []
    assert entries(target) == []
  end

  test "not found: a target whose collections name no environment, or none assigned to its workspace",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    recorded!(scope, mac, shop)
    shop |> Ecto.Changeset.change(environment_ref: nil) |> Repo.update!()
    assert Environments.rebuild(scope, target) == {:error, :not_found}

    shop |> Ecto.Changeset.change(environment_ref: "env-1", workspace_id: nil) |> Repo.update!()
    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert stale(shop) == []
    assert entries(target) == []
  end

  test "not found: a workspace without a node pool", %{scope: scope, mac: mac, linux: linux} do
    for pool <- [mac, linux], do: {:ok, _deleted} = Apiary.Nodes.delete_node(scope, pool)
    assert Environments.rebuild(scope, target(scope)) == {:error, :not_found}
  end

  test "not found: a workspace whose domain has no prebuilt images, and the target's page shows none",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    recorded!(scope, mac, shop)
    scope = with_domain(scope, "example")
    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert stale(shop) == []
    assert entries(target) == []
    assert Environments.section(scope, target) == nil
  end

  test "not found: a target of another workspace, or of another organisation",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    recorded!(scope, mac, shop)
    second = workspace_fixture(scope.organisation)
    owner_there = %{scope | workspace: second}
    assert Environments.rebuild(owner_there, target) == {:error, :not_found}

    %{scope: other} = sign_up_fixture()
    assert Environments.rebuild(other, target) == {:error, :not_found}

    assert stale(shop) == []
    assert entries(target) == []
  end

  test "the action: members, the feature factory, asked of the workspace, audited" do
    assert %Apiary.Access.Action{
             feature: :factory,
             roles: [:owner, :admin, :member],
             audited: true,
             asked_of: :workspace,
             what: "rebuild the environment of a target"
           } = Apiary.Access.action(:"target.rebuild_environment")
  end
end

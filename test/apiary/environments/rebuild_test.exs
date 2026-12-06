defmodule Apiary.Environments.RebuildTest do
  # A member's Rebuild of a target's environment (`Apiary.Environments.rebuild/2`): it
  # marks stale each record of the target's named collections that is not stale yet, with
  # an image or not, of every CPU architecture, whichever node pool built it, and answers
  # how many it marked; it queues no run. A stale image is given to no run, so the next
  # claim of a pool of that architecture gives a run of the target the build again. One
  # audit entry about the target with how many it marked, none when it marked none; every
  # member may. The instance's pool serves a workspace that has no pool, so Rebuild marks
  # there too; a target that names no environment there, a workspace no live pool serves,
  # and a target of another workspace are not found. Not async: tests make the instance's
  # pool, and the instance has one in use at most.
  use Apiary.DataCase, async: false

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

  # The record of `collection` for the CPU architecture `arch`, in the scope's workspace,
  # with an image built for the target from the collection's `environment_ref`, under the
  # registry's place of the organisation; `attrs` change it.
  defp recorded!(scope, arch, collection, attrs \\ []) do
    now = DateTime.utc_now()

    Repo.insert!(
      struct!(
        %Record{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          arch: arch,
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

  # The record of `collection` for `arch` that keeps no build, as a claim makes it.
  defp bare!(scope, arch, collection) do
    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      arch: arch,
      source_collection_id: collection.id
    })
  end

  # The architectures whose record of `collection` is stale, in order.
  defp stale(collection) do
    Repo.all(
      from r in Record,
        where: r.source_collection_id == ^collection.id and not is_nil(r.stale_at),
        order_by: r.arch,
        select: r.arch
    )
  end

  defp runs, do: Repo.aggregate(DispatchRun, :count)

  # The image of the target a run on amd64 starts in.
  defp image_for(scope),
    do: Environments.image_for("amd64", scope.workspace.id, %{system: @system, path: @path})

  defp entries(target) do
    Repo.all(
      from e in Entry,
        where: e.action == "target.rebuild_environment" and e.subject_id == ^target.id,
        order_by: [asc: e.inserted_at, asc: e.id]
    )
  end

  @arches ["amd64", "arm64"]

  @tag needs: [:factory, :registry]
  test "marks stale the record with an image of each architecture, answers how many, and queues no run",
       %{scope: scope, shop: shop, target: target} do
    for arch <- @arches, do: recorded!(scope, arch, shop)
    before = runs()

    assert Environments.rebuild(scope, target) == {:ok, 2}

    assert stale(shop) == @arches

    # The image stays on the record: it is stale, not cleared.
    for arch <- @arches do
      assert %Record{image: image, stale_at: %DateTime{}} = Environments.fetch(shop.id, arch)
      assert is_binary(image)
    end

    assert runs() == before
  end

  @tag needs: [:factory, :registry]
  test "marks a record with no image too, and leaves out a record already stale",
       %{scope: scope, shop: shop, target: target} do
    _built = recorded!(scope, "amd64", shop)
    _none = bare!(scope, "arm64", shop)

    assert Environments.rebuild(scope, target) == {:ok, 2}
    assert stale(shop) == @arches

    # With no run building, a second Rebuild marks nothing, and the record keeps the time
    # it was marked.
    %Record{stale_at: marked_at} = Environments.fetch(shop.id, "amd64")
    assert Environments.rebuild(scope, target) == {:ok, 0}
    assert %Record{stale_at: ^marked_at} = Environments.fetch(shop.id, "amd64")
    assert stale(shop) == @arches
  end

  @tag needs: [:factory, :registry]
  test "marks the record of every architecture, the one a build by the instance's pool made too",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    # With no pool of the workspace, the instance's pool takes the target's run and
    # builds for the default machine type's architecture.
    for pool <- [mac, linux], do: {:ok, _deleted} = Apiary.Nodes.delete_node(scope, pool)
    gateway = instance_gateway_fixture()
    installed_key_fixture(gateway, allow_secrets: true)
    instance_pool = instance_pool_fixture()
    %{access_key: key} = installed_key_fixture(instance_pool)
    work_item = target_work_item!(scope, shop)

    assert {:ok, %{run: %DispatchRun{work_item_id: work_item_id} = builder}} =
             walked_claim(key, Dispatches.now())

    assert work_item_id == work_item.id
    assert DispatchRun.builds?(builder)
    assert {builder.pool_id, builder.environment_arch} == {instance_pool.id, "amd64"}

    {:ok, :ok} =
      Repo.transact(fn ->
        {:ok,
         Environments.record_build(
           Repo.get!(DispatchRun, builder.id),
           %{
             image: registry_image(scope.organisation.id, String.duplicate("4c", 32)),
             size: 1_048_576,
             commit: "4b7d0a3f",
             environment_ref: "env-1"
           },
           %{system: @system, path: @path},
           DateTime.utc_now()
         )}
      end)

    # The workspace has a pool again, and an arm64 build of the target.
    _pool = pool_fixture(scope, name: "arm-pool")
    recorded!(scope, "arm64", shop)

    assert Environments.rebuild(scope, target) == {:ok, 2}
    assert stale(shop) == @arches
    assert %Record{image: image, stale_at: %DateTime{}} = Environments.fetch(shop.id, "amd64")
    assert is_binary(image)
  end

  @tag needs: [:factory, :registry]
  test "leaves one audit entry about the target, with how many it marked, and none when it marked none",
       %{scope: scope, shop: shop, target: target} do
    for arch <- @arches, do: recorded!(scope, arch, shop)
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
  test "a stale image is given to no run, and a claim of a pool of the architecture gives the target's next run the build",
       %{scope: scope, mac: mac, shop: shop, target: target} do
    %Record{image: image} = recorded!(scope, "amd64", shop)
    assert image_for(scope) == image

    assert Environments.rebuild(scope, target) == {:ok, 1}
    assert image_for(scope) == nil

    work_item = target_work_item!(scope, shop)
    %{access_key: key} = enrolled_key_fixture(scope, mac)

    assert {:ok, %{run: %DispatchRun{work_item_id: work_item_id} = claimed}} =
             walked_claim(key, Dispatches.now())

    assert work_item_id == work_item.id
    assert DispatchRun.builds?(claimed)

    assert %DispatchRun{
             source_collection_id: source_id,
             pool_id: pool_id,
             environment_ref: "env-1",
             environment_arch: "amd64"
           } = claimed

    assert {source_id, pool_id} == {shop.id, mac.id}

    # The claim leaves the stale record as it is: the build's report replaces it.
    assert %Record{image: ^image, stale_at: %DateTime{}} = Environments.fetch(shop.id, "amd64")
  end

  @tag needs: [:factory, :registry]
  test "marks the records of each collection of the target that names an environment, and leaves out the others",
       %{scope: scope, shop: shop, target: target} do
    second = shop_collection(scope, external_ref: "SHOP2", environment_ref: "env-9")
    none = shop_collection(scope, external_ref: "SHOP3", environment_ref: nil)
    other = workspace_fixture(scope.organisation)
    elsewhere = shop_collection(scope, external_ref: "SHOP4", workspace_id: other.id)

    ended =
      shop_collection(scope, external_ref: "SHOP5")
      |> Ecto.Changeset.change(ended_at: DateTime.utc_now(), ended_reason: :disconnected)
      |> Repo.update!()

    for collection <- [shop, second, none, elsewhere, ended],
        arch <- @arches,
        do: recorded!(scope, arch, collection, reported_ref: "env-1", built_ref: "env-1")

    assert Environments.rebuild(scope, target) == {:ok, 4}
    assert stale(shop) == @arches
    assert stale(second) == @arches

    for left_out <- [none, elsewhere, ended], do: assert(stale(left_out) == [])
  end

  @tag needs: [:factory, :registry]
  test "every member may", %{scope: scope, shop: shop, target: target} do
    for arch <- @arches, do: recorded!(scope, arch, shop)
    %{scope: member} = member_fixture(scope, :member)
    assert Environments.rebuild(member, target) == {:ok, 2}
  end

  test "a person no longer a member is refused, and nothing is marked",
       %{scope: scope, shop: shop, target: target} do
    recorded!(scope, "amd64", shop)
    %{scope: member, membership: membership} = member_fixture(scope, :member)
    {:ok, _removed} = Apiary.Organisations.remove_member(scope, membership.id)

    assert {:error, _refused} = Environments.rebuild(member, target)
    assert stale(shop) == []
    assert entries(target) == []
  end

  test "not found: a target whose collections name no environment, or none assigned to its workspace",
       %{scope: scope, shop: shop, target: target} do
    recorded!(scope, "amd64", shop)
    shop |> Ecto.Changeset.change(environment_ref: nil) |> Repo.update!()
    assert Environments.rebuild(scope, target) == {:error, :not_found}

    shop |> Ecto.Changeset.change(environment_ref: "env-1", workspace_id: nil) |> Repo.update!()
    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert stale(shop) == []
    assert entries(target) == []
  end

  @tag needs: [:factory, :registry]
  test "a workspace with no pool that the instance's pool serves: marks the records, and the target's page shows the lines",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    for pool <- [mac, linux], do: {:ok, _deleted} = Apiary.Nodes.delete_node(scope, pool)
    _instance_pool = instance_pool_fixture()
    recorded!(scope, "amd64", shop)

    assert %{state: :pools, named: true, arches: [_ | _]} = Environments.section(scope, target)
    assert Environments.rebuild(scope, target) == {:ok, 1}
    assert stale(shop) == ["amd64"]
    assert [%Entry{details: %{"count" => 1}}] = entries(target)
  end

  test "not found: a workspace no live pool serves, neither one of its pools nor the instance's pool, and the target's page says so",
       %{scope: scope, mac: mac, linux: linux, shop: shop, target: target} do
    for pool <- [mac, linux], do: {:ok, _deleted} = Apiary.Nodes.delete_node(scope, pool)
    recorded!(scope, "amd64", shop)

    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert %{state: :no_pool} = Environments.section(scope, target)

    # A deleted pool of the instance serves no workspace.
    instance_pool_fixture()
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now())
    |> Repo.update!()

    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert %{state: :no_pool} = Environments.section(scope, target)
    assert stale(shop) == []
    assert entries(target) == []
  end

  test "not found: a workspace whose domain has no prebuilt images, and the target's page shows none",
       %{scope: scope, shop: shop, target: target} do
    recorded!(scope, "amd64", shop)
    scope = with_domain(scope, "example")
    assert Environments.rebuild(scope, target) == {:error, :not_found}
    assert stale(shop) == []
    assert entries(target) == []
    assert Environments.section(scope, target) == nil
  end

  test "not found: a target of another workspace, or of another organisation",
       %{scope: scope, shop: shop, target: target} do
    recorded!(scope, "amd64", shop)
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

defmodule Apiary.Environments.CollectionMovedTest do
  # A collection moved to another workspace takes none of its environment records with it
  # (`Apiary.Environments.forget_moved/2`): an assign to another workspace
  # (`Apiary.Adapters.Collections.assign_collections/5`) and a choice in set-up's chooser
  # (`Apiary.Adapters.Collections.choose/5`) delete them, and the next run of its target
  # in the new workspace builds the image. A record is kept per workspace, collection and
  # architecture: a record kept for another workspace, as a build that ends after the move
  # leaves one, gives no run an image (`Apiary.Environments.image_for/3`), and a Rebuild
  # marks only the records of the target's workspace.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [
      destination_image: 2,
      dispatched!: 1,
      registry_image: 2,
      target_work_item!: 2,
      walked_claim: 2,
      workspace_gateway!: 1
    ]

  import Apiary.RunEventsFixtures, only: [event_fixture: 4]

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, Dispatches, Environments, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections, Grant}
  alias Apiary.Dispatches.{Built, DispatchRun}
  alias Apiary.Environments.Record
  alias Apiary.Runs.Run

  # A build pushes to the registry, and a run is given only an image there.
  @moduletag needs: [:factory, :registry]

  @target %{system: "code.example.com", path: "acme/shop"}

  # Workspaces A, the sign-up's, and B of one organisation; a connection whose adapter
  # has targets; and SHOP, listed by it with the target, assigned to A, whose amd64
  # record keeps an image and an environment image built there from its
  # `environment_ref`.
  setup do
    %{scope: scope} = sign_up_fixture()
    b = workspace_fixture(scope.organisation, "Second")
    connectable = connectable_adapter_fixture()

    {1, _rows} =
      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^connectable.adapter.id),
        set: [targets: true]
      )

    {connection, _nonce} = connection_fixture(scope, connectable.adapter, :connected)
    {:ok, verified} = AccessKeys.fetch_for_verification(connectable.access_key.key_id)
    shop = list!(Scope.for_access_key(verified), connection)

    {:ok, 1} = Collections.assign_collections(scope, connection, [shop.id], scope.workspace)
    shop = Repo.reload!(shop)
    record = recorded!(scope, shop)

    %{
      scope: scope,
      b: b,
      b_scope: %{scope | workspace: b},
      connection: connection,
      shop: shop,
      record: record
    }
  end

  # Posts a part of a listing that names SHOP with the target and `env-1`.
  defp list!(key_scope, connection) do
    {:ok, :accepted} =
      Collections.post_listing(key_scope, %{
        time: DateTime.utc_now(:second),
        connection_id: connection.public_id,
        collections: [
          %{
            ref: "SHOP",
            url: "https://code.example.com/acme/shop",
            title: "shop",
            grant_ref: listing_grant(connection),
            target: %{collection: "SHOP", system: @target.system, path: @target.path},
            environment_ref: "env-1"
          }
        ],
        listing: %{
          id: "l-1",
          part: 1,
          started_at: ~U[2026-10-15 11:00:00Z],
          complete: false
        }
      })

    Repo.get_by!(Collection, connection_id: connection.id, external_ref: "SHOP")
  end

  # The amd64 record of `collection` in the scope's workspace, with an image and an
  # environment image built for the target from the collection's `environment_ref`.
  defp recorded!(scope, collection) do
    now = DateTime.utc_now()

    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      arch: "amd64",
      source_collection_id: collection.id,
      image: registry_image(scope.organisation.id, String.duplicate("3b9d", 16)),
      size: 734_003_200,
      commit: "4b7d0a3f",
      built_at: now,
      reported_ref: collection.environment_ref,
      built_ref: collection.environment_ref,
      built_target_system: @target.system,
      built_target_path: @target.path,
      built_queued_at: now,
      environment_image:
        "registry.example.com/acme/shop-env-base@sha256:" <> String.duplicate("8", 64)
    })
  end

  # `Apiary.Environments.claim_image/3` for a run on amd64, inside a transaction, as a
  # claim calls it.
  defp claim_image(work_item) do
    {:ok, answer} = Repo.transact(fn -> {:ok, Environments.claim_image("amd64", work_item)} end)
    answer
  end

  defp image_for(workspace), do: Environments.image_for("amd64", workspace.id, @target)

  # The amd64 record of `collection` kept for `workspace`, or nil.
  defp record_of(workspace, collection),
    do:
      Repo.get_by(Record,
        workspace_id: workspace.id,
        source_collection_id: collection.id,
        arch: "amd64"
      )

  # An image of the target under the registry's place of the organisation, `n` its digest.
  defp built_image(ctx, n), do: registry_image(ctx.scope.organisation.id, String.duplicate(n, 64))

  # Stores the build of `run` with the image `n` for the target, as its report does.
  defp store!(ctx, %DispatchRun{id: id}, n) do
    run = Repo.get!(DispatchRun, id)

    {:ok, :ok} =
      Repo.transact(fn ->
        {:ok,
         Environments.record_build(
           run,
           %{
             image: built_image(ctx, n),
             size: 1_048_576,
             commit: "4b7d0a3f",
             environment_ref: run.environment_ref
           },
           @target,
           DateTime.utc_now()
         )}
      end)
  end

  # The key of a fresh node pool of the scope's workspace, which claims through a gateway
  # of the workspace.
  defp pool_key!(scope) do
    _gateway = workspace_gateway!(scope)
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    key
  end

  # SHOP linked to `workspace` without the move's clean up, so the records of the
  # workspace it leaves stay.
  defp link!(ctx, workspace) do
    {1, _rows} =
      Repo.update_all(from(c in Collection, where: c.id == ^ctx.shop.id),
        set: [workspace_id: workspace.id]
      )

    :ok
  end

  defp grant(connection) do
    ref = listing_grant(connection)
    Repo.get_by!(Grant, connection_id: connection.id, grant_ref: ref, state: :live)
  end

  # In B, a run of the target is not given A's image: the answer for it is the build of
  # SHOP, and the claim of B's pool gives it that build: the run.
  defp builds_in_b!(ctx) do
    shop_id = ctx.shop.id
    key = pool_key!(ctx.b_scope)
    work_item = target_work_item!(ctx.b_scope, Repo.reload!(ctx.shop))

    assert image_for(ctx.b) == nil
    assert {:build, %Collection{id: ^shop_id}} = claim_image(work_item)

    assert {:ok, %{run: %DispatchRun{} = run, registered: %{configured_image: nil}}} =
             walked_claim(key, Dispatches.now())

    assert run.work_item_id == work_item.id
    assert DispatchRun.builds?(run)

    assert {run.workspace_id, run.source_collection_id, run.environment_arch} ==
             {ctx.b.id, shop_id, "amd64"}

    run
  end

  test "A serves the image of its record before the collection moves", ctx do
    assert image_for(ctx.scope.workspace) == ctx.record.image
  end

  test "an assign to another workspace deletes the collection's records, and a run of its target there builds",
       ctx do
    assert {:ok, 1} =
             Collections.assign_collections(ctx.scope, ctx.connection, [ctx.shop.id], ctx.b)

    assert Environments.for_collection(ctx.shop.id) == []
    builds_in_b!(ctx)
  end

  test "unticked in A's chooser and ticked in B's, the collection keeps no record, and a run of its target in B builds",
       ctx do
    grant = grant(ctx.connection)

    assert {:ok, 1} =
             Collections.choose(ctx.scope, grant, ctx.scope.workspace, :destinations, {:only, []})

    assert %Collection{workspace_id: nil} = Repo.reload!(ctx.shop)
    assert Environments.for_collection(ctx.shop.id) == []

    assert {:ok, 1} =
             Collections.choose(ctx.scope, grant, ctx.b, :destinations, {:only, [ctx.shop.id]})

    assert %Collection{workspace_id: b_id} = Repo.reload!(ctx.shop)
    assert b_id == ctx.b.id
    builds_in_b!(ctx)
  end

  test "a record kept for another workspace gives no run an image, and the build in the new workspace stores its image on a record of that workspace",
       ctx do
    :ok = link!(ctx, ctx.b)

    assert [%Record{id: id}] = Environments.for_collection(ctx.shop.id)
    assert id == ctx.record.id

    # B's claim gives the run the build, and its report stores the image on B's record.
    run = builds_in_b!(ctx)
    store!(ctx, run, "5")

    assert %Record{image: image} = record_of(ctx.b, ctx.shop)
    assert image == built_image(ctx, "5")
    assert image_for(ctx.b) == image
    assert record_of(ctx.scope.workspace, ctx.shop).image == ctx.record.image
  end

  test "a build stored after the move lands on the record of the workspace the collection left, and serves no run in the new one",
       ctx do
    # A has no image: A's claim gives the run the build.
    Repo.delete!(ctx.record)
    key = pool_key!(ctx.scope)
    _work_item = target_work_item!(ctx.scope, ctx.shop)
    assert {:ok, %{run: %DispatchRun{} = run}} = walked_claim(key, Dispatches.now())
    assert {run.workspace_id, DispatchRun.builds?(run)} == {ctx.scope.workspace.id, true}

    # SHOP moves to B while the run builds; its report comes after.
    assert {:ok, 1} =
             Collections.assign_collections(ctx.scope, ctx.connection, [ctx.shop.id], ctx.b)

    assert Environments.for_collection(ctx.shop.id) == []
    store!(ctx, run, "5")

    assert %Record{image: image} = record_of(ctx.scope.workspace, ctx.shop)
    assert image == built_image(ctx, "5")
    assert record_of(ctx.b, ctx.shop) == nil

    # B is given no image from A's record, and A's run that builds holds no run of B:
    # B's claim gives a run the build.
    _run = builds_in_b!(ctx)
  end

  test "a report the building run sends after the move is stored on the record of the workspace the collection left",
       ctx do
    # A has no image: A's claim gives the run the build, and its machine starts.
    Repo.delete!(ctx.record)
    key = pool_key!(ctx.scope)
    _work_item = target_work_item!(ctx.scope, ctx.shop)
    %{run: dispatch_run, registered: run} = dispatched!(key)

    assert {dispatch_run.workspace_id, DispatchRun.builds?(dispatch_run)} ==
             {ctx.scope.workspace.id, true}

    # SHOP moves to B while the run builds; its report comes after.
    assert {:ok, 1} =
             Collections.assign_collections(ctx.scope, ctx.connection, [ctx.shop.id], ctx.b)

    assert Environments.for_collection(ctx.shop.id) == []
    image = destination_image(run, String.duplicate("6", 64))

    event_fixture(run, 5, "run.built", %{
      "image" => image,
      "size" => 1_048_576,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => dispatch_run.environment_ref
    })

    assert Built.record(Repo.get!(Run, run.id)) == :recorded

    assert %Record{image: ^image, built_ref: built_ref} = record_of(ctx.scope.workspace, ctx.shop)
    assert built_ref == dispatch_run.environment_ref
    assert record_of(ctx.b, ctx.shop) == nil

    # B is given no image from A's record: B's claim gives a run the build.
    _run = builds_in_b!(ctx)
  end

  test "moved back, the first workspace is given its earlier image, never one built in the other workspace in between",
       ctx do
    :ok = link!(ctx, ctx.b)
    run = builds_in_b!(ctx)
    store!(ctx, run, "5")
    assert image_for(ctx.b) == built_image(ctx, "5")

    :ok = link!(ctx, ctx.scope.workspace)
    assert image_for(ctx.scope.workspace) == ctx.record.image
    assert image_for(ctx.b) == nil

    # A's claim gives a run of the target A's image.
    key = pool_key!(ctx.scope)
    work_item = target_work_item!(ctx.scope, Repo.reload!(ctx.shop))

    assert {:ok, %{run: %DispatchRun{} = taken, registered: %{configured_image: image}}} =
             walked_claim(key, Dispatches.now())

    assert {taken.work_item_id, image} == {work_item.id, ctx.record.image}
    refute DispatchRun.builds?(taken)
  end

  test "a Rebuild of the target in the new workspace marks only that workspace's records stale",
       ctx do
    :ok = link!(ctx, ctx.b)
    in_b = recorded!(ctx.b_scope, ctx.shop)
    _pool = pool_fixture(ctx.b_scope)

    target =
      address_target!(ctx.scope.organisation.id, ctx.b.id, @target.system, @target.path)

    assert Environments.rebuild(ctx.b_scope, target) == {:ok, 1}
    assert %Record{stale_at: %DateTime{}} = Repo.get!(Record, in_b.id)
    assert %Record{stale_at: nil} = Repo.get!(Record, ctx.record.id)
  end
end

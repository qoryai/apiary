defmodule Apiary.Environments.WithoutRegistryTest do
  # On an instance without a registry (`Apiary.Registry.configured?/0`), no claim gives a
  # run the build of its target's environment image, no run is held on a run that builds,
  # and an explore run starts in its pool's default image, whatever image a record has.
  # Not async: the features are the whole node's.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Environments}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record

  @moduletag needs: :factory

  setup {Apiary.DataCase, :without_registry}

  @target %{system: "code.example.com", path: "acme/shop"}

  # A pool that claims through a gateway, and a collection of the target with `env-1`.
  setup do
    %{scope: scope} = sign_up_fixture()
    place = handover_place_fixture(scope)

    collection =
      collection_fixture(scope, target_system: @target.system, target_path: @target.path)

    %{scope: scope, place: place, collection: collection}
  end

  # The runs of the queue given the build of the collection's environment.
  defp builds(ctx) do
    Repo.all(
      from d in DispatchRun,
        where: d.source_collection_id == ^ctx.collection.id,
        select: {d.state, d.environment_ref}
    )
  end

  defp records(ctx),
    do: Repo.all(from r in Record, where: r.source_collection_id == ^ctx.collection.id)

  defp explore!(ctx) do
    work_item =
      work_item_fixture(ctx.scope, %{target_system: @target.system, target_path: @target.path})

    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {work_item, run}
  end

  test "holds no run and gives no build: the claim takes the run, in the pool's default image",
       ctx do
    refute Apiary.Registry.configured?()
    {work_item, run} = explore!(ctx)

    refute Environments.holds?(ctx.scope.workspace.id)
    assert claim_image(work_item) == {:ok, nil}

    assert {:ok, %{run: taken, registered: registered}} =
             Apiary.DispatchedRunsFixtures.walked_claim(ctx.place.key, Dispatches.now())

    assert taken.id == run.id
    refute DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
    assert registered.configured_image == nil
    assert builds(ctx) == []
    assert records(ctx) == []
  end

  test "a run given the build while the registry was there holds no run of the target", ctx do
    {_work_item, first} = explore!(ctx)

    assert {:ok, %{run: %DispatchRun{id: id}}} =
             Apiary.DispatchedRunsFixtures.walked_claim(ctx.place.key, Dispatches.now())

    assert id == first.id
    :ok = give_build!(id, ctx.collection, ctx.place.pool)
    assert builds(ctx) == [{:claimed, "env-1"}]

    # A run of the target behind it is taken, in the pool's default image.
    {_work_item, run} = explore!(ctx)

    assert {:ok, %{run: taken, registered: registered}} =
             Apiary.DispatchedRunsFixtures.walked_claim(ctx.place.key, Dispatches.now())

    assert taken.id == run.id
    refute DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
    assert registered.configured_image == nil
    assert builds(ctx) == [{:claimed, "env-1"}]
  end

  # `Apiary.Environments.claim_image/3` for a run on amd64, inside a transaction, as a
  # claim calls it.
  defp claim_image(work_item) do
    {:ok, answer} = Repo.transact(fn -> {:ok, Environments.claim_image("amd64", work_item)} end)
    answer
  end

  # The amd64 record of the collection, with an image built for the target from `env-1`.
  defp recorded!(ctx) do
    now = DateTime.utc_now()

    Repo.insert!(%Record{
      organisation_id: ctx.scope.organisation.id,
      workspace_id: ctx.scope.workspace.id,
      arch: "amd64",
      source_collection_id: ctx.collection.id,
      image: "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("4", 64),
      size: 1_048_576,
      commit: "4b7d0a3f",
      built_at: now,
      reported_ref: "env-1",
      built_ref: "env-1",
      built_target_system: @target.system,
      built_target_path: @target.path,
      built_queued_at: now
    })
  end

  test "an image a record has is given to no run", ctx do
    recorded!(ctx)
    {work_item, _run} = explore!(ctx)
    assert Environments.image_for("amd64", ctx.scope.workspace.id, @target) == nil
    assert claim_image(work_item) == {:ok, nil}
  end

  test "a Rebuild is not found and marks nothing", ctx do
    %Record{id: id} = recorded!(ctx)

    target =
      Apiary.NodesFixtures.address_target!(
        ctx.scope.organisation.id,
        ctx.scope.workspace.id,
        @target.system,
        @target.path
      )

    assert Environments.rebuild(ctx.scope, target) == {:error, :not_found}
    assert builds(ctx) == []
    assert [%Record{id: ^id, stale_at: nil}] = records(ctx)
  end
end

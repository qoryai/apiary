defmodule Apiary.Runs.AttachImageTest do
  # The image an attach gives a run of the queue that its claim read
  # (`runs.configured_image`): read again through the registry's place of the run's
  # organisation, so a run claimed before that check with an image elsewhere starts in
  # the pool's default image. A run its claim gave no image is given the image recorded
  # for its target and the CPU architecture of the machine its claim answered.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.MachineTypesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Environments.Record
  alias Apiary.Runs.{Attach, Run}

  @moduletag needs: [:factory, :registry]

  @digest String.duplicate("4d", 32)
  @arm_digest String.duplicate("6e", 32)

  setup do
    %{scope: scope} = sign_up_fixture()
    Map.put(handover_place_fixture(scope), :scope, scope)
  end

  # An explore run claimed and handed over, its `configured_image` set to `image` as a
  # claim would have set it, then attached by its gateway: the run as stored and the
  # attach's answer.
  defp attached!(ctx, image) do
    work_item = work_item_fixture(ctx.scope)
    {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    %{registered: registered, run_code: code} = dispatched!(ctx.key)

    registered |> Ecto.Changeset.change(configured_image: image) |> Repo.update!()

    {:ok, attach} = Attach.parse(attach_body(redeemed_run_key!(code)))
    {key, _seed} = ctx.gateway_key

    {:ok, answer} =
      Attach.attach(key, registered.node_run_id, attach, %{
        forager_version: "0.7.0",
        instance_id: instance_id()
      })

    {Repo.get!(Run, registered.id), Jason.decode!(answer.settings)}
  end

  test "an image of another registry is dropped: the run starts in the pool's default image",
       ctx do
    {run, document} = attached!(ctx, "registry.other.example/acme/shop-env@sha256:" <> @digest)
    assert run.configured_image == nil
    refute Map.has_key?(document, "image")
  end

  test "another organisation's image is dropped", ctx do
    other = sign_up_fixture().scope.organisation.id
    {run, document} = attached!(ctx, registry_image(other, @digest))
    assert run.configured_image == nil
    refute Map.has_key?(document, "image")
  end

  test "the organisation's image is given", ctx do
    image = registry_image(ctx.scope.organisation.id, @digest)
    {run, document} = attached!(ctx, image)
    assert run.configured_image == image
    assert document["image"] == image
  end

  # A record of the image `image` built for the target of `work_item` on the CPU
  # architecture `arch`, from `collection` at its `environment_ref`, as a build stores it.
  defp record_image!(ctx, collection, work_item, arch, image) do
    Repo.insert!(%Record{
      organisation_id: ctx.scope.organisation.id,
      workspace_id: ctx.scope.workspace.id,
      arch: arch,
      source_collection_id: collection.id,
      image: image,
      size: 734_003_200,
      commit: "9c1e4a7b",
      built_at: DateTime.utc_now(),
      reported_ref: collection.environment_ref,
      built_ref: collection.environment_ref,
      built_target_system: work_item.target_system,
      built_target_path: work_item.target_path
    })
  end

  test "a run with no machine spec is given the image of the architecture its claim answered, not of the default type set after",
       ctx do
    work_item = work_item_fixture(ctx.scope)
    {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

    # Queued before the instance had a machine type: no spec.
    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id),
        set: [machine_type: nil, machine_spec: nil, machine_type_was_default: false]
      )

    # A pool with offers claims it while the default type is amd64. Its target has no
    # collection yet, so the claim gives it no image and no build.
    assert standard_type().is_default and standard_type().arch == "amd64"
    :ok = walks_resolved!()

    {:ok, %{dispatch: dispatch, registered: registered, run_code: code}} =
      Dispatches.claim(ctx.key, Dispatches.now(), "", [spec()])

    :ok = Dispatches.dispatched(ctx.key, dispatch.public_id, %{external: nil})
    assert %Dispatch{machine_spec: %{"arch" => "amd64"}} = Repo.get!(Dispatch, dispatch.id)
    run_of_queue = Repo.get!(DispatchRun, queued.id)
    refute DispatchRun.builds?(run_of_queue)
    assert run_of_queue.machine_spec == nil
    assert Repo.get!(Run, registered.id).configured_image == nil

    # Before the attach, the target gets an image for amd64 and one for arm64, and the
    # default type becomes an arm64 type.
    collection = target_collection!(work_item)
    amd = registry_image(ctx.scope.organisation.id, @digest)
    arm = registry_image(ctx.scope.organisation.id, @arm_digest)
    record_image!(ctx, collection, work_item, "amd64", amd)
    record_image!(ctx, collection, work_item, "arm64", arm)
    _arm_type = make_default!(machine_type_fixture(arch: "arm64"))

    {:ok, attach} = Attach.parse(attach_body(redeemed_run_key!(code)))
    {key, _seed} = ctx.gateway_key

    {:ok, answer} =
      Attach.attach(key, registered.node_run_id, attach, %{
        forager_version: "0.7.0",
        instance_id: instance_id()
      })

    assert Jason.decode!(answer.settings)["image"] == amd
    assert Repo.get!(Run, registered.id).started_image == amd
  end
end

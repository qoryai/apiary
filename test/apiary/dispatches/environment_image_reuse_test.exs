defmodule Apiary.Dispatches.EnvironmentImageReuseTest do
  # The environment image one build reports is shared by the workspace's builds of the
  # same `environment_ref` and CPU architecture (`Apiary.Registry.RunAccess`), never by
  # another workspace's: a later build of another target of the workspace is sent it to
  # start from, and may only pull it; a build that ends `environment_image_missing`
  # clears every image under that name in the workspace, so the next build pushes it
  # again; a report with no environment image leaves the record with none. Each test
  # goes through real claims, reports and exits.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures, only: [attach_body: 1, instance_id: 0, wire_event: 4]
  import Apiary.DispatchedRunsFixtures
  import Apiary.MachineTypesFixtures, only: [spec: 1]
  import Apiary.OrganisationsFixtures

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Registry.{Names, RunAccess}
  alias Apiary.Runs.{Attach, Batch, Ingest, Run}

  # A build pushes to the registry, and a run is given only an image there.
  @moduletag needs: [:factory, :registry]

  @digest String.duplicate("7a1c", 16)
  @environment_digest String.duplicate("3b9d", 16)
  @second_digest String.duplicate("5e0f", 16)
  # The offer of a pool whose machines are arm64.
  @arm spec(arch: "arm64")

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, place: handover_place_fixture(scope)}
  end

  # A fresh workspace of the organisation of `ctx`, with a scope in it and what a claim
  # needs (`handover_place_fixture/2`).
  defp other_workspace!(ctx) do
    workspace = workspace_fixture(ctx.scope.organisation)
    scope = workspace_scope(ctx.scope.user, workspace)
    %{scope: scope, place: handover_place_fixture(scope)}
  end

  # The key of a fresh node pool of the workspace of `ctx`, which claims through its
  # default gateway.
  defp pool_key!(ctx) do
    pool = Apiary.NodesFixtures.pool_fixture(ctx.scope)
    %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(ctx.scope, pool)
    key
  end

  defp queued(%{id: work_item_id}),
    do: Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item_id)

  # The record of the collection `build` builds, for the architecture its claim wrote.
  defp record!(build) do
    %Record{} =
      Environments.fetch(
        build.collection.id,
        Repo.reload!(build.dispatch_run).environment_arch
      )
  end

  # The registered run of `build`, attached by the gateway of `ctx`.
  defp attach!(ctx, build) do
    {gateway_key, _seed} = ctx.place.gateway_key
    {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(build.run_code)))

    assert {:ok, %{run: %Run{}}} =
             Attach.attach(gateway_key, build.dispatch_run.run_id, body, %{
               instance_id: instance_id()
             })

    Repo.get!(Run, build.run.id)
  end

  # The event `type` of the run of `build`, at `sequence`, stored as the gateway of `ctx`
  # sends it, through the receiver, which projects it.
  defp deliver!(ctx, build, sequence, type, data) do
    {gateway_key, _seed} = ctx.place.gateway_key
    event = wire_event(build.dispatch_run.run_id, sequence, type, data)
    {:ok, batch} = Batch.parse(Jason.encode!([event]))
    meta = %{contract_version: 1, instance_id: instance_id()}
    assert {:ok, %{status: 202, inserted: 1}} = Ingest.ingest(gateway_key, batch, meta)
  end

  # The report of `build`: its target's image, and the environment image `environment`,
  # none for nil, with the `environment_ref` `ref`, the collection's for nil.
  defp report!(ctx, build, environment, ref \\ nil) do
    data = %{
      "image" => destination_image(build.run, @digest),
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => ref || build.collection.environment_ref
    }

    data = if environment, do: Map.put(data, "environment_image", environment), else: data
    deliver!(ctx, build, 5, "run.built", data)
  end

  defp exit!(ctx, build, data) do
    deliver!(ctx, build, 9, "run.exited", data)
    assert %Run{exited_at: %DateTime{}} = Repo.get!(Run, build.run.id)
  end

  # An environment image by `digest` at the `environment_destination` the claim sent
  # `build`.
  defp environment_image_at(build, digest \\ @environment_digest),
    do: sent(build.run, "build")["environment_destination"] <> "@sha256:" <> digest

  # The environment image name of the workspace of `ctx`, the ref `env-1` and `arch`,
  # without the registry's address.
  defp environment_name(ctx, arch) do
    organisation_id = ctx.scope.organisation.id

    Names.environment_name(
      Apiary.InstanceConfig.registry_instance(),
      organisation_id,
      Names.environment_key(organisation_id, ctx.scope.workspace.id, "env-1", arch)
    )
  end

  # The place, with the registry's address, of `environment_name/2`.
  defp environment_place(ctx, arch),
    do: "#{Apiary.Registry.service()}/#{environment_name(ctx, arch)}"

  # The environment image of the record of `build`, set to `image` as a build of the
  # record would have stored it.
  defp put_environment_image!(build, image) do
    {1, _rows} =
      Repo.update_all(
        from(r in Record,
          where: r.source_collection_id == ^build.collection.id,
          where: r.arch == ^Repo.reload!(build.dispatch_run).environment_arch
        ),
        set: [environment_image: image]
      )

    :ok
  end

  # The address target of the collection `build` builds.
  defp target_of(ctx, build),
    do:
      Apiary.NodesFixtures.address_target!(
        ctx.scope.organisation.id,
        ctx.scope.workspace.id,
        build.collection.target_system,
        build.collection.target_path
      )

  # A build of target A, attached, whose report names an environment image at its
  # destination, recorded: the build and that image.
  defp first_build!(ctx) do
    build = build_handed_over!(ctx.scope, ctx.place.key)
    _run = attach!(ctx, build)
    image = environment_image_at(build)
    report!(ctx, build, image)
    assert %Record{environment_image: ^image} = record!(build)
    {build, image}
  end

  # A build of a fresh target B under `on`, of the workspace of `first`, claimed after
  # `first`'s image was recorded: it is sent that image, may only pull its name, and its
  # report that names it is recorded.
  defp starts_from!(on, first, image) do
    second = build_handed_over!(on.scope, on.place.key)
    refute second.collection.id == first.collection.id
    assert second.dispatch_run.environment_ref == first.dispatch_run.environment_ref
    arch = second.dispatch_run.environment_arch
    assert arch == first.dispatch_run.environment_arch

    build = sent(second.run, "build")
    assert build["environment_image"] == image
    refute Map.has_key?(build, "environment_destination")

    run = attach!(on, second)
    assert RunAccess.rights(run, :registry_build)[environment_name(on, arch)] == ["pull"]

    report!(on, second, image)
    assert %Record{environment_image: ^image} = record!(second)
    second
  end

  test "a second target of the workspace with the same environment_ref is sent the first target's environment image",
       ctx do
    {first, image} = first_build!(ctx)
    _second = starts_from!(ctx, first, image)
  end

  test "a second target of the workspace is sent the first target's environment image when another pool of the architecture claims it",
       ctx do
    {first, image} = first_build!(ctx)
    other_pool = %{ctx | place: %{ctx.place | key: pool_key!(ctx)}}
    second = starts_from!(other_pool, first, image)
    refute second.dispatch_run.pool_id == first.dispatch_run.pool_id
  end

  test "a target of another workspace of the organisation with the same environment_ref is sent a destination of that workspace, not the image",
       ctx do
    {first, image} = first_build!(ctx)
    other = other_workspace!(ctx)
    second = build_handed_over!(other.scope, other.place.key)
    arch = second.dispatch_run.environment_arch
    assert arch == first.dispatch_run.environment_arch
    assert second.dispatch_run.environment_ref == first.dispatch_run.environment_ref

    refute environment_name(other, arch) == environment_name(ctx, arch)
    build = sent(second.run, "build")
    assert build["environment_destination"] == environment_place(other, arch)
    refute Map.has_key?(build, "environment_image")
    refute String.starts_with?(image, environment_place(other, arch) <> "@")

    run = attach!(other, second)

    assert RunAccess.rights(run, :registry_build)[environment_name(other, arch)] == [
             "pull",
             "push"
           ]
  end

  test "after environment_image_missing, the workspace's images under that name are cleared, and the next build of either target is sent the destination",
       ctx do
    # Two builds under one name, each recorded with a digest; the second is built last.
    first = build_handed_over!(ctx.scope, ctx.place.key)
    later = build_handed_over!(ctx.scope, ctx.place.key)
    place = sent(first.run, "build")["environment_destination"]
    _run = attach!(ctx, first)
    _run = attach!(ctx, later)
    first_image = environment_image_at(first)
    report!(ctx, first, first_image)
    image = environment_image_at(later, @second_digest)
    report!(ctx, later, image)
    exit!(ctx, first, %{"state" => "succeeded", "exit_code" => 0})

    # A build of the workspace under another name, for the ref env-2.
    renamed = build_handed_over!(ctx.scope, ctx.place.key, %{environment_ref: "env-2"})
    _run = attach!(ctx, renamed)
    renamed_image = environment_image_at(renamed)
    refute String.starts_with?(renamed_image, place <> "@")
    report!(ctx, renamed, renamed_image)

    # A record of another workspace with the same image.
    other = other_workspace!(ctx)
    elsewhere = build_handed_over!(other.scope, other.place.key)
    :ok = put_environment_image!(elsewhere, image)

    second = build_handed_over!(ctx.scope, ctx.place.key)
    assert sent(second.run, "build")["environment_image"] == image
    _run = attach!(ctx, second)

    exit!(ctx, second, %{
      "state" => "failed",
      "reason" => "environment_image_missing",
      "exit_code" => 1
    })

    assert %DispatchRun{state: :ended} = Repo.reload!(second.dispatch_run)

    # The image sent and the other digest under its name are cleared; the image under
    # another name and the other workspace's keep theirs.
    assert %Record{environment_image: nil} = record!(later)
    assert %Record{environment_image: nil} = record!(first)
    assert %Record{environment_image: ^renamed_image} = record!(renamed)
    assert %Record{environment_image: ^image} = record!(elsewhere)

    # The failed target's next run is given the build, with the destination.
    _queued = target_work_item!(ctx.scope, second.collection)
    %{run: again, registered: registered} = dispatched!(ctx.place.key)
    assert again.source_collection_id == second.collection.id
    assert DispatchRun.builds?(again)
    assert sent(registered, "build")["environment_destination"] == place
    refute Map.has_key?(sent(registered, "build"), "environment_image")

    # The first target, rebuilt, is given the destination too.
    assert {:ok, 1} = Environments.rebuild(ctx.scope, target_of(ctx, first))
    _queued = target_work_item!(ctx.scope, first.collection)
    %{run: rebuilt, registered: registered} = dispatched!(ctx.place.key)
    assert rebuilt.source_collection_id == first.collection.id
    assert DispatchRun.builds?(rebuilt)
    assert sent(registered, "build")["environment_destination"] == place
    refute Map.has_key?(sent(registered, "build"), "environment_image")
  end

  test "a build on arm64 with the same environment_ref is sent an arm64 destination, not the amd64 image",
       ctx do
    {first, image} = first_build!(ctx)
    assert first.dispatch_run.environment_arch == "amd64"

    collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
    work_item = target_work_item!(ctx.scope, collection)

    # The run moved to an arm64 machine type, as a queue on that type writes it.
    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
        set: [machine_type: "arm", machine_spec: @arm, machine_type_was_default: false]
      )

    # A pool without offers takes runs of the default type alone; an arm64 pool takes it.
    assert walked_claim(ctx.place.key, Dispatches.now()) == {:ok, :none}
    key = pool_key!(ctx)
    :ok = walks_resolved!()

    {:ok, %{dispatch: dispatch, registered: run}} =
      Dispatches.claim(key, Dispatches.now(), "", [@arm])

    arm = Repo.get!(DispatchRun, dispatch.dispatch_run_id)
    assert arm.work_item_id == work_item.id
    assert DispatchRun.builds?(arm)
    assert %DispatchRun{environment_arch: "arm64", environment_ref: "env-1"} = arm

    build = sent(run, "build")
    refute Map.has_key?(build, "environment_image")
    assert build["environment_destination"] == environment_place(ctx, "arm64")
    refute String.starts_with?(image, build["environment_destination"] <> "@")
  end

  test "of two builds claimed before either reports, the second may push its environment image after the first is recorded, and the next build is sent the one built last",
       ctx do
    first = build_handed_over!(ctx.scope, ctx.place.key)
    second = build_handed_over!(ctx.scope, ctx.place.key)
    place = sent(first.run, "build")["environment_destination"]
    assert is_binary(place)
    assert sent(second.run, "build")["environment_destination"] == place

    name = environment_name(ctx, second.dispatch_run.environment_arch)
    [target] = Map.keys(RunAccess.rights(attach!(ctx, second), :registry))
    run = Repo.get!(Run, second.run.id)
    pushes = %{target => ["pull", "push"], name => ["pull", "push"]}
    assert RunAccess.rights(run, :registry_build) == pushes

    _run = attach!(ctx, first)
    image = environment_image_at(first)
    report!(ctx, first, image)
    assert %Record{environment_image: ^image} = record!(first)

    # The second build follows the destination its documents have, whatever the first
    # recorded under that name.
    assert RunAccess.rights(run, :registry_build) == pushes

    second_image = environment_image_at(second, @second_digest)
    refute second_image == image
    report!(ctx, second, second_image)
    assert %Record{environment_image: ^second_image} = record!(second)
    assert %Record{environment_image: ^image} = record!(first)

    # Its build is over at its stored report: it may pull its target's image alone.
    assert RunAccess.rights(run, :registry_build) == %{target => ["pull"]}

    # A third target's build starts from the image built last.
    third = build_handed_over!(ctx.scope, ctx.place.key)
    assert sent(third.run, "build")["environment_image"] == second_image
    refute Map.has_key?(sent(third.run, "build"), "environment_destination")
  end

  test "after a Rebuild, the target's next build is sent the destination, and its new environment image serves the next target",
       ctx do
    {first, image} = first_build!(ctx)
    place = sent(first.run, "build")["environment_destination"]
    assert %Record{image: target_image} = record!(first)
    assert is_binary(target_image)
    exit!(ctx, first, %{"state" => "succeeded", "exit_code" => 0})

    assert {:ok, 1} = Environments.rebuild(ctx.scope, target_of(ctx, first))
    assert %Record{stale_at: %DateTime{}, environment_image: ^image} = record!(first)

    # The target's next build makes the whole image again, environment image included.
    _queued = target_work_item!(ctx.scope, first.collection)
    %{run: queued, registered: registered, run_code: code} = dispatched!(ctx.place.key)
    assert queued.source_collection_id == first.collection.id
    assert DispatchRun.builds?(queued)
    assert sent(registered, "build")["environment_destination"] == place
    refute Map.has_key?(sent(registered, "build"), "environment_image")

    again = %{first | dispatch_run: queued, run: registered, run_code: code}
    run = attach!(ctx, again)
    name = environment_name(ctx, queued.environment_arch)
    assert RunAccess.rights(run, :registry_build)[name] == ["pull", "push"]

    new_image = environment_image_at(again, @second_digest)
    refute new_image == image
    report!(ctx, again, new_image)
    assert %Record{environment_image: ^new_image, stale_at: nil} = record!(again)

    # Another target with the same environment_ref starts from the new image.
    other = build_handed_over!(ctx.scope, ctx.place.key)
    assert sent(other.run, "build")["environment_image"] == new_image
    refute Map.has_key?(sent(other.run, "build"), "environment_destination")
  end

  describe "a report with no environment image" do
    test "of a build sent the destination, with another environment_ref than the claim sent, is recorded with none, ends no held run, and the next build is sent the destination",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      place = sent(build.run, "build")["environment_destination"]
      assert is_binary(place)
      held = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      # The configuration the build fetched differs from the ref of its claim, so it
      # built the target as one image.
      report!(ctx, build, nil, "env-fetched")
      target_image = destination_image(build.run, @digest)

      assert %Record{
               image: ^target_image,
               environment_image: nil,
               reported_ref: "env-fetched",
               built_ref: "env-1"
             } = record!(build)

      assert %DispatchRun{state: :waiting} = Repo.reload!(held)

      # The held run is given the target's image.
      %{run: taken, registered: registered} = dispatched!(ctx.place.key)
      assert taken.id == held.id
      refute DispatchRun.builds?(taken)
      assert registered.configured_image == target_image

      other = build_handed_over!(ctx.scope, ctx.place.key)
      assert sent(other.run, "build")["environment_destination"] == place
      refute Map.has_key?(sent(other.run, "build"), "environment_image")
    end

    test "of a build sent an image is recorded with none, ends no held run, and the next build is sent the destination",
         ctx do
      {first, image} = first_build!(ctx)
      place = sent(first.run, "build")["environment_destination"]
      exit!(ctx, first, %{"state" => "succeeded", "exit_code" => 0})

      build = build_handed_over!(ctx.scope, ctx.place.key)
      assert sent(build.run, "build")["environment_image"] == image
      held = queued(target_work_item!(ctx.scope, build.collection))

      # The build's record is the one record with the image.
      :ok = put_environment_image!(first, nil)
      :ok = put_environment_image!(build, image)
      _run = attach!(ctx, build)

      report!(ctx, build, nil)
      target_image = destination_image(build.run, @digest)
      assert %Record{image: ^target_image, environment_image: nil} = record!(build)
      assert %DispatchRun{state: :waiting} = Repo.reload!(held)

      %{run: taken} = dispatched!(ctx.place.key)
      assert taken.id == held.id
      refute DispatchRun.builds?(taken)

      other = build_handed_over!(ctx.scope, ctx.place.key)
      assert sent(other.run, "build")["environment_destination"] == place
      refute Map.has_key?(sent(other.run, "build"), "environment_image")
    end
  end
end

defmodule ApiaryWeb.Contract.ComposedRunConfigurationTest do
  # The image a run of the queue is given, through the endpoints alone: the attach of a
  # run handed over names the image recorded for the run's target and machine
  # architecture, beside the security_policy, under the composed document's digest; its reloads
  # and its batches carry the same image and digest, a policy change moving the digest and
  # never the image. Every run under a policy that sets an image is given the policy
  # without it, beside the image recorded for its target where there is one; a run that
  # builds its target's environment image is given no image, and, in a workspace that
  # serves no run configuration, the workspace's default policy
  # (`ApiaryWeb.Contract.BuildPolicyTest`). Every other run is answered the bytes it was
  # before. A run of the queue is given its run variables
  # after the document's last member, and every digest is that of the bytes sent. Not
  # async, as the other contract tests of a pool: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [
      handover_place_fixture: 1,
      redeemed_run_key!: 1,
      registry_image: 2,
      target_work_item!: 2
    ]

  import Apiary.NodesFixtures, only: [collection_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Policy, Repo}
  alias Apiary.Environments.Record
  alias Apiary.Policy.{ComposedConfiguration, Render, RunConfiguration, Schema}
  alias Apiary.Runs.{Answer, Attach, Run, RunVariables}
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :factory
  # Without the `registry` feature, whose members `ApiaryWeb.RegistryTokenTest`
  # covers: the features are the whole node's, so the module is not async. A claim runs
  # with it (`claim/1`): only there is a run given an image or the build.
  setup {Apiary.DataCase, :without_registry}

  # The image recorded for a target: under the registry's place of the scope's organisation,
  # the only place a claim gives an image from.
  defp image(ctx), do: registry_image(ctx.scope.organisation.id, String.duplicate("3b9d", 16))

  # A claim of the pool, made with the `registry` feature on and the run configuration's
  # features as they were: the attach and the reloads after it run without the feature.
  # A run follows the features it kept at its claim, so the claimed run keeps them
  # without `registry`.
  defp claim(ctx) do
    previous = Application.get_env(:apiary, :features)
    Application.put_env(:apiary, :features, Enum.uniq(previous ++ [:registry]))

    try do
      claimed = Apiary.DispatchedRunsFixtures.walked_claim(ctx.key, Dispatches.now())

      Repo.update_all(
        from(r in Run,
          update: [set: [features: fragment("array_remove(?, 'registry')", r.features)]]
        ),
        []
      )

      claimed
    after
      Application.put_env(:apiary, :features, previous)
    end
  end

  @naming ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example","cdn.example"]},"image":"with-docker"}})

  setup do
    %{scope: scope} = sign_up_fixture()

    scope
    |> handover_place_fixture()
    |> Map.merge(%{scope: scope})
  end

  ## The workspace, the record and the runs

  # A managed workspace: its baseline, version 1.
  defp managed!(ctx) do
    {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: "api.example"})
    current!(ctx)
  end

  defp current!(ctx) do
    {:ok, configuration} = Policy.current_configuration(ctx.scope, nil)
    configuration
  end

  # A version of the baseline whose policy names an image, written as it is.
  defp naming!(ctx) do
    current = current!(ctx)

    Repo.insert!(%RunConfiguration{
      organisation_id: ctx.scope.organisation.id,
      workspace_id: ctx.scope.workspace.id,
      version: current.version + 1,
      document: @naming,
      digest: Render.digest(@naming),
      rendered_at: DateTime.utc_now()
    })
  end

  # The amd64 environment record of a live collection of `target`, with an `image` built
  # for `built` (the target unless given): the seeded machine types are amd64.
  defp recorded!(ctx, target, built \\ nil) do
    {system, path} = target
    {built_system, built_path} = built || target
    collection = collection_fixture(ctx.scope, target_system: system, target_path: path)
    now = DateTime.utc_now()

    Repo.insert!(%Record{
      organisation_id: ctx.scope.organisation.id,
      workspace_id: ctx.scope.workspace.id,
      arch: "amd64",
      source_collection_id: collection.id,
      image: image(ctx),
      size: 734_003_200,
      commit: "9c1e4a7b2d5f8e0a3c6b9d2f5a8c1e4b7d0a3f6c",
      built_at: now,
      reported_ref: "env-1",
      built_ref: "env-1",
      prebuild_image: Apiary.DispatchedRunsFixtures.prebuild_image(),
      built_target_system: built_system,
      built_target_path: built_path,
      built_queued_at: now
    })
  end

  # The target a run of the queue is claimed for: the work item's collection's.
  @shop {"forge.example.com", "acme/shop"}

  # A run of the queue for the step explore, claimed by the pool, its machine started and
  # its run code redeemed: its id and run key.
  defp explore!(ctx) do
    work_item = work_item_fixture(ctx.scope)
    {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {:ok, claimed} = claim(ctx)
    assert pool_post(ctx, claimed.dispatch, "dispatched").status == 204
    {claimed.registered.node_run_id, redeemed_run_key!(claimed.run_code)}
  end

  # A run that builds the environment image of a fresh collection of `target` (`@shop`
  # unless given): a run of a fresh work item of the target, claimed by the pool, which
  # gives it the build, its machine started and its run code redeemed: its id and run
  # key.
  defp build!(ctx, target \\ @shop) do
    {system, path} = target
    collection = collection_fixture(ctx.scope, target_system: system, target_path: path)
    _work_item = target_work_item!(ctx.scope, collection)
    {:ok, claimed} = claim(ctx)
    assert Apiary.Dispatches.DispatchRun.builds?(claimed.run)
    assert pool_post(ctx, claimed.dispatch, "dispatched").status == 204
    {claimed.registered.node_run_id, redeemed_run_key!(claimed.run_code)}
  end

  # A run a node registered itself, through the workspace's gateway: its id and run key.
  defp session!(ctx) do
    %{access_key: key, secret: secret} = contract_key_fixture(ctx.scope)
    run_id = Ecto.UUID.generate()

    conn =
      signed_register(
        build_conn(),
        key.key_id,
        secret,
        Jason.encode!(
          gateway_registration(run_id, %{
            "labels" => %{"forge" => "forge.example.com", "repository" => "acme/shop"}
          })
        )
      )

    assert %{"run_key" => run_key} = json_response(conn, 200)
    {run_id, run_key}
  end

  defp run(run_id), do: Repo.one!(from r in Run, where: r.node_run_id == ^run_id)

  defp composed_rows(ctx),
    do:
      Repo.all(from c in ComposedConfiguration, where: c.workspace_id == ^ctx.scope.workspace.id)

  ## The endpoints

  defp now_time,
    do: SignedRequest.now() |> DateTime.from_unix!() |> DateTime.to_iso8601()

  defp pool_post(ctx, dispatch, action) do
    signed_post(build_conn(), ctx.key.key_id, ctx.seed, %{"version" => 1, "time" => now_time()},
      target: "/v1/dispatches/#{dispatch.public_id}/#{action}",
      content_type: "application/json",
      delivery: nil,
      contract_version: "1"
    )
  end

  defp attach(ctx, run_id, run_key) do
    {key, seed} = ctx.gateway_key
    signed_attach(build_conn(), key.key_id, seed, run_id, Jason.encode!(attach_body(run_key)))
  end

  defp reload(ctx, run_id) do
    {key, seed} = ctx.gateway_key
    signed_get(build_conn(), key.key_id, seed, "/v1/runs/" <> run_id)
  end

  # A batch of the run's heartbeat at `sequence`: the digest its answer carries, or nil.
  defp batch_digest(ctx, run_id, sequence) do
    {key, seed} = ctx.gateway_key
    event = wire_event(run_id, sequence, "run.heartbeat", %{"elapsed_seconds" => 30})
    conn = signed_post(build_conn(), key.key_id, seed, [event])
    assert response(conn, 202) == ""
    conn |> get_resp_header("x-qory-run-configuration") |> List.first()
  end

  defp digest_header(conn), do: get_resp_header(conn, "x-qory-run-configuration")

  ## What a run is answered

  # `document` as the run is given it: with the run variables Qory set for a run of the
  # queue after its last member (`Apiary.Policy.ComposedConfiguration`); any other run's
  # as it is.
  defp for_run(document, %Run{registration_variables: nil}), do: document

  defp for_run(document, %Run{registration_variables: variables}),
    do: Answer.append_members(document, [{"variables", RunVariables.document(variables)}])

  # The digest of `document` as the run `run_id` is given it.
  defp digest_of(document, run_id), do: Render.digest(for_run(document, run(run_id)))

  # The attach's bytes and the reload's of `document`, as the run is answered them: the
  # document with the run's variables, then its labels and what it is about.
  defp attach_bytes(document, run),
    do:
      Attach.answer_body(
        for_run(document, run),
        run.registration_labels,
        run.registration_about
      )

  defp reload_bytes(document, run), do: for_run(document, run)

  # Never an image both at the top level and in the security_policy: Forager's rule that
  # the two agree never has anything to decide.
  defp refute_two_images(body) do
    decoded = Jason.decode!(body)

    refute Map.has_key?(decoded, "image") and
             Map.has_key?(decoded["security_policy"] || %{}, "image")
  end

  # The run is answered as before this change: the attach, the reload and a batch carry
  # `document` (nil for a workspace that serves none), with the variables of a run of the
  # queue, under the digest of those bytes, and the run keeps no image. Nothing is
  # composed for a run with no variables.
  defp assert_as_before(ctx, {run_id, run_key}, document) do
    attached = attach(ctx, run_id, run_key)
    assert attached.status == 200
    run = run(run_id)
    unmanaged? = is_nil(document)
    document = document || Render.no_policy_document()
    digest = Render.digest(for_run(document, run))

    assert attached.resp_body == attach_bytes(document, run)
    assert digest_header(attached) == [digest]
    assert get_resp_header(attached, "etag") == [~s("#{digest}")]
    assert run.attach_answer_digest == digest
    assert run.configured_image == nil

    reloaded = reload(ctx, run_id)

    cond do
      unmanaged? and is_nil(run.registration_variables) ->
        assert json_response(reloaded, 404) == %{"error" => "not_found"}
        assert batch_digest(ctx, run_id, 2) == nil

      unmanaged? ->
        # Its variables were composed from no policy at its attach: the reload returns
        # them again, and the workspace's batches carry no digest.
        assert reloaded.status == 200
        assert reloaded.resp_body == reload_bytes(document, run)
        assert digest_header(reloaded) == [digest]
        assert batch_digest(ctx, run_id, 2) == nil

      true ->
        assert reloaded.status == 200
        assert reloaded.resp_body == reload_bytes(document, run)
        assert digest_header(reloaded) == [digest]
        assert get_resp_header(reloaded, "etag") == [~s("#{digest}")]
        assert batch_digest(ctx, run_id, 2) == digest
    end

    if is_nil(run.registration_variables) do
      assert composed_rows(ctx) == []
    else
      assert Enum.all?(composed_rows(ctx), &is_nil(&1.image))
    end
  end

  describe "a run of the queue with a recorded image" do
    test "is given it beside the policy, on its attach, its reloads, its batches and a repeat",
         ctx do
      policy = managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      run = run(run_id)

      composed = ComposedConfiguration.compose(policy.document, image(ctx))
      digest = digest_of(composed, run_id)
      refute digest == policy.digest

      assert composed ==
               String.replace(
                 policy.document,
                 ~s({"version":1,),
                 ~s({"version":1,"image":"#{image(ctx)}",),
                 global: false
               )

      assert attached.resp_body == attach_bytes(composed, run)
      assert digest_header(attached) == [digest]
      assert get_resp_header(attached, "etag") == [~s("#{digest}")]
      assert Schema.validate(attached.resp_body) == :ok
      refute_two_images(attached.resp_body)

      assert run.configured_image == image(ctx)
      assert run.attach_answer_digest == digest

      assert [%ComposedConfiguration{} = row] = composed_rows(ctx)
      assert row.digest == digest
      assert row.document == for_run(composed, run)
      assert row.image == image(ctx)
      assert row.run_configuration_id == policy.id

      reloaded = reload(ctx, run_id)
      assert reloaded.status == 200
      assert reloaded.resp_body == reload_bytes(composed, run)
      assert digest_header(reloaded) == [digest]

      assert batch_digest(ctx, run_id, 2) == digest

      # A repeat of the attach is given what the attach was, read by its digest.
      again = attach(ctx, run_id, run_key)
      assert again.status == 200
      assert again.resp_body == attached.resp_body
      assert digest_header(again) == [digest]

      assert [^row] = composed_rows(ctx)
    end

    test "keeps its image when the policy changes mid-run, and reloads only for the policy",
         ctx do
      managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200
      before = batch_digest(ctx, run_id, 2)

      {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: "cdn.example"})
      newer = current!(ctx)
      composed = ComposedConfiguration.compose(newer.document, image(ctx))
      digest = digest_of(composed, run_id)

      # The batch tells the run its configuration moved; the reload returns the new policy
      # with the same image.
      assert batch_digest(ctx, run_id, 3) == digest
      refute digest == before

      reloaded = reload(ctx, run_id)
      assert reloaded.status == 200
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert digest_header(reloaded) == [digest]
      assert Jason.decode!(reloaded.resp_body)["image"] == image(ctx)

      # A newer build recorded since gives the run nothing new: its image is fixed.
      Repo.update_all(from(r in Record, where: r.workspace_id == ^ctx.scope.workspace.id),
        set: [image: "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("7e0a", 16)]
      )

      assert Jason.decode!(reload(ctx, run_id).resp_body)["image"] == image(ctx)
      assert batch_digest(ctx, run_id, 4) == digest
    end

    test "is not shown behind the policy for its image", ctx do
      managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200

      # The run reports what it holds, the composed digest.
      {key, seed} = ctx.gateway_key
      event = wire_event(run_id, 2, "run.heartbeat", %{"elapsed_seconds" => 30})
      held = run(run_id).attach_answer_digest

      conn =
        signed_post(build_conn(), key.key_id, seed, [event], run_configuration: held)

      assert response(conn, 202) == ""

      run = run(run_id)
      assert run.reported_run_configuration_digest == held

      assert %{drift: false, reported: reported, in_force: in_force} =
               Policy.digests(ctx.scope, run)

      assert reported == in_force
    end

    test "of an unmanaged workspace is given the image alone, on its attach and its reloads",
         ctx do
      no_policy_version!(ctx.scope.workspace)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      run = run(run_id)

      composed = ~s({"version":1,"image":"#{image(ctx)}"})
      digest = digest_of(composed, run_id)
      assert attached.resp_body == attach_bytes(composed, run)
      assert digest_header(attached) == [digest]
      assert Schema.validate(attached.resp_body) == :ok
      assert run.configured_image == image(ctx)

      image = image(ctx)

      assert [%ComposedConfiguration{run_configuration_id: nil, image: ^image}] =
               composed_rows(ctx)

      # Never not found: the image is fixed when the run starts.
      reloaded = reload(ctx, run_id)
      assert reloaded.status == 200
      assert reloaded.resp_body == reload_bytes(composed, run)
      assert digest_header(reloaded) == [digest]

      # The workspace serves no policy, so its batches carry no digest.
      assert batch_digest(ctx, run_id, 2) == nil

      assert attach(ctx, run_id, run_key).resp_body == attached.resp_body
    end

    test "whose workspace's policy is made mid-run is given the policy with its image", ctx do
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200

      policy = managed!(ctx)
      composed = ComposedConfiguration.compose(policy.document, image(ctx))
      digest = digest_of(composed, run_id)

      assert batch_digest(ctx, run_id, 2) == digest
      reloaded = reload(ctx, run_id)
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert digest_header(reloaded) == [digest]
    end
  end

  describe "a workspace that stops serving its policy mid-run" do
    # The instance without the `security` feature, for what `fun` does: the workspace's
    # policy is served to nobody.
    defp without_security(fun) do
      features = Application.get_env(:apiary, :features)

      try do
        Application.put_env(:apiary, :features, List.delete(features, :security))
        fun.()
      after
        Application.put_env(:apiary, :features, features)
      end
    end

    test "never loosens a run given an image: its reload is not found", ctx do
      managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200
      assert run(run_id).configured_image == image(ctx)

      without_security(fn ->
        assert json_response(reload(ctx, run_id), 404) == %{"error" => "not_found"}
      end)

      # Served again, the reload is the policy with the image.
      assert reload(ctx, run_id).status == 200
    end

    test "never loosens a run given no image: its reload is not found", ctx do
      managed!(ctx)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200
      assert run(run_id).configured_image == nil

      without_security(fn ->
        assert json_response(reload(ctx, run_id), 404) == %{"error" => "not_found"}
      end)
    end

    test "gives a run that was given no policy at its attach its image alone again", ctx do
      no_policy_version!(ctx.scope.workspace)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200

      without_security(fn ->
        reloaded = reload(ctx, run_id)
        assert reloaded.status == 200
        assert Jason.decode!(reloaded.resp_body)["image"] == image(ctx)
        refute Map.has_key?(Jason.decode!(reloaded.resp_body), "security_policy")
      end)
    end

    test "never loosens a run given no policy at its attach that took one on a reload",
         ctx do
      no_policy_version!(ctx.scope.workspace)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      refute Map.has_key?(Jason.decode!(attached.resp_body), "security_policy")

      # The policy made mid-run reaches the run on a reload.
      policy = managed!(ctx)
      reloaded = reload(ctx, run_id)
      assert reloaded.status == 200

      assert Jason.decode!(reloaded.resp_body)["security_policy"] ==
               Jason.decode!(policy.document)["security_policy"]

      # The policy no longer served, the run keeps it: not found, never the image alone.
      without_security(fn ->
        assert json_response(reload(ctx, run_id), 404) == %{"error" => "not_found"}
      end)
    end
  end

  describe "a run answered as before" do
    test "a run a node registered itself, whatever the pool recorded", ctx do
      policy = managed!(ctx)
      recorded!(ctx, @shop)
      assert_as_before(ctx, session!(ctx), policy.document)
    end

    test "a run a node registered itself, of an unmanaged workspace", ctx do
      no_policy_version!(ctx.scope.workspace)
      recorded!(ctx, @shop)
      assert_as_before(ctx, session!(ctx), nil)
    end

    test "a run of the queue with no recorded image", ctx do
      policy = managed!(ctx)
      assert_as_before(ctx, explore!(ctx), policy.document)
    end

    test "a run of the queue with no recorded image, of an unmanaged workspace", ctx do
      no_policy_version!(ctx.scope.workspace)
      assert_as_before(ctx, explore!(ctx), nil)
    end

    test "a run of the queue whose recorded image was built for another target",
         ctx do
      policy = managed!(ctx)
      recorded!(ctx, @shop, {"forge.example.com", "acme/docs"})
      assert_as_before(ctx, explore!(ctx), policy.document)
    end

    test "a run that builds, under a policy that names no image, beside an image of another target",
         ctx do
      policy = managed!(ctx)
      recorded!(ctx, {"code.example.com", "acme/shop"})
      assert_as_before(ctx, build!(ctx), policy.document)
    end
  end

  describe "a run of the queue on a machine type" do
    # The waiting run of `work_item` set to the type `key`, as queued while that type was
    # the default: a pool without offers takes it.
    defp on_type!(work_item, key) do
      {1, _rows} =
        Repo.update_all(
          from(r in Apiary.Dispatches.DispatchRun, where: r.work_item_id == ^work_item.id),
          set: [machine_type: key, machine_type_was_default: true]
        )

      :ok
    end

    # A run of a fresh work item on the type browser, claimed by the pool and its run code
    # redeemed: its id and run key.
    defp on_browser!(ctx) do
      work_item = work_item_fixture(ctx.scope)
      {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      :ok = on_type!(work_item, "browser")
      {:ok, claimed} = claim(ctx)
      assert pool_post(ctx, claimed.dispatch, "dispatched").status == 204
      {claimed.registered.node_run_id, redeemed_run_key!(claimed.run_code)}
    end

    test "of a type not the default is given the image recorded for its target", ctx do
      managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = on_browser!(ctx)

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      refute_two_images(attached.resp_body)
      assert Jason.decode!(attached.resp_body)["image"] == image(ctx)
      assert run(run_id).configured_image == image(ctx)
    end

    test "on browser with no image recorded for its target is given no image", ctx do
      policy = managed!(ctx)
      {run_id, _run_key} = run = on_browser!(ctx)
      assert_as_before(ctx, run, policy.document)
      assert run(run_id).configured_image == nil
    end

    test "of a type not the default is given the build of its target, on its type", ctx do
      managed!(ctx)
      collection_fixture(ctx.scope, target_system: "forge.example.com", target_path: "acme/shop")
      work_item = work_item_fixture(ctx.scope)
      {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      :ok = on_type!(work_item, "browser")

      assert {:ok, %{run: run, dispatch: dispatch, registered: registered}} = claim(ctx)
      assert run.work_item_id == work_item.id
      assert Apiary.Dispatches.DispatchRun.builds?(run)
      # The run keeps its type; a pool without offers names none on the dispatch.
      assert {run.machine_type, dispatch.machine_type} == {"browser", nil}
      assert registered.configured_image == nil
    end
  end

  describe "a policy that names an image" do
    test "gives a run that builds the policy without it, and no image, on its attach and its reloads",
         ctx do
      managed!(ctx)
      naming = naming!(ctx)
      {run_id, run_key} = build!(ctx)
      assert ComposedConfiguration.builds?(run(run_id))

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      run = run(run_id)

      composed =
        ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example","cdn.example"]}}})

      digest = digest_of(composed, run_id)
      assert attached.resp_body == attach_bytes(composed, run)
      assert digest_header(attached) == [digest]
      refute Map.has_key?(Jason.decode!(attached.resp_body), "image")
      assert run.configured_image == nil
      served = for_run(composed, run)

      assert [%ComposedConfiguration{image: nil, document: ^served} = row] =
               composed_rows(ctx)

      assert row.run_configuration_id == naming.id

      reloaded = reload(ctx, run_id)
      assert reloaded.resp_body == reload_bytes(composed, run)
      assert digest_header(reloaded) == [digest]
      assert batch_digest(ctx, run_id, 2) == digest

      assert attach(ctx, run_id, run_key).resp_body == attached.resp_body
    end

    test "gives a run of the queue the policy without it, beside the image recorded", ctx do
      managed!(ctx)
      naming!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      run = run(run_id)

      composed =
        ComposedConfiguration.compose(ComposedConfiguration.without_image(@naming), image(ctx))

      assert attached.resp_body == attach_bytes(composed, run)
      assert digest_header(attached) == [digest_of(composed, run_id)]
      assert Jason.decode!(attached.resp_body)["image"] == image(ctx)
      refute Map.has_key?(Jason.decode!(attached.resp_body)["security_policy"], "image")
      assert run.configured_image == image(ctx)
      assert run.started_image_from == "top_level"

      reloaded = reload(ctx, run_id)
      assert reloaded.resp_body == reload_bytes(composed, run)
      refute_two_images(reloaded.resp_body)
      assert batch_digest(ctx, run_id, 2) == digest_of(composed, run_id)
    end

    test "gives a run of the queue with no image recorded the policy without it", ctx do
      managed!(ctx)
      naming!(ctx)
      {run_id, run_key} = explore!(ctx)

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      run = run(run_id)
      composed = ComposedConfiguration.without_image(@naming)

      assert attached.resp_body == attach_bytes(composed, run)
      assert digest_header(attached) == [digest_of(composed, run_id)]
      refute Map.has_key?(Jason.decode!(attached.resp_body), "image")
      assert {run.configured_image, run.started_image_from} == {nil, "none"}
    end

    test "made mid-run keeps the run's image on its reloads, and applies the rest",
         ctx do
      policy = managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      assert attach(ctx, run_id, run_key).status == 200
      assert run(run_id).configured_image == image(ctx)

      assert Jason.decode!(policy.document)["security_policy"]["egress"]["allow"] == [
               "api.example"
             ]

      naming = naming!(ctx)

      composed =
        ComposedConfiguration.compose(ComposedConfiguration.without_image(@naming), image(ctx))

      digest = digest_of(composed, run_id)
      refute digest == run(run_id).attach_answer_digest

      # The batch tells the run its policy moved; the reload is the policy in force without
      # its image, beside the run's image, under the composed document's digest.
      assert batch_digest(ctx, run_id, 2) == digest

      reloaded = reload(ctx, run_id)
      assert reloaded.status == 200
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert digest_header(reloaded) == [digest]
      assert Schema.validate(reloaded.resp_body) == :ok
      refute_two_images(reloaded.resp_body)

      decoded = Jason.decode!(reloaded.resp_body)
      assert decoded["image"] == image(ctx)
      refute Map.has_key?(decoded["security_policy"], "image")
      assert decoded["security_policy"]["egress"]["allow"] == ["api.example", "cdn.example"]

      image = image(ctx)

      assert [%ComposedConfiguration{image: ^image} = row] =
               Enum.filter(composed_rows(ctx), &(&1.digest == digest))

      assert row.run_configuration_id == naming.id

      # The run reports what it reloaded: it is behind nothing.
      {key, seed} = ctx.gateway_key
      event = wire_event(run_id, 3, "run.heartbeat", %{"elapsed_seconds" => 30})
      conn = signed_post(build_conn(), key.key_id, seed, [event], run_configuration: digest)
      assert response(conn, 202) == ""
      assert get_resp_header(conn, "x-qory-run-configuration") == [digest]

      assert %{drift: false, reported: reported, in_force: in_force} =
               Policy.digests(ctx.scope, run(run_id))

      assert reported == naming.digest
      assert in_force == naming.digest

      # The next run starts in its target's image too, beside the policy without its own.
      {next_id, next_key} = explore!(ctx)
      attached = attach(ctx, next_id, next_key)
      assert attached.status == 200
      assert attached.resp_body == attach_bytes(composed, run(next_id))
      assert digest_header(attached) == [digest_of(composed, next_id)]
      assert run(next_id).configured_image == image(ctx)
    end
  end

  describe "a run that builds" do
    test "is given no image under a policy that sets one, while a run that does not build is given its recorded image beside the policy without the policy's image",
         ctx do
      managed!(ctx)
      naming = naming!(ctx)
      recorded!(ctx, @shop)

      # The run that builds the image of another target: no image at the top level, none
      # in its security_policy.
      {build_id, build_key} = build!(ctx, {"forge.example.com", "acme/docs"})
      built = attach(ctx, build_id, build_key)
      assert built.status == 200
      decoded = Jason.decode!(built.resp_body)
      refute Map.has_key?(decoded, "image")
      refute Map.has_key?(decoded["security_policy"], "image")

      assert built.resp_body ==
               attach_bytes(ComposedConfiguration.without_image(@naming), run(build_id))

      assert {run(build_id).configured_image, run(build_id).started_image_from} == {nil, "none"}

      # A run of `@shop`, which does not build, is given the image recorded for it, at the
      # top level, beside the policy without its image.
      {run_id, run_key} = explore!(ctx)
      refute ComposedConfiguration.builds?(run(run_id))
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      decoded = Jason.decode!(attached.resp_body)
      assert decoded["image"] == image(ctx)
      refute Map.has_key?(decoded["security_policy"], "image")
      refute_two_images(attached.resp_body)
      assert run(run_id).configured_image == image(ctx)

      # Both under the policy in force: each digest maps back to it.
      for id <- [build_id, run_id] do
        assert [digest] = digest_header(reload(ctx, id))
        assert Policy.policy_digest(ctx.scope, digest) == naming.digest
      end
    end

    test "of a workspace that serves no run configuration is given the workspace's default policy, without an image",
         ctx do
      no_policy_version!(ctx.scope.workspace)
      {run_id, run_key} = build!(ctx, {"forge.example.com", "acme/docs"})

      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      decoded = Jason.decode!(attached.resp_body)
      assert decoded["security_policy"]["egress"]["mode"] == "observe"
      refute Map.has_key?(decoded, "image")
      refute Map.has_key?(decoded["security_policy"], "image")
      assert run(run_id).configured_image == nil

      [digest] = digest_header(attached)

      assert [%ComposedConfiguration{run_configuration_id: nil, image: nil} = row] =
               Enum.filter(composed_rows(ctx), &(&1.digest == digest))

      assert Render.digest(row.document) == digest
      assert ComposedConfiguration.default_policy?(ctx.scope.workspace.id, digest)

      # A run of the workspace that does not build is given the document of no policy.
      {explore_id, explore_key} = explore!(ctx)
      explored = attach(ctx, explore_id, explore_key)
      assert explored.status == 200
      refute Map.has_key?(Jason.decode!(explored.resp_body), "security_policy")

      refute ComposedConfiguration.default_policy?(
               ctx.scope.workspace.id,
               List.first(digest_header(explored))
             )
    end
  end

  describe "what a run started in, on its reloads" do
    # A version of the baseline after `@naming`, whose policy sets another image and
    # allows one more host, so a reload that applies shows it.
    @renaming ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example","cdn.example","pkg.example"]},"image":"with-gpu"}})

    # The next version of the baseline, `document` written as it is.
    defp version!(ctx, document) do
      current = current!(ctx)

      Repo.insert!(%RunConfiguration{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        version: current.version + 1,
        document: document,
        digest: Render.digest(document),
        rendered_at: DateTime.utc_now()
      })
    end

    # The gateway's check of a reload against the run's start, as Forager makes it
    # (gateway/internal/run/run.go). A configuration's top-level image is `named`, "" for
    # none (`Read`, lines 459-463); the image it selects is that image, which must agree
    # with its policy's (`nameImage`, lines 499-503), else its policy's `image`, else the
    # default, "" here. The run's image is the one its start selected (line 212). A reload
    # is taken only when it names the start's top-level image, or none as the start did
    # (`decide`, lines 738-739), and selects the run's image (lines 740-744).
    defp named(body), do: Jason.decode!(body)["image"] || ""

    defp selected(body) do
      decoded = Jason.decode!(body)
      policy_image = (decoded["security_policy"] || %{})["image"]
      top_level = decoded["image"]

      # nameImage, lines 499-503: a top-level image and the policy's agree.
      if top_level && policy_image, do: assert(top_level == policy_image)
      top_level || policy_image || ""
    end

    defp assert_gateway_takes(attached, reloaded) do
      assert reloaded.status == 200
      # decide, lines 738-739: `named != r.named` refuses the reload.
      assert named(reloaded.resp_body) == named(attached.resp_body)
      # decide, lines 740-744: `r.cfg.Images.resolve(in.Policy.Image)` must be `r.img`.
      assert selected(reloaded.resp_body) == selected(attached.resp_body)
    end

    defp allowed(body), do: Jason.decode!(body)["security_policy"]["egress"]["allow"]

    # The run reports the digest it reloaded under: its answer names the same, the digest
    # maps back to `version`, and the run is behind nothing.
    defp assert_not_behind(ctx, run_id, digest, version) do
      {key, seed} = ctx.gateway_key
      event = wire_event(run_id, 3, "run.heartbeat", %{"elapsed_seconds" => 30})
      conn = signed_post(build_conn(), key.key_id, seed, [event], run_configuration: digest)
      assert response(conn, 202) == ""
      assert get_resp_header(conn, "x-qory-run-configuration") == [digest]

      assert Policy.policy_digest(ctx.scope, digest) == version.digest

      assert %{drift: false, reported: reported, in_force: in_force} =
               Policy.digests(ctx.scope, run(run_id))

      assert reported == version.digest
      assert in_force == version.digest
    end

    test "a run a node registered itself, under a policy that sets an image, is given it without",
         ctx do
      managed!(ctx)
      naming!(ctx)
      {run_id, run_key} = session!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200

      assert attached.resp_body ==
               attach_bytes(ComposedConfiguration.without_image(@naming), run(run_id))

      assert run(run_id).started_image_from == "none"

      renaming = version!(ctx, @renaming)
      reloaded = reload(ctx, run_id)
      assert_gateway_takes(attached, reloaded)
      assert selected(reloaded.resp_body) == ""
      assert allowed(reloaded.resp_body) == ["api.example", "cdn.example", "pkg.example"]
      assert_not_behind(ctx, run_id, List.first(digest_header(reloaded)), renaming)
    end

    test "a run that started with an image at the top level keeps it there", ctx do
      managed!(ctx)
      recorded!(ctx, @shop)
      {run_id, run_key} = explore!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      started = run(run_id)
      assert {started.started_image_from, started.started_image} == {"top_level", image(ctx)}
      assert started.configured_image == image(ctx)

      renaming = version!(ctx, @renaming)

      composed =
        ComposedConfiguration.compose(ComposedConfiguration.without_image(@renaming), image(ctx))

      digest = digest_of(composed, run_id)

      reloaded = reload(ctx, run_id)
      assert_gateway_takes(attached, reloaded)
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert digest_header(reloaded) == [digest]
      assert named(reloaded.resp_body) == image(ctx)
      assert selected(reloaded.resp_body) == image(ctx)
      assert allowed(reloaded.resp_body) == ["api.example", "cdn.example", "pkg.example"]
      assert run(run_id).configured_image == image(ctx)
      assert_not_behind(ctx, run_id, digest, renaming)
    end

    test "a run that started with no image is given the policy without the image it comes to name",
         ctx do
      managed!(ctx)
      {run_id, run_key} = explore!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      started = run(run_id)
      assert {started.started_image_from, started.started_image} == {"none", nil}

      renaming = version!(ctx, @renaming)
      composed = ComposedConfiguration.without_image(@renaming)
      digest = digest_of(composed, run_id)
      assert batch_digest(ctx, run_id, 2) == digest

      reloaded = reload(ctx, run_id)
      assert_gateway_takes(attached, reloaded)
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert digest_header(reloaded) == [digest]
      assert named(reloaded.resp_body) == ""
      assert selected(reloaded.resp_body) == ""
      assert allowed(reloaded.resp_body) == ["api.example", "cdn.example", "pkg.example"]
      assert run(run_id).configured_image == nil

      assert [%ComposedConfiguration{image: nil} = row] =
               Enum.filter(composed_rows(ctx), &(&1.digest == digest))

      assert row.run_configuration_id == renaming.id
      assert_not_behind(ctx, run_id, digest, renaming)

      without_security(fn ->
        assert json_response(reload(ctx, run_id), 404) == %{"error" => "not_found"}
      end)
    end

    test "a run that started under no policy and no image is given a policy made mid-run without its image",
         ctx do
      no_policy_version!(ctx.scope.workspace)
      {run_id, run_key} = explore!(ctx)
      attached = attach(ctx, run_id, run_key)
      assert attached.status == 200
      assert digest_header(attached) == [digest_of(Render.no_policy_document(), run_id)]
      assert run(run_id).started_image_from == "none"

      managed!(ctx)
      renaming = version!(ctx, @renaming)
      composed = ComposedConfiguration.without_image(@renaming)

      reloaded = reload(ctx, run_id)
      assert_gateway_takes(attached, reloaded)
      assert reloaded.resp_body == reload_bytes(composed, run(run_id))
      assert allowed(reloaded.resp_body) == ["api.example", "cdn.example", "pkg.example"]
      assert_not_behind(ctx, run_id, digest_of(composed, run_id), renaming)

      without_security(fn ->
        assert json_response(reload(ctx, run_id), 404) == %{"error" => "not_found"}
      end)
    end
  end
end

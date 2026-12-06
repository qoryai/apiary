defmodule ApiaryWeb.RegistryTokenTest do
  # The registry token route (`GET /registry/token`) and what a run gains for it: the
  # registry credential and the path rules in its run configuration, the credential's
  # value in the secrets request, and each token and refusal. Not async: the features and
  # the registry's settings are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog, only: [with_log: 1]
  import Apiary.ContractFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures

  alias Apiary.{InstanceConfig, Policy, Registry, Repo, SealedOpen, SigningKey}
  alias Apiary.Adapters.Collection
  alias Apiary.Contract.Ed25519
  alias Apiary.Environments.Record
  alias Apiary.Registry.{Credential, Names, RunAccess}
  alias Apiary.Runs.{RateLimit, Registration, Run, Target}
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :registry

  @service "registry.test.example"
  @base ["/v2/", "/v2/shared/*"]

  setup do
    %{scope: scope} = sign_up_fixture()
    {:ok, _rule} = Policy.allow(scope, nil, %{host: "git.example"})
    %{scope: scope}
  end

  # A run of the workspace's queue with a model key, attached by its gateway, whose
  # target has a row, as a collection's assignment makes it.
  defp reader(%{scope: scope}) do
    ctx = sealed_run_fixture(scope)
    Map.merge(ctx, %{target: target_name(scope, "forge.example.com", "acme/shop")})
  end

  # A run of the queue that builds its target's environment image, with a model key,
  # attached by its gateway: its target has a collection with an `environment_ref`.
  defp build(%{scope: scope}) do
    ctx = sealed_run_fixture(scope, build: true)
    collection = ctx.collection

    Map.merge(ctx, %{
      target: target_name(scope, collection.target_system, collection.target_path)
    })
  end

  # The build of the run's run of the queue as the claim reads it before it inserts the
  # run (`Apiary.Dispatches.Handover`): a bare run, with no documents.
  defp bare_run(ctx) do
    organisation_id = ctx.scope.organisation.id
    workspace_id = ctx.scope.workspace.id
    target = Target.dispatched(ctx.run.dispatch_run_id)

    %Run{
      organisation_id: organisation_id,
      workspace_id: workspace_id,
      dispatch_run_id: ctx.run.dispatch_run_id,
      target_id: Target.id_of(organisation_id, workspace_id, target)
    }
  end

  # The run, attached, as the lost-run check leaves it 300 seconds after its loss, its
  # backstop ahead, with whatever else `changes` sets.
  defp lost!(ctx, changes) do
    now = DateTime.utc_now()

    # Each call starts again from a lost run with no end, whatever an earlier call set.
    set = [
      state: "lost",
      lost_at: DateTime.add(now, -300, :second),
      backstop_at: DateTime.add(now, 3600, :second),
      silenced_at: nil,
      exited_at: nil,
      exit_state: nil,
      events_pruned_at: nil
    ]

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: Keyword.merge(set, changes)
      )
  end

  # A registry credential of `kind` for `run`, as a seal stores it.
  defp issue(run, kind \\ :registry) do
    secret = Credential.new_secret()
    :ok = Credential.store(run, kind, secret)
    secret
  end

  defp target_row(scope, system, path),
    do:
      Target.insert_new(scope.organisation.id, scope.workspace.id, [
        Apiary.NodesFixtures.target_key(%{system: system, path: path})
      ])

  defp target_name(scope, system, path) do
    public_id =
      Repo.one!(
        from t in Target,
          where: t.workspace_id == ^scope.workspace.id and t.system == ^system,
          where: t.path == ^path,
          select: t.public_id
      )

    Names.target_name(InstanceConfig.registry_instance(), scope.organisation.id, public_id)
  end

  defp document(ctx), do: Jason.decode!(ctx.attached.settings)

  defp registry_paths(ctx),
    do: document(ctx)["security_policy"]["egress"]["paths"][@service]

  defp environment(ctx) do
    [name] =
      for "/v2/" <> rest <- registry_paths(ctx),
          String.contains?(rest, "/environments/"),
          String.ends_with?(rest, "/blobs/*"),
          do: String.replace_suffix(rest, "/blobs/*", "")

    name
  end

  defp token(user, secret, query, method \\ :get) do
    conn =
      if user,
        do:
          put_req_header(
            build_conn(),
            "authorization",
            Plug.BasicAuth.encode_basic_auth(user, secret)
          ),
        else: build_conn()

    dispatch(conn, @endpoint, method, "/registry/token?" <> URI.encode_query(query), nil)
  end

  defp token_for(%{run: run, secret: secret}, query), do: token(run.public_id, secret, query)

  # A token request with the build's credential, `registry_build`.
  defp build_token(%{run: run, build_secret: secret}, query),
    do: token(Credential.username(run, :registry_build), secret, query)

  defp stored_event(run, type) do
    now = DateTime.utc_now()

    Repo.insert!(%Apiary.Runs.Event{
      run_id: run.id,
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      node_event_id: Ecto.UUID.generate(),
      sequence: 1_000 + System.unique_integer([:positive]),
      type: type,
      time: now,
      data: %{},
      received_at: now
    })
  end

  defp scopes(names_actions),
    do: [{"service", @service} | for(scope <- names_actions, do: {"scope", scope})]

  defp access(conn) do
    assert conn.status == 200, conn.resp_body
    claims(Jason.decode!(conn.resp_body)["token"])["access"]
  end

  defp claims(token) do
    [_header, claims, _signature] = String.split(token, ".")
    Jason.decode!(Base.url_decode64!(claims, padding: false))
  end

  # The answer's `expires_in`, and the seconds from its `issued_at` to its token's `exp`.
  defp lifetimes(conn) do
    assert conn.status == 200, conn.resp_body
    body = Jason.decode!(conn.resp_body)
    {:ok, issued_at, 0} = DateTime.from_iso8601(body["issued_at"])
    {body["expires_in"], claims(body["token"])["exp"] - DateTime.to_unix(issued_at)}
  end

  defp error(conn) do
    assert %{"errors" => [%{"code" => code, "message" => message}]} =
             Jason.decode!(conn.resp_body)

    {conn.status, code, message}
  end

  defp seal(ctx, credentials) do
    {key, seed} = ctx.secrets_key
    body = secrets_request(ctx.run, ctx.attached.digest, credentials, SignedRequest.now())

    signed_post(build_conn(), key.key_id, seed, body,
      target: "/v1/secrets",
      content_type: "application/json",
      delivery: nil
    )
  end

  defp open(ctx, conn) do
    {key, seed} = ctx.secrets_key

    assert {:ok, plaintext, _sealed} =
             SealedOpen.open(conn.resp_body, %{
               access_key_id: key.key_id,
               run_id: ctx.run.node_run_id,
               run_configuration: ctx.attached.digest,
               signing_public_key: SigningKey.current().public_key,
               x25519_private_key: SealedOpen.x25519_private_key(seed)
             })

    Jason.decode!(plaintext)
  end

  defp registry_value(plaintext, name \\ "registry") do
    [value] = for %{"credential" => ^name, "value" => v} <- plaintext["values"], do: v
    value
  end

  describe "a run of the queue" do
    setup ctx do
      ctx = reader(ctx)
      Map.put(ctx, :secret, issue(ctx.run))
    end

    test "gains the registry credential, the hosts and the path rules", ctx do
      document = document(ctx)
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
      host = RunAccess.instance_host()

      assert [%{"name" => model}, registry] = document["credentials"]
      assert model == "#{ctx.provider.public_id}-1"

      assert registry == %{
               "name" => "registry",
               "apply" => [
                 %{
                   "hosts" => [host],
                   "scheme" => "basic",
                   "username" => ctx.run.public_id,
                   "paths" => ["/registry/token"]
                 }
               ]
             }

      refute Map.has_key?(document, "harness_hidden")

      egress = document["security_policy"]["egress"]
      assert host in egress["allow"] and @service in egress["allow"]
      assert host in egress["allow_first"] and @service in egress["allow_first"]

      t = ctx.target

      assert registry_paths(ctx) ==
               @base ++
                 ["/v2/#{t}/manifests/sha256:*", "/v2/#{t}/blobs/*", "/v2/#{t}/referrers/*"]
    end

    test "is sealed the registry credential after its model key, and a new seal replaces it",
         ctx do
      credentials = ["#{ctx.provider.public_id}-1", "registry"]
      conn = seal(ctx, credentials)
      assert conn.status == 200, conn.resp_body
      plaintext = open(ctx, conn)
      assert plaintext["credentials"] == Enum.sort(credentials)
      assert Enum.map(plaintext["values"], & &1["credential"]) == Enum.sort(credentials)
      first = registry_value(plaintext)
      assert {:ok, %Run{id: id}, :registry} = Credential.verify(ctx.run.public_id, first)
      assert id == ctx.run.id

      second = registry_value(open(ctx, seal(ctx, credentials)))
      assert first != second
      assert Credential.verify(ctx.run.public_id, first) == :error
      assert {:ok, _run, :registry} = Credential.verify(ctx.run.public_id, second)

      assert token(ctx.run.public_id, second, scopes(["repository:#{ctx.target}:pull"])).status ==
               200

      assert {401, "UNAUTHORIZED", _message} =
               error(token(ctx.run.public_id, first, scopes(["repository:#{ctx.target}:pull"])))
    end

    test "is sealed the model key alone for a request that names it alone, its secret kept",
         ctx do
      conn = seal(ctx, ["#{ctx.provider.public_id}-1"])
      assert conn.status == 200, conn.resp_body
      plaintext = open(ctx, conn)
      assert plaintext["credentials"] == ["#{ctx.provider.public_id}-1"]
      assert [%{"credential" => model}] = plaintext["values"]
      assert model == "#{ctx.provider.public_id}-1"
      # The credential stored before stays the one that matches.
      assert {:ok, _run, :registry} = Credential.verify(ctx.run.public_id, ctx.secret)
    end

    test "is sealed a new registry secret alone for a request that names it alone", ctx do
      seals = fn ->
        Repo.aggregate(
          from(e in Apiary.Audit.Entry, where: e.action == "secret.seal"),
          :count
        )
      end

      before = seals.()
      conn = seal(ctx, ["registry"])
      assert conn.status == 200, conn.resp_body
      plaintext = open(ctx, conn)
      assert plaintext["credentials"] == ["registry"]
      assert [%{"credential" => "registry"}] = plaintext["values"]
      refute Jason.encode!(plaintext) =~ model_key()

      assert {:ok, _run, :registry} =
               Credential.verify(ctx.run.public_id, registry_value(plaintext))

      assert Credential.verify(ctx.run.public_id, ctx.secret) == :error
      # No model key sealed, so no seal recorded.
      assert seals.() == before
    end

    test "is refused a request out of the run configuration's order", ctx do
      conn = seal(ctx, ["registry", "#{ctx.provider.public_id}-1"])
      assert conn.status == 409
      assert Jason.decode!(conn.resp_body)["error"] == "credentials_differ"
      assert {:ok, _run, :registry} = Credential.verify(ctx.run.public_id, ctx.secret)
    end

    test "is sealed nothing for a key of its gateway not allowed stored secrets", ctx do
      # A key of the gateway made in a browser after the handover, without the flag. With
      # the feature on, the key passes the flag's check and the run's run key does not
      # list it: `404`, as for any key of the gateway the run key does not list.
      %{access_key: plain, secret: seed} =
        Apiary.ContractFixtures.contract_key_fixture(ctx.scope, node: ctx.gateway)

      conn =
        seal(%{ctx | secrets_key: {plain, seed}}, ["#{ctx.provider.public_id}-1", "registry"])

      assert {conn.status, Jason.decode!(conn.resp_body)["error"]} == {404, "not_found"}
      assert Credential.verify(ctx.run.public_id, ctx.secret) |> elem(0) == :ok
    end

    test "is sealed the registry credential alone for a listed key not allowed stored secrets",
         ctx do
      # The claim ends a run with a model key whose gateway has such a key, so the test
      # writes the run's run key to list one.
      %{access_key: plain, secret: seed} =
        Apiary.ContractFixtures.contract_key_fixture(ctx.scope, node: ctx.gateway)

      refute plain.allow_secrets
      payload = Jason.decode!(ctx.run.run_key_payload)
      keys = [%{"alg" => "ed25519", "public_key" => Ed25519.encode(plain.public_key)}]
      listed = Jason.encode!(%{payload | "gateway_public_key" => keys})

      {1, _} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [run_key_payload: listed]
        )

      ctx = %{ctx | secrets_key: {plain, seed}}

      conn = seal(ctx, ["#{ctx.provider.public_id}-1", "registry"])
      assert {conn.status, Jason.decode!(conn.resp_body)["error"]} == {409, "secrets_not_allowed"}

      conn = seal(ctx, ["registry"])
      assert conn.status == 200, conn.resp_body
      plaintext = open(ctx, conn)
      assert [%{"credential" => "registry"}] = plaintext["values"]
      refute Jason.encode!(plaintext) =~ model_key()

      assert {:ok, _run, :registry} =
               Credential.verify(ctx.run.public_id, registry_value(plaintext))
    end

    # The gate checks the credential once, and the controller takes that check.
    test "the gate's check of the credential is the one the controller reads", ctx do
      conn =
        build_conn()
        |> put_req_header(
          "authorization",
          Plug.BasicAuth.encode_basic_auth(ctx.run.public_id, ctx.secret)
        )
        |> put_private(:phoenix_controller, ApiaryWeb.RegistryTokenController)

      {true, conn} = ApiaryWeb.Contract.RunFeatures.gate(conn, [:registry])

      # A credential changed after the gate's check: the controller reads the check.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [registry_credential_sha256: :crypto.hash(:sha256, "another")]
        )

      assert {:ok, %Run{id: id}, :registry} =
               ApiaryWeb.Contract.RunFeatures.verified_credential(
                 conn,
                 ctx.run.public_id,
                 ctx.secret
               )

      assert id == ctx.run.id
    end

    test "has its target's image name, to pull, and a run without a gateway has nothing",
         ctx do
      assert RunAccess.rights(ctx.run, :registry) == %{ctx.target => ["pull"]}
      direct = %{ctx.run | run_key_payload: nil, run_code_sha256: nil}
      refute RunAccess.applies?(direct)
      assert RunAccess.rights(direct, :registry) == %{}
      assert RunAccess.member(direct) == nil
    end

    # A run keeps the features it was claimed with until it has ended
    # (`ApiaryWeb.Contract.RunFeatures`): the token route follows its run's.
    test "registry off since the claim: a token while the run is live, 404 once it ended",
         ctx do
      assert "registry" in Repo.get!(Run, ctx.run.id).features
      previous = Application.get_env(:apiary, :features)
      on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
      Application.put_env(:apiary, :features, previous -- [:registry])

      assert [_ | _] = access(token_for(ctx, scopes(["repository:#{ctx.target}:pull"])))

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [state: "completed"])

      conn = token_for(ctx, scopes(["repository:#{ctx.target}:pull"]))
      assert conn.status == 404
      refute conn.resp_body =~ "registry"
      refute RunAccess.applies?(Repo.get!(Run, ctx.run.id))
    end

    test "gets a signed token for its target's image, pull alone", ctx do
      {conn, log} =
        with_log(fn ->
          token_for(ctx, scopes(["repository:#{ctx.target}:pull,push"]))
        end)

      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      body = Jason.decode!(conn.resp_body)
      # A pull token's `exp` is 900 seconds after its issue; the client is told 890, so it
      # fetches a new one before the registry treats it as expired.
      assert body["expires_in"] == 890
      {:ok, issued_at, 0} = DateTime.from_iso8601(body["issued_at"])

      [header, payload, signature] = String.split(body["token"], ".")
      settings = Registry.settings()

      assert Jason.decode!(Base.url_decode64!(header, padding: false)) == %{
               "alg" => "ES256",
               "typ" => "JWT",
               "kid" => settings.kid
             }

      claims = claims(body["token"])
      assert claims["iss"] == ApiaryWeb.Endpoint.url()
      assert claims["aud"] == @service
      assert claims["sub"] == ctx.run.public_id
      assert claims["exp"] == DateTime.to_unix(issued_at) + 900
      assert claims["jti"] =~ ~r/\A[0-9a-f]{32}\z/

      assert claims["access"] == [
               %{"type" => "repository", "name" => ctx.target, "actions" => ["pull"]}
             ]

      {:ECPrivateKey, _version, _private, params, point, _attributes} = settings.key
      <<r::unsigned-big-256, s::unsigned-big-256>> = Base.url_decode64!(signature, padding: false)
      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})

      assert :public_key.verify(
               header <> "." <> payload,
               :sha256,
               der,
               {{:ECPoint, point}, params}
             )

      refute log =~ ctx.secret
      refute log =~ body["token"]
    end

    test "gets pull alone under shared/, never push, and nothing under upstream/", ctx do
      assert access(
               token_for(
                 ctx,
                 scopes([
                   "repository:shared/base:pull,push",
                   "repository:upstream/docker.io/library/alpine:pull,push"
                 ])
               )
             ) == [%{"type" => "repository", "name" => "shared/base", "actions" => ["pull"]}]
    end

    test "is refused with 401 when the request grants nothing, or has no scope", ctx do
      other = Names.target_name(InstanceConfig.registry_instance(), Ecto.UUID.generate(), "tg_x")

      message =
        "Ask only for images inside the run. The request contains no image that the run " <>
          "#{ctx.run.public_id} may pull or push."

      for query <- [
            scopes([]),
            scopes(["repository:#{other}:pull"]),
            scopes(["repository:shared/base:push", "repository::pull", "registry:catalog:*"]),
            scopes(["repository:#{ctx.target}:delete"])
          ] do
        conn = token_for(ctx, query)
        assert error(conn) == {401, "UNAUTHORIZED", message}
        assert get_resp_header(conn, "www-authenticate") == [~s(Basic realm="Qory Apiary")]
      end
    end
  end

  describe "the instance's host" do
    test "gets the token route as its one path rule where the document did not allow it",
         ctx do
      ctx = reader(ctx)
      host = RunAccess.instance_host()
      assert document(ctx)["security_policy"]["egress"]["paths"][host] == ["/registry/token"]
    end

    test "keeps the document's path rules for it, with the token route after them", ctx do
      {:ok, _rule} =
        Policy.allow(ctx.scope, nil, %{host: RunAccess.instance_host(), paths: ["/api/*"]})

      ctx = reader(ctx)
      host = RunAccess.instance_host()

      assert document(ctx)["security_policy"]["egress"]["paths"][host] ==
               ["/api/*", "/registry/token"]
    end

    test "gets no path rule where the document allowed it on every path", ctx do
      {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: RunAccess.instance_host()})
      ctx = reader(ctx)
      paths = document(ctx)["security_policy"]["egress"]["paths"]
      refute Map.has_key?(paths, RunAccess.instance_host())
      assert Map.has_key?(paths, @service)
    end

    test "gets the token route as its one path rule where the document denies it", ctx do
      {:ok, _rule} = Policy.deny(ctx.scope, nil, %{host: RunAccess.instance_host()})
      ctx = reader(ctx)
      host = RunAccess.instance_host()
      assert document(ctx)["security_policy"]["egress"]["paths"][host] == ["/registry/token"]
    end
  end

  describe "a build" do
    setup ctx do
      ctx = build(ctx)

      Map.merge(ctx, %{
        secret: issue(ctx.run),
        build_secret: issue(ctx.run, :registry_build)
      })
    end

    test "gains the build's credential and the push path rules for its target and environment image",
         ctx do
      # Both registry credentials on one host and path: the build's is `build_only`.
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document(ctx)) ==
               :ok

      username = Credential.username(ctx.run, :registry_build)
      host = RunAccess.instance_host()

      assert [
               %{"endpoint" => "https://api.anthropic.com"},
               %{"name" => "registry", "apply" => [%{"username" => public_id}]},
               %{
                 "name" => "registry_build",
                 "build_only" => true,
                 "apply" => [
                   %{
                     "hosts" => [^host],
                     "scheme" => "basic",
                     "username" => ^username,
                     "paths" => ["/registry/token"]
                   }
                 ]
               }
             ] = document(ctx)["credentials"]

      assert public_id == ctx.run.public_id
      assert username == ctx.run.public_id <> ".build"
      t = ctx.target
      e = environment(ctx)
      assert e =~ ~r|\A[0-9a-f]{16}/[0-9a-f]{16}/environments/[0-9a-f]{16}\z|
      id = ctx.run.node_run_id

      assert registry_paths(ctx) ==
               @base ++
                 [
                   "/v2/#{t}/manifests/#{id}",
                   "/v2/#{t}/manifests/sha256:*",
                   "/v2/#{t}/blobs/*",
                   "/v2/#{t}/referrers/*",
                   "/v2/#{e}/manifests/#{id}",
                   "/v2/#{e}/manifests/sha256:*",
                   "/v2/#{e}/blobs/*",
                   "/v2/#{e}/referrers/*"
                 ]
    end

    test "is sealed both registry credentials, each with a separate secret, stored once sealed",
         ctx do
      conn = seal(ctx, [hd(document(ctx)["credentials"])["name"], "registry", "registry_build"])
      assert conn.status == 200, conn.resp_body
      plaintext = open(ctx, conn)
      pull = registry_value(plaintext, "registry")
      push = registry_value(plaintext, "registry_build")
      refute pull == push

      assert {:ok, _run, :registry} = Credential.verify(ctx.run.public_id, pull)
      username = Credential.username(ctx.run, :registry_build)
      assert {:ok, _run, :registry_build} = Credential.verify(username, push)

      # Each secret matches its credential alone.
      assert Credential.verify(ctx.run.public_id, push) == :error
      assert Credential.verify(username, pull) == :error
    end

    test "a run that does not build has no build credential to verify", ctx do
      # A run of another target of the workspace, claimed by the same pool, which waits on
      # no build.
      work_item =
        Apiary.WorkItemsFixtures.work_item_fixture(ctx.scope,
          external_ref: "acme/docs#1",
          target_path: "acme/docs"
        )

      {:ok, queued} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)
      %{run: reader} = handed_over(ctx.scope, ctx.key, queued, %{})
      username = Credential.username(reader, :registry_build)
      assert Credential.verify(username, ctx.build_secret) == :error
      assert RunAccess.credentials(reader) == [:registry]
      assert RunAccess.credentials(ctx.run) == [:registry, :registry_build]
    end

    test "pushes with registry_build alone; registry pulls its target", ctx do
      # The claim gave the build and sent it its places in its documents.
      assert {:ok, _image, {:destination, _place}} = Apiary.Dispatches.Built.sent(ctx.run)
      e = environment(ctx)
      query = scopes(["repository:#{ctx.target}:pull,push", "repository:#{e}:pull,push"])

      assert RunAccess.rights(ctx.run, :registry) == %{ctx.target => ["pull"]}

      assert RunAccess.rights(ctx.run, :registry_build) == %{
               ctx.target => ["pull", "push"],
               e => ["pull", "push"]
             }

      conn = token_for(ctx, query)

      assert access(conn) == [
               %{"type" => "repository", "name" => ctx.target, "actions" => ["pull"]}
             ]

      assert lifetimes(conn) == {890, 900}

      # A push alone with the pull credential grants nothing.
      for name <- [ctx.target, e] do
        assert {401, "UNAUTHORIZED", _message} =
                 error(token_for(ctx, scopes(["repository:#{name}:push"])))
      end

      conn = build_token(ctx, query)

      assert access(conn) == [
               %{"type" => "repository", "name" => ctx.target, "actions" => ["pull", "push"]},
               %{"type" => "repository", "name" => e, "actions" => ["pull", "push"]}
             ]

      # A token that grants push lives 120 seconds, and the client is told 110.
      assert lifetimes(conn) == {110, 120}

      # A pull alone with the build's credential lives 900 seconds, and the client is told
      # 890.
      conn = build_token(ctx, scopes(["repository:#{ctx.target}:pull"]))
      assert lifetimes(conn) == {890, 900}
    end

    for type <- ["dev.qory.run.built", "dev.qory.session.started"] do
      test "may push no more once the run has a stored #{type} event", ctx do
        e = environment(ctx)
        query = scopes(["repository:#{ctx.target}:pull,push", "repository:#{e}:pull,push"])
        _event = stored_event(ctx.run, unquote(type))

        assert RunAccess.rights(ctx.run, :registry_build) == %{ctx.target => ["pull"]}
        conn = build_token(ctx, query)

        assert access(conn) == [
                 %{"type" => "repository", "name" => ctx.target, "actions" => ["pull"]}
               ]

        assert lifetimes(conn) == {890, 900}

        assert {401, "UNAUTHORIZED", _message} =
                 error(build_token(ctx, scopes(["repository:#{e}:push"])))
      end
    end

    test "keeps registry_build, unchanged, in a reload after its build is recorded, and pushes no more",
         ctx do
      before = document(ctx)["credentials"]
      assert Enum.any?(before, &(&1["name"] == "registry_build"))
      _event = stored_event(ctx.run, "dev.qory.run.built")

      # The gateway refuses a reload whose credentials differ from the run's start: the
      # entry comes from the claim alone, and its push ends here.
      {key, _seed} = ctx.secrets_key

      assert {:ok, %{settings: settings}} =
               Registration.fetch(key, ctx.run.node_run_id, instance_id())

      assert Jason.decode!(settings)["credentials"] == before
      assert RunAccess.credentials(Repo.reload!(ctx.run)) == [:registry, :registry_build]

      e = environment(ctx)

      assert {401, "UNAUTHORIZED", _message} =
               error(build_token(ctx, scopes(["repository:#{e}:push"])))

      assert {401, "UNAUTHORIZED", _message} =
               error(build_token(ctx, scopes(["repository:#{ctx.target}:push"])))
    end

    test "may push its environment image as its claim sent it, whatever a record has after; a claim after sends the image to pull",
         ctx do
      e = environment(ctx)
      query = scopes(["repository:#{ctx.target}:pull,push", "repository:#{e}:pull,push"])
      paths = registry_paths(ctx)

      push = [
        %{"type" => "repository", "name" => ctx.target, "actions" => ["pull", "push"]},
        %{"type" => "repository", "name" => e, "actions" => ["pull", "push"]}
      ]

      assert access(build_token(ctx, query)) == push

      # A build's report stores the environment image beside the target's image.
      image = "#{@service}/#{e}@sha256:" <> String.duplicate("0", 64)
      record_image!(ctx, ctx.target, image)

      # The run keeps what its documents sent: push, and the same path rules, so the run
      # configuration's digest stays as it was.
      assert access(build_token(ctx, query)) == push
      assert RunAccess.member(Repo.get!(Run, ctx.run.id)).paths == paths

      for rule <- ["manifests/sha256:*", "blobs/*", "referrers/*"],
          do: assert("/v2/#{e}/#{rule}" in paths)

      # A claim from now on sends the image to start from, to pull alone.
      assert %{environment: {:image, ^image}} = RunAccess.destinations(bare_run(ctx))
    end

    test "pushes nowhere once a listing changes its collection's target after the claim",
         ctx do
      e = environment(ctx)
      :ok = target_row(ctx.scope, "code.example.com", "acme/other")
      other = target_name(ctx.scope, "code.example.com", "acme/other")

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [target_system: "code.example.com", target_path: "acme/other"]
        )

      # The entry stays, as the run's gateway refuses a reload whose credentials differ
      # from the run's start; its rights end here.
      run = Repo.get!(Run, ctx.run.id)
      assert RunAccess.rights(run, :registry_build) == %{ctx.target => ["pull"]}
      assert RunAccess.credentials(run) == [:registry, :registry_build]

      query =
        scopes([
          "repository:#{ctx.target}:pull,push",
          "repository:#{other}:pull,push",
          "repository:#{e}:pull,push"
        ])

      assert access(build_token(ctx, query)) == [
               %{"type" => "repository", "name" => ctx.target, "actions" => ["pull"]}
             ]

      assert RunAccess.member(run).paths ==
               @base ++
                 [
                   "/v2/#{ctx.target}/manifests/sha256:*",
                   "/v2/#{ctx.target}/blobs/*",
                   "/v2/#{ctx.target}/referrers/*"
                 ]
    end

    test "never pushes under shared/, and gets nothing under upstream/", ctx do
      assert access(
               build_token(
                 ctx,
                 scopes([
                   "repository:shared/base:push,pull",
                   "repository:upstream/quay.io/example/tool:push,pull"
                 ])
               )
             ) == [%{"type" => "repository", "name" => "shared/base", "actions" => ["pull"]}]

      assert {401, "UNAUTHORIZED", _message} =
               error(build_token(ctx, scopes(["repository:shared/base:push"])))
    end
  end

  describe "a build its claim gave" do
    # A run of the queue with a model key whose claim gave it the build, so the claim
    # computed the two places and sent them in the `build` member of its documents.
    setup ctx do
      ctx = sealed_run_fixture(ctx.scope, build: :claim)

      Map.merge(ctx, %{
        secret: issue(ctx.run),
        build_secret: issue(ctx.run, :registry_build)
      })
    end

    # The names of the places in the `build` member of the run's documents, without
    # `<QORY_REGISTRY>/`.
    defp stored_names(ctx) do
      build = sent(ctx.run, "build")
      "#{@service}/" <> target = build["image_destination"]
      "#{@service}/" <> environment = build["environment_destination"]
      {target, environment}
    end

    # The image a build reports, as `dev.qory.run.built` has it, at the places `t` and `e`.
    defp built_data(t, e) do
      digest = String.duplicate("7a1c", 16)

      %{
        "image" => "#{@service}/#{t}@sha256:#{digest}",
        "size" => 1,
        "commit" => String.duplicate("a", 40),
        "environment_ref" => "env-1",
        "environment_image" => "#{@service}/#{e}@sha256:#{digest}"
      }
    end

    defp build_rights(ctx), do: RunAccess.rights(Repo.get!(Run, ctx.run.id), :registry_build)

    defp reloaded_paths(ctx) do
      {key, _seed} = ctx.secrets_key

      assert {:ok, %{settings: settings}} =
               Registration.fetch(key, ctx.run.node_run_id, instance_id())

      Jason.decode!(settings)["security_policy"]["egress"]["paths"][@service]
    end

    test "has one place for each image: the documents', its path rules', its token's and Built's",
         ctx do
      queued = Repo.get!(Apiary.Dispatches.DispatchRun, ctx.run.dispatch_run_id)
      assert Apiary.Dispatches.DispatchRun.builds?(queued)
      assert Repo.exists?(from k in Apiary.Runs.ModelKey, where: k.run_id == ^ctx.run.id)

      {t, e} = stored_names(ctx)
      assert t == target_name(ctx.scope, ctx.collection.target_system, ctx.collection.target_path)
      assert e =~ ~r|\A[0-9a-f]{16}/[0-9a-f]{16}/environments/[0-9a-f]{16}\z|

      # The path rules of the run configuration at the attach and at a reload.
      for paths <- [registry_paths(ctx), reloaded_paths(ctx)],
          name <- [t, e],
          do: assert("/v2/#{name}/blobs/*" in paths)

      # The token route grants push on both.
      query = scopes(["repository:#{t}:pull,push", "repository:#{e}:pull,push"])

      assert access(build_token(ctx, query)) == [
               %{"type" => "repository", "name" => t, "actions" => ["pull", "push"]},
               %{"type" => "repository", "name" => e, "actions" => ["pull", "push"]}
             ]

      # A report of images at both places passes Built's check.
      assert Apiary.Dispatches.Built.check(Repo.get!(Run, ctx.run.id), built_data(t, e)) == :ok

      # A change after the claim that changes the computed environment name, here the
      # architecture the claim wrote with the build and a policy save, moves none of the
      # places.
      paths = registry_paths(ctx)
      rights = build_rights(ctx)

      {1, _rows} =
        Repo.update_all(
          from(d in Apiary.Dispatches.DispatchRun, where: d.id == ^ctx.run.dispatch_run_id),
          set: [environment_arch: "arm64"]
        )

      {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: "other.example"})

      # Without documents, or with documents that cannot be read, the run has no names:
      # they are never computed again.
      assert_no_names(ctx)

      assert build_rights(ctx) == rights
      assert RunAccess.member(Repo.get!(Run, ctx.run.id)).paths == paths
      assert reloaded_paths(ctx) == paths

      assert access(build_token(ctx, query)) == [
               %{"type" => "repository", "name" => t, "actions" => ["pull", "push"]},
               %{"type" => "repository", "name" => e, "actions" => ["pull", "push"]}
             ]

      assert Apiary.Dispatches.Built.check(Repo.get!(Run, ctx.run.id), built_data(t, e)) == :ok
    end

    test "computes its places for the claim's bare run alone, never for the stored run",
         ctx do
      {t, e} = stored_names(ctx)

      # The claim computes them for its bare run, not yet inserted, as it sent them.
      assert RunAccess.destinations(bare_run(ctx)) == %{
               image_destination: "#{@service}/#{t}",
               environment: {:destination, "#{@service}/#{e}"}
             }

      # The stored run without documents it can read has no names.
      assert_no_names(ctx)
    end

    test "reads the places a run was sent before the key changed, and an environment image to pull, as the documents sent it",
         ctx do
      {t, _e} = stored_names(ctx)

      # A run claimed before this key: its documents have another environment name.
      old =
        "#{InstanceConfig.registry_instance()}/#{Names.organisation(ctx.scope.organisation.id)}" <>
          "/environments/0123456789abcdef"

      rewrite_build!(ctx, fn build ->
        Map.put(build, "environment_destination", "#{@service}/#{old}")
      end)

      assert build_rights(ctx) == %{t => ["pull", "push"], old => ["pull", "push"]}
      assert "/v2/#{old}/blobs/*" in RunAccess.member(Repo.get!(Run, ctx.run.id)).paths

      # Documents with the image the build starts from: the rights on its name come from
      # the documents, pull alone, whatever a record has.
      image = "#{@service}/#{old}@sha256:" <> String.duplicate("0", 64)

      rewrite_build!(ctx, fn build ->
        build |> Map.delete("environment_destination") |> Map.put("environment_image", image)
      end)

      assert build_rights(ctx) == %{t => ["pull", "push"], old => ["pull"]}
      paths = RunAccess.member(Repo.get!(Run, ctx.run.id)).paths
      assert "/v2/#{old}/blobs/*" in paths and "/v2/#{old}/manifests/sha256:*" in paths

      assert access(build_token(ctx, scopes(["repository:#{old}:pull,push"]))) == [
               %{"type" => "repository", "name" => old, "actions" => ["pull"]}
             ]

      record_image!(ctx, t, image)
      assert build_rights(ctx) == %{t => ["pull", "push"], old => ["pull"]}

      data = built_data(t, old) |> Map.put("environment_image", image)
      assert Apiary.Dispatches.Built.check(Repo.get!(Run, ctx.run.id), data) == :ok

      # Once the image is cleared on the records, the rights stay as the documents sent
      # them.
      {:ok, 1} =
        Repo.transact(fn ->
          {:ok,
           Apiary.Environments.forget_environment_image(
             ctx.scope.workspace.id,
             image,
             DateTime.utc_now()
           )}
        end)

      assert %Record{environment_image: nil} =
               Repo.get_by!(Record, source_collection_id: ctx.collection.id)

      assert build_rights(ctx) == %{t => ["pull", "push"], old => ["pull"]}
    end

    # The stored run, with no documents and with documents that cannot be read: no rights
    # with either credential, and only the path rules every run has.
    defp assert_no_names(ctx) do
      for documents <- [nil, "not json"] do
        run = %{Repo.get!(Run, ctx.run.id) | run_documents: documents}
        assert RunAccess.rights(run, :registry_build) == %{}
        assert RunAccess.rights(run, :registry) == %{}
        assert RunAccess.member(run).paths == @base
      end
    end

    # Changes the `build` member of the run's documents with `fun`.
    defp rewrite_build!(ctx, fun) do
      run = Repo.get!(Run, ctx.run.id)
      documents = Jason.decode!(run.run_documents)
      documents = Map.update!(documents, "build", fun)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^run.id),
          set: [run_documents: Jason.encode!(documents)]
        )
    end

    # Gives the record the claim made for the run's collection the environment image
    # `image`, as a build's report stores one beside the image of the target `t`.
    defp record_image!(ctx, t, image) do
      now = DateTime.utc_now()
      target_image = "#{@service}/#{t}@sha256:" <> String.duplicate("7a1c", 16)

      {1, _rows} =
        Repo.update_all(
          from(r in Record, where: r.source_collection_id == ^ctx.collection.id),
          set: [
            image: target_image,
            environment_image: image,
            size: 1,
            commit: String.duplicate("a", 40),
            built_at: now,
            reported_ref: "env-1",
            built_ref: "env-1"
          ]
        )
    end
  end

  describe "the refusals" do
    setup ctx do
      ctx = reader(ctx)
      Map.put(ctx, :secret, issue(ctx.run))
    end

    test "405 for any method other than GET", ctx do
      for method <- [:post, :put, :delete, :patch] do
        conn = token(ctx.run.public_id, ctx.secret, scopes([]), method)

        assert error(conn) ==
                 {405, "UNSUPPORTED",
                  "Send the token request as a GET request. Only a GET request gets a " <>
                    "registry token here."}

        assert get_resp_header(conn, "allow") == ["GET"]
      end
    end

    test "401 without a registry credential", ctx do
      message =
        "Send the token request through the run's gateway, which adds the run's registry " <>
          "credential. The request has no registry credential."

      for conn <- [
            token(nil, nil, scopes(["repository:#{ctx.target}:pull"])),
            token(ctx.run.public_id, "", scopes(["repository:#{ctx.target}:pull"])),
            build_conn()
            |> put_req_header("authorization", "Bearer x")
            |> get("/registry/token?service=#{@service}")
          ] do
        assert error(conn) == {401, "UNAUTHORIZED", message}
        assert get_resp_header(conn, "www-authenticate") == [~s(Basic realm="Qory Apiary")]
      end
    end

    test "401 for a credential that matches no run", ctx do
      message =
        "Send the token request through the gateway of a running run. The registry " <>
          "credential in the request matches no run."

      for {user, secret} <- [
            {ctx.run.public_id, ctx.secret <> "x"},
            {"run_unknown", ctx.secret},
            {String.duplicate("r", 65), ctx.secret}
          ] do
        assert error(token(user, secret, scopes(["repository:#{ctx.target}:pull"]))) ==
                 {401, "UNAUTHORIZED", message}
      end
    end

    test "401 for a run that ended, whatever the secret", ctx do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [state: "completed"])

      assert error(token_for(ctx, scopes(["repository:#{ctx.target}:pull"]))) ==
               {401, "UNAUTHORIZED",
                "Start a new run to pull or push images. The run #{ctx.run.public_id} has " <>
                  "ended, and its registry credential ended with it."}
    end

    test "200 for a run lost after its attach and not lost for good", ctx do
      lost!(ctx, [])
      conn = token_for(ctx, scopes(["repository:#{ctx.target}:pull"]))
      assert conn.status == 200
      assert %{"token" => _token} = Jason.decode!(conn.resp_body)
    end

    test "401 for a run lost for good, by its silence or past its backstop", ctx do
      for changes <- [
            [silenced_at: DateTime.add(DateTime.utc_now(), -60, :second)],
            [backstop_at: DateTime.add(DateTime.utc_now(), -1, :second)]
          ] do
        lost!(ctx, changes)

        assert error(token_for(ctx, scopes(["repository:#{ctx.target}:pull"]))) ==
                 {401, "UNAUTHORIZED",
                  "Start a new run to pull or push images. The run #{ctx.run.public_id} has " <>
                    "ended, and its registry credential ended with it."}
      end
    end

    test "400 for no service, or another one", ctx do
      fix = "Set the registry's token service to #{@service}, the host in QORY_REGISTRY."

      assert error(token_for(ctx, [{"scope", "repository:#{ctx.target}:pull"}])) ==
               {400, "UNSUPPORTED", fix <> " The request has no service parameter."}

      assert error(token_for(ctx, [{"service", "other.example\nx"}])) ==
               {400, "UNSUPPORTED", fix <> " The request's service parameter is other.examplex."}
    end

    test "400 for more than 16 scope parameters, and none for scopes in one parameter", ctx do
      query = scopes(List.duplicate("repository:#{ctx.target}:pull", 17))

      assert error(token_for(ctx, query)) ==
               {400, "UNSUPPORTED",
                "Send at most 16 scope parameters in one token request. The request has 17."}

      joined = Enum.join(List.duplicate("repository:#{ctx.target}:pull", 17), " ")
      assert {401, "UNAUTHORIZED", _message} = error(token_for(ctx, scopes([joined])))
    end

    test "429 after 120 tokens to the run in its window of 60 seconds", ctx do
      query = scopes(["repository:#{ctx.target}:pull"])
      key = {:registry_token, ctx.run.id}

      # A refusal after the credential matched gives its reservation back.
      for _ <- 1..130, do: assert(token_for(ctx, scopes([])).status == 401)
      assert token_for(ctx, query).status == 200

      for _ <- 1..119, do: assert({:ok, _started} = RateLimit.reserve(key, 120, 60_000))

      message =
        "Wait 1 minute, then try again. Qory Apiary issued 120 registry tokens to the " <>
          "run #{ctx.run.public_id} in the last 60 seconds, the limit."

      conn = token_for(ctx, query)
      assert error(conn) == {429, "TOOMANYREQUESTS", message}
      assert [retry_after] = get_resp_header(conn, "retry-after")
      assert String.to_integer(retry_after) in 1..60

      # Checked before the run's rights and its state are read.
      assert error(token_for(ctx, scopes([]))) == {429, "TOOMANYREQUESTS", message}

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [state: "completed"])

      assert error(token_for(ctx, query)) == {429, "TOOMANYREQUESTS", message}
    end

    test "401 with nothing granted for a run that does not go through a gateway", ctx do
      # A run its events created, with a registry credential stored as a seal stores one.
      run =
        ctx.scope
        |> Apiary.RunEventsFixtures.run_fixture(%{state: "running"})
        |> then(&Repo.get!(Run, &1.id))

      refute RunAccess.applies?(run)
      secret = issue(run)

      assert error(token(run.public_id, secret, scopes(["repository:shared/base:pull"]))) ==
               {401, "UNAUTHORIZED",
                "Ask only for images inside the run. The request contains no image that the " <>
                  "run #{run.public_id} may pull or push."}
    end

    test "503 when the token cannot be issued, with a line in the log", ctx do
      settings = Registry.settings()
      setting = Application.get_env(:apiary, :registry_setting)

      on_exit(fn ->
        Application.put_env(:apiary, Registry.Settings, settings)
        Application.put_env(:apiary, :registry_setting, setting)
      end)

      Application.delete_env(:apiary, Registry.Settings)
      Application.put_env(:apiary, :registry_setting, nil)

      {conn, log} = with_log(fn -> token_for(ctx, scopes(["repository:#{ctx.target}:pull"])) end)

      assert error(conn) ==
               {503, "UNAVAILABLE",
                "Try the pull or push again in 1 minute. If it fails again, contact support. " <>
                  "Qory Apiary could not issue a registry token."}

      assert log =~
               "Qory Apiary could not build the response to a registry token request: ArgumentError"

      refute log =~ ctx.secret
    end
  end

  test "the instance's registry name is nil, and nothing kept, on a schema without it" do
    assert Application.fetch_env(:apiary, :registry_instance) == :error

    # Each in a transaction rolled back, the column dropped inside it alone.
    for {read, expected} <- [
          {&InstanceConfig.record_registry_instance/0, nil},
          {&Apiary.Registry.InstanceName.start_link/0, :ignore}
        ] do
      assert {:error, ^expected} =
               Repo.transaction(fn ->
                 Repo.query!("ALTER TABLE instance_settings DROP COLUMN registry_instance")
                 Repo.rollback(read.())
               end)
    end

    assert Application.fetch_env(:apiary, :registry_instance) == :error
  end

  test "whether the instance has a registry, and the name's read for an image's place, write nothing" do
    Repo.query!("DELETE FROM instance_settings")
    assert Registry.configured?()
    assert InstanceConfig.read_registry_instance() == nil
    assert Repo.all(from s in "instance_settings", select: s.registry_instance) == []

    name = InstanceConfig.registry_instance()
    assert InstanceConfig.read_registry_instance() == name
  end

  test "the name made is kept as the node's copy where the node keeps one, so the row is written once" do
    config = Application.get_env(:apiary, Apiary.Registry.InstanceName)

    on_exit(fn ->
      Application.put_env(:apiary, Apiary.Registry.InstanceName, config)
      Application.delete_env(:apiary, :registry_instance)
    end)

    Application.put_env(:apiary, Apiary.Registry.InstanceName, enabled: true)
    name = InstanceConfig.registry_instance()
    assert Application.fetch_env(:apiary, :registry_instance) == {:ok, name}

    Repo.query!("DELETE FROM instance_settings")
    assert InstanceConfig.registry_instance() == name
    assert Repo.all(from s in "instance_settings", select: s.registry_instance) == []
  end

  test "the instance's registry name is made once and stored" do
    name = InstanceConfig.registry_instance()
    assert Names.instance?(name)
    assert InstanceConfig.record_registry_instance() == name

    assert Repo.one!(from s in "instance_settings", select: s.registry_instance) == name
  end

  describe "a run of the queue with a work entry" do
    @apply [
      %{"hosts" => ["git.example.com"], "scheme" => "bearer", "paths" => ["/{target.path}/*"]}
    ]
    @entry_apply [
      %{"hosts" => ["git.example.com"], "scheme" => "bearer", "paths" => ["/acme/shop/*"]}
    ]

    setup %{scope: scope} do
      sealed_run_fixture(scope, work: @apply)
    end

    test "keeps its registry secret at a renewal of work-1 alone", ctx do
      credential = &Apiary.WorkCredentialStub.credential(&1, @entry_apply)
      Apiary.WorkCredentialStub.issue(ctx.adapter_seed, credential.("fixture-work-token-start"))
      credentials = ["#{ctx.provider.public_id}-1", "registry", "work-1"]
      conn = seal(ctx, credentials)
      assert conn.status == 200, conn.resp_body
      assert Enum.map(open(ctx, conn)["values"], & &1["credential"]) == Enum.sort(credentials)
      hash = Repo.get!(Run, ctx.run.id).registry_credential_sha256
      assert is_binary(hash)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [state: "running"])

      Apiary.WorkCredentialStub.issue(ctx.adapter_seed, credential.("fixture-work-token-renewed"))
      conn = seal(ctx, ["work-1"])
      assert conn.status == 200, conn.resp_body

      assert [%{"credential" => "work-1", "value" => "fixture-work-token-renewed"}] =
               open(ctx, conn)["values"]

      assert Repo.get!(Run, ctx.run.id).registry_credential_sha256 == hash
    end
  end
end

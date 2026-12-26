defmodule Apiary.Runs.SecretsRequestTest do
  # A secrets request that names a run's stored secrets (`Apiary.Runs.RunSecrets`): a
  # secret with hosts by its credential (`secret-1` to `secret-N`), a secret without by
  # its name in `session_secrets`; the value of each, sealed for the run's gateway, and
  # each case in which the request is refused instead.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog, only: [with_log: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures
  import Apiary.WorkItemsFixtures, only: [ticket_target_fixture: 1]

  alias Apiary.Audit.Entry
  alias Apiary.{SealedOpen, Secrets, SigningKey}
  alias Apiary.Runs.{Run, RunSecrets, SecretsRequest}
  alias Apiary.Secrets.Value
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: [:factory, :secrets]

  @npm_token "npm-fixture-token-for-tests-only-4b1d"
  @pypi_token "pypi-fixture-token-for-tests-only-9e2c"
  @registry_token "registry-fixture-token-of-the-target-7c3a"
  @signing_value "fixture-session-value-1"
  @site_value "fixture-session-value-2"
  @values [@npm_token, @pypi_token, @registry_token, @signing_value, @site_value]

  @npm %{hosts: ["npm.example.com"], paths: ["/npm/*"], scheme: "bearer"}
  @pypi %{hosts: ["pypi.example.com"], paths: ["/simple/*"], scheme: "basic", username: "reader"}
  @registry %{hosts: ["registry.example.com"], scheme: "bearer"}

  # A sealed run of a target, claimed with these stored secrets: the workspace's
  # NPM_TOKEN, `secret-1`, and PYPI_TOKEN, `secret-2`, and the target's REGISTRY_TOKEN,
  # `secret-3`, with hosts; and the workspace's SIGNING_KEY and the target's SITE_KEY
  # without, its session secrets. The claim's log is kept.
  setup do
    %{scope: scope} = sign_up_fixture()
    {target, of} = ticket_target_fixture(scope)

    marked = fn _provider ->
      for {name, value, source, holder} <- [
            {"PYPI_TOKEN", @pypi_token, @pypi, :workspace},
            {"NPM_TOKEN", @npm_token, @npm, :workspace},
            {"REGISTRY_TOKEN", @registry_token, @registry, target},
            {"SIGNING_KEY", @signing_value, nil, :workspace},
            {"SITE_KEY", @site_value, nil, target}
          ] do
        attrs = %{name: name, value: value}
        attrs = if source, do: Map.put(attrs, :package_source, source), else: attrs
        {:ok, _secret} = Secrets.create_secret(scope, attrs, holder)
      end
    end

    {ctx, claim_log} =
      with_log(fn -> sealed_run_fixture(scope, before_claim: marked, work_item: of) end)

    {:ok, secrets} = Secrets.list_secrets(scope)
    {:ok, target_secrets} = Secrets.list_secrets(scope, target)

    Map.merge(ctx, %{
      scope: scope,
      target: target,
      claim_log: claim_log,
      npm: Enum.find(secrets, &(&1.name == "NPM_TOKEN")),
      pypi: Enum.find(secrets, &(&1.name == "PYPI_TOKEN")),
      signing: Enum.find(secrets, &(&1.name == "SIGNING_KEY")),
      registry: Enum.find(target_secrets, &(&1.name == "REGISTRY_TOKEN")),
      site: Enum.find(target_secrets, &(&1.name == "SITE_KEY")),
      model: "#{ctx.provider.public_id}-1"
    })
  end

  defp answer(ctx, credentials, opts \\ []) do
    {key, _seed} = Keyword.get(opts, :key, ctx.secrets_key)
    now = SignedRequest.now()
    body = secrets_request(ctx.run, ctx.attached.digest, credentials, now)
    SecretsRequest.answer(key, body, Apiary.ContractFixtures.instance_id(), now)
  end

  # A request that names `sessions` in `session_secrets`, and `credentials` where not nil.
  defp session_answer(ctx, credentials, sessions, opts \\ []) do
    {key, _seed} = Keyword.get(opts, :key, ctx.secrets_key)
    now = SignedRequest.now()

    body =
      Jason.encode!(
        Jason.OrderedObject.new(
          [version: 1, run_id: ctx.run.node_run_id, run_configuration: ctx.attached.digest] ++
            if(credentials, do: [credentials: credentials], else: []) ++
            [session_secrets: sessions, timestamp: now]
        )
      )

    assert Apiary.ForagerSchemas.validate("secrets-request.schema.json", body) == :ok
    SecretsRequest.answer(key, body, Apiary.ContractFixtures.instance_id(), now)
  end

  # The plaintext of an answer, as the gateway opens it, decoded.
  defp opened(ctx, body) do
    {key, seed} = ctx.secrets_key

    expected = %{
      access_key_id: key.key_id,
      run_id: ctx.run.node_run_id,
      run_configuration: ctx.attached.digest,
      signing_public_key: SigningKey.current().public_key,
      x25519_private_key: SealedOpen.x25519_private_key(seed)
    }

    assert {:ok, plaintext, _sealed} = SealedOpen.open(body, expected)
    assert Apiary.ForagerSchemas.validate("sealed-plaintext.schema.json", plaintext) == :ok
    Jason.decode!(plaintext)
  end

  defp refused(ctx, credentials, sessions \\ nil) do
    {result, log} =
      with_log(fn ->
        if sessions,
          do: session_answer(ctx, credentials, sessions),
          else: answer(ctx, credentials)
      end)

    for value <- @values, do: refute(log =~ value)
    refute log =~ "NPM_TOKEN"
    refute log =~ "SITE_KEY"
    {result, log}
  end

  defp row!(ctx, position),
    do:
      Repo.one!(from s in RunSecrets, where: s.run_id == ^ctx.run.id and s.position == ^position)

  defp seals, do: Repo.all(from e in Entry, where: e.action == "secret.seal")

  # The run's run key payload with `public_key` added to the gateway's keys it lists.
  defp list_key!(%Run{id: id}, public_key) do
    %Run{run_key_payload: payload} = Repo.get!(Run, id)
    %Jason.OrderedObject{values: values} = Jason.decode!(payload, objects: :ordered_objects)

    values =
      Enum.map(values, fn
        {"gateway_public_key", keys} ->
          entry =
            Jason.OrderedObject.new(
              alg: "ed25519",
              public_key: Apiary.Contract.Ed25519.encode(public_key)
            )

          {"gateway_public_key", keys ++ [entry]}

        member ->
          member
      end)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^id),
        set: [run_key_payload: Jason.encode!(Jason.OrderedObject.new(values))]
      )

    :ok
  end

  describe "the claim" do
    test "stored the run's secrets, with hosts first, each with the target it read it for",
         ctx do
      assert [
               %RunSecrets{position: 1, kind: :credential, name: "secret-1"} = npm,
               %RunSecrets{position: 2, kind: :credential, name: "secret-2"},
               %RunSecrets{position: 3, kind: :credential, name: "secret-3"} = registry,
               %RunSecrets{position: 4, kind: :session, name: "SIGNING_KEY"} = signing,
               %RunSecrets{position: 5, kind: :session, name: "SITE_KEY"} = site
             ] = RunSecrets.rows(ctx.run)

      assert {npm.secret_id, npm.target_id} == {ctx.npm.id, ctx.target.id}
      assert {registry.secret_id, registry.placeholder} == {ctx.registry.id, "REGISTRY_TOKEN"}
      assert registry.apply == [%{"hosts" => ["registry.example.com"], "scheme" => "bearer"}]
      assert {signing.secret_id, site.secret_id} == {ctx.signing.id, ctx.site.id}
    end
  end

  describe "a request that names a secret with hosts" do
    test "is answered the secret's value, sealed, with no apply and no expiry", ctx do
      assert {:ok, body} = answer(ctx, ["secret-1"])
      assert Apiary.ForagerSchemas.validate("secrets-answer.schema.json", body) == :ok

      assert opened(ctx, body) == %{
               "version" => 1,
               "run_configuration" => ctx.attached.digest,
               "credentials" => ["secret-1"],
               "values" => [%{"credential" => "secret-1", "value" => @npm_token}]
             }

      # The seal of a stored secret leaves no entry: that entry is the model key's.
      assert seals() == []
    end

    test "is answered each with the run's model key", ctx do
      # The names in the order of the run configuration, as the contract takes them.
      assert {:ok, body} = answer(ctx, [ctx.model, "secret-1", "secret-2"])

      assert %{"values" => values} = opened(ctx, body)

      assert Enum.sort_by(values, & &1["credential"]) ==
               Enum.sort_by(
                 [
                   %{"credential" => ctx.model, "value" => model_key()},
                   %{"credential" => "secret-1", "value" => @npm_token},
                   %{"credential" => "secret-2", "value" => @pypi_token}
                 ],
                 & &1["credential"]
               )

      assert [_model_key] = seals()
    end

    test "is answered a target's secret, read in the chain of the row's target", ctx do
      assert {:ok, body} = answer(ctx, ["secret-3"])

      assert %{"values" => [%{"credential" => "secret-3", "value" => @registry_token}]} =
               opened(ctx, body)

      # Read for no target, as the row would be for a run without one, it is not found.
      {1, _rows} =
        Repo.update_all(
          from(s in RunSecrets, where: s.run_id == ^ctx.run.id and s.position == 3),
          set: [target_id: nil]
        )

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-3"])
      assert log =~ "its stored secret 3 cannot be read (not_found)"
    end

    test "may be left out, and a name the run has none of is refused", ctx do
      assert {:ok, body} = answer(ctx, [ctx.model])
      assert %{"values" => [%{"credential" => model}]} = opened(ctx, body)
      assert model == ctx.model

      assert answer(ctx, ["secret-9"]) == {:error, :credentials_differ}
      assert answer(ctx, ["secret-1", "secret-9"]) == {:error, :credentials_differ}
      assert answer(ctx, ["secret-2", "secret-1"]) == {:error, :credentials_differ}
    end

    test "is still answered after the secret's hosts are removed: the run keeps its entry",
         ctx do
      {:ok, _unmarked} = Secrets.unmark_package_source(ctx.scope, ctx.npm)

      assert {:ok, body} = answer(ctx, ["secret-1"])
      assert %{"values" => [%{"value" => @npm_token}]} = opened(ctx, body)
    end
  end

  describe "a request that names session secrets" do
    test "alone is answered their values, sealed, in session_values and no credential",
         ctx do
      assert {:ok, body} = session_answer(ctx, nil, ["SIGNING_KEY", "SITE_KEY"])
      assert Apiary.ForagerSchemas.validate("secrets-answer.schema.json", body) == :ok

      # A workspace's secret and a target's.
      assert opened(ctx, body) == %{
               "version" => 1,
               "run_configuration" => ctx.attached.digest,
               "session_secrets" => ["SIGNING_KEY", "SITE_KEY"],
               "session_values" => [
                 %{"session_secret" => "SIGNING_KEY", "value" => @signing_value},
                 %{"session_secret" => "SITE_KEY", "value" => @site_value}
               ]
             }

      assert seals() == []

      assert {:ok, body} = session_answer(ctx, nil, ["SITE_KEY"])

      assert %{"session_values" => [%{"session_secret" => "SITE_KEY"}]} =
               plaintext = opened(ctx, body)

      refute Map.has_key?(plaintext, "credentials")
    end

    test "with credentials is answered both", ctx do
      assert {:ok, body} = session_answer(ctx, [ctx.model, "secret-3"], ["SIGNING_KEY"])

      assert %{
               "credentials" => credentials,
               "values" => values,
               "session_secrets" => ["SIGNING_KEY"],
               "session_values" => [
                 %{"session_secret" => "SIGNING_KEY", "value" => @signing_value}
               ]
             } = opened(ctx, body)

      assert Enum.sort(credentials) == Enum.sort([ctx.model, "secret-3"])
      assert %{"credential" => "secret-3", "value" => @registry_token} in values
      assert [_model_key] = seals()
    end

    test "out of the run's order, or not the run's, is refused credentials_differ", ctx do
      assert session_answer(ctx, nil, ["SITE_KEY", "SIGNING_KEY"]) ==
               {:error, :credentials_differ}

      assert session_answer(ctx, nil, ["OTHER_KEY"]) == {:error, :credentials_differ}

      assert session_answer(ctx, nil, ["SIGNING_KEY", "OTHER_KEY"]) ==
               {:error, :credentials_differ}

      # A secret with hosts is no session secret.
      assert session_answer(ctx, nil, ["NPM_TOKEN"]) == {:error, :credentials_differ}

      assert session_answer(ctx, [ctx.model], ["SIGNING_KEY", "PYPI_TOKEN"]) ==
               {:error, :credentials_differ}
    end

    test "is refused credential_unavailable for a value written after the claim", ctx do
      {:ok, _secret} = Secrets.set_value(ctx.scope, ctx.site, nil, "fixture-changed-value")

      assert {{:error, :credential_unavailable}, log} = refused(ctx, nil, ["SITE_KEY"])
      assert log =~ "its stored secret 5 cannot be read (value_changed)"
      refute log =~ "fixture-changed-value"

      # The workspace's is answered still.
      assert {:ok, body} = session_answer(ctx, nil, ["SIGNING_KEY"])
      assert %{"session_values" => [%{"value" => @signing_value}]} = opened(ctx, body)

      # A secret that is gone refuses the request too.
      {:ok, _deleted} = Secrets.delete_secret(ctx.scope, ctx.signing)

      assert {{:error, :credential_unavailable}, log} =
               refused(ctx, [ctx.model], ["SIGNING_KEY"])

      assert log =~ "its stored secret 4 cannot be read (not_found)"
    end
  end

  describe "a request under a second key of the gateway, enrolled with a code" do
    test "is answered the run's model key and stored secrets", ctx do
      %{access_key: %{key_id: id}, pair: pair} =
        Apiary.AccessKeysFixtures.enrolled_key_fixture(ctx.scope, ctx.gateway)

      {:ok, enrolled} = Apiary.AccessKeys.fetch_for_verification(id)

      # The run key lists it, as the claim writes it for a gateway that has two keys.
      list_key!(ctx.run, enrolled.public_key)
      ctx = %{ctx | secrets_key: {enrolled, pair.secret}}

      assert {:ok, body} = session_answer(ctx, [ctx.model, "secret-1"], ["SIGNING_KEY"])
      plaintext = opened(ctx, body)
      values = Map.new(plaintext["values"], &{&1["credential"], &1["value"]})
      assert values == %{ctx.model => model_key(), "secret-1" => @npm_token}
      assert [%{"value" => @signing_value}] = plaintext["session_values"]
    end
  end

  describe "a request that names a stored secret is refused" do
    test "secrets_not_allowed for the key of the run's pool", ctx do
      pool = {ctx.key, ctx.seed}

      for credentials <- [[ctx.model], ["secret-1"], [ctx.model, "secret-1"]],
          do: assert(answer(ctx, credentials, key: pool) == {:error, :secrets_not_allowed})

      assert session_answer(ctx, nil, ["SIGNING_KEY"], key: pool) ==
               {:error, :secrets_not_allowed}

      assert seals() == []
    end

    # The run key lists each key, as no claim writes it, so the refusal is the gateway's.
    test "not_found for a gateway of another workspace or organisation, as is the model key",
         ctx do
      for {key, _seed} = other <- other_gateway_keys_fixture(ctx.scope) do
        list_key!(ctx.run, key.public_key)

        for credentials <- [[ctx.model], ["secret-1"]],
            do: assert(answer(ctx, credentials, key: other) == {:error, :not_found})

        assert session_answer(ctx, nil, ["SIGNING_KEY"], key: other) == {:error, :not_found}
      end

      assert seals() == []
    end

    test "credential_unavailable for a secret that is gone", ctx do
      {:ok, _deleted} = Secrets.delete_secret(ctx.scope, ctx.npm)
      assert %RunSecrets{secret_id: nil} = row!(ctx, 1)

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-1"])
      assert log =~ "its stored secret 1 cannot be read (not_found)"

      # With the other one too: nothing is sealed.
      assert {{:error, :credential_unavailable}, _log} = refused(ctx, ["secret-1", "secret-2"])

      # The other secret is there, and its entry alone is answered.
      assert {:ok, body} = answer(ctx, ["secret-2"])

      assert %{"values" => [%{"credential" => "secret-2", "value" => @pypi_token}]} =
               opened(ctx, body)
    end

    test "credential_unavailable for a value written after the claim", ctx do
      {:ok, _secret} = Secrets.set_value(ctx.scope, ctx.npm, nil, "a-token-that-can-write")

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-1"])
      assert log =~ "its stored secret 1 cannot be read (value_changed)"
      refute log =~ "a-token-that-can-write"

      # The same value written again is another write.
      {:ok, _secret} = Secrets.set_value(ctx.scope, ctx.pypi, nil, @pypi_token)
      assert {{:error, :credential_unavailable}, _log} = refused(ctx, ["secret-2"])
    end

    test "credential_unavailable for a value that fails its integrity check", ctx do
      # The row's ciphertext changed in the database: the value does not decrypt, which
      # the read checks before the fingerprint.
      row = Repo.one!(from v in Value, where: v.secret_id == ^ctx.npm.id)
      forged = :crypto.strong_rand_bytes(byte_size(row.ciphertext))

      {1, _rows} =
        Repo.update_all(from(v in Value, where: v.id == ^row.id), set: [ciphertext: forged])

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-1"])
      assert log =~ "its stored secret 1 cannot be read (unavailable)"

      # The same with the claim's fingerprint moved with it, as by someone who writes both
      # tables.
      {1, _rows} =
        Repo.update_all(
          from(p in RunSecrets, where: p.run_id == ^ctx.run.id and p.position == 1),
          set: [fingerprint: :crypto.hash(:sha256, row.nonce <> forged)]
        )

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-1"])
      assert log =~ "its stored secret 1 cannot be read (unavailable)"
    end

    test "credential_unavailable for a secret of another workspace", ctx do
      %{scope: other} = sign_up_fixture()

      {:ok, theirs} =
        Secrets.create_secret(other, %{
          name: "THEIR_TOKEN",
          value: "their-token-for-tests-only",
          package_source: @npm
        })

      # The run's row, written past the claim, has their secret in place of the run's.
      {1, _rows} =
        Repo.update_all(
          from(p in RunSecrets, where: p.run_id == ^ctx.run.id and p.position == 1),
          set: [secret_id: theirs.id]
        )

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["secret-1"])
      assert log =~ "its stored secret 1 cannot be read (not_found)"
      refute log =~ "their-token-for-tests-only"
    end
  end

  describe "no value of a stored secret" do
    test "is in the run configuration, the run, its rows, the audit trail, its diagnostics or a log",
         ctx do
      # The values reach the gateway, in the seal.
      {{:ok, body}, request_log} =
        with_log(fn ->
          session_answer(ctx, [ctx.model, "secret-1", "secret-3"], ["SIGNING_KEY", "SITE_KEY"])
        end)

      plaintext = inspect(opened(ctx, body))

      for value <- [@npm_token, @registry_token, @signing_value, @site_value],
          do: assert(plaintext =~ value)

      # The run configuration the run was given at the attach, and as a reload serves it.
      {key, _seed} = ctx.secrets_key

      {:ok, %{settings: settings}} =
        Apiary.Runs.Registration.fetch(
          key,
          ctx.run.node_run_id,
          Apiary.ContractFixtures.instance_id()
        )

      run = Repo.get!(Run, ctx.run.id)

      %{rows: [[row_json]]} =
        Repo.query!("SELECT row_to_json(r)::text FROM runs r WHERE r.id = $1", [
          Ecto.UUID.dump!(run.id)
        ])

      assert is_binary(run.run_documents)

      places = %{
        "attach" => inspect(ctx.attached, limit: :infinity, printable_limit: :infinity),
        "reload" => settings,
        "run row" => row_json,
        "run documents" => run.run_documents,
        "registration variables" => inspect(run.registration_variables),
        "run secrets" =>
          inspect(RunSecrets.rows(run), limit: :infinity, printable_limit: :infinity),
        "audit" => inspect(Repo.all(Entry), limit: :infinity, printable_limit: :infinity),
        "diagnostics" => Apiary.Runs.Diagnostics.encode(run, ctx.scope),
        "claim log" => ctx.claim_log,
        "request log" => request_log
      }

      for {place, text} <- places, value <- @values do
        refute text =~ value, "#{value} in the #{place}"
      end

      # The names are in the run configuration, where the run reads them.
      assert settings =~ ~s("session_secrets":["SIGNING_KEY","SITE_KEY"])
      assert settings =~ ~s("placeholders":["REGISTRY_TOKEN"])
    end
  end
end

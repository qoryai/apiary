defmodule Apiary.Runs.SecretsRequestTest do
  # A secrets request that names a run's package sources (`package-1` to `package-N`,
  # `Apiary.Runs.RunPackageSources`): the value of each marked secret, sealed for the
  # run's gateway, and each case in which the request is refused instead.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog, only: [with_log: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures

  alias Apiary.Audit.Entry
  alias Apiary.{SealedOpen, Secrets, SigningKey}
  alias Apiary.Runs.{Run, RunPackageSources, SecretsRequest}
  alias Apiary.Secrets.Value
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: [:factory, :secrets]

  @npm_token "npm-fixture-token-for-tests-only-4b1d"
  @pypi_token "pypi-fixture-token-for-tests-only-9e2c"

  @npm %{hosts: ["npm.example.com"], paths: ["/npm/*"], scheme: "bearer"}
  @pypi %{hosts: ["pypi.example.com"], paths: ["/simple/*"], scheme: "basic", username: "reader"}

  # A sealed run of a workspace with two secrets marked before the claim: NPM_TOKEN,
  # `package-1`, and PYPI_TOKEN, `package-2`.
  setup do
    %{scope: scope} = sign_up_fixture()

    marked = fn _provider ->
      for {name, value, source} <- [
            {"PYPI_TOKEN", @pypi_token, @pypi},
            {"NPM_TOKEN", @npm_token, @npm}
          ] do
        {:ok, _secret} =
          Secrets.create_secret(scope, %{name: name, value: value, package_source: source})
      end
    end

    ctx = scope |> sealed_run_fixture(before_claim: marked) |> Map.put(:scope, scope)
    {:ok, secrets} = Secrets.list_secrets(scope)

    Map.merge(ctx, %{
      npm: Enum.find(secrets, &(&1.name == "NPM_TOKEN")),
      pypi: Enum.find(secrets, &(&1.name == "PYPI_TOKEN")),
      model: "#{ctx.provider.public_id}-1"
    })
  end

  defp answer(ctx, credentials, opts \\ []) do
    {key, _seed} = Keyword.get(opts, :key, ctx.secrets_key)
    now = SignedRequest.now()
    body = secrets_request(ctx.run, ctx.attached.digest, credentials, now)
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

  defp refused(ctx, credentials) do
    {result, log} = with_log(fn -> answer(ctx, credentials) end)
    refute log =~ @npm_token
    refute log =~ @pypi_token
    refute log =~ "NPM_TOKEN"
    {result, log}
  end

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

  describe "a request that names a package source" do
    test "is answered the secret's value, sealed, with no apply and no expiry", ctx do
      assert {:ok, body} = answer(ctx, ["package-1"])
      assert Apiary.ForagerSchemas.validate("secrets-answer.schema.json", body) == :ok

      assert opened(ctx, body) == %{
               "version" => 1,
               "run_configuration" => ctx.attached.digest,
               "credentials" => ["package-1"],
               "values" => [%{"credential" => "package-1", "value" => @npm_token}]
             }

      # The seal of a package source leaves no entry: that entry is the model key's.
      assert seals() == []
    end

    test "is answered each with the run's model key", ctx do
      # The names in the order of the run configuration, as the contract takes them.
      assert {:ok, body} = answer(ctx, [ctx.model, "package-1", "package-2"])

      assert %{"values" => values} = opened(ctx, body)

      assert Enum.sort_by(values, & &1["credential"]) ==
               Enum.sort_by(
                 [
                   %{"credential" => ctx.model, "value" => model_key()},
                   %{"credential" => "package-1", "value" => @npm_token},
                   %{"credential" => "package-2", "value" => @pypi_token}
                 ],
                 & &1["credential"]
               )

      assert [_model_key] = seals()
    end

    test "may be left out, and a name the run has none of is refused", ctx do
      assert {:ok, body} = answer(ctx, [ctx.model])
      assert %{"values" => [%{"credential" => model}]} = opened(ctx, body)
      assert model == ctx.model

      assert answer(ctx, ["package-3"]) == {:error, :credentials_differ}
      assert answer(ctx, ["package-1", "package-3"]) == {:error, :credentials_differ}
    end

    test "is still answered after the secret is unmarked: the run keeps its entry", ctx do
      {:ok, _unmarked} = Secrets.unmark_package_source(ctx.scope, ctx.npm)

      assert {:ok, body} = answer(ctx, ["package-1"])
      assert %{"values" => [%{"value" => @npm_token}]} = opened(ctx, body)
    end
  end

  describe "a request that names a package source is refused" do
    test "secrets_not_allowed for a key not allowed stored secrets", ctx do
      # A key of the gateway made in a browser, without the flag, on the run's list of
      # the gateway's keys, as a handover would have written it had the gateway held it.
      %{access_key: plain} =
        Apiary.ContractFixtures.contract_key_fixture(ctx.scope, node: ctx.gateway)

      list_key!(ctx.run, plain.public_key)

      assert answer(ctx, ["package-1"], key: {plain, nil}) == {:error, :secrets_not_allowed}

      assert answer(ctx, [ctx.model, "package-1"], key: {plain, nil}) ==
               {:error, :secrets_not_allowed}
    end

    test "credential_unavailable for a secret that is gone", ctx do
      {:ok, _deleted} = Secrets.delete_secret(ctx.scope, ctx.npm)
      assert [%{row: %{secret_id: nil}}, _pypi] = RunPackageSources.entries(ctx.run)

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["package-1"])
      assert log =~ "the package source package-1 cannot be read (not_found)"

      # With the other one too: nothing is sealed.
      assert {{:error, :credential_unavailable}, _log} = refused(ctx, ["package-1", "package-2"])

      # The other secret is there, and its entry alone is answered.
      assert {:ok, body} = answer(ctx, ["package-2"])

      assert %{"values" => [%{"credential" => "package-2", "value" => @pypi_token}]} =
               opened(ctx, body)
    end

    test "credential_unavailable for a value written after the claim", ctx do
      {:ok, _secret} = Secrets.set_value(ctx.scope, ctx.npm, nil, "a-token-that-can-write")

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["package-1"])
      assert log =~ "the package source package-1 cannot be read (value_changed)"
      refute log =~ "a-token-that-can-write"

      # The same value written again is another write.
      {:ok, _secret} = Secrets.set_value(ctx.scope, ctx.pypi, nil, @pypi_token)
      assert {{:error, :credential_unavailable}, _log} = refused(ctx, ["package-2"])
    end

    test "credential_unavailable for a value that fails its integrity check", ctx do
      # The row's ciphertext changed in the database: the value does not decrypt, which
      # the read checks before the fingerprint.
      row = Repo.one!(from v in Value, where: v.secret_id == ^ctx.npm.id)
      forged = :crypto.strong_rand_bytes(byte_size(row.ciphertext))

      {1, _rows} =
        Repo.update_all(from(v in Value, where: v.id == ^row.id), set: [ciphertext: forged])

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["package-1"])
      assert log =~ "the package source package-1 cannot be read (unavailable)"

      # The same with the claim's fingerprint moved with it, as by someone who writes both
      # tables.
      {1, _rows} =
        Repo.update_all(
          from(p in RunPackageSources, where: p.run_id == ^ctx.run.id and p.position == 1),
          set: [fingerprint: :crypto.hash(:sha256, row.nonce <> forged)]
        )

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["package-1"])
      assert log =~ "the package source package-1 cannot be read (unavailable)"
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
          from(p in RunPackageSources, where: p.run_id == ^ctx.run.id and p.position == 1),
          set: [secret_id: theirs.id]
        )

      assert {{:error, :credential_unavailable}, log} = refused(ctx, ["package-1"])
      assert log =~ "the package source package-1 cannot be read (not_found)"
      refute log =~ "their-token-for-tests-only"
    end
  end
end

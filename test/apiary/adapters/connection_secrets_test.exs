defmodule Apiary.Adapters.ConnectionSecretsTest do
  # The keys that an adapter stores for one organisation's connection to it
  # (`Apiary.Adapters.ConnectionSecrets`): how they rest, who reads them, and when they go.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import ExUnit.CaptureLog
  import Apiary.ConnectionSecretsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SourcesFixtures, only: [key_scope: 1]

  alias Apiary.{Adapters, Edition, EditionStubs, Repo, Secrets}
  alias Apiary.Adapters.{Connections, ConnectionSecret, ConnectionSecrets, Grant, Grants}
  alias Apiary.Audit.Entry
  alias Apiary.Secrets.Cipher

  @moduletag needs: :factory

  @pairs [{"api-key", "fixture-api-key-for-tests-only"}, {"client-secret", "fixture-client"}]

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: other} = sign_up_fixture()
    made = keys_adapter_fixture()
    {connection, _nonce} = connection_fixture(scope, made.adapter, :connected)
    {theirs, _nonce} = connection_fixture(other, made.adapter, :connected)

    %{scope: scope, other: other, made: made, connection: connection, theirs: theirs}
  end

  defp trail(scope, action) do
    Repo.all(
      from e in Entry,
        where: e.organisation_id == ^scope.organisation.id and e.action == ^action,
        order_by: [e.inserted_at, e.id]
    )
  end

  defp grant!(made, connection) do
    {:ok, grant} =
      Grants.report(key_scope(made.access_key), %{
        connection_id: connection.public_id,
        grant_ref: "shop-1",
        account: %{ref: "1001", title: "Acme Outdoor"},
        pass_nonce: connection.pass_nonce
      })

    grant
  end

  describe "a stored set" do
    test "is read back for its connection alone, whichever organisation's it is", ctx do
      assert :ok = store_keys(ctx.made, ctx.connection, @pairs)
      assert read_keys(ctx.made, ctx.connection) == {:ok, @pairs}
      assert read_keys(ctx.made, ctx.theirs) == {:ok, []}

      assert :ok = store_keys(ctx.made, ctx.theirs, [{"api-key", "theirs"}])
      assert read_keys(ctx.made, ctx.theirs) == {:ok, [{"api-key", "theirs"}]}
      assert read_keys(ctx.made, ctx.connection) == {:ok, @pairs}

      # Another adapter's key does not find the connection.
      stranger = keys_adapter_fixture()
      assert read_keys(stranger, ctx.connection) == {:error, :unknown}
      assert store_keys(stranger, ctx.connection, @pairs) == {:error, :unknown}
    end

    test "an answer for one connection does not open as another's", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      scope = key_scope(ctx.made.access_key)

      {:ok, body} =
        ConnectionSecrets.seal(scope, scope.access_key, ctx.connection.public_id, 1)

      assert open_keys(ctx.made, body, ctx.connection.public_id) == {:ok, @pairs}
      assert open_keys(ctx.made, body, ctx.theirs.public_id) == :error
    end

    test "an upload sealed for one connection is refused as another's, and keeps its set", ctx do
      :ok = store_keys(ctx.made, ctx.theirs, [{"api-key", "theirs"}])
      sealed = sealed_keys(ctx.made, ctx.connection.public_id, keys_plaintext(@pairs))
      scope = key_scope(ctx.made.access_key)

      assert ConnectionSecrets.store(
               scope,
               ctx.made.access_key,
               ctx.theirs.public_id,
               sealed
             ) == {:error, :open}

      assert read_keys(ctx.made, ctx.theirs) == {:ok, [{"api-key", "theirs"}]}
    end

    test "is replaced whole by the next, and kept by a refused one", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.connection, [{"api-key", "second"}])
      assert read_keys(ctx.made, ctx.connection) == {:ok, [{"api-key", "second"}]}

      assert store_keys(ctx.made, ctx.connection, [{"api-key", "third"}, {"signing-key", "v"}]) ==
               {:error, :undeclared}

      assert read_keys(ctx.made, ctx.connection) == {:ok, [{"api-key", "second"}]}
    end

    test "is taken for a pending connection, and read only once it is connected", ctx do
      %{scope: scope} = sign_up_fixture()
      {pending, _nonce} = connection_fixture(scope, ctx.made.adapter, :pending)

      assert :ok = store_keys(ctx.made, pending, @pairs)
      assert stored_names(pending) == ["api-key", "client-secret"]
      assert read_keys(ctx.made, pending) == {:error, :unknown}

      pending
      |> Ecto.Changeset.change(state: :connected, connected_at: DateTime.utc_now())
      |> Repo.update!()

      assert read_keys(ctx.made, pending) == {:ok, @pairs}
    end

    test "rests encrypted under the organisation's data key, and opens nowhere else", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      [row, _second] = rows = Repo.all(from s in ConnectionSecret, order_by: s.name)

      for row <- rows, {_name, value} <- @pairs do
        refute row.ciphertext =~ value
        refute inspect(row) =~ Base.encode16(row.ciphertext)
      end

      organisation_id = ctx.scope.organisation.id
      {:ok, key_id, key} = Secrets.organisation_key(organisation_id)
      assert row.organisation_data_key_id == key_id

      open = fn organisation_id, adapter_id, connection_id, name ->
        aad = Cipher.connection_value_aad(organisation_id, adapter_id, connection_id, name)
        Cipher.decrypt(key, aad, row.nonce, row.ciphertext)
      end

      adapter_id = ctx.made.adapter.public_id
      connection_id = ctx.connection.public_id

      assert open.(organisation_id, adapter_id, connection_id, "api-key") ==
               {:ok, "fixture-api-key-for-tests-only"}

      assert open.(ctx.other.organisation.id, adapter_id, connection_id, "api-key") == :error
      assert open.(organisation_id, "na_0000000000000000", connection_id, "api-key") == :error
      assert open.(organisation_id, adapter_id, ctx.theirs.public_id, "api-key") == :error
      assert open.(organisation_id, adapter_id, connection_id, "client-secret") == :error
    end

    test "a row changed in the database answers unavailable, and the log has no value", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)

      Repo.update_all(from(s in ConnectionSecret, where: s.name == "client-secret"),
        set: [name: "other-name"]
      )

      log =
        capture_log(fn ->
          assert read_keys(ctx.made, ctx.connection) == {:error, :key_unavailable}
        end)

      assert log =~ "connection_id=#{ctx.connection.public_id} name=other-name"
      refute log =~ "fixture-"
    end

    test "is in no list of secrets, and no secret of a run", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)

      %{organisation: organisation, workspace: workspace} = ctx.scope
      assert Repo.aggregate(Apiary.Secrets.Secret, :count) == 0
      assert Repo.aggregate(Apiary.Secrets.Value, :count) == 0

      assert Secrets.chain_names(organisation.id, workspace.id) ==
               %{organisation: [], workspace: [], targets: %{}}

      assert Repo.aggregate(Apiary.Secrets.InstanceSecretValue, :count) == 0
    end
  end

  describe "the trail" do
    test "has the storing in the organisation's, the reading in the instance's, no value", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      {:ok, _pairs} = read_keys(ctx.made, ctx.connection)

      assert [first, second] = trail(ctx.scope, "adapter.connection_secrets_set")
      assert {first.actor_kind, first.actor_id} == {:access_key, ctx.made.access_key.id}
      assert {first.subject_kind, first.subject_id} == {"organisation", ctx.scope.organisation.id}

      assert first.details == %{
               "integration" => "Webshop",
               "public_id" => ctx.made.adapter.public_id,
               "connection_id" => ctx.connection.public_id,
               "names" => ["api-key", "client-secret"],
               "replaced" => false
             }

      assert second.details["replaced"]
      assert trail(ctx.scope, "adapter.connection_secrets_seal") == []

      assert [read] =
               Repo.all(from e in Entry, where: e.action == "adapter.connection_secrets_seal")

      assert read.organisation_id == Edition.instance_organisation_id()
      assert read.subject_id == ctx.made.adapter.id
      assert read.details["names"] == ["api-key", "client-secret"]

      for entry <- [first, second, read], do: refute(inspect(entry) =~ "fixture-")
    end
  end

  describe "a set goes" do
    test "when the adapter reports the connection gone, with an entry by the instance", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.theirs, @pairs)

      {:ok, _ended} =
        Connections.end_connection(key_scope(ctx.made.access_key), ctx.connection.public_id)

      assert stored_names(ctx.connection) == []
      assert read_keys(ctx.made, ctx.connection) == {:error, :ended}
      assert store_keys(ctx.made, ctx.connection, @pairs) == {:error, :ended}
      assert read_keys(ctx.made, ctx.theirs) == {:ok, @pairs}

      assert [%{actor_kind: :instance} = entry] =
               trail(ctx.scope, "adapter.connection_secrets_delete")

      assert %{"names" => ["api-key", "client-secret"], "reason" => "adapter_reported"} =
               entry.details

      assert trail(ctx.other, "adapter.connection_secrets_delete") == []
    end

    test "with the adapter, in every organisation", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.theirs, @pairs)
      {:ok, _deleted} = Adapters.delete_adapter(instance_admin_scope(), ctx.made.adapter)

      assert Repo.aggregate(ConnectionSecret, :count) == 0

      for scope <- [ctx.scope, ctx.other] do
        assert [%{details: %{"reason" => "integration_deleted"}}] =
                 trail(scope, "adapter.connection_secrets_delete")
      end
    end

    test "with the organisation, once it is deleted for good", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.theirs, @pairs)
      1 = Connections.end_for_organisation(ctx.scope.organisation.id)
      assert stored_names(ctx.connection) == []
      assert stored_names(ctx.theirs) == ["api-key", "client-secret"]
    end

    test "with a pending connection that a second press replaces", ctx do
      %{scope: scope} = sign_up_fixture()
      {pending, _nonce} = connection_fixture(scope, ctx.made.adapter, :pending)
      :ok = store_keys(ctx.made, pending, @pairs)
      {next, _nonce} = connection_fixture(scope, ctx.made.adapter, :pending)
      refute next.id == pending.id
      assert stored_names(pending) == []
    end

    test "an hour after it was stored while no account is connected, and not before", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      :ok = store_keys(ctx.made, ctx.theirs, @pairs)
      _grant = grant!(ctx.made, ctx.theirs)
      assert ConnectionSecrets.delete_unused(DateTime.utc_now()) == 0

      stored_earlier(ctx.connection, 3601)
      stored_earlier(ctx.theirs, 3601)
      assert ConnectionSecrets.delete_unused(DateTime.utc_now()) == 1
      assert stored_names(ctx.connection) == []
      assert stored_names(ctx.theirs) == ["api-key", "client-secret"]

      assert [%{actor_kind: :instance, details: %{"reason" => "no_account"}}] =
               trail(ctx.scope, "adapter.connection_secrets_delete")

      # The connection stays; an account whose grant ended counts as none.
      assert Repo.reload!(ctx.connection).state == :connected

      {:ok, _ended} =
        Grants.end_grant(key_scope(ctx.made.access_key), %{
          connection_id: ctx.theirs.public_id,
          grant_ref: "shop-1"
        })

      assert ConnectionSecrets.delete_unused(DateTime.utc_now()) == 1
      assert stored_names(ctx.theirs) == []
      assert ConnectionSecrets.delete_unused(DateTime.utc_now()) == 0
    end

    test "by the job that runs every ten minutes", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      stored_earlier(ctx.connection, 3601)
      assert :ok = Adapters.SeenRequestsPurge.perform(nil, %Oban.Job{})
      assert stored_names(ctx.connection) == []
    end
  end

  test "while the organisation is out of use, the set is kept and refused", ctx do
    :ok = store_keys(ctx.made, ctx.connection, @pairs)
    Edition.put_test_stub(EditionStubs.OutOfUse)
    Process.put(:out_of_use, [ctx.scope.organisation.id])

    assert read_keys(ctx.made, ctx.connection) == {:error, :suspended}
    assert store_keys(ctx.made, ctx.connection, []) == {:error, :suspended}

    Process.put(:out_of_use, [])
    assert read_keys(ctx.made, ctx.connection) == {:ok, @pairs}
  end

  describe "uninstall/2" do
    test "ends the connection and deletes the set, for an owner or an admin", ctx do
      :ok = store_keys(ctx.made, ctx.connection, @pairs)
      _grant = grant!(ctx.made, ctx.connection)

      %{scope: member} = member_fixture(ctx.scope, :member)
      assert Adapters.uninstall(member, ctx.made.adapter) == {:error, :forbidden}
      assert Repo.reload!(ctx.connection).state == :connected

      assert {:ok, ended} = Adapters.uninstall(ctx.scope, ctx.made.adapter)
      assert ended.id == ctx.connection.id
      assert %{state: :ended, ended_reason: :uninstalled} = Repo.reload!(ctx.connection)
      assert stored_names(ctx.connection) == []
      assert Repo.all(from g in Grant, where: is_nil(g.ended_at)) == []

      assert [entry] = trail(ctx.scope, "adapter.uninstall")
      assert {entry.actor_kind, entry.actor_id} == {:person, ctx.scope.user.id}
      assert entry.details["names"] == ["api-key", "client-secret"]
      assert trail(ctx.scope, "adapter.connection_secrets_delete") == []

      # The other organisation's stays, and a second press finds nothing.
      assert Repo.reload!(ctx.theirs).state == :connected
      assert Adapters.uninstall(ctx.scope, ctx.made.adapter) == {:error, :not_found}
    end

    test "ends no connection of an adapter without keys for a connection", ctx do
      %{adapter: tracker} = connectable_adapter_fixture()
      {connection, _nonce} = connection_fixture(ctx.scope, tracker, :listed)
      assert Adapters.uninstall(ctx.scope, tracker) == {:error, :not_found}
      assert Repo.reload!(connection).state == :connected
    end
  end
end

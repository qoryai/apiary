defmodule Apiary.Adapters.ConnectionSecretsRacesTest do
  # The keys of a connection, racing: a store against the uninstall of the integration, and
  # the deletion of unused keys against a grant's report and against another store. Each
  # side runs on a separate connection, outside the SQL sandbox, so each commits and each
  # waits on the other's locks as it would in production. Not async: what these tests
  # commit is visible to every other test while they run, and they delete it again before
  # they end.
  #
  # The rules under test (`Apiary.Adapters.ConnectionSecrets`): a store holds the connection
  # `FOR UPDATE`, as its end does, so no key outlives its connection; and the deletion of
  # unused keys looks again under the same lock, so keys that came into use, or were stored
  # again, stay.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.ConnectionSecretsFixtures
  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.SourcesFixtures, only: [key_scope: 1]

  alias Apiary.{Adapters, Edition, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode}
  alias Apiary.Adapters.{Connection, ConnectionSecret, ConnectionSecrets, Grant, Grants}
  alias Apiary.Audit.Entry
  alias Apiary.Nodes.Node
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  setup :setup_races

  setup do
    started = database_now()
    made = keys_adapter_fixture(%{name: name("adapter")})

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      id = made.adapter.id
      Repo.delete_all(from s in ConnectionSecret, where: s.adapter_id == ^id)
      Repo.delete_all(from g in Grant, where: g.adapter_id == ^id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^id)
      Repo.delete_all(from k in AccessKey, where: k.node_id == ^id)
      Repo.delete_all(from c in EnrolmentCode, where: c.node_id == ^id)
      Repo.delete_all(from n in Node, where: n.id == ^id)

      Repo.delete_all(
        from e in Entry,
          where: e.organisation_id == ^Edition.instance_organisation_id(),
          where: e.inserted_at >= ^started
      )

      Sandbox.checkin(Repo)
    end)

    %{scope: scope} = sign_up()
    {connection, _nonce} = connection_fixture(scope, made.adapter, :connected)
    %{made: made, scope: scope, connection: connection}
  end

  defp in_transaction(fun), do: fn -> Repo.transact(fn -> {:ok, fun.()} end) end

  test "keys stored as the integration is uninstalled are deleted with it", ctx do
    {stored, pid} =
      hold(in_transaction(fn -> store_keys(ctx.made, ctx.connection, [{"api-key", "v"}]) end))

    assert stored.result == {:ok, :ok}

    uninstall = start(fn -> Adapters.uninstall(ctx.scope, ctx.made.adapter) end)
    await_blocked(uninstall.backend, pid)
    commit(stored)

    assert {:ok, %Connection{}} = Task.await(uninstall.task)
    assert stored_names(ctx.connection) == []
  end

  test "keys that come once the integration is being uninstalled are refused", ctx do
    {uninstalled, pid} =
      hold(in_transaction(fn -> Adapters.uninstall(ctx.scope, ctx.made.adapter) end))

    assert {:ok, {:ok, %Connection{}}} = uninstalled.result

    store = start(fn -> store_keys(ctx.made, ctx.connection, [{"api-key", "v"}]) end)
    await_blocked(store.backend, pid)
    commit(uninstalled)

    assert Task.await(store.task) == {:error, :ended}
    assert stored_names(ctx.connection) == []
  end

  test "keys an account came to use as they would have been deleted stay", ctx do
    :ok = store_keys(ctx.made, ctx.connection, [{"api-key", "v"}])
    stored_earlier(ctx.connection, 3601)

    {reported, pid} =
      hold(
        in_transaction(fn ->
          Grants.report(key_scope(ctx.made.access_key), %{
            connection_id: ctx.connection.public_id,
            grant_ref: "shop-1",
            account: %{ref: "1001", title: "Acme Outdoor"},
            pass_nonce: ctx.connection.pass_nonce
          })
        end)
      )

    assert {:ok, {:ok, %Grant{}}} = reported.result

    deletion = start(fn -> ConnectionSecrets.delete_unused(DateTime.utc_now()) end)
    await_blocked(deletion.backend, pid)
    commit(reported)

    assert Task.await(deletion.task) == 0
    assert stored_names(ctx.connection) == ["api-key"]
  end

  test "keys stored again as the old ones would have been deleted stay", ctx do
    :ok = store_keys(ctx.made, ctx.connection, [{"api-key", "v"}])
    stored_earlier(ctx.connection, 3601)

    {stored, pid} =
      hold(in_transaction(fn -> store_keys(ctx.made, ctx.connection, [{"api-key", "w"}]) end))

    deletion = start(fn -> ConnectionSecrets.delete_unused(DateTime.utc_now()) end)
    await_blocked(deletion.backend, pid)
    commit(stored)

    assert Task.await(deletion.task) == 0
    assert read_keys(ctx.made, ctx.connection) == {:ok, [{"api-key", "w"}]}
  end
end

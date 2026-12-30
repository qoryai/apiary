defmodule Apiary.Adapters.ConnectionSecrets do
  # The keys that an adapter stores for one organisation's connection to it
  # (`Apiary.Adapters.ConnectionSecret`): the keys that open that organisation's account at
  # the adapter's system. The adapter's description names them (`connection_secrets`, the
  # node's `connection_secret_names`). The keys that the adapter has for itself are
  # `Apiary.Secrets.Instance`'s.
  #
  # Each value is encrypted with AES-256-GCM under the organisation's data key
  # (`Apiary.Secrets.organisation_key/1`), and bound to its organisation, adapter,
  # connection and name (`Apiary.Secrets.Cipher.connection_value_aad/4`).
  #
  # A set belongs to its connection. Only the adapter's key reads it, for that connection
  # (`seal/4`). It is in no list of secrets, and no run, agent or application gets it.
  # `store/4` replaces the whole set. It is deleted when the connection ends
  # (`Apiary.Adapters.Connections`), with the organisation (`Apiary.Deletion.Tables`), and an
  # hour after it was stored while the connection has no live grant (`delete_unused/1`).
  # While the organisation is out of use, the set stays, and the adapter's requests are
  # refused.
  #
  # Storing and deleting a set are entries in the organisation's trail, and each read is
  # one in the trail the adapter's key records in, the instance's: with the names, never a
  # value. Nothing here logs a value, a nonce, a ciphertext or a key.
  #
  # The lock order is `Apiary.Adapters.Connections`'s: the adapter's row, then the
  # connection. A store holds the connection `FOR UPDATE`, as its end and a grant's report
  # do, so a set stored as its connection ends is deleted with it or refused.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Adapters, Audit, Repo, Secrets}
  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.{Connection, ConnectionSecret, Connections, Grant}
  alias Apiary.Contract.Ed25519
  alias Apiary.Nodes.Node
  alias Apiary.Secrets.{AdapterSealing, Cipher, InstanceSecretValue}

  # How long a set stays without a live grant of its connection, in seconds.
  @unused_after 3600

  @doc false
  # listed/1 is whether the adapter of `key` still has keys here: `{:error, :not_found}`
  # for one installed with Qory Apiary that `QORY_INSTALLED_ADAPTERS` no longer lists
  # (`Apiary.Adapters.listed?/1`), as for the secrets it has for itself. It is asked before
  # `store/4` and `seal/4`, and before the body or the connection is refused, so that such
  # an adapter learns nothing about a connection.
  @spec listed(AccessKey.t()) :: :ok | {:error, :not_found}
  def listed(%AccessKey{node: %Node{kind: :adapter} = adapter}) do
    if Adapters.installed?(adapter) and not Adapters.listed?(adapter),
      do: {:error, :not_found},
      else: :ok
  end

  @doc false
  # store/4 replaces the set of the connection `public_id` (`ac_…`) with the keys sealed in
  # `sealed`, the decoded `sealed` member of the upload, for the adapter whose key
  # `key_scope` carries, `key` the access key the request verified under. The connection may
  # be pending, as the keys come before the return that connects it. In one transaction,
  # with the refusals in this order, none of which changes anything:
  #
  #   * what `Apiary.Adapters.Connections.hold_for_key/3` answers: `:forbidden`,
  #     `:unknown`, `:ended`, `:suspended`;
  #   * what `Apiary.Secrets.AdapterSealing.open_connection_upload/5` answers: `:server_key`,
  #     `:sealed`, `:open`, `:plaintext`;
  #   * `:undeclared` for a name that the adapter's latest description does not list;
  #   * `:key_unavailable` when the organisation's data key cannot be unwrapped.
  #
  # `:ok` once stored, with the entry `adapter.connection_secrets_set` in the organisation's
  # trail, by the key.
  @spec store(Scope.t() | nil, AccessKey.t(), term, term) :: :ok | {:error, atom}
  def store(key_scope, %AccessKey{} = key, public_id, sealed) do
    Repo.transact(fn ->
      with {:ok, adapter, connection} <-
             Connections.hold_for_key(key_scope, public_id, :"adapter.connection_secrets_set"),
           {:ok, values} <-
             AdapterSealing.open_connection_upload(
               sealed,
               adapter.public_id,
               key.key_id,
               connection.public_id
             ),
           :ok <- declared(adapter, values),
           {:ok, key_id, data_key} <- Secrets.organisation_key(connection.organisation_id) do
        replaced = delete(connection)
        write(adapter, connection, key_id, data_key, values)

        Audit.record(
          Repo,
          Scope.key_in_organisation(key_scope, connection.organisation),
          :"adapter.connection_secrets_set",
          connection.organisation,
          %{
            details:
              adapter
              |> details(connection, Enum.map(values, & &1.value_id))
              |> Map.put(:replaced, replaced != [])
          }
        )
      end
    end)
    |> case do
      {:ok, _entry} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp declared(%Node{connection_secret_names: names}, values) do
    names = names || []

    if Enum.all?(values, fn %InstanceSecretValue{value_id: name} -> name in names end),
      do: :ok,
      else: {:error, :undeclared}
  end

  defp write(adapter, connection, key_id, data_key, values) do
    now = DateTime.utc_now()

    rows =
      for %InstanceSecretValue{value_id: name, value: value} <- values do
        {nonce, ciphertext} = Cipher.encrypt(data_key, aad(adapter, connection, name), value)

        %{
          id: Ecto.UUID.generate(),
          organisation_id: connection.organisation_id,
          adapter_id: adapter.id,
          connection_id: connection.id,
          organisation_data_key_id: key_id,
          name: name,
          nonce: nonce,
          ciphertext: ciphertext,
          inserted_at: now
        }
      end

    {_count, nil} = Repo.insert_all(ConnectionSecret, rows)
    :ok
  end

  defp aad(adapter, connection, name),
    do:
      Cipher.connection_value_aad(
        connection.organisation_id,
        adapter.public_id,
        connection.public_id,
        name
      )

  @doc false
  # seal/4 is the answer to the adapter's read of the set of the connection `public_id`,
  # sealed to `key`, the access key the request verified under, for the contract revision
  # `revision` (`Apiary.Secrets.AdapterSealing.delivery/3`): `{:ok, body}`, the answer's
  # bytes, an empty list with no key stored. In one transaction, with the entry
  # `adapter.connection_secrets_seal` in the trail the key records in.
  #
  # The refusals, in this order: what `Apiary.Adapters.Connections.connection_for_key/3`
  # answers, `:unknown` for a pending connection too; `:key_unavailable` when the
  # organisation's data key cannot be unwrapped, or a value cannot be decrypted, which the
  # log says without the value; `:key` for an access key that cannot be sealed to.
  @spec seal(Scope.t() | nil, AccessKey.t(), term, pos_integer) ::
          {:ok, binary} | {:error, atom}
  def seal(key_scope, %AccessKey{} = key, public_id, revision) do
    Repo.transact(fn ->
      with {:ok, connection, _scope} <-
             Connections.connection_for_key(
               key_scope,
               public_id,
               :"adapter.connection_secrets_seal"
             ),
           :ok <- recipient_key(key),
           adapter = Repo.get!(Node, connection.adapter_id),
           {:ok, values} <- reveal(adapter, connection),
           {:ok, body} <-
             AdapterSealing.delivery(
               values,
               %{
                 adapter_id: adapter.public_id,
                 access_key_id: key.key_id,
                 public_key: key.public_key,
                 connection_id: connection.public_id
               },
               revision
             ),
           {:ok, _entry} <-
             Audit.record(Repo, key_scope, :"adapter.connection_secrets_seal", adapter, %{
               details: %{
                 access_key_id: key.key_id,
                 connection_id: connection.public_id,
                 names: Enum.map(values, & &1.value_id)
               }
             }) do
        {:ok, body}
      end
    end)
  end

  defp recipient_key(%AccessKey{public_key: public_key}) do
    case Ed25519.check_public_key(public_key) do
      :ok -> :ok
      {:error, _refusal} -> {:error, :key}
    end
  end

  defp reveal(adapter, connection) do
    rows =
      Repo.all(
        from s in ConnectionSecret,
          where: s.connection_id == ^connection.id,
          where: s.organisation_id == ^connection.organisation_id,
          order_by: s.name
      )

    with [_ | _] <- rows,
         {:ok, _id, data_key} <- Secrets.organisation_key(connection.organisation_id) do
      decrypt_all(rows, adapter, connection, data_key)
    else
      [] -> {:ok, []}
      {:error, _reason} = error -> error
    end
  end

  defp decrypt_all(rows, adapter, connection, data_key) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, values} ->
      case Cipher.decrypt(
             data_key,
             aad(adapter, connection, row.name),
             row.nonce,
             row.ciphertext
           ) do
        {:ok, value} ->
          {:cont, {:ok, values ++ [%InstanceSecretValue{value_id: row.name, value: value}]}}

        :error ->
          Logger.error(
            "a connection's stored key cannot be decrypted " <>
              "connection_id=#{connection.public_id} name=#{row.name}: " <>
              "APIARY_ENCRYPTION_SECRET is not the key it was stored under, or the row was changed"
          )

          {:halt, {:error, :key_unavailable}}
      end
    end)
  end

  @doc false
  # delete/1 deletes the set of `connection`, inside the caller's transaction, which holds
  # the connection: the names it had, sorted, `[]` for no set. The caller writes the entry.
  @spec delete(Connection.t()) :: [String.t()]
  def delete(%Connection{id: id}) do
    {_count, names} =
      Repo.delete_all(from s in ConnectionSecret, where: s.connection_id == ^id, select: s.name)

    Enum.sort(names)
  end

  @doc false
  # delete_for_connections/2 deletes the set of each of `connections`, which the caller's
  # transaction ended and holds, with an entry of `adapter.connection_secrets_delete` in the
  # trail of each one's organisation, by the instance, for `reason`.
  @spec delete_for_connections([Connection.t()], atom) :: :ok
  def delete_for_connections(connections, reason) do
    ids = Enum.map(connections, & &1.id)

    with_sets =
      MapSet.new(
        Repo.all(
          from s in ConnectionSecret, where: s.connection_id in ^ids, select: s.connection_id
        )
      )

    for connection <- connections, connection.id in with_sets do
      connection
      |> Repo.preload([:organisation, :adapter])
      |> delete_with_entry(reason)
    end

    :ok
  end

  defp delete_with_entry(%Connection{} = connection, reason) do
    names = delete(connection)

    {:ok, _entry} =
      Audit.record(
        Repo,
        Scope.for_instance(connection.organisation),
        :"adapter.connection_secrets_delete",
        connection.organisation,
        %{details: connection.adapter |> details(connection, names) |> Map.put(:reason, reason)}
      )

    :ok
  end

  @doc false
  # details/3 is what an entry about the set of `connection` says: the connection, the
  # adapter with its title as it is now, and the names of the keys, sorted.
  @spec details(Node.t(), Connection.t(), [String.t()]) :: map
  def details(%Node{} = adapter, %Connection{} = connection, names),
    do: %{
      integration: Adapters.title(adapter),
      public_id: adapter.public_id,
      connection_id: connection.public_id,
      names: Enum.sort(names)
    }

  @doc false
  # delete_unused/1 deletes each set stored more than an hour before `now` whose connection
  # has no live grant: connecting that was not finished or was refused, and an account
  # whose grant ended. Each in a transaction of its own that holds the connection
  # `FOR UPDATE` and looks again, so a grant reported or a set stored meanwhile keeps the
  # set. The number of sets deleted. `Apiary.Adapters.SeenRequestsPurge` calls it every ten
  # minutes.
  @spec delete_unused(DateTime.t()) :: non_neg_integer
  def delete_unused(%DateTime{} = now) do
    before = DateTime.add(now, -@unused_after, :second)

    before
    |> unused()
    |> distinct(true)
    |> select([s], s.connection_id)
    |> Repo.all()
    |> Enum.count(&delete_unused(&1, before))
  end

  defp delete_unused(connection_id, before) do
    {:ok, deleted?} =
      Repo.transact(fn ->
        connection =
          Repo.one(
            from c in Connection,
              where: c.id == ^connection_id,
              lock: "FOR UPDATE",
              preload: [:organisation, :adapter]
          )

        if connection &&
             before |> unused() |> where([s], s.connection_id == ^connection_id) |> Repo.exists?() do
          :ok = delete_with_entry(connection, :no_account)
          {:ok, true}
        else
          {:ok, false}
        end
      end)

    deleted?
  end

  defp unused(before),
    do:
      from(s in ConnectionSecret,
        as: :secret,
        where: s.inserted_at <= ^before,
        where:
          not exists(
            from g in Grant,
              where: g.connection_id == parent_as(:secret).connection_id and is_nil(g.ended_at)
          )
      )
end

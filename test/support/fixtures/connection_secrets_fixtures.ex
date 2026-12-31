defmodule Apiary.ConnectionSecretsFixtures do
  @moduledoc """
  The keys of a connection for the tests (`Apiary.Adapters.ConnectionSecrets`): an adapter
  that stores them, an upload sealed as the adapter seals one, and an answer opened as the
  adapter opens one.
  """

  import Ecto.Query

  alias Apiary.{NodesFixtures, Repo, SigningKey, SourcesFixtures}
  alias Apiary.Adapters.{ConnectionSecret, ConnectionSecrets}
  alias Apiary.Contract.Ed25519
  alias Apiary.Secrets.{AdapterSealing, Hpke}

  @doc """
  A connectable adapter (`Apiary.NodesFixtures.connectable_adapter_fixture/1`) with the
  contract's example description of an adapter of an application: titled Webshop, with the
  keys `api-key` and `client-secret` for each connection. Returns what
  `connectable_adapter_fixture/1` does.
  """
  def keys_adapter_fixture(attrs \\ %{}) do
    made = NodesFixtures.connectable_adapter_fixture(attrs)

    adapter =
      made.adapter
      |> NodesFixtures.describe_source("example-application-adapter.json")
      |> NodesFixtures.describe_title("Webshop")

    %{made | adapter: adapter}
  end

  @doc "The plaintext of `pairs`, `{name, value}` each."
  def keys_plaintext(pairs) do
    Jason.encode!(%{
      "version" => 1,
      "secrets" => for({name, value} <- pairs, do: %{"name" => name, "value" => value})
    })
  end

  @doc """
  The `sealed` member of an upload of the plaintext `plaintext` for the connection
  `connection_id`, by the adapter of `made` (`keys_adapter_fixture/1`), sealed to the
  instance's signing key. `opts` gives another `:to` (a signing key), `:adapter_id`,
  `:key_id`, or `:info`, a function of the server key.
  """
  def sealed_keys(made, connection_id, plaintext, opts \\ []) do
    public_key = opts |> Keyword.get(:to, SigningKey.current()) |> SigningKey.public_key()
    server_key = Ed25519.encode(public_key)
    {:ok, recipient} = Ed25519.x25519_public_key(public_key)
    info = Keyword.get(opts, :info, &AdapterSealing.connection_upload_info/1)

    aad =
      AdapterSealing.aad(
        Keyword.get(opts, :adapter_id, made.adapter.public_id),
        Keyword.get(opts, :key_id, made.access_key.key_id),
        connection_id
      )

    {:ok, enc, ct} =
      Hpke.seal(
        fn -> :crypto.strong_rand_bytes(32) end,
        recipient,
        info.(server_key),
        aad,
        plaintext
      )

    %{
      "suite" => AdapterSealing.suite(),
      "server_key" => server_key,
      "enc" => Ed25519.encode(enc),
      "ct" => Ed25519.encode(ct)
    }
  end

  @doc "Stores `pairs` as the keys of `connection`, as the adapter of `made` does."
  def store_keys(made, connection, pairs) do
    ConnectionSecrets.store(
      SourcesFixtures.key_scope(made.access_key),
      made.access_key,
      connection.public_id,
      sealed_keys(made, connection.public_id, keys_plaintext(pairs))
    )
  end

  @doc "The keys of `connection`, read and opened as the adapter of `made` does: `{:ok, pairs}`."
  def read_keys(made, connection) do
    scope = SourcesFixtures.key_scope(made.access_key)

    with {:ok, body} <-
           ConnectionSecrets.seal(scope, scope.access_key, connection.public_id, 1),
         do: open_keys(made, body, connection.public_id)
  end

  @doc """
  The keys in `body`, an answer to the adapter of `made` for the connection
  `connection_id`: `{:ok, pairs}`, or `:error` when it does not open as that connection's.
  """
  def open_keys(made, body, connection_id) do
    %{"sealed" => %{"enc" => enc, "ct" => ct}} = Jason.decode!(body)
    <<private::binary-size(32), _rest::binary>> = :crypto.hash(:sha512, made.pair.secret)

    with {:ok, plaintext} <-
           Hpke.open(
             private,
             Base.url_decode64!(enc, padding: false),
             AdapterSealing.connection_delivery_info(made.access_key.key_id),
             AdapterSealing.aad(made.adapter.public_id, made.access_key.key_id, connection_id),
             Base.url_decode64!(ct, padding: false)
           ) do
      {:ok, for(%{"name" => n, "value" => v} <- Jason.decode!(plaintext)["secrets"], do: {n, v})}
    end
  end

  @doc "The names of the keys stored for `connection`."
  def stored_names(connection) do
    Repo.all(
      from s in ConnectionSecret,
        where: s.connection_id == ^connection.id,
        order_by: s.name,
        select: s.name
    )
  end

  @doc "As if the keys of `connection` had been stored `seconds` earlier."
  def stored_earlier(connection, seconds) do
    {_count, nil} =
      Repo.update_all(from(s in ConnectionSecret, where: s.connection_id == ^connection.id),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -seconds, :second)]
      )

    :ok
  end
end

defmodule ApiaryWeb.Contract.ConnectionSecretsController do
  @moduledoc false

  # `POST /v1/connections/{connection_id}/secrets`, an adapter storing in Qory Apiary the
  # keys of one connection (the integration contract's `connection-secrets.schema.json`),
  # sealed to the instance's signing key. Reached only through
  # `ApiaryWeb.Contract.AdapterRequest`, which verifies the request under the adapter's
  # access key, refuses what comes before the body, and signs the answer. The body is read
  # raw, up to 1 MiB (`ApiaryWeb.Contract.RawBody`).
  #
  # Then, in order:
  #
  #   1. an adapter installed with Qory Apiary and no longer listed in
  #      `QORY_INSTALLED_ADAPTERS` is `404` `not_found`, whatever its body
  #      (`Apiary.Adapters.ConnectionSecrets.listed/1`);
  #   2. a body the contract refuses is `400` `invalid_request`
  #      (`Apiary.Adapters.Wire.secrets_upload/1`);
  #   3. a `time` more than 300 seconds from the clock, either way, or a request whose
  #      signature was accepted before, is `401`, unsigned
  #      (`ApiaryWeb.Contract.AdapterRequest.accept/2`);
  #   4. `403` `forbidden` for a key that may not store them
  #      (`adapter.connection_secrets_set`); `403` `connection_unknown`; `409`
  #      `connection_ended`; `409` `connection_suspended`; a pending connection is taken,
  #      as the keys come before the return that connects it;
  #   5. an envelope sealed to a server key the instance does not hold is `400`
  #      `unknown_server_key`; one that does not open, a plaintext the contract refuses, and
  #      a name that `connection_secrets` of the adapter's latest description does not list,
  #      are `400` `invalid_request`;
  #   6. else the keys replace every key stored for the connection, and the answer is `204`,
  #      signed, with no body (`Apiary.Adapters.ConnectionSecrets.store/4`).
  #
  # `GET` of the same path, the adapter reading those keys back
  # (`connection-secrets-answer.schema.json`), sealed to the access key the request verified
  # under: the `404` of 1; a query is `400` `invalid_request`; then the refusals of 4, for
  # `adapter.connection_secrets_seal`, a pending connection `connection_unknown`; else
  # `200`, signed, `{version: 1, revision, sealed}`, `revision` the request's
  # (`X-Qory-Contract-Version`), an empty list sealed for a connection with no key
  # (`Apiary.Adapters.ConnectionSecrets.seal/4`).
  #
  # When the keys cannot be stored or read, or anything raises, the answer is `503`
  # `unavailable`. The `info` and the associated data are built from the adapter, the access
  # key and the connection found, never from the body. Nothing here logs the body, a value, a
  # header, a key or a signature: a failure is logged by the exception's module alone.

  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :factory

  require Logger

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{ConnectionSecrets, Wire}
  alias ApiaryWeb.Contract.AdapterRequest

  @doc false
  def create(conn, %{"connection_id" => connection_id}) do
    raw = conn.assigns.raw_body
    conn = assign(conn, :raw_body, nil)

    key = conn.assigns.access_key

    with :ok <- ConnectionSecrets.listed(key),
         {:ok, upload} <- Wire.secrets_upload(raw),
         {:ok, conn} <- AdapterRequest.accept(conn, upload.time),
         :ok <-
           ConnectionSecrets.store(Scope.for_access_key(key), key, connection_id, upload.sealed) do
      send_resp(conn, 204, "")
    else
      :error -> refuse(conn, 400, "invalid_request")
      :unauthorized -> refuse(conn, 401, "unauthorized")
      {:error, reason} -> refuse(conn, reason)
    end
  rescue
    exception ->
      Logger.error("a connection's keys could not be stored: " <> inspect(exception.__struct__))

      refuse(conn, 503, "unavailable")
  end

  @doc false
  def show(conn, %{"connection_id" => connection_id}) do
    key = conn.assigns.access_key

    with :ok <- ConnectionSecrets.listed(key),
         "" <- conn.query_string,
         {:ok, body} <-
           ConnectionSecrets.seal(
             Scope.for_access_key(key),
             key,
             connection_id,
             conn.assigns.contract_version
           ) do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, body)
    else
      query when is_binary(query) -> refuse(conn, 400, "invalid_request")
      {:error, reason} -> refuse(conn, reason)
    end
  rescue
    exception ->
      Logger.error("a connection's keys could not be sealed: " <> inspect(exception.__struct__))
      refuse(conn, 503, "unavailable")
  end

  defp refuse(conn, :not_found), do: refuse(conn, 404, "not_found")
  defp refuse(conn, :forbidden), do: refuse(conn, 403, "forbidden")
  defp refuse(conn, :unknown), do: refuse(conn, 403, "connection_unknown")
  defp refuse(conn, :ended), do: refuse(conn, 409, "connection_ended")
  defp refuse(conn, :suspended), do: refuse(conn, 409, "connection_suspended")
  defp refuse(conn, :server_key), do: refuse(conn, 400, "unknown_server_key")

  defp refuse(conn, reason) when reason in [:sealed, :open, :plaintext, :undeclared],
    do: refuse(conn, 400, "invalid_request")

  defp refuse(conn, _unavailable), do: refuse(conn, 503, "unavailable")

  defp refuse(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end

defmodule ApiaryWeb.Contract.ChangesSeenController do
  @moduledoc false

  # `POST /v1/changes-seen`, an adapter's report of the change requests of one collection
  # (the integration contract's `changes-seen.schema.json`, `Apiary.ChangeRequests.Seen`).
  # Reached only through `ApiaryWeb.Contract.AdapterRequest`, which verifies the request
  # under the adapter's access key, refuses what comes before the body, and signs the
  # answer. The body is read raw, up to 1 MiB (`ApiaryWeb.Contract.RawBody`).
  #
  # Then, in order: a body the contract refuses, a member twice among them, is `400`
  # `invalid_request`; a `time` more than 300 seconds from the clock, either way, or a
  # request whose signature was accepted before, is `401`, unsigned
  # (`ApiaryWeb.Contract.AdapterRequest.accept/2`); then `403` `forbidden` for a key that
  # may not post (`changes_seen.post`), before any collection is looked up; `409`
  # `connection_ended`, `connection_suspended` or `collection_not_linked`, for the
  # body's `collection_ref`; `400` `invalid_request` for a listing's part that disagrees
  # with the parts before it; else `204`, signed, with no body. When the report cannot be
  # stored, the answer is `503` `unavailable`. Nothing here logs the body, a header or a
  # signature.

  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :factory

  require Logger

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Wire
  alias Apiary.ChangeRequests.Seen
  alias ApiaryWeb.Contract.AdapterRequest

  @doc false
  def create(conn, _params) do
    with {:ok, body} <- Wire.decode(conn.assigns.raw_body),
         {:ok, report} <- Seen.read(body),
         {:ok, conn} <- AdapterRequest.accept(conn, report.time),
         scope = Scope.for_access_key(conn.assigns.access_key),
         {:ok, :accepted} <- Seen.post(scope, report) do
      send_resp(conn, 204, "")
    else
      :error -> refuse(conn, 400, "invalid_request")
      :unauthorized -> refuse(conn, 401, "unauthorized")
      {:error, :forbidden} -> refuse(conn, 403, "forbidden")
      {:error, :ended} -> refuse(conn, 409, "connection_ended")
      {:error, :suspended} -> refuse(conn, 409, "connection_suspended")
      {:error, :not_linked} -> refuse(conn, 409, "collection_not_linked")
      {:error, :invalid} -> refuse(conn, 400, "invalid_request")
    end
  rescue
    exception ->
      Logger.error(
        "an adapter's change requests could not be stored: " <> inspect(exception.__struct__)
      )

      refuse(conn, 503, "unavailable")
  end

  defp refuse(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end

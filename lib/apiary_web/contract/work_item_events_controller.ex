defmodule ApiaryWeb.Contract.WorkItemEventsController do
  @moduledoc false

  # `POST /v1/work-item-events`, an adapter's report that something changed, or ended, at
  # a system it works with (the integration contract's `work-item-events.schema.json`,
  # `Apiary.Facts`). Reached only through `ApiaryWeb.Contract.AdapterRequest`, which
  # verifies the request under the adapter's access key, refuses what comes before the
  # body, and signs the answer. The body is read raw, up to 1 MiB
  # (`ApiaryWeb.Contract.RawBody`).
  #
  # Then, in order: a body the contract refuses, a member twice among them, is `400`
  # `invalid_request`; a `time` more than 300 seconds from the clock, either way, or a
  # request whose signature was accepted before, is `401`, unsigned
  # (`ApiaryWeb.Contract.AdapterRequest.accept/2`); then `403` `forbidden` for a key that
  # may not report an event (`work_item_event.report`), before any subject is looked up;
  # for a `collection_ref` alone, `409` `connection_ended`, `connection_suspended` or
  # `collection_not_linked`, as for the items of a collection; `400` `invalid_request` for
  # a kind that no item of the adapter's `event_kinds` has; else `204`, signed, with no
  # body. The `204` changes nothing for a subject that Qory Apiary does not hold, a repeat,
  # a late event and a `cleared` with no `open` (`Apiary.Facts.report/2`). Never
  # `connection_unknown`: the body names no connection. When the event cannot be stored,
  # the answer is `503` `unavailable`. Nothing here logs the body, a header or a signature.

  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :factory

  require Logger

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Wire
  alias Apiary.Facts
  alias ApiaryWeb.Contract.AdapterRequest

  @doc false
  def create(conn, _params) do
    with {:ok, body} <- Wire.decode(conn.assigns.raw_body),
         {:ok, event} <- Facts.read(body),
         {:ok, conn} <- AdapterRequest.accept(conn, event.time),
         scope = Scope.for_access_key(conn.assigns.access_key),
         {:ok, :accepted} <- Facts.report(scope, event) do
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
        "an adapter's work item event could not be stored: " <> inspect(exception.__struct__)
      )

      refuse(conn, 503, "unavailable")
  end

  defp refuse(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end

defmodule ApiaryWeb.Contract.VariablesController do
  @moduledoc """
  The variables and secrets at one place for a diagnostics key: a signed
  `GET /v1/variables?scope=<scope>`, the place an organisation, a workspace or a target of
  any organisation of the instance (`Apiary.VariablesApi`). The request is reached only
  through `ApiaryWeb.Contract.SignedRequest` with `kinds: [:diagnostics]`, as
  `GET /v1/runs` is (`ApiaryWeb.Contract.RunListController`), so it is verified, refused
  and signed as that request is. The query is read only after that check.

  The key reads the variables of every place of the instance, with their values, and the
  names of its secrets, never their values (`variable.list_instance`, `Apiary.Access`); a
  key that may not is `401`. The answer is `200`, `application/json`, the contract's
  variable list; a query that breaks its rule is `400`
  `{"error":"invalid_request","parameter":<name>}`; a place that does not exist is `404`
  `not_found`, as is the request where the `secrets` feature is off; a list that cannot be
  built is `503` `unavailable`. Nothing of the variables, the key or the query is logged,
  and no read is recorded.

  The list needs the `observability` feature too, as the run list does: where it is off,
  a verified request is `404` `not_found`, signed (`ApiaryWeb.Features`), and any other
  is the `404` of a path that does not exist (`ApiaryWeb.Features.Routes`).
  """
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :observability

  require Logger

  alias Apiary.{Access, Features, VariablesApi}
  alias Apiary.Accounts.Scope
  alias Apiary.Runs.Run

  def index(conn, _params) do
    scope = Scope.for_access_key(conn.assigns.access_key)

    # Before the access check, which refuses an action whose feature is off.
    with {:feature, true} <- {:feature, Features.on?(:secrets)},
         {:access, :ok} <- {:access, Access.check(scope, :"variable.list_instance", %Run{})},
         {:query, {:ok, place}} <- {:query, VariablesApi.parse_scope(conn.query_string)},
         {:ok, document} <- VariablesApi.list(place) do
      json(conn, document)
    else
      {:access, {:error, _refused}} ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})

      {:query, {:error, parameter}} ->
        conn
        |> put_status(400)
        |> json(%{error: "invalid_request", parameter: parameter})

      {:feature, false} ->
        conn |> put_status(404) |> json(%{error: "not_found"})

      {:error, :not_found} ->
        conn |> put_status(404) |> json(%{error: "not_found"})
    end
  rescue
    exception ->
      # The class alone: the message can contain the variables or the query.
      Logger.error("variable list not built: #{inspect(exception.__struct__)}")
      conn |> put_status(503) |> json(%{error: "unavailable"})
  end
end

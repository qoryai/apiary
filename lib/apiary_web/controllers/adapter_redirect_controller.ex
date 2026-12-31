defmodule ApiaryWeb.AdapterRedirectController do
  # A link that names an organisation's connection to an integration by the connection's
  # public id (`GET /integrations/:connection_id`, `ac_…`), as an adapter gives one. Not a
  # page.
  #
  # To a signed-in person who reaches the connection's organisation and may read its
  # integrations there (`Apiary.Adapters.Connections.locate/2`), it leads to the
  # integration's page in that organisation. With `return`, what the adapter hands back
  # when the person comes back from it, it first takes the return
  # (`Apiary.Adapters.Connections.complete_return/4`) with the nonce the person's session
  # kept when they pressed Install (`ApiaryWeb.ConnectSession`), and says how the install
  # ended there. Where the session keeps a step of the workspace set-up beside that nonce
  # (`ApiaryWeb.ConnectSession.back?/1`), an install started there, the return leads to
  # that step, such as `/<org>/main/set-up/sources`, in place of the
  # integration's page. A return the person did not start in this browser gets a page that
  # shows so; a link that contains no connection they reach, and a return that is bad,
  # expired or used, as a path that does not exist, whoever asks, so the response does not
  # show whether one exists. Behind sign-in: an anonymous visitor is sent to log in first.
  # `return` is kept out of the logs (`:filter_parameters`). Every response of this
  # controller, the redirect, after a return or not, the 403 page and the 404 alike, has
  # the header `Referrer-Policy: no-referrer`, so no page it leads to sends the link, with
  # its `return`, on as a referrer.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :controller

  plug :no_referrer

  use ApiaryWeb.Features, :factory

  alias Apiary.Adapters
  alias Apiary.Adapters.{Connection, Connections, Grants}
  alias ApiaryWeb.ConnectSession

  def show(conn, %{"connection_id" => connection_id} = params) do
    case Connections.locate(conn.assigns.current_scope, connection_id) do
      {:ok, connection, scope} ->
        path = ~p"/#{scope.organisation}/settings/integrations/#{connection.adapter}"

        case params do
          %{"return" => token} -> complete(conn, connection, token, path, scope)
          _none -> redirect(conn, to: path)
        end

      :error ->
        raise ApiaryWeb.NotFound
    end
  end

  defp complete(conn, connection, token, path, scope) do
    session_nonce = ConnectSession.fetch(conn, connection.public_id)

    case Connections.complete_return(
           conn.assigns.current_scope,
           connection.public_id,
           token,
           session_nonce
         ) do
      {:ok, outcome} ->
        to =
          case ConnectSession.back(conn, connection.public_id) do
            nil -> path
            back -> back_path(scope, back) || path
          end

        conn
        |> ConnectSession.drop(connection.public_id)
        |> told(outcome, connection)
        |> redirect(to: to)

      {:error, :wrong_person} ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(403, wrong_person())

      {:error, :not_found} ->
        raise ApiaryWeb.NotFound
    end
  end

  defp no_referrer(conn, _opts), do: put_resp_header(conn, "referrer-policy", "no-referrer")

  # How the install ended, said on the integration's page. A linked return to an adapter
  # without collections says nothing while it has not reported the account: the page says
  # "Connecting…" until then. For an adapter that keeps the keys the organisation enters
  # (`Apiary.Adapters.connection_keys?/1`), a return without a change says nothing, and
  # three refusals have words for keys (`refused_keys/2`).
  defp told(conn, outcome, %Connection{adapter: adapter} = connection) do
    if outcome == :linked and not Adapters.collections?(adapter) and
         is_nil(Grants.live_for_connection(connection)),
       do: conn,
       else: told(conn, outcome, Adapters.title(adapter), Adapters.connection_keys?(adapter))
  end

  defp told(conn, :linked, name, _keys?),
    do: put_flash(conn, :info, gettext("%{integration} is connected.", integration: name))

  defp told(conn, :cancelled, _name, true), do: conn

  defp told(conn, :cancelled, name, false) do
    put_flash(
      conn,
      :info,
      gettext("You cancelled the install on %{integration}. Nothing has changed.",
        integration: name
      )
    )
  end

  defp told(conn, {:refused, reason}, name, keys?) do
    words = (keys? && refused_keys(reason, name)) || refused(reason, name)
    put_flash(conn, :error, words)
  end

  defp refused_keys(:connection_held, name) do
    gettext("Another account is connected. To use this one, uninstall %{integration} first.",
      integration: name
    )
  end

  defp refused_keys(:pass_expired, _name), do: gettext("That took too long. Try again.")

  defp refused_keys(:source_unavailable, _name),
    do: gettext("That didn't work just now. Try again.")

  defp refused_keys(_reason, _name), do: nil

  defp refused(:person_not_permitted, name) do
    gettext(
      "%{integration} doesn't confirm that you administer that account. Ask an admin of the account to install it.",
      integration: name
    )
  end

  defp refused(:grant_taken, _name),
    do: gettext("That account is already connected to another organisation.")

  defp refused(:connection_held, name) do
    gettext(
      "Uninstall the app from the account you just chose, in that account's %{integration} settings. To use that account here, disconnect the connected account first, then install again.",
      integration: name
    )
  end

  defp refused(:grant_not_confirmed, name) do
    gettext(
      "%{integration} couldn't confirm that installation for you. Install it again from Integrations.",
      integration: name
    )
  end

  defp refused(:grant_suspended, name) do
    gettext(
      "That installation is suspended on %{integration}. Lift the suspension there, then install it again.",
      integration: name
    )
  end

  defp refused(:permission_missing, name) do
    gettext(
      "An owner of the account must approve the updated permissions on %{integration}, then install it again.",
      integration: name
    )
  end

  defp refused(:pass_expired, _name),
    do: gettext("The install took too long and expired. Install it again from Integrations.")

  defp refused(:source_unavailable, _name),
    do: gettext("The installation couldn't be completed just now. Press Install to try again.")

  # The page for a return the person did not start in this browser.
  defp wrong_person do
    gettext(
      "Only the person who started this install can finish it, in the browser they started it in. To install it yourself, start again from Integrations."
    )
  end

  # The path of the workspace set-up's step that `back` is set to
  # (`ApiaryWeb.ConnectSession.back?/1`): with the workspace's public id, the step's page in
  # the workspace, at its address as it is now; nil for a workspace of the organisation no
  # longer in use. Without a workspace, the organisation's overview, which leads to its
  # workspaces.
  defp back_path(scope, back) do
    case String.split(back, ":") do
      [_page, step, "workspace=" <> id] ->
        case Enum.find(Apiary.Organisations.list_workspaces(scope), &(&1.public_id == id)) do
          nil -> nil
          workspace -> ~p"/#{scope.organisation}/#{workspace}/set-up/#{step}"
        end

      _other ->
        ~p"/#{scope.organisation}"
    end
  end
end

defmodule ApiaryWeb.RecentSignIn do
  @moduledoc """
  Asks for a recent sign-in before a form of Instance settings opens, so that nobody fills
  in a form whose save then sends them to the log-in page. A plug, for the form's routes:

      plug ApiaryWeb.RecentSignIn, :"connected_application.create"

  An instance admin who may take the action (`ApiaryWeb.Access.instance_can?/2`) and signed
  in more than 15 minutes ago goes to the log-in page, and back to the form once they have
  signed in again. For anyone else the page answers as it does without the plug. The limit
  is `ApiaryWeb.UserAuth`'s for a page that asks for a recent sign-in; a save has 20 minutes
  (`Apiary.Accounts.sudo_mode?/2`), so a form that opens leaves at least 5.

  A patch makes no request, so a LiveView asks `recent?/1` as it opens the form, and
  redirects to the form's path, where the plug keeps the way back in the session.
  """
  @behaviour Plug

  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import Phoenix.Controller, only: [current_path: 1, put_flash: 3, redirect: 2]

  alias Apiary.Accounts
  alias Apiary.Accounts.Scope

  @impl true
  def init(action), do: action

  @impl true
  def call(conn, action) do
    scope = conn.assigns.current_scope

    if recent?(scope) or not ApiaryWeb.Access.instance_can?(scope, action) do
      conn
    else
      conn
      |> put_flash(:error, gettext("You must re-authenticate to access this page."))
      |> Plug.Conn.put_session(:user_return_to, current_path(conn))
      |> redirect(to: ~p"/users/log-in")
      |> Plug.Conn.halt()
    end
  end

  @doc "recent?/1 is whether the person of `scope` signed in within the last 15 minutes."
  @spec recent?(Scope.t() | nil) :: boolean
  def recent?(%Scope{user: user}), do: Accounts.sudo_mode?(user, -15)
  def recent?(nil), do: false
end

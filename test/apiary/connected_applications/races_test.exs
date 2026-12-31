defmodule Apiary.ConnectedApplications.RacesTest do
  @moduledoc """
  What happens at the same moment around a sign-in to a connected application, each side on
  a connection of its own (`Apiary.Races`): two refreshes, a log-out and a page that
  extends the session, a log-out in the application and a refresh, and two first uses of
  the signing key.
  """
  use ExUnit.Case, async: false

  import Apiary.AccountsFixtures, only: [offset_user_token: 3]
  import Apiary.ConnectedApplicationsFixtures
  import Apiary.Races

  alias Apiary.{Accounts, ConnectedApplications, Repo}
  alias Apiary.ConnectedApplications.SigningKey

  setup_all :clean_up_leftovers
  setup :setup_races

  # The instance's tables, which no organisation takes with it.
  setup_all do: remove()

  setup do: on_exit(&remove/0)

  defp remove do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, &delete_applications/0)
  end

  # A sign-in of a person: their session, and the first answer.
  defp signed_in do
    %{user: user} = sign_up()
    session = session_fixture(user)

    application = stored_application_fixture()

    code = ConnectedApplications.authorize(application, session.session_id, sign_in_request())

    {:ok, %{refresh_token: token}} =
      ConnectedApplications.exchange(application, code, %{
        return_address: application.return_address,
        code_verifier: code_verifier()
      })

    {application, session, token}
  end

  test "two refreshes both get a token about the person, and one the next refresh token" do
    {application, _session, token} = signed_in()

    {first, first_pid} = hold(fn -> ConnectedApplications.refresh(application, token) end)
    assert {:ok, %{refresh_token: "qas_" <> _next = next}} = first.result

    second = start(fn -> ConnectedApplications.refresh(application, token) end)
    await_blocked(second.backend, first_pid)
    commit(first)

    assert {:ok, %{refresh_token: nil, id_token: _token}} = Task.await(second.task)
    assert {:ok, _answer} = ConnectedApplications.refresh(application, next)
  end

  test "a page that would extend the session during a log-out extends nothing" do
    {application, session, token} = signed_in()
    # Old enough for the page to replace it.
    offset_user_token(session.token, -8, :day)

    {log_out, log_out_pid} = hold(fn -> Accounts.end_session(session.token) end)

    page =
      start(fn ->
        Phoenix.ConnTest.build_conn()
        |> Plug.Test.init_test_session(%{user_token: session.token})
        |> ApiaryWeb.UserAuth.fetch_current_scope_for_user([])
      end)

    await_blocked(page.backend, log_out_pid)
    commit(log_out)

    conn = Task.await(page.task)
    assert conn.assigns.current_scope == nil
    assert Plug.Conn.get_session(conn, :user_token) == session.token
    assert Accounts.get_session_user(session.session_id) == nil
    assert ConnectedApplications.refresh(application, token) == {:error, :refused}
  end

  test "a log-out in the application during a refresh leaves no live session" do
    {application, session, token} = signed_in()

    {refresh, _pid} = hold(fn -> ConnectedApplications.refresh(application, token) end)
    assert {:ok, %{refresh_token: next}} = refresh.result
    assert [_token] = ConnectedApplications.log_out(application, token)
    commit(refresh)

    assert Accounts.get_session_user(session.session_id) == nil
    assert ConnectedApplications.refresh(application, next) == {:error, :refused}
  end

  test "a refresh during a log-out in the application leaves no live session" do
    {application, session, token} = signed_in()

    {log_out, _pid} = hold(fn -> ConnectedApplications.log_out(application, token) end)
    assert [_token] = log_out.result
    assert {:ok, %{refresh_token: next}} = ConnectedApplications.refresh(application, token)
    commit(log_out)

    assert Accounts.get_session_user(session.session_id) == nil
    assert ConnectedApplications.refresh(application, next) == {:error, :refused}
  end

  test "two first uses make one signing key" do
    {first, first_pid} = hold(fn -> SigningKey.current() end)
    second = start(fn -> SigningKey.current() end)
    await_blocked(second.backend, first_pid)
    commit(first)

    assert Task.await(second.task).kid == first.result.kid
    assert [_one] = SigningKey.list()
  end
end

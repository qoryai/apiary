defmodule ApiaryProWeb.UserLive.InvitationLimitsTest do
  @moduledoc """
  The edition's sign-up page with an invitation is a page a link opens: each load counts against
  the client address's limit (`ApiaryWeb.AttemptLimits`) before the token is looked up,
  as on the core's pages, and past it a real token and an unknown one get the same answer.
  A form sent counts against the client's limit of emails, but one with the address the
  invitation was sent to.
  """
  # The limits come from the application environment, which every test shares: here the
  # numbers the module gives, not the test configuration's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures

  alias ApiaryWeb.AttemptLimits

  @message "Too many attempts. Try again in a few minutes."

  setup do
    config = Application.get_env(:apiary, AttemptLimits)
    Application.delete_env(:apiary, AttemptLimits)
    on_exit(fn -> Application.put_env(:apiary, AttemptLimits, config) end)

    %{scope: owner} = sign_up_fixture()
    %{token: token, invitation: invitation} = invitation_fixture(owner)
    %{token: token, invited: invitation.email}
  end

  defp from(text) do
    {:ok, address} = :inet.parse_address(String.to_charlist(text))
    Plug.Test.put_peer_data(build_conn(), %{address: address, port: 4711, ssl_cert: nil})
  end

  # Spends what is left of the client's bucket.
  defp spend_page(client) do
    if AttemptLimits.link_page(client) == :ok, do: spend_page(client)
  end

  test "past a client's limit, a real token and an unknown one get the same answer, and the page without a token is not counted",
       %{token: token} do
    client = "198.51.100.60"

    {:ok, lv, _html} = live(from(client), ~p"/users/register?invitation=#{token}")
    assert has_element?(lv, "#registration_form")

    spend_page(client)

    for path <- [
          ~p"/users/register?invitation=#{token}",
          ~p"/users/register?invitation=not-a-token"
        ] do
      assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
               live(from(client), path)
    end

    assert {:ok, _lv, _html} = live(from(client), ~p"/users/register")

    # Another client address is not counted.
    {:ok, lv, _html} = live(from("198.51.100.61"), ~p"/users/register?invitation=#{token}")
    assert has_element?(lv, "#registration_form")
  end

  # Spends what is left of the client's emails.
  defp spend_emails(client) do
    if AttemptLimits.email_request(client) == :ok, do: spend_emails(client)
  end

  defp sign_up(client, email, path \\ ~p"/users/register") do
    {:ok, lv, _html} = live(from(client), path)
    name = if path == ~p"/users/register", do: %{organisation_name: unique_organisation_name()}

    html =
      lv
      |> form("#registration_form", user: Map.merge(%{email: email}, name || %{}))
      |> render_submit()

    {lv, html}
  end

  test "past a client's 20 emails, a free address and a taken one get the same answer, and no account is made" do
    ApiaryPro.SignUpFixtures.open!([:organisation])
    client = "198.51.100.62"
    spend_emails(client)
    free = unique_user_email()

    for email <- [free, user_fixture().email] do
      {lv, html} = sign_up(client, email)
      assert html =~ "Too many attempts."
      refute html =~ "Check your email"
      refute html =~ "has already been taken"
      assert has_element?(lv, "#registration_form input[name='user[email]'][value='#{email}']")
    end

    refute Apiary.Accounts.get_user_by_email(free)

    {_lv, html} = sign_up("198.51.100.63", free)
    assert html =~ "Check your email"
    assert Apiary.Accounts.get_user_by_email(free)
  end

  test "past it, the address of an invitation signs up, and no other one on that page does, once it is used",
       %{token: token, invited: invited} do
    ApiaryPro.SignUpFixtures.open!([:organisation])
    client = "198.51.100.64"
    spend_emails(client)

    {lv, html} =
      sign_up(client, String.upcase(invited), ~p"/users/register?invitation=#{token}")

    assert html =~ "Check your email"
    assert Apiary.Accounts.get_user_by_email(invited)

    # The page still takes the form.
    other = unique_user_email()
    form = %{"email" => other, "organisation_name" => unique_organisation_name()}
    assert render_click(lv, "save", %{"user" => form}) =~ "Too many attempts."
    refute Apiary.Accounts.get_user_by_email(other)
  end

  test "past it, another address than the invitation's is refused, and the invitation stays",
       %{token: token, invited: invited} do
    client = "198.51.100.65"
    spend_emails(client)
    path = ~p"/users/register?invitation=#{token}"

    other = unique_user_email()
    {_lv, html} = sign_up(client, other, path)
    assert html =~ "Too many attempts."
    refute html =~ "Check your email"
    refute Apiary.Accounts.get_user_by_email(other)

    {_lv, html} = sign_up(client, invited, path)
    assert html =~ "Check your email"
  end
end

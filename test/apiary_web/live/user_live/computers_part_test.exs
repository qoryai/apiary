defmodule ApiaryWeb.UserLive.ComputersPartTest do
  # Account › Computers (`ApiaryWeb.UserLive.ComputersPart`), with the feature
  # `member_sessions`: the list of the computers a person logged in from in the terminal,
  # Log out… confirmed in place, and its place in Keys for qory's. Not async: the
  # instance's features are the node's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures

  alias Apiary.{AccessKeys, Repo}
  alias Apiary.AccessKeys.AccessKey

  @moduletag with_features: Apiary.Features.all(), unreleased: true

  setup :register_and_log_in_user

  defp switch(state) do
    features = Application.get_env(:apiary, :features) -- [:member_sessions]
    features = if state == :on, do: features ++ [:member_sessions], else: features
    Application.put_env(:apiary, :features, features)
  end

  test "has the command to log in, and the computers once there are some",
       %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/users/settings")

    assert has_element?(
             view,
             "#computers #computers-command",
             "qory apiary login " <> ApiaryWeb.Endpoint.url()
           )

    refute has_element?(view, "#computers-list")
    refute has_element?(view, "#member-keys")

    # The first, and any after it, that logs in while the page is open is listed at once.
    %{access_key: key} = login_key_fixture(scope, "dana-macbook")
    assert has_element?(view, "#computers", "Computers")
    assert has_element?(view, "#computer-#{key.key_id}-name", "dana-macbook")
    assert has_element?(view, "#computer-#{key.key_id}", "Logged in")
    assert has_element?(view, "#computer-#{key.key_id}-logged-in")
    # The command stands above the list.
    assert has_element?(view, "div:has(> #computers-command) ~ #computers-list")
    assert has_element?(view, "#computer-#{key.key_id}", "Last used")
    assert has_element?(view, "#computer-#{key.key_id}-used", "Never")

    %{access_key: second} = login_key_fixture(scope, "dana-desktop")
    assert has_element?(view, "#computer-#{second.key_id}-name", "dana-desktop")

    {:ok, view, _html} = live(conn, ~p"/users/settings/preferences")
    refute has_element?(view, "#computers")
  end

  test "Log out… asks, and ends the computer's key", %{conn: conn, scope: scope} do
    %{access_key: key} = login_key_fixture(scope, "dana-macbook")
    {:ok, view, _html} = live(conn, ~p"/users/settings")

    view |> element("#computer-#{key.key_id}-log-out", "Log out…") |> render_click()
    assert_patch(view, ~p"/users/settings/computers/#{key.key_id}/log-out")

    confirm = "#computer-#{key.key_id}-confirm"
    assert has_element?(view, confirm, "Log out dana-macbook?")

    assert has_element?(
             view,
             confirm,
             "It can do nothing as you until you log in there again."
           )

    view |> element("#{confirm}-button", "Yes, log out") |> render_click()
    assert_patch(view, ~p"/users/settings")
    assert render(view) =~ "dana-macbook is logged out."
    refute has_element?(view, "#computers-list")
    assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
    assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
  end

  test "a log-out's path of a computer that is not the person's shows no question", ctx do
    %{scope: other} = Apiary.OrganisationsFixtures.sign_up_fixture()
    %{access_key: key} = login_key_fixture(other)

    assert {:error, {:live_redirect, %{to: "/users/settings"}}} =
             live(ctx.conn, ~p"/users/settings/computers/#{key.key_id}/log-out")

    assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, key.id)
  end

  test "each state of the feature shows its keys alone", %{conn: conn, scope: scope} do
    %{access_key: login} = login_key_fixture(scope, "dana-macbook")
    switch(:off)
    %{access_key: page} = member_key_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/users/settings")
    refute has_element?(view, "#computers")
    assert has_element?(view, "#member-key-#{page.key_id}")
    refute render(view) =~ "dana-macbook"
    path = "/users/settings/computers/#{login.key_id}/log-out"
    assert conn |> get(path) |> response(404) == conn |> get("/users/no-such") |> response(404)
    # Nor is a person who is not logged in sent to log in, as for a page that exists.
    assert get(build_conn(), path).status == 404

    switch(:on)
    {:ok, view, _html} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#computer-#{login.key_id}")
    refute has_element?(view, "#member-keys")
    refute render(view) =~ page.key_id
  end
end

defmodule ApiaryWeb.UserLive.MemberKeysPartTest do
  # Account › Keys for qory (`ApiaryWeb.UserLive.MemberKeysPart`): Get the command, the key
  # that arrives, the list, Revoke… confirmed in place, and the part's absence without the
  # feature `secrets`. Not async: one test turns the feature off for the whole node.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures

  alias Apiary.{AccessKeys, Repo, SigningKey}
  alias Apiary.AccessKeys.AccessKey

  @moduletag needs: :secrets

  setup :register_and_log_in_user

  test "gets the command, waits for the key, lists it, and revokes it", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/users/settings")

    assert has_element?(view, "#member-keys-title", "Keys for qory")
    refute has_element?(view, "#member-keys-list")

    view |> element("#member-code-button") |> render_click()
    assert_patch(view, ~p"/users/settings/member-keys/new-code")

    command = view |> element("#member-code-command") |> render()

    [_, code] =
      Regex.run(~r/qory apiary enrol \S+ (qecm_[0-9A-Z]{26}\.[A-Za-z0-9_-]+)/, command)

    assert String.ends_with?(code, "." <> SigningKey.fingerprint())
    assert has_element?(view, "#member-code-waiting")
    refute has_element?(view, "#member-code-button")

    # No title carries the code.
    refute render(view) =~ ~r{<title[^>]*>[^<]*qecm_}

    [head, _fingerprint] = String.split(code, ".", parts: 2)
    {request, _pair} = member_enrolment(head, "laptop")
    {:ok, key} = AccessKeys.enrol_member(request)

    assert has_element?(view, "#member-code-arrived", "laptop is active.")
    refute has_element?(view, "#member-code-command")
    assert has_element?(view, "#member-key-#{key.key_id}-label", "laptop")

    view |> element("#member-code-done") |> render_click()
    assert_patch(view, ~p"/users/settings")
    refute has_element?(view, "#member-code-issued")

    {:ok, view, _html} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#member-key-#{key.key_id}-used", "Never")

    view |> element("#member-key-#{key.key_id}-revoke") |> render_click()
    assert_patch(view, ~p"/users/settings/member-keys/#{key.key_id}/revoke")
    assert has_element?(view, "#member-key-#{key.key_id}-confirm", "Revoke laptop?")

    view |> element("#member-key-#{key.key_id}-confirm-button") |> render_click()
    assert_patch(view, ~p"/users/settings")
    assert render(view) =~ "laptop is revoked."
    refute has_element?(view, "#member-key-#{key.key_id}")
    assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
  end

  test "the command's path, opened again, has no code", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/users/settings"}}} =
             live(conn, ~p"/users/settings/member-keys/new-code")
  end

  test "a revoke's path of a key that is not the person's shows no confirm", %{conn: conn} do
    %{scope: other} = Apiary.OrganisationsFixtures.sign_up_fixture()
    %{access_key: key} = member_key_fixture(other)

    assert {:error, {:live_redirect, %{to: "/users/settings"}}} =
             live(conn, ~p"/users/settings/member-keys/#{key.key_id}/revoke")

    assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, key.id)
  end

  test "says when the person holds as many keys as they may", %{conn: conn, scope: scope} do
    for _n <- 1..AccessKeys.member_key_limit(), do: member_key_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#member-keys-full")
    refute has_element?(view, "#member-code-button")
  end

  @tag :feature_sets
  test "is not on the page without the feature secrets", %{conn: conn} do
    previous = Application.get_env(:apiary, :features)
    on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
    Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

    {:ok, view, _html} = live(conn, ~p"/users/settings")
    refute has_element?(view, "#member-keys")
  end
end

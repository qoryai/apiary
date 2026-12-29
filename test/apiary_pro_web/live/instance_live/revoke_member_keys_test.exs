defmodule ApiaryProWeb.InstanceLive.RevokeMemberKeysTest do
  # Instance settings › Accounts, Log out computers… (`ApiaryProWeb.InstanceLive.Accounts`,
  # `Apiary.AccessKeys.revoke_account_member_keys/2`): offered for another account that
  # logged in from the terminal, confirmed on its row, and refused to an admin demoted
  # meanwhile. Not async: the keys write through the suite's instance organisation, and one test turns the feature
  # `secrets` off for the whole node.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures
  import ApiaryPro.OperatorsFixtures

  alias Apiary.{AccessKeys, Repo}
  alias Apiary.Audit.Entry
  alias Apiary.Organisations.Membership

  @moduletag needs: :secrets

  setup %{conn: conn} do
    admin = instance_admin_fixture()
    %{scope: person} = sign_up_fixture()
    %{conn: log_in_user(conn, admin.user), admin: admin, person: person}
  end

  test "is offered only for another account with computers, and logs them all out", ctx do
    %{person: person, admin: admin} = ctx
    %{access_key: one} = login_key_fixture(person)
    %{access_key: two} = login_key_fixture(person)
    # A key that no log-in made is no computer.
    %{scope: keyless} = sign_up_fixture()
    old_member_key_fixture(keyless)
    # An admin logs out their own computers in Account settings.
    login_key_fixture(admin.instance_scope)

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts")
    render_async(lv)

    button = "#account-#{person.user.id}-revoke-keys-button"

    assert has_element?(
             lv,
             ~s(#{button}[aria-label="Log out computers for #{person.user.email}"]),
             "Log out computers…"
           )

    refute has_element?(lv, "#account-#{keyless.user.id}-revoke-keys-button")
    refute has_element?(lv, "#account-#{admin.user.id}-revoke-keys-button")

    lv |> element(button) |> render_click()
    assert_patch(lv, ~p"/instance/accounts/#{person.user.id}/revoke-keys")

    assert has_element?(
             lv,
             "#account-#{person.user.id}.q-confirming #revoke-keys-question",
             "Log out #{person.user.email}'s computers?"
           )

    assert has_element?(
             lv,
             "#revoke-keys",
             "Nothing there can act as them until they log in again."
           )

    assert has_element?(lv, "#revoke-keys-cancel[phx-mounted]")
    refute has_element?(lv, "#suspend-account")

    lv |> element("#revoke-keys-confirm", "Yes, log out") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")

    assert AccessKeys.list_member_keys(person) == []
    assert AccessKeys.fetch_member_key_for_verification(one.key_id) == :error

    assert Repo.all(
             from e in Entry,
               where: e.subject_id in ^[one.id, two.id] and e.action == "access_key.revoke",
               select: e.actor_id
           ) == [admin.user.id, admin.user.id]

    render_async(lv)
    refute has_element?(lv, "#revoke-keys")
    refute has_element?(lv, button)
    assert [_own] = AccessKeys.list_member_keys(admin.instance_scope)
  end

  test "Cancel gives the row back, and nothing is revoked", ctx do
    login_key_fixture(ctx.person)

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts/#{ctx.person.user.id}/revoke-keys")
    render_async(lv)

    lv |> element("#revoke-keys-cancel") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")
    refute has_element?(lv, "#revoke-keys")
    assert [_key] = AccessKeys.list_member_keys(ctx.person)
  end

  test "its path opens no confirmation for an account without computers, nor for their own",
       ctx do
    login_key_fixture(ctx.admin.instance_scope)

    for id <- [ctx.person.user.id, ctx.admin.user.id] do
      {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts/#{id}/revoke-keys")
      render_async(lv)
      refute has_element?(lv, "#revoke-keys")
    end
  end

  test "is refused to an instance admin who is one no longer", ctx do
    login_key_fixture(ctx.person)

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts/#{ctx.person.user.id}/revoke-keys")
    render_async(lv)
    assert has_element?(lv, "#revoke-keys-confirm")

    # Made a member in the database directly, without the broadcast an open page follows,
    # so the event arrives before the page hears of it.
    {1, _} =
      Repo.update_all(
        from(m in Membership,
          where:
            m.user_id == ^ctx.admin.user.id and
              m.organisation_id == ^ctx.admin.instance_scope.organisation.id
        ),
        set: [level: :member]
      )

    lv |> element("#revoke-keys-confirm") |> render_click()
    assert render(lv) =~ "That is no longer possible."
    assert [_key] = AccessKeys.list_member_keys(ctx.person)
  end

  @tag :feature_sets
  test "is not offered without the feature secrets, and its path does not exist", ctx do
    login_key_fixture(ctx.person)

    previous = Application.get_env(:apiary, :features)
    on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
    Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts")
    render_async(lv)
    assert has_element?(lv, "#account-#{ctx.person.user.id}-suspend-button")
    refute has_element?(lv, "#account-#{ctx.person.user.id}-revoke-keys-button")
    assert get(ctx.conn, ~p"/instance/accounts/#{ctx.person.user.id}/revoke-keys").status == 404
  end
end

defmodule ApiaryProWeb.InstanceLive.RevokeMemberKeysTest do
  # Instance settings › Accounts, Revoke keys for qory… (`ApiaryProWeb.InstanceLive.Accounts`,
  # `Apiary.AccessKeys.revoke_account_member_keys/2`): offered for another account with keys
  # for qory, confirmed on its row, and refused to an admin demoted meanwhile. Not async: the
  # keys write through the suite's instance organisation, and one test turns the feature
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

  test "is offered only for another account with keys, and revokes them all", ctx do
    %{person: person, admin: admin} = ctx
    %{access_key: one} = member_key_fixture(person)
    %{access_key: two} = member_key_fixture(person)
    %{user: keyless} = sign_up_fixture()
    # Their own keys are revoked in Account settings.
    member_key_fixture(admin.instance_scope)

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts")
    render_async(lv)

    button = "#account-#{person.user.id}-revoke-keys-button"

    assert has_element?(
             lv,
             ~s(#{button}[aria-label="Revoke keys for qory for #{person.user.email}"]),
             "Revoke keys for qory…"
           )

    refute has_element?(lv, "#account-#{keyless.id}-revoke-keys-button")
    refute has_element?(lv, "#account-#{admin.user.id}-revoke-keys-button")

    lv |> element(button) |> render_click()
    assert_patch(lv, ~p"/instance/accounts/#{person.user.id}/revoke-keys")

    assert has_element?(
             lv,
             "#account-#{person.user.id}.q-confirming #revoke-keys-question",
             "Revoke #{person.user.email}'s keys for qory?"
           )

    assert has_element?(lv, "#revoke-keys", "qory on their computers stops changing variables.")
    assert has_element?(lv, "#revoke-keys-cancel[phx-mounted]")
    refute has_element?(lv, "#suspend-account")

    lv |> element("#revoke-keys-confirm", "Revoke keys") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")

    assert AccessKeys.list_member_keys(person) == []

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

  @tag needs: nil, with_features: Apiary.Features.all(), unreleased: true
  test "with the log-in from the terminal, logs out all their computers", ctx do
    %{access_key: key} = login_key_fixture(ctx.person, "sam-laptop")
    email = ctx.person.user.email

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts")
    render_async(lv)

    button = "#account-#{ctx.person.user.id}-revoke-keys-button"

    assert has_element?(
             lv,
             ~s(#{button}[aria-label="Log out computers for #{email}"]),
             "Log out computers…"
           )

    lv |> element(button) |> render_click()
    assert has_element?(lv, "#revoke-keys-question", "Log out #{email}'s computers?")

    assert has_element?(
             lv,
             "#revoke-keys",
             "Nothing there can act as them until they log in again."
           )

    lv |> element("#revoke-keys-confirm", "Yes, log out") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")
    assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
  end

  test "Cancel gives the row back, and nothing is revoked", ctx do
    member_key_fixture(ctx.person)

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts/#{ctx.person.user.id}/revoke-keys")
    render_async(lv)

    lv |> element("#revoke-keys-cancel") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")
    refute has_element?(lv, "#revoke-keys")
    assert [_key] = AccessKeys.list_member_keys(ctx.person)
  end

  test "its path opens no confirmation for an account without keys, nor for their own", ctx do
    member_key_fixture(ctx.admin.instance_scope)

    for id <- [ctx.person.user.id, ctx.admin.user.id] do
      {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts/#{id}/revoke-keys")
      render_async(lv)
      refute has_element?(lv, "#revoke-keys")
    end
  end

  test "is refused to an instance admin who is one no longer", ctx do
    member_key_fixture(ctx.person)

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
  test "revokes keys made with the feature secrets, without it", ctx do
    member_key_fixture(ctx.person)

    previous = Application.get_env(:apiary, :features)
    on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
    Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

    {:ok, lv, _html} = live(ctx.conn, ~p"/instance/accounts")
    render_async(lv)

    lv |> element("#account-#{ctx.person.user.id}-revoke-keys-button") |> render_click()
    lv |> element("#revoke-keys-confirm") |> render_click()
    assert_patch(lv, ~p"/instance/accounts")
    assert AccessKeys.list_member_keys(ctx.person) == []
  end
end

defmodule ApiaryPro.MemberKeysTest do
  # A member key and its person's account's suspension (`ApiaryPro.Suspensions`): the key
  # is refused from the suspension on, as its account is out of use
  # (`c:Apiary.Edition.active_accounts/2`), its code enrols nothing, and both work again
  # once the account is activated. Nothing is revoked, but for the keys of a log-in from
  # the terminal: the person logs in again.
  # Not async: its tests write through the suite's instance organisation, committed once
  # outside the sandbox, whose row and owners they lock (docs/conventions.md, Tests).
  use Apiary.DataCase, async: false

  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures
  import ApiaryPro.OperatorsFixtures

  alias Apiary.{AccessKeys, Accounts, Repo}
  alias Apiary.AccessKeys.AccessKey
  alias ApiaryPro.Suspensions

  @moduletag needs: :secrets

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, admin: instance_admin_fixture().instance_scope}
  end

  test "a suspended account's key is refused at once, and works again once it is activated",
       %{scope: scope, admin: admin} do
    %{access_key: key} = member_key_fixture(scope)
    assert {:ok, %AccessKey{}} = AccessKeys.fetch_member_key_for_verification(key.key_id)

    {:ok, _} = Suspensions.suspend_account(admin, scope.user.id)
    assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
    assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, key.id)

    {:ok, _} = Suspensions.activate_account(admin, scope.user.id)
    assert {:ok, %AccessKey{}} = AccessKeys.fetch_member_key_for_verification(key.key_id)
  end

  test "a suspended account's code enrols nothing, and it makes none",
       %{scope: scope, admin: admin} do
    scope = put_in(scope.user.authenticated_at, DateTime.utc_now())
    {:ok, _row, code} = AccessKeys.create_member_code(scope)

    {:ok, _} = Suspensions.suspend_account(admin, scope.user.id)

    {request, _pair} = member_enrolment(code)
    assert AccessKeys.enrol_member(request) == {:error, :unauthorized}
    assert AccessKeys.create_member_code(scope) == {:error, :not_found}
  end

  # `needs: nil` in place of the module's: it runs under the features it lists.
  @tag needs: nil, with_features: Apiary.Features.all(), unreleased: true
  test "a suspension ends the log-ins from the terminal and their codes, and pauses the other keys",
       %{scope: scope, admin: admin} do
    features = Application.get_env(:apiary, :features)
    Application.put_env(:apiary, :features, features -- [:member_sessions])
    %{access_key: page} = member_key_fixture(scope)
    Application.put_env(:apiary, :features, features)

    %{access_key: login} = login_key_fixture(scope)
    {:ok, code} = AccessKeys.create_login_code(scope.user.id, "laptop", fn _user -> true end)
    {request, _pair} = member_enrolment(code)

    {:ok, _} = Suspensions.suspend_account(admin, scope.user.id)

    assert AccessKeys.create_login_code(scope.user.id, "laptop", fn _user -> true end) ==
             {:error, :unauthorized}

    assert {:error, _refused} = AccessKeys.enrol_member(request)

    {:ok, _} = Suspensions.activate_account(admin, scope.user.id)
    assert AccessKeys.fetch_member_key_for_verification(login.key_id) == :error
    assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, login.id)
    assert {:error, _cancelled} = AccessKeys.enrol_member(request)
    assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, page.id)
  end

  @tag needs: nil, with_features: Apiary.Features.all(), unreleased: true
  test "a suspended account logs in from no terminal, nor with a code emailed before",
       %{scope: scope, admin: admin} do
    password = "a pass phrase of dana"
    passwords = %{password: password, password_confirmation: password}
    {:ok, {user, _tokens}} = Accounts.update_user_password(scope.user, passwords)

    attempt = :crypto.strong_rand_bytes(32)
    :ok = Accounts.deliver_login_code(user.email, attempt)
    code = emailed_code()

    {:ok, _} = Suspensions.suspend_account(admin, user.id)

    refused = {:error, :unauthorized}
    assert Accounts.log_in_from_terminal(user.email, password, "laptop") == refused
    assert Accounts.log_in_from_terminal(user.email, attempt, code, "laptop") == refused
    :ok = Accounts.deliver_login_code(user.email, :crypto.strong_rand_bytes(32))
    refute emailed_code()

    # The code emailed before does not work once the account is active again.
    {:ok, _} = Suspensions.activate_account(admin, user.id)
    assert Accounts.log_in_from_terminal(user.email, attempt, code, "laptop") == refused
    assert {:ok, _code, _user} = Accounts.log_in_from_terminal(user.email, password, "laptop")
  end

  defp emailed_code do
    receive do
      {:email, %{subject: "Your Qory Apiary log-in code"} = email} ->
        [code] = Regex.run(~r/^[0-9A-Z]{4}-[0-9A-Z]{4}$/m, email.text_body)
        code

      {:email, _another} ->
        emailed_code()
    after
      0 -> nil
    end
  end
end

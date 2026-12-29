defmodule Apiary.LoginKeysTest do
  # The member keys of a log-in from the terminal (`Apiary.AccessKeys.create_login_code/3`,
  # `arrived_by: :login`), and those that a code of the account page made before, which are
  # never verified, listed or counted. The calls of the log-in are
  # `ApiaryWeb.Contract.LoginControllerTest`'s. Not async: one test turns the feature
  # `secrets` off for the whole node.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, Accounts, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode}
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Audit.Entry
  alias Apiary.Nodes.Node

  @moduletag needs: :secrets

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: put_in(scope.user.authenticated_at, DateTime.utc_now())}
  end

  defp login_code(scope, computer \\ "laptop", logged_in? \\ fn _user -> true end),
    do: AccessKeys.create_login_code(scope.user.id, computer, logged_in?)

  defp enrol(code) do
    {request, _pair} = member_enrolment(code, "another-name")
    AccessKeys.enrol_member(request)
  end

  # As the account's own changes record it: in the instance organisation's trail.
  defp recorder(scope),
    do: %Scope{user: scope.user, organisation: Apiary.Access.instance_organisation()}

  defp works?(key), do: AccessKeys.fetch_member_key_for_verification(key.key_id) != :error
  defp ids(keys), do: Enum.map(keys, & &1.id)

  test "a log-in's code gives a marked key, named after the computer", %{scope: scope} do
    assert {:ok, "qecm_" <> _ = code} = login_code(scope, "dana-macbook")

    assert {:ok, %AccessKey{arrived_by: :login, label: "dana-macbook"} = key} = enrol(code)
    assert key.created_by_id == scope.user.id
    assert works?(key)

    # Once: another key pair with the same code gets nothing.
    assert {:error, _used} = enrol(code)

    # The trail has the key, with the computer, and nothing of the code.
    member = Repo.get!(Node, key.node_id)

    entries =
      Repo.all(from e in Entry, where: e.organisation_id == ^recorder(scope).organisation.id)

    entries = Enum.filter(entries, &(&1.details["node_id"] == member.public_id))
    assert [%Entry{action: "access_key.add", subject_id: subject_id} = entry] = entries
    assert subject_id == key.id
    assert entry.details["computer"] == "dana-macbook"

    {:ok, _key} = AccessKeys.revoke_member_key(scope, key)
    revoked = Repo.get_by!(Entry, action: "access_key.revoke", subject_id: key.id)
    assert revoked.details["computer"] == "dana-macbook"
  end

  test "a log-in's code works for 2 minutes, and is stored under a hash of its kind",
       %{scope: scope} do
    {:ok, code} = login_code(scope)
    refute Repo.get_by(EnrolmentCode, code_sha256: EnrolmentCode.hash(code))
    row = Repo.get_by!(EnrolmentCode, code_sha256: EnrolmentCode.login_hash(code))
    assert_in_delta DateTime.diff(row.expires_at, DateTime.utc_now()), 120, 5

    {request, _pair} = member_enrolment(code)
    late = DateTime.add(DateTime.utc_now(), 121)
    request = %{request | timestamp: DateTime.to_unix(late)}
    assert {:error, _expired} = AccessKeys.enrol_member(request, now: late)
  end

  test "a member's code that no log-in made gives no key", %{scope: scope} do
    {:ok, code} = login_code(scope)
    row = Repo.get_by!(EnrolmentCode, code_sha256: EnrolmentCode.login_hash(code))

    # As the account page stored a code: under the hash of the code alone.
    page = EnrolmentCode.generate(:member)

    %{row | id: Ecto.UUID.generate(), code_sha256: EnrolmentCode.hash(page)}
    |> Ecto.Changeset.change()
    |> EnrolmentCode.put_integrity()
    |> Repo.insert!()

    assert enrol(page) == {:error, :unauthorized}
    assert Repo.all(from k in AccessKey, where: k.created_by_id == ^scope.user.id) == []
    assert {:ok, %AccessKey{arrived_by: :login}} = enrol(code)
  end

  test "a key that no log-in made is never verified, listed or counted", %{scope: scope} do
    %{access_key: page} = old_member_key_fixture(scope)
    admin = instance_admin_scope()
    refute works?(page)
    assert AccessKeys.list_member_keys(scope) == []
    refute scope.user.id in AccessKeys.member_key_holders(admin)

    # Nor does it take the name of a computer.
    %{access_key: login} = login_key_fixture(scope)
    assert login.label == page.label
    assert login.node_id == page.node_id
    assert works?(login)
    assert ids(AccessKeys.list_member_keys(scope)) == [login.id]
    assert scope.user.id in AccessKeys.member_key_holders(admin)
    refute works?(page)
  end

  test "the limit counts the keys of a log-in alone", %{scope: scope} do
    old_member_key_fixture(scope)
    limit = AccessKeys.member_key_limit()
    assert %{access_key: %{label: "laptop"}} = login_key_fixture(scope)
    assert %{access_key: %{label: second}} = login_key_fixture(scope)
    refute second == "laptop"
    for _n <- 3..limit, do: login_key_fixture(scope)
    {:ok, code} = login_code(scope)
    assert enrol(code) == {:error, :key_limit}
  end

  test "is refused once the account changed since it was checked", %{scope: scope} do
    refused = fn _user -> false end
    assert login_code(scope, "laptop", refused) == {:error, :unauthorized}

    Repo.update_all(from(u in User, where: u.id == ^scope.user.id),
      set: [deleted_at: DateTime.utc_now()]
    )

    assert login_code(scope) == {:error, :unauthorized}
    assert login_code(%{user: %{id: Ecto.UUID.generate()}}) == {:error, :unauthorized}
    assert Repo.all(from c in EnrolmentCode, where: c.created_by_id == ^scope.user.id) == []
  end

  test "a change of the password ends the keys and the code of a log-in", %{scope: scope} do
    %{access_key: key} = login_key_fixture(scope)
    {:ok, code} = login_code(scope)

    password = "another pass phrase of dana"

    {:ok, _changed} =
      Accounts.update_user_password(scope.user, %{
        password: password,
        password_confirmation: password
      })

    refute works?(key)
    assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
    assert {:error, _cancelled} = enrol(code)
  end

  test "the revocation of every key of an account ends those that no log-in made too",
       %{scope: scope} do
    %{access_key: page} = old_member_key_fixture(scope)
    %{access_key: login} = login_key_fixture(scope)

    recorder = recorder(scope)
    {:ok, revoked} = Repo.transact(fn -> AccessKeys.revoke_member_keys(recorder, scope.user) end)
    assert Enum.sort(revoked) == Enum.sort([page.key_id, login.key_id])
  end

  test "the revocation of a log-in's keys ends their codes, and leaves the other keys",
       %{scope: scope} do
    %{access_key: page} = old_member_key_fixture(scope)
    %{access_key: login} = login_key_fixture(scope)
    {:ok, code} = login_code(scope)
    recorder = recorder(scope)

    assert {:ok, [login.key_id]} ==
             Repo.transact(fn -> AccessKeys.revoke_login_keys(recorder, scope.user) end)

    assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, page.id)
    assert {:error, _cancelled} = enrol(code)
  end
end

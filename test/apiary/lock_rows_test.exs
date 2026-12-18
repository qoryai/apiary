defmodule Apiary.LockRowsTest do
  @moduledoc """
  Where the core asks the edition to lock its own rows for a change
  (`c:Apiary.Edition.lock_rows/1`): once at each point a change has, before its first
  write, recorded by a stub that answers as the configured edition
  (`Apiary.EditionStubs.RecordsLockRows`). The core's own answer is `:ok`, and locks
  nothing.
  """
  use Apiary.DataCase, async: true

  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Accounts, Organisations}
  alias Apiary.Accounts.Scope
  alias Apiary.Organisations.Membership

  # The points asked since the last call, in order.
  defp points(acc \\ []) do
    receive do
      {:lock_rows_about, _about} -> points(acc)
      {:lock_rows, point} -> points([point | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp recording do
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.RecordsLockRows)
    points()
  end

  defp url(token), do: "http://localhost/invitations/#{token}"

  test "the core's answer is :ok, and it holds no lock" do
    %{scope: scope, organisation: organisation, user: user} = sign_up_fixture()

    Repo.transact(fn ->
      # The locks that hold rows, each once: advisory locks; the RowShareLock that
      # `FOR UPDATE` and `FOR SHARE` take on a table; and the transaction ids, as a row
      # locked in this transaction, a savepoint in the sandbox, gives it one of its own (a
      # locked row has no line in `pg_locks`). The read locks that any query takes, on the
      # catalog too, hold no row and are left out.
      held = fn ->
        Repo.query!("""
        SELECT DISTINCT locktype, mode, relation, transactionid::text, classid, objid, objsubid
        FROM pg_locks
        WHERE pid = pg_backend_pid()
          AND (locktype IN ('advisory', 'transactionid') OR mode = 'RowShareLock')
        ORDER BY 1, 2, 3, 4, 5, 6, 7
        """).rows
      end

      before = held.()

      for about <- [
            {:places, scope},
            {:people, scope, organisation},
            {:account, user.id, [organisation.id]}
          ] do
        assert Apiary.Edition.Core.lock_rows(about) == :ok
      end

      assert held.() == before
      {:ok, nil}
    end)
  end

  describe "a change of the organisation's people asks {:people} once, and no {:places}" do
    setup do
      %{scope: owner} = sign_up_fixture()
      %{membership: member, scope: member_scope} = member_fixture(owner, :member)
      %{owner: owner, member: member, member_scope: member_scope}
    end

    test "a change of level", %{owner: owner, member: member} do
      recording()

      assert {:ok, %Membership{level: :admin}} =
               Organisations.set_member_level(owner, member.id, :admin)

      assert points() == [:people]
    end

    test "a removal, and leaving", %{owner: owner, member: member} do
      %{membership: leaving, scope: leaving_scope} = member_fixture(owner, :member)
      recording()

      assert {:ok, _removed} = Organisations.remove_member(owner, member.id)
      assert points() == [:people]

      assert {:ok, _left} = Organisations.remove_member(leaving_scope, leaving.id)
      assert points() == [:people]
    end

    test "a suspension, and an activation", %{owner: owner, member: member} do
      recording()

      assert {:ok, %Membership{}} = Organisations.suspend_member(owner, member.id)
      assert points() == [:people]

      assert {:ok, %Membership{suspended_at: nil}} =
               Organisations.activate_member(owner, member.id)

      assert points() == [:people]
    end
  end

  describe "joining asks {:people} once, once the organisation is held" do
    test "an invitation's acceptance" do
      %{scope: owner} = sign_up_fixture()
      user = user_fixture()
      %{token: token} = invitation_fixture(owner, %{"email" => user.email})
      recording()

      assert {:ok, %Membership{}} = Organisations.accept_invitation(user, token)
      assert points() == [:people]
    end

    test "a sign-up with an invitation" do
      %{scope: owner} = sign_up_fixture()
      email = unique_user_email()
      %{token: token} = invitation_fixture(owner, %{"email" => email})
      recording()

      assert {:ok, _signed_up} =
               Organisations.sign_up_user(valid_user_attributes(%{email: email}), token)

      assert points() == [:people]
    end

    test "an invitation, which writes no membership, asks none" do
      %{scope: owner} = sign_up_fixture()
      recording()

      assert {:ok, _invitation} =
               Organisations.invite_member(owner, %{"email" => "invitee@example.com"}, &url/1)

      assert points() == []
    end
  end

  test "an account's deletion asks {:account} once, with every organisation it holds" do
    %{scope: owner} = sign_up_fixture()
    %{scope: elsewhere} = sign_up_fixture()
    %{user: user} = member_fixture(owner, :admin)
    join_fixture(elsewhere, user)
    recording()

    assert {:ok, _deleted} = Accounts.delete_user(%Scope{user: user})
    assert_received {:lock_rows_about, {:account, user_id, held}}
    assert user_id == user.id
    assert Enum.sort(held) == Enum.sort([owner.organisation.id, elsewhere.organisation.id])
    assert points() == [:account]
  end
end

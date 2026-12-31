defmodule Apiary.AccountsTest do
  use Apiary.DataCase

  alias Apiary.Accounts

  import Apiary.AccountsFixtures
  alias Apiary.Accounts.{User, UserToken}

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user_by_email(user.email)
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture() |> set_password()
      refute Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid" do
      %{id: id} = user = user_fixture() |> set_password()

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "get_user_by_email/1 and get_user_by_email_and_password/2 for text Postgres refuses" do
    test "find nobody for an address holding a NUL, without asking the database" do
      user = user_fixture() |> set_password()

      refute Accounts.get_user_by_email(user.email <> <<0>>)
      refute Accounts.get_user_by_email(<<0>> <> user.email)
      refute Accounts.get_user_by_email(<<0xFF>> <> user.email)
      refute Accounts.get_user_by_email_and_password(user.email <> <<0>>, valid_user_password())
    end

    test "find an account whose address, stored before the check, holds a format character" do
      user = user_fixture()
      email = "da" <> <<0x202E::utf8>> <> "na@example.com"
      {1, _} = Repo.update_all(from(u in User, where: u.id == ^user.id), set: [email: email])
      # A change that does not touch the address leaves it as it is.
      Accounts.get_user_by_email(email) |> set_password()

      assert %User{email: ^email} = Accounts.get_user_by_email(email)

      assert %User{email: ^email} =
               Accounts.get_user_by_email_and_password(email, valid_user_password())
    end
  end

  describe "get_user_by_email_and_password/2 for an unconfirmed account" do
    test "returns it: an account made without mail signs in with its password" do
      %{id: id} = user = unconfirmed_user_fixture() |> set_password()
      assert is_nil(user.confirmed_at)

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!("11111111-1111-1111-1111-111111111111")
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "register_user/1" do
    test "requires email to be set" do
      {:error, changeset} = Accounts.register_user(%{})

      assert %{email: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates email when given" do
      {:error, changeset} = Accounts.register_user(%{email: "not valid"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum values for email for security" do
      too_long = String.duplicate("db", 100)
      {:error, changeset} = Accounts.register_user(%{email: too_long})
      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "counts an address's length in code points, a letter's marks among them" do
      marks = for cp <- 0x300..0x36F, into: "", do: <<cp::utf8>>
      email = "d#{String.duplicate(marks, 20)}na@example.com"
      assert String.length(email) < 160

      {:error, changeset} = Accounts.register_user(%{email: email})
      assert errors_on(changeset).email == ["should be at most 160 character(s)"]
    end

    test "validates email uniqueness" do
      %{email: email} = user_fixture()
      {:error, changeset} = Accounts.register_user(%{email: email})
      assert "has already been taken" in errors_on(changeset).email

      # Now try with the uppercased email too, to check that email case is ignored.
      {:error, changeset} = Accounts.register_user(%{email: String.upcase(email)})
      assert "has already been taken" in errors_on(changeset).email
    end

    test "refuses an address holding a NUL or another control character" do
      for email <- ["a\0b@example.com", "ab@example.com\0", "a\x7Fb@example.com"] do
        {:error, changeset} = Accounts.register_user(%{email: email})
        assert "must not contain control characters" in errors_on(changeset).email
      end
    end

    test "refuses an address holding a Unicode control or format character, a bidirectional one among them" do
      # NEL; the right-to-left override, embedding and isolate, LRM and ALM; the zero-width
      # space and joiner; the soft hyphen; the byte order mark; the Mongolian vowel
      # separator; a language tag.
      for cp <-
            [0x85, 0x202E, 0x202B, 0x2066, 0x200E, 0x061C, 0x200B, 0x200D, 0xAD, 0xFEFF] ++
              [0x180E, 0xE0001],
          email <- ["da#{<<cp::utf8>>}na@example.com", "dana@example.com#{<<cp::utf8>>}"] do
        {:error, changeset} = Accounts.register_user(%{email: email})
        assert errors_on(changeset).email == ["must not contain control characters"], inspect(cp)
      end
    end

    test "refuses an address holding a Unicode space, as an ASCII one" do
      for cp <- [0xA0, 0x2028, 0x2029, 0x3000, 0x2003] do
        {:error, changeset} = Accounts.register_user(%{email: "da#{<<cp::utf8>>}na@example.com"})
        assert errors_on(changeset).email == ["must have the @ sign and no spaces"], inspect(cp)
      end
    end

    test "refuses bytes that are not UTF-8 text" do
      {:error, changeset} = Accounts.register_user(%{email: <<0xFF>> <> "dana@example.com"})
      assert errors_on(changeset).email == ["must be UTF-8 text"]
    end

    test "takes an address with letters beyond ASCII and an emoji" do
      email =
        "d#{<<0xE4::utf8>>}na-#{System.unique_integer([:positive])}@ex#{<<0xE4::utf8>>}mple.com"

      assert {:ok, %User{email: ^email}} = Accounts.register_user(%{email: email})

      email = "#{<<0x1F600::utf8>>}#{System.unique_integer([:positive])}@example.com"
      assert {:ok, %User{email: ^email}} = Accounts.register_user(%{email: email})
    end

    test "registers users without password" do
      email = unique_user_email()
      {:ok, user} = Accounts.register_user(valid_user_attributes(email: email))
      assert user.email == email
      assert is_nil(user.hashed_password)
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)
    end
  end

  describe "sudo_mode?/2" do
    test "validates the authenticated_at time" do
      now = DateTime.utc_now()

      assert Accounts.sudo_mode?(%User{authenticated_at: DateTime.utc_now()})
      assert Accounts.sudo_mode?(%User{authenticated_at: DateTime.add(now, -19, :minute)})
      refute Accounts.sudo_mode?(%User{authenticated_at: DateTime.add(now, -21, :minute)})

      # minute override
      refute Accounts.sudo_mode?(
               %User{authenticated_at: DateTime.add(now, -11, :minute)},
               -10
             )

      # not authenticated
      refute Accounts.sudo_mode?(%User{})
    end
  end

  describe "change_user_email/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_email(%User{})
      assert changeset.required == [:email]
    end

    test "says an empty address is missing, not that it did not change" do
      changeset = Accounts.change_user_email(%User{email: "dana@example.com"}, %{"email" => ""})

      assert errors_on(changeset) == %{email: ["can't be blank"]}
    end

    test "refuses a new address holding a format character or a Unicode space" do
      user = %User{email: "dana@example.com"}

      for {cp, message} <- [
            {0x202E, "must not contain control characters"},
            {0x200B, "must not contain control characters"},
            {0xA0, "must have the @ sign and no spaces"}
          ] do
        changeset =
          Accounts.change_user_email(user, %{"email" => "da#{<<cp::utf8>>}na@example.org"})

        assert errors_on(changeset) == %{email: [message]}, inspect(cp)
      end
    end
  end

  describe "deliver_user_update_email_instructions/3" do
    setup do
      %{user: user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(user, "current@example.com", url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "change:current@example.com"
    end
  end

  describe "update_user_email/2" do
    setup do
      user = unconfirmed_user_fixture()
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{user: user, token: token, email: email}
    end

    test "updates the email with a valid token", %{user: user, token: token, email: email} do
      assert {:ok, %{email: ^email}} = Accounts.update_user_email(user, token)
      changed_user = Repo.get!(User, user.id)
      assert changed_user.email != user.email
      assert changed_user.email == email
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email with invalid token", %{user: user} do
      assert Accounts.update_user_email(user, "oops") ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if user email changed", %{user: user, token: token} do
      assert Accounts.update_user_email(%{user | email: "current@example.com"}, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Accounts.update_user_email(user, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "change_user_password/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_password(%User{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Accounts.change_user_password(
          %User{},
          %{
            "password" => "new valid password"
          },
          hash_password: false
        )

      assert changeset.valid?
      assert get_change(changeset, :password) == "new valid password"
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "update_user_password/2" do
    setup do
      %{user: user_fixture()}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 12 character(s)"],
               password_confirmation: ["does not match password"]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.update_user_password(user, %{password: too_long})

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "updates the password", %{user: user} do
      {:ok, {user, expired_tokens}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      assert expired_tokens == []
      assert is_nil(user.password)
      assert Accounts.get_user_by_email_and_password(user.email, "new valid password")
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Accounts.generate_user_session_token(user)

      {:ok, {_, _}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "refuses a NUL in the password, where bcrypt would stop reading", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, %{password: "first part\0second part"})

      assert "must not contain a NUL byte" in errors_on(changeset).password
    end

    test "with the caller's session token, sets nothing once that session ended", %{user: user} do
      session = Accounts.generate_user_session_token(user)
      {loaded, _at} = Accounts.get_user_by_session_token(session)
      [_token] = Accounts.end_session(session)

      assert {:error, :stale} =
               Accounts.update_user_password(loaded, %{password: "new valid password"},
                 session_token: session
               )

      refute Accounts.get_user_by_email_and_password(user.email, "new valid password")
    end

    test "on an unconfirmed account, keeps the log-in links sent to its address: the owner's still removes the password" do
      user = unconfirmed_user_fixture()
      {link, _hashed} = generate_user_magic_link_token(user)

      # Whoever signed up with the address sets a password, signs in, and changes it again.
      {:ok, {user, _ended}} =
        Accounts.update_user_password(user, %{password: "a pass phrase set first"})

      session = Accounts.generate_user_session_token(user)

      assert {:ok, {_user, ended}} =
               Accounts.update_user_password(user, %{password: "a pass phrase set again"},
                 session_token: session
               )

      assert Enum.any?(ended, &(&1.token == session))
      refute Enum.any?(ended, &(&1.context == "login"))
      session = Accounts.generate_user_session_token(user)

      # The owner follows the link sent before either change.
      assert {:ok, {confirmed, ended}, :password_removed} =
               Accounts.login_user_by_magic_link(link)

      assert confirmed.confirmed_at
      assert is_nil(confirmed.hashed_password)
      assert Enum.any?(ended, &(&1.token == session))
      refute Accounts.get_user_by_session_token(session)
      refute Accounts.get_user_by_email_and_password(user.email, "a pass phrase set again")
    end

    test "on a confirmed account, ends its log-in links too", %{user: user} do
      {link, _hashed} = generate_user_magic_link_token(user)

      assert {:ok, {_user, ended}} =
               Accounts.update_user_password(user, %{password: "new valid password"})

      assert Enum.any?(ended, &(&1.context == "login"))
      assert {:error, :not_found} = Accounts.login_user_by_magic_link(link)
    end

    test "a session loaded before the first log-in link removed the password sets none after it" do
      user = unconfirmed_user_fixture() |> set_password()
      session = Accounts.generate_user_session_token(user)
      # What a request of whoever set the password loaded, before the owner's link.
      {stale, _at} = Accounts.get_user_by_session_token(session)

      {link, _hashed} = generate_user_magic_link_token(user)
      assert {:ok, {_user, _ended}, :password_removed} = Accounts.login_user_by_magic_link(link)

      attrs = %{password: "a later pass phrase", password_confirmation: "a later pass phrase"}

      assert {:error, :stale} =
               Accounts.update_user_password(stale, attrs, session_token: session)

      # Without the token too: the account is confirmed since it was loaded.
      assert {:error, :stale} = Accounts.update_user_password(stale, attrs)

      reloaded = Accounts.get_user!(user.id)
      assert reloaded.confirmed_at
      assert is_nil(reloaded.hashed_password)
      refute Accounts.get_user_by_email_and_password(user.email, "a later pass phrase")
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"
      assert user_token.authenticated_at != nil

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end

    test "duplicates the authenticated_at of given user in new token", %{user: user} do
      user = %{user | authenticated_at: DateTime.add(DateTime.utc_now(:second), -3600)}
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.authenticated_at == user.authenticated_at
      assert DateTime.compare(user_token.inserted_at, user.authenticated_at) == :gt
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert {session_user, token_inserted_at} = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
      assert session_user.authenticated_at != nil
      assert token_inserted_at != nil
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      dt = ~N[2020-01-01 00:00:00]
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: dt, authenticated_at: dt])
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "get_user_by_magic_link_token/1" do
    setup do
      user = user_fixture()
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      %{user: user, token: encoded_token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_magic_link_token(token)
      assert session_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_magic_link_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Accounts.get_user_by_magic_link_token(token)
    end
  end

  describe "login_user_by_magic_link/1" do
    test "confirms user and expires tokens" do
      user = unconfirmed_user_fixture()
      refute user.confirmed_at
      {encoded_token, hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {user, [%{token: ^hashed_token}]}} =
               Accounts.login_user_by_magic_link(encoded_token)

      assert user.confirmed_at
    end

    test "returns user and (deleted) token for confirmed user" do
      user = user_fixture()
      assert user.confirmed_at
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      assert {:ok, {^user, []}} = Accounts.login_user_by_magic_link(encoded_token)
      # one time use only
      assert {:error, :not_found} = Accounts.login_user_by_magic_link(encoded_token)
    end

    test "an unconfirmed account's password, set before its address was confirmed, goes at its first link log-in, and so do its sessions" do
      user = unconfirmed_user_fixture() |> set_password()
      assert is_nil(user.confirmed_at)
      session = Accounts.generate_user_session_token(user)
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {user, expired}, :password_removed} =
               Accounts.login_user_by_magic_link(encoded_token)

      assert user.confirmed_at
      assert is_nil(user.hashed_password)
      assert Enum.any?(expired, &(&1.token == session))
      refute Accounts.get_user_by_session_token(session)
      refute Accounts.get_user_by_email_and_password(user.email, valid_user_password())

      reloaded = Accounts.get_user!(user.id)
      assert reloaded.confirmed_at
      assert is_nil(reloaded.hashed_password)

      # The link worked once.
      assert {:error, :not_found} = Accounts.login_user_by_magic_link(encoded_token)
    end

    test "a confirmed account keeps its password at a link log-in" do
      user = user_fixture() |> set_password()
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {_user, []}} = Accounts.login_user_by_magic_link(encoded_token)
      assert Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "end_session/1" do
    setup do
      %{user: user_fixture()}
    end

    test "ends every token of the session, from the first or from a later one", %{user: user} do
      for ended <- [0, 1, 2] do
        first = Accounts.generate_user_session_token(user)
        second = Accounts.generate_user_session_token(user, first)
        tokens = [first, second, Accounts.generate_user_session_token(user, second)]

        id = Accounts.session_token_id(first)
        assert Enum.map(tokens, &Accounts.get_session(&1).session_id) == [id, id, id]

        # A second log-in, in another browser, is another session.
        elsewhere = Accounts.generate_user_session_token(user)

        deleted = tokens |> Enum.at(ended) |> Accounts.end_session()

        assert deleted |> Enum.map(& &1.token) |> Enum.sort() == Enum.sort(tokens)
        refute Enum.any?(tokens, &Accounts.get_user_by_session_token/1)
        assert Accounts.get_user_by_session_token(elsewhere)
      end
    end

    test "a token that signs the person in no more, or someone else, starts a session", ctx do
      ended = Accounts.generate_user_session_token(ctx.user)
      Accounts.end_session(ended)
      expired = Accounts.generate_user_session_token(ctx.user)
      offset_user_token(expired, -15, :day)
      someone_else_s = Accounts.generate_user_session_token(user_fixture())

      for previous <- [ended, expired, someone_else_s] do
        token = Accounts.generate_user_session_token(ctx.user, previous)
        assert Accounts.get_session(token).session_id == Accounts.session_token_id(token)
      end
    end

    test "leaves nothing to extend, nor does a token of someone else", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert {:ok, next} = Accounts.extend_session(user, token)
      assert Accounts.get_session(next).session_id == Accounts.get_session(token).session_id

      assert Accounts.extend_session(user_fixture(), token) == {:error, :ended}
      Accounts.end_session(token)
      assert Accounts.extend_session(user, next) == {:error, :ended}
    end

    test "ends nothing for a token that is none" do
      assert Accounts.end_session("no such token") == []
    end

    test "is end_session_by_id/1 by the session's id, once its first token is gone too", ctx do
      first = Accounts.generate_user_session_token(ctx.user)
      second = Accounts.generate_user_session_token(ctx.user, first)
      elsewhere = Accounts.generate_user_session_token(ctx.user)
      %{session_id: id} = Accounts.get_session(first)
      Repo.delete_all(from t in Accounts.UserToken, where: t.token == ^first)

      assert [%{token: ^second}] = Accounts.end_session_by_id(id)
      assert Accounts.end_session_by_id(id) == []
      assert Accounts.get_user_by_session_token(elsewhere)
    end
  end

  describe "deliver_login_instructions/2" do
    setup do
      %{user: unconfirmed_user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_login_instructions(user, url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "login"
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end
end

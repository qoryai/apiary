defmodule Apiary.Accounts do
  @moduledoc """
  The accounts: a person's account, its sign-in and its tokens.

  An account belongs to no organisation. It holds the person's personal data, the email
  address, the password and the preferences, and nothing else does: every other row names
  the person by the account's id. So an account is never deleted: `delete_user/2` makes
  it a tombstone, which keeps its id and erases the rest, and a page that names the person
  says "Former member". Signing in, a log-in link and a session never find a tombstone,
  and its address is free for a new sign-up at once, which makes a new account.
  """

  import Ecto.Query, warn: false
  alias Apiary.{Organisations, Repo}

  alias Apiary.Accounts.{Scope, User, UserToken, UserNotifier}

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    # Text Postgres refuses, a NUL or bytes that are not UTF-8, is no account's address.
    if String.valid?(email) and not String.contains?(email, <<0>>) do
      Repo.one(from u in User, where: u.email == ^email and is_nil(u.deleted_at))
    end
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  @doc """
  The accounts of `ids`, a deleted one's tombstone too, in one read and in no order: what
  a page that names people by account id looks up. An id no account has is left out, and
  so is nil.
  """
  @spec list_users_by_id([Ecto.UUID.t() | nil]) :: [%User{}]
  def list_users_by_id(ids) do
    case ids |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [] -> []
      ids -> Repo.all(from u in User, where: u.id in ^ids)
    end
  end

  ## User registration

  @doc """
  Registers a user.

  ## Examples

      iex> register_user(%{field: value})
      {:ok, %User{}}

      iex> register_user(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_user(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> Repo.insert()
  end

  ## Settings

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `Apiary.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  See `Apiary.Accounts.User.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  The account's row is held while the password is set, as a log-in link's confirmation
  holds it (`login_user_by_magic_link/1`), so the two take turns. `{:error, :stale}` when
  `user` is not the account as it is now: its confirmation differs, as after a first
  log-in link that removed a password set before it (case 3 there), or it is deleted; and,
  with `session_token:`, the caller's session token, when that session no longer exists.
  Nothing is set then.

  Every token of the account ends, its sessions included, but for an account whose address
  is not confirmed: its log-in links stay. Its member keys are revoked
  (`Apiary.AccessKeys.revoke_member_keys/2`), as its sessions end. Whoever set its
  password may not be the address's owner, and the owner's link is what removes that
  password (case 3 of `login_user_by_magic_link/1`); a change of password does not end it.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  @spec update_user_password(%User{}, map, keyword) ::
          {:ok, {%User{}, [%UserToken{}]}} | {:error, Ecto.Changeset.t() | :stale}
  def update_user_password(%User{} = user, attrs, opts \\ []) do
    # Hashed before the transaction, which holds the account's row meanwhile.
    case User.password_changeset(user, attrs) do
      %Ecto.Changeset{valid?: false} = changeset ->
        {:error, %{changeset | action: :update}}

      changeset ->
        Repo.transact(fn ->
          with {:ok, locked} <- lock_account(user.id),
               true <- locked.confirmed_at == user.confirmed_at,
               true <- session_alive?(user, Keyword.get(opts, :session_token)) do
            {:ok, _key_ids} = revoke_member_keys(locked, &%Scope{user: locked, organisation: &1})

            update_user_and_delete_all_tokens(%{changeset | data: locked},
              keep_login_links: is_nil(locked.confirmed_at)
            )
          else
            _stale -> {:error, :stale}
          end
        end)
    end
  end

  defp session_alive?(_user, nil), do: true

  defp session_alive?(%User{id: id}, token) when is_binary(token) do
    Repo.exists?(
      from t in UserToken,
        where: t.token == ^token and t.context == "session" and t.user_id == ^id
    )
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user's preferences: language, time zone
  and skin (`Apiary.Accounts.Preferences`).
  """
  @spec change_user_preferences(%User{}, map) :: Ecto.Changeset.t()
  def change_user_preferences(%User{} = user, attrs \\ %{}) do
    User.preferences_changeset(user, attrs)
  end

  @doc """
  Updates the user's preferences. They are the person's, in every organisation, so
  the user is the only argument beside them; the session tokens are kept.

  Returns `{:ok, user}`, or `{:error, changeset}` for a language the application has no
  catalogue for, a time zone the zone database does not know or a skin that does not
  exist.
  """
  @spec update_user_preferences(%User{}, map) :: {:ok, %User{}} | {:error, Ecto.Changeset.t()}
  def update_user_preferences(%User{} = user, attrs) do
    user
    |> User.preferences_changeset(attrs)
    |> Repo.update()
  end

  ## Deletion

  @doc """
  delete_user/2 deletes an account. It becomes a tombstone (`User.delete_changeset/1`):
  its id stays, with the time it was deleted, and its email address, password and
  preferences are erased. Its memberships are deleted, each an entry in its
  organisation's trail (`Apiary.Organisations.end_memberships/2`), and so are its session
  and email tokens, and its member keys are revoked
  (`Apiary.AccessKeys.revoke_member_keys/2`). What the person made in a workspace, an
  access key or a rule, stays with the workspace and names the tombstone. All of it in
  one transaction.

  Given the person's scope, the person deletes their account: the page asks for a
  recent sign-in first (`sudo_mode?/2`), and the entries are the person's. Given a user
  and an `origin:`, the instance deletes it, as a release command
  does (`Apiary.Release.delete_account/1`), and the entries are the instance's. Nobody is
  asked of `Apiary.Access`: an account is no organisation's.

  `{:ok, {tombstone, tokens}}`, with the tokens deleted, whose open sessions the caller
  disconnects. `{:error, :last_owner}` while the person is the only owner of an
  organisation in use (`Apiary.Organisations.sole_owned_organisations/2`), who has to
  make another member an owner or delete the organisation first; `{:error, :not_found}`
  for an account already deleted.
  """
  @spec delete_user(Scope.t() | %User{}, keyword) ::
          {:ok, {%User{}, [%UserToken{}]}} | {:error, :last_owner | :not_found | term}
  def delete_user(scope_or_user, opts \\ [])

  def delete_user(%Scope{user: %User{} = user, origin: origin}, _opts) do
    delete(user, fn organisation ->
      %Scope{user: user, organisation: organisation, origin: origin}
    end)
  end

  def delete_user(%User{} = user, opts) do
    origin = Keyword.get(opts, :origin)
    delete(user, &(&1 |> Scope.for_instance() |> Scope.put_origin(origin)))
  end

  # The work items that the person has in a program on their computer are no member's any
  # more (`Apiary.WorkItems.clear_member/1`).
  defp delete(%User{id: id}, actor) do
    Repo.transact(fn ->
      # The lock order (docs/access.md): every organisation the person is a member of, in
      # the order of the lock order, those they own `FOR SHARE` and the rest
      # `FOR KEY SHARE`, then the edition's rows for the deletion and the owners of the
      # organisations they own (`Organisations.sole_owned_organisations/2` with
      # `lock: true`), then the person's memberships, then the account,
      # `FOR NO KEY UPDATE`: an invitation's acceptance, which holds the account
      # `FOR SHARE`, waits for it, and one that came first is waited for; a row that only
      # names the account, which takes its key share, does not, so the person's own
      # changes in another tab do not deadlock with it.
      sole_owned = Organisations.sole_owned_organisations(%User{id: id}, lock: true)
      :ok = Organisations.lock_memberships(%User{id: id})

      with %User{} = user <-
             Repo.one(
               from u in User,
                 where: u.id == ^id and is_nil(u.deleted_at),
                 lock: "FOR NO KEY UPDATE"
             ) ||
               {:error, :not_found},
           [] <- sole_owned,
           {:ok, _key_ids} <- revoke_member_keys(user, actor),
           {:ok, memberships} <- Organisations.end_memberships(user, actor),
           tokens = Repo.all_by(UserToken, user_id: id),
           {_count, _} = Repo.delete_all(from t in UserToken, where: t.user_id == ^id),
           left = Apiary.WorkItems.clear_member(id),
           {:ok, tombstone} <- user |> User.delete_changeset() |> Repo.update() do
        {:ok, {tombstone, tokens, memberships, left}}
      else
        [_ | _] -> {:error, :last_owner}
        {:error, _reason} = error -> error
      end
    end)
    |> case do
      {:ok, {tombstone, tokens, memberships, left}} ->
        Organisations.broadcast_membership_changes(memberships)
        :ok = Apiary.Dispatches.MemberRun.told_left(left)
        {:ok, {tombstone, tokens}}

      {:error, _reason} = error ->
        error
    end
  end

  # The person's member keys, revoked with the account or its password, each an entry in
  # the trail of the instance's organisation, where a member key's entries are
  # (`Apiary.AccessKeys`). An instance without that organisation has made no member key.
  defp revoke_member_keys(user, actor) do
    case Apiary.Access.instance_organisation() do
      %Apiary.Organisations.Organisation{} = instance ->
        Apiary.AccessKeys.revoke_member_keys(actor.(instance), user)

      nil ->
        {:ok, []}
    end
  end

  ## Session

  @doc """
  Generates a session token.

  Given `previous`, a token that still signs the same person in, the new token goes on its
  session, and `end_session/1` of either ends both. Any other `previous` starts a session.
  """
  def generate_user_session_token(user, previous \\ nil)

  def generate_user_session_token(user, nil), do: insert_session_token(user, nil)

  def generate_user_session_token(user, previous) do
    {:ok, token} =
      Repo.transact(fn ->
        _account = lock_account(user.id)
        {:ok, insert_session_token(user, session_id(user, previous))}
      end)

    token
  end

  @doc """
  extend_session/2 is a new token on the session of `previous`, a token of `user`, or
  `{:error, :ended}` once the session has ended. The account is locked, as `end_session/1`
  locks it: no token is made on a session that ends at the same moment.
  """
  @spec extend_session(%User{}, binary) :: {:ok, binary} | {:error, :ended}
  def extend_session(%User{} = user, previous) do
    Repo.transact(fn ->
      _account = lock_account(user.id)

      case session_id(user, previous) do
        nil -> {:error, :ended}
        session_id -> {:ok, insert_session_token(user, session_id)}
      end
    end)
  end

  defp insert_session_token(user, session_id) do
    {token, user_token} = UserToken.build_session_token(user, session_id)
    Repo.insert!(user_token)
    token
  end

  defp session_id(%User{id: user_id}, token) do
    with %{user: %User{id: ^user_id}, session_id: session_id} <- get_session(token),
         do: session_id,
         else: (_other -> nil)
  end

  @doc """
  get_session/1 is the session of the token `token`: the person and `session_id`, the id
  that every token of the session shares (`Apiary.Accounts.UserToken.session_id/1`). Nil
  for a token that signs nobody in.
  """
  @spec get_session(binary) :: %{user: %User{}, session_id: Ecto.UUID.t()} | nil
  def get_session(token) when is_binary(token) do
    with {user, _inserted_at} <- get_user_by_session_token(token),
         %UserToken{} = user_token <- Repo.get_by(UserToken, token: token, context: "session"),
         do: %{user: user, session_id: UserToken.session_id(user_token)}
  end

  @doc """
  get_session_user/1 is the person of the session `session_id` (`get_session/1`), nil once
  the session has ended or the account is out of use.
  """
  @spec get_session_user(Ecto.UUID.t()) :: %User{} | nil
  def get_session_user(session_id) do
    Repo.one(
      from [account: user] in UserToken.live_session_tokens_query(session_id),
        select: user,
        limit: 1
    )
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  session_token_id/1 is the id of the session record of the session token `token`, or
  nil when no session has it.
  """
  @spec session_token_id(binary) :: Ecto.UUID.t() | nil
  def session_token_id(token) when is_binary(token) do
    Repo.one(
      from t in UserToken, where: t.token == ^token and t.context == "session", select: t.id
    )
  end

  @doc """
  get_user_by_session_token_id/1 is `get_user_by_session_token/1` by the id of the
  session record: `{user, token_inserted_at}` while the session lasts, else nil.
  """
  @spec get_user_by_session_token_id(term) :: {%User{}, DateTime.t()} | nil
  def get_user_by_session_token_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        {:ok, query} = UserToken.verify_session_token_id_query(id)
        Repo.one(query)

      :error ->
        nil
    end
  end

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  sign_in_refusal/1 is why the account may not sign in though its password or log-in
  link was right, as the edition says (`c:Apiary.Edition.account_refusal/1`), or nil; nil
  for no account.
  """
  @spec sign_in_refusal(%User{} | nil) :: atom | nil
  def sign_in_refusal(%User{} = user), do: Apiary.Edition.account_refusal(user)
  def sign_in_refusal(nil), do: nil

  @doc """
  Logs the user in by magic link: `{:error, reason}` for an account the edition refuses
  (`sign_in_refusal/1`), whose link is used up and which is not logged in.

  There are three cases to consider:

  1. The account's address is confirmed. It is logged in and the link is used up:
     `{:ok, {user, []}}`.

  2. The address is not confirmed and no password is set. The link confirms it, logs the
     account in and ends every token of the account, its sessions included:
     `{:ok, {user, tokens}}`, with the tokens deleted, whose sessions the caller
     disconnects.

  3. The address is not confirmed and a password is set: one chosen at a sign-up without
     mail, or in Account settings, before anyone showed the address was theirs. Whoever
     set it may not be the address's owner, who now follows a link sent to it. The link
     confirms the address, **removes the password** and ends every token of the account,
     its sessions included, and revokes its member keys
     (`Apiary.AccessKeys.revoke_member_keys/2`), so whoever set it keeps no way in:
     `{:ok, {user, tokens}, :password_removed}`, and the page says so. This is
     phx.gen.auth's guard for mixing log-in links and passwords ("Mixing magic link and
     password registration" in `mix help phx.gen.auth`).
  """
  @spec login_user_by_magic_link(String.t()) ::
          {:ok, {%User{}, [%UserToken{}]}}
          | {:ok, {%User{}, [%UserToken{}]}, :password_removed}
          | {:error, atom | Ecto.Changeset.t()}
  def login_user_by_magic_link(token) do
    {:ok, query} = UserToken.verify_magic_link_token_query(token)

    case Repo.one(query) do
      {user, token} ->
        case sign_in_refusal(user) do
          # An account the edition refuses signs in nowhere; the link is used up.
          reason when is_atom(reason) and not is_nil(reason) ->
            Repo.delete!(token)
            {:error, reason}

          nil ->
            log_in(user, token)
        end

      nil ->
        {:error, :not_found}
    end
  end

  # An unconfirmed account: confirmed, its password removed if it has one (case 3 above),
  # every token ended and every member key revoked (cases 2 and 3). The account is read
  # again under its lock, so a password set meanwhile goes too, and the answer says what
  # was done.
  defp log_in(%User{confirmed_at: nil, id: id}, token) do
    Repo.transact(fn -> confirm(lock_for_log_in(id), token) end)
    |> case do
      {:ok, {:password_removed, result}} -> {:ok, result, :password_removed}
      {:ok, {_kept, result}} -> {:ok, result}
      {:error, _reason} = error -> error
    end
  end

  defp log_in(user, token) do
    Repo.delete!(token)
    {:ok, {user, []}}
  end

  defp lock_for_log_in(id) do
    Repo.one(
      from u in User,
        where: u.id == ^id and is_nil(u.deleted_at),
        lock: "FOR NO KEY UPDATE"
    )
  end

  defp confirm(nil, _token), do: {:error, :not_found}

  # Confirmed by another link meanwhile: logged in as a confirmed account is, while this
  # link is still there to use up. The confirmation ended every token, this link's too
  # when it was the one that confirmed, so a second use of it finds it gone.
  defp confirm(%User{confirmed_at: %DateTime{}} = user, token) do
    case Repo.delete_all(from t in UserToken, where: t.id == ^token.id) do
      {1, _} -> {:ok, {:kept, {user, []}}}
      {0, _} -> {:error, :not_found}
    end
  end

  defp confirm(%User{hashed_password: hash} = user, _token) do
    changeset =
      user
      |> User.confirm_changeset()
      |> Ecto.Changeset.put_change(:hashed_password, nil)

    with {:ok, _key_ids} <- revoke_member_keys(user, &%Scope{user: user, organisation: &1}),
         {:ok, result} <- update_user_and_delete_all_tokens(changeset) do
      {:ok, {if(is_binary(hash), do: :password_removed, else: :kept), result}}
    end
  end

  ## The log-in from the terminal

  # With the feature `secrets` (`ApiaryWeb.Contract.LoginController`), which counts each call
  # against its limits first. A log-in's result is the code of a member key, made
  # by `Apiary.AccessKeys.create_login_code/3`; every refusal is `:unauthorized`.

  # The tries of one emailed code, right or wrong.
  @login_code_tries 5

  @doc """
  log_in_from_terminal/3 logs in the account of `email` with its password, for the key of
  `computer`: `{:ok, code, user}`, the code of the member key
  (`Apiary.AccessKeys.create_login_code/3`), or `{:error, :unauthorized}`. It checks the
  password as the log-in page does, with the same work for an address with no account and
  one with no password, and makes the code only while the account still has the password
  checked.
  """
  @spec log_in_from_terminal(String.t(), String.t(), String.t()) ::
          {:ok, String.t(), %User{}} | {:error, :unauthorized}
  def log_in_from_terminal(email, password, computer) do
    with %User{hashed_password: checked} = user <-
           get_user_by_email_and_password(email, password),
         {:ok, code} <-
           Apiary.AccessKeys.create_login_code(
             user.id,
             computer,
             &(&1.hashed_password == checked)
           ) do
      {:ok, code, user}
    else
      _refused -> {:error, :unauthorized}
    end
  end

  @doc """
  log_in_from_terminal/4 is the log-in with the emailed code `typed` of `attempt`
  (`deliver_login_code/2`). The try is counted before the lookup: past 5, the right code is
  refused too. The code is used up in the transaction that makes the key's code, under the
  account's lock, so a change of the password, a suspension or the deletion, which delete
  it, end the log-in. An address not confirmed is confirmed as by the emailed link
  (`login_user_by_magic_link/1`): the account's tokens, returned, have ended, and the caller
  disconnects their sessions.
  """
  @spec log_in_from_terminal(String.t(), <<_::256>>, String.t(), String.t()) ::
          {:ok, String.t(), %User{}, [%UserToken{}]} | {:error, :unauthorized}
  def log_in_from_terminal(email, attempt, typed, computer) do
    window = :timer.minutes(UserToken.login_code_validity_in_minutes())
    tries = {__MODULE__, :login_code, :crypto.hash(:sha256, attempt)}

    with {:ok, _started} <- Apiary.Runs.RateLimit.reserve(tries, @login_code_tries, window),
         {:ok, query} <- UserToken.verify_login_code_query(email, attempt, typed),
         {%User{} = found, token} <- Repo.one(query),
         {:ok, {code, user, ended}} <-
           Repo.transact(fn -> log_in_by_code(found, token, computer) end) do
      {:ok, code, user, ended}
    else
      _refused -> {:error, :unauthorized}
    end
  end

  defp log_in_by_code(%User{id: id, email: email}, token, computer) do
    with %User{email: ^email} = locked <- lock_for_log_in(id),
         {1, _} <- Repo.delete_all(from t in UserToken, where: t.id == ^token.id),
         {:ok, {user, ended}} <- confirm_by_code(locked, token),
         {:ok, code} <- Apiary.AccessKeys.create_login_code(id, computer, fn _user -> true end) do
      {:ok, {code, user, ended}}
    else
      _refused -> {:error, :unauthorized}
    end
  end

  defp confirm_by_code(%User{confirmed_at: nil} = user, token) do
    with {:ok, {_password, result}} <- confirm(user, token), do: {:ok, result}
  end

  defp confirm_by_code(user, _token), do: {:ok, {user, []}}

  @doc """
  deliver_login_code/2 emails the account of `email` a code for a log-in from the terminal,
  bound to `attempt`; nothing for an address with no account in use. Returns `:ok` in both
  cases: the terminal got its answer before.
  """
  @spec deliver_login_code(String.t(), <<_::256>>) :: :ok
  def deliver_login_code(email, attempt) do
    with %User{} = user <- get_user_by_email(email), nil <- sign_in_refusal(user) do
      {code, user_token} = UserToken.build_login_code(user, attempt)
      Repo.insert!(user_token)
      UserNotifier.deliver_login_code(user, code)
    end

    :ok
  end

  ## Password links

  @doc """
  build_password_link/3 makes a one-time link that sets the password of `user`'s account,
  for a person who forgot theirs while the instance sends no mail, or for a release
  command: `url_fun` turns the token into the link (`/users/password/:token`,
  `set_password_by_link/2`). `{:ok, url, expires_at}`.

  **Who makes one.** `by` is the scope of whoever asks:

  - an instance admin (`account.password_link`, asked of the account in the instance's
    organisation, `Apiary.Access.in_instance/1`), while no mail is set
    (`Apiary.Mail.configured?/0`): a link that works for 24 hours, context `"password"`,
    or until mail is set, which ends it (`Apiary.Mail.end_password_links/0`).
    `{:error, :not_found}` for anyone outside the instance's organisation and for an
    account deleted, `{:error, :forbidden}` for anyone else there but an instance admin,
    and `{:error, :mail_set}` once mail is set,
    when the person asks for a log-in link instead. Never for the asking admin's account,
    `{:error, :own_account}` (`Apiary.Access`'s one-person rule): they change their
    password in Account settings, behind a recent sign-in, which a link would get
    around. And only after a recent sign-in
    (`sudo_mode?/2`), as Account settings ask: a link takes the account over, so a session
    left open is not enough, `{:error, :sudo}`, and the person signs in again first;
  - the instance (`Apiary.Accounts.Scope.for_instance/2`), a release command run on the
    instance's machine, which controls it already, mail or not (`account.password_link`,
    in the instance's role): a link that works for an hour, context `"password:release"`.

  **The token** is 32 random bytes; only its SHA-256 hash is stored, in `users_tokens`,
  with the account's address (`Apiary.Accounts.UserToken`). It works once. The account
  has one password link at a time: a new one ends the one before. Nothing else changes
  until the link is used: the password the account has, if any, and its sessions stay.

  **The trail.** Each link is an `account.password_link` entry in the instance's
  organisation's trail (`c:Apiary.Edition.instance_organisation_id/0`), by the person or
  the instance, from the scope's origin: about the account's membership there when it has
  one, else about the organisation, naming the account by user id in `details`, never the
  link. `{:error, :no_instance_organisation}` before the instance's first sign-up.

  `{:error, :not_found}` for an account deleted, and the edition's refusal for one it
  refuses (`sign_in_refusal/1`), which gets no link.
  """
  @spec build_password_link(Scope.t(), %User{}, (String.t() -> String.t())) ::
          {:ok, String.t(), DateTime.t()}
          | {:error,
             :forbidden
             | :mail_set
             | :own_account
             | :sudo
             | :not_found
             | :no_instance_organisation
             | atom}
  def build_password_link(%Scope{} = by, %User{id: user_id} = account, url_fun)
      when is_function(url_fun, 1) do
    context = if by.instance and is_nil(by.user), do: "password:release", else: "password"

    Repo.transact(fn ->
      with :ok <- may_make_password_link(by, account),
           :ok <- signed_in_recently(by),
           {:ok, organisation} <- instance_organisation(),
           {:ok, user} <- lock_account(user_id),
           :ok <- not_refused(user) do
        Repo.delete_all(
          from t in UserToken,
            where: t.user_id == ^user.id and t.context in ^UserToken.password_link_contexts()
        )

        {encoded_token, user_token} = UserToken.build_password_link_token(user, context)
        user_token = Repo.insert!(user_token)

        expires_at =
          DateTime.add(
            user_token.inserted_at,
            UserToken.password_link_validity_in_minutes(context) * 60
          )

        with {:ok, _entry} <-
               Apiary.Audit.record(
                 Repo,
                 audit_scope(by, organisation),
                 :"account.password_link",
                 password_link_subject(organisation, user),
                 %{details: %{user_id: user.id, expires_at: expires_at}}
               ),
             do: {:ok, {url_fun.(encoded_token), expires_at}}
      end
    end)
    |> case do
      {:ok, {url, expires_at}} -> {:ok, url, expires_at}
      {:error, _reason} = error -> error
    end
  end

  # The instance, in a release command, may make one, mail or not; a person only as an
  # instance admin, and only while no mail is set. Both ask `account.password_link` of
  # the account, a person in the instance's organisation (`Apiary.Access.in_instance/1`).
  defp may_make_password_link(by, account) do
    with :ok <-
           Apiary.Access.authorize(
             Apiary.Access.in_instance(by),
             :"account.password_link",
             account
           ) do
      if by.user && Apiary.Mail.configured?(), do: {:error, :mail_set}, else: :ok
    end
  end

  # A person makes one only after a recent sign-in; the instance, in a release command,
  # signs in to nothing.
  defp signed_in_recently(%Scope{user: %User{} = user}),
    do: if(sudo_mode?(user), do: :ok, else: {:error, :sudo})

  defp signed_in_recently(_by), do: :ok

  defp instance_organisation do
    with id when is_binary(id) <- Apiary.Edition.instance_organisation_id(),
         %Apiary.Organisations.Organisation{} = organisation <-
           Repo.get(Apiary.Organisations.Organisation, id) do
      {:ok, organisation}
    else
      _none -> {:error, :no_instance_organisation}
    end
  end

  # The account, while it is not deleted, held for the transaction: its deletion waits, or
  # is seen.
  defp lock_account(user_id) do
    case Repo.one(
           from u in User,
             where: u.id == ^user_id and is_nil(u.deleted_at),
             lock: "FOR NO KEY UPDATE"
         ) do
      %User{} = user -> {:ok, user}
      nil -> {:error, :not_found}
    end
  end

  defp not_refused(user) do
    case sign_in_refusal(user) do
      nil -> :ok
      reason -> {:error, reason}
    end
  end

  defp audit_scope(%Scope{instance: true, user: nil} = by, organisation),
    do: organisation |> Scope.for_instance() |> Scope.put_origin(by.origin)

  defp audit_scope(by, organisation), do: Scope.in_organisation(by, organisation)

  defp password_link_subject(organisation, user) do
    Repo.get_by(Apiary.Organisations.Membership,
      organisation_id: organisation.id,
      user_id: user.id
    ) || organisation
  end

  @doc """
  get_user_by_password_link/1 is the account a password link sets the password of, while
  the link works (`build_password_link/3`); nil for a token that is none, used, ended by a
  newer one or expired, and for an account deleted or whose address changed since.
  """
  @spec get_user_by_password_link(String.t()) :: %User{} | nil
  def get_user_by_password_link(token) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_password_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  set_password_by_link/2 sets the password of the account a password link is for
  (`build_password_link/3`), from `attrs`' `password` and `password_confirmation`, checked
  as `User.password_changeset/3` checks them, and uses the link up. It ends every token of
  the account, its sessions included, as a change of password in Account settings ends
  its sessions; the caller disconnects them: `{:ok, {user, tokens}}`. Its member keys are
  revoked too, as a change of password revokes them.

  A password that is refused is `{:error, changeset}`, and the link still works. A link
  that does not work is `{:error, :invalid}`; of two uses at once, one sets the password
  and the other gets that. Nothing is done for an account the edition refuses
  (`sign_in_refusal/1`), asked before the password is hashed and again under the
  account's lock: `{:error, reason}`, and the link still works.
  """
  @spec set_password_by_link(String.t(), map) ::
          {:ok, {%User{}, [%UserToken{}]}} | {:error, :invalid | atom | Ecto.Changeset.t()}
  def set_password_by_link(token, attrs) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_password_link_token_query(token),
         {user, user_token} <- Repo.one(query),
         :ok <- not_refused(user) do
      # Hashed before the transaction, which holds the account's row meanwhile.
      user
      |> User.password_changeset(attrs)
      |> set_password(user_token)
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _invalid -> {:error, :invalid}
    end
  end

  defp set_password(%Ecto.Changeset{valid?: false} = changeset, _user_token),
    do: {:error, %{changeset | action: :update}}

  defp set_password(changeset, user_token) do
    Repo.transact(fn ->
      # The account first, as `build_password_link/3` holds it before it ends the
      # account's links, so the two take their locks in one order. A use at the same
      # moment waits on the account, then finds the link gone. The edition is asked again
      # under the lock, of the account as it is now; then the link is used up.
      with {:ok, user} <- lock_account(user_token.user_id),
           :ok <- not_refused(user),
           {1, _} <- Repo.delete_all(from t in UserToken, where: t.id == ^user_token.id),
           true <- user.email == user_token.sent_to do
        {:ok, _key_ids} = revoke_member_keys(user, &%Scope{user: user, organisation: &1})
        update_user_and_delete_all_tokens(%{changeset | data: user})
      else
        {:error, :not_found} -> {:error, :invalid}
        {:error, refusal} when is_atom(refusal) -> {:error, refusal}
        _gone -> {:error, :invalid}
      end
    end)
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Delivers the magic link login instructions to the given user.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc """
  end_session/1 ends the session of the token `token`: it deletes every token of it, those
  that `token` replaced and those that replaced `token`. Returns the tokens deleted, whose
  open pages the caller disconnects (`ApiaryWeb.UserAuth.disconnect_sessions/1`).
  """
  @spec end_session(binary) :: [%UserToken{}]
  def end_session(token) when is_binary(token),
    do: UserToken |> Repo.get_by(token: token, context: "session") |> end_session_of()

  @doc "end_session_by_id/1 is `end_session/1` of the session `session_id` (`get_session/1`)."
  @spec end_session_by_id(Ecto.UUID.t()) :: [%UserToken{}]
  def end_session_by_id(session_id) do
    session_id |> UserToken.session_tokens_query() |> limit(1) |> Repo.one() |> end_session_of()
  end

  defp end_session_of(nil), do: []

  defp end_session_of(%UserToken{} = user_token) do
    {:ok, tokens} =
      Repo.transact(fn ->
        _account = lock_account(user_token.user_id)

        {_count, tokens} =
          user_token
          |> UserToken.session_id()
          |> UserToken.session_tokens_query()
          |> select([t], t)
          |> Repo.delete_all()

        {:ok, tokens}
      end)

    tokens
  end

  ## Token helper

  # Every token of the account, or, with `keep_login_links: true`, every one but its log-in
  # links.
  defp update_user_and_delete_all_tokens(changeset, opts \\ []) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire =
          if Keyword.get(opts, :keep_login_links, false),
            do:
              Repo.all(from t in UserToken, where: t.user_id == ^user.id and t.context != "login"),
            else: Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end

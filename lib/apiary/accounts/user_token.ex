defmodule Apiary.Accounts.UserToken do
  use Ecto.Schema
  import Ecto.Query
  alias Apiary.AccessKeys.EnrolmentCode
  alias Apiary.Accounts.UserToken

  @hash_algorithm :sha256
  @rand_size 32

  # It is very important to keep the magic link token expiry short,
  # since someone with access to the email may take over the account.
  @magic_link_validity_in_minutes 15
  # The emailed code of a log-in from the terminal: 8 characters, 40 random bits.
  @login_code_validity_in_minutes 10
  @login_code_length 8
  @change_email_validity_in_days 7
  @session_validity_in_days 14

  # A password link (`Apiary.Accounts.build_password_link/3`) sets the account's password,
  # so whoever holds it may take the account over: it works once, and for a day when an
  # instance admin makes it, an hour when a release command prints it on a terminal.
  @password_link_validity_in_minutes %{"password" => 24 * 60, "password:release" => 60}
  @password_link_contexts Map.keys(@password_link_validity_in_minutes)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "users_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    field :authenticated_at, :utc_datetime
    # In a session's token, the id of the session's first token; nil in the first.
    field :session_id, :binary_id
    belongs_to :user, Apiary.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix's default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.

  `session_id` is the session the token goes on, when it replaces one of its tokens
  (`session_id/1`); nil starts a session.
  """
  def build_session_token(user, session_id \\ nil) do
    token = :crypto.strong_rand_bytes(@rand_size)
    dt = user.authenticated_at || DateTime.utc_now(:second)

    {token,
     %UserToken{
       token: token,
       context: "session",
       user_id: user.id,
       authenticated_at: dt,
       session_id: session_id
     }}
  end

  @doc """
  session_id/1 is the id of the session of a session's token: the id of the session's
  first token, which each token that replaced it contains.
  """
  def session_id(%UserToken{context: "session", id: id, session_id: session_id}),
    do: session_id || id

  @doc "session_tokens_query/1 is the query of every token of the session `session_id`."
  def session_tokens_query(session_id) do
    from t in UserToken,
      where: t.context == "session" and (t.id == ^session_id or t.session_id == ^session_id)
  end

  @doc """
  live_session_tokens_query/1 is `session_tokens_query/1` for the tokens that still sign the
  person in, by the rules of `verify_session_token_query/1`.
  """
  def live_session_tokens_query(session_id),
    do: live(session_tokens_query(session_id))

  @doc "live_session_ids_query/0 is the query of the id of every session that lasts."
  def live_session_ids_query do
    from t in live(from t in UserToken, where: t.context == "session"),
      select: coalesce(t.session_id, t.id)
  end

  defp live(session_tokens) do
    from(t in session_tokens,
      join: user in assoc(t, :user),
      as: :account,
      where: t.inserted_at > ago(@session_validity_in_days, "day"),
      where: is_nil(user.deleted_at)
    )
    |> Apiary.Edition.active_accounts(:account)
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any, along with the token's creation time.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days), and its account is in use: not deleted,
  and active as the edition says (`c:Apiary.Edition.active_accounts/2`).
  """
  def verify_session_token_query(token) do
    query =
      from(token in by_token_and_context_query(token, "session"),
        join: user in assoc(token, :user),
        as: :account,
        where: token.inserted_at > ago(@session_validity_in_days, "day"),
        where: is_nil(user.deleted_at),
        select: {%{user | authenticated_at: token.authenticated_at}, token.inserted_at}
      )
      |> Apiary.Edition.active_accounts(:account)

    {:ok, query}
  end

  @doc """
  verify_session_token_id_query/1 is `verify_session_token_query/1` for the session
  record whose id is `id`, not its token: the person and the session's creation time
  while the session lasts and the account is in use. A session that ended, by signing
  out or by a password change, has no record.
  """
  def verify_session_token_id_query(id) do
    query =
      from(token in __MODULE__,
        where: token.id == ^id and token.context == "session",
        join: user in assoc(token, :user),
        as: :account,
        where: token.inserted_at > ago(@session_validity_in_days, "day"),
        where: is_nil(user.deleted_at),
        select: {%{user | authenticated_at: token.authenticated_at}, token.inserted_at}
      )
      |> Apiary.Edition.active_accounts(:account)

    {:ok, query}
  end

  @doc """
  Builds a token and its hash to be delivered to the user's email.

  The non-hashed token is sent to the user email while the
  hashed part is stored in the database. The original token cannot be reconstructed,
  which means anyone with read-only access to the database cannot directly use
  the token in the application to gain access. Furthermore, if the user changes
  their email in the system, the tokens sent to the previous email are no longer
  valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(user, context) do
    build_hashed_token(user, context, user.email)
  end

  @doc """
  Builds a password link's token and its hash, as `build_email_token/2` builds a log-in
  link's: the encoded token goes into the link, and only its hash is stored, with the
  account's address, so a change of address ends the link. `context` is `"password"`, the
  link an instance admin makes, which works for a day, or until mail is set
  (`Apiary.Mail.end_password_links/0`), or `"password:release"`, the one a
  release command prints, which works for an hour (`password_link_validity_in_minutes/1`).
  """
  def build_password_link_token(user, context) when context in @password_link_contexts do
    build_hashed_token(user, context, user.email)
  end

  @doc "The contexts of a password link's token: one for each way to make one."
  def password_link_contexts, do: @password_link_contexts

  @doc "How long a password link of `context` works, in minutes."
  def password_link_validity_in_minutes(context),
    do: Map.fetch!(@password_link_validity_in_minutes, context)

  @doc """
  Checks a password link's token and returns its lookup query, `{:ok, query}`, or
  `:error` for a token that is not one.

  The query returns `{user, token}` when the token matches the hash of a password link,
  of either context, younger than that context's validity, sent to the address the account
  has now, of an account that is not deleted.
  """
  def verify_password_link_token_query(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)
        day = @password_link_validity_in_minutes["password"]
        hour = @password_link_validity_in_minutes["password:release"]

        query =
          from token in UserToken,
            join: user in assoc(token, :user),
            where: token.token == ^hashed_token,
            where:
              (token.context == "password" and token.inserted_at > ago(^day, "minute")) or
                (token.context == "password:release" and
                   token.inserted_at > ago(^hour, "minute")),
            where: token.sent_to == user.email and is_nil(user.deleted_at),
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  defp build_hashed_token(user, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       user_id: user.id
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  If found, the query returns a tuple of the form `{user, token}`.

  The given token is valid if it matches its hashed counterpart in the
  database. This function also checks whether the token has expired. The context
  of a magic link token is always "login".
  """
  def verify_magic_link_token_query(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, "login"),
            join: user in assoc(token, :user),
            where: token.inserted_at > ago(^@magic_link_validity_in_minutes, "minute"),
            where: token.sent_to == user.email and is_nil(user.deleted_at),
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  build_login_code/2 is the emailed code of a log-in from the terminal, for the 32 random
  bytes `attempt` of the terminal that asked for it: the code as the email shows it,
  `K7QM-2XVD`, and its row. The row stores the hash of the attempt and the code
  together, so whoever reads the table can try no codes against it.
  """
  def build_login_code(user, <<_::binary-size(32)>> = attempt) do
    <<first::binary-size(4), second::binary>> =
      code = EnrolmentCode.random_characters(@login_code_length)

    {first <> "-" <> second,
     %UserToken{
       token: login_code_hash(attempt, code),
       context: "login-code",
       sent_to: user.email,
       user_id: user.id
     }}
  end

  @doc """
  verify_login_code_query/3 is the query of `{user, token}` for the code as a person typed
  it, of the attempt and of the address `email` it was sent to, or `:error` for a text that
  is no code.
  """
  def verify_login_code_query(email, <<_::binary-size(32)>> = attempt, typed) do
    with true <- String.valid?(email) and not String.contains?(email, <<0>>),
         {:ok, code} <- EnrolmentCode.read_characters(typed, @login_code_length) do
      query =
        from token in by_token_and_context_query(login_code_hash(attempt, code), "login-code"),
          join: user in assoc(token, :user),
          where: token.inserted_at > ago(@login_code_validity_in_minutes, "minute"),
          where: token.sent_to == user.email and is_nil(user.deleted_at),
          where: user.email == ^email,
          select: {user, token}

      {:ok, query}
    else
      _no_code -> :error
    end
  end

  @doc "How long the emailed code of a log-in from the terminal works, in minutes."
  def login_code_validity_in_minutes, do: @login_code_validity_in_minutes

  defp login_code_hash(attempt, code), do: :crypto.hash(@hash_algorithm, attempt <> code)

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user_token found by the token, if any.

  This is used to validate requests to change the user
  email.
  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def verify_change_email_token_query(token, "change:" <> _ = context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            where: token.inserted_at > ago(@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  defp by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end
end

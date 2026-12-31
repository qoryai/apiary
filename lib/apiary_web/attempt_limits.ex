defmodule ApiaryWeb.AttemptLimits do
  @moduledoc """
  The limits on signing in, on the emails a client asks for and on the pages a link opens,
  each a token bucket of `Apiary.Runs.RateLimit`: a number at once (`burst`), then one more
  every so often (`rate`, in tokens a second).

    * **Log-in with a password** (`password_log_in/2`): 5 per address from one client
      network, then 1 a minute, and 50 per address from all of them, then 10 a minute;
      and 20 per client address, then 1 every 3 seconds.
    * **A log-in link asked for** (`link_request/2`): 3 per address from one client
      network, then 1 every 5 minutes, and 30 per address from all of them, then 10 every
      5 minutes; and it counts as one of the client's emails, the next bucket.
    * **An email to an address the client names** (`email_request/1`): a log-in link or a
      code for the terminal, a sign-up (`sign_up/3`), but one with the address its
      invitation was sent to, and a change of address, 20 per client address, then 1 every
      3 seconds, together.
    * **A page a link opens** (`link_page/1`), an invitation's, a password link's or the
      set-up page (`ApiaryWeb.SetupLive`): 20 per client address, then 1 every 3 seconds,
      the pages together. Each load of the page counts, and so does its live connection.

    * **Signing in to a connected application** (`ApiaryWeb.OauthController`): the page a
      person comes to (`application_page/1`), 20 per client address, then 1 a second; and
      an application's requests whose proof failed, for a token or a log-out
      (`application_token_wait/1`), 100 per client address, then 10 a second. A request
      with a valid proof never counts: a whole application is one client address, and a
      stranger's false codes, which it sends on, would stop the refreshes of everyone it
      has signed in.

  The log-in from the terminal (`ApiaryWeb.Contract.LoginController`) spends the same
  buckets: `password_log_in_wait/2` and `link_request_wait/2`.

  An address is keyed by the SHA-256 hash of a form at least as coarse as the accounts
  table's comparison (lowercased, NFKD, without combining marks), never by the address
  itself. Every attempt counts, before anything is looked up: an address with an account
  and one without spend their buckets alike, and past them get the same answer,
  `message/0`, as soon. A log-in with a password and a log-in link asked for spend their
  client's bucket first, and the address's only when the client's allowed it: a client
  past its limit spends no one else's. The client address is `ApiaryWeb.Origin`'s, which
  reads `X-Forwarded-For` only from the proxies `TRUSTED_PROXIES` names; an IPv6 one
  counts with the rest of its /64, which one machine is commonly given whole.

  An address's buckets are counted per client network, an IPv4 /24 or an IPv6 /48, the
  allocation a site is commonly given, so a stranger trying an address from their network
  does not lock out its owner on another; with no client address known, per address
  alone. The bucket of the address from all networks, ten times as large, is spent only
  when the network's allowed it: one network never empties it, while guesses spread over
  many networks stay bounded.

  The numbers can be changed under `config :apiary, #{inspect(__MODULE__)}`, one keyword
  list of `rate` and `burst` per bucket: `:password_address` and `:password_address_total`,
  `:password_client`, `:link_address` and `:link_address_total`, `:email_client`,
  `:link_page_client`, `:application_page_client` and `:application_token_client`.
  A bucket lives on its node, so on several nodes each one allows as many.
  """
  use Gettext, backend: ApiaryWeb.Gettext
  use ApiaryWeb, :verified_routes

  alias Apiary.Runs.RateLimit

  @defaults [
    password_address: [rate: 1 / 60, burst: 5],
    password_address_total: [rate: 10 / 60, burst: 50],
    password_client: [rate: 1 / 3, burst: 20],
    link_address: [rate: 1 / 300, burst: 3],
    link_address_total: [rate: 10 / 300, burst: 30],
    email_client: [rate: 1 / 3, burst: 20],
    link_page_client: [rate: 1 / 3, burst: 20],
    application_page_client: [rate: 1, burst: 20],
    application_token_client: [rate: 10, burst: 100]
  ]

  @doc """
  A log-in with a password for `email`, from `client` (`ApiaryWeb.Origin`'s
  `remote_ip`): `:ok`, or `:limited` once a bucket is empty. The client's bucket is spent
  first, then the address's from the client's network, then the address's from all
  networks, each only when the one before allowed it. A log-in without an address as
  text, `email` nil, spends the client's bucket alone.
  """
  @spec password_log_in(String.t() | nil, String.t() | nil) :: :ok | :limited
  def password_log_in(email, client), do: limited(password_log_in_wait(email, client))

  @doc """
  password_log_in_wait/2 is `password_log_in/2` with the seconds until the bucket has its
  next token, for a caller that is told when to try again.
  """
  @spec password_log_in_wait(String.t() | nil, String.t() | nil) :: :ok | {:error, pos_integer}
  def password_log_in_wait(email, client) do
    with :ok <- spend(:password_client, client_key(client)) do
      if is_binary(email),
        do: spend_address(:password_address, :password_address_total, email, client),
        else: :ok
    end
  end

  @doc """
  A log-in link asked for `email`, from `client` (`ApiaryWeb.Origin`'s `remote_ip`):
  `:ok`, or `:limited`. The client's bucket is spent first, then the address's from the
  client's network, then the address's from all networks, each only when the one before
  allowed it.
  """
  @spec link_request(String.t(), String.t() | nil) :: :ok | :limited
  def link_request(email, client), do: limited(link_request_wait(email, client))

  @doc "link_request_wait/2 is `link_request/2` with the seconds, as `password_log_in_wait/2`."
  @spec link_request_wait(String.t(), String.t() | nil) :: :ok | {:error, pos_integer}
  def link_request_wait(email, client) do
    with :ok <- spend(:email_client, client_key(client)),
         do: spend_address(:link_address, :link_address_total, email, client)
  end

  @doc """
  email_request/1 is a sign-up (`sign_up/3`) or a change of address from `client`
  (`ApiaryWeb.Origin`'s `remote_ip`): `:ok`, or `:limited`. It spends the client's bucket
  that a log-in link spends too, and no address's.
  """
  @spec email_request(String.t() | nil) :: :ok | :limited
  def email_request(client), do: limited(spend(:email_client, client_key(client)))

  @doc """
  sign_up/3 is a sign-up of `email` from `client`, on a page opened with the invitation of
  the address `invited`, nil without one: `email_request/1`, except for `invited` itself,
  which is `:ok` and spends nothing, whether the invitation is used by now or not. The two
  are one address where the accounts table takes them for one; one that differs in the case
  of a letter beyond a to z counts.
  """
  @spec sign_up(String.t(), String.t() | nil, String.t() | nil) :: :ok | :limited
  def sign_up(email, invited, client) do
    if is_binary(invited) and String.downcase(email, :ascii) == String.downcase(invited, :ascii),
      do: :ok,
      else: email_request(client)
  end

  @doc """
  A page a link opens, loaded from `client` (`ApiaryWeb.Origin`'s `remote_ip`): `:ok`,
  or `:limited`.
  """
  @spec link_page(String.t() | nil) :: :ok | :limited
  def link_page(client), do: limited(spend(:link_page_client, client_key(client)))

  @doc """
  application_page/1 is the page that signs a person in to a connected application, loaded
  from `client` (`ApiaryWeb.Origin`'s `remote_ip`): `:ok`, or `:limited`.
  """
  @spec application_page(String.t() | nil) :: :ok | :limited
  def application_page(client),
    do: limited(spend(:application_page_client, client_key(client)))

  @doc """
  application_token_wait/1 is a request for a token or a log-out from `client` whose proof
  failed: `:ok`, or the seconds until the bucket has its next token.
  """
  @spec application_token_wait(String.t() | nil) :: :ok | {:error, pos_integer}
  def application_token_wait(client),
    do: spend(:application_token_client, client_key(client))

  @doc """
  A LiveView's mount of a page a link opens, counted from where its socket comes from:
  `{:ok, socket}`, or `{:limited, socket}` redirected with `message/0`, to the log-in
  page when signed out and to `/` when signed in. Nothing of the link is looked up then.
  """
  @spec link_page_mount(Phoenix.LiveView.Socket.t()) ::
          {:ok | :limited, Phoenix.LiveView.Socket.t()}
  def link_page_mount(socket) do
    origin = ApiaryWeb.Origin.from_socket(socket) || %{}

    case link_page(origin[:remote_ip]) do
      :ok ->
        {:ok, socket}

      :limited ->
        to =
          if match?(%{user: %{}}, socket.assigns[:current_scope]),
            do: ~p"/",
            else: ~p"/users/log-in"

        {:limited,
         socket
         |> Phoenix.LiveView.put_flash(:error, message())
         |> Phoenix.LiveView.redirect(to: to)}
    end
  end

  @doc "The one answer past any of the limits, whatever the address."
  @spec message() :: String.t()
  def message, do: gettext("Too many attempts. Try again in a few minutes.")

  defp spend_address(bucket, total, email, client) do
    address = address_key(email)

    with :ok <- spend(bucket, network_address_key(address, client)),
         do: spend(total, address)
  end

  # An address from a client network; from no known client, the address alone.
  @doc false
  def network_address_key(address, nil), do: address
  def network_address_key(address, client), do: {address, network_key(client)}

  defp spend(bucket, key), do: RateLimit.check({__MODULE__, bucket, key}, limit(bucket))

  defp limited(:ok), do: :ok
  defp limited({:error, _seconds}), do: :limited

  defp limit(bucket) do
    configured = Application.get_env(:apiary, __MODULE__, [])

    @defaults
    |> Keyword.fetch!(bucket)
    |> Keyword.merge(Keyword.take(Keyword.get(configured, bucket, []), [:rate, :burst]))
  end

  # A client's bucket: its address as `ApiaryWeb.Origin` wrote it, an IPv4 one as it is,
  # an IPv6 one as its /64, `2001:db8:0:1::/64`, since one machine is commonly given a
  # whole /64 and may write any address in it.
  @doc false
  def client_key(client) when is_binary(client) do
    case :inet.parse_strict_address(String.to_charlist(client)) do
      {:ok, {a, b, c, d, _, _, _, _}} ->
        List.to_string(:inet.ntoa({a, b, c, d, 0, 0, 0, 0})) <> "/64"

      _ipv4_or_other ->
        client
    end
  end

  def client_key(client), do: client

  # A client's network, for an address's buckets: an IPv4 address's /24,
  # `203.0.113.0/24`, an IPv6 one's /48, `2001:db8:a::/48`, the allocation a site is
  # commonly given whole, whose thousands of /64s would otherwise each be a network.
  @doc false
  def network_key(client) when is_binary(client) do
    case :inet.parse_strict_address(String.to_charlist(client)) do
      {:ok, {a, b, c, _d}} ->
        List.to_string(:inet.ntoa({a, b, c, 0})) <> "/24"

      {:ok, {a, b, c, _, _, _, _, _}} ->
        List.to_string(:inet.ntoa({a, b, c, 0, 0, 0, 0, 0})) <> "/48"

      _other ->
        client
    end
  end

  # At least as coarse as citext's comparison, so an address the accounts table takes
  # for the same one is the same bucket, whatever the database's locale lowercases
  # `İ` to: lowercased, decomposed by compatibility (NFKD), stripped of its combining
  # marks, lowercased again. Coarser only merges buckets, which limits more, never less.
  @doc false
  def address_key(email) when is_binary(email) do
    folded =
      if String.valid?(email) do
        email
        |> String.downcase()
        |> :unicode.characters_to_nfkd_binary()
        |> String.replace(~r/\p{Mn}/u, "")
        |> String.downcase()
      else
        email
      end

    :crypto.hash(:sha256, folded)
  end

  def address_key(_email), do: :crypto.hash(:sha256, "")
end

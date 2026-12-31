defmodule ApiaryWeb.AttemptLimitsTest do
  # The limits come from the application environment, which every test shares: here the
  # numbers the module gives, not the test configuration's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Accounts.UserToken
  alias Apiary.Repo
  alias ApiaryWeb.AttemptLimits

  @message "Too many attempts. Try again in a few minutes."
  @table Apiary.Runs.RateLimit

  setup do
    config = Application.get_env(:apiary, AttemptLimits)
    Application.delete_env(:apiary, AttemptLimits)
    on_exit(fn -> Application.put_env(:apiary, AttemptLimits, config) end)
  end

  # An address's bucket from a client's network.
  defp address_key(bucket, email, client),
    do:
      {AttemptLimits, bucket,
       AttemptLimits.network_address_key(AttemptLimits.address_key(email), client)}

  # Where the link tests ask from; the log-in page in a test is open from 127.0.0.1.
  @client "198.51.100.50"

  # The flash shows the message's first sentence as its title and the second under it.
  defp shows_message?(html),
    do: html =~ "Too many attempts." and html =~ "Try again in a few minutes."

  # Moves the bucket's last spending `ms` into the past, as if that much time went by.
  defp rewind(key, ms) do
    [{^key, _tokens, at, drop_after}] = :ets.lookup(@table, key)
    true = :ets.update_element(@table, key, [{3, at - ms}, {4, drop_after - ms}])
  end

  describe "the buckets" do
    test "a password log-in: 5 per address, in whatever case, then 1 a minute; another address is not counted" do
      email = unique_user_email()

      for n <- 1..5,
          do: assert(AttemptLimits.password_log_in(email, "198.51.100.#{n}") == :ok)

      assert AttemptLimits.password_log_in(String.upcase(email), "198.51.100.6") == :limited
      assert AttemptLimits.password_log_in(unique_user_email(), "198.51.100.6") == :ok

      key = address_key(:password_address, email, "198.51.100.7")
      rewind(key, 59_000)
      assert AttemptLimits.password_log_in(email, "198.51.100.7") == :limited
      rewind(key, 1_000)
      assert AttemptLimits.password_log_in(email, "198.51.100.7") == :ok
      assert AttemptLimits.password_log_in(email, "198.51.100.7") == :limited
    end

    test "a password log-in: 20 per client address, whatever the addresses tried, then 1 every 3 seconds" do
      client = "198.51.100.20"

      for _ <- 1..20,
          do: assert(AttemptLimits.password_log_in(unique_user_email(), client) == :ok)

      assert AttemptLimits.password_log_in(unique_user_email(), client) == :limited
      assert AttemptLimits.password_log_in(unique_user_email(), "198.51.100.21") == :ok

      key = {AttemptLimits, :password_client, client}
      rewind(key, 2_900)
      assert AttemptLimits.password_log_in(unique_user_email(), client) == :limited
      rewind(key, 100)
      assert AttemptLimits.password_log_in(unique_user_email(), client) == :ok
      assert AttemptLimits.password_log_in(unique_user_email(), client) == :limited
    end

    test "a client past its own 20 spends no address's bucket: the address is still allowed from another client" do
      client = "203.0.113.60"
      victim = unique_user_email()

      for _ <- 1..20,
          do: assert(AttemptLimits.password_log_in(unique_user_email(), client) == :ok)

      for _ <- 1..5, do: assert(AttemptLimits.password_log_in(victim, client) == :limited)

      assert AttemptLimits.password_log_in(victim, "203.0.113.61") == :ok
    end

    test "an IPv6 client counts with the rest of its /64; another /64 is another bucket" do
      for _ <- 1..10,
          do: assert(AttemptLimits.password_log_in(unique_user_email(), "2001:db8::1") == :ok)

      for _ <- 1..10,
          do:
            assert(AttemptLimits.password_log_in(unique_user_email(), "2001:db8::ffff:2") == :ok)

      assert AttemptLimits.password_log_in(unique_user_email(), "2001:db8:0:0:1:2:3:4") ==
               :limited

      assert AttemptLimits.password_log_in(unique_user_email(), "2001:db8:0:1::1") == :ok

      for _ <- 1..20, do: assert(AttemptLimits.link_page("2001:db8:0:2::1") == :ok)
      assert AttemptLimits.link_page("2001:db8:0:2:ffff::1") == :limited
      assert AttemptLimits.link_page("2001:db8:0:3::1") == :ok

      # IPv4 is as before: an address is its own bucket.
      assert AttemptLimits.client_key("203.0.113.62") == "203.0.113.62"
      assert AttemptLimits.client_key("2001:db8:0:2:ffff::1") == "2001:db8:0:2::/64"
    end

    test "an address in another case or with a dotted capital I is the same bucket, as citext may take it for the same account" do
      n = System.unique_integer([:positive])
      email = "alice#{n}@example.com"

      for variant <- ["alİce#{n}@example.com", "ALİCE#{n}@EXAMPLE.COM"] do
        assert AttemptLimits.address_key(variant) == AttemptLimits.address_key(email), variant
      end

      for _ <- 1..5, do: assert(AttemptLimits.password_log_in(email, "198.51.100.25") == :ok)
      assert AttemptLimits.password_log_in("alİce#{n}@example.com", "198.51.100.26") == :limited

      for _ <- 1..3,
          do: assert(AttemptLimits.link_request("alİce#{n}@example.com", @client) == :ok)

      assert AttemptLimits.link_request(email, @client) == :limited

      refute AttemptLimits.address_key("bob#{n}@example.com") == AttemptLimits.address_key(email)
    end

    test "a log-in link: 3 per address, then 1 every 5 minutes" do
      email = unique_user_email()

      for _ <- 1..3, do: assert(AttemptLimits.link_request(email, @client) == :ok)
      assert AttemptLimits.link_request(String.upcase(email), @client) == :limited
      assert AttemptLimits.link_request(unique_user_email(), @client) == :ok

      key = address_key(:link_address, email, @client)
      rewind(key, 299_000)
      assert AttemptLimits.link_request(email, @client) == :limited
      rewind(key, 1_000)
      assert AttemptLimits.link_request(email, @client) == :ok
      assert AttemptLimits.link_request(email, @client) == :limited
    end

    test "a log-in link: the bucket is not dropped, full, while it refills" do
      email = unique_user_email()
      client = "198.51.100.51"
      for _ <- 1..3, do: assert(AttemptLimits.link_request(email, client) == :ok)

      # Ten minutes and a second idle, then the table's sweep: two of the three are back.
      rewind(address_key(:link_address, email, client), 601_000)
      send(@table, :sweep)
      :sys.get_state(@table)

      assert AttemptLimits.link_request(email, client) == :ok
      assert AttemptLimits.link_request(email, client) == :ok
      assert AttemptLimits.link_request(email, client) == :limited
    end

    test "log-in links: 20 per client address, then 1 every 3 seconds; another client is not counted" do
      client = "198.51.100.52"

      for _ <- 1..20,
          do: assert(AttemptLimits.link_request(unique_user_email(), client) == :ok)

      assert AttemptLimits.link_request(unique_user_email(), client) == :limited
      assert AttemptLimits.link_request(unique_user_email(), "198.51.100.53") == :ok

      key = {AttemptLimits, :email_client, client}
      rewind(key, 2_900)
      assert AttemptLimits.link_request(unique_user_email(), client) == :limited
      rewind(key, 100)
      assert AttemptLimits.link_request(unique_user_email(), client) == :ok
      assert AttemptLimits.link_request(unique_user_email(), client) == :limited
    end

    test "log-in links: the addresses of one IPv6 /64 are one client" do
      for n <- 1..20,
          do: assert(AttemptLimits.link_request(unique_user_email(), "2001:db8:0:4::#{n}") == :ok)

      assert AttemptLimits.link_request(unique_user_email(), "2001:db8:0:4:ffff::1") == :limited
      assert AttemptLimits.link_request(unique_user_email(), "2001:db8:0:5::1") == :ok
    end

    test "a sign-up or a change of address and a log-in link are counted together, per client" do
      client = "198.51.100.58"
      for _ <- 1..10, do: assert(AttemptLimits.email_request(client) == :ok)

      for _ <- 1..10,
          do: assert(AttemptLimits.link_request(unique_user_email(), client) == :ok)

      assert AttemptLimits.email_request(client) == :limited
      assert AttemptLimits.link_request(unique_user_email(), client) == :limited
      assert AttemptLimits.email_request("198.51.100.59") == :ok

      # A log-in with a password has a bucket of its own.
      assert AttemptLimits.password_log_in(unique_user_email(), client) == :ok
    end

    test "a sign-up counts, but one with the address its invitation was sent to" do
      client = "198.51.100.74"
      sign_up = &AttemptLimits.sign_up(&1, &2, client)

      for _ <- 1..25, do: assert(sign_up.("Dana@Example.com", "dana@example.com") == :ok)
      for _ <- 1..10, do: assert(sign_up.(unique_user_email(), nil) == :ok)
      for _ <- 1..10, do: assert(sign_up.(unique_user_email(), "dana@example.com") == :ok)

      assert sign_up.(unique_user_email(), nil) == :limited
      assert sign_up.(unique_user_email(), "dana@example.com") == :limited
      assert sign_up.("dana@example.com", "dana@example.com") == :ok
      # Two accounts to the table.
      assert sign_up.("dána@example.com", "dana@example.com") == :limited
    end

    test "a log-in link: a client past its limit spends no address's bucket" do
      email = unique_user_email()
      client = "198.51.100.54"

      for _ <- 1..20,
          do: assert(AttemptLimits.link_request(unique_user_email(), client) == :ok)

      for _ <- 1..5, do: assert(AttemptLimits.link_request(email, client) == :limited)

      # The same network, so the same bucket of the address: all 3 are left.
      for _ <- 1..3, do: assert(AttemptLimits.link_request(email, "198.51.100.55") == :ok)
      assert AttemptLimits.link_request(email, "198.51.100.55") == :limited
    end

    test "a password log-in: a stranger's network past an address's 5 does not lock out its owner's network" do
      email = unique_user_email()

      for n <- 1..5, do: assert(AttemptLimits.password_log_in(email, "203.0.113.#{n}") == :ok)

      # The stranger's /24 is one network, and so is an IPv6 /48, whatever /64 of it.
      assert AttemptLimits.password_log_in(email, "203.0.113.200") == :limited
      for _ <- 1..5, do: assert(AttemptLimits.password_log_in(email, "2001:db8:a::1") == :ok)
      assert AttemptLimits.password_log_in(email, "2001:db8:a:1::1") == :limited

      for k <- 2..200,
          do: assert(AttemptLimits.password_log_in(email, "2001:db8:a:#{k}::1") == :limited)

      assert AttemptLimits.network_key("2001:db8:a:ff::1") == "2001:db8:a::/48"
      assert AttemptLimits.network_key("203.0.113.200") == "203.0.113.0/24"

      # The owner's network is its own.
      assert AttemptLimits.password_log_in(email, "198.51.100.9") == :ok
      assert AttemptLimits.password_log_in(email, "2001:db8:b::1") == :ok
    end

    test "a password log-in: 50 per address from all networks, then 10 a minute, spent only when a network's allowed it" do
      email = unique_user_email()

      # One network's tries past its own 5 spend none of the 50.
      for _ <- 1..5, do: assert(AttemptLimits.password_log_in(email, "2001:db8:c::1") == :ok)

      for _ <- 1..10,
          do: assert(AttemptLimits.password_log_in(email, "2001:db8:c::1") == :limited)

      for network <- 1..9,
          n <- 1..5,
          do:
            assert(AttemptLimits.password_log_in(email, "2001:db8:#{100 + network}::#{n}") == :ok)

      assert AttemptLimits.password_log_in(email, "2001:db8:110::1") == :limited

      key = {AttemptLimits, :password_address_total, AttemptLimits.address_key(email)}
      rewind(key, 6_000)
      assert AttemptLimits.password_log_in(email, "2001:db8:111::1") == :ok
      assert AttemptLimits.password_log_in(email, "2001:db8:112::1") == :limited
    end

    test "a password log-in from no known client: 5 per address, as one network" do
      email = unique_user_email()
      for _ <- 1..5, do: assert(AttemptLimits.password_log_in(email, nil) == :ok)
      assert AttemptLimits.password_log_in(email, nil) == :limited
      assert AttemptLimits.password_log_in(email, "198.51.100.10") == :ok
    end

    test "a log-in link: a stranger's network past an address's 3 does not block its owner's network" do
      email = unique_user_email()

      for n <- 1..3, do: assert(AttemptLimits.link_request(email, "203.0.113.#{n}") == :ok)
      assert AttemptLimits.link_request(email, "203.0.113.99") == :limited

      assert AttemptLimits.link_request(email, "198.51.100.11") == :ok
    end

    test "a log-in link: 30 per address from all networks, spent only when a network's allowed it" do
      email = unique_user_email()

      for _ <- 1..3, do: assert(AttemptLimits.link_request(email, "2001:db8:e::1") == :ok)
      for _ <- 1..5, do: assert(AttemptLimits.link_request(email, "2001:db8:e::1") == :limited)

      for network <- 1..9,
          _ <- 1..3,
          do: assert(AttemptLimits.link_request(email, "2001:db8:#{200 + network}::1") == :ok)

      assert AttemptLimits.link_request(email, "2001:db8:210::1") == :limited

      for _ <- 1..3, do: assert(AttemptLimits.link_request(unique_user_email(), nil) == :ok)
    end

    test "the pages a link opens: 20 per client address, then 1 every 3 seconds" do
      client = "198.51.100.22"

      for _ <- 1..20, do: assert(AttemptLimits.link_page(client) == :ok)
      assert AttemptLimits.link_page(client) == :limited
      assert AttemptLimits.link_page("198.51.100.23") == :ok

      key = {AttemptLimits, :link_page_client, client}
      rewind(key, 2_900)
      assert AttemptLimits.link_page(client) == :limited
      rewind(key, 100)
      assert AttemptLimits.link_page(client) == :ok
    end

    test "each bucket is its own: a password log-in does not spend a link's" do
      email = unique_user_email()

      for _ <- 1..5,
          do: assert(AttemptLimits.password_log_in(email, "198.51.100.24") == :ok)

      assert AttemptLimits.link_request(email, "198.51.100.24") == :ok
      assert AttemptLimits.link_page("198.51.100.24") == :ok
    end
  end

  describe "log-in with a password" do
    defp log_in(client, email, password, headers \\ []) do
      conn = Map.put(build_conn(), :remote_ip, client)

      headers
      |> Enum.reduce(conn, fn {name, value}, conn -> put_req_header(conn, name, value) end)
      |> post(~p"/users/log-in", %{"user" => %{"email" => email, "password" => password}})
    end

    defp refused?(conn) do
      redirected_to(conn) == ~p"/users/log-in" and is_nil(get_session(conn, :user_token)) and
        Phoenix.Flash.get(conn.assigns.flash, :error) == @message
    end

    test "past an address's 5, its right password and an unknown address's get the same answer, and nobody is logged in" do
      %{user: user} = sign_up_fixture()
      user = set_password(user)
      unknown = unique_user_email()

      for email <- [user.email, unknown] do
        for n <- 1..5 do
          conn = log_in({192, 0, 2, n}, email, "not the password")

          assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                   "That email and password do not match."
        end
      end

      known = log_in({192, 0, 2, 6}, user.email, valid_user_password())
      other = log_in({192, 0, 2, 6}, unknown, valid_user_password())

      assert refused?(known)
      assert refused?(other)
      assert Phoenix.Flash.get(known.assigns.flash, :email) == user.email
      assert Phoenix.Flash.get(other.assigns.flash, :email) == unknown

      {:ok, _lv, html} = live(recycle(known), ~p"/users/log-in")
      assert shows_message?(html)
    end

    test "past a client's 20, over any addresses, a right password is refused too" do
      %{user: user} = sign_up_fixture()
      user = set_password(user)
      client = {192, 0, 2, 30}

      for _ <- 1..20 do
        conn = log_in(client, unique_user_email(), "not the password")
        refute Phoenix.Flash.get(conn.assigns.flash, :error) == @message
      end

      assert refused?(log_in(client, user.email, valid_user_password()))

      conn = log_in({192, 0, 2, 31}, user.email, valid_user_password())
      assert get_session(conn, :user_token)
    end

    test "a post of any other shape counts against the client's 20 too, and keeps its answer" do
      client = {192, 0, 2, 34}
      conn = Map.put(build_conn(), :remote_ip, client)

      shapes = [
        %{"user" => %{"email" => unique_user_email()}},
        %{"user" => %{"password" => "not the password"}},
        %{"user" => %{"email" => ["a list"], "password" => "not the password"}},
        %{"user" => "not a map"},
        %{}
      ]

      for shape <- shapes do
        answer = post(conn, ~p"/users/log-in", shape)
        assert redirected_to(answer) == ~p"/users/log-in"

        assert Phoenix.Flash.get(answer.assigns.flash, :error) ==
                 "That email and password do not match."
      end

      for _ <- 1..15, do: post(conn, ~p"/users/log-in", %{"user" => %{"password" => "p"}})

      for shape <- shapes do
        answer = post(conn, ~p"/users/log-in", shape)
        assert refused?(answer)
      end

      assert refused?(log_in(client, unique_user_email(), "not the password"))
    end

    test "a client does not choose its bucket by writing X-Forwarded-For from a proxy nobody trusts" do
      client = {192, 0, 2, 32}

      for n <- 1..20 do
        log_in(client, unique_user_email(), "not the password", [
          {"x-forwarded-for", "203.0.113.#{n}"}
        ])
      end

      assert refused?(
               log_in(client, unique_user_email(), "not the password", [
                 {"x-forwarded-for", "203.0.113.99"}
               ])
             )
    end

    test "a password change logs in its own account, whatever email it posts" do
      %{user: victim} = sign_up_fixture()
      victim = set_password(victim)
      %{user: user} = sign_up_fixture()

      # The victim's bucket spent, so a log-in in their name is refused.
      for _ <- 1..5, do: log_in({192, 0, 2, 33}, victim.email, "not the password")
      assert refused?(log_in({192, 0, 2, 33}, victim.email, valid_user_password()))

      conn =
        build_conn()
        |> log_in_user(user)
        |> post(~p"/users/update-password", %{
          "user" => %{
            "email" => victim.email,
            "password" => valid_user_password(),
            "password_confirmation" => valid_user_password()
          }
        })

      token = get_session(conn, :user_token)
      assert token
      assert {%{id: id}, _at} = Apiary.Accounts.get_user_by_session_token(token)
      assert id == user.id
    end

    test "behind a proxy TRUSTED_PROXIES names, each client has its own bucket" do
      trusted = Application.get_env(:apiary, :trusted_proxies)
      Application.put_env(:apiary, :trusted_proxies, [{{10, 0, 0, 0}, 8}])
      on_exit(fn -> Application.put_env(:apiary, :trusted_proxies, trusted) end)

      proxy = {10, 0, 0, 7}
      behind = [{"x-forwarded-for", "203.0.113.40"}]

      for _ <- 1..20, do: log_in(proxy, unique_user_email(), "not the password", behind)
      assert refused?(log_in(proxy, unique_user_email(), "not the password", behind))

      refute refused?(
               log_in(proxy, unique_user_email(), "not the password", [
                 {"x-forwarded-for", "203.0.113.41"}
               ])
             )
    end
  end

  describe "a log-in link" do
    # The link is looked up and emailed after the page's answer.
    setup do: on_exit(&await_tasks/0)

    defp ask_link(email, conn \\ build_conn()) do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")
      html = lv |> form("#login_form", user: %{email: email}) |> render_submit()
      await_tasks()
      {lv, html}
    end

    test "past an address's 3, an address with an account and one without get the same answer, and nothing is sent" do
      user = user_fixture()
      unknown = unique_user_email()
      sent = Repo.aggregate(UserToken, :count)

      for email <- [user.email, unknown], _ <- 1..3 do
        {_lv, html} = ask_link(email)
        assert html =~ "a log-in link is on its way"
      end

      assert Repo.aggregate(UserToken, :count) == sent + 3

      for email <- [user.email, unknown] do
        {lv, html} = ask_link(email)
        assert shows_message?(html)
        refute html =~ "a log-in link is on its way"
        assert has_element?(lv, "#login_form")
      end

      assert Repo.aggregate(UserToken, :count) == sent + 3
    end

    test "past a client's 20, an address with an account and one without get the same answer, and nothing is sent" do
      client = "198.51.100.56"
      user = user_fixture()

      for _ <- 1..20,
          do: assert(AttemptLimits.link_request(unique_user_email(), client) == :ok)

      sent = Repo.aggregate(UserToken, :count)

      for email <- [user.email, unique_user_email()] do
        {lv, html} = ask_link(email, from(client))
        assert shows_message?(html)
        refute html =~ "a log-in link is on its way"
        assert has_element?(lv, "#login_form")
      end

      assert Repo.aggregate(UserToken, :count) == sent

      {_lv, html} = ask_link(user.email, from("198.51.100.57"))
      assert html =~ "a log-in link is on its way"
      assert Repo.aggregate(UserToken, :count) == sent + 1
    end

    test "the password form's \"Email me a link\" counts against the same 3" do
      user = user_fixture()
      for _ <- 1..3, do: assert(AttemptLimits.link_request(user.email, "127.0.0.1") == :ok)
      sent = Repo.aggregate(UserToken, :count)

      {:ok, lv, _html} = live(build_conn(), ~p"/users/log-in")
      lv |> element("button[phx-click=toggle_mode]") |> render_click()
      lv |> form("#login_form", user: %{email: user.email}) |> render_change()
      html = lv |> element("#login_forgot button") |> render_click()

      assert shows_message?(html)
      refute html =~ "a log-in link is on its way"
      await_tasks()
      assert Repo.aggregate(UserToken, :count) == sent
    end
  end

  # Spends what is left of the client's emails.
  defp spend_emails(client) do
    if AttemptLimits.email_request(client) == :ok, do: spend_emails(client)
  end

  describe "a change of address" do
    defp change_address(client, user, email) do
      {:ok, lv, _html} = client |> from() |> log_in_user(user) |> live(~p"/users/settings")
      lv |> form("#email_form", %{"user" => %{"email" => email}}) |> render_submit()
    end

    test "past a client's 20, a free address and a taken one get the same answer, and nothing is sent" do
      user = user_fixture()
      taken = user_fixture()
      client = "198.51.100.70"
      spend_emails(client)

      for email <- [unique_user_email(), taken.email] do
        html = change_address(client, user, email)
        assert shows_message?(html)
        refute html =~ "A link to confirm your email"
        refute html =~ "has already been taken"
      end

      change = [user_id: user.id, context: "change:#{user.email}"]
      refute Repo.get_by(UserToken, change)

      html = change_address("198.51.100.71", user, unique_user_email())
      assert html =~ "A link to confirm your email"
      assert Repo.get_by(UserToken, change)
    end
  end

  describe "the core's sign-up page" do
    # The edition serves its page at the path, so the core's is asked here as the module
    # it is: what "save" makes of a page open from `client`.
    defp core_sign_up(client, email, name \\ unique_organisation_name()) do
      # A mounted page's socket has its flash.
      mounted = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      socket =
        Phoenix.Component.assign(mounted,
          invitation: nil,
          invitation_token: nil,
          mail?: true,
          offer: :open,
          sent_to: nil,
          origin: %{remote_ip: client, user_agent: nil}
        )

      params = %{"email" => email, "organisation_name" => name}

      {:noreply, socket} =
        ApiaryWeb.UserLive.Registration.handle_event("save", %{"user" => params}, socket)

      socket.assigns
    end

    test "past a client's 20, no account is made, and the form keeps what was typed" do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SignUpOpen)
      email = unique_user_email()
      client = "198.51.100.72"
      spend_emails(client)

      assigns = core_sign_up(client, email)
      assert assigns.flash["error"] == @message
      assert assigns.form[:email].value == email
      refute assigns.sent_to
      refute Apiary.Accounts.get_user_by_email(email)

      assert core_sign_up("198.51.100.73", email).sent_to == email
      assert Apiary.Accounts.get_user_by_email(email)
    end

    test "a form that misses something is not counted" do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.SignUpOpen)
      client = "198.51.100.75"

      for _ <- 1..25 do
        assigns = core_sign_up(client, unique_user_email(), "")
        assert assigns.form.errors[:organisation_name]
        refute assigns.flash["error"]
      end

      assert AttemptLimits.email_request(client) == :ok
    end
  end

  describe "the pages a link opens" do
    setup do
      owner = sign_up_fixture()
      %{token: token} = invitation_fixture(owner.scope)
      %{owner: owner, token: token}
    end

    defp from(text) do
      {:ok, address} = :inet.parse_address(String.to_charlist(text))
      Plug.Test.put_peer_data(build_conn(), %{address: address, port: 4711, ssl_cert: nil})
    end

    # Spends what is left of the client's bucket.
    defp spend_page(client) do
      if AttemptLimits.link_page(client) == :ok, do: spend_page(client)
    end

    test "an invitation: past a client's 20, a real token and an unknown one get the same answer",
         %{token: token} do
      client = "198.51.100.40"
      {:ok, _lv, html} = live(from(client), ~p"/invitations/#{token}")
      assert html =~ "Create an account"

      spend_page(client)

      for path <- [~p"/invitations/#{token}", ~p"/invitations/not-a-token"] do
        assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
                 live(from(client), path)
      end

      {:ok, _lv, html} = live(from("198.51.100.41"), ~p"/invitations/#{token}")
      assert html =~ "Create an account"
    end

    test "an invitation, signed in: past the limit, to the person's home", %{token: token} do
      client = "198.51.100.42"
      spend_page(client)
      %{user: user} = sign_up_fixture()

      assert {:error, {:redirect, %{to: "/", flash: %{"error" => @message}}}} =
               client |> from() |> log_in_user(user) |> live(~p"/invitations/#{token}")
    end

    test "the invited sign-up: past a client's 20, a real token and an unknown one get the same answer; without a token it is not counted",
         %{token: token} do
      client = "198.51.100.43"
      spend_page(client)

      for path <- [
            ~p"/users/register?invitation=#{token}",
            ~p"/users/register?invitation=not-a-token"
          ] do
        assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
                 live(from(client), path)
      end

      assert {:ok, _lv, _html} = live(from(client), ~p"/users/register")
    end

    test "a password link: past a client's 20, a real token and an unknown one get the same answer, and nothing is set" do
      user = user_fixture()
      {token, user_token} = UserToken.build_password_link_token(user, "password")
      Repo.insert!(user_token)

      client = "198.51.100.44"
      {:ok, _lv, html} = live(from(client), ~p"/users/password/#{token}")
      assert html =~ "Set your password"

      spend_page(client)

      for path <- [~p"/users/password/#{token}", ~p"/users/password/not-a-token"] do
        assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
                 live(from(client), path)
      end

      # The link still works, from another client.
      assert Apiary.Accounts.get_user_by_password_link(token)
      {:ok, _lv, html} = live(from("198.51.100.45"), ~p"/users/password/#{token}")
      assert html =~ "Set your password"
    end
  end

  describe "the set-up page" do
    setup do
      Apiary.EditionKit.hide_instance_organisation()
      %{code: Apiary.Setup.code!()}
    end

    test "past a client's 20, the code and a wrong one get the same answer, before set-up and after",
         %{code: code} do
      client = "198.51.100.46"
      {:ok, _lv, html} = live(from(client), ~p"/setup/#{code}")
      assert html =~ "Set up Qory Apiary"

      spend_page(client)

      for path <- [~p"/setup/#{code}", ~p"/setup/not-the-code"] do
        assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
                 live(from(client), path)
      end

      {:ok, _lv, html} = live(from("198.51.100.47"), ~p"/setup/#{code}")
      assert html =~ "Set up Qory Apiary"

      sign_up_fixture()

      assert {:error, {:redirect, %{to: "/users/log-in", flash: %{"error" => @message}}}} =
               live(from(client), ~p"/setup/#{code}")
    end
  end
end

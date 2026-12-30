defmodule ApiaryWeb.UserAuthTest do
  use ApiaryWeb.ConnCase, async: true

  alias Phoenix.LiveView
  alias Apiary.Accounts
  alias Apiary.Accounts.Scope
  alias ApiaryWeb.UserAuth

  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Apiary.Organisations

  @remember_me_cookie "__Host-_apiary_web_user_remember_me"
  @remember_me_cookie_max_age 60 * 60 * 24 * 14

  # A workspace's set-up is finished: a link to it leads to its first page.
  setup do
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
  end

  setup %{conn: conn} do
    conn =
      conn
      |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
      |> init_test_session(%{})

    %{user: %{user_fixture() | authenticated_at: DateTime.utc_now(:second)}, conn: conn}
  end

  describe "log_in_user/3" do
    test "stores the user token in the session", %{conn: conn, user: user} do
      conn = UserAuth.log_in_user(conn, user)
      assert token = get_session(conn, :user_token)
      assert get_session(conn, :live_socket_id) == "users_sessions:#{Base.url_encode64(token)}"
      # without a membership: the user's organisations, where they read they have none
      assert redirected_to(conn) == ~p"/users/organisations"
      assert Accounts.get_user_by_session_token(token)
    end

    test "clears everything previously stored in the session", %{conn: conn, user: user} do
      conn = conn |> put_session(:to_be_removed, "value") |> UserAuth.log_in_user(user)
      refute get_session(conn, :to_be_removed)
    end

    test "ends the session of someone else logged in in the browser", %{conn: conn, user: user} do
      other = user_fixture()
      token = Accounts.generate_user_session_token(other)

      conn
      |> put_session(:user_token, token)
      |> assign(:current_scope, Scope.for_user(other))
      |> UserAuth.log_in_user(user)

      refute Accounts.get_user_by_session_token(token)
    end

    test "keeps session when re-authenticating", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Scope.for_user(user))
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_in_user(user)

      assert get_session(conn, :to_be_removed)
    end

    test "clears session when user does not match when re-authenticating", %{
      conn: conn,
      user: user
    } do
      other_user = user_fixture()

      conn =
        conn
        |> assign(:current_scope, Scope.for_user(other_user))
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_in_user(user)

      refute get_session(conn, :to_be_removed)
    end

    test "lands an instance admin on the instance's connections until they are reviewed", %{
      conn: conn
    } do
      # The fixture signs up without a password, as with mail.
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()

      # Mail not set by the environment: the connections have their mail step.
      Apiary.Mail.put_test_source(:none)
      admin = instance_admin_scope()

      assert conn |> UserAuth.log_in_user(admin.user) |> redirected_to() ==
               ~p"/instance/set-up"

      # A person who is not an instance admin lands as before.

      assert conn |> UserAuth.log_in_user(user) |> redirected_to() ==
               ~p"/#{organisation}/#{workspace}"

      assert :ok = Apiary.Setup.review_connections(admin)

      refute conn |> UserAuth.log_in_user(admin.user) |> redirected_to() ==
               ~p"/instance/set-up"
    end

    test "with mail from the environment and no adapter, lands an instance admin as anyone else",
         %{conn: conn} do
      Apiary.Mail.put_test_source(:env)
      admin = instance_admin_scope()

      assert conn |> UserAuth.log_in_user(admin.user) |> redirected_to() ==
               ~p"/#{admin.organisation}/#{admin.workspace}"

      refute Apiary.Setup.connections_reviewed?()
    end

    test "lands on the workspace's overview, the first page its sidebar shows", %{conn: conn} do
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()

      conn = UserAuth.log_in_user(conn, user)
      assert redirected_to(conn) == ~p"/#{organisation}/#{workspace}"
    end

    test "lands on the first page the workspace shows where it shows no overview", %{
      conn: conn
    } do
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()
      # The edition hides the record from the person, the overview with it.
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.WithoutRecordOrPolicy)

      conn = UserAuth.log_in_user(conn, user)
      assert redirected_to(conn) == ~p"/#{organisation}/#{workspace}/machines"
    end

    test "redirects to the configured path", %{conn: conn, user: user} do
      conn = conn |> put_session(:user_return_to, "/hello") |> UserAuth.log_in_user(user)
      assert redirected_to(conn) == "/hello"
    end

    test "clears the return-to path from the session after logging in", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Scope.for_user(user))
        |> put_session(:user_return_to, "/hello")
        |> UserAuth.log_in_user(user)

      assert redirected_to(conn) == "/hello"
      refute get_session(conn, :user_return_to)
    end

    test "writes a cookie if remember_me is configured", %{conn: conn, user: user} do
      conn = conn |> fetch_cookies() |> UserAuth.log_in_user(user, %{"remember_me" => "true"})
      assert get_session(conn, :user_token) == conn.cookies[@remember_me_cookie]
      assert get_session(conn, :user_remember_me) == true

      assert %{value: signed_token, max_age: max_age} = conn.resp_cookies[@remember_me_cookie]
      assert signed_token != get_session(conn, :user_token)
      assert max_age == @remember_me_cookie_max_age
    end

    test "redirects to the organisations page when user is already logged in", %{
      conn: conn,
      user: user
    } do
      conn =
        conn
        |> assign(:current_scope, Scope.for_user(user))
        |> UserAuth.log_in_user(user)

      assert redirected_to(conn) == ~p"/users/organisations"
    end

    test "redirects a member to their earliest workspace, or the one last opened", %{
      conn: conn
    } do
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)

      assert redirected_to(UserAuth.log_in_user(conn, user)) ==
               ~p"/#{organisation}/#{workspace}"

      conn = put_session(conn, :last_workspace_id, other.workspace.id)

      assert redirected_to(UserAuth.log_in_user(conn, user)) ==
               ~p"/#{other.organisation}/#{other.workspace}"

      # a workspace the user is no longer a member of is not where they are sent
      conn = put_session(conn, :last_workspace_id, sign_up_fixture().workspace.id)
      assert redirected_to(UserAuth.log_in_user(conn, user)) == ~p"/#{organisation}/#{workspace}"
    end

    test "writes a cookie if remember_me was set in previous session", %{conn: conn, user: user} do
      conn = conn |> fetch_cookies() |> UserAuth.log_in_user(user, %{"remember_me" => "true"})
      assert get_session(conn, :user_token) == conn.cookies[@remember_me_cookie]
      assert get_session(conn, :user_remember_me) == true

      conn =
        conn
        |> recycle()
        |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
        |> fetch_cookies()
        |> init_test_session(%{user_remember_me: true})

      # the conn is already logged in and has the remember_me cookie set,
      # now we log in again and even without explicitly setting remember_me,
      # the cookie should be set again
      conn = conn |> UserAuth.log_in_user(user, %{})
      assert %{value: signed_token, max_age: max_age} = conn.resp_cookies[@remember_me_cookie]
      assert signed_token != get_session(conn, :user_token)
      assert max_age == @remember_me_cookie_max_age
      assert get_session(conn, :user_remember_me) == true
    end
  end

  # The next request of the browser: a fresh request with what the last one left in the
  # session.
  defp recycle_session(conn) do
    build_conn()
    |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
    |> init_test_session(get_session(conn))
    |> fetch_cookies()
  end

  describe "logout_user/1" do
    test "erases session and cookies", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn
        |> put_session(:user_token, user_token)
        |> put_req_cookie(@remember_me_cookie, user_token)
        |> fetch_cookies()
        |> UserAuth.log_out_user()

      refute get_session(conn, :user_token)
      refute conn.cookies[@remember_me_cookie]
      assert %{max_age: 0} = conn.resp_cookies[@remember_me_cookie]
      assert redirected_to(conn) == ~p"/"
      refute Accounts.get_user_by_session_token(user_token)
    end

    test "broadcasts to the given live_socket_id", %{conn: conn} do
      live_socket_id = "users_sessions:abcdef-token"
      ApiaryWeb.Endpoint.subscribe(live_socket_id)

      conn
      |> put_session(:live_socket_id, live_socket_id)
      |> UserAuth.log_out_user()

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^live_socket_id}
    end

    test "ends the tokens the session had before, and closes the pages opened with them",
         %{conn: conn, user: user} do
      first = Accounts.generate_user_session_token(user)
      ApiaryWeb.Endpoint.subscribe("users_sessions:#{Base.url_encode64(first)}")

      # Logged in again, as a recent sign-in asks: the session goes on with a new token.
      conn =
        conn
        |> put_session(:user_token, first)
        |> assign(:current_scope, Scope.for_user(user))
        |> UserAuth.log_in_user(user)

      second = get_session(conn, :user_token)
      refute second == first
      assert Accounts.get_user_by_session_token(first)

      conn |> recycle_session() |> UserAuth.log_out_user()

      refute Accounts.get_user_by_session_token(first)
      refute Accounts.get_user_by_session_token(second)
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "works even if user is already logged out", %{conn: conn} do
      conn = conn |> fetch_cookies() |> UserAuth.log_out_user()
      refute get_session(conn, :user_token)
      assert %{max_age: 0} = conn.resp_cookies[@remember_me_cookie]
      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "fetch_current_scope_for_user/2" do
    test "authenticates user from session", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)

      conn =
        conn |> put_session(:user_token, user_token) |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert conn.assigns.current_scope.user.authenticated_at == user.authenticated_at
      assert get_session(conn, :user_token) == user_token
    end

    test "authenticates user from cookies", %{conn: conn, user: user} do
      logged_in_conn =
        conn |> fetch_cookies() |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      user_token = logged_in_conn.cookies[@remember_me_cookie]
      %{value: signed_token} = logged_in_conn.resp_cookies[@remember_me_cookie]

      conn =
        conn
        |> put_req_cookie(@remember_me_cookie, signed_token)
        |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert conn.assigns.current_scope.user.authenticated_at == user.authenticated_at
      assert get_session(conn, :user_token) == user_token
      assert get_session(conn, :user_remember_me)

      assert get_session(conn, :live_socket_id) ==
               "users_sessions:#{Base.url_encode64(user_token)}"
    end

    test "does not authenticate if data is missing", %{conn: conn, user: user} do
      _ = Accounts.generate_user_session_token(user)
      conn = UserAuth.fetch_current_scope_for_user(conn, [])
      refute get_session(conn, :user_token)
      refute conn.assigns.current_scope
    end

    test "reissues a new token after a few days and refreshes cookie", %{conn: conn, user: user} do
      logged_in_conn =
        conn |> fetch_cookies() |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      token = logged_in_conn.cookies[@remember_me_cookie]
      %{value: signed_token} = logged_in_conn.resp_cookies[@remember_me_cookie]

      offset_user_token(token, -10, :day)
      {user, _} = Accounts.get_user_by_session_token(token)

      conn =
        conn
        |> put_session(:user_token, token)
        |> put_session(:user_remember_me, true)
        |> put_req_cookie(@remember_me_cookie, signed_token)
        |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_scope.user.id == user.id
      assert conn.assigns.current_scope.user.authenticated_at == user.authenticated_at
      assert new_token = get_session(conn, :user_token)
      assert new_token != token
      assert %{value: new_signed_token, max_age: max_age} = conn.resp_cookies[@remember_me_cookie]
      assert new_signed_token != signed_token
      assert max_age == @remember_me_cookie_max_age
    end
  end

  describe "on_mount :mount_current_scope" do
    setup %{conn: conn} do
      %{conn: UserAuth.fetch_current_scope_for_user(conn, [])}
    end

    test "assigns current_scope based on a valid user_token", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_scope.user.id == user.id
    end

    test "assigns nil to current_scope assign if there isn't a valid user_token", %{conn: conn} do
      user_token = "invalid_token"
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_scope == nil
    end

    test "assigns nil to current_scope assign if there isn't a user_token", %{conn: conn} do
      session = conn |> get_session()

      {:cont, updated_socket} =
        UserAuth.on_mount(:mount_current_scope, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_scope == nil
    end
  end

  describe "on_mount :require_authenticated" do
    test "authenticates current_scope based on a valid user_token", %{conn: conn, user: user} do
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      {:cont, updated_socket} =
        UserAuth.on_mount(:require_authenticated, %{}, session, %LiveView.Socket{})

      assert updated_socket.assigns.current_scope.user.id == user.id
    end

    test "redirects to login page if there isn't a valid user_token", %{conn: conn} do
      user_token = "invalid_token"
      session = conn |> put_session(:user_token, user_token) |> get_session()

      socket = %LiveView.Socket{
        endpoint: ApiaryWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:halt, updated_socket} = UserAuth.on_mount(:require_authenticated, %{}, session, socket)
      assert updated_socket.assigns.current_scope == nil
    end

    test "redirects to login page if there isn't a user_token", %{conn: conn} do
      session = conn |> get_session()

      socket = %LiveView.Socket{
        endpoint: ApiaryWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:halt, updated_socket} = UserAuth.on_mount(:require_authenticated, %{}, session, socket)
      assert updated_socket.assigns.current_scope == nil
    end
  end

  describe "on_mount :require_sudo_mode" do
    test "allows users that have authenticated in the last 15 minutes", %{conn: conn, user: user} do
      fourteen_minutes_ago = DateTime.utc_now(:second) |> DateTime.add(-14, :minute)
      user = %{user | authenticated_at: fourteen_minutes_ago}
      user_token = Accounts.generate_user_session_token(user)
      session = conn |> put_session(:user_token, user_token) |> get_session()

      socket = %LiveView.Socket{
        endpoint: ApiaryWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      assert {:cont, _updated_socket} =
               UserAuth.on_mount(:require_sudo_mode, %{}, session, socket)
    end

    test "redirects when authentication is too old", %{conn: conn, user: user} do
      sixteen_minutes_ago = DateTime.utc_now(:second) |> DateTime.add(-16, :minute)
      user = %{user | authenticated_at: sixteen_minutes_ago}
      user_token = Accounts.generate_user_session_token(user)
      {user, token_inserted_at} = Accounts.get_user_by_session_token(user_token)
      assert DateTime.compare(token_inserted_at, user.authenticated_at) == :gt
      session = conn |> put_session(:user_token, user_token) |> get_session()

      socket = %LiveView.Socket{
        endpoint: ApiaryWeb.Endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      assert {:halt, _updated_socket} =
               UserAuth.on_mount(:require_sudo_mode, %{}, session, socket)
    end
  end

  describe "the workspace last opened" do
    test "is remembered across a log-out and a log-in", %{conn: conn} do
      %{user: user} = sign_up_fixture()
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)

      conn =
        conn
        |> put_session(:last_workspace_id, other.workspace.id)
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_out_user()

      assert get_session(conn, :last_workspace_id) == other.workspace.id
      refute get_session(conn, :to_be_removed)

      # The next request carries what the log-out left in the session.
      conn =
        build_conn()
        |> Map.replace!(:secret_key_base, ApiaryWeb.Endpoint.config(:secret_key_base))
        |> init_test_session(%{last_workspace_id: other.workspace.id, to_be_removed: "value"})
        |> UserAuth.log_in_user(user)

      assert get_session(conn, :last_workspace_id) == other.workspace.id
      refute get_session(conn, :to_be_removed)
      assert redirected_to(conn) == ~p"/#{other.organisation}/#{other.workspace}"
    end
  end

  describe "fetch_path_scope/2" do
    setup %{conn: conn} do
      %{user: user} = signed_up = sign_up_fixture()
      %{conn: assign(conn, :current_scope, Scope.for_user(user)), signed_up: signed_up}
    end

    defp with_path(conn, params), do: %{conn | path_params: params}

    test "loads the organisation and the workspace the path names, and remembers the workspace",
         %{conn: conn, signed_up: signed_up} do
      %{organisation: organisation, workspace: workspace} = signed_up

      conn =
        conn
        |> with_path(%{"org" => organisation.slug, "workspace" => workspace.slug})
        |> UserAuth.fetch_path_scope([])

      refute conn.halted
      assert conn.assigns.current_scope.organisation.id == organisation.id
      assert conn.assigns.current_scope.workspace.id == workspace.id
      assert conn.assigns.current_scope.membership.id == signed_up.membership.id
      assert get_session(conn, :last_workspace_id) == workspace.id
    end

    test "with the organisation alone, loads the user's workspace in it", %{
      conn: conn,
      signed_up: signed_up
    } do
      conn =
        conn
        |> with_path(%{"org" => signed_up.organisation.slug})
        |> UserAuth.fetch_path_scope([])

      assert conn.assigns.current_scope.workspace.id == signed_up.workspace.id
    end

    test "answers not found for a slug the user is no member of, or that does not exist", %{
      conn: conn,
      signed_up: signed_up
    } do
      other = sign_up_fixture()

      for params <- [
            %{"org" => other.organisation.slug, "workspace" => other.workspace.slug},
            %{"org" => other.organisation.slug},
            # the user's organisation, another organisation's workspace slug
            %{"org" => signed_up.organisation.slug, "workspace" => "no-such-workspace"},
            %{"org" => "no-such-organisation", "workspace" => signed_up.workspace.slug}
          ] do
        conn = conn |> with_path(params) |> UserAuth.fetch_path_scope([])
        assert conn.halted
        assert conn.status == 404
        assert conn.resp_body == "Not Found"
        refute get_session(conn, :last_workspace_id)
      end
    end
  end

  describe "on_mount :load_path_scope" do
    setup %{conn: conn} do
      %{user: user} = signed_up = sign_up_fixture()
      token = Accounts.generate_user_session_token(user)
      %{session: conn |> put_session(:user_token, token) |> get_session(), signed_up: signed_up}
    end

    test "loads the organisation and the workspace the path names", %{
      session: session,
      signed_up: signed_up
    } do
      params = %{"org" => signed_up.organisation.slug, "workspace" => signed_up.workspace.slug}

      socket = %LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
      }

      {:cont, socket} = UserAuth.on_mount(:load_path_scope, params, session, socket)

      assert socket.assigns.current_scope.organisation.id == signed_up.organisation.id
      assert socket.assigns.current_scope.workspace.id == signed_up.workspace.id
      assert [_membership] = socket.assigns.memberships
    end

    test "loads the workspace a member was invited to", %{
      session: session,
      signed_up: signed_up
    } do
      %{user: member} = member_fixture(signed_up.scope, :member)
      token = Accounts.generate_user_session_token(member)
      session = Map.put(session, "user_token", token)
      params = %{"org" => signed_up.organisation.slug, "workspace" => signed_up.workspace.slug}

      socket = %LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
      }

      {:cont, socket} = UserAuth.on_mount(:load_path_scope, params, session, socket)

      assert socket.assigns.current_scope.user.id == member.id
      assert socket.assigns.current_scope.workspace.id == signed_up.workspace.id
      assert socket.assigns.current_scope.membership.level == :member
    end

    test "raises not found for another organisation's workspace", %{session: session} do
      other = sign_up_fixture()
      params = %{"org" => other.organisation.slug, "workspace" => other.workspace.slug}
      socket = %LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      assert_raise ApiaryWeb.NotFound, fn ->
        UserAuth.on_mount(:load_path_scope, params, session, socket)
      end
    end
  end

  describe "the workspace last used in an organisation" do
    setup %{conn: conn} do
      %{user: user, organisation: organisation, workspace: main} = signed_up = sign_up_fixture()
      staging = workspace_fixture(organisation, "Staging")
      %{conn: log_in_user(conn, user), signed_up: signed_up, main: main, staging: staging}
    end

    defp last_used(user) do
      Apiary.Repo.all(
        from l in Apiary.Organisations.LastWorkspace,
          where: l.user_id == ^user.id,
          select: {l.organisation_id, l.workspace_id}
      )
    end

    test "a workspace's page records it, a full load and a live navigation alike", ctx do
      %{conn: conn, signed_up: %{user: user, organisation: organisation}} = ctx

      {:ok, view, _html} = live(conn, ~p"/#{organisation}/#{ctx.main}/runs")
      assert last_used(user) == [{organisation.id, ctx.main.id}]

      # A live navigation to another workspace's page, with no request of its own.
      {:ok, _view, _html} = live_redirect(view, to: ~p"/#{organisation}/#{ctx.staging}/machines")
      assert last_used(user) == [{organisation.id, ctx.staging.id}]

      # Its organisation's own page opens it, and records nothing.
      conn = get(conn, ~p"/#{organisation}")
      assert get_session(conn, :last_workspace_id) == ctx.staging.id
      assert last_used(user) == [{organisation.id, ctx.staging.id}]
    end

    test "one row per organisation", ctx do
      %{conn: conn, signed_up: %{user: user, organisation: organisation}} = ctx
      other = sign_up_fixture()
      join_fixture(other.scope, user)

      get(conn, ~p"/#{organisation}/#{ctx.staging}")
      get(conn, ~p"/#{other.organisation}/#{other.workspace}/runs")

      assert Enum.sort(last_used(user)) ==
               Enum.sort([
                 {organisation.id, ctx.staging.id},
                 {other.organisation.id, other.workspace.id}
               ])
    end

    test "a request that is no page records nothing", ctx do
      %{conn: conn, signed_up: %{user: user, organisation: organisation}} = ctx

      get(conn, ~p"/#{organisation}/#{ctx.staging}/jump")
      get(conn, ~p"/#{organisation}/#{ctx.staging}/switch/runs")
      assert last_used(user) == []
    end
  end

  describe "reload_scope/1" do
    test "sends an open page of a feature hidden meanwhile to the organisation's overview, and says so",
         %{conn: conn} do
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/#{organisation}/#{workspace}/runs")
      # The page's async reads finish first, so none is killed holding the test's sandbox
      # connection when the page ends.
      render_async(view)

      # The edition hides the record from the person while the page is open.
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.WithoutRecordOrPolicy)
      send(view.pid, {:membership_changed, %{organisation_id: organisation.id}})

      {path, flash} = assert_redirect(view)
      assert path == ~p"/#{organisation}"
      assert flash["error"] == "That page is no longer shown in #{organisation.name}."
    end

    test "keeps an open page of a feature still shown", %{conn: conn} do
      %{user: user, organisation: organisation, workspace: workspace} = sign_up_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/#{organisation}/#{workspace}/runs")

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.WithoutSecrets)
      send(view.pid, {:membership_changed, %{organisation_id: organisation.id}})

      assert render(view) =~ "Runs"
      refute_redirected(view)
    end
  end

  describe "require_authenticated_user/2" do
    setup %{conn: conn} do
      %{conn: UserAuth.fetch_current_scope_for_user(conn, [])}
    end

    test "redirects if user is not authenticated", %{conn: conn} do
      conn = conn |> fetch_flash() |> UserAuth.require_authenticated_user([])
      assert conn.halted

      assert redirected_to(conn) == ~p"/users/log-in"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must log in to access this page."
    end

    test "stores the path to redirect to on GET", %{conn: conn} do
      halted_conn =
        %{conn | path_info: ["foo"], query_string: ""}
        |> fetch_flash()
        |> UserAuth.require_authenticated_user([])

      assert halted_conn.halted
      assert get_session(halted_conn, :user_return_to) == "/foo"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar=baz"}
        |> fetch_flash()
        |> UserAuth.require_authenticated_user([])

      assert halted_conn.halted
      assert get_session(halted_conn, :user_return_to) == "/foo?bar=baz"

      halted_conn =
        %{conn | path_info: ["foo"], query_string: "bar", method: "POST"}
        |> fetch_flash()
        |> UserAuth.require_authenticated_user([])

      assert halted_conn.halted
      refute get_session(halted_conn, :user_return_to)
    end

    test "does not redirect if user is authenticated", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_scope, Scope.for_user(user))
        |> UserAuth.require_authenticated_user([])

      refute conn.halted
      refute conn.status
    end
  end

  describe "disconnect_sessions/1" do
    test "broadcasts disconnect messages for each token" do
      tokens = [%{token: "token1"}, %{token: "token2"}]

      for %{token: token} <- tokens do
        ApiaryWeb.Endpoint.subscribe("users_sessions:#{Base.url_encode64(token)}")
      end

      UserAuth.disconnect_sessions(tokens)

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: "users_sessions:dG9rZW4x"
      }

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: "users_sessions:dG9rZW4y"
      }
    end
  end
end

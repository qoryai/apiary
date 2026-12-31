defmodule ApiaryWeb.AdapterRedirectControllerTest do
  # The link to an organisation's connection to an integration
  # (`GET /integrations/:connection_id`): where it leads, the return it takes with the
  # nonce the person's session kept (`ApiaryWeb.ConnectSession`), and what it answers to a
  # return the person did not start in this browser. `ApiaryWeb.FactoryShellTest` has the
  # link without the feature and to a person who does not reach it.
  use ApiaryWeb.ConnCase, async: true

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Adapters, Repo}
  alias Apiary.Adapters.Connection
  alias ApiaryWeb.ConnectSession

  @moduletag needs: :factory

  setup :register_and_log_in_user

  setup %{scope: scope} do
    %{adapter: adapter, pair: pair} =
      connectable_adapter_fixture(%{name: unique_adapter_name("Acme tracker")})

    {:ok, _url, {public_id, nonce} = session} = Adapters.connect(scope, adapter)

    %{
      adapter: adapter,
      pair: pair,
      connection: Repo.get_by!(Connection, public_id: public_id),
      nonce: nonce,
      session: session
    }
  end

  defp page(scope, adapter),
    do: "/#{scope.organisation.slug}/settings/integrations/#{adapter.public_id}"

  defp reload(%Connection{id: id}), do: Repo.get!(Connection, id)

  # The answer to a request the endpoint renders an error for, as it was sent.
  defp not_found(request) do
    {404, _headers, _body} = assert_error_sent(:not_found, request)
    :ok
  end

  describe "without a return" do
    test "leads the organisation's people to the integration's page there", %{
      conn: conn,
      scope: scope,
      adapter: adapter,
      connection: connection
    } do
      assert conn |> get(~p"/integrations/#{connection}") |> redirected_to() ==
               page(scope, adapter)

      %{user: member} = member_fixture(scope, :member)

      assert build_conn()
             |> log_in_user(member)
             |> get(~p"/integrations/#{connection}")
             |> redirected_to() == page(scope, adapter)
    end
  end

  describe "with a return" do
    test "linked: in the browser that started it, the connection is connected and the page says so",
         %{
           conn: conn,
           scope: scope,
           adapter: adapter,
           pair: pair,
           connection: connection,
           nonce: nonce,
           session: session
         } do
      token = return_token(pair.secret, connection.public_id, nonce)

      conn =
        conn
        |> ConnectSession.put(session)
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(conn) == page(scope, adapter)

      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "#{adapter.name} is connected."

      assert get_session(conn, "connect_passes") == nil

      assert %Connection{state: :connected, connected_at: %DateTime{}, listed_at: nil} =
               reload(connection)

      # Used: the same link again is not found.
      not_found(fn ->
        build_conn()
        |> log_in_user(scope.user)
        |> ConnectSession.put(session)
        |> get(~p"/integrations/#{connection}?return=#{token}")
      end)
    end

    test "refused and cancelled lead to the page, say why, and change nothing but the nonce",
         %{
           conn: conn,
           scope: scope,
           adapter: adapter,
           pair: pair,
           connection: connection
         } do
      told = [
        {[outcome: :cancelled], :info,
         "You cancelled the install on #{adapter.name}. Nothing has changed."},
        {[outcome: :refused, reason: :person_not_permitted], :error,
         "#{adapter.name} doesn't confirm that you administer that account. Ask an admin of the account to install it."},
        {[outcome: :refused, reason: :grant_taken], :error,
         "That account is already connected to another organisation."},
        {[outcome: :refused, reason: :connection_held], :error,
         "Uninstall the app from the account you just chose, in that account's #{adapter.name} settings. To use that account here, disconnect the connected account first, then install again."},
        {[outcome: :refused, reason: :grant_not_confirmed], :error,
         "#{adapter.name} couldn't confirm that installation for you. Install it again from Integrations."},
        {[outcome: :refused, reason: :grant_suspended], :error,
         "That installation is suspended on #{adapter.name}. Lift the suspension there, then install it again."},
        {[outcome: :refused, reason: :permission_missing], :error,
         "An owner of the account must approve the updated permissions on #{adapter.name}, then install it again."},
        {[outcome: :refused, reason: :pass_expired], :error,
         "The install took too long and expired. Install it again from Integrations."},
        {[outcome: :refused, reason: :source_unavailable], :error,
         "The installation couldn't be completed just now. Press Install to try again."}
      ]

      # Every reason the contract names is said.
      assert Enum.sort(Apiary.Adapters.ReturnToken.reasons()) ==
               told
               |> Enum.flat_map(fn {opts, _, _} -> List.wrap(opts[:reason]) end)
               |> Enum.sort()

      for {opts, kind, message} <- told do
        :ok = pass_made_earlier(connection.public_id)
        {:ok, _url, {_id, nonce} = session} = Adapters.connect(scope, adapter)
        token = return_token(pair.secret, connection.public_id, nonce, opts)

        answered =
          conn
          |> ConnectSession.put(session)
          |> get(~p"/integrations/#{connection}?return=#{token}")

        assert redirected_to(answered) == page(scope, adapter)
        assert Phoenix.Flash.get(answered.assigns.flash, kind) == message

        assert %Connection{state: :pending, pass_nonce_used_at: %DateTime{}} =
                 reload(connection)
      end
    end

    test "an adapter whose keys the organisation enters: connected once the account is there, no message without a change, and words for keys",
         %{conn: conn, scope: scope} do
      made = Apiary.ConnectionSecretsFixtures.keys_adapter_fixture()

      for {opts, kind, message} <- [
            {[outcome: :linked], :info, nil},
            {[outcome: :linked], :info, "Webshop is connected."},
            {[outcome: :cancelled], :info, nil},
            {[outcome: :refused, reason: :connection_held], :error,
             "Another account is connected. To use this one, uninstall Webshop first."},
            {[outcome: :refused, reason: :pass_expired], :error,
             "That took too long. Try again."},
            {[outcome: :refused, reason: :source_unavailable], :error,
             "That didn't work just now. Try again."},
            {[outcome: :refused, reason: :grant_taken], :error,
             "That account is already connected to another organisation."}
          ] do
        {:ok, _url, {id, nonce} = session} = Adapters.connect(scope, made.adapter)
        token = return_token(made.pair.secret, id, nonce, opts)

        # The adapter reported the account after the first return.
        if message == "Webshop is connected.",
          do: Connection |> Repo.get_by!(public_id: id) |> listing_grant()

        answered =
          conn |> ConnectSession.put(session) |> get(~p"/integrations/#{id}?return=#{token}")

        assert redirected_to(answered) == page(scope, made.adapter)
        assert Phoenix.Flash.get(answered.assigns.flash, kind) == message
        if message == nil, do: assert(answered.assigns.flash == %{})
        :ok = pass_made_earlier(id)
      end
    end

    test "another person, or another browser, is told it is not theirs, and nothing changes",
         %{
           conn: conn,
           scope: scope,
           pair: pair,
           connection: connection,
           nonce: nonce,
           session: session
         } do
      token = return_token(pair.secret, connection.public_id, nonce)
      %{user: admin} = member_fixture(scope, :admin)

      # Another admin, even with the nonce in their session; the person who started it in
      # a browser without it.
      for asker <- [
            build_conn() |> log_in_user(admin) |> ConnectSession.put(session),
            conn
          ] do
        answered = get(asker, ~p"/integrations/#{connection}?return=#{token}")
        assert answered.status == 403
        assert ["text/plain" <> _] = get_resp_header(answered, "content-type")

        assert answered.resp_body ==
                 "Only the person who started this install can finish it, in the browser they started it in. To install it yourself, start again from Integrations."
      end

      assert reload(connection) == connection
    end

    test "a bad, foreign or expired return is not found, and changes nothing", %{
      conn: conn,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: session
    } do
      expired =
        return_token(pair.secret, connection.public_id, nonce,
          expires_at: DateTime.add(DateTime.utc_now(), -10, :second) |> DateTime.truncate(:second)
        )

      for token <- [
            "x",
            "",
            expired,
            return_token(ed25519_secret(), connection.public_id, nonce)
          ] do
        not_found(fn ->
          conn
          |> ConnectSession.put(session)
          |> get(~p"/integrations/#{connection}?return=#{token}")
        end)
      end

      not_found(fn ->
        conn
        |> ConnectSession.put(session)
        |> get("/integrations/#{connection.public_id}?return[]=x")
      end)

      assert reload(connection) == connection
    end
  end

  describe "the referrer" do
    test "every answer says no-referrer: the redirect, after a return or not, the 403 and the 404",
         %{
           conn: conn,
           scope: scope,
           adapter: adapter,
           pair: pair,
           connection: connection,
           nonce: nonce,
           session: session
         } do
      no_referrer = ["no-referrer"]

      led = get(conn, ~p"/integrations/#{connection}")
      assert redirected_to(led) == page(scope, adapter)
      assert get_resp_header(led, "referrer-policy") == no_referrer

      token = return_token(pair.secret, connection.public_id, nonce)

      refused = get(conn, ~p"/integrations/#{connection}?return=#{token}")
      assert refused.status == 403
      assert get_resp_header(refused, "referrer-policy") == no_referrer

      returned =
        conn
        |> ConnectSession.put(session)
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(returned) == page(scope, adapter)
      assert get_resp_header(returned, "referrer-policy") == no_referrer

      {404, headers, _body} =
        assert_error_sent(:not_found, fn ->
          conn
          |> ConnectSession.put(session)
          |> get(~p"/integrations/#{connection}?return=#{token}")
        end)

      assert {"referrer-policy", "no-referrer"} in headers
    end
  end

  describe "with a return, from an install started at the workspace set-up" do
    test "with no workspace named, leads to the organisation's overview", %{
      conn: conn,
      scope: scope,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: session
    } do
      # The adapter's return link is the one it gives without the back value.
      token = return_token(pair.secret, connection.public_id, nonce)

      conn =
        conn
        |> ConnectSession.put(session, "set-up")
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(conn) == "/#{scope.organisation.slug}"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "is connected."
      assert get_session(conn, "connect_passes") == nil
      assert %Connection{state: :connected} = reload(connection)
    end

    test "with the type picked and no workspace, leads to the organisation's overview", %{
      conn: conn,
      scope: scope,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: session
    } do
      token = return_token(pair.secret, connection.public_id, nonce)
      organisation = scope.organisation.slug

      returned =
        conn
        |> ConnectSession.put(session, "new-workspace:destinations:software")
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(returned) == "/#{organisation}"

      for back <- ["set-up:destinations", "set-up:sources:software"],
          do: assert(ConnectSession.back?(back))

      # A step the install does not start at, or a type that is no domain's, is not kept.
      refute ConnectSession.back?("set-up:model")
      refute ConnectSession.back?("set-up:sources:unknown")
      refute ConnectSession.back?("other:sources")
    end

    test "leads to the step of the workspace the install started at, renamed since", %{
      conn: conn,
      scope: scope,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: session
    } do
      token = return_token(pair.secret, connection.public_id, nonce)
      back = "set-up:destinations:workspace=#{scope.workspace.public_id}"
      assert ConnectSession.back?(back)
      refute ConnectSession.back?("set-up:sources:workspace=../x")
      refute ConnectSession.back?("set-up:sources:workspace=main")

      # Renamed between Install and the return: the return finds it by its public id.
      {:ok, renamed} = Apiary.Organisations.update_workspace(scope, %{"name" => "Payments"})
      assert renamed.slug == "payments"

      returned =
        conn
        |> ConnectSession.put(session, back)
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(returned) ==
               "/#{scope.organisation.slug}/payments/set-up/destinations"
    end

    test "a back value the session may not keep leads to the integration's page", %{
      conn: conn,
      scope: scope,
      adapter: adapter,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: session
    } do
      token = return_token(pair.secret, connection.public_id, nonce)

      conn =
        conn
        |> ConnectSession.put(session, "https://evil.example.com/")
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(conn) == page(scope, adapter)
    end

    test "a pass kept with a workspace's slug, before the public id, is still taken", %{
      conn: conn,
      scope: scope,
      adapter: adapter,
      pair: pair,
      connection: connection,
      nonce: nonce,
      session: {connection_id, session_nonce}
    } do
      token = return_token(pair.secret, connection.public_id, nonce)
      back = "set-up:sources:workspace=#{scope.workspace.slug}"

      conn =
        conn
        |> put_session("connect_passes", [[connection_id, session_nonce, back]])
        |> get(~p"/integrations/#{connection}?return=#{token}")

      assert redirected_to(conn) == page(scope, adapter)
      assert Phoenix.Flash.get(conn.assigns.flash, :info)
    end
  end

  describe "the session's nonces" do
    test "keep the latest pass of the last few connections, one each", %{conn: conn} do
      conn = ConnectSession.put(conn, {"ac_0000000000000001", "a"})
      conn = ConnectSession.put(conn, {"ac_0000000000000001", "b"})
      assert ConnectSession.fetch(conn, "ac_0000000000000001") == "b"

      conn =
        Enum.reduce(2..(ConnectSession.kept() + 1), conn, fn n, conn ->
          ConnectSession.put(conn, {"ac_000000000000000#{n}", "n#{n}"})
        end)

      assert ConnectSession.fetch(conn, "ac_0000000000000001") == nil
      assert ConnectSession.fetch(conn, "ac_0000000000000002") == "n2"
      assert length(get_session(conn, "connect_passes")) == ConnectSession.kept()

      conn = ConnectSession.drop(conn, "ac_0000000000000002")
      assert ConnectSession.fetch(conn, "ac_0000000000000002") == nil
      assert ConnectSession.fetch(conn, "ac_0000000000000003") == "n3"
      assert ConnectSession.fetch(conn, nil) == nil

      # A back value beside a nonce is kept only where it is one of backs/0.
      conn = ConnectSession.put(conn, {"ac_0000000000000004", "n4"}, "set-up")
      assert ConnectSession.back(conn, "ac_0000000000000004") == "set-up"
      assert ConnectSession.fetch(conn, "ac_0000000000000004") == "n4"
      conn = ConnectSession.put(conn, {"ac_0000000000000004", "n5"}, "/elsewhere")
      assert ConnectSession.back(conn, "ac_0000000000000004") == nil

      # A back value it no longer takes is dropped, and the nonce beside it kept.
      conn =
        put_session(conn, "connect_passes", [["ac_0000000000000006", "n6", "https://e.example"]])

      assert ConnectSession.fetch(conn, "ac_0000000000000006") == "n6"
      assert ConnectSession.back(conn, "ac_0000000000000006") == nil

      # What the session holds that is not its shape is read as nothing.
      conn = put_session(conn, "connect_passes", %{"ac_0000000000000003" => "n3"})
      assert ConnectSession.fetch(conn, "ac_0000000000000003") == nil
    end
  end

  test "`return` is kept out of the logs" do
    assert Phoenix.Logger.filter_values(%{"return" => "a.b", "connection_id" => "ac_x"}) ==
             %{"return" => "[FILTERED]", "connection_id" => "ac_x"}
  end

  defp ed25519_secret, do: Apiary.AccessKeysFixtures.ed25519_key_pair().secret
end

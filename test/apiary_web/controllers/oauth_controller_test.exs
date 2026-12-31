defmodule ApiaryWeb.OauthControllerTest do
  @moduledoc """
  The addresses that sign a person in to a connected application, and out
  (`ApiaryWeb.OauthController`), request by request. A whole sign-in by a client library of
  the standard is `ApiaryWeb.OauthClientTest`.
  """
  # Not async: connecting an application writes in the instance's organisation, which every
  # test shares, and the limits' numbers are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.ConnectedApplicationsFixtures
  import Apiary.OrganisationsFixtures
  import ExUnit.CaptureLog

  alias Apiary.ConnectedApplications.{Jwt, SigningKey}

  @assertion_type "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"

  setup do: delete_applications()

  defp connected(_ctx) do
    {application, key} = application_with_key_fixture()
    %{application: application, key: key, user: sign_up_fixture().user}
  end

  defp request(application, changes \\ %{}) do
    %{
      "client_id" => application.address,
      "redirect_uri" => application.return_address,
      "response_type" => "code",
      "scope" => "openid email organisations another",
      "state" => "a state & more",
      "nonce" => "a nonce",
      "code_challenge" => sign_in_request().code_challenge,
      "code_challenge_method" => "S256"
    }
    |> Map.merge(changes)
    |> Map.reject(fn {_name, value} -> value == :none end)
  end

  # Where the page sends the person, its query read.
  defp sent_to(conn) do
    [_all, content] =
      Regex.run(~r/http-equiv="refresh" content="0;url=([^"]*)"/, html_response(conn, 200))

    [address, query] = content |> String.replace("&amp;", "&") |> String.split("?", parts: 2)
    {address, URI.decode_query(query)}
  end

  defp proof(ctx, claims \\ %{}) do
    assertion =
      ctx.application
      |> assertion_claims(ApiaryWeb.Endpoint.url())
      |> Map.merge(claims)
      |> sign_es256(ctx.key)

    %{"client_assertion_type" => @assertion_type, "client_assertion" => assertion}
  end

  defp token(ctx, params), do: post(build_conn(), ~p"/oauth/token", Map.merge(proof(ctx), params))

  defp code(ctx, conn), do: signed_in_code(ctx, log_in_user(conn, ctx.user))

  defp signed_in_code(ctx, browser) do
    conn = get(browser, ~p"/oauth/authorize", request(ctx.application))
    {_address, %{"code" => code}} = sent_to(conn)

    %{
      "grant_type" => "authorization_code",
      "code" => code,
      "redirect_uri" => ctx.application.return_address,
      "code_verifier" => code_verifier()
    }
  end

  test "each address is unknown while no application is connected", %{conn: conn} do
    for path <- ["/.well-known/openid-configuration", "/oauth/keys"],
        do: assert_error_sent(404, fn -> get(conn, path) end)

    assert_error_sent 404, fn -> get(conn, "/oauth/authorize") end
    assert_error_sent 404, fn -> post(conn, "/oauth/token") end
    assert_error_sent 404, fn -> post(conn, "/oauth/revoke") end
  end

  describe "the discovery document and the keys" do
    setup :connected

    test "are what the contract says, and may be kept for 5 minutes", %{conn: conn} do
      issuer = ApiaryWeb.Endpoint.url()
      answer = get(conn, ~p"/.well-known/openid-configuration")
      assert get_resp_header(answer, "cache-control") == ["public, max-age=300"]

      assert json_response(answer, 200) == %{
               "issuer" => issuer,
               "authorization_endpoint" => issuer <> "/oauth/authorize",
               "token_endpoint" => issuer <> "/oauth/token",
               "revocation_endpoint" => issuer <> "/oauth/revoke",
               "jwks_uri" => issuer <> "/oauth/keys",
               "response_types_supported" => ["code"],
               "response_modes_supported" => ["query"],
               "grant_types_supported" => ["authorization_code", "refresh_token"],
               "subject_types_supported" => ["public"],
               "id_token_signing_alg_values_supported" => ["RS256"],
               "scopes_supported" => ["openid", "email", "organisations"],
               "claims_supported" =>
                 ~w(iss sub aud exp iat nonce email email_verified organisations),
               "token_endpoint_auth_methods_supported" => ["private_key_jwt"],
               "token_endpoint_auth_signing_alg_values_supported" => ["ES256"],
               "revocation_endpoint_auth_methods_supported" => ["private_key_jwt"],
               "revocation_endpoint_auth_signing_alg_values_supported" => ["ES256"],
               "code_challenge_methods_supported" => ["S256"],
               "request_uri_parameter_supported" => false
             }

      answer =
        conn |> put_req_header("accept", "application/jwk-set+json") |> get(~p"/oauth/keys")

      assert get_resp_header(answer, "cache-control") == ["public, max-age=300"]
      assert json_response(answer, 200) == %{"keys" => [SigningKey.jwk(SigningKey.current())]}
    end
  end

  describe "authorize" do
    setup :connected

    test "sends a signed-in person back with a code, by a page that tells no referrer", ctx do
      conn =
        ctx.conn |> log_in_user(ctx.user) |> get(~p"/oauth/authorize", request(ctx.application))

      assert {address, %{"code" => "qas_" <> _code, "state" => "a state & more"}} = sent_to(conn)
      assert address == ctx.application.return_address
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "keeps the query that the return address has", ctx do
      application =
        application_fixture(%{return_address: "https://books.example.com/in?from=qory"})

      conn = ctx.conn |> log_in_user(ctx.user) |> get(~p"/oauth/authorize", request(application))

      assert {"https://books.example.com/in", %{"from" => "qory", "code" => _code}} =
               sent_to(conn)
    end

    test "has anyone else log in first, and then goes on", ctx do
      path = "/oauth/authorize?" <> URI.encode_query(request(ctx.application))
      conn = get(ctx.conn, path)
      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_session(conn, :user_return_to) == path
    end

    test "answers Not Found for an unknown application and another return address", ctx do
      conn = log_in_user(ctx.conn, ctx.user)

      for {changes, why} <- [
            {%{"client_id" => "https://other.example.com"}, "client_id"},
            {%{"client_id" => ctx.application.address <> "/"}, "client_id"},
            {%{"client_id" => :none}, "client_id"},
            {%{"redirect_uri" => ctx.application.return_address <> "?a=b"}, "redirect_uri"},
            {%{"redirect_uri" => "https://other.example.com"}, "redirect_uri"},
            {%{"redirect_uri" => :none}, "redirect_uri"}
          ] do
        {{404, _headers, body}, log} =
          with_log(fn ->
            assert_error_sent(404, fn ->
              get(conn, ~p"/oauth/authorize", request(ctx.application, changes))
            end)
          end)

        assert body =~ "Not Found"
        refute body =~ "other.example.com"
        assert log =~ why
      end
    end

    test "sends every other error to the application, with its state", ctx do
      # Signed out too: an error needs no log-in.
      for {changes, error} <- [
            {%{"response_type" => "token"}, "unsupported_response_type"},
            {%{"response_type" => :none}, "unsupported_response_type"},
            {%{"scope" => "email"}, "invalid_scope"},
            {%{"scope" => :none}, "invalid_scope"},
            {%{"nonce" => :none}, "invalid_request"},
            {%{"nonce" => String.duplicate("a", 513)}, "invalid_request"},
            {%{"nonce" => "a\0b"}, "invalid_request"},
            {%{"nonce" => ["a"]}, "invalid_request"},
            {%{"code_challenge" => :none}, "invalid_request"},
            {%{"code_challenge" => String.duplicate("a", 42)}, "invalid_request"},
            {%{"code_challenge_method" => "plain"}, "invalid_request"},
            {%{"code_challenge_method" => :none}, "invalid_request"}
          ] do
        {conn, log} =
          with_log(fn ->
            get(ctx.conn, ~p"/oauth/authorize", request(ctx.application, changes))
          end)

        assert sent_to(conn) ==
                 {ctx.application.return_address,
                  %{"error" => error, "state" => "a state & more"}}

        assert log =~ error
      end

      for state <- [:none, "", String.duplicate("a", 513)] do
        conn =
          get(ctx.conn, ~p"/oauth/authorize", request(ctx.application, %{"state" => state}))

        assert {_address, %{"error" => "invalid_request"} = query} = sent_to(conn)
        refute is_map_key(query, "state")
      end
    end

    test "waits in the session's cookie up to 2,048 bytes, as it was sent, and is refused above",
         ctx do
      path = fn state ->
        # Each `%` takes three bytes.
        nonce = String.duplicate("%", 450)
        query = request(ctx.application, %{"state" => state, "nonce" => nonce})
        "/oauth/authorize?" <> URI.encode_query(query)
      end

      state = String.duplicate("a", 2_048 - byte_size(path.("")))
      longest = path.(state)
      assert byte_size(longest) == 2_048

      conn = get(ctx.conn, longest)
      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_session(conn, :user_return_to) == longest

      for conn <- [ctx.conn, log_in_user(ctx.conn, ctx.user)] do
        assert {_address, %{"error" => "invalid_request"}} =
                 conn |> get(path.(state <> "a")) |> sent_to()
      end
    end

    test "is limited per client", ctx do
      limit(:application_page_client)
      _first = get(ctx.conn, ~p"/oauth/authorize", request(ctx.application))
      conn = get(ctx.conn, ~p"/oauth/authorize", request(ctx.application))
      assert text_response(conn, 429) == ApiaryWeb.AttemptLimits.message()
    end
  end

  describe "token" do
    setup :connected

    test "answers a code and then a refresh token", ctx do
      conn = token(ctx, code(ctx, ctx.conn))
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      answer = json_response(conn, 200)

      assert %{
               "token_type" => "Bearer",
               "expires_in" => 300,
               "scope" => "openid email organisations",
               "access_token" => access_token,
               "id_token" => id_token,
               "refresh_token" => refresh_token
             } = answer

      assert {:ok, %{"nonce" => "a nonce"}} = Jwt.claims(id_token)

      refresh = %{"grant_type" => "refresh_token", "refresh_token" => refresh_token}
      assert %{"refresh_token" => "qas_" <> _next} = json_response(token(ctx, refresh), 200)
      refute ctx |> token(refresh) |> json_response(200) |> is_map_key("refresh_token")

      # The access token opens nothing.
      for path <- ["/v1/runs", "/v1/variables"] do
        conn = build_conn() |> put_req_header("authorization", "Bearer #{access_token}")
        assert get(conn, path).status == 401
      end
    end

    test "refuses whoever does not prove to be the application", ctx do
      code = code(ctx, ctx.conn)
      {other, key} = application_with_key_fixture()

      for params <- [
            %{},
            proof(ctx) |> Map.delete("client_assertion_type"),
            proof(ctx) |> Map.delete("client_assertion")
          ] do
        {conn, log} =
          with_log(fn -> post(build_conn(), ~p"/oauth/token", Map.merge(code, params)) end)

        assert json_response(conn, 401) == %{"error" => "invalid_client"}
        assert log =~ "did not prove itself"
        refute log =~ "application="
      end

      # Whoever names a connected application is refused with its id in the log.
      for params <- [
            proof(%{ctx | key: key}),
            proof(ctx, %{"aud" => ApiaryWeb.Endpoint.url() <> "/oauth/token"}),
            Map.put(proof(ctx), "client_id", other.address)
          ] do
        {conn, log} =
          with_log(fn -> post(build_conn(), ~p"/oauth/token", Map.merge(code, params)) end)

        assert json_response(conn, 401) == %{"error" => "invalid_client"}
        assert log =~ "did not prove itself"
      end

      # Nothing of the code was spent.
      used = proof(ctx) |> Map.put("client_id", ctx.application.address)
      assert build_conn() |> post(~p"/oauth/token", Map.merge(code, used)) |> json_response(200)

      conn = post(build_conn(), ~p"/oauth/token", Map.merge(code, used))
      assert json_response(conn, 401) == %{"error" => "invalid_client"}
    end

    test "refuses a grant it does not know, a request without its parts and a used code", ctx do
      code = code(ctx, ctx.conn)

      for {params, error} <- [
            {%{"grant_type" => "client_credentials"}, "unsupported_grant_type"},
            {%{}, "invalid_request"},
            {%{"grant_type" => "refresh_token"}, "invalid_request"},
            {Map.delete(code, "code"), "invalid_request"},
            {Map.delete(code, "code_verifier"), "invalid_grant"},
            {code, "invalid_grant"}
          ] do
        conn = token(ctx, params)
        assert json_response(conn, 400) == %{"error" => error}
      end
    end

    @tag :capture_log
    test "limits the requests whose proof fails per client, and no other", ctx do
      limit(:application_token_client)
      false_proof = proof(ctx, %{"aud" => "https://other.example.com"})

      conn = post(build_conn(), ~p"/oauth/token", false_proof)
      assert json_response(conn, 401) == %{"error" => "invalid_client"}

      conn = post(build_conn(), ~p"/oauth/token", false_proof)
      assert json_response(conn, 429) == %{"error" => "temporarily_unavailable"}
      assert [_seconds] = get_resp_header(conn, "retry-after")

      # The client's bucket is empty now: a code and a refresh are answered all the same.
      assert %{"refresh_token" => token} =
               ctx |> token(code(ctx, ctx.conn)) |> json_response(200)

      refresh = %{"grant_type" => "refresh_token", "refresh_token" => token}
      assert %{"id_token" => _id_token} = ctx |> token(refresh) |> json_response(200)
    end
  end

  describe "revoke" do
    setup :connected

    defp revoke(ctx, params),
      do: post(build_conn(), ~p"/oauth/revoke", Map.merge(proof(ctx), params))

    # A person signed in here and in the application: their browser, its session's topic and
    # the refresh token.
    defp signed_in(ctx) do
      browser = log_in_user(ctx.conn, ctx.user)

      %{"refresh_token" => token} =
        ctx |> token(signed_in_code(ctx, browser)) |> json_response(200)

      topic = "users_sessions:" <> Base.url_encode64(get_session(browser, :user_token))
      ApiaryWeb.Endpoint.subscribe(topic)
      %{browser: browser, token: token, topic: topic}
    end

    defp signed_in?(browser), do: get(browser, ~p"/users/settings").status == 200

    test "logs the person out and closes their open pages, in this browser alone", ctx do
      %{browser: browser, token: token, topic: topic} = signed_in(ctx)
      elsewhere = log_in_user(build_conn(), ctx.user)
      assert signed_in?(browser)

      conn = revoke(ctx, %{"token" => token, "token_type_hint" => "access_token"})
      assert response(conn, 200) == ""
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}
      refute signed_in?(browser)
      assert signed_in?(elsewhere)
    end

    test "answers a token that ends nothing the same", ctx do
      %{browser: browser, token: token, topic: topic} = signed_in(ctx)
      {other, key} = application_with_key_fixture()

      for {ctx, token} <- [{%{ctx | application: other, key: key}, token}, {ctx, "another"}],
          do: assert(ctx |> revoke(%{"token" => token}) |> response(200) == "")

      refute_received %Phoenix.Socket.Broadcast{topic: ^topic}
      assert signed_in?(browser)
    end

    test "refuses a request without a token that is text", ctx do
      for params <- [%{}, %{"token" => ["a"]}, %{"token" => %{"a" => "b"}}] do
        conn = revoke(ctx, params)
        assert json_response(conn, 400) == %{"error" => "invalid_request"}
        assert get_resp_header(conn, "cache-control") == ["no-store"]
      end
    end

    @tag :capture_log
    test "refuses a false proof, which ends nothing, and limits it with the token's", ctx do
      %{browser: browser, token: token} = signed_in(ctx)
      limit(:application_token_client)

      false_proof =
        ctx |> proof(%{"aud" => "https://other.example.com"}) |> Map.put("token", token)

      conn = post(build_conn(), ~p"/oauth/revoke", false_proof)
      assert json_response(conn, 401) == %{"error" => "invalid_client"}

      for path <- [~p"/oauth/revoke", ~p"/oauth/token"] do
        conn = post(build_conn(), path, false_proof)
        assert json_response(conn, 429) == %{"error" => "temporarily_unavailable"}
        assert [_seconds] = get_resp_header(conn, "retry-after")
      end

      assert signed_in?(browser)
      # The client's bucket is empty now: a proven request is answered all the same.
      assert ctx |> revoke(%{"token" => token}) |> response(200) == ""
      refute signed_in?(browser)
    end
  end

  test "what the application proves itself with is in no log line" do
    filtered = Phoenix.Logger.filter_values(%{"client_assertion" => "a", "refresh_token" => "b"})
    assert filtered == %{"client_assertion" => "[FILTERED]", "refresh_token" => "[FILTERED]"}
  end

  # One request at once for the test, from a client no other test is.
  defp limit(bucket) do
    config = Application.get_env(:apiary, ApiaryWeb.AttemptLimits)

    Application.put_env(
      :apiary,
      ApiaryWeb.AttemptLimits,
      Keyword.put(config, bucket, rate: 0.001, burst: 1)
    )

    on_exit(fn ->
      Application.put_env(:apiary, ApiaryWeb.AttemptLimits, config)
      :ets.delete_all_objects(Apiary.Runs.RateLimit)
    end)
  end
end

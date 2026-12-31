defmodule ApiaryWeb.OauthClientTest do
  @moduledoc """
  A whole sign-in to a connected application by a client library of OpenID Connect
  (`Oidcc`), which reads the discovery document and the keys, proves the application, checks
  the token's signature and claims, refreshes it and logs the person out, as
  docs/contract/sign-in.md says an application does.
  """
  # Not async: connecting an application writes in the instance's organisation, which every
  # test shares.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.AccountsFixtures, only: [valid_user_password: 0, set_password: 1]
  import Apiary.ConnectedApplicationsFixtures
  import Apiary.OrganisationsFixtures
  import ExUnit.CaptureLog

  alias Apiary.{Accounts, ConnectedApplications, Organisations}

  defmodule InProcess do
    @moduledoc false
    # The library's requests, answered by the endpoint in the test's process.
    @behaviour :oidcc_http_adapter

    import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5]

    @impl true
    def request(method, request, _http_options, _request_options, _config) do
      {url, headers, type, body} =
        case request do
          {url, headers} -> {url, headers, nil, nil}
          {url, headers, type, body} -> {url, headers, to_string(type), IO.iodata_to_binary(body)}
        end

      headers =
        for {name, value} <- headers,
            do: {String.downcase(to_string(name)), IO.iodata_to_binary(value)}

      conn = %{build_conn() | req_headers: headers}
      conn = if type, do: Plug.Conn.put_req_header(conn, "content-type", type), else: conn
      conn = dispatch(conn, ApiaryWeb.Endpoint, method, URI.parse(to_string(url)).path, body)

      headers = for {name, value} <- conn.resp_headers, do: {to_charlist(name), value}
      {:ok, {{~c"HTTP/1.1", conn.status, ~c""}, headers, conn.resp_body}}
    end
  end

  @request_opts %{http_adapter: {InProcess, %{}}}

  setup do
    {application, key} = application_with_key_fixture()
    fixture = sign_up_fixture()
    Map.merge(fixture, %{application: application, client: client(application, key)})
  end

  # The application's side: the library, set up from the instance's address, the
  # application's address and its key.
  defp client(application, key) do
    opts = %{request_opts: @request_opts, quirks: %{allow_unsafe_http: true}}

    {:ok, {configuration, _expiry}} =
      Oidcc.ProviderConfiguration.load_configuration(ApiaryWeb.Endpoint.url(), opts)

    {:ok, {jwks, _expiry}} = Oidcc.ProviderConfiguration.load_jwks(configuration.jwks_uri, opts)

    Oidcc.ClientContext.from_manual(configuration, jwks, application.address, "none", %{
      client_jwks: JOSE.JWK.from_map(key)
    })
  end

  # The person's browser goes to authorize, and comes back with a code.
  defp start(ctx) do
    {:ok, url} =
      Oidcc.Authorization.create_redirect_url(ctx.client, %{
        redirect_uri: ctx.application.return_address,
        scopes: ["openid", "email", "organisations"],
        state: "a state",
        nonce: "a nonce",
        pkce_verifier: code_verifier()
      })

    %{path: path, query: query} = url |> IO.iodata_to_binary() |> URI.parse()
    path <> "?" <> query
  end

  defp code(conn, application) do
    [_all, content] =
      Regex.run(~r/http-equiv="refresh" content="0;url=([^"]*)"/, html_response(conn, 200))

    [address, query] = content |> String.replace("&amp;", "&") |> String.split("?")
    assert address == application.return_address
    assert %{"state" => "a state", "code" => code} = URI.decode_query(query)
    code
  end

  defp retrieve(ctx, code) do
    Oidcc.Token.retrieve(code, ctx.client, %{
      redirect_uri: ctx.application.return_address,
      nonce: "a nonce",
      pkce_verifier: code_verifier(),
      request_opts: @request_opts
    })
  end

  defp refresh(ctx, token) do
    Oidcc.Token.refresh(token.refresh.token, ctx.client, %{
      expected_subject: ctx.user.id,
      request_opts: @request_opts
    })
  end

  # The library has no call for it: the request is made of what the library read of the
  # discovery document and of its proof.
  defp log_out(ctx, token) do
    configuration = ctx.client.provider_configuration

    {:ok, {form, headers}, :private_key_jwt} =
      :oidcc_auth_util.add_client_authentication(
        [{"token", token.refresh.token}, {"token_type_hint", "refresh_token"}],
        [],
        configuration.revocation_endpoint_auth_methods_supported,
        configuration.revocation_endpoint_auth_signing_alg_values_supported,
        %{},
        Oidcc.ClientContext.struct_to_record(ctx.client)
      )

    {:ok, {{_version, status, _reason}, _headers, body}} =
      InProcess.request(
        :post,
        {configuration.revocation_endpoint, headers, ~c"application/x-www-form-urlencoded",
         :uri_string.compose_query(form)},
        [],
        [],
        %{}
      )

    {status, body}
  end

  # A person signed in here, and in the application: the browser and the token.
  defp signed_in(ctx) do
    browser = ctx.conn |> log_in_user(ctx.user) |> get(start(ctx))
    {:ok, token} = retrieve(ctx, code(browser, ctx.application))
    %{browser: browser, token: token}
  end

  defp refused(fun) do
    {result, _log} = with_log(fun)
    assert {:error, {:http_error, 400, %{"error" => "invalid_grant"}}} = result
  end

  test "a person who is signed in goes straight back, and the token is checked", ctx do
    %{token: token} = signed_in(ctx)

    assert %{"sub" => sub, "email" => email, "organisations" => [%{"id" => id}]} =
             token.id.claims

    assert {sub, email, id} == {ctx.user.id, ctx.user.email, ctx.organisation.id}

    assert {:ok, next} = refresh(ctx, token)
    assert next.id.claims["sub"] == ctx.user.id
    assert next.refresh.token != token.refresh.token
  end

  test "a person who is signed out logs in first", ctx do
    user = set_password(ctx.user)
    conn = get(ctx.conn, start(ctx))
    assert redirected_to(conn) == ~p"/users/log-in"

    conn =
      post(conn, ~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => valid_user_password()}
      })

    # The log-in goes on to the page the person came to.
    conn = get(conn, redirected_to(conn))
    assert {:ok, token} = retrieve(ctx, code(conn, ctx.application))
    assert token.id.claims["sub"] == user.id
  end

  test "a suspended membership is out of the next token", ctx do
    %{scope: other} = sign_up_fixture()
    %{membership: membership} = join_fixture(other, ctx.user)
    %{token: token} = signed_in(ctx)
    assert length(token.id.claims["organisations"]) == 2

    {:ok, _suspended} = Organisations.suspend_member(other, membership.id)
    assert {:ok, token} = refresh(ctx, token)
    assert [%{"id" => id}] = token.id.claims["organisations"]
    assert id == ctx.organisation.id
  end

  test "logging out ends it, also after the session's token was replaced", ctx do
    %{browser: browser, token: token} = signed_in(ctx)
    old = get_session(browser, :user_token)
    Apiary.AccountsFixtures.offset_user_token(old, -8, :day)

    browser = get(browser, start(ctx))
    assert get_session(browser, :user_token) != old
    assert {:ok, token} = refresh(ctx, token)

    delete(browser, ~p"/users/log-out")
    refused(fn -> refresh(ctx, token) end)
  end

  test "logging out in an application ends it in every application", ctx do
    %{browser: browser, token: token} = signed_in(ctx)
    {application, key} = application_with_key_fixture()
    other = %{ctx | application: application, client: client(application, key)}
    {:ok, other_token} = retrieve(other, code(get(browser, start(other)), application))
    assert {:ok, other_token} = refresh(other, other_token)

    assert log_out(ctx, token) == {200, ""}
    refused(fn -> refresh(ctx, token) end)
    refused(fn -> refresh(other, other_token) end)

    # The person's next page is the log-in page.
    assert browser |> get(~p"/users/settings") |> redirected_to() == ~p"/users/log-in"
  end

  test "a changed password ends it", ctx do
    %{token: token} = signed_in(ctx)
    {:ok, _changed} = Accounts.update_user_password(ctx.user, %{password: "another password!"})
    refused(fn -> refresh(ctx, token) end)
  end

  test "a removed application gets nothing more", ctx do
    %{token: token} = signed_in(ctx)
    # Another one is connected, so the addresses are still there.
    application_fixture()
    {:ok, _removed} = ConnectedApplications.delete(instance_admin_scope(), ctx.application)

    {result, _log} = with_log(fn -> refresh(ctx, token) end)
    assert {:error, {:http_error, 401, %{"error" => "invalid_client"}}} = result
  end
end

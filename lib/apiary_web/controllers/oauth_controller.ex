defmodule ApiaryWeb.OauthController do
  @moduledoc """
  Signing in to a connected application (`Apiary.ConnectedApplications`), the part of
  OpenID Connect that docs/contract/sign-in.md describes:

    * `configuration/2`, `GET /.well-known/openid-configuration`: what the instance speaks;
    * `keys/2`, `GET /oauth/keys`: the public keys that check what it signs;
    * `authorize/2`, `GET /oauth/authorize`: where the application sends a person. Whoever is
      signed in goes back at once with a code; anyone else logs in first;
    * `token/2`, `POST /oauth/token`: where the application proves itself and gets the token
      about the person;
    * `revoke/2`, `POST /oauth/revoke`: where the application logs the person out.

  While no application is connected, each is a path the instance does not know.

  A request to `authorize/2` with an unknown application or another return address than the
  stored one is answered "Not Found", and nobody is sent to the address it had. The reason
  of each refusal is in the log, with the application's id where the request names one.
  """
  use ApiaryWeb, :controller

  require Logger

  alias Apiary.{Accounts, ConnectedApplications}
  alias Apiary.ConnectedApplications.{Application, Assertion, IdToken, SigningKey}
  alias ApiaryWeb.{AttemptLimits, Origin, SendOn, UserAuth}

  @scopes ~w(openid email organisations)
  @grants ~w(authorization_code refresh_token)
  # The page's path and query, as they were sent: they wait in the session's cookie, of at
  # most 4 KB, while the person logs in.
  @max_path 2_048
  @assertion_type "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"

  plug :json_errors when action != :authorize
  plug :no_store when action in [:token, :revoke]
  plug :connected

  @doc "configuration/2 is the discovery document."
  def configuration(conn, _params) do
    issuer = ApiaryWeb.Endpoint.url()

    conn
    |> cacheable()
    |> json(
      Jason.OrderedObject.new(
        issuer: issuer,
        authorization_endpoint: issuer <> "/oauth/authorize",
        token_endpoint: issuer <> "/oauth/token",
        revocation_endpoint: issuer <> "/oauth/revoke",
        jwks_uri: issuer <> "/oauth/keys",
        response_types_supported: ["code"],
        response_modes_supported: ["query"],
        grant_types_supported: @grants,
        subject_types_supported: ["public"],
        id_token_signing_alg_values_supported: ["RS256"],
        scopes_supported: @scopes,
        claims_supported: ~w(iss sub aud exp iat nonce email email_verified organisations),
        token_endpoint_auth_methods_supported: ["private_key_jwt"],
        token_endpoint_auth_signing_alg_values_supported: ["ES256"],
        revocation_endpoint_auth_methods_supported: ["private_key_jwt"],
        revocation_endpoint_auth_signing_alg_values_supported: ["ES256"],
        code_challenge_methods_supported: ["S256"],
        request_uri_parameter_supported: false
      )
    )
  end

  @doc "keys/2 is the public keys, the newest first."
  def keys(conn, _params) do
    conn |> cacheable() |> json(%{keys: Enum.map(SigningKey.list(), &SigningKey.jwk/1)})
  end

  @doc "authorize/2 sends a signed-in person back to the application, and anyone else to log in."
  def authorize(conn, params) do
    with :ok <- AttemptLimits.application_page(client(conn)),
         {:ok, application} <- application(params),
         {:ok, request} <- request(conn, params) do
      case Accounts.get_session(get_session(conn, :user_token) || "") do
        nil ->
          UserAuth.require_authenticated_user(conn, [])

        %{session_id: session_id} ->
          code = ConnectedApplications.authorize(application, session_id, request)
          back(conn, application, code: code, state: params["state"])
      end
    else
      :limited ->
        conn |> put_status(429) |> text(AttemptLimits.message())

      {:unknown, why} ->
        Logger.warning("a sign-in to a connected application is not found: #{why}")
        raise ApiaryWeb.NotFound

      {:error, error} ->
        {:ok, application} = application(params)

        Logger.warning(
          "a sign-in to a connected application is refused: #{error}, " <>
            "application=#{application.id}"
        )

        back(conn, application, [error: error] ++ state(params))
    end
  end

  @doc "token/2 is the token about the person, for a code or a refresh token."
  def token(conn, params) do
    with {:ok, application} <- proven(params),
         {:ok, answer} <- answer(application, params) do
      json(conn, body(answer))
    else
      {:error, error} -> refused(conn, error)
    end
  end

  @doc """
  revoke/2 logs the person of a refresh token out, here and so in every application, and
  closes their open pages. A token that ends nothing gets the same answer.
  """
  def revoke(conn, params) do
    with {:ok, application} <- proven(params),
         {:ok, token} <- refresh_token(params) do
      application |> ConnectedApplications.log_out(token) |> UserAuth.disconnect_sessions()
      send_resp(conn, 200, "")
    else
      {:error, error} -> refused(conn, error)
    end
  end

  # Only a request whose proof failed counts towards the limit.
  defp refused(conn, "invalid_client") do
    case AttemptLimits.application_token_wait(client(conn)) do
      :ok ->
        conn |> put_status(401) |> json(%{error: "invalid_client"})

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", "#{seconds}")
        |> put_status(429)
        |> json(%{error: "temporarily_unavailable"})
    end
  end

  defp refused(conn, error), do: conn |> put_status(400) |> json(%{error: error})

  ## The request to authorize

  # The application and its return address, before anything goes back to one.
  defp application(params) do
    case Application.by_client_id(params["client_id"]) do
      nil ->
        {:unknown, "no application has the client_id"}

      %Application{return_address: address} = application ->
        if params["redirect_uri"] == address,
          do: {:ok, application},
          else: {:unknown, "another redirect_uri, application=#{application.id}"}
    end
  end

  defp request(conn, params) do
    scopes = scopes(params["scope"])

    cond do
      params["response_type"] != "code" ->
        {:error, "unsupported_response_type"}

      "openid" not in scopes ->
        {:error, "invalid_scope"}

      byte_size(current_path(conn)) > @max_path or
          not (text?(params["state"]) and text?(params["nonce"]) and challenge?(params)) ->
        {:error, "invalid_request"}

      true ->
        {:ok, %{scopes: scopes, nonce: params["nonce"], code_challenge: params["code_challenge"]}}
    end
  end

  defp scopes(scope) when is_binary(scope) do
    asked = String.split(scope, " ")
    Enum.filter(@scopes, &(&1 in asked))
  end

  defp scopes(_none), do: []

  # At most 512 printable ASCII characters.
  defp text?(value), do: is_binary(value) and value =~ ~r/\A[\x20-\x7e]{1,512}\z/

  defp challenge?(params) do
    challenge = params["code_challenge"]

    params["code_challenge_method"] == "S256" and is_binary(challenge) and
      challenge =~ ~r/\A[A-Za-z0-9_-]{43}\z/
  end

  defp state(params), do: if(text?(params["state"]), do: [state: params["state"]], else: [])

  # The return address as stored, with `query` after what it has.
  defp back(conn, %Application{return_address: address}, query) do
    joint = if String.contains?(address, "?"), do: "&", else: "?"
    SendOn.send_on(conn, address <> joint <> URI.encode_query(query))
  end

  ## The application's requests

  defp proven(params) do
    case params["client_assertion_type"] == @assertion_type &&
           Assertion.prove(
             params["client_assertion"],
             ApiaryWeb.Endpoint.url(),
             DateTime.utc_now()
           ) do
      {:ok, application} ->
        if params["client_id"] in [nil, Application.client_id(application)],
          do: {:ok, application},
          else: unproven("another client_id", application)

      {:error, reason, application} ->
        unproven(reason, application)

      false ->
        unproven("no client_assertion_type", nil)
    end
  end

  defp unproven(reason, application) do
    named = if application, do: ", application=#{application.id}"
    Logger.warning("a connected application did not prove itself: #{reason}#{named}")
    {:error, "invalid_client"}
  end

  defp refresh_token(%{"token" => token}) when is_binary(token), do: {:ok, token}
  defp refresh_token(_params), do: {:error, "invalid_request"}

  defp answer(application, %{"grant_type" => "authorization_code", "code" => code} = params) do
    granted(
      ConnectedApplications.exchange(application, code, %{
        return_address: params["redirect_uri"],
        code_verifier: params["code_verifier"]
      })
    )
  end

  defp answer(application, %{"grant_type" => "refresh_token", "refresh_token" => token}),
    do: granted(ConnectedApplications.refresh(application, token))

  defp answer(_application, %{"grant_type" => grant})
       when is_binary(grant) and grant not in @grants,
       do: {:error, "unsupported_grant_type"}

  defp answer(_application, _params), do: {:error, "invalid_request"}

  defp granted({:ok, answer}), do: {:ok, answer}
  defp granted({:error, :refused}), do: {:error, "invalid_grant"}

  # The standard has an access token in every answer. This one is random, kept nowhere, and
  # opens nothing.
  defp body(answer) do
    body = %{
      access_token: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false),
      token_type: "Bearer",
      expires_in: IdToken.lifetime(),
      scope: Enum.join(answer.scopes, " "),
      id_token: answer.id_token
    }

    if answer.refresh_token,
      do: Map.put(body, :refresh_token, answer.refresh_token),
      else: body
  end

  ## The plugs

  # An application may accept other types than JSON alone: no `accepts` refuses it.
  defp json_errors(conn, _opts), do: put_format(conn, "json")

  defp no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "no-store")

  defp connected(conn, _opts) do
    if ConnectedApplications.any?(), do: conn, else: raise(ApiaryWeb.NotFound)
  end

  defp cacheable(conn), do: put_resp_header(conn, "cache-control", "public, max-age=300")

  defp client(conn), do: Origin.from_conn(conn).remote_ip
end

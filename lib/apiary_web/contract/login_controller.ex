defmodule ApiaryWeb.Contract.LoginController do
  @moduledoc false
  # The log-in from the terminal, with the feature `member_sessions`: `POST /v1/login/code`
  # asks for a code by email, and `POST /v1/login` logs in with the password or that code,
  # in the shapes of the member contract (`member/v1`: login-code.schema.json and
  # login.schema.json, and their answers). `qory` has no key yet, so both are unsigned, as
  # their answers are; the enrolment that follows, with the code of the 201, makes the key
  # (`Apiary.AccessKeys.create_login_code/3`).
  #
  # The refusals, in order: the 404 of a path that does not exist where the feature is off
  # (`ApiaryWeb.Features.Routes`); 413 over 8 KiB (`ApiaryWeb.Contract.RawBody`); 415; 400
  # `invalid_request` for a body of the wrong form, a member given twice included; 409
  # `no_mail`, of the request for a code alone, whatever the address; 429 with
  # `Retry-After`; 401, of the log-in alone and one answer whatever the reason, a text that
  # can be no address or no code included. A failure of the server is 503 `unavailable`.
  #
  # The limits are the log-in page's, in the same buckets (`ApiaryWeb.AttemptLimits`),
  # counted before anything is looked up. Both calls spend the client's bucket. A log-in
  # with a password spends the address's too; one with a code does not, so who tries
  # passwords for an address does not shut out the code sent to it, which has 5 tries of
  # its attempt. The request for a code spends the address's of the log-in link.
  #
  # The request for a code is answered before the address is looked up: the lookup, the
  # code and the email follow in a task, so neither the answer nor its time says whether
  # the address has an account. A log-in with a password costs the same for an address
  # with none (`Apiary.Accounts.User.valid_password?/2`).
  #
  # Nothing here logs the address, the password, the attempt or a code: the body is read
  # raw, taken off the conn before anything can fail, and of an exception the class alone is
  # logged.
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :member_sessions

  require Logger

  alias Apiary.{Accounts, SigningKey}
  alias Apiary.Accounts.User
  alias Apiary.Adapters.Wire
  alias Apiary.Contract.{Ed25519, Enrolment}
  alias ApiaryWeb.{AttemptLimits, UserAuth}

  # The form of `name` in the enrolment (`Apiary.Contract.Enrolment`).
  @computer ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/

  def code(conn, _params) do
    answered(conn, fn conn, body ->
      with {:ok, email} <- code_request(body),
           :ok <- if(Apiary.Mail.configured?(), do: :ok, else: {:refuse, 409, "no_mail"}),
           :ok <- AttemptLimits.password_log_in_wait(nil, client(conn)),
           :ok <- AttemptLimits.link_request_wait(email, client(conn)) do
        attempt = :crypto.strong_rand_bytes(32)
        conn = json(conn, %{version: 1, attempt: Ed25519.encode(attempt)})
        email_code(email, attempt)
        conn
      end
    end)
  end

  def create(conn, _params) do
    answered(conn, fn conn, body ->
      with {:ok, email, computer, proof} <- login(body),
           :ok <- AttemptLimits.password_log_in_wait(limited_address(email, proof), client(conn)),
           {:ok, code, user} <- log_in(email, computer, proof) do
        conn
        |> put_status(201)
        |> json(%{
          version: 1,
          enrolment_code: Enrolment.issued_code(code, SigningKey.fingerprint()),
          member: User.short_name(user.email)
        })
      end
    end)
  end

  # The address whose password limit the log-in spends: none for a code.
  defp limited_address(email, {:password, _password}), do: email
  defp limited_address(_email, {:code, _attempt, _code}), do: nil

  defp log_in(email, computer, {:password, password}),
    do: Accounts.log_in_from_terminal(email, password, computer)

  defp log_in(email, computer, {:code, attempt, code}) do
    with {:ok, code, user, ended} <-
           Accounts.log_in_from_terminal(email, attempt, code, computer) do
      UserAuth.disconnect_sessions(ended)
      {:ok, code, user}
    end
  end

  # The answer is sent already: what happens here, the terminal does not learn.
  defp email_code(email, attempt) do
    quietly(fn ->
      Task.Supervisor.start_child(Apiary.Runs.TaskSupervisor, fn ->
        quietly(fn -> Accounts.deliver_login_code(email, attempt) end)
      end)
    end)
  end

  # `answer` is given the conn without its body, and the body as read; it returns the
  # answered conn or a refusal.
  defp answered(conn, answer) do
    raw = conn.assigns[:raw_body]

    conn =
      conn |> assign(:raw_body, nil) |> put_resp_header("cache-control", "no-store")

    with :ok <- content_type(conn),
         {:ok, body} <- Wire.decode(raw) do
      quietly(fn -> answer.(conn, body) end)
    end
    |> case do
      %Plug.Conn{} = conn -> conn
      {:refuse, status, code} -> refuse(conn, status, code)
      :error -> refuse(conn, 400, "invalid_request")
      {:error, seconds} when is_integer(seconds) -> rate_limited(conn, seconds)
      {:error, :unauthorized} -> refuse(conn, 401, "unauthorized")
    end
  end

  # The class alone: a message or a stack trace can contain the password or the code.
  defp quietly(fun) do
    fun.()
  rescue
    exception ->
      Logger.error("a log-in from the terminal failed: #{inspect(exception.__struct__)}")
      {:refuse, 503, "unavailable"}
  catch
    kind, _reason ->
      Logger.error("a log-in from the terminal failed: #{kind}")
      {:refuse, 503, "unavailable"}
  end

  defp content_type(conn) do
    with [value] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _parameters} <- Plug.Conn.Utils.media_type(value) do
      :ok
    else
      _other -> {:refuse, 415, "unsupported_media_type"}
    end
  end

  # The bodies as the contract has them, a member it does not define ignored. What a
  # person typed is only counted, in characters: whether it is an address or a code is the
  # log-in's to say, with a 401.
  defp code_request(%{"version" => 1, "email" => email}),
    do: if(text?(email, 160), do: {:ok, email}, else: :error)

  defp code_request(_body), do: :error

  defp login(%{"version" => 1, "email" => email, "computer" => computer} = body) do
    with true <- text?(email, 160) and is_binary(computer) and computer =~ @computer,
         {:ok, proof} <- proof(body) do
      {:ok, email, computer, proof}
    else
      _refused -> :error
    end
  end

  defp login(_body), do: :error

  defp proof(%{"password" => _password, "attempt" => _attempt}), do: :error
  defp proof(%{"password" => _password, "code" => _code}), do: :error

  defp proof(%{"password" => password}),
    do: if(text?(password, 1024), do: {:ok, {:password, password}}, else: :error)

  defp proof(%{"attempt" => attempt, "code" => code}) when is_binary(attempt) do
    with true <- text?(code, 64), {:ok, attempt} <- Ed25519.decode(attempt, 32) do
      {:ok, {:code, attempt, code}}
    else
      _refused -> :error
    end
  end

  defp proof(_body), do: :error

  # Characters are code points, as JSON Schema counts them.
  defp text?(value, max),
    do: is_binary(value) and value != "" and length(String.codepoints(value)) <= max

  defp client(conn), do: ApiaryWeb.Origin.from_conn(conn).remote_ip

  defp rate_limited(conn, seconds) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> refuse(429, "rate_limited")
  end

  defp refuse(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end

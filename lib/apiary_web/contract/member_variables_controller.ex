defmodule ApiaryWeb.Contract.MemberVariablesController do
  @moduledoc """
  A person's set and unset of a variable or a secret, from `qory` on their computer: a
  signed `POST /v1/variables/<name>?scope=<scope>` and
  `POST /v1/variables/<name>/unset?scope=<scope>`, under the person's member key, in the
  shape of the diagnostics contract (`priv/contract/diagnostics/v1/variable-set.schema.json`,
  `variable-unset.schema.json`, and their refusal, `variables-refusal.schema.json`). The
  request is reached only through `ApiaryWeb.Contract.SignedRequest` with
  `kinds: [:member]`, so every other kind of key is `401`, and its answer is signed but a
  `401`. The body is kept raw (`ApiaryWeb.Contract.RawBody`): the signature covers it
  before anything parses it, and no value reaches the request's parameters.

  In order:

    1. the body is read strictly, a member twice refused at any depth
       (Apiary.Adapters.Wire.decode/1), and its `time` read as the contract writes it:
       `400` `invalid_request` for a body that is no such object or has no such time;
    2. a `time` more than 300 seconds from the contract's clock, either way, or a request
       whose signature was accepted before (Apiary.Adapters.SeenRequests, keyed on the
       64 decoded signature bytes), is `401`, unsigned; otherwise the key's use is recorded;
    3. the query, read as the variable list reads it (`Apiary.VariablesApi.parse_scope/1`):
       `400` `invalid_request` with `parameter`;
    4. a `<name>` that breaks the name rule, and a body that breaks its schema: `400`
       `invalid_request`, without `parameter`;
    5. the write, as the key's person (`Apiary.VariablesApi.member_scope/3`, `set/4`,
       `unset/3`): `404` `not_found` for a place that does not exist or that the person
       does not reach, and for an unset of a name the place does not set; `403`
       `forbidden` for a person whose role may not write; `422` `not_saved` with `field`
       and `message`, the sentence the page shows beside the field, and for a secret with
       several values, which a set does not change (a secret with one value is set and
       keeps its value id); `409` `in_use` for a secret in use; `503` `unavailable` for stored secrets the instance cannot read or
       a write that fails.

  Success is `204`, with no body. No answer carries a value, and nothing here logs the
  body, the query, the name or a value. Where the `secrets` feature is off, a verified
  request is `404` `not_found`, signed (`ApiaryWeb.Features`), and any other is the `404`
  of a path that does not exist (`ApiaryWeb.Features.Routes`).
  """
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :secrets

  require Logger

  alias Apiary.{AccessKeys, VariablesApi}
  alias Apiary.Adapters.{SeenRequests, Wire}
  alias Apiary.Contract.Ed25519
  alias ApiaryWeb.Contract.SignedRequest

  @window_seconds 300
  @name ~r/\A[A-Za-z_][A-Za-z0-9_]{0,127}\z/
  @variable_value ~r/\A[^\x00\r\n]{0,4096}\z/u
  @secret_value ~r/\A[^\x00]{1,16384}\z/u

  @doc false
  def set(conn, %{"name" => name}), do: write(conn, :set, name)

  @doc false
  def unset(conn, %{"name" => name}), do: write(conn, :unset, name)

  defp write(conn, action, name) do
    with {:body, {:ok, body}} <- {:body, Wire.decode(conn.assigns.raw_body)},
         {:body, {:ok, time}} <- {:body, Wire.time(body["time"])},
         :ok <- accept(conn, time),
         {:query, {:ok, place}} <- {:query, VariablesApi.parse_scope(conn.query_string)},
         {:body, true} <- {:body, Regex.match?(@name, name)},
         {:body, {:ok, change}} <- {:body, change(action, body)},
         {:ok, scope, level} <-
           VariablesApi.member_scope(
             conn.assigns.access_key.created_by,
             place,
             ApiaryWeb.Origin.from_conn(conn)
           ),
         :ok <- written(action, scope, level, name, change) do
      send_resp(conn, 204, "")
    else
      {:body, _refused} ->
        refuse(conn, 400, %{error: "invalid_request"})

      :unauthorized ->
        refuse(conn, 401, %{error: "unauthorized"})

      {:query, {:error, parameter}} ->
        refuse(conn, 400, %{error: "invalid_request", parameter: parameter})

      {:error, refusal} ->
        refused(conn, refusal)
    end
  rescue
    exception ->
      # The class alone: the message can contain the body or the value.
      Logger.error("a member's variable write failed: #{inspect(exception.__struct__)}")
      refuse(conn, 503, %{error: "unavailable"})
  end

  # The body's members past its `time`, as its schema has them; a member it does not
  # define is ignored.
  defp change(:set, %{"version" => 1, "secret" => secret?, "value" => value})
       when is_boolean(secret?) and is_binary(value) do
    if Regex.match?(if(secret?, do: @secret_value, else: @variable_value), value),
      do: {:ok, %{secret: secret?, value: value}},
      else: :error
  end

  defp change(:unset, %{"version" => 1}), do: {:ok, nil}
  defp change(_action, _body), do: :error

  defp written(:set, scope, level, name, change), do: VariablesApi.set(scope, level, name, change)
  defp written(:unset, scope, level, name, nil), do: VariablesApi.unset(scope, level, name)

  # Fresh, then unseen, then the key's use recorded, as an adapter's POST is accepted
  # (`ApiaryWeb.Contract.AdapterRequest.accept/2`).
  defp accept(conn, time) do
    access_key = conn.assigns.access_key
    now = SignedRequest.now()
    time = DateTime.to_unix(time)

    with true <- abs(now - time) <= @window_seconds,
         {:ok, signature} <- Ed25519.decode(conn.assigns.request_signature, 64),
         :ok <- SeenRequests.record(access_key, signature, time, now) do
      touch(access_key, conn)
    else
      _refused -> :unauthorized
    end
  end

  # Recording the use is bookkeeping: an error here leaves the request accepted.
  defp touch(access_key, conn) do
    AccessKeys.touch_delivery(access_key, %{last_contract_version: conn.assigns.contract_version})
    :ok
  rescue
    _exception -> :ok
  end

  defp refused(conn, %Ecto.Changeset{} = changeset) do
    {field, error} = first_error(changeset)

    refuse(conn, 422, %{
      error: "not_saved",
      field: field,
      message: ApiaryWeb.CoreComponents.translate_error(error)
    })
  end

  defp refused(conn, :several_values) do
    refuse(conn, 422, %{
      error: "not_saved",
      field: "value",
      message: dgettext("errors", "has several values: set them on its page")
    })
  end

  defp refused(conn, {:in_use, _uses}), do: refuse(conn, 409, %{error: "in_use"})
  defp refused(conn, :forbidden), do: refuse(conn, 403, %{error: "forbidden"})
  defp refused(conn, :not_found), do: refuse(conn, 404, %{error: "not_found"})

  defp refused(conn, refusal) do
    # An atom alone: any other refusal can hold what was written.
    shown = if is_atom(refusal), do: inspect(refusal), else: "a refusal"
    Logger.error("a member's variable write was not stored: #{shown}")
    refuse(conn, 503, %{error: "unavailable"})
  end

  # The error the answer names: the name's first, else the value's, else the first of any
  # other field, on the name.
  defp first_error(%Ecto.Changeset{errors: errors}) do
    case {Keyword.get(errors, :name), Keyword.get(errors, :value), errors} do
      {{_message, _opts} = error, _value, _errors} -> {"name", error}
      {nil, {_message, _opts} = error, _errors} -> {"value", error}
      {nil, nil, [{_field, error} | _rest]} -> {"name", error}
    end
  end

  defp refuse(conn, status, body), do: conn |> put_status(status) |> json(body)
end

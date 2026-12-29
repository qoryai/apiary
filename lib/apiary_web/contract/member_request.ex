defmodule ApiaryWeb.Contract.MemberRequest do
  @moduledoc false
  # A POST signed with a person's member key, accepted once: its time is within 300 seconds
  # of the contract's clock (`ApiaryWeb.Contract.SignedRequest.now/0`), either way, and its
  # signature was not accepted before (`Apiary.Adapters.SeenRequests`, keyed on the 64
  # decoded signature bytes), as an adapter's POST is accepted
  # (`ApiaryWeb.Contract.AdapterRequest`). `ApiaryWeb.Contract.SignedRequest` verified it.

  alias Apiary.AccessKeys
  alias Apiary.Adapters.SeenRequests
  alias Apiary.Contract.Ed25519
  alias ApiaryWeb.Contract.SignedRequest

  @window_seconds 300

  @doc false
  # accept/2 accepts the request of `conn`, whose time is `time` in Unix seconds, and
  # records the key's use: `:ok`, or `:unauthorized` for a time outside the window or a
  # request that was accepted before.
  @spec accept(Plug.Conn.t(), integer) :: :ok | :unauthorized
  def accept(conn, time) do
    access_key = conn.assigns.access_key
    now = SignedRequest.now()

    with true <- abs(now - time) <= @window_seconds,
         {:ok, signature} <- Ed25519.decode(conn.assigns.request_signature, 64),
         :ok <- SeenRequests.record(access_key, signature, time, now) do
      touch(access_key, conn)
    else
      _refused -> :unauthorized
    end
  end

  @doc false
  # accept_query/1 is `accept/2` for a request whose body has no time: its `time` is in the
  # query, in whole seconds. `:no_time` for a request with none, or with another form.
  @spec accept_query(Plug.Conn.t()) :: :ok | :unauthorized | :no_time
  def accept_query(conn) do
    with time when is_binary(time) <- conn.query_params["time"],
         true <- time =~ ~r/\A[0-9]{1,19}\z/ do
      accept(conn, String.to_integer(time))
    else
      _no_time -> :no_time
    end
  end

  # Recording the use is bookkeeping: an error here leaves the request accepted.
  defp touch(access_key, conn) do
    AccessKeys.touch_delivery(access_key, %{last_contract_version: conn.assigns.contract_version})
    :ok
  rescue
    _exception -> :ok
  end
end

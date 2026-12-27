defmodule ApiaryWeb.EndpointDeadline do
  @moduledoc """
  Cuts the requests still open when a stop of the endpoint has lasted `timeout`
  milliseconds, so that every listener of the endpoint, together, stops within that time.

  Thousand Island, the server under Bandit, stops the acceptors of a listener one after
  the other and waits up to its `shutdown_timeout` for the connections of each, so a stop
  without this process can last that time once per acceptor that has a slow connection.
  Over a connection that is kept alive, a client can also send new requests until the
  acceptor of that connection is stopped.

  The application starts this process after the endpoint (lib/apiary/application.ex), so
  a stop reaches it first. It first starts a timer, a process that is not linked to it.
  Then it closes the port of each listener of the endpoint (`ThousandIsland.suspend/1`);
  a failure there leaves the timer running. When `timeout` milliseconds have passed, the
  timer kills each connection still open under the endpoint: its client sees the
  connection closed. A connection that ends before that is not touched. An endpoint that
  is not running, or serves no listener, as in the tests, is left as it is.

  Some requests wait on purpose, up to 25 seconds, for something to answer: a node pool's
  claim and an adapter's read of its change feed. So that a stop does not wait for them,
  this process marks the endpoint as stopping (`stopping?/1`) before it closes the ports,
  and wakes each process that listens (`subscribe/1`) once they are closed. A request
  that listens first and reads the mark after that, before each wait, misses no stop. The
  mark is removed when this process starts again.
  """

  use GenServer

  @doc """
  Starts the process for the endpoint module `:endpoint`, whose stop it cuts after
  `:timeout` milliseconds.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    # `:suspend` replaces `ThousandIsland.suspend/1` in a test.
    suspend = Keyword.get(opts, :suspend, &ThousandIsland.suspend/1)

    GenServer.start_link(
      __MODULE__,
      {Keyword.fetch!(opts, :endpoint), Keyword.fetch!(opts, :timeout), suspend}
    )
  end

  @doc "Whether a stop of the endpoint module `endpoint` has begun on this node."
  @spec stopping?(module) :: boolean
  def stopping?(endpoint), do: :persistent_term.get({__MODULE__, endpoint}, false)

  @doc """
  Sends the calling process `{ApiaryWeb.EndpointDeadline, :stopping}` when a stop of
  `endpoint` begins on this node. A stop that has begun already sends nothing: read
  `stopping?/1` after this call.
  """
  @spec subscribe(module) :: :ok
  def subscribe(endpoint), do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(endpoint))

  @doc "Ends `subscribe/1`, and drops its message if it came."
  @spec unsubscribe(module) :: :ok
  def unsubscribe(endpoint) do
    Phoenix.PubSub.unsubscribe(Apiary.PubSub, topic(endpoint))

    receive do
      {__MODULE__, :stopping} -> :ok
    after
      0 -> :ok
    end
  end

  @doc """
  `conn` with `connection: close` while `endpoint` is stopping, so that the client's next
  request comes over a new connection. HTTP/2 has no such header: a stop closes its
  connections itself.
  """
  @spec close_if_stopping(Plug.Conn.t(), module) :: Plug.Conn.t()
  def close_if_stopping(conn, endpoint) do
    if stopping?(endpoint) and Plug.Conn.get_http_protocol(conn) != :"HTTP/2",
      do: Plug.Conn.put_resp_header(conn, "connection", "close"),
      else: conn
  end

  @impl GenServer
  def init({endpoint, _timeout, _suspend} = state) do
    # So that a stop of the supervisor runs `terminate/2`.
    Process.flag(:trap_exit, true)
    :persistent_term.erase({__MODULE__, endpoint})
    {:ok, state}
  end

  # Only a stop cuts the connections; after a crash, the supervisor starts this process
  # again and the listeners go on accepting.
  @impl GenServer
  def terminate(:shutdown, state), do: cut(state)
  def terminate({:shutdown, _reason}, state), do: cut(state)
  def terminate(_crash, _state), do: :ok

  # The timer first, so that a failure after it, or a kill of this process, leaves the
  # stop bounded.
  defp cut({endpoint, timeout, suspend}) do
    # The supervisor of this process and of the endpoint.
    [parent | _] = Process.get(:"$ancestors")

    # Not linked, so it outlives this process and the endpoint's stop.
    spawn(fn ->
      Process.sleep(timeout)
      Enum.each(connections(endpoint, parent), &Process.exit(&1, :kill))
    end)

    :persistent_term.put({__MODULE__, endpoint}, true)
    for scheme <- [:http, :https], do: suspend(endpoint, scheme, suspend)

    # This node alone stops.
    Phoenix.PubSub.local_broadcast(Apiary.PubSub, topic(endpoint), {__MODULE__, :stopping})
  end

  defp topic(endpoint), do: "endpoint_stopping:#{inspect(endpoint)}"

  # Closes the port of the listener of `scheme`, when the endpoint has one.
  defp suspend(endpoint, scheme, suspend) do
    case Bandit.PhoenixAdapter.bandit_pid(endpoint, scheme) do
      {:ok, server} when is_pid(server) -> suspend.(server)
      _none -> :ok
    end
  rescue
    _error -> :error
  catch
    :exit, _not_running -> :error
  end

  # The connections under the endpoint's supervisor, which Phoenix registers as
  # `endpoint`, started by `parent`. The supervisors between them are stopping by then:
  # they take no calls, and each unlinks a child as it stops it. So every process is read
  # for its label and its `$ancestors`, where proc_lib puts the registered name `endpoint`.
  defp connections(endpoint, parent) do
    for pid <- Process.list(), connection?(pid), under?(pid, endpoint, parent), do: pid
  end

  defp under?(pid, endpoint, parent) do
    case :erlang.process_info(pid, {:dictionary, :"$ancestors"}) do
      {_item, ancestors} when is_list(ancestors) ->
        endpoint in ancestors and parent in ancestors

      _ended_or_none ->
        false
    end
  end

  # A process that Thousand Island labels as the handler of one connection. The label is
  # private to Thousand Island: `ThousandIsland.ProcessLabel`, which has no docs, builds it
  # (deps/thousand_island/lib/thousand_island/process_label.ex:21), and the handler sets
  # it (handler.ex:379), only under Elixir 1.17 or later and OTP 27 or later. If a
  # dependency bump changes the label, test/apiary_web/endpoint_stop_test.exs fails.
  defp connection?(pid), do: match?({:thousand_island, :connection, _}, :proc_lib.get_label(pid))
end

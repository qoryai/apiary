defmodule ApiaryWeb.Contract.HoldsStopTest do
  # A stop of the endpoint and the requests held on purpose, a node pool's claim
  # (`ApiaryWeb.Contract.PoolClaimController`) and an adapter's read of its change feed
  # (`ApiaryWeb.Contract.ChangesController`): over real connections to
  # `ApiaryWeb.Endpoint`, served on a free port as `Apiary.Application` serves it. Not
  # async: the features, the holds' settings and the mark of a stop are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures, only: [sign_request: 6, signed_answer?: 1, instance_id: 0]
  import Apiary.DispatchedRunsFixtures, only: [gateway_for!: 2, walks_resolved!: 0]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias ApiaryWeb.{Endpoint, EndpointDeadline}
  alias ApiaryWeb.Contract.{ChangesController, PoolClaimController, SignedRequest}

  @moduletag needs: :factory

  # A hold ends only after 25 s, and tries again only every 10 s, so an answer within
  # `@soon` milliseconds comes from the stop.
  @soon 5_000

  setup do
    for controller <- [PoolClaimController, ChangesController] do
      previous = Application.fetch_env(:apiary, controller)
      Application.put_env(:apiary, controller, hold: 25_000, poll: 10_000)

      on_exit(fn ->
        case previous do
          {:ok, settings} -> Application.put_env(:apiary, controller, settings)
          :error -> Application.delete_env(:apiary, controller)
        end
      end)
    end

    on_exit(fn -> :persistent_term.erase({EndpointDeadline, Endpoint}) end)

    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope)
    gateway_for!(scope, pool)

    {app, port} = start_endpoint()

    %{
      scope: scope,
      app: app,
      port: port,
      pool: enrolled_key_fixture(scope, pool),
      adapter: connectable_adapter_fixture()
    }
  end

  # The listener of `ApiaryWeb.Endpoint`'s configuration on a free port of the loopback
  # address, with its 20 s for open requests, and after it `ApiaryWeb.EndpointDeadline`, as
  # the application starts them. Returns their supervisor and the port.
  defp start_endpoint do
    http =
      Keyword.merge(Application.get_env(:apiary, Endpoint)[:http],
        ip: {127, 0, 0, 1},
        port: 0,
        startup_log: false
      )

    [%{id: listener} = spec] =
      Bandit.PhoenixAdapter.child_specs(Endpoint, otp_app: :apiary, http: http)

    children = [
      spec,
      {EndpointDeadline, endpoint: Endpoint, timeout: Endpoint.stop_timeout()}
    ]

    app =
      start_supervised!(%{
        id: :app,
        start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]},
        type: :supervisor,
        restart: :temporary
      })

    {^listener, server, _, _} = List.keyfind(Supervisor.which_children(app), listener, 0)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    {app, port}
  end

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    socket
  end

  # Sends a claim that waits up to 25 s, its `time` `offset` seconds from now, so that no
  # two claims of a test are the same request. Returns its signature.
  defp send_claim(socket, key, offset \\ 0) do
    time = (SignedRequest.now() + offset) |> DateTime.from_unix!() |> DateTime.to_iso8601()

    body =
      Jason.encode!(%{
        "version" => 1,
        "time" => time,
        "wait_seconds" => 25,
        "prebuild_image" => Apiary.DispatchedRunsFixtures.prebuild_image()
      })

    send_signed(socket, key, {"POST", "/v1/pools/claim"}, body, body, [
      {"content-type", "application/json"}
    ])
  end

  # Sends a read of the change feed after `cursor`. Returns its signature.
  defp send_read(socket, key, cursor) do
    timestamp = to_string(SignedRequest.now())
    target = "/v1/work-items/changes?after=" <> cursor
    send_signed(socket, key, {"GET", target}, timestamp, "", [{"x-qory-timestamp", timestamp}])
  end

  defp send_signed(socket, key, {method, target}, signed, body, headers) do
    %{access_key: %{key_id: key_id}, pair: %{secret: seed}} = key
    signature = sign_request(seed, key_id, instance_id(), method, target, signed)

    headers =
      [
        {"host", "localhost"},
        {"content-length", byte_size(body)},
        {"x-qory-access-key-id", key_id},
        {"x-qory-instance-id", instance_id()},
        {"x-qory-instance-name", "build-01"},
        {"x-qory-signature-ed25519", signature},
        {"x-qory-contract-version", 1}
      ] ++ headers

    lines = for {name, value} <- headers, do: "#{name}: #{value}\r\n"
    :ok = :gen_tcp.send(socket, ["#{method} #{target} HTTP/1.1\r\n", lines, "\r\n", body])
    signature
  end

  # The answer to the request signed `signature`, as a conn, which `signed_answer?/1`
  # takes.
  defp read_answer(socket, signature) do
    :ok = :inet.setopts(socket, packet: :http_bin)
    {:ok, {:http_response, _version, status, _reason}} = :gen_tcp.recv(socket, 0, @soon)
    headers = read_headers(socket)
    :ok = :inet.setopts(socket, packet: :raw)

    body =
      case List.keyfind(headers, "content-length", 0) do
        {_name, length} when length != "0" ->
          {:ok, body} = :gen_tcp.recv(socket, String.to_integer(length), @soon)
          body

        _no_body ->
          ""
      end

    conn = put_req_header(build_conn(), "x-qory-signature-ed25519", signature)
    %{conn | status: status, resp_headers: headers, resp_body: body}
  end

  defp read_headers(socket) do
    case :gen_tcp.recv(socket, 0, @soon) do
      {:ok, {:http_header, _, name, _, value}} ->
        [{name |> to_string() |> String.downcase(), value} | read_headers(socket)]

      {:ok, :http_eoh} ->
        []
    end
  end

  # An answer after which the server closes the connection.
  defp assert_closing(socket, conn) do
    assert get_resp_header(conn, "connection") == ["close"]
    assert :gen_tcp.recv(socket, 0, @soon) == {:error, :closed}
  end

  defp assert_empty_read(conn, cursor) do
    assert conn.status == 200
    assert signed_answer?(conn)
    assert %{"cursor" => ^cursor, "changes" => []} = Jason.decode!(conn.resp_body)
  end

  # Returns once the key holds a request.
  defp await_hold(controller, %{access_key: %{id: id}} = key, tries \\ 500) do
    cond do
      Registry.lookup(Module.concat(controller, Holds), {id, 1}) != [] -> :ok
      tries == 0 -> flunk("the key holds no request")
      true -> Process.sleep(10) && await_hold(controller, key, tries - 1)
    end
  end

  defp timed(fun) do
    started = System.monotonic_time(:millisecond)
    result = fun.()
    {System.monotonic_time(:millisecond) - started, result}
  end

  test "a stop answers an open claim and an open change feed at once, as waits that ended",
       ctx do
    claim = connect(ctx.port)
    claim_signature = send_claim(claim, ctx.pool)
    feed = connect(ctx.port)
    feed_signature = send_read(feed, ctx.adapter, "c_00000000")
    await_hold(PoolClaimController, ctx.pool)
    await_hold(ChangesController, ctx.adapter)

    {took, :ok} = timed(fn -> Supervisor.stop(ctx.app) end)
    assert took < @soon

    claimed = read_answer(claim, claim_signature)
    assert {claimed.status, claimed.resp_body} == {204, ""}
    assert signed_answer?(claimed)
    assert_closing(claim, claimed)

    read = read_answer(feed, feed_signature)
    assert_empty_read(read, "c_00000000")
    assert_closing(feed, read)
  end

  test "while stopping, a kept connection's next claim gets no run and no request is held; after a new start the run is claimed",
       ctx do
    # A first claim over the connection, answered by the stop's end of its hold, would
    # close it: this one is refused, and leaves the connection open.
    kept = connect(ctx.port)
    signature = send_claim(kept, ctx.pool, 3_600)
    assert read_answer(kept, signature).status == 401

    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item_fixture(ctx.scope), 1) end)
    :ok = walks_resolved!()

    # The stop's first step, with the listener left in place, so that requests still come.
    :ok = Supervisor.terminate_child(ctx.app, EndpointDeadline)

    signature = send_claim(kept, ctx.pool)
    {took, conn} = timed(fn -> read_answer(kept, signature) end)
    assert took < @soon
    assert {conn.status, conn.resp_body} == {204, ""}
    assert signed_answer?(conn)
    assert_closing(kept, conn)
    assert Repo.get!(DispatchRun, run.id).state == :waiting

    feed = connect(ctx.port)
    signature = send_read(feed, ctx.adapter, "c_00000000")
    conn = read_answer(feed, signature)
    assert_empty_read(conn, "c_00000000")
    assert_closing(feed, conn)

    {:ok, _pid} = Supervisor.restart_child(ctx.app, EndpointDeadline)

    socket = connect(ctx.port)
    conn = read_answer(socket, send_claim(socket, ctx.pool, 1))
    assert conn.status == 200
    assert get_resp_header(conn, "connection") != ["close"]
    assert Repo.get!(DispatchRun, run.id).state != :waiting
  end
end

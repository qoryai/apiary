defmodule ApiaryWeb.Contract.ConnectionSecretsControllerTest do
  # `POST` and `GET /v1/connections/{connection_id}/secrets`, an adapter storing the keys
  # of one connection and reading them back, through `ApiaryWeb.Contract.AdapterRequest`:
  # the signed answers, the refusals in their order, the contract's fixtures, and no value
  # in an entry or a log line.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import ExUnit.CaptureLog

  import Apiary.AccessKeysFixtures, only: [node_key_fixture: 2]
  import Apiary.ConnectionSecretsFixtures

  import Apiary.ContractFixtures,
    only: [signed_get: 5, signed_post: 5, signed_answer?: 1, unsigned_answer?: 1]

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Edition, EditionStubs, Repo, SigningKey}
  alias Apiary.Audit.Entry
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :factory

  @fixtures Path.expand("../../fixtures/integration-contract/adapter", __DIR__)
  @value "fixture-api-key-for-tests-only"

  setup do
    %{scope: scope} = sign_up_fixture()
    made = keys_adapter_fixture()
    {connection, _nonce} = connection_fixture(scope, made.adapter, :connected)
    %{scope: scope, made: made, connection: connection}
  end

  defp refusal(name),
    do: @fixtures |> Path.join("refusal/#{name}.json") |> File.read!() |> Jason.decode!()

  defp target(%{public_id: id}), do: target(id)
  defp target(id), do: "/v1/connections/#{id}/secrets"

  defp now_time(offset \\ 0),
    do: (SignedRequest.now() + offset) |> DateTime.from_unix!() |> DateTime.to_iso8601()

  defp upload(made, connection, pairs, opts \\ []) do
    %{
      "version" => 1,
      "time" => Keyword.get(opts, :time, now_time()),
      "sealed" => sealed_keys(made, connection.public_id, keys_plaintext(pairs), opts)
    }
  end

  defp send_post(made, connection, body) do
    signed_post(build_conn(), made.access_key.key_id, made.pair.secret, body,
      target: target(connection),
      content_type: "application/json",
      delivery: nil
    )
  end

  defp send_get(made, connection, opts \\ []) do
    signed_get(
      build_conn(),
      made.access_key.key_id,
      made.pair.secret,
      Keyword.get(opts, :target, target(connection)),
      opts
    )
  end

  test "the keys are stored, signed 204, and read back sealed to the asking key", ctx do
    pairs = [{"client-secret", "fixture-client\nsecond line"}, {"api-key", @value}]
    conn = send_post(ctx.made, ctx.connection, upload(ctx.made, ctx.connection, pairs))
    assert {conn.status, conn.resp_body} == {204, ""}
    assert signed_answer?(conn)

    conn = send_get(ctx.made, ctx.connection)
    assert conn.status == 200
    assert signed_answer?(conn)

    assert %{"version" => 1, "revision" => 1, "sealed" => sealed} =
             body = Jason.decode!(conn.resp_body)

    assert Map.keys(body) == ~w(revision sealed version)
    assert Map.keys(sealed) == ~w(access_key_id ct enc suite)
    assert sealed["access_key_id"] == ctx.made.access_key.key_id

    assert open_keys(ctx.made, conn.resp_body, ctx.connection.public_id) ==
             {:ok, Enum.sort(pairs)}

    refute conn.resp_body =~ "fixture-"
  end

  test "a connection without keys answers an empty list, sealed", ctx do
    conn = send_get(ctx.made, ctx.connection)
    assert conn.status == 200
    assert open_keys(ctx.made, conn.resp_body, ctx.connection.public_id) == {:ok, []}
  end

  test "keys for a pending connection are taken, and not read", ctx do
    %{scope: scope} = sign_up_fixture()
    {pending, _nonce} = connection_fixture(scope, ctx.made.adapter, :pending)

    assert send_post(ctx.made, pending, upload(ctx.made, pending, [{"api-key", @value}])).status ==
             204

    conn = send_get(ctx.made, pending)
    assert json_response(conn, 403) == refusal("connection-unknown")
    assert signed_answer?(conn)
  end

  test "a connection that is not the adapter's, or not one at all, is 403", ctx do
    stranger = keys_adapter_fixture()

    for {made, connection} <- [
          {stranger, ctx.connection},
          {ctx.made, %{public_id: "ac_0000000000000000"}},
          {ctx.made, %{public_id: "nonsense"}}
        ] do
      conn = send_post(made, connection, upload(made, connection, [{"api-key", "v"}]))
      assert json_response(conn, 403) == refusal("connection-unknown")
      assert json_response(send_get(made, connection), 403) == refusal("connection-unknown")
    end

    assert stored_names(ctx.connection) == []
  end

  test "an ended connection is 409", ctx do
    {:ok, _ended} = Apiary.Adapters.uninstall(ctx.scope, ctx.made.adapter)
    body = upload(ctx.made, ctx.connection, [{"api-key", "v"}])
    conn = send_post(ctx.made, ctx.connection, body)
    assert json_response(conn, 409) == refusal("connection-ended")
    assert signed_answer?(conn)

    assert json_response(send_get(ctx.made, ctx.connection), 409) == refusal("connection-ended")
    assert stored_names(ctx.connection) == []
  end

  test "a connection of an organisation out of use is 409, a pending one too", ctx do
    %{scope: scope} = sign_up_fixture()
    {pending, _nonce} = connection_fixture(scope, ctx.made.adapter, :pending)
    Edition.put_test_stub(EditionStubs.OutOfUse)
    Process.put(:out_of_use, [ctx.scope.organisation.id, scope.organisation.id])

    for connection <- [ctx.connection, pending] do
      conn =
        send_post(ctx.made, connection, upload(ctx.made, connection, [{"api-key", "v"}]))

      assert json_response(conn, 409) == refusal("connection-suspended")
      assert stored_names(connection) == []
    end

    conn = send_get(ctx.made, ctx.connection)
    assert json_response(conn, 409) == refusal("connection-suspended")
  end

  test "the connection is refused before the envelope", ctx do
    {:ok, _ended} = Apiary.Adapters.uninstall(ctx.scope, ctx.made.adapter)
    other = SigningKey.new(:crypto.strong_rand_bytes(32))
    body = upload(ctx.made, ctx.connection, [{"api-key", "v"}], to: other)

    assert json_response(send_post(ctx.made, ctx.connection, body), 409) ==
             refusal("connection-ended")
  end

  test "a refused upload is 400, and leaves the keys stored before", ctx do
    before = upload(ctx.made, ctx.connection, [{"api-key", @value}])
    assert send_post(ctx.made, ctx.connection, before).status == 204

    other = SigningKey.new(:crypto.strong_rand_bytes(32))
    conn = send_post(ctx.made, ctx.connection, upload(ctx.made, ctx.connection, [], to: other))
    assert json_response(conn, 400) == refusal("unknown-server-key")
    assert signed_answer?(conn)

    {theirs, _nonce} = connection_fixture(sign_up_fixture().scope, ctx.made.adapter, :connected)
    pairs = [{"api-key", "second"}]
    info = &Apiary.Secrets.AdapterSealing.upload_info/1

    for body <- [
          # Sealed for another connection, another adapter, another key, or as an adapter's
          # secrets.
          upload(ctx.made, theirs, pairs),
          upload(ctx.made, ctx.connection, pairs, adapter_id: "na_f1xt0re000000000"),
          upload(ctx.made, ctx.connection, pairs, key_id: "ak_f1xt0re000000000"),
          upload(ctx.made, ctx.connection, pairs, info: info),
          upload(ctx.made, ctx.connection, [{"event-secret", "undeclared"}]),
          upload(ctx.made, ctx.connection, [{"api-key", ""}]),
          upload(ctx.made, ctx.connection, [{"API-key", "v"}]),
          upload(ctx.made, ctx.connection, List.duplicate({"api-key", "v"}, 17))
        ] do
      conn = send_post(ctx.made, ctx.connection, body)
      assert json_response(conn, 400) == %{"error" => "invalid_request"}
      assert signed_answer?(conn)
    end

    assert read_keys(ctx.made, ctx.connection) == {:ok, [{"api-key", @value}]}
  end

  test "a body the contract refuses, or a read with a query, is 400", ctx do
    in_clear =
      @fixtures
      |> Path.join("invalid/connection-secrets-value-in-clear.json")
      |> File.read!()
      |> Jason.decode!()
      |> Map.put("time", now_time())

    assert json_response(send_post(ctx.made, ctx.connection, in_clear), 400) ==
             %{"error" => "invalid_request"}

    query = target(ctx.connection) <> "?name=api-key"
    conn = send_get(ctx.made, ctx.connection, target: query)
    assert json_response(conn, 400) == %{"error" => "invalid_request"}
  end

  describe "an installed adapter that is no longer listed" do
    # `QORY_INSTALLED_ADAPTERS` lists no adapter here.
    setup ctx do
      body = upload(ctx.made, ctx.connection, [{"api-key", @value}])
      assert send_post(ctx.made, ctx.connection, body).status == 204

      {1, _} =
        Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^ctx.made.adapter.id),
          set: [installed_as: "webshop-#{System.unique_integer([:positive])}"]
        )

      :ok
    end

    test "stores nothing: 404, before the body and the connection are refused", ctx do
      unknown = %{public_id: "ac_0000000000000000"}

      for {connection, body} <- [
            {ctx.connection, upload(ctx.made, ctx.connection, [{"api-key", "second"}])},
            {ctx.connection, %{"version" => 1}},
            {unknown, upload(ctx.made, unknown, [{"api-key", "v"}])}
          ] do
        conn = send_post(ctx.made, connection, body)
        assert json_response(conn, 404) == %{"error" => "not_found"}
        assert signed_answer?(conn)
      end

      # Its own signature still comes first.
      forged = %{ctx.made | pair: %{secret: :crypto.strong_rand_bytes(32)}}
      conn = send_post(forged, ctx.connection, %{"version" => 1})
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert unsigned_answer?(conn)

      assert read_keys(ctx.made, ctx.connection) == {:ok, [{"api-key", @value}]}
    end

    test "reads nothing: 404, before the query and the connection are refused", ctx do
      for target <- [
            target(ctx.connection),
            target(ctx.connection) <> "?name=api-key",
            target("ac_0000000000000000")
          ] do
        conn = send_get(ctx.made, ctx.connection, target: target)
        assert json_response(conn, 404) == %{"error" => "not_found"}
        assert signed_answer?(conn)
      end

      assert Repo.all(from e in Entry, where: e.action == "adapter.connection_secrets_seal") == []
    end
  end

  test "a member the contract does not define is ignored", ctx do
    body =
      ctx.made
      |> upload(ctx.connection, [{"api-key", @value}])
      |> Map.put("more", true)
      |> put_in(["sealed", "more"], "v")

    assert send_post(ctx.made, ctx.connection, body).status == 204
  end

  test "a time out of the window, a replay, and a key that is no adapter's are 401", ctx do
    pairs = [{"api-key", "v"}]

    for offset <- [-310, 310] do
      body = upload(ctx.made, ctx.connection, pairs, time: now_time(offset))
      conn = send_post(ctx.made, ctx.connection, body)
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert unsigned_answer?(conn)
    end

    assert stored_names(ctx.connection) == []

    body = ctx.made |> upload(ctx.connection, pairs) |> Jason.encode!()
    assert send_post(ctx.made, ctx.connection, body).status == 204
    assert json_response(send_post(ctx.made, ctx.connection, body), 401)

    %{access_key: key, pair: pair} = node_key_fixture(ctx.scope, node_fixture(ctx.scope))
    gateway = %{ctx.made | access_key: key, pair: pair}
    body = upload(gateway, ctx.connection, pairs)
    assert json_response(send_post(gateway, ctx.connection, body), 401)
    assert json_response(send_get(gateway, ctx.connection), 401)
  end

  test "no value is in a log line or an entry", ctx do
    log =
      capture_log(fn ->
        body = upload(ctx.made, ctx.connection, [{"api-key", @value}, {"undeclared", @value}])
        assert send_post(ctx.made, ctx.connection, body).status == 400
        body = upload(ctx.made, ctx.connection, [{"api-key", @value}])
        assert send_post(ctx.made, ctx.connection, body).status == 204
        assert send_get(ctx.made, ctx.connection).status == 200
      end)

    refute log =~ @value

    entries =
      Repo.all(from e in Entry, where: like(e.action, "adapter.connection_secrets_%"))

    assert length(entries) == 2
    refute inspect(entries) =~ @value
  end
end

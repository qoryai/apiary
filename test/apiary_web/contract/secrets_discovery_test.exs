defmodule ApiaryWeb.Contract.SecretsDiscoveryTest do
  # Discovery lists the secrets endpoint for a gateway's key, with the
  # `factory` and `secrets` features both on, and for every key with the `registry`
  # feature on; with neither, a secrets request that verifies is given a signed 404. Not
  # async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias ApiaryWeb.Contract.SignedRequest

  setup do
    %{scope: scope} = sign_up_fixture()
    gateway = Apiary.NodesFixtures.gateway_fixture(scope)

    %{access_key: enrolled, pair: pair} =
      Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway)

    %{access_key: browser, secret: browser_seed} = contract_key_fixture(scope, node: gateway)
    pool = Apiary.NodesFixtures.pool_fixture(scope)
    %{access_key: pool_key, secret: pool_seed} = contract_key_fixture(scope, node: pool)
    %{access_key: machine_key, secret: machine_seed} = contract_key_fixture(scope)

    %{
      gateway: {enrolled, pair.secret},
      browser: {browser, browser_seed},
      pool: {pool_key, pool_seed},
      machine: {machine_key, machine_seed}
    }
  end

  defp discovery({key, seed}),
    do: signed_get(build_conn(), key.key_id, seed, "/.well-known/qory-configuration")

  defp secrets_post({key, seed}) do
    body =
      Jason.encode!(%{
        "version" => 1,
        "run_id" => Ecto.UUID.generate(),
        "run_configuration" => "sha256=" <> String.duplicate("0", 64),
        "credentials" => ["model"],
        "timestamp" => SignedRequest.now()
      })

    signed_post(build_conn(), key.key_id, seed, body,
      target: "/v1/secrets",
      content_type: "application/json",
      delivery: nil
    )
  end

  @tag needs: :factory
  @tag with_features: [:observability, :security, :secrets, :factory]
  test "lists the secrets URL for each key of a gateway, and for no pool's or machine's", ctx do
    for key <- [ctx.gateway, ctx.browser] do
      document = Jason.decode!(response(discovery(key), 200))
      assert document["secrets"] == %{"url" => ApiaryWeb.Endpoint.url() <> "/v1/secrets"}

      assert document |> Map.keys() |> Enum.sort() ==
               Enum.sort(~w(version node_id events run secrets apiary_public_key))
    end

    for key <- [ctx.pool, ctx.machine],
        do: refute(Map.has_key?(Jason.decode!(response(discovery(key), 200)), "secrets"))
  end

  test "the document's member order puts secrets after run" do
    body =
      ApiaryWeb.Contract.Configuration.encode(%{
        node_id: "ng_example",
        url: "https://qory.example",
        apiary_public_key: [%{"alg" => "ed25519", "public_key" => "key"}],
        secrets: true
      })

    assert body ==
             ~s({"version":1,"node_id":"ng_example","events":{"url":"https://qory.example/v1/events","types":["*"]},) <>
               ~s("run":{"url":"https://qory.example/v1/runs"},"secrets":{"url":"https://qory.example/v1/secrets"},) <>
               ~s("apiary_public_key":[{"alg":"ed25519","public_key":"key"}]})
  end

  describe "with factory off" do
    @describetag with_features: [:observability, :security, :secrets]

    test "discovery lists no secrets URL, and a request that verifies is a signed 404", ctx do
      refute Map.has_key?(Jason.decode!(response(discovery(ctx.gateway), 200)), "secrets")

      conn = secrets_post(ctx.gateway)
      assert conn.status == 404
      assert signed_answer?(conn)
    end

    test "an unsigned request is answered as a path the router does not know" do
      post = fn path ->
        build_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> post(path, "{}")
      end

      secrets = post.("/v1/secrets")
      unknown = post.("/v1/no-such-path")
      assert secrets.status == 404
      assert {secrets.status, secrets.resp_body} == {unknown.status, unknown.resp_body}
    end
  end

  describe "with registry on, factory and secrets off" do
    @describetag with_features: [:observability, :security, :registry]

    test "every key's document lists the secrets URL, and a request reaches the endpoint",
         ctx do
      url = ApiaryWeb.Endpoint.url() <> "/v1/secrets"

      for key <- [ctx.gateway, ctx.pool, ctx.machine] do
        assert Jason.decode!(response(discovery(key), 200))["secrets"] == %{"url" => url}
      end

      # A body the schema refuses is told so: the endpoint read it.
      conn =
        signed_post(build_conn(), elem(ctx.gateway, 0).key_id, elem(ctx.gateway, 1), "{}",
          target: "/v1/secrets",
          content_type: "application/json",
          delivery: nil
        )

      assert conn.status == 400
      assert signed_answer?(conn)
    end
  end

  describe "with secrets off, and so factory, which needs it" do
    @describetag with_features: [:observability, :security]

    test "discovery lists no secrets URL, and a request that verifies is a signed 404", ctx do
      refute Map.has_key?(Jason.decode!(response(discovery(ctx.gateway), 200)), "secrets")

      conn = secrets_post(ctx.gateway)
      assert conn.status == 404
      assert signed_answer?(conn)
    end
  end
end

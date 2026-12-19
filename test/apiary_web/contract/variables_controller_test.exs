defmodule ApiaryWeb.Contract.VariablesControllerTest do
  # `GET /v1/variables?scope=<scope>`, signed with a diagnostics key
  # (`ApiaryWeb.Contract.VariablesController`, `Apiary.VariablesApi`): the variables and
  # the secrets' names in force at a workspace and at a target, each by the level that sets
  # it, the organisation's in the core's edition, the refusals of the query and of other
  # keys, and the feature. The organisation's level, as the edition keeps it, is tested
  # with the edition. Not async: the instance admin's test hides the
  # instance's organisation, a row every test shares.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, DiagnosticsSchema, Repo, Secrets, SigningKey, Variables}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Audit.Entry
  alias Apiary.Contract.{Ed25519, SignedMessage}
  alias Apiary.Nodes.Node
  alias Apiary.Secrets.Secret
  alias Apiary.Variables.Resolution

  @moduletag needs: :secrets

  @enrolment "/.well-known/qory-enrolment"
  @secret_value "s3cr3t-example-value"

  setup do
    _hidden = Apiary.EditionKit.hide_instance_organisation()
    %{scope: admin} = sign_up_fixture()
    true = Apiary.Access.instance_admin?(admin)
    admin = put_in(admin.user.authenticated_at, DateTime.utc_now())

    {:ok, _row, code} = AccessKeys.create_diagnostics_code(admin, %{label_hint: "laptop"})
    pair = Apiary.AccessKeysFixtures.ed25519_key_pair()
    timestamp = System.os_time(:second)
    code = code <> "." <> SigningKey.fingerprint()
    message = SignedMessage.enrolment(code, pair.encoded, "laptop", timestamp)
    proof = :crypto.sign(:eddsa, :none, message, [pair.secret, :ed25519]) |> Ed25519.encode()

    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-qory-contract-version", "1")
      |> post(
        @enrolment,
        Jason.encode!(%{
          version: 1,
          code: code,
          name: "laptop",
          public_key: pair.encoded,
          timestamp: timestamp,
          proof: proof
        })
      )

    assert conn.status == 201, conn.resp_body
    %{"access_key_id" => key_id} = Jason.decode!(conn.resp_body)

    %{scope: scope} = sign_up_fixture()

    site =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "github.example",
        path: "example/site",
        first_seen_at: DateTime.utc_now()
      })

    %{
      admin: admin,
      key: Repo.get_by!(AccessKey, key_id: key_id),
      seed: pair.secret,
      scope: scope,
      site: site
    }
  end

  defp list(key, seed, query) do
    target = if query == "", do: "/v1/variables", else: "/v1/variables?" <> query
    signed_get(build_conn(), key.key_id, seed, target)
  end

  defp scope_of(scope, site \\ nil) do
    place = scope.organisation.slug <> "%2F" <> scope.workspace.slug
    "scope=" <> if(site, do: place <> "%2F" <> site.public_id, else: place)
  end

  # The answer's list, signed and valid under the variable list's schema, with no member
  # the schema does not define.
  defp variables!(conn) do
    assert conn.status == 200, conn.resp_body
    assert signed_answer?(conn)
    assert [<<"application/json", _::binary>>] = get_resp_header(conn, "content-type")
    document = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variables(), document) == :ok
    assert %{"variables" => variables} = document

    for entry <- variables,
        do: assert(Map.keys(entry) -- ~w(name scope secret locked value) == [], inspect(entry))

    variables
  end

  # A refusal, signed and valid under the refusal's schema.
  defp refusal!(conn, status) do
    assert conn.status == status, conn.resp_body
    assert signed_answer?(conn)
    body = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variables_refusal(), body) == :ok
    body
  end

  defp refused!(conn, parameter),
    do: assert(refusal!(conn, 400) == %{"error" => "invalid_request", "parameter" => parameter})

  defp not_found!(conn), do: assert(refusal!(conn, 404) == %{"error" => "not_found"})

  defp assert_unauthorized(conn) do
    assert conn.status == 401
    assert get_resp_header(conn, "x-qory-signature-ed25519") == []
    assert Jason.decode!(conn.resp_body) == %{"error" => "unauthorized"}
  end

  defp set!(scope, holder, name, value, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(scope, holder, Map.merge(%{name: name, value: value}, attrs))

    variable
  end

  describe "a workspace and a target" do
    setup %{scope: scope, site: site} do
      set!(scope, :workspace, "REGION", "eu-west-1", %{locked: true})
      set!(scope, :workspace, "log_level", "info")
      set!(scope, :workspace, "API_URL", "https://api.example.com")
      set!(scope, :workspace, "EMPTY", "")
      set!(scope, site, "API_URL", "https://site.example.com")
      {:ok, _} = Secrets.create_secret(scope, %{name: "SIGNING_KEY", value: @secret_value})
      {:ok, _} = Secrets.create_secret(scope, %{name: "Site_Token", value: @secret_value}, site)
      :ok
    end

    test "a workspace lists what it sets, by name without case, a secret without its value",
         %{key: key, seed: seed, scope: scope} do
      entries = Repo.aggregate(Entry, :count)
      conn = list(key, seed, scope_of(scope))

      assert variables!(conn) == [
               %{
                 "name" => "API_URL",
                 "scope" => "workspace",
                 "secret" => false,
                 "locked" => false,
                 "value" => "https://api.example.com"
               },
               %{
                 "name" => "EMPTY",
                 "scope" => "workspace",
                 "secret" => false,
                 "locked" => false,
                 "value" => ""
               },
               %{
                 "name" => "log_level",
                 "scope" => "workspace",
                 "secret" => false,
                 "locked" => false,
                 "value" => "info"
               },
               %{
                 "name" => "REGION",
                 "scope" => "workspace",
                 "secret" => false,
                 "locked" => true,
                 "value" => "eu-west-1"
               },
               %{
                 "name" => "SIGNING_KEY",
                 "scope" => "workspace",
                 "secret" => true,
                 "locked" => false
               }
             ]

      refute conn.resp_body =~ @secret_value
      assert %DateTime{} = Repo.get!(AccessKey, key.id).last_used_at
      # No read is recorded.
      assert Repo.aggregate(Entry, :count) == entries
    end

    test "a target lists its own over the workspace's, and what it inherits, locks included",
         %{key: key, seed: seed, scope: scope, site: site} do
      conn = list(key, seed, scope_of(scope, site))
      variables = variables!(conn)
      refute conn.resp_body =~ @secret_value

      assert Enum.map(variables, &{&1["name"], &1["scope"], &1["locked"], &1["value"]}) == [
               {"API_URL", "target", false, "https://site.example.com"},
               {"EMPTY", "workspace", false, ""},
               {"log_level", "workspace", false, "info"},
               {"REGION", "workspace", true, "eu-west-1"},
               {"SIGNING_KEY", "workspace", false, nil},
               {"Site_Token", "target", false, nil}
             ]

      assert Enum.filter(variables, & &1["secret"]) |> Enum.map(& &1["name"]) ==
               ["SIGNING_KEY", "Site_Token"]
    end

    test "is the core's resolution of the place, as resolve/2 has it",
         %{key: key, seed: seed, scope: scope, site: site} do
      for {holder, query} <- [{:workspace, scope_of(scope)}, {site, scope_of(scope, site)}] do
        {:ok, resolution} = Variables.resolve(scope, holder)
        assert Variables.resolve_as_instance(scope.workspace, holder) == resolution

        assert key |> list(seed, query) |> variables!() |> Enum.map(& &1["name"]) ==
                 Enum.map(resolution.entries, & &1.name)
      end
    end

    test "leaves out an AGENT_ name that a lock above sets aside",
         %{key: key, seed: seed, scope: scope, site: site} do
      # The workspace locks REGION, so the target's AGENT_REGION is set by no level.
      set!(scope, site, "AGENT_REGION", "us-east-1")
      {:ok, resolution} = Variables.resolve(scope, site)
      assert %{set_by: nil} = Resolution.entry(resolution, "AGENT_REGION")

      names = key |> list(seed, scope_of(scope, site)) |> variables!() |> Enum.map(& &1["name"])
      assert "REGION" in names
      refute "AGENT_REGION" in names
    end

    test "a lower level's secret over a variable above has no value, and the reverse",
         %{key: key, seed: seed, scope: scope, site: site} do
      # The workspace sets log_level as a variable and SIGNING_KEY as a secret.
      {:ok, _} = Secrets.create_secret(scope, %{name: "log_level", value: @secret_value}, site)
      set!(scope, site, "SIGNING_KEY", "site-signing-key")

      conn = list(key, seed, scope_of(scope, site))
      refute conn.resp_body =~ @secret_value
      variables = Map.new(variables!(conn), &{&1["name"], &1})

      assert variables["log_level"] == %{
               "name" => "log_level",
               "scope" => "target",
               "secret" => true,
               "locked" => false
             }

      assert variables["SIGNING_KEY"] == %{
               "name" => "SIGNING_KEY",
               "scope" => "target",
               "secret" => false,
               "locked" => false,
               "value" => "site-signing-key"
             }
    end

    test "an organisation in the core's edition sets nothing",
         %{key: key, seed: seed, scope: scope} do
      # A secret of the organisation, which an edition that seals them lists.
      Repo.insert!(%Secret{
        public_id: Apiary.PublicId.generate("sec"),
        name: "ORG_TOKEN",
        organisation_id: scope.organisation.id
      })

      query = "scope=" <> scope.organisation.slug
      listed = Enum.map(variables!(list(key, seed, query)), & &1["name"])
      sealed? = Apiary.Edition.organisation_secrets(nil, :seal) == :ok
      assert listed == if(sealed?, do: ["ORG_TOKEN"], else: [])

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.CoreOrganisationVariables)

      assert variables!(list(key, seed, query)) == []
      assert Apiary.Edition.Core.organisation_variables(scope.organisation, :list) == []

      for change <- [{:set, "REGION", "eu"}, {:unset, "REGION"}] do
        assert Apiary.Edition.Core.organisation_variables(scope, change) == {:error, :not_found}
      end
    end

    test "logs none of the query and no value", %{key: key, seed: seed, scope: scope, site: site} do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      shown =
        ExUnit.CaptureLog.capture_log([level: :debug], fn ->
          variables!(list(key, seed, scope_of(scope, site)))
        end)

      refute shown =~ "Parameters"
      refute shown =~ site.public_id
      refute shown =~ ~s("#{scope.workspace.slug}")
      refute shown =~ ~s("#{scope.organisation.slug}")
      refute shown =~ "eu-west-1"
      refute shown =~ @secret_value
    end
  end

  describe "the contract's fixtures" do
    test "each variable list and refusal is valid, and each invalid one refused" do
      dir = DiagnosticsSchema.fixtures_dir()
      decode = &(&1 |> File.read!() |> Jason.decode!())
      lists = Path.wildcard(Path.join(dir, "variables/*.json"))
      refusals = Path.wildcard(Path.join(dir, "variables-refusal/*.json"))
      invalid = Path.wildcard(Path.join(dir, "invalid/variables-*.json"))

      {invalid_refusals, invalid_lists} =
        Enum.split_with(invalid, &String.starts_with?(Path.basename(&1), "variables-refusal-"))

      assert length(lists) == 2 and length(refusals) == 3
      assert length(invalid_lists) == 3 and length(invalid_refusals) == 1

      for {files, schema, valid?} <- [
            {lists, DiagnosticsSchema.variables(), true},
            {refusals, DiagnosticsSchema.variables_refusal(), true},
            {invalid_lists, DiagnosticsSchema.variables(), false},
            {invalid_refusals, DiagnosticsSchema.variables_refusal(), false}
          ],
          file <- files do
        assert DiagnosticsSchema.validate(schema, decode.(file)) == :ok == valid?, file
      end
    end
  end

  describe "the query" do
    test "refuses each parameter that breaks its rule, with its name",
         %{key: key, seed: seed, scope: scope} do
      place = scope_of(scope)

      for {query, parameter} <- [
            {"", "scope"},
            {"scope=", "scope"},
            {place <> "&" <> place, "scope"},
            {place <> "&limit=1", "limit"},
            {"workspace=example-org%2Fexample", "workspace"},
            {"scope=Example-Org", "scope"},
            {"scope=-example", "scope"},
            {"scope=example-org%2F", "scope"},
            {"scope=example-org%2Fexample%2Frn_0000000000000000", "scope"},
            {"scope=example-org%2Fexample%2Ftg_short", "scope"},
            {place <> "%2Ftg_0000000000000000%2Fmore", "scope"},
            {"a%01b=1", "a\u{FFFD}b"}
          ] do
        refused!(list(key, seed, query), parameter)
      end
    end

    test "a place that does not exist is not found", %{key: key, seed: seed, scope: scope} do
      %{scope: other} = sign_up_fixture()

      other_site =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: other.organisation.id,
          workspace_id: other.workspace.id,
          system: "github.example",
          path: "example/other",
          first_seen_at: DateTime.utc_now()
        })

      for query <- [
            "scope=no-such-org",
            "scope=no-such-org%2F" <> scope.workspace.slug,
            "scope=" <> scope.organisation.slug <> "%2Fno-such-workspace",
            scope_of(scope) <> "%2Ftg_0000000000000000",
            # A target of another workspace.
            scope_of(scope) <> "%2F" <> other_site.public_id
          ] do
        not_found!(list(key, seed, query))
      end
    end
  end

  describe "the key" do
    test "refuses every other kind of key, and a revoked diagnostics key",
         %{admin: admin, key: key, seed: seed, scope: scope} do
      %{access_key: node_key, secret: node_seed} =
        Apiary.AccessKeysFixtures.access_key_fixture(scope)

      gateway = Apiary.NodesFixtures.gateway_fixture(scope)

      %{access_key: gateway_key, secret: gateway_seed} =
        contract_key_fixture(scope, node: gateway)

      pool = Apiary.NodesFixtures.pool_fixture(scope)

      %{access_key: pool_key, pair: pool_pair} =
        Apiary.AccessKeysFixtures.node_key_fixture(scope, pool)

      for {other, other_seed} <- [
            {node_key, node_seed},
            {gateway_key, gateway_seed},
            {pool_key, pool_pair.secret}
          ] do
        conn = list(other, other_seed, scope_of(scope))
        assert conn.status == 401, inspect(Repo.get!(Node, other.node_id).kind)
        assert_unauthorized(conn)
      end

      assert variables!(list(key, seed, scope_of(scope)))
      assert {:ok, %AccessKey{}} = AccessKeys.revoke_diagnostics_key(admin, key)
      assert_unauthorized(list(key, seed, scope_of(scope)))
      # The query is read after the signed check: a bad one gets the same 401.
      assert_unauthorized(list(key, seed, "scope="))
    end

    test "checks variable.list_instance through Apiary.Access before it lists",
         %{key: key, seed: seed, scope: scope} do
      assert variables!(list(key, seed, scope_of(scope)))

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ListsNoVariables)
      assert_unauthorized(list(key, seed, scope_of(scope)))
    end
  end

  # The features are the node's: the test switches secrets off for its run.
  @tag with_features: [:observability, :security]
  test "is not found without the secrets feature", %{key: key, seed: seed, scope: scope} do
    not_found!(list(key, seed, scope_of(scope)))
  end

  # The features are the node's: secrets needs observability in a set the tag parses, so
  # the test switches observability off for its run, after the key is made, and the tag
  # puts the features back after it.
  @tag with_features: [:observability, :security, :secrets]
  test "is not found without the observability feature",
       %{key: key, seed: seed, scope: scope} do
    Application.put_env(:apiary, :features, [:security, :secrets])

    conn = list(key, seed, scope_of(scope))
    assert [<<"application/json", _::binary>>] = get_resp_header(conn, "content-type")
    not_found!(conn)
  end
end

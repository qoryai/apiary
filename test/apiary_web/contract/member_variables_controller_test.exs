defmodule ApiaryWeb.Contract.MemberVariablesControllerTest do
  # A person's set and unset of a variable or a secret under their member key:
  # `POST /v1/variables/<name>?scope=<scope>` and `POST /v1/variables/<name>/unset?scope=…`
  # (`ApiaryWeb.Contract.MemberVariablesController`, `Apiary.VariablesApi`), at a workspace
  # and at a target. The writes act as the person; the body's time and a replay; the
  # refusals, each valid under the contract's refusal schema; the other kinds of key; and
  # the feature. The organisation's level and a suspended account are tested with the
  # edition. Not async: a test answers for what uses a
  # secret through the application's environment, and one turns a feature off.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, DiagnosticsSchema, Organisations, Repo, Secrets, Variables}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Audit.Entry
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :secrets

  @value "https://api.example.com"
  @secret_value "s3cr3t-example-value"

  setup do
    %{scope: owner} = sign_up_fixture()
    %{access_key: key, secret: seed} = member_key_fixture(owner)

    site =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: owner.organisation.id,
        workspace_id: owner.workspace.id,
        system: "github.example",
        path: "example/site",
        first_seen_at: DateTime.utc_now()
      })

    %{owner: owner, key: key, seed: seed, site: site}
  end

  # The scope parameter of the owner's workspace, or of the target `site` in it.
  defp scope_of(scope, site \\ nil) do
    place = scope.organisation.slug <> "%2F" <> scope.workspace.slug
    "scope=" <> if(site, do: place <> "%2F" <> site.public_id, else: place)
  end

  # A time of the body: the second of the test's first request, then a second earlier for
  # each request after it, whatever the clock does, so two requests alike are signed apart
  # (an Ed25519 signature is the same for the same bytes).
  defp time(offset \\ 0) do
    start = Process.get(:request_start) || SignedRequest.now()
    step = Process.get(:request_step, 0)
    Process.put(:request_start, start)
    Process.put(:request_step, step + 1)
    (start - step + offset) |> DateTime.from_unix!() |> DateTime.to_iso8601()
  end

  defp set_body(secret?, value, attrs \\ %{}) do
    body =
      Map.merge(%{"version" => 1, "time" => time(), "secret" => secret?, "value" => value}, attrs)

    assert DiagnosticsSchema.validate(DiagnosticsSchema.variable_set(), body) == :ok
    body
  end

  defp unset_body do
    body = %{"version" => 1, "time" => time()}
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variable_unset(), body) == :ok
    body
  end

  defp post_as(key, seed, path, query, body) do
    signed_post(build_conn(), key.key_id, seed, body,
      target: if(query == "", do: path, else: path <> "?" <> query),
      content_type: "application/json"
    )
  end

  defp set(ctx, name, query, secret?, value),
    do: post_as(ctx.key, ctx.seed, "/v1/variables/" <> name, query, set_body(secret?, value))

  defp unset(ctx, name, query),
    do: post_as(ctx.key, ctx.seed, "/v1/variables/" <> name <> "/unset", query, unset_body())

  defp done!(conn) do
    assert conn.status == 204, conn.resp_body
    assert conn.resp_body == ""
    assert signed_answer?(conn)
  end

  # A refusal, signed and valid under the refusal's schema.
  defp refusal!(conn, status) do
    assert conn.status == status, conn.resp_body
    assert signed_answer?(conn)
    body = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variables_refusal(), body) == :ok
    body
  end

  defp not_saved!(conn, field) do
    assert %{"error" => "not_saved", "field" => ^field, "message" => message} =
             refusal!(conn, 422)

    message
  end

  defp assert_unauthorized(conn) do
    assert conn.status == 401
    assert unsigned_answer?(conn)
    assert Jason.decode!(conn.resp_body) == %{"error" => "unauthorized"}
    body = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.variables_refusal(), body) == :ok
  end

  defp variable(scope, holder, name) do
    {:ok, variables} = Variables.list_variables(scope, holder)
    Enum.find(variables, &(&1.name == name))
  end

  defp secret(scope, holder, name) do
    {:ok, secrets} = Secrets.list_secrets(scope, holder)
    Enum.find(secrets, &(&1.name == name))
  end

  defp entries(subject_id) do
    Repo.all(
      from e in Entry,
        where: e.subject_id == ^subject_id,
        order_by: [e.inserted_at, e.id],
        select: {e.action, e.actor_kind, e.actor_id, e.details}
    )
  end

  describe "a variable" do
    test "is set, changed and unset at the workspace and at a target, as the person", ctx do
      %{owner: owner, site: site} = ctx
      person = owner.user.id

      for {holder, query, level} <- [
            {:workspace, scope_of(owner), "workspace"},
            {site, scope_of(owner, site), "target"}
          ] do
        done!(set(ctx, "API_URL", query, false, @value))

        assert %{value: @value, updated_by_id: ^person} =
                 created = variable(owner, holder, "API_URL")

        # A name compared without case changes the variable, whose name stays.
        done!(set(ctx, "api_url", query, false, "https://other.example.com"))

        assert %{id: id, value: "https://other.example.com"} =
                 variable(owner, holder, "API_URL")

        assert id == created.id

        done!(unset(ctx, "API_URL", query))
        assert variable(owner, holder, "API_URL") == nil

        assert [
                 {"variable.edit", :person, ^person, %{"change" => "created", "level" => ^level}},
                 {"variable.edit", :person, ^person, %{"change" => "updated"}},
                 {"variable.edit", :person, ^person, %{"change" => "deleted"}}
               ] = entries(id)
      end
    end

    test "is refused on its name or its value with the page's sentence, never the value",
         ctx do
      query = scope_of(ctx.owner)

      assert not_saved!(set(ctx, "QORY_REGION", query, false, "eu"), "name") ==
               "names beginning QORY_ are reserved for Qory"

      # 4,096 characters at most, as the schema has them, but over 4,096 bytes.
      long = String.duplicate("é", 3000)
      conn = set(ctx, "LONG", query, false, long)
      assert not_saved!(conn, "value") =~ "4,096"
      refute conn.resp_body =~ "é"

      # A name a level above locks.
      {:ok, _} =
        Variables.create_variable(ctx.owner, :workspace, %{
          name: "REGION",
          value: "eu-west-1",
          locked: true
        })

      assert not_saved!(set(ctx, "REGION", scope_of(ctx.owner, ctx.site), false, "us"), "name")
    end

    test "a name the place sets as the other kind is refused, either way", ctx do
      query = scope_of(ctx.owner)
      {:ok, _} = Secrets.create_secret(ctx.owner, %{name: "SIGNING_KEY", value: @secret_value})
      {:ok, _} = Variables.create_variable(ctx.owner, :workspace, %{name: "REGION", value: "eu"})

      conn = set(ctx, "SIGNING_KEY", query, false, "plain")
      not_saved!(conn, "name")
      refute conn.resp_body =~ "plain"
      assert variable(ctx.owner, :workspace, "SIGNING_KEY") == nil

      conn = set(ctx, "REGION", query, true, @secret_value)
      not_saved!(conn, "name")
      refute conn.resp_body =~ @secret_value
      assert secret(ctx.owner, :workspace, "REGION") == nil
      assert %{value: "eu"} = variable(ctx.owner, :workspace, "REGION")
    end

    test "an unset of a name the place does not set, or inherits, is not found", ctx do
      {:ok, _} = Variables.create_variable(ctx.owner, :workspace, %{name: "REGION", value: "eu"})

      for {name, query} <- [
            {"MISSING", scope_of(ctx.owner)},
            {"REGION", scope_of(ctx.owner, ctx.site)}
          ] do
        assert refusal!(unset(ctx, name, query), 404) == %{"error" => "not_found"}
      end

      assert %{value: "eu"} = variable(ctx.owner, :workspace, "REGION")
    end

    # A run of the queue that waits for a name of its target, as the run it continues
    # left it (`Apiary.Dispatches.VariablesWaitTest`).
    @tag needs: [:factory, :secrets]
    test "a set lets go a run that waits for its name", ctx do
      alias Apiary.Dispatches.DispatchRun

      %{owner: owner, site: site} = ctx
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(owner)
      {:ok, dispatch_run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
          set: [waits_for_variables: ["API_URL"], target_id: site.id]
        )

      assert Variables.not_for_agent(owner.workspace, site, ["API_URL"]) == ["API_URL"]
      done!(set(ctx, "API_URL", scope_of(owner, site), false, @value))
      assert Repo.get!(DispatchRun, dispatch_run.id).waits_for_variables == nil
    end
  end

  describe "a secret" do
    test "is set, given a new value and unset at the workspace and at a target, as the person",
         ctx do
      %{owner: owner, site: site} = ctx
      person = owner.user.id

      # A workspace's secret's entry names no level; a target's names it.
      for {holder, query, level} <- [
            {:workspace, scope_of(owner), nil},
            {site, scope_of(owner, site), "target"}
          ] do
        conn = set(ctx, "SITE_TOKEN", query, true, @secret_value)
        done!(conn)

        assert %{values: [%{value_id: nil}], package_source: nil, updated_by_id: ^person} =
                 created = secret(owner, holder, "SITE_TOKEN")

        done!(set(ctx, "SITE_TOKEN", query, true, "an0ther-example-value"))
        assert %{id: id, values: [%{value_id: nil}]} = secret(owner, holder, "SITE_TOKEN")
        assert id == created.id

        done!(unset(ctx, "site_token", query))
        assert secret(owner, holder, "SITE_TOKEN") == nil

        assert [
                 {"secret.write", :person, ^person, %{"change" => "created"} = created},
                 {"secret.write", :person, ^person, %{"change" => "value_set"}},
                 {"secret.write", :person, ^person, %{"change" => "deleted"}}
               ] = entries(id)

        assert created["level"] == level
      end
    end

    test "of one value with a value id is set and keeps the id", ctx do
      {:ok, created} =
        Secrets.create_secret(ctx.owner, %{
          name: "DEPLOY_KEY",
          values: [%{value_id: "key-1", value: "a-example"}]
        })

      done!(set(ctx, "DEPLOY_KEY", scope_of(ctx.owner), true, @secret_value))

      assert %{id: id, values: [%{value_id: "key-1"}]} =
               secret(ctx.owner, :workspace, "DEPLOY_KEY")

      assert id == created.id

      assert Secrets.reveal_for_sealing(ctx.owner.workspace, created.public_id, "key-1") ==
               {:ok, @secret_value}

      assert [_created, {"secret.write", :person, _person, %{"change" => "value_set"} = set}] =
               entries(id)

      assert set["value_id"] == "key-1"
    end

    test "of several values is not set", ctx do
      {:ok, _} =
        Secrets.create_secret(ctx.owner, %{
          name: "DEPLOY_KEY",
          values: [
            %{value_id: "main", value: "a-example"},
            %{value_id: "docs", value: "b-example"}
          ]
        })

      conn = set(ctx, "DEPLOY_KEY", scope_of(ctx.owner), true, @secret_value)
      assert not_saved!(conn, "value") == "has several values: set them on its page"
    end

    test "in use is not unset", ctx do
      {:ok, _} = Secrets.create_secret(ctx.owner, %{name: "SITE_TOKEN", value: @secret_value})

      Application.put_env(:apiary, Apiary.Secrets.Usage,
        answer: fn _repo, _secret ->
          [%{kind: :model_provider, id: "example", name: "Example", value_id: nil}]
        end
      )

      on_exit(fn -> Application.delete_env(:apiary, Apiary.Secrets.Usage) end)

      assert refusal!(unset(ctx, "SITE_TOKEN", scope_of(ctx.owner)), 409) == %{
               "error" => "in_use"
             }

      assert secret(ctx.owner, :workspace, "SITE_TOKEN")
    end
  end

  describe "the request" do
    test "records the key's use", ctx do
      assert Repo.get!(AccessKey, ctx.key.id).last_used_at == nil
      done!(set(ctx, "REGION", scope_of(ctx.owner), false, "eu"))
      assert %DateTime{} = Repo.get!(AccessKey, ctx.key.id).last_used_at
    end

    test "a time more than 300 seconds away, either way, is unauthorized", ctx do
      for offset <- [-400, 400] do
        body = set_body(false, "eu", %{"time" => time(offset)})
        conn = post_as(ctx.key, ctx.seed, "/v1/variables/REGION", scope_of(ctx.owner), body)
        assert_unauthorized(conn)
      end

      assert variable(ctx.owner, :workspace, "REGION") == nil
    end

    test "a replay is unauthorized and writes nothing", ctx do
      body = set_body(false, "eu")
      query = scope_of(ctx.owner)
      done!(post_as(ctx.key, ctx.seed, "/v1/variables/REGION", query, body))
      done!(unset(ctx, "REGION", query))

      assert_unauthorized(post_as(ctx.key, ctx.seed, "/v1/variables/REGION", query, body))
      assert variable(ctx.owner, :workspace, "REGION") == nil
    end

    test "a body that breaks its schema, or a name that breaks its rule, is invalid", ctx do
      query = scope_of(ctx.owner)
      path = "/v1/variables/REGION"
      now = time()

      for body <- [
            "not json",
            "[]",
            ~s({"version":1,"version":1,"time":"#{now}","secret":false,"value":"eu"}),
            %{"version" => 2, "time" => time(), "secret" => false, "value" => "eu"},
            %{"version" => 1, "time" => SignedRequest.now(), "secret" => false, "value" => "eu"},
            %{"version" => 1, "time" => now <> ".5", "secret" => false, "value" => "eu"},
            %{"version" => 1, "time" => time(), "value" => "eu"},
            %{"version" => 1, "time" => time(), "secret" => "false", "value" => "eu"},
            %{"version" => 1, "time" => time(), "secret" => false, "value" => "eu\nus"},
            %{"version" => 1, "time" => time(), "secret" => true, "value" => ""},
            %{"version" => 1, "time" => time(), "secret" => false, "value" => 1}
          ] do
        conn = post_as(ctx.key, ctx.seed, path, query, body)
        assert refusal!(conn, 400) == %{"error" => "invalid_request"}, inspect(body)
      end

      for name <- ["1REGION", "REG-ION", "REGI%C3%89N", String.duplicate("A", 129), "A%0A"] do
        conn = post_as(ctx.key, ctx.seed, "/v1/variables/" <> name, query, set_body(false, "eu"))
        assert refusal!(conn, 400) == %{"error" => "invalid_request"}, name
      end

      conn = post_as(ctx.key, ctx.seed, "/v1/variables/1REGION/unset", query, unset_body())
      assert refusal!(conn, 400) == %{"error" => "invalid_request"}

      assert variable(ctx.owner, :workspace, "REGION") == nil
    end

    test "refuses a query parameter that breaks its rule, with its name", ctx do
      for {query, parameter} <- [
            {"", "scope"},
            {scope_of(ctx.owner) <> "&secret=1", "secret"},
            {"scope=Example-Org", "scope"}
          ] do
        conn = set(ctx, "REGION", query, false, "eu")

        assert refusal!(conn, 400) == %{"error" => "invalid_request", "parameter" => parameter}
      end
    end

    test "a body over 1 MiB is too large" do
      body = String.duplicate("a", 1024 * 1024 + 1)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/v1/variables/REGION?scope=example-org", body)

      assert conn.status == 413
    end

    test "past 64 KiB is read for a member key's id alone, up to 1 MiB", ctx do
      first = ApiaryWeb.Contract.RawBody.max_bytes(:unauthenticated)
      max = ApiaryWeb.Contract.RawBody.max_bytes(:member)
      %{access_key: node_key} = access_key_fixture(ctx.owner)

      read = fn path, body, headers ->
        Enum.reduce(headers, build_conn(:post, path, body), fn {name, value}, conn ->
          put_req_header(conn, name, value)
        end)
        |> ApiaryWeb.Contract.RawBody.call([])
      end

      for path <- ["/v1/variables/REGION", "/v1/variables/REGION/unset"] do
        body = String.duplicate("a", first + 1)
        conn = read.(path, body, [{"x-qory-access-key-id", ctx.key.key_id}])
        refute conn.halted
        assert conn.assigns.raw_body == body

        body = String.duplicate("a", max)
        conn = read.(path, body, [{"x-qory-access-key-id", ctx.key.key_id}])
        assert conn.assigns.raw_body == body

        conn =
          read.(path, String.duplicate("a", max + 1), [{"x-qory-access-key-id", ctx.key.key_id}])

        assert conn.halted
        assert conn.status == 413

        # A Content-Length over 1 MiB is refused before a byte is read.
        conn =
          read.(path, "{}", [
            {"x-qory-access-key-id", ctx.key.key_id},
            {"content-length", Integer.to_string(max + 1)}
          ])

        assert conn.status == 413
        assert {:ok, "{}", _conn} = Plug.Conn.read_body(conn)

        body = String.duplicate("a", 1_000_000)

        for headers <- [
              [],
              [{"x-qory-access-key-id", "ak_unknown"}],
              [{"x-qory-access-key-id", <<0xFF>>}],
              [{"x-qory-access-key-id", node_key.key_id}],
              [{"x-qory-signature-ed25519", "AAAA"}]
            ] do
          conn = read.(path, body, headers)
          assert conn.halted, inspect(headers)
          assert conn.status == 413
          assert {_state, rest, _conn} = Plug.Conn.read_body(conn, length: 2_000_000)
          assert byte_size(rest) > 900_000
          refute conn.assigns[:raw_body]
        end
      end
    end

    # At the level the instance logs at in production, `:info`: below it, the database
    # log writes each query's parameters.
    test "logs no value", ctx do
      query = scope_of(ctx.owner)
      level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: level) end)

      shown =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          done!(set(ctx, "REGION", query, false, "eu-example-region"))
          done!(set(ctx, "SITE_TOKEN", query, true, @secret_value))
          not_saved!(set(ctx, "QORY_X", query, false, "qory-example-value"), "name")
          done!(unset(ctx, "SITE_TOKEN", query))
        end)

      refute shown =~ "eu-example-region"
      refute shown =~ @secret_value
      refute shown =~ "qory-example-value"
      refute shown =~ ctx.owner.workspace.slug
    end
  end

  describe "the place and the person" do
    test "a place that does not exist, or that the person does not reach, is not found",
         ctx do
      %{scope: other} = sign_up_fixture()

      for query <- [
            "scope=no-such-org",
            "scope=" <> ctx.owner.organisation.slug <> "%2Fno-such-workspace",
            scope_of(ctx.owner) <> "%2Ftg_0000000000000000",
            scope_of(other)
          ] do
        assert refusal!(set(ctx, "REGION", query, false, "eu"), 404) == %{"error" => "not_found"}
      end

      assert variable(other, :workspace, "REGION") == nil
    end

    test "a member whose role may not write is forbidden", %{owner: owner} do
      %{scope: admin, membership: membership} = member_fixture(owner, :admin)
      %{access_key: key, secret: seed} = member_key_fixture(admin)
      ctx = %{key: key, seed: seed}

      done!(set(ctx, "REGION", scope_of(owner), false, "eu"))

      {:ok, _} = Organisations.set_member_level(owner, membership.id, :member)

      assert refusal!(set(ctx, "REGION", scope_of(owner), false, "us"), 403) ==
               %{"error" => "forbidden"}

      assert refusal!(unset(ctx, "REGION", scope_of(owner)), 403) == %{"error" => "forbidden"}
      assert %{value: "eu"} = variable(owner, :workspace, "REGION")
    end
  end

  describe "the key" do
    test "every other kind of key is refused on the writes, and a member key on the list",
         ctx do
      %{owner: owner} = ctx
      query = scope_of(owner)

      %{access_key: node_key, secret: node_seed} = access_key_fixture(owner)
      gateway = Apiary.NodesFixtures.gateway_fixture(owner)

      %{access_key: gateway_key, secret: gateway_seed} =
        contract_key_fixture(owner, node: gateway)

      pool = Apiary.NodesFixtures.pool_fixture(owner)
      %{access_key: pool_key, pair: pool_pair} = node_key_fixture(owner, pool)
      # An instance admin makes a diagnostics key: the next sign-up sets the instance up.
      _hidden = Apiary.EditionKit.hide_instance_organisation()
      %{scope: admin} = sign_up_fixture()
      true = Apiary.Access.instance_admin?(admin)
      admin = put_in(admin.user.authenticated_at, DateTime.utc_now())
      {:ok, _row, code} = AccessKeys.create_diagnostics_code(admin, %{label_hint: "laptop"})
      {request, pair} = member_enrolment(code)
      {:ok, diagnostics_key} = AccessKeys.enrol(request)

      for {other, other_seed} <- [
            {node_key, node_seed},
            {gateway_key, gateway_seed},
            {pool_key, pool_pair.secret},
            {diagnostics_key, pair.secret}
          ] do
        assert_unauthorized(
          post_as(other, other_seed, "/v1/variables/REGION", query, set_body(false, "eu"))
        )

        assert_unauthorized(
          post_as(other, other_seed, "/v1/variables/REGION/unset", query, unset_body())
        )
      end

      assert_unauthorized(
        signed_get(build_conn(), ctx.key.key_id, ctx.seed, "/v1/variables?" <> query)
      )

      assert variable(owner, :workspace, "REGION") == nil
    end

    test "a revoked member key is refused", ctx do
      scope = put_in(ctx.owner.user.authenticated_at, DateTime.utc_now()).owner
      {:ok, _} = AccessKeys.revoke_member_key(scope, ctx.key)
      assert_unauthorized(set(ctx, "REGION", scope_of(ctx.owner), false, "eu"))
    end

    test "a change of the person's password revokes it", ctx do
      done!(set(ctx, "REGION", scope_of(ctx.owner), false, "eu"))

      assert {:ok, _} =
               Apiary.Accounts.update_user_password(ctx.owner.user, %{
                 password: "a new long pass phrase"
               })

      assert_unauthorized(set(ctx, "REGION", scope_of(ctx.owner), false, "us"))
      assert AccessKeys.list_member_keys(ctx.owner) == []
    end

    test "a password link's use revokes it", ctx do
      url_fun = &"https://qory.example.com/users/password/#{&1}"

      {:ok, url, _expires_at} =
        Apiary.Accounts.build_password_link(
          Apiary.Accounts.Scope.for_instance(nil),
          ctx.owner.user,
          url_fun
        )

      token = url |> String.split("/") |> List.last()

      assert {:ok, _} =
               Apiary.Accounts.set_password_by_link(token, %{
                 "password" => "a new long pass phrase",
                 "password_confirmation" => "a new long pass phrase"
               })

      assert_unauthorized(set(ctx, "REGION", scope_of(ctx.owner), false, "eu"))
      assert AccessKeys.list_member_keys(ctx.owner) == []
    end
  end

  describe "the contract's fixtures" do
    test "each set and unset body is valid, and each invalid one refused" do
      dir = DiagnosticsSchema.fixtures_dir()
      decode = &(&1 |> File.read!() |> Jason.decode!())
      sets = Path.wildcard(Path.join(dir, "variable-set/*.json"))
      unsets = Path.wildcard(Path.join(dir, "variable-unset/*.json"))
      invalid = Path.wildcard(Path.join(dir, "invalid/variable-set-*.json"))
      assert length(sets) == 2 and length(unsets) == 1 and length(invalid) == 2

      for {files, schema, valid?} <- [
            {sets, DiagnosticsSchema.variable_set(), true},
            {unsets, DiagnosticsSchema.variable_unset(), true},
            {invalid, DiagnosticsSchema.variable_set(), false}
          ],
          file <- files do
        assert DiagnosticsSchema.validate(schema, decode.(file)) == :ok == valid?, file
      end
    end
  end

  # A verified request is answered as the contract refuses: signed, `not_found`.
  @tag :feature_sets
  test "is not found without the secrets feature", ctx do
    set_body = set_body(false, "eu")
    unset_body = unset_body()
    previous = Application.get_env(:apiary, :features)
    on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
    Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

    query = scope_of(ctx.owner)

    for {path, body} <- [
          {"/v1/variables/REGION", set_body},
          {"/v1/variables/REGION/unset", unset_body}
        ] do
      conn = post_as(ctx.key, ctx.seed, path, query, body)
      assert [<<"application/json", _::binary>>] = get_resp_header(conn, "content-type")
      assert refusal!(conn, 404) == %{"error" => "not_found"}, path
    end
  end
end

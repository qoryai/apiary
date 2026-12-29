defmodule ApiaryWeb.Contract.RunApi.MemberRunTest do
  # The run API for a run that a member has in a program on their computer: the calls signed
  # with the member key of their log-in from the terminal, whom each run is found for, the
  # `time` of a POST in its query, and the bucket and the body limit of a gateway's key. Not
  # async: the stubs of the run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.MemberRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures

  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.{Organisations, Repo}
  alias Apiary.Runs.{PushedCommit, Run, Sender, Target}
  alias ApiaryWeb.Contract.RunApi.Wire
  alias ApiaryWeb.Contract.{RawBody, SignedRequest}
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @reads ["/work-item", "/artifacts", "/findings"]
  @writes ["/artifacts", "/verdict", "/pushed-commits", "/findings", "/next-session"]
  @passed %{"verdict" => "passed"}

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{run: run, dispatch_run: dispatch_run, work_item: work_item} = member_run_fixture(scope)

    %{
      owner: owner,
      scope: scope,
      run: run,
      dispatch_run: dispatch_run,
      work_item: work_item,
      key: login(scope)
    }
  end

  defp login(scope) do
    %{access_key: key, secret: seed} = login_key_fixture(scope)
    {key, seed}
  end

  # A member key of the scope's person that no log-in made.
  defp old_key!(scope) do
    %{access_key: key, secret: seed} = old_member_key_fixture(scope)
    {key, seed}
  end

  defp read(ctx, path, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    run_id = Keyword.get(opts, :run_id, ctx.run.node_run_id)
    signed_get(build_conn(), key.key_id, seed, "/v1/runs/#{run_id}#{path}?session=0")
  end

  # A POST of session 1 as qory sends it, through the whole endpoint, with the `time` of
  # `opts`, now by default, none for nil.
  defp write(ctx, path, body, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    run_id = Keyword.get(opts, :run_id, ctx.run.node_run_id)
    time = Keyword.get_lazy(opts, :time, &SignedRequest.now/0)
    time = if time, do: "&time=#{time}", else: ""

    signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
      target: "/v1/runs/#{run_id}#{path}?session=1#{time}",
      content_type: "application/json",
      delivery: nil
    )
  end

  defp file(type, content) do
    %{
      "type" => type,
      "files" => [
        %{
          "filename" => "a.md",
          "content_type" => "text/markdown",
          "content_base64" => Base.encode64(content)
        }
      ]
    }
  end

  defp not_found!(conn) do
    assert json_response(conn, 404) == %{"error" => "not_found"}
    assert signed_answer?(conn)
  end

  defp unauthorized!(conn) do
    assert json_response(conn, 401) == %{"error" => "unauthorized"}
    assert get_resp_header(conn, "x-qory-signature-ed25519") == []
  end

  # Every call of the run API for `ctx`'s run, with `opts`.
  defp calls(ctx, opts) do
    Enum.map(@reads, &read(ctx, &1, opts)) ++ Enum.map(@writes, &write(ctx, &1, %{}, opts))
  end

  defp ended!(ctx) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
        set: [state: :ended, end_cause: :released]
      )

    ctx.run
    |> Ecto.Changeset.change(
      state: "cancelled",
      reason: "released",
      exited_at: ctx.run.member_since
    )
    |> Repo.update!()
  end

  describe "the person who has the run" do
    test "reads its work item, its artifacts and its findings, signed", ctx do
      for path <- @reads do
        conn = read(ctx, path)
        assert json_response(conn, 200), path
        assert signed_answer?(conn)
        # The configuration is a gateway's.
        assert get_resp_header(conn, "x-qory-configuration") == []
      end
    end

    test "pushes an artifact, reads its file, gives a verdict and reports findings", ctx do
      conn = write(ctx, "/artifacts", file("walkthrough", "What changed."))
      assert signed_answer?(conn)
      assert %{"artifact" => %{"type" => "walkthrough"}} = json_response(conn, 201)
      assert [%{opts: opts}] = RunApiStubs.pushed()
      assert opts[:session] == 1

      assert %{"artifacts" => [%{"versions" => [%{"id" => version} | _]} | _]} =
               ctx |> read("/artifacts") |> json_response(200)

      assert ctx |> read("/artifacts/#{version}/files/a.md") |> response(200) == "What changed."

      assert %{"artifact" => %{"type" => "verdict"}} =
               ctx |> write("/verdict", @passed) |> json_response(201)

      target = ctx.dispatch_run.id |> Target.dispatched() |> Target.document()
      base = %{"target" => target, "base" => String.duplicate("a", 40)}

      assert %{"created" => []} =
               ctx
               |> write("/findings", %{"events" => [], "bases" => [base]})
               |> json_response(200)
    end

    test "reports the commits it pushed: 204, with no configuration", ctx do
      write_access!(ctx.run)

      commit = %{
        "system" => "forge",
        "path" => "acme/shop",
        "collection" => "R_1001",
        "write_path" => "qory/wi_8kx2mq4vt9a3b7c1",
        "commit" => String.duplicate("a", 40)
      }

      conn = write(ctx, "/pushed-commits", %{"repositories" => [commit]})
      assert response(conn, 204) == ""
      assert get_resp_header(conn, "x-qory-configuration") == []
    end

    @a String.duplicate("a", 40)
    @b String.duplicate("b", 40)

    defp write_access!(run) do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^run.id),
          set: [run_documents: Jason.encode!(%{"access" => "write"})]
        )

      Repo.insert!(%WritePlace{
        organisation_id: run.organisation_id,
        collection: "R_1001",
        path: "qory/wi_8kx2mq4vt9a3b7c1",
        dispatch_run_id: run.dispatch_run_id
      })
    end

    defp made(commit, subject \\ "Write the booking list as CSV", time \\ "2026-10-15T19:41:07Z"),
      do: %{"commit" => commit, "subject" => subject, "time" => time}

    # The report of one push to `@a`, with `commits`.
    defp push(commits) do
      %{
        "repositories" => [
          %{
            "system" => "forge",
            "path" => "acme/shop",
            "collection" => "R_1001",
            "write_path" => "qory/wi_8kx2mq4vt9a3b7c1",
            "commit" => @a,
            "commits" => commits
          }
        ]
      }
    end

    test "keeps the commits of a push in the order sent, and a repeat changes nothing", ctx do
      write_access!(ctx.run)
      older = made(@b, String.duplicate("é", 200), "2026-10-15T19:45:00Z")
      commits = [older, made(@a, "")]

      assert ctx |> write("/pushed-commits", push(commits)) |> response(204) == ""
      assert [%{commit: @a, commits: ^commits} = stored] = PushedCommit.of_run(ctx.run)

      for {commits, later} <- [{commits, 1}, {[made(@a)], 2}] do
        conn = write(ctx, "/pushed-commits", push(commits), time: SignedRequest.now() + later)
        assert response(conn, 204) == ""
      end

      assert PushedCommit.of_run(ctx.run) == [stored]
    end

    test "takes 1 to 20 commits of a push", ctx do
      write_access!(ctx.run)
      twenty = List.duplicate(made(@b), 19) ++ [made(@a)]
      assert ctx |> write("/pushed-commits", push(twenty)) |> response(204) == ""

      for commits <- [[], [made(@b) | twenty], nil, "x", %{}] do
        conn = write(ctx, "/pushed-commits", push(commits))

        assert %{"error" => "invalid_request", "names" => ["repositories[0].commits"]} =
                 json_response(conn, 400)
      end
    end

    test "refuses a report with a place that the run does not hold, and stores nothing", ctx do
      write_access!(ctx.run)
      %{"repositories" => [entry]} = push([made(@a)])
      elsewhere = %{entry | "write_path" => "qory/wi_0000000000000000"}
      conn = write(ctx, "/pushed-commits", %{"repositories" => [entry, elsewhere]})

      assert %{"error" => "invalid_request", "names" => ["repositories[1].write_path"]} =
               json_response(conn, 400)

      assert PushedCommit.of_run(ctx.run) == []
      assert %{pushed_head: nil} = Repo.get_by!(WritePlace, collection: "R_1001")
    end

    test "refuses a commit of a push outside its bounds, by its member", ctx do
      write_access!(ctx.run)

      for {commit, name} <- [
            {"x", ""},
            {Map.put(made(@b), "author", "dana"), ".author"},
            {Map.delete(made(@b), "subject"), ".subject"},
            {made("3f9c2ab"), ".commit"},
            {made(@b, String.duplicate("a", 201)), ".subject"},
            {made(@b, "Two\nlines"), ".subject"},
            {made(@b, "Two\rlines"), ".subject"},
            {made(@b, "A null\0"), ".subject"},
            {made(@b, nil), ".subject"},
            {made(@b, "", "2026-10-15T19:41:07.5Z"), ".time"},
            {made(@b, "", "2026-10-15T19:41:07+02:00"), ".time"},
            {made(@b, "", "2026-13-15T19:41:07Z"), ".time"},
            {made(@b, "", 1_792_000_000), ".time"}
          ] do
        conn = write(ctx, "/pushed-commits", push([commit, made(@a)]))
        assert %{"error" => "invalid_request", "names" => [named]} = json_response(conn, 400)
        assert named == "repositories[0].commits[0]" <> name
      end

      # The last one is the entry's commit.
      conn = write(ctx, "/pushed-commits", push([made(@a), made(@b)]))
      assert %{"names" => ["repositories[0].commits[1].commit"]} = json_response(conn, 400)
      assert PushedCommit.of_run(ctx.run) == []
    end

    test "with another log-in finds the run too", ctx do
      assert ctx |> read("/work-item", key: login(ctx.scope)) |> json_response(200)
    end

    test "after the run ended still reads, and a write is 409 run_ended, findings 404", ctx do
      ended!(ctx)
      assert ctx |> read("/work-item") |> json_response(200)

      for path <- ["/artifacts", "/verdict"] do
        conn = write(ctx, path, @passed)
        assert %{"error" => "run_ended"} = json_response(conn, 409)
      end

      ctx |> write("/findings", %{"events" => []}) |> not_found!()
    end

    test "after another member freed the work item and has it, still gets run_ended", ctx do
      ended!(ctx)
      with_member!(ctx.work_item, ctx.owner.user)
      assert %{"error" => "run_ended"} = ctx |> write("/verdict", @passed) |> json_response(409)
    end

    test "who no longer works in the workspace finds nothing", ctx do
      {:ok, _member} = Organisations.remove_member(ctx.owner, ctx.scope.membership.id)
      for conn <- calls(ctx, []), do: not_found!(conn)
    end
  end

  describe "every other key" do
    test "of another member of the workspace, or of another organisation, finds nothing", ctx do
      %{scope: stranger} = sign_up_fixture()

      for scope <- [ctx.owner, stranger], conn <- calls(ctx, key: login(scope)) do
        not_found!(conn)
      end
    end

    test "of a gateway finds nothing", ctx do
      gateway = sealed_run_fixture(ctx.owner)
      for conn <- calls(ctx, key: gateway.secrets_key), do: not_found!(conn)
    end

    test "of the person for a run on a machine finds nothing", ctx do
      machine = sealed_run_fixture(ctx.owner).run
      for conn <- calls(ctx, run_id: machine.node_run_id), do: not_found!(conn)
    end

    test "that no log-in from the terminal made is 401, and so is one that was logged out",
         ctx do
      for conn <- calls(ctx, key: old_key!(ctx.scope)), do: unauthorized!(conn)

      {key, _seed} = ctx.key
      {:ok, _key} = Apiary.AccessKeys.revoke_member_key(ctx.scope, key)
      for conn <- calls(ctx, []), do: unauthorized!(conn)
    end
  end

  describe "the time of a POST" do
    test "is required, in whole seconds", ctx do
      for time <- [nil, "", "now", "1.5", "-1"] do
        conn = write(ctx, "/verdict", @passed, time: time)
        assert %{"error" => "invalid_request", "names" => ["time"]} = json_response(conn, 400)
        assert signed_answer?(conn)
      end

      assert RunApiStubs.pushed() == []
    end

    test "more than 300 seconds off, either way, is 401", ctx do
      now = SignedRequest.now()

      for off <- [-302, 302, 9_000_000_000_000_000_000 - now] do
        ctx |> write("/verdict", @passed, time: now + off) |> unauthorized!()
      end

      assert ctx |> write("/verdict", @passed, time: now - 290) |> json_response(201)
    end

    test "makes the same request again 401, and with a new time a new one", ctx do
      now = SignedRequest.now()
      assert ctx |> write("/verdict", @passed, time: now) |> json_response(201)
      ctx |> write("/verdict", @passed, time: now) |> unauthorized!()
      assert ctx |> write("/verdict", @passed, time: now - 1) |> json_response(201)
    end

    test "is not asked of a gateway, whose request can be sent again", ctx do
      %{run: run, secrets_key: key} = sealed_run_fixture(ctx.owner)

      for _time <- 1..2 do
        opts = [key: key, run_id: run.node_run_id, time: nil]
        assert ctx |> write("/verdict", @passed, opts) |> json_response(201)
      end
    end
  end

  test "the key spends the bucket of the run endpoint, not that of a person's writes", ctx do
    for _call <- 1..30, do: assert(ctx |> read("/artifacts") |> json_response(200))
  end

  test "a body over 64 KiB is read for the key of a log-in, and for no other member key", ctx do
    content = String.duplicate("x", 100_000)
    body = file("walkthrough", content)
    assert ctx |> write("/artifacts", body) |> json_response(201)
    assert [%{files: [%{content: ^content}]}] = RunApiStubs.pushed()

    conn = write(ctx, "/artifacts", body, key: old_key!(ctx.scope))
    assert json_response(conn, 413) == %{"error" => "payload_too_large"}

    assert RawBody.max_bytes(:unauthenticated) < 100_000
  end

  test "the next session of the run has no time limit, no model and no provider", ctx do
    next =
      {:session,
       %{
         session: 2,
         workflow: "review-changes",
         model_choice: %{"runtime" => "claude"},
         model_provider_credential_name: "Team",
         time_limit_minutes: 60,
         type_settings: nil,
         inputs: %{"ticket" => "Add currency to orders"}
       }}

    answer = &(&1 |> Jason.encode!() |> Jason.decode!())
    machine_only = ~w(model_choice model_provider_credential_name time_limit_minutes)

    assert answer.(Wire.next_session(next, ctx.run)) ==
             Map.drop(answer.(Wire.next_session(next, %Run{})), machine_only)

    assert %{"time_limit_minutes" => 60} = answer.(Wire.next_session(next, %Run{}))
  end

  test "the features that the run kept are those its calls are checked against", ctx do
    {key, _seed} = ctx.key
    key = Repo.preload(key, :node)
    assert Sender.recorded(key, ctx.run.node_run_id) == ctx.run.features

    ended!(ctx)
    assert Sender.recorded(key, ctx.run.node_run_id) == nil
  end
end

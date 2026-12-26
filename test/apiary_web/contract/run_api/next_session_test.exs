defmodule ApiaryWeb.Contract.RunApi.NextSessionTest do
  # `POST /v1/runs/<run_id>/next-session`, the request a run of a stage whose workflows run
  # as sessions of one run sends after each session (`Apiary.Stages.next_session/2`). Not
  # async: the stubs of the run API are the whole node's (`ApiaryWeb.RunApiStubs`), and a
  # test sets the limit of the answer (`Application.put_env/3`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest, only: [live: 2, element: 2, render: 1]
  import Apiary.ContractFixtures
  import Apiary.ModelChoicesFixtures, only: [every_tier: 1, every_tier: 2, fallback_attrs: 2]
  import Apiary.ModelKeysFixtures, only: [key_state!: 3, in_seconds: 1, stored_keys: 1]
  import Apiary.OrganisationsFixtures

  import Apiary.RunEventsFixtures,
    only: [events_fixture: 2, session_started_data: 1, started_data: 0]

  import Apiary.SealedRunsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Connections, ModelChoices, ModelChoicesFixtures, Processes, Repo, Stages}
  alias Apiary.Dispatches.RunSettings
  alias Apiary.Kinds.{Providers, Runtimes}
  alias Apiary.ModelChoices.ModelChoice
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.{ModelKey, Projector, Run}
  alias Apiary.Sources.Comment
  alias Apiary.Stages.{Escalation, Session}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.RunApi.Wire
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @plan "st_2qk8vcr5td"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @vendored Path.expand("../../../fixtures/contract", __DIR__)
  @run_fixtures Path.join(@vendored, "run/v1/fixtures")
  @base "https://qory.dev/contracts/"
  @folder "r-1001-34-5d41402a"
  @old String.duplicate("a", 40)
  @new String.duplicate("b", 40)
  @newer String.duplicate("c", 40)

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: scope} = sign_up_fixture()
    gateway_run = sealed_run_fixture(scope)

    %{
      scope: scope,
      key: gateway_run.secrets_key,
      gateway_run: gateway_run.run,
      provider: gateway_run.provider
    }
  end

  # The vendored schemas by their URL under the contracts' base, and Forager's from its
  # contract directory (`Apiary.ContractFixtures.contract_dir/0`), which the answer's
  # `model_provider_credential_name` refers to. Nothing is fetched.
  defmodule Resolver do
    @moduledoc false
    @behaviour JSV.Resolver

    @base "https://qory.dev/contracts/"

    @impl JSV.Resolver
    def resolve(@base <> path, roots) do
      Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
        file = Path.expand(path, root)

        with true <- String.starts_with?(file, root <> "/"),
             {:ok, body} <- File.read(file),
             {:ok, schema} <- Jason.decode(body) do
          {:ok, schema}
        else
          _ -> nil
        end
      end)
    end

    def resolve(url, _roots), do: {:error, {:not_vendored, url}}
  end

  defp answer_valid?(body), do: valid?("next-session-answer", body)

  # A refusal of Qory Apiary, signed, as the gateway passes it on: its body with
  # `from` set to `apiary`, valid against the run contract's next-session refusal.
  defp refusal_valid?(conn) do
    signed_answer?(conn) and
      valid?("next-session-refusal", Map.put(Jason.decode!(conn.resp_body), "from", "apiary"))
  end

  defp valid?(schema, body) do
    forager =
      case contract_dir() do
        nil -> []
        dir -> [Path.expand("../..", dir)]
      end

    validator =
      JSV.build!(%{"$ref" => @base <> "run/v1/#{schema}.schema.json"},
        resolver: {Resolver, [@vendored | forager]},
        formats: true
      )

    match?({:ok, _}, JSV.validate(body, validator))
  end

  defp stage(id, name, sequence, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      },
      extra
    )
  end

  defp workflows(names), do: Enum.map(names, &%{"workflow" => &1})

  # The scope's process with `stages`, a work item taken in at its first stage, and the
  # gateway's run of the context made the run record of that stage's first run of the queue,
  # handed over and claimed as a claim keeps it (`Apiary.Stages.claim_sessions!/3`), with
  # the models of its later sessions and the run's keys as the claim forms them
  # (`Apiary.Dispatches.RunSettings.build/2`).
  #
  # With `change_request?`, the work item has a change request and the run is no run of
  # Explore, so its documents have `shared_run` true at a stage without `shared_run`, and
  # the claim keeps its one entry with the model of the documents' `run_settings`.
  defp shared!(ctx, stages, change_request? \\ false) do
    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)
    work_item = taken_in_fixture(ctx.scope)
    run = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

    if change_request? do
      Apiary.DeliveryFixtures.change_request_fixture(work_item)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [explore: false])
    end

    # The run record written when the run was queued, which a claim registers, gives way
    # to the gateway's run.
    {1, _rows} = Repo.delete_all(from(r in Run, where: r.dispatch_run_id == ^run.id))

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.gateway_run.id),
        set: [dispatch_run_id: run.id, started_at: DateTime.utc_now()]
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [state: :handed_over])

    run = Repo.get!(DispatchRun, run.id)

    # The models of the later sessions, as a claim of the run forms them.
    {:ok, built} = run |> RunSettings.hold() |> RunSettings.build()

    first = if change_request?, do: %{"model_choice" => built.stored}

    {:ok, :ok} =
      Repo.transact(fn ->
        {:ok, Stages.claim_sessions!(run, %{}, Map.get(built, :sessions, %{}), first)}
      end)

    # The run's key rows, as the claim stores them, in place of those of the gateway's run.
    Repo.delete_all(from(k in ModelKey, where: k.run_id == ^ctx.gateway_run.id))
    rows = for key <- Map.get(built, :keys, []), do: Map.take(key, ModelKey.fields())
    rows = Enum.map(rows, &Map.put(&1, :run_id, ctx.gateway_run.id))
    {count, _rows} = Repo.insert_all(ModelKey, rows)
    ^count = length(rows)

    Map.merge(ctx, %{work_item: work_item, dispatch_run: run})
  end

  defp build_stage(names, extra \\ %{}),
    do: stage(@build, "Build", workflows(names), Map.merge(%{"shared_run" => true}, extra))

  defp request(ctx, body, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    body = if is_binary(body), do: body, else: Jason.encode!(body)
    target = "/v1/runs/#{Keyword.get(opts, :run_id, ctx.gateway_run.node_run_id)}/next-session"

    build_conn()
    |> Plug.Conn.assign(:raw_body, body)
    |> signed_post(key.key_id, seed, body,
      target: target,
      content_type: "application/json",
      delivery: nil
    )
  end

  # The run contract's fixtures of the pattern.
  defp request_fixtures(pattern), do: @run_fixtures |> Path.join(pattern) |> Path.wildcard()

  # The run as one that a member named a change request of `collection` for, by default
  # its target's, with the base `base` stored for the working folder on the run's target
  # and for the change request's folder, `folder`, on its collection's target, and the
  # base `base` stored for the folder `@folder`, which the run does not list.
  defp named_with_bases!(ctx, base, collection \\ nil) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    target = WorkItem.target(work_item)
    collection = collection || target.collection_external_ref

    other =
      if collection == target.collection_external_ref,
        do: target,
        else: %{target | collection_external_ref: collection, path: "acme/" <> collection}

    seen =
      Apiary.DeliveryFixtures.seen_change_request_fixture(work_item.organisation_id,
        collection: collection,
        adapter_id: work_item.adapter_id
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^ctx.dispatch_run.id),
        set: [named_change_request_id: seen.id]
      )

    # The run's documents, as its claim stored them, list it.
    run = Repo.get_by!(Run, dispatch_run_id: ctx.dispatch_run.id)
    listed = [%{"collection" => collection, "ref" => seen.external_ref, "why" => "named"}]

    documents =
      (run.run_documents || "{}") |> Jason.decode!() |> Map.put("change_requests", listed)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [run_documents: Jason.encode!(documents)]
      )

    :ok =
      Apiary.Runs.Target.insert_new(
        work_item.organisation_id,
        work_item.workspace_id,
        [
          target,
          other
        ]
        |> Enum.uniq()
      )

    target_id = Apiary.Runs.Target.dispatched_id(work_item.workspace_id, ctx.dispatch_run.id)

    other_id =
      Repo.one!(from t in Apiary.Runs.Target.by_key(work_item.workspace_id, other), select: t.id)

    folder =
      Apiary.Runs.RunCredentials.folder_name(%{collection: collection, ref: seen.external_ref})

    {:ok, _posted} =
      Apiary.Findings.post(
        work_item,
        %{run_id: ctx.gateway_run.id, dispatch_run_id: ctx.dispatch_run.id},
        %{
          bases: [
            %{target_id: target_id, name: ".", base: base},
            %{target_id: other_id, name: folder, base: base},
            %{target_id: target_id, name: @folder, base: base}
          ],
          events: []
        }
      )

    Map.merge(ctx, %{folder: folder, target_id: target_id, other_id: other_id})
  end

  # The stored bases of the work item, `{target id, name}` by base.
  defp stored_bases(ctx) do
    Repo.all(
      from b in Apiary.Findings.Base,
        where: b.work_item_id == ^ctx.work_item.id,
        select: {{b.target_id, b.name}, b.base}
    )
    |> Map.new()
  end

  # The run's events start session 1, as those of a run that asks for the session after
  # it do. A request that ends the run stores no report of the session, so only this
  # event says that the session ran.
  defp session_started!(ctx) do
    Apiary.RunEventsFixtures.events_fixture(ctx.gateway_run, [
      {1, "session.started", Apiary.RunEventsFixtures.session_started_data()}
    ])

    :ok
  end

  defp ended(session, state \\ "succeeded", reason \\ nil),
    do: %{"session" => session, "state" => state, "reason" => reason}

  # The run stores the verdict `verdict` during its session, as a run does through the run API.
  defp verdict!(ctx, verdict) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, ctx.dispatch_run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)),
        "verdict",
        %{"verdict" => verdict},
        stage_id: ctx.dispatch_run.stage_id
      )

    :ok
  end

  defp sessions(ctx),
    do:
      Repo.all(
        from s in Session,
          where: s.dispatch_run_id == ^ctx.dispatch_run.id,
          order_by: s.sequence,
          select: {s.sequence, s.forager_session, s.workflow, s.response}
      )

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp comment!(work_item, n, body) do
    at = DateTime.add(DateTime.utc_now(:second), n, :second)

    Repo.insert!(%Comment{
      organisation_id: work_item.organisation_id,
      item_id: work_item.item_id,
      external_ref: "c#{n}",
      url: "https://forge.example.com/northwind/storefront/issues/12#c#{n}",
      author_name: "Avery Example",
      author_kind: :person,
      body: body,
      body_format: "markdown",
      source_created_at: at,
      source_updated_at: at
    })
  end

  defp answer_limit!(bytes) do
    Application.put_env(:apiary, Stages, session_answer_limit: bytes)
    on_exit(fn -> Application.delete_env(:apiary, Stages) end)
  end

  describe "a signed request" do
    setup ctx do
      shared!(ctx, [
        build_stage(~w(plan-the-build write-acceptance-checks)),
        stage(@verify, "Verify", workflows(["verify-a-ticket"]))
      ])
    end

    test "returns session 2 for the end of session 1, with the workspace's runtime and model",
         ctx do
      :ok = verdict!(ctx, "passed")
      conn = request(ctx, ended(1))
      assert signed_answer?(conn)
      assert ["application/json" <> _] = get_resp_header(conn, "content-type")
      body = json_response(conn, 200)

      assert %{
               "next" => "session",
               "session" => 2,
               "workflow" => "write-acceptance-checks",
               "time_limit_minutes" => 180,
               "type_settings" => %{"full_suite" => false},
               "inputs" => %{"version" => 1, "work_item" => %{}, "run" => %{}}
             } = body

      refute Map.has_key?(body, "full_suite")

      # The workspace's choice has no model: the provider's default model.
      assert %{"runtime" => "claude", "model" => model, "provider_models" => [_ | _]} =
               body["model_choice"]

      assert model == ctx.gateway_run.run_settings["model"]
      refute Map.has_key?(body, "model_provider_credential_name")

      assert String.starts_with?(conn.resp_body, ~s({"next":"session","session":2,))

      assert [{1, 1, "plan-the-build", _}, {2, nil, "write-acceptance-checks", nil}] =
               sessions(ctx)
    end

    test "keeps the model of the claim: a choice saved after the claim changes nothing",
         ctx do
      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(ctx.scope, {:workspace, "write-acceptance-checks"}, %{
          provider: ctx.provider.public_id,
          model: "claude-sonnet-5-5"
        })

      :ok = verdict!(ctx, "passed")
      body = json_response(request(ctx, ended(1)), 200)

      assert body["model_choice"]["model"] == ctx.gateway_run.run_settings["model"]
      refute Map.has_key?(body, "model_provider_credential_name")
    end

    @tag :contract
    test "every 200 body is valid against the run contract's answer", ctx do
      :ok = verdict!(ctx, "passed")
      assert answer_valid?(json_response(request(ctx, ended(1)), 200))
      :ok = verdict!(ctx, "passed")
      assert answer_valid?(json_response(request(ctx, ended(2)), 200))
    end

    @tag :contract
    test "every refusal body is valid against the run contract's next-session refusal",
         ctx do
      refusals =
        [
          request(ctx, ended(1), run_id: Ecto.UUID.generate()),
          request(ctx, Jason.encode!(ended(1)) <> String.duplicate(" ", 4 * 1024)),
          request(ctx, "not json"),
          request(ctx, ended(1, "paused")),
          request(ctx, Map.put(ended(1), "must_understand", ["/zz"])),
          request(ctx, Map.put(ended(1), "must_understand", "x"))
        ]

      :ok = verdict!(ctx, "passed")
      assert request(ctx, ended(2)).status == 200
      mismatch = request(ctx, ended(1))

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [state: :ended, end_cause: :run_ended]
        )

      finished = request(ctx, ended(3))

      assert Enum.map(refusals ++ [mismatch, finished], & &1.status) ==
               [404, 413, 400, 400, 400, 400, 409, 409]

      for conn <- refusals ++ [mismatch, finished],
          do: assert(refusal_valid?(conn), conn.resp_body)
    end

    test "ignores a member the schema does not define, whatever its name, unless must_understand lists it",
         ctx do
      :ok = verdict!(ctx, "passed")
      first = request(ctx, ended(1))
      assert first.status == 200

      unknown =
        ended(1)
        |> Map.put(String.duplicate("x", 65), true)
        |> Map.put("", true)
        |> Map.put("verdict", "passed")
        |> Map.put("type_settings", %{"foo" => true})
        |> Map.put("Must_Understand", ["/zz"])

      # A repeat of session 1 gets the stored answer, byte for byte.
      for body <- [
            unknown,
            Map.put(unknown, "must_understand", []),
            Map.put(unknown, "must_understand", ["/session", "/state", "/reason"])
          ] do
        conn = request(ctx, body)
        assert {conn.status, conn.resp_body} == {200, first.resp_body}, inspect(body)
      end

      # No member below type_settings is read: a list with one is refused.
      for list <- [
            ["/verdict"],
            ["/type_settings"],
            ["/type_settings/foo"],
            ["/zz"],
            ["/must_understand"],
            ["/Session"],
            ["/session", "/session"],
            ["/session\n"],
            ["/session~2"],
            ["/" <> String.duplicate("s", 256)],
            Enum.map(1..33, &"/session#{&1}"),
            nil,
            "/session"
          ] do
        assert %{"error" => "invalid_request", "names" => ["must_understand"]} =
                 json_response(request(ctx, Map.put(unknown, "must_understand", list)), 400),
               inspect(list)
      end
    end

    test "reads every member the request's schema defines, and no other" do
      schema = Path.join(@run_fixtures, "../next-session-request.schema.json")
      defined = Apiary.MustUnderstandPointers.schema(schema)

      assert Apiary.MustUnderstandPointers.reads(
               ApiaryWeb.Contract.RunApi.Body.next_session_reads()
             ) == defined
    end

    test "checks a run the stage runner did not queue before the body: 404 for a long body",
         ctx do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [stage_id: nil]
        )

      conn = request(ctx, Jason.encode!(ended(1)) <> String.duplicate(" ", 4 * 1024))
      assert signed_answer?(conn)
      assert conn.status == 404
      assert conn.resp_body == ~s({"error":"not_found"})
    end

    test "checks a stage that no longer runs the run before the body: 409 for a bad body",
         ctx do
      stored = sessions(ctx)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_state: :escalated)

      for body <- ["not json", ended(1, "paused"), ended(1)] do
        assert json_response(request(ctx, body), 409) == %{
                 "error" => "run_ended",
                 "message" => "Close the run. It ended, so it starts no more sessions."
               },
               inspect(body)
      end

      assert sessions(ctx) == stored
    end

    test "checks a run that no claim of a shared stage registered before the body: 404",
         ctx do
      too_large = Jason.encode!(ended(1)) <> String.duplicate(" ", 4 * 1024)

      # A run with no session recorded, then also a run record with no settings of a claim.
      {_count, _rows} =
        Repo.delete_all(from s in Session, where: s.dispatch_run_id == ^ctx.dispatch_run.id)

      for unregister <- [
            fn -> :ok end,
            fn ->
              {1, _rows} =
                Repo.update_all(from(r in Run, where: r.id == ^ctx.gateway_run.id),
                  set: [session_settings: nil]
                )
            end
          ] do
        unregister.()

        for body <- ["not json", too_large, Map.put(ended(1), "verdict", "passed")] do
          conn = request(ctx, body)
          assert signed_answer?(conn)
          assert conn.status == 404, inspect(body)
          assert conn.resp_body == ~s({"error":"not_found"})
        end
      end

      assert sessions(ctx) == []
    end

    test "checks the body before the inputs of the next session: 400, and the run goes on",
         ctx do
      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [item_id: nil]
        )

      :ok = verdict!(ctx, "passed")
      stored = sessions(ctx)
      stage_state = reload(ctx.work_item).stage_state

      assert %{"error" => "invalid_request", "names" => ["body"]} =
               json_response(request(ctx, "not json"), 400)

      assert %DispatchRun{state: :handed_over, end_cause: nil} =
               Repo.get!(DispatchRun, ctx.dispatch_run.id)

      assert sessions(ctx) == stored
      assert reload(ctx.work_item).stage_state == stage_state

      # A valid body reaches the step, which cannot form the inputs.
      assert %{"error" => "run_ended"} = json_response(request(ctx, ended(1)), 409)

      assert %DispatchRun{state: :ended, end_cause: :ticket_gone} =
               Repo.get!(DispatchRun, ctx.dispatch_run.id)
    end

    @tag :contract
    test "the contract's requests before the first session get the claim's session, the same at a repeat",
         ctx do
      run = Repo.get!(DispatchRun, ctx.dispatch_run.id)
      placed = reload(ctx.work_item)
      merged = "next-session-request/before-first-session-merged.json"
      plain = "next-session-request/before-first-session.json"

      conn = request(ctx, File.read!(Path.join(@run_fixtures, merged)))
      assert signed_answer?(conn)
      answer = json_response(conn, 200)
      assert answer_valid?(answer)
      assert %{"next" => "session", "session" => 1} = answer
      assert answer["workflow"] == run.workflow

      # Nothing steps: the run and the work item are as they were.
      assert Repo.get!(DispatchRun, ctx.dispatch_run.id) == run
      assert reload(ctx.work_item) == placed

      assert [{0, 0, _workflow, %{"next" => "session"}}, {1, nil, _first, nil}] = sessions(ctx)

      assert %Session{base: "merged", base_version: "89abcdef0123456789abcdef0123456789abcdef"} =
               Repo.get_by!(Session, dispatch_run_id: run.id, sequence: 0)

      # A repeat, with other members too, gets the same bytes, also after a session ended.
      stored = sessions(ctx)
      assert request(ctx, File.read!(Path.join(@run_fixtures, plain))).resp_body == conn.resp_body
      assert sessions(ctx) == stored

      :ok = verdict!(ctx, "passed")
      body = File.read!(Path.join(@run_fixtures, "next-session-request/succeeded-merged.json"))
      assert %{"session" => 2} = Jason.decode!(body)
      assert %{"next" => "session", "session" => 2} = json_response(request(ctx, body), 200)

      assert %Session{draft_version: "0123456789abcdef0123456789abcdef01234567", base: "merged"} =
               Repo.get_by!(Session, dispatch_run_id: run.id, sequence: 1)

      assert request(ctx, File.read!(Path.join(@run_fixtures, plain))).resp_body == conn.resp_body
    end

    @tag :contract
    test "a request before the first session after a reported session, never answered, is 409 session_mismatch",
         ctx do
      :ok = verdict!(ctx, "passed")
      assert request(ctx, ended(1)).status == 200
      stored = sessions(ctx)

      conn =
        request(
          ctx,
          File.read!(Path.join(@run_fixtures, "next-session-request/before-first-session.json"))
        )

      assert signed_answer?(conn)
      assert refusal_valid?(conn)
      assert %{"error" => "session_mismatch"} = json_response(conn, 409)
      assert sessions(ctx) == stored
    end

    @tag :contract
    test "a base_version that the base of the findings could not store is 400, and writes nothing",
         ctx do
      stored = sessions(ctx)
      body = ended(1) |> Map.merge(%{"base" => "merged", "base_version" => "main branch"})
      conn = request(ctx, body)
      assert signed_answer?(conn)
      assert refusal_valid?(conn)

      assert %{"error" => "invalid_request", "names" => ["base_version"]} =
               json_response(conn, 400)

      assert sessions(ctx) == stored
    end

    test "after the end, a repeat of the final session gets its stored end; any other request is 409",
         ctx do
      :ok = verdict!(ctx, "passed")
      assert request(ctx, ended(1)).status == 200
      :ok = verdict!(ctx, "passed")
      final = request(ctx, ended(2))
      assert final.resp_body == ~s({"next":"end"})
      stored = sessions(ctx)

      again = request(ctx, ended(2, "failed", "agent_error"))
      assert again.status == 200
      assert again.resp_body == final.resp_body

      for body <- [ended(3), "not json"] do
        assert %{"error" => "run_ended"} = json_response(request(ctx, body), 409), inspect(body)
      end

      assert sessions(ctx) == stored
    end

    test "returns end where no workflow of the stage follows", ctx do
      :ok = verdict!(ctx, "passed")
      assert %{"next" => "session"} = json_response(request(ctx, ended(1)), 200)
      :ok = verdict!(ctx, "passed")
      conn = request(ctx, ended(2))
      assert conn.resp_body == ~s({"next":"end"})
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(ctx.work_item)
    end

    test "a repeat for the same session returns the same bytes and steps the runner once",
         ctx do
      :ok = verdict!(ctx, "passed")
      first = request(ctx, ended(1))
      assert first.status == 200
      stored = sessions(ctx)
      work_item = reload(ctx.work_item)

      # A verdict stored after the step changes nothing for the repeat.
      :ok = verdict!(ctx, "changes-requested")
      again = request(ctx, ended(1, "failed"))

      assert again.status == 200
      assert again.resp_body == first.resp_body
      assert sessions(ctx) == stored
      assert reload(ctx.work_item).stage_entry == work_item.stage_entry
      assert reload(ctx.work_item).updated_at == work_item.updated_at
    end

    test "a session older than the newest the run reported is 409 session_mismatch", ctx do
      :ok = verdict!(ctx, "passed")
      assert request(ctx, ended(2)).status == 200
      stored = sessions(ctx)
      conn = request(ctx, ended(1))
      assert signed_answer?(conn)

      assert json_response(conn, 409) == %{
               "error" => "session_mismatch",
               "message" =>
                 "Send the number of the session that ended last. A later session of this run ended already."
             }

      assert sessions(ctx) == stored
    end

    test "a body outside the run contract's request is 400 invalid_request with the member",
         ctx do
      stored = sessions(ctx)

      message =
        "Send session, state and reason as the run contract's next-session request has them."

      for {body, member} <- [
            {"not json", "body"},
            {"[]", "body"},
            {%{"state" => "succeeded", "reason" => nil}, "session"},
            {ended(0), "state"},
            {ended(1.0), "session"},
            {ended(1, "paused"), "state"},
            {%{"session" => 1, "state" => "succeeded"}, "reason"},
            {ended(1, "succeeded", "Timeout"), "reason"},
            {ended(1, "cancelled"), "reason"},
            {ended(1, "failed", "timeout"), "reason"},
            {ended(1, "cancelled", "gateway_lost"), "reason"},
            {Map.put(ended(1), "must_understand", ["/verdict"]), "must_understand"}
          ] do
        conn = request(ctx, body)
        assert signed_answer?(conn)

        assert json_response(conn, 400) == %{
                 "error" => "invalid_request",
                 "names" => [member],
                 "message" => message
               },
               "#{inspect(body)}"
      end

      assert sessions(ctx) == stored
    end

    test "the vendored request fixtures: each valid and closed one is read, each invalid one is 400",
         ctx do
      valid = request_fixtures("next-session-request/*.json")
      invalid = request_fixtures("invalid/next-session-request-*.json")
      closed = request_fixtures("closed/next-session-request-*.json")
      assert length(valid) == 16
      assert length(invalid) == 33
      assert length(closed) == 4

      for file <- valid ++ closed do
        assert {:ok, _report} = ApiaryWeb.Contract.RunApi.Body.next_session(File.read!(file)),
               file
      end

      for file <- invalid do
        assert json_response(request(ctx, File.read!(file)), 400)["error"] == "invalid_request",
               file
      end

      # A closed fixture reads as the fixture without its undefined member.
      for file <- closed do
        document = file |> File.read!() |> Jason.decode!()

        assert ApiaryWeb.Contract.RunApi.Body.next_session(File.read!(file)) ==
                 ApiaryWeb.Contract.RunApi.Body.next_session(
                   Jason.encode!(
                     Map.take(
                       document,
                       ~w(session state reason draft_version base base_version change_requests)
                     )
                   )
                 ),
               file
      end
    end

    test "the body reader refuses each vendored invalid request on its member" do
      members = %{
        "base-rebased" => "base",
        "base-version-empty" => "base_version",
        "cancelled-without-reason" => "reason",
        "change-requests-17-entries" => "change_requests",
        "change-requests-base-rebased" => "change_requests[0].base",
        "change-requests-base-version-empty" => "change_requests[0].base_version",
        "change-requests-draft-version-line-feed" => "change_requests[0].draft_version",
        "change-requests-empty" => "change_requests",
        "change-requests-entry-string" => "change_requests[0]",
        "change-requests-entry-without-name" => "change_requests[0].name",
        "change-requests-name-65-characters" => "change_requests[0].name",
        "change-requests-name-empty" => "change_requests[0].name",
        "change-requests-name-leading-hyphen" => "change_requests[0].name",
        "change-requests-name-slash" => "change_requests[0].name",
        "change-requests-name-upper-case" => "change_requests[0].name",
        "must-understand-change-requests-names" => "must_understand",
        "draft-version-257-characters" => "draft_version",
        "draft-version-empty" => "draft_version",
        "draft-version-line-feed" => "draft_version",
        "must-understand-draft" => "must_understand",
        "reason-gateway-lost-state-cancelled" => "reason",
        "reason-interrupted-state-succeeded" => "reason",
        "reason-timeout-state-failed" => "reason",
        "reason-upper-case" => "reason",
        "session-0-with-reason" => "reason",
        "session-0-with-state" => "state",
        "session-1-without-state" => "state",
        "session-minus-1" => "session",
        "session-string" => "session",
        "state-paused" => "state",
        "state-unknown" => "state",
        "without-reason" => "reason",
        "without-session" => "session"
      }

      read =
        for path <- request_fixtures("invalid/next-session-request-*.json"),
            into: %{} do
          name =
            Path.basename(path, ".json") |> String.replace_prefix("next-session-request-", "")

          {name, ApiaryWeb.Contract.RunApi.Body.next_session(File.read!(path))}
        end

      assert read ==
               Map.new(members, fn {name, member} ->
                 {name, {:error, :invalid_request, member}}
               end)
    end

    test "the body reader reads session 0 and the versions of the change request and its base" do
      read =
        &ApiaryWeb.Contract.RunApi.Body.next_session(File.read!(Path.join(@run_fixtures, &1)))

      assert read.("next-session-request/before-first-session.json") ==
               {:ok,
                %{
                  session: 0,
                  state: nil,
                  reason: nil,
                  draft_version: nil,
                  base: nil,
                  base_version: nil,
                  change_requests: []
                }}

      assert read.("next-session-request/before-first-session-merged.json") ==
               {:ok,
                %{
                  session: 0,
                  state: nil,
                  reason: nil,
                  draft_version: nil,
                  base: "merged",
                  base_version: "89abcdef0123456789abcdef0123456789abcdef",
                  change_requests: []
                }}

      assert read.("next-session-request/succeeded-conflicted.json") ==
               {:ok,
                %{
                  session: 2,
                  state: "succeeded",
                  reason: nil,
                  draft_version: "0123456789abcdef0123456789abcdef01234567",
                  base: "conflicted",
                  base_version: "89abcdef0123456789abcdef0123456789abcdef",
                  change_requests: []
                }}

      # Present, each is checked: null is not absent. 256 characters is the most, counted
      # as code points.
      for {member, value, valid} <- [
            {"draft_version", nil, false},
            {"base", nil, false},
            {"base_version", nil, false},
            {"base", "Merged", false},
            {"base_version", 1, false},
            {"draft_version", String.duplicate("é", 256), true},
            {"draft_version", String.duplicate("é", 257), false},
            {"base_version", "a\rb", true}
          ] do
        body = Jason.encode!(Map.put(ended(2), member, value))
        read = ApiaryWeb.Contract.RunApi.Body.next_session(body)

        if valid,
          do: assert(match?({:ok, _}, read), member),
          else: assert(read == {:error, :invalid_request, member}, inspect({member, value}))
      end
    end

    test "the body reader reads the folders of change_requests, and refuses one name twice" do
      read =
        &ApiaryWeb.Contract.RunApi.Body.next_session(File.read!(Path.join(@run_fixtures, &1)))

      assert {:ok, %{base: "current", change_requests: [one, two]}} =
               read.("next-session-request/change-requests-two-folders.json")

      assert one == %{
               name: "r-1001-34-5d41402a",
               draft_version: "fedcba9876543210fedcba9876543210fedcba98",
               base: "merged",
               base_version: "89abcdef0123456789abcdef0123456789abcdef"
             }

      assert two == %{
               name: "r-1001-35-7c6a180b",
               draft_version: "0123456789abcdef0123456789abcdef01234567",
               base: nil,
               base_version: nil
             }

      twice = %{"name" => "r-1001-34-5d41402a"}
      body = Map.put(ended(2), "change_requests", [twice, %{"name" => "r-2"}, twice])

      assert ApiaryWeb.Contract.RunApi.Body.next_session(Jason.encode!(body)) ==
               {:error, :invalid_request, "change_requests[2].name"}
    end

    test "a named run's change_requests are read with must_understand, and each merge replaces the base of its folder",
         ctx do
      ctx = named_with_bases!(ctx, @old, "R_web")
      :ok = verdict!(ctx, "passed")

      body =
        Map.merge(ended(1), %{
          "base" => "merged",
          "base_version" => @new,
          "change_requests" => [
            %{"name" => ctx.folder, "base" => "merged", "base_version" => @newer},
            %{"name" => @folder, "base" => "merged", "base_version" => @new},
            %{"name" => "r-1001-35-7c6a180b", "base" => "merged", "base_version" => @new}
          ],
          "must_understand" => ["/change_requests", "/change_requests/0/name"]
        })

      assert %{"next" => "session", "session" => 2} = json_response(request(ctx, body), 200)

      # The listed change request's base is replaced on its collection's target. A folder
      # that the run does not list, stored or not, is not.
      replaced = %{
        {ctx.target_id, "."} => @new,
        {ctx.other_id, ctx.folder} => @newer,
        {ctx.target_id, @folder} => @old
      }

      assert stored_bases(ctx) == replaced

      # A repeat gets the stored answer and replaces nothing.
      repeat = put_in(body, ["change_requests", Access.at(0), "base_version"], @old)
      assert %{"session" => 2} = json_response(request(ctx, repeat), 200)
      assert stored_bases(ctx) == replaced
    end

    test "a folder whose base is conflicted, current or has no base_version replaces nothing",
         ctx do
      ctx = named_with_bases!(ctx, @old)
      :ok = verdict!(ctx, "passed")

      body =
        Map.merge(ended(1), %{
          "base" => "current",
          "base_version" => @new,
          "change_requests" => [
            %{"name" => ctx.folder, "base" => "conflicted", "base_version" => @new},
            %{"name" => @folder, "base" => "merged"}
          ]
        })

      stored = stored_bases(ctx)
      assert json_response(request(ctx, body), 200)
      assert stored_bases(ctx) == stored
      assert Map.values(stored) == [@old, @old, @old]
    end

    test "one name twice, or a base_version a base could not store, is 400 and writes nothing",
         ctx do
      ctx = named_with_bases!(ctx, @old)
      stored = sessions(ctx)
      bases = stored_bases(ctx)
      merged = %{"name" => ctx.folder, "base" => "merged", "base_version" => @new}

      for {folders, member} <- [
            {[merged, merged], "change_requests[1].name"},
            {[%{merged | "base_version" => "main branch"}], "change_requests[0].base_version"}
          ] do
        conn = request(ctx, Map.put(ended(1), "change_requests", folders))
        assert refusal_valid?(conn)

        assert %{"error" => "invalid_request", "names" => [^member]} =
                 json_response(conn, 400)
      end

      assert sessions(ctx) == stored
      assert stored_bases(ctx) == bases
    end

    test "a body over 4 KiB is 413 payload_too_large and writes nothing", ctx do
      stored = sessions(ctx)
      body = Jason.encode!(ended(1)) <> String.duplicate(" ", 4 * 1024)
      conn = request(ctx, body)
      assert signed_answer?(conn)
      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
      assert sessions(ctx) == stored
    end

    test "another gateway's run, an unknown run and a malformed id are the same 404", ctx do
      %{scope: scope} = sign_up_fixture()
      other_key = sealed_run_fixture(scope).secrets_key
      stored = sessions(ctx)

      answers =
        for conn <- [
              request(ctx, ended(1), key: other_key),
              request(ctx, ended(1), run_id: Ecto.UUID.generate()),
              request(ctx, ended(1), run_id: "not-a-run")
            ] do
          assert signed_answer?(conn)
          {conn.status, conn.resp_body}
        end

      assert Enum.uniq(answers) == [{404, ~s({"error":"not_found"})}]
      assert sessions(ctx) == stored
    end

    test "a request signed with the wrong key is 401, unsigned", ctx do
      conn = request(ctx, ended(1), key: {elem(ctx.key, 0), :crypto.strong_rand_bytes(32)})
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert get_resp_header(conn, "x-qory-signature-ed25519") == []
    end

    test "a run whose run of the queue ended is 409 run_ended and writes nothing", ctx do
      stored = sessions(ctx)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [state: :ended, end_cause: :run_ended]
        )

      conn = request(ctx, ended(1))
      assert signed_answer?(conn)

      assert json_response(conn, 409) == %{
               "error" => "run_ended",
               "message" => "Close the run. It ended, so it starts no more sessions."
             }

      assert sessions(ctx) == stored
    end

    test "a run a member cancelled is 409 run_ended and writes nothing", ctx do
      stored = sessions(ctx)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.gateway_run.id),
          set: [state: "running"]
        )

      {:ok, _cancelled} = Apiary.Runs.cancel(ctx.scope, Repo.get!(Run, ctx.gateway_run.id))

      assert json_response(request(ctx, ended(1)), 409) == %{
               "error" => "run_ended",
               "message" => "Close the run. A member cancelled it, so it starts no more sessions."
             }

      assert sessions(ctx) == stored
    end

    test "a run whose ticket is gone ends ticket_gone and is 409 run_ended", ctx do
      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [item_id: nil]
        )

      stored = sessions(ctx)
      :ok = session_started!(ctx)
      :ok = verdict!(ctx, "passed")
      conn = request(ctx, ended(1))
      assert signed_answer?(conn)

      assert json_response(conn, 409) == %{
               "error" => "run_ended",
               "message" =>
                 "Close the run. The ticket of its work item is no longer in Qory Apiary, so the run ended."
             }

      assert %DispatchRun{state: :ended, end_cause: :ticket_gone, result_outcome: :error} =
               Repo.get!(DispatchRun, ctx.dispatch_run.id)

      assert sessions(ctx) == stored
      assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)

      assert [%Escalation{cause: :run_stopped, points: [point]}] =
               Repo.all(from e in Escalation, where: e.work_item_id == ^ctx.work_item.id)

      assert point["text"] ==
               "The work item's ticket is no longer in Qory Apiary, so the stage stopped partway."

      assert point["fix"] == "Close the work item, or take the ticket in again."

      # The repeat finds the run ended.
      assert %{"error" => "run_ended"} = json_response(request(ctx, ended(1)), 409)
    end
  end

  describe "a run of a work item with a change request, at a stage without shared_run" do
    setup ctx do
      names = ~w(plan-the-build write-acceptance-checks)
      shared!(ctx, [stage(@build, "Build", workflows(names))], true)
    end

    test "gets its documents' session before the first, the end after it, and its repeats",
         ctx do
      before =
        File.read!(Path.join(@run_fixtures, "next-session-request/before-first-session.json"))

      placed = reload(ctx.work_item)

      conn = request(ctx, before)
      assert signed_answer?(conn)
      answer = json_response(conn, 200)
      assert answer_valid?(answer)
      assert %{"next" => "session", "session" => 1, "workflow" => "plan-the-build"} = answer
      assert %{"runtime" => _runtime} = answer["model_choice"]

      ended = request(ctx, ended(1))
      assert signed_answer?(ended)
      assert json_response(ended, 200) == %{"next" => "end"}
      assert reload(ctx.work_item) == placed

      # The run's last answer was the end: each answered request still gets its answer,
      # and any other is refused.
      assert request(ctx, ended(1)).resp_body == ended.resp_body
      assert request(ctx, before).resp_body == conn.resp_body
      assert %{"error" => "run_ended"} = json_response(request(ctx, ended(2)), 409)

      assert [{0, 0, _, %{"next" => "session"}}, {1, 1, "plan-the-build", nil}] = sessions(ctx)
    end
  end

  describe "a Build loop that writes in implement-changes and reads in review-changes" do
    setup ctx do
      body = [
        %{"workflow" => "implement-changes"},
        %{"workflow" => "review-changes", "access" => "read"}
      ]

      shared!(ctx, [
        stage(@build, "Build", [%{"loop" => %{"rounds" => 3, "body" => body}}], %{
          "shared_run" => true
        })
      ])
    end

    # The process entry of review-changes sets read. The run has one access level, which
    # only its documents have: `session_access` lowers the session.
    @tag :contract
    test "answers review-changes with session_access read in each round, and implement-changes with none",
         ctx do
      for {session, workflow} <- [
            {2, "review-changes"},
            {3, "implement-changes"},
            {4, "review-changes"}
          ] do
        if workflow == "implement-changes", do: verdict!(ctx, "changes-requested")
        body = json_response(request(ctx, ended(session - 1)), 200)

        assert %{"next" => "session", "session" => ^session, "workflow" => ^workflow} = body
        refute Map.has_key?(body, "access")
        assert_level(body, if(workflow == "review-changes", do: "read"))
      end
    end
  end

  # The level that the answer `body` holds its session to, nil for none: a valid answer
  # has `session_access` and lists it in `must_understand`, or has neither.
  defp assert_level(body, nil) do
    refute Map.has_key?(body, "session_access")
    refute Map.has_key?(body, "must_understand")
    assert answer_valid?(body)
  end

  defp assert_level(body, level) do
    assert %{"session_access" => ^level, "must_understand" => ["/session_access"]} = body
    assert answer_valid?(body)
  end

  describe "a shared run whose entries set levels" do
    # The Build stage as one run of three entries, each with its level in `levels`, nil
    # for none.
    defp build_levels(levels) do
      ~w(plan-the-build review-changes write-acceptance-checks)
      |> workflows()
      |> Enum.zip_with(levels, &if(&2, do: Map.put(&1, "access", &2), else: &1))
      |> then(&stage(@build, "Build", &1, %{"shared_run" => true}))
    end

    defp levels!(ctx, levels) do
      for {level, session} <- Enum.with_index(levels, 1) do
        before = %{"session" => 0, "state" => nil, "reason" => nil}
        if session > 1, do: verdict!(ctx, "passed")
        report = if session == 1, do: before, else: ended(session - 1)
        body = json_response(request(ctx, report), 200)

        assert %{"next" => "session", "session" => ^session} = body
        assert_level(body, level)
      end
    end

    # write-no-push shares a run with read alone.
    for levels <- [[nil, "read", nil], ["read", "write-no-push", "read"], [nil, nil, nil]] do
      @tag :contract
      test "answers each session with the level of its entry: #{inspect(levels)}", ctx do
        ctx |> shared!([build_levels(unquote(levels))]) |> levels!(unquote(levels))
      end
    end

    @tag :contract
    test "keeps the level of the claim after a later save of the process", ctx do
      ctx = shared!(ctx, [build_levels([nil, "read", nil])])

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [build_levels([nil, nil, nil])]
      }

      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)
      levels!(ctx, [nil, "read", nil])
    end

    @tag :contract
    test "has no level where the run's claim kept none", ctx do
      ctx = shared!(ctx, [build_levels([nil, "read", nil])])
      run = Repo.get!(Run, ctx.gateway_run.id)

      settings =
        Map.new(run.session_settings, fn {k, v} -> {k, Map.delete(v, "session_access")} end)

      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [session_settings: settings])

      levels!(ctx, [nil, nil, nil])
    end

    @tag :contract
    test "lists the level in must_understand beside a held base" do
      next = %{
        session: 2,
        workflow: "review-changes",
        model_choice: nil,
        model_provider_credential_name: nil,
        time_limit_minutes: 180,
        type_settings: nil,
        session_access: "read",
        base_held: true,
        inputs: %{"version" => 1}
      }

      body = {:session, next} |> Wire.next_session() |> Jason.encode!() |> Jason.decode!()

      assert %{"base_held" => true, "session_access" => "read"} = body
      assert body["must_understand"] == ["/base_held", "/session_access"]
      assert answer_valid?(body)
    end
  end

  # qory runs an agent hook as a session after a workflow session, with the next session
  # number and no next-session request, so the numbers the run reports can skip one.
  describe "a gap in the session numbers" do
    setup ctx do
      shared!(ctx, [
        build_stage(~w(plan-the-build write-acceptance-checks implement-changes review-changes))
      ])
    end

    # The names of the session rows on the run page, once the run has `events`; with none,
    # the events the run has.
    defp page_names(ctx, events) do
      if events != [] do
        events_fixture(
          ctx.gateway_run,
          [{1, "run.started", started_data()}] ++
            for({{type, data}, i} <- Enum.with_index(events, 2), do: {i, type, data})
        )
      end

      {:ok, run} = Projector.project(ctx.gateway_run)

      {:ok, lv, _html} =
        live(
          log_in_user(build_conn(), ctx.scope.user),
          ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/runs/#{run.number}"
        )

      lv
      |> element("#prepare-machine")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".q-prep-name")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
      |> Enum.filter(&String.starts_with?(&1, "Start session"))
    end

    defp report!(ctx, session) do
      :ok = verdict!(ctx, "passed")
      json_response(request(ctx, ended(session)), 200)
    end

    test "after a gap, session 4 steps on with the answers in sequence, and the page lists session 3",
         ctx do
      assert %{"session" => 2} = report!(ctx, 1)
      assert %{"session" => 3, "workflow" => "implement-changes"} = report!(ctx, 2)
      assert %{"session" => 4, "workflow" => "review-changes"} = report!(ctx, 4)

      assert [
               {1, 1, "plan-the-build", _},
               {2, 2, "write-acceptance-checks", _},
               {3, 4, "implement-changes", _},
               {4, nil, "review-changes", nil}
             ] = sessions(ctx)

      # The run's events: session 3 is the agent hook's, which sent no next-session request.
      events =
        for n <- 1..4,
            event <- [
              {"session.started", session_started_data(%{"session" => n})},
              {"session.exited", %{"session" => n, "state" => "succeeded", "exit_code" => 0}}
            ],
            do: event

      assert page_names(ctx, events) == [
               "Start session: plan-the-build",
               "Start session: write-acceptance-checks",
               "Start session: write-acceptance-checks (2)",
               "Start session: implement-changes"
             ]
    end

    test "the run page lists a row for each session, with no gap", ctx do
      report!(ctx, 1)
      report!(ctx, 2)
      report!(ctx, 4)

      events =
        for n <- [1, 2, 4],
            event <- [
              {"session.started", session_started_data(%{"session" => n})},
              {"session.exited", %{"session" => n, "state" => "succeeded", "exit_code" => 0}}
            ],
            do: event

      assert page_names(ctx, events) == [
               "Start session: plan-the-build",
               "Start session: write-acceptance-checks",
               "Start session: implement-changes"
             ]
    end

    test "the run page names each session by its workflow, a workflow that ran before with its count",
         ctx do
      :ok =
        Processes.record_declared(ctx.scope.workspace, %{
          "plan-the-build" => %{access: :read, name: "Plan the build"},
          "write-acceptance-checks" => %{access: :read, name: "Write the checks"},
          "implement-changes" => %{access: :read, name: "Implement"},
          "review-changes" => %{access: :read, name: "Review"}
        })

      report!(ctx, 1)
      report!(ctx, 2)

      # The third session runs the first workflow again.
      {1, _rows} =
        Repo.update_all(
          from(s in Session,
            where: s.dispatch_run_id == ^ctx.dispatch_run.id and s.sequence == 3
          ),
          set: [workflow: "plan-the-build"]
        )

      events =
        for n <- 1..3,
            do: {"session.started", session_started_data(%{"session" => n})}

      assert page_names(ctx, events) == [
               "Start session: Plan the build",
               "Start session: Write the checks",
               "Start session: Plan the build (2)"
             ]
    end

    # Reports sessions 1 and 2, then the session `last` with the run's sessions started as
    # `starts` (`{number, bare}`), after the work item's ticket is gone: the run ends.
    # Returns the run of the queue.
    defp ended_after_gap!(ctx, starts, last) do
      report!(ctx, 1)
      report!(ctx, 2)

      events =
        for {{n, bare}, i} <- Enum.with_index(starts, 2),
            do:
              {i, "session.started",
               session_started_data(
                 if bare, do: %{"session" => n, "bare" => true}, else: %{"session" => n}
               )}

      events_fixture(ctx.gateway_run, [{1, "run.started", started_data()} | events])

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [item_id: nil]
        )

      :ok = verdict!(ctx, "passed")
      assert %{"error" => "run_ended"} = json_response(request(ctx, ended(last)), 409)

      # The step rolled back, so the newest row is the one Qory Apiary numbered 3.
      assert {3, nil, "implement-changes", nil} = List.last(sessions(ctx))

      run = Repo.get!(DispatchRun, ctx.dispatch_run.id)
      assert %DispatchRun{state: :ended, end_cause: :ticket_gone} = run
      run
    end

    # The stop cause's line and the work item's line of the run that ended.
    defp assert_ended_after!(ctx, run, n) do
      assert Stages.ended_after_session(run) == n

      assert [%Escalation{points: [point]}] =
               Repo.all(from e in Escalation, where: e.work_item_id == ^ctx.work_item.id)

      assert point["text"] ==
               "The work item's ticket is no longer in Qory Apiary, so the stage stopped partway."

      view = Apiary.WorkItems.ExploreView.explore(reload(ctx.work_item), DateTime.utc_now())
      assert n in ended_after(view)
    end

    test "a run that ends after a gap ended after the place of its last session on the page",
         ctx do
      run = ended_after_gap!(ctx, for(n <- 1..4, do: {n, false}), 4)
      assert_ended_after!(ctx, run, 4)
    end

    test "a session the page leaves out is not counted in the place it ended after", ctx do
      # Session 3 is bare, which the page lists no row for; 4 is an agent hook's.
      run = ended_after_gap!(ctx, [{1, false}, {2, false}, {3, true}, {4, false}, {5, false}], 5)

      assert page_names(ctx, []) == [
               "Start session: plan-the-build",
               "Start session: write-acceptance-checks",
               "Start session: implement-changes",
               "Start session: implement-changes (2)"
             ]

      assert_ended_after!(ctx, run, 4)
    end

    test "once retention deleted the events, the records count the places the page gave",
         ctx do
      # Session 3 is bare, which has no record; 4 is an agent hook's.
      run = ended_after_gap!(ctx, [{1, false}, {2, false}, {3, true}, {4, false}, {5, false}], 5)
      {:ok, _run} = Projector.project(ctx.gateway_run)

      assert Repo.all(
               from r in Apiary.Runs.SessionRecord,
                 where: r.run_id == ^ctx.gateway_run.id,
                 order_by: r.session_number,
                 select: r.session_number
             ) == [1, 2, 4, 5]

      Repo.delete_all(from e in Apiary.Runs.Event, where: e.run_id == ^ctx.gateway_run.id)

      assert Stages.ended_after_session(run) == 4
      view = Apiary.WorkItems.ExploreView.explore(reload(ctx.work_item), DateTime.utc_now())
      assert 4 in ended_after(view)
    end

    # Every `ended_after_session` in `term`, a view of the work item page.
    defp ended_after(%{ended_after_session: n} = map) when is_integer(n),
      do: [n | ended_after(Map.delete(map, :ended_after_session))]

    defp ended_after(%_{} = struct), do: struct |> Map.from_struct() |> ended_after()
    defp ended_after(%{} = map), do: Enum.flat_map(Map.values(map), &ended_after/1)
    defp ended_after(list) when is_list(list), do: Enum.flat_map(list, &ended_after/1)
    defp ended_after(_other), do: []

    test "the newest session again is replayed and a lower one is refused, as before", ctx do
      report!(ctx, 1)
      :ok = verdict!(ctx, "passed")
      second = request(ctx, ended(2))
      assert second.status == 200
      stored = sessions(ctx)

      # Session 2 again: the same answer, and no new record.
      assert request(ctx, ended(2)).resp_body == second.resp_body
      assert sessions(ctx) == stored

      conn = request(ctx, ended(1))
      assert refusal_valid?(conn)

      assert json_response(conn, 409) == %{
               "error" => "session_mismatch",
               "message" =>
                 "Send the number of the session that ended last. A later session of this run ended already."
             }

      assert sessions(ctx) == stored

      # After the gap, session 4 again is replayed too, and session 3 is lower.
      :ok = verdict!(ctx, "passed")
      fourth = request(ctx, ended(4))
      assert fourth.status == 200
      assert request(ctx, ended(4)).resp_body == fourth.resp_body
      assert %{"error" => "session_mismatch"} = json_response(request(ctx, ended(3)), 409)
    end
  end

  describe "the model of a later session, as the claim kept it" do
    defp choose!(ctx, place, attrs) do
      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(
          ctx.scope,
          place,
          Map.put(attrs, :provider, ctx.provider.public_id)
        )

      :ok
    end

    defp next!(ctx, stages) do
      ctx = shared!(ctx, stages)
      :ok = verdict!(ctx, "passed")
      json_response(request(ctx, ended(1)), 200)
    end

    @tag :contract
    test "is the workflow's choice, with its effort and tiers, valid against the answer's schema",
         ctx do
      # The session's model and effort are those of the thinking tier.
      :ok =
        choose!(ctx, {:workspace, "write-acceptance-checks"}, %{
          tiers: %{
            "light" => "claude-haiku-5-5",
            "balanced" => "claude-sonnet-5-5",
            "thinking" => %{"model" => "claude-opus-5-5", "effort" => "max"}
          }
        })

      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{
               "model" => "claude-opus-5-5",
               "effort" => "max",
               "provider_models" => [_ | _],
               "tiers" => %{
                 "light" => "claude-haiku-5-5",
                 "balanced" => "claude-sonnet-5-5",
                 "thinking" => %{"model" => "claude-opus-5-5"}
               }
             } = body["model_choice"]

      assert body["model_choice"]["runtime"] == "claude"
      refute Map.has_key?(body, "model_provider_credential_name")
      assert answer_valid?(body)
    end

    test "is the run's model where the workflow's choice is no longer valid", ctx do
      :ok =
        choose!(ctx, {:workspace, "write-acceptance-checks"}, %{
          tiers: every_tier("claude-sonnet-5-5", "high")
        })

      # A model the provider never had, on every tier, written past the save's checks.
      {1, _rows} =
        Repo.update_all(
          from(c in ModelChoice, where: c.workflow == "write-acceptance-checks"),
          set: [tiers: every_tier("acme-small")]
        )

      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{"runtime" => "claude", "model" => model} = body["model_choice"]
      assert model == ctx.gateway_run.run_settings["model"]
      refute Map.has_key?(body, "model_provider_credential_name")
    end

    test "is the default runtime alone where the session's workflow resolves to no choice",
         ctx do
      # The run's provider comes from the choice of its first workflow alone.
      {:ok, _deleted} = ModelChoices.delete_choice(ctx.scope, :workspace)
      :ok = choose!(ctx, {:workspace, "plan-the-build"}, %{})

      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{"workflow" => "write-acceptance-checks"} = body
      assert body["model_choice"] == %{"runtime" => "claude"}
      refute Map.has_key?(body, "model_provider_credential_name")
    end

    test "is the fallback's where every key of the choice's provider is in cooldown at the claim",
         ctx do
      {:ok, fallback} =
        Connections.create_provider(ctx.scope, %{
          provider: "claude-subscription",
          name: "Fallback keys",
          keys: [%{value_id: "main", value: "sk-ant-oat01-fallback-0123456789"}]
        })

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(ctx.scope, :workspace, %{
          provider: ctx.provider.public_id,
          model: "claude-opus-5-5",
          fallbacks: [fallback_attrs(fallback, every_tier("claude-sonnet-5-5", "high"))]
        })

      key_state!(ctx.provider, "main", until: in_seconds(3600))

      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{"model" => "claude-sonnet-5-5", "effort" => "high"} = body["model_choice"]

      # The run's keys are the fallback's: the session joins with the default model
      # provider credential's group.
      refute Map.has_key?(body, "model_provider_credential_name")
    end

    test "is the workflow's choice on another provider with a free key, not the fall back onto the run's provider",
         ctx do
      {:ok, other} =
        Connections.create_provider(ctx.scope, %{
          provider: "claude-subscription",
          name: "Checkout keys",
          keys: [%{value_id: "main", value: "sk-ant-oat01-other-0123456789"}]
        })

      # A workflow's choice falls back to the workspace's choice, on the run's provider,
      # only while every key of its provider is in cooldown. Checkout keys has a free key.
      :ok =
        choose!(ctx, :workspace, %{
          model: "claude-sonnet-5-5",
          tiers: every_tier("claude-sonnet-5-5", "high")
        })

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(ctx.scope, {:workspace, "write-acceptance-checks"}, %{
          provider: other.public_id,
          model: "claude-opus-5-5"
        })

      ctx = shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
      :ok = verdict!(ctx, "passed")
      body = json_response(request(ctx, ended(1)), 200)

      # Session 2 starts on the first key of Checkout keys, with the choice's model.
      assert %{"runtime" => "claude", "model" => "claude-opus-5-5"} = body["model_choice"]
      assert body["model_provider_credential_name"] == "#{other.public_id}-1"

      # The run keeps the keys of both providers, the default model provider credential's
      # provider's first.
      providers = ctx.gateway_run |> stored_keys() |> Enum.map(& &1.connection_id)
      assert Enum.uniq(providers) == [ctx.provider.id, other.id]
    end

    @tag :contract
    test "is the workflow's choice on its provider, with that provider's first key, where its choice has another provider",
         ctx do
      {:ok, other} =
        Connections.create_provider(ctx.scope, %{
          provider: "claude-subscription",
          name: "Checkout keys",
          keys: [%{value_id: "main", value: "sk-ant-oat01-other-0123456789"}]
        })

      :ok = choose!(ctx, :workspace, %{model: "claude-opus-5-5"})

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(ctx.scope, {:workspace, "write-acceptance-checks"}, %{
          provider: other.public_id,
          model: "claude-sonnet-5-5"
        })

      ctx = shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
      :ok = verdict!(ctx, "passed")
      body = json_response(request(ctx, ended(1)), 200)

      # Session 2 runs on Checkout keys: the choice's model, on its first key, in the
      # member of the run contract's answer, not in the member's former name.
      assert %{"runtime" => "claude", "model" => "claude-sonnet-5-5"} = body["model_choice"]
      assert body["model_provider_credential_name"] == "#{other.public_id}-1"
      refute Map.has_key?(body, "model_credential")
      assert answer_valid?(body)

      # The run keeps the keys of both providers, the default model provider credential's
      # provider's first.
      assert [%ModelKey{default_credential: true} = default | rest] = stored_keys(ctx.gateway_run)
      assert default.connection_id == ctx.provider.id
      assert Enum.map(rest, &{&1.connection_id, &1.name}) == [{other.id, "#{other.public_id}-1"}]
    end

    test "is the workflow's choice on the run's keys where its provider is of the run's key group",
         ctx do
      # A second Anthropic provider: of the key group of the run's provider.
      {:ok, other} =
        Connections.create_provider(ctx.scope, %{
          provider: "anthropic",
          name: "Checkout keys",
          keys: [%{value_id: "main", value: "sk-ant-other-0123456789"}]
        })

      :ok = choose!(ctx, :workspace, %{model: "claude-opus-5-5"})

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(ctx.scope, {:workspace, "write-acceptance-checks"}, %{
          provider: other.public_id,
          model: "claude-sonnet-5-5"
        })

      ctx = shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
      :ok = verdict!(ctx, "passed")
      body = json_response(request(ctx, ended(1)), 200)

      # Session 2 has the choice's model on the group of the default model provider
      # credential, which has the keys of both providers.
      assert %{"runtime" => "claude", "model" => "claude-sonnet-5-5"} = body["model_choice"]
      refute Map.has_key?(body, "model_provider_credential_name")

      assert Enum.map(stored_keys(ctx.gateway_run), &{&1.connection_id, &1.name}) == [
               {ctx.provider.id, "#{ctx.provider.public_id}-1"},
               {other.id, "#{other.public_id}-1"}
             ]
    end

    @tag :contract
    test "is the workflow's runtime with its model where that runtime uses the run's API",
         ctx do
      # The default runtime and a copy of it under another name: it uses the same API.
      release = ModelChoices.default_runtime()
      second = %{release | name: release.name <> "-second", title: release.title <> " second"}
      :ok = Runtimes.put_test_list([release, second])

      :ok =
        choose!(ctx, {:workspace, "write-acceptance-checks"}, %{
          runtime: second.name,
          model: "claude-sonnet-5-5"
        })

      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{"runtime" => runtime, "model" => "claude-sonnet-5-5"} = body["model_choice"]
      assert runtime == second.name
      refute Map.has_key?(body, "model_provider_credential_name")
      assert answer_valid?(body)
    end

    test "ends the claim session_key_missing where the workflow's runtime uses another API of the run's provider",
         ctx do
      release = ModelChoices.default_runtime()
      second = %{release | name: release.name <> "-second", title: release.title <> " second"}
      :ok = Runtimes.put_test_list([release, second])

      # The run's provider with two APIs: the release's runtime uses the first, and the
      # second runtime the other, with another auth.
      providers =
        for provider <- Providers.list() do
          if provider.name == ctx.provider.provider_kind do
            [api] = provider.apis

            other =
              api
              |> Map.put("runtimes", [second.name])
              |> Map.put("auth", %{"scheme" => "bearer"})

            %{provider | apis: [Map.put(api, "runtimes", [release.name]), other]}
          else
            provider
          end
        end

      :ok = Providers.put_test_list(providers)

      # Saved while both workflows run on the release's runtime, then the second
      # workflow's runtime changes: the session would have no key in the run.
      stages = [build_stage(~w(plan-the-build write-acceptance-checks))]
      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)

      :ok =
        choose!(ctx, {:workspace, "write-acceptance-checks"}, %{
          runtime: second.name,
          model: "claude-sonnet-5-5"
        })

      work_item = taken_in_fixture(ctx.scope)
      run = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

      # The claim's guard ends the run first; the build ends it too, where the choice
      # changed after the guard.
      assert {:error,
              %{
                detail:
                  {:session_key_missing, :other_api, "write-acceptance-checks", _api, _provider,
                   "plan-the-build"}
              }} =
               Stages.shared_models(run)

      assert run |> RunSettings.hold() |> RunSettings.build() == {:end, :session_key_missing}
    end

    test "is the run's run_settings where the workflow's runtime is no longer in the catalogue",
         ctx do
      release = ModelChoices.default_runtime()
      second = %{release | name: release.name <> "-second", title: release.title <> " second"}
      :ok = Runtimes.put_test_list([release, second])

      :ok =
        choose!(ctx, {:workspace, "write-acceptance-checks"}, %{
          runtime: second.name,
          model: "claude-sonnet-5-5"
        })

      :ok = Runtimes.put_test_list([release])
      body = next!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])

      assert %{"runtime" => runtime, "model" => model} = body["model_choice"]
      assert runtime == release.name
      assert model == ctx.gateway_run.run_settings["model"]
      refute Map.has_key?(body, "model_provider_credential_name")
    end

    test "is no session: the claim ends session_key_missing where session 1 has no provider's key",
         ctx do
      # No choice for the run's first workflow: session 1 uses the gateway's key, so the
      # run gets no key, and session 2 on a provider would have none.
      {:ok, _deleted} = ModelChoices.delete_choice(ctx.scope, :workspace)
      stages = [build_stage(~w(plan-the-build write-acceptance-checks))]
      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)
      # The choice is made after the save, which refuses it.
      :ok = choose!(ctx, {:workspace, "write-acceptance-checks"}, %{model: "claude-sonnet-5-5"})
      work_item = taken_in_fixture(ctx.scope)
      run = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

      assert run |> RunSettings.hold() |> RunSettings.build() == {:end, :session_key_missing}
    end
  end

  describe "GET work-item of a run in a loop" do
    setup ctx do
      loop = %{
        "loop" => %{"rounds" => 3, "body" => workflows(~w(implement-changes review-changes))}
      }

      shared!(ctx, [stage(@build, "Build", [loop], %{"shared_run" => true})])
    end

    test "has the workflow and the round of the run's newest session", ctx do
      read = fn ->
        {key, seed} = ctx.key
        target = "/v1/runs/#{ctx.gateway_run.node_run_id}/work-item"
        json_response(signed_get(build_conn(), key.key_id, seed, target), 200)["run"]
      end

      assert %{"workflow" => "implement-changes", "round" => 1} = read.()

      # implement-changes stores no verdict: the ring runs review-changes.
      assert %{"workflow" => "review-changes"} = json_response(request(ctx, ended(1)), 200)
      assert %{"workflow" => "review-changes", "round" => 1} = read.()

      :ok = verdict!(ctx, "changes-requested")
      assert %{"workflow" => "implement-changes"} = json_response(request(ctx, ended(2)), 200)
      assert %{"workflow" => "implement-changes", "round" => 2} = read.()
    end
  end

  describe "a run of a work item in no stage" do
    setup ctx do
      stages = [
        stage(@plan, "Plan", []),
        stage(@build, "Build", workflows(["implement-changes"]))
      ]

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)

      # Triage review, a process that picks where the work item starts.
      version =
        Apiary.StagesFixtures.starts_fixture(
          ctx.scope.workspace,
          [
            %{
              "id" => "triage-review",
              "workflow" => "triage-review",
              "when" => %{"feedback" => "new"}
            }
          ],
          "triage-review"
        )

      connection = Apiary.WorkItemsFixtures.ticket_connection_fixture(ctx.scope)

      row =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.scope.workspace.organisation_id,
          adapter_id: connection.adapter_id,
          collection: "R_shop"
        )

      work_item = Apiary.WorkItemsFixtures.source_work_item_fixture(ctx.scope, row)

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [
          first_instruction: "Keep the price of the sale.",
          source_comment: "The basket still shows the old price.",
          source_comment_author: "Avery Example",
          source_comment_at: ~U[2026-12-01 09:30:00.000000Z]
        ]
      )

      {:ok, run} = Repo.transact(fn -> Stages.start_run(work_item.id, 1, version) end)
      Repo.delete_all(from(r in Run, where: r.dispatch_run_id == ^run.id))

      Repo.update_all(from(r in Run, where: r.id == ^ctx.gateway_run.id),
        set: [dispatch_run_id: run.id, started_at: DateTime.utc_now()]
      )

      run = run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok, Stages.claim_sessions!(run, %{}, %{}, %{}, %{entries: [], not_kept: %{}})}
        end)

      %{work_item: work_item, dispatch_run: run}
    end

    test "gets its one session, which holds the base, then the end", ctx do
      first = request(ctx, ended(0, nil))
      assert signed_answer?(first)
      body = json_response(first, 200)
      assert answer_valid?(body)

      assert %{
               "next" => "session",
               "session" => 1,
               "workflow" => "triage-review",
               "base_held" => true,
               "must_understand" => ["/base_held"]
             } = body

      assert json_response(request(ctx, ended(0, nil)), 200) == body
      assert json_response(request(ctx, ended(1)), 200) == %{"next" => "end"}
      assert refusal_valid?(request(ctx, ended(2)))

      assert %WorkItem{stage_id: nil} =
               Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    end

    test "picks the stage where its work item starts, in a verdict that POST verdict checks",
         ctx do
      assert json_response(request(ctx, ended(0, nil)), 200)["session"] == 1

      assert %{"names" => ["stage"], "message" => "Add stage to the verdict: " <> _fix} =
               json_response(post_verdict(ctx, %{"verdict" => "passed"}), 422)

      plan = %{"id" => @plan, "reason" => "The change is ready to build."}

      assert %{
               "names" => ["stage"],
               "message" =>
                 "Set stage.id to a stage where the work item can start (#{@build}). " <>
                   "The stage #{@plan} is not one."
             } ==
               Map.take(
                 json_response(post_verdict(ctx, %{"verdict" => "passed", "stage" => plan}), 422),
                 ["names", "message"]
               )

      build = %{"id" => @build, "reason" => "The change is ready to build."}
      assert json_response(post_verdict(ctx, %{"verdict" => "passed", "stage" => build}), 201)

      assert %WorkItem{stage_id: nil} =
               Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      assert json_response(request(ctx, ended(1)), 200) == %{"next" => "end"}

      assert %WorkItem{stage_id: @build, start_reason: "The change is ready to build."} =
               Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    end

    defp post_verdict(ctx, verdict) do
      {key, seed} = ctx.key
      body = Jason.encode!(verdict)

      build_conn()
      |> Plug.Conn.assign(:raw_body, body)
      |> signed_post(key.key_id, seed, body,
        target: "/v1/runs/#{ctx.gateway_run.node_run_id}/verdict?session=1",
        content_type: "application/json",
        delivery: nil
      )
    end

    test "reads its work item, with no stage, and what it was taken in with", ctx do
      {key, seed} = ctx.key
      target = "/v1/runs/#{ctx.gateway_run.node_run_id}/work-item"
      body = json_response(signed_get(build_conn(), key.key_id, seed, target), 200)
      refute Map.has_key?(body, "ticket")
      assert %{"run" => %{"workflow" => "triage-review"}} = body

      assert [
               %{"kind" => "comment", "by" => %{"name" => "Avery Example"}},
               %{"kind" => "take_in", "note" => "Keep the price of the sale."}
             ] = body["notes"]

      assert body["work_item"]["id"] == ctx.work_item.public_id
      assert %{"stage" => %{"id" => nil, "state" => nil}, "inputs" => []} = body
    end
  end

  describe "the answer's limit" do
    setup ctx do
      shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
    end

    test "leaves out the oldest comments for the answer to fit its limit", ctx do
      for n <- 1..6, do: comment!(ctx.work_item, n, "#{n} " <> String.duplicate("x", 2_000))
      answer_limit!(8_000)
      :ok = verdict!(ctx, "passed")
      conn = request(ctx, ended(1))
      body = json_response(conn, 200)
      assert byte_size(conn.resp_body) <= 8_000
      assert body["inputs"]["comments_omitted"] > 0
      # The next session's inputs have Qory Apiary's highlight colour too.
      assert body["inputs"]["highlight"] == Apiary.Highlight.light()

      assert body["inputs"]["comments_omitted"] + length(body["inputs"]["comments"]) == 6
      assert [%{"body" => "6 " <> _} | _] = Enum.reverse(body["inputs"]["comments"])
    end

    test "inputs that cannot fit with every comment left out end the run inputs_invalid",
         ctx do
      answer_limit!(400)
      :ok = session_started!(ctx)
      :ok = verdict!(ctx, "passed")
      stored = sessions(ctx)
      {conn, log} = ExUnit.CaptureLog.with_log(fn -> request(ctx, ended(1)) end)

      assert [line] =
               log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=inputs_invalid"))

      assert line =~ "run_id=#{ctx.dispatch_run.run_id} work_item=#{ctx.work_item.public_id} "
      assert line =~ "input=inputs rule=size"

      assert json_response(conn, 409) == %{
               "error" => "run_ended",
               "message" =>
                 "Close the run. The input of its next session breaks a rule for the agent's input, such as its size limit, so the run ended."
             }

      assert %DispatchRun{state: :ended, end_cause: :inputs_invalid, result_outcome: :error} =
               Repo.get!(DispatchRun, ctx.dispatch_run.id)

      assert sessions(ctx) == stored
      assert %WorkItem{stage_state: :escalated} = reload(ctx.work_item)

      assert [%Escalation{points: [point]}] =
               Repo.all(from e in Escalation, where: e.work_item_id == ^ctx.work_item.id)

      assert point["text"] ==
               "A value in the ticket or the work item breaks a rule for the agent's input, such as its size limit, so the stage stopped partway."
    end
  end

  describe "a run of a workspace of another domain" do
    # A run of the example domain has no type settings.
    @tag :contract
    test "returns the next session with no type_settings and no full_suite", ctx do
      ctx = %{ctx | scope: with_domain(ctx.scope, "example")}
      ctx = shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
      :ok = verdict!(ctx, "passed")
      body = json_response(request(ctx, ended(1)), 200)

      assert %{"next" => "session", "session" => 2, "workflow" => "write-acceptance-checks"} =
               body

      refute Map.has_key?(body, "type_settings")
      refute Map.has_key?(body, "full_suite")
      assert answer_valid?(body)
    end
  end

  describe "a run of a stage without shared_run" do
    test "is 404 not_found and writes nothing, before the body is read", ctx do
      ctx =
        shared!(ctx, [
          stage(@build, "Build", workflows(~w(plan-the-build write-acceptance-checks)))
        ])

      assert sessions(ctx) == []
      too_large = Jason.encode!(ended(1)) <> String.duplicate(" ", 4 * 1024)

      for body <- [ended(1), "not json", too_large] do
        conn = request(ctx, body)
        assert signed_answer?(conn)
        assert conn.status == 404, inspect(body)
        assert conn.resp_body == ~s({"error":"not_found"})
      end

      assert sessions(ctx) == []
    end
  end

  describe "the feature" do
    test "is 404 not_found, as JSON, where the instance does not have workflow_model", ctx do
      ctx = shared!(ctx, [build_stage(~w(plan-the-build write-acceptance-checks))])
      RunApiStubs.put(:flag, false)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.gateway_run.id),
          set: [features: Apiary.Features.recorded() -- ["workflow_model"]]
        )

      stored = sessions(ctx)
      conn = request(ctx, ended(1))
      assert signed_answer?(conn)
      assert json_response(conn, 404) == %{"error" => "not_found"}
      assert sessions(ctx) == stored
    end
  end
end

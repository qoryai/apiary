defmodule ApiaryWeb.Contract.RunApi.ControllerTest do
  # The run API (`/v1/runs/<run_id>/...`): a run's reads of its work item and its
  # artifacts and its pushes, through its gateway, against the stage runner
  # (`Apiary.Stages`) and `Apiary.Artifacts`, with its files in a store in a folder of the
  # test, and the stubs of the declarations and the feature, and a record of each push
  # (`ApiaryWeb.RunApiStubs`). The stubs and the features are the whole node's, so the
  # module is not async.
  #
  # A POST is sent with its raw body already kept, as `ApiaryWeb.Contract.RawBody` keeps
  # the body of the run endpoint's POSTs, but in "through the whole endpoint", where
  # `ApiaryWeb.Contract.RawBody` reads it.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures

  alias Apiary.Repo
  alias Apiary.Artifacts.{ArtifactFile, Version}
  alias Apiary.Dispatches.{DispatchRun, Inputs}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.Run
  alias Apiary.Stages.{Check, GateDecision, Session}
  alias Apiary.WorkItems.WorkItem
  alias Apiary.SigningKey
  alias ApiaryWeb.Contract.{RawBody, SignedAnswer}
  alias ApiaryWeb.Contract.RunApi.Body
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]
  @moduletag :tmp_dir

  # Explore, the first stage of the software process (`Apiary.Processes`).
  @explore "st_r79kph11eg"

  # What the format check takes as a PNG, and as an SVG (`Apiary.Artifacts.Format`).
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>
  @svg ~s(<svg xmlns="http://www.w3.org/2000/svg"/>)

  setup {Apiary.DataCase, :without_registry}

  setup %{tmp_dir: tmp_dir} do
    :ok = RunApiStubs.install()
    previous = Application.fetch_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))

    on_exit(fn ->
      case previous do
        {:ok, dir} -> Application.put_env(:apiary, :artifacts_dir, dir)
        :error -> Application.delete_env(:apiary, :artifacts_dir)
      end
    end)

    %{scope: scope} = sign_up_fixture()
    fixture = sealed_run_fixture(scope)
    dispatch_run = Repo.get!(DispatchRun, fixture.run.dispatch_run_id)

    work_item =
      Apiary.WorkItems.WorkItem
      |> Repo.get!(dispatch_run.work_item_id)
      |> Repo.preload(:workspace)
      |> Apiary.Stages.at_row()

    %{
      scope: scope,
      run: fixture.run,
      key: fixture.secrets_key,
      dispatch_run: dispatch_run,
      work_item: work_item,
      work_item_workspace: work_item.workspace
    }
  end

  defp other_run do
    %{scope: scope} = sign_up_fixture()
    fixture = sealed_run_fixture(scope)
    dispatch_run = Repo.get!(DispatchRun, fixture.run.dispatch_run_id)

    %{
      run: fixture.run,
      key: fixture.secrets_key,
      dispatch_run: dispatch_run,
      work_item: Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    }
  end

  # A version stored for `ctx`'s work item by its run, outside the run API.
  defp store!(ctx, type, files, opts \\ []) do
    {:ok, version} =
      Apiary.Artifacts.push({:run, ctx.dispatch_run}, ctx.work_item, type, files, opts)

    version
  end

  # A custom type of the workspace: `base_view` `file`, which takes any bytes.
  defp file_type!(ctx, name, size_limit, max_files) do
    {:ok, type} =
      Apiary.Artifacts.create_type(ctx.scope, ctx.work_item_workspace, %{
        "name" => name,
        "base_view" => "file",
        "size_limit" => size_limit,
        "max_files" => max_files
      })

    type
  end

  defp read(ctx, path, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    run_id = Keyword.get(opts, :run_id, ctx.run.node_run_id)
    target = "/v1/runs/#{run_id}" <> path
    signed_get(build_conn(), key.key_id, Keyword.get(opts, :seed, seed), target)
  end

  defp write(ctx, path, body, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    body = if is_binary(body), do: body, else: Jason.encode!(body)
    target = "/v1/runs/#{Keyword.get(opts, :run_id, ctx.run.node_run_id)}" <> path

    build_conn()
    |> Plug.Conn.assign(:raw_body, body)
    |> signed_post(key.key_id, seed, body,
      target: target,
      content_type: "application/json",
      delivery: nil
    )
  end

  defp push_body(type, files, extra \\ %{}) do
    Map.merge(
      %{
        "type" => type,
        "files" =>
          for {filename, content_type, content} <- files do
            %{
              "filename" => filename,
              "content_type" => content_type,
              "content_base64" => Base.encode64(content)
            }
          end
      },
      extra
    )
  end

  # The work item placed in Explore, its first round running, as the stage runner places
  # it.
  defp place!(ctx) do
    Apiary.StagesFixtures.place_row!(ctx.work_item.id,
      stage_id: @explore,
      stage_state: :running,
      stage_round: 1,
      stage_entry: 0,
      stage_workflow: "explore-a-ticket"
    )
  end

  # The run claimed on the process version `version`, which it reads its stage in.
  defp on_version!(ctx, version) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
        set: [process_version_id: version.id]
      )
  end

  defp decide!(ctx, kind, fields) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

    Repo.insert!(
      struct!(
        GateDecision,
        [
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          process_version_id: Apiary.Processes.version_for(work_item).id,
          user_id: ctx.scope.user.id,
          stage_id: @explore,
          kind: kind,
          take_in: work_item.take_in,
          inserted_at: DateTime.utc_now()
        ] ++ fields
      )
    )
  end

  defp at(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  # The features the run kept when it was claimed (`Apiary.Runs.Run`, `features`).
  defp keep_features!(ctx, recorded) do
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [features: recorded])
  end

  defp end_run!(ctx) do
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: [state: "completed", exited_at: DateTime.utc_now()]
      )
  end

  # The run, attached, as the lost-run check leaves it 300 seconds after its loss, its
  # backstop ahead, with whatever else `changes` sets.
  defp lost!(ctx, changes) do
    now = DateTime.utc_now()

    # Each call starts again from a lost run with no end, whatever an earlier call set.
    set = [
      state: "lost",
      lost_at: DateTime.add(now, -300, :second),
      backstop_at: DateTime.add(now, 3600, :second),
      silenced_at: nil,
      exited_at: nil,
      exit_state: nil,
      events_pruned_at: nil
    ]

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: Keyword.merge(set, changes)
      )
  end

  # The run lost for good: the lost-run check ended it for its silence a minute ago.
  defp silenced!(ctx), do: lost!(ctx, silenced_at: DateTime.add(DateTime.utc_now(), -60, :second))

  describe "the feature" do
    test "off: a verified request is the 404 of a path the router does not know, signed", ctx do
      RunApiStubs.put(:flag, false)
      keep_features!(ctx, Apiary.Features.recorded() -- ["workflow_model"])

      for conn <- [
            read(ctx, "/work-item"),
            read(ctx, "/artifacts"),
            write(ctx, "/verdict", %{"verdict" => "passed"})
          ] do
        assert conn.status == 404
        assert ["text/html" <> _] = get_resp_header(conn, "content-type")
        assert signed_answer?(conn)
      end

      assert RunApiStubs.pushed() == []
    end

    test "off for the instance, on for a run that kept it at its claim: the run is served",
         ctx do
      RunApiStubs.put(:flag, false)
      keep_features!(ctx, Enum.uniq(Apiary.Features.recorded() ++ ["workflow_model"]))

      assert read(ctx, "/work-item").status == 200
    end

    test "off for the instance, kept by a run that has ended: a verified request is the 404",
         ctx do
      RunApiStubs.put(:flag, false)
      keep_features!(ctx, Enum.uniq(Apiary.Features.recorded() ++ ["workflow_model"]))
      end_run!(ctx)

      for conn <- [read(ctx, "/work-item"), read(ctx, "/artifacts")] do
        assert conn.status == 404
        assert signed_answer?(conn)
      end
    end

    test "on for the instance, off for a run claimed without it: a verified request is the 404",
         ctx do
      keep_features!(ctx, Apiary.Features.recorded() -- ["workflow_model"])

      conn = read(ctx, "/work-item")
      assert conn.status == 404
      assert ["text/html" <> _] = get_resp_header(conn, "content-type")
      assert signed_answer?(conn)
    end

    test "the routes belong to workflow_model" do
      assert ApiaryWeb.Contract.RunApi.Controller.__feature__() == :workflow_model
    end
  end

  describe "authentication" do
    test "an unsigned request is 401, unsigned", ctx do
      conn = get(build_conn(), "/v1/runs/#{ctx.run.node_run_id}/work-item")
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert get_resp_header(conn, "x-qory-signature-ed25519") == []
    end

    test "a request signed with the wrong key is 401, unsigned", ctx do
      conn = read(ctx, "/work-item", seed: :crypto.strong_rand_bytes(32))
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert get_resp_header(conn, "x-qory-signature-ed25519") == []

      body = Jason.encode!(%{"verdict" => "passed"})

      conn =
        build_conn()
        |> Plug.Conn.assign(:raw_body, body)
        |> signed_post(elem(ctx.key, 0).key_id, :crypto.strong_rand_bytes(32), body,
          target: "/v1/runs/#{ctx.run.node_run_id}/verdict",
          content_type: "application/json",
          delivery: nil
        )

      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert RunApiStubs.pushed() == []
    end

    test "another run's key, another run and an unknown run are the same 404", ctx do
      other = other_run()

      answers =
        for conn <- [
              read(ctx, "/work-item", key: other.key),
              read(ctx, "/work-item", run_id: other.run.node_run_id),
              read(ctx, "/work-item", run_id: Ecto.UUID.generate()),
              read(ctx, "/work-item", run_id: "not-a-run"),
              read(ctx, "/artifacts", key: other.key),
              write(ctx, "/verdict", %{"verdict" => "passed"}, key: other.key),
              write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}]),
                run_id: other.run.node_run_id
              )
            ] do
          assert signed_answer?(conn)
          {conn.status, conn.resp_body}
        end

      assert Enum.uniq(answers) == [{404, ~s({"error":"not_found"})}]
      assert RunApiStubs.pushed() == []
    end

    test "a POST with a query is 201 signed with the query, and 401 signed without it", ctx do
      {key, seed} = ctx.key
      path = "/v1/runs/#{ctx.run.node_run_id}/verdict"
      body = Jason.encode!(%{"verdict" => "passed"})

      post = fn signed_target ->
        build_conn()
        |> Plug.Conn.assign(:raw_body, body)
        |> signed_post(key.key_id, seed, body,
          target: path <> "?session=1",
          signature: sign_request(seed, key.key_id, instance_id(), "POST", signed_target, body),
          content_type: "application/json",
          delivery: nil
        )
      end

      conn = post.(path)
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert get_resp_header(conn, "x-qory-signature-ed25519") == []
      assert RunApiStubs.pushed() == []

      conn = post.(path <> "?session=1")
      assert signed_answer?(conn)
      assert json_response(conn, 201)["artifact"]["type"] == "verdict"
      assert [_verdict] = RunApiStubs.pushed()
    end
  end

  describe "GET work-item" do
    test "is signed over its body, as every answer but a file's", ctx do
      conn = read(ctx, "/work-item")
      [request_signature] = get_req_header(conn, "x-qory-signature-ed25519")
      refute Map.has_key?(conn.private, :qory_body_sha256)

      {_cache, expected} =
        SignedAnswer.headers(
          200,
          request_signature,
          conn.resp_body,
          List.first(get_resp_header(conn, "x-qory-configuration")),
          List.first(get_resp_header(conn, "x-qory-run-configuration")),
          SigningKey.current()
        )

      assert get_resp_header(conn, "x-qory-signature-ed25519") == [expected]
    end

    test "is the work item's snapshot: ticket, stage, outputs and verdict", ctx do
      place!(ctx)
      conn = read(ctx, "/work-item")
      assert signed_answer?(conn)
      body = json_response(conn, 200)

      assert body["version"] == 1
      assert body["work_item"]["id"] == ctx.work_item.public_id
      # The take in placed the work item in Explore and started its first round.
      assert body["run"] == %{
               "id" => ctx.run.node_run_id,
               "number" => ctx.run.number,
               "workflow" => "explore-a-ticket",
               "round" => 1,
               "can_return" => false
             }

      assert is_integer(ctx.run.number)

      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)

      assert Enum.map(ordered["run"].values, &elem(&1, 0)) ==
               ~w(id number workflow round can_return)

      assert body["ticket"]["title"] == ctx.work_item.title
      assert is_list(body["comments"])
      assert body["comments_omitted"] == 0
      refute Map.has_key?(body, "answers")

      assert body["stage"] == %{
               "id" => @explore,
               "name" => "Explore",
               "slug" => "explore",
               "round" => 1,
               "rounds" => nil,
               "state" => "running",
               "criteria_locked" => false
             }

      assert body["inputs"] == []

      assert body["outputs"] == [
               %{"type" => "proposal", "required" => true, "version" => nil, "check" => "missing"}
             ]

      assert body["verdict"] == nil
      assert body["verdicts"] == []
      assert body["gaps"] == nil
      assert body["notes"] == []
      assert body["change_requests"] == []
      assert ordered.values |> List.last() |> elem(0) == "change_requests"
      refute Map.has_key?(body, "domain")
    end

    test "lists, after a move back, a version of the stage left, marked from move", ctx do
      shape = "st_p9w5cvh311"
      build = "st_6ns22c4pav"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages = [
        Map.merge(people, %{"id" => @explore, "name" => "Explore", "gate" => gate}),
        Map.merge(people, %{
          "id" => shape,
          "name" => "Shape",
          "gate" => gate,
          "inputs" => [%{"type" => "proposal", "required" => true}]
        }),
        Map.merge(people, %{
          "id" => build,
          "name" => "Build",
          "gate" => gate,
          "outputs" => [%{"type" => "screenshot", "required" => false}]
        })
      ]

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)
      version = Repo.get!(Apiary.Processes.Version, version.id)

      screenshot =
        store!(ctx, "screenshot", [file("one.png", "image/png", @png)], stage_id: build)

      on_version!(ctx, version)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: shape,
        stage_state: :at_gate,
        stage_round: 0,
        stage_entry: 0,
        stage_workflow: "",
        stage_entered_at: DateTime.utc_now()
      )

      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      assert [] =
               json_response(read(ctx, "/work-item"), 200)["inputs"] |> Enum.filter(& &1["from"])

      decide!(ctx, :move,
        stage_id: build,
        to_stage_id: shape,
        take_in: work_item.take_in,
        left_stage_entered_at: DateTime.add(DateTime.utc_now(), -60, :second),
        inserted_at: DateTime.add(DateTime.utc_now(), 60, :second)
      )

      conn = read(ctx, "/work-item")
      body = json_response(conn, 200)

      assert body["inputs"] == [
               %{"type" => "proposal", "required" => true, "version" => nil},
               %{
                 "type" => "screenshot",
                 "required" => false,
                 "version" => %{"id" => screenshot.public_id, "number" => 1},
                 "from" => "move"
               }
             ]

      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)
      [_unmarked, marked] = ordered["inputs"]
      assert Enum.map(marked.values, &elem(&1, 0)) == ~w(type required version from)
    end

    test "gives, of a delivered type, the version named for the run's target", ctx do
      build = "st_6ns22c4pav"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages = [
        Map.merge(people, %{"id" => @explore, "name" => "Explore", "gate" => gate}),
        Map.merge(people, %{
          "id" => build,
          "name" => "Build",
          "gate" => gate,
          "outputs" => [%{"type" => "screenshot", "required" => false}]
        })
      ]

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)

      # The run's process version delivers screenshot.
      template = %{
        "commit" => String.duplicate("a", 40),
        "artifact_types" => [
          %{
            "name" => "screenshot",
            "base_view" => "structured",
            "deliver" => %{"send" => "end_of_run"}
          }
        ]
      }

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^version.id),
          set: [template: template]
        )

      on_version!(ctx, version)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: build,
        stage_state: :running,
        stage_round: 1,
        stage_entry: 0,
        stage_workflow: "",
        stage_entered_at: DateTime.utc_now()
      )

      # The run runs in the backend; the frontend's version is the newer.
      [frontend, backend] =
        for {ref, minutes} <- [{"R_frontend", 0}, {"R_backend", -5}] do
          artifact =
            Apiary.DeliveryFixtures.artifact_fixture(
              ctx.work_item,
              "screenshot",
              Apiary.Artifacts.Delivery.name(ref)
            )

          Apiary.DeliveryFixtures.version_fixture(artifact, 1,
            writer: :run,
            run_id: ctx.dispatch_run.id,
            stage_id: build,
            inserted_at: DateTime.add(DateTime.utc_now(), minutes, :minute)
          )
        end

      target =
        Apiary.Runs.Target.id_of(ctx.work_item.organisation_id, ctx.work_item.workspace_id, %{
          adapter_id: ctx.work_item.adapter_id,
          collection_external_ref: "R_backend",
          system: "forge.example.com",
          path: "acme/backend"
        })

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [target_id: target]
        )

      assert [%{"type" => "screenshot", "version" => %{"id" => id}}] =
               json_response(read(ctx, "/work-item"), 200)["outputs"]

      assert id == backend.public_id
      refute id == frontend.public_id

      # qory's name: t- and the first 32 hexadecimal digits of the collection's SHA-256.
      assert Apiary.Artifacts.Delivery.name("R_backend") == "t-4ea0c07b4859b974809e4984cfa43f3c"
    end

    test "lists, after a return, Verify's newest verdict and verification, marked from return",
         ctx do
      build = "st_6ns22c4pav"
      verify = "st_m1mqbeywdg"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages = [
        Map.merge(people, %{"id" => @explore, "name" => "Explore", "gate" => gate}),
        Map.merge(people, %{"id" => build, "name" => "Build", "gate" => gate}),
        Map.merge(people, %{"id" => verify, "name" => "Verify", "gate" => gate})
      ]

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)

      verification =
        store!(
          ctx,
          "verification",
          [
            file(
              "verification.json",
              "application/json",
              Jason.encode!(Apiary.StagesFixtures.verification_document())
            )
          ],
          stage_id: verify
        )

      {:ok, verdict} =
        Apiary.Stages.Artifacts.push_json(
          {:run, ctx.dispatch_run},
          ctx.work_item,
          "verdict",
          %{"verdict" => "changes-requested"},
          stage_id: verify
        )

      on_version!(ctx, version)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: build,
        stage_state: :running,
        stage_round: 1,
        stage_entry: 0,
        stage_workflow: "",
        stage_entered_at: DateTime.utc_now()
      )

      # The run of Verify that ended and returned the work item to Build.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [
            stage_id: verify,
            returned_to: build,
            returned_entry: 0,
            returned_at: DateTime.utc_now()
          ]
        )

      conn = read(ctx, "/work-item")
      body = json_response(conn, 200)

      assert body["inputs"] == [
               %{
                 "type" => "verdict",
                 "required" => false,
                 "version" => %{"id" => verdict.public_id, "number" => 1},
                 "from" => "return"
               },
               %{
                 "type" => "verification",
                 "required" => false,
                 "version" => %{"id" => verification.public_id, "number" => 1},
                 "from" => "return"
               }
             ]

      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)
      [marked, _verification] = ordered["inputs"]
      assert Enum.map(marked.values, &elem(&1, 0)) == ~w(type required version from)
      assert body["notes"] == []
    end

    test "lists, after a return and then a go-back, the go-back's verdict, then Verify's " <>
           "verdict and verification",
         ctx do
      build = "st_6ns22c4pav"
      verify = "st_m1mqbeywdg"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages = [
        Map.merge(people, %{"id" => @explore, "name" => "Explore", "gate" => gate}),
        Map.merge(people, %{"id" => build, "name" => "Build", "gate" => gate}),
        Map.merge(people, %{"id" => verify, "name" => "Verify", "gate" => gate})
      ]

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, _version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)
      now = DateTime.utc_now()

      # The run of Verify that returned the work item to Build first.
      verifying =
        Repo.insert!(%DispatchRun{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          work_item_id: ctx.work_item.id,
          run_id: Ecto.UUID.generate(),
          step: ctx.dispatch_run.step,
          take_in: ctx.dispatch_run.take_in,
          attempt: ctx.dispatch_run.attempt + 1,
          of: ctx.dispatch_run.of + 1,
          stage_id: verify,
          returned_to: build,
          returned_entry: 0,
          returned_at: DateTime.add(now, -60, :second),
          queued_at: Apiary.Dispatches.now()
        })

      verification =
        store!(
          %{ctx | dispatch_run: verifying},
          "verification",
          [
            file(
              "verification.json",
              "application/json",
              Jason.encode!(Apiary.StagesFixtures.verification_document())
            )
          ],
          stage_id: verify
        )

      {:ok, verdict} =
        Apiary.Stages.Artifacts.push_json(
          {:run, verifying},
          ctx.work_item,
          "verdict",
          %{"verdict" => "changes-requested"},
          stage_id: verify
        )

      # The run of Build that went back to Build after it.
      {:ok, go_back} =
        Apiary.Stages.Artifacts.push_json(
          {:run, ctx.dispatch_run},
          ctx.work_item,
          "verdict",
          %{"verdict" => "changes-requested"},
          stage_id: build
        )

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [stage_id: build, returned_to: build, returned_entry: 0, returned_at: now]
        )

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: build,
        stage_state: :running,
        stage_round: 1,
        stage_entry: 0,
        stage_entered_at: now
      )

      body = json_response(read(ctx, "/work-item"), 200)

      assert [
               %{"type" => "verdict", "required" => false, "from" => "return"} = newer,
               %{"type" => "verdict", "required" => false, "from" => "return"} = older,
               %{"type" => "verification", "required" => false, "from" => "return"} = checked
             ] = body["inputs"]

      assert newer["version"]["id"] == go_back.public_id
      assert older["version"]["id"] == verdict.public_id
      assert checked["version"]["id"] == verification.public_id
    end

    test "leaves out the move that resolved an escalation, and lists the escalation", ctx do
      place!(ctx)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      now = DateTime.utc_now()

      escalation =
        Repo.insert!(%Apiary.Stages.Escalation{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          process_version_id: Apiary.Processes.version_for(work_item).id,
          stage_id: @explore,
          round: 1,
          cause: :run_stopped,
          points: [],
          resolution: :move_back,
          note: "Start again.",
          resolved_by_id: ctx.scope.user.id,
          resolved_at: now,
          inserted_at: now
        })

      decide!(ctx, :move, escalation_id: escalation.id, to_stage_id: @explore)
      decide!(ctx, :move, note: "Back to Explore.")

      assert [
               %{"kind" => "escalation", "note" => "Start again."} = moved_back,
               %{"kind" => "move"} = move
             ] =
               json_response(read(ctx, "/work-item"), 200)["notes"]

      assert move["note"] == "Back to Explore."
      refute Map.has_key?(moved_back, "resolution")
    end

    test "lists an escalation a member accepted, with resolution accepted, with its note or none",
         ctx do
      place!(ctx)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      accepted = fn note, at ->
        Repo.insert!(%Apiary.Stages.Escalation{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          process_version_id: Apiary.Processes.version_for(work_item).id,
          stage_id: @explore,
          round: 1,
          cause: :escalate,
          points: [],
          resolution: :accept,
          note: note,
          resolved_by_id: ctx.scope.user.id,
          resolved_at: at,
          inserted_at: at
        })
      end

      # Both in the work item's take in: an accept from before it is not listed.
      now = DateTime.utc_now()
      %{public_id: silent} = accepted.(nil, now)
      %{public_id: noted} = accepted.("Good enough for now.", DateTime.add(now, 1, :second))

      assert [
               %{
                 "id" => ^silent,
                 "kind" => "escalation",
                 "resolution" => "accepted",
                 "note" => nil,
                 "criteria" => []
               },
               %{
                 "id" => ^noted,
                 "kind" => "escalation",
                 "resolution" => "accepted",
                 "note" => "Good enough for now."
               }
             ] = json_response(read(ctx, "/work-item"), 200)["notes"]
    end

    test "lists, after a switch of track, the escalation in the notes and not the switch", ctx do
      shape = "st_p9w5cvh311"
      build = "st_6ns22c4pav"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages = [
        Map.merge(people, %{
          "id" => @explore,
          "name" => "Explore",
          "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])
        }),
        Map.merge(people, %{
          "id" => shape,
          "name" => "Shape",
          "gate" => gate,
          "when" => %{"track" => "standard"}
        }),
        Map.merge(people, %{"id" => build, "name" => "Build", "gate" => gate})
      ]

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"}
        ],
        "stages" => stages
      }

      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)
      version = Repo.get!(Apiary.Processes.Version, version.id)

      on_version!(ctx, version)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: build,
        stage_state: :escalated,
        stage_round: 1,
        stage_entry: 0,
        stage_workflow: "",
        stage_entered_at: DateTime.utc_now()
      )

      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      decide!(ctx, :approve, track: "fast-track", take_in: work_item.take_in)
      now = DateTime.utc_now()

      Repo.insert!(%Apiary.Stages.Escalation{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: version.id,
        stage_id: build,
        round: 1,
        cause: :escalate,
        points: [%{"text" => "The change alters what the product does.", "action" => "run_again"}],
        inserted_at: now
      })

      assert {:ok, %WorkItem{stage_id: ^shape}} =
               Apiary.Stages.resolve_escalation(
                 ctx.scope,
                 work_item,
                 {:switch, "standard"},
                 "Write a spec first.",
                 expect_stage: build
               )

      assert [%{"kind" => "escalation", "note" => "Write a spec first."}] =
               json_response(read(ctx, "/work-item"), 200)["notes"]
    end

    test "the stage's slug is the name POST findings takes for it, also for a name two stages share",
         ctx do
      review = "st_p9w5cvh311"
      also_review = "st_6ns22c4pav"
      turkish = "st_m1mqbeywdg"
      people = %{"inputs" => [], "sequence" => [], "outputs" => []}
      gate = %{"kind" => "person", "approvers" => "members"}

      stages =
        for {id, name} <- [
              {@explore, "Explore"},
              {review, "Review"},
              {also_review, "review!"},
              {turkish, "İnceleme"}
            ],
            do: Map.merge(people, %{"id" => id, "name" => name, "gate" => gate})

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)

      on_version!(ctx, version)

      slug = fn stage_id ->
        Apiary.StagesFixtures.place_row!(ctx.work_item.id,
          stage_id: stage_id,
          stage_state: :at_gate,
          stage_round: 0,
          stage_entry: 0,
          stage_workflow: ""
        )

        json_response(read(ctx, "/work-item"), 200)["stage"]["slug"]
      end

      names = Apiary.Findings.stage_names(document)

      # Two stages whose names give `review` each take the characters of their id.
      assert slug.(review) == "p9w5cvh311"
      assert slug.(also_review) == "6ns22c4pav"
      assert slug.(turkish) == "i-nceleme"
      assert slug.(@explore) == "explore"

      for id <- [@explore, review, also_review, turkish],
          do: assert(slug.(id) == names[id])
    end

    test "has the take in that the work item is in at each read", ctx do
      conn = read(ctx, "/work-item")
      assert json_response(conn, 200)["work_item"]["take_in"] == %{"number" => 1}

      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)
      assert Enum.map(ordered["work_item"].values, &elem(&1, 0)) == ~w(id number url take_in)

      # A take in again ends the work item's runs first, so the column is set here: the
      # next read of the same run shows the new take in.
      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id), set: [take_in: 2])

      assert json_response(read(ctx, "/work-item"), 200)["work_item"]["take_in"] == %{
               "number" => 2
             }
    end

    test "a work item the stage runner has not placed has the run's stage id alone", ctx do
      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: nil,
        stage_state: nil,
        stage_round: nil,
        stage_entry: nil,
        stage_workflow: nil
      )

      body = json_response(read(ctx, "/work-item"), 200)

      assert body["stage"] == %{
               "id" => @explore,
               "name" => nil,
               "slug" => nil,
               "round" => nil,
               "rounds" => nil,
               "state" => nil,
               "criteria_locked" => false
             }

      assert body["inputs"] == []
      assert body["outputs"] == []
    end

    test "a run with no repository, outside a software factory, has its stage and outputs",
         ctx do
      place!(ctx)
      with_repository = read(ctx, "/work-item")

      %{scope: scope} = sign_up_fixture()
      scope = with_domain(scope, "example")
      fixture = sealed_run_fixture(scope, work_item: %{target_system: nil, target_path: nil})
      dispatch_run = Repo.get!(DispatchRun, fixture.run.dispatch_run_id)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
      # A run's repository is its work item's target: `ctx`'s has one, this run none.
      assert {ctx.work_item.target_system, ctx.work_item.target_path} ==
               {"forge.example.com", "acme/shop"}

      assert {work_item.target_system, work_item.target_path} == {nil, nil}

      document = Apiary.Processes.version_for(work_item).document
      [stage | _later] = document["stages"]

      Apiary.StagesFixtures.place_row!(work_item.id,
        stage_id: stage["id"],
        stage_state: :running,
        stage_round: 1,
        stage_entry: 0
      )

      conn = read(%{run: fixture.run, key: fixture.secrets_key}, "/work-item")
      body = json_response(conn, 200)

      assert body["stage"] == %{
               "id" => stage["id"],
               "name" => stage["name"],
               "slug" => Apiary.Findings.stage_name(document, stage["id"]),
               "round" => 1,
               "rounds" => nil,
               "state" => "running",
               "criteria_locked" => false
             }

      assert body["outputs"] ==
               for(
                 output <- stage["outputs"],
                 do: %{
                   "type" => output["type"],
                   "required" => output["required"] == true,
                   "version" => nil,
                   "check" => "missing"
                 }
               )

      assert body["outputs"] != []

      # The same members in the same order as a run with repositories has.
      members = &Enum.map(&1.values, fn {key, _value} -> key end)
      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)
      expected = Jason.decode!(with_repository.resp_body, objects: :ordered_objects)
      assert members.(ordered) == members.(expected)
      assert members.(ordered["stage"]) == members.(expected["stage"])
      [expected_output | _more] = expected["outputs"]
      for output <- ordered["outputs"], do: assert(members.(output) == members.(expected_output))
    end

    test "has the notes, oldest first, each person by name, a failed check by none", ctx do
      place!(ctx)

      version =
        store!(ctx, "screenshot", [file("one.png", "image/png", @png)], stage_id: @explore)

      first =
        decide!(ctx, :request_changes,
          note: "Add the empty cart.",
          artifact_version_id: version.public_id
        )

      second = decide!(ctx, :move, note: "Back to Explore.")
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      check =
        Repo.insert!(%Check{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          process_version_id: Apiary.Processes.version_for(work_item).id,
          stage_id: @explore,
          round: 2,
          gaps: "proposal: no version of this stage.",
          inserted_at: DateTime.utc_now()
        })

      body = json_response(read(ctx, "/work-item"), 200)
      name = Inputs.person_name(ctx.scope.user.id)

      assert body["notes"] == [
               %{
                 "id" => first.public_id,
                 "kind" => "request_changes",
                 "stage_id" => @explore,
                 "by" => %{"name" => name},
                 "note" => "Add the empty cart.",
                 "criteria" => [],
                 "artifact_version_id" => version.public_id,
                 "at" => at(first.inserted_at)
               },
               %{
                 "id" => second.public_id,
                 "kind" => "move",
                 "stage_id" => @explore,
                 "by" => %{"name" => name},
                 "note" => "Back to Explore.",
                 "criteria" => [],
                 "artifact_version_id" => nil,
                 "at" => at(second.inserted_at)
               },
               %{
                 "id" => nil,
                 "kind" => "check",
                 "stage_id" => @explore,
                 "by" => nil,
                 "note" => "proposal: no version of this stage.",
                 "artifact_version_id" => nil,
                 "at" => at(check.inserted_at)
               }
             ]
    end

    test "has the criteria of a request for changes, a move and an escalation, and none on a check or an answer",
         ctx do
      place!(ctx)
      # After the work item was taken in: an escalation with no run belongs to the take in
      # it was resolved in.
      time = fn seconds -> DateTime.add(DateTime.utc_now(), seconds, :second) end

      request =
        decide!(ctx, :request_changes,
          note: "Add the empty cart.",
          criteria: ["ac-1", "ac-3"],
          inserted_at: time.(1)
        )

      move = decide!(ctx, :move, note: "Back to Explore.", inserted_at: time.(2))
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      Repo.insert!(%Apiary.Stages.Escalation{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Apiary.Processes.version_for(work_item).id,
        stage_id: @explore,
        round: 1,
        cause: :escalate,
        points: [],
        resolution: :another_round,
        note: "Keep the coupon.",
        criteria: ["ac-2"],
        resolved_by_id: ctx.scope.user.id,
        resolved_at: time.(3),
        inserted_at: time.(3)
      })

      Repo.insert!(%Check{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Apiary.Processes.version_for(work_item).id,
        stage_id: @explore,
        round: 2,
        gaps: "proposal: no version of this stage.",
        inserted_at: time.(4)
      })

      notes = json_response(read(ctx, "/work-item"), 200)["notes"]

      assert Enum.map(notes, &{&1["kind"], &1["criteria"]}) == [
               {"request_changes", ["ac-1", "ac-3"]},
               {"move", []},
               {"escalation", ["ac-2"]},
               {"check", nil}
             ]

      assert [request.public_id, move.public_id] == notes |> Enum.take(2) |> Enum.map(& &1["id"])
      refute Map.has_key?(List.last(notes), "criteria")

      # An answer and a review comment have no `criteria` either.
      {_questions, _review_comments, answer, comment} = given!(ctx)
      notes = json_response(read(ctx, "/work-item"), 200)["notes"]
      answers = Enum.filter(notes, &(&1["kind"] == "answer"))

      assert MapSet.new(answers, & &1["id"]) == MapSet.new([answer, comment])
      refute Enum.any?(answers, &Map.has_key?(&1, "criteria"))
    end

    test "has only the open notes: a later approval of the stage closes them", ctx do
      place!(ctx)
      shape = "st_p9w5cvh311"
      time = fn seconds -> DateTime.add(DateTime.utc_now(), seconds - 60, :second) end

      # Explore's request and failed check, then Explore's approval.
      decide!(ctx, :request_changes, note: "Add the empty cart.", inserted_at: time.(1))
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))

      Repo.insert!(%Check{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Apiary.Processes.version_for(work_item).id,
        stage_id: @explore,
        round: 2,
        gaps: "proposal: no version of this stage.",
        inserted_at: time.(1)
      })

      decide!(ctx, :approve, inserted_at: time.(2))
      # A move from Shape back to Explore, which Explore has not passed since.
      move =
        decide!(ctx, :move,
          stage_id: shape,
          to_stage_id: @explore,
          note: "Back to Explore.",
          inserted_at: time.(3)
        )

      # Shape's request, then the automatic approval of Shape's gate none.
      decide!(ctx, :request_changes, stage_id: shape, note: "Split it.", inserted_at: time.(4))

      decide!(ctx, :approve,
        stage_id: shape,
        user_id: nil,
        automatic: true,
        inserted_at: time.(5)
      )

      open = decide!(ctx, :request_changes, note: "Keep the coupon.", inserted_at: time.(6))

      body = json_response(read(ctx, "/work-item"), 200)
      name = Inputs.person_name(ctx.scope.user.id)

      assert body["notes"] == [
               %{
                 "id" => move.public_id,
                 "kind" => "move",
                 "stage_id" => shape,
                 "by" => %{"name" => name},
                 "note" => "Back to Explore.",
                 "criteria" => [],
                 "artifact_version_id" => nil,
                 "at" => at(move.inserted_at)
               },
               %{
                 "id" => open.public_id,
                 "kind" => "request_changes",
                 "stage_id" => @explore,
                 "by" => %{"name" => name},
                 "note" => "Keep the coupon.",
                 "criteria" => [],
                 "artifact_version_id" => nil,
                 "at" => at(open.inserted_at)
               }
             ]
    end

    test "keeps a move with no stage it went to open, whatever is approved after it", ctx do
      place!(ctx)
      shape = "st_p9w5cvh311"
      time = fn seconds -> DateTime.add(DateTime.utc_now(), seconds - 60, :second) end

      # A move kept before its stage was: no `to_stage_id`.
      decide!(ctx, :move, stage_id: shape, note: "Back to Explore.", inserted_at: time.(1))
      decide!(ctx, :approve, stage_id: shape, inserted_at: time.(2))
      decide!(ctx, :approve, inserted_at: time.(3))

      body = json_response(read(ctx, "/work-item"), 200)
      assert [%{"kind" => "move", "note" => "Back to Explore."}] = body["notes"]
    end

    test "keeps a note open beside an approval of its stage at the same time", ctx do
      place!(ctx)
      at = DateTime.add(DateTime.utc_now(), -60, :second)

      decide!(ctx, :request_changes, note: "Add the empty cart.", inserted_at: at)
      decide!(ctx, :approve, inserted_at: at)

      body = json_response(read(ctx, "/work-item"), 200)
      assert [%{"kind" => "request_changes", "note" => "Add the empty cart."}] = body["notes"]
    end

    test "the database refuses a stage it went to on a decision that is not a move", ctx do
      place!(ctx)

      assert_raise Ecto.ConstraintError, ~r/gate_decisions_to_stage_check/, fn ->
        decide!(ctx, :approve, to_stage_id: @explore)
      end
    end

    test "has the newest verdict with its points", ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201

      body = json_response(read(ctx, "/work-item"), 200)
      [passed] = RunApiStubs.pushed()

      assert body["verdict"] == %{
               "verdict" => "passed",
               "points" => nil,
               "version" => %{"id" => passed.public_id, "number" => 1},
               "workflow" => "explore-a-ticket",
               "stage" => @explore
             }

      points = [
        %{"text" => "The ticket has no test steps.", "action" => "run_again"},
        %{
          "text" => "The ledger of the run is full.",
          "action" => "run_again",
          "fix" => "Close the work item, or take the ticket in again."
        }
      ]

      assert write(ctx, "/verdict", %{"verdict" => "escalate", "points" => points}).status == 201

      body = json_response(read(ctx, "/work-item"), 200)
      newest = List.last(RunApiStubs.pushed())

      assert body["verdict"] == %{
               "verdict" => "escalate",
               "points" => points,
               "version" => %{"id" => newest.public_id, "number" => 2},
               "workflow" => "explore-a-ticket",
               "stage" => @explore
             }

      # The stage's gaps come from failed checks alone, not from a verdict.
      assert body["gaps"] == nil
    end

    # A run of the work item beside `ctx`'s, at `attempt` of its take in, registered with
    # `changes` and not ended.
    defp beside_run!(ctx, attempt, changes \\ %{}) do
      dispatch_run =
        Repo.insert!(%DispatchRun{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          work_item_id: ctx.work_item.id,
          run_id: Ecto.UUID.generate(),
          step: ctx.dispatch_run.step,
          take_in: ctx.dispatch_run.take_in,
          attempt: attempt,
          of: attempt,
          queued_at: Apiary.Dispatches.now()
        })

      registered =
        Apiary.RunEventsFixtures.run_fixture(
          ctx.scope,
          Map.merge(%{dispatch_run_id: dispatch_run.id, state: "running"}, changes)
        )

      %{dispatch_run: dispatch_run, registered: registered}
    end

    # The verdict `document` stored by the run of the queue `dispatch_run`.
    defp verdict_of!(ctx, dispatch_run, document) do
      store!(%{ctx | dispatch_run: dispatch_run}, "verdict", [
        file("verdict.json", "application/json", Jason.encode!(document))
      ])
    end

    defp served(ctx) do
      case json_response(read(ctx, "/work-item"), 200)["verdict"] do
        nil -> nil
        %{"version" => %{"number" => number}} -> number
      end
    end

    defp set_run!(%{registered: registered}, changes) do
      {1, _rows} = Repo.update_all(from(r in Run, where: r.id == ^registered.id), set: changes)
    end

    defp set_dispatch_run!(%{dispatch_run: dispatch_run}, changes) do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id), set: changes)
    end

    test "passes over a verdict whose run stopped after it, or that a member cancelled", ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})

      later = beside_run!(ctx, 3)

      verdict_of!(ctx, later.dispatch_run, %{
        "verdict" => "changes-requested",
        "points" => [%{"text" => "The ticket has no test steps.", "action" => "run_again"}]
      })

      assert served(ctx) == 2

      # The later run exits failed, lost or cancelled: its points are not served.
      set_dispatch_run!(later, state: :ended, end_cause: :run_ended)

      for exit <- ~w(failed lost cancelled) do
        set_run!(later, state: exit, exit_state: exit)
        assert served(ctx) == 1
      end

      set_run!(later, state: "completed", exit_state: "completed")
      assert served(ctx) == 2

      # A member cancels it while it runs.
      set_dispatch_run!(later, state: :handed_over, end_cause: nil)

      set_run!(later,
        state: "running",
        exit_state: nil,
        cancel_requested_at: DateTime.utc_now(),
        cancel_requested_by_id: ctx.scope.user.id
      )

      assert served(ctx) == 1

      # With no verdict that counts, none is served.
      set_run!(earlier,
        cancel_requested_at: DateTime.utc_now(),
        cancel_requested_by_id: ctx.scope.user.id
      )

      assert json_response(read(ctx, "/work-item"), 200)["verdict"] == nil
    end

    test "passes over each verdict of a shared run from the step on a session that failed or was cancelled",
         ctx do
      shared = beside_run!(ctx, 2)
      verdict_of!(ctx, shared.dispatch_run, %{"verdict" => "changes-requested"})

      Repo.insert!(%Session{
        organisation_id: ctx.dispatch_run.organisation_id,
        workspace_id: ctx.dispatch_run.workspace_id,
        dispatch_run_id: shared.dispatch_run.id,
        sequence: 1,
        stage_entry: 0,
        round: 1,
        workflow: "plan-the-build",
        state: "succeeded",
        verdict_number: 1,
        response: %{}
      })

      # Session 2 pushes passed, then reports failed. The step on that report ends the run,
      # which reads as stopped before its exit: session 1's verdict does not count either.
      verdict_of!(ctx, shared.dispatch_run, %{"verdict" => "passed"})

      second =
        Repo.insert!(%Session{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          dispatch_run_id: shared.dispatch_run.id,
          sequence: 2,
          stage_entry: 1,
          round: 1,
          workflow: "write-acceptance-checks",
          state: "failed",
          verdict_number: 2,
          response: %{}
        })

      assert served(ctx) == nil

      second |> Ecto.Changeset.change(state: "cancelled") |> Repo.update!()
      assert served(ctx) == nil

      # So does a session that pushed nothing and failed.
      second |> Ecto.Changeset.change(state: "failed", verdict_number: 1) |> Repo.update!()
      assert served(ctx) == nil

      second |> Ecto.Changeset.change(state: "succeeded", verdict_number: 2) |> Repo.update!()
      assert served(ctx) == 2
    end

    test "serves a run that has not ended the verdict it pushed", ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      assert served(ctx) == 1

      # Its later session reads it while the run goes on.
      Repo.insert!(%Session{
        organisation_id: ctx.dispatch_run.organisation_id,
        workspace_id: ctx.dispatch_run.workspace_id,
        dispatch_run_id: ctx.dispatch_run.id,
        sequence: 1,
        stage_entry: 0,
        round: 1,
        workflow: "plan-the-build",
        state: "succeeded",
        verdict_number: 1,
        response: %{}
      })

      assert served(ctx) == 1
    end

    test "serves the verdict's workflow, draft version and stage where it has them", ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      verdict = json_response(read(ctx, "/work-item"), 200)["verdict"]
      refute Map.has_key?(verdict, "draft_version")

      draft = String.duplicate("c", 40)

      {1, _rows} =
        Repo.update_all(
          from(v in Version, where: v.run_id == ^ctx.dispatch_run.id),
          set: [workflow: "review-changes", draft_version: draft, stage_id: "st_build"]
        )

      assert %{"workflow" => "review-changes", "draft_version" => ^draft, "stage" => "st_build"} =
               json_response(read(ctx, "/work-item"), 200)["verdict"]
    end

    test "serves escalate from a run that stopped after it", ctx do
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]
      stopped = beside_run!(ctx, 2)
      verdict_of!(ctx, stopped.dispatch_run, %{"verdict" => "escalate", "points" => points})
      set_dispatch_run!(stopped, state: :ended, end_cause: :run_ended)
      set_run!(stopped, state: "failed", exit_state: "failed")

      assert %{"verdict" => "escalate", "points" => ^points, "version" => %{"number" => 1}} =
               json_response(read(ctx, "/work-item"), 200)["verdict"]
    end

    test "passes over escalate from a run that a member cancelled", ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})

      cancelled = beside_run!(ctx, 3)
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]
      verdict_of!(ctx, cancelled.dispatch_run, %{"verdict" => "escalate", "points" => points})
      assert served(ctx) == 2

      set_run!(cancelled,
        cancel_requested_at: DateTime.utc_now(),
        cancel_requested_by_id: ctx.scope.user.id
      )

      assert served(ctx) == 1
    end

    test "passes over a verdict whose run of the queue was lost", ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})

      lost = beside_run!(ctx, 3)
      verdict_of!(ctx, lost.dispatch_run, %{"verdict" => "changes-requested"})
      assert served(ctx) == 2

      set_dispatch_run!(lost, state: :ended, end_cause: :lost)
      assert served(ctx) == 1
    end

    test "passes over escalate from a run of the queue that ended other than by its exit",
         ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]

      # Lost, and undone, whose end the stage runner ignores, as it does a run's that
      # ended closed, released or superseded.
      for {cause, attempt} <- [lost: 3, undone: 4] do
        stopped = beside_run!(ctx, attempt)
        verdict_of!(ctx, stopped.dispatch_run, %{"verdict" => "escalate", "points" => points})
        assert served(ctx) == attempt - 1

        set_dispatch_run!(stopped, state: :ended, end_cause: cause)
        assert served(ctx) == 1
      end
    end

    test "passes over a verdict whose file cannot be read from a run that ended before its exit",
         ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})

      lost = beside_run!(ctx, 3)
      version = verdict_of!(ctx, lost.dispatch_run, %{"verdict" => "changes-requested"})
      set_dispatch_run!(lost, state: :ended, end_cause: :lost)

      # No verdict of such a run counts, so the version is passed over without a read.
      unreadable!(version)
      assert served(ctx) == 1
    end

    test "serves a person's verdict past the verdict of a run that stopped", ctx do
      person = beside_run!(ctx, 2)
      version = verdict_of!(ctx, person.dispatch_run, %{"verdict" => "passed"})

      # A person made version 1.
      {1, _rows} =
        Repo.update_all(from(v in Apiary.Artifacts.Version, where: v.id == ^version.id),
          set: [writer: :person, run_id: nil, user_id: ctx.scope.user.id]
        )

      stopped = beside_run!(ctx, 3)
      verdict_of!(ctx, stopped.dispatch_run, %{"verdict" => "changes-requested"})
      set_dispatch_run!(stopped, state: :ended, end_cause: :run_ended)
      set_run!(stopped, state: "failed", exit_state: "failed")

      assert served(ctx) == 1
    end

    test "serves the newest verdict of a run that stopped, with no content, where its file cannot be read",
         ctx do
      earlier = beside_run!(ctx, 2)
      verdict_of!(ctx, earlier.dispatch_run, %{"verdict" => "passed"})

      stopped = beside_run!(ctx, 3)
      version = verdict_of!(ctx, stopped.dispatch_run, %{"verdict" => "changes-requested"})
      set_dispatch_run!(stopped, state: :ended, end_cause: :run_ended)
      set_run!(stopped, state: "failed", exit_state: "failed")
      assert served(ctx) == 1

      # The store cannot read it: whether it counts is not known, so no older one is served.
      unreadable!(version)

      assert %{"verdict" => nil, "points" => nil, "version" => %{"number" => 2}} =
               json_response(read(ctx, "/work-item"), 200)["verdict"]
    end

    # The verdict `value` that a session of `workflow` stored in a new run at `attempt`.
    defp workflow_verdict!(ctx, attempt, workflow, value) do
      run = beside_run!(ctx, attempt)
      version = verdict_of!(ctx, run.dispatch_run, %{"verdict" => value})
      draft = String.duplicate("c", 40)

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [workflow: workflow, draft_version: draft, stage_id: "st_build"]
        )

      Map.put(run, :version, version)
    end

    # Each entry of `verdicts` as `{workflow, verdict, number}`.
    defp listed(ctx) do
      for entry <- json_response(read(ctx, "/work-item"), 200)["verdicts"],
          do: {entry["workflow"], entry["verdict"], entry["version"]["number"]}
    end

    test "lists the newest verdict of each workflow, the newest first", ctx do
      review = workflow_verdict!(ctx, 2, "review-implementation", "passed")
      demo = workflow_verdict!(ctx, 3, "record-demos", "changes-requested")

      entry = fn value, workflow, version, number ->
        %{
          "verdict" => value,
          "version" => %{"id" => version.public_id, "number" => number},
          "workflow" => workflow,
          "draft_version" => String.duplicate("c", 40),
          "stage" => "st_build"
        }
      end

      body = json_response(read(ctx, "/work-item"), 200)
      newest = entry.("changes-requested", "record-demos", demo.version, 2)

      assert body["verdicts"] == [
               newest,
               entry.("passed", "review-implementation", review.version, 1)
             ]

      assert Map.delete(body["verdict"], "points") == newest

      # A later verdict of the review replaces its older one.
      workflow_verdict!(ctx, 4, "review-implementation", "changes-requested")

      assert listed(ctx) == [
               {"review-implementation", "changes-requested", 3},
               {"record-demos", "changes-requested", 2}
             ]
    end

    test "lists a workflow's older verdict where the newer one does not count", ctx do
      workflow_verdict!(ctx, 2, "review-implementation", "passed")
      workflow_verdict!(ctx, 3, "record-demos", "passed")
      older = [{"record-demos", "passed", 2}, {"review-implementation", "passed", 1}]

      cancelled = workflow_verdict!(ctx, 4, "review-implementation", "changes-requested")

      set_run!(cancelled,
        cancel_requested_at: DateTime.utc_now(),
        cancel_requested_by_id: ctx.scope.user.id
      )

      assert listed(ctx) == older

      lost = workflow_verdict!(ctx, 5, "review-implementation", "changes-requested")
      set_dispatch_run!(lost, state: :ended, end_cause: :lost)
      assert listed(ctx) == older
    end

    test "leaves a verdict with no workflow out of verdicts", ctx do
      workflow_verdict!(ctx, 2, "review-implementation", "passed")
      workflow_verdict!(ctx, 3, nil, "changes-requested")

      assert served(ctx) == 2
      assert listed(ctx) == [{"review-implementation", "passed", 1}]
    end

    test "lists a verdict whose file cannot be read with no value", ctx do
      workflow_verdict!(ctx, 2, "review-implementation", "passed")
      newer = workflow_verdict!(ctx, 3, "review-implementation", "changes-requested")
      unreadable!(newer.version)

      assert listed(ctx) == [{"review-implementation", nil, 2}]
    end
  end

  describe "GET artifacts" do
    test "is the work item's index, without the files' contents", ctx do
      assert write(ctx, "/artifacts", push_body("screenshot", [{"one.png", "image/png", @png}])).status ==
               201

      store!(other_run(), "walkthrough", [file("theirs.md", "text/markdown", "x")])

      conn = read(ctx, "/artifacts")
      assert signed_answer?(conn)
      body = json_response(conn, 200)

      [version] = RunApiStubs.pushed()

      assert body == %{
               "version" => 1,
               "artifacts" => [
                 %{
                   "type" => "screenshot",
                   "name" => "main",
                   "stage_id" => @explore,
                   "approved_version" => nil,
                   "newest_version" => 1,
                   "changed_after_approval" => false,
                   "versions" => [
                     %{
                       "id" => version.public_id,
                       "number" => 1,
                       "writer" => %{
                         "kind" => "run",
                         "run_id" => ctx.dispatch_run.run_id,
                         "workflow" => ctx.dispatch_run.workflow
                       },
                       "cancelled" => false,
                       "withdrawn" => false,
                       "stage_id" => @explore,
                       "note" => nil,
                       "decision" => nil,
                       "decision_at" => nil,
                       "at" =>
                         version.inserted_at
                         |> DateTime.truncate(:second)
                         |> DateTime.to_iso8601(),
                       "files" => [
                         %{
                           "filename" => "one.png",
                           "content_type" => "image/png",
                           "size" => byte_size(@png),
                           "sha256" => Base.encode16(:crypto.hash(:sha256, @png), case: :lower)
                         }
                       ],
                       "approvals" => []
                     }
                   ]
                 }
               ]
             }
    end

    test "has the workflow of each session of a shared run that pushed a version", ctx do
      place!(ctx)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [workflow: "write-acceptance-checks"]
        )

      # Each session of the shared run pushes a version while it is the newest session.
      for {workflow, sequence} <- [{"write-acceptance-checks", 1}, {"review-checks", 2}] do
        Repo.insert!(%Session{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          dispatch_run_id: ctx.dispatch_run.id,
          sequence: sequence,
          stage_entry: sequence - 1,
          round: 1,
          workflow: workflow
        })

        body = push_body("screenshot", [{"one.png", "image/png", @png <> workflow}])
        assert write(ctx, "/artifacts", body).status == 201
      end

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]

      assert Enum.map(artifact["versions"], & &1["writer"]) == [
               %{
                 "kind" => "run",
                 "run_id" => ctx.dispatch_run.run_id,
                 "workflow" => "review-checks"
               },
               %{
                 "kind" => "run",
                 "run_id" => ctx.dispatch_run.run_id,
                 "workflow" => "write-acceptance-checks"
               }
             ]
    end

    # A session of the shared run: `forager_session` is Forager's number, nil while the
    # session is open.
    defp session!(ctx, sequence, forager_session, workflow) do
      Repo.insert!(%Session{
        organisation_id: ctx.dispatch_run.organisation_id,
        workspace_id: ctx.dispatch_run.workspace_id,
        dispatch_run_id: ctx.dispatch_run.id,
        sequence: sequence,
        forager_session: forager_session,
        stage_entry: sequence - 1,
        round: 1,
        workflow: workflow
      })
    end

    # The workflow stored with the version that the `201` in `conn` returns.
    defp stored_workflow(conn) do
      id = json_response(conn, 201)["artifact"]["version"]["id"]
      Repo.get_by!(Version, public_id: id).workflow
    end

    defp shot(content, name \\ "main"),
      do: push_body("screenshot", [{"one.png", "image/png", @png <> content}], %{"name" => name})

    test "has the workflow of the session in the query, for a request that arrives after the next session started",
         ctx do
      place!(ctx)
      session!(ctx, 1, 1, "plan-the-build")
      session!(ctx, 2, 2, "implement-changes")
      session!(ctx, 3, nil, "review-changes")

      # A push, a withdrawal and a verdict that session 1 sent.
      assert stored_workflow(write(ctx, "/artifacts?session=1", shot("a"))) == "plan-the-build"

      withdrawal = %{"type" => "screenshot", "name" => "main", "withdraw" => true}
      assert stored_workflow(write(ctx, "/artifacts?session=1", withdrawal)) == "plan-the-build"

      assert stored_workflow(write(ctx, "/verdict?session=1", %{"verdict" => "passed"})) ==
               "plan-the-build"

      assert stored_workflow(write(ctx, "/artifacts?session=2", shot("b", "two"))) ==
               "implement-changes"

      # The open session has no number stored: a number above every reported one is the
      # open session's number.
      assert stored_workflow(write(ctx, "/artifacts?session=3", shot("c", "three"))) ==
               "review-changes"

      assert stored_workflow(write(ctx, "/artifacts?session=7", shot("d", "seven"))) ==
               "review-changes"

      index = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      screenshots = Enum.filter(index, &(&1["type"] == "screenshot"))

      assert for(a <- screenshots, v <- a["versions"], do: {a["name"], v["writer"]["workflow"]})
             |> Enum.sort() == [
               {"main", "plan-the-build"},
               {"main", "plan-the-build"},
               {"seven", "review-changes"},
               {"three", "review-changes"},
               {"two", "implement-changes"}
             ]
    end

    test "has the workflow of the newest session for no session in the query, 0, and a value that is not a decimal number",
         ctx do
      place!(ctx)
      session!(ctx, 1, 1, "plan-the-build")
      session!(ctx, 2, nil, "implement-changes")

      for {query, n} <-
            Enum.with_index([
              "",
              "?session=0",
              "?session=abc",
              "?session=01",
              "?session=",
              "?session[]=1",
              "?session=-1",
              "?session=%2B1",
              "?session=1234567890"
            ]) do
        conn = write(ctx, "/artifacts" <> query, shot("#{n}", "shot-#{n}"))
        assert stored_workflow(conn) == "implement-changes", query

        conn = write(ctx, "/verdict" <> query, %{"verdict" => "passed"})
        assert stored_workflow(conn) == "implement-changes", query
      end
    end

    test "has the workflow of the newest session for a number above every reported one of a run with no open session",
         ctx do
      place!(ctx)
      session!(ctx, 1, 1, "plan-the-build")
      session!(ctx, 2, 2, "implement-changes")

      assert stored_workflow(write(ctx, "/artifacts?session=7", shot("a"))) == "implement-changes"
    end

    test "has the run's workflow for a run with no sessions, whatever the query", ctx do
      place!(ctx)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [workflow: "capture-demo"]
        )

      assert stored_workflow(write(ctx, "/artifacts?session=1", shot("a"))) == "capture-demo"

      assert stored_workflow(write(ctx, "/verdict?session=1", %{"verdict" => "passed"})) ==
               "capture-demo"
    end

    test "has null as the workflow of a run with no workflow", ctx do
      place!(ctx)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [workflow: nil]
        )

      store!(%{ctx | dispatch_run: Repo.get!(DispatchRun, ctx.dispatch_run.id)}, "screenshot", [
        file("one.png", "image/png", @png)
      ])

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]

      assert [%{"writer" => %{"kind" => "run", "run_id" => run_id, "workflow" => nil}}] =
               artifact["versions"]

      assert run_id == ctx.dispatch_run.run_id
    end

    test "has null as the workflow of a version stored with none, whatever the run's", ctx do
      place!(ctx)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [workflow: "capture-demo"]
        )

      version = store!(ctx, "screenshot", [file("one.png", "image/png", @png)])

      # A version stored before the column existed.
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id), set: [workflow: nil])

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert [%{"writer" => %{"kind" => "run", "workflow" => nil}}] = artifact["versions"]
    end

    test "has no workflow in the writer of a version a person wrote", ctx do
      place!(ctx)

      {:ok, _version} =
        Apiary.Artifacts.push({:member_action, ctx.scope}, ctx.work_item, "questions", [
          %{
            filename: "questions.json",
            content_type: "application/json",
            binary: Jason.encode!(%{"questions" => []})
          }
        ])

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert [%{"writer" => writer}] = artifact["versions"]
      assert writer == %{"kind" => "person", "name" => Inputs.person_name(ctx.scope.user.id)}
      refute Map.has_key?(writer, "workflow")
    end

    test "has the kind alone in the writer of a version Qory Apiary wrote", ctx do
      place!(ctx)
      file = %{filename: "change-description.md", content_type: "text/markdown", binary: "# A"}

      {:ok, _version} =
        Apiary.Artifacts.push(:apiary, ctx.work_item, "change-description", [file])

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert [%{"writer" => %{"kind" => "apiary"} = writer}] = artifact["versions"]
      assert map_size(writer) == 1
    end

    # A run of the work item after `ctx`'s that continues it, as a run that continues a
    # paused run (`Apiary.Dispatches.requeue_for_pause/3`), with no harness walk.
    defp continuing_run!(ctx) do
      Repo.insert!(%DispatchRun{
        organisation_id: ctx.dispatch_run.organisation_id,
        workspace_id: ctx.dispatch_run.workspace_id,
        work_item_id: ctx.work_item.id,
        run_id: Ecto.UUID.generate(),
        step: ctx.dispatch_run.step,
        take_in: ctx.dispatch_run.take_in,
        attempt: ctx.dispatch_run.attempt + 1,
        of: ctx.dispatch_run.of + 1,
        continues_id: ctx.dispatch_run.id,
        queued_at: Apiary.Dispatches.now()
      })
    end

    # Sets the target version of the harness walk of `dispatch_run`, as a walk that read
    # the target's harness file records it.
    defp walked_at!(dispatch_run, target_version) do
      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
          set: [origin: :file, target_version: target_version]
        )
    end

    test "has the target version of the run that wrote each version, whatever a later run's",
         ctx do
      place!(ctx)
      first = String.duplicate("a1", 20)
      later = String.duplicate("b2", 20)

      assert write(ctx, "/artifacts", shot("a")).status == 201
      walked_at!(ctx.dispatch_run, first)

      # The run that continues `ctx`'s run has another walk, at a later commit of the
      # target.
      continuing = continuing_run!(ctx)

      Repo.insert!(%RunHarness{
        dispatch_run_id: continuing.id,
        state: :resolved,
        origin: :file,
        target_version: later
      })

      store!(%{ctx | dispatch_run: continuing}, "screenshot", [
        file("one.png", "image/png", @png <> "b")
      ])

      conn = read(ctx, "/artifacts")
      [artifact] = json_response(conn, 200)["artifacts"]

      assert Enum.map(artifact["versions"], &{&1["number"], &1["writer"]}) == [
               {2,
                %{
                  "kind" => "run",
                  "run_id" => continuing.run_id,
                  "workflow" => continuing.workflow,
                  "target_version" => later
                }},
               {1,
                %{
                  "kind" => "run",
                  "run_id" => ctx.dispatch_run.run_id,
                  "workflow" => ctx.dispatch_run.workflow,
                  "target_version" => first
                }}
             ]

      # `target_version` comes after `workflow`.
      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)
      [artifact] = ordered["artifacts"]
      [version | _older] = artifact["versions"]

      assert Enum.map(version["writer"].values, &elem(&1, 0)) ==
               ~w(kind run_id workflow target_version)
    end

    test "has no target version for a person's version, a run with no walk, or a walk with none",
         ctx do
      place!(ctx)
      target_version = String.duplicate("c3", 20)

      # A run whose walk has a target version, so the index serves the member.
      assert write(ctx, "/artifacts", shot("a")).status == 201
      walked_at!(ctx.dispatch_run, target_version)

      # A run queued before walks were kept: no walk.
      no_walk = continuing_run!(ctx)

      store!(%{ctx | dispatch_run: no_walk}, "screenshot", [
        file("one.png", "image/png", @png <> "b")
      ])

      # A run whose walk read no target.
      no_target = continuing_run!(%{ctx | dispatch_run: no_walk})

      Repo.insert!(%RunHarness{
        dispatch_run_id: no_target.id,
        state: :resolved,
        origin: :setting,
        document: %{"extends" => %{"git" => "https://example.com/acme/harness"}}
      })

      store!(%{ctx | dispatch_run: no_target}, "screenshot", [
        file("one.png", "image/png", @png <> "c")
      ])

      {:ok, _version} =
        Apiary.Artifacts.push({:member_action, ctx.scope}, ctx.work_item, "questions", [
          %{
            filename: "questions.json",
            content_type: "application/json",
            binary: Jason.encode!(%{"questions" => []})
          }
        ])

      index = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      by_type = Map.new(index, &{&1["type"], &1["versions"]})

      assert Enum.map(by_type["screenshot"], &{&1["number"], &1["writer"]["target_version"]}) ==
               [{3, nil}, {2, nil}, {1, target_version}]

      for %{"number" => number, "writer" => writer} <-
            by_type["screenshot"] ++ by_type["questions"],
          number > 1 or writer["kind"] == "person" do
        refute Map.has_key?(writer, "target_version")
      end
    end

    test "has the approved version by its id, and who approved it", ctx do
      place!(ctx)

      for content <- [@png <> "a", @png <> "b"] do
        assert write(
                 ctx,
                 "/artifacts",
                 push_body("screenshot", [{"one.png", "image/png", content}])
               ).status ==
                 201
      end

      [first, second] = RunApiStubs.pushed()
      approval = decide!(ctx, :approve, versions: [first.public_id])

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert artifact["approved_version"] == first.public_id
      assert artifact["newest_version"] == 2
      assert [newest, approved] = artifact["versions"]
      assert newest["id"] == second.public_id
      assert newest["approvals"] == []

      assert approved["approvals"] == [
               %{
                 "by" => %{"name" => Inputs.person_name(ctx.scope.user.id)},
                 "automatic" => false,
                 "stage_id" => @explore,
                 "at" => at(approval.inserted_at)
               }
             ]
    end

    test "has no approval that a later move back withdrew", ctx do
      place!(ctx)

      assert write(
               ctx,
               "/artifacts",
               push_body("screenshot", [{"one.png", "image/png", @png <> "back"}])
             ).status == 201

      [pushed] = RunApiStubs.pushed()
      now = DateTime.utc_now()

      decide!(ctx, :approve,
        versions: [pushed.public_id],
        inserted_at: DateTime.add(now, -1, :second)
      )

      decide!(ctx, :move, to_stage_id: @explore, inserted_at: now)

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert artifact["approved_version"] == nil
      assert [%{"approvals" => []}] = artifact["versions"]
    end

    test "has an approval a gate none recorded with no member as by null, automatic", ctx do
      place!(ctx)

      assert write(
               ctx,
               "/artifacts",
               push_body("screenshot", [{"one.png", "image/png", @png <> "auto"}])
             ).status == 201

      [pushed] = RunApiStubs.pushed()

      approval =
        decide!(ctx, :approve, versions: [pushed.public_id], user_id: nil, automatic: true)

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert artifact["approved_version"] == pushed.public_id
      [version] = artifact["versions"]

      assert version["approvals"] == [
               %{
                 "by" => nil,
                 "automatic" => true,
                 "stage_id" => @explore,
                 "at" => at(approval.inserted_at)
               }
             ]
    end

    @tag needs: [:workflow_model, :factory, :secrets, :observability]
    test "marks each version that a run a member cancelled wrote", ctx do
      # Running, as a member can cancel it.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [state: "running", started_at: DateTime.utc_now()]
        )

      for content <- [@png <> "a", @png <> "b"] do
        assert write(
                 ctx,
                 "/artifacts",
                 push_body("screenshot", [{"one.png", "image/png", content}])
               ).status == 201
      end

      # A person, and another run of the work item that a claim registered and no
      # member cancelled, store a version each.
      other =
        Repo.insert!(%DispatchRun{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          work_item_id: ctx.work_item.id,
          run_id: Ecto.UUID.generate(),
          step: ctx.dispatch_run.step,
          take_in: ctx.dispatch_run.take_in,
          attempt: ctx.dispatch_run.attempt + 1,
          of: ctx.dispatch_run.of + 1,
          queued_at: Apiary.Dispatches.now()
        })

      registered =
        Apiary.RunEventsFixtures.run_fixture(ctx.scope, %{
          dispatch_run_id: other.id,
          state: "completed",
          started_at: DateTime.utc_now(),
          exited_at: DateTime.utc_now()
        })

      assert Run.registered?(registered)
      refute Run.cancel_requested?(registered)

      other_version =
        store!(%{ctx | dispatch_run: other}, "walkthrough", [
          file("notes.md", "text/markdown", "x")
        ])

      # The index reads the mark from that registered run, not from a run with none.
      assert %{run: %{run: %Run{id: registered_id}}} =
               Apiary.Artifacts.get_version!(other_version.public_id)

      assert registered_id == registered.id

      {:ok, _cancelled} = Apiary.Runs.cancel(ctx.scope, Repo.get!(Run, ctx.run.id))

      body = json_response(read(ctx, "/artifacts"), 200)
      by_type = Map.new(body["artifacts"], &{&1["type"], &1["versions"]})

      assert [
               %{"number" => 2, "cancelled" => true},
               %{"number" => 1, "cancelled" => true}
             ] = by_type["screenshot"]

      assert [%{"number" => 1, "writer" => %{"run_id" => run_id}, "cancelled" => false}] =
               by_type["walkthrough"]

      assert run_id == other.run_id
    end

    @tag needs: [:workflow_model, :factory, :secrets, :observability]
    test "newest_version and changed_after_approval leave out a cancelled run's versions",
         ctx do
      place!(ctx)

      assert write(
               ctx,
               "/artifacts",
               push_body("screenshot", [{"one.png", "image/png", @png <> "a"}])
             ).status == 201

      [first] = RunApiStubs.pushed()
      decide!(ctx, :approve, versions: [first.public_id])

      # Another run of the work item stores version 2 of the screenshot and the only
      # version of the walkthrough; the work item then moves on to another stage.
      other =
        Repo.insert!(%DispatchRun{
          organisation_id: ctx.dispatch_run.organisation_id,
          workspace_id: ctx.dispatch_run.workspace_id,
          work_item_id: ctx.work_item.id,
          run_id: Ecto.UUID.generate(),
          step: ctx.dispatch_run.step,
          take_in: ctx.dispatch_run.take_in,
          attempt: ctx.dispatch_run.attempt + 1,
          of: ctx.dispatch_run.of + 1,
          queued_at: Apiary.Dispatches.now()
        })

      registered =
        Apiary.RunEventsFixtures.run_fixture(ctx.scope, %{
          dispatch_run_id: other.id,
          state: "running",
          started_at: DateTime.utc_now()
        })

      for {type, filename, content_type, binary} <- [
            {"screenshot", "one.png", "image/png", @png <> "b"},
            {"walkthrough", "notes.md", "text/markdown", "x"}
          ] do
        store!(%{ctx | dispatch_run: other}, type, [file(filename, content_type, binary)],
          stage_id: @explore
        )
      end

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_id: "st_p9w5cvh311")

      by_type = fn ->
        body = json_response(read(ctx, "/artifacts"), 200)
        Map.new(body["artifacts"], &{&1["type"], &1})
      end

      assert %{"newest_version" => 2, "changed_after_approval" => true} =
               by_type.()["screenshot"]

      assert %{"newest_version" => 1} = by_type.()["walkthrough"]

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^registered.id),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

      artifacts = by_type.()

      assert %{"newest_version" => 1, "changed_after_approval" => false} =
               artifacts["screenshot"]

      assert %{"newest_version" => nil, "changed_after_approval" => false} =
               artifacts["walkthrough"]
    end
  end

  defp file(filename, content_type, binary),
    do: %{filename: filename, content_type: content_type, binary: binary}

  describe "GET artifacts/:version_id/files/:filename" do
    setup ctx do
      body = push_body("screenshot", [{"one.png", "image/png", @png}])
      assert write(ctx, "/artifacts", body).status == 201
      %{version: List.last(RunApiStubs.pushed()).public_id}
    end

    test "is the file as a download, with nosniff and a sandbox policy", ctx do
      conn = read(ctx, "/artifacts/#{ctx.version}/files/one.png")
      assert signed_answer?(conn)
      assert response(conn, 200) == @png
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      [policy] = get_resp_header(conn, "content-security-policy")
      assert String.starts_with?(policy, "default-src 'self'")
      assert String.ends_with?(policy, "; sandbox")

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="one.png"; filename*=UTF-8''one.png)
             ]
    end

    test "serves a Markdown file with the type its bytes show, the charset included", ctx do
      version = store!(ctx, "walkthrough", [file("notes.md", "text/plain", "# Notes\n")])

      conn = read(ctx, "/artifacts/#{version.public_id}/files/notes.md")
      assert response(conn, 200) == "# Notes\n"
      assert get_resp_header(conn, "content-type") == ["text/markdown; charset=utf-8"]
    end

    test "stores the type the bytes show, never the content_type of the push", ctx do
      body = push_body("screenshot", [{"two.png", "image/gif", @png}], %{"name" => "two"})
      assert write(ctx, "/artifacts", body).status == 201

      version = List.last(RunApiStubs.pushed())
      assert [%{content_type: "image/png"}] = version.files

      conn = read(ctx, "/artifacts/#{version.public_id}/files/two.png")
      assert get_resp_header(conn, "content-type") == ["image/png"]
    end

    test "serves HTML and SVG as plain bytes, never inline", ctx do
      file_type!(ctx, "page-file", 64, 1)
      body = push_body("page-file", [{"page.html", "text/html", "<b>"}])
      assert write(ctx, "/artifacts", body).status == 201

      version = List.last(RunApiStubs.pushed())
      conn = read(ctx, "/artifacts/#{version.public_id}/files/page.html")
      assert response(conn, 200) == "<b>"
      assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
      assert ["attachment; " <> _] = get_resp_header(conn, "content-disposition")

      svg = store!(ctx, "screenshot", [file("a b.svg", "image/svg+xml", @svg)], name: "svg")

      conn = read(ctx, "/artifacts/#{svg.public_id}/files/a%20b.svg")
      assert response(conn, 200) == @svg
      assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="a_b.svg"; filename*=UTF-8''a%20b.svg)
             ]
    end

    test "a stored type that is not a plain safe type is served as plain bytes", ctx do
      version = store!(ctx, "screenshot", [file("kept.png", "image/png", @png)], name: "kept")
      [stored] = version.files

      for type <- [
            "text/html",
            "text/html; charset=utf-8",
            "application/xhtml+xml",
            "text/javascript; charset=utf-8",
            "text/plain; boundary=x",
            "text/plain\r\nX-Evil: 1"
          ] do
        {1, _rows} =
          Repo.update_all(from(f in ArtifactFile, where: f.id == ^stored.id),
            set: [content_type: type]
          )

        conn = read(ctx, "/artifacts/#{version.public_id}/files/kept.png")
        assert get_resp_header(conn, "content-type") == ["application/octet-stream"], type
      end
    end

    test "a note with a carriage return, U+200C or U+200D is stored", ctx do
      body =
        push_body("screenshot", [{"note.png", "image/png", @png}], %{
          "name" => "note",
          "note" => "a\r\nb\u200Cc\u200Dd"
        })

      assert write(ctx, "/artifacts", body).status == 201
      assert List.last(RunApiStubs.pushed()).note == "a\nb\u200Cc\u200Dd"
    end

    test "a file of several MiB is sent from disk byte for byte, signed, with every header",
         ctx do
      file_type!(ctx, "big-file", 8 * 1024 * 1024, 1)
      content = :crypto.strong_rand_bytes(5 * 1024 * 1024)
      version = store!(ctx, "big-file", [file("big.bin", "application/octet-stream", content)])

      conn = read(ctx, "/artifacts/#{version.public_id}/files/big.bin")
      # `send_file`: the response is the file on disk, never a binary of it.
      assert conn.state == :file
      assert response(conn, 200) == content
      assert signed_answer?(conn)
      assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      [policy] = get_resp_header(conn, "content-security-policy")
      assert String.ends_with?(policy, "; sandbox")

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="big.bin"; filename*=UTF-8''big.bin)
             ]
    end

    test "the signature is byte for byte the one made over the whole body", ctx do
      conn = read(ctx, "/artifacts/#{ctx.version}/files/one.png")
      [request_signature] = get_req_header(conn, "x-qory-signature-ed25519")

      {_cache, expected} =
        SignedAnswer.headers(
          200,
          request_signature,
          @png,
          nil,
          nil,
          SigningKey.current()
        )

      assert get_resp_header(conn, "x-qory-signature-ed25519") == [expected]
    end

    test "a stored file whose bytes no longer match its digest fails the gateway's check",
         ctx do
      version = Apiary.Artifacts.get_version!(ctx.version)
      [stored] = version.files
      {:ok, path} = Apiary.Artifacts.open_file(stored)
      changed = binary_part(@png, 0, byte_size(@png) - 1) <> "!"
      File.chmod!(path, 0o600)
      File.write!(path, changed)

      conn = read(ctx, "/artifacts/#{ctx.version}/files/one.png")
      assert response(conn, 200) == changed
      refute signed_answer?(conn)
    end

    test "a store that returns a stream is sent in chunks, signed over the stored digest",
         ctx do
      previous = Application.fetch_env(:apiary, Apiary.Artifacts.Store)
      Application.put_env(:apiary, Apiary.Artifacts.Store, adapter: __MODULE__.StreamStore)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:apiary, Apiary.Artifacts.Store, value)
          :error -> Application.delete_env(:apiary, Apiary.Artifacts.Store)
        end
      end)

      file_type!(ctx, "chunked-file", 1024 * 1024, 1)
      content = :crypto.strong_rand_bytes(300_000)
      version = store!(ctx, "chunked-file", [file("c.bin", "application/octet-stream", content)])

      conn = read(ctx, "/artifacts/#{version.public_id}/files/c.bin")
      assert conn.state == :chunked
      assert response(conn, 200) == content
      assert signed_answer?(conn)
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert ["attachment; " <> _] = get_resp_header(conn, "content-disposition")
    end

    test "a filename that is not ASCII has one _ per character in its plain name", ctx do
      version =
        store!(ctx, "screenshot", [file("caf\u00e9 \u00fc.png", "image/png", @png)], name: "cafe")

      conn = read(ctx, "/artifacts/#{version.public_id}/files/caf%C3%A9%20%C3%BC.png")
      assert response(conn, 200) == @png

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="caf___.png"; filename*=UTF-8''caf%C3%A9%20%C3%BC.png)
             ]
    end

    test "another work item's version, an unknown one and a malformed id are the same 404",
         ctx do
      other = other_run()

      theirs = store!(other, "screenshot", [file("one.png", "image/png", @png)])

      answers =
        for path <- [
              "/artifacts/#{theirs.public_id}/files/one.png",
              "/artifacts/#{Apiary.PublicId.generate("av")}/files/one.png",
              "/artifacts/not-a-version/files/one.png",
              "/artifacts/#{ctx.version}/files/two.png"
            ] do
          conn = read(ctx, path)
          assert signed_answer?(conn)
          {conn.status, conn.resp_body}
        end

      assert Enum.uniq(answers) == [{404, ~s({"error":"not_found"})}]

      # The other run reads its version; this run's key does not.
      conn =
        read(ctx, "/artifacts/#{theirs.public_id}/files/one.png",
          key: other.key,
          run_id: other.run.node_run_id
        )

      assert response(conn, 200) == @png
    end

    test "a filename is compared, never used as a path", ctx do
      for name <- [
            "..",
            "%2E%2E",
            "..%2Fone.png",
            "%2E%2E%2F%2E%2E%2Fetc%2Fpasswd",
            "one.png%00",
            "ONE.PNG"
          ] do
        conn = read(ctx, "/artifacts/#{ctx.version}/files/#{name}")
        assert conn.status == 404, name
      end
    end
  end

  describe "POST artifacts" do
    test "stores a version as the run, for its work item", ctx do
      body =
        push_body("screenshot", [{"one.png", "image/png", @png}], %{
          "name" => "checkout",
          "note" => "After the fix."
        })

      conn = write(ctx, "/artifacts", body)
      assert signed_answer?(conn)
      [version] = RunApiStubs.pushed()

      assert json_response(conn, 201) == %{
               "version" => 1,
               "artifact" => %{
                 "type" => "screenshot",
                 "name" => "checkout",
                 "version" => %{"id" => version.public_id, "number" => 1}
               }
             }

      assert version.artifact.work_item_id == ctx.work_item.id
      assert {:run, %DispatchRun{id: id}} = version.opts[:actor]
      assert id == ctx.dispatch_run.id
      assert version.note == "After the fix."
      assert version.opts[:stage_id] == ctx.dispatch_run.stage_id
      assert [%{filename: "one.png", content_type: "image/png", content: @png}] = version.files
    end

    test "a body the contract refuses is 400 with the member", ctx do
      cases = [
        {"not json", "body"},
        {"[]", "body"},
        {%{"files" => []}, "type"},
        {push_body("screenshot", []), "files"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{"extra" => 1}), "extra"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{"name" => "../x"}), "name"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{"name" => "Check_out"}),
         "name"},
        {push_body("Screenshot", [{"a.png", "image/png", "x"}]), "type"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{
           "note" => "a" <> String.duplicate("\u0301", 4001)
         }), "note"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{"note" => "a\u0085b"}), "note"},
        {push_body("screenshot", [{"a.png", "image/png", @png}], %{"note" => "a\u202Eb"}),
         "note"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}], %{
           String.duplicate("k", 65) => 1
         }), "body"},
        {push_body("screenshot", [{"a.png", "not a type", "x"}]), "files[0].content_type"},
        {push_body("screenshot", [{"a.png", "image/png", "x"}, {"a.png", "image/png", "y"}]),
         "files[1].filename"}
      ]

      for {body, member} <- cases do
        conn = write(ctx, "/artifacts", body)
        assert signed_answer?(conn)
        assert json_response(conn, 400) == %{"error" => "invalid_request", "names" => [member]}
      end

      assert RunApiStubs.pushed() == []
    end

    test "a filename outside the rule of Apiary.Artifacts.Filename is 400", ctx do
      for name <- [
            "..",
            ".",
            "../x.png",
            "a/b.png",
            "a\\b.png",
            "a\u0000.png",
            "a\n.png",
            "a\u202Eb.png",
            ""
          ] do
        conn = write(ctx, "/artifacts", push_body("screenshot", [{name, "image/png", @png}]))

        assert json_response(conn, 400) == %{
                 "error" => "invalid_request",
                 "names" => ["files[0].filename"]
               },
               inspect(name)
      end

      # The checks of the body run before those of the type.
      for {body, member} <- [
            {push_body("no-such-type", [{"a.png", "image/png", @png}], %{"note" => "a\u202Eb"}),
             "note"},
            {push_body("no-such-type", [{"a.png", "image/png", @png}], %{"note" => "a\u2028b"}),
             "note"},
            {push_body("no-such-type", [{"a\u202Eb.png", "image/png", @png}]),
             "files[0].filename"},
            {push_body("no-such-type", [{"a\u2029b.png", "image/png", @png}]),
             "files[0].filename"}
          ] do
        assert json_response(write(ctx, "/artifacts", body), 400) == %{
                 "error" => "invalid_request",
                 "names" => [member]
               }
      end

      long = String.duplicate("a", 256)
      conn = write(ctx, "/artifacts", push_body("screenshot", [{long, "image/png", "x"}]))
      assert json_response(conn, 400)["names"] == ["files[0].filename"]
      assert RunApiStubs.pushed() == []
    end

    test "content that is not strict base64 is 400", ctx do
      for content <- ["not base64!", "eA", "eA==\n"] do
        body = %{
          "type" => "screenshot",
          "files" => [
            %{"filename" => "a.png", "content_type" => "image/png", "content_base64" => content}
          ]
        }

        conn = write(ctx, "/artifacts", body)

        assert json_response(conn, 400) == %{
                 "error" => "invalid_request",
                 "names" => ["files[0].content_base64"]
               }
      end

      assert RunApiStubs.pushed() == []
    end

    test "more files than the type takes is 422 with the type and the limit", ctx do
      files = for n <- 1..11, do: {"#{n}.png", "image/png", @png}
      conn = write(ctx, "/artifacts", push_body("screenshot", files))

      assert json_response(conn, 422) == %{
               "error" => "too_many_files",
               "type" => "screenshot",
               "limit" => 10,
               "message" => "Push at most 10 files in one version of screenshot."
             }

      assert RunApiStubs.pushed() == []
    end

    test "files over the type's size limit together are 422 with the type and the limit",
         ctx do
      file_type!(ctx, "small-file", 16, 2)

      assert write(
               ctx,
               "/artifacts",
               push_body("small-file", [{"a.png", "image/png", String.duplicate("x", 16)}])
             ).status ==
               201

      conn =
        write(
          ctx,
          "/artifacts",
          push_body("small-file", [{"a.png", "image/png", String.duplicate("x", 17)}])
        )

      assert json_response(conn, 422) == %{
               "error" => "too_large",
               "type" => "small-file",
               "limit" => 16,
               "message" =>
                 "Shrink the files of one version of small-file to at most 16 bytes together."
             }

      assert length(RunApiStubs.pushed()) == 1

      # Two files of 8 and 9 bytes: each within 16, together over it.
      conn =
        write(
          ctx,
          "/artifacts",
          push_body("small-file", [
            {"a.png", "image/png", String.duplicate("x", 8)},
            {"b.png", "image/png", String.duplicate("x", 9)}
          ])
        )

      assert json_response(conn, 422)["error"] == "too_large"
      assert length(RunApiStubs.pushed()) == 1
    end

    test "a body over 32 MiB is 413 before it is decoded or verified", ctx do
      body = String.duplicate(" ", Body.max_bytes(:push) + 1)
      conn = write(ctx, "/artifacts", body)
      # `ApiaryWeb.Contract.RawBody` stops reading it, before the signature is checked.
      refute signed_answer?(conn)
      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
      assert RunApiStubs.pushed() == []
    end

    test "a type the workspace does not have is 422 unknown_type", ctx do
      conn =
        write(ctx, "/artifacts", push_body("demo-findings", [{"a.md", "text/markdown", "x"}]))

      assert json_response(conn, 422) == %{
               "error" => "unknown_type",
               "type" => "demo-findings",
               "message" =>
                 "Define the artifact type demo-findings in the workspace's Artifact types, " <>
                   "then run the round again."
             }
    end

    test "a standard type the workspace hides is 422 unknown_type, with the step to switch it on",
         ctx do
      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^ctx.work_item_workspace.id),
          set: [shown_standard_types: ["walkthrough"]]
        )

      conn = write(ctx, "/artifacts", push_body("mockup", [{"a.png", "image/png", "x"}]))

      assert signed_answer?(conn)

      assert json_response(conn, 422) == %{
               "error" => "unknown_type",
               "type" => "mockup",
               "message" =>
                 "Switch on the artifact type mockup in the workspace's Artifact types, " <>
                   "then run the round again."
             }

      assert RunApiStubs.pushed() == []
    end

    test "a submission.json the type's schema takes is stored as a version of submission",
         ctx do
      submission = %{
        "ref" => "qory/wi_example",
        "verdict" => "passed",
        "repositories" => [
          %{
            "system" => "forge.example.com",
            "path" => "example/shop",
            "commit" => String.duplicate("a", 40),
            "draft" => %{
              "number" => 4,
              "url" => "https://forge.example.com/example/shop/pull/4",
              "title" => "Gift cards",
              "state" => "draft",
              "action" => "opened"
            }
          }
        ],
        "text" => %{"title" => "Gift cards", "description" => "Adds gift cards to checkout."}
      }

      bytes = Jason.encode!(submission)
      body = push_body("submission", [{"submission.json", "application/json", bytes}])
      conn = write(ctx, "/artifacts", body)

      assert %{"artifact" => %{"type" => "submission", "version" => %{"id" => id, "number" => 1}}} =
               json_response(conn, 201)

      assert Apiary.Artifacts.newest(ctx.work_item, "submission", "main").public_id == id
      assert [%{files: [%{filename: "submission.json", content: ^bytes}]}] = RunApiStubs.pushed()

      # A submission with no verdict fails the type's schema.
      bytes = Jason.encode!(Map.delete(submission, "verdict"))
      body = push_body("submission", [{"submission.json", "application/json", bytes}])
      conn = write(ctx, "/artifacts", body)
      assert json_response(conn, 422)["error"] == "invalid_artifact"
      assert length(RunApiStubs.pushed()) == 1
    end

    test "change is no standard type: a push of it is 422 unknown_type", ctx do
      file = {"change.json", "application/json", ~s({"url":"https://forge.example.com/pr/4"})}
      conn = write(ctx, "/artifacts", push_body("change", [file]))

      assert json_response(conn, 422) == %{
               "error" => "unknown_type",
               "type" => "change",
               "message" =>
                 "Define the artifact type change in the workspace's Artifact types, " <>
                   "then run the round again."
             }

      assert RunApiStubs.pushed() == []
    end

    test "a submission to a workspace without the type is 422 unknown_type, with the step " <>
           "to define it",
         ctx do
      {1, _rows} =
        Repo.delete_all(
          from t in Apiary.Artifacts.Type,
            where: t.workspace_id == ^ctx.work_item_workspace.id and t.name == "submission"
        )

      file = {"submission.json", "application/json", ~s({"ref":"qory/wi_example"})}
      conn = write(ctx, "/artifacts", push_body("submission", [file]))

      assert signed_answer?(conn)

      assert json_response(conn, 422) == %{
               "error" => "unknown_type",
               "type" => "submission",
               "message" =>
                 "Define the artifact type submission in the workspace's Artifact types, " <>
                   "then run the round again."
             }

      assert RunApiStubs.pushed() == []
    end

    test "what the push returns is answered with the type, its limit and the member",
         ctx do
      cases = [
        {{:too_large, 900}, 422,
         %{
           "error" => "too_large",
           "type" => "walkthrough",
           "limit" => 900,
           "message" =>
             "Shrink the files of one version of walkthrough to at most 900 bytes together."
         }},
        {{:too_many_files, 1}, 422,
         %{
           "error" => "too_many_files",
           "type" => "walkthrough",
           "limit" => 1,
           "message" => "Push at most 1 file in one version of walkthrough."
         }},
        {{:invalid, {:format, 0}}, 422,
         %{
           "error" => "invalid_artifact",
           "names" => ["files[0]"],
           "message" =>
             "Fix a.md to match the format of walkthrough: " <>
               "a document is a Markdown file of UTF-8 text."
         }},
        {{:invalid, {:extension, 0}}, 422,
         %{
           "error" => "invalid_artifact",
           "names" => ["files[0]"],
           "message" =>
             "Fix a.md to match the format of walkthrough: " <>
               "the filename of a document ends in .md."
         }},
        {{:invalid, {:schema, 0, %{path: "#/summary", error: "value is not of type string"}}},
         422,
         %{
           "error" => "invalid_artifact",
           "names" => ["files[0]"],
           "message" =>
             "Fix a.md to match the format of walkthrough: " <>
               "at #/summary, value is not of type string."
         }},
        {{:invalid, {:unreadable, 0}}, 422,
         %{
           "error" => "invalid_artifact",
           "names" => ["files[0]"],
           "message" => "Push a.md again: Qory Apiary could not read it after it was received."
         }},
        {{:invalid, :no_video}, 422,
         %{
           "error" => "invalid_artifact",
           "names" => ["files"],
           "message" =>
             "Add an MP4 or WebM video to the version of walkthrough: " <>
               "a WebVTT file goes with a video."
         }},
        {{:invalid, {:filename, 0}}, 400,
         %{"error" => "invalid_request", "names" => ["files[0].filename"]}},
        {{:invalid, :note}, 400, %{"error" => "invalid_request", "names" => ["note"]}},
        {{:unknown_type, "walkthrough"}, 422,
         %{
           "error" => "unknown_type",
           "type" => "walkthrough",
           "message" =>
             "Switch on the artifact type walkthrough in the workspace's Artifact types, " <>
               "then run the round again."
         }},
        {:not_found, 404, %{"error" => "not_found"}},
        {:store_unavailable, 503, %{"error" => "unavailable"}},
        # A run that ended after the check before the push, found ended under the work
        # item's lock.
        {:run_ended, 409,
         %{
           "error" => "run_ended",
           "message" => "The run has ended, so it can no longer push artifacts or give a verdict."
         }}
      ]

      for {push_error, status, answer} <- cases do
        RunApiStubs.put(:push_error, push_error)

        conn =
          write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}]))

        assert signed_answer?(conn)
        assert json_response(conn, status) == answer, inspect(push_error)
      end
    end

    test "a proposal is one Markdown file with images and sources.json, and each refusal says why",
         ctx do
      md = {"proposal.md", "text/markdown", "# Gift cards\n\n![Checkout](checkout.svg)\n"}
      sources = {"sources.json", "application/json", ~s({"sources": []})}
      svg = {"checkout.svg", "image/svg+xml", @svg}
      png = {"cart.png", "image/png", @png}
      # The run's explore inputs list one destination, the target of one_id.
      destination = Apiary.WorkItemsFixtures.destination_fixture(ctx.scope).public_id

      documents =
        Repo.one!(from r in Apiary.Runs.Run, where: r.id == ^ctx.run.id, select: r.run_documents)

      documents =
        put_in(
          (documents && Jason.decode!(documents)) || %{},
          [Access.key("inputs", %{}), "destinations"],
          [%{"id" => destination}]
        )

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^ctx.run.id),
          set: [run_documents: Jason.encode!(documents)]
        )

      one_id = ~s({"targets": [{"id": "#{destination}", "why": "The checkout."}]})
      none = ~s({"targets": [{"id": "tg_0123456789abcdef", "why": "The checkout."}]})

      two_ids =
        ~s({"targets": [{"id": "tg_0123456789abcdef", "why": "a"}, {"id": "tg_0123456789abcdef", "why": "b"}]})

      targets = {"targets.json", "application/json", one_id}

      conn = write(ctx, "/artifacts", push_body("proposal", [md, svg, png, sources, targets]))
      assert %{"artifact" => %{"type" => "proposal"}} = json_response(conn, 201)

      unsafe = ~s(<svg xmlns="http://www.w3.org/2000/svg"><a href="https://example.com/"/></svg>)
      escaped = ~s(<svg xmlns="http://www.w3.org/2000/svg"><rect fill="\\0"/></svg>)
      iframe = ~s(<svg xmlns="http://www.w3.org/2000/svg"><iframe/></svg>)

      big_svg =
        ~s(<svg xmlns="http://www.w3.org/2000/svg"><desc>#{String.duplicate("a", 524_288)}</desc></svg>)

      cases = [
        {[md, {"notes.txt", "text/plain", "Gift cards."}], ["files[1]"],
         "Fix notes.txt to match the format of proposal: a proposal is one Markdown file " <>
           "(.md) with PNG, JPEG, GIF, WebP or SVG images and an optional sources.json and targets.json."},
        {[md, {"cart.png", "image/gif", "GIF89a" <> <<1>>}], ["files[1]"],
         "Replace cart.png with an image of the type its name ends in."},
        {[md, {"checkout.svg", "image/svg+xml", @png}], ["files[1]"],
         "Replace checkout.svg with an image of the type its name ends in."},
        {[{"proposal.md", "text/markdown", <<0xFF>>}], ["files[0]"],
         "Fix proposal.md to match the format of proposal: " <>
           "a document is a Markdown file of UTF-8 text."},
        {[md, {"other.md", "text/markdown", "# Other"}], ["files"],
         "Push one Markdown file (.md) in each version of proposal."},
        {[png], ["files"], "Push one Markdown file (.md) in each version of proposal."},
        {[{"proposal.md", "text/markdown", String.duplicate("a", 262_145)}], ["files[0]"],
         "Shrink proposal.md to at most 262144 bytes."},
        {[md, {"checkout.svg", "image/svg+xml", unsafe}], ["files[1]"],
         "Remove the href attribute from checkout.svg. An SVG in a proposal uses only the " <>
           "elements and attributes the run API document lists, with no script, HTML or " <>
           "reference outside the file."},
        {[md, {"checkout.svg", "image/svg+xml", escaped}], ["files[1]"],
         "Remove a backslash in the fill attribute from checkout.svg. An SVG in a proposal " <>
           "uses only the elements and attributes the run API document lists, with no " <>
           "script, HTML or reference outside the file."},
        {[md, {"checkout.svg", "image/svg+xml", iframe}], ["files[1]"],
         "Remove the iframe element from checkout.svg. An SVG in a proposal uses only the " <>
           "elements and attributes the run API document lists, with no script, HTML or " <>
           "reference outside the file."},
        {[md, {"checkout.svg", "image/svg+xml", "<svg><rect></svg>"}], ["files[1]"],
         "Make checkout.svg a well-formed SVG file in UTF-8 with an svg root element."},
        {[md, {"checkout.svg", "image/svg+xml", "<svg/>"}], ["files[1]"],
         ~s(Set xmlns="http://www.w3.org/2000/svg" on the svg root element of checkout.svg.)},
        {[md, {"checkout.svg", "image/svg+xml", ~s(<svg xmlns="urn:example:x"/>)}], ["files[1]"],
         ~s(Set xmlns="http://www.w3.org/2000/svg" on the svg root element of checkout.svg.)},
        {[md, {"checkout.svg", "image/svg+xml", big_svg}], ["files[1]"],
         "Shrink checkout.svg to at most 524288 bytes."},
        {[md, {"checkout.svg", "image/svg+xml", "<!DOCTYPE svg>" <> @svg}], ["files[1]"],
         "Remove the DOCTYPE from checkout.svg. An SVG in a proposal uses only the elements " <>
           "and attributes the run API document lists, with no script, HTML or reference " <>
           "outside the file."},
        {[md, {"sources.json", "application/json", "{"}], ["files[1]"],
         "Make sources.json valid JSON. The file does not parse as JSON."},
        {[md, {"sources.json", "application/json", String.duplicate(" ", 1_048_577)}],
         ["files[1]"], "Shrink sources.json to at most 1048576 bytes."},
        {[md, {"sources.json", "application/json", ~s({"items": []})}], ["files[1]"],
         "Fix sources.json to match the format of proposal sources: " <>
           "at #, additional properties are not allowed but found property 'items'."},
        {[md, {"sources.json", "application/json", ~s({"sources": [], "sources": []})}],
         ["files[1]"],
         "Fix sources.json to match the format of proposal sources: " <>
           "at #, the object has the key sources twice."},
        {[md, {"targets.json", "application/json", "{"}], ["files[1]"],
         "Make targets.json valid JSON. The file does not parse as JSON."},
        {[md, {"targets.json", "application/json", String.duplicate(" ", 1_048_577)}],
         ["files[1]"], "Shrink targets.json to at most 1048576 bytes."},
        {[md, {"targets.json", "application/json", ~s({"targets": []})}], ["files[1]"],
         "Fix targets.json to match the format of proposal targets: " <>
           "at #/targets, value should have at least 1 items, got 0."},
        {[md, {"targets.json", "application/json", two_ids}], ["files[1]"],
         "Fix targets.json to match the format of proposal targets: " <>
           "at #/targets/1/id, give target 2 an id that no earlier target has: tg_0123456789abcdef is taken."},
        {[md, {"targets.json", "application/json", none}], ["files[1]"],
         "Fix targets.json to match the format of proposal targets: " <>
           "at #/targets/0/id, give target 1 the id of a destination of the run: tg_0123456789abcdef is none."}
      ]

      for {files, names, message} <- cases do
        conn = write(ctx, "/artifacts", push_body("proposal", files))

        assert json_response(conn, 422) == %{
                 "error" => "invalid_artifact",
                 "names" => names,
                 "message" => message
               },
               message
      end

      assert [_one] = RunApiStubs.pushed()
    end

    test "a mockup with screens.json is checked as pages, and each refusal has its cause", ctx do
      page = fn title, body ->
        ~s(<!doctype html><html><head><meta charset="utf-8"><title>#{title}</title></head>) <>
          "<body>#{body}</body></html>"
      end

      index =
        Jason.encode!(%{
          "start" => "home",
          "screens" => [
            %{
              "id" => "home",
              "title" => "Home",
              "file" => "home.html",
              "criteria" => ["ac-1"],
              "links" => []
            }
          ]
        })

      screens = {"screens.json", "application/json", index}
      home = {"home.html", "text/html", page.("Home", "<p>Hello</p>")}

      conn = write(ctx, "/artifacts", push_body("mockup", [screens, home]))
      assert %{"artifact" => %{"type" => "mockup"}} = json_response(conn, 201)

      # Pictures, with no screens.json, are a mockup of images as before.
      conn = write(ctx, "/artifacts", push_body("mockup", [{"form.png", "image/png", @png}]))
      assert %{"artifact" => %{"type" => "mockup"}} = json_response(conn, 201)

      cases = [
        {[screens, {"home.html", "text/html", page.("Home", "<script>x()</script>")}],
         ["files[1]"],
         "Remove the `<script>` element from `home.html` (screen `home`): a mockup page " <>
           "runs no script."},
        {[screens], ["files"],
         "Add `home.html` to the version: it is the page of screen `home` in `screens.json`."},
        {[screens, home, {"form.png", "image/png", @png}], ["files[2]"],
         "Remove `form.png` from the version: a mockup version has `screens.json` and one " <>
           "page per screen, and no other file."},
        {[{"screens.json", "application/json", ~s({"start": "home"})}, home], ["files[0]"],
         "Fix screens.json to match the format of mockup: " <>
           "at #, property 'screens' is required."}
      ]

      for {files, names, message} <- cases do
        conn = write(ctx, "/artifacts", push_body("mockup", files))

        assert json_response(conn, 422) == %{
                 "error" => "invalid_artifact",
                 "names" => names,
                 "message" => message
               },
               message
      end

      assert [_pages, _images] = RunApiStubs.pushed()
    end

    test "a criterion id that an earlier criterion has: the whole line a run gets", ctx do
      document = Apiary.StagesFixtures.criteria_document()
      [first | rest] = document["criteria"]
      criteria = [first | rest] ++ [%{first | "text" => "Again."}]
      json = Jason.encode!(%{document | "criteria" => criteria})

      conn =
        write(
          ctx,
          "/artifacts",
          push_body("acceptance-criteria", [
            {"acceptance-criteria.json", "application/json", json}
          ])
        )

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["files[0]"],
               "message" =>
                 "Fix acceptance-criteria.json to match the format of acceptance-criteria: " <>
                   "at #/criteria/3/id, give criterion 4 an id that no earlier criterion has: " <>
                   "ac-1 is taken."
             }
    end

    test "a criterion's check is Tests, Person or Demo and a title", ctx do
      document = Apiary.StagesFixtures.criteria_document()
      [first, second, third] = document["criteria"]

      push = fn criteria ->
        json = Jason.encode!(%{document | "criteria" => criteria})

        write(
          ctx,
          "/artifacts",
          push_body("acceptance-criteria", [
            {"acceptance-criteria.json", "application/json", json}
          ])
        )
      end

      for check <- ["Pay with a gift card", "Demo:", "Demo: ", "tests", "Demo: Pay\nagain"] do
        conn = push.([%{first | "check" => check}, second, third])

        assert %{"error" => "invalid_artifact", "names" => ["files[0]"], "message" => message} =
                 json_response(conn, 422),
               inspect(check)

        assert message =~
                 "Fix acceptance-criteria.json to match the format of acceptance-criteria: " <>
                   "at #/criteria/0/check"
      end

      assert RunApiStubs.pushed() == []

      criteria = [
        %{first | "check" => "Tests"},
        %{second | "check" => "Person"},
        %{third | "check" => "Demo: Pay with a gift card"}
      ]

      assert %{"artifact" => %{"type" => "acceptance-criteria"}} =
               json_response(push.(criteria), 201)
    end

    test "acceptance criteria under a name other than main: the whole line a run gets", ctx do
      json = Jason.encode!(Apiary.StagesFixtures.criteria_document())
      files = [{"acceptance-criteria.json", "application/json", json}]

      conn =
        write(ctx, "/artifacts", push_body("acceptance-criteria", files, %{"name" => "other"}))

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["name"],
               "message" =>
                 "Name the acceptance criteria main: a work item has one set of acceptance " <>
                   "criteria, and this push has the name other."
             }

      assert RunApiStubs.pushed() == []

      conn =
        write(ctx, "/artifacts", push_body("acceptance-criteria", files, %{"name" => "main"}))

      assert %{"artifact" => %{"type" => "acceptance-criteria", "name" => "main"}} =
               json_response(conn, 201)
    end

    test "a proposal takes 10 files and 5 MiB together, and no more", ctx do
      md = {"proposal.md", "text/markdown", "# Gift cards"}
      images = for n <- 1..10, do: {"#{n}.png", "image/png", @png}
      conn = write(ctx, "/artifacts", push_body("proposal", [md | images]))

      assert json_response(conn, 422) == %{
               "error" => "too_many_files",
               "type" => "proposal",
               "limit" => 10,
               "message" => "Push at most 10 files in one version of proposal."
             }

      large = @png <> :binary.copy("a", 5_242_880)
      conn = write(ctx, "/artifacts", push_body("proposal", [md, {"a.png", "image/png", large}]))

      assert json_response(conn, 422) == %{
               "error" => "too_large",
               "type" => "proposal",
               "limit" => 5_242_880,
               "message" =>
                 "Shrink the files of one version of proposal to at most 5242880 bytes together."
             }

      assert RunApiStubs.pushed() == []
    end

    test "a run's version of questions or review comments that changes what members wrote is 422",
         ctx do
      cases = [
        {"questions", :id_dropped,
         "Keep every question of the newest version of questions in questions.json: " <>
           "the id of a question is missing."},
        {"questions", :answer_changed,
         "Leave each answer in questions.json as the newest version of questions has it: " <>
           "members write the answers."},
        {"questions", :history_changed,
         "Leave the history of each question in questions.json as the newest version of " <>
           "questions has it, and give a new question no history."},
        {"questions", :reopen_not_kept,
         "Move the answer of a question you reopen, unchanged, to the end of its history " <>
           "in questions.json."},
        {"questions", :asked_changed,
         "Leave asked of each question in questions.json as the newest version of " <>
           "questions has it."},
        {"questions", :reopened_run,
         "Set reopened.run in the history of each question you reopen in questions.json " <>
           "to this run's number."},
        {"questions", :answered_changed,
         "Leave question, context and options of each answered question in " <>
           "questions.json as the newest version of questions has them, set or absent, " <>
           "and its about where it has one."},
        {"questions", :follows_changed,
         "Leave follows of each question in questions.json as the newest version of " <>
           "questions has it."},
        {"questions", :order_changed,
         "Keep the questions of the newest version of questions first in questions.json, " <>
           "in the same order, and add new questions after them."},
        {"questions", :follows_unknown,
         "Set follows of each question you add in questions.json to ids of questions " <>
           "before it in questions.json."},
        {"questions", :new_not_open,
         "Add each question in questions.json as open, with no decision, or as decided, " <>
           "with its decision."},
        {"questions", :asked_run,
         "Set asked.run of each question you add in questions.json to this run's number."},
        {"questions", :decision_option,
         "Set decision.option of each question in questions.json to the title of one of " <>
           "the question's options."},
        {"questions", :decided_not_new,
         "Record each decision in questions.json on a question you add, and set no " <>
           "question already in it to decided."},
        {"questions", :decided_changed,
         "Leave question and options of each question with a decision in questions.json " <>
           "as the newest version of questions has them, and its context, and its about " <>
           "where it has one, while it stays decided or answered: to change them, withdraw " <>
           "the question and add a new one."},
        {"questions", :decision_changed,
         "Leave the decision of each question in questions.json as the newest version of " <>
           "questions has it, and add none: only the run that adds a question records " <>
           "its decision."},
        {"questions", :decision_run,
         "Set decision.run of each question in questions.json to the question's asked.run: " <>
           "only the run that asked a question records a decision on it."},
        {"questions", {:about, "q4", "screenshot", "scenario-2"},
         "Set about of question q4 in questions.json to an output of this work item, " <>
           "or to {\"work_item\": true}: the work item has no screenshot named scenario-2."},
        {"questions", {:about_item, "q4", "acceptance-criteria", "main", "ac-9"},
         "Set about.item of question q4 in questions.json to a criterion id of " <>
           "acceptance-criteria named main: no version of it has ac-9."},
        {"review-comments", :id_dropped,
         "Keep every review comment of the newest version of review-comments in " <>
           "review-comments.json: the id of a review comment is missing."},
        {"review-comments", :comment_added,
         "Remove the review comment you added in review-comments.json: " <>
           "members write review comments."},
        {"review-comments", :comment_changed,
         "Leave on, text, by and at of each review comment in review-comments.json as the " <>
           "newest version of review-comments has them."},
        {"review-comments", :reply_changed,
         "Leave each earlier reply in review-comments.json as the newest version of " <>
           "review-comments has it."},
        {"review-comments", :reply_not_run,
         "Set by.run of your reply in review-comments.json to this run's number."},
        {"review-comments", :replies_added,
         "Add at most one reply to each review comment in review-comments.json."},
        {"review-comments", :not_open,
         "Reply in review-comments.json only to review comments that are open."},
        {"review-comments", :not_closed,
         "Close each review comment you reply to in review-comments.json."},
        {"review-comments", :state_changed,
         "Change the state of a review comment in review-comments.json only by closing an " <>
           "open one with your reply."},
        {"review-comments", :question_unknown,
         "Push the question you asked first, then review-comments.json: the question of a " <>
           "reply with the outcome asked is the id of a question in the newest version of " <>
           "questions."}
      ]

      for {type, reason, message} <- cases do
        RunApiStubs.put(:push_error, {:invalid, {:kept, 0, reason}})

        conn =
          write(ctx, "/artifacts", push_body(type, [{"#{type}.json", "application/json", "{}"}]))

        assert signed_answer?(conn)

        assert json_response(conn, 422) == %{
                 "error" => "invalid_artifact",
                 "names" => ["files[0]"],
                 "message" => message
               },
               inspect({type, reason})
      end

      # Every reason of each check has its message.
      assert Enum.sort(for {"questions", reason, _} <- cases, is_atom(reason), do: reason) ==
               Enum.sort(Apiary.Explore.Questions.reasons())

      assert Enum.sort(for {"review-comments", reason, _} <- cases, do: reason) ==
               Enum.sort(Apiary.Explore.ReviewComments.reasons())
    end

    test "a run that has ended is 409 run_ended, for a push and a verdict", ctx do
      end_run!(ctx)

      for conn <- [
            write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}])),
            write(ctx, "/verdict", %{"verdict" => "passed"})
          ] do
        assert signed_answer?(conn)

        assert json_response(conn, 409) == %{
                 "error" => "run_ended",
                 "message" =>
                   "The run has ended, so it can no longer push artifacts or give a verdict."
               }
      end

      assert RunApiStubs.pushed() == []
      # It still reads its work item.
      assert read(ctx, "/work-item").status == 200
    end

    test "a run lost after its attach and not lost for good pushes and gives a verdict",
         ctx do
      lost!(ctx, [])

      push = write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}]))
      assert push.status == 201
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      assert length(RunApiStubs.pushed()) == 2
    end

    test "a run lost for good is 409 run_ended, for a push and a verdict", ctx do
      silenced!(ctx)

      for conn <- [
            write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}])),
            write(ctx, "/verdict", %{"verdict" => "passed"})
          ] do
        assert json_response(conn, 409)["error"] == "run_ended"
      end

      assert RunApiStubs.pushed() == []
    end

    test "a run whose run of the queue ended is 409 run_ended", ctx do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [state: :ended, end_cause: :run_ended]
        )

      assert json_response(write(ctx, "/verdict", %{"verdict" => "passed"}), 409)["error"] ==
               "run_ended"
    end

    test "a run of Explore with no stage pushes into Explore's stage, so Exists passes",
         ctx do
      # Queued before the workflow model was on: the run and its work item have no stage.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [stage_id: nil, workflow: nil, step: "workflow"]
        )

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: nil,
        stage_state: nil,
        stage_round: nil,
        stage_entry: nil,
        stage_workflow: nil
      )

      refute Apiary.Artifacts.exists?(ctx.work_item, @explore, "proposal")

      body = push_body("proposal", [{"proposal.md", "text/markdown", "# Proposal\n"}])
      assert write(ctx, "/artifacts", body).status == 201

      assert [%{stage_id: @explore, opts: opts}] = RunApiStubs.pushed()
      assert opts[:stage_id] == @explore
      assert Apiary.Artifacts.exists?(ctx.work_item, @explore, "proposal")

      # A run of another workflow with no stage has none; a run with a stage keeps it.
      dispatch_run = Repo.get!(DispatchRun, ctx.dispatch_run.id)

      assert Apiary.Stages.run_stage_id(
               %{dispatch_run | workflow: "build", explore: false},
               ctx.work_item
             ) == nil

      assert Apiary.Stages.run_stage_id(%{dispatch_run | stage_id: "st_other"}, ctx.work_item) ==
               "st_other"
    end
  end

  describe "POST artifacts with a decision" do
    test "stores the id of a person's note; the index has it with the note's time", ctx do
      place!(ctx)
      note = decide!(ctx, :request_changes, note: "Cover the empty cart.")
      assert "gd_" <> _random = note.public_id

      body =
        push_body("screenshot", [{"one.png", "image/png", @png}], %{
          "decision" => note.public_id
        })

      assert json_response(write(ctx, "/artifacts", body), 201)
      [version] = RunApiStubs.pushed()
      assert version.decision_id == note.public_id
      assert version.opts[:decision] == note.public_id

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]

      assert [%{"decision" => decision, "decision_at" => decision_at}] = artifact["versions"]
      assert decision == note.public_id
      assert decision_at == at(note.inserted_at)
    end

    test "an id that is not a person's note on this work item is 422 unknown_decision", ctx do
      place!(ctx)
      approval = decide!(ctx, :approve, versions: [])
      theirs = other_run()

      elsewhere =
        decide!(Map.merge(ctx, %{work_item: theirs.work_item}), :request_changes, note: "Theirs.")

      for id <- [
            approval.public_id,
            elsewhere.public_id,
            "gd_0000000000000000",
            "es_0000000000000000",
            "AC-2"
          ] do
        body = push_body("screenshot", [{"one.png", "image/png", @png}], %{"decision" => id})
        conn = write(ctx, "/artifacts", body)
        assert signed_answer?(conn)

        assert json_response(conn, 422) == %{
                 "error" => "unknown_decision",
                 "message" =>
                   "Set decision to the id of a person's note on this work item, from notes " <>
                     "in GET work-item, or leave decision out."
               }
      end

      assert RunApiStubs.pushed() == []
    end

    # The work item of `ctx` with what a member's move writes: the questions, with q1
    # answered, the review comments, with the comment c1 of Run another round, and the
    # move's event. `{questions, review_comments, answer_id, comment_id}`.
    defp given!(ctx) do
      number = ctx.run.number
      at = "2026-11-25T10:00:00Z"

      question = %{
        "id" => "q1",
        "question" => "Which basket?",
        "options" => [],
        "state" => "answered",
        "about" => %{"work_item" => true},
        "asked" => %{"run" => number, "at" => at},
        "answer" => %{
          "option" => nil,
          "note" => "The main one.",
          "by" => %{"name" => "ann"},
          "at" => at
        }
      }

      comment = %{
        "id" => "c1",
        "on" => %{"run" => number},
        "text" => "Name the file by date.",
        "by" => %{"name" => "ann"},
        "at" => at,
        "state" => "open"
      }

      member = {:member_action, ctx.scope}
      json = &%{filename: &1, content_type: "application/json", binary: Jason.encode!(&2)}

      {:ok, questions} =
        Apiary.Artifacts.push(member, ctx.work_item, "questions", [
          json.("questions.json", %{"questions" => [question]})
        ])

      {:ok, review_comments} =
        Apiary.Artifacts.push(member, ctx.work_item, "review-comments", [
          json.("review-comments.json", %{"review_comments" => [comment]})
        ])

      event =
        Repo.insert!(%Apiary.WorkItems.WorkItemEvent{
          organisation_id: ctx.work_item.organisation_id,
          workspace_id: ctx.work_item.workspace_id,
          work_item_id: ctx.work_item.id,
          kind: :answered,
          actor_kind: :person,
          actor_id: ctx.scope.user.id,
          at: DateTime.utc_now(),
          data: %{
            "take_in" => ctx.work_item.take_in,
            "attempt" => ctx.dispatch_run.attempt,
            "count" => 1,
            "questions" => ["q1"],
            "review_comment" => "c1",
            "round_comment" => true
          }
        })

      {questions, review_comments, Apiary.PublicId.derive("an", event.id <> ":q1"),
       Apiary.PublicId.derive("rc", event.id <> ":c1")}
    end

    defp unreadable!(%{files: [file]}) do
      {:ok, path} = Apiary.Artifacts.open_file(file)
      File.rm!(path)
    end

    test "GET artifacts and GET work-item are 503 while the questions file cannot be read",
         ctx do
      place!(ctx)
      {questions, _review_comments, _answer, _comment} = given!(ctx)

      for path <- ["/artifacts", "/work-item"], do: assert(read(ctx, path).status == 200)

      # No read can tell which versions a change record links, so none names an approved
      # version or an input.
      unreadable!(questions)

      for path <- ["/artifacts", "/work-item"] do
        conn = read(ctx, path)
        assert signed_answer?(conn)
        assert %{"error" => "unavailable"} = json_response(conn, 503)
      end
    end

    test "stores an answer's and a comment's id; a file that cannot be read is 503", ctx do
      place!(ctx)
      {_questions, _review_comments, answer, comment} = given!(ctx)

      for id <- [answer, comment] do
        body = push_body("screenshot", [{"one.png", "image/png", @png}], %{"decision" => id})
        assert json_response(write(ctx, "/artifacts", body), 201)
      end

      assert Enum.map(RunApiStubs.pushed(), & &1.decision_id) == [answer, comment]

      # With the newest review comments, or the newest questions, unreadable, no version
      # is stored. Each leg writes both documents again first, so only one is unreadable.
      for leg <- [:review_comments, :questions] do
        {questions, review_comments, answer, comment} = given!(ctx)
        unreadable!(if leg == :questions, do: questions, else: review_comments)

        for id <- [answer, comment] do
          body = push_body("screenshot", [{"one.png", "image/png", @png}], %{"decision" => id})
          conn = write(ctx, "/artifacts", body)
          assert signed_answer?(conn)
          assert %{"error" => "unavailable"} = json_response(conn, 503)
        end
      end

      assert length(RunApiStubs.pushed()) == 2
    end

    test "a decision that is not text is 400 invalid_request", ctx do
      for value <- [1, true, %{"id" => "gd_0000000000000000"}] do
        body = push_body("screenshot", [{"one.png", "image/png", @png}], %{"decision" => value})

        assert json_response(write(ctx, "/artifacts", body), 400) == %{
                 "error" => "invalid_request",
                 "names" => ["decision"]
               }
      end

      # A null decision is none.
      body = push_body("screenshot", [{"one.png", "image/png", @png}], %{"decision" => nil})
      assert json_response(write(ctx, "/artifacts", body), 201)
      assert [%{decision_id: nil}] = RunApiStubs.pushed()
    end
  end

  describe "POST artifacts with withdraw" do
    defp withdrawal(type, name, extra \\ %{}),
      do: Map.merge(%{"type" => type, "name" => name, "withdraw" => true}, extra)

    defp screenshot(name, content) do
      push_body("screenshot", [{"one.png", "image/png", content}], %{"name" => name})
    end

    test "stores a version with no files, which the index marks withdrawn", ctx do
      assert write(
               ctx,
               "/artifacts",
               push_body("screenshot", [{"one.png", "image/png", @png}], %{"name" => "scenario-2"})
             ).status == 201

      conn =
        write(
          ctx,
          "/artifacts",
          withdrawal("screenshot", "scenario-2", %{"note" => "Shape removed scenario-2."})
        )

      assert signed_answer?(conn)
      [_pushed, withdrawn] = RunApiStubs.pushed()

      assert json_response(conn, 201) == %{
               "version" => 1,
               "artifact" => %{
                 "type" => "screenshot",
                 "name" => "scenario-2",
                 "version" => %{"id" => withdrawn.public_id, "number" => 2}
               }
             }

      assert withdrawn.withdrawn
      assert withdrawn.files == []
      assert withdrawn.writer == :run
      assert withdrawn.workflow == "explore-a-ticket"
      assert withdrawn.note == "Shape removed scenario-2."
      assert {:run, %DispatchRun{id: id}} = withdrawn.opts[:actor]
      assert id == ctx.dispatch_run.id
      assert withdrawn.opts[:stage_id] == ctx.dispatch_run.stage_id
      refute Repo.exists?(from f in ArtifactFile, where: f.version_id == ^withdrawn.id)

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert artifact["newest_version"] == 2

      assert [
               %{
                 "number" => 2,
                 "withdrawn" => true,
                 "files" => [],
                 "note" => "Shape removed scenario-2."
               },
               %{"number" => 1, "withdrawn" => false, "files" => [_png]}
             ] = artifact["versions"]
    end

    test "stores the decision of a withdrawal, which the index lists with its time", ctx do
      place!(ctx)
      note = decide!(ctx, :request_changes, note: "Drop scenario-2.")
      store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      body = withdrawal("screenshot", "scenario-2", %{"decision" => note.public_id})
      assert json_response(write(ctx, "/artifacts", body), 201)

      [withdrawn] = RunApiStubs.pushed()
      assert withdrawn.withdrawn
      assert withdrawn.decision_id == note.public_id

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]

      assert [%{"withdrawn" => true, "decision" => decision, "decision_at" => decision_at}, _] =
               artifact["versions"]

      assert decision == note.public_id
      assert decision_at == at(note.inserted_at)
    end

    test "refuses a decision that is not a person's note with 422 unknown_decision", ctx do
      place!(ctx)
      approval = decide!(ctx, :approve, versions: [])
      store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      body = withdrawal("screenshot", "scenario-2", %{"decision" => approval.public_id})
      conn = write(ctx, "/artifacts", body)

      assert json_response(conn, 422)["error"] == "unknown_decision"
      assert RunApiStubs.pushed() == []

      [artifact] = json_response(read(ctx, "/artifacts"), 200)["artifacts"]
      assert [%{"number" => 1, "withdrawn" => false}] = artifact["versions"]
    end

    test "a push and a withdrawal of a type only Qory Apiary writes are 400", ctx do
      file = {"change-description.md", "text/markdown", "# A"}

      for body <- [
            push_body("change-description", [file]),
            withdrawal("change-description", "main")
          ] do
        assert json_response(write(ctx, "/artifacts", body), 400) ==
                 %{"error" => "invalid_request", "names" => ["type"]}
      end

      assert RunApiStubs.pushed() == []
    end

    test "takes files as an empty list, and withdraw only as true, false or null", ctx do
      store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2", %{"files" => []}))
      assert %{"artifact" => %{"version" => %{"number" => 2}}} = json_response(conn, 201)

      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2", %{"withdraw" => 1}))
      assert json_response(conn, 400) == %{"error" => "invalid_request", "names" => ["withdraw"]}

      # Without withdraw, a push needs files as before.
      for withdraw <- [false, nil] do
        conn =
          write(
            ctx,
            "/artifacts",
            withdrawal("screenshot", "scenario-2", %{"withdraw" => withdraw})
          )

        assert json_response(conn, 400) == %{"error" => "invalid_request", "names" => ["files"]}
      end

      assert [%{number: 2}] = RunApiStubs.pushed()
    end

    test "refuses a name with no version, files and a withdrawal", ctx do
      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2"))
      assert signed_answer?(conn)

      assert json_response(conn, 409) == %{
               "error" => "no_version",
               "type" => "screenshot",
               "message" =>
                 "Withdraw only a stored artifact. screenshot/scenario-2 has no version outside cancelled runs."
             }

      store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      conn =
        write(
          ctx,
          "/artifacts",
          push_body("screenshot", [{"scenario-2.png", "image/png", @png}], %{
            "name" => "scenario-2",
            "withdraw" => true
          })
        )

      assert json_response(conn, 422) == %{
               "error" => "withdrawal_with_files",
               "type" => "screenshot",
               "message" =>
                 "Push either files or a withdrawal. A withdrawal of screenshot/scenario-2 " <>
                   "stores no files, and the push has 1 file."
             }

      assert write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2")).status == 201
      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2"))

      assert json_response(conn, 409) == %{
               "error" => "already_withdrawn",
               "type" => "screenshot",
               "message" =>
                 "Leave screenshot/scenario-2 as it is. Its newest version, v2, is already a " <>
                   "withdrawal."
             }

      # Only the one withdrawal was stored.
      assert [%{number: 2, withdrawn: true}] = RunApiStubs.pushed()

      numbers =
        for artifact <- json_response(read(ctx, "/artifacts"), 200)["artifacts"],
            into: %{},
            do: {artifact["name"], artifact["newest_version"]}

      assert numbers == %{"scenario-2" => 2}
    end

    test "refuses each type Qory Apiary reads itself, before the files", ctx do
      for type <- ~w(questions review-comments verdict proposal) do
        for body <- [
              withdrawal(type, "main"),
              push_body(type, [{"a.json", "application/json", "{}"}], %{"withdraw" => true})
            ] do
          conn = write(ctx, "/artifacts", body)
          assert signed_answer?(conn)

          assert json_response(conn, 422) == %{
                   "error" => "type_not_withdrawable",
                   "type" => type,
                   "message" =>
                     "Push a new version of #{type} instead. Qory Apiary reads questions, " <>
                       "review-comments, verdict and proposal itself, so a run cannot " <>
                       "withdraw them."
                 }
        end
      end

      assert RunApiStubs.pushed() == []
    end

    test "refuses a custom type with withdrawable false, before the files", ctx do
      {:ok, _type} =
        Apiary.Artifacts.insert_template_type(ctx.scope, ctx.work_item_workspace, %{
          "name" => "demo-script",
          "base_view" => "file",
          "withdrawable" => false
        })

      store!(ctx, "demo-script", [file("one.txt", "text/plain", "a")], name: "scenario-2")

      for body <- [
            withdrawal("demo-script", "scenario-2"),
            push_body("demo-script", [{"a.txt", "text/plain", "a"}], %{
              "name" => "scenario-2",
              "withdraw" => true
            })
          ] do
        conn = write(ctx, "/artifacts", body)
        assert signed_answer?(conn)

        assert json_response(conn, 422) == %{
                 "error" => "type_not_withdrawable",
                 "type" => "demo-script",
                 "message" =>
                   "Push a new version of demo-script instead. The artifact type " <>
                     "demo-script has withdrawable set to false, so a run cannot withdraw " <>
                     "its names."
               }
      end

      assert RunApiStubs.pushed() == []
    end

    # The run's process version has the submit step `submit`, as a version saved before
    # Qory Apiary dropped the step has it.
    defp submits!(ctx, submit), do: record!(ctx, %{"submit" => submit})

    # The run's process version marks the type `name` `deliver`, with `schema` in the
    # type's entry where it is given.
    defp delivers!(ctx, name, schema \\ nil) do
      entry = %{
        "name" => name,
        "base_view" => "structured",
        "deliver" => %{"send" => "end_of_run"}
      }

      entry = if schema, do: Map.put(entry, "json_schema", schema), else: entry
      record!(ctx, %{"artifact_types" => [entry]})
    end

    # The run's process version, with `fields` in its harness record.
    defp record!(ctx, fields) do
      version = Apiary.Processes.version_for(ctx.work_item)
      template = Map.put(fields, "commit", String.duplicate("a", 40))

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^version.id),
          set: [template: template]
        )

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [process_version_id: version.id]
        )

      :ok
    end

    test "refuses a type that the run's process version marks deliver, before the files",
         ctx do
      file_type!(ctx, "demo-submission", 1000, 2)
      delivers!(ctx, "demo-submission")

      store!(ctx, "demo-submission", [file("one.txt", "text/plain", "a")], name: "main")

      for body <- [
            withdrawal("demo-submission", "main"),
            push_body("demo-submission", [{"a.txt", "text/plain", "a"}], %{
              "name" => "main",
              "withdraw" => true
            })
          ] do
        conn = write(ctx, "/artifacts", body)
        assert signed_answer?(conn)

        assert json_response(conn, 422) == %{
                 "error" => "type_not_withdrawable",
                 "type" => "demo-submission",
                 "message" =>
                   "Push a new version of demo-submission instead. The process marks " <>
                     "demo-submission for delivery, so a run cannot withdraw it."
               }
      end

      assert RunApiStubs.pushed() == []
    end

    test "checks a delivered type against its schema in the record, with the same refusal",
         ctx do
      owner = %{"type" => "object", "required" => ["owner"]}

      {:ok, type} =
        Apiary.Artifacts.create_type(ctx.scope, ctx.work_item_workspace, %{
          "name" => "demo-submission",
          "base_view" => "structured",
          "json_schema" => owner
        })

      body =
        push_body("demo-submission", [{"submission.json", "application/json", ~s({"a":1})}])

      # The workspace's type refuses the document; the refusal is the one a delivered type
      # gets from the schema in the record.
      refusal = json_response(write(ctx, "/artifacts", body), 422)

      {1, _rows} =
        Repo.update_all(from(t in Apiary.Artifacts.Type, where: t.id == ^type.id),
          set: [json_schema: %{"type" => "object"}]
        )

      delivers!(ctx, "demo-submission", owner)
      assert json_response(write(ctx, "/artifacts", body), 422) == refusal
      assert refusal["error"] == "invalid_artifact"
      assert RunApiStubs.pushed() == []
    end

    # The harness's `pull-request` type, delivered by the run's process version with
    # `schema` in the record; the workspace's type takes any object.
    defp delivered_pull_request!(ctx, schema) do
      {:ok, _type} =
        Apiary.Artifacts.create_type(ctx.scope, ctx.work_item_workspace, %{
          "name" => "pull-request",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      delivers!(ctx, "pull-request", schema)
    end

    defp pull_request_body(document),
      do: push_body("pull-request", [{"pull-request.json", "application/json", document}])

    test "checks a delivered type against a record schema with the harness primitives", ctx do
      delivered_pull_request!(ctx, Apiary.QoryHarnessFixture.pull_request_schema())

      commit = %{
        "collection" => "example/shop",
        "address" => %{"system" => "forge.example.com", "path" => String.duplicate("a1", 20)}
      }

      document = %{
        "target" => %{"collection" => "example/shop"},
        "title" => "Keep the sale price in the basket",
        "text" => "The basket keeps the sale price.",
        "commits" => [commit],
        "head" => commit,
        "base" => commit,
        "branch" => "sale-price",
        "base_branch" => "main",
        "steps" => [],
        "draft" => true
      }

      conn = write(ctx, "/artifacts", pull_request_body(Jason.encode!(document)))
      assert %{"artifact" => %{"type" => "pull-request"}} = json_response(conn, 201)

      broken = Jason.encode!(%{document | "target" => %{"kind" => "branch"}})

      assert json_response(write(ctx, "/artifacts", pull_request_body(broken)), 422) == %{
               "error" => "invalid_artifact",
               "names" => ["files[0]"],
               "message" =>
                 "Fix pull-request.json to match the format of pull-request: at #/target, " <>
                   "additional properties are not allowed but found property 'kind'."
             }

      assert length(RunApiStubs.pushed()) == 1
    end

    test "refuses a delivered type whose record schema refers to another address", ctx do
      delivered_pull_request!(ctx, %{
        "type" => "object",
        "properties" => %{"target" => %{"$ref" => "https://example.com/primitives.schema.json"}}
      })

      body = pull_request_body(~s({"target":{"collection":"example/shop"}}))

      assert json_response(write(ctx, "/artifacts", body), 422) == %{
               "error" => "invalid_artifact",
               "names" => ["files[0]"],
               "message" =>
                 "Fix pull-request.json to match the format of pull-request: " <>
                   "at #, the JSON Schema cannot be read."
             }

      assert RunApiStubs.pushed() == []
    end

    test "answers a push to an artifact with a version for another adapter's target with 409",
         ctx do
      delivered_pull_request!(ctx, %{"type" => "object"})
      body = pull_request_body(~s({"title":"Keep the sale price in the basket"}))
      assert %{"artifact" => _artifact} = json_response(write(ctx, "/artifacts", body), 201)

      # The run that pushed it is now registered with a target of another adapter, with
      # the same collection ref.
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      other = Apiary.WorkItemsFixtures.work_item_fixture(ctx.scope)
      assert other.adapter_id != work_item.adapter_id

      other_target =
        Apiary.Runs.Target.id_of(
          work_item.organisation_id,
          work_item.workspace_id,
          WorkItem.target(other)
        )

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [target_id: other_target]
        )

      conn = write(ctx, "/artifacts", body)
      assert signed_answer?(conn)

      assert json_response(conn, 409) == %{
               "error" => "collection_clash",
               "message" => "Give the targets different collections."
             }

      assert length(RunApiStubs.pushed()) == 1
    end

    test "withdraws a name of another custom type when the process delivers a type", ctx do
      file_type!(ctx, "demo-submission", 1000, 2)
      file_type!(ctx, "demo-script", 1000, 2)
      delivers!(ctx, "demo-submission")

      store!(ctx, "demo-script", [file("one.txt", "text/plain", "a")], name: "scenario-2")

      conn = write(ctx, "/artifacts", withdrawal("demo-script", "scenario-2"))
      assert %{"artifact" => %{"version" => %{"number" => 2}}} = json_response(conn, 201)
    end

    test "withdraws a name of the type that its process version's submit sets", ctx do
      file_type!(ctx, "demo-submission", 1000, 2)
      submits!(ctx, %{"type" => "demo-submission", "send" => "end_of_run"})

      store!(ctx, "demo-submission", [file("one.txt", "text/plain", "a")], name: "main")

      conn = write(ctx, "/artifacts", withdrawal("demo-submission", "main"))
      assert %{"artifact" => %{"version" => %{"number" => 2}}} = json_response(conn, 201)
    end

    test "withdraws a name of a type that a process with no submit does not name", ctx do
      file_type!(ctx, "demo-submission", 1000, 2)
      store!(ctx, "demo-submission", [file("one.txt", "text/plain", "a")], name: "main")

      conn = write(ctx, "/artifacts", withdrawal("demo-submission", "main"))
      assert %{"artifact" => %{"version" => %{"number" => 2}}} = json_response(conn, 201)
    end

    test "refuses a standard type its template sets withdrawable false for", ctx do
      store!(ctx, "mockup", [file("one.png", "image/png", @png)], name: "home")

      # Before the lock, a run withdraws the name; a lock on another name leaves it.
      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^ctx.work_item.workspace_id),
          set: [locked_standard_types: ["screenshot"]]
        )

      assert write(ctx, "/artifacts", withdrawal("mockup", "home")).status == 201
      store!(ctx, "mockup", [file("two.png", "image/png", @png)], name: "home")

      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^ctx.work_item.workspace_id),
          set: [locked_standard_types: ["mockup"]]
        )

      conn = write(ctx, "/artifacts", withdrawal("mockup", "home"))
      assert signed_answer?(conn)

      assert json_response(conn, 422) == %{
               "error" => "type_not_withdrawable",
               "type" => "mockup",
               "message" =>
                 "Push a new version of mockup instead. The artifact type mockup has " <>
                   "withdrawable set to false, so a run cannot withdraw its names."
             }
    end

    test "withdraws a name of a custom type that sets no withdrawable", ctx do
      file_type!(ctx, "demo-script", 1000, 2)
      store!(ctx, "demo-script", [file("one.txt", "text/plain", "a")], name: "scenario-2")

      conn = write(ctx, "/artifacts", withdrawal("demo-script", "scenario-2"))
      assert %{"artifact" => %{"version" => %{"number" => 2}}} = json_response(conn, 201)
    end

    test "refuses a name whose newest version a person approved, before the other 409s",
         ctx do
      version =
        store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      decide!(ctx, :approve, versions: [version.public_id])

      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2"))
      assert signed_answer?(conn)

      assert json_response(conn, 422) == %{
               "error" => "type_not_withdrawable",
               "type" => "screenshot",
               "message" =>
                 "Push a new version of screenshot/scenario-2 instead. A member approved its " <>
                   "newest version, v1, so a run cannot withdraw the name."
             }

      # A name with no version is still 409 no_version.
      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-3"))
      assert json_response(conn, 409)["error"] == "no_version"
      assert RunApiStubs.pushed() == []
    end

    test "refuses a name whose approval is automatic or of an older version", ctx do
      automatic = store!(ctx, "screenshot", [file("a.png", "image/png", @png)], name: "auto")
      decide!(ctx, :approve, versions: [automatic.public_id], user_id: nil, automatic: true)

      conn = write(ctx, "/artifacts", withdrawal("screenshot", "auto"))
      assert json_response(conn, 422)["error"] == "type_not_withdrawable"

      older = store!(ctx, "screenshot", [file("b.png", "image/png", @png)], name: "older")
      decide!(ctx, :approve, versions: [older.public_id])
      store!(ctx, "screenshot", [file("b.png", "image/png", @png <> "b")], name: "older")

      conn = write(ctx, "/artifacts", withdrawal("screenshot", "older"))
      assert json_response(conn, 422)["error"] == "type_not_withdrawable"
      assert json_response(conn, 422)["message"] =~ "v1"
      assert RunApiStubs.pushed() == []
    end

    test "withdraws a name when a person only requested changes", ctx do
      version = store!(ctx, "screenshot", [file("a.png", "image/png", @png)], name: "asked")
      decide!(ctx, :request_changes, versions: [version.public_id])

      assert write(ctx, "/artifacts", withdrawal("screenshot", "asked")).status == 201
    end

    test "a withdrawal by a run that ended or that a member cancelled is 409 run_ended",
         ctx do
      store!(ctx, "screenshot", [file("one.png", "image/png", @png)], name: "scenario-2")

      # Running, as a member can cancel it, then cancelled.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [state: "running", started_at: DateTime.utc_now()]
        )

      {:ok, _cancelled} = Apiary.Runs.cancel(ctx.scope, Repo.get!(Run, ctx.run.id))
      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2"))

      assert json_response(conn, 409) == %{
               "error" => "run_ended",
               "message" =>
                 "The run was cancelled, so it can no longer push artifacts or give a verdict."
             }

      # Ended, with no cancel.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [cancel_requested_at: nil, cancel_requested_by_id: nil]
        )

      end_run!(ctx)
      conn = write(ctx, "/artifacts", withdrawal("screenshot", "scenario-2"))

      assert json_response(conn, 409) == %{
               "error" => "run_ended",
               "message" =>
                 "The run has ended, so it can no longer push artifacts or give a verdict."
             }

      assert RunApiStubs.pushed() == []
    end

    test "a type the workspace does not have is refused before the files", ctx do
      conn =
        write(
          ctx,
          "/artifacts",
          push_body("demo-findings", [{"a.json", "application/json", "{}"}], %{
            "withdraw" => true
          })
        )

      assert %{"error" => "unknown_type", "type" => "demo-findings"} = json_response(conn, 422)
    end

    test "the stage's output leaves out a withdrawn name; a push of files lists it again",
         ctx do
      # Explore, on a process version whose Explore has the output screenshot too.
      document = Apiary.Processes.default_document("software")
      [explore | rest] = document["stages"]

      explore =
        Map.update!(explore, "outputs", &(&1 ++ [%{"type" => "screenshot", "required" => false}]))

      {:ok, version} =
        Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, %{
          document
          | "stages" => [explore | rest]
        })

      on_version!(ctx, version)
      place!(ctx)

      outputs = fn ->
        Enum.filter(
          json_response(read(ctx, "/work-item"), 200)["outputs"],
          &(&1["type"] == "screenshot")
        )
      end

      assert write(ctx, "/artifacts", screenshot("a", @png <> "a")).status == 201
      assert write(ctx, "/artifacts", screenshot("b", @png <> "b")).status == 201
      [a, b] = RunApiStubs.pushed()

      assert [%{"type" => "screenshot", "version" => %{"id" => id}, "check" => "passed"}] =
               outputs.()

      assert id == b.public_id

      # b withdrawn: the output is a's version.
      assert write(ctx, "/artifacts", withdrawal("screenshot", "b")).status == 201
      assert [%{"version" => %{"id" => id}, "check" => "passed"}] = outputs.()
      assert id == a.public_id

      # Both withdrawn: no version, and the Exists check fails.
      assert write(ctx, "/artifacts", withdrawal("screenshot", "a")).status == 201
      assert [%{"version" => nil, "check" => "missing"}] = outputs.()

      # A push of files lists b again.
      assert write(ctx, "/artifacts", screenshot("b", @png <> "c")).status == 201
      again = List.last(RunApiStubs.pushed())
      assert again.number == 3

      assert [%{"version" => %{"id" => id, "number" => 3}, "check" => "passed"}] = outputs.()
      assert id == again.public_id
    end
  end

  describe "the types a run pushes" do
    defp set_workflow!(ctx, workflow) do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [workflow: workflow]
        )
    end

    defp stored?(ctx, type, version),
      do: Apiary.Artifacts.newest(ctx.work_item, type, "main").public_id == version

    test "a run with a declared workflow pushes a type that no list names, and it is stored",
         ctx do
      set_workflow!(ctx, "explore-a-ticket")

      assert %{name: "explore-a-ticket"} =
               Apiary.Processes.workflow_declaration(ctx.work_item_workspace, "explore-a-ticket")

      conn = write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}]))
      version = json_response(conn, 201)["artifact"]["version"]["id"]
      assert stored?(ctx, "walkthrough", version)
    end

    test "a run of a workflow the harness does not declare stores the type too", ctx do
      set_workflow!(ctx, "capture-demo")
      assert Apiary.Processes.workflow_declaration(ctx.work_item_workspace, "capture-demo") == nil

      conn = write(ctx, "/artifacts", push_body("walkthrough", [{"a.md", "text/markdown", "x"}]))
      version = json_response(conn, 201)["artifact"]["version"]["id"]
      assert stored?(ctx, "walkthrough", version)
    end
  end

  describe "POST verdict" do
    test "stores the verdict as a verdict artifact", ctx do
      points = [%{"text" => "The ticket has no steps.", "action" => "run_again"}]
      conn = write(ctx, "/verdict", %{"verdict" => "escalate", "points" => points})

      assert signed_answer?(conn)
      [version] = RunApiStubs.pushed()

      assert json_response(conn, 201)["artifact"] == %{
               "type" => "verdict",
               "name" => "main",
               "version" => %{"id" => version.public_id, "number" => 1}
             }

      assert [%{filename: "verdict.json", content_type: "application/json", content: content}] =
               version.files

      assert Jason.decode!(content) == %{"verdict" => "escalate", "points" => points}
    end

    test "a verdict of a kind that breaks the format, or a member it does not define, is 400",
         ctx do
      for {body, member} <- [
            {%{"verdict" => "Approved"}, "verdict"},
            {%{"verdict" => "1-approved"}, "verdict"},
            {%{"verdict" => "approve_with_conditions"}, "verdict"},
            {%{"verdict" => String.duplicate("a", 65)}, "verdict"},
            {%{"verdict" => 1}, "verdict"},
            {%{}, "verdict"},
            {%{"verdict" => "passed", "gaps" => "No test."}, "gaps"},
            {%{"verdict" => "passed", "type" => "verdict"}, "type"}
          ] do
        conn = write(ctx, "/verdict", body)
        assert json_response(conn, 400) == %{"error" => "invalid_request", "names" => [member]}
      end

      assert RunApiStubs.pushed() == []
    end

    test "a verdict of a kind or with a point action that a later format adds is stored", ctx do
      points = [
        %{
          "text" => "The email shows the old total.",
          "action" => "run_again",
          "fix" => "Fix it."
        },
        %{"text" => "Ask the owner.", "action" => "ask_owner"}
      ]

      for body <- [
            %{"verdict" => "approve-with-conditions", "points" => points},
            %{"verdict" => String.duplicate("a", 64)},
            %{"verdict" => "escalate", "points" => points}
          ] do
        assert write(ctx, "/verdict", body).status == 201, inspect(body)
        assert %{files: [%{content: content}]} = List.last(RunApiStubs.pushed())
        assert Jason.decode!(content) == body
      end
    end

    test "a changes-requested verdict with run_again points is stored with them", ctx do
      points = [%{"text" => "The ticket has no steps.", "action" => "run_again"}]
      body = %{"verdict" => "changes-requested", "points" => points}
      assert write(ctx, "/verdict", body).status == 201
      assert [%{files: [%{content: content}]}] = RunApiStubs.pushed()
      assert Jason.decode!(content) == body
    end

    test "a changes-requested verdict with a go_back point is stored with it", ctx do
      points = [
        %{"text" => "A test fails.", "action" => "run_again"},
        %{
          "text" => "Criterion 2 cannot be met as worded.",
          "action" => "go_back",
          "fix" => "Word criterion 2 again."
        }
      ]

      body = %{"verdict" => "changes-requested", "points" => points}
      assert write(ctx, "/verdict", body).status == 201
      assert [%{files: [%{content: content}]}] = RunApiStubs.pushed()
      assert Jason.decode!(content) == body
    end

    test "a go_back point with escalate, with passed or with a question is 422", ctx do
      go_back = %{"text" => "Criterion 2 cannot be met as worded.", "action" => "go_back"}

      for body <- [
            %{"verdict" => "escalate", "points" => [go_back]},
            %{
              "verdict" => "escalate",
              "points" => [%{"text" => "Ask the owner.", "action" => "ask_owner"}, go_back]
            },
            %{"verdict" => "passed", "points" => [go_back]},
            %{"verdict" => "changes-requested", "points" => [Map.put(go_back, "question", "q1")]}
          ] do
        conn = write(ctx, "/verdict", body)
        assert json_response(conn, 422)["error"] == "invalid_artifact", inspect(body)
      end

      assert RunApiStubs.pushed() == []
    end

    test "a fix on an answer point is 422 invalid_artifact", ctx do
      points = [
        %{
          "text" => "Which basket gets the sale?",
          "action" => "answer",
          "question" => "q2",
          "fix" => "Answer it on the Explore tab."
        }
      ]

      conn = write(ctx, "/verdict", %{"verdict" => "escalate", "points" => points})

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["files[0]"],
               "message" =>
                 "Fix verdict.json to match the format of verdict: at #/points/0, " <>
                   "property 'fix' is not allowed."
             }

      assert RunApiStubs.pushed() == []
    end

    test "a verdict without points is stored without the member, as its schema takes it",
         ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      assert [%{files: [%{content: content}]}] = RunApiStubs.pushed()
      assert Jason.decode!(content) == %{"verdict" => "passed"}
    end

    test "a pushed verdict artifact whose kind breaks the format is 422, as Apiary.Artifacts refuses it",
         ctx do
      body =
        push_body("verdict", [
          {"verdict.json", "application/json", ~s({"verdict":"Approved"})}
        ])

      conn = write(ctx, "/artifacts", body)

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["files[0]"],
               "message" =>
                 "Fix verdict.json to match the format of verdict: at #/verdict, " <>
                   "value does not conform to pattern /^[a-z][a-z0-9-]*\\z/."
             }

      assert RunApiStubs.pushed() == []

      body =
        push_body("verdict", [
          {"verdict.json", "application/json", ~s({"verdict":"changes-requested"})}
        ])

      assert write(ctx, "/artifacts", body).status == 201
    end

    test "a pushed verdict artifact with points null is 422, as Apiary.Artifacts refuses it",
         ctx do
      body =
        push_body("verdict", [
          {"verdict.json", "application/json", ~s({"verdict":"passed","points":null})}
        ])

      conn = write(ctx, "/artifacts", body)
      assert json_response(conn, 422)["error"] == "invalid_artifact"
      assert RunApiStubs.pushed() == []
    end

    test "a body over 64 KiB is 413", ctx do
      text = String.duplicate("x", Body.max_bytes(:verdict))
      points = [%{"text" => text, "action" => "run_again"}]
      conn = write(ctx, "/verdict", %{"verdict" => "escalate", "points" => points})
      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
    end

    test "points the schema refuses are 422 invalid_artifact", ctx do
      run_again = %{"text" => "The ticket has no steps.", "action" => "run_again"}

      for body <- [
            %{"verdict" => "escalate"},
            %{"verdict" => "passed", "points" => [run_again]},
            %{"verdict" => "escalate", "points" => []},
            %{"verdict" => "escalate", "points" => 3},
            %{"verdict" => "escalate", "points" => List.duplicate(run_again, 21)},
            %{"verdict" => "escalate", "points" => [%{run_again | "text" => ""}]},
            %{"verdict" => "escalate", "points" => [%{run_again | "text" => "a\u202Eb"}]},
            %{"verdict" => "escalate", "points" => [%{run_again | "text" => "a\nb"}]},
            %{
              "verdict" => "escalate",
              "points" => [%{run_again | "text" => String.duplicate("x", 501)}]
            },
            %{"verdict" => "escalate", "points" => [%{run_again | "action" => "answer"}]},
            %{"verdict" => "escalate", "points" => [Map.put(run_again, "question", "q1")]},
            %{"verdict" => "escalate", "points" => [Map.put(run_again, "note", "x")]},
            %{
              "verdict" => "changes-requested",
              "points" => [%{"text" => "Which basket?", "action" => "answer", "question" => "q1"}]
            }
          ] do
        conn = write(ctx, "/verdict", body)
        assert json_response(conn, 422)["error"] == "invalid_artifact", inspect(body)
      end

      assert RunApiStubs.pushed() == []
    end

    test "an answer point is taken only about a question open in the current take in", ctx do
      answer =
        &%{"text" => "The ticket names two baskets.", "action" => "answer", "question" => &1}

      run_again = %{"text" => "The ticket has no steps.", "action" => "run_again"}

      not_open = fn point, question ->
        "Push the questions first, or point at an open question in verdict.json: " <>
          "point #{point} is about question #{question}, which is not open."
      end

      # With no questions pushed, no question is open.
      conn = write(ctx, "/verdict", %{"verdict" => "escalate", "points" => [answer.("q1")]})
      assert %{"error" => "invalid_artifact", "message" => message} = json_response(conn, 422)
      assert message == not_open.(1, "q1")

      questions = %{
        "questions" => [
          %{
            "id" => "q1",
            "question" => "Which basket gets the sale?",
            "options" => [],
            "state" => "open",
            "about" => %{"work_item" => true},
            "asked" => %{"run" => ctx.run.number, "at" => "2026-11-08T10:00:00Z"}
          }
        ]
      }

      conn =
        write(
          ctx,
          "/artifacts",
          push_body("questions", [
            {"questions.json", "application/json", Jason.encode!(questions)}
          ])
        )

      assert conn.status == 201

      conn =
        write(ctx, "/verdict", %{"verdict" => "escalate", "points" => [run_again, answer.("q1")]})

      assert conn.status == 201

      # An id that is no question of the newest version is not open either.
      conn =
        write(ctx, "/verdict", %{"verdict" => "escalate", "points" => [run_again, answer.("q7")]})

      assert %{"error" => "invalid_artifact", "message" => message} = json_response(conn, 422)
      assert message == not_open.(2, "q7")
    end
  end

  describe "POST verdict with a track" do
    @tracks [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast track"}
    ]
    @track %{"id" => "fast-track", "reason" => "The change touches one file."}

    # The run placed in Explore, whose gate offers the tracks `ids` of the process.
    defp offering!(ctx, ids) do
      document =
        "software"
        |> Apiary.Processes.default_document()
        |> Map.put("tracks", @tracks)
        |> Apiary.StagesFixtures.update_stage(@explore, fn stage ->
          %{stage | "gate" => Map.put(stage["gate"], "tracks", ids)}
        end)

      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^ctx.dispatch_run.id),
          set: [process_version_id: version.id, stage_id: @explore]
        )
    end

    test "stores a track the gate offers in the verdict's file", ctx do
      offering!(ctx, ["standard", "fast-track"])
      conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => @track})

      assert conn.status == 201
      [version] = RunApiStubs.pushed()
      assert [%{content: content}] = version.files
      assert Jason.decode!(content) == %{"verdict" => "passed", "track" => @track}
    end

    test "a track the gate does not offer is 422 invalid_artifact for track, the fix first",
         ctx do
      offering!(ctx, ["standard"])
      conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => @track})

      assert %{"error" => "invalid_artifact", "names" => ["track"], "message" => message} =
               json_response(conn, 422)

      assert message ==
               "Set track.id to a track that the gate of Explore offers (standard), or leave track out of the verdict. The track fast-track is not offered."

      assert RunApiStubs.pushed() == []
    end

    test "a gate that offers no track, and a run in no stage, refuse a track", ctx do
      offering!(ctx, [])
      conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => @track})

      assert %{"names" => ["track"], "message" => message} = json_response(conn, 422)
      assert message == "Leave track out of the verdict: the gate of Explore offers no track."

      # A stage the version does not have offers no track.
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^ctx.dispatch_run.id),
          set: [stage_id: "st_zzzzzzzzzz"]
        )

      conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => @track})

      assert %{
               "message" =>
                 "Leave track out of the verdict: the gate of the run's stage offers no track."
             } =
               json_response(conn, 422)

      # A run with no stage is a run of Explore: its gate is Explore's.
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^ctx.dispatch_run.id),
          set: [stage_id: nil]
        )

      conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => @track})
      assert %{"message" => message} = json_response(conn, 422)
      assert message == "Leave track out of the verdict: the gate of Explore offers no track."
    end

    test "a verdict pushed as an artifact is checked as POST verdict is", ctx do
      offering!(ctx, ["standard"])

      file = fn track ->
        {"verdict.json", "application/json",
         Jason.encode!(%{"verdict" => "passed", "track" => track})}
      end

      conn = write(ctx, "/artifacts", push_body("verdict", [file.(@track)]))

      assert %{"error" => "invalid_artifact", "names" => ["track"], "message" => message} =
               json_response(conn, 422)

      assert message ==
               "Set track.id to a track that the gate of Explore offers (standard), or leave track out of the verdict. The track fast-track is not offered."

      assert RunApiStubs.pushed() == []

      offered = %{"id" => "standard", "reason" => "The usual change."}
      assert write(ctx, "/artifacts", push_body("verdict", [file.(offered)])).status == 201
    end

    @stage_message "Leave stage out of the verdict: only the run that picks where a work item starts sends one."

    test "a stage is 422 invalid_artifact for stage, on POST verdict and POST artifacts", ctx do
      stage_id = Apiary.Stages.at_row(Apiary.Repo.reload!(ctx.work_item)).stage_id
      verdict = %{"verdict" => "passed", "stage" => %{"id" => stage_id, "reason" => "Ready."}}

      conn = write(ctx, "/verdict", verdict)

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["stage"],
               "message" => @stage_message
             }

      file = {"verdict.json", "application/json", Jason.encode!(verdict)}
      conn = write(ctx, "/artifacts", push_body("verdict", [file]))

      assert json_response(conn, 422) == %{
               "error" => "invalid_artifact",
               "names" => ["stage"],
               "message" => @stage_message
             }

      assert RunApiStubs.pushed() == []
    end

    test "a stage beside changes-requested is the schema's to refuse, at files[0]", ctx do
      stage = %{"id" => "st_0000000001", "reason" => "Ready."}
      conn = write(ctx, "/verdict", %{"verdict" => "changes-requested", "stage" => stage})
      assert %{"error" => "invalid_artifact", "names" => ["files[0]"]} = json_response(conn, 422)
      assert RunApiStubs.pushed() == []
    end

    test "a point with a tag character is 422 at files[0], and one with a joiner is stored",
         ctx do
      body = fn text ->
        %{
          "verdict" => "changes-requested",
          "points" => [%{"text" => text, "action" => "run_again"}]
        }
      end

      conn = write(ctx, "/verdict", body.("The flag \u{E0067} is in the title."))
      assert %{"error" => "invalid_artifact", "names" => ["files[0]"]} = json_response(conn, 422)
      assert RunApiStubs.pushed() == []

      assert write(ctx, "/verdict", body.("The emoji \u{1F468}\u200D\u{1F469} is cut.")).status ==
               201
    end

    test "a track the schema refuses is the schema's, with no id echoed", ctx do
      offering!(ctx, ["standard"])
      long = String.duplicate("a", 5_000)

      for id <- [long, "Fast Track", 7] do
        conn =
          write(ctx, "/verdict", %{
            "verdict" => "passed",
            "track" => %{"id" => id, "reason" => "x"}
          })

        assert %{"names" => names, "message" => message} = json_response(conn, 422)
        assert message =~ "verdict.json"
        refute message =~ long
        assert names == ["files[0]"]
      end
    end

    test "a verdict file that is not JSON is 422 invalid_artifact, as before", ctx do
      offering!(ctx, ["standard"])

      conn =
        write(
          ctx,
          "/artifacts",
          push_body("verdict", [{"verdict.json", "application/json", "{not json"}])
        )

      assert %{"error" => "invalid_artifact", "names" => ["files[0]"]} = json_response(conn, 422)
      assert RunApiStubs.pushed() == []
    end

    test "a null track is no track, and is stored without the member", ctx do
      offering!(ctx, ["standard"])
      assert write(ctx, "/verdict", %{"verdict" => "passed", "track" => nil}).status == 201
      [version] = RunApiStubs.pushed()
      assert [%{content: content}] = version.files
      assert Jason.decode!(content) == %{"verdict" => "passed"}
    end

    test "a null stage is no stage, and is stored without the member", ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed", "stage" => nil}).status == 201
      [version] = RunApiStubs.pushed()
      assert [%{content: content}] = version.files
      assert Jason.decode!(content) == %{"verdict" => "passed"}
    end

    test "a verdict with no track is stored as before where the gate offers tracks", ctx do
      offering!(ctx, ["standard", "fast-track"])
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      [version] = RunApiStubs.pushed()
      assert [%{content: content}] = version.files
      assert Jason.decode!(content) == %{"verdict" => "passed"}
    end

    test "a track of another form is the schema's to refuse, at files[0]", ctx do
      offering!(ctx, ["standard", "fast-track"])

      for track <- [
            %{"id" => "fast-track"},
            %{"id" => "fast-track", "reason" => ""},
            %{"id" => "fast-track", "reason" => "ok", "value" => 1},
            "fast-track"
          ] do
        conn = write(ctx, "/verdict", %{"verdict" => "passed", "track" => track})

        assert %{"error" => "invalid_artifact", "names" => ["files[0]"]} =
                 json_response(conn, 422)
      end
    end
  end

  describe "GET resume/transcript" do
    @transcript_path "~/.claude/projects/-workspace/5f2c9a1e.jsonl"

    # The paused run that `ctx`'s run continues: a registered run of `:scope` (`ctx`'s by
    # default), of `ctx`'s work item, take in and stage unless `:same_item` is false, then
    # of another work item of that scope, ended Paused, with the transcript chunks
    # `chunks`, each `{sequence, offset, bytes}`. `ctx`'s run becomes its second attempt,
    # with the `resume` its claim stores (`Apiary.Runs.Transcript.resume_at_claim/2`).
    defp paused!(ctx, chunks, opts \\ []) do
      scope = Keyword.get(opts, :scope, ctx.scope)

      work_item =
        if Keyword.get(opts, :same_item, true),
          do: ctx.work_item,
          else: Apiary.WorkItemsFixtures.work_item_fixture(scope)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [attempt: 2, of: ctx.dispatch_run.of + 1]
        )

      paused =
        %DispatchRun{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id
        }
        |> DispatchRun.queue_changeset(%{
          work_item_id: work_item.id,
          step: ctx.dispatch_run.step,
          take_in: work_item.take_in || ctx.dispatch_run.take_in,
          attempt: 1,
          of: ctx.dispatch_run.of,
          queued_at: ctx.dispatch_run.queued_at
        })
        |> Ecto.Changeset.change(
          state: :ended,
          end_cause: :run_ended,
          stage_id: ctx.dispatch_run.stage_id
        )
        |> Repo.insert!()

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [continues_id: paused.id]
        )

      run =
        Apiary.RunEventsFixtures.run_fixture(scope, %{
          dispatch_run_id: paused.id,
          projected_sequence: 1,
          registered_at: DateTime.utc_now(),
          registration_labels: %{},
          registration_about: %{},
          registration_digest: :crypto.hash(:sha256, "registration"),
          registration_interval_seconds: 30,
          registration_answer_digest: Apiary.Policy.Render.digest(~s({"version":1})),
          state: "paused",
          exit_state: "paused",
          exit_reason: "model_key_limit",
          exited_at: DateTime.utc_now()
        })

      for {sequence, offset, bytes} <- chunks do
        Repo.insert!(%Apiary.Runs.SessionChunk{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          sequence: sequence,
          session: 1,
          session_id: "5f2c9a1e",
          path: @transcript_path,
          offset: offset,
          bytes: bytes
        })
      end

      resume = %{
        "run_id" => run.node_run_id,
        "session_id" => "5f2c9a1e",
        "path" => @transcript_path
      }

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [resume: resume])

      Repo.get!(Run, run.id)
    end

    @lines [{3, 0, ~s({"a":1}\n)}, {5, 8, ~s({"b":2}\n)}]

    test "is the paused run's transcript, signed, as NDJSON", ctx do
      paused!(ctx, @lines)
      conn = read(ctx, "/resume/transcript")

      assert response(conn, 200) == ~s({"a":1}\n{"b":2}\n)
      assert signed_answer?(conn)
      assert get_resp_header(conn, "content-type") == ["application/x-ndjson"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end

    # The route belongs to the run endpoint's feature, as `run.url` does, so a run that
    # registered reads its transcript whether `workflow_model` is on or off.
    test "belongs to observability, and answers with workflow_model off", ctx do
      assert ApiaryWeb.Contract.TranscriptController.__feature__() == :observability
      RunApiStubs.put(:flag, false)
      paused!(ctx, @lines)

      assert response(read(ctx, "/resume/transcript"), 200) == ~s({"a":1}\n{"b":2}\n)
    end

    test "an unsigned request is 401, with no transcript", ctx do
      paused!(ctx, @lines)
      conn = get(build_conn(), "/v1/runs/#{ctx.run.node_run_id}/resume/transcript")
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
    end

    test "another run's key, another run's id and the paused run are the same 404", ctx do
      paused = paused!(ctx, @lines)
      other = other_run()

      answers =
        for conn <- [
              read(ctx, "/resume/transcript", key: other.key),
              read(ctx, "/resume/transcript", run_id: other.run.node_run_id),
              read(ctx, "/resume/transcript", run_id: paused.node_run_id),
              read(ctx, "/resume/transcript", run_id: Ecto.UUID.generate())
            ] do
          assert signed_answer?(conn)
          {conn.status, conn.resp_body}
        end

      assert Enum.uniq(answers) == [{404, ~s({"error":"not_found"})}]
    end

    test "an error while the chunks are sent ends the answer, with one log line", ctx do
      paused!(ctx, [{3, 0, ~s({"a":1}\n)}, {5, 8, ~s({"b":2}\n)}, {7, 16, ~s({"c":3}\n)}])

      # The second chunk's read raises (`ApiaryWeb.TranscriptStub`).
      ApiaryWeb.TranscriptStub.fail_at(1)

      {conn, log} = ExUnit.CaptureLog.with_log(fn -> read(ctx, "/resume/transcript") end)

      # The status went with the first chunk; the answer stops at the failure, and the
      # chunk after it is not taken.
      assert conn.status == 200
      assert conn.halted
      assert conn.resp_body == ~s({"a":1}\n)
      assert_received {:transcript_pulled, ~s({"a":1}\n)}
      refute_received {:transcript_pulled, _bytes}
      assert log =~ "a transcript stopped while it was sent: RuntimeError"
      refute log =~ ~s({"a":1})
    end

    test "a run that Apiary.Access does not let the key post for is 404", ctx do
      paused!(ctx, @lines)
      assert read(ctx, "/resume/transcript").status == 200

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.ServesNoRun)
      conn = read(ctx, "/resume/transcript")
      assert conn.status == 404
      assert conn.resp_body == ~s({"error":"not_found"})
    end

    test "a run whose claim stored no resume is 404, though it continues a paused run", ctx do
      paused!(ctx, @lines)
      {1, _rows} = Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id), set: [resume: nil])
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a run that continues no paused run is 404", ctx do
      assert read(ctx, "/resume/transcript").resp_body == ~s({"error":"not_found"})
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a paused run of another organisation is 404", ctx do
      %{scope: other} = sign_up_fixture()
      paused!(ctx, @lines, scope: other, same_item: false)
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a paused run of another work item, the one that did not queue this run, is 404",
         ctx do
      paused!(ctx, @lines, same_item: false)
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a run that ended without model_key_limit is 404", ctx do
      paused = paused!(ctx, @lines)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^paused.id),
          set: [state: "cancelled", exit_reason: "stopped"]
        )

      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a continuation lost after its attach and not lost for good reads it", ctx do
      paused!(ctx, @lines)
      lost!(ctx, [])
      assert response(read(ctx, "/resume/transcript"), 200) == ~s({"a":1}\n{"b":2}\n)
    end

    test "a continuation lost for good is 404", ctx do
      paused!(ctx, @lines)
      silenced!(ctx)
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a continuation that ended is 404", ctx do
      paused!(ctx, @lines)
      end_run!(ctx)
      assert read(ctx, "/resume/transcript").status == 404
    end

    test "a gap in the offsets is 404, and the log has no byte of the transcript", ctx do
      paused!(ctx, [{3, 0, "first-line-xq7\n"}, {5, 99, "second-line-xq7\n"}])

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          conn = read(ctx, "/resume/transcript")
          assert conn.status == 404
          refute conn.resp_body =~ "xq7"
        end)

      assert log =~ "reason=gap"
      refute log =~ "xq7"
    end

    test "a transcript over 64 MiB is 404", ctx do
      paused = paused!(ctx, [])
      bytes = :binary.copy("x", 32_768)
      count = div(Apiary.Runs.Transcript.max_file(), 32_768) + 1

      for batch <- Enum.chunk_every(1..count, 128) do
        Repo.insert_all(
          Apiary.Runs.SessionChunk,
          for n <- batch do
            %{
              id: Ecto.UUID.generate(),
              organisation_id: paused.organisation_id,
              workspace_id: paused.workspace_id,
              run_id: paused.id,
              sequence: n,
              session: 1,
              session_id: "5f2c9a1e",
              path: @transcript_path,
              offset: (n - 1) * 32_768,
              bytes: bytes
            }
          end
        )
      end

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert read(ctx, "/resume/transcript").status == 404
        end)

      assert log =~ "reason=too_large"
    end
  end

  describe "through the whole endpoint" do
    # The body is sent as the gateway sends it: `ApiaryWeb.Contract.RawBody` reads it, and
    # nothing is assigned by hand.
    defp sent(ctx, path, body) do
      {key, seed} = ctx.key
      target = "/v1/runs/#{ctx.run.node_run_id}" <> path

      signed_post(build_conn(), key.key_id, seed, body,
        target: target,
        content_type: "application/json",
        delivery: nil
      )
    end

    test "a signed push and a signed verdict are stored", ctx do
      body = Jason.encode!(push_body("screenshot", [{"one.png", "image/png", @png}]))
      conn = sent(ctx, "/artifacts", body)
      assert signed_answer?(conn)
      assert json_response(conn, 201)["artifact"]["type"] == "screenshot"

      conn = sent(ctx, "/verdict", Jason.encode!(%{"verdict" => "passed"}))
      assert signed_answer?(conn)
      assert json_response(conn, 201)["artifact"]["type"] == "verdict"

      assert [%{artifact: %{type: "screenshot"}}, %{artifact: %{type: "verdict"}}] =
               RunApiStubs.pushed()
    end

    test "a signed push over 64 KiB is read for a gateway's key id", ctx do
      content = String.duplicate("x", 100_000)
      body = Jason.encode!(push_body("walkthrough", [{"a.md", "text/markdown", content}]))
      assert byte_size(body) > RawBody.max_bytes(:unauthenticated)

      conn = sent(ctx, "/artifacts", body)
      assert json_response(conn, 201)["artifact"]["type"] == "walkthrough"
      assert [%{files: [%{content: ^content}]}] = RunApiStubs.pushed()
    end
  end

  describe "a large body without a gateway's key id" do
    test "a Content-Length over 32 MiB is 413 before a byte is read", ctx do
      conn =
        build_conn(:post, "/v1/runs/#{ctx.run.node_run_id}/artifacts", "{}")
        |> put_req_header("content-length", Integer.to_string(RawBody.max_bytes(:run_api) + 1))
        |> RawBody.call([])

      assert conn.halted
      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
      # The body is still unread.
      assert {:ok, "{}", _conn} = Plug.Conn.read_body(conn)
    end

    test "is cut off after 64 KiB, the rest left unread", ctx do
      body = String.duplicate("x", 1_000_000)

      for headers <- [
            [],
            [{"x-qory-access-key-id", "ak_unknown"}],
            [{"x-qory-signature-ed25519", "AAAA"}]
          ] do
        conn =
          Enum.reduce(
            headers,
            build_conn(:post, "/v1/runs/#{ctx.run.node_run_id}/verdict", body),
            fn {name, value}, conn -> put_req_header(conn, name, value) end
          )
          |> RawBody.call([])

        assert conn.halted
        assert json_response(conn, 413) == %{"error" => "payload_too_large"}
        assert {_state, rest, _conn} = Plug.Conn.read_body(conn, length: 2_000_000)
        assert byte_size(rest) > 900_000
        refute conn.assigns[:raw_body]
      end

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/v1/runs/#{ctx.run.node_run_id}/artifacts", body)

      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
      assert RunApiStubs.pushed() == []
    end

    test "a key id that is not of the form of a key id is 413, never looked up", ctx do
      body = String.duplicate("x", 1_000_000)
      nul = "ak_" <> <<0>> <> String.duplicate("a", 15)
      assert byte_size(nul) == 19

      for key_id <- [<<0xFF>>, nul], path <- ["artifacts", "verdict"] do
        conn =
          build_conn(:post, "/v1/runs/#{ctx.run.node_run_id}/#{path}", body)
          |> put_req_header("x-qory-access-key-id", key_id)
          |> RawBody.call([])

        assert conn.halted, inspect({key_id, path})
        assert json_response(conn, 413) == %{"error" => "payload_too_large"}
        assert {_state, rest, _conn} = Plug.Conn.read_body(conn, length: 2_000_000)
        assert byte_size(rest) > 900_000
        refute conn.assigns[:raw_body]
      end
    end
  end

  defmodule StreamStore do
    @moduledoc "The volume store, but `open/1` returns a stream of 64 KiB chunks."
    @behaviour Apiary.Artifacts.Store
    alias Apiary.Artifacts.Store.Volume

    @impl true
    defdelegate stage(source, limit), to: Volume
    @impl true
    defdelegate commit(staged), to: Volume
    @impl true
    defdelegate discard(staged), to: Volume

    @impl true
    def open(key) do
      with {:ok, path} <- Volume.open(key), do: {:ok, File.stream!(path, 65_536)}
    end
  end

  describe "GET work-item stage.criteria_locked" do
    @shape "st_p9w5cvh311"
    @build "st_6ns22c4pav"

    # A process version of the work item's workspace whose stages are `stages`, each
    # `{id, name, output types}`; `criteria_locked/3` reads `stage.criteria_locked` with
    # the run on that version, and the work item in one of its stages, or in none for nil.
    defp process!(ctx, stages) do
      gate = %{"kind" => "person", "approvers" => "members"}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" =>
          for {id, name, types} <- stages do
            %{
              "id" => id,
              "name" => name,
              "inputs" => [],
              "sequence" => [],
              "gate" => gate,
              "outputs" => for(type <- types, do: %{"type" => type, "required" => false})
            }
          end
      }

      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)
      version
    end

    defp criteria_locked(ctx, version, stage_id) do
      placed =
        if stage_id,
          do: [stage_state: :running, stage_round: 1, stage_entry: 0, stage_workflow: ""],
          else: [stage_state: nil, stage_round: nil, stage_entry: nil, stage_workflow: nil]

      on_version!(ctx, version)

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, [stage_id: stage_id] ++ placed)

      json_response(read(ctx, "/work-item"), 200)["stage"]["criteria_locked"]
    end

    test "is true only after the last stage whose outputs list the acceptance criteria", ctx do
      stages = [
        {@explore, "Explore", ["proposal"]},
        {@shape, "Shape", ["acceptance-criteria"]},
        {@build, "Build", ["screenshot"]}
      ]

      version = process!(ctx, stages)
      assert criteria_locked(ctx, version, @explore) == false
      assert criteria_locked(ctx, version, @shape) == false
      assert criteria_locked(ctx, version, @build) == true
    end

    test "follows the run's process version, not the workspace's current one", ctx do
      # The run stays on the version where Shape writes the criteria; the current version
      # moves the writer to Build.
      older =
        process!(ctx, [
          {@explore, "Explore", ["proposal"]},
          {@shape, "Shape", ["acceptance-criteria"]},
          {@build, "Build", ["screenshot"]}
        ])

      current =
        process!(ctx, [
          {@explore, "Explore", ["proposal"]},
          {@shape, "Shape", []},
          {@build, "Build", ["acceptance-criteria"]}
        ])

      assert Apiary.Processes.current(ctx.work_item_workspace).id == current.id
      assert criteria_locked(ctx, older, @build) == true
      assert criteria_locked(ctx, current, @build) == false
    end

    test "in a v2 file, stage.slug and stage.criteria_locked read its processes' stages",
         ctx do
      process!(ctx, [
        {@explore, "Explore", ["proposal"]},
        {@shape, "Shape", ["acceptance-criteria"]},
        {@build, "Build", ["screenshot"]}
      ])

      Apiary.StagesFixtures.fix_process_fixture(ctx.work_item_workspace)

      version = Apiary.Processes.current(ctx.work_item_workspace)
      assert criteria_locked(ctx, version, @build) == true

      body = json_response(read(ctx, "/work-item"), 200)
      assert body["stage"]["slug"] == "build"
    end

    test "is false for a work item in no stage", ctx do
      stages = [{@explore, "Explore", ["acceptance-criteria"]}, {@build, "Build", []}]
      assert criteria_locked(ctx, process!(ctx, stages), nil) == false
    end

    test "follows the outputs, not the stage names", ctx do
      stages = [
        {@explore, "Build", []},
        {@shape, "Draft", ["acceptance-criteria"]},
        {@build, "Explore", []}
      ]

      version = process!(ctx, stages)
      assert criteria_locked(ctx, version, @explore) == false
      assert criteria_locked(ctx, version, @build) == true
    end

    test "is false at every stage when no stage lists the acceptance criteria", ctx do
      stages = [{@explore, "Explore", ["proposal"]}, {@build, "Build", ["screenshot"]}]

      version = process!(ctx, stages)
      assert criteria_locked(ctx, version, @explore) == false
      assert criteria_locked(ctx, version, @build) == false
    end
  end

  describe "GET work-item run.can_return" do
    @plan "st_2qk8vcr5td"
    @verify "st_m1mqbeywdg"

    defp check(name, stage_id, extra \\ %{}),
      do: %{"workflow" => name, "return" => Map.merge(%{"stage" => stage_id}, extra)}

    # The process of the run's workspace: Plan, with no person at its gate, then Verify
    # with the entries `sequence`.
    defp plan_and_verify!(ctx, sequence, extra \\ %{}) do
      stage = %{"inputs" => [], "outputs" => []}

      plan = %{
        "id" => @plan,
        "name" => "Plan",
        "sequence" => [%{"workflow" => "plan-the-build"}],
        "gate" => %{"kind" => "none"}
      }

      verify = %{
        "id" => @verify,
        "name" => "Verify",
        "sequence" => sequence,
        "gate" => %{"kind" => "person", "approvers" => "members"}
      }

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [Map.merge(stage, plan), stage |> Map.merge(verify) |> Map.merge(extra)]
      }

      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.work_item_workspace, document)
      version
    end

    # A work item taken in on that process, in Verify, and its run there.
    defp in_verify!(ctx) do
      work_item = Apiary.StagesFixtures.taken_in_fixture(ctx.scope)
      work_item = ended!(work_item, "passed")
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item
    end

    # The work item's newest run ended with the verdict `verdict`.
    defp ended!(work_item, verdict) do
      Apiary.StagesFixtures.end_run!(work_item, fn run, _registered ->
        {:ok, _version} =
          Apiary.Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => verdict},
            stage_id: run.stage_id
          )
      end)
    end

    # `ctx` with the work item's newest run as the run that `ctx`'s gateway attached.
    defp attached!(ctx, work_item) do
      run = Apiary.StagesFixtures.newest_run(work_item)
      Repo.delete_all(from(r in Run, where: r.dispatch_run_id == ^run.id))

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [dispatch_run_id: run.id]
        )

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [state: :handed_over]
        )

      %{ctx | work_item: work_item, dispatch_run: Repo.get!(DispatchRun, run.id)}
    end

    defp can_return(ctx), do: json_response(read(ctx, "/work-item"), 200)["run"]["can_return"]

    test "is true for a return to an earlier stage, and false once the work item is there",
         ctx do
      plan_and_verify!(ctx, [check("verify-a-ticket", @plan)])
      ctx = attached!(ctx, in_verify!(ctx))
      assert can_return(ctx) == true

      work_item = ended!(ctx.work_item, "changes-requested")
      assert %WorkItem{stage_id: @plan, stage_state: :running} = work_item
      assert can_return(ctx) == false
    end

    test "is true at the limit, where the verdict stops the work item for a person", ctx do
      plan_and_verify!(ctx, [check("verify-a-ticket", @plan, %{"limit" => 1})])
      work_item = ctx |> in_verify!() |> ended!("changes-requested") |> ended!("passed")
      ctx = attached!(ctx, work_item)
      assert can_return(ctx) == true

      assert %WorkItem{stage_id: @verify, stage_state: :escalated} =
               ended!(work_item, "changes-requested")
    end

    test "is false in a loop, at the entry with a return to the loop's stage", ctx do
      body = [%{"workflow" => "implement-changes"}, check("review-changes", @verify)]
      plan_and_verify!(ctx, [%{"loop" => %{"rounds" => 3, "body" => body}}])
      ctx = attached!(ctx, ctx |> in_verify!() |> ended!("changes-requested"))
      assert ctx.dispatch_run.workflow == "review-changes"
      assert can_return(ctx) == false
    end

    test "is true for a return to the run's stage, and false once a newer run has it", ctx do
      plan_and_verify!(ctx, [check("verify-a-ticket", @verify)])
      ctx = attached!(ctx, in_verify!(ctx))
      assert can_return(ctx) == true

      work_item = ended!(ctx.work_item, "changes-requested")
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert Apiary.StagesFixtures.newest_run(work_item).id != ctx.dispatch_run.id
      assert can_return(ctx) == false
    end

    test "is false with no return, on the process version the run started with", ctx do
      without = plan_and_verify!(ctx, [%{"workflow" => "verify-a-ticket"}])
      ctx = attached!(ctx, in_verify!(ctx))
      assert ctx.dispatch_run.process_version_id == without.id
      assert can_return(ctx) == false

      # The workspace's current version has the return, and the run's does not.
      with_return = plan_and_verify!(ctx, [check("verify-a-ticket", @plan)])
      assert can_return(ctx) == false

      on_version!(ctx, with_return)
      assert can_return(ctx) == true
    end

    test "is false for a return to a later stage", ctx do
      version = plan_and_verify!(ctx, [check("verify-a-ticket", @plan)])
      ctx = attached!(ctx, in_verify!(ctx))

      # A save refuses such a process, so the stored document is changed.
      stages = Enum.reverse(version.document["stages"])

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^version.id),
          set: [document: %{version.document | "stages" => stages}]
        )

      assert can_return(ctx) == false
    end

    test "is false while the work item is in another stage than the run's", ctx do
      plan_and_verify!(ctx, [check("verify-a-ticket", @plan)])
      ctx = attached!(ctx, in_verify!(ctx))

      Apiary.StagesFixtures.place_row!(ctx.work_item.id,
        stage_id: @plan,
        stage_workflow: "plan-the-build"
      )

      assert can_return(ctx) == false
    end

    test "follows the session that a run of several sessions is in", ctx do
      sequence = [
        check("verify-a-ticket", @plan),
        %{"workflow" => "capture-demos"},
        check("review-changes", @plan)
      ]

      plan_and_verify!(ctx, sequence, %{"shared_run" => true})
      ctx = attached!(ctx, in_verify!(ctx))

      {:ok, :ok} =
        Repo.transact(fn -> {:ok, Apiary.Stages.claim_sessions!(ctx.dispatch_run, %{})} end)

      assert can_return(ctx) == true

      # The end of a session, not its verdict, starts the next one.
      next = fn session ->
        assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
        before = can_return(ctx)
        ended = %{"session" => session, "state" => "succeeded", "reason" => nil}
        answer = json_response(write(ctx, "/next-session", ended), 200)
        {before, answer["workflow"], can_return(ctx)}
      end

      assert next.(1) == {true, "capture-demos", false}
      assert next.(2) == {false, "review-changes", true}
    end

    test "is false for a run with no stage and for a work item in no stage", ctx do
      plan_and_verify!(ctx, [check("verify-a-ticket", @plan)])
      ctx = attached!(ctx, in_verify!(ctx))
      place = [stage_id: nil, stage_entry: nil]

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id), set: place)

      assert can_return(ctx) == false

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, [stage_state: nil] ++ place)
      assert can_return(ctx) == false
    end
  end

  describe "GET work-item verdict.workflow, verdict.draft_version and verdict.stage" do
    defp verdict_version!(ctx, changes) do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201
      [pushed] = RunApiStubs.pushed()
      Repo.update_all(from(v in Version, where: v.public_id == ^pushed.public_id), set: changes)
      pushed
    end

    defp served_verdict(ctx), do: json_response(read(ctx, "/work-item"), 200)["verdict"]

    test "a version with none of them has none of the members", ctx do
      pushed = verdict_version!(ctx, workflow: nil, draft_version: nil, stage_id: nil)

      assert served_verdict(ctx) == %{
               "verdict" => "passed",
               "points" => nil,
               "version" => %{"id" => pushed.public_id, "number" => 1}
             }
    end

    test "a version with a workflow alone has workflow", ctx do
      verdict_version!(ctx, workflow: "review-changes", draft_version: nil)
      verdict = served_verdict(ctx)
      assert verdict["workflow"] == "review-changes"
      refute Map.has_key?(verdict, "draft_version")
    end

    test "a version with a draft version alone has draft_version", ctx do
      verdict_version!(ctx, workflow: nil, draft_version: "0123abc")
      verdict = served_verdict(ctx)
      assert verdict["draft_version"] == "0123abc"
      refute Map.has_key?(verdict, "workflow")
    end

    test "a version with all has them after version", ctx do
      verdict_version!(ctx, workflow: "review-changes", draft_version: "0123abc")
      conn = read(ctx, "/work-item")
      ordered = Jason.decode!(conn.resp_body, objects: :ordered_objects)

      assert Enum.map(ordered["verdict"].values, &elem(&1, 0)) ==
               ~w(verdict points version workflow draft_version stage)

      assert %{"workflow" => "review-changes", "draft_version" => "0123abc"} =
               json_response(conn, 200)["verdict"]
    end
  end

  describe "GET work-item event notes" do
    alias Apiary.Facts.Fact

    defp event_change_request!(ctx, attrs \\ []) do
      Apiary.DeliveryFixtures.change_request_fixture(
        ctx.work_item,
        [adapter_id: ctx.work_item.adapter_id] ++ attrs
      )
    end

    defp event_fact!(change_request, kind, attrs \\ []) do
      Repo.insert!(
        struct!(
          %Fact{
            organisation_id: change_request.organisation_id,
            workspace_id: change_request.workspace_id,
            adapter_id: change_request.adapter_id,
            change_request_id: change_request.id,
            work_item_id: change_request.work_item_id,
            kind: kind,
            key: "9a8b7c6d5e4f",
            state: :open,
            summary: "The change has conflicts with main.",
            reported_at: ~U[2026-12-01 09:30:00.123456Z]
          },
          attrs
        )
      )
    end

    # The processes `entries` besides the work item's (`Apiary.StagesFixtures.starts_fixture/3`).
    defp starts!(ctx, entries) do
      workspace = Repo.get!(Apiary.Organisations.Workspace, ctx.work_item.workspace_id)
      Apiary.StagesFixtures.starts_fixture(workspace, entries)
    end

    defp event_kinds!(ctx, event_kinds) do
      {1, _rows} =
        Repo.update_all(
          from(n in Apiary.Nodes.Node, where: n.id == ^ctx.work_item.adapter_id),
          set: [event_kinds: event_kinds]
        )
    end

    defp work_item_answer(ctx), do: json_response(read(ctx, "/work-item"), 200)

    test "no change request, or no open record: no event note, and the same answer", ctx do
      assert write(ctx, "/verdict", %{"verdict" => "passed"}).status == 201

      starts!(ctx, [
        %{"id" => "fix-checks", "workflow" => "fix-checks", "when" => %{"event" => "x.y"}}
      ])

      assert work_item_answer(ctx)["notes"] == []

      change_request = event_change_request!(ctx)
      before = read(ctx, "/work-item").resp_body
      assert Jason.decode!(before)["notes"] == []
      event_fact!(change_request, "change.conflicted", state: :cleared)
      assert read(ctx, "/work-item").resp_body == before
    end

    test "each of the three kinds has a note, with id and by null", ctx do
      event_kinds!(ctx, [%{"kind" => "change.checks_failed", "label" => "Checks failed"}])
      change_request = event_change_request!(ctx)

      event_fact!(change_request, "change.conflicted", key: "k1")

      event_fact!(change_request, "change.out_of_date",
        key: "k2",
        summary: "The change is behind main.",
        reported_at: ~U[2026-12-01 09:31:00.000000Z]
      )

      event_fact!(change_request, "change.checks_failed",
        key: "k3",
        summary: "2 checks failed.",
        reported_at: ~U[2026-12-01 09:32:00.000000Z]
      )

      conn = read(ctx, "/work-item")

      assert json_response(conn, 200)["notes"] == [
               %{
                 "id" => nil,
                 "kind" => "event",
                 "stage_id" => nil,
                 "by" => nil,
                 "note" => "The change has conflicts with main.",
                 "at" => "2026-12-01T09:30:00Z",
                 "event" => %{"kind" => "change.conflicted", "key" => "k1", "label" => nil}
               },
               %{
                 "id" => nil,
                 "kind" => "event",
                 "stage_id" => nil,
                 "by" => nil,
                 "note" => "The change is behind main.",
                 "at" => "2026-12-01T09:31:00Z",
                 "event" => %{"kind" => "change.out_of_date", "key" => "k2", "label" => nil}
               },
               %{
                 "id" => nil,
                 "kind" => "event",
                 "stage_id" => nil,
                 "by" => nil,
                 "note" => "2 checks failed.",
                 "at" => "2026-12-01T09:32:00Z",
                 "event" => %{
                   "kind" => "change.checks_failed",
                   "key" => "k3",
                   "label" => "Checks failed"
                 }
               }
             ]

      [note | _] = Jason.decode!(conn.resp_body, objects: :ordered_objects)["notes"]
      assert Enum.map(note.values, &elem(&1, 0)) == ~w(id kind stage_id by note at event)
      assert Enum.map(note["event"].values, &elem(&1, 0)) == ~w(kind key label)
    end

    # The run of `ctx` as the first run of the process of the entry `id`, of the
    # workspace's process file, nil for a run of the taken-in process.
    defp run_of!(ctx, id) do
      workspace = Repo.get!(Apiary.Organisations.Workspace, ctx.work_item.workspace_id)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [
            list_entry_id: id && Apiary.StagesFixtures.start_id(id),
            process_version_id: Apiary.Processes.current(workspace).id
          ]
        )
    end

    test "failed checks are in the note in a run of a process that starts on the event alone",
         ctx do
      entry = fn id, kind ->
        %{"id" => id, "workflow" => id, "when" => %{"event" => kind}}
      end

      starts!(ctx, [
        entry.("fix-checks", "change.checks_failed"),
        entry.("report-checks", "change.checks_failed"),
        entry.("resolve-conflicts", "change.conflicted")
      ])

      checks = [
        %{"name" => "test", "log" => "prices_test: want 1200\n"},
        %{"name" => "links"},
        %{"name" => "lint", "log" => ""}
      ]

      change_request = event_change_request!(ctx)
      event_fact!(change_request, "change.checks_failed", key: "k1", failed_checks: checks)

      event_fact!(change_request, "change.checks_failed",
        key: "k2",
        reported_at: ~U[2026-12-01 09:31:00.000000Z]
      )

      event_fact!(change_request, "change.conflicted",
        key: "k3",
        reported_at: ~U[2026-12-01 09:32:00.000000Z]
      )

      without = for key <- ~w(k1 k2 k3), do: {key, ~w(key kind label)}
      with_checks = List.replace_at(without, 0, {"k1", ~w(failed_checks key kind label)})

      members = fn ->
        for %{"event" => event} <- work_item_answer(ctx)["notes"],
            do: {event["key"], event |> Map.keys() |> Enum.sort()}
      end

      run_of!(ctx, nil)
      assert members.() == without
      run_of!(ctx, "resolve-conflicts")
      assert members.() == without

      for id <- ~w(report-checks fix-checks) do
        run_of!(ctx, id)
        assert members.() == with_checks, id
      end

      [%{"event" => event} | _] = work_item_answer(ctx)["notes"]
      assert event["failed_checks"] == checks
    end

    test "the log of a failed check is in no log line of the answer", ctx do
      starts!(ctx, [
        %{
          "id" => "fix-checks",
          "workflow" => "fix-checks",
          "when" => %{"event" => "change.checks_failed"}
        }
      ])

      event_fact!(event_change_request!(ctx), "change.checks_failed",
        failed_checks: [%{"name" => "test", "log" => "prices_test: want 1200"}]
      )

      run_of!(ctx, "fix-checks")

      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert [%{"event" => %{"failed_checks" => [%{"log" => "prices_test: want 1200"}]}}] =
                   work_item_answer(ctx)["notes"]
        end)

      assert log =~ ~s(FROM "work_item_facts")
      refute log =~ "prices_test"
    end

    test "a member's comment has no note", ctx do
      starts!(ctx, [
        %{
          "id" => "triage-review",
          "workflow" => "triage-review",
          "when" => %{"event" => "change.review_commented"}
        }
      ])

      event_fact!(event_change_request!(ctx), "change.review_commented")
      assert work_item_answer(ctx)["notes"] == []
    end

    test "a comment that a member ran another round on is a comment note, with no event note",
         ctx do
      fact =
        event_fact!(event_change_request!(ctx), "change.review_commented",
          comment_author_name: "Riley Example",
          comment_text: "Round the tax too.",
          comment_url: "https://example.com/pull/7#comment-1"
        )

      :ok =
        Apiary.Facts.Comments.mark(
          fact,
          ctx.scope.user.id,
          ~U[2026-12-01 10:00:00.000000Z],
          ctx.work_item.id
        )

      name = Apiary.Dispatches.Inputs.person_name(ctx.scope.user.id)
      # The time Qory Apiary stored the comment, not the member's act.
      at = fact.inserted_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      assert [
               %{
                 "id" => nil,
                 "kind" => "comment",
                 "stage_id" => nil,
                 "by" => %{"name" => "Riley Example"},
                 "acted_by" => %{"name" => ^name},
                 "note" => "Round the tax too.",
                 "at" => ^at
               } = note
             ] = work_item_answer(ctx)["notes"]

      assert Map.keys(note) |> length() == 8
    end

    test "checks that passed have no note, also where a process starts on the kind", ctx do
      starts!(ctx, [
        %{"id" => "p", "workflow" => "p", "when" => %{"event" => "change.checks_passed"}}
      ])

      event_fact!(event_change_request!(ctx), "change.checks_passed")
      assert work_item_answer(ctx)["notes"] == []
    end

    test "change_requests has each open change request with its checks by name, and no log",
         ctx do
      shop = event_change_request!(ctx, collection: "R_1001", external_ref: "#34")

      docs =
        event_change_request!(ctx,
          collection: "R_1002",
          opened_at: ~U[2026-11-21 09:00:00.000000Z]
        )

      event_change_request!(ctx,
        collection: "R_1003",
        opened_at: ~U[2026-11-22 09:00:00.000000Z]
      )

      passed = [
        %{"name" => "test", "state" => "passed"},
        %{"name" => "deploy", "state" => "no_result"}
      ]

      event_fact!(shop, "change.checks_passed", key: "k1", checks: passed)

      event_fact!(docs, "change.checks_failed",
        key: "k2",
        failed_checks: [%{"name" => "links", "log" => "1 link is broken"}]
      )

      conn = read(ctx, "/work-item")

      assert json_response(conn, 200)["change_requests"] == [
               %{
                 "collection" => "R_1001",
                 "ref" => "#34",
                 "checks" => %{"version" => "k1", "state" => "passed", "items" => passed}
               },
               %{
                 "collection" => "R_1002",
                 "ref" => nil,
                 "checks" => %{
                   "version" => "k2",
                   "state" => "failed",
                   "items" => [%{"name" => "links", "state" => "failed"}]
                 }
               },
               %{
                 "collection" => "R_1003",
                 "ref" => nil,
                 "checks" => %{"version" => nil, "state" => "unknown", "items" => []}
               }
             ]

      refute conn.resp_body =~ "1 link is broken"

      [entry | _] = Jason.decode!(conn.resp_body, objects: :ordered_objects)["change_requests"]
      assert Enum.map(entry.values, &elem(&1, 0)) == ~w(collection ref checks)
      assert Enum.map(entry["checks"].values, &elem(&1, 0)) == ~w(version state items)
    end

    test "another kind has a note only when a process starts on it", ctx do
      change_request = event_change_request!(ctx)
      event_fact!(change_request, "change.labelled", key: "k1")
      event_fact!(change_request, "change.renamed", key: "k2")
      assert work_item_answer(ctx)["notes"] == []

      starts!(ctx, [
        %{
          "id" => "sort-labels",
          "workflow" => "sort-labels",
          "when" => %{"event" => "change.labelled"}
        }
      ])

      assert [%{"kind" => "event", "event" => %{"kind" => "change.labelled", "key" => "k1"}}] =
               work_item_answer(ctx)["notes"]
    end

    test "a change request that the run names has its notes, in that run alone", ctx do
      seen =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.work_item.organisation_id,
          adapter_id: ctx.work_item.adapter_id,
          write_path: "fix-total"
        )

      event_fact!(seen, "change.checks_failed", key: "k1", work_item_id: nil, workspace_id: nil)
      assert work_item_answer(ctx)["notes"] == []

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [named_change_request_id: seen.id]
        )

      assert [%{"kind" => "event", "event" => %{"kind" => "change.checks_failed", "key" => "k1"}}] =
               work_item_answer(ctx)["notes"]
    end

    test "the event notes follow the notes of people", ctx do
      place!(ctx)

      event_fact!(event_change_request!(ctx), "change.conflicted",
        reported_at: ~U[2020-01-01 00:00:00.000000Z]
      )

      decide!(ctx, :request_changes, note: "Add the empty cart.")

      assert [%{"kind" => "request_changes"}, %{"kind" => "event"}] =
               work_item_answer(ctx)["notes"]
    end
  end
end

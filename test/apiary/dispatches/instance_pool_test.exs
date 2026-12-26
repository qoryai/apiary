defmodule Apiary.Dispatches.InstancePoolTest do
  # The claims of the instance's node pool (`Apiary.Dispatches.claim/2`): it takes the
  # oldest waiting run of any workspace with no pool in use, across organisations, writes
  # the dispatch and the registered run in the run's workspace, counts its limit across
  # them, gives the first run of a target with no image the build of that image, in the
  # run's workspace, and leaves the target's other runs waiting until that run made the
  # image. Its release is in the trail of the run's
  # organisation. Then the gateway a claim with no workspace goes through, and the claim's
  # query on 200 workspaces. Not async: the instance has one pool and one gateway in use.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [target_work_item!: 2]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Nodes}
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, RunCredential, RunCredentials}

  @moduletag needs: :factory

  setup do
    gateway = instance_gateway_fixture()
    installed_key_fixture(gateway, allow_secrets: true)
    pool = instance_pool_fixture()
    %{access_key: key} = installed_key_fixture(pool)

    %{scope: a} = sign_up_fixture()
    %{scope: b} = sign_up_fixture()
    %{scope: c} = sign_up_fixture()

    %{pool: pool, key: key, gateway: gateway, a: a, b: b, c: c}
  end

  defp queued!(scope, attrs \\ %{}) do
    work_item = work_item_fixture(scope, attrs)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    run
  end

  defp queued_of(%{id: work_item_id}),
    do: Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item_id)

  defp claim(key), do: Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

  defp place(row), do: {row.organisation_id, row.workspace_id}
  defp place_of(scope), do: {scope.organisation.id, scope.workspace.id}

  describe "claim/2 by the instance's pool" do
    test "takes the oldest waiting run of the workspaces with no pool in use, across organisations",
         ctx do
      # C has a pool that never enrolled: it is in use, and C's runs wait for it.
      _theirs = pool_fixture(ctx.c)
      a1 = queued!(ctx.a)
      c1 = queued!(ctx.c)
      b1 = queued!(ctx.b)
      a2 = queued!(ctx.a)

      taken =
        for _claim <- 1..3 do
          assert {:ok, %{run: run, dispatch: dispatch, registered: %Run{} = registered}} =
                   claim(ctx.key)

          assert place(Repo.get!(Dispatch, dispatch.id)) == place(run)
          assert place(Repo.get!(Run, registered.id)) == place(run)
          assert registered.node_id == ctx.pool.id
          {run.id, place(run)}
        end

      assert taken == [
               {a1.id, place_of(ctx.a)},
               {b1.id, place_of(ctx.b)},
               {a2.id, place_of(ctx.a)}
             ]

      assert claim(ctx.key) == {:ok, :none}
      assert Repo.get!(DispatchRun, c1.id).state == :waiting
    end

    test "takes a workspace's runs once its pool is deleted", ctx do
      theirs = pool_fixture(ctx.c)
      c1 = queued!(ctx.c)
      assert claim(ctx.key) == {:ok, :none}

      {:ok, _deleted} = Nodes.delete_node(ctx.c, theirs)
      assert {:ok, %{run: %{id: id}}} = claim(ctx.key)
      assert id == c1.id
    end

    test "a workspace's pool still takes only its workspace's runs", ctx do
      theirs = pool_fixture(ctx.c)
      %{access_key: their_key} = enrolled_key_fixture(ctx.c, theirs)
      Apiary.DispatchedRunsFixtures.gateway_for!(ctx.c, theirs)
      _a1 = queued!(ctx.a)
      c1 = queued!(ctx.c)

      assert {:ok, %{run: %{id: id}}} = claim(their_key)
      assert id == c1.id
      assert claim(their_key) == {:ok, :none}
    end

    test "takes no run of a workspace or an organisation marked for deletion", ctx do
      a1 = queued!(ctx.a)
      b1 = queued!(ctx.b)
      c1 = queued!(ctx.c)
      now = DateTime.utc_now(:second)

      Repo.update_all(
        from(o in Apiary.Organisations.Organisation, where: o.id == ^ctx.a.organisation.id),
        set: [deletion_marked_at: now, purge_after: now, purge_trigger: "grace_period"]
      )

      Repo.update_all(
        from(w in Apiary.Organisations.Workspace, where: w.id == ^ctx.b.workspace.id),
        set: [deletion_marked_at: now, purge_after: now, purge_trigger: "grace_period"]
      )

      assert {:ok, %{run: %{id: id}}} = claim(ctx.key)
      assert id == c1.id
      assert claim(ctx.key) == {:ok, :none}
      assert Repo.get!(DispatchRun, a1.id).state == :waiting
      assert Repo.get!(DispatchRun, b1.id).state == :waiting
    end

    test "counts its limit across workspaces", ctx do
      Repo.update_all(from(n in Node, where: n.id == ^ctx.pool.id), set: [instance_limit: 1])
      _a1 = queued!(ctx.a)
      b1 = queued!(ctx.b)

      assert {:ok, %{run: %{}}} = claim(ctx.key)
      assert claim(ctx.key) == {:ok, :none}
      assert Nodes.instances_in_use(Repo.reload!(ctx.pool), Dispatches.now()) == 1
      assert Repo.get!(DispatchRun, b1.id).state == :waiting
    end

    @tag needs: [:factory, :registry]
    test "gives the first run of a target the build, leaves the next run of the target held on it, and takes the next",
         ctx do
      work_item = work_item_fixture(ctx.a)

      collection =
        collection_fixture(ctx.a,
          target_system: work_item.target_system,
          target_path: work_item.target_path
        )

      {:ok, first} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      held = queued_of(target_work_item!(ctx.a, collection))
      b1 = queued!(ctx.b)

      assert {:ok, %{run: %{id: id}}} = claim(ctx.key)
      assert id == first.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, first.id))

      assert {:ok, %{run: %{id: id}}} = claim(ctx.key)
      assert id == b1.id
      assert Repo.get!(DispatchRun, held.id).state == :waiting

      # In a workspace whose domain has no prebuilt images, the same run is taken, with
      # no build.
      with_domain(ctx.a, "example")
      assert {:ok, %{run: %{id: id}}} = claim(ctx.key)
      assert id == held.id
      refute DispatchRun.builds?(Repo.get!(DispatchRun, held.id))
    end

    test "claims nothing while the instance's gateway has no active key", ctx do
      Repo.delete_all(from k in Apiary.AccessKeys.AccessKey, where: k.node_id == ^ctx.gateway.id)
      queued!(ctx.a)
      assert claim(ctx.key) == {:error, :no_gateway}
    end
  end

  describe "a release by the instance's pool" do
    test "is in the trail of the dispatch's organisation, about the pool", ctx do
      instance = instance_scope()
      queued!(ctx.a)
      {:ok, %{dispatch: dispatch}} = claim(ctx.key)

      assert Dispatches.release(ctx.key, dispatch.public_id, %{reason: "No machine started."}) ==
               :ok

      assert [entry] =
               Repo.all(from e in Entry, where: e.action == "dispatch.release")

      assert entry.organisation_id == ctx.a.organisation.id
      assert entry.organisation_id != instance.organisation.id
      assert {entry.actor_kind, entry.actor_id} == {:access_key, ctx.key.id}
      assert {entry.subject_kind, entry.subject_id} == {"node", ctx.pool.id}
      assert entry.details["dispatch_id"] == dispatch.public_id
    end
  end

  describe "a build for the instance's pool" do
    # An image under the registry's place of the organisation of `scope`, the only place a
    # claim gives an image from.
    defp image(scope),
      do:
        Apiary.DispatchedRunsFixtures.registry_image(
          scope.organisation.id,
          String.duplicate("4c", 32)
        )

    # A waiting run of a work item of `scope` with a target, and a collection of that
    # target with an `environment_ref`: the pool has no image of the target.
    defp target_run!(scope) do
      work_item = work_item_fixture(scope)

      collection =
        collection_fixture(scope,
          target_system: work_item.target_system,
          target_path: work_item.target_path
        )

      {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      {run, collection, %{system: work_item.target_system, path: work_item.target_path}}
    end

    @tag needs: [:factory, :registry]
    test "is given to a run of a served workspace, and its image is the next run's", ctx do
      {first, collection, target} = target_run!(ctx.a)
      held = queued_of(target_work_item!(ctx.a, collection))

      assert {:ok, %{run: %DispatchRun{step: "workflow", id: id} = builder}} = claim(ctx.key)
      assert id == first.id
      assert DispatchRun.builds?(builder)
      assert builder.source_collection_id == collection.id
      assert builder.pool_id == ctx.pool.id
      assert place(builder) == place_of(ctx.a)
      assert Repo.get!(DispatchRun, held.id).state == :waiting
      assert claim(ctx.key) == {:ok, :none}

      assert [%Apiary.Environments.Record{} = record] =
               Repo.all(
                 from r in Apiary.Environments.Record,
                   where: r.source_collection_id == ^collection.id
               )

      assert place(record) == place_of(ctx.a)

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok,
           Apiary.Environments.record_build(
             Repo.get!(DispatchRun, builder.id),
             %{
               image: image(ctx.a),
               size: 1_048_576,
               commit: "4b7d0a3f",
               environment_ref: "env-1"
             },
             target,
             DateTime.utc_now()
           )}
        end)

      image = image(ctx.a)

      assert Apiary.Environments.image_for(builder.environment_arch, ctx.a.workspace.id, target) ==
               image

      assert {:ok, %{run: %{id: id}, registered: %Run{configured_image: ^image}}} =
               claim(ctx.key)

      assert id == held.id
    end

    test "is given to no run of a workspace with a pool in use", ctx do
      _theirs = pool_fixture(ctx.c)
      {held, collection, _target} = target_run!(ctx.c)

      assert claim(ctx.key) == {:ok, :none}
      assert Repo.get!(DispatchRun, held.id).state == :waiting

      refute Repo.exists?(
               from r in DispatchRun,
                 where: r.source_collection_id == ^collection.id and r.pool_id == ^ctx.pool.id
             )
    end
  end

  describe "a request of the instance's pool" do
    test "records its instance with no organisation, and tells the instance's topic", ctx do
      :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, Nodes.topic("instance"))
      instance_id = unique_instance_id()
      assert Nodes.seen(ctx.pool, %{instance_id: instance_id}) == :ok

      assert %Apiary.Nodes.Instance{organisation_id: nil, workspace_id: nil} =
               Repo.get_by!(Apiary.Nodes.Instance,
                 node_id: ctx.pool.id,
                 node_instance_id: instance_id
               )

      assert_received {:nodes_touched, "instance"}
    end
  end

  describe "the gateway of a claim with no workspace (`Apiary.Dispatches.Handover.serves?/2`)" do
    alias Apiary.Dispatches.Handover

    test "is the instance's gateway in use, and no other", ctx do
      assert Handover.serves?(ctx.gateway, nil)
      refute Handover.serves?(%{ctx.gateway | deleted_at: DateTime.utc_now()}, nil)

      theirs = gateway_fixture(ctx.a)
      refute Handover.serves?(theirs, nil)
      refute Handover.serves?(organisation_gateway_fixture(ctx.b), nil)
      assert Handover.serves?(theirs, ctx.a.workspace)
    end
  end

  describe "the claim's query" do
    # Postgres plans the waiting query from its statistics. Without them, as on tables
    # filled inside a test's transaction, it may read an organisation's workspaces once
    # for each waiting run. With them, as autovacuum keeps them in production, it reads
    # each table once, or probes `dispatch_runs_waiting_index` once per workspace; both
    # are plans it may choose, and each reads every run of the queue at most once. The
    # test gives Postgres the statistics, then holds what the claim costs: each run of the
    # queue read at most once, at most 5 rows read over the whole plan for each run, each
    # run's harness walk and each workspace, and one query for the queue, whatever the
    # number of workspaces. The walks count because the query skips a run whose walk has
    # not resolved, which reads each walk once.
    #
    # Postgres plans the subquery of a run held for its build (`Apiary.Environments.held/2`)
    # for one call, and runs it once for each waiting run. With 203 workspaces in 5 pages,
    # a sequential scan of `workspaces` costs 8.3, as much as a probe of `workspaces_pkey`,
    # and the plan with the scan reads 20,300 rows over 100 runs. The table's pages
    # include the dead rows of earlier tests, so the plan differed from one CI run to the
    # next, and the test failed in some. The 400 workspaces with no run make the table 14
    # pages, where the scan costs about 3 times the probe. The subquery also joins
    # `targets` and `source_collections` for each run, so each workspace with no run also
    # has a work item, with its collection, and a target, for the same reason.
    #
    # A Materialize or Memoize node returns the rows of the node under it again from
    # memory, once for each run, and the count leaves those rows out (`rows_read/1`).
    # Where dead rows have left the indexes of `run_harnesses` large, Postgres may check
    # for an unresolved walk with one scan of the table under a Materialize node, which
    # returns about 100 rows again for each of 100 runs. No setting gives that plan in
    # every database, so "counts the CI run's Materialize plan under the bound" counts it
    # from a map. "fails the bound on a plan that scans tables once for each run" forces
    # its plan with SET LOCAL.
    #
    # A plan may read `dispatch_runs` more than once: as the queue, and for a check of each
    # run, as the query did for another run of each run's work item. Each reading, the
    # nodes of one alias, reads each run at most once, and the test holds each to the
    # number of runs. Summed, such a plan reads more: one CI run read 199 runs of the queue
    # in one scan of `dispatch_runs_waiting_index`, the check read more, and the test
    # failed. "holds each
    # reading of dispatch_runs to one read of each run" checks the plan Postgres picks
    # with "enable_nestloop" and "enable_hashjoin" off, which reads the table once for
    # each reading, and plans that read the queue once for each workspace or the table
    # once for each run.
    test "reads each run of the queue of 200 workspaces at most once, in one query", ctx do
      queued!(ctx.b)
      few = claim_queries(ctx.key)
      counts = queue_of_200!(ctx)
      plan = plan!(ctx.key)

      scans = scans(plan, "dispatch_runs")
      assert scans != []
      assert most_read(scans) <= counts.runs, inspect(Enum.map(scans, &Map.delete(&1, "Plans")))

      assert rows_read(nodes(plan)) <= bound(counts),
             Enum.join(
               ["The plan of the claim's query read these rows:" | plan_lines(plan)],
               "\n"
             )

      many = claim_queries(ctx.key)
      queue = Enum.filter(many, &(&1 =~ "SKIP LOCKED" and &1 =~ ~s|FROM "dispatch_runs"|))
      assert length(queue) == 1
      assert length(many) == length(few)
    end

    test "fails the bound on a plan that scans tables once for each run", ctx do
      queued!(ctx.b)
      counts = queue_of_200!(ctx)

      scans = ~w(enable_indexscan enable_indexonlyscan enable_bitmapscan)
      joins = ~w(enable_hashjoin enable_mergejoin enable_material enable_memoize)
      plan = plan!(ctx.key, scans ++ joins)

      assert rows_read(nodes(plan)) > bound(counts), Enum.join(plan_lines(plan), "\n")
    end

    test "counts the CI run's Materialize plan under the bound" do
      # The nodes that read rows in the plan of the CI run, as reproduced, and the nodes
      # above them; the rows are those each node returned in one loop.
      plan =
        plan_node("Limit", 0, 1, [
          plan_node("LockRows", 0, 1, [
            plan_node("Sort", 0, 1, [
              plan_node("Nested Loop", 0, 1, [
                plan_node("Nested Loop", 0, 1, [
                  scan_node("Seq Scan", "dispatch_runs", 200, 1, [
                    scan_node("Seq Scan", "nodes", 301, 1),
                    plan_node("Aggregate", 0, 100, [
                      scan_node("Index Scan", "work_items", 1, 100),
                      scan_node("Index Scan", "source_collections", 1, 100)
                    ])
                  ]),
                  plan_node("Materialize", 100, 100, [
                    scan_node("Seq Scan", "run_harnesses", 200, 1)
                  ])
                ])
              ])
            ])
          ])
        ])

      ci_bound = bound(%{runs: 200, walks: 200, workspaces: 603})
      assert ci_bound == 5_015

      # The count with the rows of the Materialize node, as the CI run counted them.
      with_replays = plan |> nodes() |> Enum.map(&rows/1) |> Enum.sum()
      assert with_replays == 10_901 and with_replays > ci_bound

      assert rows_read(nodes(plan)) == 901
      assert rows_read(nodes(plan)) <= ci_bound
    end

    test "holds each reading of dispatch_runs to one read of each run" do
      # The plan Postgres picks with "enable_nestloop" and "enable_hashjoin" off: the
      # queue's 199 runs read in one scan of `dispatch_runs_waiting_index`, the node the
      # log of the failed CI run shows, and the check of each run's work item in one scan
      # of the table's 200 runs, which returns the claimed one.
      once_each = [
        "Index Scan" |> scan_node("dispatch_runs", 199, 1) |> Map.put("Alias", "d0"),
        "Seq Scan"
        |> scan_node("dispatch_runs", 1, 1)
        |> Map.merge(%{"Alias" => "sd0", "Rows Removed by Filter" => 199})
      ]

      assert rows_read(once_each) == 399
      assert most_read(once_each) <= 200

      # The queue's 199 runs read in 607 probes, one for each workspace. EXPLAIN gives
      # 0.33 rows for each, which times 607 is 200.31.
      probed = [
        "Index Scan" |> scan_node("dispatch_runs", 0.33, 607) |> Map.put("Alias", "d0")
      ]

      assert rows_read(probed) > 200
      assert most_read(probed) <= 200

      # The queue read again for each of 603 workspaces, and the table read again for
      # each of 200 runs.
      each_workspace = [
        "Seq Scan" |> scan_node("dispatch_runs", 200, 603) |> Map.put("Alias", "d0")
      ]

      each_run = [
        "Seq Scan"
        |> scan_node("dispatch_runs", 0, 200)
        |> Map.merge(%{"Alias" => "sd0", "Rows Removed by Filter" => 200})
      ]

      assert_in_delta most_read(each_workspace), 120_597, 1
      assert_in_delta most_read(each_run), 39_900, 1
    end
  end

  describe "a harness source assigned from the instance's organisation" do
    # The run's machine reaches the gateway's stack proxy with the run key, so the read
    # token of a source of another organisation's grant goes only to a run on a machine
    # that Qory Apiary provides: the instance's gateway and the instance's pool.
    @harness_source %{"git" => "https://git.example.com/acme/harness", "ref" => "v1"}
    @harness_apply [
      %{
        "hosts" => ["git.example.com"],
        "scheme" => "basic",
        "username" => "x-access",
        "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
      }
    ]

    # A run of the scope's queue whose walk resolved with one link through an assignment,
    # under a live grant of the instance's organisation to the work item's adapter.
    defp assigned!(scope) do
      work_item = work_item_fixture(scope)
      adapter = Repo.get!(Node, work_item.adapter_id)

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^adapter.id),
          set: [source_apply: @harness_apply, credential_scope: :resource]
        )

      instance_scope = instance_admin_scope()
      now = DateTime.utc_now()

      connection =
        Repo.insert!(%Apiary.Adapters.Connection{
          public_id: Apiary.PublicId.generate(Apiary.Adapters.Connection.prefix()),
          organisation_id: instance_scope.organisation.id,
          adapter_id: adapter.id,
          created_by_id: instance_scope.user.id,
          state: :connected,
          pass_nonce: :crypto.strong_rand_bytes(16),
          pass_nonce_used_at: now,
          connected_at: now
        })

      grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          instance_scope.organisation.id,
          adapter,
          connection,
          "G_instance"
        )

      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [
            state: :resolved,
            origin: :none,
            pins: [Map.put(@harness_source, "at", "c1")],
            harness_links: [
              %{
                "grant_id" => grant.id,
                "adapter_id" => adapter.id,
                "grant_ref" => grant.grant_ref,
                "assigned" => true,
                "resources" => ["R_h"],
                "paths" => %{"R_h" => "acme/harness"},
                "sources" => %{"R_h" => [@harness_source]}
              }
            ]
          ]
        )

      {queued, grant}
    end

    test "the instance's pool, through the instance's gateway, gets the link's entry", ctx do
      {queued, grant} = assigned!(ctx.a)

      assert {:ok, %{run: %{id: id}, registered: %Run{} = run}} = claim(ctx.key)
      assert id == queued.id

      assert [%{name: "harness-1", row: row}] = RunCredentials.harness(run)
      assert row.grant_id == grant.id
      assert [%{"paths" => ["/acme/harness.git/*", "/acme/harness/*"]}] = row.apply
    end

    test "a workspace's pool that names the instance's gateway ends the run assigned_gateway, with no entry",
         ctx do
      theirs = pool_fixture(ctx.c)
      %{access_key: their_key} = enrolled_key_fixture(ctx.c, theirs)

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^theirs.id),
          set: [gateway_choice: :named, gateway_id: ctx.gateway.id]
        )

      {queued, _grant} = assigned!(ctx.c)

      assert {:ok, _claimed} = claim(their_key)
      assert %DispatchRun{end_cause: :harness_unresolved} = Repo.get!(DispatchRun, queued.id)

      assert %RunHarness{
               state: :failed,
               failure: "assigned_gateway",
               failed_source: "https://git.example.com/acme/harness"
             } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

      assert Repo.all(from c in RunCredential, where: c.purpose == :harness) == []
    end
  end

  # The queue of 200 workspaces of the claim's query: a run in each of 199 more
  # workspaces of the organisation of `ctx.a`, with a node pool in every second one, and
  # 400 workspaces with no run, each with a work item, with its collection, and a target,
  # then the tables analyzed. The counts of runs, workspaces and harness walks.
  # Each work item has a title no other has. They are all number 1 of their workspace, in
  # one organisation, so with one title `Apiary.WorkItems.PlaceName.next/3` would try the
  # name of each earlier work item for each new one: 179,700 taken names for the 599.
  defp queue_of_200!(ctx) do
    organisation = ctx.a.organisation

    for n <- 1..199 do
      workspace = workspace_fixture(organisation)
      scope = %{ctx.a | workspace: workspace}
      if rem(n, 2) == 0, do: pool_fixture(scope)
      queued!(scope, title: "The checkout keeps the old price #{n}")
    end

    # Workspaces with no run, each with a work item, with its collection, and a target,
    # so a scan of `workspaces`, `source_collections` or `targets` costs more than a
    # probe. The targets borrow the adapter of a target of the queued runs.
    adapter_id = Repo.one!(from t in Apiary.Runs.Target, limit: 1, select: t.adapter_id)

    for n <- 1..400 do
      workspace = workspace_fixture(organisation)
      scope = %{ctx.a | workspace: workspace}
      work_item_fixture(scope, title: "The basket keeps the old price #{n}")

      target_fixture(%{
        organisation_id: organisation.id,
        workspace_id: workspace.id,
        adapter_id: adapter_id,
        system: "forge.example.com",
        path: "acme/shop-#{n}"
      })
    end

    counts = %{
      runs: Repo.aggregate(DispatchRun, :count),
      workspaces: Repo.aggregate(Apiary.Organisations.Workspace, :count),
      walks: Repo.aggregate(Apiary.Harnesses.RunHarness, :count)
    }

    Repo.query!(
      "ANALYZE dispatch_runs, workspaces, organisations, nodes, source_collections, " <>
        "work_items, environments, run_harnesses, targets"
    )

    counts
  end

  # The plan of the claim's query by `key`, as run, with the planner settings `off` turned
  # off until the test's transaction ends.
  defp plan!(key, off \\ []) do
    for setting <- off, do: Repo.query!("SET LOCAL #{setting} = off")

    [%{"Plan" => plan}] =
      Repo.explain(:all, Dispatches.waiting_query(key), analyze: true, format: :map)

    plan
  end

  # A node of a plan as EXPLAIN gives it: its type, the rows it returned in one loop, its
  # loops and the nodes under it.
  defp plan_node(type, rows, loops, plans) do
    %{
      "Node Type" => type,
      "Actual Rows" => rows,
      "Actual Loops" => loops,
      "Plans" => plans
    }
  end

  # A node of a plan that reads `table`.
  defp scan_node(type, table, rows, loops, plans \\ []),
    do: type |> plan_node(rows, loops, plans) |> Map.put("Relation Name", table)

  # The rows the claim's query may read: 5 for each run, harness walk and workspace.
  defp bound(%{runs: runs, walks: walks, workspaces: workspaces}),
    do: 5 * (runs + walks + workspaces)

  # The statements a claim by `key` runs, which claims a run.
  defp claim_queries(key) do
    handler = "claim-queries-#{System.unique_integer([:positive])}"
    parent = self()

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, meta, _config ->
        if self() == parent, do: send(parent, {:claim_query, meta.query})
      end,
      nil
    )

    try do
      assert {:ok, %{run: %{}}} = claim(key)
    after
      :telemetry.detach(handler)
    end

    collect_queries([])
  end

  defp collect_queries(acc) do
    receive do
      {:claim_query, query} -> collect_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The rows the plan's nodes read, over every loop: those returned and those a filter
  # removed. EXPLAIN gives both per loop; a node never run has 0 loops. A Materialize or
  # Memoize node returns the rows of the node under it again from memory, and is left
  # out; the node under it counts with its loops.
  defp rows_read(nodes) do
    nodes
    |> Enum.reject(&from_memory?/1)
    |> Enum.map(&rows/1)
    |> Enum.sum()
  end

  # The rows a node read over every loop. EXPLAIN rounds per loop: the rows returned to 2
  # decimals, the rows a filter removed to a whole number. The product with the loops is
  # off by up to 0.505 rows for each loop.
  defp rows(node) do
    removed = Map.get(node, "Rows Removed by Filter", 0)
    (node["Actual Rows"] + removed) * node["Actual Loops"]
  end

  # The fewest rows a node can have read over every loop, given that EXPLAIN rounds per
  # loop (`rows/1`).
  defp fewest_rows(node) do
    removed = Map.get(node, "Rows Removed by Filter", 0)
    (max(node["Actual Rows"] - 0.005, 0) + max(removed - 0.5, 0)) * node["Actual Loops"]
  end

  defp from_memory?(node), do: node["Node Type"] in ["Materialize", "Memoize"]

  # The most rows that one reading of a table surely read over every loop, of `scans`,
  # the plan's nodes that read the table (`fewest_rows/1`). The nodes of one alias are
  # one reading.
  defp most_read(scans) do
    scans
    |> Enum.group_by(& &1["Alias"])
    |> Enum.map(fn {_alias, nodes} -> nodes |> Enum.map(&fewest_rows/1) |> Enum.sum() end)
    |> Enum.max()
  end

  # The plan as lines, one for each node, indented under its parent: the node's type, its
  # table and index, its loops and the rows it read over every loop, or for a Materialize
  # or Memoize node the rows it returned from memory.
  defp plan_lines(node, depth \\ 0) do
    read = if from_memory?(node), do: "from memory", else: "read"

    line =
      "#{String.duplicate("  ", depth)}#{label(node)}: " <>
        "#{round(rows(node))} rows #{read} in #{node["Actual Loops"]} loops"

    [line | Enum.flat_map(Map.get(node, "Plans", []), &plan_lines(&1, depth + 1))]
  end

  # The node's subplan, join type, node type, table and index, those it has.
  defp label(node) do
    [
      node["Subplan Name"],
      node["Join Type"] && "#{node["Join Type"]} #{node["Node Type"]}",
      is_nil(node["Join Type"]) && node["Node Type"],
      node["Relation Name"] && "on #{node["Relation Name"]}",
      node["Index Name"] && "using #{node["Index Name"]}"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  # The plan's nodes that read `table`.
  defp scans(node, table), do: Enum.filter(nodes(node), &(&1["Relation Name"] == table))

  # The plan's nodes, `node` and every node under it.
  defp nodes(%{} = node), do: [node | Enum.flat_map(Map.get(node, "Plans", []), &nodes/1)]
end

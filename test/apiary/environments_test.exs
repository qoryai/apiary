defmodule Apiary.EnvironmentsTest do
  # The environment records (`Apiary.Environments.Record`): the reads, the table's rules
  # (one record per collection and CPU architecture, nil one value, the last good build
  # set together, the image pinned by its digest, the bounds of the refs, a failure's
  # cause and reason), the composite keys that hold a record to its workspace's and its
  # collection's organisation, the purges of a workspace and of an organisation, the run
  # a claim gives the build of its target's `environment_ref` for its architecture and the
  # runs held on it, a build recorded with the target it was built for, the ref its run
  # was given and the environment image it reported, an environment image forgotten,
  # whether a run that builds took its ref before the recorded build took its, and a run's
  # image: which record gives it.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [registry_image: 2, workspace_gateway!: 1]
  import Apiary.MemberRunsFixtures, only: [with_member!: 2]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{AccessKeys, Deletion, Dispatches, Environments, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Policy.{Render, RunConfiguration}

  # A build pushes to the registry, and a run is given only an image there.
  @moduletag needs: [:factory, :registry]

  @image "registry.example.com:5000/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16)

  # The prebuild image of a pool's machines, which a claim sends, and a later one.
  @prebuild "registry.example.com/prebuild/base@sha256:" <> String.duplicate("1", 64)
  @next_prebuild "registry.example.com/prebuild/base@sha256:" <> String.duplicate("2", 64)

  # Two collections without an `environment_ref`, so that no run made here waits for a
  # build of them, and a connection whose listings the hold's tests post.
  setup do
    %{scope: scope} = sign_up_fixture()
    _gateway = workspace_gateway!(scope)
    pool = pool_fixture(scope)
    connectable = connectable_adapter_fixture()
    {connection, _nonce} = connection_fixture(scope, connectable.adapter, :connected)
    {:ok, verified} = AccessKeys.fetch_for_verification(connectable.access_key.key_id)

    %{
      scope: scope,
      pool: pool,
      connection: connection,
      key_scope: Scope.for_access_key(verified),
      app: collection_fixture(scope, external_ref: "APP", environment_ref: nil),
      docs: collection_fixture(scope, external_ref: "DOCS", environment_ref: nil)
    }
  end

  # Posts a part of a listing, started at `minute`, naming SHOP with `item`'s fields.
  defp list(ctx, minute, item) do
    collection =
      Map.merge(
        %{
          ref: "SHOP",
          url: "https://code.example.com/acme/shop",
          title: "shop",
          grant_ref: listing_grant(ctx.connection),
          target: %{collection: "SHOP", system: "code.example.com", path: "acme/shop"}
        },
        item
      )

    {:ok, :accepted} =
      Collections.post_listing(ctx.key_scope, %{
        time: DateTime.utc_now(:second),
        connection_id: ctx.connection.public_id,
        collections: [collection],
        listing: %{
          id: "l-#{minute}",
          part: 1,
          started_at: DateTime.add(~U[2026-10-15 11:00:00Z], minute, :minute),
          complete: false
        }
      })

    Repo.get_by!(Collection, external_ref: "SHOP")
  end

  # The runs a claim gave the build of `collection`, `{pool_id, environment_ref}` in the
  # order they took their ref.
  defp builds(collection) do
    Repo.all(
      from r in DispatchRun,
        where: r.source_collection_id == ^collection.id,
        order_by: [asc: r.environment_ref_at, asc: r.pool_id],
        select: {r.pool_id, r.environment_ref}
    )
  end

  defp record(ctx, attrs \\ %{}) do
    struct(
      Record,
      Map.merge(
        %{
          organisation_id: ctx.scope.organisation.id,
          workspace_id: ctx.scope.workspace.id,
          arch: "amd64",
          source_collection_id: ctx.app.id
        },
        attrs
      )
    )
  end

  defp built(at \\ DateTime.utc_now()),
    do: %{
      image: @image,
      size: 734_003_200,
      commit: "9c1e4a7b",
      built_at: at,
      reported_ref: "env-1",
      built_ref: "env-1"
    }

  # `Apiary.Environments.claim_image/4` inside a transaction, as a claim calls it.
  defp claim_image(arch, work_item) do
    {:ok, answer} = Repo.transact(fn -> {:ok, Environments.claim_image(arch, work_item)} end)
    answer
  end

  # The image of the scope's workspace for `target` on the CPU architecture `arch`.
  defp image_for(ctx, target, arch \\ "amd64"),
    do: Environments.image_for(arch, ctx.scope.workspace.id, target)

  describe "the reads" do
    test "fetch/2 by collection and architecture, for_collection/1 the oldest first", ctx do
      first = Repo.insert!(record(ctx, built()))
      second = Repo.insert!(record(ctx, %{arch: "arm64"}))
      Repo.insert!(record(ctx, %{source_collection_id: ctx.docs.id}))

      assert %Record{id: id, image: @image} = Environments.fetch(ctx.app.id, "amd64")
      assert id == first.id
      assert Environments.fetch(ctx.app.id, "arm64").id == second.id
      assert Environments.fetch(ctx.docs.id, "arm64") == nil
      assert Environments.fetch(ctx.app.id, nil) == nil
      assert Enum.map(Environments.for_collection(ctx.app.id), & &1.id) == [first.id, second.id]
      assert Environments.for_collection(Ecto.UUID.generate()) == []
    end
  end

  describe "the table's rules" do
    test "one record per workspace, collection and architecture, nil one value, and only a known architecture",
         ctx do
      Repo.insert!(record(ctx))
      Repo.insert!(record(ctx, %{arch: "arm64"}))
      Repo.insert!(record(ctx, %{arch: nil}))

      # Another workspace has a record of the collection and architecture apart.
      workspace = workspace_fixture(ctx.scope.organisation)
      Repo.insert!(record(ctx, %{workspace_id: workspace.id}))
      Repo.insert!(record(ctx, %{workspace_id: workspace.id, arch: nil}))

      for arch <- ["amd64", nil] do
        assert_raise Ecto.ConstraintError,
                     ~r/environments_source_collection_id_arch_workspace_id_index/,
                     fn ->
                       Repo.insert!(record(ctx, %{arch: arch}))
                     end
      end

      assert_raise Ecto.ConstraintError, ~r/environments_arch_check/, fn ->
        Repo.insert!(record(ctx, %{arch: "x86_64"}))
      end
    end

    test "a build set together, its image pinned by its digest, the bounds", ctx do
      assert {:ok, _} = Repo.insert(record(ctx, built()))

      fresh = fn attrs ->
        collection = collection_fixture(ctx.scope, environment_ref: nil)
        Repo.insert(record(ctx, Map.put(attrs, :source_collection_id, collection.id)))
      end

      # The contract's refused images, each a reference that could move or is not one.
      for image <- [
            "registry.example.com/acme/shop-env:latest",
            "Registry.example.com/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16),
            "@sha256:" <> String.duplicate("3b9d", 16),
            "acme/shop-env@sha256:" <> String.duplicate("a", 63),
            "acme/shop-env@sha256:" <> String.duplicate("A", 64),
            String.duplicate("a", 256) <> "@sha256:" <> String.duplicate("a", 64)
          ] do
        assert_raise Ecto.ConstraintError, ~r/environments_image_check/, fn ->
          fresh.(Map.put(built(), :image, image))
        end
      end

      # A name of 255 characters, at the bound.
      assert {:ok, _} =
               fresh.(
                 Map.put(
                   built(),
                   :image,
                   String.duplicate("a", 255) <> "@sha256:" <> String.duplicate("0", 64)
                 )
               )

      for {attrs, constraint} <- [
            {Map.delete(built(), :commit), "built"},
            {%{image: @image}, "built"},
            {Map.put(built(), :size, 0), "size"},
            {Map.put(built(), :size, 9_007_199_254_740_992), "size"},
            {Map.put(built(), :commit, String.duplicate("c", 201)), "commit"},
            {Map.put(built(), :reported_ref, ""), "reported_ref"},
            {Map.put(built(), :built_ref, ""), "built_ref"},
            {Map.put(built(), :built_ref, String.duplicate("e", 201)), "built_ref"},
            {Map.delete(built(), :built_ref), "built_ref"},
            {%{built_ref: "env-1"}, "built_ref"},
            {%{lost_ref: ""}, "lost_ref"},
            {%{lost_ref: String.duplicate("e", 201)}, "lost_ref"},
            {%{failure_cause: :released, failed_at: DateTime.utc_now()}, "failure"},
            {%{failure_cause: :lost, failure_reason: "x", failed_at: DateTime.utc_now()},
             "failure"},
            {%{failure_cause: :lost}, "failure"},
            {%{failure_reason: "x", failed_at: DateTime.utc_now()}, "failure"},
            {Map.put(built(), :built_target_system, "code.example.com"), "built_target"},
            {Map.put(built(), :built_target_path, "acme/shop"), "built_target"},
            {%{built_queued_at: DateTime.utc_now()}, "built_queued_at"},
            {%{environment_image: "registry.example.com/acme/shop-env:latest"},
             "environment_image"}
          ] do
        assert_raise Ecto.ConstraintError, ~r/environments_#{constraint}_check/, fn ->
          fresh.(attrs)
        end
      end

      for attrs <- [
            %{
              failure_cause: :released,
              failure_reason: "no space",
              failed_at: DateTime.utc_now()
            },
            %{failure_cause: :timed_out, failed_at: DateTime.utc_now()},
            Map.merge(built(), %{
              size: 9_007_199_254_740_991,
              built_ref: String.duplicate("e", 200)
            }),
            %{lost_ref: "env-1"},
            Map.merge(built(), %{
              built_target_system: "code.example.com",
              built_target_path: "acme/shop"
            }),
            Map.put(built(), :built_queued_at, DateTime.utc_now()),
            Map.put(built(), :environment_image, @image)
          ] do
        assert {:ok, _} = fresh.(attrs)
      end
    end

    test "a record keeps its workspace's organisation and its collection's organisation",
         ctx do
      %{scope: other} = sign_up_fixture()

      assert_raise Ecto.ConstraintError, ~r/environments_workspace_id_fkey/, fn ->
        Repo.insert!(record(ctx, %{workspace_id: other.workspace.id}))
      end

      assert_raise Ecto.ConstraintError, ~r/environments_source_collection_id_fkey/, fn ->
        Repo.insert!(
          record(ctx, %{
            organisation_id: other.organisation.id,
            workspace_id: other.workspace.id
          })
        )
      end
    end
  end

  describe "the purges" do
    test "a workspace's purge deletes its records", ctx do
      workspace = workspace_fixture(ctx.scope.organisation)
      kept = Repo.insert!(record(ctx))
      Repo.insert!(record(ctx, %{workspace_id: workspace.id, source_collection_id: ctx.docs.id}))

      {:ok, _} = Deletion.delete_workspace(ctx.scope, workspace.id, workspace.slug)

      Repo.update_all(from(w in Workspace, where: w.id == ^workspace.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      instance = Scope.for_instance(ctx.scope.organisation, Repo.get!(Workspace, workspace.id))
      assert {:ok, :purged} = Deletion.purge_workspace(instance)

      assert Repo.all(from r in Record, select: r.id) == [kept.id]
    end

    test "an organisation's purge deletes its records before its pools and collections", ctx do
      Repo.insert!(record(ctx, built()))

      {:ok, _} = Deletion.delete_organisation(ctx.scope, ctx.scope.organisation.slug)

      Repo.update_all(from(o in Organisation, where: o.id == ^ctx.scope.organisation.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      assert {:ok, :purged} =
               Deletion.purge_organisation(Scope.for_instance(ctx.scope.organisation))

      assert Repo.aggregate(Record, :count) == 0
      assert Repo.aggregate(Collection, :count) == 0
    end
  end

  describe "a run held for its build" do
    @shop_target %{system: "code.example.com", path: "acme/shop"}

    # The grant's rule assigns SHOP to the workspace as the listing makes it.
    setup ctx do
      grant_rule_fixture(ctx.connection, ctx.scope.workspace)
      :ok
    end

    # An image under the registry's place of the organisation `organisation_id`, the only
    # place a run of it is given an image from.
    defp shop_image(organisation_id, n),
      do: registry_image(organisation_id, String.duplicate(n, 64))

    # A waiting run of the queue of a fresh work item in Explore, whose target is SHOP's
    # unless `target` says otherwise.
    defp explore!(ctx, target \\ @shop_target) do
      work_item =
        work_item_fixture(ctx.scope, %{target_system: target.system, target_path: target.path})

      {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      run
    end

    # Records the build of `run`, a run that builds, as stored now, for SHOP's target, with
    # the image `n`, reporting its ref; the run's build is over, as when its report is
    # recorded (`Apiary.Dispatches.Built`).
    defp land!(run, n) do
      run = Repo.get!(DispatchRun, run.id)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [build_over_at: DateTime.utc_now()]
        )

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok,
           Environments.record_build(
             run,
             %{
               image: shop_image(run.organisation_id, n),
               size: 1_048_576,
               commit: "4b7d0a3f",
               environment_ref: run.environment_ref
             },
             @shop_target,
             DateTime.utc_now()
           )}
        end)
    end

    # A claim of `pool` with `offers`, the machines it can start, none for a pool of the
    # default machine type, and the prebuild image `prebuild`, `@prebuild` unless given:
    # what it took, or `:none`.
    defp claim(ctx, pool, offers \\ nil, prebuild \\ @prebuild) do
      %{access_key: key} = enrolled_key_fixture(ctx.scope, pool)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      {:ok, claimed} = Dispatches.claim(key, Dispatches.now(), "", offers, prebuild)
      claimed
    end

    # Whether the run of the queue `run` is held on a build, for a pool of any
    # architecture, with the default machine type's architecture `default_arch`, for a
    # claim with the prebuild image `prebuild`.
    defp held?(run, default_arch, prebuild \\ nil) do
      Repo.exists?(
        from r in DispatchRun,
          as: :run,
          where: r.id == ^run.id,
          where: exists(Environments.held(default_arch, prebuild))
      )
    end

    test "while its architecture has no image of its collection's ref, the first run a claim takes builds it and the next waits",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      assert shop.workspace_id == ctx.scope.workspace.id

      # A listing starts no build and makes no record.
      assert builds(shop) == []
      assert Environments.for_collection(shop.id) == []

      first = explore!(ctx)
      second = explore!(ctx)

      assert %{run: %DispatchRun{step: "workflow", environment_ref: "env-1"} = build} =
               claim(ctx, ctx.pool)

      assert build.id == first.id
      assert DispatchRun.builds?(build)
      assert {build.source_collection_id, build.pool_id} == {shop.id, ctx.pool.id}
      assert build.environment_arch == "amd64"
      assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, second.id)
      assert %Record{image: nil, built_ref: nil} = Environments.fetch(shop.id, "amd64")

      # Held on the run that builds: the next claim takes nothing and gives no build.
      held_item = Apiary.Stages.at_row(Repo.get!(Apiary.WorkItems.WorkItem, second.work_item_id))
      assert claim_image("amd64", held_item) == :held
      assert claim(ctx, ctx.pool) == :none
      assert builds(shop) == [{ctx.pool.id, "env-1"}]

      # The build lands: the held run goes, given that image at its claim.
      land!(build, "1")
      assert %{run: taken, registered: registered} = claim(ctx, ctx.pool)
      assert taken.id == second.id
      refute DispatchRun.builds?(taken)
      assert registered.configured_image == shop_image(ctx.scope.organisation.id, "1")
    end

    test "a run is held on the build of the target it runs in, not of its work item's", ctx do
      list(ctx, 1, %{environment_ref: "env-1"})
      first = explore!(ctx)
      assert %{run: %DispatchRun{} = build} = claim(ctx, ctx.pool)
      assert build.id == first.id

      # A stage run after Explore runs in one of its work item's targets.
      shop_target_id = Repo.get!(DispatchRun, first.id).target_id
      in_shop = explore!(ctx, %{system: "code.example.com", path: "acme/other"})
      not_in_shop = explore!(ctx)
      other_target_id = Repo.get!(DispatchRun, in_shop.id).target_id

      for {run, target_id} <- [{in_shop, shop_target_id}, {not_in_shop, other_target_id}] do
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [target_id: target_id]
        )
      end

      assert held?(in_shop, "amd64")
      refute held?(not_in_shop, "amd64")
    end

    test "a key change while a run builds the old ref: the next claim gives a waiting run the new ref's build",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      _first = explore!(ctx)
      assert %{run: %DispatchRun{environment_ref: "env-1"} = old} = claim(ctx, ctx.pool)
      run = explore!(ctx)
      assert claim(ctx, ctx.pool) == :none

      list(ctx, 2, %{environment_ref: "env-2"})
      assert %{run: %DispatchRun{environment_ref: "env-2"} = build} = claim(ctx, ctx.pool)
      assert build.id == run.id

      # The run that builds the old ref goes on; it ends nothing.
      assert %DispatchRun{state: :claimed} = Repo.get!(DispatchRun, old.id)
      assert builds(shop) == [{ctx.pool.id, "env-1"}, {ctx.pool.id, "env-2"}]

      next = explore!(ctx)
      assert claim(ctx, ctx.pool) == :none
      land!(build, "2")
      assert %{run: taken, registered: %{configured_image: image}} = claim(ctx, ctx.pool)
      assert {taken.id, image} == {next.id, shop_image(ctx.scope.organisation.id, "2")}
    end

    test "an image of a ref its collection no longer has serves no run", ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      first = explore!(ctx)
      assert %{run: %DispatchRun{id: id}} = claim(ctx, ctx.pool)
      assert id == first.id
      land!(first, "1")

      assert image_for(ctx, @shop_target) == shop_image(ctx.scope.organisation.id, "1")

      list(ctx, 2, %{environment_ref: "env-2"})
      assert image_for(ctx, @shop_target) == nil

      # No run builds `env-2`: the next run a claim takes is given its build.
      shop_id = shop.id

      assert {:build, %Collection{id: ^shop_id, environment_ref: "env-2"}} =
               claim_image(
                 "amd64",
                 work_item_fixture(ctx.scope, %{
                   target_system: "code.example.com",
                   target_path: "acme/shop"
                 })
               )

      run = explore!(ctx)
      assert %{run: %DispatchRun{environment_ref: "env-2"} = second} = claim(ctx, ctx.pool)
      assert second.id == run.id
      land!(second, "2")
      next = explore!(ctx)
      assert %{run: taken, registered: %{configured_image: image}} = claim(ctx, ctx.pool)
      assert {taken.id, image} == {next.id, shop_image(ctx.scope.organisation.id, "2")}
    end

    test "an image built under another prebuild image is built again for a claim with a new one, and served under its own",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      first = explore!(ctx)
      assert %{run: %DispatchRun{id: id} = built} = claim(ctx, ctx.pool)
      assert id == first.id
      assert built.environment_prebuild_image == @prebuild
      land!(built, "1")
      assert %Record{prebuild_image: @prebuild} = Environments.fetch(shop.id, "amd64")

      # The same prebuild image: the image serves.
      second = explore!(ctx)
      assert %{run: taken, registered: %{configured_image: image}} = claim(ctx, ctx.pool)
      assert {taken.id, image} == {second.id, shop_image(ctx.scope.organisation.id, "1")}
      refute DispatchRun.builds?(taken)

      # A new prebuild image: the next run builds again, and a run after it is held on
      # that build, whatever the older image.
      third = explore!(ctx)
      held = explore!(ctx)

      assert %{run: %DispatchRun{id: id} = rebuilt} =
               claim(ctx, ctx.pool, nil, @next_prebuild)

      assert id == third.id
      assert DispatchRun.builds?(rebuilt)
      assert rebuilt.environment_prebuild_image == @next_prebuild
      assert held?(held, "amd64", @next_prebuild)
      refute held?(held, "amd64", @prebuild)
      assert claim(ctx, ctx.pool, nil, @next_prebuild) == :none
      assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, held.id)

      land!(rebuilt, "2")
      assert %Record{prebuild_image: @next_prebuild} = Environments.fetch(shop.id, "amd64")

      assert %{run: taken, registered: %{configured_image: image}} =
               claim(ctx, ctx.pool, nil, @next_prebuild)

      assert {taken.id, image} == {held.id, shop_image(ctx.scope.organisation.id, "2")}
    end

    test "an image stored with no prebuild image is built again at the first claim with one",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      first = explore!(ctx)
      assert %{run: %DispatchRun{} = built} = claim(ctx, ctx.pool)
      assert built.id == first.id
      land!(built, "1")

      # As a record stored before claims had a prebuild image.
      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.source_collection_id == ^shop.id),
          set: [prebuild_image: nil]
        )

      second = explore!(ctx)
      assert %{run: %DispatchRun{id: id} = rebuilt} = claim(ctx, ctx.pool)
      assert id == second.id
      assert DispatchRun.builds?(rebuilt)
    end

    test "a claim without a prebuild image is given an image under any one, and never a build",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      first = explore!(ctx)

      # No image: the run waits for a claim that can build.
      assert claim(ctx, ctx.pool, nil, nil) == :none
      assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, first.id)
      assert builds(shop) == []

      assert %{run: %DispatchRun{id: id} = built} = claim(ctx, ctx.pool)
      assert id == first.id
      land!(built, "1")

      second = explore!(ctx)

      assert %{run: taken, registered: %{configured_image: image}} =
               claim(ctx, ctx.pool, nil, nil)

      assert {taken.id, image} == {second.id, shop_image(ctx.scope.organisation.id, "1")}
      refute DispatchRun.builds?(taken)
    end

    test "is held for each architecture apart: another pool of the architecture gives its image, a pool of arm64 machines builds",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      other = pool_fixture(ctx.scope)

      first = explore!(ctx)
      assert %{run: %DispatchRun{id: id} = built} = claim(ctx, ctx.pool)
      assert id == first.id
      land!(built, "1")

      # The other pool of the default machine type's architecture builds nothing.
      second = explore!(ctx)
      assert %{run: taken, registered: %{configured_image: image}} = claim(ctx, other)
      assert {taken.id, image} == {second.id, shop_image(ctx.scope.organisation.id, "1")}
      refute DispatchRun.builds?(taken)

      # A run queued on an arm64 machine type has no image yet. A pool without offers
      # takes runs of the default type alone; a pool of arm64 machines builds the run's
      # image, and makes a second record.
      third = explore!(ctx)
      arm = Apiary.MachineTypesFixtures.spec(arch: "arm64")

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^third.id),
          set: [machine_type: "arm", machine_spec: arm, machine_type_was_default: false]
        )

      assert claim(ctx, other) == :none
      arm_pool = pool_fixture(ctx.scope)

      assert %{run: %DispatchRun{id: id, pool_id: pool_id} = building} =
               claim(ctx, arm_pool, [arm])

      assert {id, pool_id} == {third.id, arm_pool.id}
      assert DispatchRun.builds?(building)
      assert {building.source_collection_id, building.environment_arch} == {shop.id, "arm64"}

      assert %Record{image: image} = Environments.fetch(shop.id, "amd64")
      assert image == shop_image(ctx.scope.organisation.id, "1")
      assert %Record{image: nil} = Environments.fetch(shop.id, "arm64")
      assert length(Environments.for_collection(shop.id)) == 2
    end

    test "a run with no machine spec is held on the build of the default machine type's architecture, and its failure ends the run",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      _first = explore!(ctx)
      assert %{run: %DispatchRun{environment_arch: "amd64"} = build} = claim(ctx, ctx.pool)

      # A run queued before machine types.
      second = explore!(ctx)
      # A run whose work item a member has needs no image, so no build ends it.
      with_member = explore!(ctx)

      Apiary.WorkItems.WorkItem
      |> Repo.get!(with_member.work_item_id)
      |> with_member!(ctx.scope.user)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^second.id),
          set: [machine_spec: nil]
        )

      assert Apiary.MachineTypes.default_type().arch == "amd64"
      assert held?(second, "amd64")
      refute held?(second, "arm64")
      assert claim(ctx, ctx.pool) == :none

      # The build fails, as the end of its run records it.
      now = DateTime.utc_now()

      {:ok, _told} =
        Repo.transact(fn ->
          {:build, record, collections, work_item_ids} =
            Environments.hold_build(ctx.scope.workspace.id, shop.id, "amd64", build.work_item_id)

          :ok = Environments.record_end_failure(record, :failed, now)

          {:ok,
           Environments.build_failed(
             record,
             Repo.get!(DispatchRun, build.id),
             :failed,
             collections,
             work_item_ids,
             now
           )}
        end)

      assert %DispatchRun{state: :ended, end_cause: :build_failed} =
               Repo.get!(DispatchRun, second.id)

      assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, with_member.id)
    end

    test "a failed build under a new prebuild image ends the held runs, whatever image the old one has",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      _first = explore!(ctx)
      assert %{run: %DispatchRun{} = built} = claim(ctx, ctx.pool)
      land!(built, "1")

      _second = explore!(ctx)
      held = explore!(ctx)

      assert %{run: %DispatchRun{} = build} = claim(ctx, ctx.pool, nil, @next_prebuild)
      assert DispatchRun.builds?(build)
      assert held?(held, "amd64", @next_prebuild)

      now = DateTime.utc_now()

      {:ok, _told} =
        Repo.transact(fn ->
          {:build, record, collections, work_item_ids} =
            Environments.hold_build(ctx.scope.workspace.id, shop.id, "amd64", build.work_item_id)

          :ok = Environments.record_end_failure(record, :failed, now)

          {:ok,
           Environments.build_failed(
             record,
             Repo.get!(DispatchRun, build.id),
             :failed,
             collections,
             work_item_ids,
             now
           )}
        end)

      assert %DispatchRun{state: :ended, end_cause: :build_failed} =
               Repo.get!(DispatchRun, held.id)
    end

    test "claim_image/3 skips the run while another transaction holds the lock of its build, and gives it the build once free",
         ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})

      work_item =
        work_item_fixture(ctx.scope, %{
          target_system: @shop_target.system,
          target_path: @shop_target.path
        })

      # A transaction on a connection apart, outside the sandbox, holds the lock until
      # it is told to let go.
      parent = self()

      holder =
        spawn_link(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)

          {:ok, :released} =
            Repo.transact(fn ->
              Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
                Environments.build_lock(ctx.scope.workspace.id, @shop_target, "amd64")
              ])

              send(parent, :locked)

              receive do
                :release -> {:ok, :released}
              end
            end)

          send(parent, :released)
        end)

      assert_receive :locked, 10_000
      assert claim_image("amd64", work_item) == :skip

      # The lock of another architecture is free.
      shop_id = shop.id
      assert {:build, %Collection{id: ^shop_id}} = claim_image("arm64", work_item)

      send(holder, :release)
      assert_receive :released, 10_000
      assert {:build, %Collection{id: ^shop_id}} = claim_image("amd64", work_item)

      # The claim makes the record when it gives a run the build, not claim_image/3.
      assert Environments.for_collection(shop.id) == []
    end

    test "no run waits or builds in a workspace whose domain has no prebuilt images, nor for a target that names no environment",
         ctx do
      named = explore!(ctx, %{system: "code.example.com", path: "acme/app"})
      assert %{run: taken, registered: %{configured_image: nil}} = claim(ctx, ctx.pool)
      assert taken.id == named.id
      refute DispatchRun.builds?(taken)

      with_domain(ctx.scope, "example")
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      run = explore!(ctx)
      assert %{run: taken, registered: %{configured_image: nil}} = claim(ctx, ctx.pool)
      assert taken.id == run.id
      refute DispatchRun.builds?(taken)
      assert builds(shop) == []
    end

    # A version of the run configuration of the workspace, for `target` (a
    # `Apiary.Runs.Target`) or for none, after the newest one, with `document`.
    defp configuration!(ctx, target, document) do
      target_id = target && target.id

      version =
        Repo.one(
          from c in RunConfiguration,
            where: c.workspace_id == ^ctx.scope.workspace.id,
            select: coalesce(max(c.version), 0)
        )

      Repo.insert!(%RunConfiguration{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        target_id: target_id,
        version: version + 1,
        document: document,
        digest: Render.digest(document),
        rendered_at: DateTime.utc_now()
      })
    end

    @tag needs: [:factory, :security, :registry]
    test "a run whose run configuration sets an image is given the build as any other", ctx do
      shop = list(ctx, 1, %{environment_ref: "env-1"})
      run = explore!(ctx)

      # The policy's image starts no run: the claim gives the run its target's build.
      configuration!(
        ctx,
        nil,
        ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":[]},"image":"with-docker"}})
      )

      item = Apiary.Stages.at_row(Repo.get!(Apiary.WorkItems.WorkItem, run.work_item_id))
      shop_id = shop.id
      assert {:build, %Collection{id: ^shop_id}} = claim_image("amd64", item)

      assert %{
               run: %DispatchRun{environment_ref: "env-1"} = build,
               registered: %{configured_image: nil}
             } = claim(ctx, ctx.pool)

      assert build.id == run.id
      assert DispatchRun.builds?(build)
    end

    test "make_record/2 runs only inside the caller's transaction", ctx do
      assert_raise ArgumentError, ~r/make_record.*caller's transaction/, fn ->
        Environments.make_record(ctx.app, "amd64")
      end

      assert_raise ArgumentError, ~r/hold_build.*caller's transaction/, fn ->
        Environments.hold_build(ctx.scope.workspace.id, ctx.app.id, "amd64", Ecto.UUID.generate())
      end
    end

    test "make_record/2 writes a record where there is none, and leaves one there as it is",
         ctx do
      kept = Repo.insert!(record(ctx, Map.put(built(), :source_collection_id, ctx.docs.id)))

      {:ok, :ok} =
        Repo.transact(fn ->
          :ok = Environments.make_record(ctx.app, "amd64")
          {:ok, Environments.make_record(ctx.docs, "amd64")}
        end)

      assert %Record{image: nil, built_ref: nil, failure_cause: nil} =
               made = Environments.fetch(ctx.app.id, "amd64")

      assert {made.organisation_id, made.workspace_id, made.arch} ==
               {ctx.scope.organisation.id, ctx.scope.workspace.id, "amd64"}

      assert Environments.fetch(ctx.docs.id, "amd64") == kept

      # A second call writes nothing more.
      {:ok, :ok} = Repo.transact(fn -> {:ok, Environments.make_record(ctx.app, "amd64")} end)

      assert Environments.fetch(ctx.app.id, "amd64") == made
      assert length(Environments.for_collection(ctx.app.id)) == 1

      # Another architecture has a record apart.
      {:ok, :ok} = Repo.transact(fn -> {:ok, Environments.make_record(ctx.app, "arm64")} end)
      assert %Record{arch: "arm64", image: nil} = Environments.fetch(ctx.app.id, "arm64")
      assert Environments.fetch(ctx.app.id, "amd64") == made
      assert length(Environments.for_collection(ctx.app.id)) == 2
    end

    test "a missing architecture is one value: on an instance with no default machine type, make_record/2 makes one record, and fetch/2 finds it",
         ctx do
      Repo.update_all(from(t in Apiary.MachineTypes.MachineType, where: t.is_default),
        set: [is_default: false]
      )

      assert Apiary.MachineTypes.default_type() == nil

      {:ok, :ok} =
        Repo.transact(fn ->
          :ok = Environments.make_record(ctx.app, nil)
          {:ok, Environments.make_record(ctx.app, nil)}
        end)

      assert [%Record{arch: nil, image: nil} = made] = Environments.for_collection(ctx.app.id)
      assert Environments.fetch(ctx.app.id, nil) == made
      assert Environments.fetch(ctx.app.id, "amd64") == nil
    end
  end

  describe "a build recorded" do
    @target %{system: "code.example.com", path: "acme/app"}
    @build %{
      image: "registry.example.com/acme/app-env@sha256:" <> String.duplicate("7", 64),
      size: 1_048_576,
      commit: "4b7d0a3f",
      environment_ref: "env-2"
    }

    # A run that builds APP on amd64 for the pool, given `env-1` at its claim, as the run
    # of the queue holds it.
    defp building_run(ctx) do
      %DispatchRun{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        pool_id: ctx.pool.id,
        source_collection_id: ctx.app.id,
        step: "workflow",
        environment_ref: "env-1",
        environment_arch: "amd64",
        queued_at: ~U[2026-10-15 10:00:00.000000Z],
        environment_ref_at: ~U[2026-10-15 11:00:00.000000Z]
      }
    end

    defp record_build!(ctx, target \\ @target, now \\ DateTime.utc_now(), build \\ @build) do
      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok, Environments.record_build(building_run(ctx), build, target, now)}
        end)

      Environments.fetch(ctx.app.id, "amd64")
    end

    test "keeps the build, its target, the ref its run was given, the reported ref as it is, and clears the last failure and the lost ref",
         ctx do
      failed_at = DateTime.add(DateTime.utc_now(), -60, :second)

      Repo.insert!(
        record(
          ctx,
          Map.merge(built(), %{
            failure_cause: :released,
            failure_reason: "no space",
            failed_at: failed_at,
            lost_ref: "env-1"
          })
        )
      )

      now = DateTime.utc_now()
      recorded = record_build!(ctx, @target, now)

      assert %Record{
               image: image,
               size: 1_048_576,
               commit: "4b7d0a3f",
               reported_ref: "env-2",
               built_ref: "env-1",
               built_target_system: "code.example.com",
               built_target_path: "acme/app",
               failure_cause: nil,
               failure_reason: nil,
               failed_at: nil,
               lost_ref: nil
             } = recorded

      assert image == @build.image
      assert DateTime.compare(recorded.built_at, now) == :eq
      assert recorded.built_queued_at == ~U[2026-10-15 11:00:00.000000Z]
    end

    test "a claim's record clears the lost ref of another key, and keeps one of its key", ctx do
      app = %{ctx.app | environment_ref: "env-2"}
      Repo.insert!(record(ctx, %{lost_ref: "env-1"}))

      make! = fn ->
        {:ok, :ok} = Repo.transact(fn -> {:ok, Environments.make_record(app, "amd64")} end)
        Environments.fetch(ctx.app.id, "amd64")
      end

      assert %Record{lost_ref: nil} = make!.()

      Repo.update_all(from(r in Record, where: r.source_collection_id == ^ctx.app.id),
        set: [lost_ref: "env-2"]
      )

      assert %Record{lost_ref: "env-2"} = make!.()
    end

    test "makes a record that is missing, with the ref its run was given and the built target",
         ctx do
      assert Environments.fetch(ctx.app.id, "amd64") == nil

      assert %Record{
               built_target_path: "acme/app",
               reported_ref: "env-2",
               built_ref: "env-1"
             } = record_build!(ctx)
    end

    test "keeps no built target for a run whose labels named none", ctx do
      assert %Record{built_target_system: nil, built_target_path: nil, image: image} =
               record_build!(ctx, nil)

      assert image == @build.image
    end

    test "keeps the environment image the build reported, and none where it reported none",
         ctx do
      reported = "registry.example.com/acme/app-env-base@sha256:" <> String.duplicate("8", 64)

      assert %Record{environment_image: ^reported} =
               record_build!(
                 ctx,
                 @target,
                 DateTime.utc_now(),
                 Map.put(@build, :environment_image, reported)
               )

      assert %Record{environment_image: nil, image: image} = record_build!(ctx)
      assert image == @build.image
    end

    test "runs only inside the caller's transaction", ctx do
      assert_raise ArgumentError, ~r/caller's transaction/, fn ->
        Environments.record_build(building_run(ctx), @build, @target, DateTime.utc_now())
      end
    end
  end

  describe "an environment image forgotten" do
    @environment_image "registry.example.com/acme/app-env-base@sha256:" <>
                         String.duplicate("8", 64)

    test "forget_environment_image/3 clears the image of that name, at any digest, on every record of the workspace, of any collection and architecture, and says how many",
         ctx do
      other_digest = String.replace(@environment_image, "8", "9")
      other_name = String.replace(@environment_image, "app-env-base", "docs-env-base")
      cleared = %{environment_image: @environment_image}

      forgotten =
        for attrs <- [
              cleared,
              Map.put(cleared, :arch, "arm64"),
              %{source_collection_id: ctx.docs.id, environment_image: other_digest}
            ],
            do: Repo.insert!(record(ctx, Map.merge(built(), attrs)))

      kept =
        Repo.insert!(
          record(ctx, %{
            source_collection_id: ctx.docs.id,
            arch: "arm64",
            environment_image: other_name
          })
        )

      # A record of another workspace of the organisation with the same image.
      workspace = workspace_fixture(ctx.scope.organisation)

      theirs =
        Repo.insert!(
          record(ctx, %{
            workspace_id: workspace.id,
            arch: nil,
            environment_image: @environment_image
          })
        )

      now = DateTime.utc_now()
      assert forget!(ctx.scope.workspace.id, @environment_image, now) == 3

      for %Record{id: id} <- forgotten do
        assert %Record{environment_image: nil, image: @image, updated_at: updated_at} =
                 Repo.get!(Record, id)

        assert DateTime.compare(updated_at, now) == :eq
      end

      assert Repo.get!(Record, kept.id).environment_image == other_name
      assert Repo.get!(Record, theirs.id).environment_image == @environment_image

      # Nothing of the workspace has the name any more, and an image with no digest
      # names nothing: none is cleared.
      assert forget!(ctx.scope.workspace.id, @environment_image, now) == 0
      assert forget!(workspace.id, "registry.example.com/acme/app-env-base", now) == 0
      assert Repo.get!(Record, theirs.id).environment_image == @environment_image
    end

    test "forget_environment_image/3 runs only inside the caller's transaction", ctx do
      assert_raise ArgumentError, ~r/forget_environment_image.*caller's transaction/, fn ->
        Environments.forget_environment_image(
          ctx.scope.workspace.id,
          @environment_image,
          DateTime.utc_now()
        )
      end
    end

    # `Apiary.Environments.forget_environment_image/3` inside a transaction: how many it
    # cleared.
    defp forget!(workspace_id, image, now) do
      {:ok, count} =
        Repo.transact(fn ->
          {:ok, Environments.forget_environment_image(workspace_id, image, now)}
        end)

      count
    end
  end

  describe "a collection moved" do
    # `Apiary.Environments.forget_moved/2` inside a transaction: how many it deleted.
    defp forget_moved!(collection_ids, workspace_id) do
      {:ok, count} =
        Repo.transact(fn -> {:ok, Environments.forget_moved(collection_ids, workspace_id)} end)

      count
    end

    defp record_ids(collection_id),
      do: Enum.map(Environments.for_collection(collection_id), & &1.id)

    test "forget_moved/2 deletes the records of the collections kept for another workspace, keeps those of the new one, and says how many",
         ctx do
      workspace = workspace_fixture(ctx.scope.organisation)
      third = collection_fixture(ctx.scope, environment_ref: nil)

      # APP's records, of both architectures, and one of DOCS were kept for the
      # workspace the collections leave; one of DOCS is already the new workspace's.
      Repo.insert!(record(ctx, built()))
      Repo.insert!(record(ctx, %{arch: "arm64"}))
      Repo.insert!(record(ctx, %{source_collection_id: ctx.docs.id}))

      docs_there =
        Repo.insert!(
          record(ctx, %{
            source_collection_id: ctx.docs.id,
            workspace_id: workspace.id,
            arch: "arm64"
          })
        )

      left_out = Repo.insert!(record(ctx, %{source_collection_id: third.id}))

      assert forget_moved!([ctx.app.id, ctx.docs.id], workspace.id) == 3
      assert record_ids(ctx.app.id) == []
      assert record_ids(ctx.docs.id) == [docs_there.id]
      assert record_ids(third.id) == [left_out.id]

      # Moved to no workspace, a collection keeps no record; none for no collection.
      assert forget_moved!([ctx.docs.id, third.id], nil) == 2
      assert record_ids(ctx.docs.id) == []
      assert record_ids(third.id) == []
      assert Environments.forget_moved([], workspace.id) == 0
    end

    test "forget_moved/2 runs only inside the caller's transaction", ctx do
      assert_raise ArgumentError, ~r/forget_moved.*caller's transaction/, fn ->
        Environments.forget_moved([ctx.app.id], nil)
      end
    end
  end

  describe "a build whose ref is older than the image's" do
    # A run that builds, queued an hour before its claim gave it its ref at `at`.
    defp run_queued_at(at),
      do: %DispatchRun{
        step: "workflow",
        queued_at: DateTime.add(at, -3600, :second),
        environment_ref_at: at
      }

    test "is newer where the record's image was made by a run that took its ref after the run took its, whatever the run's queued_at",
         ctx do
      at = ~U[2026-10-15 11:00:00.000000Z]
      record = record(ctx, Map.put(built(), :built_queued_at, at))

      assert Environments.newer_build?(record, run_queued_at(DateTime.add(at, -1, :microsecond)))
      refute Environments.newer_build?(record, run_queued_at(at))
      refute Environments.newer_build?(record, run_queued_at(DateTime.add(at, 1, :second)))
    end

    test "is never newer with no image, no built_queued_at or no record", ctx do
      run = run_queued_at(~U[2026-10-15 11:00:00.000000Z])

      refute Environments.newer_build?(record(ctx), run)
      refute Environments.newer_build?(record(ctx, built()), run)
      refute Environments.newer_build?(nil, run)
    end
  end

  describe "a run's image" do
    @shop %{system: "code.example.com", path: "acme/shop"}

    # An image under the registry's place of the scope's organisation.
    defp image(ctx, n), do: registry_image(ctx.scope.organisation.id, String.duplicate(n, 64))

    defp built!(ctx, collection, n, minutes, attrs \\ %{}) do
      at = DateTime.add(DateTime.utc_now(), minutes - 60, :minute)

      Repo.insert!(
        record(
          ctx,
          Map.merge(
            %{
              source_collection_id: collection.id,
              built_target_system: collection.target_system,
              built_target_path: collection.target_path
            },
            Map.merge(built(at), Map.put(attrs, :image, image(ctx, n)))
          )
        )
      )
    end

    defp shop(ctx, attrs \\ []),
      do: collection_fixture(ctx.scope, Keyword.merge([target_path: "acme/shop"], attrs))

    test "is the newest build of a live collection of the workspace with that target, for the architecture",
         ctx do
      assert image_for(ctx, @shop) == nil

      built!(ctx, shop(ctx), "1", 1)
      assert image_for(ctx, @shop) == image(ctx, "1")

      newest = shop(ctx)
      built!(ctx, newest, "2", 2)
      assert image_for(ctx, @shop) == image(ctx, "2")

      # Newer, but not counted: a collection without an environment_ref, a record built
      # from another ref than its collection's, a collection ended or assigned to another
      # workspace, another target.
      built!(ctx, shop(ctx, environment_ref: nil), "3", 3)
      built!(ctx, shop(ctx), "4", 4, %{built_ref: "env-0"})
      ended = shop(ctx)
      built!(ctx, ended, "5", 5)

      Repo.update_all(from(c in Collection, where: c.id == ^ended.id),
        set: [ended_at: DateTime.utc_now(), ended_reason: :disconnected]
      )

      moved = shop(ctx)
      built!(ctx, moved, "6", 6)
      workspace = workspace_fixture(ctx.scope.organisation)

      Repo.update_all(from(c in Collection, where: c.id == ^moved.id),
        set: [workspace_id: workspace.id]
      )

      built!(ctx, shop(ctx, target_path: "acme/docs"), "7", 7)
      assert image_for(ctx, @shop) == image(ctx, "2")
      assert image_for(ctx, %{@shop | path: "acme/docs"}) == image(ctx, "7")

      # A collection whose environment_ref changed: its record's image serves no run, and
      # the next newest that its collection's ref built does.
      Repo.update_all(from(c in Collection, where: c.id == ^newest.id),
        set: [environment_ref: "env-2"]
      )

      assert image_for(ctx, @shop) == image(ctx, "1")

      # Another architecture has no build of the target, until a newer one lands for it.
      assert image_for(ctx, @shop, "arm64") == nil
      built!(ctx, shop(ctx), "8", 8, %{arch: "arm64"})
      assert image_for(ctx, @shop, "arm64") == image(ctx, "8")
      assert image_for(ctx, @shop) == image(ctx, "1")
    end

    test "is only an image built for that target, else none, the pool's default",
         ctx do
      shop = shop(ctx)
      built!(ctx, shop, "1", 1)
      assert image_for(ctx, @shop) == image(ctx, "1")

      # The collection's target moved, and no build for the new one has landed: the image
      # built for the old target is no run's of either.
      Repo.update_all(from(c in Collection, where: c.id == ^shop.id),
        set: [target_path: "acme/moved"]
      )

      assert image_for(ctx, @shop) == nil
      assert image_for(ctx, %{@shop | path: "acme/moved"}) == nil

      # A newer record built for another target than its collection's gives none either,
      # and an older one built for the target still counts.
      older = shop(ctx)
      built!(ctx, older, "2", 2)
      newer = shop(ctx)
      built!(ctx, newer, "3", 3, %{built_target_path: "acme/docs"})
      assert image_for(ctx, @shop) == image(ctx, "2")
    end

    test "is no image outside the organisation's place in the registry, one stored before that check",
         ctx do
      built!(ctx, shop(ctx), "1", 1)
      own = image(ctx, "1")
      instance = Apiary.InstanceConfig.registry_instance()

      work_item =
        work_item_fixture(ctx.scope, %{target_system: @shop.system, target_path: @shop.path})

      for {foreign, minutes} <-
            Enum.with_index(
              [
                "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("2", 64),
                String.replace(own, Apiary.Registry.service(), "registry.other.example"),
                String.replace(own, instance, String.duplicate("0", 16)),
                registry_image(Ecto.UUID.generate(), String.duplicate("3", 64))
              ],
              2
            ) do
        newer = shop(ctx)
        built!(ctx, newer, "9", minutes)

        Repo.update_all(from(r in Record, where: r.source_collection_id == ^newer.id),
          set: [image: foreign]
        )

        # The newest build is foreign: no run is given it, and none is held for a build.
        assert image_for(ctx, @shop) == nil
        assert claim_image("amd64", work_item) == {:ok, nil}

        Repo.delete_all(from r in Record, where: r.source_collection_id == ^newer.id)
        assert image_for(ctx, @shop) == own
      end
    end
  end
end

defmodule Apiary.Environments.ArchMigrationTest do
  # The migration that keeps the environment records and the live builds per workspace,
  # collection and CPU architecture, not per node pool and collection, run down and up
  # again inside the test's transaction, which rolls it all back. The rows of the old shape are
  # written in raw SQL after it goes down, as the schemas follow the new one: the runs of
  # the queue, their dispatches and the pools are made first, with no build, which down
  # refuses. `environments.stale_at`, which a later migration drops, is put back first
  # (`Apiary.EnvironmentStaleMark`) and read in raw SQL. It changes `environments` and
  # `dispatch_runs` under every other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is kept from the output and shown
  # only when a test fails.
  @moduletag :capture_log

  # The setup makes a collection of an adapter, which the factory has.
  @moduletag needs: :factory

  import Apiary.AccessKeysFixtures
  import Apiary.MachineTypesFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Environments
  alias Apiary.Environments.Record

  @migration {20_261_206_100_000, Apiary.Repo.Migrations.KeepEnvironmentsPerArchitecture,
              "keep_environments_per_architecture"}

  @options [log: false, migration_lock: false]

  setup_all do
    {version, migration, name} = @migration

    if not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  setup do
    :ok = Apiary.EnvironmentStaleMark.back!()
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)

    %{
      scope: scope,
      pool: pool,
      other_pool: pool_fixture(scope),
      key: key,
      collection: collection_fixture(scope),
      start: DateTime.utc_now()
    }
  end

  defp down! do
    {version, migration, _name} = @migration
    assert :ok = Ecto.Migrator.down(Repo, version, migration, @options)
  end

  defp up! do
    {version, migration, _name} = @migration
    assert :ok = Ecto.Migrator.up(Repo, version, migration, @options)
  end

  # `seconds` after the test's start: `now()` is one value in the test's transaction.
  defp at(ctx, seconds), do: DateTime.add(ctx.start, seconds, :second)

  defp image(digit),
    do: "registry.example.test/qory/acme/targets/env@sha256:" <> String.duplicate(digit, 64)

  defp dump(id), do: Ecto.UUID.dump!(id)

  # A waiting run of the queue of a new work item, with no build.
  defp run!(ctx) do
    work_item = work_item_fixture(ctx.scope)
    {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)
    run
  end

  # A dispatch of `run`, handed over, whose claim answered with the spec `spec`.
  defp dispatch!(ctx, run, spec) do
    now = DateTime.utc_now()

    %Dispatch{organisation_id: run.organisation_id, workspace_id: run.workspace_id}
    |> Dispatch.claim_changeset(%{
      dispatch_run_id: run.id,
      pool_id: ctx.pool.id,
      access_key_id: ctx.key.id,
      claimed_at: now,
      lease_until:
        now
        |> DateTime.add(300, :second)
        |> DateTime.truncate(:second)
        |> then(&%{&1 | microsecond: {0, 6}})
    })
    |> Ecto.Changeset.change(machine_spec: spec, dispatched_at: now, handed_over_at: now)
    |> Apiary.PublicId.Insert.insert!()
  end

  # Gives `run`, in the old shape, the build of `collection` that `pool`'s claim at
  # `claimed_at` gave it, with the machine spec `opts[:spec]` and the state
  # `opts[:state]` (`waiting` unless given).
  defp build!(run, pool, collection, claimed_at, opts) do
    Repo.query!(
      "UPDATE dispatch_runs SET source_collection_id = $2, pool_id = $3, " <>
        "environment_ref = 'env-1', environment_ref_at = $4, machine_spec = $5, state = $6 " <>
        "WHERE id = $1",
      [
        dump(run.id),
        dump(collection.id),
        dump(pool.id),
        claimed_at,
        opts[:spec],
        Keyword.get(opts, :state, "waiting")
      ]
    )
  end

  # A record of `collection` for `pool`, in the old shape, with the columns `columns`;
  # `built: {image, at}` is a build of `env-1` by the run whose claim was at `at`. Its id.
  defp record!(ctx, pool, collection, columns) do
    {id, columns} = Keyword.pop_lazy(columns, :id, &Ecto.UUID.generate/0)

    columns =
      case Keyword.pop(columns, :built) do
        {nil, columns} ->
          columns

        {{image, at}, columns} ->
          [
            image: image,
            size: 734_003_200,
            commit: "9c1e4a7b",
            built_at: at,
            reported_ref: "env-1",
            built_ref: "env-1",
            built_queued_at: at
          ] ++ columns
      end

    now = DateTime.utc_now()

    columns =
      [
        id: dump(id),
        organisation_id: dump(ctx.scope.organisation.id),
        workspace_id: dump(ctx.scope.workspace.id),
        pool_id: dump(pool.id),
        source_collection_id: dump(collection.id),
        inserted_at: now,
        updated_at: now
      ] ++ columns

    {names, values} = Enum.unzip(columns)
    places = Enum.map_join(1..length(values), ", ", &"$#{&1}")

    Repo.query!(
      "INSERT INTO environments (#{Enum.join(names, ", ")}) VALUES (#{places})",
      values
    )

    id
  end

  defp records(collection), do: Environments.for_collection(collection.id)

  # The `stale_at` of the record `id`, which the schema no longer has.
  defp stale_at(id) do
    %{rows: [[at]]} = Repo.query!("SELECT stale_at FROM environments WHERE id = $1", [dump(id)])
    at && DateTime.from_naive!(at, "Etc/UTC")
  end

  # `ctx` in another workspace of the organisation, with a pool there. A record or a run
  # of that workspace may name the collection of the first, as after the collection
  # moved.
  defp in_other_workspace(ctx) do
    scope = %{ctx.scope | workspace: workspace_fixture(ctx.scope.organisation)}
    %{ctx | scope: scope, pool: pool_fixture(scope)}
  end

  defp index(name) do
    %{rows: [[definition]]} =
      Repo.query!("SELECT indexdef FROM pg_indexes WHERE indexname = $1", [name])

    definition
  end

  test "the records of two pools of one architecture merge into the one of the newer build",
       ctx do
    older = run!(ctx)
    newer = run!(ctx)
    down!()

    build!(older, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(newer, ctx.other_pool, ctx.collection, at(ctx, 3), spec: spec(arch: "amd64"))
    # A Rebuild before the newer build, which that build answered.
    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)}, stale_at: at(ctx, 2))
    kept = record!(ctx, ctx.other_pool, ctx.collection, built: {image("b"), at(ctx, 3)})

    up!()

    image = image("b")
    built_queued_at = at(ctx, 3)

    assert [
             %Record{
               id: ^kept,
               arch: "amd64",
               image: ^image,
               built_queued_at: ^built_queued_at
             }
           ] = records(ctx.collection)

    assert stale_at(kept) == nil

    assert index("environments_source_collection_id_arch_workspace_id_index") =~
             "(source_collection_id, arch, workspace_id) NULLS NOT DISTINCT"
  end

  test "a deleted pool's newer image is stale where a later Rebuild marked a live pool's record",
       ctx do
    deleted_pool = pool_fixture(ctx.scope)
    Repo.query!("UPDATE nodes SET deleted_at = now() WHERE id = $1", [dump(deleted_pool.id)])
    live = run!(ctx)
    deleted = run!(ctx)
    down!()

    build!(live, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(deleted, deleted_pool, ctx.collection, at(ctx, 2), spec: spec(arch: "amd64"))
    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)}, stale_at: at(ctx, 3))
    record!(ctx, deleted_pool, ctx.collection, built: {image("b"), at(ctx, 2)})

    up!()

    image = image("b")
    assert [%Record{id: id, image: ^image}] = records(ctx.collection)
    assert stale_at(id) == at(ctx, 3)
  end

  test "a record with no run that built its image is dropped", ctx do
    built_by_another = collection_fixture(ctx.scope)
    run = run!(ctx)
    down!()

    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)})
    # The pool's run of the collection took its ref after the image's build.
    build!(run, ctx.pool, built_by_another, at(ctx, 2), spec: spec(arch: "amd64"))
    record!(ctx, ctx.pool, built_by_another, built: {image("b"), at(ctx, 1)})

    up!()

    assert records(ctx.collection) == []
    assert records(built_by_another) == []
  end

  test "of two live builds of one collection, architecture and ref, the later one's build is over",
       ctx do
    first = run!(ctx)
    second = run!(ctx)
    down!()

    build!(first, ctx.pool, ctx.collection, at(ctx, 1),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    build!(second, ctx.other_pool, ctx.collection, at(ctx, 2),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    up!()

    assert %DispatchRun{environment_arch: "amd64", build_over_at: nil} = Repo.reload!(first)

    assert %DispatchRun{environment_arch: "amd64", build_over_at: %DateTime{}} =
             Repo.reload!(second)

    # One record for both, which the first build's end records.
    assert [%Record{arch: "amd64"}] = records(ctx.collection)

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn ->
          Repo.query!("UPDATE dispatch_runs SET build_over_at = NULL WHERE id = $1", [
            dump(second.id)
          ])
        end)
      end

    assert %{code: :unique_violation, constraint: "dispatch_runs_live_build_index"} =
             error.postgres

    assert index("dispatch_runs_live_build_index") =~
             "(workspace_id, source_collection_id, environment_arch, environment_ref) " <>
               "NULLS NOT DISTINCT"
  end

  test "a run with no machine spec builds for its dispatch's architecture, else the default machine type's",
       ctx do
    machine_type_fixture(arch: "arm64") |> make_default!()
    by_dispatch = collection_fixture(ctx.scope)
    by_default = collection_fixture(ctx.scope)
    from_dispatch = run!(ctx)
    from_default = run!(ctx)
    dispatch!(ctx, from_dispatch, spec(arch: "amd64"))
    dispatch!(ctx, from_default, nil)
    down!()

    build!(from_dispatch, ctx.pool, by_dispatch, at(ctx, 1), spec: nil)
    build!(from_default, ctx.pool, by_default, at(ctx, 1), spec: nil)
    record!(ctx, ctx.pool, by_dispatch, built: {image("a"), at(ctx, 1)})
    record!(ctx, ctx.pool, by_default, built: {image("b"), at(ctx, 1)})

    up!()

    assert %DispatchRun{environment_arch: "amd64"} = Repo.reload!(from_dispatch)
    assert %DispatchRun{environment_arch: "arm64"} = Repo.reload!(from_default)
    assert [%Record{arch: "amd64"}] = records(by_dispatch)
    assert [%Record{arch: "arm64"}] = records(by_default)
  end

  test "a group with no image is stale where a Rebuild marked a record during a live build",
       ctx do
    live = run!(ctx)
    waiting = run!(ctx)
    # The merged row is the one with the higher id: the mark is on the other.
    [marked, kept] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
    down!()

    build!(live, ctx.pool, ctx.collection, at(ctx, 2),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    build!(waiting, ctx.other_pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    record!(ctx, ctx.pool, ctx.collection, id: marked, stale_at: at(ctx, 3))
    record!(ctx, ctx.other_pool, ctx.collection, id: kept)

    up!()

    assert [%Record{id: ^kept, image: nil}] = records(ctx.collection)
    assert stale_at(kept) == at(ctx, 3)
  end

  test "the merged record keeps the newest failure after its build, and no lost ref", ctx do
    older = run!(ctx)
    newer = run!(ctx)
    down!()

    build!(older, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(newer, ctx.other_pool, ctx.collection, at(ctx, 2), spec: spec(arch: "amd64"))

    record!(ctx, ctx.pool, ctx.collection,
      built: {image("a"), at(ctx, 1)},
      failure_cause: "failed",
      failed_at: at(ctx, 4)
    )

    kept =
      record!(ctx, ctx.other_pool, ctx.collection,
        built: {image("b"), at(ctx, 2)},
        failure_cause: "lost",
        failed_at: at(ctx, 3),
        lost_ref: "env-1"
      )

    up!()

    image = image("b")
    failed_at = at(ctx, 4)

    assert [
             %Record{
               id: ^kept,
               image: ^image,
               failure_cause: :failed,
               failure_reason: nil,
               failed_at: ^failed_at,
               lost_ref: nil
             }
           ] = records(ctx.collection)
  end

  test "a failure before the merged record's build is left out; a group with no image keeps the newest failure",
       ctx do
    without_image = collection_fixture(ctx.scope)
    older = run!(ctx)
    newer = run!(ctx)
    first = run!(ctx)
    second = run!(ctx)
    # The merged row of the group with no image is the one with the higher id: the newest
    # failure is on the other.
    [failed, kept] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
    down!()

    build!(older, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(newer, ctx.other_pool, ctx.collection, at(ctx, 3), spec: spec(arch: "amd64"))

    # A build failed, then the pool of the other record built the image again.
    record!(ctx, ctx.pool, ctx.collection,
      built: {image("a"), at(ctx, 1)},
      failure_cause: "failed",
      failed_at: at(ctx, 2)
    )

    record!(ctx, ctx.other_pool, ctx.collection, built: {image("b"), at(ctx, 3)})

    build!(first, ctx.pool, without_image, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(second, ctx.other_pool, without_image, at(ctx, 2), spec: spec(arch: "amd64"))

    record!(ctx, ctx.pool, without_image,
      id: failed,
      failure_cause: "failed",
      failed_at: at(ctx, 4)
    )

    record!(ctx, ctx.other_pool, without_image,
      id: kept,
      failure_cause: "lost",
      failed_at: at(ctx, 3)
    )

    up!()

    image = image("b")
    failed_at = at(ctx, 4)

    assert [%Record{image: ^image, failure_cause: nil, failed_at: nil}] =
             records(ctx.collection)

    assert [%Record{id: ^kept, image: nil, failure_cause: :failed, failed_at: ^failed_at}] =
             records(without_image)
  end

  test "the records of one collection on two architectures stay apart", ctx do
    amd64 = run!(ctx)
    arm64 = run!(ctx)
    live = run!(ctx)
    down!()

    build!(amd64, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(arm64, ctx.other_pool, ctx.collection, at(ctx, 2), spec: spec(arch: "arm64"))
    # The amd64 record's pool now builds for arm64: the record's architecture is the one
    # of the run that built its image.
    build!(live, ctx.pool, ctx.collection, at(ctx, 3),
      spec: spec(arch: "arm64"),
      state: "claimed"
    )

    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)}, stale_at: at(ctx, 4))

    record!(ctx, ctx.other_pool, ctx.collection,
      built: {image("b"), at(ctx, 2)},
      stale_at: at(ctx, 5)
    )

    up!()

    {amd64_image, arm64_image} = {image("a"), image("b")}

    assert [
             %Record{id: amd64, arch: "amd64", image: ^amd64_image},
             %Record{id: arm64, arch: "arm64", image: ^arm64_image}
           ] = Enum.sort_by(records(ctx.collection), & &1.arch)

    assert {stale_at(amd64), stale_at(arm64)} == {at(ctx, 4), at(ctx, 5)}

    assert %DispatchRun{environment_arch: "arm64", build_over_at: nil} = Repo.reload!(live)
  end

  test "with no default machine type, the runs with no machine spec share one record and one live build",
       ctx do
    older = run!(ctx)
    newer = run!(ctx)
    first = run!(ctx)
    second = run!(ctx)
    Repo.query!("UPDATE machine_types SET is_default = false WHERE is_default")
    down!()

    build!(older, ctx.pool, ctx.collection, at(ctx, 1), spec: nil)
    build!(newer, ctx.other_pool, ctx.collection, at(ctx, 2), spec: nil)
    build!(first, ctx.pool, ctx.collection, at(ctx, 4), spec: nil, state: "claimed")
    build!(second, ctx.other_pool, ctx.collection, at(ctx, 5), spec: nil, state: "claimed")
    # A Rebuild after the newer build.
    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)}, stale_at: at(ctx, 3))
    record!(ctx, ctx.other_pool, ctx.collection, built: {image("b"), at(ctx, 2)})

    up!()

    image = image("b")
    assert [%Record{id: id, arch: nil, image: ^image}] = records(ctx.collection)
    assert stale_at(id) == at(ctx, 3)
    assert %DispatchRun{environment_arch: nil, build_over_at: nil} = Repo.reload!(first)

    assert %DispatchRun{environment_arch: nil, build_over_at: %DateTime{}} =
             Repo.reload!(second)

    # A missing architecture is one value in the live build index.
    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn ->
          Repo.query!("UPDATE dispatch_runs SET build_over_at = NULL WHERE id = $1", [
            dump(second.id)
          ])
        end)
      end

    assert %{code: :unique_violation, constraint: "dispatch_runs_live_build_index"} =
             error.postgres
  end

  test "a live build with no record gets one, for its architecture", ctx do
    live = run!(ctx)
    down!()

    build!(live, ctx.pool, ctx.collection, at(ctx, 1),
      spec: spec(arch: "arm64"),
      state: "claimed"
    )

    up!()

    organisation_id = ctx.scope.organisation.id
    workspace_id = ctx.scope.workspace.id

    assert [
             %Record{
               arch: "arm64",
               organisation_id: ^organisation_id,
               workspace_id: ^workspace_id,
               image: nil,
               failed_at: nil
             }
           ] = records(ctx.collection)
  end

  test "the records of one collection in two workspaces stay apart", ctx do
    other = in_other_workspace(ctx)
    here = run!(ctx)
    there = run!(other)
    down!()

    build!(here, ctx.pool, ctx.collection, at(ctx, 1), spec: spec(arch: "amd64"))
    build!(there, other.pool, ctx.collection, at(ctx, 2), spec: spec(arch: "amd64"))
    record!(ctx, ctx.pool, ctx.collection, built: {image("a"), at(ctx, 1)})
    record!(other, other.pool, ctx.collection, built: {image("b"), at(ctx, 2)})

    up!()

    {here_workspace, here_image} = {ctx.scope.workspace.id, image("a")}
    {there_workspace, there_image} = {other.scope.workspace.id, image("b")}

    assert [
             %Record{workspace_id: ^here_workspace, arch: "amd64", image: ^here_image},
             %Record{workspace_id: ^there_workspace, arch: "amd64", image: ^there_image}
           ] = records(ctx.collection)
  end

  test "live builds of one collection, architecture and ref in two workspaces both stay live",
       ctx do
    other = in_other_workspace(ctx)
    here = run!(ctx)
    there = run!(other)
    down!()

    build!(here, ctx.pool, ctx.collection, at(ctx, 1),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    build!(there, other.pool, ctx.collection, at(ctx, 2),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    up!()

    assert %DispatchRun{environment_arch: "amd64", build_over_at: nil} = Repo.reload!(here)
    assert %DispatchRun{environment_arch: "amd64", build_over_at: nil} = Repo.reload!(there)
  end

  test "a live build with no record gets one in the run's workspace, not the collection's",
       ctx do
    other = in_other_workspace(ctx)
    live = run!(other)
    down!()

    build!(live, other.pool, ctx.collection, at(ctx, 1),
      spec: spec(arch: "amd64"),
      state: "claimed"
    )

    up!()

    workspace_id = other.scope.workspace.id
    assert [%Record{workspace_id: ^workspace_id, arch: "amd64"}] = records(ctx.collection)
  end

  test "goes down only once no record exists and no run that is not a prebuild has a build",
       ctx do
    run = run!(ctx)
    id = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO environments (id, organisation_id, workspace_id, source_collection_id, " <>
        "arch, inserted_at, updated_at) VALUES ($1, $2, $3, $4, 'amd64', now(), now())",
      [
        dump(id),
        dump(ctx.scope.organisation.id),
        dump(ctx.scope.workspace.id),
        dump(ctx.collection.id)
      ]
    )

    refused = fn ->
      {version, migration, _name} = @migration

      # Inside the migration's transaction, which rolls back to its savepoint.
      error =
        assert_raise Postgrex.Error, fn ->
          Ecto.Migrator.down(Repo, version, migration, @options)
        end

      assert %{code: :check_violation, message: message} = error.postgres
      assert message =~ "Delete every environment record and clear the build of every run"
    end

    refused.()
    Repo.query!("DELETE FROM environments WHERE id = $1", [dump(id)])

    Repo.query!(
      "UPDATE dispatch_runs SET source_collection_id = $2, pool_id = $3, " <>
        "environment_ref = 'env-1', environment_ref_at = now(), environment_arch = 'amd64' " <>
        "WHERE id = $1",
      [dump(run.id), dump(ctx.collection.id), dump(ctx.pool.id)]
    )

    refused.()

    Repo.query!(
      "UPDATE dispatch_runs SET source_collection_id = NULL, pool_id = NULL, " <>
        "environment_ref = NULL, environment_ref_at = NULL, environment_arch = NULL " <>
        "WHERE id = $1",
      [dump(run.id)]
    )

    down!()
    up!()
  end
end

defmodule Apiary.Environments.RetiredImageMigrationTest do
  # The migration that clears the build of each retired environment record before the
  # held-run migration sets `built_ref` from `reported_ref`, run down and up again inside
  # the test's transaction, which rolls it all back: a retired record's image then serves
  # no run, whatever its collection's `environment_ref`, and a record that was not retired
  # keeps its image. It changes `environments` under every other test, so this is not
  # async. The rows are written in raw SQL, as the record's schema follows the table's
  # latest shape: before the held-run migration a record has `retired_at`, and before
  # `@arch` a `pool_id`.
  use Apiary.DataCase, async: false

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is kept from the output and shown
  # only when a test fails.
  @moduletag :capture_log
  # A run is given only an image under its organisation's place in the registry.
  @moduletag needs: [:factory, :registry]

  import Apiary.DispatchedRunsFixtures, only: [registry_image: 2]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Dispatches.{DispatchRun, Queued}
  alias Apiary.Environments
  alias Apiary.Environments.Record

  @forget {20_261_023_085_900, Apiary.Repo.Migrations.ForgetTheRetiredEnvironmentImages,
           "forget_the_retired_environment_images"}
  @hold {20_261_023_090_000, Apiary.Repo.Migrations.HoldRunsForTheirEnvironmentBuild,
         "hold_runs_for_their_environment_build"}
  @validate {20_261_023_090_100, Apiary.Repo.Migrations.ValidateTheHeldRunChecks,
             "validate_the_held_run_checks"}

  # The later migration that builds the environment image in the run that needs it. It
  # drops the index of the waiting prebuilds, which `@hold` drops again on its way down:
  # down first, up last.
  @build {20_261_205_100_000, Apiary.Repo.Migrations.BuildTheEnvironmentInTheRunThatNeedsIt,
          "build_the_environment_in_the_run_that_needs_it"}

  # The later migration that keeps the records per CPU architecture. Down, it gives the
  # records back their `pool_id`; up, it reads each record's architecture from the run
  # that built its image, and drops a record with no such run.
  @arch {20_261_206_100_000, Apiary.Repo.Migrations.KeepEnvironmentsPerArchitecture,
         "keep_environments_per_architecture"}

  defp image(ctx), do: registry_image(ctx.scope.organisation.id, String.duplicate("3b9d", 16))

  setup_all do
    for {version, migration, name} <- [@forget, @hold, @validate, @build, @arch],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, pool: pool_fixture(scope)}
  end

  @options [log: false, migration_lock: false]

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  # An ended prebuild of `collection` for the pool, written before the migrations go down:
  # the run `@arch` reads a record's architecture from, the seeded default machine
  # type's `amd64`.
  defp prebuild!(ctx, collection) do
    now = DateTime.utc_now()

    run =
      Repo.insert!(%DispatchRun{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        run_id: Ecto.UUID.generate(),
        step: DispatchRun.prebuild(),
        source_collection_id: collection.id,
        pool_id: ctx.pool.id,
        environment_ref: "env-1",
        environment_ref_at: now,
        queued_at: now,
        state: :ended,
        end_cause: :superseded
      })

    {:ok, _record} = Repo.transact(fn -> {:ok, Queued.insert!(run)} end)
    run
  end

  # A record of `collection` for the pool, as one kept before the held-run migration: an
  # image built for the collection's target from `env-1` by `run`, a failure after it,
  # and `retired_at` set or not.
  defp insert!(ctx, collection, run, retired?) do
    id = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO environments (id, organisation_id, workspace_id, pool_id, " <>
        "source_collection_id, queued_ref, queued_at, image, size, commit, built_at, " <>
        "reported_ref, built_target_system, built_target_path, built_queued_at, " <>
        "failure_cause, failed_at, retired_at, inserted_at, updated_at) " <>
        "VALUES ($1, $2, $3, $4, $5, 'env-1', now(), $6, 734003200, '9c1e4a7b', now(), " <>
        "'env-1', $7, $8, $10, 'lost', now(), $9, now(), now())",
      [
        Ecto.UUID.dump!(id),
        Ecto.UUID.dump!(ctx.scope.organisation.id),
        Ecto.UUID.dump!(ctx.scope.workspace.id),
        Ecto.UUID.dump!(ctx.pool.id),
        Ecto.UUID.dump!(collection.id),
        image(ctx),
        collection.target_system,
        collection.target_path,
        if(retired?, do: DateTime.utc_now()),
        run.environment_ref_at
      ]
    )

    id
  end

  defp target(collection), do: %{system: collection.target_system, path: collection.target_path}

  test "a retired record keeps no build, so its image serves no run of its environment_ref; another keeps its image",
       ctx do
    retired = collection_fixture(ctx.scope, target_path: "acme/retired")
    kept = collection_fixture(ctx.scope, target_path: "acme/kept")
    retired_run = prebuild!(ctx, retired)
    kept_run = prebuild!(ctx, kept)

    :ok = Apiary.EnvironmentStaleMark.back!()
    down!(@arch)
    down!(@build)
    down!(@validate)
    down!(@hold)
    down!(@forget)

    retired_id = insert!(ctx, retired, retired_run, true)
    kept_id = insert!(ctx, kept, kept_run, false)

    up!(@forget)
    up!(@hold)
    up!(@validate)
    up!(@build)
    up!(@arch)

    assert %Record{
             image: nil,
             size: nil,
             commit: nil,
             built_at: nil,
             reported_ref: nil,
             built_ref: nil,
             built_target_system: nil,
             built_target_path: nil,
             built_queued_at: nil,
             failure_cause: :lost,
             failed_at: %DateTime{}
           } = Repo.get!(Record, retired_id)

    image = image(ctx)

    assert %Record{image: ^image, reported_ref: "env-1", built_ref: "env-1"} =
             Repo.get!(Record, kept_id)

    # Both collections have `env-1`: only the record that was not retired serves a run.
    assert Environments.image_for("amd64", ctx.scope.workspace.id, target(retired)) == nil
    assert Environments.image_for("amd64", ctx.scope.workspace.id, target(kept)) == image(ctx)
  end

  test "once the held-run migration has run, up changes nothing", ctx do
    collection = collection_fixture(ctx.scope)
    id = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO environments (id, organisation_id, workspace_id, arch, " <>
        "source_collection_id, image, size, commit, built_at, reported_ref, built_ref, " <>
        "built_target_system, built_target_path, inserted_at, updated_at) " <>
        "VALUES ($1, $2, $3, 'amd64', $4, $5, 734003200, '9c1e4a7b', now(), 'env-1', " <>
        "'env-1', $6, $7, now(), now())",
      [
        Ecto.UUID.dump!(id),
        Ecto.UUID.dump!(ctx.scope.organisation.id),
        Ecto.UUID.dump!(ctx.scope.workspace.id),
        Ecto.UUID.dump!(collection.id),
        image(ctx),
        collection.target_system,
        collection.target_path
      ]
    )

    record = Repo.get!(Record, id)

    down!(@forget)
    up!(@forget)

    assert Repo.get!(Record, id) == record

    assert Environments.image_for("amd64", ctx.scope.workspace.id, target(collection)) ==
             image(ctx)
  end
end

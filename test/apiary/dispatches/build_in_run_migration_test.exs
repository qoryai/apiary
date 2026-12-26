defmodule Apiary.Dispatches.BuildInRunMigrationTest do
  # The migration that moves the build of an environment image into the run that needs
  # it, run down and up again inside the test's transaction, which rolls it all back: the
  # runs of the step `prebuild` it finds waiting, claimed or handed over end
  # `superseded`, with their dispatches, and the record of a waiting one is then ended by
  # the sweep of queued records, `cancelled`. It changes `dispatch_runs` under every
  # other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is kept from the output and shown
  # only when a test fails.
  @moduletag :capture_log

  # Each test makes a collection of an adapter, which the factory has.
  @moduletag needs: :factory

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Dispatches.{Dispatch, DispatchRun, Queued}
  alias Apiary.Runs.Run

  @migration {20_261_205_100_000, Apiary.Repo.Migrations.BuildTheEnvironmentInTheRunThatNeedsIt,
              "build_the_environment_in_the_run_that_needs_it"}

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
    %{scope: scope, pool: pool, key: key}
  end

  # An ended prebuild of a fresh collection for the pool, with its queued run record: the
  # one shape the migration's check takes, so it is made before the migration goes down.
  defp prebuild!(ctx) do
    now = DateTime.utc_now()

    run =
      Repo.insert!(%DispatchRun{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        run_id: Ecto.UUID.generate(),
        step: DispatchRun.prebuild(),
        source_collection_id: collection_fixture(ctx.scope).id,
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

  defp dispatch!(ctx, run, changes) do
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
    |> Ecto.Changeset.change(changes)
    |> Apiary.PublicId.Insert.insert!()
  end

  # Writes `run` back to `state`, as a node of the release before left it.
  defp live!(run, state) do
    Repo.query!(
      "UPDATE dispatch_runs SET state = $2, end_cause = NULL WHERE id = $1",
      [Ecto.UUID.dump!(run.id), state]
    )
  end

  defp down! do
    {version, migration, _name} = @migration
    assert :ok = Ecto.Migrator.down(Repo, version, migration, @options)
  end

  defp up! do
    {version, migration, _name} = @migration
    assert :ok = Ecto.Migrator.up(Repo, version, migration, @options)
  end

  test "goes down only once no run that is not a prebuild names a build", ctx do
    work_item = Apiary.WorkItemsFixtures.work_item_fixture(ctx.scope)
    {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)

    Repo.query!(
      "UPDATE dispatch_runs SET source_collection_id = $2, pool_id = $3, " <>
        "environment_ref = 'env-1', environment_ref_at = now() WHERE id = $1",
      [
        Ecto.UUID.dump!(run.id),
        Ecto.UUID.dump!(collection_fixture(ctx.scope).id),
        Ecto.UUID.dump!(ctx.pool.id)
      ]
    )

    {version, migration, _name} = @migration

    # Refused, inside the migration's transaction, which rolls back to its savepoint.
    error =
      assert_raise Postgrex.Error, fn ->
        Ecto.Migrator.down(Repo, version, migration, @options)
      end

    assert %{code: :check_violation, message: message} = error.postgres
    assert message =~ "Clear the build of every run that is not a prebuild"

    Repo.query!(
      "UPDATE dispatch_runs SET source_collection_id = NULL, pool_id = NULL, " <>
        "environment_ref = NULL, environment_ref_at = NULL WHERE id = $1",
      [Ecto.UUID.dump!(run.id)]
    )

    down!()
    up!()
  end

  test "the live prebuilds end superseded with their dispatches, and a waiting one's record is then cancelled",
       ctx do
    waiting = prebuild!(ctx)
    claimed = prebuild!(ctx)
    lapsed = prebuild!(ctx)
    handed = prebuild!(ctx)
    ended = prebuild!(ctx)
    claimed_dispatch = dispatch!(ctx, claimed, [])
    now = DateTime.utc_now()
    # Stale at its lease's end or after.
    lapsed_dispatch = dispatch!(ctx, lapsed, stale_at: DateTime.add(now, 600, :second))
    handed_dispatch = dispatch!(ctx, handed, dispatched_at: now, handed_over_at: now)

    down!()
    live!(waiting, "waiting")
    live!(claimed, "claimed")
    live!(lapsed, "claimed")
    live!(handed, "handed_over")
    up!()

    for run <- [waiting, claimed, lapsed, handed, ended] do
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)
    end

    assert %Dispatch{end_cause: :superseded, ended_at: %DateTime{}} =
             Repo.reload!(claimed_dispatch)

    assert %Dispatch{end_cause: :superseded, ended_at: %DateTime{}} =
             Repo.reload!(handed_dispatch)

    # A stale dispatch, whose lease lapsed, ends with its run.
    assert %Dispatch{end_cause: :run_ended, ended_at: %DateTime{}} =
             Repo.reload!(lapsed_dispatch)

    # The sweep of queued records ends the waiting one's record as any run of the queue
    # ended superseded before its handover.
    _swept = Queued.sweep(DateTime.utc_now())

    assert %Run{state: "cancelled", reason: "superseded"} =
             Repo.one!(from r in Run, where: r.dispatch_run_id == ^waiting.id)
  end
end

defmodule Apiary.Repo.Migrations.BuildTheEnvironmentInTheRunThatNeedsIt do
  use Ecto.Migration

  # A run of the queue that builds its target's environment image itself, in place of a
  # separate run for the step `prebuild` (`Apiary.Dispatches.DispatchRun`):
  #
  # - Every run of the step `prebuild` that has not ended ends `superseded`, and so does
  #   each of its dispatches not ended yet, a stale one `run_ended`. Its run record ends
  #   as any run of the queue ended `superseded` does: a queued one by the lost-run
  #   check's sweep (`Apiary.Dispatches.Queued.sweep/1`), `cancelled`; one its claim
  #   registered, lost at its `attach_by`; one that started, by its exit or its backstop.
  #   No claim takes a prebuild any more, and the next run of each target builds its
  #   image.
  # - `dispatch_runs_step_shape_check`: a run of the step `prebuild` has ended. A run that
  #   is not a prebuild may now name the collection whose environment it builds
  #   (`source_collection_id`), the node pool it builds it for (`pool_id`) and the
  #   collection's `environment_ref` it builds (`environment_ref`, 1 to 200 characters),
  #   all three or none. `dispatch_runs_environment_ref_at_check` already ties
  #   `environment_ref_at` to `environment_ref`.
  # - `dispatch_runs_waiting_prebuild_ref_index`, one waiting prebuild per collection, pool
  #   and `environment_ref`, goes; `dispatch_runs_live_build_index` holds one run claimed
  #   or handed over whose build is not over that builds a collection's `environment_ref`
  #   for a pool.
  # - `dispatch_runs.build_over_at`: when the run that builds stored its first
  #   `dev.qory.run.built` or `dev.qory.session.started` event (`Apiary.Runs.Ingest`), or
  #   none. Its build is over then, though the run goes on.
  # - `environments.stale_at`: when a member's Rebuild asked for a new build of the
  #   record's image (`Apiary.Environments.rebuild/2`), or none.
  # - `runs.registry_build_credential_sha256`: the SHA-256 of the second registry
  #   credential of a run that builds, the one that may push
  #   (`Apiary.Registry.Credential`), 32 bytes or none, as `registry_credential_sha256` is.
  #
  # The old shape check is dropped first, which holds `dispatch_runs` until the migration
  # commits, so no prebuild changes between the end of the live ones and the new check.
  # The new check is added NOT VALID and validated in the same migration. Rolled back,
  # the old shape and index come back, and the rollback raises an error while a run that
  # is not a prebuild names a build; the prebuilds it ended stay ended. The rollback also
  # drops `environments.stale_at`, so an image a Rebuild marked stale is served again, and
  # `dispatch_runs.build_over_at`.
  @old_prebuild_shape "step = 'prebuild' AND work_item_id IS NULL AND take_in IS NULL AND " <>
                        "attempt IS NULL AND of IS NULL AND source_collection_id IS NOT NULL AND " <>
                        "pool_id IS NOT NULL AND environment_ref IS NOT NULL AND " <>
                        "char_length(environment_ref) BETWEEN 1 AND 200"
  @prebuild_shape "#{@old_prebuild_shape} AND state = 'ended'"
  @run_of_work_item "step <> 'prebuild' AND work_item_id IS NOT NULL AND take_in IS NOT NULL AND " <>
                      "attempt IS NOT NULL AND of IS NOT NULL"
  @no_build "source_collection_id IS NULL AND pool_id IS NULL AND environment_ref IS NULL"
  @build "source_collection_id IS NOT NULL AND pool_id IS NOT NULL AND " <>
           "environment_ref IS NOT NULL AND char_length(environment_ref) BETWEEN 1 AND 200"

  @live_build "step <> 'prebuild' AND state IN ('claimed', 'handed_over') AND " <>
                "build_over_at IS NULL"

  def up do
    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

    execute """
    UPDATE dispatches
    SET ended_at = now(),
      end_cause = CASE WHEN stale_at IS NULL THEN 'superseded' ELSE 'run_ended' END,
      updated_at = now()
    WHERE ended_at IS NULL AND dispatch_run_id IN (
      SELECT id FROM dispatch_runs WHERE step = 'prebuild' AND state <> 'ended')
    """

    execute """
    UPDATE dispatch_runs SET state = 'ended', end_cause = 'superseded', updated_at = now()
    WHERE step = 'prebuild' AND state <> 'ended'
    """

    drop index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
           name: :dispatch_runs_waiting_prebuild_ref_index
         )

    alter table(:dispatch_runs) do
      add :build_over_at, :utc_datetime_usec
    end

    create unique_index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
             where: @live_build,
             name: :dispatch_runs_live_build_index
           )

    alter table(:environments) do
      add :stale_at, :utc_datetime_usec
    end

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_step_shape_check CHECK (
      (#{@prebuild_shape}) OR
      (#{@run_of_work_item} AND ((#{@no_build}) OR (#{@build})))
    ) NOT VALID
    """

    execute "ALTER TABLE dispatch_runs VALIDATE CONSTRAINT dispatch_runs_step_shape_check"

    alter table(:runs) do
      add :registry_build_credential_sha256, :binary
    end

    create constraint(:runs, :runs_registry_build_credential_sha256_check,
             check:
               "registry_build_credential_sha256 IS NULL OR " <>
                 "octet_length(registry_build_credential_sha256) = 32"
           )
  end

  def down do
    execute """
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM dispatch_runs WHERE step <> 'prebuild' AND environment_ref IS NOT NULL
      ) THEN
        RAISE EXCEPTION 'Clear the build of every run that is not a prebuild, then roll back again: the shape before this migration refuses it'
          USING ERRCODE = 'check_violation';
      END IF;
    END
    $$
    """

    drop constraint(:runs, :runs_registry_build_credential_sha256_check)

    alter table(:environments) do
      remove :stale_at
    end

    drop index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
           name: :dispatch_runs_live_build_index
         )

    alter table(:dispatch_runs) do
      remove :build_over_at
    end

    create unique_index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
             where: "step = 'prebuild' AND state = 'waiting'",
             name: :dispatch_runs_waiting_prebuild_ref_index
           )

    alter table(:runs) do
      remove :registry_build_credential_sha256
    end

    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_step_shape_check CHECK (
      (#{@old_prebuild_shape}) OR (#{@run_of_work_item} AND #{@no_build})
    )
    """
  end
end

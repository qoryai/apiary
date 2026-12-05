defmodule Apiary.Repo.Migrations.BuildTheEnvironmentInTheRunThatNeedsIt do
  use Ecto.Migration

  # A run of the queue that builds its target's environment image itself, in place of a
  # separate run for the step `prebuild` (`Apiary.Dispatches.DispatchRun`):
  #
  # - `dispatch_runs_step_shape_check`: a run that is not a prebuild may now name the
  #   collection whose environment it builds (`source_collection_id`), the node pool it
  #   builds it for (`pool_id`) and the collection's `environment_ref` it builds
  #   (`environment_ref`, 1 to 200 characters), all three or none. A prebuild keeps the
  #   shape it had. `dispatch_runs_environment_ref_at_check` already ties
  #   `environment_ref_at` to `environment_ref`.
  # - `runs.registry_build_credential_sha256`: the SHA-256 of the second registry
  #   credential of such a run, the one that may push (`Apiary.Registry.Credential`), 32
  #   bytes or none, as `registry_credential_sha256` is.
  #
  # The new shape check is looser than the old one, so every row passes it: it is added
  # NOT VALID and validated in the same migration. Rolled back, the old shape comes back,
  # and the roll back raises an error while a run that is not a prebuild names a build.
  @prebuild_shape "step = 'prebuild' AND work_item_id IS NULL AND take_in IS NULL AND " <>
                    "attempt IS NULL AND of IS NULL AND source_collection_id IS NOT NULL AND " <>
                    "pool_id IS NOT NULL AND environment_ref IS NOT NULL AND " <>
                    "char_length(environment_ref) BETWEEN 1 AND 200"
  @run_of_work_item "step <> 'prebuild' AND work_item_id IS NOT NULL AND take_in IS NOT NULL AND " <>
                      "attempt IS NOT NULL AND of IS NOT NULL"
  @no_build "source_collection_id IS NULL AND pool_id IS NULL AND environment_ref IS NULL"
  @build "source_collection_id IS NOT NULL AND pool_id IS NOT NULL AND " <>
           "char_length(environment_ref) BETWEEN 1 AND 200"

  def up do
    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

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

    alter table(:runs) do
      remove :registry_build_credential_sha256
    end

    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_step_shape_check CHECK (
      (#{@prebuild_shape}) OR (#{@run_of_work_item} AND #{@no_build})
    )
    """
  end
end

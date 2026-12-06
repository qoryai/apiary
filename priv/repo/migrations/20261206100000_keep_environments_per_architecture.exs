defmodule Apiary.Repo.Migrations.KeepEnvironmentsPerArchitecture do
  use Ecto.Migration

  # The environment records and the runs held on a build are kept per workspace,
  # collection and CPU architecture, not per node pool and collection
  # (`Apiary.Environments`): the node pools of one architecture share a target's
  # environment image in a workspace, and each architecture builds its image. A record
  # keeps the workspace it has, which its pool's place matched; a run, the run's.
  #
  # 1. `dispatch_runs.environment_arch`, `amd64`, `arm64` or none: the architecture a
  #    run that builds builds for, which its claim writes with the build
  #    (`Apiary.Dispatches.DispatchRun.arch/2`). It is set on every run that is not a
  #    prebuild and has a build, as its claim read it: the run's machine spec's `arch`,
  #    else the spec of its dispatch handed over, or else of its newest dispatch, which a
  #    claim on a pool with offers wrote from the spec it answered, else the default
  #    machine type's.
  # 2. `dispatch_runs_step_shape_check`: a run with no build has no `environment_arch`.
  #    Added NOT VALID, then validated.
  # 3. Where two or more live builds have one workspace, collection, architecture and
  #    `environment_ref`, the build that took its ref first stays live, and the others'
  #    builds are over (`build_over_at`): they go on building and pushing, and
  #    `Apiary.Dispatches.Built` still records their report.
  # 4. `environments.arch`, with the same values, read as in 1. from the run that built
  #    the record's image: the run of the record's collection and pool whose
  #    `environment_ref_at` is the record's `built_queued_at`; for a record with no
  #    image, the newest run of its collection and pool.
  # 5. A record with no such run is deleted: the next run of its target on that
  #    architecture builds again.
  # 6. The records of one workspace, collection and architecture are merged into one
  #    row. The build is the one that took its ref last (`built_queued_at`, then
  #    `built_at`, then the highest id), and that row stays. `stale_at` is the latest one
  #    later than that build's `built_queued_at`, as `Apiary.Environments.record_build/4`
  #    keeps one; for a group with no image, the latest one. The failure is the newest
  #    one (`failed_at`) later than that build's `built_at`, as a good build after a
  #    failure leaves the failure out; for a group with no image, the newest one.
  #    `lost_ref` is cleared, so the next loss is a first loss. Then a record is made, in
  #    the run's workspace, for each live build that has none, as
  #    `Apiary.Environments.make_record/2` makes one, so its end can record a failure.
  # 7. `environments.pool_id`, its two indexes and its trigger `pool_place_matches` go.
  #    `environments_source_collection_id_arch_workspace_id_index` keeps one record per
  #    collection, architecture and workspace, in the order the records are locked
  #    (`Apiary.Dispatches.Slots`), and `dispatch_runs_live_build_index` one live build
  #    per workspace, collection, architecture and `environment_ref`, both with a missing
  #    architecture one value (`NULLS NOT DISTINCT`, Postgres 15 or later). The live
  #    build index takes only runs with an `environment_ref`, so the runs that build
  #    nothing, whose three columns are all missing, never count as one key.
  #
  # Rolled back, the rollback raises an error while an environment record exists, or a
  # run that is not a prebuild has a build: a record cannot get its pool back. With
  # neither, it brings back the old indexes, `environments.pool_id` with its key and its
  # trigger as `20261024100000_keep_a_pool_and_a_gateway_at_the_instance` left them, and
  # the shape check. The rows the merge deleted do not come back.
  @arches "('amd64', 'arm64')"

  @run_of_work_item "step <> 'prebuild' AND work_item_id IS NOT NULL AND take_in IS NOT NULL AND " <>
                      "attempt IS NOT NULL AND of IS NOT NULL"
  @prebuild_shape "step = 'prebuild' AND work_item_id IS NULL AND take_in IS NULL AND " <>
                    "attempt IS NULL AND of IS NULL AND source_collection_id IS NOT NULL AND " <>
                    "pool_id IS NOT NULL AND environment_ref IS NOT NULL AND " <>
                    "char_length(environment_ref) BETWEEN 1 AND 200 AND state = 'ended'"
  @old_no_build "source_collection_id IS NULL AND pool_id IS NULL AND environment_ref IS NULL"
  @no_build "#{@old_no_build} AND environment_arch IS NULL"
  @build "source_collection_id IS NOT NULL AND pool_id IS NOT NULL AND " <>
           "environment_ref IS NOT NULL AND char_length(environment_ref) BETWEEN 1 AND 200"

  @live_build "step <> 'prebuild' AND state IN ('claimed', 'handed_over') AND " <>
                "build_over_at IS NULL"

  # The architecture of the run of the queue `r` as its claim read it (1.).
  @run_arch """
  coalesce(
    r.machine_spec->>'arch',
    (SELECT d.machine_spec->>'arch' FROM dispatches AS d WHERE d.dispatch_run_id = r.id
      ORDER BY d.handed_over_at IS NULL, d.claimed_at DESC, d.id DESC LIMIT 1),
    (SELECT t.arch FROM machine_types AS t WHERE t.is_default)
  )
  """

  def up do
    # 1.
    alter table(:dispatch_runs) do
      add :environment_arch, :text
    end

    execute """
    UPDATE dispatch_runs AS r SET environment_arch = #{@run_arch}
    WHERE r.step <> 'prebuild' AND r.environment_ref IS NOT NULL
    """

    create constraint(:dispatch_runs, :dispatch_runs_environment_arch_check,
             check: "environment_arch IS NULL OR environment_arch IN #{@arches}"
           )

    # 2.
    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_step_shape_check CHECK (
      (#{@prebuild_shape}) OR
      (#{@run_of_work_item} AND ((#{@no_build}) OR (#{@build})))
    ) NOT VALID
    """

    execute "ALTER TABLE dispatch_runs VALIDATE CONSTRAINT dispatch_runs_step_shape_check"

    # 3.
    execute """
    UPDATE dispatch_runs AS r SET build_over_at = now(), updated_at = now()
    FROM (
      SELECT id, row_number() OVER (
        PARTITION BY workspace_id, source_collection_id, environment_arch, environment_ref
        ORDER BY environment_ref_at, id
      ) AS n
      FROM dispatch_runs
      WHERE #{@live_build} AND environment_ref IS NOT NULL
    ) AS l
    WHERE r.id = l.id AND l.n > 1
    """

    # 4.
    alter table(:environments) do
      add :arch, :text
    end

    create constraint(:environments, :environments_arch_check,
             check: "arch IS NULL OR arch IN #{@arches}"
           )

    execute """
    CREATE TEMPORARY TABLE environment_arches AS
    SELECT e.id AS record_id, a.arch
    FROM environments AS e
    CROSS JOIN LATERAL (
      SELECT #{@run_arch} AS arch
      FROM dispatch_runs AS r
      WHERE r.source_collection_id = e.source_collection_id AND r.pool_id = e.pool_id
        AND (e.image IS NULL OR r.environment_ref_at = e.built_queued_at)
      ORDER BY r.environment_ref_at DESC NULLS LAST, r.queued_at DESC, r.id DESC
      LIMIT 1
    ) AS a
    """

    execute """
    UPDATE environments AS e SET arch = a.arch
    FROM environment_arches AS a WHERE e.id = a.record_id
    """

    # 5.
    execute """
    DELETE FROM environments AS e
    WHERE NOT EXISTS (SELECT 1 FROM environment_arches AS a WHERE a.record_id = e.id)
    """

    execute "DROP TABLE environment_arches"

    # 6.
    execute """
    CREATE TEMPORARY TABLE environment_groups AS
    SELECT w.id,
      CASE WHEN w.image IS NULL THEN s.latest ELSE s.after_build END AS stale_at,
      f.failure_cause, f.failure_reason, f.failed_at
    FROM (
      SELECT DISTINCT ON (workspace_id, source_collection_id, arch) *
      FROM environments
      ORDER BY workspace_id, source_collection_id, arch, built_queued_at DESC NULLS LAST,
        built_at DESC NULLS LAST, id DESC
    ) AS w
    CROSS JOIN LATERAL (
      SELECT max(o.stale_at) AS latest,
        max(o.stale_at) FILTER (WHERE o.stale_at > w.built_queued_at) AS after_build
      FROM environments AS o
      WHERE o.workspace_id = w.workspace_id AND o.source_collection_id = w.source_collection_id
        AND o.arch IS NOT DISTINCT FROM w.arch
    ) AS s
    LEFT JOIN LATERAL (
      SELECT o.failure_cause, o.failure_reason, o.failed_at
      FROM environments AS o
      WHERE o.workspace_id = w.workspace_id AND o.source_collection_id = w.source_collection_id
        AND o.arch IS NOT DISTINCT FROM w.arch
        AND o.failed_at IS NOT NULL AND (w.built_at IS NULL OR o.failed_at > w.built_at)
      ORDER BY o.failed_at DESC, o.id DESC
      LIMIT 1
    ) AS f ON true
    """

    execute """
    DELETE FROM environments AS e
    WHERE NOT EXISTS (SELECT 1 FROM environment_groups AS g WHERE g.id = e.id)
    """

    execute """
    UPDATE environments AS e
    SET stale_at = g.stale_at, failure_cause = g.failure_cause,
      failure_reason = g.failure_reason, failed_at = g.failed_at, lost_ref = NULL,
      updated_at = now()
    FROM environment_groups AS g WHERE e.id = g.id
    """

    execute "DROP TABLE environment_groups"

    # A live build's pool may keep the record of its collection for the other
    # architecture: the index of one record per pool and collection goes first.
    drop index(:environments, [:pool_id, :source_collection_id])

    execute """
    INSERT INTO environments
      (id, organisation_id, workspace_id, pool_id, source_collection_id, arch,
       inserted_at, updated_at)
    SELECT DISTINCT ON (r.workspace_id, r.source_collection_id, r.environment_arch)
      gen_random_uuid(), r.organisation_id, r.workspace_id, r.pool_id,
      r.source_collection_id, r.environment_arch, now(), now()
    FROM dispatch_runs AS r
    WHERE #{@live_build} AND r.environment_ref IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM environments AS e
        WHERE e.workspace_id = r.workspace_id AND e.source_collection_id = r.source_collection_id
          AND e.arch IS NOT DISTINCT FROM r.environment_arch
      )
    ORDER BY r.workspace_id, r.source_collection_id, r.environment_arch, r.environment_ref_at,
      r.id
    """

    # 7.
    drop index(:environments, [:source_collection_id])
    execute "DROP TRIGGER environments_pool_place_matches ON environments"
    execute "ALTER TABLE environments DROP CONSTRAINT environments_pool_id_fkey"

    alter table(:environments) do
      remove :pool_id
    end

    execute """
    CREATE UNIQUE INDEX environments_source_collection_id_arch_workspace_id_index
    ON environments (source_collection_id, arch, workspace_id) NULLS NOT DISTINCT
    """

    drop index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
           name: :dispatch_runs_live_build_index
         )

    execute """
    CREATE UNIQUE INDEX dispatch_runs_live_build_index
    ON dispatch_runs (workspace_id, source_collection_id, environment_arch, environment_ref)
      NULLS NOT DISTINCT
    WHERE #{@live_build} AND environment_ref IS NOT NULL
    """
  end

  def down do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM environments) OR EXISTS (
        SELECT 1 FROM dispatch_runs WHERE step <> 'prebuild' AND environment_ref IS NOT NULL
      ) THEN
        RAISE EXCEPTION 'Delete every environment record and clear the build of every run that is not a prebuild, then roll back again: a record cannot get its node pool back'
          USING ERRCODE = 'check_violation';
      END IF;
    END
    $$
    """

    execute "DROP INDEX dispatch_runs_live_build_index"

    create unique_index(:dispatch_runs, [:source_collection_id, :pool_id, :environment_ref],
             where: @live_build,
             name: :dispatch_runs_live_build_index
           )

    execute "DROP INDEX environments_source_collection_id_arch_workspace_id_index"

    alter table(:environments) do
      add :pool_id, :binary_id, null: false
    end

    # The key comes back NOT VALID by design, as 20261024100000 adds it: the table is
    # empty here, and the key checks every row written after.
    execute """
    ALTER TABLE environments ADD CONSTRAINT environments_pool_id_fkey
      FOREIGN KEY (pool_id) REFERENCES nodes (id) NOT VALID
    """

    execute """
    CREATE TRIGGER environments_pool_place_matches
    BEFORE INSERT OR UPDATE ON environments
    FOR EACH ROW EXECUTE FUNCTION pool_place_matches('pool_id')
    """

    create unique_index(:environments, [:pool_id, :source_collection_id])
    create index(:environments, [:source_collection_id])

    drop constraint(:environments, :environments_arch_check)

    alter table(:environments) do
      remove :arch
    end

    execute "ALTER TABLE dispatch_runs DROP CONSTRAINT dispatch_runs_step_shape_check"

    execute """
    ALTER TABLE dispatch_runs ADD CONSTRAINT dispatch_runs_step_shape_check CHECK (
      (#{@prebuild_shape}) OR
      (#{@run_of_work_item} AND ((#{@old_no_build}) OR (#{@build})))
    )
    """

    drop constraint(:dispatch_runs, :dispatch_runs_environment_arch_check)

    alter table(:dispatch_runs) do
      remove :environment_arch
    end
  end
end

defmodule Apiary.Repo.Migrations.ClearTheTargetsAndEndTheExtraLiveGrants do
  use Ecto.Migration

  # Deletes the data that later migrations fail on: 20261121160000 allows one live grant
  # per connection; 20261122090000 adds columns to `targets` that are NOT NULL with no
  # default, and needs a collection ref on every row with a target system; and
  # 20261128093700 adds a column to `run_pushed_commits` that is NOT NULL with no default.
  #
  # - `targets`: every row is deleted. Its foreign keys delete the target's settings with
  #   it (`model_choices`, `model_choice_fallbacks`, `policy_rules`, `run_configurations`,
  #   `composed_run_configurations`, `stacks`, `target_pins`, `time_limits` and
  #   `variables`), and set to NULL `target_id` of `runs`, `run_target_writes` and
  #   `session_records`, and `stack_id` of `run_harnesses` for a target's stack. A run
  #   keeps `target_system` and `target_path`.
  # - `source_collections`, `source_items` and `work_items`: `target_system` and
  #   `target_path` are set to NULL, and `target_collection_external_ref` too where the
  #   column exists.
  # - `adapter_grants`: in each connection, every live grant except the newest (the latest
  #   `granted_at`, then `inserted_at`, then the greatest `id`) ends with the reason
  #   `adapter_reported`, the reason for a grant whose connection stays. As a grant end
  #   does (`Apiary.Adapters.Grants.end_grant/2`), the live collections of the grant end
  #   as `disconnected`, and its rule (`grant_rules`) is deleted. Unlike a grant end, no
  #   feed entry, audit entry or broadcast is written, and the adapter is not told.
  # - `run_pushed_commits`: every row is deleted.
  #
  # Ecto runs this migration late on a database that already has 20261122090000 (a
  # release migrates with `all: true`). There, deleting a target also deletes its
  # findings (`findings`, `finding_bases`, `finding_events`) and sets
  # `artifact_versions.delivery_target_id` to NULL.
  #
  # After the upgrade, set the targets of each workspace again, with their variables,
  # policy rules, model choices, stacks, time limits, run configurations and pins.
  def up do
    execute "DELETE FROM targets"
    execute "DELETE FROM run_pushed_commits"

    for table <- ~w(source_collections source_items work_items) do
      execute "UPDATE #{table} SET target_system = NULL, target_path = NULL " <>
                "WHERE target_system IS NOT NULL OR target_path IS NOT NULL"

      # The column comes with 20261122090000: present only on a late run.
      execute """
      DO $$
      BEGIN
        IF EXISTS (
          SELECT 1 FROM information_schema.columns
          WHERE table_schema = current_schema() AND table_name = '#{table}'
            AND column_name = 'target_collection_external_ref'
        ) THEN
          UPDATE #{table} SET target_collection_external_ref = NULL
          WHERE target_collection_external_ref IS NOT NULL;
        END IF;
      END
      $$
      """
    end

    # One statement: once ended, these grants are like any grant that ended before.
    execute """
    WITH extra AS (
      SELECT id FROM (
        SELECT id, row_number() OVER (
          PARTITION BY connection_id ORDER BY granted_at DESC, inserted_at DESC, id DESC
        ) AS rank
        FROM adapter_grants
        WHERE ended_at IS NULL
      ) AS live
      WHERE rank > 1
    ),
    ended AS (
      UPDATE adapter_grants AS g
      SET state = 'ended', ended_at = now(), ended_reason = 'adapter_reported',
          updated_at = now()
      FROM extra
      WHERE g.id = extra.id
      RETURNING g.id, g.connection_id
    ),
    collections AS (
      UPDATE source_collections AS c
      SET ended_at = now(), ended_reason = 'disconnected', updated_at = now()
      FROM ended
      WHERE c.grant_id = ended.id AND c.connection_id = ended.connection_id
        AND c.ended_at IS NULL
    )
    DELETE FROM grant_rules AS r USING ended WHERE r.grant_id = ended.id
    """
  end

  # Rolled back, nothing changes: the deleted rows and the ended grants cannot come back.
  def down, do: :ok
end

defmodule Apiary.Repo.Migrations.FillTheTargetOfEachRunOfTheQueue do
  use Ecto.Migration

  # Fills `dispatch_runs.target_id` (20261224120400). Each run of a work item with a
  # target gets that target: the row of the run's workspace with the work item's target
  # adapter (`target_adapter_id`, else the work item's adapter) and collection ref. Where
  # the workspace has no such row, the migration first inserts it with the work item's
  # address, as a claim would (`Apiary.Runs.Target.insert_new/4`).
  #
  # `dispatch_runs` may be large, so the runs are filled in batches of 1,000 by id, each
  # batch committed alone: outside a transaction and without the migration lock, so a
  # batch locks only its rows. A batch fills only a run with no target, and the insert
  # skips a target that exists, so a second instance that runs it at the same time
  # changes nothing twice. Down changes nothing: rolling back 20261224120400 drops the
  # column; the inserted targets stay.
  @disable_ddl_transaction true
  @disable_migration_lock true

  @batch 1_000

  def up do
    # The insert reads every run in one statement: no time limit, as a migration's
    # `execute` has none.
    repo().query!(
      """
      INSERT INTO targets (id, organisation_id, workspace_id, adapter_id,
        collection_external_ref, system, path, first_seen_at, inserted_at, updated_at)
      SELECT DISTINCT ON (d.workspace_id, COALESCE(w.target_adapter_id, w.adapter_id),
          w.target_collection_external_ref)
        gen_random_uuid(), d.organisation_id, d.workspace_id,
        COALESCE(w.target_adapter_id, w.adapter_id), w.target_collection_external_ref,
        w.target_system, w.target_path, now(), now(), now()
      FROM dispatch_runs d
      JOIN work_items w ON w.id = d.work_item_id
      WHERE w.target_collection_external_ref IS NOT NULL AND d.workspace_id IS NOT NULL
      ON CONFLICT (workspace_id, adapter_id, collection_external_ref) DO NOTHING
      """,
      [],
      timeout: :infinity
    )

    fill(<<0::128>>)
  end

  def down, do: :ok

  # Fills the batch of runs after the id `after_id`, then the batch after the batch's last
  # id, until a batch is empty.
  defp fill(after_id) do
    %{rows: [[last_id]]} =
      repo().query!(
        """
        WITH batch AS (
          SELECT id FROM dispatch_runs WHERE id > $1 ORDER BY id LIMIT $2
        ), filled AS (
          UPDATE dispatch_runs d SET target_id = t.id
          FROM batch b, work_items w, targets t
          WHERE d.id = b.id AND d.target_id IS NULL
            AND w.id = d.work_item_id
            AND t.workspace_id = d.workspace_id
            AND t.adapter_id = COALESCE(w.target_adapter_id, w.adapter_id)
            AND t.collection_external_ref = w.target_collection_external_ref
        )
        SELECT (SELECT id FROM batch ORDER BY id DESC LIMIT 1)
        """,
        [after_id, @batch]
      )

    if last_id, do: fill(last_id), else: :ok
  end
end

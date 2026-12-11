defmodule Apiary.Repo.Migrations.DropAWorkItemSProcessVersion do
  use Ecto.Migration

  # A work item runs under its workspace's current process version, so it keeps none: an
  # open work item follows the current version from its next run on, with its stage, its
  # place, its approvals and its outputs as they are. Its place is an index, so it keeps
  # the workflow at that place in the version it leaves, "" past the sequence's end
  # (Apiary.Stages.Place). A run keeps the version it ran under
  # (`dispatch_runs.process_version_id`). Down adds the column again, with the workspace's
  # current version on each work item in a stage.
  def up do
    alter table(:work_items) do
      add :stage_workflow, :text
    end

    flush()

    execute("""
    UPDATE work_items AS w
    SET stage_workflow = COALESCE(
      CASE
        WHEN entry.it ? 'loop' THEN entry.it #>> ARRAY['loop', 'body', w.loop_entry::text, 'workflow']
        ELSE entry.it ->> 'workflow'
      END, '')
    FROM work_items AS placed
    JOIN process_versions AS v ON v.id = placed.process_version_id
    CROSS JOIN LATERAL jsonb_array_elements(v.document -> 'stages') AS stage(it)
    LEFT JOIN LATERAL (SELECT stage.it -> 'sequence' -> placed.stage_entry) AS entry(it) ON true
    WHERE w.id = placed.id AND stage.it ->> 'id' = placed.stage_id
      AND placed.stage_entry IS NOT NULL
    """)

    drop index(:work_items, [:process_version_id])

    alter table(:work_items) do
      remove :process_version_id
    end
  end

  def down do
    alter table(:work_items) do
      add :process_version_id,
          references(:process_versions, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:work_items, [:process_version_id])

    alter table(:work_items) do
      remove :stage_workflow
    end

    execute("""
    UPDATE work_items AS w
    SET process_version_id = v.id
    FROM process_versions AS v
    WHERE v.workspace_id = w.workspace_id AND v.status = 'current'
      AND w.stage_id IS NOT NULL
    """)
  end
end

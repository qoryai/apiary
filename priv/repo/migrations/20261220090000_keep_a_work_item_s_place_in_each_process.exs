defmodule Apiary.Repo.Migrations.KeepAWorkItemSPlaceInEachProcess do
  use Ecto.Migration

  # `work_item_processes`: where a work item is in one process of its workspace's process
  # file (`Apiary.WorkItems.WorkItemProcess`), one row per process. `process_id` is the
  # process's id (`Apiary.Processes.process_id/2`), and the stage columns are those of
  # `work_items`, with their bounds: the stage, its state, the round, the entries and the
  # loop rounds, the workflow at the place and when the stage was entered.
  #
  # `work_item_id` may be NULL, for a process with no work item, so its key to
  # `work_items` matches only where it is set; a row goes with its work item, and its
  # `workspace_id` follows the work item to another workspace. One row per work item and
  # process (`work_item_processes_work_item_id_process_id_index`).
  #
  # Each work item in a stage gets the row of the process it is in. In a `qory.process/v2`
  # current version, that is the process that has its stage, and a work item in a stage
  # that no process has gets none. Otherwise it is the workspace's one process, whose id is
  # `pr_` and the first 50 bits of the SHA-256 of the workspace's id in Crockford base32,
  # so a v1 work item in a stage always gets a row. A work item in no stage gets none. Down
  # drops the table.
  @process_id "^pr_[0-9a-hjkmnp-tv-z]{10}$"
  @stage_id "^st_[0-9a-hjkmnp-tv-z]{10}$"
  @states ~w(running waiting_inputs waiting_answers waiting_workflow escalated at_gate done)

  def up do
    create table(:work_item_processes, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :workspace_id,
          references(:workspaces,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :work_item_id, :binary_id
      add :process_id, :text, null: false
      add :stage_id, :text, null: false
      add :stage_state, :text
      add :stage_round, :integer
      add :stage_entered_at, :utc_datetime_usec
      add :stage_entry, :integer
      add :loop_entry, :integer
      add :stage_loop_rounds, :map, null: false, default: %{}
      add :stage_workflow, :text

      timestamps(type: :utc_datetime_usec)
    end

    execute("""
    ALTER TABLE work_item_processes ADD CONSTRAINT work_item_processes_work_item_id_fkey
      FOREIGN KEY (work_item_id, workspace_id) REFERENCES work_items (id, workspace_id)
      ON DELETE CASCADE ON UPDATE CASCADE
    """)

    create unique_index(:work_item_processes, [:work_item_id, :process_id],
             where: "work_item_id IS NOT NULL"
           )

    create index(:work_item_processes, [:organisation_id, :workspace_id])

    create constraint(:work_item_processes, :work_item_processes_process_id_check,
             check: "process_id ~ '#{@process_id}'"
           )

    create constraint(:work_item_processes, :work_item_processes_stage_id_check,
             check: "stage_id ~ '#{@stage_id}'"
           )

    create constraint(:work_item_processes, :work_item_processes_stage_state_check,
             check:
               "stage_state IS NULL OR stage_state IN (#{Enum.map_join(@states, ", ", &"'#{&1}'")})"
           )

    create constraint(:work_item_processes, :work_item_processes_position_check,
             check:
               "(stage_round IS NULL OR stage_round >= 0) AND " <>
                 "(stage_entry IS NULL OR stage_entry >= 0) AND (loop_entry IS NULL OR loop_entry >= 0)"
           )

    execute("""
    INSERT INTO work_item_processes (
      id, organisation_id, workspace_id, work_item_id, process_id, stage_id, stage_state,
      stage_round, stage_entered_at, stage_entry, loop_entry, stage_loop_rounds,
      stage_workflow, inserted_at, updated_at
    )
    SELECT gen_random_uuid(), w.organisation_id, w.workspace_id, w.id, p.id, w.stage_id,
      w.stage_state, w.stage_round, w.stage_entered_at, w.stage_entry, w.loop_entry,
      w.stage_loop_rounds, w.stage_workflow, now(), now()
    FROM work_items AS w
    LEFT JOIN process_versions AS v ON v.workspace_id = w.workspace_id AND v.status = 'current'
    CROSS JOIN LATERAL (
      SELECT CASE
        WHEN v.document ->> 'schema' = 'qory.process/v2' THEN (
          SELECT process.it ->> 'id'
          FROM jsonb_array_elements(v.document -> 'processes') WITH ORDINALITY AS process(it, n)
          WHERE EXISTS (
            SELECT 1 FROM jsonb_array_elements(process.it -> 'stages') AS stage(it)
            WHERE stage.it ->> 'id' = w.stage_id
          )
          ORDER BY process.n
          LIMIT 1
        )
        ELSE (
          SELECT 'pr_' || string_agg(
            substr('0123456789abcdefghjkmnpqrstvwxyz',
              substring(hash.bits FROM i * 5 + 1 FOR 5)::bit(5)::integer + 1, 1),
            '' ORDER BY i)
          FROM (
            SELECT ('x' || encode(substring(sha256(convert_to(w.workspace_id::text, 'UTF8'))
              FROM 1 FOR 8), 'hex'))::bit(64) AS bits
          ) AS hash
          CROSS JOIN generate_series(0, 9) AS i
        )
      END AS id
    ) AS p
    WHERE w.stage_id IS NOT NULL AND p.id IS NOT NULL
    """)
  end

  def down do
    drop table(:work_item_processes)
  end
end

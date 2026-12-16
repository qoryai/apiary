defmodule Apiary.Repo.Migrations.DropThePlaceColumnsOfAWorkItem do
  use Ecto.Migration

  # A work item's place in a process is kept in its row of that process
  # (`work_item_processes`), so `work_items` keeps no second copy: its stage, the stage's
  # state, the round, when it entered the stage, the entries, the loop rounds and the
  # workflow at the place go, with their checks and the sweep's partial index. The sweep
  # reads the rows whose stage runs through a partial index of `work_item_processes`.
  # Down adds the columns, their checks and the index again, and fills each work item's
  # place from its row; a work item has one row.
  @stage_id "^st_[0-9a-hjkmnp-tv-z]{10}$"
  @states ~w(running waiting_inputs waiting_answers waiting_workflow escalated at_gate done)

  def up do
    drop index(:work_items, [:id], name: :work_items_exploring_running_index)
    drop constraint(:work_items, :work_items_stage_id_check)
    drop constraint(:work_items, :work_items_entries_check)
    drop constraint(:work_items, :work_items_stage_state_check)
    drop constraint(:work_items, :work_items_stage_round_check)

    alter table(:work_items) do
      remove :stage_id
      remove :stage_state
      remove :stage_round
      remove :stage_entered_at
      remove :stage_entry
      remove :loop_entry
      remove :stage_loop_rounds
      remove :stage_workflow
    end

    create index(:work_item_processes, [:work_item_id],
             where: "stage_state = 'running'",
             name: :work_item_processes_running_index
           )
  end

  def down do
    drop index(:work_item_processes, [:work_item_id], name: :work_item_processes_running_index)

    alter table(:work_items) do
      add :stage_id, :text
      add :stage_state, :text
      add :stage_round, :integer
      add :stage_entered_at, :utc_datetime_usec
      add :stage_entry, :integer
      add :loop_entry, :integer
      add :stage_loop_rounds, :map, null: false, default: %{}
      add :stage_workflow, :text
    end

    create constraint(:work_items, :work_items_stage_id_check,
             check: "stage_id IS NULL OR stage_id ~ '#{@stage_id}'"
           )

    create constraint(:work_items, :work_items_entries_check,
             check:
               "(stage_entry IS NULL OR stage_entry >= 0) AND (loop_entry IS NULL OR loop_entry >= 0)"
           )

    create constraint(:work_items, :work_items_stage_state_check,
             check:
               "stage_state IS NULL OR (stage_id IS NOT NULL AND stage_state IN (#{Enum.map_join(@states, ", ", &"'#{&1}'")}))"
           )

    create constraint(:work_items, :work_items_stage_round_check,
             check: "stage_round IS NULL OR stage_round >= 0"
           )

    create index(:work_items, [:id],
             where: "state = 'exploring' AND stage_state = 'running'",
             name: :work_items_exploring_running_index
           )

    execute("""
    UPDATE work_items AS w
    SET stage_id = p.stage_id, stage_state = p.stage_state, stage_round = p.stage_round,
      stage_entered_at = p.stage_entered_at, stage_entry = p.stage_entry,
      loop_entry = p.loop_entry, stage_loop_rounds = p.stage_loop_rounds,
      stage_workflow = p.stage_workflow
    FROM work_item_processes AS p
    WHERE p.work_item_id = w.id
    """)
  end
end

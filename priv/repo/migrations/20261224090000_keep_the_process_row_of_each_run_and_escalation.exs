defmodule Apiary.Repo.Migrations.KeepTheProcessRowOfEachRunAndEscalation do
  use Ecto.Migration

  # Each process of a work item runs on its own row of `work_item_processes`.
  #
  #   * `dispatch_runs.work_item_process_id`: the row of a process other than the taken-in
  #     one that the run steps, NULL for a run of the taken-in process. No key: a row that
  #     goes leaves the run to no process.
  #   * `escalations.work_item_process_id`: the row whose stage asks, NULL for one that
  #     counts for the taken-in row. Each escalation gets its work item's taken-in row. No
  #     key, as for the run. One open escalation per row, in place of one per work item,
  #     NULL counting as one row (`escalations_one_open_index`).
  #
  # Down closes every open escalation of a row other than the taken-in one, so that one
  # per work item is open, and drops the columns.
  def up do
    alter table(:dispatch_runs) do
      add :work_item_process_id, :binary_id
    end

    alter table(:escalations) do
      add :work_item_process_id, :binary_id
    end

    execute("""
    UPDATE escalations AS e SET work_item_process_id = w.taken_in_work_item_process_id
    FROM work_items AS w
    WHERE w.id = e.work_item_id
    """)

    drop index(:escalations, [:work_item_id], name: :escalations_one_open_index)

    create unique_index(
             :escalations,
             [:work_item_id, "COALESCE(work_item_process_id, work_item_id)"],
             where: "resolved_at IS NULL",
             name: :escalations_one_open_index
           )
  end

  def down do
    execute("""
    UPDATE escalations AS e SET resolved_at = now(), resolution = 'close'
    FROM work_items AS w
    WHERE w.id = e.work_item_id AND e.resolved_at IS NULL
      AND e.work_item_process_id IS DISTINCT FROM w.taken_in_work_item_process_id
      AND e.work_item_process_id IS NOT NULL
    """)

    drop index(:escalations, [:work_item_id], name: :escalations_one_open_index)

    create unique_index(:escalations, [:work_item_id],
             where: "resolved_at IS NULL",
             name: :escalations_one_open_index
           )

    alter table(:escalations) do
      remove :work_item_process_id
    end

    alter table(:dispatch_runs) do
      remove :work_item_process_id
    end
  end
end

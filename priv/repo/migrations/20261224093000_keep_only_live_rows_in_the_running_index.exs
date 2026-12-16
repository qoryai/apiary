defmodule Apiary.Repo.Migrations.KeepOnlyLiveRowsInTheRunningIndex do
  use Ecto.Migration

  # A row that ended while its stage ran, as the close of its work item ends it, leaves
  # the partial index of running rows that the stage sweep reads.
  def up do
    drop index(:work_item_processes, [:work_item_id], name: :work_item_processes_running_index)

    create index(:work_item_processes, [:work_item_id],
             where: "stage_state = 'running' AND ended_at IS NULL",
             name: :work_item_processes_running_index
           )
  end

  def down do
    drop index(:work_item_processes, [:work_item_id], name: :work_item_processes_running_index)

    create index(:work_item_processes, [:work_item_id],
             where: "stage_state = 'running'",
             name: :work_item_processes_running_index
           )
  end
end

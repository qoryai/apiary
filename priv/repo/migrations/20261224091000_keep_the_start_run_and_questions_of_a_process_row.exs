defmodule Apiary.Repo.Migrations.KeepTheStartRunAndQuestionsOfAProcessRow do
  use Ecto.Migration

  # A process started on a work item runs its first session in a run of the taken-in row.
  #
  #   * `work_item_processes.start_run_id`: that run, NULL for the taken-in row and a row
  #     written before. No key, as for `dispatch_runs.work_item_process_id`.
  #   * `work_item_processes.asked`: the ids of the questions that the row's first session
  #     asked in that run, which the row, not the taken-in one, waits on.
  def change do
    alter table(:work_item_processes) do
      add :start_run_id, :binary_id
      add :asked, {:array, :string}, null: false, default: []
    end
  end
end

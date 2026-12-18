defmodule Apiary.Repo.Migrations.KeepTheTargetOfEachRunOfTheQueue do
  use Ecto.Migration

  # `dispatch_runs.target_id`: the target a run of the queue runs in, a target of the
  # run's workspace (`Apiary.Dispatches.DispatchRun`). A stage run after Explore runs in
  # one target of its work item; any other run, in its work item's target. Nil for a run
  # with no target, and once its target is deleted, as `runs.target_id`.
  #
  # A new nullable column, which rewrites no row. Its key is added NOT VALID, so adding it
  # scans no row; the next migration fills the column, the one after it validates the
  # key, and the last one indexes it. Rolled back, the column goes.
  def change do
    alter table(:dispatch_runs) do
      add :target_id,
          references(:targets,
            type: :binary_id,
            with: [workspace_id: :workspace_id],
            on_delete: {:nilify, [:target_id]},
            validate: false
          )
    end
  end
end

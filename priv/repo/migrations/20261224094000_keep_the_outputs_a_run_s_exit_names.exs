defmodule Apiary.Repo.Migrations.KeepTheOutputsARunSExitNames do
  use Ecto.Migration

  # `exit_outputs`, folded from the run's `dev.qory.run.exited` beside `exit_reason`: the
  # names of the outputs that failed qory's check, which the exit has only with the reason
  # `outputs_invalid`. NULL for every other run, every existing row among them until it
  # is rebuilt. A nullable column with no default rewrites no row.
  def change do
    alter table(:runs) do
      add :exit_outputs, {:array, :text}
    end
  end
end

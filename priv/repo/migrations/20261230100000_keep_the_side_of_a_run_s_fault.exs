defmodule Apiary.Repo.Migrations.KeepTheSideOfARunSFault do
  use Ecto.Migration

  # `exit_fault_from`, folded from the run's `dev.qory.run.exited` beside `exit_reason`:
  # the side of the harness module that wrote the run's fault, `qory` or `workspace`, from
  # the exit's `fault.from`. NULL for an exit with no fault, every existing row among them
  # until it is rebuilt. A nullable column with no default rewrites no row.
  def change do
    alter table(:runs) do
      add :exit_fault_from, :text
    end
  end
end

defmodule Apiary.Repo.Migrations.KeepARunSHarnessRecord do
  use Ecto.Migration

  # `dispatch_runs.harness_record`: the record of the harness commit that a run composes,
  # where that is another commit than the one its process version came from
  # (Apiary.Processes.run_record/1); null otherwise.
  def change do
    alter table(:dispatch_runs) do
      add :harness_record, :map
    end
  end
end

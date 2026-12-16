defmodule Apiary.Repo.Migrations.KeepTheListEntryARunIsFor do
  use Ecto.Migration

  # `dispatch_runs.list_entry_id`: the id of the process that starts besides at take in
  # that a run of the queue was started for; null for every other run.
  def change do
    alter table(:dispatch_runs) do
      add :list_entry_id, :text
    end
  end
end

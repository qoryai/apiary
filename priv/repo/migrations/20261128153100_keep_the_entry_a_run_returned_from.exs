defmodule Apiary.Repo.Migrations.KeepTheEntryARunReturnedFrom do
  use Ecto.Migration

  # `dispatch_runs.returned_entry`: the sequence position of the workflow entry whose run
  # asked for changes and returned the work item to an earlier stage, written with
  # `returned_to`; nil for every other run. The stage runner counts the returns of each
  # entry with a return key by it (`Apiary.Stages`). The column is new and may be empty,
  # with no default, so no row is written again.
  def change do
    alter table(:dispatch_runs) do
      add :returned_entry, :integer
    end
  end
end

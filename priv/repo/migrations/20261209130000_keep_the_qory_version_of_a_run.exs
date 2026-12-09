defmodule Apiary.Repo.Migrations.KeepTheQoryVersionOfARun do
  use Ecto.Migration

  # `runs.qory_version`: the version of qory that opened the run, `qory_version` of its
  # `dev.qory.run.started`. Folded (`Apiary.Runs.Fold`), so a rebuild sets it again; null
  # when the start names none. Adding a column that may be empty, with no default,
  # rewrites no row.
  def change do
    alter table(:runs) do
      add :qory_version, :text
    end
  end
end

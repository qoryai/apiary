defmodule Apiary.Repo.Migrations.KeepTheChecksOfAnEvent do
  use Ecto.Migration

  # The checks of an open `change.checks_passed` event, a JSON list of objects with `name`
  # and `state` (`Apiary.Facts.Fact`). Null for every other kind, and once the record is
  # cleared.
  def change do
    alter table(:work_item_facts) do
      add :checks, :jsonb
    end
  end
end

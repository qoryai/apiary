defmodule Apiary.Repo.Migrations.KeepTheFailedChecksOfAnEvent do
  use Ecto.Migration

  # The failed checks of an open `change.checks_failed` event, a JSON list of objects with
  # `name` and, where the adapter sent one, `log` (`Apiary.Facts.Fact`). Null for an event
  # without them, for every other kind, and once the record is cleared.
  def change do
    alter table(:work_item_facts) do
      add :failed_checks, :jsonb
    end
  end
end

defmodule Apiary.Repo.Migrations.KeepTheNameOfAWorkItemSPlace do
  use Ecto.Migration

  # The name of the place that a work item's runs write (`Apiary.WorkItems.PlaceName`), in
  # software the part of its branch after `qory/`, once in an organisation. A work item
  # that is there keeps the branch it has: its name is its public id.
  def up do
    alter table(:work_items) do
      add :place_name, :text
    end

    execute "UPDATE work_items SET place_name = public_id"

    alter table(:work_items) do
      modify :place_name, :text, null: false
    end

    create unique_index(:work_items, [:organisation_id, :place_name])
  end

  def down do
    drop unique_index(:work_items, [:organisation_id, :place_name])

    alter table(:work_items) do
      remove :place_name
    end
  end
end

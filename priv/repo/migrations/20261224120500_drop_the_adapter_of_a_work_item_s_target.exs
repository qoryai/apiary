defmodule Apiary.Repo.Migrations.DropTheAdapterOfAWorkItemSTarget do
  use Ecto.Migration

  # `work_items.target_adapter_id` goes: a confirmation no longer copies a work item's
  # first target into its target columns (`Apiary.WorkItems.WorkItemTarget`), so the
  # columns name a target of the work item's adapter (`adapter_id`) alone. Rolled back,
  # the column comes back empty, with its index and its check, as 20261224120300 made them.
  def up do
    drop constraint(:work_items, :work_items_target_adapter_check)

    drop index(:work_items, [:target_adapter_id])

    alter table(:work_items) do
      remove :target_adapter_id
    end
  end

  def down do
    alter table(:work_items) do
      add :target_adapter_id, references(:nodes, type: :binary_id, on_delete: :nothing)
    end

    create index(:work_items, [:target_adapter_id])

    create constraint(:work_items, :work_items_target_adapter_check,
             check: "target_adapter_id IS NULL OR target_collection_external_ref IS NOT NULL"
           )
  end
end

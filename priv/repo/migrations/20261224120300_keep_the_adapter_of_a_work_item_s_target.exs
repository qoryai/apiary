defmodule Apiary.Repo.Migrations.KeepTheAdapterOfAWorkItemSTarget do
  use Ecto.Migration

  # `work_items.target_adapter_id`: the adapter whose collection the work item's target
  # columns name, set where a member's confirmation copies its first target into them
  # (`Apiary.WorkItems.WorkItemTarget`); nil where the target is of the work item's
  # adapter (`adapter_id`), as for every row before. An adapter is a node of the
  # instance, not of an organisation, so the key is to `nodes`, as a target's
  # (`targets.adapter_id`). A row with it has a target. A new nullable column: no row
  # changes. Rolled back, the column goes.
  def change do
    alter table(:work_items) do
      add :target_adapter_id, references(:nodes, type: :binary_id, on_delete: :nothing)
    end

    create index(:work_items, [:target_adapter_id])

    create constraint(:work_items, :work_items_target_adapter_check,
             check: "target_adapter_id IS NULL OR target_collection_external_ref IS NOT NULL"
           )
  end
end

defmodule Apiary.Repo.Migrations.KeepTheTargetsOfAWorkItem do
  use Ecto.Migration

  # The targets of a work item (`Apiary.WorkItems.WorkItemTarget`), set when a member
  # confirms a proposal whose version has a `targets.json`: one row for each of its 1 to
  # 20 targets, in its order (`position`, from 1), each a target of the work item's
  # workspace once, with `why`, 1 to 500 characters. A move of the work item to another
  # workspace deletes its rows first. The rows go with the work item, and with a target
  # that is deleted. The work item's target columns keep the first. A new table: no row
  # changes. Rolled back, the table goes.
  def change do
    create table(:work_item_targets, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :workspace_id,
          references(:workspaces,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :work_item_id,
          references(:work_items,
            type: :binary_id,
            with: [workspace_id: :workspace_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :target_id,
          references(:targets,
            type: :binary_id,
            with: [workspace_id: :workspace_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :position, :integer, null: false
      add :why, :text, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:work_item_targets, [:work_item_id, :position])
    create unique_index(:work_item_targets, [:work_item_id, :target_id])
    create index(:work_item_targets, [:target_id])
    create index(:work_item_targets, [:workspace_id])

    create constraint(:work_item_targets, :work_item_targets_values_check,
             check: "position BETWEEN 1 AND 20 AND char_length(why) BETWEEN 1 AND 500"
           )
  end
end

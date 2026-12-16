defmodule Apiary.Repo.Migrations.LinkAGroupSWorkItems do
  use Ecto.Migration

  # `work_item_links`: the work items a group groups (`Apiary.WorkItems.Group`), one row per
  # grouped work item, so a work item is in one group at most. A link goes with either work
  # item. Down drops the table.
  #
  # The index of `run_pushed_commits` by workspace and place lists the commits that a
  # group's runs pushed to a grouped work item's place to that work item's later runs.
  def change do
    create table(:work_item_links, primary_key: false) do
      add :member_id, references(:work_items, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :group_id, references(:work_items, type: :binary_id, on_delete: :delete_all),
        null: false

      add :linked_at, :utc_datetime_usec, null: false
    end

    create index(:work_item_links, [:group_id])

    create index(:run_pushed_commits, [:workspace_id, :collection, :write_path])
  end
end

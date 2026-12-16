defmodule Apiary.Repo.Migrations.KeepTheLinksOfAWorkItemToChangeRequests do
  use Ecto.Migration

  # A link of a work item to a change request (`Apiary.ChangeRequests.Link`), one row in
  # `change_request_links` for each pair:
  #
  # - `evidence` is why the pair is linked: `recorded`, `address`, `key` or `member`.
  # - `added_by_id` is the member (`users`) who linked it, NULL for a link that a report
  #   made and once the member's account is gone (`ON DELETE SET NULL`).
  # - `removed_at` is when a member removed the link, NULL for a link that stands. It is
  #   the mark: `removed_by_id`, the member who removed it, becomes NULL once that
  #   account is gone, and the link stays removed.
  #
  # A row goes with its change request and with its work item (`ON DELETE CASCADE`). It
  # is held to the work item's workspace by the composite key, which follows the work
  # item to another workspace (`ON UPDATE CASCADE`), and the table is held to its
  # workspace's organisation. The key to the change request has the organisation too, so
  # a work item is never linked to a change request of another organisation. The change request that a run opened is linked to that
  # run's work item by `change_requests.work_item_id`, and has no row here for it. The
  # table is new, and empty.
  def up do
    create table(:change_request_links, primary_key: false) do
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

      add :work_item_id, :binary_id, null: false

      add :change_request_id,
          references(:change_requests,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :evidence, :text, null: false
      add :added_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :removed_at, :utc_datetime_usec
      add :removed_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    execute("""
    ALTER TABLE change_request_links ADD CONSTRAINT change_request_links_work_item_id_fkey
      FOREIGN KEY (work_item_id, workspace_id) REFERENCES work_items (id, workspace_id)
      MATCH FULL ON DELETE CASCADE ON UPDATE CASCADE
    """)

    create unique_index(:change_request_links, [:work_item_id, :change_request_id])
    create index(:change_request_links, [:change_request_id])
    create index(:change_request_links, [:organisation_id, :workspace_id])
    create index(:change_request_links, [:added_by_id], where: "added_by_id IS NOT NULL")
    create index(:change_request_links, [:removed_by_id], where: "removed_by_id IS NOT NULL")

    create constraint(:change_request_links, :change_request_links_evidence_check,
             check: "evidence IN ('recorded', 'address', 'key', 'member')"
           )
  end

  def down do
    drop table(:change_request_links)
  end
end

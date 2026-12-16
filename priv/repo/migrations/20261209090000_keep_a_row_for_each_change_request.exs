defmodule Apiary.Repo.Migrations.KeepARowForEachChangeRequest do
  use Ecto.Migration

  # A change request that a run opened (`Apiary.ChangeRequests.ChangeRequest`), one row
  # each in `change_requests`:
  #
  # - `public_id` is `cr_` and sixteen lowercase Crockford base32 characters
  #   (`Apiary.PublicId`), unique.
  # - `adapter_id` is the adapter (`nodes`) the entries went to, NULL once the adapter's
  #   row is gone (`ON DELETE SET NULL`), and `collection` the adapter's ref of the
  #   collection, as `artifact_versions.delivery_adapter_id` and `delivery_collection_ref`
  #   are. `path` is the place's address path, such as `example/shop`.
  # - `url` is the newest url and `external_ref` the newest ref that the adapter
  #   reported, NULL until it reports one. A ref is unique per adapter and collection.
  # - `origin` is `run`, the one value the check takes. `state` is `open`, `accepted` or
  #   `closed`. `ended_at` is set exactly while the state is not `open`.
  # - `handed_over_reported` is what the adapter reported, false until it does.
  #
  # The table is held to its workspace's organisation, and each row to its work item and
  # the work item's workspace by the composite key, which follows the work item to another
  # workspace (`ON UPDATE CASCADE`) and goes with it. The table is new, and empty.

  @public_id "^cr_[0-9a-hjkmnp-tv-z]{16}$"

  def up do
    create table(:change_requests, primary_key: false) do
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
      add :public_id, :text, null: false
      add :adapter_id, references(:nodes, type: :binary_id, on_delete: :nilify_all)
      add :collection, :text
      add :path, :text
      add :external_ref, :text
      add :url, :text
      add :origin, :text, null: false, default: "run"
      add :state, :text, null: false, default: "open"
      add :handed_over_reported, :boolean, null: false, default: false
      add :opened_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
    end

    execute("""
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_work_item_id_fkey
      FOREIGN KEY (work_item_id, workspace_id) REFERENCES work_items (id, workspace_id)
      MATCH FULL ON DELETE CASCADE ON UPDATE CASCADE
    """)

    create unique_index(:change_requests, [:public_id])
    create index(:change_requests, [:work_item_id, :opened_at])
    create index(:change_requests, [:organisation_id, :workspace_id])
    create index(:change_requests, [:adapter_id], where: "adapter_id IS NOT NULL")

    create unique_index(:change_requests, [:adapter_id, :collection, :external_ref],
             where: "external_ref IS NOT NULL"
           )

    create constraint(:change_requests, :change_requests_public_id_check,
             check: "public_id ~ '#{@public_id}'"
           )

    create constraint(:change_requests, :change_requests_origin_check, check: "origin = 'run'")

    create constraint(:change_requests, :change_requests_state_check,
             check: "state IN ('open', 'accepted', 'closed')"
           )

    create constraint(:change_requests, :change_requests_ended_at_check,
             check: "(state = 'open') = (ended_at IS NULL)"
           )
  end

  def down do
    drop table(:change_requests)
  end
end

defmodule Apiary.Repo.Migrations.KeepTheFactsOfAWorkItem do
  use Ecto.Migration

  # What an adapter reported with `POST /v1/work-item-events` (`Apiary.Facts.Fact`), one
  # row in `work_item_facts` for each subject, kind and key:
  #
  # - The subject is one of three (`work_item_facts_subject_check`). A change request:
  #   `change_request_id`, with `work_item_id` copied from its row for reads. A work item:
  #   `work_item_id` alone. A place: `collection_id` alone, a row of `source_collections`.
  # - `adapter_id` is the adapter (`nodes`) that sent the event, NULL once the adapter's
  #   row is gone (`ON DELETE SET NULL`).
  # - `kind` and `key` are the event's, `state` is `open` or `cleared`, `summary` is the
  #   event's line, and `reported_at` is the event's `time`.
  # - `comment_author_name`, `comment_text` and `comment_url` are the comment of a
  #   `change.review_commented` event, NULL for every other kind.
  #
  # A row goes with its change request, its work item or its collection (`ON DELETE
  # CASCADE`). The table is held to its workspace's organisation, and a row with a work
  # item to the work item's workspace by the composite key, which follows the work item to
  # another workspace (`ON UPDATE CASCADE`). The table is new, and empty.
  def up do
    create table(:work_item_facts, primary_key: false) do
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

      add :adapter_id, references(:nodes, type: :binary_id, on_delete: :nilify_all)

      add :change_request_id,
          references(:change_requests, type: :binary_id, on_delete: :delete_all)

      add :work_item_id, :binary_id

      add :collection_id,
          references(:source_collections, type: :binary_id, on_delete: :delete_all)

      add :kind, :text, null: false
      add :key, :text, null: false
      add :state, :text, null: false
      add :summary, :text, null: false
      add :reported_at, :utc_datetime_usec, null: false
      add :comment_author_name, :text
      add :comment_text, :text
      add :comment_url, :text

      timestamps(type: :utc_datetime_usec)
    end

    # MATCH SIMPLE: a row of a place has no work item, and the key is not checked for it.
    execute("""
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_work_item_id_fkey
      FOREIGN KEY (work_item_id, workspace_id) REFERENCES work_items (id, workspace_id)
      ON DELETE CASCADE ON UPDATE CASCADE
    """)

    create unique_index(:work_item_facts, [:change_request_id, :kind, :key],
             where: "change_request_id IS NOT NULL"
           )

    create unique_index(:work_item_facts, [:work_item_id, :kind, :key],
             where: "change_request_id IS NULL AND work_item_id IS NOT NULL",
             name: :work_item_facts_work_item_id_kind_key_index
           )

    create unique_index(:work_item_facts, [:collection_id, :kind, :key],
             where: "collection_id IS NOT NULL"
           )

    create index(:work_item_facts, [:work_item_id], where: "work_item_id IS NOT NULL")
    create index(:work_item_facts, [:organisation_id, :workspace_id])
    create index(:work_item_facts, [:adapter_id], where: "adapter_id IS NOT NULL")

    create constraint(:work_item_facts, :work_item_facts_subject_check,
             check: """
             (change_request_id IS NOT NULL AND work_item_id IS NOT NULL
               AND collection_id IS NULL)
             OR (change_request_id IS NULL
               AND (work_item_id IS NULL) <> (collection_id IS NULL))
             """
           )

    create constraint(:work_item_facts, :work_item_facts_state_check,
             check: "state IN ('open', 'cleared')"
           )

    create constraint(:work_item_facts, :work_item_facts_comment_check,
             check: """
             (comment_author_name IS NULL AND comment_text IS NULL AND comment_url IS NULL)
             OR (kind = 'change.review_commented' AND comment_author_name IS NOT NULL
               AND comment_text IS NOT NULL AND comment_url IS NOT NULL)
             """
           )
  end

  def down do
    drop table(:work_item_facts)
  end
end

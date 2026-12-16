defmodule Apiary.Repo.Migrations.LetAChangeRequestBeOneThatAnAdapterSaw do
  use Ecto.Migration

  # A change request that no run opened and an adapter reported has a row in
  # `change_requests` too (`Apiary.ChangeRequests.ChangeRequest`), with the origin `seen`:
  #
  # - `origin` is `run` or `seen`. A row has a work item exactly when its origin is `run`
  #   (`change_requests_origin_work_item_check`), so a seen row has no `work_item_id` and
  #   no `workspace_id`, and both columns take NULL. The key to `work_items` is still
  #   `MATCH FULL`: both are NULL or both are set.
  # - The key to `workspaces (id, organisation_id)` was `MATCH FULL`, which refuses a NULL
  #   `workspace_id` beside a set `organisation_id`. It becomes `MATCH SIMPLE`, which
  #   checks a row that has both.
  # - `title`, `change_kind`, `links`, `urls`, `texts` and `seen_at` are what the adapter
  #   reported last and the time of that report, NULL on a run's row until an adapter
  #   reports it (`change_requests_seen_fields_check` has their limits).
  # - A seen row has `external_ref`, `url`, `title`, `change_kind` and `seen_at`
  #   (`change_requests_seen_check`).
  #
  # Dropping NOT NULL and adding columns with no default rewrite no row. Each check and
  # the key are added NOT VALID, so adding them takes no scan of the table under its lock;
  # the next migration validates them. The indexes are built without CONCURRENTLY, which
  # the migration's transaction refuses, and the migration test runs each migration in
  # one. The migration holds the lock of its ALTER TABLE statements until it ends, so
  # reads and writes of the table wait for the index builds: the table has one row for
  # each change request.
  #
  # The unique index on `(id, organisation_id)` is the one that the key of
  # `change_request_links` to a change request and its organisation refers to.
  #
  # Down deletes the seen rows first, with their records and links, as the earlier shape
  # has no place for them.
  def up do
    execute "ALTER TABLE change_requests ALTER COLUMN work_item_id DROP NOT NULL"
    execute "ALTER TABLE change_requests ALTER COLUMN workspace_id DROP NOT NULL"

    alter table(:change_requests) do
      add :title, :text
      add :change_kind, :text
      add :links, {:array, :text}
      add :urls, {:array, :text}
      add :texts, {:array, :text}
      add :seen_at, :utc_datetime
    end

    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_workspace_id_fkey"

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_workspace_id_fkey
      FOREIGN KEY (workspace_id, organisation_id) REFERENCES workspaces (id, organisation_id)
      ON DELETE CASCADE NOT VALID
    """

    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_origin_check"

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_origin_check
      CHECK (origin IN ('run', 'seen')) NOT VALID
    """

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_origin_work_item_check
      CHECK ((origin = 'run') = (work_item_id IS NOT NULL)) NOT VALID
    """

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_seen_check CHECK (
      origin <> 'seen' OR (external_ref IS NOT NULL AND url IS NOT NULL
        AND title IS NOT NULL AND change_kind IS NOT NULL AND seen_at IS NOT NULL)
    ) NOT VALID
    """

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_seen_fields_check CHECK (
      (title IS NULL OR char_length(title) BETWEEN 1 AND 256)
      AND (change_kind IS NULL OR (char_length(change_kind) <= 64
        AND change_kind ~ '^[a-z0-9]+(-[a-z0-9]+)*$'))
      AND (links IS NULL OR cardinality(links) <= 32)
      AND (urls IS NULL OR cardinality(urls) <= 32)
      AND (texts IS NULL OR cardinality(texts) <= 64)
    ) NOT VALID
    """

    create unique_index(:change_requests, [:id, :organisation_id])
    create index(:change_requests, [:links], using: "GIN")
    create index(:change_requests, [:urls], using: "GIN")
    create index(:change_requests, [:adapter_id, :collection, :state])
    create index(:change_requests, [:organisation_id, :url], where: "url IS NOT NULL")
  end

  def down do
    execute "DELETE FROM change_requests WHERE origin = 'seen'"

    drop index(:change_requests, [:organisation_id, :url])
    drop index(:change_requests, [:adapter_id, :collection, :state])
    drop index(:change_requests, [:urls])
    drop index(:change_requests, [:links])
    drop index(:change_requests, [:id, :organisation_id])

    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_seen_fields_check"
    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_seen_check"
    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_origin_work_item_check"
    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_origin_check"

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_origin_check
      CHECK (origin = 'run')
    """

    execute "ALTER TABLE change_requests DROP CONSTRAINT change_requests_workspace_id_fkey"

    execute """
    ALTER TABLE change_requests ADD CONSTRAINT change_requests_workspace_id_fkey
      FOREIGN KEY (workspace_id, organisation_id) REFERENCES workspaces (id, organisation_id)
      MATCH FULL ON DELETE CASCADE
    """

    alter table(:change_requests) do
      remove :seen_at
      remove :texts
      remove :urls
      remove :links
      remove :change_kind
      remove :title
    end

    execute "ALTER TABLE change_requests ALTER COLUMN workspace_id SET NOT NULL"
    execute "ALTER TABLE change_requests ALTER COLUMN work_item_id SET NOT NULL"
  end
end

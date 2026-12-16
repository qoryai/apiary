defmodule Apiary.Repo.Migrations.LetAFactHaveAUrlAndNoWorkItem do
  use Ecto.Migration

  # Two changes to `work_item_facts` (`Apiary.Facts.Fact`):
  #
  # - `url`, the address that a `ticket.change_linked` event has, NULL for every other
  #   kind (`work_item_facts_url_check`). The partial index on it has the open records of
  #   that kind, so a change request that arrives later finds the events with its url.
  # - A record of a seen change request, which has no work item and no workspace, has
  #   neither: `work_item_facts_subject_check` no longer asks a change request's record
  #   for a `work_item_id`, `workspace_id` takes NULL, and only such a record has none
  #   (`work_item_facts_workspace_check`). The key to `workspaces (id, organisation_id)`
  #   was `MATCH FULL`, which refuses a NULL `workspace_id` beside a set
  #   `organisation_id`; it becomes `MATCH SIMPLE`, which checks a row that has both.
  #
  # Dropping NOT NULL and adding a column with no default rewrite no row. Each check and
  # the key are added NOT VALID, so adding them takes no scan of the table under its lock;
  # the next migration validates them. The index is built without CONCURRENTLY, which the
  # migration's transaction refuses, and the migration test runs each migration in one.
  # The migration holds the lock of its ALTER TABLE statements until it ends, so reads and
  # writes of the table wait for the index build: the index is partial, of one kind's open
  # records.
  #
  # Down deletes the records that have no work item and no collection first, as the
  # earlier shape has no place for them.
  @subject """
  (change_request_id IS NOT NULL AND work_item_id IS NOT NULL
    AND collection_id IS NULL)
  OR (change_request_id IS NULL
    AND (work_item_id IS NULL) <> (collection_id IS NULL))
  """

  def up do
    alter table(:work_item_facts) do
      add :url, :text
    end

    execute "ALTER TABLE work_item_facts ALTER COLUMN workspace_id DROP NOT NULL"
    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_workspace_id_fkey"

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_workspace_id_fkey
      FOREIGN KEY (workspace_id, organisation_id) REFERENCES workspaces (id, organisation_id)
      ON DELETE CASCADE NOT VALID
    """

    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_subject_check"

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_subject_check CHECK (
      (change_request_id IS NOT NULL AND collection_id IS NULL)
      OR (change_request_id IS NULL
        AND (work_item_id IS NULL) <> (collection_id IS NULL))
    ) NOT VALID
    """

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_workspace_check CHECK (
      workspace_id IS NOT NULL
      OR (change_request_id IS NOT NULL AND work_item_id IS NULL)
    ) NOT VALID
    """

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_url_check
      CHECK (url IS NULL OR kind = 'ticket.change_linked') NOT VALID
    """

    create index(:work_item_facts, [:url],
             where: "kind = 'ticket.change_linked' AND state = 'open'"
           )
  end

  def down do
    execute """
    DELETE FROM work_item_facts WHERE change_request_id IS NOT NULL AND work_item_id IS NULL
    """

    drop index(:work_item_facts, [:url])

    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_url_check"
    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_workspace_check"
    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_subject_check"

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_subject_check
      CHECK (#{@subject})
    """

    execute "ALTER TABLE work_item_facts DROP CONSTRAINT work_item_facts_workspace_id_fkey"

    execute """
    ALTER TABLE work_item_facts ADD CONSTRAINT work_item_facts_workspace_id_fkey
      FOREIGN KEY (workspace_id, organisation_id) REFERENCES workspaces (id, organisation_id)
      MATCH FULL ON DELETE CASCADE
    """

    execute "ALTER TABLE work_item_facts ALTER COLUMN workspace_id SET NOT NULL"

    alter table(:work_item_facts) do
      remove :url
    end
  end
end

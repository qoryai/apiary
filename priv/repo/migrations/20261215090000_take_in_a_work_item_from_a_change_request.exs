defmodule Apiary.Repo.Migrations.TakeInAWorkItemFromAChangeRequest do
  use Ecto.Migration

  # A work item may be taken in from a change request, with no ticket behind it:
  # `source_change_request_id` is the change request (`Apiary.WorkItems.WorkItem`).
  #
  # - `work_items_test_check` gets a case for such a work item: it has a connection, an
  #   adapter and an address, and no ticket and no ticket's ref. A test work item has no
  #   source, and any other is held as before.
  # - The key holds the change request to the work item's organisation. It is NO ACTION,
  #   so a change request that is some work item's source is deleted only once that work
  #   item points to another row, or with it.
  # - A change request is the source of one work item, whatever the work item's state: an
  #   undone or closed work item keeps its source, so that a later take in finds it.
  #
  # The check and the key are added NOT VALID, so adding them scans no row; the next
  # migration validates them. The index is built in this transaction, whose lock on the
  # table blocks its reads and writes until it ends: one scan of the table, which finds no
  # row to keep, as every source is NULL.
  #
  # Rolled back, the check is as it was, and the roll back fails while a work item has a
  # source.
  @before "connection_id IS NOT NULL AND adapter_id IS NOT NULL AND " <>
            "external_ref IS NOT NULL AND url IS NOT NULL"
  @test "connection_id IS NULL AND adapter_id IS NULL AND " <>
          "item_id IS NULL AND external_ref IS NULL AND url IS NULL"

  def up do
    alter table(:work_items) do
      add :source_change_request_id, :binary_id
    end

    execute "ALTER TABLE work_items DROP CONSTRAINT work_items_test_check"

    execute """
    ALTER TABLE work_items ADD CONSTRAINT work_items_test_check CHECK (
      CASE
        WHEN test THEN #{@test} AND source_change_request_id IS NULL
        WHEN source_change_request_id IS NOT NULL THEN
          connection_id IS NOT NULL AND adapter_id IS NOT NULL AND url IS NOT NULL
            AND external_ref IS NULL AND item_id IS NULL
        ELSE #{@before}
      END
    ) NOT VALID
    """

    execute """
    ALTER TABLE work_items ADD CONSTRAINT work_items_source_change_request_id_fkey
      FOREIGN KEY (source_change_request_id, organisation_id)
      REFERENCES change_requests (id, organisation_id) NOT VALID
    """

    create unique_index(:work_items, [:source_change_request_id],
             where: "source_change_request_id IS NOT NULL"
           )
  end

  def down do
    execute "ALTER TABLE work_items DROP CONSTRAINT work_items_test_check"

    create constraint(:work_items, :work_items_test_check,
             check: "CASE WHEN test THEN #{@test} ELSE #{@before} END"
           )

    alter table(:work_items) do
      remove :source_change_request_id
    end
  end
end

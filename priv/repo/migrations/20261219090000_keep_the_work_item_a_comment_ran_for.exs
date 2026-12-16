defmodule Apiary.Repo.Migrations.KeepTheWorkItemACommentRanFor do
  use Ecto.Migration

  # The work item on whose page a member acted on a comment from outside
  # (`Apiary.Facts.Comments`): Run another round on a change request of the work item, or
  # Start a run on a change request linked to it. `acted_work_item_id`, NULL before an
  # act. A comment on a change request linked to two work items is acted on once, from one
  # of them: the run that reads it is of this work item, and a start that waits for a run
  # of it to end is read from here. `ON DELETE SET NULL`: a deleted work item leaves the
  # record, of another workspace's change request, with its mark. The key is added NOT
  # VALID, so adding it scans no row; the next migration validates it. The partial index
  # serves the key when a work item is deleted, and the read of a waiting start.
  def change do
    alter table(:work_item_facts) do
      add :acted_work_item_id,
          references(:work_items, type: :binary_id, on_delete: :nilify_all, validate: false)
    end

    create index(:work_item_facts, [:acted_work_item_id], where: "acted_work_item_id IS NOT NULL")
  end
end

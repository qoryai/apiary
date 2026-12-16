defmodule Apiary.Repo.Migrations.KeepTheCommentAWorkItemWasTakenInFor do
  use Ecto.Migration

  # The comment on a change request for which a work item was taken in, NULL for none:
  # `source_comment` is its text, `source_comment_author` its author's name in the other
  # system and `source_comment_at` when it was written (`Apiary.WorkItems.WorkItem`). A
  # work item has all three or none. The check is added NOT VALID, so adding it scans no
  # row; the next migration validates it.
  def change do
    alter table(:work_items) do
      add :source_comment, :text
      add :source_comment_author, :text
      add :source_comment_at, :utc_datetime_usec
    end

    create constraint(:work_items, :work_items_source_comment_check,
             check:
               "num_nulls(source_comment, source_comment_author, source_comment_at) IN (0, 3)",
             validate: false
           )
  end
end

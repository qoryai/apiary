defmodule Apiary.Repo.Migrations.ValidateTheCommentOfAWorkItem do
  use Ecto.Migration

  # Validates the check that the migration before this one added NOT VALID: a scan that
  # takes no lock that blocks writes to `work_items`. Every row passes it, as a row there
  # before has no comment. Down leaves it as it is; the migration before this one drops it.
  def up,
    do: execute("ALTER TABLE work_items VALIDATE CONSTRAINT work_items_source_comment_check")

  def down, do: :ok
end

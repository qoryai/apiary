defmodule Apiary.Repo.Migrations.ValidateTheRunACommentWentTo do
  use Ecto.Migration

  # Validates the key that the migration before this one added NOT VALID: a scan that takes
  # no lock that blocks writes to `work_item_facts`. Every row passes, as a row there before
  # has no `acted_dispatch_run_id`. Down leaves it as it is; the migration before this one
  # drops it.
  def up do
    execute "ALTER TABLE work_item_facts VALIDATE CONSTRAINT work_item_facts_acted_dispatch_run_id_fkey"
  end

  def down, do: :ok
end

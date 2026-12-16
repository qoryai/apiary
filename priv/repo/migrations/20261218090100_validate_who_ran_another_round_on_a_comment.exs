defmodule Apiary.Repo.Migrations.ValidateWhoRanAnotherRoundOnAComment do
  use Ecto.Migration

  # Validates the key and the check that the migration before this one added NOT VALID: a
  # scan that takes no lock that blocks writes to `work_item_facts`. Every row passes, as
  # a row there before has no `acted_by_id` and no `acted_at`. Down leaves them as they
  # are; the migration before this one drops them.
  def up do
    execute "ALTER TABLE work_item_facts VALIDATE CONSTRAINT work_item_facts_acted_by_id_fkey"
    execute "ALTER TABLE work_item_facts VALIDATE CONSTRAINT work_item_facts_acted_check"
  end

  def down, do: :ok
end

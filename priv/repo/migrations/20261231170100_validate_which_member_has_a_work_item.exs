defmodule Apiary.Repo.Migrations.ValidateWhichMemberHasAWorkItem do
  use Ecto.Migration

  # Validates the keys to `users` and the checks that the migration before this one added
  # NOT VALID: scans that take no lock that blocks writes to the tables. Down leaves them as
  # they are; the migration before this one drops them.
  def up do
    execute "ALTER TABLE work_items VALIDATE CONSTRAINT work_items_member_id_fkey"
    execute "ALTER TABLE work_items VALIDATE CONSTRAINT work_items_member_check"
    execute "ALTER TABLE runs VALIDATE CONSTRAINT runs_member_id_fkey"
    execute "ALTER TABLE runs VALIDATE CONSTRAINT runs_member_check"
  end

  def down, do: :ok
end

defmodule Apiary.Repo.Migrations.ValidateTheStageAWorkItemStartsAt do
  use Ecto.Migration

  # Validates the checks that the migration before this one added NOT VALID: scans that
  # take no lock that blocks writes to the tables. Down leaves them as they are; the
  # migration before this one drops or replaces them.
  def up do
    execute "ALTER TABLE work_items VALIDATE CONSTRAINT work_items_start_check"
    execute "ALTER TABLE stage_skips VALIDATE CONSTRAINT stage_skips_condition_check"
  end

  def down, do: :ok
end

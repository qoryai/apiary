defmodule Apiary.Repo.Migrations.ValidateTheChecksOfAPushedResult do
  use Ecto.Migration

  # Validates the checks the two migrations before this one added NOT VALID: scans that
  # take no lock that blocks writes to the tables. Down leaves them as they are; those
  # migrations replace them.
  def up do
    execute "ALTER TABLE run_pushed_commits VALIDATE CONSTRAINT run_pushed_commits_commit_check"
    execute "ALTER TABLE write_places VALIDATE CONSTRAINT write_places_pushed_head_check"
  end

  def down, do: :ok
end

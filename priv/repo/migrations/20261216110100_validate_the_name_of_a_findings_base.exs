defmodule Apiary.Repo.Migrations.ValidateTheNameOfAFindingsBase do
  use Ecto.Migration

  # Validates the check that the migration before this one added NOT VALID: a scan that
  # takes no lock that blocks writes to `finding_bases`. Every row there before has the
  # name ".". Down leaves the check as it is; the migration before this one drops it.
  def up do
    execute "ALTER TABLE finding_bases VALIDATE CONSTRAINT finding_bases_name_check"
  end

  def down, do: :ok
end

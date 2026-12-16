defmodule Apiary.Repo.Migrations.ValidateTheChangeRequestKeyOfAnArtifactVersion do
  use Ecto.Migration

  # Validates the key `artifact_versions_change_request_id_fkey`, which the migration
  # before this one added NOT VALID: a scan that takes no lock that blocks writes to
  # `artifact_versions`. Down leaves the key as it is; the migration before this one drops
  # it.
  def up do
    execute """
    ALTER TABLE artifact_versions VALIDATE CONSTRAINT artifact_versions_change_request_id_fkey
    """
  end

  def down, do: :ok
end

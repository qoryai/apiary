defmodule Apiary.Repo.Migrations.KeepTheNewestChangeRequestEntryOfAVersion do
  use Ecto.Migration

  # A version keeps the number of the newest `change_request` entry written for it in its
  # adapter's change feed (`delivery_seq`) and the `handed_over` that entry carries
  # (`delivery_handed_over`), so Qory Apiary can write the entry again when the work item
  # is handed over for review or moves back (`Apiary.Artifacts.Handover`). A version sent
  # before this migration has no number and is never written again.
  #
  # Both columns are added without a scan of `artifact_versions`: the first takes NULL,
  # and the second a constant default.
  def change do
    alter table(:artifact_versions) do
      add :delivery_seq, :bigint
      add :delivery_handed_over, :boolean, null: false, default: false
    end
  end
end

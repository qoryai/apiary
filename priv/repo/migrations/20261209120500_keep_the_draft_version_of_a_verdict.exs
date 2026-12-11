defmodule Apiary.Repo.Migrations.KeepTheDraftVersionOfAVerdict do
  use Ecto.Migration

  # `artifact_versions.draft_version`: the version of the change request that a verdict
  # was given on, null for every other version and for a verdict with none. Nothing fills
  # it yet.
  def change do
    alter table(:artifact_versions) do
      add :draft_version, :text
    end
  end
end

defmodule Apiary.Repo.Migrations.KeepThePrebuildImageOfABuild do
  use Ecto.Migration

  # `dispatch_runs.environment_prebuild_image`: the prebuild image of the claim that gave
  # the run its build, pinned by its digest, or none. `environments.prebuild_image`: that
  # value of the run whose build the record keeps. A claim with a prebuild image is given
  # a record's image only where the two are equal (`Apiary.Environments.claim_image/4`).
  # Existing rows have none, so each image is built again once, at the first claim with
  # a prebuild image.
  def change do
    alter table(:dispatch_runs) do
      add :environment_prebuild_image, :text
    end

    alter table(:environments) do
      add :prebuild_image, :text
    end
  end
end

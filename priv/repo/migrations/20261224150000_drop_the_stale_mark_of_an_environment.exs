defmodule Apiary.Repo.Migrations.DropTheStaleMarkOfAnEnvironment do
  use Ecto.Migration

  # `environments.stale_at` goes: only a member's Rebuild of a target's environment set
  # it, and the Rebuild is gone. An image builds again for a new `environment_ref`, an
  # image the registry lost, and a new prebuild image of the pool. A record marked stale
  # serves again; a claim with a prebuild image builds each image again once anyway, as
  # existing records have no `prebuild_image`. Rolled back, the column comes back empty.
  def change do
    alter table(:environments) do
      remove :stale_at, :utc_datetime_usec
    end
  end
end

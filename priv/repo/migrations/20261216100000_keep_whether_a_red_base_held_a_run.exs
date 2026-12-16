defmodule Apiary.Repo.Migrations.KeepWhetherARedBaseHeldARun do
  use Ecto.Migration

  # `dispatch_runs.held_by_base`: whether a run of the queue passed over an open record of
  # an adapter's event because the base of its work item's change request was red.
  def change do
    alter table(:dispatch_runs) do
      add :held_by_base, :boolean, null: false, default: false
    end
  end
end

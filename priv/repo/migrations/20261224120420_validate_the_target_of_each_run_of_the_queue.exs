defmodule Apiary.Repo.Migrations.ValidateTheTargetOfEachRunOfTheQueue do
  use Ecto.Migration

  # Validates the key of `dispatch_runs.target_id` that 20261224120400 added NOT VALID:
  # a scan that takes no lock that blocks writes to the table. Down leaves it as it is;
  # rolling back 20261224120400 drops it.
  def up do
    execute "ALTER TABLE dispatch_runs VALIDATE CONSTRAINT dispatch_runs_target_id_fkey"
  end

  def down, do: :ok
end

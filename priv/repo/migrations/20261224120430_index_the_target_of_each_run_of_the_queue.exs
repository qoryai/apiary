defmodule Apiary.Repo.Migrations.IndexTheTargetOfEachRunOfTheQueue do
  use Ecto.Migration

  # The index of the key of a run of the queue to its target (20261224120400), which the
  # deletion of a target reads. Concurrently, since `dispatch_runs` may be large: outside
  # a transaction and without the migration lock, as Postgres requires.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:dispatch_runs, [:target_id], concurrently: true)
  end
end

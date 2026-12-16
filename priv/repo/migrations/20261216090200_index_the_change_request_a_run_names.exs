defmodule Apiary.Repo.Migrations.IndexTheChangeRequestARunNames do
  use Ecto.Migration

  # The index of the key of a run of the queue to the change request it names
  # (`20261216090000`), which the deletion of a change request reads. It has the rows
  # that name one alone. Concurrently, since `dispatch_runs` may be large: outside a
  # transaction and without the migration lock, as Postgres requires.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:dispatch_runs, [:named_change_request_id],
             where: "named_change_request_id IS NOT NULL",
             concurrently: true
           )
  end
end

defmodule Apiary.Repo.Migrations.IndexWhichMemberHasAWorkItem do
  use Ecto.Migration

  # The work items and the runs that a member has, by the member (`20261231170000`): for
  # the member's calls about a run, for the deletion of an account, and for the keys to
  # `users`. Few rows have a member, so the indexes leave the others out.
  #
  # Concurrently, since `runs` is the largest table an instance has: outside a transaction
  # and without the migration lock, as Postgres requires.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:work_items, [:member_id],
             where: "member_id IS NOT NULL",
             concurrently: true
           )

    create index(:runs, [:member_id, :node_run_id],
             where: "member_id IS NOT NULL",
             concurrently: true
           )
  end
end

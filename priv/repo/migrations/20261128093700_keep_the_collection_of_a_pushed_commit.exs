defmodule Apiary.Repo.Migrations.KeepTheCollectionOfAPushedCommit do
  use Ecto.Migration

  # `collection` of `run_pushed_commits`: the collection of the run's target when the run
  # reported the commit (`Apiary.Runs.Target.dispatched/1`), so that a later run can tell
  # which target each commit belongs to (`Apiary.Runs.PushedCommit`). NOT NULL in one
  # step, with no row written again: no released version of Qory Apiary has the table.
  def change do
    alter table(:run_pushed_commits) do
      add :collection, :text, null: false
    end
  end
end

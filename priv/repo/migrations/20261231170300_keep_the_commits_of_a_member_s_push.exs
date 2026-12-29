defmodule Apiary.Repo.Migrations.KeepTheCommitsOfAMemberSPush do
  use Ecto.Migration

  # `commits` of `run_pushed_commits`: the newest commits of the push that a member's run
  # reported, oldest first, each with its `commit`, `subject` and `time`, as the page of the
  # run shows them (`Apiary.Runs.PushedCommit`). Nil for a run on a machine, which sends
  # none, and for a push reported without them.
  #
  # The column is new and may be empty, with no default, so no row is written again and the
  # table's lock is held for a moment.
  def change do
    alter table(:run_pushed_commits) do
      add :commits, :jsonb
    end
  end
end

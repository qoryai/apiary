defmodule Apiary.Repo.Migrations.KeepAPushedResultOfAnyForm do
  use Ecto.Migration

  # `commit` of `run_pushed_commits` is the reference a run gives the result it pushed. Its
  # form is the workspace type's (`c:Apiary.Lingo.Domain.result_ref?/1`): in a software
  # workspace a full commit id, as before. The check keeps only what holds in every type:
  # 1 to 256 bytes.
  #
  # Every commit id fits the wider check, so the previous release's code and this one's
  # both write rows that pass. The check is added NOT VALID, so adding it takes no scan of
  # the table under its lock; `20261231130200` validates it. `write_places` has a migration
  # after this one: no transaction holds the lock of one table while it waits for the
  # other's.
  def up do
    drop constraint(:run_pushed_commits, :run_pushed_commits_commit_check)

    create constraint(:run_pushed_commits, :run_pushed_commits_commit_check,
             check: "octet_length(commit) BETWEEN 1 AND 256",
             validate: false
           )
  end

  # Rolled back, a row with a reference that is no commit id is deleted. A software
  # workspace has none.
  def down do
    drop constraint(:run_pushed_commits, :run_pushed_commits_commit_check)

    execute "DELETE FROM run_pushed_commits WHERE commit !~ '^([0-9a-f]{40}|[0-9a-f]{64})$'"

    create constraint(:run_pushed_commits, :run_pushed_commits_commit_check,
             check: "commit ~ '^([0-9a-f]{40}|[0-9a-f]{64})$'"
           )
  end
end

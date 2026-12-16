defmodule Apiary.Repo.Migrations.LetAStepBeAMergeOrACommit do
  use Ecto.Migration

  # Two more kinds of step on `run_steps`: `merge`, the host step that brings the work up
  # to date with its base, and `commit`, the host step that records what a session left
  # and checks it. qory sends both around its agent sessions.
  #
  # The check is added NOT VALID, so adding it takes no scan of the table under its lock;
  # the next migration validates it. Rows folded before this migration keep their kinds,
  # all of them in the wider list.
  def up do
    drop constraint(:run_steps, :run_steps_kind_check)

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join', 'merge', 'commit')",
             validate: false
           )
  end

  # Rolled back, a step of these two kinds has no kind, as the fold leaves any kind outside
  # its list.
  def down do
    drop constraint(:run_steps, :run_steps_kind_check)
    execute "UPDATE run_steps SET kind = NULL WHERE kind IN ('merge', 'commit')"

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join')"
           )
  end
end

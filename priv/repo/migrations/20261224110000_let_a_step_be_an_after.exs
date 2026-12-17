defmodule Apiary.Repo.Migrations.LetAStepBeAnAfter do
  use Ecto.Migration

  # One more kind of step on `run_steps`: `after`, a session's after command, such as the
  # full test suite, which runs once the agent's runtime exits and before the session's
  # `dev.qory.session.exited`.
  #
  # The check is added NOT VALID, so adding it takes no scan of the table under its lock;
  # the next migration validates it. Rows folded before this migration keep their kinds,
  # all of them in the wider list.
  def up do
    drop constraint(:run_steps, :run_steps_kind_check)

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join', 'merge', 'commit', 'after')",
             validate: false
           )
  end

  # Rolled back, an `after` step has no kind, as the fold leaves any kind outside its list.
  def down do
    drop constraint(:run_steps, :run_steps_kind_check)
    execute "UPDATE run_steps SET kind = NULL WHERE kind = 'after'"

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join', 'merge', 'commit')"
           )
  end
end

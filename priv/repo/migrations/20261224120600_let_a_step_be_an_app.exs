defmodule Apiary.Repo.Migrations.LetAStepBeAnApp do
  use Ecto.Migration

  # One more kind of step on `run_steps`: `app`, the start of the run's app container
  # between sessions, with the pulls of its images.
  #
  # The check is added NOT VALID, so adding it takes no scan of the table under its lock;
  # the next migration validates it. Rows folded before this migration keep their kinds,
  # all of them in the wider list.
  def up do
    drop constraint(:run_steps, :run_steps_kind_check)

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join', 'merge', 'commit', 'after', 'app')",
             validate: false
           )
  end

  # Rolled back, an `app` step has no kind, as the fold leaves any kind outside its list.
  def down do
    drop constraint(:run_steps, :run_steps_kind_check)
    execute "UPDATE run_steps SET kind = NULL WHERE kind = 'app'"

    create constraint(:run_steps, :run_steps_kind_check,
             check:
               "kind IN ('fetch', 'compose', 'image', 'build', 'setup', 'join', 'wall', 'push', 'machine', 'copy', 'build_join', 'merge', 'commit', 'after')"
           )
  end
end

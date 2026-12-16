defmodule Apiary.Repo.Migrations.KeepTheStageAWorkItemStartsAt do
  use Ecto.Migration

  # The stage where the current take in of a work item started, where it started at a
  # later stage than the first: `start_stage_id`, NULL for none, and `start_reason`, the
  # one line of why that the run that picked it gave, NULL for none and for a stage a
  # member picked (`Apiary.WorkItems.WorkItem`). A reason needs a stage.
  #
  # Each stage before it has a row in `stage_skips` with the reason `started_later`, and
  # no `input`, `track` or `cause_entry`. The checks are added NOT VALID, so adding them
  # takes no scan of a table under its lock; the migration after this one validates them.
  # No stored row breaks them.
  def up do
    alter table(:work_items) do
      add :start_stage_id, :text
      add :start_reason, :text
    end

    create constraint(:work_items, :work_items_start_check,
             check: "start_reason IS NULL OR start_stage_id IS NOT NULL",
             validate: false
           )

    drop constraint(:stage_skips, :stage_skips_condition_check)

    create constraint(:stage_skips, :stage_skips_condition_check,
             check:
               "num_nonnulls(input, track, reason) = 1 " <>
                 "AND (reason IS NULL OR " <>
                 "reason IN ('first_attempt_passed', 'feedback', 'started_later')) " <>
                 "AND (reason IS NOT DISTINCT FROM 'first_attempt_passed') = " <>
                 "(cause_entry IS NOT NULL)",
             validate: false
           )
  end

  # Rolled back, the rows of a stage before the start are deleted: the check before this
  # one has no reason for them.
  def down do
    drop constraint(:stage_skips, :stage_skips_condition_check)
    execute "DELETE FROM stage_skips WHERE reason = 'started_later'"

    create constraint(:stage_skips, :stage_skips_condition_check,
             check:
               "num_nonnulls(input, track, reason) = 1 " <>
                 "AND (reason IS NULL OR reason IN ('first_attempt_passed', 'feedback')) " <>
                 "AND (reason IS NOT DISTINCT FROM 'first_attempt_passed') = " <>
                 "(cause_entry IS NOT NULL)",
             validate: false
           )

    drop constraint(:work_items, :work_items_start_check)

    alter table(:work_items) do
      remove :start_reason
      remove :start_stage_id
    end
  end
end

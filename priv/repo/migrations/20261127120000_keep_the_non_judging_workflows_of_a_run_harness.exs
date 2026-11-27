defmodule Apiary.Repo.Migrations.KeepTheNonJudgingWorkflowsOfARunHarness do
  use Ecto.Migration

  # `run_harnesses.non_judging_workflows`: the names of the workflows whose entry in the
  # stack file the walk read has `judges: false` (`Apiary.Harnesses.Reader.non_judging/1`).
  # A run or session of such a workflow outside a loop that records no verdict goes on to
  # the stage's next entry, where a later entry follows. Null for a walk made before the
  # column, whose workflows judge.
  #
  # One nullable column with no default and no check: no row is written again.
  def change do
    alter table(:run_harnesses) do
      add :non_judging_workflows, {:array, :text}
    end
  end
end

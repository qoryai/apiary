defmodule Apiary.Repo.Migrations.KeepTheTierOfEachWorkflowOfARunHarness do
  use Ecto.Migration

  # `run_harnesses.workflow_tiers`: the tier that the stack file the walk read sets for
  # each workflow of its `workflows`, by name, `light`, `balanced` or `thinking`
  # (`Apiary.Harnesses.Reader.workflow_tiers/1`). A claim runs each session on its
  # workflow's tier. Null for a walk made before the column, whose sessions run on
  # `thinking`.
  #
  # One nullable column with no default and no check: no row is written again.
  def change do
    alter table(:run_harnesses) do
      add :workflow_tiers, :map
    end
  end
end

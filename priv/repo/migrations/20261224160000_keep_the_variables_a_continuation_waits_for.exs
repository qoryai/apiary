defmodule Apiary.Repo.Migrations.KeepTheVariablesAContinuationWaitsFor do
  use Ecto.Migration

  # `dispatch_runs.waits_for_variables`: on the run of the queue that continues a run
  # whose verdict asked a person to add variables to its target, the names its agent did
  # not receive then. A claim takes the continuation only once it is null, which a write
  # of the variables sets once the agent receives every name (`Apiary.Dispatches`). Null
  # for every other run of the queue. Adding a column that may be empty, with no default,
  # rewrites no row.
  def change do
    alter table(:dispatch_runs) do
      add :waits_for_variables, {:array, :text}
    end
  end
end

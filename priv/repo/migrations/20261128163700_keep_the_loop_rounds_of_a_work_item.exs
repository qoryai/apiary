defmodule Apiary.Repo.Migrations.KeepTheLoopRoundsOfAWorkItem do
  use Ecto.Migration

  # `stage_loop_rounds` of `work_items`: the round that each loop of the stage's sequence
  # ended with in this pass of the sequence, by the loop's index, such as `{"0": 2}`
  # (`Apiary.Stages.Runner`, `loop_rounds`). A failed output check or Run another round
  # that starts a loop again counts from that round. A work item placed before this
  # column has none, and such a restart counts from `stage_round`, as before.
  def change do
    alter table(:work_items) do
      add :stage_loop_rounds, :map, null: false, default: %{}
    end
  end
end

defmodule Apiary.Repo.Migrations.KeepTheCriteriaOfANote do
  use Ecto.Migration

  # `criteria` of `gate_decisions` and of `escalations`: the ids of the acceptance criteria
  # (`ac-3`) that a person's note changes, as they ticked them, in the order of the
  # criteria; empty for none. The next run may change only those criteria
  # (`Apiary.Stages.NoteCriteria`). The default fills each row stored before this column
  # with an empty list. Rolling back drops the columns.
  def change do
    alter table(:gate_decisions) do
      add :criteria, {:array, :text}, null: false, default: []
    end

    alter table(:escalations) do
      add :criteria, {:array, :text}, null: false, default: []
    end
  end
end

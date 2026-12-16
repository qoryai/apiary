defmodule Apiary.Repo.Migrations.KeepWhenAPersonLastSawAGateAsk do
  use Ecto.Migration

  # `gate_views`: when each person last saw the gate of a work item's process row asking
  # (`Apiary.Stages.GateView`), one row per row and person. The gate card lists the
  # changes made since. A mark goes with its process row and with the person's account.
  # Down drops the table.
  def change do
    create table(:gate_views, primary_key: false) do
      add :work_item_process_id,
          references(:work_item_processes, type: :binary_id, on_delete: :delete_all),
          primary_key: true

      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :seen_at, :utc_datetime_usec, null: false
    end

    create index(:gate_views, [:user_id])
  end
end

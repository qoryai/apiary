defmodule Apiary.Repo.Migrations.KeepTheRunACommentWentTo do
  use Ecto.Migration

  # The run that reads a comment from outside once a member clicked Run another round on
  # it (`Apiary.Facts.Comments`): the run of the list's `feedback` entry or the escalation's
  # next round that the act queued, or the run that went on and read the note at its next
  # session. `acted_dispatch_run_id`, NULL before an act and for an act that worked like
  # Request changes, whatever that started. A run is deleted only with
  # its work item, its workspace or its organisation, which take the record with them, so
  # `ON DELETE SET NULL` never leaves an acted record without its run; it only lets the
  # purge delete runs before records (`Apiary.Deletion.Tables`). The key is added NOT
  # VALID, so adding it scans no row; the next migration validates it. The partial index
  # serves the key when a run is deleted.
  def change do
    alter table(:work_item_facts) do
      add :acted_dispatch_run_id,
          references(:dispatch_runs, type: :binary_id, on_delete: :nilify_all, validate: false)
    end

    create index(:work_item_facts, [:acted_dispatch_run_id],
             where: "acted_dispatch_run_id IS NOT NULL"
           )
  end
end

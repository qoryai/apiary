defmodule Apiary.Repo.Migrations.KeepWhatASessionRanFor do
  use Ecto.Migration

  # What a session of a run ran for, kept on `shared_run_sessions`:
  #
  #   * `source`: `stage` for a session of an entry of the run's stage, `list` for a
  #     session of a process that starts besides at take in. Every row from
  #     before is a stage session, so the column's default fills them, and a writer that
  #     names no source writes a stage session. The row with `sequence` 0, which keeps
  #     the answer to the request before the first session and is no session, gets
  #     `stage` too: every such answer so far started a session of the stage.
  #   * `list_entry_id`: the id of the list entry of a `list` session, null for a `stage`
  #     session.
  #   * `stage_entry` and `round`, the session's place in the stage's sequence, may now
  #     be null, and are for a `list` session alone: it has no place there. `workflow`
  #     stays set for both.
  #   * `still_open`: for a `list` session, whether the requests since it still showed its
  #     entry's fact open and not handled; null until a request says.
  #
  # A row does not keep its stage.
  #
  # `work_item_facts.handled_at` is when a session handled the fact; null until then.
  #
  # The checks are added valid, in the migration's one transaction: the table is scanned
  # under the lock that adds the columns, and every row from before passes, as `stage`
  # with no entry.
  def up do
    alter table(:shared_run_sessions) do
      add :source, :text, null: false, default: "stage"
      add :list_entry_id, :text
      add :still_open, :boolean
    end

    create constraint(:shared_run_sessions, :shared_run_sessions_source_check,
             check: "source IN ('stage', 'list')"
           )

    create constraint(:shared_run_sessions, :shared_run_sessions_list_entry_id_check,
             check: "(list_entry_id IS NOT NULL) = (source = 'list')"
           )

    execute "ALTER TABLE shared_run_sessions ALTER COLUMN stage_entry DROP NOT NULL"
    execute "ALTER TABLE shared_run_sessions ALTER COLUMN round DROP NOT NULL"

    create constraint(:shared_run_sessions, :shared_run_sessions_place_check,
             check:
               "(stage_entry IS NULL) = (source = 'list') AND (round IS NULL) = (source = 'list') AND (loop_entry IS NULL OR source <> 'list')"
           )

    alter table(:work_item_facts) do
      add :handled_at, :utc_datetime_usec
    end
  end

  # Rolled back, the rows of list sessions are deleted: the code from before reads every
  # row as a session of the stage. The columns go with what they kept, and every row
  # left has a place again.
  def down do
    alter table(:work_item_facts) do
      remove :handled_at
    end

    execute "DELETE FROM shared_run_sessions WHERE source = 'list'"

    drop constraint(:shared_run_sessions, :shared_run_sessions_place_check)
    execute "ALTER TABLE shared_run_sessions ALTER COLUMN stage_entry SET NOT NULL"
    execute "ALTER TABLE shared_run_sessions ALTER COLUMN round SET NOT NULL"
    drop constraint(:shared_run_sessions, :shared_run_sessions_list_entry_id_check)
    drop constraint(:shared_run_sessions, :shared_run_sessions_source_check)

    alter table(:shared_run_sessions) do
      remove :still_open
      remove :list_entry_id
      remove :source
    end
  end
end

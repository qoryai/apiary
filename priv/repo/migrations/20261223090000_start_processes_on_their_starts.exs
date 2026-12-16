defmodule Apiary.Repo.Migrations.StartProcessesOnTheirStarts do
  use Ecto.Migration

  # A work item can be in several processes at once, one row of `work_item_processes` for
  # each start of each.
  #
  #   * `work_items.taken_in_work_item_process_id`: the row of the process whose stage the
  #     take in picked, where the pages and the runner read the work item's place. No key:
  #     a row that goes leaves the work item in no place. Each work item gets the row it
  #     has.
  #   * `work_item_processes.ended_at`: when the process ended at its last stage, NULL
  #     while it runs; a start after the end makes a new row. One row per work item and
  #     process has none (`work_item_processes_live_index`). The rows of work items that
  #     finished or were closed get their close time.
  #   * `work_item_processes.chain`: the starts in a row that results of other processes
  #     caused, up to this one, 0 for a start that a person, an event or a take in made.
  #   * `dispatch_runs.trigger` and `started_by`: what started the run's process, as the
  #     run's documents have them, NULL for a run that nothing recorded a trigger for.
  #   * `work_item_facts.handled_by`: when a session of each process handled the record,
  #     by the process's id, as one event can start several processes; `started_by`, the
  #     run and process whose result opened a `process.start` record.
  #
  # Down keeps each work item's taken-in row alone and drops the columns.
  @triggers ~w(take_in event feedback process member)

  def up do
    alter table(:work_items) do
      add :taken_in_work_item_process_id, :binary_id
    end

    alter table(:work_item_processes) do
      add :ended_at, :utc_datetime_usec
      add :chain, :integer, null: false, default: 0
    end

    alter table(:dispatch_runs) do
      add :trigger, :text
      add :started_by, :map
    end

    alter table(:work_item_facts) do
      add :handled_by, :map, null: false, default: %{}
      add :started_by, :map
    end

    create constraint(:work_item_processes, :work_item_processes_chain_check, check: "chain >= 0")

    triggers = Enum.map_join(@triggers, ", ", &"'#{&1}'")

    create constraint(:dispatch_runs, :dispatch_runs_trigger_check,
             check:
               "(trigger IS NULL OR trigger IN (#{triggers})) " <>
                 "AND (started_by IS NULL OR trigger IS NOT NULL)"
           )

    drop unique_index(:work_item_processes, [:work_item_id, :process_id],
           where: "work_item_id IS NOT NULL"
         )

    create unique_index(:work_item_processes, [:work_item_id, :process_id],
             where: "work_item_id IS NOT NULL AND ended_at IS NULL",
             name: :work_item_processes_live_index
           )

    execute("""
    UPDATE work_items AS w SET taken_in_work_item_process_id = p.id
    FROM work_item_processes AS p
    WHERE p.work_item_id = w.id
    """)

    # The process of a work item that finished or that a member closed has ended.
    execute("""
    UPDATE work_item_processes AS p SET ended_at = COALESCE(w.closed_at, p.updated_at)
    FROM work_items AS w
    WHERE p.work_item_id = w.id AND (w.state = 'closed' OR p.stage_state = 'done')
    """)
  end

  def down do
    execute("""
    DELETE FROM work_item_processes AS p
    WHERE p.work_item_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM work_items AS w WHERE w.taken_in_work_item_process_id = p.id
    )
    """)

    drop index(:work_item_processes, [:work_item_id, :process_id],
           name: :work_item_processes_live_index
         )

    create unique_index(:work_item_processes, [:work_item_id, :process_id],
             where: "work_item_id IS NOT NULL"
           )

    drop constraint(:dispatch_runs, :dispatch_runs_trigger_check)
    drop constraint(:work_item_processes, :work_item_processes_chain_check)

    alter table(:work_item_facts) do
      remove :handled_by
      remove :started_by
    end

    alter table(:dispatch_runs) do
      remove :trigger
      remove :started_by
    end

    alter table(:work_item_processes) do
      remove :ended_at
      remove :chain
    end

    alter table(:work_items) do
      remove :taken_in_work_item_process_id
    end
  end
end

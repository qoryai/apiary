defmodule Apiary.Repo.Migrations.LockThePlaceARunWrites do
  use Ecto.Migration

  # `write_places`: each place that a run with access `write` wrote, one row per
  # organisation, collection and path (`Apiary.Dispatches.WritePlace`). `dispatch_run_id`
  # is the run of the queue that took the place last: it holds the place while it is
  # claimed or handed over. It has no key to `dispatch_runs`: a run gone with its
  # workspace holds nothing, as no run of the queue has its id. `pushed_head` is the last
  # commit a run reported it pushed to the place, with `pushed_at`, NULL before the first.
  #
  # `write_path` of `run_pushed_commits`: the place the commit moved, with `collection`, as
  # the run reported both. A row stored before has its work item's place, by today's rule
  # of the workspace types (`fill_write_paths/0`): every run then pushed there. A row
  # whose run has no work item any more is deleted. Then the column is NOT NULL, and a
  # commit is stored once per run and place. Down keeps the first row of each run,
  # repository and commit.
  def up do
    create table(:write_places, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :collection, :text, null: false
      add :path, :text, null: false
      add :dispatch_run_id, :binary_id
      add :pushed_head, :text
      add :pushed_at, :utc_datetime_usec
    end

    create unique_index(:write_places, [:organisation_id, :collection, :path])
    create index(:write_places, [:dispatch_run_id], where: "dispatch_run_id IS NOT NULL")

    create constraint(:write_places, :write_places_pushed_head_check,
             check:
               "pushed_head IS NULL OR (pushed_head ~ '^([0-9a-f]{40}|[0-9a-f]{64})$' AND pushed_at IS NOT NULL)"
           )

    alter table(:run_pushed_commits) do
      add :write_path, :text
    end

    fill_write_paths()

    execute "DELETE FROM run_pushed_commits WHERE write_path IS NULL"
    execute "ALTER TABLE run_pushed_commits ALTER COLUMN write_path SET NOT NULL"

    drop unique_index(:run_pushed_commits, [:run_id, :system, :path, :commit])

    create unique_index(:run_pushed_commits, [
             :run_id,
             :collection,
             :write_path,
             :system,
             :path,
             :commit
           ])
  end

  def down do
    drop unique_index(:run_pushed_commits, [
           :run_id,
           :collection,
           :write_path,
           :system,
           :path,
           :commit
         ])

    execute """
    DELETE FROM run_pushed_commits c USING run_pushed_commits k
    WHERE c.run_id = k.run_id AND c.system = k.system AND c.path = k.path
      AND c.commit = k.commit AND c.sequence > k.sequence
    """

    create unique_index(:run_pushed_commits, [:run_id, :system, :path, :commit])

    alter table(:run_pushed_commits) do
      remove :write_path
    end

    drop table(:write_places)
  end

  # Writes each stored row's place: its work item's, by the rule of every workspace type
  # as this migration runs, frozen here so that a later change to the types changes
  # nothing it does. The software type, and the type a workspace with any other domain
  # falls back to, write `qory/` and the work item's id.
  defp fill_write_paths do
    execute """
    UPDATE run_pushed_commits c SET write_path = 'qory/' || w.public_id
    FROM runs r, dispatch_runs d, work_items w
    WHERE r.id = c.run_id AND d.id = r.dispatch_run_id AND w.id = d.work_item_id
      AND w.public_id IS NOT NULL
    """
  end
end

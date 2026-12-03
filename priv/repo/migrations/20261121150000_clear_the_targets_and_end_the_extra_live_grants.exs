defmodule Apiary.Repo.Migrations.ClearTheTargetsAndEndTheExtraLiveGrants do
  use Ecto.Migration

  # Deletes the data that the two migrations after this one fail on:
  # 20261121160000 allows one live grant per connection, and 20261122090000 adds columns
  # to `targets` that are NOT NULL with no default, and needs a collection ref on every
  # row with a target system.
  #
  # - `targets`: every row is deleted. Its foreign keys delete the target's settings with
  #   it (`model_choices`, `model_choice_fallbacks`, `policy_rules`, `run_configurations`,
  #   `composed_run_configurations`, `stacks`, `target_pins`, `time_limits` and
  #   `variables`), and set to NULL `target_id` of `runs`, `run_target_writes` and
  #   `session_records`, and `stack_id` of `run_harnesses` for a target's stack. A run
  #   keeps `target_system` and `target_path`.
  # - `source_collections`, `source_items` and `work_items`: `target_system` and
  #   `target_path` are set to NULL.
  # - `adapter_grants`: in each connection, every live grant except the newest (the latest
  #   `inserted_at`, then the greatest `id`) ends with the reason `adapter_reported`, the
  #   reason for a grant whose connection stays. Its collections and its rule stay.
  #
  # Set each workspace's target again after the upgrade.
  def up do
    execute "DELETE FROM targets"

    for table <- ~w(source_collections source_items work_items) do
      execute "UPDATE #{table} SET target_system = NULL, target_path = NULL " <>
                "WHERE target_system IS NOT NULL OR target_path IS NOT NULL"
    end

    execute """
    UPDATE adapter_grants AS g
    SET state = 'ended', ended_at = now(), ended_reason = 'adapter_reported', updated_at = now()
    FROM (
      SELECT id, row_number() OVER (
        PARTITION BY connection_id ORDER BY inserted_at DESC, id DESC
      ) AS rank
      FROM adapter_grants
      WHERE ended_at IS NULL
    ) AS live
    WHERE g.id = live.id AND live.rank > 1
    """
  end

  # Rolled back, nothing changes: the deleted rows and the ended grants cannot come back.
  def down, do: :ok
end

defmodule Apiary.Repo.Migrations.ValidateTheChangeRequestARunNames do
  use Ecto.Migration

  # Validates the key and the checks that the migration before this one added NOT VALID:
  # each a scan that takes no lock that blocks writes to its table. No row there before
  # names a change request or has the cause `change_request_unwritable`. Down leaves them
  # as they are; the migration before this one drops them.
  @checks [
    dispatch_runs: :dispatch_runs_named_change_request_id_fkey,
    dispatch_runs: :dispatch_runs_end_cause_check,
    dispatch_runs: :dispatch_runs_result_outcome_check,
    dispatch_runs: :dispatch_runs_result_outcome_error_check,
    dispatches: :dispatches_end_cause_check
  ]

  def up do
    for {table, name} <- @checks,
        do: execute("ALTER TABLE #{table} VALIDATE CONSTRAINT #{name}")
  end

  def down, do: :ok
end

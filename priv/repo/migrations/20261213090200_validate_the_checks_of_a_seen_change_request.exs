defmodule Apiary.Repo.Migrations.ValidateTheChecksOfASeenChangeRequest do
  use Ecto.Migration

  # Validates the checks and the key that the migration before this one added NOT VALID:
  # a scan that takes no lock that blocks writes to `change_requests`. Every row passes
  # them: each row there before has the origin `run`, a work item, a workspace of its
  # organisation, and NULL in each new column. Down leaves them as they are; the migration
  # before this one drops them.
  @constraints ~w(
    change_requests_workspace_id_fkey
    change_requests_origin_check
    change_requests_origin_work_item_check
    change_requests_seen_check
    change_requests_seen_fields_check
  )

  def up do
    for constraint <- @constraints,
        do: execute("ALTER TABLE change_requests VALIDATE CONSTRAINT #{constraint}")
  end

  def down, do: :ok
end

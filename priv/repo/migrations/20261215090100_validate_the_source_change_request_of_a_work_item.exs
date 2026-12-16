defmodule Apiary.Repo.Migrations.ValidateTheSourceChangeRequestOfAWorkItem do
  use Ecto.Migration

  # Validates the check and the key that the migration before this one added NOT VALID: a
  # scan that takes no lock that blocks writes to `work_items`. Every row passes them: a
  # row there before has no source, and passed the check as it was. Down leaves them as
  # they are; the migration before this one drops them.
  @constraints ~w(work_items_test_check work_items_source_change_request_id_fkey)

  def up do
    for constraint <- @constraints,
        do: execute("ALTER TABLE work_items VALIDATE CONSTRAINT #{constraint}")
  end

  def down, do: :ok
end

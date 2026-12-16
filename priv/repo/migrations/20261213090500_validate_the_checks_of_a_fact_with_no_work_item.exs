defmodule Apiary.Repo.Migrations.ValidateTheChecksOfAFactWithNoWorkItem do
  use Ecto.Migration

  # Validates the checks and the key that the migration before this one added NOT VALID:
  # a scan that takes no lock that blocks writes to `work_item_facts`. Every row passes
  # them: each row there before has a workspace of its organisation, a subject that the
  # earlier check allowed, and no `url`. Down leaves them as they are; the migration
  # before this one drops them.
  @constraints ~w(
    work_item_facts_workspace_id_fkey
    work_item_facts_subject_check
    work_item_facts_workspace_check
    work_item_facts_url_check
  )

  def up do
    for constraint <- @constraints,
        do: execute("ALTER TABLE work_item_facts VALIDATE CONSTRAINT #{constraint}")
  end

  def down, do: :ok
end

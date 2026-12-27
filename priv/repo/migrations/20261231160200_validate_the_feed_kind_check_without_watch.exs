defmodule Apiary.Repo.Migrations.ValidateTheFeedKindCheckWithoutWatch do
  use Ecto.Migration

  # Validates the check the migration before this one added NOT VALID: a scan that takes
  # no lock that blocks writes to `adapter_feed`. Every row passes it, as that migration
  # deleted the rows of the kind it no longer takes. Down leaves the check as it is; the
  # migration before this one replaces it.
  def up do
    execute "ALTER TABLE adapter_feed VALIDATE CONSTRAINT adapter_feed_kind_check"
  end

  def down, do: :ok
end

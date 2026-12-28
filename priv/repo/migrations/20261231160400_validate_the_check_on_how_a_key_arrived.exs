defmodule Apiary.Repo.Migrations.ValidateTheCheckOnHowAKeyArrived do
  use Ecto.Migration

  # Validates the check the migration before this one added NOT VALID: a scan that takes
  # no lock that blocks writes to `access_keys`. Every row passes it, as it takes all the
  # check before it took. Down leaves the check as it is; the migration before this one
  # replaces it.
  def up do
    execute "ALTER TABLE access_keys VALIDATE CONSTRAINT access_keys_arrived_by_check"
  end

  def down, do: :ok
end

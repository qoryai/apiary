defmodule Apiary.Repo.Migrations.KeepWhenASignInRenewalWasAsked do
  use Ecto.Migration

  # When a run's gateway first asked to renew a sign-in's stored token after the provider
  # returned 401 to it (`Apiary.ModelKeys.Login`, `renewal_asked_at`); nil for a sign-in
  # no renewal was asked for. Down drops the column.
  def change do
    alter table(:model_key_logins) do
      add :renewal_asked_at, :utc_datetime_usec
    end
  end
end

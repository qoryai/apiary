defmodule Apiary.Repo.Migrations.CreateApplicationSignIns do
  use Ecto.Migration

  # - `application_assertions`: the assertions the applications already used, so none works
  #   twice. A row goes once its assertion would be refused by its time.
  # - `application_sign_ins`: one row for each sign-in of a person to an application, from
  #   its code to its last refresh token, of which there are only hashes. It holds the
  #   session of the person here; the row goes when the session has ended.
  #
  # Both go with the application.
  def change do
    create table(:application_assertions, primary_key: false) do
      add :application_id,
          references(:connected_applications, type: :binary_id, on_delete: :delete_all),
          primary_key: true

      add :jti_hash, :binary, primary_key: true
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:application_assertions, [:expires_at])

    create table(:application_sign_ins, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :application_id,
          references(:connected_applications, type: :binary_id, on_delete: :delete_all),
          null: false

      add :session_id, :binary_id, null: false
      add :scopes, {:array, :text}, null: false
      add :nonce, :text
      add :code_challenge, :text
      add :code_hash, :binary
      add :code_expires_at, :utc_datetime_usec
      add :refresh_hash, :binary
      add :previous_refresh_hash, :binary
      add :refreshed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:application_sign_ins, [:application_id])
  end
end

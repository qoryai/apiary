defmodule Apiary.Repo.Migrations.CreateConnectedApplications do
  use Ecto.Migration

  # - `connected_applications`: the applications that people open with their account on this
  #   instance. `address` is the name an application calls itself by when it signs a person
  #   in, so it is there once. `public_key` is a JWK, the public half alone.
  # - `application_signing_keys`: the RSA keys that sign what the applications read of a
  #   person. The private half is encrypted under the key `encryption_key_id` names.
  #
  # Both are the instance's: neither has an organisation.
  def change do
    create table(:connected_applications, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      add :address, :text, null: false
      add :return_address, :text, null: false
      add :public_key, :map, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:connected_applications, [:address])

    create table(:application_signing_keys, primary_key: false) do
      add :kid, :text, primary_key: true
      add :public_key, :binary, null: false
      add :private_key_ciphertext, :binary, null: false
      add :encryption_key_id, :text, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end
end

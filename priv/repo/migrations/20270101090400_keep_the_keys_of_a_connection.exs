defmodule Apiary.Repo.Migrations.KeepTheKeysOfAConnection do
  use Ecto.Migration

  # The keys that an adapter stores for one organisation's connection to it,
  # `adapter_connection_secrets` (`Apiary.Adapters.ConnectionSecrets`): one row for each
  # key, its `name`, and its value encrypted under the organisation's data key, as a nonce
  # and a ciphertext. An upload replaces every row of its connection, so all of them have
  # one `inserted_at`, when the set was stored. The composite keys hold a row to the
  # organisation and the adapter of its connection, and to that organisation's data key.
  #
  # A connection may now end with the reason `uninstalled`, when a person uninstalls the
  # integration.
  @reasons "'adapter_reported', 'organisation_deleted', 'integration_deleted', 'replaced'"

  def up do
    create table(:adapter_connection_secrets, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :adapter_id, references(:nodes, type: :binary_id, on_delete: :nothing), null: false

      add :connection_id,
          references(:adapter_connections,
            type: :binary_id,
            with: [organisation_id: :organisation_id, adapter_id: :adapter_id],
            match: :full,
            on_delete: :nothing
          ),
          null: false

      add :organisation_data_key_id,
          references(:organisation_data_keys,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :nothing
          ),
          null: false

      add :name, :text, null: false
      add :nonce, :binary, null: false
      add :ciphertext, :binary, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:adapter_connection_secrets, [:connection_id, :name])
    create index(:adapter_connection_secrets, [:organisation_id])
    create index(:adapter_connection_secrets, [:adapter_id])
    create index(:adapter_connection_secrets, [:organisation_data_key_id])
    create index(:adapter_connection_secrets, [:inserted_at])

    create constraint(:adapter_connection_secrets, :adapter_connection_secrets_name_check,
             check: "name ~ '^[a-z0-9][a-z0-9_.-]{0,63}$'"
           )

    reasons(@reasons <> ", 'uninstalled'")
  end

  # Rolled back, the keys go, and an uninstalled connection keeps its end, as one that its
  # adapter reported.
  def down do
    execute "UPDATE adapter_connections SET ended_reason = 'adapter_reported' WHERE ended_reason = 'uninstalled'"
    reasons(@reasons)
    drop table(:adapter_connection_secrets)
  end

  defp reasons(reasons) do
    drop constraint(:adapter_connections, :adapter_connections_ended_reason_check)

    create constraint(:adapter_connections, :adapter_connections_ended_reason_check,
             check:
               "(ended_at IS NULL) = (ended_reason IS NULL) AND (ended_reason IS NULL OR " <>
                 "ended_reason IN (#{reasons}))"
           )
  end
end

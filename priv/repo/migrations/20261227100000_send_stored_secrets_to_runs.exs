defmodule Apiary.Repo.Migrations.SendStoredSecretsToRuns do
  use Ecto.Migration

  # A stored secret of any level reaches a run (`Apiary.Runs.RunSecrets`).
  #
  # `secret_package_sources`, a secret's hosts (`Apiary.Secrets.PackageSource`): `paths`
  # may be NULL, every path of the hosts, and `reads_only` says the gateway also sets the
  # value on the GET and HEAD requests of a run's steps, which needs paths.
  #
  # `run_secrets` replaces `run_package_sources`: the secrets a run's claim gave the run,
  # one row each, written once and never changed, deleted with the run.
  #
  # - `position`, from 1, unique per run;
  # - `kind`: `credential`, a secret with hosts, whose `name` is `secret-<position>`, the
  #   run configuration's credential name, with its `apply` items, its `placeholder`, the
  #   secret's name, and `steps`, `read` or NULL; or `session`, a secret without hosts,
  #   whose `name` is the secret's name in the run configuration's `session_secrets`, with
  #   no `apply`, `placeholder` or `steps`;
  # - `secret_id`: the secret, NULL once it is deleted;
  # - `target_id`: the target the claim read the secret for, NULL for a run without one:
  #   the secrets request reads the secret in that target's chain alone;
  # - `fingerprint`: the SHA-256 of the nonce and the ciphertext the secret's value had at
  #   the claim, 32 bytes. No row has a value.
  #
  # The rows of `run_package_sources` are not carried over. Rolled back, `run_secrets`
  # goes, `run_package_sources` comes back empty, and the hosts' new columns go: a row
  # without paths goes too.
  @paths """
  cardinality(paths) BETWEEN 1 AND 32
  AND array_position(paths, NULL) IS NULL
  AND array_to_string(paths, chr(10)) ~ '^/[^\\n]*(\\n/[^\\n]*)*$'
  AND cardinality(string_to_array(array_to_string(paths, chr(10)), chr(10))) = cardinality(paths)
  """

  def up do
    drop constraint(:secret_package_sources, :secret_package_sources_paths_check)

    alter table(:secret_package_sources) do
      modify :paths, {:array, :text}, null: true, from: {{:array, :text}, null: false}
      add :reads_only, :boolean, null: false, default: false
    end

    create constraint(:secret_package_sources, :secret_package_sources_paths_check,
             check: "paths IS NULL OR (#{@paths})"
           )

    create constraint(:secret_package_sources, :secret_package_sources_reads_only_check,
             check: "NOT reads_only OR paths IS NOT NULL"
           )

    drop table(:run_package_sources)

    create table(:run_secrets, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :run_id, references(:runs, type: :binary_id, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :kind, :text, null: false
      add :name, :text, null: false
      add :secret_id, references(:secrets, type: :binary_id, on_delete: :nilify_all)
      add :target_id, references(:targets, type: :binary_id, on_delete: :nilify_all)
      add :fingerprint, :binary, null: false
      add :apply, :jsonb
      add :placeholder, :text
      add :steps, :text
    end

    create unique_index(:run_secrets, [:run_id, :position])
    create unique_index(:run_secrets, [:run_id, :name])
    create index(:run_secrets, [:secret_id], where: "secret_id IS NOT NULL")
    create index(:run_secrets, [:target_id], where: "target_id IS NOT NULL")

    create constraint(:run_secrets, :run_secrets_entry_check,
             check: """
             position >= 1
             AND octet_length(fingerprint) = 32
             AND (
               (kind = 'credential'
                AND name = 'secret-' || position
                AND placeholder ~ '^[A-Za-z_][A-Za-z0-9_]{0,127}$'
                AND (steps IS NULL OR steps = 'read')
                AND jsonb_typeof(apply) = 'array'
                AND jsonb_array_length(apply) BETWEEN 1 AND 16
                AND NOT jsonb_path_exists(apply, '$[*] ? (@.type() != "object")'))
               OR
               (kind = 'session'
                AND name ~ '^[A-Za-z_][A-Za-z0-9_]{0,127}$'
                AND apply IS NULL AND placeholder IS NULL AND steps IS NULL)
             )
             """
           )
  end

  def down do
    drop table(:run_secrets)

    create table(:run_package_sources, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :run_id, references(:runs, type: :binary_id, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :name, :text, null: false
      add :secret_id, references(:secrets, type: :binary_id, on_delete: :nilify_all)
      add :fingerprint, :binary, null: false
      add :apply, :jsonb, null: false
    end

    create unique_index(:run_package_sources, [:run_id, :position])
    create index(:run_package_sources, [:secret_id], where: "secret_id IS NOT NULL")

    create constraint(:run_package_sources, :run_package_sources_entry_check,
             check: """
             position >= 1
             AND name = 'package-' || position
             AND octet_length(fingerprint) = 32
             AND jsonb_typeof(apply) = 'array'
             AND jsonb_array_length(apply) BETWEEN 1 AND 16
             AND NOT jsonb_path_exists(apply, '$[*] ? (@.type() != "object")')
             """
           )

    drop constraint(:secret_package_sources, :secret_package_sources_reads_only_check)
    drop constraint(:secret_package_sources, :secret_package_sources_paths_check)
    execute "DELETE FROM secret_package_sources WHERE paths IS NULL"

    alter table(:secret_package_sources) do
      remove :reads_only
      modify :paths, {:array, :text}, null: false, from: {{:array, :text}, null: true}
    end

    create constraint(:secret_package_sources, :secret_package_sources_paths_check, check: @paths)
  end
end

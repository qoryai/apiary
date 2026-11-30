defmodule Apiary.Repo.Migrations.KeepPackageSources do
  use Ecto.Migration

  # `secret_package_sources`: the stored secrets a workspace marks as a package source
  # (`Apiary.Secrets.PackageSource`), one row per secret, deleted with the secret. The
  # secret's one value is the token; the row has where and how a gateway sets it.
  #
  # - `hosts`: 1 to 16 hosts, each a lower-case DNS name whose last label starts with a
  #   letter, or an address `a.b.c.d`;
  # - `paths`: 1 to 32 paths, each from `/`;
  # - `scheme`: `bearer`, `basic` or `header`; `username` with `basic` alone, and
  #   `header` with `header` alone.
  #
  # `run_package_sources`: the package sources a run's claim stored for the run
  # (`Apiary.Runs.RunPackageSources`), one row per marked secret of the run's workspace,
  # written once and never changed, deleted with the run.
  #
  # - `position`, from 1, unique per run, and `name`, `package-<position>`: the entry's
  #   place among the run's package sources and its credential name;
  # - `secret_id`: the secret, NULL once it is deleted;
  # - `fingerprint`: the SHA-256 of the nonce and the ciphertext the secret's value had at
  #   the claim, 32 bytes. No row has a value;
  # - `apply`: the entry's apply items as the run configuration has them, a JSON array of
  #   1 to 16 objects.
  #
  # Both tables start empty. Rolled back, both go.
  @label "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
  @name "(#{@label}\\.)*[a-z]([a-z0-9-]{0,61}[a-z0-9])?"
  @part "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])"
  @host "(#{@name}|#{@part}(\\.#{@part}){3})"

  def change do
    create table(:secret_package_sources, primary_key: false) do
      add :secret_id, references(:secrets, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :hosts, {:array, :text}, null: false
      add :paths, {:array, :text}, null: false
      add :scheme, :text, null: false
      add :username, :text
      add :header, :text
      timestamps(type: :utc_datetime_usec)
    end

    # A host has no comma, so the hosts joined by commas match the pattern only when each
    # of them does; the second line refuses one entry that reads as two.
    create constraint(:secret_package_sources, :secret_package_sources_hosts_check,
             check: """
             cardinality(hosts) BETWEEN 1 AND 16
             AND array_position(hosts, NULL) IS NULL
             AND array_to_string(hosts, ',') ~ '^#{@host}(,#{@host})*$'
             AND cardinality(string_to_array(array_to_string(hosts, ','), ',')) = cardinality(hosts)
             """
           )

    # The same for the paths, joined by line feeds: each starts with `/` and has no line
    # feed.
    create constraint(:secret_package_sources, :secret_package_sources_paths_check,
             check: """
             cardinality(paths) BETWEEN 1 AND 32
             AND array_position(paths, NULL) IS NULL
             AND array_to_string(paths, chr(10)) ~ '^/[^\\n]*(\\n/[^\\n]*)*$'
             AND cardinality(string_to_array(array_to_string(paths, chr(10)), chr(10))) = cardinality(paths)
             """
           )

    create constraint(:secret_package_sources, :secret_package_sources_scheme_check,
             check: """
             scheme IN ('bearer', 'basic', 'header')
             AND (scheme = 'basic') = (username IS NOT NULL)
             AND (scheme = 'header') = (header IS NOT NULL)
             AND (username IS NULL OR username ~ '^[^:\\s]+$')
             AND (header IS NULL OR header ~ '^[!#$%&''*+.^_`|~0-9A-Za-z-]{1,64}$')
             """
           )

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
  end
end

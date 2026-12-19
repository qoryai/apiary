defmodule Apiary.Repo.Migrations.LetAStoredSecretBelongToATarget do
  use Ecto.Migration

  # A stored secret (`Apiary.Secrets`) of a workspace may belong to one of its targets:
  # `secrets.target_id`, of the secret's workspace by the composite key, and deleted with
  # the target. Its values stay under the workspace's data key, as a workspace's secret's
  # are: no value is encrypted again.
  #
  # A name is unique whatever its case at its level: among the workspace's secrets
  # (`secrets_name_index`, now only the rows without a target), and among a target's
  # (`secrets_target_name_index`). A target's secret may have the name of its workspace's.

  def up do
    alter table(:secrets) do
      add :target_id,
          references(:targets,
            type: :binary_id,
            with: [workspace_id: :workspace_id],
            on_delete: :delete_all
          )
    end

    execute "ALTER TABLE secrets ADD CONSTRAINT secrets_target_needs_a_workspace CHECK (target_id IS NULL OR workspace_id IS NOT NULL)"

    drop index(:secrets, [:organisation_id, :workspace_id, "lower(name)"],
           name: :secrets_name_index
         )

    create unique_index(:secrets, [:organisation_id, :workspace_id, "lower(name)"],
             where: "target_id IS NULL",
             name: :secrets_name_index
           )

    create unique_index(:secrets, [:target_id, "lower(name)"],
             where: "target_id IS NOT NULL",
             name: :secrets_target_name_index
           )
  end

  def down do
    drop index(:secrets, [:target_id, "lower(name)"], name: :secrets_target_name_index)

    drop index(:secrets, [:organisation_id, :workspace_id, "lower(name)"],
           name: :secrets_name_index
         )

    create unique_index(:secrets, [:organisation_id, :workspace_id, "lower(name)"],
             name: :secrets_name_index
           )

    execute "ALTER TABLE secrets DROP CONSTRAINT secrets_target_needs_a_workspace"

    alter table(:secrets) do
      remove :target_id
    end
  end
end

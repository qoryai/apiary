defmodule Apiary.Repo.Migrations.LetAStoredSecretBeLocked do
  use Ecto.Migration

  # A stored secret of an organisation or of a workspace may lock its name against the
  # levels below it, as a variable does: `secrets.locked`, false for every row there. A
  # target's secret is never locked (`secrets_locked_is_not_a_targets`).

  def change do
    alter table(:secrets) do
      add :locked, :boolean, null: false, default: false
    end

    create constraint(:secrets, :secrets_locked_is_not_a_targets,
             check: "NOT locked OR target_id IS NULL"
           )
  end
end

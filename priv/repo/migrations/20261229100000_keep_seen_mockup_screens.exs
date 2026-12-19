defmodule Apiary.Repo.Migrations.KeepSeenMockupScreens do
  use Ecto.Migration

  # The screens of a mockup of pages that a person opened in its frame, one row per person,
  # version and screen (`Apiary.Artifacts.SeenScreens`). A new version has no rows, so its
  # screens start unseen. The rows go with their version, their workspace and their person.
  def change do
    create table(:seen_mockup_screens, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :workspace_id,
          references(:workspaces,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :version_id, :binary_id, null: false
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :screen, :text, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    execute(
      """
      ALTER TABLE seen_mockup_screens ADD CONSTRAINT seen_mockup_screens_version_id_fkey
        FOREIGN KEY (version_id, workspace_id) REFERENCES artifact_versions (id, workspace_id)
        MATCH FULL ON DELETE CASCADE ON UPDATE CASCADE
      """,
      "ALTER TABLE seen_mockup_screens DROP CONSTRAINT seen_mockup_screens_version_id_fkey"
    )

    # Led by the version, so deleting a version finds its rows by this index.
    create unique_index(:seen_mockup_screens, [:version_id, :user_id, :screen],
             name: :seen_mockup_screens_once_index
           )

    create index(:seen_mockup_screens, [:organisation_id, :workspace_id])
    create index(:seen_mockup_screens, [:user_id])

    # A screen's id as `screens.json` has it (`priv/schemas/artifacts/mockup.schema.json`).
    create constraint(:seen_mockup_screens, :seen_mockup_screens_screen_check,
             check: "screen ~ '^[a-z0-9][a-z0-9-]{0,31}$'"
           )
  end
end

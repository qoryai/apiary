defmodule Apiary.Repo.Migrations.KeepTheCommentsAPersonHasNotSent do
  use Ecto.Migration

  # `feedback_drafts`: the comments that a person wrote on the outputs of a stage and has
  # not sent (`Apiary.WorkItems.Feedback`), one row per comment. `take_in` and `stage_id`
  # are where it was written, `stage_id` null for a work item in no stage. `version_id` is
  # the output it is on, null for the whole stage, and `spot` the place in that output
  # (`Apiary.WorkItems.Spot`), null for the whole output. `change_criterion` is whether the
  # comment lets a run change the criterion of its spot. A row goes when the person sends or
  # deletes the comment, and with the person, the version, the work item and the workspace.
  # The key to the version has no workspace: the row follows its work item to another
  # workspace by the work item's key, and two keys with it would each need the other first.
  # Rolling back drops the table with the comments in it.
  def change do
    create table(:feedback_drafts, primary_key: false) do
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

      add :work_item_id, :binary_id, null: false
      add :public_id, :text, null: false
      add :author_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :take_in, :integer, null: false
      add :stage_id, :text
      add :version_id, references(:artifact_versions, type: :binary_id, on_delete: :delete_all)
      add :spot, :map
      add :text, :text, null: false
      add :change_criterion, :boolean, null: false, default: false

      timestamps(type: :utc_datetime_usec)
    end

    execute(
      """
      ALTER TABLE feedback_drafts ADD CONSTRAINT feedback_drafts_work_item_id_fkey
        FOREIGN KEY (work_item_id, workspace_id) REFERENCES work_items (id, workspace_id)
        MATCH FULL ON DELETE CASCADE ON UPDATE CASCADE
      """,
      "ALTER TABLE feedback_drafts DROP CONSTRAINT feedback_drafts_work_item_id_fkey"
    )

    create unique_index(:feedback_drafts, [:public_id])
    create index(:feedback_drafts, [:work_item_id, :author_id])
    create index(:feedback_drafts, [:organisation_id, :workspace_id])
    create index(:feedback_drafts, [:author_id])
    create index(:feedback_drafts, [:version_id])

    create constraint(:feedback_drafts, :feedback_drafts_public_id_check,
             check: "public_id ~ '^fd_[0-9a-hjkmnp-tv-z]{16}$'"
           )

    create constraint(:feedback_drafts, :feedback_drafts_text_check,
             check: "char_length(text) BETWEEN 1 AND 4000"
           )

    create constraint(:feedback_drafts, :feedback_drafts_spot_check,
             check: "spot IS NULL OR version_id IS NOT NULL"
           )

    create constraint(:feedback_drafts, :feedback_drafts_change_criterion_check,
             check: "NOT change_criterion OR (spot IS NOT NULL AND spot ? 'criterion')"
           )
  end
end

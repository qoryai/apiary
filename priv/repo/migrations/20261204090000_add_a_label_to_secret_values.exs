defmodule Apiary.Repo.Migrations.AddALabelToSecretValues do
  use Ecto.Migration

  # The name a person gives a model provider's key, at most 60 characters
  # (`Apiary.Secrets.Value.label_changeset/2`): a page shows a key by it, else by the key's
  # identity line (`Apiary.ModelKeys.Identity`). NULL for a key without one, for every key
  # saved before this column existed, and for every other value. Nothing exists to fill.
  # Down drops the column and the names with it.
  def change do
    alter table(:secret_values) do
      add :label, :text
    end
  end
end

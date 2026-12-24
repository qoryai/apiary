defmodule Apiary.Repo.Migrations.KeepTheModelLists do
  use Ecto.Migration

  # The model list of each model provider of the catalogue, as models.dev has it
  # (`Apiary.ModelChoices.ModelList`): one row per provider, by the name of its
  # description, with its models, the newest model of each family, and the day of the
  # list. The rows are the instance's and belong to no organisation. The table starts
  # empty: a provider with no row has the release's list.
  def change do
    create table(:model_lists, primary_key: false) do
      add :provider, :text, primary_key: true
      add :listed_on, :date, null: false
      add :models, :map, null: false
      add :families, :map, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:model_lists, :model_lists_objects_check,
             check: "jsonb_typeof(models) = 'object' AND jsonb_typeof(families) = 'object'"
           )
  end
end

defmodule Apiary.Repo.Migrations.KeepACollectionSDefaultRef do
  use Ecto.Migration

  # The ref that a collection's change requests merge into when they name no base, as the
  # latest listing that named the collection gave it (`default_ref`), NULL where that
  # listing gave none (`Apiary.Adapters.Collection`). A run never pushes to a change
  # request whose `write_path` is that ref (`Apiary.Dispatches.WritableChanges`).
  def change do
    alter table(:source_collections) do
      add :default_ref, :text
    end
  end
end

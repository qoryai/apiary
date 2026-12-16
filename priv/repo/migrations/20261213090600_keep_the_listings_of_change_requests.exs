defmodule Apiary.Repo.Migrations.KeepTheListingsOfChangeRequests do
  use Ecto.Migration

  # `change_request_listings` (`Apiary.ChangeRequests.Listing`): one row for each listing
  # of the change requests of a collection that an adapter sends in parts, by the
  # listing's id, so that a part that disagrees with the parts before it is refused. The
  # row goes a day after its first part. Its columns and checks are those of
  # `source_item_listings` (20261017143000), in a separate table: a listing of change
  # requests and a listing of items of one collection may have the same id.
  def change do
    create table(:change_request_listings, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :organisation_id,
          references(:organisations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :collection_id,
          references(:source_collections,
            type: :binary_id,
            with: [organisation_id: :organisation_id],
            match: :full,
            on_delete: :nothing
          ),
          null: false

      add :external_id, :text, null: false
      add :started_at, :utc_datetime, null: false
      add :parts, {:array, :integer}, null: false
      add :last_part, :integer
      add :completed_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:change_request_listings, [:collection_id, :external_id])
    create index(:change_request_listings, [:organisation_id])
    create index(:change_request_listings, [:inserted_at])

    create constraint(:change_request_listings, :change_request_listings_external_id_check,
             check: "char_length(external_id) BETWEEN 1 AND 200"
           )

    create constraint(:change_request_listings, :change_request_listings_parts_check,
             check:
               "source_parts_valid(parts) AND " <>
                 "(last_part IS NULL OR (last_part BETWEEN 1 AND 10000 AND last_part >= ALL(parts)))"
           )

    create constraint(:change_request_listings, :change_request_listings_completed_check,
             check: "completed_at IS NULL OR last_part IS NOT NULL"
           )
  end
end

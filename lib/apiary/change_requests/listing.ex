defmodule Apiary.ChangeRequests.Listing do
  # The bookkeeping of one listing of the change requests of a collection
  # (`POST /v1/changes-seen` with a `listing`), by the listing's id, `external_id`, unique
  # on its collection. Its fields are those of a listing of items
  # (`Apiary.Sources.Listing`).
  @moduledoc false
  use Ecto.Schema

  @typedoc "The bookkeeping of a listing of the change requests of a collection."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "change_request_listings" do
    field :external_id, :string
    field :started_at, :utc_datetime
    field :parts, {:array, :integer}
    field :last_part, :integer
    field :completed_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :collection, Apiary.Adapters.Collection
  end
end

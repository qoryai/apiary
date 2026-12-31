defmodule Apiary.Adapters.ConnectionSecret do
  # One key that an adapter stores for one organisation's connection to it
  # (`Apiary.Adapters.ConnectionSecrets`): its `name`, unique in the connection, and its
  # value encrypted under the organisation's data key
  # (`Apiary.Secrets.Cipher.connection_value_aad/4`), as a nonce and a ciphertext with its
  # tag, which `inspect` leaves out. `inserted_at` is when the connection's set was stored.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A key of a connection."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "adapter_connection_secrets" do
    field :name, :string
    field :nonce, :binary, redact: true
    field :ciphertext, :binary, redact: true

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :adapter, Apiary.Nodes.Node
    belongs_to :connection, Apiary.Adapters.Connection
    belongs_to :organisation_data_key, Apiary.Secrets.OrganisationDataKey

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

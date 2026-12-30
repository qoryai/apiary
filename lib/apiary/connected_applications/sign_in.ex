defmodule Apiary.ConnectedApplications.SignIn do
  @moduledoc """
  One sign-in of a person to a connected application (`Apiary.ConnectedApplications`), from
  its code to its last refresh token.

  A code and a refresh token are `qas_` and the base64url of the row's id and 32 random
  bytes, so a row is found by its id, and the row has the SHA-256 of the random bytes
  alone. `session_id` is the person's session here
  (`Apiary.Accounts.UserToken.session_id/1`): the person is read from it, and the sign-in
  ends with it.
  """
  use Ecto.Schema

  alias Apiary.ConnectedApplications.Application

  @prefix "qas_"

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id
  schema "application_sign_ins" do
    belongs_to :application, Application

    field :session_id, :binary_id
    field :scopes, {:array, :string}
    # Until the code is used: what the application sent with the person.
    field :nonce, :string
    field :code_challenge, :string
    field :code_hash, :binary, redact: true
    field :code_expires_at, :utc_datetime_usec
    # From then on: the refresh token, the one before it, and when that one was replaced.
    field :refresh_hash, :binary, redact: true
    field :previous_refresh_hash, :binary, redact: true
    field :refreshed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "new_token/1 is a new code or refresh token of the row `id`, with the hash to keep."
  @spec new_token(Ecto.UUID.t()) :: {String.t(), binary}
  def new_token(id) do
    secret = :crypto.strong_rand_bytes(32)

    {@prefix <> Base.url_encode64(Ecto.UUID.dump!(id) <> secret, padding: false), hash(secret)}
  end

  @doc "read_token/1 is the row's id and the hash of a code or refresh token."
  @spec read_token(term) :: {:ok, Ecto.UUID.t(), binary} | :error
  def read_token(@prefix <> encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, <<id::binary-size(16), secret::binary-size(32)>>} ->
        {:ok, Ecto.UUID.load!(id), hash(secret)}

      _other ->
        :error
    end
  end

  def read_token(_other), do: :error

  @doc "same?/2 is whether a token's hash is the one kept, in constant time; nil is none."
  @spec same?(binary | nil, binary) :: boolean
  def same?(nil, _hash), do: false
  def same?(kept, hash), do: Plug.Crypto.secure_compare(kept, hash)

  defp hash(secret), do: :crypto.hash(:sha256, secret)
end

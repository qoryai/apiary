defmodule Apiary.ConnectedApplications.Application do
  @moduledoc """
  An application connected to this instance (`Apiary.ConnectedApplications`): its name,
  which people see; its address, which is also the name it calls itself by when it signs a
  person in (the `client_id` of docs/contract/sign-in.md); the address people come back to
  once they are signed in; and its public key (`Apiary.ConnectedApplications.PublicKey`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Apiary.Adapters.Wire
  alias Apiary.ConnectedApplications.PublicKey
  alias Apiary.Repo

  @max_name 100
  # Both addresses wait in the session's cookie, of at most 4 KB, while a person logs in.
  @max_address 255

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "connected_applications" do
    field :name, :string
    field :address, :string
    field :return_address, :string
    field :public_key, :map

    timestamps(type: :utc_datetime_usec)
  end

  @doc "max_address/0 is how many characters each of the two addresses has at most."
  @spec max_address() :: pos_integer
  def max_address, do: @max_address

  @doc """
  changeset/2 is the changeset of an application's name, addresses and public key.

  Both addresses are `https` addresses of at most 255 characters, without a fragment; the
  application's has no query either, and is kept without a slash at its end, so that both
  sides have the same text. An address another application has is an error on `:address`,
  `constraint: :unique`. `public_key` is a JWK, a map or its JSON text; one that
  `Apiary.ConnectedApplications.PublicKey.read/1` refuses is an error on `:public_key`,
  with its reason as `validation:`.
  """
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(application, attrs) do
    application
    |> cast(attrs, [:name, :address, :return_address])
    |> update_change(:address, &(&1 && String.trim_trailing(&1, "/")))
    |> put_public_key(attrs)
    |> validate_required([:name, :address, :return_address, :public_key])
    |> validate_length(:name, max: @max_name, count: :codepoints)
    |> validate_name()
    |> validate_address(:address, ["?", "#"])
    |> validate_address(:return_address, ["#"])
    |> unique_constraint(:address)
  end

  @doc """
  client_id/1 is the name `application` calls itself by when it signs a person in: its
  address.
  """
  @spec client_id(t) :: String.t()
  def client_id(%__MODULE__{address: address}), do: address

  @doc "by_client_id/1 is the application that calls itself `client_id`, compared exactly."
  @spec by_client_id(term) :: t | nil
  def by_client_id(client_id) when is_binary(client_id) do
    if String.printable?(client_id), do: Repo.get_by(__MODULE__, address: client_id)
  end

  def by_client_id(_other), do: nil

  defp put_public_key(changeset, attrs) do
    case attrs do
      %{"public_key" => jwk} -> put_public_key_of(changeset, jwk)
      %{public_key: jwk} -> put_public_key_of(changeset, jwk)
      _kept -> changeset
    end
  end

  defp put_public_key_of(changeset, blank) when blank in [nil, ""],
    do: put_change(changeset, :public_key, nil)

  defp put_public_key_of(changeset, jwk) do
    case PublicKey.read(jwk) do
      {:ok, key} ->
        put_change(changeset, :public_key, key)

      {:error, reason} ->
        add_error(changeset, :public_key, "has invalid format", validation: reason)
    end
  end

  defp validate_name(changeset) do
    validate_change(changeset, :name, fn :name, name ->
      cond do
        Apiary.Names.blank?(name) -> [name: {"can't be blank", validation: :required}]
        Apiary.Names.refused?(name) -> [name: {"has invalid format", validation: :format}]
        true -> []
      end
    end)
  end

  defp validate_address(changeset, field, without) do
    changeset
    |> validate_length(field, max: @max_address)
    |> validate_change(field, fn ^field, address ->
      if Wire.url?(address) and not String.contains?(address, without),
        do: [],
        else: [{field, {"has invalid format", validation: :format}}]
    end)
  end
end

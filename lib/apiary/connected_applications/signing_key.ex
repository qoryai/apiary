defmodule Apiary.ConnectedApplications.SigningKey do
  @moduledoc """
  The key that signs what a connected application reads of a person
  (`Apiary.ConnectedApplications`): an RSA key of 2048 bits, for RS256, which the client
  libraries of the standard all read. It is not the instance's signing key
  (`Apiary.SigningKey`), which every machine pins.

  `current/0` is the newest key, made when there is none or when the newest cannot be read;
  `list/0` is every key, the newest first, whose public halves the keys address lists
  (`jwk/1`), each by its `kid`: the first 8 bytes of the SHA-256 of its
  SubjectPublicKeyInfo, in hex.

  **At rest** the private half is encrypted with AES-256-GCM (`Apiary.Secrets.Cipher`)
  under the key that `Apiary.KeyDerivation` derives for the purpose `:application_signing`,
  a random 96-bit nonce first, with the associated data

      lp("apiary-application-signing-v1") ‖ lp("application_signing_keys") ‖ lp(kid)

  so a private half copied to another row does not decrypt there. `encryption_key_id` is
  the id of the key it was encrypted under.

  Nothing here logs a key, and `inspect` shows none.
  """
  use Ecto.Schema

  import Ecto.Query

  require Logger

  alias Apiary.{KeyDerivation, Repo}
  alias Apiary.Secrets.Cipher

  @label "apiary-application-signing-v1"
  @table "application_signing_keys"
  @bits 2048

  @type t :: %__MODULE__{}

  @primary_key {:kid, :string, autogenerate: false}
  schema @table do
    field :public_key, :binary
    field :private_key_ciphertext, :binary, redact: true
    field :encryption_key_id, :string
    # The private half, decrypted, in the key `current/0` returns.
    field :private_key, :any, virtual: true, redact: true

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "list/0 is every key, the newest first, without the private half."
  @spec list() :: [t]
  def list, do: Repo.all(from k in __MODULE__, order_by: [desc: k.inserted_at, desc: k.kid])

  @doc """
  current/0 is the key that signs, with its private half in `private_key`: the newest one,
  or a new one when there is none, or when the newest one's private half cannot be read.
  """
  @spec current() :: t
  def current, do: newest() || make()

  @doc "jwk/1 is the public half of `key` as the keys address lists it."
  @spec jwk(t) :: %{String.t() => String.t()}
  def jwk(%__MODULE__{kid: kid, public_key: der}) do
    {:RSAPublicKey, n, e} =
      :public_key.pem_entry_decode({:SubjectPublicKeyInfo, der, :not_encrypted})

    %{
      "kty" => "RSA",
      "use" => "sig",
      "alg" => "RS256",
      "kid" => kid,
      "n" => n |> :binary.encode_unsigned() |> Base.url_encode64(padding: false),
      "e" => e |> :binary.encode_unsigned() |> Base.url_encode64(padding: false)
    }
  end

  defp newest do
    with %__MODULE__{} = key <- List.first(list()) do
      case decrypt(key) do
        {:ok, private_key} ->
          %{key | private_key: private_key}

        :error ->
          Logger.error(
            "the signing key of the connected applications cannot be read, kid=#{key.kid}"
          )

          nil
      end
    end
  end

  # One at a time, so that two first sign-ins make one key.
  defp make do
    {:ok, key} =
      Repo.transact(fn ->
        Repo.query!("LOCK TABLE #{@table} IN SHARE ROW EXCLUSIVE MODE")
        {:ok, newest() || insert()}
      end)

    key
  end

  defp insert do
    private_key = :public_key.generate_key({:rsa, @bits, 65_537})

    {:SubjectPublicKeyInfo, public_der, :not_encrypted} =
      :public_key.pem_entry_encode(
        :SubjectPublicKeyInfo,
        {:RSAPublicKey, elem(private_key, 2), elem(private_key, 3)}
      )

    kid =
      :crypto.hash(:sha256, public_der) |> binary_part(0, 8) |> Base.encode16(case: :lower)

    {encryption_key_id, encryption_key} = KeyDerivation.key(:application_signing)
    der = :public_key.der_encode(:RSAPrivateKey, private_key)
    {nonce, ciphertext} = Cipher.encrypt(encryption_key, aad(kid), der)

    key =
      Repo.insert!(%__MODULE__{
        kid: kid,
        public_key: public_der,
        private_key_ciphertext: nonce <> ciphertext,
        encryption_key_id: encryption_key_id
      })

    %{key | private_key: private_key}
  end

  defp decrypt(%__MODULE__{
         kid: kid,
         private_key_ciphertext: <<nonce::binary-size(12), ciphertext::binary>>,
         encryption_key_id: encryption_key_id
       }) do
    with {:ok, encryption_key} <- KeyDerivation.key(:application_signing, encryption_key_id),
         {:ok, der} <- Cipher.decrypt(encryption_key, aad(kid), nonce, ciphertext),
         do: {:ok, :public_key.der_decode(:RSAPrivateKey, der)}
  end

  defp decrypt(%__MODULE__{}), do: :error

  defp aad(kid),
    do: IO.iodata_to_binary([Cipher.lp(@label), Cipher.lp(@table), Cipher.lp(kid)])
end

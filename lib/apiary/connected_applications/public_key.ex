defmodule Apiary.ConnectedApplications.PublicKey do
  @moduledoc """
  The public key of a connected application (`Apiary.ConnectedApplications`), with which it
  proves itself: a P-256 key, as a JWK (RFC 7517) with the members `kty` (`EC`), `crv`
  (`P-256`), `x` and `y`.

  `read/1` takes the JWK as the application gives it and keeps those four members alone.
  A JWK with `d` contains the private half: it is refused, and nothing of it is kept.
  """

  @typedoc "The key as it is stored: the members `kty`, `crv`, `x` and `y`."
  @type t :: %{String.t() => String.t()}

  @doc """
  read/1 is the key of a JWK, a map or its JSON text: `{:ok, key}`; `{:error,
  :private_key}` for a JWK with a private half; `{:error, :invalid}` for anything else that
  is no P-256 public key, a point that is not on the curve among it.
  """
  @spec read(term) :: {:ok, t} | {:error, :private_key | :invalid}
  def read(text) when is_binary(text) do
    case Jason.decode(text) do
      {:ok, %{} = jwk} -> read(jwk)
      _other -> {:error, :invalid}
    end
  end

  def read(%{"d" => _private}), do: {:error, :private_key}

  def read(%{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y}) do
    key = %{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y}

    with {:ok, <<_::binary-size(32)>>} <- decode(x),
         {:ok, <<_::binary-size(32)>>} <- decode(y),
         true <- on_curve?(point(key)) do
      {:ok, key}
    else
      _not_a_key -> {:error, :invalid}
    end
  end

  def read(_other), do: {:error, :invalid}

  @doc "point/1 is the key as the uncompressed point that Erlang's `:crypto` takes."
  @spec point(t) :: <<_::520>>
  def point(%{"x" => x, "y" => y}) do
    <<4, Base.url_decode64!(x, padding: false)::binary,
      Base.url_decode64!(y, padding: false)::binary>>
  end

  @doc """
  fingerprint/1 is the key's thumbprint (RFC 7638, SHA-256, base64url): what the audit
  trail records of a key.
  """
  @spec fingerprint(t) :: String.t()
  def fingerprint(%{"kty" => kty, "crv" => crv, "x" => x, "y" => y}) do
    [{"crv", crv}, {"kty", kty}, {"x", x}, {"y", y}]
    |> Jason.OrderedObject.new()
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  defp decode(value) when is_binary(value), do: Base.url_decode64(value, padding: false)
  defp decode(_value), do: :error

  # OpenSSL reads the point before it checks a signature, and raises for one that is not on
  # the curve.
  defp on_curve?(point) do
    _verified = :crypto.verify(:ecdsa, :sha256, "", "", [point, :secp256r1])
    true
  rescue
    ErlangError -> false
  end
end

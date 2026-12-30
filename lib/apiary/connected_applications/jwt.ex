defmodule Apiary.ConnectedApplications.Jwt do
  @moduledoc """
  The two JSON Web Tokens of a sign-in to a connected application (RFC 7515, RFC 7518):
  `sign/2` signs what the application reads of a person, with RS256, and `verify/2` checks
  what the application signed, with ES256. Each algorithm is fixed here: a token's `alg`
  must be the one, and never chooses it.
  """

  alias Apiary.ConnectedApplications.{PublicKey, SigningKey}

  # The curve P-256, by its object identifier.
  @p256 {:namedCurve, {1, 2, 840, 10_045, 3, 1, 7}}

  # The longest token read, in bytes.
  @max_length 8_192

  @doc "sign/2 is the token of `claims`, signed with `key`, whose private half it has."
  @spec sign(map | Jason.OrderedObject.t(), SigningKey.t()) :: String.t()
  def sign(claims, %SigningKey{kid: kid, private_key: private_key}) when private_key != nil do
    header = Jason.OrderedObject.new([{"alg", "RS256"}, {"typ", "JWT"}, {"kid", kid}])
    input = encode(Jason.encode!(header)) <> "." <> encode(Jason.encode!(claims))
    input <> "." <> encode(:public_key.sign(input, :sha256, private_key))
  end

  @doc """
  claims/1 is the claims of a token, before its signature is checked: only for finding whose
  key checks it. `:error` for anything that is no token.
  """
  @spec claims(term) :: {:ok, map} | :error
  def claims(token) do
    with {:ok, _header, claims, _signature, _input} <- read(token), do: {:ok, claims}
  end

  @doc """
  verify/2 is the claims of a token that `public_key` signed with ES256, `:error` for any
  other, one with a `crit` header among them.
  """
  @spec verify(term, PublicKey.t()) :: {:ok, map} | :error
  def verify(token, public_key) do
    with {:ok, %{"alg" => "ES256"} = header, claims, signature, input} <- read(token),
         false <- is_map_key(header, "crit"),
         <<r::unsigned-big-256, s::unsigned-big-256>> <- signature,
         der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s}),
         point = {:ECPoint, PublicKey.point(public_key)},
         true <- :public_key.verify(input, :sha256, der, {point, @p256}) do
      {:ok, claims}
    else
      _refused -> :error
    end
  end

  defp read(token) when is_binary(token) and byte_size(token) <= @max_length do
    with [header, claims, signature] <- String.split(token, "."),
         {:ok, %{} = header_map} <- decode_object(header),
         {:ok, %{} = claims_map} <- decode_object(claims),
         {:ok, signature} <- Base.url_decode64(signature, padding: false) do
      {:ok, header_map, claims_map, signature, header <> "." <> claims}
    else
      _not_a_token -> :error
    end
  end

  defp read(_other), do: :error

  defp decode_object(part) do
    with {:ok, json} <- Base.url_decode64(part, padding: false), do: Jason.decode(json)
  end

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)
end

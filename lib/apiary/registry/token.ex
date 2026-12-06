defmodule Apiary.Registry.Token do
  @moduledoc false

  # A registry token, with the `registry` feature, which the documentation leaves out: a
  # JWT signed with ES256 under the registry signing key (`Apiary.Registry`), which the
  # registry checks against the key's certificate and never with a call to Qory Apiary.
  #
  # The header is `{"alg":"ES256","typ":"JWT","kid":…}`, `kid` the first 8 bytes of the
  # SHA-256 of the key's SubjectPublicKeyInfo in hex. The claims are `iss`, the instance's
  # public URL; `aud`, the registry's `QORY_REGISTRY`; `sub`, the run's public id; `exp`,
  # the token's lifetime after the time of issue (`lifetime_seconds/1`), always set, since
  # the registry takes a token without `exp` as one that never expires; `jti`, 16 random bytes in hex; and `access`,
  # the entries granted (`Apiary.Registry.Grant`). The registry checks neither `iss` nor
  # `aud`, nor `jti`, so a token stays valid until `exp`, also after its run ends.

  alias Apiary.Registry

  # A token that grants push lives 2 minutes: a build's push right ends mid-run
  # (`Apiary.Registry.RunAccess.rights/2`), and a token already issued stays valid until
  # its `exp`. A client fetches a new token for each push. Any other lives 15 minutes.
  @push_lifetime_seconds 120
  @lifetime_seconds 900
  # The seconds `expires_in_seconds/1` is below the lifetime. A client counts `expires_in`
  # from when it receives the token, and the registry checks `exp`, counted from the
  # second of issue, with no leeway: without the margin, a client sends a token in its
  # last second that the registry refuses with `401` and no challenge, which a client
  # does not retry.
  @expiry_margin_seconds 10

  @doc false
  # lifetime_seconds/1 is how long a token with `access` lives, in seconds: its `exp`
  # after the time of issue.
  @spec lifetime_seconds([map]) :: pos_integer
  def lifetime_seconds(access) do
    if Enum.any?(access, &("push" in &1.actions)),
      do: @push_lifetime_seconds,
      else: @lifetime_seconds
  end

  @doc false
  # expires_in_seconds/1 is the `expires_in` the token route answers for a token with
  # `access`: `lifetime_seconds/1` less 10 seconds, so a client fetches a new token before
  # the registry treats the one it has as expired.
  @spec expires_in_seconds([map]) :: pos_integer
  def expires_in_seconds(access), do: lifetime_seconds(access) - @expiry_margin_seconds

  @doc false
  # issue/4 is the JWT for the run `subject` with `access`, issued at `now`, valid for
  # `lifetime_seconds/1`.
  @spec issue(String.t(), String.t(), [map], DateTime.t()) :: String.t()
  def issue(issuer, subject, access, %DateTime{} = now) do
    %{key: key, kid: kid, service: service} = Registry.settings()

    header = Jason.OrderedObject.new([{"alg", "ES256"}, {"typ", "JWT"}, {"kid", kid}])

    claims =
      Jason.OrderedObject.new([
        {"iss", issuer},
        {"aud", service},
        {"sub", subject},
        {"exp", DateTime.to_unix(now) + lifetime_seconds(access)},
        {"jti", Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)},
        {"access", Enum.map(access, &entry/1)}
      ])

    input = encode(Jason.encode!(header)) <> "." <> encode(Jason.encode!(claims))
    input <> "." <> encode(signature(input, key))
  end

  defp entry(%{type: type, name: name, actions: actions}),
    do: Jason.OrderedObject.new([{"type", type}, {"name", name}, {"actions", actions}])

  # JWS ES256: r and s of the ECDSA signature over SHA-256, each 32 bytes big-endian
  # (RFC 7518, section 3.4).
  defp signature(input, key) do
    {:"ECDSA-Sig-Value", r, s} =
      :public_key.der_decode(:"ECDSA-Sig-Value", :public_key.sign(input, :sha256, key))

    <<r::unsigned-big-256, s::unsigned-big-256>>
  end

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)
end

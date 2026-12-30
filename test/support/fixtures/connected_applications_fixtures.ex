defmodule Apiary.ConnectedApplicationsFixtures do
  @moduledoc """
  Connected applications for tests (`Apiary.ConnectedApplications`), each with a key pair
  made for the test.
  """

  alias Apiary.{ConnectedApplications, OrganisationsFixtures, Repo}
  alias Apiary.ConnectedApplications.{Application, SigningKey}

  @doc """
  delete_applications/0 deletes every application and every key that signs, such as those
  a race (`Apiary.Races`) that was stopped half way left behind.
  """
  def delete_applications do
    for table <- [Application, SigningKey], do: Repo.delete_all(table)
    :ok
  end

  @doc "application_key/0 is a P-256 key pair as a JWK, the private half with it."
  def application_key do
    {<<4, x::binary-size(32), y::binary-size(32)>>, d} =
      :crypto.generate_key(:ecdh, :secp256r1)

    Map.new([{"x", x}, {"y", y}, {"d", d}], fn {member, bytes} ->
      {member, Base.url_encode64(bytes, padding: false)}
    end)
    |> Map.merge(%{"kty" => "EC", "crv" => "P-256"})
  end

  @doc "application_attrs/1 is what `Apiary.ConnectedApplications.create/2` takes."
  def application_attrs(attrs \\ %{}) do
    address = "https://ledger-#{System.unique_integer([:positive])}.example.com"

    Map.merge(
      %{
        name: "Books",
        address: address,
        return_address: address <> "/signed-in",
        public_key: Map.delete(application_key(), "d")
      },
      attrs
    )
  end

  @doc "application_fixture/1 is an application that an instance admin connected."
  def application_fixture(attrs \\ %{}) do
    {:ok, application} =
      ConnectedApplications.create(
        OrganisationsFixtures.instance_admin_scope(),
        application_attrs(attrs)
      )

    application
  end

  @doc """
  stored_application_fixture/1 is an application stored without its entry in the trail of
  the instance's organisation, which every test shares.
  """
  def stored_application_fixture(attrs \\ %{}),
    do: %Application{} |> Application.changeset(application_attrs(attrs)) |> Repo.insert!()

  @doc "application_with_key_fixture/1 is `application_fixture/1` with its key pair."
  def application_with_key_fixture(attrs \\ %{}) do
    key = application_key()
    {application_fixture(Map.put(attrs, :public_key, Map.delete(key, "d"))), key}
  end

  @code_verifier "a code_verifier of the tests, which is long enough to be one"

  @doc "code_verifier/0 is what `sign_in_request/1` has the challenge of."
  def code_verifier, do: @code_verifier

  @doc "sign_in_request/1 is what `Apiary.ConnectedApplications.authorize/3` takes."
  def sign_in_request(attrs \\ %{}) do
    challenge = Base.url_encode64(:crypto.hash(:sha256, @code_verifier), padding: false)

    Map.merge(
      %{scopes: ~w(openid email organisations), nonce: "a nonce", code_challenge: challenge},
      attrs
    )
  end

  @doc "session_fixture/1 is a session of `user`: its token and `session_id`."
  def session_fixture(user) do
    token = Apiary.Accounts.generate_user_session_token(user)
    %{session_id: session_id} = Apiary.Accounts.get_session(token)
    %{token: token, session_id: session_id}
  end

  @doc "assertion_claims/2 is what `application` claims to prove itself to `issuer`, now."
  def assertion_claims(application, issuer) do
    now = System.os_time(:second)

    %{
      "iss" => application.address,
      "sub" => application.address,
      "aud" => issuer,
      "iat" => now,
      "exp" => now + 30,
      "jti" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    }
  end

  @doc "sign_es256/3 is a JWT of `claims` signed with the key pair `key`, ES256."
  def sign_es256(claims, key, header \\ %{}) do
    encode = &Base.url_encode64(&1, padding: false)
    header = Map.merge(%{"alg" => "ES256", "typ" => "JWT"}, header)
    input = encode.(Jason.encode!(header)) <> "." <> encode.(Jason.encode!(claims))
    d = Base.url_decode64!(key["d"], padding: false)
    der = :crypto.sign(:ecdsa, :sha256, input, [d, :secp256r1])
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    input <> "." <> encode.(<<r::256, s::256>>)
  end
end

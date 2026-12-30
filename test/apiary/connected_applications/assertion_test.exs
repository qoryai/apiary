defmodule Apiary.ConnectedApplications.AssertionTest do
  @moduledoc """
  How a connected application proves itself (`Apiary.ConnectedApplications.Assertion`), and
  the two tokens under it (`Apiary.ConnectedApplications.Jwt`).
  """
  use Apiary.DataCase, async: true

  import Apiary.ConnectedApplicationsFixtures

  alias Apiary.ConnectedApplications.{Assertion, Jwt, SigningKey}

  @issuer "https://qory.example.com"
  @now ~U[2030-01-01 12:00:00Z]

  setup do
    {application, key} = application_with_key_fixture()
    %{application: application, key: key}
  end

  defp claims(application, changes \\ %{}) do
    now = DateTime.to_unix(@now)

    assertion_claims(application, @issuer)
    |> Map.merge(%{"iat" => now, "exp" => now + 30})
    |> Map.merge(changes)
    |> Map.reject(fn {_claim, value} -> value == :none end)
  end

  defp prove(ctx, changes) do
    ctx.application |> claims(changes) |> sign_es256(ctx.key) |> prove()
  end

  # The application proven, or why not.
  defp prove(assertion) do
    with {:error, reason, _application} <- Assertion.prove(assertion, @issuer, @now),
         do: {:error, reason}
  end

  test "proves the application, for the instance as text and as a list of one", ctx do
    id = ctx.application.id
    assert {:ok, %{id: ^id}} = prove(ctx, %{})
    assert {:ok, %{id: ^id}} = prove(ctx, %{"aud" => [@issuer]})
  end

  test "works once", ctx do
    assertion = ctx.application |> claims() |> sign_es256(ctx.key)
    assert {:ok, _application} = prove(assertion)
    assert prove(assertion) == {:error, :replayed}

    {:ok, %{"jti" => jti}} = Jwt.claims(assertion)
    assert prove(ctx, %{"jti" => jti}) == {:error, :replayed}

    # Another application's assertion with the same `jti` is another assertion.
    {other, key} = application_with_key_fixture()
    assert {:ok, _other} = prove(%{application: other, key: key}, %{"jti" => jti})
  end

  test "is refused with any claim that is wrong or missing", ctx do
    now = DateTime.to_unix(@now)

    for {changes, reason} <- [
          {%{"sub" => :none}, :no_assertion},
          {%{"sub" => "https://other.example.com"}, :unknown_application},
          {%{"sub" => ctx.application.address <> "/"}, :unknown_application},
          {%{"sub" => ["a"]}, :unknown_application},
          {%{"sub" => "a\0b"}, :unknown_application},
          {%{"iss" => "https://other.example.com"}, :unknown_application},
          {%{"iss" => :none}, :unknown_application},
          {%{"aud" => "https://other.example.com"}, :audience},
          {%{"aud" => [@issuer, "https://other.example.com"]}, :audience},
          {%{"aud" => :none}, :audience},
          {%{"exp" => now - 60}, :times},
          {%{"exp" => now + 361}, :times},
          {%{"exp" => :none}, :times},
          {%{"exp" => "#{now + 30}"}, :times},
          {%{"iat" => now + 61}, :times},
          {%{"nbf" => now + 61}, :times},
          {%{"jti" => :none}, :jti},
          {%{"jti" => ""}, :jti},
          {%{"jti" => String.duplicate("a", 256)}, :jti}
        ] do
      assert prove(ctx, changes) == {:error, reason}, inspect(changes)
    end

    assert {:ok, _application} = prove(ctx, %{"exp" => now - 59, "iat" => now + 60})
    assert {:ok, _application} = prove(ctx, %{"exp" => now + 360, "nbf" => now + 60})
  end

  test "is refused with another key, another algorithm and a changed text", ctx do
    claims = claims(ctx.application)
    good = sign_es256(claims, ctx.key)
    [header, body, signature] = String.split(good, ".")
    encode = &Base.url_encode64(Jason.encode!(&1), padding: false)

    # HS256 keyed with the public key, as a library that lets the header choose takes it.
    hs256 = encode.(%{"alg" => "HS256"}) <> "." <> body
    mac = :crypto.mac(:hmac, :sha256, Jason.encode!(ctx.application.public_key), hs256)

    for token <- [
          sign_es256(claims, application_key()),
          sign_es256(claims, ctx.key, %{"alg" => "none"}),
          sign_es256(claims, ctx.key, %{"alg" => "ES384"}),
          sign_es256(claims, ctx.key, %{"crit" => ["exp"]}),
          encode.(%{"alg" => "none"}) <> "." <> body <> ".",
          hs256 <> "." <> Base.url_encode64(mac, padding: false),
          header <> "." <> encode.(Map.put(claims, "jti", "another")) <> "." <> signature,
          header <> "." <> body <> "." <> Base.url_encode64(<<0::512>>, padding: false),
          header <> "." <> body <> "."
        ] do
      assert Assertion.prove(token, @issuer, @now) == {:error, :signature, ctx.application}
    end

    for token <- [nil, "", "a.b.c", "a.b", %{}, good <> ".", String.duplicate("a", 9_000)],
        do: assert(Assertion.prove(token, @issuer, @now) == {:error, :no_assertion, nil})
  end

  test "is kept until no clock takes it any more", ctx do
    assert {:ok, _application} = prove(ctx, %{})
    assert Assertion.purge(DateTime.add(@now, 149)) == 0
    assert Assertion.purge(DateTime.add(@now, 151)) == 1
  end

  test "a token signed with the signing key is read with its public half" do
    key = SigningKey.current()
    token = Jwt.sign(%{"sub" => "a"}, key)
    [header, body, signature] = String.split(token, ".")

    assert Jason.decode!(Base.url_decode64!(header, padding: false)) ==
             %{"alg" => "RS256", "typ" => "JWT", "kid" => key.kid}

    assert Jwt.claims(token) == {:ok, %{"sub" => "a"}}

    {:RSAPrivateKey, _version, n, e, _d, _p, _q, _dp, _dq, _qi, _other} = key.private_key

    assert :public_key.verify(
             header <> "." <> body,
             :sha256,
             Base.url_decode64!(signature, padding: false),
             {:RSAPublicKey, n, e}
           )
  end
end

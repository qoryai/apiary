defmodule Apiary.ConnectedApplicationsTest do
  @moduledoc """
  The applications connected to the instance (`Apiary.ConnectedApplications`): what one may
  be, who changes them, the entries the changes leave, and the key that signs.
  """
  # Not async: the entries are written in the instance's organisation, which every test
  # shares.
  use Apiary.DataCase, async: false

  import Apiary.ConnectedApplicationsFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Audit.Entry
  alias Apiary.ConnectedApplications
  alias Apiary.ConnectedApplications.{PublicKey, SigningKey}

  setup do
    delete_applications()
    %{admin: instance_admin_scope()}
  end

  defp entries do
    Repo.all(
      from e in Entry,
        where: like(e.action, "connected_application.%"),
        order_by: [asc: e.inserted_at, asc: e.id]
    )
  end

  defp refused(result) do
    assert {:error, %Ecto.Changeset{errors: errors}} = result

    Map.new(errors, fn {field, {_message, opts}} ->
      {field, opts[:validation] || opts[:constraint]}
    end)
  end

  describe "an application" do
    test "keeps its address without a slash at the end, and only the public half of its key",
         ctx do
      attrs = application_attrs(%{address: "https://books.example.com/app//"})
      assert {:ok, application} = ConnectedApplications.create(ctx.admin, attrs)

      assert application.address == "https://books.example.com/app"
      assert application.return_address == attrs.return_address
      assert application.public_key |> Map.keys() |> Enum.sort() == ~w(crv kty x y)
      assert ConnectedApplications.get(application.id) == application
      assert ConnectedApplications.list() == [application]
    end

    test "is connected once: its address is no other's", ctx do
      attrs = application_attrs()
      assert {:ok, _application} = ConnectedApplications.create(ctx.admin, attrs)

      assert %{address: :unique} =
               refused(
                 ConnectedApplications.create(ctx.admin, %{attrs | address: attrs.address <> "/"})
               )
    end

    test "has https addresses without a fragment, its own without a query", ctx do
      for address <- [
            "http://books.example.com",
            "books.example.com",
            "https://",
            "https://dana@books.example.com",
            "https://books.example.com/#a",
            "https://books.example.com/?a=b"
          ] do
        assert %{address: :format} =
                 refused(
                   ConnectedApplications.create(ctx.admin, application_attrs(%{address: address}))
                 ),
               address
      end

      assert %{return_address: :format} =
               refused(
                 ConnectedApplications.create(
                   ctx.admin,
                   application_attrs(%{return_address: "https://books.example.com/in#a"})
                 )
               )
    end

    test "takes a key as JSON text, and refuses a private one and one that is no P-256 key",
         ctx do
      jwk = application_key()
      public = Map.delete(jwk, "d")
      text = Jason.encode!(Map.put(public, "kid", "books-1"))

      assert {:ok, %{public_key: ^public}} =
               ConnectedApplications.create(ctx.admin, application_attrs(%{public_key: text}))

      for {key, reason} <- [
            {jwk, :private_key},
            {Jason.encode!(jwk), :private_key},
            {%{public | "y" => public["x"]}, :invalid},
            {%{public | "x" => "AA"}, :invalid},
            {%{public | "crv" => "P-384"}, :invalid},
            {%{"kty" => "RSA", "n" => "AQAB", "e" => "AQAB"}, :invalid},
            {"not a key", :invalid}
          ] do
        assert %{public_key: ^reason} =
                 refused(
                   ConnectedApplications.create(ctx.admin, application_attrs(%{public_key: key}))
                 )
      end
    end

    test "opens in the organisation its link names" do
      application = application_fixture(%{address: "https://books.example.com"})
      %{organisation: organisation} = sign_up_fixture()

      assert ConnectedApplications.link(application, organisation) ==
               "https://books.example.com?organisation=#{organisation.id}"
    end
  end

  describe "a change" do
    test "is an entry in the trail of the instance's organisation, with the key's fingerprint alone",
         ctx do
      {:ok, application} = ConnectedApplications.create(ctx.admin, application_attrs())
      {:ok, _same} = ConnectedApplications.update(ctx.admin, application, %{name: "Books"})

      key = Map.delete(application_key(), "d")
      {:ok, renamed} = ConnectedApplications.update(ctx.admin, application, %{name: "Ledger"})
      {:ok, updated} = ConnectedApplications.update(ctx.admin, renamed, %{public_key: key})
      {:ok, _deleted} = ConnectedApplications.delete(ctx.admin, updated)

      assert [created, named, keyed, deleted] = entries()

      for entry <- [created, named, keyed, deleted] do
        assert entry.organisation_id == Apiary.Edition.instance_organisation_id()
        assert entry.actor_id == ctx.admin.user.id
        assert entry.details["application_id"] == application.id
      end

      assert created.after["address"] == application.address
      assert {named.before, named.after} == {%{"name" => "Books"}, %{"name" => "Ledger"}}

      assert keyed.before == %{"public_key" => PublicKey.fingerprint(application.public_key)}
      assert keyed.after == %{"public_key" => PublicKey.fingerprint(key)}
      assert deleted.before["name"] == "Ledger"
    end

    test "is an instance admin's who signed in recently", %{admin: admin} do
      application = application_fixture()
      old = put_in(admin.user.authenticated_at, DateTime.add(DateTime.utc_now(), -1, :hour))
      %{scope: owner_elsewhere} = sign_up_fixture()
      before = entries()

      for {scope, reason} <- [{old, :sudo}, {owner_elsewhere, :not_found}, {nil, :not_found}] do
        assert ConnectedApplications.create(scope, application_attrs()) == {:error, reason}

        assert ConnectedApplications.update(scope, application, %{name: "Ledger"}) ==
                 {:error, reason}

        assert ConnectedApplications.delete(scope, application) == {:error, reason}
      end

      assert ConnectedApplications.list() == [application]
      assert entries() == before
    end

    test "of an application removed since finds nothing", ctx do
      application = application_fixture()
      assert {:ok, _deleted} = ConnectedApplications.delete(ctx.admin, application)

      assert ConnectedApplications.delete(ctx.admin, application) == {:error, :not_found}

      assert ConnectedApplications.update(ctx.admin, application, %{name: "Ledger"}) ==
               {:error, :not_found}

      assert ConnectedApplications.get(application.id) == nil
      assert ConnectedApplications.get("books") == nil
    end
  end

  describe "the signing key" do
    test "is made with the first application, and kept", ctx do
      assert SigningKey.list() == []
      {:ok, _application} = ConnectedApplications.create(ctx.admin, application_attrs())
      assert [%SigningKey{kid: kid, private_key: nil}] = SigningKey.list()

      {:ok, _application} = ConnectedApplications.create(ctx.admin, application_attrs())
      assert %SigningKey{kid: ^kid, private_key: private_key} = key = SigningKey.current()
      assert [_one] = SigningKey.list()

      # Its public half, as the keys address lists it, is the private half's.
      jwk = SigningKey.jwk(key)
      assert %{"kty" => "RSA", "alg" => "RS256", "use" => "sig", "kid" => ^kid} = jwk

      [n, e] =
        Enum.map(
          ["n", "e"],
          &:binary.decode_unsigned(Base.url_decode64!(jwk[&1], padding: false))
        )

      signature = :public_key.sign("text", :sha256, private_key)
      assert :public_key.verify("text", :sha256, signature, {:RSAPublicKey, n, e})
    end

    test "is stored encrypted, bound to its row, and shown by no inspect" do
      key = SigningKey.current()
      der = :public_key.der_encode(:RSAPrivateKey, key.private_key)
      stored = Repo.one!(from k in "application_signing_keys", select: k.private_key_ciphertext)

      assert :binary.match(stored, binary_part(der, 64, 32)) == :nomatch
      refute inspect(key) =~ "private_key"

      # Under another `kid` it opens no more: the instance makes a new key, and lists both.
      Repo.update_all("application_signing_keys", set: [kid: "0000000000000000"])

      {made, log} = ExUnit.CaptureLog.with_log(&SigningKey.current/0)
      assert log =~ "cannot be read, kid=0000000000000000"
      refute made.kid in [key.kid, "0000000000000000"]
      assert Enum.map(SigningKey.list(), & &1.kid) == [made.kid, "0000000000000000"]
      assert SigningKey.current().kid == made.kid
    end
  end
end

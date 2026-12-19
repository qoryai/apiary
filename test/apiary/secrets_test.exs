defmodule Apiary.SecretsTest do
  use Apiary.DataCase, async: true

  @moduletag needs: :secrets

  import Apiary.OrganisationsFixtures
  import ExUnit.CaptureLog

  alias Apiary.{KeyDerivation, Secrets}
  alias Apiary.Audit.Entry
  alias Apiary.Secrets.{Cipher, DataKey, PackageSource, Secret, Value}

  @value "ghp_exampleTokenValue0123456789"

  setup do
    owner = sign_up_fixture()
    %{owner: owner, scope: owner.scope, workspace: owner.scope.workspace}
  end

  defp create!(scope, attrs) do
    {:ok, secret} = Secrets.create_secret(scope, Map.merge(%{value: @value}, attrs))
    secret
  end

  defp reveal(scope, secret, value_id \\ nil),
    do: Secrets.reveal_for_sealing(scope.workspace, secret.public_id, value_id)

  defp row!(secret, value_id) do
    query = from v in Value, where: v.secret_id == ^secret.id

    query =
      if value_id,
        do: where(query, [v], v.value_id == ^value_id),
        else: where(query, [v], is_nil(v.value_id))

    Repo.one!(query)
  end

  defp trail(secret),
    do:
      Repo.all(
        from e in Entry,
          where: e.subject_id == ^secret.id,
          order_by: [asc: e.inserted_at, asc: e.id]
      )

  describe "storing a value" do
    test "a value round-trips, and only reveal_for_sealing/3 gives it back", %{scope: scope} do
      secret = create!(scope, %{name: "GITHUB_TOKEN", note: "Opens pull requests"})

      assert secret.public_id =~ ~r/\Asec_[0-9a-hjkmnp-tv-z]{16}\z/
      assert secret.name == "GITHUB_TOKEN"
      assert secret.note == "Opens pull requests"
      assert [%Value{value_id: nil, value: nil, nonce: nil, ciphertext: nil}] = secret.values

      assert reveal(scope, secret) == {:ok, @value}
    end

    test "the database holds the value only as AES-256-GCM ciphertext under a fresh nonce",
         %{scope: scope} do
      one = create!(scope, %{name: "ONE"})
      two = create!(scope, %{name: "TWO"})
      a = row!(one, nil)
      b = row!(two, nil)

      assert byte_size(a.nonce) == 12
      assert byte_size(a.ciphertext) == byte_size(@value) + 16
      refute a.ciphertext =~ @value
      refute a.nonce == b.nonce
      refute a.ciphertext == b.ciphertext

      # Nothing of the value is in the row as the database returns it.
      %{rows: rows} =
        Repo.query!("SELECT * FROM secret_values WHERE id = $1", [Ecto.UUID.dump!(a.id)])

      refute inspect(rows, limit: :infinity, printable_limit: :infinity) =~ @value
    end

    test "the value is the documented AES-256-GCM over the documented associated data",
         %{scope: scope, workspace: workspace} do
      secret = create!(scope, %{name: "API_KEY"})
      row = row!(secret, nil)
      data_key = Repo.get!(DataKey, row.data_key_id)

      {key_id, values_key} = KeyDerivation.key(:values)
      assert data_key.wrapping_key_id == key_id
      assert byte_size(data_key.wrapped_key) == 60

      data_key_aad =
        <<18::16, "apiary-data-key-v1", 36::16, workspace.organisation_id::binary, 36::16,
          workspace.id::binary>>

      <<wrap_nonce::binary-12, wrapped::binary-32, wrap_tag::binary-16>> = data_key.wrapped_key

      key =
        :crypto.crypto_one_time_aead(
          :aes_256_gcm,
          values_key,
          wrap_nonce,
          wrapped,
          data_key_aad,
          wrap_tag,
          false
        )

      assert byte_size(key) == 32

      aad =
        <<14::16, "qory-secret-v1", 36::16, workspace.id::binary, 20::16,
          secret.public_id::binary, 0::16>>

      size = byte_size(row.ciphertext) - 16
      <<body::binary-size(^size), tag::binary-16>> = row.ciphertext

      assert :crypto.crypto_one_time_aead(:aes_256_gcm, key, row.nonce, body, aad, tag, false) ==
               @value
    end

    test "a workspace has one data key, made with its first secret", %{
      scope: scope,
      workspace: workspace
    } do
      assert Repo.aggregate(from(k in DataKey, where: k.workspace_id == ^workspace.id), :count) ==
               0

      create!(scope, %{name: "ONE"})
      create!(scope, %{name: "TWO", value_id: "main-app"})

      assert Repo.aggregate(from(k in DataKey, where: k.workspace_id == ^workspace.id), :count) ==
               1
    end

    test "inspect, JSON and the changeset never show a value", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})
      row = row!(secret, nil)

      refute inspect(secret, limit: :infinity) =~ @value
      refute inspect(row, limit: :infinity) =~ Base.encode16(row.ciphertext)
      # Redacted fields are left out of the struct's inspect altogether.
      refute inspect(row, limit: :infinity) =~ "ciphertext"
      refute inspect(row, limit: :infinity) =~ "nonce"

      json = Jason.encode!(%{secret | values: [row]})
      refute json =~ "ciphertext"
      refute json =~ "nonce"
      assert json =~ secret.public_id

      changeset = Value.changeset(%Value{}, %{"value" => @value})
      refute inspect(changeset, limit: :infinity) =~ @value

      {:error, refused} = Secrets.create_secret(scope, %{name: "bad name", value: @value})
      refute inspect(refused, limit: :infinity) =~ @value
    end

    test "a value is UTF-8 text of 1 to 16384 bytes without NUL, and an error never repeats it",
         %{scope: scope} do
      assert {:ok, _} =
               Secrets.create_secret(scope, %{
                 name: "LONGEST",
                 value: String.duplicate("a", 16_384)
               })

      for {value, message} <- [
            {String.duplicate("a", 16_385), "must be at most %{count} bytes"},
            {"", "can't be blank"},
            {nil, "can't be blank"},
            {"before" <> <<0>> <> "after", "must not contain a NUL byte"},
            {<<0xFF, 0xFE>>, "must be UTF-8 text"}
          ] do
        assert {:error, changeset} = Secrets.create_secret(scope, %{name: "BAD", value: value})
        assert {^message, _} = changeset.errors[:value]
      end

      # A PEM key keeps its line breaks.
      pem = "-----BEGIN EXAMPLE-----\nAAAA\n-----END EXAMPLE-----\n"
      assert {:ok, secret} = Secrets.create_secret(scope, %{name: "PEM_KEY", value: pem})
      assert reveal(scope, secret) == {:ok, pem}
    end
  end

  describe "names and notes" do
    test "a name keeps a variable's rule", %{scope: scope} do
      for name <- ["API_KEY", "_PRIVATE", "a", "Mixed_Case_9", String.duplicate("A", 128)] do
        assert {:ok, _} = Secrets.create_secret(scope, %{name: name, value: @value})
      end

      for name <- ["", "9LIVES", "API-KEY", "API KEY", "ÄPI", String.duplicate("A", 129)] do
        assert {:error, changeset} = Secrets.create_secret(scope, %{name: name, value: @value}),
               "#{inspect(name)} was taken"

        assert changeset.errors[:name]
      end
    end

    test "names are unique in the workspace whatever their case", %{scope: scope, owner: owner} do
      create!(scope, %{name: "GITHUB_APP_PRIVATE_KEY"})

      for name <- ["GITHUB_APP_PRIVATE_KEY", "github_app_private_key", "GitHub_App_Private_Key"] do
        assert {:error, changeset} = Secrets.create_secret(scope, %{name: name, value: @value})
        assert {message, _} = changeset.errors[:name]
        assert message =~ "compared without case"
      end

      # Another workspace has its own names.
      other = workspace_fixture(owner.organisation)
      other_scope = workspace_scope(owner.user, other)

      assert {:ok, _} =
               Secrets.create_secret(other_scope, %{name: "github_app_private_key", value: @value})
    end

    test "renaming to another secret's name, in any case, is refused", %{scope: scope} do
      create!(scope, %{name: "ONE"})
      two = create!(scope, %{name: "TWO"})
      assert {:error, changeset} = Secrets.update_secret(scope, two, %{name: "one"})
      assert changeset.errors[:name]
      # Its own name in another case is its to take.
      assert {:ok, %Secret{name: "two"}} = Secrets.update_secret(scope, two, %{name: "two"})
    end

    test "a note's 500 characters are counted as the database counts them", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})
      precomposed = "\u00e9"
      decomposed = "e\u0301"

      assert {:ok, %{note: note}} =
               Secrets.update_secret(scope, secret, %{note: String.duplicate(precomposed, 500)})

      assert String.length(note) == 500

      for note <- [String.duplicate(precomposed, 501), String.duplicate(decomposed, 500)] do
        assert {:error, changeset} = Secrets.update_secret(scope, secret, %{note: note})
        assert changeset.errors[:note]
      end
    end

    test "a note is optional, one line, at most 500 characters", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY", note: "  "})
      assert secret.note == nil

      assert {:ok, %{note: note}} =
               Secrets.update_secret(scope, secret, %{note: String.duplicate("é", 500)})

      assert String.length(note) == 500

      assert {:error, changeset} =
               Secrets.update_secret(scope, secret, %{note: String.duplicate("a", 501)})

      assert changeset.errors[:note]
      assert {:error, changeset} = Secrets.update_secret(scope, secret, %{note: "two\nlines"})
      assert changeset.errors[:note]

      for cp <- [0x202E, 0x2068, 0x061C, 0x9B] do
        note = "Opens#{<<cp::utf8>>} pull requests"
        assert {:error, changeset} = Secrets.update_secret(scope, secret, %{note: note})
        assert errors_on(changeset) == %{note: ["must not contain control characters"]}
      end

      note = "Opens pull requests 👩#{<<0x200D::utf8>>}💻"
      assert {:ok, %{note: ^note}} = Secrets.update_secret(scope, secret, %{note: note})
    end
  end

  describe "several values" do
    test "a second value names the first, which is encrypted again under its value id",
         %{scope: scope} do
      secret = create!(scope, %{name: "GITHUB_APP_PRIVATE_KEY"})
      before = row!(secret, nil)

      assert {:error, changeset} =
               Secrets.add_value(scope, secret, %{value_id: "bot-app", value: "bot value"})

      assert changeset.errors[:first_value_id]

      assert {:error, changeset} =
               Secrets.add_value(scope, secret, %{
                 value_id: "bot-app",
                 value: "bot value",
                 first_value_id: "bot-app"
               })

      assert changeset.errors[:value_id]

      assert {:ok, secret} =
               Secrets.add_value(scope, secret, %{
                 value_id: "bot-app",
                 value: "bot value",
                 first_value_id: "main-app"
               })

      assert Enum.map(secret.values, & &1.value_id) == ["bot-app", "main-app"]
      assert reveal(scope, secret, "main-app") == {:ok, @value}
      assert reveal(scope, secret, "bot-app") == {:ok, "bot value"}
      assert reveal(scope, secret, nil) == {:error, :not_found}

      renamed = row!(secret, "main-app")
      assert renamed.id == before.id
      refute renamed.nonce == before.nonce

      # A third needs no first value id: every value has one.
      assert {:ok, secret} =
               Secrets.add_value(scope, secret, %{value_id: "ci", value: "ci value"})

      assert length(secret.values) == 3
    end

    test "a value id is a lowercase slug, unique in the secret", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})

      for value_id <- ["Main", "-main", "main app", "main/app", String.duplicate("a", 65), ""] do
        assert {:error, changeset} =
                 Secrets.add_value(scope, secret, %{value_id: value_id, value: "x"}),
               "#{inspect(value_id)} was taken"

        assert changeset.errors[:value_id]
      end

      assert {:error, changeset} =
               Secrets.add_value(scope, secret, %{value_id: "main", value: "x"})

      assert {"is already a value ID of this secret", _} = changeset.errors[:value_id]

      for value_id <- ["0", "a.b", "a_b", "a-b", String.duplicate("a", 64)] do
        assert {:ok, _} = Secrets.add_value(scope, secret, %{value_id: value_id, value: "x"})
      end
    end

    test "a secret has at most #{32} values", %{scope: scope} do
      secret = create!(scope, %{name: "MANY", value_id: "v0"})

      secret =
        Enum.reduce(1..31, secret, fn i, secret ->
          {:ok, secret} = Secrets.add_value(scope, secret, %{value_id: "v#{i}", value: "x"})
          secret
        end)

      assert length(secret.values) == Secrets.max_values()

      assert Secrets.add_value(scope, secret, %{value_id: "v32", value: "x"}) ==
               {:error, :too_many_values}
    end

    test "create_secret/2 stores several values at once, each under its value id",
         %{scope: scope} do
      assert {:ok, secret} =
               Secrets.create_secret(scope, %{
                 name: "GITHUB_APP_PRIVATE_KEY",
                 note: "One per app",
                 # As a form sends them: by index, taken in its order, not the map's.
                 values: %{
                   "10" => %{"value_id" => "ci", "value" => "ci value"},
                   "2" => %{"value_id" => " bot-app ", "value" => "bot value"},
                   "0" => %{"value_id" => "main-app", "value" => @value}
                 },
                 # Beside several values, the fields of one value are not looked at.
                 value: "not stored",
                 value_id: "not-stored"
               })

      assert Enum.map(secret.values, & &1.value_id) == ["bot-app", "ci", "main-app"]
      assert reveal(scope, secret, "main-app") == {:ok, @value}
      assert reveal(scope, secret, "bot-app") == {:ok, "bot value"}
      assert reveal(scope, secret, "ci") == {:ok, "ci value"}
      assert reveal(scope, secret, "not-stored") == {:error, :not_found}
      assert reveal(scope, secret, nil) == {:error, :not_found}

      # One entry, the value ids in the order they came, never a value.
      assert [created] = trail(secret)
      assert created.details["change"] == "created"
      assert created.after["value_ids"] == ["main-app", "bot-app", "ci"]
      kept = Jason.encode!([created.before, created.after, created.details])
      for value <- [@value, "bot value", "ci value"], do: refute(kept =~ value)

      # A list is taken as it is.
      assert {:ok, secret} =
               Secrets.create_secret(scope, %{
                 name: "DEPLOY_KEYS",
                 values: [%{value_id: "shop", value: "a"}, %{value_id: "docs", value: "b"}]
               })

      assert Enum.map(secret.values, & &1.value_id) == ["docs", "shop"]
    end

    test "create_secret/2 refuses several values with any of them wrong, storing none",
         %{scope: scope} do
      value = "plaintext-that-must-not-stay"

      assert {:error, changeset} =
               Secrets.create_secret(scope, %{
                 name: "1BAD",
                 values: %{
                   "0" => %{"value_id" => "main-app", "value" => value},
                   "1" => %{"value_id" => "main-app", "value" => value},
                   "2" => %{"value_id" => "Main", "value" => ""},
                   "3" => %{"value_id" => "", "value" => value}
                 }
               })

      assert changeset.errors[:name]

      assert [first, duplicate, wrong, unnamed] = changeset.changes.values
      assert first.errors == []
      assert {"is already a value ID of this secret", _} = duplicate.errors[:value_id]
      assert wrong.errors[:value_id]
      assert {"can't be blank", _} = wrong.errors[:value]
      assert {"can't be blank", _} = unnamed.errors[:value_id]
      refute unnamed.errors[:value]

      # Neither the secret's changeset nor a value's under it keeps a value.
      refute Map.has_key?(changeset.params, "values")
      refute inspect(changeset, limit: :infinity, structs: false) =~ value

      for child <- changeset.changes.values do
        refute Map.has_key?(child.params, "value")
        refute Map.has_key?(child.changes, :value)
      end

      # A value id that is another's once trimmed is the same value id.
      assert {:error, changeset} =
               Secrets.create_secret(scope, %{
                 name: "KEYS",
                 values: %{
                   "0" => %{"value_id" => "main", "value" => "a"},
                   "1" => %{"value_id" => " main ", "value" => "b"}
                 }
               })

      assert [_main, again] = changeset.changes.values
      assert {"is already a value ID of this secret", _} = again.errors[:value_id]

      # None, and more than the most a secret holds.
      assert {:error, changeset} = Secrets.create_secret(scope, %{name: "NONE", values: %{}})
      assert {"can't be blank", _} = changeset.errors[:values]

      many = Map.new(0..32, &{to_string(&1), %{"value_id" => "v#{&1}", "value" => "x"}})
      assert {:error, changeset} = Secrets.create_secret(scope, %{name: "MANY", values: many})
      assert {"A secret holds at most %{count} values.", opts} = changeset.errors[:values]
      assert opts[:count] == 32
      # Refused on their count, before any of them is looked at: none is under it.
      refute Map.has_key?(changeset.changes, :values)
      refute Map.has_key?(changeset.params, "values")

      # Counted as they were sent, whatever they hold.
      junk = Map.new(0..32, &{"key-#{&1}", "not a value"})
      assert {:error, changeset} = Secrets.create_secret(scope, %{name: "MANY", values: junk})
      assert {"A secret holds at most %{count} values.", _} = changeset.errors[:values]

      # A value ID or a value that is not text is an error on its own row.
      assert {:error, changeset} =
               Secrets.create_secret(scope, %{
                 name: "SHAPES",
                 values: %{
                   "0" => %{"value_id" => %{"a" => "b"}, "value" => "x"},
                   "1" => %{"value_id" => "docs", "value" => %{"a" => "b"}},
                   "2" => %{"value_id" => ["shop"], "value" => 7}
                 }
               })

      assert [map_id, map_value, other] = changeset.changes.values
      assert {"is invalid", _} = map_id.errors[:value_id]
      refute map_id.errors[:value]
      assert map_value.errors[:value]
      refute map_value.errors[:value_id]
      assert other.errors[:value_id] && other.errors[:value]

      assert Secrets.list_secrets(scope) == {:ok, []}

      # The most a secret holds is stored.
      assert {:ok, secret} =
               Secrets.create_secret(scope, %{name: "MANY", values: Map.delete(many, "32")})

      assert length(secret.values) == Secrets.max_values()
    end

    test "set_value/4 replaces a value, under a new nonce", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})
      before = row!(secret, nil)

      assert {:ok, _} = Secrets.set_value(scope, secret, nil, "rotated value")
      assert reveal(scope, secret) == {:ok, "rotated value"}
      refute row!(secret, nil).nonce == before.nonce

      assert Secrets.set_value(scope, secret, "nope", "x") == {:error, :not_found}
      assert {:error, changeset} = Secrets.set_value(scope, secret, nil, "")
      assert changeset.errors[:value]
      assert reveal(scope, secret) == {:ok, "rotated value"}
    end

    test "rename_value/4 encrypts the value again under its new id", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      assert {:ok, secret} = Secrets.rename_value(scope, secret, "main", "primary")
      assert reveal(scope, secret, "primary") == {:ok, @value}
      assert reveal(scope, secret, "main") == {:error, :not_found}

      assert Secrets.rename_value(scope, secret, "main", "other") == {:error, :not_found}
      assert {:error, changeset} = Secrets.rename_value(scope, secret, "primary", "Not A Slug")
      assert changeset.errors[:value_id]
    end

    test "a new value id is stored as given, trimmed, and bound as stored", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})

      # A blank around the same id is no rename, and leaves no entry.
      assert {:ok, _} = Secrets.rename_value(scope, secret, "main", " main ")
      assert length(trail(secret)) == 1

      assert {:ok, secret} = Secrets.rename_value(scope, secret, "main", " primary ")
      assert Enum.map(secret.values, & &1.value_id) == ["primary"]
      assert reveal(scope, secret, "primary") == {:ok, @value}
      assert List.last(trail(secret)).after == %{"value_id" => "primary"}

      assert {:error, changeset} = Secrets.rename_value(scope, secret, "primary", "   ")
      assert changeset.errors[:value_id]
      assert reveal(scope, secret, "primary") == {:ok, @value}
    end

    test "delete_value/3 deletes a value, never the last", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      assert Secrets.delete_value(scope, secret, "main") == {:error, :last_value}

      {:ok, secret} = Secrets.add_value(scope, secret, %{value_id: "bot", value: "bot value"})
      assert {:ok, secret} = Secrets.delete_value(scope, secret, "main")
      assert Enum.map(secret.values, & &1.value_id) == ["bot"]
      assert reveal(scope, secret, "main") == {:error, :not_found}
      assert Secrets.delete_value(scope, secret, "main") == {:error, :not_found}
    end

    test "delete_secret/2 deletes a secret with its values", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      {:ok, secret} = Secrets.add_value(scope, secret, %{value_id: "bot", value: "bot value"})

      assert {:ok, %Secret{}} = Secrets.delete_secret(scope, secret)
      assert Secrets.get_secret(scope, secret.public_id) == {:error, :not_found}
      assert Repo.aggregate(from(v in Value, where: v.secret_id == ^secret.id), :count) == 0
      assert reveal(scope, secret, "bot") == {:error, :not_found}
    end
  end

  describe "the associated data binds a value to where it belongs" do
    test "a value moved to another secret does not decrypt there", %{scope: scope} do
      one = create!(scope, %{name: "ONE"})
      two = create!(scope, %{name: "TWO"})
      a = row!(one, nil)

      # Two's ciphertext replaced with one's: the same data key, another secret id.
      Repo.query!("UPDATE secret_values SET nonce = $1, ciphertext = $2 WHERE secret_id = $3", [
        a.nonce,
        a.ciphertext,
        Ecto.UUID.dump!(two.id)
      ])

      log = capture_log(fn -> assert reveal(scope, two) == {:error, :unavailable} end)
      assert log =~ "secret_id=#{two.public_id}"
      refute log =~ @value

      # The row itself moved to the other secret: the same.
      Repo.query!("DELETE FROM secret_values WHERE secret_id = $1", [Ecto.UUID.dump!(two.id)])

      Repo.query!("UPDATE secret_values SET secret_id = $1 WHERE id = $2", [
        Ecto.UUID.dump!(two.id),
        Ecto.UUID.dump!(a.id)
      ])

      capture_log(fn -> assert reveal(scope, two) == {:error, :unavailable} end)
    end

    test "a value moved to another value id does not decrypt there", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      {:ok, secret} = Secrets.add_value(scope, secret, %{value_id: "bot", value: "bot value"})
      main = row!(secret, "main")
      bot = row!(secret, "bot")

      Repo.query!("UPDATE secret_values SET value_id = 'swap' WHERE id = $1", [
        Ecto.UUID.dump!(main.id)
      ])

      Repo.query!("UPDATE secret_values SET value_id = 'main' WHERE id = $1", [
        Ecto.UUID.dump!(bot.id)
      ])

      Repo.query!("UPDATE secret_values SET value_id = 'bot' WHERE id = $1", [
        Ecto.UUID.dump!(main.id)
      ])

      capture_log(fn ->
        assert reveal(scope, secret, "main") == {:error, :unavailable}
        assert reveal(scope, secret, "bot") == {:error, :unavailable}
      end)
    end

    test "a value moved to another workspace does not decrypt there", %{
      scope: scope,
      owner: owner
    } do
      other_scope = workspace_scope(owner.user, workspace_fixture(owner.organisation))
      mine = create!(scope, %{name: "API_KEY"})
      theirs = create!(other_scope, %{name: "API_KEY"})
      a = row!(mine, nil)

      # Their data key replaced with mine, and their value with mine: the other
      # workspace's id is in both associated data.
      Repo.query!(
        """
        UPDATE workspace_data_keys SET wrapped_key = (SELECT wrapped_key FROM workspace_data_keys WHERE workspace_id = $1)
        WHERE workspace_id = $2
        """,
        [Ecto.UUID.dump!(scope.workspace.id), Ecto.UUID.dump!(other_scope.workspace.id)]
      )

      capture_log(fn -> assert reveal(other_scope, theirs) == {:error, :unavailable} end)

      Repo.query!("UPDATE secret_values SET nonce = $1, ciphertext = $2 WHERE secret_id = $3", [
        a.nonce,
        a.ciphertext,
        Ecto.UUID.dump!(theirs.id)
      ])

      capture_log(fn -> assert reveal(other_scope, theirs) == {:error, :unavailable} end)
      # Mine still reads.
      assert reveal(scope, mine) == {:ok, @value}
    end

    test "the associated data is each part, length-prefixed", %{workspace: workspace} do
      key = Cipher.new_data_key()
      aad = Cipher.value_aad(workspace.id, "sec_0123456789abcdef", "main")
      {nonce, ciphertext} = Cipher.encrypt(key, aad, "plain")

      assert Cipher.decrypt(key, aad, nonce, ciphertext) == {:ok, "plain"}

      for other <- [
            Cipher.value_aad(Ecto.UUID.generate(), "sec_0123456789abcdef", "main"),
            Cipher.value_aad(workspace.id, "sec_0123456789abcdeg", "main"),
            Cipher.value_aad(workspace.id, "sec_0123456789abcdef", nil),
            Cipher.value_aad(workspace.id, "sec_0123456789abcdef", "main2")
          ] do
        assert Cipher.decrypt(key, other, nonce, ciphertext) == :error
      end

      # A value id with no value id is "", not absent: lp("") is two zero bytes.
      assert Cipher.value_aad(workspace.id, "sec_0123456789abcdef", nil) ==
               Cipher.value_aad(workspace.id, "sec_0123456789abcdef", "")

      assert Cipher.decrypt(Cipher.new_data_key(), aad, nonce, ciphertext) == :error
      <<first, rest::binary>> = ciphertext
      assert Cipher.decrypt(key, aad, nonce, <<Bitwise.bxor(first, 1), rest::binary>>) == :error
      assert Cipher.decrypt(key, aad, nonce, "short") == :error
    end

    test "a tampered wrapped data key unwraps to nothing", %{scope: scope, workspace: workspace} do
      secret = create!(scope, %{name: "API_KEY"})

      Repo.query!(
        "UPDATE workspace_data_keys SET wrapped_key = set_byte(wrapped_key, 19, get_byte(wrapped_key, 19) # 255) WHERE workspace_id = $1",
        [Ecto.UUID.dump!(workspace.id)]
      )

      log = capture_log(fn -> assert reveal(scope, secret) == {:error, :unavailable} end)
      assert log =~ "APIARY_ENCRYPTION_SECRET"

      # A write that needs the key is refused rather than made under another one.
      capture_log(fn ->
        assert Secrets.create_secret(scope, %{name: "OTHER", value: "x"}) ==
                 {:error, :key_unavailable}
      end)
    end
  end

  describe "no changeset handed back keeps a value" do
    defp refute_value(changeset, value) do
      refute Map.has_key?(changeset.params || %{}, "value")
      refute Map.has_key?(changeset.params || %{}, :value)
      refute Map.has_key?(changeset.changes, :value)
      refute inspect(changeset, limit: :infinity, structs: false) =~ value
    end

    test "not on a refused create, a refused set, nor a refused insert", %{scope: scope} do
      value = "plaintext-that-must-not-stay"

      for attrs <- [%{name: "bad name", value: value}, %{"name" => "bad name", "value" => value}] do
        assert {:error, changeset} = Secrets.create_secret(scope, attrs)
        refute_value(changeset, value)
      end

      # Refused by the database: a name already taken.
      secret = create!(scope, %{name: "TAKEN", value_id: "main"})
      assert {:error, changeset} = Secrets.create_secret(scope, %{name: "taken", value: value})
      assert changeset.errors[:name]
      refute_value(changeset, value)

      assert {:error, changeset} = Secrets.set_value(scope, secret, "main", value <> <<0>>)
      refute_value(changeset, value)

      # Refused by the database: a value id the secret has.
      assert {:error, changeset} =
               Secrets.add_value(scope, secret, %{value_id: "main", value: value})

      assert changeset.errors[:value_id]
      refute_value(changeset, value)

      changeset = Secrets.change_secret(secret, %{"name" => "X", "value" => value})
      refute_value(changeset, value)
    end
  end

  describe "no changeset handed back keeps a sealed value" do
    # No nonce nor ciphertext in the changeset's data or changes, nor in those of the values
    # under it, and none of the rows' sealed bytes anywhere in it.
    defp refute_sealed(%Ecto.Changeset{} = changeset, rows) do
      for field <- [:nonce, :ciphertext] do
        assert Map.get(changeset.data, field) == nil
        refute Map.has_key?(changeset.changes, field)
      end

      for %Ecto.Changeset{} = value <- List.wrap(changeset.changes[:values]),
          do: refute_sealed(value, [])

      bytes = :erlang.term_to_binary(changeset)

      for row <- rows, sealed <- [row.nonce, row.ciphertext] do
        assert is_binary(sealed)
        assert :binary.match(bytes, sealed) == :nomatch
      end
    end

    test "not on a new secret refused", %{scope: scope} do
      taken = create!(scope, %{name: "TAKEN", value_id: "main"})

      assert {:error, changeset} =
               Secrets.create_secret(scope, %{
                 name: "taken",
                 values: %{
                   "0" => %{value_id: "a", value: "x"},
                   "1" => %{value_id: "b", value: "y"}
                 }
               })

      assert changeset.errors[:name]
      refute_sealed(changeset, [row!(taken, "main")])

      refute_sealed(Secrets.change_secret(%Secret{}), [])
      refute_sealed(Secrets.change_secret(taken, %{"name" => "bad name"}), [row!(taken, "main")])
    end

    test "not on an edited value refused, its row read again", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      row = row!(secret, "main")

      assert {:error, changeset} = Secrets.set_value(scope, secret, "main", "")
      assert changeset.errors[:value]
      assert changeset.data.value_id == "main"
      refute_sealed(changeset, [row])

      assert {:error, changeset} = Secrets.rename_value(scope, secret, "main", "Not A Slug")
      assert changeset.errors[:value_id]
      assert changeset.data.value_id == "main"
      refute_sealed(changeset, [row])
    end

    test "not on a value the database refused, encrypted before it", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", value_id: "main"})
      {:ok, secret} = Secrets.add_value(scope, secret, %{value_id: "bot", value: "bot value"})
      rows = [row!(secret, "main"), row!(secret, "bot")]

      # A new value whose value id the secret has.
      assert {:error, changeset} =
               Secrets.add_value(scope, secret, %{value_id: "main", value: "x"})

      assert {"is already a value ID of this secret", _} = changeset.errors[:value_id]
      refute_sealed(changeset, rows)

      # A value renamed to a value id the secret has.
      assert {:error, changeset} = Secrets.rename_value(scope, secret, "bot", "main")
      assert {"is already a value ID of this secret", _} = changeset.errors[:value_id]
      assert changeset.data.value_id == "bot"
      refute_sealed(changeset, rows)

      assert reveal(scope, secret, "main") == {:ok, @value}
      assert reveal(scope, secret, "bot") == {:ok, "bot value"}
    end
  end

  describe "reading" do
    test "every member reads; a person no longer a member reads nothing", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})

      for level <- [:member, :admin] do
        %{scope: reader} = member_fixture(scope, level)
        assert {:ok, [%Secret{name: "API_KEY"}]} = Secrets.list_secrets(reader)
        assert {:ok, %Secret{}} = Secrets.get_secret(reader, secret.public_id)
      end

      %{scope: gone, membership: membership} = member_fixture(scope)
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)

      assert Secrets.list_secrets(gone) == {:error, :forbidden}
      assert Secrets.get_secret(gone, secret.public_id) == {:error, :forbidden}
    end
  end

  describe "who, where and the trail" do
    test "a member reads the secrets and changes none", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})
      %{scope: member} = member_fixture(scope)

      assert {:ok, [%Secret{name: "API_KEY"}]} = Secrets.list_secrets(member)
      assert Secrets.create_secret(member, %{name: "MINE", value: "x"}) == {:error, :forbidden}

      assert Secrets.create_secret(member, %{
               name: "MINE",
               values: [%{value_id: "shop", value: "x"}, %{value_id: "docs", value: "y"}]
             }) == {:error, :forbidden}

      assert {:ok, [%Secret{name: "API_KEY"}]} = Secrets.list_secrets(member)
      assert Secrets.update_secret(member, secret, %{name: "RENAMED"}) == {:error, :forbidden}
      assert Secrets.set_value(member, secret, nil, "x") == {:error, :forbidden}

      assert Secrets.add_value(member, secret, %{value_id: "a", value: "x", first_value_id: "b"}) ==
               {:error, :forbidden}

      assert Secrets.rename_value(member, secret, nil, "a") == {:error, :forbidden}
      assert Secrets.delete_secret(member, secret) == {:error, :forbidden}
      assert reveal(scope, secret) == {:ok, @value}
    end

    test "an admin changes them", %{scope: scope} do
      %{scope: admin} = member_fixture(scope, :admin)
      assert {:ok, secret} = Secrets.create_secret(admin, %{name: "API_KEY", value: @value})
      assert {:ok, _} = Secrets.delete_secret(admin, secret)
    end

    test "another organisation's secret is out of reach", %{scope: scope} do
      theirs = create!(scope, %{name: "THEIRS"})
      other = sign_up_fixture().scope

      assert Secrets.list_secrets(other) == {:ok, []}
      assert Secrets.get_secret(other, theirs.public_id) == {:error, :not_found}
      assert Secrets.update_secret(other, theirs, %{name: "MINE"}) == {:error, :not_found}
      assert Secrets.delete_secret(other, theirs) == {:error, :not_found}
      assert Secrets.set_value(other, theirs, nil, "x") == {:error, :not_found}

      assert Secrets.reveal_for_sealing(other.workspace, theirs.public_id, nil) ==
               {:error, :not_found}

      assert reveal(scope, theirs) == {:ok, @value}
    end

    test "get_secret/2 finds a secret by its public id only", %{scope: scope} do
      secret = create!(scope, %{name: "API_KEY"})

      assert {:ok, %Secret{name: "API_KEY", values: [%Value{nonce: nil}]}} =
               Secrets.get_secret(scope, secret.public_id)

      assert Secrets.get_secret(scope, secret.id) == {:error, :not_found}
      assert Secrets.get_secret(scope, "sec_0000000000000000") == {:error, :not_found}
      assert Secrets.get_secret(scope, nil) == {:error, :not_found}
    end

    test "every change leaves one entry by name and value id, never a value", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS", note: "Deploys"})
      {:ok, secret} = Secrets.update_secret(scope, secret, %{note: "Deploys the site"})
      {:ok, secret} = Secrets.set_value(scope, secret, nil, "second value")

      {:ok, secret} =
        Secrets.add_value(scope, secret, %{
          value_id: "bot",
          value: "bot value",
          first_value_id: "main"
        })

      {:ok, secret} = Secrets.rename_value(scope, secret, "bot", "robot")
      {:ok, secret} = Secrets.delete_value(scope, secret, "robot")
      {:ok, _} = Secrets.delete_secret(scope, secret)

      entries = trail(secret)
      assert Enum.all?(entries, &(&1.action == "secret.write" and &1.subject_kind == "secret"))

      assert Enum.map(entries, & &1.details["change"]) ==
               ~w(created updated value_set value_added value_renamed value_deleted deleted)

      assert Enum.all?(entries, &(&1.details["secret_id"] == secret.public_id))
      assert Enum.all?(entries, &(&1.details["name"] == "KEYS"))
      [created, updated, _set, added, renamed, deleted_value, deleted] = entries
      assert created.after["name"] == "KEYS"
      assert updated.before == %{"note" => "Deploys"}
      assert added.details["value_id"] == "bot"
      assert added.details["first_value_id"] == "main"
      assert {renamed.before, renamed.after} == {%{"value_id" => "bot"}, %{"value_id" => "robot"}}
      assert deleted_value.before == %{"value_id" => "robot"}
      assert deleted.before["name"] == "KEYS"

      kept = Jason.encode!(Enum.map(entries, &[&1.before, &1.after, &1.details]))
      for value <- [@value, "second value", "bot value"], do: refute(kept =~ value)
    end

    test "a change that changes nothing leaves no entry", %{scope: scope} do
      secret = create!(scope, %{name: "KEYS"})
      assert {:ok, _} = Secrets.update_secret(scope, secret, %{name: "KEYS"})
      assert {:ok, _} = Secrets.rename_value(scope, secret, nil, nil)
      assert length(trail(secret)) == 1
    end
  end

  describe "a package source" do
    @describetag needs: [:secrets, :factory]

    @source %{hosts: ["npm.example.com"], paths: ["/npm/*"], scheme: "bearer"}

    defp mark_errors(scope, secret, attrs) do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Secrets.mark_package_source(scope, secret, Map.merge(@source, attrs))

      errors_on(changeset)
    end

    test "mark_package_source/3 marks a secret of one value, read with the secret",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})
      assert secret.package_source == nil

      assert {:ok, marked} = Secrets.mark_package_source(scope, secret, @source)

      assert %PackageSource{
               hosts: ["npm.example.com"],
               paths: ["/npm/*"],
               scheme: :bearer,
               username: nil,
               header: nil
             } = marked.package_source

      assert {:ok, [listed]} = Secrets.list_secrets(scope)
      assert listed.package_source.hosts == ["npm.example.com"]
      assert {:ok, read} = Secrets.get_secret(scope, secret.public_id)
      assert read.package_source.paths == ["/npm/*"]

      # The value stays as it was.
      assert reveal(scope, secret) == {:ok, @value}
    end

    test "a second mark changes the one the secret has", %{scope: scope} do
      secret = create!(scope, %{name: "PYPI_TOKEN"})
      {:ok, marked} = Secrets.mark_package_source(scope, secret, @source)

      assert {:ok, changed} =
               Secrets.mark_package_source(scope, marked, %{
                 hosts: [" PyPI.Example.com ", "pypi.example.com", "", "10.0.0.7"],
                 paths: ["/simple/*", " /packages/* ", "/simple/*"],
                 scheme: "basic",
                 username: "reader"
               })

      assert %PackageSource{
               hosts: ["pypi.example.com", "10.0.0.7"],
               paths: ["/simple/*", "/packages/*"],
               scheme: :basic,
               username: "reader",
               header: nil
             } = changed.package_source

      assert Repo.aggregate(PackageSource, :count) == 1

      assert {:ok, header} =
               Secrets.mark_package_source(scope, changed, %{
                 scheme: "header",
                 header: "X-Api-Key",
                 username: "left-over"
               })

      assert %PackageSource{scheme: :header, header: "X-Api-Key", username: nil} =
               header.package_source
    end

    test "unmark_package_source/2 removes it, and the secret and its value stay",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})
      {:ok, marked} = Secrets.mark_package_source(scope, secret, @source)

      assert {:ok, unmarked} = Secrets.unmark_package_source(scope, marked)
      assert unmarked.package_source == nil
      assert Repo.aggregate(PackageSource, :count) == 0
      assert reveal(scope, secret) == {:ok, @value}

      # A secret with none stays as it is, and nothing is recorded.
      entries = length(trail(secret))
      assert {:ok, again} = Secrets.unmark_package_source(scope, unmarked)
      assert again.package_source == nil
      assert length(trail(secret)) == entries
    end

    test "the hosts are 1 to 16 exact host names", %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})

      assert mark_errors(scope, secret, %{hosts: []}) == %{hosts: ["Add at least one host."]}
      assert mark_errors(scope, secret, %{hosts: [" ", ""]}).hosts == ["Add at least one host."]

      for host <- [
            "https://npm.example.com",
            "npm.example.com/npm",
            "*.example.com",
            "npm.example.com:8443",
            "npm_registry.example.com",
            "npm.example.123",
            "user@npm.example.com",
            String.duplicate("a.", 127) <> "com"
          ] do
        assert mark_errors(scope, secret, %{hosts: ["npm.example.com", host]}) == %{
                 hosts: ["Write a host name, such as api.example.com, with no https:// or path."]
               },
               host
      end

      sixteen = for n <- 1..16, do: "npm-#{n}.example.com"

      assert {:ok, marked} =
               Secrets.mark_package_source(scope, secret, %{@source | hosts: sixteen})

      assert marked.package_source.hosts == sixteen

      assert mark_errors(scope, marked, %{hosts: sixteen ++ ["npm-17.example.com"]}) == %{
               hosts: ["should have at most 16 item(s)"]
             }
    end

    test "the paths are none, every path of the hosts, or 1 to 32 paths from /",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})

      # No paths, or an empty list, are saved as none.
      assert {:ok, every} =
               Secrets.mark_package_source(scope, secret, Map.delete(@source, :paths))

      assert %PackageSource{paths: nil, reads_only: false} = every.package_source
      assert {:ok, every} = Secrets.mark_package_source(scope, every, %{@source | paths: []})
      assert every.package_source.paths == nil

      assert {:ok, created} =
               Secrets.create_secret(scope, %{
                 name: "PYPI_TOKEN",
                 value: @value,
                 package_source: %{hosts: ["pypi.example.com"], scheme: "bearer"}
               })

      assert %PackageSource{hosts: ["pypi.example.com"], paths: nil} = created.package_source

      for path <- ["npm/*", "/npm/*/tarballs", "/npm?x=1", "/npm/{}", "/np m", "/npm#top"] do
        assert mark_errors(scope, secret, %{paths: ["/npm/*", path]}) == %{
                 paths: ["Write each path from /, such as /v1/*."]
               },
               path
      end

      paths = for n <- 1..32, do: "/scope-#{n}/*"
      assert {:ok, marked} = Secrets.mark_package_source(scope, secret, %{@source | paths: paths})
      assert marked.package_source.paths == paths

      assert mark_errors(scope, marked, %{paths: paths ++ ["/scope-33/*"]}) == %{
               paths: ["should have at most 32 item(s)"]
             }
    end

    test "reads only needs paths", %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})

      assert mark_errors(scope, secret, %{paths: [], reads_only: true}) == %{
               paths: ["Reads only needs at least one path."]
             }

      assert {:error, %Ecto.Changeset{} = refused} =
               Secrets.mark_package_source(scope, secret, %{
                 hosts: ["npm.example.com"],
                 scheme: "bearer",
                 reads_only: true
               })

      assert errors_on(refused) == %{paths: ["Reads only needs at least one path."]}
      assert Repo.aggregate(PackageSource, :count) == 0

      assert {:ok, marked} =
               Secrets.mark_package_source(scope, secret, Map.put(@source, :reads_only, true))

      assert %PackageSource{paths: ["/npm/*"], reads_only: true} = marked.package_source

      # A row written past the changeset is refused by the table's check too.
      assert_raise Postgrex.Error, ~r/secret_package_sources_reads_only_check/, fn ->
        Repo.update_all(from(p in PackageSource, where: p.secret_id == ^secret.id),
          set: [paths: nil]
        )
      end
    end

    test "the sign-in takes a user name with basic and a header name with header",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})

      assert mark_errors(scope, secret, %{scheme: "basic"}) == %{
               username: ["Write the user name."]
             }

      for username <- ["", "   ", "re:ader", "re ader"] do
        assert mark_errors(scope, secret, %{scheme: "basic", username: username}) == %{
                 username: ["Write the user name."]
               },
               username
      end

      assert mark_errors(scope, secret, %{scheme: "header"}) == %{
               header: ["Write the header name."]
             }

      for header <- ["", "X Api Key", "Host", "Cookie", "Proxy-Authorization", "X_Qory_Run"] do
        assert mark_errors(scope, secret, %{scheme: "header", header: header}) == %{
                 header: ["Write the header name."]
               },
               header
      end

      assert mark_errors(scope, secret, %{scheme: "digest"}) == %{scheme: ["is invalid"]}
      assert mark_errors(scope, secret, %{scheme: nil}) == %{scheme: ["can't be blank"]}

      # Nothing was stored by a refused mark.
      assert Repo.aggregate(PackageSource, :count) == 0
    end

    test "a secret with value ids is refused, and a marked secret takes no second value",
         %{scope: scope} do
      {:ok, several} =
        Secrets.create_secret(scope, %{
          name: "DEPLOY_KEYS",
          values: [%{value_id: "one", value: "value-one"}, %{value_id: "two", value: "value-two"}]
        })

      assert mark_errors(scope, several, %{}) == %{
               package_source: ["A secret with hosts takes one value. Remove the others."]
             }

      named = create!(scope, %{name: "NAMED"})
      {:ok, named} = Secrets.rename_value(scope, named, nil, "main")

      assert mark_errors(scope, named, %{}) == %{
               package_source: ["A secret with hosts takes one value. Remove the others."]
             }

      secret = create!(scope, %{name: "NPM_TOKEN"})
      {:ok, marked} = Secrets.mark_package_source(scope, secret, @source)

      assert Secrets.add_value(scope, marked, %{
               value_id: "second",
               value: "another-value",
               first_value_id: "first"
             }) == {:error, :package_source}

      assert Secrets.rename_value(scope, marked, nil, "main") == {:error, :package_source}
      assert [%Value{value_id: nil}] = Repo.all(from v in Value, where: v.secret_id == ^secret.id)

      # Its one value is replaced as any secret's.
      assert {:ok, _secret} = Secrets.set_value(scope, marked, nil, "a-new-token-value")
      assert reveal(scope, secret) == {:ok, "a-new-token-value"}
    end

    test "create_secret/2 marks a new secret of one value, and refuses several values",
         %{scope: scope} do
      assert {:ok, secret} =
               Secrets.create_secret(scope, %{
                 name: "NPM_TOKEN",
                 value: @value,
                 package_source: @source
               })

      assert %PackageSource{hosts: ["npm.example.com"], scheme: :bearer} = secret.package_source

      assert {:error, %Ecto.Changeset{} = refused} =
               Secrets.create_secret(scope, %{
                 name: "bad name",
                 value: @value,
                 package_source: %{hosts: [], paths: ["npm"], scheme: "basic"}
               })

      assert %{
               name: [_ | _],
               hosts: ["Add at least one host."],
               paths: ["Write each path from /, such as /v1/*."],
               username: ["Write the user name."]
             } = errors_on(refused)

      assert {:error, %Ecto.Changeset{} = several} =
               Secrets.create_secret(scope, %{
                 name: "SEVERAL",
                 values: [
                   %{value_id: "one", value: "value-one"},
                   %{value_id: "two", value: "value-two"}
                 ],
                 package_source: @source
               })

      assert errors_on(several).package_source == [
               "A secret with hosts takes one value. Remove the others."
             ]

      refute inspect(several, limit: :infinity, printable_limit: :infinity) =~ "value-one"

      # One value with a value id is no package source either.
      assert {:error, %Ecto.Changeset{} = named} =
               Secrets.create_secret(scope, %{
                 name: "NAMED",
                 value: @value,
                 value_id: "main",
                 package_source: @source
               })

      assert errors_on(named).package_source == [
               "A secret with hosts takes one value. Remove the others."
             ]

      assert {:ok, [only]} = Secrets.list_secrets(scope)
      assert only.name == "NPM_TOKEN"
    end

    test "update_secret/3 sets, changes and removes it with the name and the note",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})

      assert {:ok, marked} =
               Secrets.update_secret(scope, secret, %{
                 name: "NPM_TOKEN",
                 note: "Reads packages",
                 package_source: @source
               })

      assert marked.note == "Reads packages"
      assert marked.package_source.hosts == ["npm.example.com"]

      # Without the key, the package source stays.
      assert {:ok, kept} = Secrets.update_secret(scope, marked, %{note: "Reads private packages"})
      assert kept.package_source.hosts == ["npm.example.com"]

      assert {:error, %Ecto.Changeset{} = refused} =
               Secrets.update_secret(scope, kept, %{
                 name: "NPM_TOKEN",
                 package_source: %{@source | hosts: ["https://npm.example.com"]}
               })

      assert errors_on(refused) == %{
               hosts: ["Write a host name, such as api.example.com, with no https:// or path."]
             }

      assert {:ok, unmarked} = Secrets.update_secret(scope, kept, %{package_source: nil})
      assert unmarked.package_source == nil
      assert unmarked.note == "Reads private packages"
    end

    test "deleting the secret deletes its package source", %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN", package_source: @source})
      assert Repo.aggregate(PackageSource, :count) == 1

      assert {:ok, _deleted} = Secrets.delete_secret(scope, secret)
      assert Repo.aggregate(PackageSource, :count) == 0
    end

    test "a member marks none, and a secret of another workspace is not found",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN"})
      %{scope: member} = member_fixture(scope)

      assert Secrets.mark_package_source(member, secret, @source) == {:error, :forbidden}

      other = sign_up_fixture().scope
      assert Secrets.mark_package_source(other, secret, @source) == {:error, :not_found}

      # A model provider's keys are never marked.
      {:ok, provider} =
        Apiary.Connections.create_provider(
          scope,
          %{provider: "anthropic", keys: [%{value_id: "main", value: "sk-fixture-key-0123"}]},
          :workspace
        )

      keys = Repo.get!(Secret, provider.secret_id)
      assert Secrets.mark_package_source(scope, keys, @source) == {:error, :not_found}
      assert Repo.aggregate(PackageSource, :count) == 0
    end

    test "each change is an updated entry of the secret, with the package source and no value",
         %{scope: scope} do
      secret = create!(scope, %{name: "NPM_TOKEN", package_source: @source})

      assert [created] = trail(secret)
      assert created.details["change"] == "created"

      assert created.after["package_source"] == %{
               "hosts" => ["npm.example.com"],
               "paths" => ["/npm/*"],
               "scheme" => "bearer",
               "username" => nil,
               "header" => nil,
               "reads_only" => false
             }

      {:ok, changed} =
        Secrets.mark_package_source(scope, secret, %{@source | paths: ["/npm/*", "/tarballs/*"]})

      # The same again changes nothing and records nothing.
      {:ok, changed} =
        Secrets.mark_package_source(scope, changed, %{@source | paths: ["/npm/*", "/tarballs/*"]})

      {:ok, _unmarked} = Secrets.unmark_package_source(scope, changed)

      assert [_created, marked, unmarked] = trail(secret)
      assert marked.action == "secret.write"
      assert marked.details["change"] == "updated"
      assert marked.details["name"] == "NPM_TOKEN"
      assert marked.before["package_source"]["paths"] == ["/npm/*"]
      assert marked.after["package_source"]["paths"] == ["/npm/*", "/tarballs/*"]
      assert unmarked.details["change"] == "updated"
      assert unmarked.before["package_source"]["hosts"] == ["npm.example.com"]
      assert unmarked.after["package_source"] == nil

      refute inspect(trail(secret), limit: :infinity, printable_limit: :infinity) =~ @value
    end

    test "run_secrets/3 is the secrets in force by name, with hosts or without, each with a fingerprint and no value",
         %{scope: scope, workspace: workspace} do
      beta = create!(scope, %{name: "beta_TOKEN", package_source: @source})
      alpha = create!(scope, %{name: "ALPHA_TOKEN", package_source: %{@source | paths: ["/a/*"]}})
      plain = create!(scope, %{name: "PLAIN"})
      _not_in_force = create!(scope, %{name: "NOT_IN_FORCE"})

      {:ok, _several} =
        Secrets.create_secret(scope, %{
          name: "SEVERAL",
          values: [%{value_id: "one", value: "value-one"}, %{value_id: "two", value: "value-two"}]
        })

      # A forge token's name takes a placeholder, so it goes with hosts; without hosts it is
      # a name Forager leaves out. A model key's name and a denied name take no placeholder.
      forge = create!(scope, %{name: "GITHUB_TOKEN", package_source: @source})
      _forge_plain = create!(scope, %{name: "GITLAB_TOKEN"})
      _model = create!(scope, %{name: "ANTHROPIC_API_KEY", package_source: @source})
      _denied = create!(scope, %{name: "PATH"})

      place = %{organisation_id: workspace.organisation_id, workspace_id: workspace.id}

      entries =
        for name <-
              ~w(beta_TOKEN ALPHA_TOKEN PLAIN SEVERAL GITHUB_TOKEN GITLAB_TOKEN ANTHROPIC_API_KEY PATH),
            do: %{name: name, set_by: :workspace}

      assert {:ok, %{hosts: [first, second, third], session: [session]}} =
               Repo.transact(fn -> {:ok, Secrets.run_secrets(place, entries, lock: true)} end)

      assert %{secret_id: id, name: "ALPHA_TOKEN"} = first
      assert id == alpha.id
      assert first.source.paths == ["/a/*"]
      assert second.secret_id == beta.id
      assert third.secret_id == forge.id
      assert %{secret_id: id, name: "PLAIN", source: nil} = session
      assert id == plain.id

      row = row!(alpha, nil)
      assert first.fingerprint == :crypto.hash(:sha256, row.nonce <> row.ciphertext)
      assert byte_size(first.fingerprint) == 32
      refute first.fingerprint == second.fingerprint
      refute inspect([first, second, third, session]) =~ @value

      # An entry of another level than the secret's row, and none, are read as nothing.
      assert Secrets.run_secrets(place, [%{name: "PLAIN", set_by: :target}]) ==
               %{hosts: [], session: []}

      assert Secrets.run_secrets(place, [%{name: "PLAIN", set_by: :above}]) ==
               %{hosts: [], session: []}

      assert Secrets.run_secrets(place, []) == %{hosts: [], session: []}

      place = Map.put(place, :target_id, nil)
      assert Secrets.reveal_run_secret(place, alpha.id) == {:ok, @value, first.fingerprint}
      assert Secrets.reveal_run_secret(place, plain.id) == {:ok, @value, session.fingerprint}

      # A new value has a new fingerprint; the same value written again has one too.
      {:ok, _secret} = Secrets.set_value(scope, alpha, nil, @value)
      assert {:ok, @value, changed} = Secrets.reveal_run_secret(place, alpha.id)
      refute changed == first.fingerprint

      # A secret of another workspace, and one that is gone, are not found.
      elsewhere = %{place | workspace_id: Ecto.UUID.generate()}
      assert Secrets.reveal_run_secret(elsewhere, alpha.id) == {:error, :not_found}
      {:ok, _deleted} = Secrets.delete_secret(scope, beta)
      assert Secrets.reveal_run_secret(place, beta.id) == {:error, :not_found}

      # A row changed in the database does not decrypt.
      Repo.update_all(from(v in Value, where: v.secret_id == ^alpha.id),
        set: [ciphertext: :crypto.strong_rand_bytes(48)]
      )

      capture_log(fn ->
        assert Secrets.reveal_run_secret(place, alpha.id) == {:error, :unavailable}
      end)
    end

    test "run_secrets/3 leaves out a secret of several values and a model provider's keys",
         %{scope: scope, workspace: workspace} do
      {:ok, several} =
        Secrets.create_secret(scope, %{
          name: "SEVERAL",
          values: [%{value_id: "one", value: "value-one"}, %{value_id: "two", value: "value-two"}]
        })

      # A provider of one key: its secret has one value, as a secret sent to a run has.
      {:ok, provider} =
        Apiary.Connections.create_provider(
          scope,
          %{provider: "anthropic", keys: [%{value_id: "main", value: "sk-fixture-key-0123"}]},
          :workspace
        )

      keys = Repo.get!(Secret, provider.secret_id)
      sent = create!(scope, %{name: "SENT"})
      place = %{organisation_id: workspace.organisation_id, workspace_id: workspace.id}

      entries =
        for name <- [several.name, keys.name, "SENT"], do: %{name: name, set_by: :workspace}

      assert %{hosts: [], session: [%{secret_id: id}]} = Secrets.run_secrets(place, entries)
      assert id == sent.id

      place = Map.put(place, :target_id, nil)
      assert Secrets.reveal_run_secret(place, several.id) == {:error, :not_found}
      assert Secrets.reveal_run_secret(place, keys.id) == {:error, :not_found}
    end

    test "run_secrets/3 sends a secret whose one value has a value id, without hosts",
         %{scope: scope, workspace: workspace} do
      {:ok, named} =
        Secrets.create_secret(scope, %{
          name: "NAMED_VALUE",
          values: [%{value_id: "main", value: "fixture-named-value"}]
        })

      place = %{organisation_id: workspace.organisation_id, workspace_id: workspace.id}
      entries = [%{name: "NAMED_VALUE", set_by: :workspace}]

      assert %{hosts: [], session: [%{secret_id: id, fingerprint: fingerprint}]} =
               Secrets.run_secrets(place, entries)

      assert id == named.id

      assert Secrets.reveal_run_secret(Map.put(place, :target_id, nil), named.id) ==
               {:ok, "fixture-named-value", fingerprint}
    end

    test "an organisation's secret takes hosts, and reaches a run where the edition seals them",
         %{scope: scope, workspace: workspace} do
      Apiary.Edition.put_test_stub(Apiary.EditionStubs.GrantsOrganisationSecrets)

      assert {:ok, secret} =
               Secrets.create_organisation_secret(scope, %{
                 name: "NPM_TOKEN",
                 value: @value,
                 package_source: Map.put(@source, :reads_only, true)
               })

      assert %PackageSource{hosts: ["npm.example.com"], reads_only: true} = secret.package_source

      {:ok, plain} =
        Secrets.create_organisation_secret(scope, %{name: "SIGNING_KEY", value: @value})

      assert {:ok, marked} = Secrets.mark_package_source(scope, plain, @source)
      assert marked.package_source.hosts == ["npm.example.com"]
      assert {:ok, plain} = Secrets.unmark_package_source(scope, marked)
      assert plain.package_source == nil

      place = %{organisation_id: workspace.organisation_id, workspace_id: workspace.id}

      entries =
        for name <- ["NPM_TOKEN", "SIGNING_KEY"], do: %{name: name, set_by: :above}

      assert %{hosts: [%{secret_id: host_id}], session: [%{secret_id: session_id}]} =
               Secrets.run_secrets(place, entries)

      assert host_id == secret.id
      assert session_id == plain.id

      place = Map.put(place, :target_id, nil)
      assert {:ok, @value, _fingerprint} = Secrets.reveal_run_secret(place, secret.id)

      # Where the edition does not seal them, none reaches a run.
      Apiary.Edition.put_test_stub(Apiary.EditionStubs.GrantsOrganisationSecretsWithoutSealing)
      assert Secrets.run_secrets(place, entries) == %{hosts: [], session: []}
      assert Secrets.reveal_run_secret(place, secret.id) == {:error, :not_found}
    end
  end
end

defmodule Apiary.AccessKeysFixtures do
  @moduledoc "Test helpers for access keys."

  alias Apiary.{AccessKeys, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}

  def unique_label, do: "runner #{System.unique_integer([:positive])}"

  @doc """
  A key in the scope's workspace, made in a browser by the scope's person, who must be an
  owner or an admin, on `attrs` `:node` (else a new node, kind `node`). Returns
  `%{access_key: key, secret: seed, pair: key pair, node: node}`: the key carrying its
  workspace and node, as a verified key does (`Apiary.AccessKeys.fetch_for_verification/1`),
  and the raw 32-byte seed that signs as it.
  """
  def access_key_fixture(scope, attrs \\ %{}) do
    attrs = Map.new(attrs)
    {node, attrs} = Map.pop_lazy(attrs, :node, fn -> Apiary.NodesFixtures.node_fixture(scope) end)
    %{access_key: key, pair: pair} = node_key_fixture(scope, node, attrs)

    %{
      access_key: %{key | workspace: scope.workspace, node: node},
      secret: pair.secret,
      pair: pair,
      node: node
    }
  end

  @doc """
  A fresh Ed25519 key pair, as a machine or a browser makes one: `%{public_key: raw,
  encoded: base64url, secret: raw}`.
  """
  def ed25519_key_pair do
    {public, secret} = :crypto.generate_key(:eddsa, :ed25519)
    %{public_key: public, encoded: Base.url_encode64(public, padding: false), secret: secret}
  end

  @doc """
  A key on `node`, made in a browser by the scope's person, an owner or an admin: active
  at once (`browser_key_fixture/3`). Returns `%{access_key: key, pair: key pair}`.
  """
  def node_key_fixture(scope, node, attrs \\ %{}), do: browser_key_fixture(scope, node, attrs)

  @doc """
  A key made in a browser on `node` by the scope's person, an owner or an admin, as the
  Access key tab's Generate a key adds it (`arrived_by: :browser`): active at once.
  Returns `%{access_key: key, pair: key pair}`.
  """
  def browser_key_fixture(scope, node, attrs \\ %{}) do
    pair = ed25519_key_pair()
    attrs = Enum.into(attrs, %{label: unique_label(), public_key: pair.encoded})
    {:ok, key} = AccessKeys.add_access_key(scope, node, attrs)
    %{access_key: key, pair: pair}
  end

  @doc """
  A key enrolled on `node` with a code of the scope's person, an owner or an admin, active
  as such a key is: the code made and used, the key inserted, with its integrity code and
  its row of the ledger, current. The rows `Apiary.AccessKeys.enrol/2` writes, written
  here without a request, with a label any test may choose and no audit entry. Returns
  `%{access_key: key, pair: key pair, code: code row}`.
  """
  def enrolled_key_fixture(scope, node, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{label: unique_label()})
    {:ok, code_row, _code} = AccessKeys.create_enrolment_code(scope, node, attrs)
    pair = ed25519_key_pair()
    now = DateTime.utc_now()
    key_id = AccessKey.generate_key_id()

    code_row =
      code_row
      |> Ecto.Changeset.change(used_at: now, used_by_key_id: key_id, public_key: pair.public_key)
      |> EnrolmentCode.put_integrity()
      |> Repo.update!()

    key =
      %AccessKey{
        id: Ecto.UUID.generate(),
        organisation_id: node.organisation_id,
        workspace_id: node.workspace_id,
        node_id: node.id,
        key_id: key_id,
        public_key: pair.public_key,
        arrived_by: :code,
        enrolment_code_id: code_row.id,
        received_at: now,
        created_by_id: code_row.created_by_id
      }
      |> AccessKey.changeset(%{label: attrs.label})
      |> AccessKey.put_integrity()
      |> Repo.insert!()

    Repo.insert!(%PublicKey{
      public_key: pair.public_key,
      key_id: key_id,
      state: :current,
      received_at: now
    })

    %{access_key: key, pair: pair, code: code_row}
  end

  @doc """
  A key enrolled on `adapter`, an adapter installed with Qory Apiary, or the instance's
  pool or gateway, with a code of the instance, which names no maker: the rows
  `Apiary.AccessKeys.enrol/2` writes, written here without a request or a listing, as
  `enrolled_key_fixture/3` writes them, and no audit entry. Returns
  `%{access_key: key, pair: key pair, code: code row}`.
  """
  def installed_key_fixture(adapter, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{label: unique_label()})
    pair = ed25519_key_pair()
    now = DateTime.utc_now()
    key_id = AccessKey.generate_key_id()
    code = EnrolmentCode.generate(adapter.kind)

    code_row =
      %EnrolmentCode{
        id: Ecto.UUID.generate(),
        node_id: adapter.id,
        code_sha256: EnrolmentCode.hash(code),
        expires_at: DateTime.add(now, 15, :minute),
        used_at: now,
        used_by_key_id: key_id,
        public_key: pair.public_key
      }
      |> Ecto.Changeset.change()
      |> EnrolmentCode.put_integrity()
      |> Repo.insert!()

    key =
      %AccessKey{
        id: Ecto.UUID.generate(),
        node_id: adapter.id,
        key_id: key_id,
        public_key: pair.public_key,
        arrived_by: :code,
        enrolment_code_id: code_row.id,
        received_at: now
      }
      |> AccessKey.changeset(%{label: attrs.label})
      |> AccessKey.put_integrity()
      |> Repo.insert!()

    Repo.insert!(%PublicKey{
      public_key: pair.public_key,
      key_id: key_id,
      state: :current,
      received_at: now
    })

    %{access_key: key, pair: pair, code: code_row}
  end

  @doc """
  member_enrolment/3 is the enrolment request `qory apiary enrol` sends with `code`, the
  code as the person got it, for a fresh key pair named `name`, read as the endpoint reads
  it (`Apiary.Contract.Enrolment.decode/1`): the request and the pair.
  """
  def member_enrolment(code, name \\ "laptop") do
    pair = ed25519_key_pair()
    code = Apiary.Contract.Enrolment.issued_code(code, Apiary.SigningKey.fingerprint())
    timestamp = System.os_time(:second)
    message = Apiary.Contract.SignedMessage.enrolment(code, pair.encoded, name, timestamp)

    proof =
      :crypto.sign(:eddsa, :none, message, [pair.secret, :ed25519])
      |> Apiary.Contract.Ed25519.encode()

    {:ok, request} =
      Jason.encode!(%{
        version: 1,
        code: code,
        name: name,
        public_key: pair.encoded,
        timestamp: timestamp,
        proof: proof
      })
      |> Apiary.Contract.Enrolment.decode()

    {request, pair}
  end

  @doc """
  login_key_fixture/2 is a member key of the scope's person, made by a log-in from the
  terminal on `computer`: a code as the log-in makes it
  (`Apiary.AccessKeys.create_login_code/3`), enrolled with
  (`Apiary.AccessKeys.enrol_member/2`): `%{access_key: key, secret: seed}`, the key as
  enrolled, with its node, and the raw 32-byte seed that signs as it.
  """
  def login_key_fixture(scope, computer \\ "laptop") do
    {request, pair} = scope |> login_code_fixture(computer) |> member_enrolment("another-name")
    {:ok, key} = AccessKeys.enrol_member(request)
    %{access_key: key, secret: pair.secret}
  end

  @doc "login_code_fixture/2 is the code of a log-in from the terminal, in clear, not yet used."
  def login_code_fixture(scope, computer \\ "laptop") do
    {:ok, code} = AccessKeys.create_login_code(scope.user.id, computer, fn _user -> true end)
    code
  end

  @doc """
  old_member_key_fixture/1 is a member key as the account page's code made it, before the
  log-in from the terminal, which nothing makes any more: `arrived_by: :code`, on the member
  node of the scope's person, written here as `installed_key_fixture/2` writes a key.
  Returns `%{access_key: key, secret: seed}`.
  """
  def old_member_key_fixture(scope) do
    # The member node, made with a log-in's code.
    hash = scope |> login_code_fixture() |> EnrolmentCode.login_hash()
    %{node_id: node_id} = Repo.get_by!(EnrolmentCode, code_sha256: hash)
    key_id = AccessKey.generate_key_id()
    pair = ed25519_key_pair()
    now = DateTime.utc_now()

    code_row =
      %EnrolmentCode{
        id: Ecto.UUID.generate(),
        node_id: node_id,
        created_by_id: scope.user.id,
        code_sha256: EnrolmentCode.hash(EnrolmentCode.generate(:member)),
        expires_at: DateTime.add(now, 15, :minute),
        used_at: now,
        used_by_key_id: key_id,
        public_key: pair.public_key
      }
      |> Ecto.Changeset.change()
      |> EnrolmentCode.put_integrity()
      |> Repo.insert!()

    key =
      %AccessKey{
        id: Ecto.UUID.generate(),
        node_id: node_id,
        key_id: key_id,
        public_key: pair.public_key,
        arrived_by: :code,
        enrolment_code_id: code_row.id,
        received_at: now,
        created_by_id: scope.user.id
      }
      |> AccessKey.changeset(%{label: "laptop"})
      |> AccessKey.put_integrity()
      |> Repo.insert!()

    Repo.insert!(%PublicKey{
      public_key: pair.public_key,
      key_id: key_id,
      state: :current,
      received_at: now
    })

    %{access_key: key, secret: pair.secret}
  end
end

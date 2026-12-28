defmodule ApiaryWeb.Contract.MemberKeysTest do
  # A member key, end to end: a person makes its code on their account page
  # (`Apiary.AccessKeys.create_member_code/2`), the computer enrols the key at the
  # enrolment endpoint (`Apiary.AccessKeys.enrol_member/2`), and the key verifies as its
  # person (`Apiary.AccessKeys.fetch_member_key_for_verification/1`) on a pipeline that
  # takes member keys, and on no other. Its revocation by its person or an instance admin,
  # and the deletion of its person's account. Not async: one test turns the feature
  # `secrets` off for the whole node.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, Accounts, Repo, SigningKey}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode}
  alias Apiary.Audit.Entry
  alias Apiary.Contract.{Ed25519, SignedMessage}
  alias Apiary.Nodes.Node
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :secrets

  @enrolment "/.well-known/qory-enrolment"

  # A member of an organisation, who may delete their account; signed in just now, as
  # making a code asks.
  setup do
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: put_in(scope.user.authenticated_at, DateTime.utc_now())}
  end

  # The enrolment request `qory apiary enrol` sends, for a fresh key pair: the answer's
  # conn, and the pair.
  defp enrol(code, opts \\ []) do
    pair = ed25519_key_pair()
    code = code <> "." <> SigningKey.fingerprint()
    timestamp = System.os_time(:second)
    message = SignedMessage.enrolment(code, pair.encoded, "laptop", timestamp)
    proof = :crypto.sign(:eddsa, :none, message, [pair.secret, :ed25519]) |> Ed25519.encode()

    body =
      Jason.encode!(%{
        version: 1,
        code: code,
        name: "laptop",
        public_key: pair.encoded,
        timestamp: timestamp,
        proof: proof
      })

    conn =
      build_conn()
      |> Map.put(:remote_ip, Keyword.get(opts, :remote_ip, {127, 0, 0, 1}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-qory-contract-version", "1")
      |> post(@enrolment, body)

    {conn, pair}
  end

  # A GET signed with the key, verified by the plug as a pipeline of member keys would.
  defp verify_as_member(key_id, seed) do
    target = "/v1/variables"
    timestamp = Integer.to_string(SignedRequest.now())

    build_conn(:get, target)
    |> put_req_header("x-qory-access-key-id", key_id)
    |> put_req_header("x-qory-instance-id", instance_id())
    |> put_req_header("x-qory-timestamp", timestamp)
    |> put_req_header(
      "x-qory-signature-ed25519",
      sign_request(seed, key_id, instance_id(), "GET", target, timestamp)
    )
    |> put_req_header("x-qory-contract-version", "1")
    |> SignedRequest.call(SignedRequest.init(kinds: [:member], rate_limit: :member))
  end

  defp assert_unauthorized(conn) do
    assert conn.status == 401
    assert get_resp_header(conn, "x-qory-signature-ed25519") == []
    assert Jason.decode!(conn.resp_body) == %{"error" => "unauthorized"}
  end

  describe "the key" do
    test "is made with a code on the computer, on the person's member node",
         %{scope: scope} do
      {:ok, _row, code} =
        AccessKeys.create_member_code(scope, %{"label_hint" => "laptop"})

      assert "qecm_" <> _ = code

      {conn, pair} = enrol(code)
      assert conn.status == 201, conn.resp_body
      assert [_signature] = get_resp_header(conn, "x-qory-signature-ed25519")

      assert %{"node_kind" => "member", "node_id" => "mb_" <> _ = node_id} =
               answer = Jason.decode!(conn.resp_body)

      assert "ak_" <> _ = answer["access_key_id"]
      assert answer["stored_secrets"] == false

      key = Repo.get_by!(AccessKey, key_id: answer["access_key_id"])
      assert key.public_key == pair.public_key
      assert key.created_by_id == scope.user.id
      assert is_nil(key.organisation_id) and is_nil(key.workspace_id)

      node = Repo.get!(Node, key.node_id)
      assert %Node{kind: :member, public_id: ^node_id, organisation_id: nil} = node
      assert node.user_id == scope.user.id
      assert AccessKeys.member_node(scope).id == node.id

      # The second code uses the same node; another person gets their own.
      %{access_key: second} = member_key_fixture(scope)
      assert second.node_id == node.id
      %{scope: other} = sign_up_fixture()
      %{access_key: theirs} = member_key_fixture(other)
      refute theirs.node_id == node.id
      assert [%AccessKey{}] = AccessKeys.list_member_keys(other)
      assert length(AccessKeys.list_member_keys(scope)) == 2

      # Its code and its key, in the instance organisation's trail, with the node's id.
      instance = Apiary.Edition.instance_organisation_id()

      entries =
        Repo.all(
          from e in Entry,
            where: e.organisation_id == ^instance and e.actor_id == ^scope.user.id,
            where: e.action == "access_key.create_code"
        ) ++
          Repo.all(
            from e in Entry,
              where: e.organisation_id == ^instance and e.subject_id == ^key.id,
              where: e.action == "access_key.add"
          )

      assert [_, _, _] = entries
      for entry <- entries, do: assert(entry.details["node_id"] == node_id)
    end

    test "a member's code sent to the enrolment of other kinds is refused, and another kind's to a member's",
         %{scope: scope} do
      {:ok, _row, code} = AccessKeys.create_member_code(scope)
      {request, _pair} = member_enrolment(code)
      assert AccessKeys.enrol(request) == {:error, :unauthorized}
      refute Repo.exists?(from k in AccessKey, where: k.created_by_id == ^scope.user.id)

      admin = Apiary.OrganisationsFixtures.instance_admin_scope()
      {:ok, _row, diagnostics} = AccessKeys.create_diagnostics_code(admin)
      {request, _pair} = member_enrolment(diagnostics)
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}

      %{scope: owner} = sign_up_fixture()
      node = Apiary.NodesFixtures.node_fixture(owner)
      {:ok, _row, node_code} = AccessKeys.create_enrolment_code(owner, node, %{})
      {request, _pair} = member_enrolment(node_code)
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}

      # Nor for an instance admin, who may make the codes of the other kinds at the instance:
      # the kind of the node is the wall, not the maker.
      admin = put_in(admin.user.authenticated_at, DateTime.utc_now())
      {:ok, _row, admins} = AccessKeys.create_member_code(admin)
      {request, _pair} = member_enrolment(admins)
      assert AccessKeys.enrol(request) == {:error, :unauthorized}

      # A member's code whose prefix names another kind is no code.
      "qecm_" <> rest = code
      {request, _pair} = member_enrolment("qecd_" <> rest)
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}
      assert AccessKeys.enrol(request) == {:error, :unauthorized}
    end

    test "is made by its person alone, after a recent sign-in", %{scope: scope} do
      stale = put_in(scope.user.authenticated_at, DateTime.add(DateTime.utc_now(), -1, :day))
      assert AccessKeys.create_member_code(stale) == {:error, :sudo}
      assert AccessKeys.member_node(scope) == nil
    end

    test "its code enrols nothing once its person's account is deleted", %{scope: scope} do
      {:ok, _row, code} = AccessKeys.create_member_code(scope)
      {:ok, _} = Accounts.delete_user(scope)

      {request, _pair} = member_enrolment(code)
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}
      refute Repo.exists?(from k in AccessKey, where: k.created_by_id == ^scope.user.id)
    end

    test "acts as the person who made its code, and as nobody once its node names another",
         %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)

      assert {:ok, %AccessKey{created_by: %Accounts.User{id: id}, node: %Node{kind: :member}}} =
               AccessKeys.fetch_member_key_for_verification(key.key_id)

      assert id == scope.user.id

      conn = verify_as_member(key.key_id, seed)
      refute conn.halted
      assert conn.assigns.access_key.created_by.id == scope.user.id

      # A node moved to another person outside the application binds nobody: the code's
      # maker is the person, under its integrity code.
      %{user: other} = sign_up_fixture()
      Repo.update_all(from(n in Node, where: n.id == ^key.node_id), set: [user_id: other.id])
      assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
      assert_unauthorized(verify_as_member(key.key_id, seed))
    end

    test "is refused once its code's row changed outside the application", %{scope: scope} do
      %{access_key: key} = member_key_fixture(scope)
      %{user: other} = sign_up_fixture()

      Repo.update_all(from(c in EnrolmentCode, where: c.id == ^key.enrolment_code_id),
        set: [created_by_id: other.id]
      )

      Repo.update_all(from(n in Node, where: n.id == ^key.node_id), set: [user_id: other.id])

      Repo.update_all(from(k in AccessKey, where: k.id == ^key.id),
        set: [created_by_id: other.id]
      )

      assert ExUnit.CaptureLog.capture_log(fn ->
               assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
             end) =~ "enrolment code row does not match its integrity code"
    end

    test "is revoked by its person, with an entry, and is refused from then on",
         %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      refute verify_as_member(key.key_id, seed).halted

      # The paths of another kind's keys do not reach it.
      assert {:error, :not_found} = AccessKeys.revoke_access_key(scope, key)
      assert {:error, :not_found} = AccessKeys.revoke_diagnostics_key(scope, key)

      assert {:ok, %AccessKey{revoked_at: %DateTime{}}} =
               AccessKeys.revoke_member_key(scope, key)

      assert {:ok, %AccessKey{}} = AccessKeys.revoke_member_key(scope, key)
      assert AccessKeys.list_member_keys(scope) == []
      assert_unauthorized(verify_as_member(key.key_id, seed))

      assert [%Entry{details: %{"node_id" => "mb_" <> _, "reason" => "revoked"}}] =
               Repo.all(
                 from e in Entry,
                   where: e.subject_id == ^key.id and e.action == "access_key.revoke"
               )
    end

    test "is revoked by an instance admin, and by no other person", %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      %{scope: other} = sign_up_fixture()

      assert AccessKeys.revoke_member_key(other, key) == {:error, :not_found}
      refute verify_as_member(key.key_id, seed).halted

      # The paths of another kind's keys do not reach it, an instance admin's either.
      admin = Apiary.OrganisationsFixtures.instance_admin_scope()
      assert {:error, :not_found} = AccessKeys.revoke_access_key(admin, key)
      assert {:error, :not_found} = AccessKeys.revoke_diagnostics_key(admin, key)
      refute verify_as_member(key.key_id, seed).halted

      assert {:ok, %AccessKey{revoked_by_id: by}} = AccessKeys.revoke_member_key(admin, key)
      assert by == admin.user.id
      assert_unauthorized(verify_as_member(key.key_id, seed))
    end

    test "are revoked all at once by an instance admin, codes cancelled, by no other person",
         %{scope: scope} do
      %{access_key: one, secret: seed} = member_key_fixture(scope)
      %{access_key: two} = member_key_fixture(scope)
      {:ok, code_row, _code} = AccessKeys.create_member_code(scope)
      %{scope: other} = sign_up_fixture()
      admin = Apiary.OrganisationsFixtures.instance_admin_scope()

      # Asked of the instance: a person, their own keys included, may not.
      for refused <- [other, scope] do
        assert {:error, _reason} = AccessKeys.revoke_account_member_keys(refused, scope.user.id)
        assert AccessKeys.member_key_holders(refused) == MapSet.new()
      end

      refute verify_as_member(one.key_id, seed).halted
      assert scope.user.id in AccessKeys.member_key_holders(admin)

      assert {:ok, key_ids} = AccessKeys.revoke_account_member_keys(admin, scope.user.id)
      assert Enum.sort(key_ids) == Enum.sort([one.key_id, two.key_id])
      assert AccessKeys.list_member_keys(scope) == []
      assert %EnrolmentCode{cancelled_at: %DateTime{}} = Repo.get!(EnrolmentCode, code_row.id)
      assert_unauthorized(verify_as_member(one.key_id, seed))
      refute scope.user.id in AccessKeys.member_key_holders(admin)

      entries =
        Repo.all(
          from e in Entry,
            where: e.subject_id in ^[one.id, two.id] and e.action == "access_key.revoke",
            select: e.actor_id
        )

      assert entries == [admin.user.id, admin.user.id]

      # Again, nothing left; an account that does not exist is not found.
      assert AccessKeys.revoke_account_member_keys(admin, scope.user.id) == {:ok, []}

      assert AccessKeys.revoke_account_member_keys(admin, Ecto.UUID.generate()) ==
               {:error, :not_found}

      assert AccessKeys.revoke_account_member_keys(admin, "not-an-id") == {:error, :not_found}
    end

    test "is revoked with its person's account, and its outstanding codes cancelled",
         %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      {:ok, code_row, _code} = AccessKeys.create_member_code(scope)

      assert {:ok, _} = Accounts.delete_user(scope)

      assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
      assert %EnrolmentCode{cancelled_at: %DateTime{}} = Repo.get!(EnrolmentCode, code_row.id)
      assert_unauthorized(verify_as_member(key.key_id, seed))

      assert [%Entry{actor_id: actor_id}] =
               Repo.all(
                 from e in Entry,
                   where: e.subject_id == ^key.id and e.action == "access_key.revoke"
               )

      assert actor_id == scope.user.id
    end

    # Whoever signs up with someone else's address on an instance without mail sets a
    # password, signs in and may make a key: the owner's first link ends it.
    test "is revoked by the first log-in link of an unconfirmed account, with its codes" do
      user = Apiary.AccountsFixtures.unconfirmed_user_fixture()
      user = Apiary.AccountsFixtures.set_password(user)
      scope = Accounts.Scope.for_user(%{user | authenticated_at: DateTime.utc_now()})
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      {:ok, _row, code} = AccessKeys.create_member_code(scope)

      {link, _hashed} = Apiary.AccountsFixtures.generate_user_magic_link_token(user)
      assert {:ok, {_user, _ended}, :password_removed} = Accounts.login_user_by_magic_link(link)

      assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
      assert_unauthorized(verify_as_member(key.key_id, seed))
      {request, _pair} = member_enrolment(code)
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}

      # A confirmed account's link ends nothing.
      %{access_key: later} = member_key_fixture(scope)
      {link, _hashed} = Apiary.AccountsFixtures.generate_user_magic_link_token(user)
      assert {:ok, {_user, []}} = Accounts.login_user_by_magic_link(link)
      assert %AccessKey{revoked_at: nil} = Repo.get!(AccessKey, later.id)
    end

    test "is revoked with an account the instance deletes", %{owner: owner} do
      %{scope: member} = member_fixture(owner)
      %{access_key: key} = member_key_fixture(member)

      assert {:ok, _} = Accounts.delete_user(member.user, origin: nil)

      assert %AccessKey{revoked_at: %DateTime{}, revoked_by_id: nil} =
               Repo.get!(AccessKey, key.id)

      assert [%Entry{actor_kind: :instance}] =
               Repo.all(
                 from e in Entry,
                   where: e.subject_id == ^key.id and e.action == "access_key.revoke"
               )
    end

    test "is refused while its person's account is out of use, before any revocation",
         %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      # As a deletion would leave it without revoking: the account alone is gone.
      Repo.update_all(from(u in Accounts.User, where: u.id == ^scope.user.id),
        set: [deleted_at: DateTime.utc_now()]
      )

      assert AccessKeys.fetch_member_key_for_verification(key.key_id) == :error
      assert_unauthorized(verify_as_member(key.key_id, seed))
    end

    test "is held to the limit of keys a person holds", %{scope: scope} do
      limit = AccessKeys.member_key_limit()
      for _n <- 1..limit, do: member_key_fixture(scope)

      {:ok, _row, code} = AccessKeys.create_member_code(scope)
      {conn, _pair} = enrol(code, remote_ip: {10, 0, 2, 1})
      assert conn.status == 409
      assert Jason.decode!(conn.resp_body)["error"] == "key_limit"
      assert length(AccessKeys.list_member_keys(scope)) == limit
    end

    @tag :feature_sets
    test "is made and enrolled only with the feature secrets", %{scope: scope} do
      {:ok, _row, code} = AccessKeys.create_member_code(scope)
      {request, _pair} = member_enrolment(code)

      previous = Application.get_env(:apiary, :features)
      on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
      Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

      assert AccessKeys.create_member_code(scope) == {:error, :not_found}
      assert AccessKeys.enrol_member(request) == {:error, :unauthorized}
    end

    @tag :feature_sets
    test "made with the feature secrets, is listed and revoked without it", %{scope: scope} do
      %{access_key: key} = member_key_fixture(scope)

      previous = Application.get_env(:apiary, :features)
      on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
      Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

      assert [%AccessKey{id: id}] = AccessKeys.list_member_keys(scope)
      assert id == key.id

      assert {:ok, %AccessKey{revoked_at: %DateTime{}}} =
               AccessKeys.revoke_member_key(scope, key)

      assert AccessKeys.list_member_keys(scope) == []
    end

    @tag :feature_sets
    test "made with the feature secrets, are revoked by an instance admin without it",
         %{scope: scope} do
      %{access_key: one} = member_key_fixture(scope)
      %{access_key: two} = member_key_fixture(scope)
      admin = Apiary.OrganisationsFixtures.instance_admin_scope()

      previous = Application.get_env(:apiary, :features)
      on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
      Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:secrets])

      assert {:ok, %AccessKey{revoked_at: %DateTime{}}} =
               AccessKeys.revoke_member_key(admin, one)

      assert scope.user.id in AccessKeys.member_key_holders(admin)
      assert {:ok, [key_id]} = AccessKeys.revoke_account_member_keys(admin, scope.user.id)
      assert key_id == two.key_id
      assert AccessKeys.list_member_keys(scope) == []
    end
  end

  describe "the key on the signed routes" do
    setup %{scope: scope} do
      %{access_key: key, secret: seed} = member_key_fixture(scope)
      %{key: key, seed: seed}
    end

    test "passes no signed route but a variable's set and unset", %{key: key, seed: seed} do
      # The two routes that take a member key (`ApiaryWeb.Contract.MemberVariablesController`).
      member_routes = ["/v1/variables/:name", "/v1/variables/:name/unset"]

      routes =
        for %{verb: verb, path: path, plug: plug} <- Phoenix.Router.routes(ApiaryWeb.Router),
            String.starts_with?(path, "/v1/") or path == "/.well-known/qory-configuration",
            path not in member_routes,
            do: {verb, path, plug}

      assert Enum.count(Phoenix.Router.routes(ApiaryWeb.Router), &(&1.path in member_routes)) ==
               2

      assert length(routes) > 20

      for {verb, path, plug} <- routes do
        target =
          path
          |> String.replace(":run_id", "rn_0000000000000000")
          |> String.replace(":dispatch_id", "dp_0000000000000000")

        conn =
          case verb do
            :get ->
              signed_get(build_conn(), key.key_id, seed, target)

            :post ->
              type =
                if path == "/v1/events",
                  do: "application/cloudevents-batch+json",
                  else: "application/json"

              signed_post(build_conn(), key.key_id, seed, "{}",
                target: target,
                content_type: type
              )
          end

        # Refused by the signed check, or, for a route of a feature the instance does not
        # have, not found before any check.
        gated? = not is_nil(ApiaryWeb.Features.gate(plug))
        assert conn.status == 401 or (gated? and conn.status == 404), "#{verb} #{path}"
      end
    end

    test "relays no enrolment, as a gateway's key does", %{key: key, seed: seed} do
      body = ~s({"version":1})
      signature = sign_request(seed, key.key_id, instance_id(), "POST", @enrolment, body)

      conn =
        Plug.Test.conn(:post, @enrolment, body)
        |> Plug.Conn.assign(:raw_body, body)
        |> put_req_header("x-qory-access-key-id", key.key_id)
        |> put_req_header("x-qory-instance-id", instance_id())
        |> put_req_header("x-qory-signature-ed25519", signature)

      assert SignedRequest.relayed(conn) == :unauthorized
    end

    test "a pipeline of member keys takes no other kind's key", %{owner: owner} do
      %{access_key: node_key, secret: node_seed} = access_key_fixture(owner)
      assert_unauthorized(verify_as_member(node_key.key_id, node_seed))

      assert_raise ArgumentError, fn -> SignedRequest.init(kinds: [:member, :node]) end
    end
  end
end

defmodule Apiary.AccessKeys do
  @moduledoc """
  Access keys: a workspace's credentials for the server contract
  (`Apiary.AccessKeys.AccessKey`). Each has one Ed25519 public key and belongs to one node
  or node pool of the workspace (`Apiary.Nodes`); a node holds several over its life.
  Owners and admins alone manage them:

    * an **enrolment code** (`create_enrolment_code/3`, `access_key.create_code`) is
      single use and expires after `code_ttl_minutes/0`; it carries the settings the key
      it brings gets, and is returned once, kept only as its SHA-256; an outstanding one
      is cancelled with `cancel_code/2` (`access_key.cancel_code`);
    * a machine **enrols** a key with a code (`enrol/2`, the Forager contract's
      enrolment): the code is the approval, so the key is active as it is made, while
      the code's maker is still an owner or an admin of its workspace; the code is the
      authority, and the key itself the actor of its entry, `access_key.add`;
    * a key **made in a browser** (`add_access_key/3`, `access_key.add`) is added by its
      public key alone, active as it is added, marked `arrived_by: :browser`: its secret
      stayed in the browser that made it, and Qory Apiary never receives it;
    * a key is **revoked** (`revoke_access_key/2`, `access_key.revoke`), and every key of
      a deleted node with it (`Apiary.Nodes.delete_node/2`).

  A node holds at most two keys at a time: a key made in a browser or an enrolment is
  refused while it holds two, `{:error, :key_limit}`. A key's label is unique among the node's keys in
  use. There is no rotation of a key: to replace a lost key, a new key is added for the
  same node, and the old one revoked.

  **The checks.** Every public key received passes the key checks of
  `Apiary.Contract.Ed25519` and is not in the ledger (`Apiary.AccessKeys.PublicKey`),
  where every key's public key is written in the transaction that makes the key and
  stays, a tombstone once the key is retired: one public key, one access key, ever. A key
  refused by either gets one answer, "this key cannot be used", so a refusal reveals
  nothing about other keys; at enrolment the contract has the checks' refusal sent
  unsigned and the ledger's signed, and only a request whose proof verifies under the key,
  made by the key's holder, gets as far as the ledger. A key's row and an enrolment code's carry an integrity code
  (`Apiary.Integrity`), written with every change and checked before the row is trusted:
  `fetch_for_verification/1` refuses a key whose row does not match it.

  **Locks.** A change of a node's keys locks the node's row `FOR UPDATE`, then the key's
  or the code's, so the limit counts every change before it.

  Every change of a key leaves an audit entry (`Apiary.Audit`) in its transaction: its
  arrival and revocation, with its fingerprint; a code's making and cancelling, on its
  node. Never a secret, nor a code.

  **A key enrolled is announced** on its node's topic (`topic/2`), once its transaction
  has committed, so that the page that showed the command sees the machine connect.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Access, Accounts, Adapters, Audit, Repo}
  alias Apiary.Adapters.Installed
  alias Apiary.Adapters.Installed.CodeFile
  alias Apiary.Nodes.Installed, as: NodesInstalled
  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Contract.{Ed25519, Enrolment}
  alias Apiary.LogMetadata
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Workspace, Organisation}
  alias Apiary.Runs.RateLimit

  @code_ttl_minutes 15
  @key_limit 2
  # The kinds of node that get their codes from the instance: an adapter installed with Qory
  # Apiary, and the instance's pool and gateway.
  @installed_kinds [:adapter, :pool, :gateway]
  # The kinds of node at the instance, with no organisation and no workspace: those, and
  # the diagnostics node, which holds the diagnostics keys (`create_diagnostics_code/2`).
  @instance_kinds @installed_kinds ++ [:diagnostics]
  # The diagnostics keys the instance holds at once, not revoked.
  @diagnostics_key_limit 20
  # How long the code of a log-in from the terminal works: `qory` redeems it at once.
  @login_code_ttl_seconds 120
  # A code's own limit at enrolment, as `Apiary.Runs.RateLimit` counts it: requests a
  # second, and at once.
  @code_limit [rate: 1, burst: 5]

  def change_access_key(%AccessKey{} = access_key, attrs \\ %{}) do
    AccessKey.changeset(access_key, attrs)
  end

  @doc """
  Revokes a key (`access_key.revoke`, owners and admins): verification fails from now on,
  and its public key becomes a tombstone in the ledger. Revoking a revoked key changes
  nothing.
  """
  @spec revoke_access_key(Scope.t(), AccessKey.t()) ::
          {:ok, AccessKey.t()} | {:error, Access.reason()}
  def revoke_access_key(%Scope{} = scope, %AccessKey{} = access_key) do
    change_node_key(scope, :"access_key.revoke", access_key, fn recorder, node, current ->
      case AccessKey.status(current) do
        :revoked ->
          {:ok, current}

        :active ->
          retire(recorder, node, current, :"access_key.revoke", :revoked)
      end
    end)
    |> tap(&nudge_installed/1)
  end

  # An adapter's key revoked, once that committed: the installer passes at once, so an
  # installed adapter that lost its last key gets a code without waiting
  # (`Apiary.Adapters.Installed.nudge/0`). A node's key, which has an organisation, says
  # nothing.
  defp nudge_installed({:ok, %AccessKey{organisation_id: nil, workspace_id: nil}}),
    do: Installed.nudge()

  defp nudge_installed(_result), do: :ok

  @doc """
  The key behind a key id, for request verification, with its workspace, read in the same
  query (its domain names a run's target, `Apiary.Policy.Serving`), and its node.
  `:error` for a key id the workspace does not hold or has revoked, for a key of a deleted
  node, for a key of a workspace or an organisation marked for deletion
  (`Apiary.Deletion`), which answers as a revoked key does until its deletion is
  cancelled, and for a key of a node or a node pool of an organisation
  the edition stopped (`c:Apiary.Edition.active_organisations/2`), which answers so until it
  is in use again: a key is a workspace's, not a person's, so a suspended membership or an
  account out of use leaves the keys working. The key of an organisation's gateway is
  verified while its organisation is out of use, and acts for a run only while the run's
  place is in use (`place_in_use?/2`), so it acts for none of its organisation's runs
  while its organisation is out of use. It keeps the keys it holds
  and enrols no new one: an enrolment is refused while its organisation is out of use, as
  every enrolment code of an organisation out of use is. A workspace's gateway is held to its organisation's use as any node is.

  Its integrity code is checked first: a row that does not match it, changed outside the
  application, is `{:error, :integrity}`, with a line in the log.
  """
  @spec fetch_for_verification(term) :: {:ok, AccessKey.t()} | :error | {:error, :integrity}
  def fetch_for_verification(key_id) when is_binary(key_id) do
    query = where(verifiable_query(), [k], k.key_id == ^key_id)

    case Repo.one(query) do
      %AccessKey{} = access_key ->
        case AccessKey.verify_integrity(access_key) do
          :ok ->
            {:ok, access_key}

          {:error, _reason} ->
            ids = LogMetadata.metadata(access_key.organisation_id, access_key.workspace_id)
            tampered(key_id, ids)
        end

      nil ->
        :error
    end
  end

  def fetch_for_verification(_key_id), do: :error

  @doc """
  active_key?/1 says whether `node` holds an active access key now: a key
  `fetch_for_verification/1` would answer with, not revoked, of a node in use, of a
  workspace and an organisation neither marked for deletion nor, for a node or a node
  pool, out of use (`c:Apiary.Edition.active_organisations/2`), whose integrity code
  holds. A gateway without one can serve no run.
  """
  @spec active_key?(Node.t()) :: boolean
  def active_key?(%Node{} = node), do: active_keys(node) != []

  @doc """
  active_keys/1 is the access keys `node` holds active now, as `active_key?/1` counts them,
  oldest first: during a replacement, the key in use, then the one that replaces it. A
  run key names a gateway's by them (`Apiary.Runs.RunKey`).
  """
  @spec active_keys(Node.t()) :: [AccessKey.t()]
  def active_keys(%Node{id: node_id}) do
    verifiable_query()
    |> where([k], k.node_id == ^node_id)
    |> order_by([k], asc: k.received_at, asc: k.inserted_at, asc: k.id)
    |> Repo.all()
    |> Enum.filter(&(AccessKey.verify_integrity(&1) == :ok))
  end

  @doc """
  place_in_use?/2 says whether a key of `workspace_id`, of `organisation_id`, could be
  verified as far as its place goes: the workspace and the organisation neither marked
  for deletion nor out of use (`c:Apiary.Edition.active_organisations/2`), the check the
  verification of a node's or a node pool's key makes. A run through a gateway is held to
  it for the run's place, which may not be the gateway key's: at its attach, its batches
  and its reload.
  """
  @spec place_in_use?(Ecto.UUID.t(), Ecto.UUID.t()) :: boolean
  def place_in_use?(organisation_id, workspace_id) do
    from(w in Workspace,
      join: o in assoc(w, :organisation),
      as: :organisation,
      where: w.id == ^workspace_id and o.id == ^organisation_id,
      where: is_nil(w.deletion_marked_at) and is_nil(o.deletion_marked_at)
    )
    |> Apiary.Edition.active_organisations(:organisation)
    |> Repo.exists?()
  end

  @doc false
  # organisation_in_use?/1 says whether the organisation `organisation_id` is in use: there,
  # not marked for deletion, and not out of use (`c:Apiary.Edition.active_organisations/2`),
  # the check `place_in_use?/2` makes of a run's organisation. An adapter's key, which has
  # none, acts for an organisation through its connection while it is.
  @spec organisation_in_use?(term) :: boolean
  def organisation_in_use?(organisation_id) do
    case Ecto.UUID.cast(organisation_id) do
      {:ok, id} ->
        from(o in Organisation,
          as: :organisation,
          where: o.id == ^id and is_nil(o.deletion_marked_at)
        )
        |> Apiary.Edition.active_organisations(:organisation)
        |> Repo.exists?()

      :error ->
        false
    end
  end

  # The keys a request could be verified under, with their workspace and node: not
  # revoked, of a node in use, of a workspace and an organisation neither marked for
  # deletion nor, but for an organisation's gateway, out of use. The key of a gateway of an
  # organisation, which has no workspace, is verified while its organisation is out of
  # use. A workspace's gateway serves that workspace alone, and is held to it as any node
  # is. For each run, the run's place is checked (`place_in_use?/2`), so a gateway acts for
  # none of its organisation's runs while that organisation is out of use. A key without an organisation, of an adapter or of the instance's pool or
  # gateway, none of which has one, is the instance's: no organisation's state holds it,
  # whatever it is.
  defp verifiable_query do
    in_use =
      from(o in Organisation, as: :organisation, select: o.id)
      |> Apiary.Edition.active_organisations(:organisation)

    from(k in AccessKey,
      left_join: w in assoc(k, :workspace),
      left_join: o in assoc(k, :organisation),
      join: n in assoc(k, :node),
      where: is_nil(k.revoked_at),
      where: is_nil(w.deletion_marked_at) and is_nil(o.deletion_marked_at),
      where: is_nil(n.deleted_at),
      where:
        (n.kind in ^@instance_kinds and is_nil(k.organisation_id) and
           is_nil(k.workspace_id) and is_nil(n.organisation_id) and is_nil(n.workspace_id)) or
          (not is_nil(o.id) and
             ((n.kind == :gateway and is_nil(n.workspace_id)) or o.id in subquery(in_use))),
      preload: [workspace: w, node: n, organisation: o]
    )
  end

  # The key id is public; nothing of the row is in the line but the organisation and
  # workspace ids, as metadata.
  defp tampered(key_id, metadata) do
    Logger.error(
      "access key row does not match its integrity code key_id=#{key_id}: " <>
        "it was changed outside the application, or under another APIARY_ENCRYPTION_SECRET",
      metadata
    )

    {:error, :integrity}
  end

  ## Codes, keys and their limits

  @doc """
  code_ttl_minutes/0 is how long an enrolment code may be used once made:
  #{@code_ttl_minutes} minutes, fixed, which no configuration changes.
  """
  @spec code_ttl_minutes() :: pos_integer
  def code_ttl_minutes, do: @code_ttl_minutes

  @doc """
  key_variable/1 is the variable that names `key` to Forager when it is given its key in
  variables rather than in the Forager file: `QORY_ACCESS_KEY_ID`, the key's id. It is the
  key's part of what Forager is given, and nothing of it is secret. The key's secret,
  `QORY_ACCESS_KEY_SECRET`, is not Qory Apiary's to give; the server's part is
  `server_variable/1`.
  """
  @spec key_variable(AccessKey.t()) :: {String.t(), String.t()}
  def key_variable(%AccessKey{key_id: key_id}) when is_binary(key_id),
    do: {"QORY_ACCESS_KEY_ID", key_id}

  @doc """
  server_variable/1 is the server's part of Forager's variables, the same for every key,
  node, workspace and organisation of the instance: `QORY_APIARY_PUBLIC_KEY`, the pin as
  JSON. `pin` is the server's `apiary_public_key` list
  (`Apiary.SigningKey.apiary_public_key/0`), the instance's signing key: no key is
  asked for.
  """
  @spec server_variable([%{required(String.t()) => String.t()}, ...]) :: {String.t(), String.t()}
  def server_variable(pin \\ Apiary.SigningKey.apiary_public_key()) do
    json =
      Enum.map(pin, fn %{"alg" => alg, "public_key" => public_key} ->
        Jason.OrderedObject.new([{"alg", alg}, {"public_key", public_key}])
      end)

    {"QORY_APIARY_PUBLIC_KEY", Jason.encode!(json)}
  end

  @doc """
  key_line/1 is `key`'s line of the Forager file's `server` section, `access_key_id`,
  indented as it sits under `server:`. The key's secret is the machine's alone.
  """
  @spec key_line(AccessKey.t()) :: String.t()
  def key_line(%AccessKey{key_id: key_id}) when is_binary(key_id),
    do: "  access_key_id: #{key_id}"

  @doc """
  server_lines/2 is the server's lines of the Forager file's `server` section, the same for
  every key of the instance, each indented as it sits under `server:`: `url`, the line of
  `base_url`, the address machines reach the server at; and `public_key`, the lines of
  `apiary_public_key`, the pin, in YAML's flow form, one line per key. `pin` is
  `Apiary.SigningKey.apiary_public_key/0`'s list: no key is asked for.
  """
  @spec server_lines(String.t(), [%{required(String.t()) => String.t()}, ...]) ::
          %{url: String.t(), public_key: [String.t(), ...]}
  def server_lines(base_url, pin \\ Apiary.SigningKey.apiary_public_key())
      when is_binary(base_url) do
    pins =
      Enum.map(pin, fn %{"alg" => alg, "public_key" => public_key} ->
        "    - {alg: #{alg}, public_key: #{public_key}}"
      end)

    %{url: "  url: #{base_url}", public_key: ["  apiary_public_key:" | pins]}
  end

  @doc """
  via_lines/1 is the lines of the Forager file's `server` section that send a machine's
  requests to the server through a gateway at `gateway_url`, each indented as
  `server_lines/2`'s sit under `server:`: `via:`, then its `url`. The gateway passes each
  request, and the server's signed answer, on unchanged.
  """
  @spec via_lines(String.t()) :: [String.t(), ...]
  def via_lines(gateway_url) when is_binary(gateway_url),
    do: ["  via:", "    url: #{gateway_url}"]

  @doc """
  key_limit/0 is how many keys a node holds at most at a time, not revoked:
  #{@key_limit}. A key made in a browser (`add_access_key/3`) and an enrolment (`enrol/2`)
  count them under the node's lock.
  """
  @spec key_limit() :: pos_integer
  def key_limit, do: @key_limit

  @doc """
  list_for_node/2 is `node`'s keys, of the scope's workspace: those in use first, then the
  revoked; newest first within each, with the enrolment code each arrived by, if any.
  """
  @spec list_for_node(Scope.t(), Node.t()) :: [AccessKey.t()]
  def list_for_node(%Scope{} = scope, %Node{id: node_id} = node) do
    Repo.all(
      from k in in_place(AccessKey, scope, read_place(scope, node)),
        where: k.node_id == ^node_id,
        order_by: [asc: not is_nil(k.revoked_at), desc: k.inserted_at, desc: k.id],
        preload: [:enrolment_code]
    )
  end

  @doc """
  list_workspace_node_keys/1 is the keys of the scope's workspace's nodes and node pools in
  use, not revoked (so active), each with its node, newest first.
  """
  @spec list_workspace_node_keys(Scope.t()) :: [AccessKey.t()]
  def list_workspace_node_keys(%Scope{} = scope) do
    Repo.all(
      from k in in_workspace(AccessKey, scope),
        join: n in assoc(k, :node),
        where: is_nil(k.revoked_at) and is_nil(n.deleted_at),
        order_by: [desc: k.inserted_at, desc: k.id],
        preload: [node: n]
    )
  end

  @doc """
  list_enrolment_codes/2 is `node`'s outstanding enrolment codes, neither used, nor
  cancelled, nor expired, newest first. A code itself is never among what they hold.
  """
  @spec list_enrolment_codes(Scope.t(), Node.t()) :: [EnrolmentCode.t()]
  def list_enrolment_codes(%Scope{} = scope, %Node{id: node_id} = node) do
    now = DateTime.utc_now()

    Repo.all(
      from c in in_place(EnrolmentCode, scope, read_place(scope, node)),
        where: c.node_id == ^node_id and is_nil(c.used_at) and is_nil(c.cancelled_at),
        where: c.expires_at > ^now,
        order_by: [desc: c.inserted_at, desc: c.id]
    )
  end

  @doc """
  create_enrolment_code/3 makes an enrolment code for `node` (`access_key.create_code`,
  owners and admins), with a `label_hint` for the key it brings from `attrs`. The code
  expires after `code_ttl_minutes/0`.

  Returns `{:ok, code_row, code}`, with the code in clear, the prefix of the node's kind
  and 26 characters (`Apiary.AccessKeys.EnrolmentCode.generate/1`), this once: it is never
  stored. Otherwise `{:error, changeset}`, `{:error, :forbidden}`, `{:error, :sudo}` where
  the code asks for a recent sign-in first, or `{:error, :not_found}` for a node deleted
  or not the workspace's.
  """
  @spec create_enrolment_code(Scope.t(), Node.t(), map) ::
          {:ok, EnrolmentCode.t(), String.t()}
          | {:error, Ecto.Changeset.t() | Access.reason() | :sudo | :installed}
  def create_enrolment_code(%Scope{} = scope, %Node{} = node, attrs) do
    Repo.transact(fn ->
      with {:ok, place, recorder} <- ask(scope, :"access_key.create_code", node, sudo: true),
           {:ok, node} <- lock_node(scope, node.id, place),
           :ok <- not_installed(node) do
        insert_code(scope, recorder, node, attrs, %{})
      end
    end)
    |> case do
      {:ok, {row, code}} -> {:ok, row, code}
      {:error, reason} -> {:error, reason}
    end
  end

  # A new code of `node`, which the caller holds locked, made by the person of `scope`,
  # with its entry of `access_key.create_code` recorded by `recorder`, `details` in it:
  # `{:ok, {row, code}}`, the code in clear.
  defp insert_code(scope, recorder, node, attrs, details) do
    code = EnrolmentCode.generate(node.kind)
    ttl = code_ttl_minutes() * 60
    changeset = new_code(node, scope.user.id, EnrolmentCode.hash(code), ttl, attrs)

    with {:ok, row} <- Repo.insert(changeset),
         {:ok, _entry} <-
           Audit.record(
             Repo,
             recorder,
             :"access_key.create_code",
             node,
             entry_details(
               %{
                 after: %{
                   code_id: row.id,
                   label_hint: row.label_hint,
                   expires_at: row.expires_at
                 }
               },
               details
             )
           ) do
      {:ok, {row, code}}
    end
  end

  # The row of a new code of `node`, made by the person `maker_id`, found by `hash` and
  # valid for `ttl` seconds.
  defp new_code(node, maker_id, hash, ttl, attrs) do
    %EnrolmentCode{
      id: Ecto.UUID.generate(),
      organisation_id: node.organisation_id,
      workspace_id: node.workspace_id,
      node_id: node.id,
      created_by_id: maker_id,
      code_sha256: hash,
      expires_at: DateTime.add(DateTime.utc_now(), ttl, :second)
    }
    |> EnrolmentCode.settings_changeset(attrs)
    |> EnrolmentCode.put_integrity()
  end

  defp entry_details(entry, details) when details == %{}, do: entry
  defp entry_details(entry, details), do: Map.put(entry, :details, details)

  # Who may change the keys and codes of `row`'s node, a node, a key or a code, and at
  # which place, with the scope that records the change: for a row of an organisation,
  # `action` asked of `Apiary.Access`, at the row's workspace, or its organisation for a
  # row with none, recorded with the scope itself; for a row with no organisation, an
  # adapter's, `adapter.setup`, an instance action, asked in the instance's organisation
  # whatever organisation the scope carries (`Apiary.Access.in_instance/1`), then, with
  # `sudo: true`, a recent sign-in (`Apiary.Accounts.sudo_mode?/2`), at the instance,
  # recorded in the trail of the instance's organisation (`Apiary.Adapters.instance_scope/1`).
  # The place is the row's as the caller gave it: a node, a key or a code found there is
  # one of the place, or none, so a row given with another organisation finds nothing.
  defp ask(scope, action, row, opts \\ [])

  defp ask(scope, _action, %{organisation_id: nil}, opts) do
    with :ok <- ask_instance(scope, :"adapter.setup"),
         :ok <- signed_in_recently(scope, opts),
         {:ok, recorder} <- Adapters.instance_scope(scope) do
      {:ok, :instance, recorder}
    end
  end

  # The membership is read again first (`Apiary.Access.reload/2`), and asked as it is now.
  defp ask(scope, action, %{workspace_id: workspace_id} = row, _opts) do
    with asking = Access.reload(scope),
         :ok <- Access.check(asking, action, row),
         do: {:ok, workspace_id, scope}
  end

  # The place `node`'s keys and codes are read at for the person of `scope`: its workspace,
  # or its organisation for a node with none, as the page that reads them asked; for a node
  # with no organisation, an adapter's, the instance, only to an instance admin on an
  # instance with the feature adapters belong to, whatever organisation the scope carries
  # (`instance.read_factory`), and nowhere to anyone else.
  defp read_place(scope, %Node{organisation_id: nil}),
    do: if(ask_instance(scope, :"instance.read_factory") == :ok, do: :instance, else: :nowhere)

  defp read_place(_scope, %Node{workspace_id: workspace_id}), do: workspace_id

  # `action`, an instance action, asked of the person of `scope` in the instance's
  # organisation, as the database has it now (`Apiary.Access.in_instance/1`).
  defp ask_instance(scope, action),
    do: Access.authorize(Access.in_instance(scope), action, Access.instance_organisation())

  # With `sudo: true`, an instance admin who did not sign in recently
  # (`Apiary.Accounts.sudo_mode?/2`) is `{:error, :sudo}`, and signs in again first.
  defp signed_in_recently(%Scope{user: user}, opts) do
    if Keyword.get(opts, :sudo, false) and not Accounts.sudo_mode?(user),
      do: {:error, :sudo},
      else: :ok
  end

  # An adapter installed with Qory Apiary, and the instance's pool and gateway, get their
  # codes from the instance alone (`issue_installed_code/2`): a person's code for one is
  # `{:error, :installed}`, under the node's lock, so the answer holds while the code would
  # be made.
  defp not_installed(%Node{installed_as: name}) when is_binary(name),
    do: {:error, :installed}

  defp not_installed(%Node{}), do: :ok

  @doc """
  cancel_code/2 cancels an outstanding enrolment code (`access_key.cancel_code`, owners
  and admins): no machine enrols with it from then on. Cancelling a cancelled or expired
  code changes nothing; a used one is `{:error, :used}`. `{:error, :not_found}` for a code
  of another workspace, or of a deleted node. A code cancelled now is announced on its
  node's `topic/2` once the transaction has committed.
  """
  @spec cancel_code(Scope.t(), EnrolmentCode.t()) ::
          {:ok, EnrolmentCode.t()} | {:error, :used | Access.reason()}
  def cancel_code(%Scope{} = scope, %EnrolmentCode{} = code) do
    with {:ok, {cancelled, row}} <- cancel_now(scope, code) do
      # Announced once the transaction has committed, and only for a code cancelled now.
      if cancelled, do: broadcast_cancelled(row)
      {:ok, row}
    end
  end

  # The cancel, in one transaction: whether it cancelled the code now, and the code.
  defp cancel_now(scope, %EnrolmentCode{id: id, node_id: node_id} = code) do
    Repo.transact(fn ->
      with {:ok, place, recorder} <- ask(scope, :"access_key.cancel_code", code),
           {:ok, node} <- lock_node(scope, node_id, place),
           %EnrolmentCode{node_id: ^node_id} = current <-
             Repo.one(
               from c in in_place(EnrolmentCode, scope, place),
                 where: c.id == ^id,
                 lock: "FOR UPDATE"
             ) || {:error, :not_found} do
        cond do
          current.used_at != nil ->
            {:error, :used}

          not EnrolmentCode.outstanding?(current, DateTime.utc_now()) ->
            {:ok, {false, current}}

          true ->
            with {:ok, cancelled} <-
                   current
                   |> Ecto.Changeset.change(cancelled_at: DateTime.utc_now())
                   |> EnrolmentCode.put_integrity()
                   |> Repo.update(),
                 {:ok, _entry} <-
                   Audit.record(Repo, recorder, :"access_key.cancel_code", node, %{
                     before: %{cancelled_at: nil},
                     after: %{cancelled_at: cancelled.cancelled_at},
                     details: %{code_id: cancelled.id}
                   }) do
              {:ok, {true, cancelled}}
            end
        end
      else
        %EnrolmentCode{} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  ## Diagnostics keys
  #
  # A diagnostics key reads the diagnostics of any run of the instance, by a signed request
  # (`GET /v1/runs/<run id>/diagnostics`, `ApiaryWeb.Contract.DiagnosticsController`), and
  # the list of the instance's runs (`GET /v1/runs`, `ApiaryWeb.Contract.RunListController`),
  # and the list of the variables and the secrets' names of any place of the instance
  # (`GET /v1/variables`, `ApiaryWeb.Contract.VariablesController`),
  # and nothing else: it is an access key of the instance's diagnostics node, of the kind
  # `diagnostics`, with no organisation and no workspace, which no other route's check
  # takes. `Apiary.Access` gives it the role `diagnostics_key`, with
  # `run.read_diagnostics` on a run and `run.list_instance` on the instance's runs, and
  # `variable.list_instance` asked of `%Run{}` for the variables of any place, and
  # nothing else. Its scope is the instance
  # (`diagnostics_scope/1`). An instance admin reads them (`instance.read_observability`)
  # and makes a code for one (`diagnostics_key.create`, after a recent sign-in), on an
  # instance with the feature `observability`: instance actions, asked in the instance's
  # organisation whatever organisation the scope carries; the computer that will use the key makes it and enrols it
  # with the code (`enrol/2`), so the instance keeps its public half alone. The node is
  # made with the first code. An instance admin revokes a key (`diagnostics_key.revoke`). Each change is recorded in
  # the trail of the instance's organisation (`Apiary.Adapters.instance_scope/1`), with
  # the diagnostics node's public id, `dg_`, in its details.

  @doc """
  diagnostics_scope/1 is the scope of a diagnostics key, the runs it reads: `:instance`,
  every run of the instance. nil for a key of any other kind.
  """
  @spec diagnostics_scope(AccessKey.t()) :: :instance | nil
  def diagnostics_scope(%AccessKey{
        organisation_id: nil,
        workspace_id: nil,
        node: %Node{kind: :diagnostics, organisation_id: nil, workspace_id: nil}
      }),
      do: :instance

  def diagnostics_scope(%AccessKey{}), do: nil

  @doc """
  diagnostics_key_limit/0 is how many diagnostics keys the instance holds at once, not
  revoked: an enrolment past it is refused (`key_limit`).
  """
  @spec diagnostics_key_limit() :: pos_integer
  def diagnostics_key_limit, do: @diagnostics_key_limit

  @doc """
  diagnostics_node/1 is the instance's diagnostics node in use, to whoever may read the
  diagnostics keys (`instance.read_observability`), or nil: none is made until the first
  code.
  """
  @spec diagnostics_node(Scope.t()) :: Node.t() | nil
  def diagnostics_node(%Scope{} = scope) do
    if ask_instance(scope, :"instance.read_observability") == :ok,
      do: Repo.one(diagnostics_node_query())
  end

  @doc """
  list_diagnostics_keys/1 is the diagnostics keys not revoked, newest first, each with the
  person who made its code, to whoever may read them (`instance.read_observability`); none
  to anyone else.
  """
  @spec list_diagnostics_keys(Scope.t()) :: [AccessKey.t()]
  def list_diagnostics_keys(%Scope{} = scope) do
    if ask_instance(scope, :"instance.read_observability") == :ok do
      Repo.all(
        from k in AccessKey,
          join: n in assoc(k, :node),
          where: n.kind == :diagnostics and is_nil(n.deleted_at),
          where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
          where: is_nil(k.organisation_id) and is_nil(k.workspace_id),
          where: is_nil(k.revoked_at),
          order_by: [desc: k.inserted_at, desc: k.id],
          preload: [:created_by, node: n]
      )
    else
      []
    end
  end

  @doc """
  create_diagnostics_code/2 makes an enrolment code for a diagnostics key, by an instance
  admin who signed in recently (`diagnostics_key.create`), with a
  `label_hint` from `attrs`, the key's name: the diagnostics node, made first when the
  instance has none, then the code, valid for `code_ttl_minutes/0`, in one transaction
  that holds the node's row. Records `access_key.create_code`.

  Returns `{:ok, code_row, code}`, the code in clear, `qecd_` and 26 characters, this once:
  it is never stored. Otherwise `{:error, changeset}`; `{:error, :not_found}` where the
  instance does not have the feature, and for anyone outside the instance's organisation;
  `{:error, :forbidden}` for anyone else there but an instance admin; or `{:error, :sudo}`
  for an instance admin who did not sign in recently (`Apiary.Accounts.sudo_mode?/2`).
  """
  @spec create_diagnostics_code(Scope.t(), map) ::
          {:ok, EnrolmentCode.t(), String.t()}
          | {:error, Ecto.Changeset.t() | :not_found | :forbidden | :sudo}
  def create_diagnostics_code(%Scope{} = scope, attrs \\ %{}) do
    Repo.transact(fn ->
      with :ok <- ask_instance(scope, :"diagnostics_key.create"),
           :ok <- signed_in_recently(scope, sudo: true),
           {:ok, recorder} <- Adapters.instance_scope(scope),
           {:ok, node} <- lock_diagnostics_node() do
        insert_code(scope, recorder, node, attrs, %{node_id: node.public_id})
      end
    end)
    |> case do
      {:ok, {row, code}} -> {:ok, row, code}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  revoke_diagnostics_key/2 revokes a diagnostics key, by an instance admin
  (`diagnostics_key.revoke`): its requests are refused from then on, and its public key
  becomes a tombstone in the ledger. Records `access_key.revoke`. Revoking a revoked key
  changes nothing; a key of any other kind is `{:error, :not_found}`.
  """
  @spec revoke_diagnostics_key(Scope.t(), AccessKey.t()) ::
          {:ok, AccessKey.t()} | {:error, :not_found | :forbidden}
  def revoke_diagnostics_key(%Scope{} = scope, %AccessKey{id: id}) do
    Repo.transact(fn ->
      with :ok <- ask_instance(scope, :"diagnostics_key.revoke"),
           {:ok, recorder} <- Adapters.instance_scope(scope),
           %Node{} = node <- Repo.one(diagnostics_node_query()) || {:error, :not_found},
           {:ok, node} <- lock_node(scope, node.id, :diagnostics),
           %AccessKey{} = current <-
             Repo.one(
               from k in in_place(AccessKey, scope, :diagnostics),
                 where: k.id == ^id and k.node_id == ^node.id,
                 lock: "FOR UPDATE"
             ) || {:error, :not_found} do
        case AccessKey.status(current) do
          :revoked -> {:ok, current}
          :active -> retire(recorder, node, current, :"access_key.revoke", :revoked)
        end
      end
    end)
  end

  defp diagnostics_node_query do
    from n in Node,
      where: n.kind == :diagnostics and is_nil(n.deleted_at),
      where: is_nil(n.organisation_id) and is_nil(n.workspace_id)
  end

  # The diagnostics node, locked: made when the instance has none in use. Two first codes
  # at once make one node: the second insert does nothing, by `nodes_diagnostics_index`,
  # and both read the one row.
  defp lock_diagnostics_node do
    {_count, _rows} =
      Repo.insert_all(
        Node,
        [Node.diagnostics_changeset() |> Ecto.Changeset.apply_changes() |> node_row()],
        on_conflict: :nothing,
        conflict_target:
          {:unsafe_fragment, "(kind) WHERE kind = 'diagnostics' AND deleted_at IS NULL"}
      )

    case Repo.one(from n in diagnostics_node_query(), lock: "FOR UPDATE") do
      %Node{} = node -> {:ok, node}
      nil -> {:error, :not_found}
    end
  end

  defp node_row(%Node{} = node) do
    now = DateTime.utc_now()

    %{
      id: Ecto.UUID.generate(),
      kind: node.kind,
      name: node.name,
      public_id: node.public_id,
      gateway_choice: node.gateway_choice,
      inserted_at: now,
      updated_at: now
    }
  end

  ## Member keys
  #
  # A member key acts as one person, by a signed request of `qory`. It is an access key of
  # that person's member node, of the kind `member`, with no organisation and no workspace,
  # whose `user_id` names the person. The person makes a code for one on their account
  # page (`create_member_code/2`, after a recent sign-in, on an instance with the feature
  # `secrets`). The computer that will use the key makes it and enrols it with the code
  # (`enrol_member/2`), so the instance keeps its public half alone. The node is made with
  # the first code. The person revokes their own keys, and an instance admin revokes
  # anyone's (`revoke_member_key/2`, `revoke_account_member_keys/2`, `member_key.revoke`);
  # deleting the account revokes them all (`revoke_member_keys/2`). A key is verified only
  # while its person's account is in use, neither deleted nor suspended
  # (`fetch_member_key_for_verification/1`). Each change is recorded in the trail of the
  # instance's organisation (`Apiary.Adapters.instance_scope/1`), with the member node's
  # public id, `mb_`, in its details. `Apiary.Access` gives the key no role.

  # **A log-in from the terminal**, with the feature `member_sessions`, makes a member key
  # too: its code (`create_login_code/3`) is stored under another hash than the account
  # page's (`EnrolmentCode.login_hash/1`), and the key it brings has `arrived_by: :login`,
  # which the database never lets change and the key's integrity code covers. The feature
  # decides which of the two kinds counts (`member_arrival/0`): on, the keys of a log-in
  # alone are verified, listed, counted and enrolled; off, the others alone. The keys of
  # the other kind keep their rows, so they work again when the feature changes back. A
  # change of the password, the account's deletion and an instance admin's revocation end
  # both kinds; a suspension revokes the keys of a log-in (`revoke_login_keys/2`) and only
  # pauses the others.

  # The member keys one person holds at once, not revoked.
  @member_key_limit 20

  @doc """
  member_key_limit/0 is how many member keys a person holds at once, not revoked: an
  enrolment past it is refused (`key_limit`).
  """
  @spec member_key_limit() :: pos_integer
  def member_key_limit, do: @member_key_limit

  @doc """
  member_node/1 is the member node in use of the person of `scope`, or nil: none is made
  until their first code.
  """
  @spec member_node(Scope.t()) :: Node.t() | nil
  def member_node(%Scope{user: %Accounts.User{id: user_id}}),
    do: Repo.one(member_node_query(user_id))

  def member_node(%Scope{}), do: nil

  @doc """
  list_member_keys/1 is the member keys of the person of `scope`, not revoked, newest
  first, whether or not the instance has the feature `secrets`: a key made while it was on
  is still listed while it is off.
  """
  @spec list_member_keys(Scope.t()) :: [AccessKey.t()]
  def list_member_keys(%Scope{user: %Accounts.User{id: user_id}}) do
    Repo.all(
      from k in AccessKey,
        join: n in assoc(k, :node),
        where: n.kind == :member and n.user_id == ^user_id and is_nil(n.deleted_at),
        where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
        where: is_nil(k.organisation_id) and is_nil(k.workspace_id),
        where: is_nil(k.revoked_at),
        where: ^of_arrival(member_arrival()),
        order_by: [desc: k.inserted_at, desc: k.id],
        preload: [node: n]
    )
  end

  def list_member_keys(%Scope{}), do: []

  @doc """
  create_member_code/2 makes an enrolment code for a member key of the person of `scope`,
  who signed in recently, with a `label_hint` from `attrs`, the key's name: their member
  node, made first when they have none, then the code, valid for `code_ttl_minutes/0`,
  in one transaction that holds their account `FOR SHARE` and the node's row `FOR
  UPDATE`. Records `access_key.create_code`.

  Returns `{:ok, code_row, code}`, the code in clear, `qecm_` and 26 characters, this once:
  it is never stored. Otherwise `{:error, changeset}`; `{:error, :not_found}` where the
  instance does not have the feature `secrets`, or for an account not in use; or
  `{:error, :sudo}` for a person who did not sign in recently
  (`Apiary.Accounts.sudo_mode?/2`).
  """
  @spec create_member_code(Scope.t(), map) ::
          {:ok, EnrolmentCode.t(), String.t()}
          | {:error, Ecto.Changeset.t() | :not_found | :forbidden | :sudo}
  def create_member_code(scope, attrs \\ %{})

  def create_member_code(%Scope{user: %Accounts.User{id: user_id}} = scope, attrs) do
    Repo.transact(fn ->
      with :ok <- secrets_on(),
           :code <- member_arrival(),
           :ok <- signed_in_recently(scope, sudo: true),
           {:ok, _user} <- lock_member(user_id),
           {:ok, recorder} <- Adapters.instance_scope(scope),
           {:ok, node} <- lock_member_node(user_id) do
        insert_code(scope, recorder, node, attrs, %{node_id: node.public_id})
      else
        # A key is made by a log-in from the terminal instead.
        :login -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
    |> case do
      {:ok, {row, code}} -> {:ok, row, code}
      {:error, reason} -> {:error, reason}
    end
  end

  def create_member_code(%Scope{}, _attrs), do: {:error, :not_found}

  # create_login_code/3 makes the enrolment code of a log-in from the terminal of the
  # account `user_id`, for a key named `computer`, on an instance with the feature
  # `member_sessions`: the caller has checked the password or the emailed code.
  # `logged_in?` is asked of the account again once its row is locked `FOR SHARE`, so a
  # change of the password, a suspension or the deletion that came first refuses the
  # log-in, and one that comes later cancels the code. Then the person's member node is
  # locked, made when they have none. The code works for 2 minutes and leaves no entry in
  # the trail: the key it brings does.
  #
  # `{:ok, code}`, the code in clear, this once; or `{:error, :unauthorized}`, whatever the
  # reason. It may be called inside a transaction, whose changes a refusal undoes.
  @doc false
  @spec create_login_code(Ecto.UUID.t(), String.t(), (%Accounts.User{} -> boolean)) ::
          {:ok, String.t()} | {:error, :unauthorized}
  def create_login_code(user_id, computer, logged_in?) when is_function(logged_in?, 1) do
    Repo.transact(fn ->
      with :login <- member_arrival(),
           {:ok, user} <- lock_member(user_id),
           true <- logged_in?.(user),
           {:ok, node} <- lock_member_node(user_id),
           code = EnrolmentCode.generate(:member),
           hash = EnrolmentCode.login_hash(code),
           {:ok, _row} <-
             node
             |> new_code(user_id, hash, @login_code_ttl_seconds, %{label_hint: computer})
             |> Repo.insert() do
        {:ok, code}
      else
        _refused -> {:error, :unauthorized}
      end
    end)
  end

  @doc """
  revoke_member_key/2 revokes a member key, by its person or by an instance admin
  (`member_key.revoke`), whether or not the instance has the feature `secrets`: its
  requests are refused from then on, and its public key becomes a tombstone in the ledger. Records
  `access_key.revoke`. Revoking a revoked key changes nothing. A key of another person,
  for anyone but an instance admin, and a key of any other kind, are
  `{:error, :not_found}`.
  """
  @spec revoke_member_key(Scope.t(), AccessKey.t()) ::
          {:ok, AccessKey.t()} | {:error, Ecto.Changeset.t() | :not_found | :forbidden}
  def revoke_member_key(%Scope{} = scope, %AccessKey{id: id}) do
    Repo.transact(fn ->
      with {:ok, recorder} <- Adapters.instance_scope(scope),
           %AccessKey{node_id: node_id} <-
             Repo.one(
               from k in AccessKey,
                 where: k.id == ^id and is_nil(k.organisation_id) and is_nil(k.workspace_id),
                 select: struct(k, [:id, :node_id])
             ) || {:error, :not_found},
           %Node{} = node <-
             Repo.one(
               from n in Node,
                 where: n.id == ^node_id and n.kind == :member,
                 lock: "FOR UPDATE"
             )
             |> member_node_only(),
           :ok <- may_revoke_member_key(scope, node),
           %AccessKey{} = current <-
             Repo.one(
               from k in AccessKey,
                 where: k.id == ^id and k.node_id == ^node.id,
                 lock: "FOR UPDATE"
             ) || {:error, :not_found} do
        case AccessKey.status(current) do
          :revoked -> {:ok, current}
          :active -> retire(recorder, node, current, :"access_key.revoke", :revoked)
        end
      end
    end)
  end

  @doc """
  revoke_member_keys/2 revokes every member key of `user`, and cancels their outstanding
  member codes, inside the caller's transaction, which holds the account's row locked:
  the account's deletion (`Apiary.Accounts.delete_user/2`), a change of its password
  (`Apiary.Accounts.update_user_password/3`), a password link's use
  (`Apiary.Accounts.set_password_by_link/2`), the confirmation of its address by a log-in
  link (`Apiary.Accounts.login_user_by_magic_link/1`) and an instance admin's revocation
  (`revoke_account_member_keys/2`). It asks no action: each caller does. Each key's public
  key becomes a tombstone, and each key leaves an entry of `access_key.revoke`, recorded by
  `recorder`, a scope in the instance's organisation. Returns the key ids revoked, or
  `{:error, changeset}`.
  """
  @spec revoke_member_keys(Scope.t(), %Accounts.User{}) ::
          {:ok, [String.t()]} | {:error, Ecto.Changeset.t()}
  def revoke_member_keys(%Scope{} = recorder, %Accounts.User{id: user_id}),
    do: revoke_keys_of_member(recorder, user_id, dynamic(true), true)

  # revoke_login_keys/2 revokes the keys of a log-in from the terminal of `user`, as
  # `revoke_member_keys/2` revokes every member key, for the account's suspension: the
  # person logs in again once the account is active. Their other keys stay, refused while
  # the account is suspended. With the feature `member_sessions`, their outstanding codes
  # are cancelled too, all of them a log-in's or refused with the feature on.
  @doc false
  @spec revoke_login_keys(Scope.t(), %Accounts.User{}) ::
          {:ok, [String.t()]} | {:error, Ecto.Changeset.t()}
  def revoke_login_keys(%Scope{} = recorder, %Accounts.User{id: user_id}),
    do: revoke_keys_of_member(recorder, user_id, of_arrival(:login), member_arrival() == :login)

  defp revoke_keys_of_member(recorder, user_id, which, codes?) do
    case Repo.one(from n in member_node_query(user_id), lock: "FOR UPDATE") do
      nil ->
        {:ok, []}

      %Node{} = node ->
        keys =
          Repo.all(
            from k in AccessKey,
              where: k.node_id == ^node.id and is_nil(k.revoked_at),
              where: ^which,
              order_by: [asc: k.id],
              lock: "FOR UPDATE"
          )

        with {:ok, key_ids} <- revoke_each(recorder, node, keys, :revoked),
             :ok <- if(codes?, do: cancel_codes(recorder, node, :instance), else: :ok) do
          {:ok, key_ids}
        end
    end
  end

  @doc """
  revoke_account_member_keys/2 revokes every member key of the account `user_id`, and
  cancels its outstanding member codes (`revoke_member_keys/2`), by an instance admin
  (`member_key.revoke`), whether or not the instance has the feature `secrets`. For
  Instance settings › Accounts. The action is asked first; then the account's row is
  locked `FOR SHARE`, so its deletion and a change of its password wait, or came first.
  Returns the key ids revoked; `{:error, :not_found}` for an account that does not exist
  or is deleted; or the refusal of `member_key.revoke`.
  """
  @spec revoke_account_member_keys(Scope.t(), Ecto.UUID.t()) ::
          {:ok, [String.t()]} | {:error, Ecto.Changeset.t() | Access.reason()}
  def revoke_account_member_keys(%Scope{} = scope, user_id) do
    Repo.transact(fn ->
      with :ok <- ask_instance(scope, :"member_key.revoke"),
           {:ok, recorder} <- Adapters.instance_scope(scope),
           {:ok, user} <- lock_account(user_id) do
        revoke_member_keys(recorder, user)
      end
    end)
  end

  @doc """
  member_key_holders/1 is the ids of the accounts that hold a member key not revoked, to
  an instance admin (`member_key.revoke`), whether or not the instance has the feature
  `secrets`; none to anyone else. For Instance settings › Accounts, which offers to
  revoke them.
  """
  @spec member_key_holders(Scope.t()) :: MapSet.t(Ecto.UUID.t())
  def member_key_holders(%Scope{} = scope) do
    case ask_instance(scope, :"member_key.revoke") do
      :ok ->
        Repo.all(
          from k in AccessKey,
            join: n in assoc(k, :node),
            where: n.kind == :member and is_nil(n.deleted_at),
            where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
            where: is_nil(k.organisation_id) and is_nil(k.workspace_id),
            where: is_nil(k.revoked_at),
            where: ^of_arrival(member_arrival()),
            distinct: true,
            select: n.user_id
        )
        |> MapSet.new()

      {:error, _reason} ->
        MapSet.new()
    end
  end

  @doc """
  enrol_member/2 redeems a member key's code (`qecm_`) for the key a computer enrols with
  it, as `enrol/2` redeems any other code, in the same order and with the same answers,
  but for who approves it: the code's maker must still be the member node's person, their
  account in use, neither deleted nor suspended, on an instance with the feature `secrets`.
  Their account is read again `FOR SHARE`, then the node's row is locked `FOR UPDATE`,
  then the code's. A code of any other kind is refused, `:unauthorized`. A person
  holds at most `member_key_limit/0` keys. `opts` are `enrol/2`'s.
  """
  @spec enrol_member(Enrolment.t(), keyword) ::
          {:ok, AccessKey.t()}
          | {:error,
             :unauthorized
             | :key_unproven
             | {:rate_limited, pos_integer}
             | :key_invalid
             | :key_limit}
  def enrol_member(%Enrolment{} = request, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    fingerprint = Keyword.get_lazy(opts, :fingerprint, &Apiary.SigningKey.fingerprint/0)
    code_limit = Keyword.merge(@code_limit, Keyword.get(opts, :code_limit, []))
    # The kind of key made, and so the hash the code is looked up by: a code of the other
    # kind is no code.
    arrival = member_arrival()

    with true <- Enrolment.fresh?(request, now) || {:error, :unauthorized},
         true <- Enrolment.issued_under?(request, fingerprint) || {:error, :unauthorized},
         true <- EnrolmentCode.of_kind?(request.code_head, :member) || {:error, :unauthorized},
         %EnrolmentCode{} = found <-
           find_code(member_hash(request.code_head, arrival)) || {:error, :unauthorized},
         {:ok, {made, key}} <-
           Repo.transact(fn ->
             redeem_member(found, arrival, request, now, Keyword.get(opts, :origin), code_limit)
           end) do
      # Announced once the transaction has committed, and only for a key made now.
      if made == :new do
        broadcast_enrolled(key)
        broadcast_to_person(key)
      end

      {:ok, key}
    end
  end

  @doc """
  fetch_member_key_for_verification/1 is the member key behind a key id, for request
  verification, with its node and its person, `created_by`: `{:ok, key}` only while the
  key is not revoked, its node is a member node in use, with no organisation and no
  workspace, its person's account is in use, neither deleted nor suspended
  (`c:Apiary.Edition.active_accounts/2`), and the key's row and its enrolment code's
  match their integrity codes. The person is the code's maker, which the code's integrity
  code covers, and must be the node's person. `:error` for any other key id, and
  `{:error, :integrity}` for a key row that does not match, with a line in the log.
  """
  @spec fetch_member_key_for_verification(term) ::
          {:ok, AccessKey.t()} | :error | {:error, :integrity}
  def fetch_member_key_for_verification(key_id) when is_binary(key_id) do
    query =
      from(k in AccessKey,
        join: n in assoc(k, :node),
        join: c in EnrolmentCode,
        on: c.id == k.enrolment_code_id and c.node_id == k.node_id,
        join: u in Accounts.User,
        as: :account,
        on: u.id == c.created_by_id,
        where: k.key_id == ^key_id and is_nil(k.revoked_at),
        where: is_nil(k.organisation_id) and is_nil(k.workspace_id),
        where: n.kind == :member and is_nil(n.deleted_at),
        where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
        where: n.user_id == c.created_by_id and k.created_by_id == c.created_by_id,
        where: is_nil(u.deleted_at),
        where: ^of_arrival(member_arrival()),
        select: {k, n, c, u}
      )
      |> Apiary.Edition.active_accounts(:account)

    with {key, node, code, user} <- Repo.one(query) || :error,
         :ok <- intact(key),
         :ok <- intact_code(code),
         true <- code.used_by_key_id == key.key_id || :error do
      {:ok, %{key | node: node, created_by: user, organisation: nil, workspace: nil}}
    else
      {:error, :integrity} -> {:error, :integrity}
      _refused -> :error
    end
  end

  def fetch_member_key_for_verification(_key_id), do: :error

  defp secrets_on, do: if(Apiary.Features.on?(:secrets), do: :ok, else: {:error, :not_found})

  # How the member keys that count arrived: by a log-in from the terminal with the feature
  # `member_sessions`, else by a code of the account page.
  defp member_arrival, do: if(Apiary.Features.on?(:member_sessions), do: :login, else: :code)

  defp of_arrival(:login), do: dynamic([k], k.arrived_by == :login)
  defp of_arrival(_other), do: dynamic([k], k.arrived_by != :login)

  defp member_hash(code, :login), do: EnrolmentCode.login_hash(code)
  defp member_hash(code, :code), do: EnrolmentCode.hash(code)

  defp member_node_query(user_id) do
    from n in Node,
      where: n.kind == :member and n.user_id == ^user_id and is_nil(n.deleted_at),
      where: is_nil(n.organisation_id) and is_nil(n.workspace_id)
  end

  defp member_node_only(%Node{kind: :member, deleted_at: nil, organisation_id: nil} = node),
    do: node

  defp member_node_only(_node), do: {:error, :not_found}

  # The person's account, `FOR SHARE`, then whether it is in use: its deletion and its
  # suspension, which take it `FOR NO KEY UPDATE`, wait for the change, or come first and
  # refuse it. The edition's check is a statement after the lock, so it sees a suspension
  # written while this one waited (`c:Apiary.Edition.active_accounts/2`).
  defp lock_member(user_id) do
    in_use =
      from(u in Accounts.User, as: :account, where: u.id == ^user_id)
      |> Apiary.Edition.active_accounts(:account)

    with %Accounts.User{} = user <-
           Repo.one(
             from u in Accounts.User,
               where: u.id == ^user_id and is_nil(u.deleted_at),
               lock: "FOR SHARE"
           ),
         true <- Repo.exists?(in_use) do
      {:ok, user}
    else
      _out_of_use -> {:error, :not_found}
    end
  end

  # The account, not deleted, `FOR SHARE`, in use or not: a suspended account's keys are
  # revoked too.
  defp lock_account(user_id) do
    with {:ok, id} <- Ecto.UUID.cast(user_id),
         %Accounts.User{} = user <-
           Repo.one(
             from u in Accounts.User,
               where: u.id == ^id and is_nil(u.deleted_at),
               lock: "FOR SHARE"
           ) do
      {:ok, user}
    else
      _none -> {:error, :not_found}
    end
  end

  # The person's member node, locked: made when they have none in use. Two first codes at
  # once make one node: the second insert does nothing, by `nodes_member_index`, and both
  # read the one row.
  defp lock_member_node(user_id) do
    row =
      user_id
      |> Node.member_changeset()
      |> Ecto.Changeset.apply_changes()
      |> node_row()
      |> Map.put(:user_id, user_id)

    {_count, _rows} =
      Repo.insert_all(Node, [row],
        on_conflict: :nothing,
        conflict_target:
          {:unsafe_fragment, "(user_id) WHERE kind = 'member' AND deleted_at IS NULL"}
      )

    case Repo.one(from n in member_node_query(user_id), lock: "FOR UPDATE") do
      %Node{} = node -> {:ok, node}
      nil -> {:error, :not_found}
    end
  end

  # The person revokes their own keys; anyone else only as an instance admin. Any refusal
  # is not found, so it tells nothing of another person's keys.
  defp may_revoke_member_key(%Scope{user: %Accounts.User{id: id}}, %Node{user_id: id}), do: :ok

  defp may_revoke_member_key(scope, _node) do
    case ask_instance(scope, :"member_key.revoke") do
      :ok -> :ok
      {:error, _reason} -> {:error, :not_found}
    end
  end

  # `redeem/5` for a member key's code: the maker's account, then the node, then the code.
  defp redeem_member(
         %EnrolmentCode{organisation_id: nil, workspace_id: nil, created_by_id: maker_id} =
           found,
         arrival,
         request,
         now,
         origin,
         code_limit
       )
       when is_binary(maker_id) do
    with :ok <- secrets_on() |> or_unauthorized(),
         {:ok, _user} <- lock_member(maker_id) |> or_unauthorized(),
         {:ok, node} <- lock_enrolling_member_node(found),
         :ok <- code_of_kind(request, node),
         {:ok, code} <- lock_code(found),
         true <- code.created_by_id == found.created_by_id || {:error, :unauthorized},
         true <- code.created_by_id == node.user_id || {:error, :unauthorized},
         {:ok, state} <- code_state(code, node, request, now),
         {:ok, public_key} <- proven(request),
         :ok <- within_code_limit(code, code_limit) do
      case state do
        :outstanding ->
          with {:ok, key} <-
                 enrol_new_member(code, arrival, node, request, public_key, now, origin),
               do: {:ok, {:new, key}}

        {:used, key} ->
          {:ok, {:repeat, key}}
      end
    end
  end

  defp redeem_member(_found, _arrival, _request, _now, _origin, _code_limit),
    do: {:error, :unauthorized}

  defp or_unauthorized({:error, _reason}), do: {:error, :unauthorized}
  defp or_unauthorized(result), do: result

  defp lock_enrolling_member_node(%EnrolmentCode{node_id: node_id, created_by_id: maker_id}) do
    query =
      from n in Node,
        where: n.id == ^node_id and n.kind == :member and is_nil(n.deleted_at),
        where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
        where: n.user_id == ^maker_id,
        lock: "FOR UPDATE"

    case Repo.one(query) do
      %Node{} = node -> {:ok, Repo.preload(node, :workspace)}
      nil -> {:error, :unauthorized}
    end
  end

  # `enrol_new/6` for a member key, held to `member_key_limit/0`. The limit and the free
  # name count the person's keys of the same arrival alone.
  defp enrol_new_member(code, arrival, node, request, public_key, now, origin) do
    key_id = AccessKey.generate_key_id()
    counted = of_arrival(arrival)
    full? = held(node, counted) >= @member_key_limit

    with :ok <- enrolment_in_ledger(key_id, public_key, now),
         :ok <- if(full?, do: {:error, :key_limit}, else: :ok) do
      changeset =
        %AccessKey{
          id: Ecto.UUID.generate(),
          organisation_id: nil,
          workspace_id: nil,
          node_id: node.id,
          key_id: key_id,
          public_key: public_key,
          arrived_by: arrival,
          enrolment_code_id: code.id,
          received_at: now,
          created_by_id: code.created_by_id
        }
        |> AccessKey.changeset(%{
          label: enrolled_label(node, code.label_hint || request.name, counted)
        })
        |> AccessKey.put_integrity()

      with {:ok, added} <- Repo.insert(changeset),
           {:ok, _used} <-
             code
             |> Ecto.Changeset.change(
               used_at: now,
               used_by_key_id: added.key_id,
               public_key: public_key
             )
             |> EnrolmentCode.put_integrity()
             |> Repo.update(),
           added = %{added | node: node, workspace: nil},
           {:ok, _entry} <-
             Audit.record(
               Repo,
               Scope.put_origin(Scope.for_access_key(added), origin),
               :"access_key.add",
               added,
               %{
                 after: %{
                   label: added.label,
                   key_id: added.key_id,
                   fingerprint: AccessKey.fingerprint(added),
                   arrived_by: added.arrived_by
                 },
                 details: with_computer(%{node_id: node.public_id, code_id: code.id}, added)
               }
             ) do
        {:ok, added}
      end
    end
  end

  # The details of an entry about a key that a log-in from the terminal made name the
  # computer, the key's name: the entry of its end has no other member that does.
  defp with_computer(details, %AccessKey{arrived_by: :login, label: label}),
    do: Map.put(details, :computer, label)

  defp with_computer(details, %AccessKey{}), do: details

  ## The codes of an adapter installed with Qory Apiary
  #
  # An adapter installed with Qory Apiary (`Apiary.Adapters.Installed`) gets its codes from
  # the instance, by itself, in the installer's pass (`Apiary.Adapters.Installer`): a code
  # that names no maker (`created_by_id` nil), written to the adapter's file, `code` in a
  # folder per adapter, which only that adapter mounts (`Apiary.Adapters.Installed.CodeFile`),
  # and nowhere else. The code in clear is never returned, kept in a process's state,
  # logged, or put in an audit entry.
  #
  # **Locks.** As for every change of a node's keys and codes: the adapter's row
  # `FOR UPDATE` first, then its codes `FOR UPDATE`. An enrolment takes the same row, then
  # the code, so a pass and an enrolment come one after the other. Nothing here holds a
  # connection's row: the lock order of `Apiary.Adapters` is the adapter's row, then its
  # connections, and these take the adapter's row alone.

  # A code renewed when it has this many seconds left, or fewer.
  @renew_within 300

  @doc false
  # Gives the adapter installed with Qory Apiary `adapter` a code while it needs one: the
  # instance's (`scope`, `Apiary.Accounts.Scope.for_instance/2` in the instance's
  # organisation, which `adapter.install` is asked of), in one transaction with the
  # adapter's row held `FOR UPDATE`, then its outstanding codes.
  #
  # - The adapter holds a key not revoked: its outstanding codes that name no maker are
  #   cancelled, each with its entry of `access_key.cancel_code` by the instance, and, once
  #   that commits, its file is deleted. `{:ok, :enrolled}`.
  # - Its newest outstanding code has more than 300 seconds left and the file
  #   is there: kept, nothing written. `{:ok, :kept}`.
  # - Otherwise a new code, valid for `code_ttl_minutes/0`, naming no maker,
  #   is made and written to the file (`Apiary.Adapters.Installed.CodeFile.write/2`),
  #   as the adapter sends it (`Apiary.Contract.Enrolment.issued_code/2`), before the
  #   transaction commits: a write that fails undoes the code, `{:error, {:code_file,
  #   reason}}`, and the next pass tries again. The codes made before stay valid until they
  #   expire, so an adapter that read the old file still enrols with it. `{:ok, :issued}`.
  #
  # **The trail.** A new code leaves the entry `access_key.create_code` by the instance,
  # with `installed: true` in its details, only when no code of the adapter that names no
  # maker is outstanding (neither used, nor cancelled, nor expired) and made after the
  # adapter's latest revoked key, if it had one: the first code it ever gets, and the first
  # once its key is lost or the codes it had were cancelled or ran out. A renewal, made
  # while such a code is still outstanding, leaves none.
  #
  # `{:error, :not_found}` for an adapter deleted, not installed, or a feature that is off;
  # `{:error, :forbidden}` for a scope that is not the instance's.
  #
  # The instance's node pool and gateway (`Apiary.Nodes.Installed`) get their codes the
  # same way, by the instance's `node.install`.
  @spec issue_installed_code(Scope.t(), Node.t()) ::
          {:ok, :enrolled | :kept | :issued}
          | {:error, {:code_file, atom} | Ecto.Changeset.t() | Access.reason()}
  def issue_installed_code(%Scope{} = scope, %Node{kind: kind, id: id})
      when kind in @installed_kinds do
    Repo.transact(fn ->
      with :ok <- installing(scope, kind),
           {:ok, adapter} <- lock_installed(id, kind) do
        now = DateTime.utc_now()

        if held(adapter) > 0 do
          with {:ok, cancelled} <- cancel_installed(scope, adapter, now),
               do: {:ok, {:enrolled, adapter, cancelled}}
        else
          issue_or_keep(scope, adapter, now)
        end
      end
    end)
    |> case do
      {:ok, {:enrolled, adapter, cancelled}} ->
        Enum.each(cancelled, &broadcast_cancelled/1)
        _ = CodeFile.delete(adapter.installed_as)
        {:ok, :enrolled}

      {:ok, state} when state in [:kept, :issued] ->
        {:ok, state}

      {:error, _reason} = error ->
        error
    end
  end

  @doc false
  # Cancels the outstanding codes that name no maker of `adapter`, an adapter installed
  # with Qory Apiary whose name the setting no longer lists, by the instance (`scope`, as
  # `issue_installed_code/2` takes it), each with its entry of `access_key.cancel_code`,
  # under the adapter's row `FOR UPDATE`; once that commits, each is announced on the
  # adapter's topic and its file is deleted. The adapter, its keys and its connections stay
  # as they are. `{:ok, count}`, `{:error, :not_found}` or `{:error, :forbidden}`.
  # The instance's pool or gateway no longer declared is treated alike, by `node.install`.
  @spec cancel_installed_codes(Scope.t(), Node.t()) ::
          {:ok, non_neg_integer} | {:error, Ecto.Changeset.t() | Access.reason()}
  def cancel_installed_codes(%Scope{} = scope, %Node{kind: kind, id: id})
      when kind in @installed_kinds do
    Repo.transact(fn ->
      with :ok <- installing(scope, kind),
           {:ok, adapter} <- lock_installed(id, kind),
           {:ok, cancelled} <- cancel_installed(scope, adapter, DateTime.utc_now()),
           do: {:ok, {adapter, cancelled}}
    end)
    |> case do
      {:ok, {adapter, cancelled}} ->
        Enum.each(cancelled, &broadcast_cancelled/1)
        _ = CodeFile.delete(adapter.installed_as)
        {:ok, length(cancelled)}

      {:error, _reason} = error ->
        error
    end
  end

  # The instance, in the instance's organisation, which `adapter.install` is asked of
  # (`Apiary.Adapters.authorize_install/1`), or `node.install` for the instance's pool and
  # gateway (`Apiary.Nodes.Installed.authorize_install/1`).
  defp installing(scope, :adapter), do: Adapters.authorize_install(scope)
  defp installing(scope, _kind), do: NodesInstalled.authorize_install(scope)

  # The adapter installed with Qory Apiary, or the instance's pool or gateway, in use,
  # locked `FOR UPDATE`.
  defp lock_installed(id, kind) do
    query =
      from n in Node,
        where: n.id == ^id and n.kind == ^kind and is_nil(n.deleted_at),
        where: is_nil(n.organisation_id) and is_nil(n.workspace_id),
        where: not is_nil(n.installed_as),
        lock: "FOR UPDATE"

    case Repo.one(query) do
      %Node{} = adapter -> {:ok, adapter}
      nil -> {:error, :not_found}
    end
  end

  # The adapter's outstanding codes that name no maker, newest first, locked after it.
  defp installed_codes(%Node{id: node_id}, now) do
    Repo.all(
      from c in EnrolmentCode,
        where: c.node_id == ^node_id and is_nil(c.created_by_id),
        where: is_nil(c.organisation_id) and is_nil(c.workspace_id),
        where: is_nil(c.used_at) and is_nil(c.cancelled_at) and c.expires_at > ^now,
        order_by: [desc: c.expires_at, desc: c.inserted_at, desc: c.id],
        lock: "FOR UPDATE"
    )
  end

  defp issue_or_keep(scope, adapter, now) do
    codes = installed_codes(adapter, now)

    case codes do
      [newest | _older] ->
        if DateTime.diff(newest.expires_at, now) > @renew_within and
             CodeFile.exists?(adapter.installed_as),
           do: {:ok, :kept},
           else: issue(scope, adapter, now, first?(adapter, codes))

      [] ->
        issue(scope, adapter, now, true)
    end
  end

  # Whether a new code is the first since the adapter last had none outstanding: none of
  # `codes`, its outstanding ones, was made after its latest revoked key.
  defp first?(%Node{id: node_id}, codes) do
    lost =
      Repo.one(
        from k in AccessKey,
          where: k.node_id == ^node_id and not is_nil(k.revoked_at),
          select: max(k.revoked_at)
      )

    lost != nil and not Enum.any?(codes, &DateTime.after?(&1.inserted_at, lost))
  end

  defp issue(scope, adapter, now, first?) do
    code = EnrolmentCode.generate(adapter.kind)

    changeset =
      %EnrolmentCode{
        id: Ecto.UUID.generate(),
        organisation_id: nil,
        workspace_id: nil,
        node_id: adapter.id,
        created_by_id: nil,
        code_sha256: EnrolmentCode.hash(code),
        expires_at: DateTime.add(now, code_ttl_minutes(), :minute)
      }
      |> Ecto.Changeset.change()
      |> EnrolmentCode.put_integrity()

    with {:ok, row} <- Repo.insert(changeset),
         :ok <- record_installed(scope, adapter, row, first?),
         :ok <- write_code(adapter, code) do
      {:ok, :issued}
    end
  end

  defp record_installed(_scope, _adapter, _row, false), do: :ok

  defp record_installed(scope, adapter, row, true) do
    with {:ok, _entry} <-
           Audit.record(Repo, scope, :"access_key.create_code", adapter, %{
             after: %{
               code_id: row.id,
               label_hint: row.label_hint,
               expires_at: row.expires_at
             },
             details: %{installed: true}
           }),
         do: :ok
  end

  # The code, as the adapter sends it, in its file; a write that fails undoes the code.
  defp write_code(%Node{installed_as: name}, code) do
    issued = Enrolment.issued_code(code, Apiary.SigningKey.fingerprint())

    case CodeFile.write(name, issued) do
      :ok -> :ok
      {:error, reason} -> {:error, {:code_file, reason}}
    end
  end

  # Cancels the adapter's outstanding codes that name no maker, each with its entry by the
  # instance: the codes cancelled.
  defp cancel_installed(scope, adapter, now) do
    adapter
    |> installed_codes(now)
    |> Enum.reduce_while({:ok, []}, fn code, {:ok, cancelled} ->
      with {:ok, row} <-
             code
             |> Ecto.Changeset.change(cancelled_at: now)
             |> EnrolmentCode.put_integrity()
             |> Repo.update(),
           {:ok, _entry} <-
             Audit.record(Repo, scope, :"access_key.cancel_code", adapter, %{
               before: %{cancelled_at: nil},
               after: %{cancelled_at: row.cancelled_at},
               details: %{code_id: row.id}
             }) do
        {:cont, {:ok, [row | cancelled]}}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  change_new_key/1 is the changeset of a key to make in a browser, for the form that
  makes one: its label.
  """
  @spec change_new_key(map) :: Ecto.Changeset.t()
  def change_new_key(attrs \\ %{}), do: AccessKey.changeset(%AccessKey{}, attrs)

  @doc """
  add_access_key/3 adds a key made in the reader's browser to `node` by its public key
  (`access_key.add`, owners and admins), active at once, marked `arrived_by: :browser`:
  the Access key tab's Generate a key, which sent the public key alone and kept the
  secret. `attrs`: `public_key`, the raw 32-byte Ed25519 public key in base64url without
  padding; and `label`.

  The key passes the key checks (`Apiary.Contract.Ed25519`) and is not in the ledger,
  whatever its state there, or the changeset says "this key cannot be used" of it,
  whatever the reason. `{:ok, key}`; `{:error, changeset}`; `{:error, :key_limit}` while
  the node holds two keys; `{:error, :forbidden}`; or `{:error, :not_found}` for a node
  deleted or not the workspace's.
  """
  @spec add_access_key(Scope.t(), Node.t(), map) ::
          {:ok, AccessKey.t()} | {:error, Ecto.Changeset.t() | :key_limit | Access.reason()}
  def add_access_key(%Scope{user: user} = scope, %Node{} = node, attrs) do
    Repo.transact(fn ->
      with :ok <- Access.authorize(scope, :"access_key.add", node),
           {:ok, node} <- lock_node(scope, node.id, node.workspace_id),
           :ok <- made_in_browser(node),
           :ok <- within_limit(node) do
        now = DateTime.utc_now()

        key = %AccessKey{
          id: Ecto.UUID.generate(),
          organisation_id: node.organisation_id,
          workspace_id: node.workspace_id,
          node_id: node.id,
          key_id: AccessKey.generate_key_id(),
          created_by_id: user.id,
          arrived_by: :browser,
          received_at: now
        }

        changeset = AccessKey.changeset(key, attrs)

        with {:ok, public_key} <- received_key(changeset, attr(attrs, :public_key)),
             changeset =
               changeset
               |> Ecto.Changeset.put_change(:public_key, public_key)
               |> AccessKey.put_integrity(),
             {:ok, _valid} <- Ecto.Changeset.apply_action(changeset, :insert),
             :ok <- enter_in_ledger(changeset, public_key, :current, now),
             {:ok, added} <- Repo.insert(changeset),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"access_key.add", added, %{
                 after: %{
                   label: added.label,
                   key_id: added.key_id,
                   fingerprint: AccessKey.fingerprint(added),
                   arrived_by: added.arrived_by
                 },
                 details: %{node_id: node.public_id}
               }) do
          {:ok, added}
        end
      end
    end)
  end

  # An adapter's key is enrolled with a code alone, never made in a browser.
  defp made_in_browser(%Node{kind: :adapter}), do: {:error, :forbidden}
  defp made_in_browser(%Node{installed_as: name}) when is_binary(name), do: {:error, :forbidden}
  defp made_in_browser(%Node{}), do: :ok

  # The public key a browser sent, checked: any refusal, a key the checks or the ledger
  # refuse, is one error on the changeset, whatever the reason.
  defp received_key(changeset, value) do
    case Ed25519.decode_public_key(value) do
      {:ok, public_key} -> {:ok, public_key}
      {:error, _refusal} -> {:error, AccessKey.refuse_public_key(changeset)}
    end
  end

  # One public key, one access key, ever: a key already in the ledger, in any state, is
  # refused as an invalid one is. A row conflicting on the key id cannot happen, since key
  # ids are fresh, and would raise.
  defp enter_in_ledger(changeset, public_key, state, now) do
    entry = %{
      public_key: public_key,
      key_id: Ecto.Changeset.get_field(changeset, :key_id),
      state: state,
      received_at: now,
      inserted_at: now,
      updated_at: now
    }

    case Repo.insert_all(PublicKey, [entry], on_conflict: :nothing, conflict_target: :public_key) do
      {1, _} -> :ok
      {0, _} -> {:error, AccessKey.refuse_public_key(changeset)}
    end
  end

  @doc """
  enrol/2 redeems an enrolment code for the key a machine enrols with it, the Forager
  contract's enrolment (`Apiary.Contract.Enrolment`, `ApiaryWeb.Contract.EnrolmentController`):
  the code is the authority, so no person's scope is asked. It answers in the contract's
  order, each step only once every step before it passed.

  **1. The code is accepted**, or `{:error, :unauthorized}`, whatever the reason: the
  request's timestamp is within 300 seconds of `now`, either way; the code carries exactly
  the fingerprint of the instance's signing key (`Apiary.SigningKey.fingerprint/0`); its
  SHA-256 is an enrolment code's, of a workspace and an organisation in use (neither
  marked for deletion, nor stopped by the edition); **its maker is still an owner or an
  admin** of its workspace: their account in use, their membership neither suspended nor
  removed nor lowered to member, so that they could make the code now
  (`access_key.create_code`, `Apiary.Access`); its node is in use, and of the kind whose
  prefix the code carries (`Apiary.AccessKeys.EnrolmentCode.prefix/1`); its row matches its
  integrity code; and it is neither cancelled nor expired, and either not yet used or
  used by this very public key, whose key is still in use and intact (the repeat, below).
  The maker's membership is read `FOR SHARE`, in the lock order of docs/access.md, so a
  change of it waits for the enrolment, or comes first and is seen; then the node's row is
  locked `FOR UPDATE`, then the code's, so two machines never redeem one code, and the
  limit counts every change before it.

  **2. The key is proven**, or `{:error, :key_unproven}`: the key checks
  (`Apiary.Contract.Ed25519.decode_public_key/1`, the published fixture keys among them)
  first, then the proof under the key. The caller answers this unsigned: nothing is signed
  for a proof that does not verify under a key the checks pass, such as a proof under a
  key of small order, which plain verification accepts for any message.

  **3. The code is within its limit**, `code_limit` (`rate` and `burst`, as
  `Apiary.Runs.RateLimit` counts them, 1 and 5 unless given), or
  `{:error, {:rate_limited, retry_after_seconds}}`.

  **4. The key is new**: a public key in the ledger already, in any state, that of another
  access key or a revoked one, is `{:error, :key_invalid}`, as a browser key's is.

  **5. The node has room**: a node that holds two keys is `{:error, :key_limit}`.

  Every refusal changes nothing: the code stays as it was. Then **the key is made**,
  active, on the code's node, its label the code's
  label hint, else the name the machine sent, with `-2`, `-3` and on after it while the
  node holds a key in use of that label; its public key enters the ledger, current; the
  code is used, by the key's id and public key; and the key itself, as the actor, from
  `origin`, leaves the entry `access_key.add`, with `arrived_by` `code`. `{:ok, key}`,
  with its node.

  **A repeat** of a used code is the same answer again: a request whose code made a key,
  with the same public key, a proof that verifies and a fresh timestamp, while the code
  would not have expired, its maker is still an owner or an admin and the key is not
  revoked, is `{:ok, key}` for that key, as it is now, once within the code's limit, and
  changes nothing; so a machine whose answer was lost may ask again. Any other key on a
  used code is `{:error, :unauthorized}`. The public keys are compared in constant time.

  `opts`: `now`, the time it is (the current time); `fingerprint`, the signing key's
  fingerprint (`Apiary.SigningKey.fingerprint/0`); `origin`, where the request came from,
  for the audit entry (`ApiaryWeb.Origin`); `code_limit`, the code's limit.
  """
  @spec enrol(Enrolment.t(), keyword) ::
          {:ok, AccessKey.t()}
          | {:error,
             :unauthorized
             | :key_unproven
             | {:rate_limited, pos_integer}
             | :key_invalid
             | :key_limit}
  def enrol(%Enrolment{} = request, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    fingerprint = Keyword.get_lazy(opts, :fingerprint, &Apiary.SigningKey.fingerprint/0)
    code_limit = Keyword.merge(@code_limit, Keyword.get(opts, :code_limit, []))

    with true <- Enrolment.fresh?(request, now) || {:error, :unauthorized},
         true <- Enrolment.issued_under?(request, fingerprint) || {:error, :unauthorized},
         %EnrolmentCode{} = found <-
           find_code(EnrolmentCode.hash(request.code_head)) || {:error, :unauthorized},
         {:ok, {made, key}} <-
           Repo.transact(fn ->
             redeem(found, request, now, Keyword.get(opts, :origin), code_limit)
           end) do
      # Announced once the transaction has committed, never from inside it, and only for a
      # key made now: a repeat changes nothing, so it says nothing new.
      if made == :new, do: broadcast_enrolled(key)
      # The code of an adapter installed with Qory Apiary is spent once its key is live:
      # its file goes, once the key committed. The installer deletes it too, should this
      # fail (`issue_installed_code/2`).
      if made == :new, do: delete_installed_file(key.node)
      {:ok, key}
    end
  end

  @doc """
  topic/2 is the topic of one node's keys, by its place, its workspace's id, or its
  organisation's for an organisation-level gateway (`place_id/1`): `{:key_enrolled, %{key_id:,
  node_id:}}` once a machine has enrolled a key on the node with a code (`enrol/2`), after
  the enrolment's transaction committed, and `{:code_cancelled, %{code_id:, node_id:}}`
  once a code of the node was cancelled (`cancel_code/2`), after that transaction
  committed. Each message carries ids alone, nothing secret: a subscriber reads the key
  or the codes again under its scope.
  """
  @spec topic(Ecto.UUID.t(), Ecto.UUID.t()) :: String.t()
  def topic(workspace_id, node_id), do: "access_keys:#{workspace_id}:#{node_id}"

  @doc """
  place_id/1 is the id a node's or a row's topic is named by: its workspace's, or its
  organisation's when it has no workspace, or `instance` when it has neither.
  """
  @spec place_id(%{organisation_id: Ecto.UUID.t() | nil, workspace_id: Ecto.UUID.t() | nil}) ::
          String.t()
  def place_id(%{workspace_id: nil, organisation_id: nil}), do: "instance"
  def place_id(%{workspace_id: nil, organisation_id: organisation_id}), do: organisation_id
  def place_id(%{workspace_id: workspace_id}), do: workspace_id

  @doc """
  subscribe/2 subscribes the caller to `topic/2` of `node`, a node of the scope's workspace
  or a gateway of its organisation, or, for an instance admin, whatever organisation the
  scope carries, a node of the instance, with no organisation, where the instance has what
  such a node belongs to. Anyone else asking for a node of the instance, and anyone at all
  where the instance does not have it, is refused as reading its keys is.
  """
  @spec subscribe(Scope.t(), Node.t()) :: :ok | {:error, term}
  # The instance's diagnostics node, by an instance admin on an instance with the feature
  # run diagnostics belong to (`instance.read_observability`).
  def subscribe(
        %Scope{} = scope,
        %Node{id: node_id, kind: :diagnostics, organisation_id: nil, workspace_id: nil} = node
      ) do
    with :ok <- ask_instance(scope, :"instance.read_observability"),
         do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(place_id(node), node_id))
  end

  # A node of the instance, an adapter's, is read by an instance admin on an instance with
  # the feature adapters belong to (`read_place/2`), and so is its topic.
  def subscribe(
        %Scope{} = scope,
        %Node{id: node_id, organisation_id: nil, workspace_id: nil} = node
      ) do
    with :ok <- ask_instance(scope, :"instance.read_factory"),
         do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(place_id(node), node_id))
  end

  def subscribe(%Scope{organisation: %Organisation{id: organisation_id}}, %Node{
        id: node_id,
        organisation_id: organisation_id,
        workspace_id: nil
      }),
      do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(organisation_id, node_id))

  def subscribe(%Scope{workspace: %Workspace{id: workspace_id}}, %Node{
        id: node_id,
        workspace_id: workspace_id
      }),
      do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(workspace_id, node_id))

  # The member keys of the person of `scope`, as `topic/2` announces a node's: heard from
  # before their first key makes their member node.
  @doc false
  @spec subscribe_member_keys(Scope.t()) :: :ok | {:error, term}
  def subscribe_member_keys(%Scope{user: %Accounts.User{id: user_id}}),
    do: Phoenix.PubSub.subscribe(Apiary.PubSub, person_topic(user_id))

  defp person_topic(user_id), do: "access_keys:person:#{user_id}"

  @doc "unsubscribe/2 undoes `subscribe/2`."
  @spec unsubscribe(Scope.t(), Node.t()) :: :ok
  def unsubscribe(%Scope{}, %Node{id: node_id} = node),
    do: Phoenix.PubSub.unsubscribe(Apiary.PubSub, topic(place_id(node), node_id))

  defp delete_installed_file(%Node{installed_as: name}) when is_binary(name) do
    _ = CodeFile.delete(name)
    :ok
  end

  defp delete_installed_file(_node), do: :ok

  defp broadcast_cancelled(%EnrolmentCode{} = code) do
    Phoenix.PubSub.broadcast(
      Apiary.PubSub,
      topic(place_id(code), code.node_id),
      {:code_cancelled, %{code_id: code.id, node_id: code.node_id}}
    )
  end

  defp broadcast_enrolled(%AccessKey{} = key) do
    Phoenix.PubSub.broadcast(
      Apiary.PubSub,
      topic(place_id(key), key.node_id),
      {:key_enrolled, %{key_id: key.key_id, node_id: key.node_id}}
    )
  end

  # A member key's maker is its person (`redeem_member/6`).
  defp broadcast_to_person(%AccessKey{created_by_id: user_id} = key) do
    Phoenix.PubSub.broadcast(
      Apiary.PubSub,
      person_topic(user_id),
      {:key_enrolled, %{key_id: key.key_id, node_id: key.node_id}}
    )
  end

  # The code by its SHA-256, of a workspace and an organisation in use, read without a
  # lock: its node is locked first, then the code again (`redeem/4`). A code without an
  # organisation, an adapter's, is the instance's: no organisation's state holds it.
  defp find_code(hash) do
    in_use =
      from(o in Organisation, as: :organisation, select: o.id)
      |> Apiary.Edition.active_organisations(:organisation)

    from(c in EnrolmentCode,
      left_join: w in assoc(c, :workspace),
      left_join: o in assoc(c, :organisation),
      where: c.code_sha256 == ^hash,
      where: is_nil(w.deletion_marked_at) and is_nil(o.deletion_marked_at),
      where:
        (is_nil(c.organisation_id) and is_nil(c.workspace_id)) or
          (not is_nil(o.id) and o.id in subquery(in_use))
    )
    |> Repo.one()
  end

  defp redeem(%EnrolmentCode{} = found, request, now, origin, code_limit) do
    with :ok <- maker_may_enrol(found),
         {:ok, node} <- lock_enrolling_node(found),
         :ok <- code_of_kind(request, node),
         {:ok, code} <- lock_code(found),
         true <- code.created_by_id == found.created_by_id || {:error, :unauthorized},
         {:ok, state} <- code_state(code, node, request, now),
         {:ok, public_key} <- proven(request),
         :ok <- within_code_limit(code, code_limit) do
      case state do
        :outstanding ->
          with {:ok, key} <- enrol_new(code, node, request, public_key, now, origin),
               do: {:ok, {:new, key}}

        {:used, key} ->
          {:ok, {:repeat, key}}
      end
    end
  end

  # The code is the approval of the key it brings only while its maker could make it now:
  # an owner or an admin of its workspace, their account in use and their membership
  # neither suspended, nor removed, nor lowered to member (`access_key.create_code`). Their
  # membership is read again `FOR SHARE`, with the organisation, the workspace and the
  # account before it, in the lock order of docs/access.md, before the node is locked: a
  # change of the maker's level, a suspension or a removal waits for the enrolment, or
  # comes first and refuses the code. A code whose maker's account is gone, or that names
  # none, is refused too. Their role and place are asked, never what they are shown: an
  # edition that hides the nodes from the maker (`Apiary.Features`, `:nodes`) leaves their
  # codes working.
  #
  # A code without an organisation, an adapter's or a diagnostics key's, approves the key
  # it brings only while its maker may still make it: the instance action that makes it,
  # `adapter.setup`, or `diagnostics_key.create` for the diagnostics node, asked of the
  # maker in the instance's organisation, their membership read again `FOR SHARE`, in the
  # same lock order, their account in use (`Apiary.Access.check/3`). A code whose maker is
  # no longer an instance admin, or of an instance without that organisation, is refused.
  defp maker_may_enrol(%EnrolmentCode{
         organisation_id: nil,
         workspace_id: nil,
         created_by_id: maker_id,
         node_id: node_id
       })
       when is_binary(maker_id) do
    action =
      case Repo.one(from n in Node, where: n.id == ^node_id, select: n.kind) do
        :diagnostics -> :"diagnostics_key.create"
        _adapter -> :"adapter.setup"
      end

    with id when is_binary(id) <- Apiary.Edition.instance_organisation_id(),
         {:ok, scope} <- Apiary.Organisations.job_scope(id, nil, maker_id),
         %Scope{user: %Apiary.Accounts.User{}} = scope <- Access.reload(scope, lock: :share),
         :ok <- Access.check(scope, action, scope.organisation) do
      :ok
    else
      _refused -> {:error, :unauthorized}
    end
  end

  defp maker_may_enrol(
         %EnrolmentCode{organisation_id: organisation_id, created_by_id: maker_id} = code
       )
       when is_binary(organisation_id) and is_binary(maker_id) do
    with {:ok, scope} <-
           Apiary.Organisations.job_scope(code.organisation_id, code.workspace_id, maker_id),
         %Scope{user: %Apiary.Accounts.User{}} = scope <- Access.reload(scope, lock: :share),
         :ok <- Access.check_code_maker(scope, code) do
      :ok
    else
      _refused -> {:error, :unauthorized}
    end
  end

  # A code that names no maker is the instance's, made for an adapter installed with Qory
  # Apiary or for the instance's pool or gateway (`issue_installed_code/2`): it approves
  # the key it brings only while its node is in use and installed as a name the settings
  # still list (`Apiary.Adapters.Installed.listed?/1`) or declare
  # (`Apiary.Nodes.Installed.declared?/1`). The read needs no lock: the node is locked
  # next, as for every code, and the settings are fixed while the instance runs. An
  # instance without `factory` lists no adapter: `Apiary.Adapters.Installed.boot!/0`
  # stops it.
  defp maker_may_enrol(%EnrolmentCode{
         organisation_id: nil,
         workspace_id: nil,
         created_by_id: nil,
         node_id: node_id
       })
       when is_binary(node_id) do
    node =
      Repo.one(
        from n in Node,
          where: n.id == ^node_id and n.kind in ^@installed_kinds and is_nil(n.deleted_at),
          where: is_nil(n.organisation_id) and is_nil(n.workspace_id)
      )

    if installed_listed?(node), do: :ok, else: {:error, :unauthorized}
  end

  defp maker_may_enrol(%EnrolmentCode{}), do: {:error, :unauthorized}

  defp installed_listed?(%Node{kind: :adapter, installed_as: name}), do: Installed.listed?(name)
  defp installed_listed?(node), do: NodesInstalled.declared?(node)

  defp lock_enrolling_node(%EnrolmentCode{} = code) do
    query =
      from n in Node,
        where: n.id == ^code.node_id and is_nil(n.deleted_at),
        where: ^same_organisation(code.organisation_id),
        where: ^same_workspace(code.workspace_id),
        lock: "FOR UPDATE"

    case Repo.one(query) do
      %Node{} = node -> {:ok, Repo.preload(node, :workspace)}
      nil -> {:error, :unauthorized}
    end
  end

  # A code is its node's only with the prefix of the node's kind, as it was made: one that
  # carries another prefix is no code, as any other refusal at this step is, whatever row
  # its hash finds.
  defp code_of_kind(%Enrolment{code_head: head}, %Node{kind: kind}),
    do: if(EnrolmentCode.of_kind?(head, kind), do: :ok, else: {:error, :unauthorized})

  # A code without an organisation is an adapter's, or the instance's pool's or gateway's,
  # whose node has none either.
  defp same_organisation(nil),
    do: dynamic([n], is_nil(n.organisation_id) and n.kind in ^@instance_kinds)

  defp same_organisation(organisation_id), do: dynamic([n], n.organisation_id == ^organisation_id)

  defp same_workspace(nil), do: dynamic([n], is_nil(n.workspace_id))
  defp same_workspace(workspace_id), do: dynamic([n], n.workspace_id == ^workspace_id)

  # The code again, locked after its node, and checked against its integrity code: a row
  # changed outside the application is never redeemed.
  defp lock_code(%EnrolmentCode{id: id, node_id: node_id}) do
    query =
      from c in EnrolmentCode,
        where: c.id == ^id and c.node_id == ^node_id,
        lock: "FOR UPDATE"

    with %EnrolmentCode{} = code <- Repo.one(query) || {:error, :unauthorized},
         :ok <- intact_code(code) do
      {:ok, code}
    end
  end

  defp intact_code(%EnrolmentCode{} = code) do
    case EnrolmentCode.verify_integrity(code) do
      :ok ->
        :ok

      {:error, _reason} ->
        Logger.error(
          "enrolment code row does not match its integrity code code_id=#{code.id}: " <>
            "it was changed outside the application, or under another APIARY_ENCRYPTION_SECRET",
          LogMetadata.metadata(code.organisation_id, code.workspace_id)
        )

        {:error, :unauthorized}
    end
  end

  # Outstanding, or used by the very public key the request carries, whose key is still
  # in use and intact (the repeat); anything else, a code cancelled or expired among it,
  # is no code.
  defp code_state(%EnrolmentCode{} = code, node, request, now) do
    cond do
      code.cancelled_at != nil or DateTime.compare(code.expires_at, now) != :gt ->
        {:error, :unauthorized}

      code.used_at == nil ->
        {:ok, :outstanding}

      same_public_key?(code.public_key, request.public_key) ->
        enrolled_already(code, node)

      true ->
        {:error, :unauthorized}
    end
  end

  defp same_public_key?(<<_::binary-size(32)>> = stored, encoded) do
    case Ed25519.decode(encoded, 32) do
      {:ok, sent} -> Plug.Crypto.secure_compare(stored, sent)
      :error -> false
    end
  end

  defp same_public_key?(_stored, _encoded), do: false

  # The key checks first, then the proof under the key: either refused is one answer,
  # which the caller sends unsigned. Verification alone accepts a degenerate proof under a
  # key of small order, so the key is checked before the proof is.
  defp proven(request) do
    with {:ok, public_key} <- Ed25519.decode_public_key(request.public_key),
         true <- Enrolment.proof_verifies?(request, public_key) do
      {:ok, public_key}
    else
      _refused -> {:error, :key_unproven}
    end
  end

  # The code's own limit, counted only for a request that came this far: a code accepted,
  # a key proven.
  defp within_code_limit(%EnrolmentCode{id: id}, code_limit) do
    case RateLimit.check({:enrolment_code, id}, code_limit) do
      :ok -> :ok
      {:error, seconds} -> {:error, {:rate_limited, seconds}}
    end
  end

  # The ledger first, then the limit, as the contract orders them: the ledger's entry is
  # undone with the transaction when the limit refuses.
  defp enrol_new(code, node, request, public_key, now, origin) do
    key_id = AccessKey.generate_key_id()

    with :ok <- enrolment_in_ledger(key_id, public_key, now),
         :ok <- within_limit(node) do
      key = %AccessKey{
        id: Ecto.UUID.generate(),
        organisation_id: node.organisation_id,
        workspace_id: node.workspace_id,
        node_id: node.id,
        key_id: key_id,
        public_key: public_key,
        arrived_by: :code,
        enrolment_code_id: code.id,
        received_at: now,
        created_by_id: code.created_by_id
      }

      changeset =
        key
        |> AccessKey.changeset(%{label: enrolled_label(node, code.label_hint || request.name)})
        |> AccessKey.put_integrity()

      with {:ok, added} <- Repo.insert(changeset),
           {:ok, _used} <-
             code
             |> Ecto.Changeset.change(
               used_at: now,
               used_by_key_id: added.key_id,
               public_key: public_key
             )
             |> EnrolmentCode.put_integrity()
             |> Repo.update(),
           added = %{added | node: node, workspace: node.workspace},
           {:ok, _entry} <-
             Audit.record(
               Repo,
               Scope.put_origin(Scope.for_access_key(added), origin),
               :"access_key.add",
               added,
               %{
                 after: %{
                   label: added.label,
                   key_id: added.key_id,
                   fingerprint: AccessKey.fingerprint(added),
                   arrived_by: added.arrived_by
                 },
                 details: %{node_id: node.public_id, code_id: code.id}
               }
             ) do
        {:ok, added}
      end
    end
  end

  # A public key in the ledger already, in any state, is refused as an invalid one is.
  defp enrolment_in_ledger(key_id, public_key, now) do
    changeset = Ecto.Changeset.change(%AccessKey{key_id: key_id})

    case enter_in_ledger(changeset, public_key, :current, now) do
      :ok -> :ok
      {:error, %Ecto.Changeset{}} -> {:error, :key_invalid}
    end
  end

  # The label a key enrolled on `node` gets: `base`, or `base-2`, `base-3` and on, the
  # first no key of the node in use has, of the keys `counted` names; the node is locked, so
  # no other key takes it.
  defp enrolled_label(%Node{id: node_id}, base, counted \\ dynamic(true)) do
    taken =
      Repo.all(
        from k in AccessKey,
          where: k.node_id == ^node_id and is_nil(k.revoked_at),
          where: ^counted,
          select: k.label
      )
      |> MapSet.new()

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> base
      n -> "#{base}-#{n}"
    end)
    |> Enum.find(&(not MapSet.member?(taken, &1)))
  end

  # The key the used code made, while it is in use and intact: the answer again.
  defp enrolled_already(%EnrolmentCode{used_by_key_id: key_id} = code, node) do
    query =
      from k in AccessKey,
        where: k.key_id == ^key_id and k.node_id == ^node.id,
        where: k.enrolment_code_id == ^code.id and is_nil(k.revoked_at)

    with %AccessKey{} = key <- Repo.one(query) || {:error, :unauthorized},
         :ok <- intact(key) do
      {:ok, {:used, %{key | node: node, workspace: node.workspace}}}
    else
      {:error, _reason} -> {:error, :unauthorized}
    end
  end

  @doc """
  revoke_node_keys/3 revokes every key of `node` in use, and cancels its outstanding
  enrolment codes, inside the caller's transaction, which holds the node's row
  `FOR UPDATE` and has asked what it does of `Apiary.Access`: the deletion of the node
  (`Apiary.Nodes.delete_node/2`). Each key's public key becomes a tombstone for `reason`,
  and each key leaves an entry of `access_key.revoke`. Returns the key ids revoked,
  `{:error, changeset}`, or the reason it is refused (`t:Apiary.Access.reason/0`),
  `{:error, :not_found}` for a node the person is not shown, and nothing changes.
  """
  @spec revoke_node_keys(Scope.t(), Node.t(), PublicKey.reason()) ::
          {:ok, [String.t()]} | {:error, Ecto.Changeset.t() | Access.reason()}
  def revoke_node_keys(%Scope{} = scope, %Node{id: node_id} = node, reason) do
    with {:ok, place, recorder} <- deleting(scope, node) do
      keys =
        Repo.all(
          from k in in_place(AccessKey, scope, place),
            where: k.node_id == ^node_id and is_nil(k.revoked_at),
            order_by: [asc: k.id],
            lock: "FOR UPDATE"
        )

      with {:ok, key_ids} <- revoke_each(recorder, node, keys, reason),
           :ok <- cancel_codes(scope, node, place) do
        {:ok, key_ids}
      end
    end
  end

  # The place of the node being deleted, and the scope that records it: the caller asked
  # `Apiary.Access` of a node of an organisation; the keys of a node without one, an
  # adapter's, are revoked only by an instance admin (`ask/4`), asked again here.
  defp deleting(scope, %Node{organisation_id: nil} = node),
    do: ask(scope, :"access_key.revoke", node)

  defp deleting(scope, %Node{workspace_id: workspace_id}), do: {:ok, workspace_id, scope}

  defp revoke_each(scope, node, keys, reason) do
    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, key_ids} ->
      case retire(scope, node, key, :"access_key.revoke", reason) do
        {:ok, revoked} -> {:cont, {:ok, [revoked.key_id | key_ids]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, key_ids} -> {:ok, Enum.reverse(key_ids)}
      error -> error
    end
  end

  defp cancel_codes(scope, %Node{id: node_id}, place) do
    now = DateTime.utc_now()

    Repo.all(
      from c in in_place(EnrolmentCode, scope, place),
        where: c.node_id == ^node_id and is_nil(c.used_at) and is_nil(c.cancelled_at),
        lock: "FOR UPDATE"
    )
    |> Enum.reduce_while(:ok, fn code, :ok ->
      code
      |> Ecto.Changeset.change(cancelled_at: now)
      |> EnrolmentCode.put_integrity()
      |> Repo.update()
      |> case do
        {:ok, _cancelled} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # A key retired, by revocation or its node's deletion: revoked from now on, by the
  # scope's person, its public key a tombstone, and the entry of `action`.
  defp retire(%Scope{user: user} = scope, node, %AccessKey{} = current, action, reason) do
    now = DateTime.utc_now()

    with {:ok, retired} <-
           current
           |> Ecto.Changeset.change(revoked_at: now, revoked_by_id: user && user.id)
           |> AccessKey.put_integrity()
           |> Repo.update(),
         :ok <- tombstone_in_ledger(retired, reason, now),
         {:ok, _entry} <-
           Audit.record(Repo, scope, action, retired, %{
             before: %{revoked_at: nil},
             after: %{revoked_at: retired.revoked_at},
             details:
               with_computer(
                 %{
                   fingerprint: AccessKey.fingerprint(retired),
                   reason: reason,
                   node_id: node.public_id
                 },
                 retired
               )
           }) do
      {:ok, retired}
    end
  end

  # A retirement makes the public key a tombstone whatever the ledger holds for it: a row
  # missing, or naming another key, must never stop a key, perhaps a leaked one, from
  # being revoked. The row is written if it is missing, and its state, time and reason
  # replaced if it is there, under the key id it already names.
  defp tombstone_in_ledger(%AccessKey{} = key, reason, now) do
    entry = %{
      public_key: key.public_key,
      key_id: key.key_id,
      state: :tombstone,
      received_at: key.received_at || now,
      retired_at: now,
      retired_reason: reason,
      inserted_at: now,
      updated_at: now
    }

    {1, _} =
      Repo.insert_all(PublicKey, [entry],
        on_conflict: {:replace, [:state, :retired_at, :retired_reason, :updated_at]},
        conflict_target: :public_key
      )

    :ok
  end

  @doc """
  retire_public_keys/2 makes a tombstone, `workspace_deleted`, of the ledger's row of every
  node's key of an organisation, or of one of its workspaces, that is not one already:
  the purge (`Apiary.Deletion`) calls it before it deletes the keys, so the ledger keeps
  their public keys retired once the rows are gone. Safe to call again. Returns how many
  rows it retired.
  """
  @spec retire_public_keys(Ecto.UUID.t(), Ecto.UUID.t() | nil) :: non_neg_integer
  def retire_public_keys(organisation_id, workspace_id) do
    keys =
      from k in AccessKey,
        where: k.organisation_id == ^organisation_id and not is_nil(k.public_key),
        select: k.key_id

    keys = if workspace_id, do: where(keys, [k], k.workspace_id == ^workspace_id), else: keys
    now = DateTime.utc_now()

    {count, _} =
      Repo.update_all(
        from(p in PublicKey, where: p.state != :tombstone and p.key_id in subquery(keys)),
        set: [
          state: :tombstone,
          retired_at: now,
          retired_reason: :workspace_deleted,
          updated_at: now
        ]
      )

    count
  end

  # Asks `action` of the caller's membership as it is now (`ask/4`), then hands `fun` the
  # scope that records the change, the key's node, in use and locked, and the key as it is
  # now, a node's key of the scope's workspace, of a gateway of its organisation, or of an
  # adapter, locked after it, for the rest of the transaction.
  defp change_node_key(%Scope{} = scope, action, %AccessKey{id: id} = access_key, fun) do
    Repo.transact(fn ->
      with {:ok, place, recorder} <- ask(scope, action, access_key),
           %AccessKey{node_id: node_id} when is_binary(node_id) <-
             Repo.one(
               from k in in_place(AccessKey, scope, place),
                 where: k.id == ^id,
                 select: struct(k, [:id, :node_id])
             ) || {:error, :not_found},
           {:ok, node} <- lock_node(scope, node_id, place),
           %AccessKey{} = current <-
             Repo.one(
               from k in in_place(AccessKey, scope, place),
                 where: k.id == ^id and k.node_id == ^node_id,
                 lock: "FOR UPDATE"
             ) || {:error, :not_found} do
        fun.(recorder, node, current)
      else
        %AccessKey{} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  defp intact(%AccessKey{} = key) do
    case AccessKey.verify_integrity(key) do
      :ok ->
        :ok

      {:error, _reason} ->
        ids = LogMetadata.metadata(key.organisation_id, key.workspace_id)
        tampered(key.key_id, ids)
    end
  end

  # A node in use at the place `place` names, of the scope (its workspace, or, nil, its
  # organisation), or an adapter at the instance (`:instance`), locked: every change of its
  # keys and codes takes it first, so the limits count every change before them.
  defp lock_node(%Scope{} = scope, node_id, place) do
    query =
      from n in in_place(Node, scope, place),
        where: n.id == ^node_id and is_nil(n.deleted_at),
        where: ^instance_kind(place),
        lock: "FOR UPDATE"

    case Repo.one(query) do
      %Node{} = node -> {:ok, node}
      nil -> {:error, :not_found}
    end
  end

  # A key made in a browser or an enrolment is refused while the node holds two keys not
  # revoked, or one, for an adapter installed with Qory Apiary, which is replaced by
  # revoking its key, never beside it.
  defp within_limit(%Node{} = node) do
    if held(node) >= node_key_limit(node), do: {:error, :key_limit}, else: :ok
  end

  defp node_key_limit(%Node{installed_as: name}) when is_binary(name), do: 1
  defp node_key_limit(%Node{kind: :diagnostics}), do: @diagnostics_key_limit
  defp node_key_limit(%Node{}), do: @key_limit

  # The keys `node` holds, not revoked, of those `counted` names: read under its lock by
  # whoever holds it.
  defp held(%Node{id: node_id}, counted \\ dynamic(true)) do
    Repo.one(
      from k in AccessKey,
        where: k.node_id == ^node_id and is_nil(k.revoked_at),
        where: ^counted,
        select: count(k.id)
    )
  end

  defp in_workspace(queryable, %Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{id: workspace_id}
       }) do
    from r in queryable,
      where: r.organisation_id == ^organisation_id and r.workspace_id == ^workspace_id
  end

  # A node at the instance, with no organisation, is an adapter, or the instance's pool or
  # gateway.
  defp instance_kind(:instance), do: dynamic([n], n.kind in ^@installed_kinds)
  defp instance_kind(:diagnostics), do: dynamic([n], n.kind == :diagnostics)
  defp instance_kind(_place), do: dynamic(true)

  # The rows of the scope at the place `workspace_id` names: the scope's workspace's, or,
  # nil, the organisation's rows of no workspace, those of its organisation-level gateways;
  # or, `:instance`, the rows of no organisation and no workspace, an adapter's, which only
  # a caller that asked an instance admin first (`ask/4`, `read_place/2`) names. A workspace
  # other than the scope's, or `:nowhere`, is no place of it.
  defp in_place(queryable, %Scope{}, place) when place in [:instance, :diagnostics] do
    from r in queryable, where: is_nil(r.organisation_id) and is_nil(r.workspace_id)
  end

  defp in_place(queryable, %Scope{organisation: %Organisation{id: organisation_id}}, nil) do
    from r in queryable,
      where: r.organisation_id == ^organisation_id and is_nil(r.workspace_id)
  end

  defp in_place(queryable, %Scope{workspace: %Workspace{id: workspace_id}} = scope, workspace_id),
    do: in_workspace(queryable, scope)

  defp in_place(queryable, %Scope{}, _other), do: from(r in queryable, where: false)

  defp attr(attrs, name) when is_map(attrs),
    do: Map.get(attrs, name, Map.get(attrs, Atom.to_string(name)))

  @doc "Records a use: `last_used_at` now, plus `last_forager_version` and `last_contract_version` from `attrs`."
  def touch(%AccessKey{} = access_key, attrs) do
    access_key |> AccessKey.touch_changeset(attrs) |> Repo.update()
  end

  @doc """
  Records a delivery to the events endpoint: `last_used_at`, and Forager's and the
  contract's versions when the request named them (a request that named none
  leaves what is recorded). One `UPDATE`, without reading the row.
  """
  def touch_delivery(%AccessKey{id: id}, attrs) do
    set =
      [
        last_used_at: attrs[:last_used_at] || DateTime.utc_now(),
        last_forager_version: attrs[:last_forager_version],
        last_contract_version: attrs[:last_contract_version]
      ]
      |> Enum.reject(fn {_field, value} -> is_nil(value) end)

    Repo.update_all(from(k in AccessKey, where: k.id == ^id), set: set)
    :ok
  end

  @doc """
  Records `at` as the key's `last_heartbeat_at` when the key has none or an earlier one:
  the time a run of the key's last heartbeat counts as heard (`Apiary.Runs.Projector`),
  never moving it backwards. One `UPDATE`, without reading the row.
  """
  def touch_heartbeat(key_id, %DateTime{} = at) do
    Repo.update_all(
      from(k in AccessKey,
        where: k.id == ^key_id,
        where: is_nil(k.last_heartbeat_at) or k.last_heartbeat_at < ^at
      ),
      set: [last_heartbeat_at: at]
    )

    :ok
  end
end

defmodule Apiary.DispatchedRunsFixtures do
  @moduledoc """
  Test helpers for the runs a workspace's queue hands over: a run of the queue, claimed by
  a node pool, with the run its claim registered, handed over, and an outcome given for it
  as its starter gives one.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Dispatches, Repo}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.{Outcome, Run}

  @doc """
  Writes the harness walk of `run`, a run of the queue whose workspace has a workflow,
  resolved, as its job writes it (`Apiary.Harnesses.WalkJob`), with the origin `:none`
  unless `changes` sets one, and no adapter called: a claim takes the run then. Returns
  the walk as stored.
  """
  def walk_resolved!(%DispatchRun{id: id}, changes \\ []) do
    RunHarness
    |> Repo.get_by!(dispatch_run_id: id)
    |> Ecto.Changeset.change(Keyword.merge([state: :resolved, origin: :none], changes))
    |> Repo.update!()
  end

  @doc """
  Writes every pending harness walk the test's connection reads resolved, as
  `walk_resolved!/2` writes one. With the workflow model, every run of a stage waits for
  its walk (`Apiary.Harnesses.WalkJob`), which reads the harness through an adapter. A
  test of the queue, the claim or a run's end sets up no adapter, and its run takes no
  harness.
  """
  def walks_resolved! do
    {_count, _rows} =
      Repo.update_all(from(h in RunHarness, where: h.state == :pending),
        set: [state: :resolved, origin: :none]
      )

    :ok
  end

  @doc """
  `Apiary.Dispatches.claim/5` once the pending walks resolved (`walks_resolved!/0`),
  with no offers and the prebuild image `prebuild_image/0`, as a pool that can build
  claims.
  """
  def walked_claim(%AccessKey{} = key, %DateTime{} = now, body \\ "") do
    :ok = walks_resolved!()
    Dispatches.claim(key, now, body, nil, prebuild_image())
  end

  @doc "The prebuild image the test pools' claims send (`walked_claim/3`)."
  def prebuild_image,
    do: "registry.example.com/prebuild/base@sha256:" <> String.duplicate("0", 64)

  @doc """
  A run of a fresh work item of the scope's workspace, queued, claimed under the pool's
  `key` and handed over, with the run its claim registered: through the gateway the pool's
  choice resolves to, or, when it resolves to none, a fresh gateway the pool is pointed at
  (`gateway_for!/2`); of the pool's node and key, running, registered and its run key
  issued a minute ago, attached 30 seconds ago, last heard 5 seconds ago, with the
  backstop its attach sets for its first session's time limit. The backstop skips the cap
  at the end of the machine's lifetime (`Apiary.Dispatches.RunEnd.capped/3`): with the
  claim a minute ago, that end comes after the backstop for every lifetime a claim gives.
  `run_attrs` change the registered run;
  `unattached/0` are the ones of a run never attached. Returns `%{dispatch_run:
  run_of_queue, dispatch: dispatch, run: run}`, each as stored.
  """
  def handed_over_fixture(%Scope{} = scope, %AccessKey{} = key, run_attrs \\ %{}) do
    work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
    {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    handed_over(scope, key, queued, run_attrs)
  end

  @doc """
  Claims `queued`, a waiting run of the queue of the scope's workspace and its oldest, under
  `key`, and hands it over as `handed_over_fixture/3` does.
  """
  def handed_over(%Scope{} = scope, %AccessKey{} = key, %DispatchRun{} = queued, run_attrs) do
    %{dispatch: dispatch, run: %DispatchRun{id: id}, registered: registered} =
      claim_through_gateway!(scope, key)

    ^id = queued.id
    at = dispatch.claimed_at

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^dispatch.id),
        set: [dispatched_at: at, handed_over_at: at]
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^id), set: [state: :handed_over])

    # The run keeps the time the claim registered it, as a claim writes it on the record of
    # the queued run (`Apiary.Dispatches.Queued`).
    attrs = Map.delete(gateway_run_attrs(DateTime.utc_now()), :registered_at)

    # Its code redeemed: a run with a code has a run key payload with the public key that
    # redeemed it.
    run =
      registered
      |> Ecto.Changeset.change(attrs)
      |> Ecto.Changeset.change(run_code_public_key: :binary.copy(<<1>>, 32))
      |> Ecto.Changeset.change(
        backstop_at:
          DateTime.add(
            attrs.attached_at,
            Dispatches.backstop_seconds(first_limit(registered)),
            :second
          )
      )
      |> Ecto.Changeset.change(Map.new(run_attrs))
      |> Repo.update!()

    %{
      dispatch_run: Repo.get!(DispatchRun, id),
      dispatch: Repo.get!(Dispatch, dispatch.id),
      run: run
    }
  end

  # The time limit of the first session of `run`, a run its claim registered, in its
  # documents, as its attach reads it (`Apiary.Runs.Attach`); nil for none.
  defp first_limit(%Run{run_documents: documents}) when is_binary(documents),
    do: Jason.decode!(documents)["time_limit_minutes"]

  defp first_limit(%Run{}), do: nil

  # A claim under `key` that took a run. A pool whose choice resolves to no gateway is
  # pointed at a fresh gateway of the scope's workspace first (`gateway_for!/2`).
  defp claim_through_gateway!(scope, key) do
    case walked_claim(key, Dispatches.now()) do
      {:ok, %{dispatch: %Dispatch{}} = claimed} ->
        claimed

      {:error, :no_gateway} ->
        _gateway = gateway_for!(scope, Repo.get!(Apiary.Nodes.Node, key.node_id))
        {:ok, %{dispatch: %Dispatch{}} = claimed} = walked_claim(key, Dispatches.now())
        claimed
    end
  end

  @doc """
  What a claim needs of the scope's workspace: a gateway of the workspace, at
  `https://gateway.example`, its default, with an active key, and a node pool made after
  it, whose choice is the default and so leads to it, with a key enrolled on it. Returns
  `%{gateway: gateway, gateway_key: {key, seed}, pool: pool, key: key, seed: seed}`, each
  seed the raw secret that signs as its key. With `allow_secrets: true` in `opts`, the
  gateway's key is enrolled with the stored-secrets flag, as a run with a model provider
  needs; else it is made in a browser, without the flag.
  """
  def handover_place_fixture(%Scope{} = scope, opts \\ []) do
    gateway = Apiary.NodesFixtures.gateway_fixture(scope)
    {gateway_key, gateway_seed} = gateway_key(scope, gateway, opts[:allow_secrets] == true)

    pool = Apiary.NodesFixtures.pool_fixture(scope)
    :default = pool.gateway_choice
    %{access_key: key, pair: pair} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)

    %{
      gateway: gateway,
      gateway_key: {gateway_key, gateway_seed},
      pool: pool,
      key: key,
      seed: pair.secret
    }
  end

  @doc """
  A gateway of the scope's workspace, at `https://gateway.example`, with an active key:
  the workspace's default when it is its first gateway, so a node pool made after it,
  whose choice is the default, claims through it. Returns the gateway.
  """
  def workspace_gateway!(%Scope{} = scope) do
    gateway = Apiary.NodesFixtures.gateway_fixture(scope)
    _key = gateway_key(scope, gateway, false)
    gateway
  end

  @doc """
  Points `pool`'s choice at a fresh gateway of the scope's workspace, at
  `https://gateway.example`, with an active key, so a claim of the pool resolves to it.
  Returns the gateway.
  """
  def gateway_for!(%Scope{} = scope, %Apiary.Nodes.Node{kind: :pool, id: id}) do
    gateway = Apiary.NodesFixtures.gateway_fixture(scope)
    _key = gateway_key(scope, gateway, false)

    {1, _rows} =
      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^id),
        set: [gateway_choice: :named, gateway_id: gateway.id]
      )

    gateway
  end

  defp gateway_key(scope, gateway, false) do
    %{access_key: key, secret: seed} =
      Apiary.ContractFixtures.contract_key_fixture(scope, node: gateway)

    {key, seed}
  end

  defp gateway_key(scope, gateway, true) do
    %{access_key: key, pair: pair} =
      Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway, %{allow_secrets: true})

    {:ok, key} = Apiary.AccessKeys.fetch_for_verification(key.key_id)
    {key, pair.secret}
  end

  @doc """
  Claims the oldest waiting run the pool of `key` may take, and says the starter started
  its machine (`Apiary.Dispatches.dispatched/3`), with no external job, which hands the
  dispatch over: `%{dispatch: dispatch, run: run_of_queue, registered: registered_run}`,
  as stored then.
  """
  def dispatched!(%AccessKey{} = key) do
    {:ok, %{dispatch: dispatch, registered: registered, run_code: code}} =
      walked_claim(key, Dispatches.now())

    :ok = Dispatches.dispatched(key, dispatch.public_id, %{external: nil})

    dispatch = Repo.get!(Dispatch, dispatch.id)

    %{
      dispatch: dispatch,
      run: Repo.get!(DispatchRun, dispatch.dispatch_run_id),
      registered: Repo.get!(Run, registered.id),
      run_code: code
    }
  end

  @doc """
  The collection of `work_item`'s target, as a listing of the work item's adapter keeps
  it: the target's collection, assigned to the work item's workspace, with the target
  of the work item and the `environment_ref` `ref`. Returns the collection.
  """
  def target_collection!(%Apiary.WorkItems.WorkItem{} = work_item, ref \\ "env-1") do
    external_ref = work_item.target_collection_external_ref

    Repo.insert!(%Apiary.Adapters.Collection{
      public_id: Apiary.PublicId.generate(Apiary.Adapters.Collection.prefix()),
      organisation_id: work_item.organisation_id,
      adapter_id: work_item.adapter_id,
      connection_id: work_item.connection_id,
      workspace_id: work_item.workspace_id,
      external_ref: external_ref,
      url: "https://code.example.com/" <> external_ref,
      title: external_ref,
      target_collection_external_ref: external_ref,
      target_system: work_item.target_system,
      target_path: work_item.target_path,
      environment_ref: ref,
      last_listed_at: DateTime.utc_now(:second)
    })
  end

  @doc """
  Gives the claimed run of the queue `dispatch_run_id` the build of the environment of
  `collection` by `pool`, for the CPU architecture of the run's machine, as a claim gives
  it (`Apiary.Dispatches.DispatchRun.builds?/1`, `Apiary.Dispatches.DispatchRun.arch/2`),
  for a test that builds the run otherwise than by a claim. Returns `:ok`.
  """
  def give_build!(dispatch_run_id, %Apiary.Adapters.Collection{} = collection, pool) do
    arch =
      DispatchRun.arch(
        Repo.get!(DispatchRun, dispatch_run_id),
        Apiary.MachineTypes.default_type()
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^dispatch_run_id),
        set: [
          source_collection_id: collection.id,
          pool_id: pool.id,
          environment_ref: collection.environment_ref,
          environment_ref_at: DateTime.utc_now(),
          environment_arch: arch
        ]
      )

    :ok
  end

  @doc """
  An image by its digest, `@sha256:` and `digest`, 64 lower-case hex digits, under the
  registry's place of the organisation `organisation_id` (`Apiary.Registry.Names`), at
  `targets/` and `name`, 16 hex digits: `Apiary.Environments.image_for/3` gives it to a
  run of the organisation. With the `registry` feature on.
  """
  def registry_image(organisation_id, digest, name \\ "0123456789abcdef")
      when byte_size(digest) == 64 do
    "#{Apiary.Registry.service()}/#{Apiary.InstanceConfig.registry_instance()}/" <>
      "#{Apiary.Registry.Names.organisation(organisation_id)}/targets/#{name}@sha256:#{digest}"
  end

  @doc """
  The member `member` of the documents the claim sent the registered run `run`
  (`runs.run_documents`), such as `"image_destination"`; nil where they have none.
  """
  def sent(%Run{run_documents: documents}, member) when is_binary(documents),
    do: Jason.decode!(documents)[member]

  @doc """
  An image by its digest at the `image_destination` of the `build` the claim sent the
  registered run `run` that builds: `@sha256:` and `digest`, 64 lower-case hex digits.
  """
  def destination_image(%Run{} = run, digest) when byte_size(digest) == 64,
    do: sent(run, "build")["image_destination"] <> "@sha256:" <> digest

  @doc """
  A run that builds the environment image of a fresh collection of the scope's workspace,
  with a target and the `environment_ref` `env-1` unless `collection_attrs` say
  otherwise: a run of a fresh work item of the collection's target, queued, claimed under
  `key`, which gives it the build (`Apiary.Dispatches.DispatchRun.builds?/1`) and
  registers its run, and its machine started, which hands it over (`dispatched!/1`). The
  workspace has no other waiting run the pool may take, and its domain has prebuilt
  images on an instance with a registry. Returns `%{collection: collection, work_item:
  work_item, dispatch: dispatch, dispatch_run: run_of_queue, run: registered_run,
  run_code: code}`, each as stored then.
  """
  def build_handed_over!(%Scope{} = scope, %AccessKey{} = key, collection_attrs \\ %{}) do
    collection = Apiary.NodesFixtures.collection_fixture(scope, collection_attrs)
    work_item = target_work_item!(scope, collection)

    %{dispatch: dispatch, run: dispatch_run, registered: run, run_code: code} = dispatched!(key)
    true = DispatchRun.builds?(dispatch_run)

    %{
      collection: collection,
      work_item: work_item,
      dispatch: dispatch,
      dispatch_run: dispatch_run,
      run: run,
      run_code: code
    }
  end

  @doc """
  A second run that builds the image of the collection of `older`, a run
  `build_handed_over!/3` made and that has not ended: the collection's `environment_ref`
  set to `env-2`, then a run of a fresh work item of its target queued, claimed under
  `key`, which gives it the build of `env-2`, and its machine started. Returns as
  `build_handed_over!/3` does.
  """
  def newer_build_handed_over!(%Scope{} = scope, %AccessKey{} = key, %{collection: %{id: id}}) do
    {1, _rows} =
      Repo.update_all(from(c in Apiary.Adapters.Collection, where: c.id == ^id),
        set: [environment_ref: "env-2"]
      )

    collection = Repo.get!(Apiary.Adapters.Collection, id)
    work_item = target_work_item!(scope, collection)

    %{dispatch: dispatch, run: dispatch_run, registered: run} = dispatched!(key)
    true = dispatch_run.work_item_id == work_item.id
    "env-2" = dispatch_run.environment_ref

    %{
      collection: collection,
      work_item: work_item,
      dispatch: dispatch,
      dispatch_run: dispatch_run,
      run: run
    }
  end

  @doc """
  A fresh work item of the scope's workspace with the target of `collection`, its run
  queued (`Apiary.Dispatches.queue/2`): a claim of a pool with no image of the target
  gives that run the build, or holds it on the run that builds. Returns the work item.
  """
  def target_work_item!(%Scope{} = scope, %Apiary.Adapters.Collection{} = collection) do
    work_item =
      Apiary.WorkItemsFixtures.work_item_fixture(scope,
        external_ref: "acme/shop##{System.unique_integer([:positive])}",
        target_system: collection.target_system,
        target_path: collection.target_path
      )

    {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    work_item
  end

  @doc """
  The enrolment request a machine sends to redeem the run code `code`, its proof under
  the key pair `pair` (`Apiary.AccessKeysFixtures.ed25519_key_pair/0`), at `at`, named
  `run-01`.
  """
  def run_code_request(code, pair, %DateTime{} = at) do
    timestamp = DateTime.to_unix(at)
    message = Apiary.Contract.SignedMessage.enrolment(code, pair.encoded, "run-01", timestamp)

    proof =
      :crypto.sign(:eddsa, :none, message, [pair.secret, :ed25519])
      |> Apiary.Contract.Ed25519.encode()

    {:ok, request} =
      Apiary.Contract.Enrolment.decode(
        Jason.encode!(%{
          version: 1,
          code: code,
          name: "run-01",
          public_key: pair.encoded,
          timestamp: timestamp,
          proof: proof
        })
      )

    request
  end

  @doc """
  Redeems the run code `code` now, under a fresh key pair, as a machine does through the
  gateway the claim bound the code to: the run key (`Apiary.Runs.RunCode.redeem/2`).
  """
  def redeemed_run_key!(code) do
    pair = Apiary.AccessKeysFixtures.ed25519_key_pair()

    {:ok, %{run_key: run_key}} =
      Apiary.Runs.RunCode.redeem(run_code_request(code, pair, DateTime.utc_now()),
        relayed_by: bound_gateway(code)
      )

    run_key
  end

  @doc """
  The id of the gateway the claim bound the run code `code` to (`runs.gateway_id`), the
  node whose relay `Apiary.Runs.RunCode.redeem/2` takes it from (`relayed_by`); nil for a
  code no run has.
  """
  def bound_gateway(code) do
    [head | _fingerprints] = String.split(code, ".")
    hash = Apiary.AccessKeys.EnrolmentCode.hash(head)
    Repo.one(from r in Run, where: r.run_code_sha256 == ^hash, select: r.gateway_id)
  end

  @doc """
  The attributes of a run registered through a gateway as of `now`, running: registered
  and its run key issued a minute before, attached 30 seconds before, last heard 5 seconds
  before.
  """
  def gateway_run_attrs(%DateTime{} = now) do
    issued_at = DateTime.add(now, -60, :second)
    digest = "sha256=" <> String.duplicate("0", 64)

    %{
      state: "running",
      registered_at: issued_at,
      registration_labels: %{},
      registration_about: %{},
      registration_digest: :crypto.hash(:sha256, "registration"),
      registration_interval_seconds: 30,
      registration_answer_digest: digest,
      run_key_payload: "run key payload",
      run_key_signature: :binary.copy(<<0>>, 64),
      run_key_issued_at: issued_at,
      attach_by: DateTime.add(issued_at, 600, :second),
      attached_at: DateTime.add(now, -30, :second),
      attach_interval_seconds: 30,
      attach_answer_digest: digest,
      last_heartbeat_at: DateTime.add(now, -5, :second)
    }
  end

  @doc "The attributes of a run handed over that its gateway has not attached, pending."
  def unattached,
    do: %{
      state: "pending",
      attached_at: nil,
      attach_interval_seconds: nil,
      attach_answer_digest: nil,
      backstop_at: nil,
      last_heartbeat_at: nil
    }

  @doc """
  Gives `run` the outcome `state` (and `reason`, when given) under `key`, as the run
  endpoint does once the request verified: `Apiary.Runs.Outcome.give/4`'s answer.
  """
  def give_outcome(%AccessKey{} = key, %Run{node_run_id: run_id}, state, reason \\ nil) do
    time = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    body =
      %{"version" => 1, "time" => time, "state" => state}
      |> then(&if(reason, do: Map.put(&1, "reason", reason), else: &1))
      |> Jason.encode!()

    {:ok, outcome} = Outcome.parse(Jason.decode!(body))
    Outcome.give(key, run_id, outcome, body)
  end
end

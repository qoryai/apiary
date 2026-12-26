defmodule Apiary.SealedRunsFixtures do
  @moduledoc """
  Test helpers for a run whose model key a gateway fetches with the secrets request: a
  model provider of the scope's organisation with one key, chosen at the workspace, and a
  run of the workspace's queue claimed with it, its run code redeemed, and attached by the
  gateway, under a key of the gateway.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Connections, Dispatches, ModelChoices, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Attach, Run}

  @model_key "sk-ant-fixture-model-key-0123456789"

  @doc "The value of the provider's key, as `sealed_run_fixture/1` stores it."
  def model_key, do: @model_key

  @doc """
  A run claimed with an `anthropic` provider of the scope's organisation, whose one key
  is `model_key/0` under the value id `main`, and attached by the gateway of
  `Apiary.DispatchedRunsFixtures.handover_place_fixture/1`, under the gateway's one key.
  The work item's target, where it has one, has its row, as an
  assign of its collection makes it (`Apiary.Runs.Target.insert_new/3`). Returns the
  place's map with `provider`, `run` (as stored after the attach), `attached` (the
  attach's answer: `settings`, its bytes, and `digest`) and `secrets_key: {key, seed}`.

  With `work: apply`, the work item's adapter declares the apply items `apply` before the
  claim, and its ticket's collection can change the work item's target
  (`Apiary.WorkItemsFixtures.target_candidate!/1`), so the run has the work entry
  `work-1` (`Apiary.Runs.RunCredentials.form_work/3`), and the adapter has an access key in use
  and a `call_url` that the calls' stub answers (`Req.Test`, `Apiary.Adapters.Calls`).
  The map then also has `adapter` and `adapter_seed`, the seed of the adapter's key, to
  sign the stub's answers with.

  With `place: :workspace`, the provider is added for the scope's workspace alone, its key
  a secret of that workspace (`Apiary.Connections.create_provider/3`).

  With `kind: kind`, the provider is of that catalogue kind, such as `"openai-subscription"`
  (whose `keys` are logins and whose `choice` needs `runtime: "codex"`); with `keys: keys`,
  the provider has `keys`, maps of `value_id` and `value`, in place of the one key; with
  `choice: attrs`, the workspace's model choice has `attrs` beside the provider; and with
  `before_claim: fun`, `fun` is called with the provider before the claim, to write the
  states of its keys, say.

  With `work_item: attrs`, the work item is made with `attrs`
  (`Apiary.WorkItemsFixtures.work_item_fixture/2`), such as `target_system: nil` and
  `target_path: nil` for a run with no repository.

  With `build: true` (or `build: :claim`), the run builds its target's environment
  image: its target gets a collection with the `environment_ref` `env-1` before the claim
  (`Apiary.DispatchedRunsFixtures.target_collection!/2`), so the claim gives the run the
  build and sends it the `build` member of its documents, with its destinations
  (`Apiary.Registry.RunAccess.destinations/1`). The map then also has `collection`.

  With `attach: false`, the gateway does not attach the run: the map has `run` as the
  claim registered it, `run_key`, the run key its run code was redeemed for, and no
  `attached`, for a test that sends the attach.

  With `machine: :instance`, the instance's node pool claims the run through the
  instance's gateway, each with a key installed with the instance;
  with `machine: :instance_gateway`, the workspace's node pool claims it
  through the instance's gateway, which the pool names. A test with either is not async:
  the instance has one pool and one gateway in use.
  """
  def sealed_run_fixture(%Scope{} = scope, opts \\ []) do
    {:ok, provider} =
      Connections.create_provider(
        scope,
        %{
          provider: Keyword.get(opts, :kind, "anthropic"),
          keys: Keyword.get(opts, :keys, [%{value_id: "main", value: @model_key}])
        },
        Keyword.get(opts, :place, :organisation)
      )

    {:ok, _choice} =
      ModelChoices.put_choice(
        scope,
        :workspace,
        opts
        |> Keyword.get(:choice, %{})
        |> Map.new()
        |> Map.put(:provider, provider.public_id)
        |> Map.put_new(:tiers, Apiary.ModelChoicesFixtures.every_tier(provider))
      )

    if fun = opts[:before_claim], do: fun.(provider)

    place = machine(scope, Keyword.get(opts, :machine))
    {key, seed} = place.gateway_key

    work_item =
      Apiary.WorkItemsFixtures.work_item_fixture(scope, Keyword.get(opts, :work_item, %{}))

    if target = Apiary.WorkItems.WorkItem.target(work_item) do
      :ok = Apiary.Runs.Target.insert_new(scope.organisation.id, scope.workspace.id, [target])
    end

    collection =
      if opts[:build] in [true, :claim],
        do: Apiary.DispatchedRunsFixtures.target_collection!(work_item)

    adapter = if apply = opts[:work], do: callable_adapter_fixture(work_item.adapter_id, apply)
    if opts[:work], do: Apiary.WorkItemsFixtures.target_candidate!(work_item)
    {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {:ok, claimed} = Apiary.DispatchedRunsFixtures.walked_claim(place.key, Dispatches.now())
    run_key = Apiary.DispatchedRunsFixtures.redeemed_run_key!(claimed.run_code)

    built = if collection, do: %{collection: collection}

    attached =
      if Keyword.get(opts, :attach, true) do
        {:ok, attach} = Attach.parse(Apiary.ContractFixtures.attach_body(run_key))

        {:ok, attached} =
          Attach.attach(key, claimed.registered.node_run_id, attach, %{
            forager_version: "0.7.0",
            instance_id: Apiary.ContractFixtures.instance_id()
          })

        %{attached: attached}
      else
        %{run_key: run_key}
      end

    place
    |> Map.merge(%{
      provider: provider,
      run: Repo.get!(Run, claimed.registered.id),
      secrets_key: {key, seed}
    })
    |> Map.merge(attached)
    |> Map.merge(adapter || %{})
    |> Map.merge(built || %{})
  end

  defp machine(scope, nil),
    do: Apiary.DispatchedRunsFixtures.handover_place_fixture(scope)

  defp machine(_scope, :instance) do
    gateway = Apiary.NodesFixtures.instance_gateway_fixture()
    pool = Apiary.NodesFixtures.instance_pool_fixture()
    %{access_key: key, pair: pair} = Apiary.AccessKeysFixtures.installed_key_fixture(pool)

    %{gateway: gateway, gateway_key: instance_gateway_key(gateway), pool: pool, key: key}
    |> Map.put(:seed, pair.secret)
  end

  defp machine(scope, :instance_gateway) do
    gateway = Apiary.NodesFixtures.instance_gateway_fixture()
    pool = Apiary.NodesFixtures.pool_fixture(scope)
    %{access_key: key, pair: pair} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^pool.id),
        set: [gateway_choice: :named, gateway_id: gateway.id]
      )

    %{gateway: gateway, gateway_key: instance_gateway_key(gateway), pool: pool, key: key}
    |> Map.put(:seed, pair.secret)
  end

  defp instance_gateway_key(gateway) do
    %{access_key: key, pair: pair} =
      Apiary.AccessKeysFixtures.installed_key_fixture(gateway)

    {:ok, key} = Apiary.AccessKeys.fetch_for_verification(key.key_id)
    {key, pair.secret}
  end

  @doc """
  Makes the adapter `adapter_id` declare the apply items `apply`, and gives it an access
  key in use and a call address under `.localhost`, which the test resolver
  (`Apiary.FetchStub`) and the calls' stub answer. Returns `%{adapter: adapter,
  adapter_seed: seed}`, the seed of its key, to sign the stub's answers with
  (`Apiary.WorkCredentialStub`).
  """
  def callable_adapter_fixture(adapter_id, apply) do
    adapter = Repo.get!(Node, adapter_id)

    %{pair: pair} =
      Apiary.AccessKeysFixtures.enrolled_key_fixture(
        Apiary.OrganisationsFixtures.instance_admin_scope(),
        adapter
      )

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter_id),
        set: [
          source_apply: apply,
          call_url: "https://#{adapter.name}.localhost/calls/",
          call_instance_id: "instance-1"
        ]
      )

    %{adapter: Repo.get!(Node, adapter_id), adapter_seed: pair.secret}
  end

  @doc """
  A gateway of another workspace of the scope's organisation, made in that workspace, one
  made at another organisation, and one made in another organisation's workspace, each with
  a key: `[{key, seed}]`.
  """
  def other_gateway_keys_fixture(%Scope{} = scope) do
    workspace = Apiary.OrganisationsFixtures.workspace_fixture(scope.organisation)
    sibling = Apiary.OrganisationsFixtures.workspace_scope(scope.user, workspace)
    %{scope: stranger} = Apiary.OrganisationsFixtures.sign_up_fixture()

    for {scope, gateway} <- [
          {sibling, Apiary.NodesFixtures.gateway_fixture(sibling)},
          {stranger, Apiary.NodesFixtures.organisation_gateway_fixture(stranger)},
          {stranger, Apiary.NodesFixtures.gateway_fixture(stranger)}
        ] do
      %{access_key: key, pair: pair} =
        Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway)

      {:ok, key} = Apiary.AccessKeys.fetch_for_verification(key.key_id)
      {key, pair.secret}
    end
  end

  @doc """
  The body of a secrets request for `run` and the digest `digest`, with `credentials`,
  at `now` (Unix seconds).
  """
  def secrets_request(%Run{node_run_id: run_id}, digest, credentials, now) do
    Jason.encode!(
      Jason.OrderedObject.new(
        version: 1,
        run_id: run_id,
        run_configuration: digest,
        credentials: credentials,
        timestamp: now
      )
    )
  end
end

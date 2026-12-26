defmodule Apiary.Dispatches.HandoverTest do
  # The run a claim registers (`Apiary.Dispatches.Handover.register/2`, through
  # `Apiary.Dispatches.claim/3`), and a node pool's starter on a dispatch its pool claimed
  # (`dispatched/3`): the run registered on the pool, its instance the run's id, its labels
  # and its run variables from the target, what it is about from the step and the work
  # item, its run code bound to the gateway and its grant, the dispatch and the run of the
  # queue left claimed; a run the claim gives the build of its target's environment image,
  # with the `build` member, waiting again with it when its lease lapses; the runs the
  # claim cannot form ended in its transaction, and the claim's next run taken; no
  # gateway and a failure, after which nothing is written;
  # each refusal of `dispatched/3` in the contract's order, the lapse judged before
  # anything else and committed, and the handover at the first `dispatched`.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures, only: [contract_key_fixture: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, ExploreInputsSchema, Nodes, Repo, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Inputs, Slots}
  alias Apiary.Harnesses.{Builtin, Qory, RunHarness}
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Registration, Run, RunCode, Target}
  alias Apiary.Sources.Comment
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}
  alias Apiary.PublicGitServer
  alias Apiary.QoryHarnessFixture
  alias ApiaryWeb.Contract.DispatchAnswer

  @moduletag needs: :factory

  @body ~s({"version":3,"time":"2026-10-18T12:00:00Z"})

  setup do
    %{scope: scope} = sign_up_fixture()
    Map.put(handover_place_fixture(scope), :scope, scope)
  end

  defp queued!(ctx, attrs \\ %{}) do
    work_item = work_item_fixture(ctx.scope, attrs)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {work_item, run}
  end

  # A fresh collection with the `environment_ref` `env-1`, changed by `attrs`, and a run of
  # a fresh work item of its target, queued: the next claim gives that run the build.
  defp build!(ctx, attrs \\ %{}) do
    collection = collection_fixture(ctx.scope, attrs)
    work_item = target_work_item!(ctx.scope, collection)
    {collection, Repo.get_by!(DispatchRun, work_item_id: work_item.id)}
  end

  defp claim(ctx),
    do: Apiary.DispatchedRunsFixtures.walked_claim(ctx.key, Dispatches.now(), @body)

  # A claim that took a run: what it took.
  defp claimed!(ctx) do
    {:ok, %{dispatch: %Dispatch{}} = claimed} = claim(ctx)
    claimed
  end

  defp dispatched(key, dispatch_id, external \\ nil),
    do: Dispatches.dispatched(key, id(dispatch_id), %{external: external})

  defp id(%{dispatch: %Dispatch{public_id: public_id}}), do: public_id
  defp id(%Dispatch{public_id: public_id}), do: public_id
  defp id(public_id), do: public_id

  defp dispatch!(%{dispatch: dispatch}), do: dispatch!(dispatch)
  defp dispatch!(%Dispatch{id: id}), do: Repo.get!(Dispatch, id)
  defp queue_run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)
  # The runs a claim registered: the record of a run of the queue that no claim
  # registered left out (`Apiary.RunEventsFixtures.registered_runs/0`).
  defp runs, do: Repo.aggregate(Apiary.RunEventsFixtures.registered_runs(), :count)

  # The runs registered for a run of the queue, a run whose start failed left out.
  defp queue_runs,
    do:
      Repo.aggregate(
        from(r in Apiary.RunEventsFixtures.registered_runs(),
          where: not is_nil(r.dispatch_run_id)
        ),
        :count
      )

  # The run the claim `claimed` registered, failed with `cause` once it left its run of
  # the queue: its id and its public id kept, its node's run id another, its dispatch the
  # claim's.
  defp start_failed!(%{registered: registered, dispatch: dispatch}, cause) do
    run = Repo.get!(Run, registered.id)

    assert %Run{
             state: "failed",
             reason: ^cause,
             start_failure: ^cause,
             start_failed_at: %DateTime{},
             dispatch_run_id: nil,
             run_documents: nil
           } = run

    assert run.dispatch_id == dispatch.id
    assert run.public_id == registered.public_id
    assert run.node_run_id != registered.node_run_id
    assert run.node_instance_id == run.node_run_id
    run
  end

  defp dispatches, do: Repo.aggregate(Dispatch, :count)

  # The inputs of the run's documents, as JSON decodes them.
  defp inputs(%{documents: %{inputs: inputs}}), do: inputs |> Jason.encode!() |> Jason.decode!()

  # Past its lease, as the clock would have it ten minutes and more after the claim.
  defp lapse!(%{dispatch: dispatch}), do: lapse!(dispatch)

  defp lapse!(%Dispatch{id: id}) do
    now = DateTime.utc_now()

    lease_until = %{
      DateTime.truncate(DateTime.add(now, -60, :second), :second)
      | microsecond: {0, 6}
    }

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^id),
        set: [claimed_at: DateTime.add(now, -700, :second), lease_until: lease_until]
      )
  end

  defp set_node!(%Node{id: id}, fields),
    do: {1, _rows} = Repo.update_all(from(n in Node, where: n.id == ^id), set: fields)

  # The one line of `log` for the run `queued`, ended for its input.
  defp inputs_line(log, queued, work_item) do
    assert [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=inputs_invalid"))
    assert line =~ "[warning]"
    assert line =~ "run_id=#{queued.run_id} work_item=#{work_item.public_id} "
    line
  end

  # The run of the queue and the dispatch the claim wrote for it ended with `cause`, the
  # slot freed once, no run registered. A run the claim could not form gave an error,
  # stored with its end.
  defp ended!(ctx, %DispatchRun{} = run, cause) do
    outcome = if cause in [:variables_invalid, :ticket_gone, :inputs_invalid], do: :error

    assert %DispatchRun{state: :ended, end_cause: ^cause, result_outcome: ^outcome, result: nil} =
             queue_run!(run)

    assert [%Dispatch{end_cause: ^cause, ended_at: %DateTime{} = at, slot_freed_at: at}] =
             Repo.all(from d in Dispatch, where: d.dispatch_run_id == ^run.id)

    assert Slots.held(ctx.pool.id) == 0
    assert runs() == 0

    # The run's record, written when it was queued, ended with the cause and kept its
    # number.
    state =
      if Atom.to_string(cause) in Apiary.Dispatches.Queued.cancelled(),
        do: "cancelled",
        else: "failed"

    reason = Atom.to_string(cause)

    assert %Run{state: ^state, reason: ^reason, number: number} =
             Repo.get_by!(Run, dispatch_run_id: run.id)

    assert is_integer(number)
  end

  describe "the run a claim of an explore run registers" do
    test "is registered through the gateway, on the pool, its instance the run's id", ctx do
      {work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)
      assert claimed.run.id == queued.id
      assert claimed.work_item.id == work_item.id
      assert claimed.documents.domain == "software"
      assert claimed.documents.target == WorkItem.target(work_item)
      assert %{system: "forge.example.com", path: "acme/shop"} = claimed.documents.target
      assert claimed.documents.work_item.id == work_item.id
      assert claimed.gateway_url == ctx.gateway.url

      run = Repo.get!(Run, claimed.registered.id)
      run_id = queued.run_id
      pool_id = ctx.pool.id
      key_id = ctx.key.id
      gateway_id = ctx.gateway.id
      dispatch_run_id = queued.id

      assert %Run{
               node_run_id: ^run_id,
               node_id: ^pool_id,
               node_instance_id: ^run_id,
               access_key_id: ^key_id,
               gateway_id: ^gateway_id,
               dispatch_run_id: ^dispatch_run_id,
               state: "pending",
               forager_version: nil,
               contract_version: nil,
               registration_interval_seconds: nil,
               registration_answer_digest: nil,
               attached_at: nil,
               run_key_payload: nil,
               run_key_signature: nil,
               run_code_public_key: nil,
               projected_sequence: 1
             } = run

      assert run.registration_labels == %{
               "forge" => "forge.example.com",
               "repository" => "acme/shop",
               "repositories" => "acme/shop"
             }

      assert run.registration_about == %{
               "kind" => "explore-a-ticket",
               "subjects" => [%{"type" => "work_item", "ref" => work_item.public_id}]
             }

      assert run.registration_variables == %{
               "QORY_RUN_SYSTEM" => "forge.example.com",
               "QORY_RUN_REPOSITORIES" => "acme/shop"
             }

      assert run.registration_digest == :crypto.hash(:sha256, @body)

      # The run code: its SHA-256 kept, never the code; its expiry 15 minutes after the
      # claim, the attach window with it; the grant its run key is made from at the
      # code's redemption, bound to the gateway.
      assert run.run_code_sha256 != nil
      refute inspect(run, limit: :infinity) =~ claimed.run_code

      assert DateTime.diff(run.run_code_expires_at, run.run_key_issued_at) ==
               RunCode.ttl_seconds()

      assert run.attach_by == run.run_code_expires_at
      assert run.run_key_issued_at == DateTime.truncate(run.registered_at, :second) |> usec()

      {gateway_key, _seed} = ctx.gateway_key

      assert run.run_code_grant == %{
               "run_id" => run_id,
               "instance_id" => run_id,
               "node_id" => ctx.pool.public_id,
               "workspace" => ctx.scope.workspace.public_id,
               "gateway" => ctx.gateway.public_id,
               "gateway_url" => ctx.gateway.url,
               "gateway_public_keys" => [Apiary.Contract.Ed25519.encode(gateway_key.public_key)]
             }

      # The dispatch and the run of the queue stay claimed, the slot held; the run counts
      # by its slot alone.
      assert %Dispatch{handed_over_at: nil, slot_freed_at: nil, ended_at: nil} =
               dispatch!(claimed)

      assert queue_run!(queued).state == :claimed
      assert Slots.held(ctx.pool.id) == 1
      assert Nodes.instances_in_use(ctx.pool, Dispatches.now()) == 1
    end

    test "leaves the run's id refused at the run endpoint, under any key", ctx do
      {_work_item, queued} = queued!(ctx)
      _claimed = claimed!(ctx)

      %{access_key: node_key} = contract_key_fixture(ctx.scope, %{})

      body =
        Jason.encode!(%{
          "version" => 1,
          "run_id" => queued.run_id,
          "time" => DateTime.utc_now(:second) |> DateTime.to_iso8601()
        })

      {:ok, registration} = Registration.parse(Jason.decode!(body))

      for key <- [node_key, ctx.key] do
        assert Registration.register(key, registration, %{body: body, contract_version: 1}) ==
                 {:error, :run_id_used}
      end
    end

    test "has the explore input, from the rows Qory keeps", ctx do
      {work_item, _queued} = queued!(ctx, %{first_instruction: "Look at the cart first."})
      item = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      inputs = inputs(claimed!(ctx))

      assert inputs["version"] == 1
      assert inputs["work_item"]["id"] == work_item.public_id
      assert inputs["work_item"]["number"] == work_item.number
      assert inputs["run"] == %{"attempt" => 1}

      assert inputs["ticket"] == %{
               "external_ref" => work_item.external_ref,
               "url" => work_item.url,
               "title" => work_item.title,
               "body" => item.body,
               "filed_by" => %{"name" => "Avery Example", "kind" => "person"},
               "filed_at" => DateTime.to_iso8601(item.source_created_at),
               "collection" => work_item.collection_title
             }

      # Who took it in, by the local part of their address.
      [local | _] = String.split(ctx.scope.user.email, "@")
      assert inputs["instruction"]["text"] == "Look at the cart first."
      assert inputs["instruction"]["by"] == %{"name" => local}
      assert inputs["instruction"]["at"] =~ ~r/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/
      assert inputs["comments"] == []
      assert inputs["comments_omitted"] == 0

      # The answers, the proposal and the review comments are artifacts the run pulls.
      for key <- ~w(answers proposal changes facts solution),
          do: refute(Map.has_key?(inputs, key))

      assert inputs["target"] == %{
               "collection" => work_item.target_collection_external_ref,
               "address" => %{"system" => "forge.example.com", "path" => "acme/shop"}
             }

      assert inputs["domain"] == "software"
      # Qory Apiary's highlight colour, for a demo film's click rings.
      assert inputs["highlight"] == Apiary.Highlight.light()
    end

    test "of a target with no address: no labels, and no QORY_RUN_SYSTEM", ctx do
      {_work_item, queued} =
        queued!(ctx, %{
          target_collection_external_ref: "Q_support",
          target_system: nil,
          target_path: nil
        })

      claimed = claimed!(ctx)
      run = Repo.get!(Run, claimed.registered.id)

      assert run.registration_labels == %{}
      refute Map.has_key?(run.registration_variables || %{}, "QORY_RUN_SYSTEM")
      assert queue_run!(queued).state == :claimed
    end
  end

  describe "the run a claim gives the build registers" do
    # A claim gives a build only on an instance with a registry.
    @describetag needs: [:factory, :registry]

    test "is a run of its work item, with the build of the ref its collection names", ctx do
      {collection, queued} = build!(ctx)
      claimed = claimed!(ctx)

      assert claimed.run.id == queued.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, queued.id))
      assert claimed.documents.work_item != nil
      assert claimed.documents.domain == "software"

      run = Repo.get!(Run, claimed.registered.id)
      refute run.registration_about["kind"] == DispatchRun.prebuild()
      assert run.registration_labels["repository"] == collection.target_path
      assert run.registration_variables["QORY_RUN_SYSTEM"] == collection.target_system
      assert %{"environment_ref" => "env-1"} = sent(run, "build")
      assert "/build" in sent(run, "must_understand")
      assert queue_run!(queued).state == :claimed
    end

    test "is given the build with its collection's Backlog switch off, or with no items", ctx do
      {collection, queued} = build!(ctx)

      {1, _rows} =
        Repo.update_all(from(c in Apiary.Adapters.Collection, where: c.id == ^collection.id),
          set: [backlog: false, items: false]
        )

      assert %{registered: %Run{}, run: %DispatchRun{id: id}} = claimed!(ctx)
      assert id == queued.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
    end

    test "keeps the ref it was claimed for when its collection names a newer one", ctx do
      {collection, queued} = build!(ctx)
      claimed = claimed!(ctx)

      # The collection's ref changes after the claim: the claimed run keeps the ref it was
      # given.
      {1, _rows} =
        Repo.update_all(from(c in Apiary.Adapters.Collection, where: c.id == ^collection.id),
          set: [environment_ref: "env-2"]
        )

      assert :ok = dispatched(ctx.key, claimed)
      assert runs() == 1
      run = Repo.get!(Run, claimed.registered.id)
      assert run.dispatch_run_id == claimed.run.id
      assert %{"environment_ref" => "env-1"} = sent(run, "build")
      assert %DispatchRun{state: :handed_over, environment_ref: "env-1"} = queue_run!(queued)
    end

    test "whose lease lapsed waits again with its build, holds no run, and is given the build again",
         ctx do
      {collection, queued} = build!(ctx)
      claimed = claimed!(ctx)

      second =
        Repo.get_by!(DispatchRun, work_item_id: target_work_item!(ctx.scope, collection).id)

      lapse!(claimed)
      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}
      assert %Dispatch{stale_at: %DateTime{}} = dispatch!(claimed)
      assert queue_runs() == 0
      start_failed!(claimed, "lease_lapsed")

      # The run waits again with its build columns; waiting, it holds no other run.
      waiting = queue_run!(queued)
      assert %DispatchRun{state: :waiting, environment_ref: "env-1"} = waiting
      assert DispatchRun.builds?(waiting)

      default = DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

      refute Repo.exists?(
               from r in DispatchRun,
                 as: :run,
                 where: r.id == ^second.id,
                 where: exists(Apiary.Environments.held(default))
             )

      # The next claim takes it again, the oldest, and gives it the build again.
      later = claimed!(ctx)
      assert later.run.id == queued.id
      assert DispatchRun.builds?(queue_run!(queued))
      assert %{"environment_ref" => "env-1"} = sent(Repo.get!(Run, later.registered.id), "build")
    end
  end

  describe "a claim with no gateway, or that fails" do
    test "is no_gateway for each cause, and writes nothing", ctx do
      {_work_item, queued} = queued!(ctx)
      other_workspace = workspace_fixture(ctx.scope.organisation)
      elsewhere = gateway_fixture(%{ctx.scope | workspace: other_workspace})
      {gateway_key, _seed} = ctx.gateway_key

      causes = [
        {fn -> set_node!(ctx.pool, gateway_choice: :direct) end,
         fn -> set_node!(ctx.pool, gateway_choice: :default) end},
        {fn -> set_node!(ctx.gateway, default_gateway: false) end,
         fn -> set_node!(ctx.gateway, default_gateway: true) end},
        {fn -> set_node!(ctx.pool, gateway_choice: :named, gateway_id: elsewhere.id) end,
         fn -> set_node!(ctx.pool, gateway_choice: :default, gateway_id: nil) end},
        {fn ->
           Repo.update_all(from(k in AccessKey, where: k.id == ^gateway_key.id),
             set: [revoked_at: DateTime.utc_now()]
           )
         end,
         fn ->
           Repo.update_all(from(k in AccessKey, where: k.id == ^gateway_key.id),
             set: [revoked_at: nil]
           )
         end}
      ]

      for {break, mend} <- causes do
        break.()
        assert claim(ctx) == {:error, :no_gateway}
        assert queue_run!(queued).state == :waiting
        assert {dispatches(), runs()} == {0, 0}
        mend.()
      end

      assert %{registered: %Run{}} = claimed!(ctx)
    end

    test "a run that cannot be stored is unavailable, and nothing is written", ctx do
      {_work_item, queued} = queued!(ctx)

      # The queued run's record set to another run id, and a row of the run's id in the
      # workspace already, which no product path writes: the registered run cannot be
      # stored.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^queued.id),
          set: [node_run_id: Ecto.UUID.generate()]
        )

      in_the_way =
        Repo.insert!(%Run{
          number:
            Apiary.RunEventsFixtures.next_run_number(
              ctx.scope.organisation.id,
              ctx.scope.workspace.id
            ),
          organisation_id: ctx.scope.organisation.id,
          workspace_id: ctx.scope.workspace.id,
          node_run_id: queued.run_id,
          state: "pending"
        })

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert claim(ctx) == {:error, :unavailable}
        end)

      assert log =~ "a claim could not be made: Ecto.ConstraintError"
      refute log =~ queued.run_id
      assert runs() == 1
      assert dispatches() == 0
      assert queue_run!(queued).state == :waiting
      assert Slots.held(ctx.pool.id) == 0

      Repo.delete!(in_the_way)
      assert %{registered: %Run{}} = claimed!(ctx)
    end

    test "a run whose record is missing is unavailable, and nothing is written", ctx do
      {_work_item, queued} = queued!(ctx)

      # The record its queueing wrote, deleted, which no product path does while the run
      # waits: the registration finds no record to update, and the claim makes none.
      {1, _rows} = Repo.delete_all(from r in Run, where: r.dispatch_run_id == ^queued.id)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert claim(ctx) == {:error, :unavailable}
        end)

      assert log =~ "a claim could not be made: Ecto.NoResultsError"
      refute Repo.exists?(from r in Run, where: r.dispatch_run_id == ^queued.id)
      assert runs() == 0
      assert dispatches() == 0
      assert queue_run!(queued).state == :waiting
      assert Slots.held(ctx.pool.id) == 0
    end
  end

  describe "the refusals of dispatched, in their order" do
    test "an id not of a dispatch's shape, an unknown one and another pool's are one answer, forbidden",
         ctx do
      queued!(ctx)
      claimed = claimed!(ctx)
      %{access_key: other} = enrolled_key_fixture(ctx.scope, pool_fixture(ctx.scope))

      for {key, id} <- [
            {ctx.key, "dp_0000000000000000"},
            {ctx.key, "not a dispatch"},
            {ctx.key, nil},
            {ctx.key, String.upcase(claimed.dispatch.public_id)},
            {other, claimed.dispatch.public_id}
          ] do
        assert dispatched(key, id) == {:error, :forbidden}
      end

      # Another organisation's pool.
      %{scope: elsewhere} = sign_up_fixture()
      %{key: elsewhere_key} = handover_place_fixture(elsewhere)
      assert dispatched(elsewhere_key, claimed) == {:error, :forbidden}

      assert %Dispatch{handed_over_at: nil, dispatched_at: nil} = dispatch!(claimed)
    end

    test "a key that is no longer a pool's verified key is unauthorized", ctx do
      queued!(ctx)
      claimed = claimed!(ctx)

      %{access_key: node_key} = contract_key_fixture(ctx.scope, %{})
      assert dispatched(node_key, claimed) == {:error, :unauthorized}

      {1, _rows} =
        Repo.update_all(from(k in AccessKey, where: k.id == ^ctx.key.id),
          set: [revoked_at: DateTime.utc_now()]
        )

      assert dispatched(ctx.key, claimed) == {:error, :unauthorized}
      assert %Dispatch{handed_over_at: nil, dispatched_at: nil} = dispatch!(claimed)
    end

    test "a dispatch that ended is gone, before lease_expired, its registered run cancelled",
         ctx do
      {work_item, _queued} = queued!(ctx)
      claimed = claimed!(ctx)

      {:ok, _changed} =
        Repo.transact(fn -> Dispatches.cancel_for_close([work_item.id], Dispatches.now()) end)

      number = claimed.registered.number

      assert %Run{state: "cancelled", reason: "closed", number: ^number} =
               Repo.get!(Run, claimed.registered.id)

      lapse!(claimed)
      assert dispatched(ctx.key, claimed) == {:error, :gone}
    end

    test "a dispatch of a run that ended after its handover is gone", ctx do
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)
      assert dispatched(ctx.key, claimed) == :ok

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id),
          set: [state: :ended, end_cause: :run_ended]
        )

      assert dispatched(ctx.key, claimed) == {:error, :gone}
    end

    test "a lease lapsed and not yet swept lapses first, committed: lease_expired, the run waits again",
         ctx do
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)
      lapse!(claimed)

      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}

      # The lapse freed the slot; the late dispatched shows that a machine was started, so
      # the stale dispatch takes it back until its machine is gone.
      assert %Dispatch{stale_at: %DateTime{}, slot_freed_at: nil, dispatched_at: nil} =
               dispatch!(claimed)

      assert queue_run!(queued).state == :waiting
      assert Slots.held(ctx.pool.id) == 1
      assert queue_runs() == 0
      failed = start_failed!(claimed, "lease_lapsed")
      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}

      # A later claim registers the run anew, with another code, under the run of the
      # queue's run id; the stale dispatch stays lease_expired, and the failed run stays
      # failed.
      later = claimed!(ctx)
      assert later.run_code != claimed.run_code
      assert later.registered.id != claimed.registered.id
      assert later.registered.node_run_id == claimed.registered.node_run_id
      assert later.registered.dispatch_run_id == queued.id
      assert dispatched(ctx.key, later) == :ok
      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}
      assert Repo.get!(Run, failed.id).state == "failed"
      assert runs() == 2
    end
  end

  describe "the first dispatched" do
    test "broadcasts the run its claim registered as changed, and a later one does not",
         ctx do
      _queued = queued!(ctx)
      %{registered: %Run{id: id} = run} = claimed = claimed!(ctx)
      Phoenix.PubSub.subscribe(Apiary.PubSub, Apiary.Runs.topic(run.workspace_id, id))

      assert dispatched(ctx.key, claimed) == :ok
      assert_received {:run_changed, %Run{id: ^id}}

      assert dispatched(ctx.key, claimed) == :ok
      refute_received {:run_changed, %Run{}}
    end
  end

  # The target of `work_item`, with `paths` its runs also read, each a collection of the
  # target's adapter, saved as an owner saves them.
  defp further!(ctx, work_item, paths) do
    :ok =
      Apiary.Runs.Target.insert_new(ctx.scope.organisation.id, ctx.scope.workspace.id, [
        WorkItem.target(work_item)
      ])

    target =
      ctx.scope
      |> Apiary.Targets.get("forge.example.com", "acme/shop")
      |> further_collections_fixture(String.split(paths, "\n", trim: true))

    scope = %{ctx.scope | workspace: Repo.reload!(ctx.scope.workspace)}
    {:ok, target} = Apiary.Targets.set_further_repositories(scope, target, paths)
    target
  end

  describe "the further repositories of the run's target" do
    test "follow its repository in QORY_RUN_REPOSITORIES, in the order saved", ctx do
      {work_item, _queued} = queued!(ctx)
      further!(ctx, work_item, "acme/docs\nacme/tools")

      run = Repo.get!(Run, claimed!(ctx).registered.id)

      assert run.registration_variables == %{
               "QORY_RUN_SYSTEM" => "forge.example.com",
               "QORY_RUN_REPOSITORIES" => "acme/shop,acme/docs,acme/tools"
             }

      assert run.registration_labels == %{
               "forge" => "forge.example.com",
               "repository" => "acme/shop",
               "repositories" => "acme/shop,acme/docs,acme/tools"
             }

      # The documents list them to read, in that order.
      refs =
        for path <- ~w(acme/docs acme/tools) do
          Repo.one!(
            from c in Apiary.Adapters.Collection,
              where: c.target_path == ^path,
              select: c.target_collection_external_ref
          )
        end

      documents = Jason.decode!(run.run_documents)

      assert documents["read_targets"] ==
               for(
                 {ref, path} <- Enum.zip(refs, ~w(acme/docs acme/tools)),
                 do: %{
                   "collection" => ref,
                   "address" => %{"system" => "forge.example.com", "path" => path}
                 }
               )

      assert ApiaryWeb.Contract.DocumentsCheck.check(documents) == :ok
    end

    test "an empty saved list gives the repositories label its repository alone", ctx do
      {work_item, _queued} = queued!(ctx)
      further!(ctx, work_item, "")

      assert Repo.get!(Run, claimed!(ctx).registered.id).registration_labels == %{
               "forge" => "forge.example.com",
               "repository" => "acme/shop",
               "repositories" => "acme/shop"
             }
    end

    test "a saved list that breaks the rules now ends the run variables_invalid at the claim",
         ctx do
      {work_item, queued} = queued!(ctx)
      target = further!(ctx, work_item, "acme/docs")

      {1, _rows} =
        Repo.update_all(from(t in Apiary.Runs.Target, where: t.id == ^target.id),
          set: [further_repositories: ["other/docs"]]
        )

      assert claim(ctx) == {:ok, :none}
      ended!(ctx, queued, :variables_invalid)
    end

    test "a saved path whose collection ended ends the run variables_invalid at the claim",
         ctx do
      {work_item, queued} = queued!(ctx)
      target = further!(ctx, work_item, "acme/docs")

      {1, _rows} =
        Repo.update_all(
          from(c in Apiary.Adapters.Collection,
            where: c.adapter_id == ^target.adapter_id and c.target_path == "acme/docs"
          ),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      assert claim(ctx) == {:ok, :none}
      ended!(ctx, queued, :variables_invalid)
    end
  end

  describe "the harness at the claim" do
    @repository "https://code.example.com/acme/harness"

    # A run whose harness walk resolved `git` on `ref`, its pin at the commit the walk at
    # the queue read. The run has no process version, as with the feature
    # `workflow_model` off (`on_trial!/3` puts it on one).
    defp walked!(ctx, git, ref, at, changes \\ []) do
      {_work_item, queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id),
          set: [process_version_id: nil]
        )

      walk_resolved!(
        queued,
        [
          origin: :setting,
          workflow: "explore-a-ticket",
          document: %{"extends" => %{"git" => git, "ref" => ref, "stack" => "software"}},
          pins: [%{"git" => git, "ref" => ref, "at" => at}]
        ] ++ changes
      )

      queued
    end

    # The info/refs requests the test's stub answered for the Qory harness's repository.
    defp ref_reads do
      path = URI.parse(Qory.git()).path <> "/info/refs"

      Stream.repeatedly(fn ->
        receive do
          {:git_request, "GET", _host, ^path, _headers} -> :read
          {:git_request, _method, _host, _path, _headers} -> :other
        after
          0 -> nil
        end
      end)
      |> Enum.take_while(& &1)
      |> Enum.count(&(&1 == :read))
    end

    # A host that answers every request with `status`.
    defp answer!(status),
      do: PublicGitServer.serve(%{}, answer: fn conn -> Plug.Conn.send_resp(conn, status, "") end)

    defp walk!(%DispatchRun{id: id}), do: Repo.get_by!(RunHarness, dispatch_run_id: id)

    test "the Qory harness is at the commit its branch is at when the claim reads it, which the walk's pin records",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      # main moved after the walk at the queue read it.
      newer = QoryHarnessFixture.serve!(QoryHarnessFixture.explore_named("Discover"))

      claimed = claimed!(ctx)

      assert claimed.documents.harness.harness == %{
               "extends" => %{"git" => Qory.git(), "ref" => newer.commit, "stack" => "software"}
             }

      assert walk!(queued).pins == [%{"git" => Qory.git(), "ref" => "main", "at" => newer.commit}]

      # The walk keeps the version the settings chose.
      assert walk!(queued).document["extends"]["ref"] == "main"
    end

    @tag needs: :workflow_model
    test "where main moved, the claim first saves its process, with the switch Keep the process at the latest on",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      newer = QoryHarnessFixture.serve!(QoryHarnessFixture.explore_named("Discover"))

      assert claimed!(ctx).run.id == queued.id
      assert Qory.head("main") == newer.commit
      current = Apiary.Processes.current(ctx.scope.workspace)
      assert current.template["commit"] == newer.commit
      assert [%{"name" => "Discover"} | _stages] = current.document["stages"]
    end

    test "the Qory harness at a tag is at the tag's commit", ctx do
      tagged = QoryHarnessFixture.serve!(QoryHarnessFixture.files(), tags: ["v1.0.0"])
      queued = walked!(ctx, Qory.git(), "v1.0.0", tagged.commit, ref_kind: :tag)

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == tagged.commit
      assert [%{"at" => at}] = walk!(queued).pins
      assert at == tagged.commit
    end

    test "a walk's ref kind is a branch, a tag or a commit, or none", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      id = Ecto.UUID.dump!(walk!(queued).id)

      for kind <- [nil, "branch", "tag", "commit"] do
        assert {:ok, %{num_rows: 1}} =
                 Repo.query("UPDATE run_harnesses SET ref_kind = $1 WHERE id = $2", [kind, id])
      end

      assert_raise Postgrex.Error, ~r/run_harnesses_ref_kind_check/, fn ->
        Repo.query!("UPDATE run_harnesses SET ref_kind = 'latest' WHERE id = $1", [id])
      end
    end

    test "a test work item's built-in harness is at the commit of qory's main", ctx do
      {:ok, work_item} = WorkItems.take_in_test(ctx.scope, "Hello! Where are you running?")
      [queued] = Repo.all(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
      git = Builtin.document()["extends"]["git"]

      assert claimed!(ctx).documents.harness.harness == %{
               "extends" => %{
                 "git" => git,
                 "ref" => QoryHarnessFixture.builtin_commit(),
                 "path" => "examples/hello"
               }
             }

      assert walk!(queued).pins == [
               %{"git" => git, "ref" => "main", "at" => QoryHarnessFixture.builtin_commit()}
             ]
    end

    test "a branch the built-in harness's repository does not have ends the run, marked built-in",
         ctx do
      {:ok, work_item} = WorkItems.take_in_test(ctx.scope, "Hello! Where are you running?")
      [queued] = Repo.all(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
      walk = walk!(queued)
      git = Builtin.git()

      walk
      |> Ecto.Changeset.change(
        document: put_in(walk.document, ["extends", "ref"], "gone"),
        pins: [%{"git" => git, "ref" => "gone", "at" => "gone"}]
      )
      |> Repo.update!()

      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{end_cause: :harness_unresolved, end_detail: "ref_missing"} =
               queue_run!(queued)

      assert %RunHarness{
               failure: "ref_missing",
               failure_rule: %{
                 "rule" => "claim",
                 "values" => %{"url" => ^git, "ref" => "gone", "builtin" => true}
               }
             } = walk!(queued)
    end

    test "a ref the Qory harness does not have ends the run harness_unresolved, ref_missing",
         ctx do
      queued = walked!(ctx, Qory.git(), "gone", QoryHarnessFixture.commit())

      log = ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{
               state: :ended,
               end_cause: :harness_unresolved,
               end_detail: "ref_missing",
               result_outcome: :error
             } = queue_run!(queued)

      assert [%Dispatch{end_cause: :harness_unresolved, ended_at: %DateTime{}}] =
               Repo.all(from d in Dispatch, where: d.dispatch_run_id == ^queued.id)

      assert %RunHarness{
               state: :failed,
               origin: nil,
               document: nil,
               failure: "ref_missing",
               failed_source: "https://github.com/qoryai/harness",
               failure_rule: %{
                 "rule" => "claim",
                 "values" => %{"url" => "https://github.com/qoryai/harness", "ref" => "gone"}
               }
             } = walk!(queued)

      assert Slots.held(ctx.pool.id) == 0
      assert runs() == 0
      assert log =~ "end_cause=harness_unresolved failure=ref_missing"
    end

    test "a read that meets the host's limit leaves the run queued, and records the time once",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(429)

      assert claim(ctx) == {:ok, :none}
      assert %DispatchRun{state: :waiting} = queue_run!(queued)
      assert %RunHarness{state: :resolved, read_failed_at: %DateTime{} = first} = walk!(queued)

      assert claim(ctx) == {:ok, :none}
      assert %DispatchRun{state: :waiting} = queue_run!(queued)
      assert walk!(queued).read_failed_at == first
      assert runs() == 0
    end

    test "a read that still fails 10 minutes after the first ends the run harness_unresolved, harness_unreadable",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(429)
      assert claim(ctx) == {:ok, :none}

      walk!(queued)
      |> Ecto.Changeset.change(read_failed_at: DateTime.add(Dispatches.now(), -601))
      |> Ecto.Changeset.force_change(:updated_at, DateTime.add(Dispatches.now(), -31))
      |> Repo.update!()

      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{end_cause: :harness_unresolved, end_detail: "harness_unreadable"} =
               queue_run!(queued)

      assert %RunHarness{
               state: :failed,
               failure: "harness_unreadable",
               failure_rule: %{
                 "rule" => "claim",
                 "values" => %{
                   "url" => "https://github.com/qoryai/harness",
                   "ref" => "main",
                   "cause" => %{"cause" => "rate_limited"},
                   "host" => "github.com",
                   "port" => 443
                 }
               }
             } = walk!(queued)

      assert runs() == 0
    end

    test "a read that met a server error leaves the run queued", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(500)

      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
      assert %DispatchRun{state: :waiting} = queue_run!(queued)
      assert %RunHarness{state: :resolved, read_failed_at: %DateTime{}} = walk!(queued)
    end

    test "a read that met another 5xx status ends the run at once", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(501)

      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{end_cause: :harness_unresolved, end_detail: "harness_unreadable"} =
               queue_run!(queued)

      assert %RunHarness{failure_rule: %{"values" => %{"cause" => %{"cause" => "failed"}}}} =
               walk!(queued)
    end

    test "a read that succeeds clears the first failure, so a later failure waits again",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(429)
      assert claim(ctx) == {:ok, :none}

      # The failure was an hour before; the next read succeeds, and the claim takes the run.
      walk!(queued)
      |> Ecto.Changeset.change(read_failed_at: DateTime.add(Dispatches.now(), -3600))
      |> Ecto.Changeset.force_change(:updated_at, DateTime.add(Dispatches.now(), -3600))
      |> Repo.update!()

      QoryHarnessFixture.serve!()
      claimed = claimed!(ctx)
      assert walk!(queued).read_failed_at == nil

      # The pool's starter releases the run, and a read a minute later times out.
      assert Dispatches.release(ctx.key, claimed.dispatch.public_id, %{reason: "No machine."}) ==
               :ok

      assert queue_run!(queued).state == :waiting

      walk!(queued)
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.force_change(:updated_at, DateTime.add(Dispatches.now(), -60))
      |> Repo.update!()

      answer!(504)
      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{state: :waiting} = queue_run!(queued)
      assert %RunHarness{read_failed_at: %DateTime{} = failed_at} = walk!(queued)
      assert DateTime.diff(Dispatches.now(), failed_at) < 60
    end

    test "a claim does not read again, for 30 seconds, an address and ref whose runs all failed",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(429)
      assert claim(ctx) == {:ok, :none}
      assert ref_reads() == 1

      assert claim(ctx) == {:ok, :none}
      assert ref_reads() == 0
      assert %DispatchRun{state: :waiting} = queue_run!(queued)

      # A run of the same address and ref with no failed read: the claim reads it again.
      other = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      assert claim(ctx) == {:ok, :none}
      assert ref_reads() == 1
      assert %DispatchRun{state: :waiting} = queue_run!(other)

      # 31 seconds after the last failure.
      for run <- [queued, other] do
        walk!(run)
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.force_change(:updated_at, DateTime.add(Dispatches.now(), -31))
        |> Repo.update!()
      end

      assert claim(ctx) == {:ok, :none}
      assert ref_reads() == 1
    end

    test "a claim of a pool at its limit reads no harness", ctx do
      set_node!(ctx.pool, instance_limit: 1)
      at = String.duplicate("ab", 20)
      walked!(ctx, @repository, at, at)
      assert claimed!(ctx)

      walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      QoryHarnessFixture.serve!()

      assert claim(ctx) == {:ok, :none}
      assert ref_reads() == 0
    end

    test "a read that fails for another cause ends the run at once", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      answer!(404)

      ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{end_cause: :harness_unresolved, end_detail: "harness_unreadable"} =
               queue_run!(queued)

      assert %RunHarness{failure_rule: %{"values" => %{"cause" => %{"cause" => "not_found"}}}} =
               walk!(queued)
    end

    test "a run whose read waits is passed, and the claim takes the next run", ctx do
      waiting = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      at = String.duplicate("ab", 20)
      next = walked!(ctx, @repository, at, at)
      answer!(429)

      assert claimed!(ctx).run.id == next.id
      assert %DispatchRun{state: :waiting} = queue_run!(waiting)
    end

    # The repo's event of each query runs in the process that sent the query: there,
    # `Repo.in_transaction?/0` is whether the query ran in a transaction.
    test "the claim reads the harness before its transaction, never inside it", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      PublicGitServer.serve(%{})
      handler = "claim-walks-#{System.unique_integer()}"
      test = self()

      # The read of the waiting runs' walks, the one query that joins the runs to their walks.
      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == test and meta.source == "dispatch_runs" and
               meta.query =~ ~s(INNER JOIN "run_harnesses"),
             do: send(test, {:walks_read, Repo.in_transaction?()})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert claimed!(ctx).run.id == queued.id
      assert ref_reads() == 1
      assert_received {:walks_read, false}
      refute_received {:walks_read, true}
    end

    test "the claim reads each address and ref once, for every run that has them", ctx do
      first = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      second = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      PublicGitServer.serve(%{})

      assert claimed!(ctx).run.id == first.id
      assert ref_reads() == 1

      assert claimed!(ctx).run.id == second.id
      assert ref_reads() == 1
    end

    test "the Qory harness at a full commit id is sent at that commit, with no read", ctx do
      commit = QoryHarnessFixture.commit()
      queued = walked!(ctx, Qory.git(), commit, commit)
      PublicGitServer.serve(%{}, answer: fn _conn -> flunk("no read at the claim") end)

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == commit
      assert walk!(queued).pins == [%{"git" => Qory.git(), "ref" => commit, "at" => commit}]
    end

    # A harness repository at `@repository`, public, with the fixture's files on main.
    defp repository! do
      repository = PublicGitServer.repository!(QoryHarnessFixture.files())
      PublicGitServer.serve(%{@repository => repository.dir})
      repository
    end

    test "a harness repository on a branch is sent at the walk's pin, where the branch is still there",
         ctx do
      %{commit: at} = repository!()
      queued = walked!(ctx, @repository, "main", at, ref_kind: :branch)

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == at
      assert walk!(queued).pins == [%{"git" => @repository, "ref" => "main", "at" => at}]
      assert walk!(queued).document["extends"]["ref"] == "main"
    end

    test "a harness repository whose branch moved since the walk is walked again, and the run waits",
         ctx do
      repository = repository!()
      queued = walked!(ctx, @repository, "main", repository.commit, ref_kind: :branch)
      PublicGitServer.commit!(repository.dir, %{"NOTES.md" => "A later commit.\n"})

      assert Dispatches.claim(ctx.key, Dispatches.now()) == {:ok, :none}
      assert %RunHarness{state: :pending} = walk!(queued)
      assert %DispatchRun{state: :waiting} = queue_run!(queued)
    end

    test "a harness repository that cannot be read is sent at the pin of a walk of the last 10 minutes, and walked again after older ones",
         ctx do
      %{commit: at} = repository!()
      recent = walked!(ctx, @repository, "main", at, ref_kind: :branch)
      older = walked!(ctx, @repository, "main", at, ref_kind: :branch)
      now = Dispatches.now()
      walked_at = DateTime.add(now, -20, :minute)

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^older.id),
        set: [inserted_at: walked_at]
      )

      PublicGitServer.serve(%{}, answer: &Plug.Conn.send_resp(&1, 503, ""))

      assert {:ok, %{run: run, documents: documents}} = Dispatches.claim(ctx.key, now)
      assert {run.id, documents.harness.harness["extends"]["ref"]} == {recent.id, at}

      assert Dispatches.claim(ctx.key, now) == {:ok, :none}
      assert %RunHarness{state: :resolved, inserted_at: ^walked_at} = walk!(older)

      assert Dispatches.claim(ctx.key, DateTime.add(now, 11, :minute)) == {:ok, :none}
      assert %RunHarness{state: :pending} = walk!(older)
    end

    test "a harness repository whose read always fails is walked again once, then sent at that walk's pin",
         ctx do
      %{commit: at} = repository!()
      queued = walked!(ctx, @repository, "gone", at, ref_kind: :branch)
      now = Dispatches.now()

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
        set: [inserted_at: DateTime.add(now, -20, :minute)]
      )

      # The repository has no branch `gone`.
      assert Dispatches.claim(ctx.key, now) == {:ok, :none}
      assert %RunHarness{state: :pending} = walk!(queued)

      walk_resolved!(queued,
        origin: :setting,
        document: %{"extends" => %{"git" => @repository, "ref" => "gone", "stack" => "software"}},
        pins: [%{"git" => @repository, "ref" => "gone", "at" => at}]
      )

      assert {:ok, %{run: run}} = Dispatches.claim(ctx.key, now)
      assert run.id == queued.id
    end

    test "a harness repository at a commit is sent at that commit", ctx do
      git = "https://code.example.com/acme/harness"
      commit = String.duplicate("cd", 20)
      walked!(ctx, git, commit, commit)
      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == commit
    end

    test "a harness repository whose pin is no commit is sent as the walk resolved it", ctx do
      walked!(ctx, @repository, "main", "main", ref_kind: :tag)
      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == "main"
    end

    # `run` on a trial of the workspace of `ctx` with the harness record `template` (nil
    # for a trial of edits), written directly.
    defp on_trial!(ctx, run, template) do
      workspace = ctx.scope.workspace
      v1 = Apiary.Processes.current(workspace)

      trial =
        Repo.insert!(%Apiary.Processes.Version{
          organisation_id: workspace.organisation_id,
          workspace_id: workspace.id,
          public_id: Apiary.PublicId.generate("pv"),
          number: 2,
          status: :trial,
          document: v1.document,
          template: template,
          based_on_id: v1.id
        })

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
          set: [process_version_id: trial.id]
        )
    end

    test "a run of a trial saved from the harness composes the trial's commit, with no read",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      commit = String.duplicate("ab", 20)
      on_trial!(ctx, queued, %{"source" => "qory", "git" => Qory.git(), "commit" => commit})
      PublicGitServer.serve(%{}, answer: fn _conn -> flunk("no read at the claim") end)

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == commit
      assert walk!(queued).pins == [%{"git" => Qory.git(), "ref" => "main", "at" => commit}]
      assert walk!(queued).document["extends"]["ref"] == "main"
    end

    test "a run of a trial of edits composes the newest commit", ctx do
      queued = walked!(ctx, Qory.git(), "main", String.duplicate("ab", 20))
      on_trial!(ctx, queued, nil)

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] ==
               QoryHarnessFixture.commit()
    end

    test "a run of a trial of the Qory harness at another address is read", ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())

      on_trial!(ctx, queued, %{
        "source" => "qory",
        "git" => "https://code.example.com/acme/old-harness",
        "commit" => String.duplicate("ab", 20)
      })

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] ==
               QoryHarnessFixture.commit()
    end

    test "a run of a trial of a harness repository on a branch composes the trial's commit",
         ctx do
      queued = walked!(ctx, @repository, "main", String.duplicate("cd", 20), ref_kind: :branch)
      commit = String.duplicate("ef", 20)

      on_trial!(ctx, queued, %{"source" => "repository", "git" => @repository, "commit" => commit})

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == commit
      assert walk!(queued).pins == [%{"git" => @repository, "ref" => "main", "at" => commit}]
    end

    test "a run of a trial of another harness composes the newest commit", ctx do
      %{commit: at} = repository!()
      queued = walked!(ctx, @repository, "main", at, ref_kind: :branch)

      on_trial!(ctx, queued, %{
        "source" => "qory",
        "git" => Qory.git(),
        "commit" => String.duplicate("ef", 20)
      })

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == at
    end

    test "a run of a trial on a tag of the Qory harness composes the tag's commit",
         ctx do
      tagged = QoryHarnessFixture.serve!(QoryHarnessFixture.files(), tags: ["v1.0.0"])
      queued = walked!(ctx, Qory.git(), "v1.0.0", tagged.commit, ref_kind: :tag)

      on_trial!(ctx, queued, %{
        "source" => "qory",
        "git" => Qory.git(),
        "commit" => String.duplicate("ef", 20)
      })

      assert claimed!(ctx).documents.harness.harness["extends"]["ref"] == tagged.commit
    end

    test "a run at another step with the column NULL is read and claimed at its first claim, with no files kept",
         ctx do
      queued = walked!(ctx, Qory.git(), "main", QoryHarnessFixture.commit())
      PublicGitServer.serve(%{})

      # Queued before the first read of the Qory harness, with the column NULL: the claim
      # reads the harness once, and keeps no files.
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id),
          set: [explore: nil, step: "build", workflow: "explore-a-ticket"]
        )

      {_count, _rows} = Repo.delete_all("qory_harness_heads")
      {_count, _rows} = Repo.delete_all("qory_harness_files")

      assert claimed!(ctx).run.id == queued.id
      assert ref_reads() == 1
    end
  end

  describe "a run the claim cannot form" do
    test "with run variables that break their rules ends variables_invalid", ctx do
      {work_item, queued} = queued!(ctx, %{target_path: "acme/shop/web"})

      log = ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
      ended!(ctx, queued, :variables_invalid)

      # One line in the instance's log, with the run, the variable and its rule.
      assert [line] =
               log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=variables_invalid"))

      assert line =~ "[warning]"
      assert line =~ "run_id=#{queued.run_id} work_item=#{work_item.public_id}"
      assert line =~ "variable=QORY_RUN_REPOSITORIES rule=repositories_invalid"
      assert line =~ "target_path=acme/shop/web"
    end

    test "of a stage after Explore whose software work item has no target ends inputs_invalid",
         ctx do
      {work_item, queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      # A run of Explore reads the workspace's destinations and needs no target. The run
      # runs in the target it was queued with: it has none either.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [explore: false, target_id: nil]
        )

      log = ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
      ended!(ctx, queued, :inputs_invalid)
      assert inputs_line(log, queued, work_item) =~ "input=target rule=required"
    end

    test "whose work item's ticket is gone ends ticket_gone", ctx do
      {work_item, queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [item_id: nil])

      assert claim(ctx) == {:ok, :none}
      ended!(ctx, queued, :ticket_gone)
    end

    @tag needs: [:factory, :workflow_model]
    test "with the workflow model, escalates its work item's stage run_stopped", ctx do
      {work_item, _queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [item_id: nil])

      :ok = Apiary.Stages.subscribe(work_item)
      assert claim(ctx) == {:ok, :none}

      assert %WorkItem{stage_state: :escalated} =
               Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

      assert %Apiary.Stages.Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" =>
                     "The stage did not start, because the work item's ticket is no longer in Qory Apiary.",
                   "action" => "run_again",
                   "fix" => "Close the work item, or take the ticket in again."
                 }
               ]
             } = Repo.get_by!(Apiary.Stages.Escalation, work_item_id: work_item.id)

      public_id = work_item.public_id
      assert_receive {:stage_changed, ^public_id}
    end

    test "whose input breaks the contract's rules ends inputs_invalid", ctx do
      {work_item, queued} = queued!(ctx)

      # Written to the row, past the changeset that now refuses it: one stored before then.
      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [first_instruction: "Look \e[31mhere\e[0m."]
        )

      log = ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
      ended!(ctx, queued, :inputs_invalid)

      # The line has the input and the rule, and nothing of the text.
      line = inputs_line(log, queued, work_item)
      assert line =~ "input=instruction rule=character"
      refute line =~ "here"
    end

    test "ends a stale dispatch of it run_ended", ctx do
      {work_item, queued} = queued!(ctx)
      stale = claimed!(ctx)
      lapse!(stale)
      assert dispatched(ctx.key, stale) == {:error, :lease_expired}

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [item_id: nil])

      assert claim(ctx) == {:ok, :none}
      assert %DispatchRun{state: :ended, end_cause: :ticket_gone} = queue_run!(queued)
      assert %Dispatch{end_cause: :run_ended} = dispatch!(stale)

      # The late dispatched took the slot back: it stays held past the end, until the
      # machine is gone.
      assert Slots.held(ctx.pool.id) == 1
      :ok = Dispatches.report_machine_end(ctx.key, stale.dispatch.public_id, %{state: :gone})
      assert Slots.held(ctx.pool.id) == 0
      assert queue_runs() == 0
      start_failed!(stale, "lease_lapsed")
    end

    test "is ended, and the claim takes the next waiting run", ctx do
      {_work_item, broken} = queued!(ctx, %{target_path: "acme/shop/web"})
      {_work_item, next} = queued!(ctx)

      claimed = claimed!(ctx)
      assert claimed.run.id == next.id
      assert %DispatchRun{state: :ended, end_cause: :variables_invalid} = queue_run!(broken)
      assert runs() == 1
    end
  end

  describe "the run a claim registers in a workspace of the example domain" do
    test "has the domain's target labels, and no run variables", ctx do
      with_domain(ctx.scope, "example")

      {work_item, _queued} =
        queued!(ctx, %{target_system: "ads.example.com", target_path: "accounts/1234/-a"})

      claimed = claimed!(ctx)

      assert claimed.documents.target == %{
               adapter_id: work_item.adapter_id,
               collection_external_ref: "accounts/1234/-a",
               system: "ads.example.com",
               path: "accounts/1234/-a"
             }

      run = Repo.get!(Run, claimed.registered.id)

      assert run.registration_labels == %{
               "platform" => "ads.example.com",
               "account" => "accounts/1234/-a"
             }

      assert run.registration_variables == nil
    end

    test "has the domain's label for a run's paths, the target's first, whatever variables it gives",
         ctx do
      with_domain(ctx.scope, "example")
      Apiary.Lingo.Domain.Example.put_paths_label("accounts")

      {work_item, _queued} =
        queued!(ctx, %{target_system: "forge.example.com", target_path: "acme/shop"})

      # Paths that the software domain's rules refuse: of no owner, and of another one.
      further!(ctx, work_item, "support\nother/billing/2026")

      run = Repo.get!(Run, claimed!(ctx).registered.id)

      assert run.registration_labels == %{
               "platform" => "forge.example.com",
               "account" => "acme/shop",
               "accounts" => "acme/shop,support,other/billing/2026"
             }

      assert run.registration_variables == nil
    end

    test "of a work item whose target has no address: the claim has its target", ctx do
      with_domain(ctx.scope, "example")

      {work_item, queued} =
        queued!(ctx, %{
          target_collection_external_ref: "Q_support",
          target_system: nil,
          target_path: nil
        })

      claimed = claimed!(ctx)
      assert {claimed.run.id, claimed.work_item.id} == {queued.id, work_item.id}

      assert claimed.documents.target == %{
               adapter_id: work_item.adapter_id,
               collection_external_ref: "Q_support",
               system: nil,
               path: nil
             }

      # The workspace type sets the place the run writes, in the target's collection.
      assert claimed.documents.write_place == %{
               collection: "Q_support",
               kind: "draft_reply",
               ref: "drafts/" <> work_item.place_name
             }

      # The documents and the input write the target without an address member.
      documents = claimed.documents |> DispatchAnswer.documents() |> Jason.encode!()
      assert Jason.decode!(documents)["target"] == %{"collection" => "Q_support"}

      assert Jason.decode!(documents)["write_place"] == %{
               "collection" => "Q_support",
               "kind" => "draft_reply",
               "ref" => "drafts/" <> work_item.place_name
             }

      assert "/write_place" in Jason.decode!(documents)["must_understand"]

      # A run has the trigger its queue recorded, and no take_in: a member's has no
      # started_by, an event's has its kind, and another process's result's its run.
      started = fn trigger, started_by ->
        run = %{claimed.documents.dispatch_run | explore: false}

        documents =
          DispatchAnswer.documents(%{
            claimed.documents
            | dispatch_run: %{run | trigger: trigger, started_by: started_by}
          })

        {documents["trigger"], documents["started_by"]}
      end

      assert started.(:member, nil) == {"member", nil}
      assert started.(nil, nil) == {nil, nil}

      assert started.(:event, %{"event" => "change.checks_failed"}) ==
               {"event", Jason.OrderedObject.new([{"event", "change.checks_failed"}])}

      run_id = Ecto.UUID.generate()

      assert started.(:process, %{"run" => run_id, "process" => "pr_7whv0xsbsg"}) ==
               {"process",
                Jason.OrderedObject.new([{"run", run_id}, {"process", "pr_7whv0xsbsg"}])}

      assert inputs(claimed)["target"] == %{"collection" => "Q_support"}

      assert queue_run!(queued).state == :claimed
    end

    test "of a run in another target than its work item's: the run's target and write place",
         ctx do
      with_domain(ctx.scope, "example")

      {work_item, queued} =
        queued!(ctx, %{
          target_collection_external_ref: "Q_support",
          target_system: nil,
          target_path: nil
        })

      # A confirmed work item has its targets in rows and none in its old columns; a stage
      # run after Explore runs in one of them.
      [support_id, billing_id] =
        for collection <- ["Q_support", "Q_billing"] do
          Target.id_of(work_item.organisation_id, work_item.workspace_id, %{
            adapter_id: work_item.adapter_id,
            collection_external_ref: collection,
            system: nil,
            path: nil
          })
        end

      {:ok, _work_item} =
        WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
          {Repo.get!(Target, support_id), "The reply."},
          {Repo.get!(Target, billing_id), "The refund."}
        ])

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      billing = %{
        adapter_id: work_item.adapter_id,
        collection_external_ref: "Q_billing",
        system: nil,
        path: nil
      }

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [target_id: billing_id]
        )

      claimed = claimed!(ctx)
      assert claimed.run.id == queued.id
      assert claimed.documents.target == billing

      assert claimed.documents.write_place == %{
               collection: "Q_billing",
               kind: "draft_reply",
               ref: "drafts/" <> work_item.place_name
             }
    end

    test "of a work item with no target: its domain, no target, an input without one", ctx do
      with_domain(ctx.scope, "example")

      {work_item, queued} =
        queued!(ctx, %{target_collection_external_ref: nil, target_system: nil, target_path: nil})

      claimed = claimed!(ctx)
      assert {claimed.run.id, claimed.work_item.id} == {queued.id, work_item.id}
      assert {claimed.documents.domain, claimed.documents.target} == {"example", nil}

      inputs = inputs(claimed)
      assert inputs["domain"] == "example"
      refute Map.has_key?(inputs, "target")
      assert claimed.documents.write_place == nil

      run = Repo.get!(Run, claimed.registered.id)
      assert {run.registration_labels, run.registration_variables} == {%{}, nil}
      assert queue_run!(queued).state == :claimed
    end
  end

  describe "the explore input" do
    test "names a person whose account is deleted former member, untranslated", ctx do
      {work_item, _queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(u in Apiary.Accounts.User, where: u.id == ^ctx.scope.user.id),
          set: [deleted_at: DateTime.utc_now(:second), email: nil]
        )

      assert get_in(inputs(claimed!(ctx)), ["instruction", "by"]) == %{"name" => "former member"}
      assert Inputs.former_member() == "former member"
      assert work_item.taken_in_by_id == ctx.scope.user.id
    end

    test "has the comments not deleted, oldest first, each author as the source named them",
         ctx do
      {work_item, _queued} = queued!(ctx)
      at = DateTime.utc_now(:second)

      for {ref, minutes, name, kind, deleted} <- [
            {"c2", 2, "Example triage", :automation, nil},
            {"c1", 1, "Avery Example", :person, nil},
            {"c3", 3, "Gone Example", :person, DateTime.utc_now()}
          ] do
        comment!(
          work_item,
          ref,
          DateTime.add(at, minutes, :minute),
          name,
          kind,
          "Said #{ref}.",
          deleted
        )
      end

      inputs = inputs(claimed!(ctx))

      assert inputs["comments"] == [
               %{
                 "by" => %{"name" => "Avery Example", "kind" => "person"},
                 "at" => DateTime.to_iso8601(DateTime.add(at, 1, :minute)),
                 "body" => "Said c1."
               },
               %{
                 "by" => %{"name" => "Example triage", "kind" => "automation"},
                 "at" => DateTime.to_iso8601(DateTime.add(at, 2, :minute)),
                 "body" => "Said c2."
               }
             ]

      assert inputs["comments_omitted"] == 0
    end

    test "keeps within 768 KiB, the oldest comments left out and counted", ctx do
      {work_item, _queued} = queued!(ctx)
      at = DateTime.utc_now(:second)
      body = String.duplicate("x", 60_000)

      for n <- 1..20,
          do:
            comment!(
              work_item,
              "c#{n}",
              DateTime.add(at, n, :second),
              "Avery Example",
              :person,
              "#{n} " <> body,
              nil
            )

      encoded = Jason.encode!(claimed!(ctx).documents.inputs)
      assert byte_size(encoded) <= Inputs.max_bytes()
      decoded = Jason.decode!(encoded)
      kept = decoded["comments"]
      assert decoded["comments_omitted"] + length(kept) == 20
      assert decoded["comments_omitted"] > 0

      # The newest kept, oldest first; one more would not fit.
      first_kept = decoded["comments_omitted"] + 1
      assert hd(kept)["body"] == "#{first_kept} " <> body
      assert List.last(kept)["body"] == "20 " <> body
      one_more = byte_size(Jason.encode!(%{"body" => "#{first_kept - 1} " <> body}))
      assert byte_size(encoded) + one_more > Inputs.max_bytes()
    end
  end

  describe "the explore input of a test work item" do
    @line "Hello! Where are you running?"
    @without_ticket Path.expand(
                      "../../fixtures/contract/explore/v1/inputs/without-ticket.json",
                      __DIR__
                    )

    # A test work item, queued, in a workspace with a destination, which the input lists.
    defp test_item!(ctx) do
      destination_fixture(ctx.scope)
      {:ok, work_item} = WorkItems.take_in_test(ctx.scope, @line)
      [queued] = Repo.all(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
      {work_item, queued}
    end

    test "has the line as its instruction, no ticket and no comments, and the run is claimed",
         ctx do
      with_domain(ctx.scope, "example")
      {work_item, queued} = test_item!(ctx)

      claimed = claimed!(ctx)
      assert {claimed.run.id, claimed.work_item.id} == {queued.id, work_item.id}
      assert queue_run!(queued).state == :claimed

      inputs = inputs(claimed)
      assert ExploreInputsSchema.validate(inputs) == :ok
      refute Map.has_key?(inputs, "ticket")

      [local | _] = String.split(ctx.scope.user.email, "@")

      assert inputs["instruction"] == %{
               "text" => @line,
               "by" => %{"name" => local},
               "at" =>
                 work_item.taken_in_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
             }

      assert {inputs["comments"], inputs["comments_omitted"]} == {[], 0}
      refute Map.has_key?(inputs, "answers")

      # The members the contract's input without a ticket has, in its order, and the
      # optional highlight colour, which that input leaves out.
      fixture = @without_ticket |> File.read!() |> Jason.decode!(objects: :ordered_objects)
      keys = &Enum.map(&1.values, fn {key, _value} -> key end)
      assert keys.(claimed.documents.inputs) == keys.(fixture) ++ ["highlight"]
    end

    test "in a software workspace, is claimed with no target, no labels and no run variables",
         ctx do
      {work_item, queued} = test_item!(ctx)

      claimed = claimed!(ctx)
      assert {claimed.run.id, claimed.work_item.id} == {queued.id, work_item.id}
      assert {claimed.documents.domain, claimed.documents.target} == {"software", nil}
      assert queue_run!(queued).state == :claimed

      inputs = inputs(claimed)
      assert ExploreInputsSchema.validate(inputs) == :ok
      assert inputs["instruction"]["text"] == @line
      refute Map.has_key?(inputs, "ticket")
      refute Map.has_key?(inputs, "target")

      # The workspace's destination, with no target of the run.
      assert [%{"id" => "tg_" <> _, "target" => %{"collection" => _}}] = inputs["destinations"]

      run = Repo.get!(Run, claimed.registered.id)
      assert {run.registration_labels, run.registration_variables} == {%{}, nil}
    end

    test "is formed with no ticket, while any other work item without one is ticket_gone",
         ctx do
      {test_item, test_run} = test_item!(ctx)

      run = %{
        domain: "example",
        target: nil,
        destinations: Apiary.Targets.destinations(ctx.scope.workspace.id)
      }

      assert {:ok, inputs} = Inputs.explore(Repo.reload!(test_item), test_run, run)
      inputs = inputs |> Jason.encode!() |> Jason.decode!()
      assert ExploreInputsSchema.validate(inputs) == :ok
      assert inputs["instruction"]["text"] == @line

      {work_item, queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [item_id: nil])

      assert Inputs.explore(Apiary.Stages.at_row(Repo.reload!(work_item)), queued, run) ==
               {:error, :ticket_gone}
    end

    test "takes an instruction with a carriage return, and none with a tag character", ctx do
      {work_item, queued} = queued!(ctx)
      run = %{domain: "example", target: nil, destinations: []}

      instruction! = fn text ->
        {1, _rows} =
          Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
            set: [first_instruction: text]
          )

        Apiary.Stages.at_row(Repo.reload!(work_item))
      end

      assert {:ok, _inputs} = Inputs.explore(instruction!.("Look\r\nhere."), queued, run)

      assert Inputs.explore(instruction!.("Look\u{E0067} here."), queued, run) ==
               {:error, {:inputs_invalid, "instruction", "character"}}

      long = %{work_item | first_instruction: String.duplicate("a", 4001)}

      assert Inputs.explore(long, queued, run) ==
               {:error, {:inputs_invalid, "instruction", "length"}}

      assert Inputs.explore(%{work_item | url: "http://forge.example.com/12"}, queued, run) ==
               {:error, {:inputs_invalid, "url", "format"}}
    end

    test "is inputs_invalid for a name with a tag character", ctx do
      {work_item, queued} = queued!(ctx)

      {1, _rows} =
        Repo.update_all(from(u in Apiary.Accounts.User, where: u.id == ^ctx.scope.user.id),
          set: [email: "ann\u{E0067}@example.com"]
        )

      assert Inputs.explore(Apiary.Stages.at_row(Repo.reload!(work_item)), queued, %{
               domain: "example",
               target: nil,
               destinations: []
             }) ==
               {:error, {:inputs_invalid, "name", "character"}}
    end
  end

  describe "dispatched" do
    test "within the lease hands the dispatch over, the slot kept", ctx do
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)

      assert dispatched(ctx.key, claimed) == :ok

      assert %Dispatch{
               dispatched_at: %DateTime{} = at,
               handed_over_at: at,
               slot_freed_at: nil,
               ended_at: nil
             } = dispatch!(claimed)

      assert queue_run!(queued).state == :handed_over
      assert Slots.held(ctx.pool.id) == 1
      assert Repo.get!(Run, claimed.registered.id).state == "pending"
    end

    test "records when, and the job it names, once", ctx do
      queued!(ctx)
      claimed = claimed!(ctx)
      external = %{type: "batch", ref: "job-1", url: "https://jobs.example.com/job-1"}

      assert dispatched(ctx.key, claimed, external) == :ok

      assert %Dispatch{
               dispatched_at: %DateTime{} = at,
               external_type: "batch",
               external_ref: "job-1",
               external_url: "https://jobs.example.com/job-1"
             } = dispatch!(claimed)

      other = %{type: "other", ref: "job-2", url: "https://jobs.example.com/job-2"}
      assert dispatched(ctx.key, claimed, other) == :ok
      assert %Dispatch{dispatched_at: ^at, external_ref: "job-1"} = dispatch!(claimed)
    end

    test "records the vendor's machine type the first dispatched reports, once", ctx do
      queued!(ctx)
      claimed = claimed!(ctx)

      assert Dispatches.dispatched(ctx.key, id(claimed), %{
               external: nil,
               machine_type: "example-type"
             }) == :ok

      assert %Dispatch{dispatched_at: %DateTime{} = at, vendor_machine_type: "example-type"} =
               dispatch!(claimed)

      assert Dispatches.dispatched(ctx.key, id(claimed), %{
               external: nil,
               machine_type: "example-type-2"
             }) == :ok

      assert %Dispatch{dispatched_at: ^at, vendor_machine_type: "example-type"} =
               dispatch!(claimed)
    end

    test "with no job named records when alone", ctx do
      queued!(ctx)
      claimed = claimed!(ctx)
      assert dispatched(ctx.key, claimed) == :ok

      assert %Dispatch{
               dispatched_at: %DateTime{},
               external_type: nil,
               external_ref: nil,
               vendor_machine_type: nil
             } = dispatch!(claimed)
    end

    test "after the lease lapsed is lease_expired, the lapse committed", ctx do
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)
      lapse!(claimed)

      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}
      assert %Dispatch{stale_at: %DateTime{}, dispatched_at: nil} = dispatch!(claimed)
      assert queue_run!(queued).state == :waiting
      assert queue_runs() == 0
      start_failed!(claimed, "lease_lapsed")
    end
  end

  defp comment!(work_item, ref, at, name, kind, body, deleted_at) do
    Repo.insert!(%Comment{
      organisation_id: work_item.organisation_id,
      item_id: work_item.item_id,
      external_ref: ref,
      url: "https://forge.example.com/acme/shop/issues/12#" <> ref,
      author_name: name,
      author_kind: kind,
      body: body,
      body_format: "markdown",
      source_created_at: at,
      source_updated_at: at,
      deleted_at: deleted_at
    })
  end

  defp usec(%DateTime{} = at), do: %{at | microsecond: {0, 6}}

  describe "a late machine" do
    # The first redemption of the claim's run code, under a fresh key pair, relayed by
    # the gateway the claim bound it to.
    defp redeem(%{run_code: code}) do
      request = run_code_request(code, ed25519_key_pair(), DateTime.utc_now())
      RunCode.redeem(request, relayed_by: bound_gateway(code))
    end

    defp gone!(ctx, claimed),
      do: :ok = Dispatches.report_machine_end(ctx.key, id(claimed), %{state: :gone})

    # A person's close of the work item.
    defp close!(ctx, %WorkItem{id: id}) do
      {:ok, _closed} =
        Repo.transact(fn ->
          work_item = Repo.one!(from w in WorkItem, where: w.id == ^id, lock: "FOR UPDATE")
          WorkItems.close_locked([work_item], {:person, ctx.scope.user.id}, Dispatches.now())
        end)
    end

    test "a dispatched after a close holds the slot, a claim waits, and gone frees it", ctx do
      set_node!(ctx.pool, instance_limit: 1)
      {work_item, _queued} = queued!(ctx)
      claimed = claimed!(ctx)
      {_other, next} = queued!(ctx)

      close!(ctx, work_item)
      assert %Dispatch{end_cause: :closed, slot_freed_at: %DateTime{}} = dispatch!(claimed)

      assert dispatched(ctx.key, claimed) == {:error, :gone}

      assert %Dispatch{late_machine_at: %DateTime{}, slot_freed_at: nil} = dispatch!(claimed)
      assert Slots.held(ctx.pool.id) == 1
      assert claim(ctx) == {:ok, :none}

      # The sweep keeps it: the late machine is a machine.
      Dispatches.sweep(Dispatches.now())
      assert Slots.held(ctx.pool.id) == 1

      gone!(ctx, claimed)
      assert Slots.held(ctx.pool.id) == 0
      assert {:ok, %{run: %{id: id}}} = claim(ctx)
      assert id == next.id
    end

    test "a dispatched after an undo takes the slot back, and gone frees it", ctx do
      {work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)

      # An undo works once no claim has the run: after the release here.
      :ok = Dispatches.release(ctx.key, id(claimed), %{reason: "no capacity"})
      assert {:ok, :ok} = Repo.transact(fn -> {:ok, Dispatches.cancel_for_undo(work_item)} end)
      assert %DispatchRun{state: :ended, end_cause: :undone} = queue_run!(queued)
      assert Slots.held(ctx.pool.id) == 0

      assert dispatched(ctx.key, claimed) == {:error, :gone}
      assert %Dispatch{late_machine_at: %DateTime{}, slot_freed_at: nil} = dispatch!(claimed)
      assert Slots.held(ctx.pool.id) == 1

      gone!(ctx, claimed)
      assert Slots.held(ctx.pool.id) == 0
    end

    test "after a failed start, a run key for the run id finds the run gone, and the run that waits again has no dispatch",
         ctx do
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)
      :ok = Dispatches.release(ctx.key, id(claimed), %{reason: "no capacity"})

      waiting = Repo.one!(from r in Run, where: r.dispatch_run_id == ^queued.id)
      assert Run.queued?(waiting)
      assert waiting.node_run_id == queued.run_id

      # A run key this server signed for the run id, as one redeemed before the start
      # failed would be: the run that waits again is no run it can attach.
      now = DateTime.utc_now(:second)

      {:ok, run_key, _payload} =
        Apiary.Runs.RunKey.issue(%{
          run_id: queued.run_id,
          workspace: ctx.scope.workspace.public_id,
          node_id: ctx.pool.public_id,
          gateway: ctx.gateway.public_id,
          gateway_url: "https://gateway.example:8443",
          gateway_public_keys: [:crypto.strong_rand_bytes(32)],
          instance_id: "i_build-01",
          issued: now,
          attach_by: DateTime.add(now, 600, :second)
        })

      {gateway_key, _seed} = ctx.gateway_key
      {:ok, body} = Apiary.Runs.Attach.parse(Apiary.ContractFixtures.attach_body(run_key))
      assert Apiary.Runs.Attach.attach(gateway_key, queued.run_id, body, %{}) == {:error, :gone}

      # Diagnostics of the run that waits again show no dispatch, not the released one.
      assert Apiary.Runs.Diagnostics.document(waiting, :instance)["dispatches"] == []
    end

    # What a run of the queue that left `claimed` leaves of the run its claim registered.
    defp left(%Run{id: id} = run) do
      %{
        node_id: run.node_id,
        gateway_id: run.gateway_id,
        run_documents: run.run_documents,
        run_key_payload: run.run_key_payload,
        credentials:
          Repo.aggregate(from(c in Apiary.Runs.RunCredential, where: c.run_id == ^id), :count)
      }
    end

    test "a redemption after a close is refused, keeps the slot until gone, and issues no run key",
         ctx do
      {work_item, _queued} = queued!(ctx)
      claimed = claimed!(ctx)
      registered = claimed.registered
      close!(ctx, work_item)

      # The run ended cancelled with its number, as a failed start leaves a run: its node,
      # gateway and credential entries kept, no documents, a fresh run id on the machine.
      closed = Repo.get!(Run, registered.id)
      assert %Run{state: "cancelled", reason: "closed", number: number} = closed
      assert number == registered.number
      assert closed.node_run_id != registered.node_run_id
      assert closed.node_instance_id == closed.node_run_id

      assert left(closed) == %{
               left(registered)
               | run_documents: nil
             }

      assert redeem(claimed) == {:error, :unauthorized}
      assert %Dispatch{late_machine_at: %DateTime{}, slot_freed_at: nil} = dispatch!(claimed)
      assert Slots.held(ctx.pool.id) == 1

      # No run key, so no run configuration and no secrets.
      assert left(Repo.get!(Run, registered.id)) == left(closed)
      assert %{run_key_payload: nil} = left(closed)

      gone!(ctx, claimed)
      assert Slots.held(ctx.pool.id) == 0
    end

    test "a release and a close leave the run the claim registered alike", ctx do
      {first, _queued} = queued!(ctx)
      released = claimed!(ctx)
      :ok = Dispatches.release(ctx.key, id(released), %{reason: "no capacity"})
      # The retry that waits ends too, so the next claim takes the next work item's run.
      close!(ctx, first)

      {work_item, _queued} = queued!(ctx)
      closed = claimed!(ctx)
      close!(ctx, work_item)

      for %{registered: registered} <- [released, closed] do
        run = Repo.get!(Run, registered.id)
        assert left(run) == %{left(registered) | run_documents: nil}
        assert run.node_run_id != registered.node_run_id
        assert run.node_instance_id == run.node_run_id
      end
    end

    test "a redemption after a release is refused, holds the slot, a claim waits, and gone frees it",
         ctx do
      set_node!(ctx.pool, instance_limit: 1)
      {_work_item, queued} = queued!(ctx)
      claimed = claimed!(ctx)

      :ok = Dispatches.release(ctx.key, id(claimed), %{reason: "no capacity"})
      assert Slots.held(ctx.pool.id) == 0

      assert redeem(claimed) == {:error, :unauthorized}
      assert %Dispatch{late_machine_at: %DateTime{}, slot_freed_at: nil} = dispatch!(claimed)
      assert Slots.held(ctx.pool.id) == 1
      assert claim(ctx) == {:ok, :none}
      assert queue_run!(queued).state == :waiting

      gone!(ctx, claimed)
      assert Slots.held(ctx.pool.id) == 0
      assert {:ok, %{run: %{id: id}}} = claim(ctx)
      assert id == queued.id
    end

    test "a redemption after a lapse is refused and holds the slot; after gone it takes nothing back",
         ctx do
      {_work_item, _queued} = queued!(ctx)
      claimed = claimed!(ctx)
      lapse!(claimed)
      Dispatches.sweep(Dispatches.now())
      assert Slots.held(ctx.pool.id) == 0

      assert redeem(claimed) == {:error, :unauthorized}
      assert %Dispatch{late_machine_at: first, slot_freed_at: nil} = dispatch!(claimed)
      assert %DateTime{} = first

      gone!(ctx, claimed)
      assert Slots.held(ctx.pool.id) == 0

      # A later late machine keeps the latest time and takes nothing back.
      assert dispatched(ctx.key, claimed) == {:error, :lease_expired}
      assert %Dispatch{late_machine_at: latest, slot_freed_at: %DateTime{}} = dispatch!(claimed)
      assert DateTime.compare(latest, first) == :gt
      assert Slots.held(ctx.pool.id) == 0
    end

    @tag needs: [:factory, :registry]
    test "the net of a run that builds whose dispatched came 70 minutes after its claim counts from that dispatched",
         ctx do
      {_collection, _run} = build!(ctx)
      claimed = claimed!(ctx)
      assert DispatchRun.builds?(claimed.run)
      now = DateTime.utc_now()
      claimed_at = DateTime.add(now, -70 * 60, :second)

      {1, _rows} =
        Repo.update_all(from(d in Dispatch, where: d.id == ^claimed.dispatch.id),
          set: [
            claimed_at: claimed_at,
            lease_until: usec(DateTime.truncate(DateTime.add(claimed_at, 600, :second), :second))
          ]
        )

      Dispatches.sweep(Dispatches.now())
      assert Slots.held(ctx.pool.id) == 0

      assert dispatched(ctx.key, claimed) in [{:error, :lease_expired}, {:error, :gone}]
      %Dispatch{late_machine_at: late, machine_lifetime_minutes: lifetime} = dispatch!(claimed)
      assert DateTime.diff(late, claimed_at, :second) >= 70 * 60

      # The lifetime and 60 minutes from the claim is too early, and so is a microsecond
      # before the net counted from the dispatched.
      net = DateTime.add(late, (lifetime + 60) * 60, :second)
      Dispatches.sweep(DateTime.add(claimed_at, (lifetime + 60) * 60, :second))
      Dispatches.sweep(DateTime.add(net, -1, :microsecond))
      assert Slots.held(ctx.pool.id) == 1

      Dispatches.sweep(net)
      assert Slots.held(ctx.pool.id) == 0
    end
  end

  describe "the seal of a run's credentials and stored secrets at the claim" do
    # `Handover.sealable/3` checks the gateway for each on its own, with no model key.
    test "passes for a gateway of the run's workspace, not for one of another" do
      run = %DispatchRun{
        organisation_id: Ecto.UUID.generate(),
        workspace_id: Ecto.UUID.generate()
      }

      gateway = %Node{
        kind: :gateway,
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id
      }

      other = %{gateway | workspace_id: Ecto.UUID.generate()}

      for {name, value} <- [
            work: %Apiary.Runs.RunCredential{},
            harness: [%Apiary.Runs.RunCredential{}],
            secrets: [%{}]
          ] do
        formed = {:ok, %{name => value, settings: %{columns: %{}}}}
        assert Apiary.Dispatches.Handover.sealable(formed, gateway, run) == formed

        assert Apiary.Dispatches.Handover.sealable(formed, other, run) ==
                 {:end, :secrets_not_allowed},
               "#{name}"
      end
    end
  end

  describe "the seal of a model key at the claim" do
    @describetag needs: [:factory, :secrets]

    # `Handover.model_sealable/3` checks the seal for the organisation and the workspace of
    # the run of the queue, read under lock at the claim.
    test "is checked for the organisation and the workspace of the run of the queue" do
      organisation_id = Ecto.UUID.generate()
      workspace_id = Ecto.UUID.generate()
      formed = {:ok, %{settings: %{keys: [%{chain: "organisation"}]}}}
      run = %DispatchRun{organisation_id: organisation_id, workspace_id: workspace_id}

      gateway = %Node{
        kind: :gateway,
        organisation_id: organisation_id,
        workspace_id: workspace_id
      }

      assert Apiary.Dispatches.Handover.model_sealable(formed, gateway, run) == formed

      for other <- [
            %{run | workspace_id: Ecto.UUID.generate()},
            %{run | organisation_id: Ecto.UUID.generate()}
          ] do
        assert Apiary.Dispatches.Handover.model_sealable(formed, gateway, other) ==
                 {:end, :secrets_not_allowed}
      end
    end

    # A run's keys may be of several providers, each of its chain: every chain is checked,
    # not only the default model provider credential's.
    test "is checked for the chain of each of the run's keys" do
      organisation_id = Ecto.UUID.generate()
      workspace_id = Ecto.UUID.generate()
      run = %DispatchRun{organisation_id: organisation_id, workspace_id: workspace_id}

      gateway = %Node{
        kind: :gateway,
        organisation_id: organisation_id,
        workspace_id: workspace_id
      }

      one_chain =
        {:ok, %{settings: %{keys: [%{chain: "organisation"}, %{chain: "organisation"}]}}}

      assert Apiary.Dispatches.Handover.model_sealable(one_chain, gateway, run) == one_chain

      # The second provider's key is of the operator's chain, which no gateway of the
      # organisation may receive.
      two_chains = {:ok, %{settings: %{keys: [%{chain: "organisation"}, %{chain: "operator"}]}}}

      assert Apiary.Dispatches.Handover.model_sealable(two_chains, gateway, run) ==
               {:end, :secrets_not_allowed}
    end

    # A run whose keys are all in cooldown waits for them, so its chain is checked first.
    test "is checked for a run whose keys are all in cooldown, before it waits" do
      run = %DispatchRun{
        organisation_id: Ecto.UUID.generate(),
        workspace_id: Ecto.UUID.generate()
      }

      gateway = %Node{kind: :gateway, organisation_id: run.organisation_id}

      cooling = fn chain ->
        {:ok, %{cooling: ["provider"], settings: %{columns: %{provider_chain: chain}}}}
      end

      assert Apiary.Dispatches.Handover.model_sealable(cooling.("organisation"), gateway, run) ==
               cooling.("organisation")

      assert Apiary.Dispatches.Handover.model_sealable(cooling.("operator"), gateway, run) ==
               {:end, :secrets_not_allowed}
    end

    # A wrong argument raises, with a model provider or without one, so the seal is not
    # skipped. `Apiary.Dispatches.RunSettingsTest` checks the seal through the claim.
    test "raises for a gateway or a run of the queue of another shape" do
      formed = {:ok, %{settings: %{keys: [%{chain: "organisation"}]}}}
      run = %DispatchRun{organisation_id: Ecto.UUID.generate(), workspace_id: nil}
      gateway = %Node{kind: :gateway, organisation_id: run.organisation_id}

      for formed <- [formed, {:ok, %{settings: %{columns: %{}}}}],
          {gateway, run} <- [{gateway, %{run_id: "run"}}, {nil, run}] do
        assert_raise FunctionClauseError, fn ->
          Apiary.Dispatches.Handover.model_sealable(formed, gateway, run)
        end
      end
    end
  end
end

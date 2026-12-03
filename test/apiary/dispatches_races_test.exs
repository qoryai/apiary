defmodule Apiary.DispatchesRacesTest do
  # Claims racing each other (`Apiary.Dispatches.claim/2`), each on a separate
  # connection, outside the SQL sandbox, so each commits and each waits on the other's
  # locks as it would in production. Not async: what these tests commit is visible to every other
  # test while they run, and they delete it again before they end; the ledger and the
  # adapters, which outlive an organisation, by what they made.
  #
  # The rules under test: a claim locks its pool's row `FOR NO KEY UPDATE` before it
  # counts the pool's slots, so two claims of one pool take turns and the second counts
  # the first; and it takes the oldest waiting run `FOR UPDATE SKIP LOCKED`, so two
  # claims, of one pool or of two, never take one run. Two next runs of one take in
  # (`Apiary.Dispatches.queue_next/2`) take turns on the work item's row, so one is
  # written and the other finds it waiting, as nothing here claims, undoes or closes it.
  # One prebuild waits per collection, node pool and `environment_ref`: two queues at once
  # take turns on the index of the waiting ones, and a lapse that would make a claimed
  # prebuild wait again waits for a build queued under the record. A run held for its
  # pool's build of its target (`Apiary.Environments.held/1`) is never taken while it is
  # held, and the claim that queues its build holds the target's collections first, with
  # the collections of the pool's lapsed prebuilds, so a key change, an assign or a
  # Backlog switch waits for it. Every path takes its locks in the one order
  # `Apiary.Dispatches.Slots` names, so none of them, let go together, waits on another
  # for good.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [registry_image: 2, workspace_gateway!: 1]

  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.{Collection, Collections, Connection}
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup_all :clean_up_leftovers
  setup_all :clean_up_types
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    # The workspace's default gateway, which the pools' claims resolve to, and its key's
    # public half, which outlives the organisation.
    gateway = workspace_gateway!(scope)

    gateway_key =
      Repo.one!(from k in AccessKey, where: k.node_id == ^gateway.id, select: k.public_key)

    {:ok, made} = Agent.start(fn -> %{public_keys: [gateway_key], adapters: []} end)
    started = database_now()

    # Before the clean up of `setup_races`: the organisation, then what outlives it: the
    # adapters, the public halves of their keys (`listing_key!/1`), and the entries their
    # keys' enrolment wrote in the trail of the instance's organisation.
    on_exit(fn ->
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
      %{public_keys: public_keys, adapters: adapters} = Agent.get(made, & &1)
      Agent.stop(made)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)

      adapter_keys =
        Repo.all(from k in AccessKey, where: k.node_id in ^adapters, select: k.key_id)

      Repo.delete_all(from p in PublicKey, where: p.key_id in ^adapter_keys)
      Repo.delete_all(from k in AccessKey, where: k.node_id in ^adapters)
      Repo.delete_all(from c in EnrolmentCode, where: c.node_id in ^adapters)
      Repo.delete_all(from n in Node, where: n.id in ^adapters)
      Repo.delete_all(from p in PublicKey, where: p.public_key in ^public_keys)

      Repo.delete_all(
        from e in Apiary.Audit.Entry,
          where: e.organisation_id == ^Apiary.Edition.instance_organisation_id(),
          where: e.inserted_at >= ^started
      )

      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end)

    %{scope: scope, made: made}
  end

  # The machine types a stopped run left behind (`races-ui-<n>`), committed by the tests
  # of a claim or a take in during a key change.
  defp clean_up_types(_context) do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    Repo.delete_all(from t in Apiary.MachineTypes.MachineType, where: like(t.key, "races-ui-%"))
    Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    :ok
  end

  defp key!(ctx, pool) do
    %{access_key: key, pair: pair} = enrolled_key_fixture(ctx.scope, pool)
    Agent.update(ctx.made, &%{&1 | public_keys: [pair.public_key | &1.public_keys]})
    key
  end

  defp queued!(ctx, count) do
    for _ <- 1..count do
      work_item = work_item_fixture(ctx.scope)
      Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
      {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      run
    end
  end

  # A live collection of the scope's workspace, with the target `acme/shop` or `path` on
  # `code.example.com`, under a fresh connection of an adapter remembered for `on_exit`,
  # or under the connection `opts[:connection]`; its id `opts[:id]` when given, its
  # `environment_ref` `opts[:environment_ref]`, else `env-0`, and the collection ref of its
  # target `opts[:target_ref]`, else `ref`.
  defp collection!(ctx, ref \\ "SHOP", path \\ "acme/shop", opts \\ []) do
    connection =
      Keyword.get_lazy(opts, :connection, fn ->
        connection = ticket_connection_fixture(ctx.scope)
        Agent.update(ctx.made, &%{&1 | adapters: [connection.adapter_id | &1.adapters]})
        connection
      end)

    Repo.insert!(%Collection{
      id: opts[:id],
      public_id: Apiary.PublicId.generate(Collection.prefix()),
      organisation_id: ctx.scope.organisation.id,
      adapter_id: connection.adapter_id,
      connection_id: connection.id,
      workspace_id: ctx.scope.workspace.id,
      external_ref: ref,
      url: "https://code.example.com/acme/shop",
      title: "shop",
      target_collection_external_ref: Keyword.get(opts, :target_ref, ref),
      target_system: "code.example.com",
      target_path: path,
      environment_ref: Keyword.get(opts, :environment_ref, "env-0"),
      last_listed_at: DateTime.utc_now(:second)
    })
  end

  # Two collections of one connection with one target at `path`, the lower one's by its
  # ref, and a run held for that target: `lapsed`, the lower id, whose `environment_ref`
  # `env-1` has a prebuild claimed by `key` for `pool` whose lease lapsed, so no build of
  # it is due, and `due`,
  # whose `env-0` has none, so a claim of the pool queues one. The claim's free sets the
  # lapsed prebuild waiting again and its take writes it again, which takes a
  # `FOR KEY SHARE` lock on `lapsed`. With the target's row, for a Backlog switch.
  defp lapsed_pair!(ctx, key, pool, path) do
    connection = ticket_connection_fixture(ctx.scope)
    Agent.update(ctx.made, &%{&1 | adapters: [connection.adapter_id | &1.adapters]})
    [low, high] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
    on = [connection: connection]
    lapsed = collection!(ctx, "L-" <> path, path, [id: low, environment_ref: "env-1"] ++ on)
    due = collection!(ctx, "D-" <> path, path, [id: high, target_ref: "L-" <> path] ++ on)
    :ok = claimed_prebuilds!(ctx, key, pool, [{lapsed, Ecto.UUID.generate()}])
    _held = held!(ctx, path)
    target = Collection.target(lapsed)
    :ok = Target.insert_new(ctx.scope.organisation.id, ctx.scope.workspace.id, [target])

    %{
      connection: connection,
      lapsed: lapsed,
      due: due,
      target: Repo.one!(Target.by_key(ctx.scope.workspace.id, target))
    }
  end

  # A listing's part that sets the `environment_ref` of `collections`, all of one
  # connection, to `ref` (`Apiary.Races.listing_part/4`), posted with a key enrolled on
  # the connection's adapter here: its result, or what it raised.
  defp part(collections, ref) do
    [connection_id] = collections |> Enum.map(& &1.connection_id) |> Enum.uniq()
    connection = Repo.get!(Connection, connection_id)
    key_scope = listing_key!(connection)
    rescued(listing_part(key_scope, connection, collections, ref))
  end

  # The scope workspace's target at `path` on `code.example.com`, made where there is none
  # (`Apiary.NodesFixtures.address_target!/4`).
  defp target!(ctx, path) do
    %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope
    address_target!(organisation_id, workspace_id, "code.example.com", path)
  end

  # A member's Rebuild of the target `path` (`Apiary.Environments.rebuild/2`): a prebuild
  # of each of its collections queued for each live pool of the workspace where none of
  # its ref waits. Its result, or what it raised.
  defp rebuild(ctx, path) do
    target = target!(ctx, path)
    rescued(fn -> Apiary.Environments.rebuild(ctx.scope, target) end)
  end

  # `fun`, its exception's message for what it answered should it raise one.
  defp rescued(fun) do
    fn ->
      try do
        fun.()
      rescue
        error -> {:raised, Exception.message(error)}
      end
    end
  end

  # The `environment_ref` of each prebuild of `collection` that waits for `pool`, sorted.
  defp waiting(collection, pool) do
    Repo.all(
      from r in DispatchRun,
        where: r.source_collection_id == ^collection.id and r.pool_id == ^pool.id,
        where: r.state == :waiting,
        order_by: r.environment_ref,
        select: r.environment_ref
    )
  end

  # The prebuilds of `collection`, `{state, environment_ref}`, the oldest first.
  defp prebuilds(collection) do
    Repo.all(
      from r in DispatchRun,
        where: r.source_collection_id == ^collection.id,
        order_by: [asc: r.queued_at, asc: r.id],
        select: {r.state, r.environment_ref}
    )
  end

  # Prebuilds of `pool` claimed by `key` long ago, their leases lapsed, one per
  # `{collection, id}`, the run of that id: written in two statements, as a sweep of
  # more than one batch needs hundreds of them.
  defp claimed_prebuilds!(ctx, key, pool, pairs) do
    back = DateTime.add(Dispatches.now(), -700, :second)
    lease_until = Dispatches.lease_until(back)
    %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

    runs =
      for {collection, id} <- pairs do
        %{
          id: id,
          run_id: Ecto.UUID.generate(),
          organisation_id: organisation_id,
          workspace_id: workspace_id,
          step: DispatchRun.prebuild(),
          state: :claimed,
          source_collection_id: collection.id,
          pool_id: pool.id,
          environment_ref: "env-1",
          queued_at: back,
          environment_ref_at: back,
          inserted_at: back,
          updated_at: back
        }
      end

    dispatches =
      for {_collection, id} <- pairs do
        %{
          id: Ecto.UUID.generate(),
          organisation_id: organisation_id,
          workspace_id: workspace_id,
          dispatch_run_id: id,
          pool_id: pool.id,
          access_key_id: key.id,
          claimed_at: back,
          lease_until: lease_until,
          inserted_at: back,
          updated_at: back
        }
      end

    count = length(pairs)
    {^count, _rows} = Repo.insert_all(DispatchRun, runs)
    {^count, _rows} = Repo.insert_all(Dispatch, dispatches)
    :ok
  end

  # A waiting run of a fresh work item in Explore whose target is `acme/shop` or `path` on
  # `code.example.com`, as a collection's of `collection!/3`: held for its pool's build of
  # that target.
  defp held!(ctx, path \\ "acme/shop") do
    work_item =
      work_item_fixture(ctx.scope, %{target_system: "code.example.com", target_path: path})

    Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    run
  end

  # The claims of `keys`, all let go at once.
  defp claims(keys) do
    keys
    |> Enum.map(fn key ->
      fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
    end)
    |> together()
  end

  defp taken(answers), do: for({:ok, %{run: run}} <- answers, do: run.id)

  test "of many claims of one waiting run, by two pools, one takes it", ctx do
    first = pool_fixture(ctx.scope)
    second = pool_fixture(ctx.scope)
    keys = [key!(ctx, first), key!(ctx, first), key!(ctx, second)]

    for _round <- 1..3 do
      [run] = queued!(ctx, 1)
      answers = claims(Enum.take(Stream.cycle(keys), sides(6)))

      assert taken(answers) == [run.id]
      assert Enum.count(answers, &(&1 == {:ok, :none})) == length(answers) - 1
    end

    assert Repo.aggregate(Dispatch, :count) == 3
  end

  test "of many claims of a few runs, no run is taken twice", ctx do
    first = pool_fixture(ctx.scope)
    second = pool_fixture(ctx.scope)
    keys = [key!(ctx, first), key!(ctx, second)]
    runs = queued!(ctx, 3)

    answers = claims(Enum.take(Stream.cycle(keys), sides(6)))
    taken = taken(answers)

    assert Enum.sort(taken) == Enum.sort(Enum.map(runs, & &1.id))
    assert Repo.aggregate(from(d in Dispatch, select: d.dispatch_run_id), :count) == 3
  end

  test "of many claims of the instance's pool, by two of its keys, no run is taken twice",
       ctx do
    # The instance's pool and gateway outlive the organisation: they go with the adapters.
    gateway = instance_gateway_fixture()
    pool = instance_pool_fixture()
    Agent.update(ctx.made, &%{&1 | adapters: [gateway.id, pool.id | &1.adapters]})

    keys =
      for {node, secrets} <- [{gateway, true}, {pool, false}, {pool, false}] do
        %{access_key: key, pair: pair} = installed_key_fixture(node, allow_secrets: secrets)
        Agent.update(ctx.made, &%{&1 | public_keys: [pair.public_key | &1.public_keys]})
        key
      end
      |> tl()

    runs = queued!(ctx, 3)

    taken = taken(claims(Enum.take(Stream.cycle(keys), sides(6))))

    assert Enum.sort(taken) == Enum.sort(Enum.map(runs, & &1.id))

    assert Repo.aggregate(from(d in Dispatch, where: d.pool_id == ^pool.id), :count) == 3
  end

  test "parallel claims of one pool never take more slots than its limit", ctx do
    pool = pool_fixture(ctx.scope, instance_limit: 2)
    keys = [key!(ctx, pool), key!(ctx, pool), key!(ctx, pool)]
    queued!(ctx, 5)

    answers = claims(Enum.take(Stream.cycle(keys), sides(6)))

    assert length(taken(answers)) == 2
    assert Slots.held(pool.id) == 2
    assert Repo.aggregate(from(d in Dispatch, where: d.pool_id == ^pool.id), :count) == 2

    # Another round, still at the limit, takes nothing more.
    assert taken(claims(Enum.take(Stream.cycle(keys), sides(4)))) == []
    assert Slots.held(pool.id) == 2
  end

  # A take in holds the table of machine types before it locks a row, and a key change
  # takes the table first (`Apiary.MachineTypes.hold/0`): a take in that starts during a
  # key change waits for it, then reads the version after it, so its work item and run
  # are on the key after, not on a past version and a key no type has.
  @tag needs: [:factory, :workflow_model]
  test "a take in during a key change of its first stage's type waits for it, and its run waits on the key after",
       ctx do
    unique = System.unique_integer([:positive])
    from = "races-ui-#{unique}"
    to = from <> "-2"

    # A type committed for this test alone; `clean_up_types/1` deletes one a stopped run
    # left behind.
    type =
      Repo.insert!(%Apiary.MachineTypes.MachineType{
        key: from,
        name: "Races UI #{unique}",
        vcpus: 2,
        memory_mib: 4096,
        disk_gib: 30,
        arch: "amd64"
      })

    on_exit(fn ->
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from t in Apiary.MachineTypes.MachineType, where: t.id == ^type.id)
      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end)

    # The workspace's process runs its first stage's first entry on the type.
    %Apiary.Processes.Version{} = before = Apiary.Processes.current(ctx.scope.workspace)

    document =
      put_in(before.document, ["stages", Access.at(0), "sequence", Access.at(0), "machine"], from)

    {1, _rows} =
      Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^before.id),
        set: [document: document]
      )

    # The key change's first lock, as `Apiary.MachineTypes.update/3` takes it.
    {held, held_backend} =
      hold(fn -> Repo.query!("LOCK TABLE machine_types IN SHARE ROW EXCLUSIVE MODE") end)

    take = start(fn -> Apiary.WorkItems.take_in_test(ctx.scope, "Check the cart") end)
    await_blocked(take.backend, held_backend)

    # The rest of the key change, as `Apiary.MachineTypes.update/3` writes it.
    {:ok, _count} =
      continue(held, fn ->
        {1, _rows} =
          Repo.update_all(from(t in Apiary.MachineTypes.MachineType, where: t.id == ^type.id),
            set: [key: to]
          )

        Apiary.Processes.rekey_machine(ctx.scope, from, to)
      end)

    commit(held)
    assert {:ok, %WorkItem{id: id}} = Task.await(take.task, 10_000)

    after_change = Apiary.Processes.current(ctx.scope.workspace)
    assert after_change.number == before.number + 1
    assert Repo.get!(WorkItem, id).process_version_id == after_change.id

    assert [%DispatchRun{state: :waiting, machine_type: ^to}] =
             Repo.all(from r in DispatchRun, where: r.work_item_id == ^id)
  end

  # A claim locks the waiting run; a key change holds the type's row and then waits on the
  # runs that wait on the key, the one the claim holds among them. The claim reads no row
  # of the type, so it takes the run while the change holds the row, in no image of the
  # type, and the change then moves no run: the claimed run no longer waits.
  test "a claim while a key change holds the run's machine type takes the run, with no image",
       ctx do
    pool = pool_fixture(ctx.scope)
    key = key!(ctx, pool)
    unique = System.unique_integer([:positive])

    # A type committed for this test alone; deleted again at the end.
    type =
      Repo.insert!(%Apiary.MachineTypes.MachineType{
        key: "races-ui-#{unique}",
        name: "Races UI #{unique}",
        vcpus: 2,
        memory_mib: 4096,
        disk_gib: 30,
        arch: "amd64"
      })

    on_exit(fn ->
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from t in Apiary.MachineTypes.MachineType, where: t.id == ^type.id)
      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end)

    # The run waits on the type, as queued while the type was the default: a pool without
    # offers takes it.
    [run] = queued!(ctx, 1)

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [machine_type: type.key, machine_type_was_default: true]
      )

    # The key change's first locks, in the order `Apiary.MachineTypes.update/3` takes
    # them: the table, then the type's row.
    {held, _backend} =
      hold(fn ->
        Repo.query!("LOCK TABLE machine_types IN SHARE ROW EXCLUSIVE MODE")

        Repo.one!(
          from t in Apiary.MachineTypes.MachineType, where: t.id == ^type.id, lock: "FOR UPDATE"
        )
      end)

    claim = start(fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end)

    assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} =
             Task.await(claim.task, 10_000)

    assert id == run.id
    assert registered.configured_image == nil

    # The rest of the key change, as `Apiary.MachineTypes.update/3` writes it: the type's
    # key, then the runs that wait on it, none now.
    to = "races-ui-#{unique}-2"

    moved =
      continue(held, fn ->
        {1, _rows} =
          Repo.update_all(from(t in Apiary.MachineTypes.MachineType, where: t.id == ^type.id),
            set: [key: to]
          )

        Repo.update_all(
          from(r in DispatchRun, where: r.state == :waiting and r.machine_type == ^type.key),
          set: [machine_type: to]
        )
      end)

    commit(held)
    assert {0, _rows} = moved
  end

  # A dispatch claimed by `key`, handed over at its claim and ended, its slot held for its
  # machine.
  defp ended_with_machine!(ctx, key) do
    queued!(ctx, 1)

    {:ok, %{dispatch: dispatch}} =
      Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^dispatch.id),
        set: [
          dispatched_at: dispatch.claimed_at,
          handed_over_at: dispatch.claimed_at,
          ended_at: Dispatches.now(),
          end_cause: :run_ended
        ]
      )

    dispatch
  end

  test "a deleting that waits on the safety net's free takes the slot back once the net commits",
       ctx do
    pool = pool_fixture(ctx.scope, instance_limit: 1)
    key = key!(ctx, pool)
    dispatch = ended_with_machine!(ctx, key)

    net =
      DateTime.add(dispatch.claimed_at, (dispatch.machine_lifetime_minutes + 60) * 60, :second)

    # The sweep at the net holds the dispatch's row it freed.
    {sweep, sweep_pid} = hold(fn -> {:ok, Slots.free(:all, net)} end)
    assert {:ok, workspaces} = sweep.result
    assert ctx.scope.workspace.id in workspaces

    report =
      start(fn ->
        Dispatches.report_machine_end(key, dispatch.public_id, %{state: :deleting})
      end)

    await_blocked(report.backend, sweep_pid)
    commit(sweep)

    assert Task.await(report.task) == :ok

    assert %Dispatch{machine_end_state: :deleting, slot_freed_at: nil} =
             Repo.get!(Dispatch, dispatch.id)

    assert Slots.held(pool.id) == 1
  end

  test "a gone and a sweep at once free the slot once, and a claim then takes the run", ctx do
    pool = pool_fixture(ctx.scope, instance_limit: 1)
    key = key!(ctx, pool)
    dispatch = ended_with_machine!(ctx, key)
    [next] = queued!(ctx, 1)
    assert Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) == {:ok, :none}

    answers =
      together([
        fn -> Dispatches.report_machine_end(key, dispatch.public_id, %{state: :gone}) end,
        fn -> Repo.transact(fn -> {:ok, Slots.free(:all, Dispatches.now())} end) end
      ])

    assert :ok in answers

    assert %Dispatch{machine_end_state: :gone, slot_freed_at: %DateTime{}} =
             Repo.get!(Dispatch, dispatch.id)

    assert Slots.held(pool.id) == 0

    assert {:ok, %{run: %{id: id}}} =
             Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

    assert id == next.id
  end

  test "a move of a work item waits for its run's queueing, which writes the run where the work item was",
       ctx do
    # The queue locks the work item first, so the move waits for it, and the run is
    # written in the workspace the work item was in when it was locked.
    work_item = work_item_fixture(ctx.scope)
    Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
    other = Apiary.OrganisationsFixtures.workspace_fixture(ctx.scope.organisation)

    {first, first_pid} = hold(fn -> Dispatches.queue(work_item, 1) end)
    assert {:ok, run} = first.result

    mover =
      start(fn ->
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [workspace_id: other.id]
        )
      end)

    await_blocked(mover.backend, first_pid)
    commit(first)
    assert {1, _} = Task.await(mover.task)

    assert run.workspace_id == ctx.scope.workspace.id
  end

  test "of many runs queued at once in one workspace, each run record has a different number, 1 to N",
       ctx do
    # Each queue takes its number from the workspace's counter as its last step
    # (`Apiary.Dispatches.Queued`), so the second waits for the first's commit.
    count = sides(8)

    work_items =
      for _side <- 1..count do
        work_item = work_item_fixture(ctx.scope)
        Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
        work_item
      end

    answers =
      together(for w <- work_items, do: fn -> Repo.transact(fn -> Dispatches.queue(w, 1) end) end)

    ids = for {:ok, %DispatchRun{id: id}} <- answers, do: id
    assert length(ids) == count

    numbers =
      Repo.all(
        from r in Apiary.Runs.Run,
          where: r.dispatch_run_id in ^ids,
          order_by: r.number,
          select: r.number
      )

    assert numbers == Enum.to_list(1..count)
  end

  test "a claim and a close of the run's work item at once: one record, its number kept, ended closed",
       ctx do
    pool = pool_fixture(ctx.scope)
    key = key!(ctx, pool)

    for _round <- 1..4 do
      [run] = queued!(ctx, 1)
      %Apiary.Runs.Run{id: record_id, number: number} = record!(run)
      work_item = Repo.get!(WorkItem, run.work_item_id)

      [closed, claimed] =
        together([
          fn -> Apiary.WorkItems.close(ctx.scope, work_item) end,
          fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
        ])

      assert {:ok, %WorkItem{state: :closed}} = closed
      assert match?({:ok, :none}, claimed) or taken([claimed]) == [run.id]

      assert %DispatchRun{state: :ended, end_cause: :closed} = Repo.get!(DispatchRun, run.id)

      # Whichever came first, the record written at the queue is the run's one record.
      assert [%Apiary.Runs.Run{id: ^record_id, number: ^number} = ended] =
               Repo.all(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id)

      assert {ended.state, ended.reason} == {"cancelled", "closed"}
    end
  end

  defp record!(%DispatchRun{id: id}),
    do: Repo.one!(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^id)

  test "of two next runs at once for one take in, the second waits on the work item, finds the first's run waiting and writes none",
       ctx do
    # queue_next/2 locks the work item before it reads the take in's runs, so the second
    # reads them once the first committed its run.
    work_item = work_item_fixture(ctx.scope)
    Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
    {:ok, first_run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

    Repo.update_all(from(r in DispatchRun, where: r.id == ^first_run.id),
      set: [state: :ended, end_cause: :lost]
    )

    {first, first_pid} = hold(fn -> Dispatches.queue_next(work_item, 1) end)
    assert {:ok, %DispatchRun{attempt: 2}} = first.result

    second = start(fn -> Repo.transact(fn -> {:ok, Dispatches.queue_next(work_item, 1)} end) end)

    await_blocked(second.backend, first_pid)
    commit(first)
    assert {:ok, {:error, :running}} = Task.await(second.task)

    assert Repo.all(
             from r in DispatchRun,
               where: r.work_item_id == ^work_item.id,
               order_by: r.attempt,
               select: {r.attempt, r.state}
           ) == [{1, :ended}, {2, :waiting}]
  end

  describe "one prebuild waits per collection, node pool and environment_ref" do
    test "of two queues at once for one ref, the second waits on the index and finds the first",
         ctx do
      pool = pool_fixture(ctx.scope)
      collection = collection!(ctx)

      {first, holder} = hold(fn -> Dispatches.queue_prebuild(collection, pool, "env-1") end)
      assert {:ok, run} = first.result

      second =
        start(fn ->
          Repo.transact(fn -> Dispatches.queue_prebuild(collection, pool, "env-1") end)
        end)

      await_blocked(second.backend, holder)
      commit(first)

      assert {:ok, %DispatchRun{id: id, environment_ref: "env-1"}} = Task.await(second.task)
      assert id == run.id
      assert prebuilds(collection) == [{:waiting, "env-1"}]

      # Another ref waits beside it.
      {:ok, _other} =
        Repo.transact(fn -> Dispatches.queue_prebuild(collection, pool, "env-2") end)

      assert waiting(collection, pool) == ~w(env-1 env-2)
    end

    @tag needs: [:factory, :registry]
    test "a lapse waits for a build of its ref queued under the record, then ends the claimed one superseded",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      collection = collection!(ctx)

      {:ok, run} = Repo.transact(fn -> Dispatches.queue_prebuild(collection, pool, "env-0") end)

      {:ok, %{dispatch: dispatch}} =
        Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

      # A Rebuild of the collection's target, held open once it locked the record and
      # queued a build of `env-0`.
      target = target!(ctx, "acme/shop")
      {first, holder} = hold(fn -> Apiary.Environments.rebuild(ctx.scope, target) end)
      assert first.result == {:ok, 1}

      sweep = start(fn -> Dispatches.sweep(dispatch.lease_until) end)
      await_blocked(sweep.backend, holder)
      commit(first)
      Task.await(sweep.task)

      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.get!(DispatchRun, run.id)
      assert prebuilds(collection) == [{:ended, "env-0"}, {:waiting, "env-0"}]
      assert %Dispatch{end_cause: :run_ended} = Repo.get!(Dispatch, dispatch.id)
    end

    # A Rebuild that holds an earlier batch's record and then locks a later one's never
    # waits on the sweep for good.
    @tag needs: [:factory, :registry]
    test "a sweep of more than one batch locks the records of every batch before its first",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

      # Two collections of `env-1`, on the paths `acme/a` and `acme/b`, with a record for
      # the pool and no prebuild.
      [low, high] =
        Enum.sort_by(
          [
            collection!(ctx, "A", "acme/a", environment_ref: "env-1"),
            collection!(ctx, "B", "acme/b", environment_ref: "env-1")
          ],
          & &1.id
        )

      for collection <- [low, high],
          do: :ok = record!(organisation_id, workspace_id, pool, collection)

      [low_target, high_target] = Enum.map([low, high], &target!(ctx, &1.target_path))

      # A free takes 500 lapsed dispatches a batch, by run id: the first batch holds
      # prebuilds of the higher collection only, the second one of the lower and one more
      # of the higher.
      ids = Enum.sort(for _ <- 1..502, do: Ecto.UUID.generate())
      {first_batch, [lower, last]} = Enum.split(ids, 500)
      highs = first_batch ++ [last]
      claimed_prebuilds!(ctx, key, pool, [{low, lower} | Enum.map(highs, &{high, &1})])

      # A Rebuild of the lower collection's target, held open: it holds that record.
      {first, holder} = hold(fn -> Apiary.Environments.rebuild(ctx.scope, low_target) end)
      assert first.result == {:ok, 1}

      sweep = start(rescued(fn -> Dispatches.sweep(Dispatches.now()) end))
      await_waited(sweep.backend, holder)

      # A Rebuild of the higher collection's target, in the same transaction, locks that
      # record, which the sweep took no lock on before the lower one's. The prebuild it
      # queued ends in that transaction, so none waits for the higher collection when the
      # sweep goes on.
      assert continue(first, fn ->
               {:ok, 1} = Apiary.Environments.rebuild(ctx.scope, high_target)

               Repo.update_all(
                 from(r in DispatchRun,
                   where: r.source_collection_id == ^high.id and r.state == :waiting
                 ),
                 set: [state: :ended, end_cause: :superseded]
               )
             end) == {1, nil}

      commit(first)

      assert Task.await(sweep.task) == [ctx.scope.workspace.id]

      superseded =
        Repo.all(
          from r in DispatchRun,
            where: r.id in ^[lower | highs] and r.end_cause == :superseded,
            select: r.id
        )

      assert length(superseded) == 501
      assert lower in superseded
      # One of the first batch waits again; the second batch finds it waiting.
      assert [again] = [lower | highs] -- superseded
      assert again in first_batch

      assert %DispatchRun{state: :waiting, environment_ref: "env-1"} =
               Repo.get!(DispatchRun, again)

      for collection <- [low, high],
          do: assert(waiting(collection, pool) == ["env-1"])

      assert Repo.aggregate(
               from(d in Dispatch,
                 where: d.dispatch_run_id in ^superseded and d.end_cause == :run_ended,
                 where: not is_nil(d.stale_at) and not is_nil(d.slot_freed_at)
               ),
               :count
             ) == 501
    end

    @tag needs: [:factory, :registry]
    test "key changes of two collections, a Rebuild, sweeps, lapses and claims of held runs together: no error, one prebuild waits per ref at most",
         ctx do
      pool = pool_fixture(ctx.scope)
      keys = [key!(ctx, pool), key!(ctx, pool)]
      first = collection!(ctx, "A")
      on = [connection: Repo.get!(Connection, first.connection_id)]
      # One target, of `A`, for both collections, as a listing's part makes it.
      collections = [first, collection!(ctx, "B", "acme/shop", [target_ref: "A"] ++ on)]
      {:ok, 2} = rebuild(ctx, "acme/shop").()

      raised =
        for round <- 1..15, reduce: [] do
          raised ->
            # A run held for the collections' target each round, whose claim queues its
            # build; a claim at a time long gone lapses at once, so the sweep of the same
            # round, or the next, finds claimed prebuilds of one collection and pool.
            _held = held!(ctx)
            back = DateTime.add(Dispatches.now(), -700, :second)
            dropped = if rem(round, 4) == 0, do: nil, else: "env-#{round}c"

            answers =
              [
                part: part(collections, "env-#{round}a"),
                part: part(collections, dropped),
                rebuild: rebuild(ctx, "acme/shop"),
                sweep: rescued(fn -> Dispatches.sweep(Dispatches.now()) end),
                lapsing_claim:
                  rescued(fn ->
                    Apiary.DispatchedRunsFixtures.walked_claim(Enum.at(keys, 0), back)
                  end),
                claim:
                  rescued(fn ->
                    Apiary.DispatchedRunsFixtures.walked_claim(Enum.at(keys, 1), Dispatches.now())
                  end)
              ]
              |> Enum.take(sides(6))
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            for collection <- collections do
              waiting = waiting(collection, pool)
              assert waiting == Enum.uniq(waiting), "round #{round}: #{inspect(waiting)}"
            end

            for {:part, answer} <- answers,
                do: assert(answer == {:ok, :accepted}, "round #{round}: #{inspect(answer)}")

            # A Rebuild after a part that dropped the ref finds no collection to build.
            for {:rebuild, answer} <- answers do
              assert match?({:ok, _}, answer) or answer == {:error, :not_found},
                     "round #{round}: #{inspect(answer)}"
            end

            raised ++ for({name, {:raised, message}} <- answers, do: {round, name, message})
        end

      assert raised == []
    end
  end

  describe "a claim that queues a build" do
    # A claim of `key`, each answer one of: a run taken, nothing, or `:unavailable`; what
    # it raised otherwise. A claim answers `:unavailable` for any error of the database,
    # a deadlock included, and logs that it could not be made: that log line is the
    # answer then, `{:failed, line}`.
    defp claim_answer(key) do
      rescued(fn ->
        {answer, log} =
          ExUnit.CaptureLog.with_log(fn ->
            Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())
          end)

        case {answer, Regex.run(~r/a claim could not be made[^\n]*/, log)} do
          {_answer, [line]} -> {:failed, line}
          {{:ok, _claimed}, nil} -> answer
          {{:error, :unavailable}, nil} -> answer
        end
      end)
    end

    # The environment record of `collection` for `pool`, with no build, committed.
    defp record!(organisation_id, workspace_id, pool, collection) do
      now = DateTime.utc_now()

      {1, _rows} =
        Repo.insert_all(Record, [
          %{
            id: Ecto.UUID.generate(),
            organisation_id: organisation_id,
            workspace_id: workspace_id,
            pool_id: pool.id,
            source_collection_id: collection.id,
            inserted_at: now,
            updated_at: now
          }
        ])

      :ok
    end

    # The environment records of `collection` for `pool`.
    defp records(collection, pool) do
      Repo.aggregate(
        from(e in Record,
          where: e.source_collection_id == ^collection.id and e.pool_id == ^pool.id
        ),
        :count
      )
    end

    @tag needs: [:factory, :registry]
    test "and a Rebuild at once, with lapsed prebuilds to free: no deadlock, one record, one build per ref",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

      raised =
        for round <- 1..15, reduce: [] do
          raised ->
            # A run held for a fresh target with no record for the pool, and a lapsed
            # claimed prebuild of another collection of that target, whose record the
            # claim's free locks before its runs.
            path = "acme/rebuild-#{round}"
            collection = collection!(ctx, "R#{round}", path)
            lapsed = collection!(ctx, "L#{round}", path)
            :ok = record!(organisation_id, workspace_id, pool, lapsed)
            :ok = claimed_prebuilds!(ctx, key, pool, [{lapsed, Ecto.UUID.generate()}])
            _held = held!(ctx, path)
            target = target!(ctx, path)

            answers =
              if rem(round, 2) == 1 do
                # The Rebuild held open once it wrote its prebuilds, the claim's free
                # waiting for its records, then the Rebuild commits.
                {rebuild, rebuild_backend} =
                  hold(fn -> Apiary.Environments.rebuild(ctx.scope, target) end)

                claim = start(claim_answer(key))
                await_blocked(claim.backend, rebuild_backend)
                commit(rebuild)
                [claim: Task.await(claim.task, 15_000), rebuild: rebuild.result]
              else
                [claim: claim_answer(key), rebuild: rebuild(ctx, path)]
                |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
                |> together()
              end

            assert {:rebuild, {:ok, _queued}} = List.keyfind(answers, :rebuild, 0)
            assert records(collection, pool) == 1

            for c <- [collection, lapsed] do
              waiting = waiting(c, pool)
              assert waiting == Enum.uniq(waiting), "round #{round}: #{inspect(waiting)}"
            end

            raised ++
              for {name, answer} <- answers,
                  not match?({:ok, _}, answer),
                  answer != {:error, :unavailable},
                  do: {round, name, answer}
        end

      assert raised == []
    end

    @tag needs: [:factory, :registry]
    test "and a Rebuild that holds the run counter: no deadlock, one record, one build per ref, numbers without gaps",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

      raised =
        for round <- 1..9, reduce: [] do
          raised ->
            # Two collections of one target, X the lower id, with a run held for it: the
            # claim and the Rebuild each queue a build of both.
            path = "acme/xy-#{round}"
            [low, high] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
            x = collection!(ctx, "X#{round}", path, id: low)
            y = collection!(ctx, "Y#{round}", path, id: high)
            _held = held!(ctx, path)
            target = target!(ctx, path)

            answers =
              case rem(round, 3) do
                0 ->
                  # Both let go together, with a lapsed prebuild of a third target that
                  # the claim's free sets waiting again, which takes a number.
                  z = collection!(ctx, "Z#{round}", "acme/z-#{round}")
                  :ok = record!(organisation_id, workspace_id, pool, z)
                  :ok = claimed_prebuilds!(ctx, key, pool, [{z, Ecto.UUID.generate()}])

                  [claim: claim_answer(key), rebuild: rebuild(ctx, path)]
                  |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
                  |> together()

                kind ->
                  # In round 1, 4 and 7, Y has its record for the pool before the race;
                  # in the others, the claim and the Rebuild both insert it.
                  if kind == 1, do: :ok = record!(organisation_id, workspace_id, pool, y)

                  # The Rebuild held open once it holds the counter and queued its
                  # builds, and the claim waiting for it; then the Rebuild commits. Should
                  # the two wait on each other, Postgres aborts the claim, which waited
                  # longer.
                  {rebuild, rebuild_backend} =
                    hold(fn -> Apiary.Environments.rebuild(ctx.scope, target) end)

                  claim = start(claim_answer(key))
                  await_waited(claim.backend, rebuild_backend)
                  commit(rebuild)
                  [claim: Task.await(claim.task, 15_000), rebuild: rebuild.result]
              end

            assert {:rebuild, {:ok, _queued}} = List.keyfind(answers, :rebuild, 0)
            assert records(x, pool) == 1
            assert records(y, pool) == 1
            assert [{_state, "env-0"}] = prebuilds(x)
            assert [{_state, "env-0"}] = prebuilds(y)

            numbers =
              Repo.all(
                from r in Apiary.Runs.Run,
                  where: r.workspace_id == ^workspace_id,
                  order_by: r.number,
                  select: r.number
              )

            assert numbers == Enum.to_list(1..length(numbers)), "round #{round}"

            raised ++
              for {name, answer} <- answers,
                  not match?({:ok, _}, answer),
                  answer != {:error, :unavailable},
                  do: {round, name, answer}
        end

      assert raised == []
    end

    test "and a listing's part at once, with a lapsed prebuild of a lower collection of the connection: no deadlock, the keys change, one build per ref",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      raised =
        for round <- 1..6, reduce: [] do
          raised ->
            path = "acme/part-#{round}"
            %{lapsed: lapsed, due: due} = lapsed_pair!(ctx, key, pool, path)
            changed = "part-#{round}"

            answers =
              [
                claim: claim_answer(key),
                part: part([lapsed, due], changed)
              ]
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            assert {:part, {:ok, :accepted}} in answers

            for collection <- [lapsed, due] do
              assert %Collection{environment_ref: ^changed} = Repo.get!(Collection, collection.id)
              waiting = waiting(collection, pool)
              assert waiting == Enum.uniq(waiting), "round #{round}: #{inspect(waiting)}"
            end

            raised ++
              for {name, answer} <- answers,
                  not match?({:ok, _}, answer),
                  answer != {:error, :unavailable},
                  do: {round, name, answer}
        end

      assert raised == []
    end

    # A run of a fresh work item of the workspace of `scope`, queued, then claimed by `key`
    # for `pool` 700 seconds ago, its lease lapsed at `lease_until`: the run of the queue.
    defp lapsed_run!(ctx, scope, key, pool, lease_until) do
      work_item = work_item_fixture(scope)
      Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
      {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      back = DateTime.add(Dispatches.now(), -700, :second)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [state: :claimed])

      {1, _rows} =
        Repo.insert_all(Dispatch, [
          %{
            id: Ecto.UUID.generate(),
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            dispatch_run_id: run.id,
            pool_id: pool.id,
            access_key_id: key.id,
            claimed_at: back,
            lease_until: %{DateTime.truncate(lease_until, :second) | microsecond: {0, 6}},
            inserted_at: back,
            updated_at: back
          }
        ])

      run
    end

    # An installed key of `node`, its public half remembered for `on_exit`.
    defp installed_key!(ctx, node, secrets \\ false) do
      %{access_key: key, pair: pair} = installed_key_fixture(node, allow_secrets: secrets)
      Agent.update(ctx.made, &%{&1 | public_keys: [pair.public_key | &1.public_keys]})
      key
    end

    @tag needs: [:factory, :registry]
    test "of the instance's pool and a sweep, with lapsed runs in two workspaces on other pools: no deadlock, numbers without gaps",
         ctx do
      # The instance's pool and gateway outlive the organisation: they go with the adapters.
      gateway = instance_gateway_fixture()
      pool = instance_pool_fixture()
      Agent.update(ctx.made, &%{&1 | adapters: [gateway.id, pool.id | &1.adapters]})
      _gateway_key = installed_key!(ctx, gateway, true)
      key = installed_key!(ctx, pool)

      # Two workspaces, A the lower id: the sweep takes A's counter, then B's.
      second = Apiary.OrganisationsFixtures.workspace_fixture(ctx.scope.organisation)

      [a, b] =
        Enum.sort_by([ctx.scope, %{ctx.scope | workspace: second}], & &1.workspace.id)

      # B: a run held for the instance pool's build of a collection of B, which the claim
      # queues, and so takes B's counter in its free.
      collection = collection!(%{ctx | scope: b}, "B", "acme/b")
      _held = held!(%{ctx | scope: b}, "acme/b")

      # A run of A claimed by the instance's pool, its lease lapsed a minute ago: the
      # claim's free sets it waiting again, and takes A's counter for its new number. The
      # sweep, at an earlier time, finds it not lapsed yet.
      now = Dispatches.now()
      _claimed = lapsed_run!(ctx, a, key, pool, DateTime.add(now, -60, :second))

      # A run of each workspace claimed by a pool of that workspace, deleted since, so the
      # instance's pool serves B; their leases lapsed ten minutes ago, which the sweep
      # sets waiting again, taking A's counter, then B's.
      for scope <- [a, b] do
        other = pool_fixture(scope)

        _run =
          lapsed_run!(
            ctx,
            scope,
            key!(%{ctx | scope: scope}, other),
            other,
            DateTime.add(now, -600, :second)
          )

        {1, _rows} =
          Repo.update_all(from(n in Node, where: n.id == ^other.id), set: [deleted_at: now])
      end

      # The claim paused inside its free, once it holds the counters it takes before its
      # records: a transaction that inserted the record of the collection for the pool,
      # not committed, on which the claim's insert of that record waits.
      {insert, insert_backend} =
        hold(fn ->
          :ok = record!(b.organisation.id, b.workspace.id, pool, collection)
        end)

      claim = start(claim_answer(key))
      await_blocked(claim.backend, insert_backend)

      # The sweep then waits on the claim at A's counter, which the claim locked with B's in
      # one pass. Were the claim to hold only B's, the sweep would take A's and wait on B's,
      # and the claim, once the record commits, would wait on A's: Postgres would abort one
      # of them (40P01).
      sweep = start(rescued(fn -> Dispatches.sweep(DateTime.add(now, -300, :second)) end))
      await_blocked(sweep.backend, claim.backend)
      commit(insert)

      assert {:ok, _claimed} = Task.await(claim.task, 15_000)
      assert [_ | _] = Task.await(sweep.task, 15_000)

      for scope <- [a, b] do
        numbers =
          Repo.all(
            from r in Apiary.Runs.Run,
              where: r.workspace_id == ^scope.workspace.id,
              order_by: r.number,
              select: r.number
          )

        assert numbers == Enum.to_list(1..length(numbers)), inspect(numbers)
      end
    end
  end

  describe "a claim that frees a lapsed prebuild of a lower collection of a connection" do
    # A Backlog switch of the pair's target off, or an unassign of the pair from the
    # workspace: each holds the connection `FOR SHARE`, then both collections, by id, in
    # one statement, and writes them. Its result, or what it raised.
    defp change_pair(ctx, :switch, pair),
      do: rescued(fn -> Collections.set_backlog(ctx.scope, pair.target, false) end)

    defp change_pair(ctx, :assign, pair) do
      ids = [pair.lapsed.id, pair.due.id]
      rescued(fn -> Collections.assign_collections(ctx.scope, pair.connection, ids, nil) end)
    end

    # Whether `change` wrote both collections of `pair`.
    defp written?(:switch, pair),
      do: Enum.all?([pair.lapsed, pair.due], &(Repo.get!(Collection, &1.id).backlog == false))

    defp written?(:assign, pair),
      do: Enum.all?([pair.lapsed, pair.due], &is_nil(Repo.get!(Collection, &1.id).workspace_id))

    # The dispatches of the prebuilds of `collection`.
    defp leases(collection) do
      from d in Dispatch,
        join: r in DispatchRun,
        on: r.id == d.dispatch_run_id,
        where: r.source_collection_id == ^collection.id
    end

    # Moves the lease of the lapsed prebuild of `collection` past now: `{the time it
    # lapsed at, the dispatches of its prebuilds}`. A claim's first read then finds it
    # live, and does not hold its collection.
    defp lease_ahead!(collection) do
      leases = leases(collection)
      lapsed_until = Repo.one!(from d in leases, select: max(d.lease_until))
      future = Dispatches.lease_until(Dispatches.now())
      {1, _rows} = Repo.update_all(leases, set: [lease_until: future])
      {lapsed_until, leases}
    end

    # Another claim of `pool` by `key`, held open: it holds the pool's row, and, in the
    # same transaction, the lease of `leases` lapses again at `lapsed_until`. A claim
    # that starts now reads the lease as live, then waits at the pool's row. The pool has
    # one slot, which the live lease takes up, so the other claim takes no run.
    defp hold_other_claim(key, leases, lapsed_until) do
      {other, other_backend} =
        hold(fn -> Dispatches.claim(key, Dispatches.now()) end)

      assert other.result == {:ok, :none}
      continue(other, fn -> Repo.update_all(leases, set: [lease_until: lapsed_until]) end)
      {other, other_backend}
    end

    test "and switches and assigns of the pair at once: no deadlock, both written", ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      raised =
        for round <- 1..12, reduce: [] do
          raised ->
            change = Enum.at([:switch, :assign], rem(round, 2))
            pair = lapsed_pair!(ctx, key, pool, "acme/#{change}-#{round}")

            answers =
              [claim: claim_answer(key), change: change_pair(ctx, change, pair)]
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            assert {:change, {:ok, 2}} in answers, "round #{round}: #{inspect(answers)}"
            assert written?(change, pair)

            raised ++
              for {name, answer} <- answers,
                  not match?({:ok, _}, answer),
                  answer != {:error, :unavailable},
                  do: {round, name, answer}
        end

      assert raised == []
    end

    for {change, name} <- [switch: "a Backlog switch", assign: "an assign"] do
      @tag needs: [:factory, :registry]
      test "and takes it again while #{name} holds that collection: no deadlock, both written",
           ctx do
        %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

        raised =
          for round <- 1..3, reduce: [] do
            raised ->
              # A fresh pool each round, so the take finds the lapsed prebuild first, of
              # one slot, which the lapsed prebuild's dispatch takes up until its lease
              # lapses.
              # `lapsed`, the lower id, has a claimed prebuild of `env-1`, its
              # collection's ref, whose lease has not lapsed yet; `due` has a run held
              # for its build.
              pool = pool_fixture(ctx.scope, instance_limit: 1)
              key = key!(ctx, pool)
              pair = lapsed_pair!(ctx, key, pool, "acme/missed-#{unquote(change)}-#{round}")
              :ok = record!(organisation_id, workspace_id, pool, pair.lapsed)
              {lapsed_until, leases} = lease_ahead!(pair.lapsed)

              # The claim holds `due` `FOR SHARE` with its collections, finds no lapsed
              # prebuild then, and waits at the pool's row.
              {other, other_backend} = hold_other_claim(key, leases, lapsed_until)
              claim = start(claim_answer(key))
              await_blocked(claim.backend, other_backend)

              # The change's statement holds `lapsed`, then waits at `due`, which both
              # claims hold `FOR SHARE`.
              changing = start(change_pair(ctx, unquote(change), pair))
              await_blocked(changing.backend, other_backend)

              # The claim's free sets the lapsed prebuild waiting again, and its take
              # claims it: that second write locks `lapsed` `FOR KEY SHARE` for its
              # foreign key.
              commit(other)

              answers = [
                claim: Task.await(claim.task, 15_000),
                change: Task.await(changing.task, 15_000)
              ]

              failed =
                for {name, answer} <- answers,
                    answer != {:ok, 2} and not match?({:ok, %{}}, answer),
                    do: {round, name, answer}

              if failed == [] do
                # The claim took the lapsed prebuild again: a second dispatch, and
                # claimed.
                assert Repo.aggregate(leases, :count) == 2, "round #{round}"
                assert prebuilds(pair.lapsed) == [{:claimed, "env-1"}], "round #{round}"
                assert written?(unquote(change), pair)
              end

              raised ++ failed
          end

        assert raised == []
      end
    end

    # A held side of `name` that locks `collection` and writes it, as the claim's take
    # writes the collection's lapsed prebuild again.
    defp holder(:part, collection), do: part([collection], "env-1")

    defp holder(:disconnect, collection) do
      connection = Repo.get!(Connection, collection.connection_id)
      key_scope = listing_key!(connection)

      fn ->
        Apiary.Adapters.Collections.disconnect(key_scope, %{
          connection_id: connection.public_id,
          collection_ref: collection.external_ref
        })
      end
    end

    for {holder, name, held} <- [
          {:part, "a listing's part", {:ok, :accepted}},
          {:disconnect, "a disconnect", {:ok, :disconnected}}
        ] do
      @tag needs: [:factory, :registry]
      test "and takes it again while #{name} holds that collection: the claim does not wait for it",
           ctx do
        %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

        for round <- 1..3 do
          # A collection alone on its connection, which the claim does not hold, with a
          # claimed prebuild of `env-1`, its ref, whose lease has not lapsed yet.
          pool = pool_fixture(ctx.scope, instance_limit: 1)
          key = key!(ctx, pool)
          path = "acme/held-#{round}"
          lapsed = collection!(ctx, "P#{round}", path, environment_ref: "env-1")
          :ok = record!(organisation_id, workspace_id, pool, lapsed)
          :ok = claimed_prebuilds!(ctx, key, pool, [{lapsed, Ecto.UUID.generate()}])
          {lapsed_until, leases} = lease_ahead!(lapsed)

          {other, other_backend} = hold_other_claim(key, leases, lapsed_until)
          claim = start(claim_answer(key))
          await_blocked(claim.backend, other_backend)

          # The held side, open once it wrote the collection: a part holds it by ref
          # (`hold_live/2`), a disconnect by adapter, connection and ref (`lock_live/3`).
          {held, held_backend} = hold(holder(unquote(holder), lapsed))
          assert held.result == unquote(Macro.escape(held))

          # The claim's take writes the lapsed prebuild again, which locks the collection
          # `FOR KEY SHARE` for its foreign key: the held side's lock lets it through, so
          # the claim ends its transaction without waiting on the held side.
          commit(other)
          refute_blocked(claim.backend, held_backend)
          commit(held)

          answer = Task.await(claim.task, 15_000)
          assert match?({:ok, %{}}, answer), "round #{round}: #{inspect(answer)}"
          assert prebuilds(lapsed) == [{:claimed, "env-1"}], "round #{round}"
        end
      end
    end
  end

  describe "a claim of a run held for its build" do
    @describetag needs: [:factory, :registry]

    # The image the build of `round` records: under the registry's place of its
    # organisation, the only place a claim gives an image from.
    defp built(round), do: registry_image(round.build.organisation_id, String.duplicate("5e", 32))

    # A collection of the round's target `path` with `env-0`, a run held for its build,
    # and the build claimed by `key`: committed.
    defp build_claimed!(ctx, key, path) do
      collection = collection!(ctx, path, path)
      run = held!(ctx, path)

      assert {:ok, %{run: %DispatchRun{step: "prebuild"} = build}} =
               Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

      assert build.source_collection_id == collection.id
      %{collection: collection, run: run, build: build}
    end

    # The build of `round` recorded, as `Apiary.Dispatches.Built` records it: the record
    # `FOR UPDATE`, then the image.
    defp record_build(round) do
      fn ->
        Repo.transact(fn ->
          build = Repo.get!(DispatchRun, round.build.id)
          _record = Apiary.Environments.lock_record(build.pool_id, build.source_collection_id)

          :ok =
            Apiary.Environments.record_build(
              build,
              %{
                image: built(round),
                size: 1_048_576,
                commit: "4b7d0a3f",
                environment_ref: "env-0"
              },
              %{system: "code.example.com", path: round.collection.target_path},
              Dispatches.now()
            )

          {:ok, :recorded}
        end)
      end
    end

    # What a claim of `key` took: the held run with `built/1`, nothing, or, for `allowed`,
    # a prebuild; never the held run in the pool's default image.
    defp assert_claim(answer, round, allowed \\ []) do
      case answer do
        {:ok, :none} ->
          :none

        {:ok, %{run: %DispatchRun{id: id}, registered: registered}} ->
          if id == round.run.id do
            assert registered.configured_image == built(round)
            :held_run
          else
            assert %DispatchRun{step: "prebuild"} = Repo.get!(DispatchRun, id)
            assert :prebuild in allowed
            :prebuild
          end
      end
    end

    # Ends what waits of the round, so the next round's claim takes the next build.
    defp end_round!(round) do
      {_count, _rows} =
        Repo.update_all(
          from(r in DispatchRun,
            where: r.source_collection_id == ^round.collection.id or r.id == ^round.run.id,
            where: fragment("? = 'waiting'", r.state)
          ),
          set: [state: :ended, end_cause: :collection_ended]
        )
    end

    test "and the build's record at once: the claim takes the run in the built image, or nothing",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/built-#{n}")

        [recorded, claimed] =
          together([
            record_build(round),
            fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
          ])

        assert recorded == {:ok, :recorded}

        case assert_claim(claimed, round) do
          :held_run ->
            :ok

          :none ->
            assert_claim(Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()), round)
        end

        assert %DispatchRun{state: :claimed} = Repo.get!(DispatchRun, round.run.id)
        end_round!(round)
      end
    end

    test "and a key change at once: the run stays held, and one build waits per ref", ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/key-#{n}")

        [changed, claimed] =
          together([
            part([round.collection], "env-#{n}"),
            fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
          ])

        assert changed == {:ok, :accepted}
        assert_claim(claimed, round, [:prebuild])
        assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, round.run.id)

        waiting = waiting(round.collection, pool)
        assert waiting == Enum.uniq(waiting)

        # The next claim queues the new ref's build, if the first did not, and the run
        # stays held.
        assert_claim(Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()), round, [
          :prebuild
        ])

        assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, round.run.id)
        end_round!(round)
      end
    end

    test "and a release of its build at once: one release, the run stays held, one build waits",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/release-#{n}")
        dispatch = Repo.one!(from d in Dispatch, where: d.dispatch_run_id == ^round.build.id)

        [released, claimed] =
          together([
            fn -> Dispatches.release(key, dispatch.public_id, %{reason: "No machine."}) end,
            fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
          ])

        assert released == :ok
        assert_claim(claimed, round, [:prebuild])
        assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, round.run.id)
        assert %Dispatch{end_cause: :released} = Repo.get!(Dispatch, dispatch.id)

        live =
          Repo.all(
            from r in DispatchRun,
              where: r.source_collection_id == ^round.collection.id,
              where: r.state in [:waiting, :claimed],
              select: r.environment_ref
          )

        assert live == ["env-0"]
        end_round!(round)
      end
    end

    test "and a close of its work item at once: the run ends closed once, never taken", ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/close-#{n}")
        work_item = Repo.get!(WorkItem, round.run.work_item_id)

        [closed, claimed] =
          together([
            fn -> Apiary.WorkItems.close(ctx.scope, work_item) end,
            fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
          ])

        assert {:ok, %WorkItem{state: :closed}} = closed
        assert {:ok, :none} = claimed

        assert %DispatchRun{state: :ended, end_cause: :closed} =
                 Repo.get!(DispatchRun, round.run.id)

        end_round!(round)
      end
    end
  end

  describe "a sweep that ends a deleted pool's waiting prebuild" do
    @describetag needs: [:factory, :registry]

    # The sweep at `now`, its changes, or `{:failed, line}` for the log line of a
    # prebuild whose end raised (a deadlock among them), or what it raised.
    defp sweep_answer do
      rescued(fn ->
        {answer, log} =
          ExUnit.CaptureLog.with_log(fn -> Dispatches.sweep(Dispatches.now()) end)

        case Regex.run(~r/prebuild end failed[^\n]*/, log) do
          [line] -> {:failed, line}
          nil -> {:ok, answer}
        end
      end)
    end

    test "and a claim that queues the held run's build, a Rebuild and a listing's part at once: no deadlock, it ends lost",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      raised =
        for round <- 1..8, reduce: [] do
          raised ->
            # A deleted pool's waiting prebuild of a collection whose target has a run
            # held for the live pool's build, which the claim queues.
            path = "acme/deleted-#{round}"
            collection = collection!(ctx, "X#{round}", path)
            deleted = pool_fixture(ctx.scope)

            {:ok, prebuild} =
              Repo.transact(fn -> Dispatches.queue_prebuild(collection, deleted, "env-0") end)

            {1, _rows} =
              Repo.update_all(from(n in Node, where: n.id == ^deleted.id),
                set: [deleted_at: DateTime.utc_now()]
              )

            _held = held!(ctx, path)

            answers =
              [
                sweep: sweep_answer(),
                claim: claim_answer(key),
                rebuild: rebuild(ctx, path),
                part: part([collection], "env-0")
              ]
              |> Enum.take(sides(4))
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            assert %DispatchRun{state: :ended, end_cause: :lost} =
                     Repo.get!(DispatchRun, prebuild.id)

            waiting = waiting(collection, pool)
            assert waiting == Enum.uniq(waiting), "round #{round}: #{inspect(waiting)}"

            raised ++
              for {name, answer} <- answers,
                  not match?({:ok, _}, answer),
                  answer != {:error, :unavailable},
                  do: {round, name, answer}
        end

      assert raised == []
    end
  end
end

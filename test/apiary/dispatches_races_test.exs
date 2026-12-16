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
  # The first waiting run of a target with no image that a claim of a pool takes is given
  # the build of the target's environment image (`Apiary.Environments.claim_image/3`):
  # two claims of one pool take turns at the pool's row, and two claims of two pools of
  # one CPU architecture take turns at the record of the collection for that
  # architecture, so one run of a target builds for an architecture at a time, and the
  # target's other runs of that architecture wait on it (`Apiary.Environments.held/1`),
  # never taken while they are held. A claim holds no
  # collection: it writes the build on its run of the queue, which locks the collection
  # `FOR KEY SHARE` for its foreign key, so a key change, an assign, a Backlog switch or a
  # disconnect that holds the collection never holds the claim back. A Rebuild marks the
  # image stale and queues nothing. Every path takes its locks in the one order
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
  alias Apiary.Adapters.{Collection, Collections, Connection, Grant}
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Harnesses.RunHarness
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
  defp collection!(ctx, ref, path \\ "acme/shop", opts \\ []) do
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
  # ref: `lapsed`, the lower id, whose `environment_ref` `env-1` a run of the target
  # builds for `pool`, claimed by `key` long ago, its lease lapsed (`lapsed_build!/4`),
  # and `due`, whose `env-0` no run builds. A claim of the pool frees the lapsed run,
  # which waits again, and gives it the build of `lapsed` again, the target's first
  # collection by id: its write locks `lapsed` `FOR KEY SHARE`. With the target's row,
  # for a Backlog switch.
  defp lapsed_pair!(ctx, key, pool, path) do
    connection = ticket_connection_fixture(ctx.scope)
    Agent.update(ctx.made, &%{&1 | adapters: [connection.adapter_id | &1.adapters]})
    [low, high] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
    on = [connection: connection]
    lapsed = collection!(ctx, "L-" <> path, path, [id: low, environment_ref: "env-1"] ++ on)
    due = collection!(ctx, "D-" <> path, path, [id: high, target_ref: "L-" <> path] ++ on)
    run = lapsed_build!(ctx, key, pool, lapsed)
    target = Collection.target(lapsed)
    :ok = Target.insert_new(ctx.scope.organisation.id, ctx.scope.workspace.id, [target])

    %{
      connection: connection,
      lapsed: lapsed,
      due: due,
      run: run,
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

  # A member's Rebuild of the target `path` (`Apiary.Environments.rebuild/2`): the
  # records of its collections that keep an image marked stale, of every architecture.
  # Its result, or what it raised.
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

  # The runs claimed or handed over whose build is not over that build an
  # `environment_ref` of `collection`, `{environment_arch, environment_ref}`, sorted: one
  # at most for each architecture and ref.
  defp live_builds(collection) do
    Repo.all(
      from r in DispatchRun,
        where: r.source_collection_id == ^collection.id,
        where: r.state in [:claimed, :handed_over] and is_nil(r.build_over_at),
        order_by: [r.environment_arch, r.environment_ref],
        select: {r.environment_arch, r.environment_ref}
    )
  end

  # The CPU architecture of a run queued on the default machine type, which every run
  # here is.
  defp arch, do: DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

  # Whether the waiting run `id` is held on a run that builds its target's image.
  defp held?(id) do
    Repo.exists?(
      from r in DispatchRun,
        as: :run,
        where: r.id == ^id,
        where: exists(Apiary.Environments.held(arch()))
    )
  end

  # A run of a fresh work item of the target of `collection`, queued, then claimed by
  # `key` for `pool` 700 seconds ago with the build of the collection's `environment_ref`,
  # its lease lapsed: the run of the queue. A claim's free sets it waiting again.
  defp lapsed_build!(ctx, key, pool, collection) do
    back = DateTime.add(Dispatches.now(), -700, :second)

    run =
      lapsed_run!(ctx, ctx.scope, key, pool, Dispatches.lease_until(back),
        target_system: "code.example.com",
        target_path: collection.target_path
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [
          source_collection_id: collection.id,
          pool_id: pool.id,
          environment_ref: collection.environment_ref,
          environment_ref_at: back,
          environment_arch: arch()
        ]
      )

    Repo.get!(DispatchRun, run.id)
  end

  # A run of a fresh work item of the workspace of `scope`, with `attrs`, queued, then
  # claimed by `key` for `pool` 700 seconds ago, its lease lapsed at `lease_until`: the
  # run of the queue.
  defp lapsed_run!(ctx, scope, key, pool, lease_until, attrs \\ []) do
    work_item = work_item_fixture(scope, Map.new(attrs))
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

  # A waiting run of a fresh work item in Explore whose target is `acme/shop` or `path` on
  # `code.example.com`, as a collection's of `collection!/3`: a claim of a pool with no
  # image of that target gives it the build, or holds it on the run that builds.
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

    assert [%DispatchRun{state: :waiting, machine_type: ^to} = run] =
             Repo.all(from r in DispatchRun, where: r.work_item_id == ^id)

    assert run.process_version_id == after_change.id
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
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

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

  describe "a claim that gives the build" do
    # A claim of `key`, each answer one of: a run taken, nothing, or `:unavailable`; what
    # it raised otherwise. A claim answers `:unavailable` for any error of the database,
    # a deadlock included, and logs that it could not be made: that log line is the
    # answer then, `{:failed, line}`. One such refusal is `:unavailable`: a change of
    # the target's collections that commits after the claim gave a run the build and
    # before it registered it leaves the run no destination in the registry, as the
    # rights read the collections again, so the claim is rolled back and its caller
    # claims again.
    defp claim_answer(key) do
      rescued(fn ->
        {answer, log} =
          ExUnit.CaptureLog.with_log(fn ->
            Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())
          end)

        case {answer, Regex.run(~r/a claim could not be made[^\n]*/, log)} do
          {{:error, :unavailable}, [line]} ->
            if line =~ "has no destination in the registry",
              do: {:error, :unavailable},
              else: {:failed, line}

          {_answer, [line]} ->
            {:failed, line}

          {{:ok, _claimed}, nil} ->
            answer

          {{:error, :unavailable}, nil} ->
            answer
        end
      end)
    end

    # The environment record of `collection` for the architecture of the runs here,
    # committed: with no build, or with `image` built for the collection's
    # `environment_ref` and target.
    defp record!(organisation_id, workspace_id, collection, image \\ nil) do
      now = DateTime.utc_now()

      built =
        if image,
          do: %{
            image: image,
            size: 1_048_576,
            commit: "4b7d0a3f",
            built_at: now,
            reported_ref: collection.environment_ref,
            built_ref: collection.environment_ref,
            built_target_system: collection.target_system,
            built_target_path: collection.target_path
          },
          else: %{}

      {1, _rows} =
        Repo.insert_all(Record, [
          Map.merge(
            %{
              id: Ecto.UUID.generate(),
              organisation_id: organisation_id,
              workspace_id: workspace_id,
              arch: arch(),
              source_collection_id: collection.id,
              inserted_at: now,
              updated_at: now
            },
            built
          )
        ])

      :ok
    end

    # The environment records of `collection`.
    defp records(collection) do
      Repo.aggregate(from(e in Record, where: e.source_collection_id == ^collection.id), :count)
    end

    # What did not go as a claim, a Rebuild, a part or a sweep may answer: `{round, name,
    # answer}` for each.
    defp failed(answers, round) do
      for {name, answer} <- answers,
          not match?({:ok, _}, answer),
          answer != {:error, :unavailable},
          do: {round, name, answer}
    end

    @tag needs: [:factory, :registry]
    test "of many claims by two pools of one architecture of three runs of a target with no image: one run builds, and the other two wait on it",
         ctx do
      first = pool_fixture(ctx.scope)
      second = pool_fixture(ctx.scope)
      keys = [key!(ctx, first), key!(ctx, second), key!(ctx, first), key!(ctx, second)]

      for round <- 1..3 do
        path = "acme/pools-#{round}"
        collection = collection!(ctx, "P#{round}", path)
        runs = for _ <- 1..3, do: held!(ctx, path)

        answers = claims(Enum.take(Stream.cycle(keys), sides(6)))
        assert Enum.all?(answers, &match?({:ok, _}, &1)), "round #{round}: #{inspect(answers)}"
        assert [id] = taken(answers), "round #{round}: #{inspect(answers)}"

        assert %DispatchRun{environment_ref: "env-0"} = taken_run = Repo.get!(DispatchRun, id)
        assert DispatchRun.builds?(taken_run)
        assert live_builds(collection) == [{arch(), "env-0"}]
        assert records(collection) == 1

        for left <- Enum.map(runs, & &1.id) -- [id] do
          assert %DispatchRun{state: :waiting, environment_ref: nil} =
                   Repo.get!(DispatchRun, left)

          assert held?(left), "round #{round}: #{left} not held"
        end
      end

      workspace_id = ctx.scope.workspace.id

      assert Repo.aggregate(
               from(r in DispatchRun,
                 where: r.step == "prebuild" and r.workspace_id == ^workspace_id
               ),
               :count
             ) == 0
    end

    @tag needs: [:factory, :registry]
    test "of two pools of one architecture, the second while the first is open after it gave the build: the second does not wait and passes the run, and a claim after the first commits holds it",
         ctx do
      pools = [pool_fixture(ctx.scope), pool_fixture(ctx.scope)]
      [a, b] = Enum.map(pools, &key!(ctx, &1))

      for round <- 1..4 do
        path = "acme/arch-#{round}"
        collection = collection!(ctx, "A#{round}", path)
        builder = held!(ctx, path)
        waiting = held!(ctx, path)
        :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
        {first, second} = if rem(round, 2) == 1, do: {a, b}, else: {b, a}

        # The first claim gave its run the build, and has not committed.
        {held, held_backend} = hold(fn -> Dispatches.claim(first, Dispatches.now()) end)

        assert {:ok, %{run: %DispatchRun{id: id} = build}} = held.result,
               "round #{round}: #{inspect(held.result)}"

        assert id == builder.id
        assert DispatchRun.builds?(build)

        # The second reads no live build, finds the build lock taken, and passes the
        # other run without waiting on the first.
        claim = start(claim_answer(second))
        refute_blocked(claim.backend, held_backend)
        assert Task.await(claim.task, 15_000) == {:ok, :none}, "round #{round}"

        assert %DispatchRun{state: :waiting, environment_ref: nil, source_collection_id: nil} =
                 Repo.get!(DispatchRun, waiting.id)

        commit(held)

        # A claim after the first commits reads its build and holds the run.
        assert claim_answer(second).() == {:ok, :none}, "round #{round}"
        assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, waiting.id)
        assert held?(waiting.id), "round #{round}"
        assert live_builds(collection) == [{arch(), "env-0"}]
        assert records(collection) == 1
      end
    end

    # The record of `collection` locked `FOR UPDATE NOWAIT` from the test's connection, and
    # let go at once: `:ok`, or the code of the error when another transaction holds it.
    defp lock_now(collection) do
      case Repo.query(
             "SELECT id FROM environments WHERE source_collection_id = $1 FOR UPDATE NOWAIT",
             [Ecto.UUID.dump!(collection.id)]
           ) do
        {:ok, %{num_rows: 1}} -> :ok
        {:error, %Postgrex.Error{postgres: %{code: code}}} -> code
      end
    end

    # Whether the test's connection takes the build lock of the target of `collection` in
    # its workspace for the architecture of the runs here, and lets it go at once: false
    # while another transaction holds it (`Apiary.Environments.claim_image/3`).
    defp build_lock_free?(collection) do
      target = %{system: collection.target_system, path: collection.target_path}

      %{rows: [[taken]]} =
        Repo.query!(
          "SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))",
          [Apiary.Environments.build_lock(collection.workspace_id, target, arch())]
        )

      taken
    end

    @tag needs: [:factory, :registry]
    test "a claim that passes a run whose build another claim is giving holds neither the record nor the build lock",
         ctx do
      [a, b] = for _ <- 1..2, do: key!(ctx, pool_fixture(ctx.scope))
      collection = collection!(ctx, "H", "acme/held")
      builder = held!(ctx, "acme/held")
      waiting = held!(ctx, "acme/held")
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      {first, _first_backend} = hold(fn -> Dispatches.claim(a, Dispatches.now()) end)
      assert {:ok, %{run: %DispatchRun{id: id}}} = first.result
      assert id == builder.id
      refute build_lock_free?(collection)

      # The second claim, held open after it passed the run.
      {second, _second_backend} = hold(fn -> Dispatches.claim(b, Dispatches.now()) end)
      assert second.result == {:ok, :none}

      # As the second claim's open transaction reads the run: waiting, with no build.
      assert continue(second, fn ->
               %DispatchRun{state: state, source_collection_id: collection_id} =
                 Repo.get!(DispatchRun, waiting.id)

               {state, collection_id}
             end) == {:waiting, nil}

      commit(first)

      # With the second claim still open, the test's connection takes both locks.
      assert build_lock_free?(collection)
      assert lock_now(collection) == :ok
      commit(second)
    end

    @tag needs: [:factory, :registry]
    test "of two pools of one architecture, the second after a collection of the target with a lower id is listed while the first is open after it gave the build: the second gives no build",
         ctx do
      [a, b] = for _ <- 1..2, do: key!(ctx, pool_fixture(ctx.scope))
      [low, high] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])
      x = collection!(ctx, "X", "acme/listed", id: high)
      builder = held!(ctx, "acme/listed")
      waiting = held!(ctx, "acme/listed")
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      # The first claim gave its run the build of X, and has not committed.
      {first, first_backend} = hold(fn -> Dispatches.claim(a, Dispatches.now()) end)
      assert {:ok, %{run: %DispatchRun{id: id} = build}} = first.result
      assert id == builder.id
      assert DispatchRun.builds?(build)
      refute build_lock_free?(x)

      # Y is listed with the target, committed, and sorts before X: the target's first
      # collection is now Y.
      y = collection!(ctx, "Y", "acme/listed", id: low, environment_ref: "env-1")
      assert y.id < x.id
      refute build_lock_free?(y)

      # The second claim reads no live build, finds the target's build lock taken, and
      # passes the other run without waiting on the first.
      claim = start(claim_answer(b))
      refute_blocked(claim.backend, first_backend)
      assert Task.await(claim.task, 15_000) == {:ok, :none}

      assert %DispatchRun{state: :waiting, environment_ref: nil, source_collection_id: nil} =
               Repo.get!(DispatchRun, waiting.id)

      commit(first)

      # One run of the target builds, and the other waits on it.
      runs = Enum.map([builder, waiting], &Repo.get!(DispatchRun, &1.id))
      assert [%DispatchRun{id: ^id}] = Enum.filter(runs, &DispatchRun.builds?/1)
      assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, waiting.id)
      assert held?(waiting.id)
      assert live_builds(x) == [{arch(), "env-0"}]
      assert live_builds(y) == []
      assert records(y) == 0
    end

    # Gives the waiting run `run` a walk of the Qory harness's `main` whose read failed a
    # moment ago: a claim reads that harness again only 30 seconds later, so it leaves the
    # run waiting (`Apiary.Dispatches.HarnessReads.at_claim/3`), after it read the run's
    # image.
    defp unread_harness!(%DispatchRun{id: id}) do
      now = DateTime.utc_now()
      git = Apiary.Harnesses.Qory.git()
      Repo.delete_all(from h in RunHarness, where: h.dispatch_run_id == ^id)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^id),
          set: [process_version_id: nil]
        )

      Repo.insert!(%RunHarness{
        dispatch_run_id: id,
        state: :resolved,
        origin: :setting,
        workflow: "explore-a-ticket",
        document: %{"extends" => %{"git" => git, "ref" => "main", "stack" => "software"}},
        read_failed_at: now,
        inserted_at: now,
        updated_at: now
      })

      :ok
    end

    # Claims of `key` one after another until one takes nothing.
    defp claim_until_none(key, round) do
      case claim_answer(key).() do
        {:ok, :none} -> :ok
        {:ok, %{run: %DispatchRun{}}} -> claim_until_none(key, round)
        other -> flunk("round #{round}: #{inspect(other)}")
      end
    end

    @tag needs: [:factory, :registry]
    test "two pools' claims at once, each giving one target's build to a run whose harness it cannot read yet, then picking the other target's run: no deadlock, and each target gets one build",
         ctx do
      [a, b] = for _ <- 1..2, do: key!(ctx, pool_fixture(ctx.scope))

      raised =
        for round <- 1..8, reduce: [] do
          raised ->
            [one, two] =
              for n <- 1..2, do: collection!(ctx, "D#{n}-#{round}", "acme/d#{n}-#{round}")

            # Oldest first: a run of each target that a claim gives the build and then
            # leaves waiting for its harness, then a run of the second target, then one of
            # the first. Two claims at once each take one of the first two runs, and go on
            # to the run of the other target.
            unread = for c <- [one, two], do: held!(ctx, c.target_path)
            _two_next = held!(ctx, two.target_path)
            _one_next = held!(ctx, one.target_path)
            :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
            Enum.each(unread, &unread_harness!/1)

            answers = together([claim_answer(a), claim_answer(b)])

            # Later claims give each target the build its runs still wait on.
            claim_until_none(a, round)

            for c <- [one, two] do
              assert live_builds(c) == [{arch(), "env-0"}], "round #{round}: #{inspect(answers)}"
            end

            # The runs left waiting end, so the next round's claims start from its runs.
            {_count, _rows} =
              Repo.update_all(
                from(r in DispatchRun,
                  where: r.workspace_id == ^ctx.scope.workspace.id,
                  where: fragment("? = 'waiting'", r.state)
                ),
                set: [state: :ended, end_cause: :collection_ended]
              )

            raised ++
              for answer <- answers,
                  not match?({:ok, _}, answer),
                  do: {round, answer}
        end

      assert raised == []
    end

    # A gateway of the scope's workspace whose key has the stored-secrets flag, as a run
    # with a model provider needs, with `pool` pointed at it; the key's public half
    # remembered for `on_exit`.
    defp secrets_gateway!(ctx, pool) do
      gateway = gateway_fixture(ctx.scope)
      %{pair: pair} = enrolled_key_fixture(ctx.scope, gateway, %{allow_secrets: true})
      Agent.update(ctx.made, &%{&1 | public_keys: [pair.public_key | &1.public_keys]})

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^pool.id),
          set: [gateway_choice: :named, gateway_id: gateway.id]
        )

      gateway
    end

    # Every key of `provider` in cooldown for an hour, or, with `false`, out of it.
    defp cooling!(provider, cooling?) do
      until = DateTime.add(DateTime.utc_now(), if(cooling?, do: 3600, else: -1), :second)

      for key <- ["main", "spare"],
          do: Apiary.ModelKeysFixtures.key_state!(provider, key, until: until)

      :ok
    end

    @tag needs: [:factory, :registry]
    test "a claim that gave a build to a run that then waits for its keys gives no second build, and a Rebuild of the second target does not wait on it",
         ctx do
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      _gateway = secrets_gateway!(ctx, pool)

      {:ok, provider} =
        Apiary.Connections.create_provider(ctx.scope, %{
          provider: "anthropic",
          keys: [
            %{value_id: "main", value: "sk-ant-races-0123456789"},
            %{value_id: "spare", value: "sk-ant-races-spare"}
          ]
        })

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(ctx.scope, :workspace, %{
          provider: provider.public_id
        })

      :ok = cooling!(provider, true)

      # Two targets whose records exist with no image, and a run of each, the first one's
      # older. With no model providers on the runs, as runs queued before runs kept them,
      # the claim's filter passes both, whatever their keys.
      [one, two] =
        for n <- 1..2 do
          collection = collection!(ctx, "W#{n}", "acme/w#{n}")
          :ok = record!(organisation_id, workspace_id, collection)
          collection
        end

      [first, second] = for c <- [one, two], do: held!(ctx, c.target_path)

      {2, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id in ^[first.id, second.id]),
          set: [model_provider_ids: []]
        )

      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      # The claim gives the first run the build, which locks the first target's record,
      # and leaves the run waiting for its keys. It passes the second run, which would
      # build: the claim holds one record at most.
      {claim, claim_backend} = hold(fn -> Dispatches.claim(key, Dispatches.now()) end)
      assert claim.result == {:ok, :none}

      # As the claim's open transaction reads them.
      runs = fn ->
        for run <- [first, second] do
          r = Repo.get!(DispatchRun, run.id)
          {r.state, r.source_collection_id, r.model_provider_ids}
        end
      end

      assert continue(claim, runs) == [
               {:waiting, one.id, [provider.id]},
               {:waiting, nil, []}
             ]

      assert lock_now(one) == :lock_not_available
      assert lock_now(two) == :ok
      assert build_lock_free?(two)
      assert records(two) == 1

      # A Rebuild of the second target ends while the claim is open; one of the first
      # waits on the claim, and ends once it commits.
      rebuild_two = start(rebuild(ctx, "acme/w2"))
      refute_blocked(rebuild_two.backend, claim_backend)
      assert {:ok, _count} = Task.await(rebuild_two.task, 15_000)

      rebuild_one = start(rebuild(ctx, "acme/w1"))
      await_blocked(rebuild_one.backend, claim_backend)
      commit(claim)
      assert {:ok, _count} = Task.await(rebuild_one.task, 15_000)
      assert runs.() == [{:waiting, one.id, [provider.id]}, {:waiting, nil, []}]

      # With the keys out of cooldown, later claims give each target its build.
      :ok = cooling!(provider, false)

      for _run <- 1..2 do
        assert {:ok, %{run: %DispatchRun{} = taken}} = claim_answer(key).()
        assert DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
      end

      assert live_builds(one) == [{arch(), "env-0"}]
      assert live_builds(two) == [{arch(), "env-0"}]
    end

    @tag needs: [:factory, :registry]
    test "a claim that gave a build to a run whose registration ended gives no second build, and the second target's record and build lock stay free",
         ctx do
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope
      key = key!(ctx, pool_fixture(ctx.scope))

      # The workspace's model provider, which the gateway's key, without the
      # stored-secrets flag, cannot be sent: the registration of each run ends it.
      {:ok, provider} =
        Apiary.Connections.create_provider(ctx.scope, %{
          provider: "anthropic",
          keys: [%{value_id: "main", value: "sk-ant-races-0123456789"}]
        })

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(ctx.scope, :workspace, %{
          provider: provider.public_id
        })

      [one, two] =
        for n <- 1..2 do
          collection = collection!(ctx, "E#{n}", "acme/e#{n}")
          :ok = record!(organisation_id, workspace_id, collection)
          collection
        end

      [first, second] = for c <- [one, two], do: held!(ctx, c.target_path)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      # The claim gives the first run the build, which locks the first target's record,
      # and its registration ends the run. It passes the second run, which would build.
      {claim, _claim_backend} = hold(fn -> Dispatches.claim(key, Dispatches.now()) end)
      assert claim.result == {:ok, :none}

      runs = fn ->
        for run <- [first, second] do
          r = Repo.get!(DispatchRun, run.id)
          {r.state, r.source_collection_id}
        end
      end

      assert continue(claim, runs) == [{:ended, one.id}, {:waiting, nil}]
      assert lock_now(one) == :lock_not_available
      assert lock_now(two) == :ok
      assert build_lock_free?(two)
      assert records(two) == 1

      commit(claim)
      assert runs.() == [{:ended, one.id}, {:waiting, nil}]
    end

    # A second workspace of the scope's organisation, with a gateway and a node pool:
    # `%{ctx: ctx_in_it, workspace: workspace, key: pool_key}`. The public half of the
    # gateway's key is remembered for `on_exit`.
    defp second_workspace!(ctx) do
      workspace = Apiary.OrganisationsFixtures.workspace_fixture(ctx.scope.organisation)
      scope = %{ctx.scope | workspace: workspace}
      gateway = workspace_gateway!(scope)

      public_key =
        Repo.one!(from k in AccessKey, where: k.node_id == ^gateway.id, select: k.public_key)

      Agent.update(ctx.made, &%{&1 | public_keys: [public_key | &1.public_keys]})
      in_it = %{ctx | scope: scope}
      %{ctx: in_it, workspace: workspace, key: key!(in_it, pool_fixture(scope))}
    end

    # After `collection` moved to the workspace of `other`: the records the first
    # workspace may keep of it, given an image, serve no run there and hold none, and the
    # next claim there gives a run of the target the build.
    defp builds_after_move!(ctx, other, collection, round) do
      now = DateTime.utc_now()

      {_count, _rows} =
        Repo.update_all(from(e in Record, where: e.source_collection_id == ^collection.id),
          set: [
            image: registry_image(ctx.scope.organisation.id, String.duplicate("4c", 32)),
            size: 1_048_576,
            commit: "4b7d0a3f",
            built_at: now,
            reported_ref: collection.environment_ref,
            built_ref: collection.environment_ref,
            built_target_system: collection.target_system,
            built_target_path: collection.target_path
          ]
        )

      target = %{system: collection.target_system, path: collection.target_path}
      assert Apiary.Environments.image_for(arch(), other.workspace.id, target) == nil

      run = held!(other.ctx, collection.target_path)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      refute held?(run.id), "round #{round}"

      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} =
               claim_answer(other.key).(),
             "round #{round}"

      assert id == run.id
      taken = Repo.get!(DispatchRun, id)
      assert DispatchRun.builds?(taken)

      assert {taken.workspace_id, taken.source_collection_id} ==
               {other.workspace.id, collection.id}

      assert registered.configured_image == nil
    end

    # Ends the waiting runs of the workspace `workspace_id`, so the next round's claim
    # takes that round's run.
    defp end_waiting!(workspace_id) do
      {_count, _rows} =
        Repo.update_all(
          from(r in DispatchRun,
            where: r.workspace_id == ^workspace_id,
            where: fragment("? = 'waiting'", r.state)
          ),
          set: [state: :ended, end_cause: :collection_ended]
        )

      :ok
    end

    @tag needs: [:factory, :registry]
    test "a claim of a collection with no record yet and an assign of it to another workspace at once: no deadlock, and that workspace's next claim builds",
         ctx do
      key = key!(ctx, pool_fixture(ctx.scope))
      other = second_workspace!(ctx)

      raised =
        for round <- 1..4, reduce: [] do
          raised ->
            path = "acme/assign-#{round}"
            collection = collection!(ctx, "M#{round}", path)
            _run = held!(ctx, path)
            :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
            connection = Repo.get!(Connection, collection.connection_id)

            assign =
              rescued(fn ->
                Collections.assign_collections(
                  ctx.scope,
                  connection,
                  [collection.id],
                  other.workspace
                )
              end)

            answers =
              [claim: claim_answer(key), assign: assign]
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            assert {:assign, {:ok, 1}} in answers, "round #{round}: #{inspect(answers)}"
            builds_after_move!(ctx, other, Repo.get!(Collection, collection.id), round)
            :ok = end_waiting!(ctx.scope.workspace.id)
            raised ++ failed(answers, round)
        end

      assert raised == []
    end

    # A collection of the target `path` in the scope's workspace, under a fresh
    # connection whose adapter lists targets, and the connection's live grant, which lists
    # it, for set-up's chooser (`Apiary.Adapters.Collections.choose/5`): `{collection,
    # grant}`.
    defp granted!(ctx, ref, path) do
      collection = collection!(ctx, ref, path)
      connection = Repo.get!(Connection, collection.connection_id)

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
          set: [targets: true]
        )

      _ref = listing_grant(connection)
      grant = Repo.one!(from g in Grant, where: g.connection_id == ^connection.id)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^collection.id),
          set: [grant_id: grant.id]
        )

      {Repo.get!(Collection, collection.id), grant}
    end

    @tag needs: [:factory, :registry]
    test "a claim of a collection with no record yet and a move of it through set-up's chooser at once: no deadlock, and the other workspace's next claim builds",
         ctx do
      key = key!(ctx, pool_fixture(ctx.scope))
      other = second_workspace!(ctx)

      raised =
        for round <- 1..4, reduce: [] do
          raised ->
            path = "acme/choose-#{round}"
            {collection, grant} = granted!(ctx, "C#{round}", path)
            _run = held!(ctx, path)
            :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

            # Unticked in the first workspace's Destinations, then ticked in the other's.
            move =
              rescued(fn ->
                with {:ok, 1} <-
                       Collections.choose(
                         ctx.scope,
                         grant,
                         ctx.scope.workspace,
                         :destinations,
                         {:only, []}
                       ) do
                  Collections.choose(
                    ctx.scope,
                    grant,
                    other.workspace,
                    :destinations,
                    {:only, [collection.id]}
                  )
                end
              end)

            answers =
              [claim: claim_answer(key), move: move]
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            assert {:move, {:ok, 1}} in answers, "round #{round}: #{inspect(answers)}"
            moved = Repo.get!(Collection, collection.id)
            assert moved.workspace_id == other.workspace.id
            builds_after_move!(ctx, other, moved, round)
            :ok = end_waiting!(ctx.scope.workspace.id)
            raised ++ failed(answers, round)
        end

      assert raised == []
    end

    @tag needs: [:factory, :registry]
    test "a run of the workspace a collection moved to is not held on the build a run of the first workspace still runs, and its claim builds",
         ctx do
      key = key!(ctx, pool_fixture(ctx.scope))
      other = second_workspace!(ctx)
      collection = collection!(ctx, "R", "acme/running")
      builder = held!(ctx, "acme/running")
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()

      assert {:ok, %{run: %DispatchRun{id: id}}} = claim_answer(key).()
      assert id == builder.id

      connection = Repo.get!(Connection, collection.connection_id)

      assert {:ok, 1} =
               Collections.assign_collections(
                 ctx.scope,
                 connection,
                 [collection.id],
                 other.workspace
               )

      # The first workspace's run still builds the moved collection's ref.
      assert %DispatchRun{state: :claimed} = Repo.get!(DispatchRun, builder.id)
      assert live_builds(collection) == [{arch(), "env-0"}]

      run = held!(other.ctx, "acme/running")
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      refute held?(run.id)

      assert {:ok, %{run: %DispatchRun{id: taken_id}}} = claim_answer(other.key).()
      assert taken_id == run.id
      taken = Repo.get!(DispatchRun, taken_id)
      assert DispatchRun.builds?(taken)
      assert taken.workspace_id == other.workspace.id
      assert live_builds(collection) == [{arch(), "env-0"}, {arch(), "env-0"}]
    end

    @tag needs: [:factory, :registry]
    test "a Rebuild and a sweep that frees a building run whose lease lapsed, at once: no deadlock, and the next claim gives that run the build again",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope
      image = registry_image(organisation_id, String.duplicate("5e", 32))

      for round <- 1..4 do
        path = "acme/lapse-#{round}"
        collection = collection!(ctx, "L#{round}", path)
        :ok = record!(organisation_id, workspace_id, collection, image)
        run = lapsed_build!(ctx, key, pool, collection)

        answers =
          [
            sweep: rescued(fn -> {:ok, Dispatches.sweep(Dispatches.now())} end),
            rebuild: rebuild(ctx, path)
          ]
          |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
          |> together()

        assert {:rebuild, {:ok, 1}} in answers, "round #{round}: #{inspect(answers)}"
        assert failed(answers, round) == []

        # The lapse sets the run waiting again, with its build until its next claim; it
        # holds no run then.
        assert %DispatchRun{state: :waiting, environment_ref: "env-0"} =
                 Repo.get!(DispatchRun, run.id)

        assert live_builds(collection) == []
        assert %Record{stale_at: %DateTime{}} = Apiary.Environments.fetch(collection.id, arch())

        # The image is stale, so the next claim gives the run the build again.
        assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} =
                 Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

        assert id == run.id
        assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
        assert registered.configured_image == nil
      end
    end

    @tag needs: [:factory, :registry]
    test "key changes of two collections, a Rebuild, sweeps, lapses and claims of a target's runs together: no error, one run builds a ref for a pool at most",
         ctx do
      pool = pool_fixture(ctx.scope)
      keys = [key!(ctx, pool), key!(ctx, pool)]
      first = collection!(ctx, "A")
      on = [connection: Repo.get!(Connection, first.connection_id)]
      # One target, of `A`, for both collections, as a listing's part makes it.
      collections = [first, collection!(ctx, "B", "acme/shop", [target_ref: "A"] ++ on)]
      target = target!(ctx, "acme/shop")

      raised =
        for round <- 1..15, reduce: [] do
          raised ->
            # A run of the collections' target each round, which a claim gives the build
            # or holds; a claim at a time long gone lapses at once, so the sweep of the
            # same round, or the next, finds a building run whose lease lapsed.
            _held = held!(ctx)
            back = DateTime.add(Dispatches.now(), -700, :second)
            dropped = if rem(round, 4) == 0, do: nil, else: "env-#{round}c"

            answers =
              [
                part: part(collections, "env-#{round}a"),
                part: part(collections, dropped),
                rebuild: rescued(fn -> Apiary.Environments.rebuild(ctx.scope, target) end),
                sweep: rescued(fn -> {:ok, Dispatches.sweep(Dispatches.now())} end),
                lapsing_claim:
                  rescued(fn ->
                    Apiary.DispatchedRunsFixtures.walked_claim(Enum.at(keys, 0), back)
                  end),
                claim: claim_answer(Enum.at(keys, 1))
              ]
              |> Enum.take(sides(6))
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            for collection <- collections do
              live = live_builds(collection)
              assert live == Enum.uniq(live), "round #{round}: #{inspect(live)}"
            end

            for {:part, answer} <- answers,
                do: assert(answer == {:ok, :accepted}, "round #{round}: #{inspect(answer)}")

            # A Rebuild after a part that dropped the ref finds no collection to mark.
            for {:rebuild, answer} <- answers do
              assert match?({:ok, _}, answer) or answer == {:error, :not_found},
                     "round #{round}: #{inspect(answer)}"
            end

            raised ++
              for {name, answer} <- answers,
                  match?({:raised, _}, answer) or match?({:failed, _}, answer),
                  do: {round, name, answer}
        end

      assert raised == []
      workspace_id = ctx.scope.workspace.id

      assert Repo.aggregate(
               from(r in DispatchRun,
                 where: r.step == "prebuild" and r.workspace_id == ^workspace_id
               ),
               :count
             ) == 0
    end

    @tag needs: [:factory, :registry]
    test "and a Rebuild at once: no deadlock, one record, and the run is given the stored image or the build",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)
      %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope
      image = registry_image(organisation_id, String.duplicate("6f", 32))

      raised =
        for round <- 1..15, reduce: [] do
          raised ->
            # A fresh target whose collection has an image for the pool, which the
            # Rebuild marks stale, and a waiting run of that target.
            path = "acme/rebuild-#{round}"
            collection = collection!(ctx, "R#{round}", path)
            :ok = record!(organisation_id, workspace_id, collection, image)
            run = held!(ctx, path)
            target = target!(ctx, path)

            answers =
              if rem(round, 2) == 1 do
                # The Rebuild held open once it marked the record stale: the claim does
                # not wait for it, and gives the image the record keeps until the
                # Rebuild commits.
                {rebuild, _rebuild_backend} =
                  hold(fn -> Apiary.Environments.rebuild(ctx.scope, target) end)

                claim = start(claim_answer(key))
                claimed = Task.await(claim.task, 15_000)
                commit(rebuild)

                assert {:ok, %{run: %DispatchRun{} = taken, registered: registered}} = claimed,
                       "round #{round}: #{inspect(claimed)}"

                refute DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
                assert registered.configured_image == image

                [claim: claimed, rebuild: rebuild.result]
              else
                [claim: claim_answer(key), rebuild: rebuild(ctx, path)]
                |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
                |> together()
              end

            assert {:rebuild, {:ok, 1}} = List.keyfind(answers, :rebuild, 0)
            assert records(collection) == 1

            # Before the Rebuild commits, the claim gives the stored image; after it, the
            # build.
            case List.keyfind(answers, :claim, 0) do
              {:claim, {:ok, %{run: %DispatchRun{id: id}, registered: registered}}} ->
                assert id == run.id

                if DispatchRun.builds?(Repo.get!(DispatchRun, id)),
                  do: assert(registered.configured_image == nil),
                  else: assert(registered.configured_image == image)

              # The run is never held: no run builds its image.
              {:claim, {:ok, :none}} ->
                flunk("round #{round}: the claim took no run")

              # An error, which `failed/2` keeps.
              _other ->
                :ok
            end

            live = live_builds(collection)
            assert live == Enum.uniq(live), "round #{round}: #{inspect(live)}"

            raised ++ failed(answers, round)
        end

      assert raised == []
    end

    test "and a listing's part at once, with a lapsed building run of a lower collection of the connection: no deadlock, the keys change, one run builds a ref at most",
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
              live = live_builds(collection)
              assert live == Enum.uniq(live), "round #{round}: #{inspect(live)}"
            end

            raised ++ failed(answers, round)
        end

      assert raised == []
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

      # B: a run of a collection's target with no image, which the claim gives the
      # build, so it inserts the record of the collection for the run's architecture.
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

      # The claim paused after its free, which holds A's counter, at the insert of the
      # record of its build: a transaction that inserted the record of the collection for
      # the run's architecture, not committed, on which the claim's insert of that record
      # waits.
      {insert, insert_backend} =
        hold(fn ->
          :ok = record!(b.organisation.id, b.workspace.id, collection)
        end)

      claim = start(claim_answer(key))
      await_blocked(claim.backend, insert_backend)

      # The sweep then waits on the claim at A's counter. Were the claim to take a counter
      # after the record, the sweep would hold it and wait on A's, and Postgres would
      # abort one of them (40P01).
      sweep = start(rescued(fn -> Dispatches.sweep(DateTime.add(now, -300, :second)) end))
      await_blocked(sweep.backend, claim.backend)
      commit(insert)

      assert {:ok, %{run: %DispatchRun{} = taken}} = Task.await(claim.task, 15_000)
      assert DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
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

  describe "a claim that frees a lapsed building run of a lower collection of a connection" do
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

    # A held side of `name` that locks the collection `pair.lapsed` and writes it: its
    # function and what it answers.
    defp holder(_ctx, :part, pair), do: {part([pair.lapsed], "env-1"), {:ok, :accepted}}

    defp holder(_ctx, :disconnect, pair) do
      connection = Repo.get!(Connection, pair.lapsed.connection_id)
      key_scope = listing_key!(connection)

      {fn ->
         Apiary.Adapters.Collections.disconnect(key_scope, %{
           connection_id: connection.public_id,
           collection_ref: pair.lapsed.external_ref
         })
       end, {:ok, :disconnected}}
    end

    defp holder(ctx, change, pair), do: {change_pair(ctx, change, pair), {:ok, 2}}

    # The dispatches of the runs that build an `environment_ref` of `collection`.
    defp leases(collection) do
      from d in Dispatch,
        join: r in DispatchRun,
        on: r.id == d.dispatch_run_id,
        where: r.source_collection_id == ^collection.id
    end

    # Moves the lease of the lapsed building run of `collection` past now: `{the time it
    # lapsed at, the dispatches of the collection's building runs}`. Another claim of the
    # pool then finds the pool's one slot taken, and frees nothing.
    defp lease_ahead!(collection) do
      leases = leases(collection)
      lapsed_until = Repo.one!(from d in leases, select: max(d.lease_until))
      future = Dispatches.lease_until(Dispatches.now())
      {1, _rows} = Repo.update_all(leases, set: [lease_until: future])
      {lapsed_until, leases}
    end

    # Another claim of `pool` by `key`, held open: it holds the pool's row, and, in the
    # same transaction, the lease of `leases` lapses again at `lapsed_until`. A claim that
    # starts now waits at the pool's row, inside its transaction. The pool has one slot,
    # which the live lease takes up, so the other claim takes no run.
    defp hold_other_claim(key, leases, lapsed_until) do
      {other, other_backend} = hold(fn -> Dispatches.claim(key, Dispatches.now()) end)
      assert other.result == {:ok, :none}
      continue(other, fn -> Repo.update_all(leases, set: [lease_until: lapsed_until]) end)
      {other, other_backend}
    end

    # A collection alone on its connection with `env-1`, whose ref a run of the target
    # builds for `pool`, its lease lapsed (`lapsed_build!/4`): as `lapsed_pair!/4` names
    # it.
    defp lone!(ctx, key, pool, path) do
      lapsed = collection!(ctx, "P-" <> path, path, environment_ref: "env-1")
      %{lapsed: lapsed, run: lapsed_build!(ctx, key, pool, lapsed)}
    end

    # An assign deletes the environment records of the collections it moves to another
    # workspace or to none (`Apiary.Environments.forget_moved/2`), so the claim that makes
    # the record of such a collection waits for it. The others hold the collection alone.
    for {holder, name, outcome} <- [
          {:part, "a listing's part", "the claim does not wait for it"},
          {:disconnect, "a disconnect", "the claim does not wait for it"},
          {:switch, "a Backlog switch", "the claim does not wait for it"},
          {:assign, "an assign",
           "the claim waits for it at the record, and ends once it commits, with no deadlock"}
        ] do
      @tag needs: [:factory, :registry]
      test "and gives it the build again while #{name} holds that collection: #{outcome}",
           ctx do
        %{organisation: %{id: organisation_id}, workspace: %{id: workspace_id}} = ctx.scope

        for round <- 1..3 do
          # A fresh pool each round, of one slot, which the lapsed run's dispatch takes
          # up until the claim's free.
          pool = pool_fixture(ctx.scope, instance_limit: 1)
          key = key!(ctx, pool)
          path = "acme/held-#{unquote(holder)}-#{round}"

          pair =
            if unquote(holder) in [:part, :disconnect],
              do: lone!(ctx, key, pool, path),
              else: lapsed_pair!(ctx, key, pool, path)

          :ok = record!(organisation_id, workspace_id, pair.lapsed)
          :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
          {lapsed_until, leases} = lease_ahead!(pair.lapsed)

          # The claim waits at the pool's row, inside its transaction, behind another
          # claim held open.
          {other, other_backend} = hold_other_claim(key, leases, lapsed_until)
          claim = start(claim_answer(key))
          await_blocked(claim.backend, other_backend)

          # The held side, open once it wrote the collection: a part holds it by ref
          # (`hold_live/2`), a disconnect by adapter, connection and ref (`lock_live/3`),
          # a switch and an assign with the connection's other collections, by id.
          {fun, expected} = holder(ctx, unquote(holder), pair)
          {held, held_backend} = hold(fun)
          assert held.result == expected

          # The claim's free sets the lapsed run waiting again, and its take gives it the
          # build again, as the collection was before the held side, which has not
          # committed: that write locks the collection `FOR KEY SHARE` for its foreign
          # key, which the held side's lock lets through. A part, a disconnect and a
          # switch hold the collection alone, so the claim ends its transaction without
          # waiting on them. An assign also deleted the collection's record
          # (`Apiary.Environments.forget_moved/2`): the claim's insert of that record
          # waits for it.
          commit(other)

          if unquote(holder) == :assign do
            await_blocked(claim.backend, held_backend)
            assert statement(claim.backend) =~ ~s(INSERT INTO "environments")
          else
            refute_blocked(claim.backend, held_backend)
          end

          commit(held)

          answer = Task.await(claim.task, 15_000)

          if unquote(holder) == :assign do
            # Once the assign commits, the claim makes the record and goes on, then finds
            # the target's collections changed: the assign took both out of the workspace,
            # so the build has no destination, and the claim is refused and rolled back,
            # with no deadlock (`claim_answer/1` turns any other error into `{:failed,
            # line}`). The next claim takes the run in the pool's default image.
            assert answer == {:error, :unavailable}, "round #{round}: #{inspect(answer)}"
            assert records(pair.lapsed) == 0

            {:ok, %{run: %DispatchRun{id: id}}} = claim_answer(key).()
            assert id == pair.run.id
            refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
            assert live_builds(pair.lapsed) == [], "round #{round}"
          else
            assert {:ok, %{run: %DispatchRun{id: id}}} = answer,
                   "round #{round}: #{inspect(answer)}"

            assert id == pair.run.id
            assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
            assert live_builds(pair.lapsed) == [{arch(), "env-1"}], "round #{round}"
          end
        end
      end
    end
  end

  describe "a claim of a run held for its build" do
    @describetag needs: [:factory, :registry]

    # The image the build of `round` records: under the registry's place of its
    # organisation, the only place a claim gives an image from.
    defp built(round), do: registry_image(round.build.organisation_id, String.duplicate("5e", 32))

    # A collection of the round's target `path` with `env-0`, a run of that target whose
    # claim by `key` gave it the build, and a second run of the target, held on it:
    # committed.
    defp build_claimed!(ctx, key, path) do
      collection = collection!(ctx, path, path)
      builder = held!(ctx, path)

      assert {:ok, %{run: %DispatchRun{} = build}} =
               Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

      assert build.id == builder.id
      assert DispatchRun.builds?(build)
      assert build.source_collection_id == collection.id
      %{collection: collection, run: held!(ctx, path), build: build}
    end

    # The build of `round` recorded, as `Apiary.Dispatches.Built` records it: the record
    # `FOR UPDATE`, then the image.
    defp record_build(round) do
      fn ->
        Repo.transact(fn ->
          build = Repo.get!(DispatchRun, round.build.id)

          _record =
            Apiary.Environments.lock_record(
              build.workspace_id,
              build.source_collection_id,
              build.environment_arch
            )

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
    # a run given the build, with no image; never the held run in the pool's default
    # image.
    defp assert_claim(answer, round, allowed \\ []) do
      case answer do
        {:ok, :none} ->
          :none

        {:ok, %{run: %DispatchRun{id: id}, registered: registered}} ->
          if DispatchRun.builds?(Repo.get!(DispatchRun, id)) do
            assert :build in allowed
            assert registered.configured_image == nil
            :build
          else
            assert id == round.run.id
            assert registered.configured_image == built(round)
            :held_run
          end
      end
    end

    # Ends what waits of the round, so the next round's claim takes the next build.
    defp end_round!(round) do
      {_count, _rows} =
        Repo.update_all(
          from(r in DispatchRun,
            where: r.id in ^[round.run.id, round.build.id],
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

    test "and a key change at once: the run waits, or is given the build of the new ref, and one run builds a ref",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/key-#{n}")
        changed = "env-#{n}"

        [part, claimed] =
          together([
            part([round.collection], changed),
            fn -> Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()) end
          ])

        assert part == {:ok, :accepted}
        first = assert_claim(claimed, round, [:build])

        # The run that builds the ref before no longer holds the run: the next claim gives
        # it the build of the new ref, if the first did not.
        next =
          assert_claim(Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()), round, [
            :build
          ])

        assert Enum.sort([first, next]) == [:build, :none]

        assert %DispatchRun{state: :claimed, environment_ref: ^changed} =
                 Repo.get!(DispatchRun, round.run.id)

        assert live_builds(round.collection) == [{arch(), "env-0"}, {arch(), changed}]
        end_round!(round)
      end
    end

    test "and a release of its build at once: one release, the run stays held, one run builds",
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
        assert %Dispatch{end_cause: :released} = Repo.get!(Dispatch, dispatch.id)

        # The released run waits again, the oldest of the target's: the claim after the
        # release gives it the build again; one before it took nothing.
        first = assert_claim(claimed, round, [:build])

        next =
          assert_claim(Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now()), round, [
            :build
          ])

        assert Enum.sort([first, next]) == [:build, :none]

        assert %DispatchRun{state: :claimed} = Repo.get!(DispatchRun, round.build.id)
        assert %DispatchRun{state: :waiting} = Repo.get!(DispatchRun, round.run.id)
        assert live_builds(round.collection) == [{arch(), "env-0"}]
        end_round!(round)
      end
    end

    test "and a close of its work item at once: the run ends closed once, never taken", ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      for n <- 1..4 do
        round = build_claimed!(ctx, key, "acme/close-#{n}")
        work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, round.run.work_item_id))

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

  describe "a sweep that frees a deleted pool's building run" do
    @describetag needs: [:factory, :registry]

    test "and a claim of a live pool, a Rebuild and a listing's part at once: no deadlock, the run waits or the live pool gives it the build",
         ctx do
      pool = pool_fixture(ctx.scope)
      key = key!(ctx, pool)

      raised =
        for round <- 1..8, reduce: [] do
          raised ->
            # A run of the collection's target whose build a pool deleted since claimed,
            # its lease lapsed: the sweep sets it waiting again, for the live pool.
            path = "acme/deleted-#{round}"
            collection = collection!(ctx, "X#{round}", path)
            deleted = pool_fixture(ctx.scope)
            run = lapsed_build!(ctx, key!(ctx, deleted), deleted, collection)

            {1, _rows} =
              Repo.update_all(from(n in Node, where: n.id == ^deleted.id),
                set: [deleted_at: DateTime.utc_now()]
              )

            answers =
              [
                sweep: rescued(fn -> {:ok, Dispatches.sweep(Dispatches.now())} end),
                claim: claim_answer(key),
                rebuild: rebuild(ctx, path),
                part: part([collection], "env-0")
              ]
              |> Enum.take(sides(4))
              |> Enum.map(fn {name, fun} -> fn -> {name, fun.()} end end)
              |> together()

            # A claim before the sweep finds the run still claimed, and takes nothing.
            pool_id = pool.id

            case Repo.get!(DispatchRun, run.id) do
              %DispatchRun{state: :waiting} -> :ok
              %DispatchRun{state: :claimed, pool_id: ^pool_id} -> :ok
              other -> flunk("round #{round}: #{inspect({other.state, other.pool_id})}")
            end

            live = live_builds(collection)
            assert live == Enum.uniq(live), "round #{round}: #{inspect(live)}"

            raised ++ failed(answers, round)
        end

      assert raised == []
    end
  end
end

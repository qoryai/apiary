defmodule Apiary.Dispatches.RunEndRacesTest do
  # The ends of a run a workspace's queue handed over racing each other
  # (`Apiary.Dispatches.RunEnd`), each on a separate connection, outside the SQL sandbox,
  # so each commits and each waits on the other's locks as it would in production. Not
  # async: what these tests commit is visible to every other test while they run, and they
  # delete it again before they end; the adapters, which outlive an organisation, by what
  # they made.
  #
  # The rules under test: an end of a run that builds nothing holds its work item
  # `FOR KEY SHARE` first, as a release holds it `FOR UPDATE` first; then every end locks
  # the run of the queue, then the registered run, then writes the dispatches. So the ends
  # these tests start together take turns: the backstop with an exit's projection; the
  # lost-run check with the liveness check and two releases; two releases with an exit's
  # projection, whose end writes the run of the queue twice; and all of them at once. The
  # first decides the end cause, the slot is freed once, by the first end, and none of
  # them deadlocks: the tests of a release and an exit's end also assert that no
  # statement on any connection fails with `deadlock_detected` (40P01). A release after
  # the handover is refused `machine_exists`, or `gone` once the run ended, and ends
  # nothing. For a run handed over that builds its target's environment image, the
  # lost-run check holds its target's collections `FOR SHARE`, then its work item and the
  # work items whose runs wait for its build `FOR UPDATE`, then its environment record,
  # before the run of the queue, as a release holds the work item: so the check takes
  # turns with a release at the work item, and with a claim, which never takes a run held
  # for the build; the record keeps the end that decided, and none of them deadlocks. What a run gave is stored by its end or by a settle
  # (`Apiary.Dispatches.Settle`), which locks the run of the queue alone: it takes turns
  # with a projection and the lost-run check there, and what is stored is the same
  # whichever comes first. Two pairs can deadlock, as the lock order allows
  # (`Apiary.Dispatches.Slots`): a claim that holds the run counter and the end of a run
  # whose image was missing, or of a run that builds once its build is over or its
  # collection's ref moved on, that holds a record. Their
  # tests hold one side open and let the other wait longer, so Postgres refuses that one:
  # it writes nothing, and the next claim or lost-run check makes it.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import ExUnit.CaptureLog, only: [capture_log: 1]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.RunEventsFixtures, only: [event_fixture: 4]
  import Apiary.WorkItemsFixtures, only: [push_result!: 3, understood_result: 0]

  alias Apiary.{Dispatches, Edition, Environments, Repo}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.{Built, Dispatch, DispatchRun, RunEnd, Settle, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Runs.{Liveness, Projector, Run}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @image "registry.example.com:5000/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16)
  @reason "The job could not start."
  @missing_exit %{"state" => "failed", "reason" => "image_missing", "exit_code" => -1}
  # The target of a work item of `work_item_fixture/2`.
  @missing_target %{system: "forge.example.com", path: "acme/shop"}

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    {:ok, made} = Agent.start(fn -> %{public_keys: [], adapters: []} end)

    # Before the clean up of `setup_races`: the organisation, then what outlives it.
    on_exit(fn ->
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
      %{public_keys: public_keys, adapters: adapters} = Agent.get(made, & &1)
      Agent.stop(made)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from n in Node, where: n.id in ^adapters)
      Repo.delete_all(from p in PublicKey, where: p.public_key in ^public_keys)
      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end)

    pool = pool_fixture(scope)
    %{access_key: key, pair: pair} = enrolled_key_fixture(scope, pool)
    Agent.update(made, &%{&1 | public_keys: [pair.public_key | &1.public_keys]})
    %{scope: scope, made: made, pool: pool, key: key}
  end

  # A run handed over, with its registered run, committed.
  defp handed_over!(ctx) do
    handed = handed_over_fixture(ctx.scope, ctx.key)

    adapter_id =
      Repo.one!(
        from w in WorkItem, where: w.id == ^handed.dispatch_run.work_item_id, select: w.adapter_id
      )

    Agent.update(ctx.made, &%{&1 | adapters: [adapter_id | &1.adapters]})
    handed
  end

  # The moment after its backstop.
  defp past_backstop(%{run: run}), do: DateTime.add(run.backstop_at, 1, :second)

  defp release(ctx, %{dispatch: dispatch}),
    do: Dispatches.release(ctx.key, dispatch.public_id, %{reason: @reason})

  # The run of the queue, its dispatch and its registered run as the ends left them, held
  # to one end: the cause on both, the dispatch's slot held for its machine past that end,
  # then freed once the machine is reported gone, which this reports when it was not.
  defp ended!(ctx, handed) do
    dispatch_run = Repo.get!(DispatchRun, handed.dispatch_run.id)
    dispatch = Repo.get!(Dispatch, handed.dispatch.id)

    assert dispatch_run.state == :ended
    assert dispatch.end_cause == dispatch_run.end_cause
    assert %DateTime{} = dispatch.ended_at

    # Its machine, once reported gone, freed the slot; until then the slot is held.
    if dispatch.machine_end_state == :gone do
      assert %DateTime{} = dispatch.slot_freed_at
    else
      assert dispatch.slot_freed_at == nil
      assert Slots.held(ctx.pool.id) == 1
      :ok = Dispatches.report_machine_end(ctx.key, dispatch.public_id, %{state: :gone})
    end

    assert Slots.held(ctx.pool.id) == 0

    {dispatch_run.end_cause, Repo.get!(Run, handed.run.id)}
  end

  describe "the backstop and an exit" do
    test "at once: one end decides, the slot is freed once", ctx do
      for _round <- 1..4 do
        handed = handed_over!(ctx)
        at = past_backstop(handed)
        event_fixture(handed.run, 9, "run.exited", %{"state" => "failed", "exit_code" => 1})

        [_lost, projected] =
          together([
            fn -> Liveness.check(at) end,
            fn -> Projector.project(handed.run) end
          ])

        assert {:ok, %Run{}} = projected
        {cause, _run} = ended!(ctx, handed)
        assert cause in [:lost, :run_ended]
      end
    end
  end

  # Each statement that fails with a deadlock (40P01), on any connection, sent to the
  # test as `{:deadlock, query}`.
  defp attach_deadlocks(_context) do
    handler = "run-end-races-deadlocks-#{System.unique_integer([:positive])}"
    test = self()

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn
        _event, _measurements, %{result: {:error, %Postgrex.Error{postgres: pg}}} = meta, _
        when pg.code == :deadlock_detected ->
          send(test, {:deadlock, meta.query})

        _event, _measurements, _meta, _config ->
          :ok
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  describe "a release and an exit's end" do
    setup :attach_deadlocks

    defp exited!(handed),
      do: event_fixture(handed.run, 9, "run.exited", %{"state" => "failed", "exit_code" => 1})

    # The run of the queue ended once, `run_ended`, by the exit, and no release acted or
    # failed: each is `machine_exists`, or `gone` once the run ended.
    defp ended_by_exit!(ctx, handed, releases) do
      assert Enum.all?(releases, &(&1 in [{:error, :machine_exists}, {:error, :gone}]))
      assert {:run_ended, %Run{}} = ended!(ctx, handed)
      refute_received {:deadlock, _query}
    end

    test "the work item held as a release holds it: the exit's end waits there, before the run of the queue",
         ctx do
      handed = handed_over!(ctx)
      exited!(handed)

      # A release of the handed-over dispatch, held open: it holds the work item, then the
      # run of the queue, and changes nothing, since the machine exists.
      {first, first_pid} = hold(fn -> release(ctx, handed) end)
      assert first.result == {:error, :machine_exists}

      # The end waits at the work item, before the run of the queue.
      second = start(fn -> Projector.project(handed.run) end)
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "work_items")
      commit(first)

      assert {:ok, %Run{}} = Task.await(second.task)
      ended_by_exit!(ctx, handed, [{:error, :machine_exists}])
    end

    test "two releases and the exit's projection at once: one end, none deadlocks", ctx do
      for _round <- 1..8 do
        handed = handed_over!(ctx)
        exited!(handed)

        sides = [
          fn -> {:projection, Projector.project(handed.run)} end,
          fn -> {:release, release(ctx, handed)} end,
          fn -> {:release, release(ctx, handed)} end
        ]

        answers = together(Enum.take(sides, sides(length(sides))))

        assert {:projection, {:ok, %Run{}}} = List.keyfind(answers, :projection, 0)
        ended_by_exit!(ctx, handed, for({:release, answer} <- answers, do: answer))
      end
    end

    test "every end at once, with the exit's projection: one end, none deadlocks", ctx do
      for _round <- 1..8 do
        handed = handed_over!(ctx)
        exited!(handed)
        at = past_backstop(handed)

        # The projection first, so a pool too small for every side still runs it.
        sides = [
          fn -> {:projection, Projector.project(handed.run)} end,
          fn -> {:check, Liveness.check(at)} end,
          fn -> {:lose, RunEnd.lose(at)} end,
          fn -> {:release, release(ctx, handed)} end,
          fn -> {:release, release(ctx, handed)} end
        ]

        answers = together(Enum.take(sides, sides(length(sides))))
        assert {:projection, {:ok, %Run{}}} = List.keyfind(answers, :projection, 0)
        ended_by_exit!(ctx, handed, for({:release, answer} <- answers, do: answer))
      end
    end
  end

  describe "a run that builds, lost after its handover" do
    @describetag needs: [:factory, :registry]

    # A pool with a gateway, whose keys' public halves, and the adapters and entries its
    # collections leave, are deleted as the release's races delete them: the organisation
    # first, then what outlives it.
    setup ctx do
      started = database_now()
      place = handover_place_fixture(ctx.scope)
      {gateway_key, _seed} = place.gateway_key
      {:ok, made} = Agent.start(fn -> [] end)

      on_exit(fn ->
        :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
        adapters = Agent.get(made, & &1)
        Agent.stop(made)
        Repo.delete_all(from o in Organisation, where: o.id == ^ctx.scope.organisation.id)

        adapter_keys =
          Repo.all(from k in AccessKey, where: k.node_id in ^adapters, select: k.key_id)

        Repo.delete_all(
          from p in PublicKey,
            where: p.key_id in ^[place.key.key_id, gateway_key.key_id | adapter_keys]
        )

        Repo.delete_all(from c in Connection, where: c.adapter_id in ^adapters)
        Repo.delete_all(from k in AccessKey, where: k.node_id in ^adapters)
        Repo.delete_all(from c in EnrolmentCode, where: c.node_id in ^adapters)
        Repo.delete_all(from n in Node, where: n.id in ^adapters)

        Repo.delete_all(
          from e in Entry,
            where: e.organisation_id == ^Edition.instance_organisation_id(),
            where: e.inserted_at >= ^started
        )

        Ecto.Adapters.SQL.Sandbox.checkin(Repo)
      end)

      %{place: place, collections_made: made}
    end

    # A run of a fresh work item whose target a fresh collection names with `env-1`, given
    # the build by its claim, said started and handed over, its gateway not yet attached;
    # then the record its claim made keeps a good build of `env-1` from before, for no
    # target: committed.
    defp builder_handed_over!(ctx) do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      Agent.update(ctx.collections_made, &[build.collection.adapter_id | &1])
      Agent.update(ctx.made, &%{&1 | adapters: [build.work_item.adapter_id | &1.adapters]})
      record = from(r in Record, where: r.source_collection_id == ^build.collection.id)

      {1, _rows} =
        Repo.update_all(record,
          set: [
            image: @image,
            size: 734_003_200,
            commit: "9c1e4a7b",
            built_at: DateTime.utc_now(),
            reported_ref: "env-1",
            built_ref: "env-1",
            prebuild_image: Apiary.DispatchedRunsFixtures.prebuild_image()
          ]
        )

      %{
        collection: build.collection,
        record: Repo.one!(record),
        dispatch_run: build.dispatch_run,
        dispatch: build.dispatch,
        run: build.run
      }
    end

    # The lost-run check past the building run's attach_by.
    defp lose_build(handed),
      do: fn -> RunEnd.lose(DateTime.add(handed.run.attach_by, 1, :second)) end

    defp release_build(ctx, handed) do
      fn ->
        Dispatches.release(ctx.place.key, handed.dispatch.public_id, %{
          reason: @reason
        })
      end
    end

    # A waiting run of a fresh work item in Explore whose target is the building run's
    # collection's: held for the build of it.
    defp held!(ctx, handed) do
      work_item = target_work_item!(ctx.scope, handed.collection)
      Agent.update(ctx.made, &%{&1 | adapters: [work_item.adapter_id | &1.adapters]})
      Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
    end

    # The runs of the workspace's queue that wait end, so the next round's claim takes the
    # run that round queues.
    defp end_waiting!(ctx) do
      {_count, _rows} =
        Repo.update_all(
          from(r in DispatchRun,
            where: r.workspace_id == ^ctx.scope.workspace.id,
            where: fragment("? = 'waiting'", r.state)
          ),
          set: [state: :ended, end_cause: :collection_ended]
        )
    end

    defp end_cause(handed), do: Repo.get!(DispatchRun, handed.dispatch_run.id).end_cause

    # The record as the end left it, its last good build kept.
    defp record_kept!(handed) do
      record = Repo.get!(Record, handed.record.id)
      kept = [:image, :size, :commit, :built_at, :reported_ref]
      assert Map.take(record, kept) == Map.take(handed.record, kept)
      record
    end

    # The runs of the queue that build the collection, oldest first: the building run
    # alone, as no end queues a build.
    defp runs_of(handed) do
      Repo.all(
        from r in DispatchRun,
          where: r.source_collection_id == ^handed.collection.id,
          order_by: [r.inserted_at, r.id]
      )
    end

    test "and a release at once: the check decides, the release ends nothing, none deadlocks",
         ctx do
      for _round <- 1..4 do
        handed = builder_handed_over!(ctx)

        [lost, released] =
          together([lose_build(handed), release_build(ctx, handed)])

        assert lost != []
        assert released in [{:error, :machine_exists}, {:error, :gone}]
        assert end_cause(handed) == :lost

        assert %Record{failure_cause: :lost, failure_reason: nil, lost_ref: "env-1"} =
                 record_kept!(handed)

        assert [%DispatchRun{state: :ended}] = runs_of(handed)

        assert Slots.held(ctx.place.pool.id) == 1

        :ok =
          Dispatches.report_machine_end(ctx.place.key, handed.dispatch.public_id, %{
            state: :gone
          })

        assert Slots.held(ctx.place.pool.id) == 0
        end_waiting!(ctx)
      end
    end

    test "the check first: the release waits on the work item, then is gone", ctx do
      handed = builder_handed_over!(ctx)

      {first, first_pid} = hold(lose_build(handed))
      assert first.result != []

      second = start(release_build(ctx, handed))
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "work_items")
      commit(first)

      assert Task.await(second.task) == {:error, :gone}
      assert end_cause(handed) == :lost
      assert %Record{failure_cause: :lost, failure_reason: nil} = record_kept!(handed)
      assert [%DispatchRun{state: :ended}] = runs_of(handed)
    end

    test "the release first: the check waits on the work item, then loses the run", ctx do
      handed = builder_handed_over!(ctx)

      {first, first_pid} = hold(release_build(ctx, handed))
      assert first.result == {:error, :machine_exists}

      second = start(lose_build(handed))
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "work_items")
      commit(first)

      assert Task.await(second.task) != []
      assert end_cause(handed) == :lost
      assert %Record{failure_cause: :lost, failure_reason: nil} = record_kept!(handed)
    end

    test "the check holds the record before the run of the queue", ctx do
      handed = builder_handed_over!(ctx)

      {first, first_pid} =
        hold(fn ->
          Environments.lock_record(
            handed.dispatch_run.workspace_id,
            handed.collection.id,
            handed.dispatch_run.environment_arch
          )
        end)

      second = start(lose_build(handed))
      await_blocked(second.backend, first_pid)

      # Waiting on the record, the check holds nothing of the run of the queue yet.
      assert %DispatchRun{state: :handed_over} =
               continue(first, fn ->
                 Repo.one(
                   from d in DispatchRun,
                     where: d.id == ^handed.dispatch_run.id,
                     lock: "FOR UPDATE NOWAIT"
                 )
               end)

      commit(first)

      assert Task.await(second.task) != []
      assert end_cause(handed) == :lost
      assert %Record{failure_cause: :lost} = record_kept!(handed)
    end

    # The report of the image the building run reported at its destination, stored and
    # not recorded: committed.
    defp reported!(handed) do
      image = destination_image(handed.run, String.duplicate("7a1c", 16))

      event_fixture(handed.run, 5, "run.built", %{
        "image" => image,
        "size" => 734_003_200,
        "commit" => String.duplicate("4e1c9b0a", 5),
        "environment_ref" => "env-1"
      })

      image
    end

    defp record_report(handed), do: fn -> Built.record(Repo.get!(Run, handed.run.id)) end

    test "the report's record first: the check waits on the record, then ends the run with no failure",
         ctx do
      handed = builder_handed_over!(ctx)
      image = reported!(handed)

      {first, first_pid} = hold(record_report(handed))
      assert first.result == :recorded

      second = start(lose_build(handed))
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "environments")
      commit(first)

      assert Task.await(second.task) != []
      assert end_cause(handed) == :lost

      assert %Record{image: ^image, failure_cause: nil, lost_ref: nil} =
               Repo.get!(Record, handed.record.id)

      assert %DispatchRun{build_over_at: %DateTime{}} =
               Repo.get!(DispatchRun, handed.dispatch_run.id)
    end

    test "the check first: the report's record waits on the record, then keeps the build the end recorded",
         ctx do
      handed = builder_handed_over!(ctx)
      image = reported!(handed)

      {first, first_pid} = hold(lose_build(handed))
      assert first.result != []

      second = start(record_report(handed))
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "environments")
      commit(first)

      assert Task.await(second.task) == :kept
      assert end_cause(handed) == :lost

      assert %Record{image: ^image, failure_cause: nil, lost_ref: nil} =
               Repo.get!(Record, handed.record.id)

      assert %DispatchRun{build_over_at: %DateTime{}} =
               Repo.get!(DispatchRun, handed.dispatch_run.id)
    end

    test "a second loss and a claim at once: the held runs end build_failed once, and the claim takes none",
         ctx do
      for _round <- 1..4 do
        handed = builder_handed_over!(ctx)

        {1, _rows} =
          Repo.update_all(from(r in Record, where: r.id == ^handed.record.id),
            set: [lost_ref: "env-1"]
          )

        held = for _ <- 1..2, do: held!(ctx, handed)

        sides = [
          fn -> {:lost, lose_build(handed).()} end,
          fn ->
            {:claim, Apiary.DispatchedRunsFixtures.walked_claim(ctx.place.key, Dispatches.now())}
          end
        ]

        answers = together(Enum.take(sides, sides(length(sides))))
        assert {:lost, [_ | _]} = List.keyfind(answers, :lost, 0)
        assert {:claim, {:ok, :none}} = List.keyfind(answers, :claim, 0)

        assert end_cause(handed) == :lost
        assert %Record{failure_cause: :lost, lost_ref: nil} = record_kept!(handed)
        assert [%DispatchRun{state: :ended}] = runs_of(handed)

        for run <- held do
          assert %DispatchRun{state: :ended, end_cause: :build_failed, result_outcome: :error} =
                   Repo.get!(DispatchRun, run.id)

          assert Repo.all(from d in Dispatch, where: d.dispatch_run_id == ^run.id) == []
        end

        refute_received {:deadlock, _query}
        end_waiting!(ctx)
      end
    end

    test "the check of a second loss holds the work items of the held runs before the record",
         ctx do
      handed = builder_handed_over!(ctx)

      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.id == ^handed.record.id),
          set: [lost_ref: "env-1"]
        )

      run = held!(ctx, handed)

      # A close holds the work item `FOR UPDATE`: the check waits there, before the record.
      {first, first_pid} =
        hold(fn ->
          Repo.one!(from w in WorkItem, where: w.id == ^run.work_item_id, lock: "FOR UPDATE")
        end)

      second = start(lose_build(handed))
      await_blocked(second.backend, first_pid)

      assert %Record{} =
               continue(first, fn ->
                 Repo.one(
                   from r in Record, where: r.id == ^handed.record.id, lock: "FOR UPDATE NOWAIT"
                 )
               end)

      commit(first)

      assert Task.await(second.task) != []
      assert %DispatchRun{end_cause: :build_failed} = Repo.get!(DispatchRun, run.id)
    end

    # Once a run's build is over, a claim of a pool of its architecture may give another
    # run the build and take the record the run's end holds; with the workflow model, that
    # end takes the counter after the record, for the next run of the stage. The claim,
    # held, stands in once it took the counter in its free; the end waits longer, so
    # Postgres refuses it.
    @tag needs: [:factory, :registry, :workflow_model]
    test "an end whose build is over holds its record and waits on the counter a claim holds: the end is refused and writes nothing, and the next lost-run check ends it once",
         ctx do
      attach_deadlocks(ctx)

      {:ok, _version} =
        Apiary.Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [
            %{
              "id" => "st_r79kph11eg",
              "name" => "Explore",
              "inputs" => [],
              "sequence" => [
                %{"workflow" => "explore-a-ticket"},
                %{"workflow" => "triage-review"}
              ],
              "outputs" => [],
              "gate" => %{"kind" => "person", "approvers" => "members"}
            }
          ]
        })

      handed = builder_handed_over!(ctx)
      now = DateTime.utc_now()

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^handed.dispatch_run.id),
          set: [build_over_at: now]
        )

      # The run pushed its proposal before its exit.
      push_result!(handed.dispatch_run, handed.run, understood_result())

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
          set: [state: "completed", exit_state: "completed", exited_at: now]
        )

      number = counter(ctx)

      # A claim, held once its free took the counter.
      {claim, claim_backend} = hold(fn -> lock_counter!(ctx) end)

      # The lost-run check ends the run by its exit: it holds the record, ends the run,
      # then waits at the counter for the stage's next run.
      ending = start(fn -> RunEnd.lose(DateTime.utc_now()) end)
      await_waited(ending.backend, claim_backend)
      assert statement(ending.backend) =~ ~s("run_counters")

      log =
        capture_log(fn ->
          # The claim now gives a run the build, at the record the end holds.
          :ok =
            continue(claim, fn ->
              Environments.make_record(handed.collection, handed.dispatch_run.environment_arch)
            end)

          assert Task.await(ending.task, 10_000) == []
        end)

      assert log =~ "run end failed dispatch_run=#{handed.dispatch_run.id} error=Postgrex.Error"
      assert_received {:deadlock, _query}
      commit(claim)

      # The end wrote nothing: the run of the queue is handed over with its slot, no
      # number was taken, and the stage queued no run.
      assert %DispatchRun{state: :handed_over, end_cause: nil} =
               Repo.get!(DispatchRun, handed.dispatch_run.id)

      assert %Dispatch{ended_at: nil, slot_freed_at: nil} =
               Repo.get!(Dispatch, handed.dispatch.id)

      assert counter(ctx) == number
      assert [_one] = runs_of_work_item(handed)

      # The next lost-run check ends it; a second changes nothing. The record keeps its
      # build and records no failure, and the stage queued its next run once.
      Liveness.check(DateTime.utc_now())
      Liveness.check(DateTime.utc_now())

      assert %DispatchRun{state: :ended, end_cause: :run_ended, result_outcome: :proposal} =
               Repo.get!(DispatchRun, handed.dispatch_run.id)

      assert %Record{failure_cause: nil} = record_kept!(handed)
      assert counter(ctx) == number + 1

      assert [
               %DispatchRun{state: :ended},
               %DispatchRun{state: :waiting, workflow: "triage-review"}
             ] =
               runs_of_work_item(handed)
    end

    # The environment image of the workspace of `ctx` for `env-1` on the default machine
    # type's architecture, by a digest, as a build reports it.
    defp environment_image(ctx) do
      organisation_id = ctx.scope.organisation.id
      arch = DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

      name =
        Apiary.Registry.Names.environment_name(
          Apiary.InstanceConfig.registry_instance(),
          organisation_id,
          Apiary.Registry.Names.environment_key(
            organisation_id,
            ctx.scope.workspace.id,
            "env-1",
            arch
          )
        )

      "#{Apiary.Registry.service()}/#{name}@sha256:" <> String.duplicate("7a1c", 16)
    end

    # The record of a fresh collection of another target, Y, in the workspace
    # `workspace_id`, whose environment image is `image`: committed.
    defp other_record!(ctx, image, workspace_id \\ nil) do
      workspace_id = workspace_id || ctx.scope.workspace.id
      collection = collection_fixture(ctx.scope, workspace_id: workspace_id)
      Agent.update(ctx.collections_made, &[collection.adapter_id | &1])

      Repo.insert!(%Record{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: workspace_id,
        arch: DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type()),
        source_collection_id: collection.id,
        environment_image: image
      })
    end

    # A build of target X, claimed once Y's record has the environment image `image`, so
    # its documents send it `{:image, image}`; its record has `image` too, as a build of X
    # recorded it before. Its exit, `failed` with the reason `environment_image_missing`,
    # is folded, and the end of its run of the queue has not run: committed.
    defp environment_missing_handed_over!(ctx, image) do
      handed = builder_handed_over!(ctx)
      run = Repo.get!(Run, handed.run.id)
      assert sent(run, "build")["environment_image"] == image

      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.id == ^handed.record.id),
          set: [environment_image: image]
        )

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^run.id),
          set: [
            state: "failed",
            exit_state: "failed",
            exit_reason: "environment_image_missing",
            exited_at: DateTime.utc_now()
          ]
        )

      handed
    end

    defp environment_image_of(%Record{id: id}),
      do: Repo.one!(from r in Record, where: r.id == ^id, select: r.environment_image)

    test "an end whose environment image was missing clears that name at any digest on the records of its workspace; another workspace's record keeps it",
         ctx do
      image = environment_image(ctx)
      other = other_record!(ctx, image)
      handed = environment_missing_handed_over!(ctx, image)

      # Added after the claim, so the claim read `image`.
      [name, _digest] = String.split(image, "@")
      digest = other_record!(ctx, name <> "@sha256:" <> String.duplicate("5e2f", 16))
      elsewhere = Apiary.OrganisationsFixtures.workspace_fixture(ctx.scope.organisation)
      theirs = other_record!(ctx, image, elsewhere.id)

      assert [_ | _] = RunEnd.run_ended(Repo.get!(Run, handed.run.id))

      assert %DispatchRun{state: :ended} = Repo.get!(DispatchRun, handed.dispatch_run.id)
      assert environment_image_of(handed.record) == nil
      assert environment_image_of(other) == nil
      assert environment_image_of(digest) == nil
      assert environment_image_of(theirs) == image
    end

    test "an end whose environment image was missing skips a record of another target with that image that another transaction holds: Y keeps it, X's is cleared",
         ctx do
      image = environment_image(ctx)
      other = other_record!(ctx, image)
      handed = environment_missing_handed_over!(ctx, image)

      {holder, holder_backend} =
        hold(fn -> Repo.one!(from r in Record, where: r.id == ^other.id, lock: "FOR UPDATE") end)

      ending = start(fn -> RunEnd.run_ended(Repo.get!(Run, handed.run.id)) end)
      refute_blocked(ending.backend, holder_backend)
      assert [_ | _] = Task.await(ending.task, 10_000)
      commit(holder)

      assert %DispatchRun{state: :ended} = Repo.get!(DispatchRun, handed.dispatch_run.id)
      assert environment_image_of(other) == image
      assert environment_image_of(handed.record) == nil
    end
  end

  # The runs of the queue of the work item of `handed`, in the order they were queued.
  defp runs_of_work_item(handed) do
    Repo.all(
      from r in DispatchRun,
        where: r.work_item_id == ^handed.dispatch_run.work_item_id,
        order_by: [r.inserted_at, r.id]
    )
  end

  describe "what a run gave, settled as it ends" do
    # The settle locks the run of the queue first and nothing after it, so it takes turns
    # with an end there: the end stores what the run gave when it is decided, a settle
    # after it finds it stored and writes nothing, and none deadlocks.
    defp stored(handed) do
      %DispatchRun{result_outcome: outcome, result: result} =
        Repo.get!(DispatchRun, handed.dispatch_run.id)

      {outcome, result}
    end

    # The run pushes its proposal during the run, through the run API.
    defp proposal!(handed),
      do: push_result!(handed.dispatch_run, handed.run, understood_result())

    test "a projection of the exit, and a settle at once, after a proposal: one end, stored",
         ctx do
      for _round <- 1..4 do
        handed = handed_over!(ctx)
        proposal!(handed)

        event_fixture(handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})

        [projected, _settled] =
          together([
            fn -> Projector.project(handed.run) end,
            fn -> Settle.settle(handed.dispatch_run.id) end
          ])

        assert {:ok, %Run{}} = projected
        assert {:run_ended, _run} = ended!(ctx, handed)
        assert stored(handed) == {:proposal, nil}
      end
    end

    test "the lost-run check ending a run whose exit came, a settle and a sweep at once",
         ctx do
      for _round <- 1..4 do
        handed = handed_over!(ctx)

        # The projection folded the exit and stopped before its end.
        Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
          set: [state: "completed", exit_state: "completed", exited_at: DateTime.utc_now()]
        )

        now = Dispatches.now()

        together([
          fn -> RunEnd.lose(now) end,
          fn -> Settle.settle(handed.dispatch_run.id) end,
          fn -> Settle.sweep(now) end
        ])

        assert {:run_ended, _run} = ended!(ctx, handed)
        assert stored(handed) == {:none, nil}
      end
    end
  end

  describe "the end of a run whose image was missing" do
    @describetag needs: [:factory, :registry]

    # The end holds the connections and the collections of the records of the image
    # `FOR SHARE`, then the work item `FOR UPDATE`, then the records `FOR UPDATE`, before
    # the run of the queue; it clears the image and queues the next run of the take in
    # with one more attempt, which the next claim gives the build. A listing's part, which
    # holds its connection `FOR UPDATE` and its collections `FOR NO KEY UPDATE`, a release
    # and a close, which hold the work item `FOR UPDATE`, and a second end of the run take
    # turns with it: none deadlocks, the run of the queue ends once, `run_ended`, the image
    # is cleared, no run builds it yet, and one run of the work item waits, unless the work
    # item was closed.
    setup :attach_deadlocks

    setup ctx do
      started = database_now()
      {:ok, made} = Agent.start(fn -> [] end)

      on_exit(fn ->
        :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
        adapters = Agent.get(made, & &1)
        Agent.stop(made)
        Repo.delete_all(from o in Organisation, where: o.id == ^ctx.scope.organisation.id)

        adapter_keys =
          Repo.all(from k in AccessKey, where: k.node_id in ^adapters, select: k.key_id)

        Repo.delete_all(from p in PublicKey, where: p.key_id in ^adapter_keys)
        Repo.delete_all(from c in Connection, where: c.adapter_id in ^adapters)
        Repo.delete_all(from k in AccessKey, where: k.node_id in ^adapters)
        Repo.delete_all(from c in EnrolmentCode, where: c.node_id in ^adapters)
        Repo.delete_all(from n in Node, where: n.id in ^adapters)

        Repo.delete_all(
          from e in Entry,
            where: e.organisation_id == ^Edition.instance_organisation_id(),
            where: e.inserted_at >= ^started
        )

        Ecto.Adapters.SQL.Sandbox.checkin(Repo)
      end)

      target =
        Apiary.NodesFixtures.address_target!(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          @missing_target.system,
          @missing_target.path
        )

      # The target is of a fresh adapter, which the organisation's deletion leaves.
      Agent.update(made, &[target.adapter_id | &1])
      %{collections_made: made, target: target}
    end

    # A collection of the work items' target with `env-1`, its record for the default
    # machine type's architecture with a build of `@image` for that target, and a run of a
    # work item handed over that started in `@image`: committed.
    defp missing_handed_over!(ctx) do
      collection =
        collection_fixture(ctx.scope,
          target_system: @missing_target.system,
          target_path: @missing_target.path,
          environment_ref: "env-1"
        )

      Agent.update(ctx.collections_made, &[collection.adapter_id | &1])
      now = DateTime.utc_now()

      record =
        Repo.insert!(%Record{
          organisation_id: ctx.scope.organisation.id,
          workspace_id: ctx.scope.workspace.id,
          arch: DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type()),
          source_collection_id: collection.id,
          image: @image,
          size: 734_003_200,
          commit: "9c1e4a7b",
          built_at: now,
          reported_ref: "env-1",
          built_ref: "env-1",
          prebuild_image: Apiary.DispatchedRunsFixtures.prebuild_image(),
          built_target_system: @missing_target.system,
          built_target_path: @missing_target.path,
          built_queued_at: now
        })

      handed =
        handed_over_fixture(ctx.scope, ctx.key, %{
          configured_image: @image,
          registration_labels: %{"forge" => "forge.example.com", "repository" => "acme/shop"}
        })

      adapter_id =
        Repo.one!(
          from w in WorkItem,
            where: w.id == ^handed.dispatch_run.work_item_id,
            select: w.adapter_id
        )

      Agent.update(ctx.made, &%{&1 | adapters: [adapter_id | &1.adapters]})
      Map.merge(handed, %{collection: collection, record: record})
    end

    defp missing_exit!(handed),
      do: event_fixture(handed.run, 9, "run.exited", @missing_exit)

    # The exit folded, as a projection that stopped before the end of the run of the
    # queue leaves it.
    defp missing_folded!(handed) do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^handed.run.id),
          set: [
            state: "failed",
            exit_state: "failed",
            exit_reason: "image_missing",
            exited_at: DateTime.utc_now()
          ]
        )
    end

    # A listing's part that sets the collection's `environment_ref` to `ref`, posted with
    # a key enrolled on the collection's adapter here
    # (`Apiary.Adapters.Collections.post_listing/2`): it holds its connection
    # `FOR UPDATE`, then the collection `FOR NO KEY UPDATE`, by ref, then writes it.
    defp part(%{collection: %Collection{} = collection}, ref) do
      connection = Repo.get!(Connection, collection.connection_id)
      key_scope = listing_key!(connection)
      listing_part(key_scope, connection, [collection], ref)
    end

    # The runs of the queue that build the collection, waiting or claimed: none until a
    # claim gives a run the build.
    defp builds(handed) do
      Repo.all(
        from r in DispatchRun,
          where: r.source_collection_id == ^handed.collection.id,
          where: r.state in [:waiting, :claimed]
      )
    end

    # The run of the queue ended once, `run_ended`, the image cleared, no run that builds
    # it, the next run of the work item waiting, attempt 2 of 4, with no build yet, unless
    # `requeued` is false, and no deadlock on any connection. The collection then has no
    # `environment_ref`, and what waits of it and of the work item ends, so the next
    # round's claim takes its explore run.
    defp missing_ended!(ctx, handed, requeued \\ true) do
      assert {:run_ended, %Run{}} = ended!(ctx, handed)
      assert %Record{image: nil, built_queued_at: nil} = Repo.get!(Record, handed.record.id)
      assert builds(handed) == []
      refute_received {:deadlock, _query}

      waiting =
        Repo.all(
          from r in DispatchRun,
            where: r.work_item_id == ^handed.dispatch_run.work_item_id,
            where: fragment("? = 'waiting'", r.state)
        )

      if requeued,
        do:
          assert(
            [%DispatchRun{attempt: 2, of: 4, image_requeue: true, environment_ref: nil}] =
              waiting
          ),
        else: assert(waiting == [])

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^handed.collection.id),
          set: [environment_ref: nil]
        )

      {_count, _rows} =
        Repo.update_all(
          from(r in DispatchRun,
            where:
              r.source_collection_id == ^handed.collection.id or
                r.work_item_id == ^handed.dispatch_run.work_item_id,
            where: fragment("? = 'waiting'", r.state)
          ),
          set: [state: :ended, end_cause: :collection_ended]
        )
    end

    test "a part holds the collection: the end waits there, before the work item and the records",
         ctx do
      handed = missing_handed_over!(ctx)
      missing_exit!(handed)
      # The part, held open once it changed the collection's ref to `env-2`.
      {first, first_pid} = hold(part(handed, "env-2"))
      assert first.result == {:ok, :accepted}

      second = start(fn -> Projector.project(handed.run) end)
      await_blocked(second.backend, first_pid)
      assert statement(second.backend) =~ ~s(FROM "adapter_connections")

      # Waiting on the connection, the end holds neither the work item nor the record:
      # the part's transaction locks both without waiting.
      continue(first, fn ->
        Repo.one!(
          from w in WorkItem,
            where: w.id == ^handed.dispatch_run.work_item_id,
            lock: "FOR UPDATE NOWAIT"
        )

        Repo.one!(from r in Record, where: r.id == ^handed.record.id, lock: "FOR UPDATE NOWAIT")
      end)

      commit(first)

      assert {:ok, %Run{}} = Task.await(second.task)
      missing_ended!(ctx, handed)
    end

    test "and a claim at once that gives a held run the build: none deadlocks, one run builds",
         ctx do
      for round <- 1..6 do
        handed = missing_handed_over!(ctx)
        missing_exit!(handed)
        collection = from(c in Collection, where: c.id == ^handed.collection.id)

        # The collection's ref moves on to `env-2`, so the record's build, of `env-1`, no
        # longer serves it: a run of its target waits, and a claim gives it the build of
        # `env-2` and inserts the record where there is none: it is there, and the end
        # holds it `FOR UPDATE` and clears its image (`Apiary.Environments.forget_image/3`).
        # The claim takes no run number: the run took one when it was queued
        # (`Apiary.Dispatches.Queued`).
        {1, _rows} = Repo.update_all(collection, set: [environment_ref: "env-2"])
        held = held!(ctx, handed)
        :ok = walks_resolved!()

        [claimed, projected] =
          together([
            fn ->
              Dispatches.claim(
                ctx.key,
                Dispatches.now(),
                "",
                nil,
                Apiary.DispatchedRunsFixtures.prebuild_image()
              )
            end,
            fn -> Projector.project(handed.run) end
          ])

        refute_received {:deadlock, _query}
        assert {:ok, %{run: %DispatchRun{id: claimed_id}}} = claimed, "round #{round}"
        assert claimed_id == held.id, "round #{round}"
        assert {:ok, %Run{}} = projected, "round #{round}"

        # The run of the queue ended once, `run_ended`, and the record's image is cleared.
        assert %DispatchRun{state: :ended, end_cause: :run_ended} =
                 Repo.get!(DispatchRun, handed.dispatch_run.id)

        assert %Record{image: nil} = Repo.get!(Record, handed.record.id)

        # The runs that build the collection are of `env-2`: the one the claim took, and
        # none waits.
        builds =
          Repo.all(
            from r in DispatchRun,
              where: r.source_collection_id == ^handed.collection.id,
              where: r.state in [:waiting, :claimed],
              select: {r.state, r.environment_ref}
          )

        assert [{:claimed, "env-2"}] = builds

        # What waits or is claimed of the collection and of the held run ends, and the
        # collection has no `environment_ref`, so the next round starts clean.
        {_count, _rows} =
          Repo.update_all(
            from(r in DispatchRun,
              where:
                r.source_collection_id == ^handed.collection.id or r.id == ^held.id or
                  r.work_item_id == ^handed.dispatch_run.work_item_id,
              where: r.state in [:waiting, :claimed]
            ),
            set: [state: :ended, end_cause: :collection_ended]
          )

        {1, _rows} = Repo.update_all(collection, set: [environment_ref: nil])
      end
    end

    test "and a part at once: none deadlocks, the next run waits", ctx do
      for _round <- 1..4 do
        handed = missing_handed_over!(ctx)
        missing_exit!(handed)

        [projected, {:ok, :accepted}] =
          together([fn -> Projector.project(handed.run) end, part(handed, "env-2")])

        assert {:ok, %Run{}} = projected
        missing_ended!(ctx, handed)
      end
    end

    test "and two releases at once: the end decides, none deadlocks", ctx do
      for _round <- 1..4 do
        handed = missing_handed_over!(ctx)
        missing_exit!(handed)

        sides = [
          fn -> {:projection, Projector.project(handed.run)} end,
          fn -> {:release, release(ctx, handed)} end,
          fn -> {:release, release(ctx, handed)} end
        ]

        answers = together(Enum.take(sides, sides(length(sides))))
        assert {:projection, {:ok, %Run{}}} = List.keyfind(answers, :projection, 0)

        assert Enum.all?(
                 for({:release, answer} <- answers, do: answer),
                 &(&1 in [{:error, :machine_exists}, {:error, :gone}])
               )

        missing_ended!(ctx, handed)
      end
    end

    test "and a close at once: the end decides, none deadlocks", ctx do
      for _round <- 1..4 do
        handed = missing_handed_over!(ctx)
        missing_exit!(handed)
        work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, handed.dispatch_run.work_item_id))

        [projected, closed] =
          together([
            fn -> Projector.project(handed.run) end,
            fn -> Apiary.WorkItems.close(ctx.scope, work_item) end
          ])

        assert {:ok, %Run{}} = projected
        assert {:ok, %WorkItem{state: :closed}} = closed
        missing_ended!(ctx, handed, false)
      end
    end

    test "the projection's end and the checks at once: one end", ctx do
      for _round <- 1..4 do
        handed = missing_handed_over!(ctx)
        missing_exit!(handed)
        now = Dispatches.now()

        sides = [
          fn -> {:projection, Projector.project(handed.run)} end,
          fn -> {:check, Liveness.check(now)} end,
          fn -> {:lose, RunEnd.lose(now)} end
        ]

        answers = together(Enum.take(sides, sides(length(sides))))
        assert {:projection, {:ok, %Run{}}} = List.keyfind(answers, :projection, 0)
        missing_ended!(ctx, handed)
      end
    end

    test "two lost-run checks of a folded exit at once: one end", ctx do
      for _round <- 1..4 do
        handed = missing_handed_over!(ctx)
        missing_folded!(handed)
        now = Dispatches.now()

        together([fn -> RunEnd.lose(now) end, fn -> RunEnd.lose(now) end])
        missing_ended!(ctx, handed)
      end
    end

    # A claim takes the run counter in its free, when a lapsed run waits again, and then
    # the record of the build it gives; the end of a run whose image was missing takes
    # the records, then the counter for the next run of its take in. The two can wait on
    # each other: Postgres refuses one of them (`deadlock_detected`), which writes
    # nothing, and the next try makes it. Here the other side stands in for each, held
    # open, and the side under test waits longer, so its check finds the cycle first.
    test "a claim that holds the counter waits on a record an end holds: the claim is refused and writes nothing, and the next claim gives the build",
         ctx do
      handed = missing_handed_over!(ctx)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^handed.collection.id),
          set: [environment_ref: "env-2"]
        )

      held = held!(ctx, handed)
      :ok = walks_resolved!()

      # A claim gives the held run the build of `env-2`; its lease has lapsed by `later`.
      assert {:ok, %{run: %DispatchRun{id: id}, dispatch: lapsed}} =
               Dispatches.claim(
                 ctx.key,
                 Dispatches.now(),
                 "",
                 nil,
                 Apiary.DispatchedRunsFixtures.prebuild_image()
               )

      assert id == held.id
      later = DateTime.add(lapsed.lease_until, 1, :second)

      number = counter(ctx)

      runs =
        Repo.aggregate(from(r in Run, where: r.workspace_id == ^ctx.scope.workspace.id), :count)

      record = Repo.get!(Record, handed.record.id)

      # The end of the run whose image was missing, held once it holds the record.
      {ending, ending_backend} =
        hold(fn ->
          Repo.one!(from r in Record, where: r.id == ^handed.record.id, lock: "FOR UPDATE")
        end)

      # The claim lapses the dispatch, takes the counter for the run that waits again, takes
      # that run and gives it the build: it waits at the record.
      claim =
        start(fn ->
          Dispatches.claim(
            ctx.key,
            later,
            "",
            nil,
            Apiary.DispatchedRunsFixtures.prebuild_image()
          )
        end)

      await_waited(claim.backend, ending_backend)
      assert statement(claim.backend) =~ ~s(INSERT INTO "environments")

      log =
        capture_log(fn ->
          # The end now asks for the counter, which the claim holds.
          _number = continue(ending, fn -> lock_counter!(ctx) end)
          assert Task.await(claim.task, 10_000) == {:error, :unavailable}
        end)

      assert log =~ "a claim could not be made: Postgrex.Error"
      assert_received {:deadlock, _query}

      # The claim wrote nothing: the dispatch has not lapsed, the run is still claimed, no
      # number was taken and no record changed.
      assert %Dispatch{stale_at: nil, slot_freed_at: nil} = Repo.get!(Dispatch, lapsed.id)
      assert %DispatchRun{state: :claimed} = Repo.get!(DispatchRun, held.id)
      commit(ending)
      assert counter(ctx) == number

      assert Repo.aggregate(
               from(r in Run, where: r.workspace_id == ^ctx.scope.workspace.id),
               :count
             ) ==
               runs

      assert Repo.get!(Record, handed.record.id) == record

      # The next claim, as the starter sends it again after the 503, lapses the dispatch,
      # numbers the run that waits again, and gives it the build again.
      assert {:ok, %{run: %DispatchRun{} = again, registered: %Run{number: renumbered}}} =
               Dispatches.claim(
                 ctx.key,
                 later,
                 "",
                 nil,
                 Apiary.DispatchedRunsFixtures.prebuild_image()
               )

      assert again.id == held.id
      assert DispatchRun.builds?(again)
      assert %DispatchRun{environment_ref: "env-2"} = again
      assert renumbered == number + 1
      assert counter(ctx) == number + 1
      assert %Dispatch{stale_at: %DateTime{}} = Repo.get!(Dispatch, lapsed.id)
    end

    test "an end that holds a record waits on the counter a claim holds: the end is refused and writes nothing, and the next lost-run check ends the run once",
         ctx do
      handed = missing_handed_over!(ctx)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^handed.collection.id),
          set: [environment_ref: "env-2"]
        )

      missing_exit!(handed)
      number = counter(ctx)

      # A claim, held once its free took the counter.
      {claim, claim_backend} = hold(fn -> lock_counter!(ctx) end)

      # The exit's projection ends the run: it holds the record, ends the run and clears
      # the image, then waits at the counter for the next run of the take in.
      ending = start(fn -> Projector.project(handed.run) end)
      await_waited(ending.backend, claim_backend)
      assert statement(ending.backend) =~ ~s("run_counters")

      log =
        capture_log(fn ->
          # The claim now gives a run the build, at the record the end holds.
          collection = Repo.get!(Collection, handed.collection.id)

          :ok =
            continue(claim, fn -> Environments.make_record(collection, handed.record.arch) end)

          assert {:ok, %Run{}} = Task.await(ending.task, 10_000)
        end)

      assert log =~ "Postgrex.Error"
      assert_received {:deadlock, _query}
      commit(claim)

      # The projection stored the exit, and the end wrote nothing: the run of the queue is
      # handed over, its slot held, the image kept and no run of the work item waits.
      assert %Run{exit_reason: "image_missing"} = Repo.get!(Run, handed.run.id)

      assert %DispatchRun{state: :handed_over, end_cause: nil} =
               Repo.get!(DispatchRun, handed.dispatch_run.id)

      assert %Dispatch{ended_at: nil, slot_freed_at: nil} =
               Repo.get!(Dispatch, handed.dispatch.id)

      assert %Record{image: @image} = Repo.get!(Record, handed.record.id)
      assert counter(ctx) == number

      refute Repo.exists?(
               from r in DispatchRun,
                 where: r.work_item_id == ^handed.dispatch_run.work_item_id,
                 where: fragment("? = 'waiting'", r.state)
             )

      # The next lost-run check ends it, as the projection would have; a second check
      # changes nothing.
      Liveness.check(DateTime.utc_now())
      Liveness.check(DateTime.utc_now())
      assert counter(ctx) == number + 1
      missing_ended!(ctx, handed)
    end
  end

  # The last number of the runs of the scope's workspace.
  defp counter(ctx) do
    Repo.one!(
      from c in "run_counters",
        where: c.workspace_id == ^Ecto.UUID.dump!(ctx.scope.workspace.id),
        select: c.last_number
    )
  end

  # The scope's workspace's run counter locked `FOR UPDATE`, as a run's number takes it,
  # with no number taken.
  defp lock_counter!(ctx) do
    Repo.one!(
      from c in "run_counters",
        where: c.workspace_id == ^Ecto.UUID.dump!(ctx.scope.workspace.id),
        lock: "FOR UPDATE",
        select: c.last_number
    )
  end

  test "the checks and two releases at once: one decides, the slot is freed once",
       ctx do
    for _round <- 1..3 do
      handed = handed_over!(ctx)
      at = past_backstop(handed)

      ends = [
        fn -> {:check, Liveness.check(at)} end,
        fn -> {:lose, RunEnd.lose(at)} end,
        fn -> {:release, release(ctx, handed)} end,
        fn -> {:release, release(ctx, handed)} end
      ]

      answers = together(Enum.take(ends, sides(length(ends))))

      releases = for {:release, answer} <- answers, do: answer
      assert Enum.all?(releases, &(&1 in [{:error, :machine_exists}, {:error, :gone}]))

      {cause, _run} = ended!(ctx, handed)
      assert cause in [:lost, :run_ended]

      # A second round of the same ends changes nothing.
      before = Repo.get!(Dispatch, handed.dispatch.id)
      together(Enum.take(ends, sides(length(ends))))
      assert Repo.get!(Dispatch, handed.dispatch.id) == before
      assert {^cause, _run} = ended!(ctx, handed)
    end
  end
end

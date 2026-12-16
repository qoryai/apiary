defmodule Apiary.Dispatches.ReleaseTest do
  # A node pool's starter gives back the run of a dispatch its pool claimed
  # (`Apiary.Dispatches.Release`): each refusal in the contract's order, the lapse judged
  # before anything else and committed, a dispatch handed over by its `dispatched` or by
  # the redemption of its run code `machine_exists`, writing nothing; an explore run that
  # waits again, and a run that builds its target's environment image that waits again,
  # with no failure recorded, and is given the build again; the registered run failed,
  # `machine_not_made`, out of its run of the queue, and the starter's reason kept on the
  # dispatch; and the one audit entry, about the pool. A release that cannot be written is
  # `ApiaryWeb.Contract.ReleaseControllerTest`'s.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{AccessKeys, Dispatches, Repo}
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @reason "The job could not start."

  setup do
    %{scope: scope} = sign_up_fixture()
    Map.put(handover_place_fixture(scope), :scope, scope)
  end

  defp queued!(ctx, attrs \\ %{}) do
    work_item = work_item_fixture(ctx.scope, attrs)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {work_item, run}
  end

  # A run of a fresh work item whose target a fresh collection names with `env-1`,
  # queued: a claim of the pool gives it the build and makes the pool's environment record
  # of the collection. The run of the queue and the collection.
  defp build!(ctx) do
    collection = collection_fixture(ctx.scope)
    work_item = target_work_item!(ctx.scope, collection)
    {Repo.get_by!(DispatchRun, work_item_id: work_item.id), collection}
  end

  # A run claimed, which registers it: what the claim answered, its dispatch not yet
  # handed over.
  defp claimed!(ctx) do
    {:ok, claimed} = Apiary.DispatchedRunsFixtures.walked_claim(ctx.key, Dispatches.now())
    claimed
  end

  defp started!(ctx), do: claimed!(ctx).dispatch

  # A run claimed and its machine started, which hands it over: its dispatch and its
  # registered run.
  defp handed_over!(ctx) do
    %{dispatch: dispatch, registered: run} = dispatched!(ctx.key)
    {dispatch, run}
  end

  defp release(key, dispatch), do: Dispatches.release(key, id(dispatch), %{reason: @reason})

  defp id(%Dispatch{public_id: public_id}), do: public_id
  defp id(public_id), do: public_id

  defp dispatch!(%Dispatch{id: id}), do: Repo.get!(Dispatch, id)
  defp queue_run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)
  # The environment record of `collection`, which the claim that gave the build made.
  defp record!(collection), do: Repo.get_by!(Record, source_collection_id: collection.id)

  defp registered(%DispatchRun{id: id}),
    do:
      Repo.one(
        from r in Apiary.RunEventsFixtures.registered_runs(), where: r.dispatch_run_id == ^id
      )

  defp entries, do: Repo.all(from e in Entry, where: e.action == "dispatch.release")

  defp runs_of(%WorkItem{id: id}),
    do: Repo.all(from r in DispatchRun, where: r.work_item_id == ^id, order_by: r.attempt)

  # Past its lease, as the clock would have it ten minutes and more after the claim.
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

  # A dispatch handed over, its claim, its dispatched and its handover moved back so the
  # clock is past its lease, as ten minutes and more after the claim.
  defp lapse_handed_over!(%Dispatch{id: id}) do
    now = DateTime.utc_now()

    lease_until = %{
      DateTime.truncate(DateTime.add(now, -60, :second), :second)
      | microsecond: {0, 6}
    }

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^id),
        set: [
          claimed_at: DateTime.add(now, -700, :second),
          dispatched_at: DateTime.add(now, -690, :second),
          handed_over_at: DateTime.add(now, -680, :second),
          lease_until: lease_until
        ]
      )
  end

  # The dispatch ended `released`, its slot freed at its end, and its run of the queue
  # with no registered run: the one its claim registered failed and left it.
  defp released!(ctx, dispatch, queued) do
    assert %Dispatch{end_cause: :released, ended_at: %DateTime{} = at, slot_freed_at: at} =
             dispatch!(dispatch)

    assert Slots.held(ctx.pool.id) == 0
    assert registered(queued) == nil
  end

  # What a refused release leaves as it was.
  defp state(queued, dispatch), do: {queue_run!(queued), dispatch!(dispatch), registered(queued)}

  # The one entry, by the pool's key, about `subject`, with `came` and the rest.
  defp entry!(ctx, dispatch, subject, details) do
    assert [entry] = entries()
    assert {entry.subject_kind, entry.subject_id} == subject
    assert {entry.actor_kind, entry.actor_id} == {:access_key, ctx.key.id}

    assert entry.details ==
             Map.merge(
               %{"dispatch_id" => dispatch.public_id, "reason" => @reason},
               details
             )
  end

  describe "the refusals, in the contract's order" do
    test "an id not of a dispatch's shape, unknown, or another pool's is forbidden, before any lock, writing nothing",
         ctx do
      {_work_item, queued} = queued!(ctx)
      dispatch = started!(ctx)
      lapse!(dispatch)
      %{access_key: other} = enrolled_key_fixture(ctx.scope, pool_fixture(ctx.scope))

      assert release(ctx.key, "not-a-dispatch") == {:error, :forbidden}
      assert release(ctx.key, "dp_0000000000000000") == {:error, :forbidden}
      assert release(other, dispatch) == {:error, :forbidden}

      # The lapse is not judged for a key refused: the dispatch stays as it was.
      assert %Dispatch{stale_at: nil, ended_at: nil, slot_freed_at: nil} = dispatch!(dispatch)
      assert queue_run!(queued).state == :claimed
      assert entries() == []
    end

    test "a key revoked since is unauthorized", ctx do
      queued!(ctx)
      dispatch = started!(ctx)
      {:ok, _revoked} = AccessKeys.revoke_access_key(ctx.scope, ctx.key)

      assert release(ctx.key, dispatch) == {:error, :unauthorized}
      assert %Dispatch{ended_at: nil} = dispatch!(dispatch)
    end

    test "a dispatch that ended is gone, and nothing is written", ctx do
      {_work_item, queued} = queued!(ctx)
      dispatch = started!(ctx)
      assert release(ctx.key, dispatch) == :ok
      ended = dispatch!(dispatch)

      assert release(ctx.key, dispatch) == {:error, :gone}
      assert dispatch!(dispatch) == ended
      assert queue_run!(queued).state == :waiting
      assert length(entries()) == 1
    end

    test "a dispatch whose lease lapsed is lease_expired, the lapse committed: the run waits again",
         ctx do
      {_work_item, queued} = queued!(ctx)
      dispatch = started!(ctx)
      lapse!(dispatch)

      assert release(ctx.key, dispatch) == {:error, :lease_expired}

      assert %Dispatch{stale_at: %DateTime{}, ended_at: nil, slot_freed_at: %DateTime{}} =
               dispatch!(dispatch)

      assert queue_run!(queued).state == :waiting
      assert registered(queued) == nil

      # Stale already: lease_expired again, and still nothing ends.
      assert release(ctx.key, dispatch) == {:error, :lease_expired}
      assert queue_run!(queued).state == :waiting
      assert entries() == []
    end

    test "after dispatched is machine_exists, and nothing is written", ctx do
      {_work_item, queued} = queued!(ctx)
      {dispatch, run} = handed_over!(ctx)
      before = state(queued, dispatch)

      assert release(ctx.key, dispatch) == {:error, :machine_exists}
      assert state(queued, dispatch) == before
      assert %DispatchRun{state: :handed_over} = queue_run!(queued)
      assert registered(queued).id == run.id
      assert Slots.held(ctx.pool.id) == 1
      assert entries() == []
    end

    test "after the redemption of the run code, before dispatched, is machine_exists", ctx do
      {_work_item, queued} = queued!(ctx)
      %{dispatch: dispatch, run_code: code} = claimed!(ctx)
      _run_key = redeemed_run_key!(code)
      before = state(queued, dispatch)

      assert %Dispatch{dispatched_at: nil, handed_over_at: %DateTime{}} = dispatch!(dispatch)
      assert release(ctx.key, dispatch) == {:error, :machine_exists}
      assert state(queued, dispatch) == before
      assert %Run{run_key_payload: payload} = registered(queued)
      assert is_binary(payload)
      assert entries() == []
    end

    test "machine_exists comes before lease_expired: past its lease, a dispatch handed over",
         ctx do
      {_work_item, queued} = queued!(ctx)
      {dispatch, _run} = handed_over!(ctx)
      lapse_handed_over!(dispatch)
      assert DateTime.compare(Dispatches.now(), dispatch!(dispatch).lease_until) == :gt

      assert release(ctx.key, dispatch) == {:error, :machine_exists}
      assert %DispatchRun{state: :handed_over} = queue_run!(queued)
      assert %Dispatch{stale_at: nil, ended_at: nil} = dispatch!(dispatch)
    end

    test "gone comes before machine_exists: a dispatch handed over whose run ended", ctx do
      {_work_item, queued} = queued!(ctx)
      {dispatch, run} = handed_over!(ctx)
      run = Repo.get!(Run, run.id)

      Apiary.RunEventsFixtures.event_fixture(run, 1, "run.exited", %{
        "state" => "succeeded",
        "exit_code" => 0
      })

      {:ok, _run} = Apiary.Runs.Projector.project(run)
      before = state(queued, dispatch)

      assert %DispatchRun{state: :ended} = queue_run!(queued)
      assert release(ctx.key, dispatch) == {:error, :gone}
      assert state(queued, dispatch) == before
      assert entries() == []
    end
  end

  describe "an explore run" do
    test "whose machine was reported keeps its slot past the release, until gone", ctx do
      {_work_item, queued} = queued!(ctx)
      dispatch = started!(ctx)

      :ok = Dispatches.report_machine_end(ctx.key, dispatch.public_id, %{state: :deleting})
      assert release(ctx.key, dispatch) == :ok

      assert queue_run!(queued).state == :waiting
      assert %Dispatch{end_cause: :released, slot_freed_at: nil} = dispatch!(dispatch)
      assert Slots.held(ctx.pool.id) == 1

      :ok = Dispatches.report_machine_end(ctx.key, dispatch.public_id, %{state: :gone})
      assert %Dispatch{slot_freed_at: %DateTime{}} = dispatch!(dispatch)
      assert Slots.held(ctx.pool.id) == 0
    end

    test "ends where its work item left its stage, also as its lease lapses", ctx do
      for give_back <- [:release, :lapse] do
        {work_item, queued} = queued!(ctx)
        dispatch = started!(ctx)
        left = [stage_id: "st_6ns22c4pav"]
        Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id), set: left)
        at = [stage_id: "st_2qk8vcr5td"]
        Apiary.StagesFixtures.place_row!(work_item.id, at)

        if give_back == :release,
          do: assert(release(ctx.key, dispatch) == :ok),
          else: Dispatches.sweep(dispatch.lease_until)

        assert %DispatchRun{state: :ended, end_cause: :superseded} = queue_run!(queued)
        refute Repo.exists?(from r in Run, where: r.dispatch_run_id == ^queued.id)
      end

      assert [%{details: %{"waits" => false}}] = entries()
    end

    test "waits again, the same run_id and queued_at; the dispatch ends released", ctx do
      {work_item, queued} = queued!(ctx)
      %{dispatch: dispatch, run_code: code} = claimed!(ctx)
      assert bound_gateway(code) == ctx.gateway.id

      assert release(ctx.key, dispatch) == :ok

      run = queue_run!(queued)
      assert %DispatchRun{state: :waiting, end_cause: nil} = run
      assert {run.run_id, run.queued_at} == {queued.run_id, queued.queued_at}
      released!(ctx, dispatch, queued)
      assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).state == :exploring
      assert [_only] = runs_of(work_item)

      entry!(ctx, dispatch, {"node", ctx.pool.id}, %{
        "step" => "workflow",
        "handed_over" => false,
        "waits" => true
      })

      # The code redeems nothing.
      pair = Apiary.AccessKeysFixtures.ed25519_key_pair()
      request = run_code_request(code, pair, DateTime.utc_now())

      assert Apiary.Runs.RunCode.redeem(request, relayed_by: ctx.gateway.id) ==
               {:error, :unauthorized}

      # The next claim takes the same run again, with a new dispatch.
      %{dispatch: again} = dispatched!(ctx.key)
      assert again.dispatch_run_id == queued.id
      assert again.id != dispatch.id
    end

    test "keeps the registered run, failed, machine_not_made, with the starter's reason on the dispatch",
         ctx do
      {work_item, queued} = queued!(ctx)
      %{dispatch: dispatch, registered: registered} = claimed!(ctx)

      assert release(ctx.key, dispatch) == :ok

      assert %Dispatch{release_reason: @reason} = dispatch!(dispatch)
      failed = Repo.get!(Run, registered.id)

      assert %Run{
               state: "failed",
               reason: "machine_not_made",
               start_failure: "machine_not_made",
               start_failed_at: %DateTime{},
               dispatch_run_id: nil,
               run_documents: nil,
               exited_at: nil,
               outcome_state: nil
             } = failed

      assert failed.dispatch_id == dispatch.id
      assert failed.public_id == registered.public_id
      assert failed.node_run_id != queued.run_id

      # Its page reads the starter's reason, and the pool it was claimed by.
      {:ok, shown} = Apiary.Runs.Record.fetch_run(ctx.scope, failed.public_id)

      assert ApiaryWeb.RunComponents.reason_words(shown) ==
               "No machine was made: The job could not start."

      assert ApiaryWeb.RunComponents.place_of(shown) == {:pool, ctx.pool.name}

      # The runs list finds it under its pool's name.
      by_pool = Apiary.Runs.Filters.parse(%{"host" => ctx.pool.name}, :runs)
      assert Apiary.Runs.count_runs(ctx.scope, by_pool) == 1

      # No outcome reaches it, under the pool's key.
      assert give_outcome(ctx.key, failed, "succeeded") == {:error, :not_found}

      # The work waits again: the work item explores, its one run is queued with no
      # result, and nothing reads the failed run as the run of the queue's.
      assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).state == :exploring
      assert %DispatchRun{state: :waiting, result_outcome: nil} = queue_run!(queued)
      assert registered(queued) == nil

      assert [%{place: :queued, run: nil}] =
               Apiary.WorkItems.Explore.steps(work_item.id, :all, DateTime.utc_now())

      # The next claim registers a new run of the same run of the queue, under its run
      # id; the failed run stays as it was.
      %{registered: next} = claimed!(ctx)
      assert next.id != failed.id
      assert next.node_run_id == queued.run_id
      assert registered(queued).id == next.id
      assert Repo.get!(Run, failed.id) == failed
    end
  end

  describe "a run that builds its target's environment image" do
    @describetag needs: [:factory, :registry]

    test "waits again, no failure is recorded, and the next claim gives it the build again",
         ctx do
      {queued, collection} = build!(ctx)
      dispatch = started!(ctx)
      assert DispatchRun.builds?(queue_run!(queued))

      assert release(ctx.key, dispatch) == :ok

      run = queue_run!(queued)
      assert %DispatchRun{state: :waiting} = run
      assert {run.run_id, run.queued_at} == {queued.run_id, queued.queued_at}
      released!(ctx, dispatch, queued)

      assert %Record{failure_cause: nil, failure_reason: nil, failed_at: nil, lost_ref: nil} =
               record!(collection)

      assert %Run{state: "failed", start_failure: "machine_not_made", dispatch_run_id: nil} =
               Repo.one!(from r in Run, where: r.dispatch_id == ^dispatch.id)

      entry!(ctx, dispatch, {"node", ctx.pool.id}, %{
        "step" => "workflow",
        "handed_over" => false,
        "waits" => true
      })

      # No other run took the build meanwhile: the next claim gives it to the same run.
      %{run: %DispatchRun{id: id}} = claimed!(ctx)
      assert id == queued.id
      assert DispatchRun.builds?(queue_run!(queued))
    end

    test "after dispatched is machine_exists, and the record is left as it was", ctx do
      {queued, collection} = build!(ctx)
      {dispatch, _run} = handed_over!(ctx)
      kept = record!(collection)

      assert release(ctx.key, dispatch) == {:error, :machine_exists}
      assert %DispatchRun{state: :handed_over} = queue_run!(queued)
      assert DispatchRun.builds?(queue_run!(queued))
      assert record!(collection) == kept
      assert entries() == []
    end
  end
end

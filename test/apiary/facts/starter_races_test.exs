defmodule Apiary.Facts.StarterRacesTest do
  # The runs that an adapter's events start (`Apiary.Facts.Starter`), and the claim of
  # one that a red base holds (`Apiary.Facts.Base`), each against what comes at the same
  # moment, on separate connections, outside the SQL sandbox. Not async: what these tests
  # commit is visible to every other test while they run, and they delete it again before
  # they end; the adapters and the keys' public halves, which outlive an organisation, by
  # what they made.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.AccessKeysFixtures
  import Apiary.DeliveryFixtures, only: [change_request_fixture: 2]
  import Apiary.DispatchedRunsFixtures, only: [walk_resolved!: 2, workspace_gateway!: 1]
  import Apiary.NodesFixtures
  import Apiary.Races
  import Apiary.StagesFixtures, only: [start_id: 1, starts_fixture: 2, taken_in_fixture: 1]

  alias Apiary.Accounts.Scope
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.{Dispatches, Facts, Repo, Stages}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Facts.{Base, Fact}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.WorkItems.WorkItem
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: [:factory, :workflow_model]

  @plan "st_2qk8vcr5td"
  @build "st_6ns22c4pav"
  @kinds ~w(change.conflicted change.checks_failed change.base_failed)

  @starts [
    %{
      "id" => "resolve-conflicts",
      "workflow" => "resolve-conflicts",
      "when" => %{"event" => "change.conflicted"}
    },
    %{
      "id" => "fix-checks",
      "workflow" => "fix-checks",
      "when" => %{"event" => "change.checks_failed"}
    },
    %{
      "id" => "triage-review",
      "workflow" => "triage-review",
      "when" => %{"feedback" => "new"}
    }
  ]

  setup_all :clean_up_leftovers
  setup :setup_races

  # A work item at the gate of Build, after Plan, its run ended, with processes that start
  # on events and feedback, and an open change request that the run opened, and the key of a pool of its workspace.
  setup do
    started = database_now()
    %{scope: scope} = sign_up()
    gateway = workspace_gateway!(scope)
    %{access_key: key, pair: pair} = enrolled_key_fixture(scope, pool_fixture(scope))
    work_item = at_gate!(scope)
    adapter = Repo.get!(Node, work_item.adapter_id)

    public_keys = [
      pair.public_key
      | Repo.all(from k in AccessKey, where: k.node_id == ^gateway.id, select: k.public_key)
    ]

    on_exit(fn -> clean_up(scope, adapter.id, public_keys, started) end)

    Repo.update_all(from(n in Node, where: n.id == ^adapter.id),
      set: [event_kinds: Enum.map(@kinds, &%{"kind" => &1, "label" => &1})]
    )

    collection = Repo.one!(from c in Collection, where: c.adapter_id == ^adapter.id)
    ref = collection.external_ref

    change_request_fixture(work_item, adapter_id: adapter.id, collection: ref, external_ref: "34")

    node = Repo.get!(Node, adapter.id)
    adapter_key = %AccessKey{node_id: node.id, node: node}

    %{
      scope: scope,
      key: key,
      work_item: work_item,
      key_scope: %Scope{access_key: adapter_key},
      change: {:change_ref, ref, "34"},
      place: {:collection, ref},
      adapter: adapter,
      ref: ref,
      started: started
    }
  end

  defp at_gate!(scope) do
    stage = %{
      "id" => @build,
      "name" => "Build",
      "shared_run" => true,
      "inputs" => [],
      "sequence" => [%{"workflow" => "implement-changes"}],
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }

    # Plan first: the gate of the first stage, Explore's, reads no note of a process.
    plan = %{
      stage
      | "id" => @plan,
        "name" => "Plan",
        "sequence" => [%{"workflow" => "plan-the-build"}],
        "gate" => %{"kind" => "none"}
    }

    plan = Map.delete(plan, "shared_run")

    document = %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [plan, stage]
    }

    {:ok, _version} = Apiary.Processes.save(scope, scope.workspace, document)

    starts_fixture(scope.workspace, @starts)

    work_item = taken_in_fixture(scope)

    Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    Apiary.StagesFixtures.place_row!(work_item.id, stage_id: @build, stage_state: :at_gate)

    Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
  end

  defp clean_up(scope, adapter, public_keys, started) do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
    adapter_keys = Repo.all(from k in AccessKey, where: k.node_id == ^adapter, select: k.key_id)
    Repo.delete_all(from p in PublicKey, where: p.key_id in ^adapter_keys)
    Repo.delete_all(from p in PublicKey, where: p.public_key in ^public_keys)
    Repo.delete_all(from c in Connection, where: c.adapter_id == ^adapter)
    Repo.delete_all(from k in AccessKey, where: k.node_id == ^adapter)
    Repo.delete_all(from c in EnrolmentCode, where: c.node_id == ^adapter)
    Repo.delete_all(from n in Node, where: n.id == ^adapter)

    Repo.delete_all(
      from e in Apiary.Audit.Entry,
        where: e.organisation_id == ^Apiary.Edition.instance_organisation_id(),
        where: e.inserted_at >= ^started
    )

    Sandbox.checkin(Repo)
  end

  defp report(ctx, kind, subject, opts \\ []) do
    Facts.report(ctx.key_scope, %{
      time: DateTime.utc_now(),
      kind: kind,
      key: Keyword.get(opts, :key, "9a8b7c6d5e4f"),
      state: Keyword.get(opts, :state, :open),
      summary: "The change needs work.",
      subject: subject,
      comment: nil,
      url: nil
    })
  end

  # The runs of the work item that did not end.
  defp live(ctx) do
    Repo.all(
      from r in DispatchRun, where: r.work_item_id == ^ctx.work_item.id and r.state != :ended
    )
  end

  # The run that an event started on a red base: it waits.
  defp held!(ctx) do
    {:ok, :accepted} = report(ctx, "change.base_failed", ctx.place)
    {:ok, :accepted} = report(ctx, "change.checks_failed", ctx.change)
    fix_checks = start_id("fix-checks")
    assert [%DispatchRun{state: :waiting, list_entry_id: ^fix_checks} = run] = live(ctx)
    walk_resolved!(run, access_level: :write)
    assert Base.held?(run)
    run
  end

  defp cleared(ctx), do: report(ctx, "change.base_failed", ctx.place, state: :cleared)

  defp ask(ctx) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    Stages.request_changes(ctx.scope, work_item, "Round the total up.", nil, expect_stage: @build)
  end

  defp claim(ctx), do: Dispatches.claim(ctx.key, Dispatches.now())

  test "events at once start one run of each process", ctx do
    results =
      together(
        for {kind, key} <- [
              {"change.conflicted", "a1"},
              {"change.checks_failed", "a1"},
              {"change.checks_failed", "a1"},
              {"change.checks_failed", "b2"}
            ],
            do: fn -> report(ctx, kind, ctx.change, key: key) end
      )

    assert results == List.duplicate({:ok, :accepted}, 4)
    assert [%DispatchRun{state: :waiting}, %DispatchRun{state: :waiting}] = runs = live(ctx)

    assert Enum.sort(Enum.map(runs, & &1.list_entry_id)) ==
             Enum.sort([start_id("resolve-conflicts"), start_id("fix-checks")])
  end

  test "an event that comes while a claim takes the run of its process starts no other", ctx do
    run = held!(ctx)
    {:ok, :accepted} = cleared(ctx)
    {held, _holder} = hold(fn -> claim(ctx) end)
    assert {:ok, %{run: %DispatchRun{id: id}}} = held.result
    assert id == run.id
    assert {:ok, :accepted} = report(ctx, "change.checks_failed", ctx.change, key: "b2")
    commit(held)
    assert [%DispatchRun{id: ^id, state: :claimed}] = live(ctx)
  end

  # An event of the checks, which opens and starts a run that a claim can take.
  defp waits!(ctx) do
    {:ok, :accepted} = report(ctx, "change.checks_failed", ctx.change)
    assert [%DispatchRun{state: :waiting} = run] = live(ctx)
    walk_resolved!(run, access_level: :write)
    run
  end

  defp clears(ctx), do: report(ctx, "change.checks_failed", ctx.change, state: :cleared)

  test "an event that clears while a claim takes its run lets the run go on", ctx do
    run = waits!(ctx)
    {held, holder} = hold(fn -> claim(ctx) end)
    assert {:ok, %{run: %DispatchRun{id: id}}} = held.result
    assert id == run.id
    clear = start(fn -> clears(ctx) end)
    refute_blocked(clear.backend, holder)
    assert Task.await(clear.task, 15_000) == {:ok, :accepted}
    commit(held)
    assert [%DispatchRun{id: ^id, state: :claimed}] = live(ctx)
  end

  test "a claim takes no run that an event that clears is ending", ctx do
    run = waits!(ctx)
    {held, holder} = hold(fn -> clears(ctx) end)
    claim = start(fn -> claim(ctx) end)
    refute_blocked(claim.backend, holder)
    assert Task.await(claim.task, 15_000) == {:ok, :none}
    commit(held)
    assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)
    assert claim(ctx) == {:ok, :none}
  end

  test "a claim passes over the held run until the cleared event commits", ctx do
    run = held!(ctx)
    {held, holder} = hold(fn -> cleared(ctx) end)
    claim = start(fn -> claim(ctx) end)
    refute_blocked(claim.backend, holder)
    assert Task.await(claim.task, 15_000) == {:ok, :none}
    commit(held)
    assert {:ok, %{run: %DispatchRun{id: id}}} = claim(ctx)
    assert id == run.id
  end

  # The note ends the held run, and starts the run of the process that feedback starts,
  # which no red base holds.
  test "a claim passes over the held run until the member's note commits", ctx do
    run = held!(ctx)
    {held, _holder} = hold(fn -> ask(ctx) end)
    assert {:ok, %WorkItem{}} = held.result
    claim = start(fn -> claim(ctx) end)
    assert Task.await(claim.task, 15_000) == {:ok, :none}
    commit(held)

    assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(run)
    triage = start_id("triage-review")
    assert [%DispatchRun{state: :waiting, list_entry_id: ^triage} = started] = live(ctx)
    walk_resolved!(started, access_level: :write)
    refute Base.held?(started)
    assert {:ok, %{run: %DispatchRun{id: id}}} = claim(ctx)
    assert id == started.id
  end

  # The cleared event holds the work item while it starts its runs: Approve then reads the
  # base as clear, and the run as one that holds the gate.
  test "Approve while the base clears leaves the run that then waits", ctx do
    run = held!(ctx)
    {held, holder} = hold(fn -> cleared(ctx) end)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    approve = start(fn -> Stages.approve(ctx.scope, work_item, nil, expect_stage: @build) end)
    await_blocked(approve.backend, holder)
    commit(held)
    assert {:error, {:run_active, _number}} = Task.await(approve.task, 15_000)
    assert [%DispatchRun{id: id, state: :waiting}] = live(ctx)
    assert id == run.id
  end

  # A second work item at the gate of Build, whose change request is in the collection of
  # the first's.
  defp another!(ctx) do
    work_item = taken_in_fixture(ctx.scope)
    on_exit(fn -> clean_up(ctx.scope, work_item.adapter_id, [], ctx.started) end)

    Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    Apiary.StagesFixtures.place_row!(work_item.id, stage_id: @build, stage_state: :at_gate)

    change_request_fixture(work_item,
      adapter_id: ctx.adapter.id,
      collection: ctx.ref,
      external_ref: "35"
    )

    Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
  end

  # The base clears while a run of another work item of the collection takes the
  # workspace's counter: the cleared event holds every work item before the counter, so it
  # waits, and neither side waits on the other.
  test "a base that clears waits for a work item that a run's start holds", ctx do
    [low, high] = Enum.sort_by([ctx.work_item, another!(ctx)], & &1.id)
    {:ok, :accepted} = report(ctx, "change.base_failed", ctx.place)
    row = Repo.one!(from c in ChangeRequest, where: c.work_item_id == ^low.id)

    Repo.insert!(%Fact{
      organisation_id: row.organisation_id,
      workspace_id: row.workspace_id,
      change_request_id: row.id,
      work_item_id: low.id,
      kind: "change.checks_failed",
      key: "9a8b7c6d5e4f",
      state: :open,
      summary: "The checks fail.",
      reported_at: DateTime.utc_now()
    })

    {held, holder} =
      hold(fn ->
        Repo.one!(from w in WorkItem, where: w.id == ^high.id, lock: "FOR UPDATE", select: 1)
      end)

    clear = start(fn -> cleared(ctx) end)
    await_blocked(clear.backend, holder)

    assert {:ok, %DispatchRun{}} =
             continue(held, fn -> Stages.queue_fact_run(high, start_id("fix-checks")) end)

    commit(held)
    assert {:ok, :accepted} = Task.await(clear.task, 15_000)

    fix_checks = start_id("fix-checks")

    for work_item <- [low, high] do
      assert [%DispatchRun{state: :waiting, list_entry_id: ^fix_checks}] =
               Repo.all(
                 from r in DispatchRun,
                   where: r.work_item_id == ^work_item.id and r.state != :ended
               )
    end
  end
end

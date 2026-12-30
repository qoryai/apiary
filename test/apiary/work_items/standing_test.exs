defmodule Apiary.WorkItems.StandingTest do
  # Where each live work item stands (`Apiary.WorkItems.Standing`), one case for each state
  # that a work item can be in, and whom it waits for. Not async: a machine type and the
  # instance's pool are the instance's.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.DispatchedRunsFixtures, only: [workspace_gateway!: 1]
  import Apiary.MachineTypesFixtures
  import Apiary.ModelKeysFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.{Standing, WorkItem, WorkItemProcess}

  @moduletag needs: [:workflow_model, :factory]

  @explore "st_r79kph11eg"
  @build "st_b0000000b1"
  @review "st_r0000000r1"
  @reply "st_y0000000y1"
  @reply_process "pr_y0000000y1"

  setup do
    %{scope: scope} = sign_up_fixture()
    %{user: member} = member_fixture(scope)
    {:ok, _version} = Processes.save(scope, scope.workspace, document(member))
    work_item = taken_in_fixture(scope)
    end_runs!(work_item)

    %{scope: scope, member: workspace_scope(member, scope.workspace), work_item: work_item}
  end

  # Explore, then Build for every member, then Review for `approver` alone; and Reply, a
  # process that a member starts.
  defp document(approver) do
    %{
      "schema" => "qory.process/v2",
      "machine" => "default",
      "processes" => [
        %{
          "id" => "pr_d0000000d1",
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => [
            stage(@explore, "Explore", %{
              "sequence" => [%{"workflow" => "explore-a-ticket"}],
              "outputs" => [%{"type" => "proposal", "required" => true}]
            }),
            stage(@build, "Build"),
            stage(@review, "Review", %{
              "gate" => %{"kind" => "person", "approvers" => %{"members" => [approver.id]}}
            })
          ]
        },
        %{
          "id" => @reply_process,
          "name" => "Answer a comment",
          "start" => %{"member" => true},
          "stages" => [
            stage(@reply, "Reply", %{"sequence" => [%{"workflow" => "explore-a-ticket"}]})
          ]
        }
      ]
    }
  end

  defp stage(id, name, fields \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => [],
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      },
      fields
    )
  end

  defp at!(work_item, stage_id, state),
    do: :ok = update_work_item!(work_item.id, stage_id: stage_id, stage_state: state)

  # A live row of the work item in Reply.
  defp reply_row!(work_item, state) do
    Repo.insert!(%WorkItemProcess{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      process_id: @reply_process,
      stage_id: @reply,
      stage_state: state,
      stage_round: 1
    })
  end

  defp escalation!(work_item, stage_id, fields \\ []) do
    Repo.insert!(
      struct!(
        %Escalation{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          process_version_id:
            Processes.current(Repo.get!(Apiary.Organisations.Workspace, work_item.workspace_id)).id,
          stage_id: stage_id,
          round: 1,
          cause: :run_stopped,
          inserted_at: DateTime.utc_now()
        },
        fields
      )
    )
  end

  # The list the work item stands in for the scope's person, and what it asks of whom.
  defp standing(scope, work_item) do
    [entry] = for e <- Standing.entries(scope), e.work_item.id == work_item.id, do: e
    holds = Standing.holds(scope.workspace, [entry], DateTime.utc_now())
    asks = for %{act: act, name: name, reader: reader} <- entry.asks, do: {act, name, reader}
    list = Standing.list(entry, holds)

    # The view, the sidebar's number and the lists are one rule.
    listed = WorkItems.list_work_items(scope, view: :you)
    ids = for %{id: id} <- listed.rows, do: id
    assert ids == if(list == :waiting, do: [work_item.public_id], else: [])
    assert WorkItems.count_waiting_on(scope) == length(ids)
    assert listed.counts.you == length(ids)

    {list, asks}
  end

  # A run of the work item's stage that waits for a machine.
  defp queued_run!(work_item, stage_id \\ @build) do
    at!(work_item, stage_id, :running)
    run = live_stage_run!(work_item)

    {1, _rows} =
      Repo.update_all(from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id),
        set: [state: "pending", started_at: nil]
      )

    run |> Ecto.Changeset.change(state: :waiting) |> Repo.update!()
  end

  defp ready_pool!(scope, seen_at) do
    workspace_gateway!(scope)
    pool = pool_fixture(scope)
    _key = enrolled_key_fixture(scope, pool)
    if seen_at, do: instance_fixture(pool, seen_at: seen_at)
    pool
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  describe "waits for a person" do
    test "at the gate of any stage, for the owner where the gate lists no one", ctx do
      at!(ctx.work_item, @build, :at_gate)
      assert standing(ctx.scope, ctx.work_item) == {:waiting, [{:approve, "Build", true}]}
      assert standing(ctx.member, ctx.work_item) == {:progress, [{:approve, "Build", false}]}
    end

    test "for the approvers that the gate lists, and not for the owner", ctx do
      for {state, act} <- [
            at_gate: :approve,
            waiting_answers: :answer,
            waiting_inputs: :add,
            waiting_workflow: :add
          ] do
        at!(ctx.work_item, @review, state)
        assert standing(ctx.member, ctx.work_item) == {:waiting, [{act, "Review", true}]}
        assert standing(ctx.scope, ctx.work_item) == {:progress, [{act, "Review", false}]}
      end
    end

    test "with a stage stopped for a decision, answers, or a missing input or workflow", ctx do
      for {state, act} <- [
            escalated: :decide,
            waiting_answers: :answer,
            waiting_inputs: :add,
            waiting_workflow: :add
          ] do
        at!(ctx.work_item, @build, state)
        assert standing(ctx.scope, ctx.work_item) == {:waiting, [{act, "Build", true}]}
      end
    end

    test "in a stage that the process no longer has, by the name it had", ctx do
      at!(ctx.work_item, @build, :at_gate)

      {:ok, _version} =
        Processes.save(
          ctx.scope,
          ctx.scope.workspace,
          update_in(document(ctx.member.user), ["processes", Access.at(0), "stages"], fn stages ->
            Enum.reject(stages, &(&1["id"] == @build))
          end)
        )

      assert standing(ctx.scope, ctx.work_item) == {:waiting, [{:decide, "Build", true}]}
    end

    test "for answers that a process beside the stage asked", ctx do
      at!(ctx.work_item, @build, :running)
      reply_row!(ctx.work_item, :waiting_answers)
      assert standing(ctx.scope, ctx.work_item) == {:waiting, [{:answer, "Reply", true}]}
    end

    test "with both its stage and a process beside it, for two reasons", ctx do
      at!(ctx.work_item, @build, :at_gate)
      reply_row!(ctx.work_item, :waiting_answers)

      assert standing(ctx.scope, ctx.work_item) ==
               {:waiting, [{:approve, "Build", true}, {:answer, "Reply", true}]}
    end

    test "with a process beside the stage that stopped, as its page shows it", ctx do
      at!(ctx.work_item, @build, :at_gate)
      row = reply_row!(ctx.work_item, :escalated)
      escalation!(ctx.work_item, @reply, work_item_process_id: row.id)
      shown = Stages.beside_stopped(Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)))
      assert %{row: %{id: id}} = shown
      assert id == row.id

      assert standing(ctx.scope, ctx.work_item) ==
               {:waiting, [{:approve, "Build", true}, {:decide, "Reply", true}]}
    end

    test "not while a run works at the gate", ctx do
      at!(ctx.work_item, @build, :at_gate)
      live_stage_run!(ctx.work_item)
      assert standing(ctx.scope, ctx.work_item) == {:progress, []}
    end
  end

  describe "at Explore" do
    test "waits where its run left no proposal, whatever ended it" do
      for {name, opts, act} <- [
            {"a proposal", [[result: understood_result()]], :approve},
            {"questions", [[result: questions_result()]], :answer},
            {"no result", [[]], :decide},
            {"lost", [[end_cause: :lost]], :decide},
            {"cancelled", [[end_cause: :closed]], :decide},
            {"used up", List.duplicate([end_cause: :lost], 3), :decide}
          ] do
        %{scope: scope} = sign_up_fixture()
        work_item = work_item_fixture(scope)

        for run <- opts do
          %{dispatch_run: dispatch_run} = explore_run_fixture(work_item, run)
          Apiary.Dispatches.Settle.settle(dispatch_run.id)
        end

        assert {:waiting, [{^act, "Explore", true}]} = standing(scope, work_item), name
      end
    end

    test "waits after a run that reached its time limit" do
      %{scope: scope} = sign_up_fixture()
      work_item = taken_in_fixture(scope) |> end_run!(nil, %{state: "failed", reason: "timeout"})
      assert Apiary.WorkItems.Explore.statuses([work_item.id])[work_item.id] == :time_limit
      assert {:waiting, [{:decide, "Explore", true}]} = standing(scope, work_item)
    end
  end

  describe "in progress" do
    test "while a run of the stage works, and while a member has it", ctx do
      at!(ctx.work_item, @build, :running)
      live_stage_run!(ctx.work_item)
      assert standing(ctx.scope, ctx.work_item) == {:progress, []}

      end_runs!(ctx.work_item)

      :ok =
        update_work_item!(ctx.work_item.id,
          member_id: ctx.member.user.id,
          member_since: DateTime.utc_now()
        )

      assert standing(ctx.scope, ctx.work_item) == {:progress, []}
    end

    test "while its run waits for a machine that is there", ctx do
      ready_pool!(ctx.scope, ago(60))
      queued_run!(ctx.work_item)
      assert standing(ctx.scope, ctx.work_item) == {:progress, []}
    end
  end

  describe "stopped" do
    test "by a fault in Qory, before what it asks" do
      %{scope: scope} = sign_up_fixture()
      work_item = scope |> taken_in_fixture() |> end_run!(nil, %{exit_fault_from: "qory"})
      assert Stages.paused?(work_item)
      reply_row!(work_item, :waiting_answers)

      assert {:stopped, [{:decide, "Explore", true}, {:answer, nil, true}]} =
               standing(scope, work_item)
    end

    test "with no machine to start its run, before what it asks", ctx do
      queued_run!(ctx.work_item)
      assert standing(ctx.scope, ctx.work_item) == {:stopped, []}
      reply_row!(ctx.work_item, :waiting_answers)
      assert {:stopped, [{:answer, "Reply", true}]} = standing(ctx.scope, ctx.work_item)
    end

    test "with machines that none fits", ctx do
      pool = ready_pool!(ctx.scope, ago(5))
      run = queued_run!(ctx.work_item)

      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [machine_type: "large", machine_spec: spec(), machine_type_was_default: false]
      )

      with_offers(pool, [spec(%{arch: "arm64"})])
      assert standing(ctx.scope, ctx.work_item) == {:stopped, []}
    end
  end

  describe "holds/3" do
    test "a silent machine, by the rule that a run is lost by, while work waits for it", ctx do
      pool = ready_pool!(ctx.scope, ago(80))
      run = queued_run!(ctx.work_item)
      now = DateTime.utc_now()
      entries = Standing.entries(ctx.scope)

      assert Standing.holds(ctx.scope.workspace, entries, now) == %{}
      later = DateTime.add(now, 20, :second)
      assert %{} = holds = Standing.holds(ctx.scope.workspace, entries, later)
      assert {:silent, [%{node: %{id: id}, seen_at: %DateTime{}}]} = holds[run.id]
      assert id == pool.id
      assert Standing.list(hd(entries), holds) == :held

      # No work waits for it.
      run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()
      entries = Standing.entries(ctx.scope)
      assert Standing.holds(ctx.scope.workspace, entries, later) == %{}
    end

    test "no silent machine while another that fits is heard from", ctx do
      ready_pool!(ctx.scope, ago(600))
      pool = pool_fixture(ctx.scope)
      _key = enrolled_key_fixture(ctx.scope, pool)
      instance_fixture(pool, seen_at: ago(5))
      queued_run!(ctx.work_item)

      assert Standing.holds(
               ctx.scope.workspace,
               Standing.entries(ctx.scope),
               DateTime.utc_now()
             ) == %{}
    end

    test "a provider whose key was refused, while work waits for it", ctx do
      {:ok, provider} =
        Apiary.Connections.create_provider(ctx.scope, %{
          provider: "anthropic",
          name: "Example keys",
          keys: [%{value_id: "main", value: "sk-ant-example-main"}]
        })

      key = run_key!(ctx.scope, key_value!(provider, "main"))
      ready_pool!(ctx.scope, ago(5))
      run = queued_run!(ctx.work_item)
      run |> Ecto.Changeset.change(model_provider_ids: [provider.id]) |> Repo.update!()
      now = DateTime.utc_now()
      holds = fn -> Standing.holds(ctx.scope.workspace, Standing.entries(ctx.scope), now) end
      assert holds.() == %{}

      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)
      assert holds.() == %{run.id => {:provider, provider.public_id, :new_key}}
    end
  end

  describe "a test work item" do
    setup %{scope: scope, work_item: work_item} do
      :ok = update_work_item!(work_item.id, state: :closed, closed_at: DateTime.utc_now())
      {:ok, trial} = WorkItems.take_in_test(scope, "Hi! Where are you running?")
      %{trial: trial}
    end

    defp nowhere?(scope) do
      counts = WorkItems.list_work_items(scope, view: :you).counts

      Standing.entries(scope) == [] and counts.you == 0 and
        WorkItems.count_waiting_on(scope) == 0
    end

    test "whose run passed, with no result, stands nowhere, and Open lists it", ctx do
      refute nowhere?(ctx.scope)
      end_run!(ctx.trial, nil)
      assert Apiary.WorkspaceSetup.test_passed?(ctx.scope.workspace)
      assert nowhere?(ctx.scope)
      assert [%{id: id}] = WorkItems.list_work_items(ctx.scope, view: :open).rows
      assert id == ctx.trial.public_id
    end

    test "that passed and is tried again stands as any other, till it passes again", ctx do
      end_run!(ctx.trial, nil)
      {:ok, _again} = WorkItems.explore_again(ctx.scope, Stages.at_row(ctx.trial), 1)
      refute nowhere?(ctx.scope)
      assert {:stopped, []} = standing(ctx.scope, ctx.trial)

      end_run!(ctx.trial, nil, %{state: "failed", exit_state: "failed", reason: "crashed"})
      assert {:waiting, [{:decide, "Explore", true}]} = standing(ctx.scope, ctx.trial)

      {:ok, _again} = WorkItems.explore_again(ctx.scope, Stages.at_row(ctx.trial), 2)
      end_run!(ctx.trial, nil)
      assert nowhere?(ctx.scope)
    end

    test "whose agent escalated passed too", ctx do
      end_run!(ctx.trial, nil, %{state: "failed", outcome_state: nil})
      assert Apiary.WorkspaceSetup.test_passed?(ctx.scope.workspace)
      assert nowhere?(ctx.scope)
    end
  end

  test "another workspace's work items are not read", ctx do
    at!(ctx.work_item, @build, :at_gate)
    %{scope: other} = sign_up_fixture()
    assert Standing.entries(other) == []
    assert Standing.waiting(other).ids == []
  end

  test "the reads are the same few for one work item and for many", ctx do
    states = [:at_gate, :escalated, :waiting_answers, :waiting_inputs, :running]

    place = fn n ->
      for state <- states, _n <- 1..n do
        work_item = work_item_fixture(ctx.scope)
        at!(work_item, @build, state)
        if state == :escalated, do: escalation!(work_item, @build)
      end
    end

    place.(1)
    few = queries(fn -> Standing.waiting(ctx.scope) end)
    place.(4)
    many = queries(fn -> Standing.waiting(ctx.scope) end)

    assert many == few
    assert few <= 12
  end

  # How many queries `fun` sends to the database from this process.
  defp queries(fun) do
    parent = self()
    handler = "standing-queries-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, _meta, _config ->
        if self() == parent, do: send(parent, :query)
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler)
    end

    fn -> receive(do: (:query -> true), after: (0 -> nil)) end
    |> Stream.repeatedly()
    |> Enum.take_while(& &1)
    |> length()
  end
end

defmodule Apiary.Stages.ProcessRowsTest do
  # The row of a work item's place in a process (`Apiary.WorkItems.WorkItemProcess`): what
  # a take in, a move to another workspace and an undo leave, a row with no work item, a
  # work item deleted with its rows, and the row the runner keeps through a run.
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.DeliveryFixtures, only: [seen_change_request_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [end_run!: 2, starts_fixture: 3, taken_in_fixture: 1]
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  @moduletag needs: [:factory, :workflow_model]

  @plan "st_2qk8vcr5td"
  @build "st_6ns22c4pav"
  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"
  @deliver "pr_7whv0xsbsg"
  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}

  setup do
    %{scope: scope} = sign_up_fixture()

    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage(@plan, "Plan", ["explore-a-ticket"]),
          stage(@build, "Build", ["implement-changes"])
        ]
      })

    %{scope: scope, version: version, work_item: work_item_fixture(scope)}
  end

  defp stage(id, name, workflows) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
  end

  defp rows(work_item),
    do: Repo.all(from p in WorkItemProcess, where: p.work_item_id == ^work_item.id)

  defp place(row), do: Map.take(row, WorkItemProcess.place_fields())

  # The work item's taken-in row, and its rows that ended.
  defp taken_in(work_item),
    do:
      Repo.get!(WorkItemProcess, Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id)

  defp ended(work_item), do: Enum.filter(rows(work_item), & &1.ended_at)

  # The work item's one row, which holds its place, as it is now.
  defp one_row!(work_item) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    assert [row] = rows(work_item)
    assert place(row) == place(work_item)
    row
  end

  defp closed!(scope, work_item) do
    Repo.update_all(from(d in DispatchRun, where: d.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    {:ok, closed} =
      WorkItems.close(scope, Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)))

    closed
  end

  # A process that a take in with no stage starts in a start run, or none (`picked_by` nil).
  defp starts!(scope, picked_by \\ "triage"),
    do: starts_fixture(scope.workspace, [@triage], picked_by)

  # A change request of the workspace's collection, and its take in with `attrs`.
  defp change_request!(scope) do
    connection = ticket_connection_fixture(scope)

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      target_system: "code.example.com",
      target_path: "example/shop"
    })

    seen_change_request_fixture(scope.organisation.id,
      adapter_id: connection.adapter_id,
      collection: "R_shop",
      path: "example/shop",
      write_path: "fix-price"
    )
  end

  # A v2 file whose process Deliver, as the seeded file has it, has `stages`; `more`, the
  # processes after it.
  defp v2(stages, more \\ []) do
    deliver = %{
      "id" => @deliver,
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "stages" => stages
    }

    %{"schema" => "qory.process/v2", "machine" => "default", "processes" => [deliver | more]}
  end

  defp seeded_stages(scope), do: Processes.current(scope.workspace).document["stages"]

  defp take_in(scope, row, attrs),
    do: WorkItems.take_in_change_request(scope, row.public_id, attrs)

  test "a take in writes the row of its process, and a take in again writes it again", ctx do
    {:ok, _run} = Repo.transact(fn -> Stages.take_in(ctx.work_item.id, 1, ctx.version) end)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    process_id = Processes.process_id(ctx.version, @plan)

    assert [%WorkItemProcess{process_id: ^process_id, stage_id: @plan} = row] = rows(work_item)
    assert place(row) == place(work_item)

    assert {row.organisation_id, row.workspace_id} ==
             {work_item.organisation_id, work_item.workspace_id}

    {:ok, _work_item} =
      Repo.transact(fn -> Stages.start_at(ctx.work_item.id, 2, ctx.version, @build) end)

    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    assert [%WorkItemProcess{id: id, stage_id: @build} = again] = rows(work_item)
    assert id == row.id
    assert place(again) == place(work_item)
  end

  test "a row may have no work item, and several such rows may have one process", ctx do
    row = %WorkItemProcess{
      organisation_id: ctx.scope.workspace.organisation_id,
      workspace_id: ctx.scope.workspace.id,
      process_id: Processes.process_id(ctx.scope.workspace.id),
      stage_id: @build
    }

    assert %WorkItemProcess{work_item_id: nil} = Repo.insert!(row)
    assert %WorkItemProcess{work_item_id: nil} = Repo.insert!(row)
  end

  test "a move to another workspace leaves the one row of the process it enters there", ctx do
    connection = ticket_connection_fixture(ctx.scope)
    ticket = backlog_ticket_fixture(ctx.scope, connection: connection)
    {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
    assert %WorkItemProcess{workspace_id: here} = one_row!(work_item)
    assert here == ctx.scope.workspace.id

    there = workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation))
    %{work_item: moved} = moved_work_item_fixture(ctx.scope, work_item, ticket, connection, there)

    process_id = Processes.process_id(there.workspace.id)
    assert %WorkItemProcess{process_id: ^process_id} = row = one_row!(moved)
    assert row.workspace_id == there.workspace.id
    assert process_id != Processes.process_id(ctx.scope.workspace.id)
  end

  describe "an undo of a take in again" do
    test "after a take in at the first stage, puts back the row of the place it restores",
         ctx do
      connection = ticket_connection_fixture(ctx.scope)
      ticket = backlog_ticket_fixture(ctx.scope, connection: connection)
      {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
      {:ok, _moved} = Stages.enter(work_item, @build, :move)
      closed!(ctx.scope, work_item)

      # The close ended the row at Build; the take in again starts a new one.
      {:ok, again} = WorkItems.take_in_again(ctx.scope, ticket.public_id)
      assert [%WorkItemProcess{stage_id: @build, ended_at: %DateTime{}} = closed] = ended(again)
      assert %WorkItemProcess{stage_id: @plan, ended_at: nil} = taken_in(again)

      {:ok, undone} =
        WorkItems.undo(ctx.scope, Apiary.Stages.at_row(Repo.get!(WorkItem, again.id)))

      # The undo names the ended row again, and the take in's row goes.
      assert %WorkItemProcess{stage_id: @build} = row = taken_in(undone)
      assert row.id == closed.id
      assert [_one] = rows(undone)
    end

    test "after a start run, puts back the row of the place it restores", ctx do
      row = change_request!(ctx.scope)
      {:ok, work_item} = take_in(ctx.scope, row, %{"stage" => @build})
      assert %WorkItemProcess{stage_id: @build} = one_row!(work_item)
      closed!(ctx.scope, work_item)

      starts!(ctx.scope)
      {:ok, again} = take_in(ctx.scope, row, %{})
      assert %WorkItem{stage_id: nil} = again
      assert rows(again) == []

      {:ok, undone} = WorkItems.undo(ctx.scope, again)
      assert %WorkItemProcess{stage_id: @build} = one_row!(undone)
    end

    test "after a start at a later stage, leaves no row where it restores no stage", ctx do
      row = change_request!(ctx.scope)
      starts!(ctx.scope)
      {:ok, work_item} = take_in(ctx.scope, row, %{})
      assert rows(work_item) == []
      closed!(ctx.scope, work_item)

      starts!(ctx.scope, nil)
      {:ok, again} = take_in(ctx.scope, row, %{"stage" => @build})
      assert %WorkItemProcess{stage_id: @build} = one_row!(again)

      {:ok, undone} = WorkItems.undo(ctx.scope, again)
      assert %WorkItem{stage_id: nil} = undone
      assert rows(undone) == []
    end
  end

  test "a work item deleted takes its rows with it", ctx do
    {:ok, _run} = Repo.transact(fn -> Stages.take_in(ctx.work_item.id, 1, ctx.version) end)
    assert [_row] = rows(ctx.work_item)

    Repo.delete!(Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)))
    assert Repo.all(WorkItemProcess) == []
  end

  test "a run of the seeded process keeps the work item's place equal to its row" do
    %{scope: scope} = sign_up_fixture()
    work_item = taken_in_fixture(scope)

    assert %WorkItemProcess{stage_id: @explore, stage_state: :running, stage_round: 1} =
             one_row!(work_item)

    work_item = end_run!(work_item, questions_result())
    assert %WorkItemProcess{stage_state: :waiting_answers} = one_row!(work_item)

    {:ok, _work_item} = WorkItems.answer(scope, work_item, 1, %{"1" => "a", "2" => "b"})
    assert %WorkItemProcess{stage_state: :running} = one_row!(work_item)

    work_item =
      end_run!(Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)), understood_result())

    assert %WorkItemProcess{stage_id: @explore, stage_state: :at_gate} = one_row!(work_item)

    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 2)
    assert %WorkItemProcess{stage_id: @shape, stage_state: :at_gate} = one_row!(work_item)

    for {stage, next} <- [{@shape, @build}, {@build, @verify}, {@verify, @release}] do
      {:ok, _work_item} =
        Stages.approve(scope, Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)), nil,
          expect_stage: stage
        )

      assert %WorkItemProcess{stage_id: ^next, stage_state: :at_gate} = one_row!(work_item)
    end

    assert {:ok, %WorkItem{state: :closed}} =
             Stages.approve(scope, Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)), nil,
               expect_stage: @release
             )

    assert %WorkItemProcess{stage_id: @release, stage_state: :done} = one_row!(work_item)
  end

  test "a v2 file advances within the process of the stage", ctx do
    gate = fn id, name -> Map.put(stage(id, name, []), "sequence", []) end
    v1 = %{"schema" => "qory.process/v1", "machine" => "default"}
    stages = [gate.(@plan, "Plan"), gate.(@build, "Build")]
    {:ok, version} = Processes.save(ctx.scope, ctx.scope.workspace, Map.put(v1, "stages", stages))
    {:ok, _run} = Repo.transact(fn -> Stages.take_in(ctx.work_item.id, 1, version) end)

    fix = %{
      "id" => "pr_0000000002",
      "name" => "Fix",
      "start" => %{"member" => true},
      "stages" => [gate.(@verify, "Fix")]
    }

    {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, v2(stages, [fix]))

    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    {:ok, _work_item} = Stages.approve(ctx.scope, work_item, nil, expect_stage: @plan)

    assert %WorkItemProcess{process_id: @deliver, stage_id: @build, stage_state: :at_gate} =
             one_row!(work_item)

    assert {:ok, %WorkItem{state: :closed}} =
             Stages.approve(
               ctx.scope,
               Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)),
               nil,
               expect_stage: @build
             )

    assert %WorkItemProcess{stage_id: @build, stage_state: :done, ended_at: %DateTime{}} =
             done = one_row!(work_item)

    # The taken-in process ended at its last stage: a take in again, into the v2 file's
    # take-in process, starts it in a new row, which the work item names. The take in
    # again makes the work item live first, as `Apiary.WorkItems.take_in_again/2` does.
    Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
      set: [state: :exploring, closed_at: nil, closed_by_id: nil]
    )

    {:ok, _run} = Repo.transact(fn -> Stages.take_in(work_item.id, 2) end)
    [ended, live] = Enum.sort_by(rows(work_item), & &1.inserted_at, DateTime)
    assert ended.id == done.id

    assert %WorkItemProcess{process_id: @deliver, stage_id: @plan, ended_at: nil} = live
    assert Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id == live.id
    assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).stage_id == @plan
  end

  describe "a version with another process id" do
    test "made current, re-keys the row of a work item in flight at its next step" do
      %{scope: scope} = sign_up_fixture()
      work_item = taken_in_fixture(scope)
      {:ok, _version} = Processes.save(scope, scope.workspace, v2(seeded_stages(scope)))

      work_item = end_run!(work_item, understood_result())
      assert %WorkItemProcess{process_id: @deliver, stage_state: :at_gate} = one_row!(work_item)

      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      assert %WorkItemProcess{process_id: @deliver, stage_id: @shape} = one_row!(work_item)
    end

    test "that drops the stage of a work item whose run waits keeps the row's id" do
      %{scope: scope} = sign_up_fixture()
      work_item = taken_in_fixture(scope)
      assert %WorkItemProcess{process_id: kept} = one_row!(work_item)

      later = Enum.reject(seeded_stages(scope), &(&1["id"] == @explore))
      {:ok, _version} = Processes.save(scope, scope.workspace, v2(later))

      assert %WorkItemProcess{process_id: ^kept, stage_id: @explore} = row = one_row!(work_item)
      assert row.stage_state == :waiting_inputs
    end

    test "on a trial that a run runs on, re-keys the row at the run's end" do
      %{scope: scope} = sign_up_fixture()
      work_item = taken_in_fixture(scope)

      {:ok, trial} =
        Processes.save(scope, scope.workspace, v2(seeded_stages(scope)), trial: true)

      Repo.update_all(from(d in DispatchRun, where: d.work_item_id == ^work_item.id),
        set: [process_version_id: trial.id]
      )

      work_item = end_run!(work_item, understood_result())
      assert %WorkItemProcess{process_id: @deliver, stage_state: :at_gate} = one_row!(work_item)
    end
  end
end

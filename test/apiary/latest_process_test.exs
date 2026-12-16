defmodule Apiary.LatestProcessTest do
  # An open work item is always in its workspace's current process. The tests move the
  # Qory harness's main, as a push to it does, and claim the work item's runs
  # (`Apiary.Dispatches.claim/3`): each run a machine takes uses the newest commit and its
  # process, and the work item keeps its stage, approvals, outputs and rounds. Then a
  # workspace fixed to a commit, one whose process is fixed, a run that is running, a stage
  # an update removes, and the runs of a trial. Not async: the tests serve the Qory harness
  # at other commits.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Dispatches, Processes, Repo, Stacks, Stages}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.{Qory, RunHarness}
  alias Apiary.Processes.HarnessUpdate
  alias Apiary.QoryHarnessFixture
  alias Apiary.Stages.GateDecision
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:workflow_model, :factory]
  @moduletag :capture_log

  @process "modules/software-factory/process.yaml"
  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"

  setup do
    %{scope: scope, workspace: workspace} = sign_up_fixture()
    Map.merge(handover_place_fixture(scope), %{scope: scope, workspace: workspace})
  end

  ## The harness

  # The Qory harness's main moved to a commit whose process runs `sequences`, a stage's
  # name to its sequence as YAML in one line, and lists `workflows`. Nothing reads it yet.
  defp push!(sequences) do
    files =
      QoryHarnessFixture.files()
      |> Map.update!(@process, fn process ->
        Enum.reduce(sequences, process, fn {stage, sequence}, process ->
          String.replace(
            process,
            "      name: #{stage}\n      inputs: []\n      sequence: []\n",
            "      name: #{stage}\n      inputs: []\n      sequence: #{sequence}\n"
          )
        end)
      end)
      |> Map.update!("stacks/software/qory-stack.yaml", fn stack ->
        String.replace(
          stack,
          "  explore-a-ticket: {name: Analyze request, access: read}\n",
          "  explore-a-ticket: {name: Analyze request, access: read}\n" <>
            Enum.map_join(
              ~w(shape-a-ticket prepare build-it review-it),
              &"  #{&1}: {access: read}\n"
            )
        )
      end)
      |> Map.put(".test-#{System.unique_integer([:positive])}", "")

    QoryHarnessFixture.serve!(files).commit
  end

  @shape_runs "[{workflow: shape-a-ticket}]"
  @build_runs "[{workflow: build-it}]"
  @loop "{loop: {rounds: 3, body: [{workflow: build-it}, {workflow: review-it}]}}"

  ## The runs

  # A machine claims the work item's waiting run: the run, and the commit it composes. The
  # run's walk is resolved first, to the workspace's choice, the Qory harness at `ref`. A
  # claim that takes the workspace to a new process has the run's harness walked again, and
  # the next claim takes it.
  defp claim!(ctx, work_item, ref \\ "main") do
    claimed =
      case walked_claim!(ctx, work_item, ref) do
        {:ok, :none} -> walked_claim!(ctx, work_item, ref)
        claimed -> claimed
      end

    assert {:ok, %{documents: documents}} = claimed
    run = newest_run(work_item)
    assert run.state != :waiting
    {run, documents.harness.harness["extends"]["ref"]}
  end

  defp walked_claim!(ctx, work_item, ref) do
    run = newest_run(work_item)

    walk_resolved!(run,
      origin: :setting,
      workflow: run.workflow,
      document: %{"extends" => %{"git" => Qory.git(), "ref" => ref, "stack" => "software"}},
      pins: [%{"git" => Qory.git(), "ref" => ref, "at" => QoryHarnessFixture.commit()}]
    )

    Dispatches.claim(ctx.key, Dispatches.now())
  end

  # The end of the work item's newest run with the verdict `verdict`.
  defp ended!(work_item, verdict) do
    document =
      if verdict == "escalate",
        do: %{
          "verdict" => verdict,
          "points" => [%{"text" => "The ticket has no basket.", "action" => "run_again"}]
        },
        else: %{"verdict" => verdict}

    end_run!(work_item, fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          document,
          stage_id: run.stage_id
        )
    end)
  end

  defp current(ctx), do: Processes.current(ctx.workspace)
  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp move(scope, work_item, stage_id),
    do: Stages.move(scope, work_item, stage_id, "Again.", expect_stage: work_item.stage_id)

  defp approve!(scope, work_item),
    do:
      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: work_item.stage_id)

  # The trial of the workspace with Explore described, saved as edits.
  defp trial!(ctx) do
    document =
      Map.update!(current(ctx).document, "stages", fn [explore | stages] ->
        [Map.put(explore, "description", "Look first.") | stages]
      end)

    {:ok, trial} = Processes.save(ctx.scope, ctx.workspace, document, trial: true)
    trial
  end

  describe "an open work item" do
    test "runs the newest process at each claim, and keeps its approvals, outputs and rounds",
         ctx do
      %{scope: scope} = ctx
      work_item = taken_in_fixture(scope)
      v1 = current(ctx)

      # A push while Explore's run waits: the run starts under it.
      commit = push!(%{"Shape" => @shape_runs, "Build" => @build_runs})
      {run, composed} = claim!(ctx, work_item)
      v2 = current(ctx)
      assert v2.number == v1.number + 1
      assert {run.process_version_id, composed} == {v2.id, commit}

      work_item = end_run!(work_item, understood_result())
      assert {work_item.stage_id, work_item.stage_state} == {@explore, :at_gate}
      proposal = Artifacts.newest(work_item, "proposal")

      # A push before the approval, and one while Shape's run waits.
      approve!(scope, work_item)
      push!(%{"Shape" => @shape_runs, "Build" => "[{workflow: prepare}]"})
      commit = push!(%{"Shape" => @shape_runs, "Build" => "[#{@loop}]"})
      {run, composed} = claim!(ctx, work_item)
      v3 = current(ctx)
      assert {run.workflow, run.process_version_id} == {"shape-a-ticket", v3.id}
      assert composed == commit
      work_item = ended!(work_item, "passed")
      assert {work_item.stage_id, work_item.stage_state} == {@shape, :at_gate}

      approve!(scope, work_item)
      {run, _commit} = claim!(ctx, work_item)
      assert {run.workflow, run.round, run.process_version_id} == {"build-it", 1, v3.id}
      work_item = ended!(work_item, "changes-requested")
      assert %{workflow: "review-it", loop_entry: 1} = newest_run(work_item)

      # A push that puts an entry before the loop, while the loop's second run waits: the
      # run and the work item are still in the loop.
      commit = push!(%{"Shape" => @shape_runs, "Build" => "[{workflow: prepare}, #{@loop}]"})
      {run, composed} = claim!(ctx, work_item)
      v4 = current(ctx)
      assert v4.number == v3.number + 1
      assert {run.workflow, composed, run.process_version_id} == {"review-it", commit, v4.id}
      assert {run.stage_entry, run.loop_entry, run.round} == {1, 1, 1}

      # A push while that run is running: it finishes on its version, and its next round
      # is on the newest.
      push!(%{"Shape" => @shape_runs, "Build" => "[#{@loop}]"})
      {:ok, _commit} = Qory.read({:branch, "main"})
      :ok = HarnessUpdate.follow_all()
      v5 = current(ctx)
      assert v5.number == v4.number + 1
      assert Repo.reload!(Repo.get!(DispatchRun, run.id)).process_version_id == v4.id

      work_item = ended!(work_item, "changes-requested")
      assert {work_item.stage_id, work_item.stage_state} == {@build, :running}
      next = newest_run(work_item)
      assert {next.workflow, next.process_version_id} == {"build-it", v5.id}
      assert {next.stage_entry, next.loop_entry, next.round} == {0, 0, 2}

      assert Artifacts.newest(work_item, "proposal").public_id == proposal.public_id

      assert [@explore, @shape] =
               Repo.all(
                 from d in GateDecision,
                   where: d.work_item_id == ^work_item.id and d.kind == :approve,
                   order_by: d.inserted_at,
                   select: d.stage_id
               )
    end

    test "of a workspace fixed to a commit does not change", ctx do
      commit = QoryHarnessFixture.commit()
      {:ok, _stack} = Stacks.Sources.choose(ctx.scope, {:qory, {:commit, commit}})
      work_item = taken_in_fixture(ctx.scope)
      before = current(ctx)

      push!(%{"Shape" => @shape_runs})
      {run, composed} = claim!(ctx, work_item, commit)

      assert current(ctx).id == before.id
      assert {run.process_version_id, composed} == {before.id, commit}
      assert run.harness_record == nil
    end

    test "of a workspace whose process is fixed runs it on the newest harness", ctx do
      {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, false)
      work_item = taken_in_fixture(ctx.scope)
      before = current(ctx)

      commit = push!(%{"Shape" => @shape_runs})
      {run, composed} = claim!(ctx, work_item)

      assert current(ctx).id == before.id
      assert {run.process_version_id, composed} == {before.id, commit}
      assert run.harness_record["commit"] == commit
      assert Processes.run_record(run)["commit"] == commit
    end

    test "waits for a move where an update removes its stage", ctx do
      work_item = taken_in_fixture(ctx.scope)
      work_item = end_run!(work_item, understood_result())
      approve!(ctx.scope, work_item)
      work_item = reload(work_item)
      assert work_item.stage_id == @shape

      document = Map.update!(current(ctx).document, "stages", &reject_stage(&1, @shape))
      {:ok, _version} = Processes.save(ctx.scope, ctx.workspace, document)

      work_item = reload(work_item)
      assert Stages.confirmable(work_item, 1) == {:error, :not_placed}
      assert %{state: :waiting_inputs, removed: true} = Stages.status(work_item, ctx.scope)

      assert {:error, _reason} =
               Stages.approve(ctx.scope, work_item, nil, expect_stage: @shape)

      assert {:ok, _work_item} = move(ctx.scope, work_item, @explore)
      assert %WorkItem{stage_id: @explore, stage_state: :running} = reload(work_item)
    end

    test "waits for a move where an update removes the stage of its waiting run", ctx do
      work_item = taken_in_fixture(ctx.scope)
      assert %DispatchRun{state: :waiting} = newest_run(work_item)

      document =
        Map.update!(current(ctx).document, "stages", fn stages ->
          [explore | stages] = stages
          [%{explore | "id" => "st_aaaaaaaaaa", "name" => "Look"} | stages]
        end)

      {:ok, _version} = Processes.save(ctx.scope, ctx.workspace, document)

      assert %DispatchRun{state: :ended} = newest_run(work_item)
      assert %{removed: true} = Stages.status(reload(work_item), ctx.scope)
    end
  end

  test "a waiting run keeps its place in its stage, as its work item does", ctx do
    work_item = taken_in_fixture(ctx.scope)
    assert %DispatchRun{stage_entry: 0} = newest_run(work_item)
    :ok = Processes.record_declared(ctx.workspace, ["explore-a-ticket", "prepare"])

    document =
      Map.update!(current(ctx).document, "stages", fn [explore | stages] ->
        sequence = [%{"workflow" => "prepare"} | explore["sequence"]]
        [%{explore | "sequence" => sequence} | stages]
      end)

    {:ok, _version} = Processes.save(ctx.scope, ctx.workspace, document)

    assert %DispatchRun{state: :waiting, workflow: "explore-a-ticket", stage_entry: 1} =
             newest_run(work_item)

    assert %WorkItem{stage_entry: 1, stage_workflow: "explore-a-ticket"} = reload(work_item)
  end

  defp reject_stage(stages, id), do: Enum.reject(stages, &(&1["id"] == id))

  describe "the runs of a trial" do
    test "are picked by a member who may edit the process, and only while it is a trial", ctx do
      trial = trial!(ctx)
      member = member_fixture(ctx.scope)

      assert {:ok, %{id: id}} = Stages.pick(ctx.scope, trial.number)
      assert id == trial.id
      assert Stages.pick(member.scope, trial.number) == {:error, :forbidden}
      assert Stages.pick(ctx.scope, current(ctx).number) == {:error, :not_a_trial}

      {:ok, _version} = Processes.drop_trial(ctx.scope, trial)
      assert Stages.pick(ctx.scope, trial.number) == {:error, :not_a_trial}
    end

    test "keep it until a member starts a run", ctx do
      work_item = taken_in_fixture(ctx.scope)
      work_item = ended!(work_item, "escalate")
      assert work_item.stage_state == :escalated
      trial = trial!(ctx)

      # A trial changes nothing by itself.
      assert Processes.version_for(work_item).id == current(ctx).id

      {:ok, _work_item} =
        Stages.in_version(trial, fn -> move(ctx.scope, work_item, @explore) end)

      assert newest_run(work_item).process_version_id == trial.id
      assert Processes.version_for(reload(work_item)).id == trial.id

      # A machine takes it under the trial, on the newest harness, as the trial is of edits.
      commit = push!(%{"Shape" => @shape_runs})
      {run, composed} = claim!(ctx, work_item)
      assert {run.process_version_id, composed} == {trial.id, commit}
      work_item = ended!(work_item, "escalate")

      {:ok, _work_item} = move(ctx.scope, work_item, @explore)
      assert newest_run(work_item).process_version_id == current(ctx).id
      assert Processes.version_for(reload(work_item)).id == current(ctx).id
    end

    test "go on to the current version once the trial is dropped", ctx do
      trial = trial!(ctx)
      ticket = backlog_ticket_fixture(ctx.scope)

      {:ok, work_item} =
        Stages.in_version(trial, fn ->
          Apiary.WorkItems.take_in(ctx.scope, ticket.public_id)
        end)

      work_item = reload(work_item)
      assert newest_run(work_item).process_version_id == trial.id

      {:ok, _version} = Processes.drop_trial(ctx.scope, trial)
      assert newest_run(work_item).process_version_id == current(ctx).id
      {run, _commit} = claim!(ctx, work_item)
      assert run.process_version_id == current(ctx).id
    end

    test "keep it until a member moves the work item into a stage with no run", ctx do
      work_item = taken_in_fixture(ctx.scope)
      work_item = ended!(work_item, "escalate")
      trial = trial!(ctx)

      {:ok, _work_item} =
        Stages.in_version(trial, fn -> move(ctx.scope, work_item, @explore) end)

      work_item = ended!(work_item, "escalate")
      assert Processes.version_for(work_item).id == trial.id

      {:ok, _work_item} = move(ctx.scope, work_item, @build)
      work_item = reload(work_item)
      assert work_item.stage_id == @build
      assert newest_run(work_item).process_version_id == trial.id
      assert Processes.version_for(work_item).id == current(ctx).id
    end

    test "of a trial saved from the harness compose its commit", ctx do
      work_item = taken_in_fixture(ctx.scope)
      work_item = ended!(work_item, "escalate")

      {:ok, _workspace} = HarnessUpdate.set_keep_latest(ctx.scope, ctx.workspace, false)
      commit = push!(%{"Shape" => @shape_runs})
      assert {:ok, ^commit} = Qory.read({:branch, "main"})
      {:ok, update} = HarnessUpdate.read(ctx.scope, ctx.workspace)
      {:ok, trial} = HarnessUpdate.save(ctx.scope, ctx.workspace, update, trial: true)

      push!(%{"Shape" => @build_runs})

      {:ok, _work_item} =
        Stages.in_version(trial, fn -> move(ctx.scope, work_item, @explore) end)

      {run, composed} = claim!(ctx, work_item)
      assert {run.process_version_id, composed} == {trial.id, commit}
      assert Repo.get_by!(RunHarness, dispatch_run_id: run.id).state == :resolved
    end
  end
end

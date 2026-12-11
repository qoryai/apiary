defmodule Apiary.Stages.AcceptAcrossVersionsTest do
  # Build, a shared run, escalated on write-acceptance-checks under a process version
  # where that workflow is a plain entry; a member accepts; a version where the workflow
  # sits in a loop becomes current before the click, or after the click and before the
  # claim. The card's accept names implement-changes, and the accept's run runs it.
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @build "st_6ns22c4pav"

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  # Version A: write-acceptance-checks is a plain entry, at 2.
  defp sequence_a do
    [
      loop([%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}], 1),
      %{"workflow" => "plan-the-build"},
      %{"workflow" => "write-acceptance-checks"},
      loop(workflows(~w(implement-changes review-changes))),
      loop(workflows(~w(make-a-small-change review-a-small-change)), 2)
    ]
  end

  # Version B: plan-the-build and write-acceptance-checks each in a loop.
  defp sequence_b do
    [
      loop([%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}]),
      loop(workflows(["plan-the-build"])),
      loop([
        %{
          "workflow" => "write-acceptance-checks",
          "return" => %{"stage" => @build, "limit" => 2}
        }
      ]),
      loop([
        %{"workflow" => "implement-changes"},
        %{"workflow" => "review-changes", "return" => %{"stage" => @build, "limit" => 2}}
      ]),
      loop(workflows(~w(make-a-small-change review-a-small-change)), 2)
    ]
  end

  defp save!(scope, sequence) do
    build = %{
      "id" => @build,
      "name" => "Build",
      "shared_run" => true,
      "inputs" => [],
      "sequence" => sequence,
      "outputs" => [],
      "gate" => %{"kind" => "none"}
    }

    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [build]}
    {:ok, version} = Processes.save(scope, scope.workspace, document)
    version
  end

  defp loop(body, rounds \\ 3), do: %{"loop" => %{"rounds" => rounds, "body" => body}}
  defp workflows(names), do: Enum.map(names, &%{"workflow" => &1})
  defp reload(work_item), do: Repo.get!(WorkItem, work_item.id)

  defp verdict!(run, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        reload(%WorkItem{id: run.work_item_id}),
        "verdict",
        document,
        stage_id: run.stage_id
      )

    :ok
  end

  defp report(run, session),
    do: Stages.next_session(run, %{session: session, state: "succeeded", reason: nil})

  defp claim!(run) do
    walk!(run)
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{})} end)
    run
  end

  defp walk!(run) do
    case Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
           set: [access_level: :read]
         ) do
      {0, _rows} ->
        Repo.insert!(%RunHarness{
          dispatch_run_id: run.id,
          state: :resolved,
          origin: :none,
          access_level: :read
        })

      {1, _rows} ->
        :ok
    end
  end

  defp place(work_item) do
    w = reload(work_item)
    {w.stage_state, w.stage_entry, w.loop_entry, w.stage_workflow, w.stage_round}
  end

  # Build under A: plan-the-build passes, write-acceptance-checks escalates.
  # `ended?` false leaves the run of the escalation waiting: a stand-in for any run of the
  # stage, on the past version, that still waits when B becomes current.
  defp escalated!(scope, ended? \\ true) do
    save!(scope, sequence_a())
    work_item = taken_in_fixture(scope)
    run = claim!(newest_run(work_item))

    :ok = verdict!(run, %{"verdict" => "passed"})
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)

    :ok =
      verdict!(run, %{
        "verdict" => "escalate",
        "points" => [%{"text" => "The checks need a person.", "action" => "run_again"}]
      })

    assert report(run, 2) == :end

    # The run has ended: no waiting run for a save to renew.
    if ended? do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [state: :ended, end_cause: :run_ended]
        )
    end

    assert {:escalated, 2, nil, "write-acceptance-checks", _round} = place(work_item)
    reload(work_item)
  end

  # What the card's accept starts.
  defp accept_entry(work_item), do: Stages.status(reload(work_item)).accept_entry

  defp accept!(scope, work_item) do
    {:ok, _work_item} =
      Stages.resolve_escalation(scope, reload(work_item), :accept, nil, expect_stage: @build)

    :ok
  end

  test "B current before the click: the accept starts the entry the card names", %{
    scope: scope
  } do
    work_item = escalated!(scope)
    assert accept_entry(work_item) == "implement-changes"

    save!(scope, sequence_b())
    assert accept_entry(work_item) == "implement-changes"

    :ok = accept!(scope, work_item)
    assert %DispatchRun{workflow: "implement-changes"} = newest_run(work_item)
  end

  test "the accept queued under A, B current before the claim: the run keeps its entry", %{
    scope: scope
  } do
    work_item = escalated!(scope)
    assert accept_entry(work_item) == "implement-changes"

    :ok = accept!(scope, work_item)
    save!(scope, sequence_b())

    assert %DispatchRun{workflow: "implement-changes", stage_entry: 3, loop_entry: 0} =
             newest_run(work_item)
  end

  test "a run that waits beside a stage that waits for a person does not move the work item",
       %{scope: scope} do
    work_item = escalated!(scope, false)
    waiting = newest_run(work_item)
    assert accept_entry(work_item) == "implement-changes"

    version_b = save!(scope, sequence_b())
    # The work item keeps its place; only the waiting run moved, to B's place of its
    # workflow.
    assert {:escalated, 2, nil, "write-acceptance-checks", _round} = place(work_item)

    assert %DispatchRun{state: :waiting, stage_entry: 1, loop_entry: 0} =
             renewed = Repo.get!(DispatchRun, waiting.id)

    assert renewed.process_version_id == version_b.id
    assert accept_entry(work_item) == "implement-changes"

    :ok = accept!(scope, work_item)
    assert %DispatchRun{workflow: "implement-changes"} = newest_run(work_item)
  end

  test "a run that waits beside a stage that waits for a person, whose workflow the version drops, is superseded",
       %{scope: scope} do
    work_item = escalated!(scope, false)
    waiting = newest_run(work_item)

    # A version with no plan-the-build, the waiting run's workflow.
    save!(scope, List.delete_at(sequence_b(), 1))

    assert %DispatchRun{state: :ended, end_cause: :superseded} =
             Repo.get!(DispatchRun, waiting.id)

    # The stage still waits for a person, at the same workflow.
    assert {:escalated, _entry, _loop_entry, "write-acceptance-checks", _round} =
             place(work_item)

    assert accept_entry(work_item) == "implement-changes"
  end
end

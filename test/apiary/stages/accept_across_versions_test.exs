defmodule Apiary.Stages.AcceptAcrossVersionsTest do
  # Build, a shared run, escalated on write-acceptance-checks under a process version
  # where that workflow is a plain entry; a member accepts; a version where the workflow
  # sits in a loop becomes current before the click, or after the click and before the
  # claim. The card's accept names implement-plan, and the accept's run runs it.
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkItemLive.Workflow

  @moduletag needs: [:factory, :workflow_model]

  @build "st_6ns22c4pav"
  @other "st_8kd31m5qzt"

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  # Version A: write-acceptance-checks is a plain entry, at 2.
  defp sequence_a do
    [
      loop([%{"workflow" => "analyze-feedback", "when" => %{"feedback" => "new"}}], 1),
      %{"workflow" => "plan-implementation"},
      %{"workflow" => "write-acceptance-checks"},
      loop(workflows(~w(implement-plan review-implementation))),
      loop(workflows(~w(implement-fast-track review-fast-track)), 2)
    ]
  end

  # Version B: plan-implementation and write-acceptance-checks each in a loop.
  defp sequence_b do
    [
      loop([%{"workflow" => "analyze-feedback", "when" => %{"feedback" => "new"}}]),
      loop(workflows(["plan-implementation"])),
      loop([
        %{
          "workflow" => "write-acceptance-checks",
          "return" => %{"stage" => @build, "limit" => 2}
        }
      ]),
      loop([
        %{"workflow" => "implement-plan"},
        %{"workflow" => "review-implementation", "return" => %{"stage" => @build, "limit" => 2}}
      ]),
      loop(workflows(~w(implement-fast-track review-fast-track)), 2)
    ]
  end

  # The software process puts `unless: {track: fast-track}` on each entry but the last
  # loop, which has `when: {track: fast-track}`. A work item with no track keeps every
  # entry but that loop, which no accept here reaches, so these sequences leave the
  # conditions out.

  defp save!(scope, sequence) do
    {:ok, version} = Processes.save(scope, scope.workspace, document(sequence))
    version
  end

  defp document(sequence, outputs \\ []) do
    build = %{
      "id" => @build,
      "name" => "Build",
      "shared_run" => true,
      "inputs" => [],
      "sequence" => sequence,
      "outputs" => outputs,
      "gate" => %{"kind" => "none"}
    }

    %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [build]}
  end

  defp loop(body, rounds \\ 3), do: %{"loop" => %{"rounds" => rounds, "body" => body}}
  defp workflows(names), do: Enum.map(names, &%{"workflow" => &1})
  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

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

  # Build under A: plan-implementation passes, write-acceptance-checks escalates.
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

  # The work item page as a member sees it, and what its card's accept starts.
  defp card(scope, work_item), do: Workflow.page(scope, reload(work_item))
  defp start(page), do: page.escalation.start

  # The member clicks the accept of the card on `page`.
  defp accept!(scope, work_item, page) do
    {:ok, _work_item} =
      Workflow.decide(scope, reload(work_item), page, {:resolve, :accept, nil})

    :ok
  end

  test "B current before the click: the card is shown again, and the accept starts what it names",
       %{scope: scope} do
    work_item = escalated!(scope)
    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    save!(scope, sequence_b())

    # The card was read in A: the accept, in B, changes nothing.
    assert {:error, :stage_changed} =
             Workflow.decide(scope, reload(work_item), page, {:resolve, :accept, nil})

    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    assert %DispatchRun{workflow: "implement-plan"} = newest_run(work_item)
  end

  test "the accept queued under A, B current before the claim: the run keeps its entry", %{
    scope: scope
  } do
    work_item = escalated!(scope)
    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    save!(scope, sequence_b())

    assert %DispatchRun{workflow: "implement-plan", stage_entry: 3, loop_entry: 0} =
             newest_run(work_item)
  end

  test "a run that waits beside a stage that waits for a person does not move the work item",
       %{scope: scope} do
    work_item = escalated!(scope, false)
    waiting = newest_run(work_item)
    assert start(card(scope, work_item)) == "implement-plan"

    version_b = save!(scope, sequence_b())
    # The work item keeps its place; only the waiting run moved, to B's place of its
    # workflow.
    assert {:escalated, 2, nil, "write-acceptance-checks", _round} = place(work_item)

    assert %DispatchRun{state: :waiting, stage_entry: 1, loop_entry: 0} =
             renewed = Repo.get!(DispatchRun, waiting.id)

    assert renewed.process_version_id == version_b.id
    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    assert %DispatchRun{workflow: "implement-plan"} = newest_run(work_item)
  end

  test "a run that waits beside a stage that waits for a person, whose workflow the version drops, is superseded",
       %{scope: scope} do
    work_item = escalated!(scope, false)
    waiting = newest_run(work_item)

    # A version with no plan-implementation, the waiting run's workflow.
    save!(scope, List.delete_at(sequence_b(), 1))

    assert %DispatchRun{state: :ended, end_cause: :superseded} =
             Repo.get!(DispatchRun, waiting.id)

    # The stage still waits for a person, at the same workflow.
    assert {:escalated, _entry, _loop_entry, "write-acceptance-checks", _round} =
             place(work_item)

    assert start(card(scope, work_item)) == "implement-plan"
  end

  # write-acceptance-checks is paused twice at the model keys' limit and continued; the
  # second continuation escalates with points. Then the process version where the
  # workflow sits in a loop becomes current, and a member accepts.
  test "paused twice and continued, escalated, B current: the accept starts what the card names",
       %{scope: scope} do
    save!(scope, sequence_a())
    work_item = taken_in_fixture(scope)
    run = claim!(newest_run(work_item))

    :ok = verdict!(run, %{"verdict" => "passed"})
    assert {:session, %{workflow: "write-acceptance-checks"}} = report(run, 1)

    pause! = fn paused ->
      {:ok, continuation} =
        Repo.transact(fn ->
          paused
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      claim!(continuation)
    end

    second = pause!.(run)
    third = pause!.(second)

    assert %DispatchRun{workflow: "write-acceptance-checks", attempt: 3} = third

    :ok =
      verdict!(third, %{
        "verdict" => "escalate",
        "points" => [
          %{"text" => "One check fails.", "action" => "run_again"},
          %{"text" => "Another check fails.", "action" => "run_again"},
          %{"text" => "A third check fails.", "action" => "run_again"}
        ]
      })

    assert report(third, 1) == :end

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^third.id),
        set: [state: :ended, end_cause: :run_ended]
      )

    assert {:escalated, _entry, _loop_entry, "write-acceptance-checks", _round} =
             place(work_item)

    shown = start(card(scope, work_item))
    assert is_binary(shown)
    save!(scope, sequence_b())
    page = card(scope, work_item)
    assert start(page) == shown

    :ok = accept!(scope, work_item, page)
    assert %DispatchRun{workflow: ^shown} = newest_run(work_item)
  end

  test "the accept queued under A, B current at the claim: the claim's renewal keeps the entry",
       %{scope: scope} do
    work_item = escalated!(scope)
    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    queued = newest_run(work_item)
    save!(scope, sequence_b())

    # The claim renews a run of a past version (`Apiary.Stages.renew_run/1`).
    :ok = Stages.renew_run(queued.id)

    assert %DispatchRun{state: :waiting, workflow: "implement-plan", stage_entry: 3} =
             Repo.get!(DispatchRun, queued.id)

    assert {:running, 3, 0, "implement-plan", _round} = place(work_item)
  end

  test "an accept whose card named another start changes nothing", %{scope: scope} do
    work_item = escalated!(scope)
    before = newest_run(work_item)

    shown =
      Stages.accept_starts(reload(work_item))
      |> Map.take([:version, :entry, :run])
      |> Map.put(:returned, [])

    assert %{entry: "implement-plan", run: {:run, "implement-plan", "Build"}} = shown

    # Another entry; an entry of the same name that runs another workflow; the same, read
    # in another version.
    for other <- [
          %{shown | entry: "write-acceptance-checks"},
          %{shown | run: {:run, "review-implementation", "Build"}},
          %{shown | version: Ecto.UUID.generate()}
        ] do
      assert {:error, :stage_changed} =
               Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
                 expect_stage: @build,
                 start: other
               )
    end

    assert newest_run(work_item).id == before.id
    assert {:escalated, 2, nil, "write-acceptance-checks", _round} = place(work_item)

    assert {:ok, _work_item} =
             Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
               expect_stage: @build,
               start: shown
             )

    assert %DispatchRun{workflow: "implement-plan"} = newest_run(work_item)
  end

  # The page draws the stage in the trial its newest run ran under, and a member's act
  # runs in the current version: the card's accept names what the act starts.
  test "the card names what the accept starts while the work item's newest run is of a trial",
       %{scope: scope} do
    work_item = escalated!(scope)

    # A trial where review-implementation follows write-acceptance-checks at once.
    in_trial!(work_item, save_trial!(scope, sequence_trial(), []))

    # The stage as the page draws it is the trial's, whose accept starts review-implementation;
    # the accept runs in the current version, where it starts implement-plan.
    assert Stages.status(reload(work_item)).accept_entry == "review-implementation"

    page = card(scope, work_item)
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    assert %DispatchRun{workflow: "implement-plan"} = newest_run(work_item)
  end

  # In the trial the accept would take Build to its gate without its required build
  # report; in the current version, where the act runs, it starts implement-plan.
  test "the card shows the accept that works in the version the act runs in", %{
    scope: scope
  } do
    work_item = escalated!(scope)
    report_type!(scope)
    trial = save_trial!(scope, Enum.take(sequence_a(), 3), [build_report()])
    in_trial!(work_item, trial)

    assert Stages.status(reload(work_item)).accept_needs == ["build-report"]

    page = card(scope, work_item)
    assert page.escalation.accept
    assert start(page) == "implement-plan"

    :ok = accept!(scope, work_item, page)
    assert %DispatchRun{workflow: "implement-plan"} = newest_run(work_item)
  end

  # The other way round: in the trial the accept starts implement-plan; in the current
  # version it takes Build to its gate without its required build report, and is refused.
  test "the card hides the accept that the version the act runs in refuses", %{scope: scope} do
    work_item = escalated!(scope)
    report_type!(scope)

    {:ok, current} =
      Processes.save(
        scope,
        scope.workspace,
        document(Enum.take(sequence_a(), 3), [build_report()])
      )

    trial = save_trial!(scope, sequence_a(), [])
    in_trial!(work_item, trial)
    asked_before!(work_item, current)

    assert Stages.status(reload(work_item)).accept_needs == []

    page = card(scope, work_item)
    refute page.escalation.accept
    assert page.accept_needs == ["build-report"]

    assert {:error, :invalid} =
             Stages.resolve_escalation(scope, reload(work_item), :accept, nil,
               expect_stage: @build
             )
  end

  # Only a trial has Build. The owner may pick it, and the accept runs there; a member
  # may not, and an act of theirs, in the current version, is refused.
  test "a member who may not pick the trial is offered no accept in a stage only it has", %{
    scope: scope
  } do
    work_item = escalated!(scope)

    {:ok, _current} =
      Processes.save(scope, scope.workspace, %{
        document(sequence_a())
        | "stages" => [
            %{hd(document(sequence_a())["stages"]) | "id" => @other, "name" => "Other"}
          ]
      })

    trial = save_trial!(scope, sequence_a(), [])
    in_trial!(work_item, trial)
    assert Stages.status(reload(work_item)).only_trial

    member = workspace_scope(member_fixture(scope).user, scope.workspace)
    assert {:error, _reason} = Stages.pick(member, trial.number)

    assert card(scope, work_item).escalation.accept
    refute card(member, work_item).escalation.accept
  end

  defp build_report, do: %{"type" => "build-report", "required" => true}

  defp report_type!(scope) do
    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{
        "name" => "build-report",
        "base_view" => "document",
        "size_limit" => 1_048_576,
        "max_files" => 1
      })

    :ok
  end

  defp save_trial!(scope, sequence, outputs) do
    {:ok, trial} =
      Processes.save(scope, scope.workspace, document(sequence, outputs), trial: true)

    trial
  end

  # The work item's newest run ran under `trial`: the page reads the stage in it.
  defp in_trial!(work_item, trial) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^newest_run(work_item).id),
        set: [process_version_id: trial.id]
      )

    :ok
  end

  # An ended run of Build before the work item's newest, on `version`: it was asked for
  # the outputs Build has there.
  defp asked_before!(work_item, version) do
    newest = newest_run(work_item)

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^newest.id),
        set: [attempt: newest.attempt + 1, of: newest.of + 1]
      )

    %DispatchRun{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id
    }
    |> DispatchRun.queue_changeset(%{
      work_item_id: work_item.id,
      step: newest.step,
      take_in: newest.take_in,
      attempt: newest.attempt,
      of: newest.of + 1,
      queued_at: DateTime.utc_now()
    })
    |> Ecto.Changeset.change(
      stage_id: @build,
      process_version_id: version.id,
      state: :ended,
      end_cause: :run_ended
    )
    |> Repo.insert!()

    :ok
  end

  defp sequence_trial do
    [
      loop([%{"workflow" => "analyze-feedback", "when" => %{"feedback" => "new"}}], 1),
      %{"workflow" => "plan-implementation"},
      %{"workflow" => "write-acceptance-checks"},
      loop(workflows(~w(review-implementation implement-plan)))
    ]
  end
end

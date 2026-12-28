defmodule Apiary.Stages.PerTargetTest do
  # A stage after Explore runs each entry once for each target of the work item
  # (`Apiary.Stages`): each run in its target, the stage stepping once every target's run
  # ended, and a return from Verify running Build again only for the targets whose run
  # returned.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Findings, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.{DispatchRun, RunSettings}
  alias Apiary.Facts.Comments
  alias Apiary.Findings.Finding
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{RunCredential, RunCredentials, Target}
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @apply [
    %{
      "hosts" => ["git.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    }
  ]

  @build_sequence [%{"workflow" => "implement-changes"}]

  @findings [
    %{"text" => "Criterion 2 is not met: the export has no PDF.", "action" => "run_again"}
  ]

  # A test tagged `build:` runs Build's sequence `build` (`save!/2`).
  setup ctx do
    %{scope: scope} = sign_up_fixture()
    save!(scope, build: ctx[:build] || @build_sequence)
    frontend = destination_fixture(scope, %{path: "acme/shop-web"})
    backend = destination_fixture(scope, %{path: "acme/shop-api"})

    # Explore's proposal approved with the two targets set, as a confirmation of a
    # `targets.json` that lists them sets them.
    work_item = explore_gate_fixture(scope)

    {:ok, _work_item} =
      WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
        {frontend, "The page shows the export."},
        {backend, "The API makes the PDF."}
      ])

    # Each target's adapter declares its credential's apply items.
    {2, _rows} =
      Repo.update_all(from(n in Node, where: n.id in ^[frontend.adapter_id, backend.adapter_id]),
        set: [source_apply: @apply]
      )

    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
    %{scope: scope, work_item: work_item, frontend: frontend, backend: backend}
  end

  # Explore at a person's gate; Build, the sequence `build:`, gate none; Verify,
  # verify-a-ticket, named `verify:`, which returns to Build on changes-requested, at most 2
  # times.
  defp save!(scope, opts) do
    build = Keyword.fetch!(opts, :build)
    verify = Keyword.get(opts, :verify, "Verify")

    stage = fn id, name, sequence, gate ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => gate
      }
    end

    person = %{"kind" => "person", "approvers" => "members"}

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          Map.put(
            stage.(@explore, "Explore", [%{"workflow" => "explore-a-ticket"}], person),
            "outputs",
            [%{"type" => "proposal", "required" => true}]
          ),
          stage.(@build, "Build", build, %{"kind" => "none"}),
          stage.(
            @verify,
            verify,
            [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}],
            person
          )
        ]
      })
  end

  # The runs of the work item at `stage_id`, in the order they were queued.
  defp runs(work_item, stage_id),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.stage_id == ^stage_id,
          order_by: r.attempt
      )

  # The runs of the work item at `stage_id` that wait, in the order they were queued.
  defp waiting(work_item, stage_id),
    do: Enum.filter(runs(work_item, stage_id), &(&1.state == :waiting))

  # The end of a run that pushes the verdict `verdict`, with `points` where given.
  defp verdict(verdict, points \\ nil) do
    document =
      if points, do: %{"verdict" => verdict, "points" => points}, else: %{"verdict" => verdict}

    fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          document,
          stage_id: run.stage_id
        )
    end
  end

  test "Build runs once in each target, and Verify starts once both runs passed", %{
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    assert [web, api] = runs(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
    assert web.state == :waiting and api.state == :waiting

    # Each run's lookups read its target: the policy and the projector
    # (`Target.dispatched_id/2`), its model choice and time limits, and its work
    # credential, which the claim makes from the target it reads (`Target.dispatched/1`).
    for {run, target} <- [{web, frontend}, {api, backend}] do
      assert Target.dispatched_id(run.workspace_id, run.id) == target.id
      assert RunSettings.target_of(run).id == target.id

      assert {:ok, %RunCredential{resources: [%{"path" => path}]}} =
               RunCredentials.form_work(run, work_item, Target.dispatched(run.id), :read)

      assert path == target.path
    end

    work_item = end_run_of_queue!(web, verdict("passed"))
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert runs(work_item, @verify) == []

    work_item = end_run_of_queue!(api, verdict("passed"))
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
    assert Enum.map(runs(work_item, @verify), & &1.target_id) == [frontend.id, backend.id]
  end

  # The work item at Verify's gate after Verify returned the frontend's run alone and its
  # runs passed again.
  defp frontend_returned_at_gate!(work_item) do
    for run <- runs(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))
    [web, api] = runs(work_item, @verify)
    end_run_of_queue!(api, verdict("passed"))
    end_run_of_queue!(web, verdict("changes-requested", @findings))
    [_web, _api, again] = runs(work_item, @build)
    end_run_of_queue!(again, verdict("passed"))
    [_web, _api, checked] = runs(work_item, @verify)
    %WorkItem{stage_state: :at_gate} = end_run_of_queue!(checked, verdict("passed"))
  end

  test "a person's Request changes after a return of one target runs every target again", %{
    scope: scope,
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    work_item = frontend_returned_at_gate!(work_item)

    {:ok, work_item} =
      Stages.request_changes(scope, work_item, "Add the PDF.", nil, expect_stage: @verify)

    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert [_web, _api, _again, web, api] = runs(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
  end

  test "a person's move back after a return of one target runs every target again", %{
    scope: scope,
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    work_item = frontend_returned_at_gate!(work_item)

    {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert [_web, _api, _again, web, api] = runs(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
  end

  test "a run with no verdict returns with another target's run that asked for changes", %{
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    for run <- runs(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))
    [web, api] = runs(work_item, @verify)

    end_run_of_queue!(api, nil)
    work_item = end_run_of_queue!(web, verdict("changes-requested", @findings))

    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert Repo.get!(DispatchRun, api.id).returned_to == @build
    assert [_web, _api, web, api] = runs(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
  end

  test "a new version renews the waiting run of each target", %{
    scope: scope,
    work_item: work_item
  } do
    save!(scope, build: @build_sequence, verify: "Check")
    current = Processes.current(scope.workspace)

    assert [web, api] = waiting(work_item, @build)
    assert {web.process_version_id, api.process_version_id} == {current.id, current.id}
  end

  test "a new version that runs another workflow queues each target's run again once", %{
    scope: scope,
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    [web, api] = runs(work_item, @build)
    save!(scope, build: [%{"workflow" => "verify-a-ticket"}])

    assert Repo.get!(DispatchRun, web.id).state == :ended
    assert Repo.get!(DispatchRun, api.id).state == :ended
    assert [web, api] = waiting(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
    assert web.workflow == "verify-a-ticket"
  end

  # The end of a run that asks one question, with a recommended option, and passes.
  defp asks_and_passes(run, registered) do
    question = %{
      "question" => "Which browsers?",
      "options" => [
        %{"title" => "All", "explanation" => "It fits.", "recommended" => true},
        %{"title" => "One", "explanation" => "It waits."}
      ]
    }

    push_output!(run, registered, questions_result([question]))
    verdict("passed").(run, registered)
  end

  test "the recommended option of one target's question approves the stage only where every target passed",
       %{scope: scope, work_item: work_item} do
    for run <- runs(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))
    [web, api] = runs(work_item, @verify)
    end_run_of_queue!(web, &asks_and_passes/2)
    work_item = end_run_of_queue!(api, verdict("changes-requested", @findings))
    assert %WorkItem{stage_id: @verify, stage_state: :waiting_answers} = work_item
    assert Stages.on_answers(work_item) == nil

    {:ok, _work_item} = WorkItems.answer(scope, work_item, api.attempt, %{"1" => "One"})
    assert [_web, _api, web] = runs(work_item, @verify)

    # The API's changes-requested stands: both build again, then both pass.
    end_run_of_queue!(web, verdict("passed"))
    for run <- waiting(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))
    [_ | _] = again = waiting(work_item, @verify)
    [web | others] = again
    for run <- others, do: end_run_of_queue!(run, verdict("passed"))
    work_item = end_run_of_queue!(web, &asks_and_passes/2)
    assert %WorkItem{stage_id: @verify, stage_state: :waiting_answers} = work_item
    assert Stages.on_answers(work_item) == %{"q2" => "All"}

    assert {:ok, %WorkItem{stage_state: :done}} =
             Stages.approve(scope, work_item, nil,
               expect_stage: @verify,
               answers: [%{"id" => "q2", "option" => "All", "note" => nil}],
               attempt: again |> Enum.map(& &1.attempt) |> Enum.max()
             )
  end

  test "answers to one target's questions run that target's run again alone", %{
    scope: scope,
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    [web, api] = runs(work_item, @build)
    end_run_of_queue!(api, verdict("passed"))
    work_item = end_run_of_queue!(web, questions_result())
    assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item

    {:ok, _work_item} = WorkItems.answer(scope, work_item, api.attempt, %{"1" => "a", "2" => "b"})

    assert [_web, _api, again] = runs(work_item, @build)
    assert again.target_id == frontend.id

    # The backend's run keeps its result: Verify starts once the frontend's run passes.
    work_item = end_run_of_queue!(again, verdict("passed"))
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
    assert Enum.map(runs(work_item, @verify), & &1.target_id) == [frontend.id, backend.id]
  end

  @tag build: [%{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "implement-changes"}]}}]
  test "in a loop, the answers' next round keeps the result of the target that did not ask", %{
    scope: scope,
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    [web, api] = runs(work_item, @build)
    end_run_of_queue!(api, verdict("changes-requested", @findings))
    work_item = end_run_of_queue!(web, questions_result())
    assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item

    {:ok, _work_item} = WorkItems.answer(scope, work_item, api.attempt, %{"1" => "a", "2" => "b"})
    assert [_web, _api, again] = runs(work_item, @build)
    assert again.target_id == frontend.id

    # The backend's changes-requested stands: the loop runs its next round in each target.
    work_item = end_run_of_queue!(again, verdict("passed"))
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert [_web, _api, _again, web, api] = runs(work_item, @build)
    assert {web.target_id, api.target_id} == {frontend.id, backend.id}
  end

  test "answers to both targets' questions start both runs", %{
    scope: scope,
    work_item: work_item
  } do
    [web, api] = runs(work_item, @build)
    end_run_of_queue!(api, questions_result())
    work_item = end_run_of_queue!(web, questions_result())
    open = WorkItems.explore(scope, work_item).questions
    answers = Map.new(1..length(open), &{"#{&1}", "a"})
    {:ok, _work_item} = WorkItems.answer(scope, work_item, api.attempt, answers)

    assert [_web, _api, _again, _beside] = runs(work_item, @build)
    explore = WorkItems.explore(scope, work_item)
    assert [_explored, _web, _api, %{after_answers: true}] = explore.earlier_runs
    assert %{after_answers: true} = explore.run
  end

  test "a return of one target runs Build and Verify again for that target alone", %{
    work_item: work_item,
    frontend: frontend,
    backend: backend
  } do
    for run <- runs(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))
    [web, api] = runs(work_item, @verify)

    end_run_of_queue!(api, verdict("passed"))
    work_item = end_run_of_queue!(web, verdict("changes-requested", @findings))

    # Build runs again for the frontend; the backend keeps its version and runs nothing.
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
    assert Repo.get!(DispatchRun, web.id).returned_to == @build
    assert Repo.get!(DispatchRun, api.id).returned_to == nil
    assert [_web, _api, again] = runs(work_item, @build)
    assert again.target_id == frontend.id

    work_item = end_run_of_queue!(again, verdict("passed"))
    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
    assert [_web, _api, checked] = runs(work_item, @verify)
    assert checked.target_id == frontend.id

    # The stage passes once the frontend's new run passes.
    work_item = end_run_of_queue!(checked, verdict("passed"))
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

    assert Enum.count(
             runs(work_item, @build) ++ runs(work_item, @verify),
             &(&1.target_id == backend.id)
           ) ==
             2
  end

  test "an accept after a return of both targets lists and accepts the findings of both", %{
    scope: scope,
    work_item: work_item
  } do
    for run <- runs(work_item, @build), do: end_run_of_queue!(run, verdict("passed"))

    for {run, point} <- Enum.zip(runs(work_item, @verify), ["No PDF button", "No PDF file"]) do
      end_run_of_queue!(run, fn run, registered ->
        finding!(run, registered, point)
        verdict("changes-requested", @findings).(run, registered)
      end)
    end

    assert [web, api] = waiting(work_item, @build)
    end_run_of_queue!(web, verdict("passed"))
    work_item = end_run_of_queue!(api, verdict("escalate", @findings))
    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

    assert [%{text: "No PDF button."} = first, %{text: "No PDF file."} = second] =
             Stages.status(work_item).escalation.returned

    assert {first.stage, second.stage} == {"Verify", "Verify"}

    start =
      Stages.accept_starts(work_item)
      |> Map.take([:version, :entry, :run])
      |> Map.put(:returned, [first.id, second.id])

    assert {:ok, %WorkItem{stage_id: @verify}} =
             Stages.resolve_escalation(scope, work_item, :accept, nil,
               expect_stage: @build,
               start: start
             )

    assert ["accepted", "accepted"] =
             Repo.all(from f in Finding, where: f.work_item_id == ^work_item.id, select: f.state)
  end

  # A blocking finding that the run raises at its stage, on its target.
  defp finding!(run, registered, point) do
    {:ok, _answer} =
      Findings.post(
        Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        %{run_id: registered.id, dispatch_run_id: run.id},
        %{
          bases: [],
          events: [
            %{
              kind: "raise",
              by: "code-reviewer",
              ref: "r1",
              target_id: run.target_id,
              stage_id: run.stage_id,
              source_kind: "reviewer",
              source_name: "code-reviewer",
              severity: "blocking",
              place: %{"quote" => "export.csv"},
              point: point,
              problem: "The export is a CSV file alone.",
              fix: "Add the PDF.",
              proof: "The page has one button."
            }
          ]
        }
      )
  end

  test "a comment on a change request is read by the run of its target alone", ctx do
    [frontend, backend] = runs(ctx.work_item, @build)

    change_request =
      Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
        adapter_id: ctx.backend.adapter_id,
        collection: ctx.backend.collection_external_ref
      )

    fact =
      Repo.insert!(%Apiary.Facts.Fact{
        organisation_id: change_request.organisation_id,
        workspace_id: change_request.workspace_id,
        change_request_id: change_request.id,
        work_item_id: ctx.work_item.id,
        kind: "change.review_commented",
        key: "c1",
        state: :open,
        summary: "The change has a comment.",
        reported_at: DateTime.utc_now(),
        comment_author_name: "Riley Example",
        comment_text: "Round the tax too.",
        comment_url: "https://example.com/pull/7#comment-1"
      })

    work_item = Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    assert Comments.unread(work_item, frontend) == []
    assert [%{note: "Round the tax too."}] = Comments.unread(work_item, backend)
    :ok = Comments.read_by(work_item, frontend, DateTime.utc_now())
    assert Repo.reload!(fact).handled_at == nil
    :ok = Comments.read_by(work_item, backend, DateTime.utc_now())
    assert Repo.reload!(fact).acted_dispatch_run_id == backend.id
  end
end

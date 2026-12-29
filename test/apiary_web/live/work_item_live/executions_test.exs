defmodule ApiaryWeb.WorkItemLive.ExecutionsTest do
  # The work item's Executions tab (`ApiaryWeb.WorkItemLive.Executions`): the stages canvas
  # cut to the work item's track, each workflow entry with its state in the take in, by its
  # place in the stage's sequence, the loop's round, the current stage and workflow, a lane
  # for each process the work item was in, and the list of each workflow's runs. The tests
  # read the view the canvas draws, its `data-view`.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Edition, EditionStubs, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.RunEventsFixtures
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  # A run's end on a fault in Qory, where it ran on Qory's harness (`harness!/1`).
  @harness_invalid %{
    state: "failed",
    exit_state: "failed",
    exit_reason: "harness_invalid",
    reason: "harness_invalid",
    outcome_state: "failed"
  }

  @workflows ~w(shape-a-ticket build-it triage-review plan-the-build write-acceptance-checks implement-changes review-changes capture-demos verify-a-ticket review-verification)

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope} do
    workspace = scope.workspace

    :ok =
      Processes.record_declared(
        workspace,
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++ @workflows
      )

    for workflow <- @workflows do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    for name <- ~w(spec demo-scenarios) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{"name" => name, "base_view" => "document"})
    end

    process!(scope)
    :ok
  end

  # Build's sequence, run as one shared run: triage-review when a member gives feedback,
  # then plan-the-build, write-acceptance-checks and a loop of implement-changes and
  # review-changes, in at most 3 rounds.
  @build_sequence [
    %{
      "loop" => %{
        "rounds" => 1,
        "body" => [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}]
      }
    },
    %{"workflow" => "plan-the-build"},
    %{"workflow" => "write-acceptance-checks"},
    %{
      "loop" => %{
        "rounds" => 3,
        "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
      }
    }
  ]

  # The default process with Shape running shape-a-ticket, with the output spec, and
  # Build `@build_sequence`. `opts`: `build_first`, an entry before Build's sequence, and
  # Shape's optional output demo-scenarios; `tracks`, Explore's gate offers the tracks
  # Standard and Fast track, which skips Shape and where Build runs build-it alone;
  # `shape_workflow`, the workflow Shape runs; `verify_gate`, Verify's gate;
  # `verify_first`, an entry before Verify's sequence.
  defp process!(scope, opts \\ []) do
    document = Processes.default_document("software")
    tracks? = Keyword.get(opts, :tracks, false)
    first = Keyword.get(opts, :build_first)
    shape = Keyword.get(opts, :shape_workflow, "shape-a-ticket")

    build =
      if tracks?,
        do:
          Enum.map(@build_sequence, &Map.put(&1, "unless", %{"track" => "fast-track"})) ++
            [%{"workflow" => "build-it", "when" => %{"track" => "fast-track"}}],
        else: @build_sequence

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @explore} = stage when tracks? ->
          put_in(stage, ["gate", "tracks"], ["standard", "fast-track"])

        %{"id" => @shape} = stage ->
          stage
          |> Map.merge(%{
            "sequence" => [%{"workflow" => shape}],
            "outputs" =>
              [%{"type" => "spec", "required" => true}] ++
                if(first, do: [%{"type" => "demo-scenarios", "required" => false}], else: [])
          })
          |> then(&if(tracks?, do: Map.put(&1, "unless", %{"track" => "fast-track"}), else: &1))

        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "sequence" => List.wrap(first) ++ build,
            "shared_run" => Keyword.get(opts, :shared, true)
          })

        %{"id" => @verify} = stage ->
          stage
          |> then(&if(gate = opts[:verify_gate], do: Map.put(&1, "gate", gate), else: &1))
          |> then(fn stage ->
            case opts[:verify_first] do
              nil -> stage
              entry -> Map.put(stage, "sequence", [entry | stage["sequence"] || []])
            end
          end)

        stage ->
          stage
      end)

    document =
      if tracks?,
        do:
          Map.put(document, "tracks", [
            %{"id" => "standard", "name" => "Standard"},
            %{"id" => "fast-track", "name" => "Fast track"}
          ]),
        else: document

    case Processes.save(scope, scope.workspace, %{document | "stages" => stages}) do
      {:ok, version} -> version
      {:error, [%{error: :unchanged}]} -> Processes.current(scope.workspace)
    end
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp page(scope, number, rest),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> rest

  # The view the Executions tab's canvas draws.
  defp executions(conn, scope, number) do
    {:ok, _view, html} = live(conn, page(scope, number, "/executions"))

    [element] =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#work-item-executions-canvas")
      |> Enum.to_list()

    element |> LazyHTML.attribute("data-view") |> List.first() |> Jason.decode!()
  end

  defp card(view, name), do: Enum.find(view["stages"], &(&1["name"] == name))

  # The place in its stage's sequence of the first entry of `workflow` a card shows: its
  # key, nil for none.
  defp key_of(card, workflow) do
    Enum.find_value(card["lanes"], fn lane ->
      Enum.find_value(lane["sequence"], fn
        %{"keys" => keys, "workflows" => names} ->
          Enum.find_value(Enum.zip(keys, names), fn {key, name} -> name == workflow && key end)

        %{"key" => key, "workflow" => ^workflow} ->
          key

        _step ->
          nil
      end)
    end)
  end

  # The state of the first entry of `workflow` on the card of `stage`; nil for none.
  defp entry(view, stage, workflow) do
    card = card(view, stage)
    card["states"][key_of(card, workflow)]
  end

  # The workflows a card shows, in their order.
  defp workflows(card) do
    for lane <- card["lanes"],
        step <- lane["sequence"],
        name <- step["workflows"] || [step["workflow"]],
        do: name
  end

  defp state(view, stage, workflow), do: (entry(view, stage, workflow) || %{})["state"]

  # The stage's last loop: Build's loop of implement-changes and review-changes, after the
  # loop of triage-review.
  defp loop(view, stage) do
    for(lane <- card(view, stage)["lanes"], %{"loop" => _} = step <- lane["sequence"], do: step)
    |> List.last()
  end

  defp passed!(run) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "verdict",
        %{"verdict" => "passed"},
        stage_id: run.stage_id
      )

    :ok
  end

  defp verdict!(run, verdict) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "verdict",
        %{"verdict" => verdict},
        stage_id: run.stage_id
      )

    :ok
  end

  defp report!(run, session, state \\ "succeeded"),
    do: Stages.next_session(run, %{session: session, state: state, reason: nil})

  # A work item at Shape's gate: Explore's proposal confirmed, and Shape's run wrote the
  # spec, with `demo: true` demo scenarios too, and passed.
  defp at_gate!(scope, opts \\ []) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    work_item
    |> reload()
    |> end_run!(fn run, _registered ->
      {:ok, _version} =
        Artifacts.push(
          {:run, run},
          reload(work_item),
          "spec",
          [%{filename: "spec.md", content_type: "text/markdown", binary: "## The spec"}],
          stage_id: run.stage_id
        )

      if opts[:demo] do
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "demo-scenarios",
            [%{filename: "demo.md", content_type: "text/markdown", binary: "## The demo"}],
            stage_id: run.stage_id
          )
      end

      passed!(run)
    end)
    |> reload()
  end

  # A work item approved into Build, with Build's run claimed (`claimed!/1`): the work item,
  # the run of the queue and the registered run. `opts` are `at_gate!/2`'s.
  defp in_build!(scope, opts \\ []) do
    {:ok, work_item} = Stages.approve(scope, at_gate!(scope, opts), nil, expect_stage: @shape)
    run = newest_run(work_item)
    {reload(work_item), run, claimed!(run)}
  end

  # The work item's row of the process `fix`, of one stage (`fix_process_fixture/1`,
  # `starts_fixture/3`), at that stage, as the session of its start in `run` writes it
  # (`Apiary.Stages.process_started!/3`), with `fields` besides.
  defp fix_row!(work_item, fix, run, fields \\ []) do
    [%{"id" => stage_id}] = fix["stages"]

    %WorkItemProcess{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      process_id: fix["id"],
      stage_id: stage_id,
      stage_state: :running,
      stage_round: 1,
      stage_entered_at: DateTime.utc_now(),
      stage_entry: 0,
      stage_workflow: "fix-checks",
      start_run_id: run.id
    }
    |> struct!(fields)
    |> Repo.insert!()
  end

  # The end as the answer to the request of `run` before its first session.
  defp end_first!(run) do
    Repo.insert!(%Apiary.Stages.Session{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      dispatch_run_id: run.id,
      sequence: 0,
      forager_session: 0,
      workflow: "plan-the-build",
      stage_entry: 0,
      round: 1,
      response: %{"next" => "end"}
    })
  end

  # The run of the queue `run` claimed as a run of a shared stage: its registered run
  # running, its dispatch handed over, and its first session kept. The registered run.
  defp claimed!(run) do
    now = DateTime.utc_now()

    registered =
      %Apiary.Runs.Run{
        number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        node_run_id: run.run_id,
        dispatch_run_id: run.id
      }
      |> Ecto.Changeset.change(%{state: "running", started_at: now, last_heartbeat_at: now})
      |> Apiary.RunEventsFixtures.insert_run!()

    run = run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()

    case Repo.update_all(
           from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
           set: [access_level: :read]
         ) do
      {0, _rows} ->
        Repo.insert!(%Apiary.Harnesses.RunHarness{
          dispatch_run_id: run.id,
          state: :resolved,
          origin: :none,
          access_level: :read
        })

      {1, _rows} ->
        :ok
    end

    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{})} end)
    registered
  end

  # Build's sessions up to the start of round 2's implement-changes (session 5): the
  # workflows before the loop pass, round 1's implement-changes ends with no verdict, and
  # its review requests changes.
  defp to_round_2!(run) do
    :ok = verdict!(run, "passed")
    {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
    :ok = verdict!(run, "passed")
    {:session, %{workflow: "implement-changes"}} = report!(run, 2)
    {:session, %{workflow: "review-changes"}} = report!(run, 3)
    :ok = verdict!(run, "changes-requested")
    {:session, %{session: 5, workflow: "implement-changes"}} = report!(run, 4)
    :ok
  end

  defp run_path(scope, number), do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{number}"

  # The machine's start of the sessions `numbers` of the registered run, in that order, as
  # the run page reads them.
  defp started!(registered, numbers) do
    now = DateTime.utc_now()

    for {number, sequence} <- Enum.with_index(numbers, 1) do
      RunEventsFixtures.event_fixture(
        registered,
        sequence,
        "session.started",
        RunEventsFixtures.session_started_data(%{"session" => number}),
        time: DateTime.add(now, sequence - 100, :second),
        received_at: now
      )
    end

    :ok
  end

  # The start of the step that starts the agent of the next session, at sequence
  # `sequence` of the registered run's events, after the starts of `started!/2`, read
  # into the run's steps as the run page reads them.
  defp join!(registered, sequence) do
    RunEventsFixtures.event_fixture(
      registered,
      sequence,
      "run.step_started",
      %{"step" => 100 + sequence, "name" => "start the agent", "kind" => "join"},
      time: DateTime.add(DateTime.utc_now(), -10, :second)
    )

    {:ok, _run} = Apiary.Runs.Projector.project(registered)
    :ok
  end

  # A copy of the run of the queue `run`, as the take in's newest, that ended for `cause`
  # with no start: no registered run.
  defp ended_copy!(run, cause) do
    attempt =
      Repo.one(
        from d in DispatchRun,
          where: d.work_item_id == ^run.work_item_id and d.take_in == ^run.take_in,
          select: max(d.attempt)
      )

    run
    |> Map.merge(%{
      id: nil,
      run_id: Ecto.UUID.generate(),
      attempt: attempt + 1,
      of: max(run.of, attempt + 1),
      state: :ended,
      end_cause: cause,
      result_outcome: nil,
      result: nil,
      continues_id: nil
    })
    |> Map.put(:__meta__, %{run.__meta__ | state: :built})
    |> Repo.insert!()
  end

  # A work item at Build's gate: Build's shared run passed each of its sessions, and
  # ended. The work item and the registered run.
  defp at_build_gate!(scope) do
    {work_item, run, registered} = in_build!(scope)
    :ok = verdict!(run, "passed")
    {:session, _next} = report!(run, 1)
    :ok = verdict!(run, "passed")
    {:session, _next} = report!(run, 2)
    {:session, %{workflow: "review-changes"}} = report!(run, 3)
    :ok = verdict!(run, "passed")
    report!(run, 4)
    :ok = exited!(run, registered)
    work_item = reload(work_item)
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
    {work_item, registered}
  end

  describe "the tab" do
    test "sits after the stage tabs and before Thread", %{conn: conn, scope: scope} do
      {work_item, _run, _registered} = in_build!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/executions"))

      assert has_element?(view, "#work-item-executions #work-item-executions-canvas")

      tabs =
        view
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query("#work-item-tabs > a")
        |> Enum.map(&String.trim(LazyHTML.text(&1)))

      assert Enum.drop_while(tabs, &(&1 != "Build")) == ["Build", "Executions", "Thread"]
      assert has_element?(view, "#work-item-tabs-executions[aria-current]", "Executions")
    end

    test "a reader not shown the workflow model has no Executions tab, and its address opens the work item",
         %{conn: conn, scope: scope} do
      {work_item, _run, _registered} = in_build!(scope)
      :ok = Edition.put_test_stub(EditionStubs.HidesNamed)
      :ok = EditionStubs.HidesNamed.put([:workflow_model])

      {:ok, view, _html} = live(conn, page(scope, work_item.number, ""))
      refute has_element?(view, "a", "Executions")

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, page(scope, work_item.number, "/executions"))

      assert to == page(scope, work_item.number, "")
    end
  end

  describe "the tab opened from another tab" do
    test "draws the canvas, and sends the new view when the work item changes",
         %{conn: conn, scope: scope} do
      {work_item, run, _registered} = in_build!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

      view |> element("#work-item-tabs-executions") |> render_click()
      assert_patch(view, page(scope, work_item.number, "/executions"))
      assert has_element?(view, "#work-item-executions #work-item-executions-canvas[data-follow]")
      assert state_in(view, "1") == "running"

      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)

      # The canvas follows its data-view; the page pushes no view.
      assert state_in(view, "1") == "passed"
      refute_push_event(view, "stages:view", %{stages: _stages}, 50)
    end
  end

  # The state of Build's entry at `key` in the canvas's data-view on `view`.
  defp state_in(view, key) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-executions-canvas")
    |> LazyHTML.attribute("data-view")
    |> List.first()
    |> Jason.decode!()
    |> Map.fetch!("stages")
    |> Enum.find(&(&1["name"] == "Build"))
    |> get_in(["states", key, "state"])
  end

  describe "the states" do
    test "each workflow's state, the loop's round, and the current stage and workflow",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = in_build!(scope)
      :ok = to_round_2!(run)
      # The machine started sessions 1 to 4; session 5 has not started yet.
      :ok = started!(registered, [1, 2, 3, 4])

      view = executions(conn, scope, work_item.number)

      # Explore and Shape ended with the verdict passed.
      assert state(view, "Explore", "explore-a-ticket") == "passed"
      assert state(view, "Shape", "shape-a-ticket") == "passed"
      assert card(view, "Explore")["run"]["place"] == "before"

      # Build: now, on the Standard track alone; triage-review is hidden while no feedback
      # waits.
      build = card(view, "Build")
      assert build["run"] == %{"place" => "now", "word" => "Now"}

      assert workflows(build) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      assert Enum.map(build["lanes"], & &1["tracks"]) == [nil]
      assert state(view, "Build", "plan-the-build") == "passed"
      assert entry(view, "Build", "plan-the-build")["word"] == "Done"

      # Each workflow's state is keyed by its place in Build's sequence.
      assert Enum.sort(Map.keys(build["states"])) == ~w(0.0 1 2 3.0 3.1)
      assert state(view, "Build", "write-acceptance-checks") == "passed"

      # The loop shows round 2, and its workflows that round's states.
      assert loop(view, "Build")["round"] == "Round 2 of 3"

      assert %{"state" => "running", "word" => "Running", "current" => true} =
               entry(view, "Build", "implement-changes")

      assert %{"state" => "not_reached", "word" => "Not started", "current" => false} =
               entry(view, "Build", "review-changes")

      refute entry(view, "Build", "plan-the-build")["current"]

      # Later stages: not reached yet.
      assert card(view, "Verify")["run"] == %{"place" => "later", "word" => "Not started"}
      assert card(view, "Release")["run"] == %{"place" => "later", "word" => "Not started"}

      # The work item is in one process: no lanes.
      assert view["processes"] == nil

      # The runs of implement-changes: round 1, which ended with no verdict, and round 2,
      # which has not started on the machine: the run page has no place for it yet, so its
      # link goes to the run.
      path = run_path(scope, registered.number)

      assert entry(view, "Build", "implement-changes")["runs"] == [
               %{
                 "label" => "Run #{registered.number} · round 1",
                 "path" => path <> "#prepare-machine-session-3",
                 "state" => "done",
                 "word" => "Done"
               },
               %{
                 "label" => "Run #{registered.number} · round 2",
                 "path" => path,
                 "state" => "running",
                 "word" => "Running"
               }
             ]

      # The first session's place on the run page.
      assert [%{"path" => first}] = entry(view, "Build", "plan-the-build")["runs"]
      assert first == path <> "#prepare-machine-session"

      # review-changes ran in round 1 and did not pass; its node shows round 2.
      assert [%{"state" => "failed", "word" => "Did not pass"}] =
               entry(view, "Build", "review-changes")["runs"]

      # Each link's place is on the run page; the session with no start has none.
      {:ok, run_view, _html} = live(conn, path)
      assert has_element?(run_view, "#prepare-machine-session")
      assert has_element?(run_view, "#prepare-machine-session-3")
      refute has_element?(run_view, "#prepare-machine-session-5")
    end

    test "while no session started, a session's link goes to the run",
         %{conn: conn, scope: scope} do
      {work_item, _run, registered} = in_build!(scope)

      view = executions(conn, scope, work_item.number)
      path = run_path(scope, registered.number)

      assert [%{"path" => ^path}] = entry(view, "Build", "plan-the-build")["runs"]

      {:ok, run_view, _html} = live(conn, path)
      refute has_element?(run_view, "#prepare-machine-session")
    end

    test "once the machine prepares the next session, its link is the run page's next place",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = in_build!(scope)
      :ok = to_round_2!(run)
      :ok = started!(registered, [1, 2, 3, 4])
      # The machine starts the agent of session 5, which has not started yet.
      :ok = join!(registered, 5)

      view = executions(conn, scope, work_item.number)
      path = run_path(scope, registered.number)

      assert [_round_1, %{"path" => next, "state" => "running"}] =
               entry(view, "Build", "implement-changes")["runs"]

      assert next == path <> "#prepare-machine-session-5"

      {:ok, run_view, _html} = live(conn, path)
      assert has_element?(run_view, "#prepare-machine-session-5")
    end

    test "while the machine prepares the first session, its link is the run page's first place",
         %{conn: conn, scope: scope} do
      {work_item, _run, registered} = in_build!(scope)
      :ok = join!(registered, 1)

      view = executions(conn, scope, work_item.number)
      path = run_path(scope, registered.number)

      assert [%{"path" => first}] = entry(view, "Build", "plan-the-build")["runs"]
      assert first == path <> "#prepare-machine-session"

      {:ok, run_view, _html} = live(conn, path)
      assert has_element?(run_view, "#prepare-machine-session")
    end

    test "a run that ran no session of the stage is not among its workflow's", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = in_build!(scope)
      end_first!(run)
      :ok = exited!(run, registered)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "not_reached", "runs" => []} = entry(view, "Build", "plan-the-build")
    end

    test "a session's link follows the run page's order of starts, not the session's number",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      # The machine started a bare session between sessions 1 and 2: the run page does not
      # number it.
      now = DateTime.utc_now()

      for {sequence, data} <- [
            {1, %{"session" => 1}},
            {2, %{"session" => 9, "bare" => true}},
            {3, %{"session" => 2}}
          ] do
        RunEventsFixtures.event_fixture(
          registered,
          sequence,
          "session.started",
          RunEventsFixtures.session_started_data(data),
          time: DateTime.add(now, sequence - 10, :second),
          received_at: now
        )
      end

      view = executions(conn, scope, work_item.number)
      path = run_path(scope, registered.number)

      assert [%{"path" => first}] = entry(view, "Build", "plan-the-build")["runs"]
      assert first == path <> "#prepare-machine-session"
      assert [%{"path" => second}] = entry(view, "Build", "write-acceptance-checks")["runs"]
      assert second == path <> "#prepare-machine-session-2"
    end

    test "a passed workflow stays Done when a later session of its run fails", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      report!(run, 2, "failed")

      view = executions(conn, scope, work_item.number)

      assert state(view, "Build", "plan-the-build") == "passed"
      assert state(view, "Build", "write-acceptance-checks") == "failed"

      # The stage runner's rule stays: in a run whose newest session failed, no passed
      # verdict counts; the page reads the session's own.
      id = registered.public_id
      assert %{^id => [first | _rest]} = Stages.run_sessions([id])
      assert %{verdict: nil, own_verdict: :passed} = first
    end

    test "a session that stored its verdict and has not reported reads Running", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, _registered} = in_build!(scope)
      :ok = verdict!(run, "passed")

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "running", "current" => true} =
               entry(view, "Build", "plan-the-build")
    end

    test "a workflow that ended with no verdict is Done", %{conn: conn, scope: scope} do
      {work_item, run, _registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 2)
      {:session, %{workflow: "review-changes"}} = report!(run, 3)

      view = executions(conn, scope, work_item.number)

      assert loop(view, "Build")["round"] == "Round 1 of 3"

      assert %{"state" => "done", "word" => "Done"} = entry(view, "Build", "implement-changes")
      assert %{"state" => "running", "current" => true} = entry(view, "Build", "review-changes")
    end

    test "a session that failed did not pass", %{conn: conn, scope: scope} do
      {work_item, run, _registered} = in_build!(scope)
      report!(run, 1, "failed")

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "failed", "word" => "Did not pass"} =
               entry(view, "Build", "plan-the-build")
    end

    test "a run that stopped on a fault in Qory is Paused, and its row reads Stopped",
         %{conn: conn, scope: scope} do
      work_item =
        scope |> taken_in_fixture() |> harness!() |> end_run!(nil, @harness_invalid)

      assert %WorkItem{stage_state: :escalated} = work_item

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "paused", "word" => "Paused"} =
               entry = entry(view, "Explore", "explore-a-ticket")

      assert [%{"state" => "stopped", "word" => "Stopped"}] = entry["runs"]
    end

    test "a run that ended before it started counts for nothing", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      _undone = ended_copy!(newest_run(work_item), :undone)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "passed", "word" => "Done"} = entry(view, "Shape", "shape-a-ticket")
      refute Jason.encode!(view) =~ "Did not pass"
    end

    test "Explore's run that wrote its proposal and no verdict is Done", %{
      conn: conn,
      scope: scope
    } do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(&push_output!(&1, &2, understood_result()))

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "done", "word" => "Done"} = entry(view, "Explore", "explore-a-ticket")
    end

    test "a work item in Explore, on no track yet: every lane, and Explore's run queued",
         %{conn: conn, scope: scope} do
      process!(scope, tracks: true)
      work_item = taken_in_fixture(scope)

      view = executions(conn, scope, work_item.number)

      explore = card(view, "Explore")
      assert explore["run"] == %{"place" => "now", "word" => "Now"}

      assert %{"state" => "queued", "word" => "Queued", "current" => true} =
               entry(view, "Explore", "explore-a-ticket")

      build = card(view, "Build")
      assert [_standard, _fast] = build["lanes"]
      assert Enum.all?(build["lanes"], &(&1["tracks"] != nil))
      assert state(view, "Build", "build-it") == "not_reached"
      assert state(view, "Build", "plan-the-build") == "not_reached"
      assert state(view, "Shape", "shape-a-ticket") == "not_reached"
      assert loop(view, "Build")["round"] == nil
    end

    test "a work item on a track: the lane of its track alone, with no line of the tracks",
         %{conn: conn, scope: scope} do
      process!(scope, tracks: true)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "standard")

      view = executions(conn, scope, work_item.number)

      build = card(view, "Build")
      assert [%{"tracks" => nil}] = build["lanes"]

      assert workflows(build) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      for card <- view["stages"] do
        refute Map.has_key?(card, "condition")
        refute Map.has_key?(card, "offers")
      end
    end
  end

  describe "a run that paused on its model keys" do
    # Explore's run of `work_item` ended paused at its model keys' limit, and its
    # continuation queued (`Apiary.Dispatches.requeue_for_pause/3`) with
    # `report_wait_until`: the registered paused run and the continuation.
    defp paused!(work_item, report_wait_until) do
      run = newest_run(work_item)
      now = DateTime.utc_now()

      registered =
        %Apiary.Runs.Run{
          number: RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          node_run_id: run.run_id,
          dispatch_run_id: run.id
        }
        |> Ecto.Changeset.change(%{
          state: "paused",
          exit_state: "paused",
          exit_reason: "model_key_limit",
          started_at: DateTime.add(now, -90, :second),
          exited_at: DateTime.add(now, -60, :second)
        })
        |> RunEventsFixtures.insert_run!()

      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, report_wait_until)
        end)

      {registered, continuation}
    end

    defp row(view, number) do
      Enum.find(
        entry(view, "Explore", "explore-a-ticket")["runs"],
        &String.starts_with?(&1["label"], "Run #{number}")
      )
    end

    test "the entry reads Paused and when its continuation starts; the run's row reads Stopped",
         %{conn: conn, scope: scope} do
      work_item = taken_in_fixture(scope)
      until = DateTime.add(DateTime.utc_now(), 600, :second)
      {registered, _continuation} = paused!(work_item, until)
      time = ApiaryWeb.Format.week_time(until, DateTime.utc_now())

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "paused", "word" => "Paused · Starts at " <> ^time} =
               entry(view, "Explore", "explore-a-ticket")

      assert %{"state" => "stopped", "word" => "Stopped"} = row(view, registered.number)
    end

    @tag needs: [:factory, :workflow_model, :secrets]
    test "the entry reads Queued while its continuation waits for a sign-in",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "openai-subscription",
          name: "Team sign-ins",
          keys: [
            %{
              value_id: "main",
              value:
                Apiary.ModelKeysFixtures.device_login(
                  tokens: Apiary.ModelKeysFixtures.login_tokens(tag: "exec", expires_in: 3600)
                )
            }
          ]
        })

      value = Apiary.ModelKeysFixtures.key_value!(provider, "main")

      Repo.update_all(
        from(l in Apiary.ModelKeys.Login, where: l.secret_value_id == ^value.id),
        set: [state: "sign_in_needed", sign_in_cause: "refresh_token_expired"]
      )

      work_item = taken_in_fixture(scope)
      {registered, continuation} = paused!(work_item, nil)

      continuation
      |> Ecto.Changeset.change(model_provider_ids: [provider.id])
      |> Repo.update!()

      # The run does wait for the sign-in: the entry reads Queued for that wait, not for
      # a run with no wait.
      id = continuation.id
      assert %{^id => {:sign_in, _provider, _key}} = Apiary.Runs.Waiting.starts_all([id])

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "queued", "word" => "Queued"} =
               entry(view, "Explore", "explore-a-ticket")

      assert %{"state" => "stopped", "word" => "Stopped"} = row(view, registered.number)
    end

    test "the entry reads Running once its continuation is claimed", %{conn: conn, scope: scope} do
      work_item = taken_in_fixture(scope)
      until = DateTime.add(DateTime.utc_now(), 600, :second)
      {_registered, continuation} = paused!(work_item, until)
      _running = claimed!(continuation)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "running", "word" => "Running"} =
               entry(view, "Explore", "explore-a-ticket")
    end
  end

  describe "a track that skips a stage" do
    test "the stage has no card", %{conn: conn, scope: scope} do
      process!(scope, tracks: true)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      view = executions(conn, scope, work_item.number)

      assert Enum.map(view["stages"], & &1["name"]) == ~w(Explore Build Verify Release)
      assert workflows(card(view, "Build")) == ~w(build-it)
      assert card(view, "Build")["run"] == %{"place" => "now", "word" => "Now"}
    end
  end

  describe "a stage that hands the change over" do
    test "its card has the handover line, on no track yet and on a track, and a stage " <>
           "without has none",
         %{conn: conn, scope: scope} do
      process!(scope, tracks: true)

      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @verify} = stage -> Map.put(stage, "hands_over", true)
            stage -> stage
          end)

        %{document | "stages" => stages}
      end)

      in_explore = taken_in_fixture(scope)
      on_track = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, on_track, 1, track: "standard")

      for work_item <- [in_explore, on_track] do
        view = executions(conn, scope, work_item.number)

        verify = card(view, "Verify")
        assert verify["hands_over"] == "Hands the change over for review."
        assert verify["label"] =~ ~r/\AVerify\. Hands the change over for review\. /

        for card <- view["stages"], card["name"] != "Verify" do
          refute Map.has_key?(card, "hands_over")
          refute card["label"] =~ "Hands the change over"
        end
      end
    end
  end

  describe "an entry whose condition is not met" do
    setup %{scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "when" => %{"input" => "demo-scenarios"}}
      )

      :ok
    end

    test "is hidden in a later stage", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      view = executions(conn, scope, work_item.number)

      assert workflows(card(view, "Build")) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)
    end

    # Build's loop with `body`, each entry with a return to Build.
    defp returning_loop!(scope, body) do
      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @build, "sequence" => sequence} = stage ->
              loop = %{"loop" => %{"rounds" => 3, "body" => body}}
              %{stage | "sequence" => List.replace_at(sequence, -1, loop)}

            stage ->
              stage
          end)

        %{document | "stages" => stages}
      end)
    end

    test "a hidden workflow of a loop takes its return line and its sentence with it", %{
      conn: conn,
      scope: scope
    } do
      returning_loop!(scope, [
        %{"workflow" => "implement-changes", "return" => %{"stage" => @build, "limit" => 1}},
        %{
          "workflow" => "review-changes",
          "when" => %{"input" => "demo-scenarios"},
          "return" => %{"stage" => @build, "limit" => 2}
        }
      ])

      view = executions(conn, scope, at_gate!(scope).number)
      loop = loop(view, "Build")

      # The line of the workflow shown stays, one line for each workflow.
      assert loop["workflows"] == ["implement-changes"]
      assert loop["returns"] == ["Returns to this stage, from the start, at most 1 time"]

      label = card(view, "Build")["label"]

      assert label =~
               "a loop of implement-changes, at most 3 rounds. " <>
                 "implement-changes: returns to this stage, from the start, at most 1 time. "

      refute label =~ "review-changes"
    end

    test "a loop whose only returning workflow is hidden has no return line", %{
      conn: conn,
      scope: scope
    } do
      returning_loop!(scope, [
        %{"workflow" => "implement-changes"},
        %{
          "workflow" => "review-changes",
          "when" => %{"input" => "demo-scenarios"},
          "return" => %{"stage" => @build, "limit" => 2}
        }
      ])

      view = executions(conn, scope, at_gate!(scope).number)
      loop = loop(view, "Build")

      assert loop["workflows"] == ["implement-changes"]
      refute Map.has_key?(loop, "returns")
      refute Map.has_key?(loop, "spoken_returns")

      label = card(view, "Build")["label"]
      assert label =~ "a loop of implement-changes, at most 3 rounds. "
      refute label =~ "returns to this stage"
    end

    test "reads Not started in a later stage once its condition is met", %{
      conn: conn,
      scope: scope
    } do
      verify = %{"workflow" => "verify-a-ticket", "when" => %{"input" => "demo-scenarios"}}

      process!(scope,
        build_first: %{"workflow" => "build-it", "when" => %{"input" => "demo-scenarios"}},
        verify_first: verify
      )

      # Shape wrote demo scenarios and its gate approved them: Verify's entry is met.
      {work_item, _run, _registered} = in_build!(scope, demo: true)
      view = executions(conn, scope, work_item.number)

      assert "verify-a-ticket" in workflows(card(view, "Verify"))
      assert state(view, "Verify", "verify-a-ticket") == "not_reached"
      assert state(view, "Build", "build-it") == "running"
    end

    test "in a later stage, stays hidden while its input is missing", %{
      conn: conn,
      scope: scope
    } do
      verify = %{"workflow" => "verify-a-ticket", "when" => %{"input" => "demo-scenarios"}}

      process!(scope,
        build_first: %{"workflow" => "build-it", "when" => %{"input" => "demo-scenarios"}},
        verify_first: verify
      )

      {work_item, _run, _registered} = in_build!(scope)
      view = executions(conn, scope, work_item.number)

      refute "verify-a-ticket" in workflows(card(view, "Verify"))
      refute "build-it" in workflows(card(view, "Build"))
    end

    test "is hidden in the current stage, and once the work item left",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = in_build!(scope)

      view = executions(conn, scope, work_item.number)

      assert workflows(card(view, "Build")) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      assert state(view, "Build", "plan-the-build") == "running"

      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 2)
      {:session, _next} = report!(run, 3)
      :ok = verdict!(run, "passed")
      report!(run, 4)
      :ok = exited!(run, registered)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      {:ok, _approved} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      view = executions(conn, scope, work_item.number)
      build = card(view, "Build")

      assert workflows(build) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      assert build["run"] == %{"place" => "before", "word" => nil}
      assert state(view, "Build", "review-changes") == "passed"
    end
  end

  # Explore's run on Qory's harness (`@harness_invalid`), so a run that ends
  # `harness_invalid` stopped on a fault in Qory.
  defp harness!(work_item) do
    run = newest_run(work_item)
    Repo.delete_all(from h in RunHarness, where: h.dispatch_run_id == ^run.id)

    Repo.insert!(%RunHarness{
      dispatch_run_id: run.id,
      state: :resolved,
      workflow: run.workflow,
      origin: :setting,
      document: %{"extends" => %{"stack" => "software"}}
    })

    work_item
  end

  # qory closes the shared run after its end: its exit now, settled as the projection
  # settles it.
  defp exited!(run, registered) do
    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: "completed",
      exit_state: "completed",
      exited_at: now,
      outcome_state: "succeeded",
      outcome_time: now,
      outcome_received_at: now,
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
    :ok
  end

  describe "a run of another process" do
    test "a feedback entry left in a stage stays there once it ran",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = in_build!(scope)

      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          reload(work_item),
          "verdict",
          %{"verdict" => "escalate", "points" => [%{"text" => "Ask.", "action" => "run_again"}]},
          stage_id: run.stage_id
        )

      :end = report!(run, 1)
      :ok = exited!(run, registered)
      work_item = reload(work_item)
      assert work_item.stage_state == :escalated

      # The escalate waits for a person while the escalation is open.
      assert %{"state" => "waits", "word" => "Waits for a person"} =
               entry(executions(conn, scope, work_item.number), "Build", "plan-the-build")

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Show the date.",
          expect_stage: @build
        )

      # Queued, triage-review has not run yet. Feedback started a new pass: Build's
      # workflows read Not started, and plan-the-build's escalate, now closed, did not
      # pass.
      queued = newest_run(reload(work_item))
      assert queued.workflow == "triage-review"
      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "plan-the-build") == "not_reached"

      assert [%{"state" => "failed", "word" => "Did not pass"}] =
               entry(view, "Build", "plan-the-build")["runs"]

      registered = claimed!(queued)
      :ok = started!(registered, [1])
      :ok = verdict!(queued, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(queued, 1)

      view = executions(conn, scope, work_item.number)
      assert "triage-review" in workflows(card(view, "Build"))

      assert %{"state" => "passed", "word" => "Done", "runs" => [%{"label" => label} = link]} =
               entry(view, "Build", "triage-review")

      assert label == "Run #{registered.number} · round 1"
      assert link["path"] == run_path(scope, registered.number) <> "#prepare-machine-session"
      assert state(view, "Build", "plan-the-build") == "running"
    end

    test "the run of a process that a comment queues is in that process's lane, and the " <>
           "stage keeps its states",
         %{conn: conn, scope: scope} do
      {work_item, _registered} = at_build_gate!(scope)

      starts_fixture(scope.workspace, [
        %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      ])

      triage_id = start_id("triage")

      triage =
        scope.workspace
        |> Processes.current()
        |> Processes.processes()
        |> Enum.find(&(&1["id"] == triage_id))

      # Run another round on a comment queues it (`Apiary.Stages.comment_round/4`).
      {:ok, queued} =
        Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), triage_id) end)

      assert %DispatchRun{stage_id: @build, list_entry_id: ^triage_id} = queued
      registered = claimed!(queued)
      :ok = started!(registered, [1])
      fix_row!(work_item, triage, queued, stage_workflow: "triage-review")
      view = executions(conn, scope, work_item.number)

      assert [_deliver, %{"id" => ^triage_id, "stages" => [triage_card]}] = view["processes"]
      assert triage_card["run"] == %{"place" => "now", "word" => "Now"}
      assert %{"state" => "running", "runs" => [_triage_run]} = triage_card["states"]["0"]

      refute "triage-review" in workflows(card(view, "Build"))
      assert state(view, "Build", "review-changes") == "passed"
      assert [_run] = entry(view, "Build", "review-changes")["runs"]
    end

    test "an entry with unless feedback stays in its stage", %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "unless" => %{"feedback" => "new"}}
      )

      {work_item, _run, _registered} = in_build!(scope)
      view = executions(conn, scope, work_item.number)

      assert "build-it" in workflows(card(view, "Build"))
      assert state(view, "Build", "build-it") == "running"
      refute "triage-review" in workflows(card(view, "Build"))
    end

    test "a workflow of the list that a stage runs stays a step of that stage", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, shape_workflow: "triage-review")
      work_item = at_gate!(scope)
      view = executions(conn, scope, work_item.number)

      assert workflows(card(view, "Shape")) == ~w(triage-review)
      assert state(view, "Shape", "triage-review") == "passed"
    end
  end

  describe "a new pass" do
    test "Request changes starts the stage again: from where the new pass starts, each " <>
           "workflow reads Not started until the pass reaches it",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, _requested} =
        Stages.request_changes(scope, work_item, "Name the date.", nil, expect_stage: @shape)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "queued", "current" => true} = entry(view, "Shape", "shape-a-ticket")
      assert [%{"state" => "passed"}] = entry(view, "Shape", "shape-a-ticket")["runs"]
    end

    test "Request changes on a shared run: the new run is the pass, the old runs stay listed",
         %{conn: conn, scope: scope} do
      {work_item, registered} = at_build_gate!(scope)

      {:ok, _requested} =
        Stages.request_changes(scope, work_item, "Show the date.", nil, expect_stage: @build)

      queued = newest_run(reload(work_item))
      claimed = claimed!(queued)
      view = executions(conn, scope, work_item.number)

      newest = Enum.find(view["stages"], &(&1["name"] == "Build"))

      for workflow <- ~w(write-acceptance-checks implement-changes review-changes) do
        assert %{"state" => "not_reached"} = entry(view, "Build", workflow), workflow
      end

      assert loop(view, "Build")["round"] == nil

      # The old pass's runs stay in each list.
      assert [%{"label" => label, "state" => "passed"}] =
               entry(view, "Build", "review-changes")["runs"]

      assert label == "Run #{registered.number} · round 1"
      assert newest["run"] == %{"place" => "now", "word" => "Now"}
      assert claimed.number != registered.number
    end

    test "Request changes with the first entry passed over: it reads Not started, and " <>
           "its list keeps the old pass's run",
         %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "unless" => %{"feedback" => "new"}}
      )

      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 2)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 3)
      {:session, %{workflow: "review-changes"}} = report!(run, 4)
      :ok = verdict!(run, "passed")
      report!(run, 5)
      :ok = exited!(run, registered)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item = reload(work_item)
      assert state(executions(conn, scope, work_item.number), "Build", "build-it") == "passed"

      {:ok, _requested} =
        Stages.request_changes(scope, work_item, "Show the date.", nil, expect_stage: @build)

      # Request changes starts the stage again at build-it, which the runner passes over.
      queued = newest_run(reload(work_item))
      assert queued.workflow == "triage-review"

      _claimed = claimed!(queued)
      :ok = verdict!(queued, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(queued, 1)

      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "build-it") == "not_reached"
      assert entry(view, "Build", "build-it")["runs"] |> Enum.map(& &1["state"]) == ["passed"]
    end
  end

  describe "a workflow named twice in a stage" do
    test "each entry has its state and its runs", %{conn: conn, scope: scope} do
      process!(scope, build_first: %{"workflow" => "plan-the-build"})
      {work_item, run, _registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(run, 1)

      view = executions(conn, scope, work_item.number)
      build = card(view, "Build")

      assert workflows(build) ==
               ~w(plan-the-build plan-the-build write-acceptance-checks implement-changes review-changes)

      assert %{"state" => "passed", "runs" => [%{"state" => "passed"}]} = build["states"]["0"]
      assert %{"state" => "running", "runs" => [%{"state" => "running"}]} = build["states"]["2"]
    end
  end

  describe "a gate that names its approvers" do
    test "names the member", %{conn: conn, scope: scope} do
      process!(scope,
        verify_gate: %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      )

      {work_item, _run, _registered} = in_build!(scope)
      view = executions(conn, scope, work_item.number)

      name = ApiaryWeb.People.short(ApiaryWeb.People.email(scope.user))
      assert card(view, "Verify")["gate"] == "Gate: #{name} approves"
      refute card(view, "Verify")["label"] =~ "a former member"
    end

    test "in a v2 file, draws the stages of its processes and names the member",
         %{conn: conn, scope: scope} do
      process!(scope,
        verify_gate: %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      )

      {work_item, _run, _registered} = in_build!(scope)
      fix_process_fixture(scope.workspace)
      view = executions(conn, scope, work_item.number)

      name = ApiaryWeb.People.short(ApiaryWeb.People.email(scope.user))
      assert card(view, "Build")["run"]["place"] == "now"
      assert card(view, "Verify")["gate"] == "Gate: #{name} approves"

      # Fix failed checks never started on it: no lanes.
      assert view["processes"] == nil
    end
  end

  describe "a work item in two processes" do
    test "has a lane for each, the take-in process's first, each with its stages and states",
         %{conn: conn, scope: scope} do
      {work_item, _registered} = at_build_gate!(scope)
      %{"id" => fix_id} = fix = fix_process_fixture(scope.workspace)

      # A member starts Fix failed checks: a run of the list for that process, at Build.
      {:ok, _work_item} =
        Stages.member_start(scope, reload(work_item), fix_id, expect_stage: @build)

      start = newest_run(reload(work_item))
      assert %DispatchRun{stage_id: @build, list_entry_id: ^fix_id} = start
      registered = claimed!(start)
      :ok = started!(registered, [1])
      row = fix_row!(work_item, fix, start)
      view = executions(conn, scope, work_item.number)

      assert [
               %{"number" => 1, "name" => "Deliver", "column" => true} = deliver,
               %{
                 "id" => ^fix_id,
                 "number" => 2,
                 "name" => "Fix failed checks",
                 "column" => true,
                 "stages" => [%{"name" => "Fix"} = fix_card]
               }
             ] = view["processes"]

      # Deliver frames the stages, with their states, as alone.
      refute Map.has_key?(deliver, "stages")
      assert Enum.map(view["stages"], & &1["name"]) == ~w(Explore Shape Build Verify Release)
      assert card(view, "Build")["run"] == %{"place" => "now", "word" => "Now"}
      assert state(view, "Build", "review-changes") == "passed"
      refute "fix-checks" in workflows(card(view, "Build"))

      # Fix is at its one stage, its start runs its workflow.
      assert fix_card["run"] == %{"place" => "now", "word" => "Now"}

      assert %{"state" => "running", "current" => true, "runs" => [%{"label" => label}]} =
               fix_card["states"]["0"]

      assert label == "Run #{registered.number} · round 1"

      # Once the process ended, its stage keeps its state with no Now. The request after the
      # session ends the row, before the run's exit.
      :ok = verdict!(start, "passed")
      row |> Ecto.Changeset.change(ended_at: DateTime.utc_now()) |> Repo.update!()
      :ok = exited!(start, registered)

      start
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      view = executions(conn, scope, work_item.number)

      assert [_deliver, %{"stages" => [fix_card]}] = view["processes"]
      assert fix_card["run"] == %{"place" => "before", "word" => nil}
      assert %{"state" => "passed", "current" => false} = fix_card["states"]["0"]
    end
  end

  describe "a process the file no longer has" do
    test "keeps its lane after the file's, as the version of its start had it",
         %{conn: conn, scope: scope} do
      {work_item, _registered} = at_build_gate!(scope)
      %{"id" => fix_id} = fix = fix_process_fixture(scope.workspace)

      {:ok, _work_item} =
        Stages.member_start(scope, reload(work_item), fix_id, expect_stage: @build)

      start = newest_run(reload(work_item))
      registered = claimed!(start)
      :ok = started!(registered, [1])
      fix_row!(work_item, fix, start)

      version = Processes.current(scope.workspace)
      processes = Enum.reject(version.document["processes"], &(&1["id"] == fix_id))

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{version.document | "processes" => processes})

      view = executions(conn, scope, work_item.number)

      assert [
               %{"number" => 1, "name" => "Deliver"},
               %{
                 "id" => ^fix_id,
                 "number" => 2,
                 "name" => "Fix failed checks",
                 "stages" => [card]
               }
             ] = view["processes"]

      assert card["run"] == %{"place" => "now", "word" => "Now"}
      assert %{"state" => "running", "runs" => [_run]} = card["states"]["0"]
    end
  end

  describe "an earlier take in" do
    test "shows only in the lists of runs", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _closed} = WorkItems.close(scope, work_item)
      ticket = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, again} = WorkItems.take_in_again(scope, ticket.public_id)
      assert again.take_in == 2

      view = executions(conn, scope, again.number)

      assert %{"state" => "queued", "current" => true} =
               entry(view, "Explore", "explore-a-ticket")

      assert [%{"state" => "passed"}] = entry(view, "Explore", "explore-a-ticket")["runs"]
      assert %{"state" => "not_reached"} = entry(view, "Shape", "shape-a-ticket")
      assert [%{"state" => "passed"}] = entry(view, "Shape", "shape-a-ticket")["runs"]
    end
  end

  # The run's verdict escalate, with a point that runs it again.
  defp escalate!(run) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "verdict",
        %{"verdict" => "escalate", "points" => [%{"text" => "Ask.", "action" => "run_again"}]},
        stage_id: run.stage_id
      )

    :ok
  end

  # qory closes the shared run after it stopped on a fault in Qory: it ran on Qory's
  # harness and ended `harness_invalid` (`@harness_invalid`).
  defp stopped!(run, registered) do
    {1, _rows} =
      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
        set: [
          state: :resolved,
          origin: :setting,
          workflow: run.workflow,
          document: %{"extends" => %{"stack" => "software"}}
        ]
      )

    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: "failed",
      exit_state: "failed",
      exit_reason: "harness_invalid",
      exited_at: now,
      outcome_state: "failed",
      outcome_time: now,
      outcome_received_at: now,
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
    :ok
  end

  # The current process saved again with the stages `stages` changes.
  defp saved!(scope, change) do
    document = Processes.current(scope.workspace).document
    {:ok, version} = Processes.save(scope, scope.workspace, change.(document))
    version
  end

  # No stage of the view has "Now".
  defp no_now?(view), do: Enum.all?(view["stages"], &(&1["run"]["place"] != "now"))

  describe "a work item that ended" do
    test "a closed work item has no Now, and its last stage keeps its states", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)
      {:ok, _closed} = WorkItems.close(scope, work_item)
      assert %WorkItem{state: :closed} = reload(work_item)

      view = executions(conn, scope, work_item.number)

      assert no_now?(view)
      assert card(view, "Shape")["run"] == %{"place" => "before", "word" => nil}
      assert %{"state" => "passed", "current" => false} = entry(view, "Shape", "shape-a-ticket")
      assert state(view, "Explore", "explore-a-ticket") == "passed"
      assert state(view, "Build", "plan-the-build") == "not_reached"
      assert card(view, "Verify")["run"]["place"] == "later"
    end

    test "a work item closed while its stage ran keeps that stage's workflows", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, _registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      view = executions(conn, scope, work_item.number)
      build = card(view, "Build")

      assert no_now?(view)
      assert build["run"] == %{"place" => "before", "word" => nil}
      assert state(view, "Build", "plan-the-build") == "passed"

      assert workflows(build) ==
               ~w(plan-the-build write-acceptance-checks implement-changes review-changes)

      assert state(view, "Build", "review-changes") == "not_reached"
      refute Enum.any?(Map.values(build["states"]), & &1["current"])
    end

    test "a finished work item has no Now, and its last stage keeps its states", %{
      conn: conn,
      scope: scope
    } do
      # A process that ends with Shape, whose gate needs no member: Shape's run that
      # passed finishes the work item.
      saved!(scope, fn document ->
        stages =
          for %{"id" => id} = stage <- document["stages"], id in [@explore, @shape] do
            if id == @shape, do: Map.put(stage, "gate", %{"kind" => "none"}), else: stage
          end

        %{document | "stages" => stages}
      end)

      work_item = at_gate!(scope)
      assert %WorkItem{state: :closed, stage_id: @shape, stage_state: :done} = work_item

      view = executions(conn, scope, work_item.number)

      assert no_now?(view)
      assert card(view, "Shape")["run"] == %{"place" => "before", "word" => nil}
      assert %{"state" => "passed", "current" => false} = entry(view, "Shape", "shape-a-ticket")
      assert state(view, "Explore", "explore-a-ticket") == "passed"
    end
  end

  describe "a move back" do
    test "every workflow after Now reads Not started, and its list keeps its runs", %{
      conn: conn,
      scope: scope
    } do
      {work_item, registered} = at_build_gate!(scope)

      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "review-changes") == "passed"

      {:ok, _moved} =
        Stages.move(scope, work_item, @shape, "Name the date.", expect_stage: @build)

      assert %WorkItem{stage_id: @shape} = reload(work_item)
      view = executions(conn, scope, work_item.number)

      assert card(view, "Shape")["run"]["place"] == "now"
      assert card(view, "Build")["run"] == %{"place" => "later", "word" => nil}
      assert loop(view, "Build")["round"] == nil

      for stage <- ~w(Build Verify), {_key, entry} <- card(view, stage)["states"] do
        assert entry["state"] == "not_reached"
        refute entry["current"]
      end

      # The move's note is feedback: triage-review shows in Build, not reached yet.
      assert workflows(card(view, "Build")) ==
               ~w(triage-review plan-the-build write-acceptance-checks implement-changes review-changes)

      # A click still lists the earlier runs.
      assert [%{"label" => label, "state" => "passed"}] =
               entry(view, "Build", "review-changes")["runs"]

      assert label == "Run #{registered.number} · round 1"
    end
  end

  describe "an entry a first attempt passed over" do
    test "is hidden at the stage's gate, not Not started", %{conn: conn, scope: scope} do
      process!(scope, build_first: %{"workflow" => "build-it", "first_attempt" => true})
      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      :end = report!(run, 1)
      :ok = exited!(run, registered)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      assert [%{reason: "first_attempt_passed"} | _rest] = Stages.skips(work_item)

      view = executions(conn, scope, work_item.number)

      assert workflows(card(view, "Build")) == ~w(build-it)
      assert state(view, "Build", "build-it") == "passed"
    end
  end

  describe "a feedback entry and another entry of the same workflow" do
    test "the entry keeps its runs", %{conn: conn, scope: scope} do
      process!(scope, build_first: %{"workflow" => "triage-review"})
      {work_item, run, _registered} = in_build!(scope)

      view = executions(conn, scope, work_item.number)

      assert "triage-review" in workflows(card(view, "Build"))

      assert %{"state" => "running", "current" => true} =
               entry(view, "Build", "triage-review")

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(run, 1)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "passed", "runs" => [%{"state" => "passed"}]} =
               entry(view, "Build", "triage-review")
    end
  end

  describe "an earlier take in under another process version" do
    test "its runs count for the entry of their workflow", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _closed} = WorkItems.close(scope, work_item)

      # Shape now runs build-it first, at the place shape-a-ticket had.
      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @shape} = stage ->
              %{
                stage
                | "sequence" => [%{"workflow" => "build-it"}, %{"workflow" => "shape-a-ticket"}]
              }

            stage ->
              stage
          end)

        %{document | "stages" => stages}
      end)

      ticket = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, again} = WorkItems.take_in_again(scope, ticket.public_id)
      again = reload(again)

      # The earlier run kept its place under its own process version.
      assert [%{stage_entry: 0, process_version_id: earlier}] =
               for(run <- Stages.runs(again), run.stage_id == @shape, run.take_in == 1, do: run)

      assert is_binary(earlier)
      refute earlier == Processes.version_for(again).id

      view = executions(conn, scope, again.number)

      assert [%{"state" => "passed"}] = entry(view, "Shape", "shape-a-ticket")["runs"]
      assert entry(view, "Shape", "build-it")["runs"] == []
    end
  end

  describe "more states" do
    test "an entry before where the new pass starts keeps its state", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 2)
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = escalate!(run)
      :end = report!(run, 4)
      :ok = exited!(run, registered)
      work_item = reload(work_item)
      assert work_item.stage_state == :escalated

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      queued = newest_run(reload(work_item))
      refute queued.id == run.id
      _claimed = claimed!(queued)

      view = executions(conn, scope, work_item.number)

      assert state(view, "Build", "plan-the-build") == "passed"
      assert state(view, "Build", "write-acceptance-checks") == "passed"
      assert %{"current" => true} = entry(view, "Build", queued.workflow)
    end

    test "a passed entry whose changed condition is not met keeps its state before the new pass",
         %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{
          "workflow" => "build-it",
          "when" => %{"input" => "spec", "changed" => true}
        }
      )

      {work_item, run, registered} = in_build!(scope)
      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "build-it") == "running"

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 2)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 3)
      {:session, %{workflow: "review-changes"}} = report!(run, 4)
      :ok = escalate!(run)
      :end = report!(run, 5)
      :ok = exited!(run, registered)
      work_item = reload(work_item)
      assert work_item.stage_state == :escalated

      # build-it passed, so its condition on a changed spec is not met now.
      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "build-it") == "passed"

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      _claimed = claimed!(newest_run(reload(work_item)))

      # Another round starts at the loop: build-it, before it, keeps Done.
      view = executions(conn, scope, work_item.number)
      assert "build-it" in workflows(card(view, "Build"))
      assert state(view, "Build", "plan-the-build") == "passed"
      assert state(view, "Build", "build-it") == "passed"
    end

    test "an entry the old run passed over between its sessions does not move where " <>
           "another round starts: the entries after it keep their states",
         %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "when" => %{"input" => "demo-scenarios"}}
      )

      # Build runs build-it, when there are demo scenarios, after plan-the-build. Shape
      # writes none, so the run passes build-it over between its sessions.
      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @build} = stage ->
              [build_it, triage, plan | rest] = stage["sequence"]
              %{stage | "sequence" => [triage, plan, build_it | rest]}

            stage ->
              stage
          end)

        %{document | "stages" => stages}
      end)

      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 2)
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = escalate!(run)
      :end = report!(run, 4)
      :ok = exited!(run, registered)

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
          expect_stage: @build
        )

      queued = newest_run(reload(work_item))
      assert queued.workflow == "implement-changes"
      _claimed = claimed!(queued)

      # Another round starts at the loop: the entries before it keep their states.
      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "plan-the-build") == "passed"
      assert state(view, "Build", "write-acceptance-checks") == "passed"

      # build-it never ran and its condition is still not met: another round does not run
      # it, so it is not shown.
      refute "build-it" in workflows(card(view, "Build"))
    end

    test "an entry an old run passed over after where Request changes started the new " <>
           "pass reads Not started once the work item is closed",
         %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "unless" => %{"feedback" => "new"}}
      )

      # Build runs show-the-demo, when there are demo scenarios, after plan-the-build.
      # Shape writes none, so the old run passes it over between its sessions.
      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @build} = stage ->
              [build_it, triage, plan | rest] = stage["sequence"]
              demo = %{"workflow" => "show-the-demo", "when" => %{"input" => "demo-scenarios"}}
              %{stage | "sequence" => [build_it, triage, plan, demo | rest]}

            stage ->
              stage
          end)

        %{document | "stages" => stages}
      end)

      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 2)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 3)
      {:session, %{workflow: "review-changes"}} = report!(run, 4)
      :ok = verdict!(run, "passed")
      report!(run, 5)
      :ok = exited!(run, registered)
      assert %WorkItem{stage_state: :at_gate} = work_item = reload(work_item)

      # Request changes starts the new pass at build-it, which the runner passes over.
      {:ok, _requested} =
        Stages.request_changes(scope, work_item, "Show the date.", nil, expect_stage: @build)

      queued = newest_run(reload(work_item))
      assert queued.workflow == "triage-review"
      _claimed = claimed!(queued)
      :ok = verdict!(queued, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(queued, 1)

      {:ok, _version} =
        Artifacts.push(
          {:run, queued},
          reload(work_item),
          "demo-scenarios",
          [%{filename: "demo.md", content_type: "text/markdown", binary: "## The demo"}],
          stage_id: queued.stage_id
        )

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      # The new pass did not reach show-the-demo: the old run's record does not hide it.
      view = executions(conn, scope, work_item.number)
      assert state(view, "Build", "show-the-demo") == "not_reached"
    end

    test "an entry with unless feedback first is hidden while feedback waits, and reads " <>
           "Not started once triage-review handled it",
         %{conn: conn, scope: scope} do
      process!(scope,
        build_first: %{"workflow" => "build-it", "unless" => %{"feedback" => "new"}}
      )

      {work_item, run, registered} = in_build!(scope)
      assert state(executions(conn, scope, work_item.number), "Build", "build-it") == "running"
      :ok = escalate!(run)
      :end = report!(run, 1)
      :ok = exited!(run, registered)

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, "Show the date.",
          expect_stage: @build
        )

      # Feedback starts the stage again at build-it, which the runner passes over.
      queued = newest_run(reload(work_item))
      assert queued.workflow == "triage-review"

      view = executions(conn, scope, work_item.number)
      refute "build-it" in workflows(card(view, "Build"))

      _claimed = claimed!(queued)
      :ok = verdict!(queued, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(queued, 1)

      # The new pass passed build-it over: it reads Not started, not the old pass's
      # escalate.
      view = executions(conn, scope, work_item.number)
      assert "build-it" in workflows(card(view, "Build"))
      assert state(view, "Build", "build-it") == "not_reached"
      assert entry(view, "Build", "build-it")["runs"] |> Enum.map(& &1["state"]) == ["failed"]
    end

    test "an entry with unless feedback after triage-review is hidden while feedback waits, " <>
           "and reads Not started once triage-review handled it",
         %{conn: conn, scope: scope} do
      # Build runs build-it, unless feedback waits, after triage-review: a new pass that
      # feedback starts begins with triage-review, before build-it.
      saved!(scope, fn document ->
        stages =
          Enum.map(document["stages"], fn
            %{"id" => @build} = stage ->
              [triage | rest] = stage["sequence"]
              unless_feedback = %{"workflow" => "build-it", "unless" => %{"feedback" => "new"}}
              %{stage | "sequence" => [triage, unless_feedback | rest]}

            stage ->
              stage
          end)

        %{document | "stages" => stages}
      end)

      {work_item, run, registered} = in_build!(scope)
      assert state(executions(conn, scope, work_item.number), "Build", "build-it") == "running"
      :ok = escalate!(run)
      :end = report!(run, 1)
      :ok = exited!(run, registered)

      {:ok, _resolved} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, "Show the date.",
          expect_stage: @build
        )

      queued = newest_run(reload(work_item))
      assert queued.workflow == "triage-review"

      view = executions(conn, scope, work_item.number)
      refute "build-it" in workflows(card(view, "Build"))

      _claimed = claimed!(queued)
      :ok = verdict!(queued, "passed")
      {:session, %{workflow: "plan-the-build"}} = report!(queued, 1)

      # The runner passed build-it over in the new pass: it reads Not started, not the
      # old pass's escalate.
      view = executions(conn, scope, work_item.number)
      assert "build-it" in workflows(card(view, "Build"))
      assert state(view, "Build", "build-it") == "not_reached"
    end

    test "a session of a shared run that stopped on a fault in Qory is Paused, its row Stopped",
         %{
           conn: conn,
           scope: scope
         } do
      {work_item, run, registered} = in_build!(scope)
      :ok = verdict!(run, "passed")
      {:session, _next} = report!(run, 1)
      :ok = stopped!(run, registered)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      view = executions(conn, scope, work_item.number)

      assert state(view, "Build", "plan-the-build") == "passed"

      assert %{"state" => "paused", "word" => "Paused"} =
               entry = entry(view, "Build", "write-acceptance-checks")

      assert [%{"state" => "stopped", "word" => "Stopped"}] = entry["runs"]
    end

    test "a run with no sessions that escalated waits for a person", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(fn run, _registered -> escalate!(run) end)
      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "waits", "word" => "Waits for a person"} =
               entry(view, "Shape", "shape-a-ticket")
    end

    test "a run that escalated, where the stage waits for answers on an escalation with no run, " <>
           "waits for a person",
         %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, _registered -> escalate!(run) end)

      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      # The escalation keeps no run, and the stage waits for answers: the stage waits on
      # its newest run.
      {1, _rows} =
        Repo.update_all(
          from(e in Apiary.Stages.Escalation, where: e.work_item_id == ^work_item.id),
          set: [run_id: nil]
        )

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :waiting_answers)

      view = executions(conn, scope, work_item.number)

      assert %{"state" => "waits", "word" => "Waits for a person"} =
               entry(view, "Shape", "shape-a-ticket")
    end
  end
end

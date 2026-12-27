defmodule ApiaryWeb.WorkItemLive.StageTabTest.ConfirmOnly do
  # A reader who may confirm, and may not send review comments or answer.
  def check(_scope, action, _subject)
      when action in [:"work_item.review_comment", :"work_item.answer"],
      do: {:error, :forbidden}

  def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
end

defmodule ApiaryWeb.WorkItemLive.StageTabTest do
  # One tab for each stage that runs a workflow and has a run or is the current stage, under
  # the stage's name, at the address of the stage's id: the output frames, the questions
  # past Confirm and what each tab lists. `/explore` patches to the tab of the first stage with a
  # `proposal` output.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Phoenix.Component, only: [sigil_H: 2]
  import Apiary.OrganisationsFixtures, only: [with_domain: 2]
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.{Explore, WorkItem}
  alias ApiaryWeb.ArtifactComponents
  alias ApiaryWeb.WorkflowFake
  alias ApiaryWeb.WorkItemLive.StageTab

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  # The workflows of the stages that run as one shared run in these tests.
  @shared_workflows ~w(plan-the-build write-acceptance-checks implement-changes review-changes capture-demos verify-a-ticket)

  # "1 workflow" and not the tail of "11 workflows".
  @one_workflow ~r/(?<!\d)1 workflow(?!s)/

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
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++
          ~w(shape-a-ticket build-it) ++ @shared_workflows
      )

    for workflow <- ~w(shape-a-ticket build-it) ++ @shared_workflows do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    for name <- ~w(spec test-features) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope)
    :ok
  end

  # The default process with Shape running a workflow and `changes` on Shape, on Build by
  # `build`, on Verify by `verify`, and on Explore's gate by `gate`.
  defp process!(scope, changes \\ %{}, build \\ %{}, verify \\ %{}, gate \\ %{}) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          stage
          |> Map.merge(%{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" => [
              %{"type" => "spec", "required" => true},
              %{"type" => "decision-record", "required" => false},
              %{"type" => "mockup", "required" => false},
              %{"type" => "test-features", "required" => false}
            ],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })
          |> Map.merge(changes)

        %{"id" => @build} = stage ->
          Map.merge(stage, build)

        %{"id" => @verify} = stage ->
          Map.merge(stage, verify)

        %{"id" => @explore, "gate" => explore_gate} = stage ->
          %{stage | "gate" => Map.merge(explore_gate, gate)}

        stage ->
          stage
      end)

    tracks = for id <- Map.get(gate, "tracks", []), do: %{"id" => id, "name" => id}
    document = if tracks == [], do: document, else: Map.put(document, "tracks", tracks)

    {:ok, version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    version
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp page(scope, number, rest \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> rest

  defp stage(scope, number, id \\ @shape), do: page(scope, number, "/stages/#{id}")

  defp questions(scope, number), do: page(scope, number, "/questions")

  # The live action and the stage of the page's address, once a patch at the join has landed.
  defp address(view) do
    %{live_action: action, tab: tab} = :sys.get_state(view.pid).socket.assigns
    {action, tab}
  end

  defp push!(run, work_item, type, text, name \\ "main") do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        reload(work_item),
        type,
        [%{filename: "#{type}.md", content_type: "text/markdown", binary: text}],
        name: name,
        stage_id: run.stage_id
      )

    version
  end

  # The frame of the `type` artifact shows its link alone, whose words are `words`: no file
  # count, run or round. The Artifacts list of the page at `list_path` has the link too, with
  # the file count and the run.
  defp assert_link_alone(conn, scope, work_item, view, type, words, list_path) do
    %{versions: [version | _older]} =
      artifact = Enum.find(Artifacts.list(reload(work_item)), &(&1.type == type))

    path = ArtifactComponents.version_path(scope, work_item.number, version.public_id)
    link = ~s(a[href="#{path}"])
    row = "#work-item-tab-output-#{type}-row li"
    assert has_element?(view, "#{row} #{link}", words)
    assert has_element?(view, row, ~r/^\s*#{words}\s*$/)

    {:ok, page, _html} = live(conn, list_path)
    row = "#work-item-record #work-item-artifact-list-#{artifact.public_id}"
    assert has_element?(page, "#{row} #{link}")
    assert has_element?(page, row, ~r/1 file · Run #{version.run.run.number}\b/)
  end

  # A mockup of pages of two screens, home and cart, that `run` pushes.
  defp mockup!(run, work_item) do
    page = fn title, body ->
      ~s(<!doctype html><html><head><meta charset="utf-8"><title>#{title}</title></head>) <>
        "<body>#{body}</body></html>"
    end

    screen = fn id, title, links ->
      %{"id" => id, "title" => title, "file" => id <> ".html", "criteria" => [], "links" => links}
    end

    index = %{
      "start" => "home",
      "screens" => [
        screen.("home", "Home", [%{"to" => "cart", "label" => "Cart"}]),
        screen.("cart", "Cart", [])
      ]
    }

    {:ok, version} =
      Artifacts.push(
        {:run, run},
        reload(work_item),
        "mockup",
        [
          %{filename: "screens.json", binary: Jason.encode!(index)},
          %{filename: "home.html", binary: page.("Home", ~s(<a href="cart.html">Cart</a>))},
          %{filename: "cart.html", binary: page.("Cart", "<p>Cart</p>")}
        ],
        stage_id: run.stage_id
      )

    version
  end

  # A film or pictures of the scenario `name` that `run` pushes, as one file `filename`:
  # the first bytes of an MP4 film or a PNG picture.
  defp pushed_media!(run, work_item, type, name, filename) do
    binary =
      if type == "demo-video",
        do: <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>,
        else: <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>

    {:ok, version} =
      Artifacts.push(
        {:run, run},
        reload(work_item),
        type,
        [%{filename: filename, content_type: "application/octet-stream", binary: binary}],
        name: name,
        stage_id: run.stage_id
      )

    version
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
  end

  # A person's change at Build, whose sequence runs build-it, to an output of an earlier
  # stage: Build's running run ends, a person requests changes with a
  # note at Build's gate, and the next run pushes `text` as a new version of `type` with
  # that note as its `decision`, then passes. The work item at Build's gate, and the
  # version.
  defp change_at_build!(scope, at_build, type, text) do
    at_build = at_build |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = at_build

    {:ok, _round} =
      Stages.request_changes(scope, at_build, "Change the #{type}.", nil, expect_stage: @build)

    note =
      Repo.one(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^at_build.id and d.kind == :request_changes,
          order_by: [desc: d.inserted_at],
          limit: 1,
          select: d.public_id
      )

    parent = self()

    work_item =
      at_build
      |> reload()
      |> end_run!(fn run, _registered ->
        {:ok, version} =
          Artifacts.push(
            {:run, run},
            reload(at_build),
            type,
            [%{filename: "#{type}.md", content_type: "text/markdown", binary: text}],
            stage_id: run.stage_id,
            decision: note
          )

        send(parent, {:changed, version})
        passed!(run)
      end)
      |> reload()

    assert_received {:changed, version}
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
    {work_item, version}
  end

  # A work item at Shape: Explore's proposal confirmed, and Shape's first run queued.
  defp at_shape!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
    reload(work_item)
  end

  # A work item at Shape's gate, with spec and test-features written.
  defp at_gate!(scope, spec \\ "## The spec text", features \\ "## The features text") do
    work_item = at_shape!(scope)

    work_item
    |> end_run!(fn run, _registered ->
      push!(run, work_item, "spec", spec)
      push!(run, work_item, "test-features", features)
      passed!(run)
    end)
    |> reload()
  end

  # A work item whose Shape run wrote spec and `questions`, so the stage waits for answers.
  defp waiting!(scope, questions \\ ["Which basket?", "Which sale?"]) do
    work_item = at_shape!(scope)

    work_item
    |> end_run!(fn run, registered ->
      push!(run, work_item, "spec", "## The spec text")
      push_result!(run, registered, questions_result(questions))
    end)
    |> reload()
  end

  defp running!(work_item) do
    run = newest_run(work_item)
    now = DateTime.utc_now()

    %Apiary.Runs.Run{
      number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      node_run_id: run.run_id,
      dispatch_run_id: run.id
    }
    |> Ecto.Changeset.change(%{
      state: "running",
      started_at: DateTime.add(now, -240, :second),
      last_heartbeat_at: now
    })
    |> Apiary.RunEventsFixtures.insert_run!()

    run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()
    work_item
  end

  defp attempt(work_item), do: newest_run(work_item).attempt

  # Shape's outputs, with demo scenarios, which an entry's condition `@demos` reads.
  @scenarios_out %{
    "outputs" => [
      %{"type" => "spec", "required" => true},
      %{"type" => "test-features", "required" => false},
      %{"type" => "demo-scenarios", "required" => false}
    ]
  }

  # A work item at Shape's gate whose Shape is then approved into Build, which runs
  # `sequence` (with `build`) as one shared run; its run claimed (`claimed!/1`).
  defp shared_build!(scope, sequence, build \\ %{}) do
    :ok = scenarios_type!(scope)

    process!(
      scope,
      @scenarios_out,
      Map.merge(%{"sequence" => sequence, "shared_run" => true}, build)
    )

    in_build!(scope)
  end

  # A work item at Shape's gate whose Shape is then approved into Build, with Build's run
  # claimed (`claimed!/1`), in the process `shared_build!/3` saved.
  defp in_build!(scope) do
    work_item = at_gate!(scope)
    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    run = newest_run(work_item)
    {reload(work_item), run, claimed!(run)}
  end

  # A work item whose Build passes and is approved into Verify, which runs `sequence` as one
  # shared run, claimed (`claimed!/1`). With `track`, Explore's gate offers that track and
  # the confirm picks it. `take_in` takes the work item in: a ticket of the Backlog, or a
  # test work item.
  defp shared_verify!(scope, sequence, track \\ nil, take_in \\ &taken_in_fixture/1) do
    :ok = scenarios_type!(scope)

    process!(
      scope,
      @scenarios_out,
      %{"sequence" => [%{"workflow" => "build-it"}]},
      %{"sequence" => sequence, "shared_run" => true},
      if(track, do: %{"tracks" => [track]}, else: %{})
    )

    work_item = scope |> take_in.() |> end_run!(understood_result())

    {:ok, _confirmed} =
      WorkItems.confirm(scope, work_item, 1, if(track, do: [track: track], else: []))

    work_item =
      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "spec", "## The spec text")
        passed!(run)
      end)

    {:ok, work_item} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)
    work_item = work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)
    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @build)
    run = newest_run(work_item)
    assert %DispatchRun{stage_id: @verify} = run
    {reload(work_item), run, claimed!(run)}
  end

  @demos %{"input" => "demo-scenarios"}

  # The run of the queue `run` claimed as a run of a shared stage: its registered run
  # running since now, its dispatch handed over, and its first session kept
  # (`Apiary.Stages.claim_sessions!/2`). The registered run.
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
      |> Ecto.Changeset.change(%{
        state: "running",
        started_at: now,
        last_heartbeat_at: now
      })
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

  # The run stores the verdict `verdict` during its session.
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

  # The verdict `escalate`, with one point, that `run` pushes.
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

  # The end of the session `session` of `run`, as the run reports it.
  defp report!(run, session, state \\ "succeeded"),
    do: Stages.next_session(run, %{session: session, state: state, reason: nil})

  # qory closes the shared run after its end: its exit now, settled as the projection
  # settles it.
  defp exited!(run, registered, changes \\ %{}) do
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
    |> Ecto.Changeset.change(changes)
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()
    :ok
  end

  # Build's sequence: two workflows, then a loop of implement-changes and review-changes.
  defp looped(body \\ ~w(implement-changes review-changes)) do
    [
      %{"workflow" => "plan-the-build"},
      %{"workflow" => "write-acceptance-checks"},
      %{"loop" => %{"rounds" => 3, "body" => Enum.map(body, &%{"workflow" => &1})}}
    ]
  end

  # The sessions of `looped/0` up to the start of round 2's implement-changes (session 5):
  # each workflow before the loop passes, and round 1's review requests changes.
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

  # The type `demo-scenarios`, for an entry that runs only with demo scenarios.
  defp scenarios_type!(scope) do
    case Artifacts.create_type(scope, scope.workspace, %{
           "name" => "demo-scenarios",
           "base_view" => "document"
         }) do
      {:ok, _type} -> :ok
      {:error, _taken} -> :ok
    end
  end

  defp stopped!(work_item) do
    run = newest_run(work_item)

    %Apiary.Runs.Run{
      number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      node_run_id: run.run_id,
      dispatch_run_id: run.id
    }
    |> Ecto.Changeset.change(%{
      state: "failed",
      exit_state: "lost",
      exited_at: DateTime.utc_now()
    })
    |> Apiary.RunEventsFixtures.insert_run!()

    run |> Ecto.Changeset.change(state: :ended, end_cause: :lost) |> Repo.update!()
    {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
    reload(work_item)
  end

  describe "the tab a work item opens on" do
    test "a work item at Shape's gate opens on Shape's tab", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]", "Shape")
      assert has_element?(view, "#work-item-tab-output-spec-fold")
    end

    test "a stopped run at Shape opens on Shape's tab", %{conn: conn, scope: scope} do
      work_item = scope |> at_shape!() |> stopped!()
      assert work_item.stage_id == @shape

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]")
      refute has_element?(view, "#work-item-tabs-ticket[aria-current=page]")
    end

    test "a stage with no workflow opens on the Ticket tab", %{conn: conn, scope: scope} do
      process!(scope, %{"sequence" => [], "outputs" => []})
      work_item = at_shape!(scope)
      assert work_item.stage_id == @shape

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-ticket[aria-current=page]")
      refute has_element?(view, "#work-item-tabs-#{@shape}")
    end

    test "a work item that ended opens on the Ticket tab", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _closed} = WorkItems.close(scope, work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-ticket[aria-current=page]")
    end

    test "open questions at a stage with no tab: the Questions tab", %{conn: conn, scope: scope} do
      work_item = waiting!(scope)

      # The work item waits for answers at Build, which runs no workflow in the default
      # process, so has no tab.
      Apiary.StagesFixtures.place_row!(work_item.id, stage_id: @build)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-tabs-#{@build}")
      assert has_element?(view, "#work-item-tabs-questions[aria-current=page]")
      assert has_element?(view, "#work-item-questions-open-form")
    end
  end

  describe "which stages have a tab" do
    test "a stage after the current one has none until it has a run", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      refute has_element?(view, "#work-item-tabs-#{@build}")

      {:ok, _approved} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)
      assert reload(work_item).stage_id == @build

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@build}[aria-current=page]", "Build")
      assert has_element?(view, "#work-item-tabs-#{@shape}", "Shape")
      refute has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]")
    end

    test "the tab has the stage's name, and the address stays after a rename", %{
      conn: conn,
      scope: scope
    } do
      version = process!(scope, %{"name" => "Plan it"})
      work_item = at_gate!(scope)
      assert Processes.version_for(reload(work_item)).id == version.id

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}", "Plan it")
      refute has_element?(view, "#work-item-tabs-#{@shape}", "Shape")
    end

    test "an address with a stage that has no tab patches to the work item's", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)
      to = page(scope, work_item.number)

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, stage(scope, work_item.number, @build))

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, stage(scope, work_item.number, "st_0000000000"))
    end

    test "a stage's tab is the same whatever words its name has", %{conn: conn, scope: scope} do
      process!(scope, %{"name" => "Plan / it? & more"})
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert view |> element("#work-item-tabs-#{@shape}") |> render() =~
               "/stages/#{@shape}"
    end
  end

  describe "/explore" do
    test "patches to the tab of the first stage with a proposal output, with its query", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      to = {:stage, :explore}

      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      assert html =~ "work-item-explore-proposal"
      assert address(view) == to
      assert has_element?(view, "#work-item-tabs-explore[aria-current=page]")

      {:ok, _} = WorkItems.review_comment(scope, work_item, 1, "Name the rule.")
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore?reply=c1"))

      assert address(view) == to
      assert has_element?(view, "#work-item-review-page-text")
    end

    test "with no stage with a proposal output, patches to the work item's", %{
      conn: conn,
      scope: scope
    } do
      document = Processes.default_document("software")

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{
          document
          | "stages" =>
              Enum.map(document["stages"], fn
                %{"id" => @explore} = stage -> %{stage | "outputs" => []}
                stage -> stage
              end)
        })

      work_item = taken_in_fixture(scope)
      to = page(scope, work_item.number)

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, page(scope, work_item.number, "/explore"))
    end
  end

  describe "the output frames" do
    test "one frame per output with a version; the first open; a folded text read on opening",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      assert has_element?(view, "#work-item-tab-output-spec-h", "Spec")
      assert has_element?(view, "#work-item-tab-output-test-features-h", "Test features")
      refute has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      refute has_element?(view, "#work-item-tab-output-mockup")
      assert html =~ "The spec text"
      refute html =~ "The features text"

      view |> element("#work-item-tab-output-test-features-s") |> render_click()

      assert render(view) =~ "The features text"
    end

    test "a mockup of pages comes first and open, with its frame; the next output is open too",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "# Cart\n\n## The spec text\n\n> A quote")
          push!(run, work_item, "test-features", "## The features text")
          mockup!(run, work_item)
          passed!(run)
        end)
        |> reload()

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      order =
        for type <- ~w(mockup spec test-features) do
          {at, _length} = :binary.match(html, ~s(id="work-item-tab-output-#{type}"))
          at
        end

      assert order == Enum.sort(order)
      assert has_element?(view, "#work-item-tab-output-mockup-fold[open]")
      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute has_element?(view, "#work-item-tab-output-test-features-fold[open]")

      # The written output has the typography of every written output.
      assert has_element?(view, "#work-item-tab-output-spec-text.q-ticket-formatted.q-written")

      # The mockup's frame, its switch and its screens, and no artifact row in their place.
      viewer = "#work-item-tab-output-mockup-mockup"

      [version] =
        for artifact <- Artifacts.list(work_item),
            artifact.type == "mockup",
            v <- artifact.versions,
            do: v

      assert has_element?(view, "#{viewer}-frame-#{version.public_id}[sandbox]")
      assert has_element?(view, "#{viewer}-areas[aria-checked=true]")
      assert has_element?(view, "#{viewer}-seen", "0 of 2 seen")
      # The list of the screens is beside the frame.
      assert has_element?(
               view,
               "#{viewer}-figure > .q-mockup-side:has(#{viewer}-screens) + iframe#{viewer}-frame-#{version.public_id}"
             )

      refute has_element?(view, "#work-item-tab-output-mockup-row")

      # One header line: the type and its version, then the controls, inside the frame's
      # fold; the version has no line of its own.
      frame = "#work-item-tab-output-mockup"
      assert has_element?(view, "#{frame}-h", "Mockup")
      assert has_element?(view, "#{frame}-h #{frame}-version", "Version 1")
      refute has_element?(view, "#{frame}-fold > summary p.q-xp-cap")

      assert has_element?(
               view,
               "#{frame}-fold > .q-xp-frame-bar #{viewer}-controls #{viewer}-full-screen",
               "Full screen"
             )

      # The spec's frame keeps its version line.
      assert has_element?(view, "#work-item-tab-output-spec-fold > summary p.q-xp-cap", "Version")

      view |> element("#{viewer}-areas") |> render_click()
      assert has_element?(view, "#{viewer}-frame-#{version.public_id}-plain")
      refute has_element?(view, "#{viewer}-frame-#{version.public_id}")

      send(view.pid, {:mockup_screen_opened, version.public_id, "cart", nil})
      assert has_element?(view, "#{viewer}-seen", "1 of 2 seen")
      assert has_element?(view, "#{viewer}-screen-cart[aria-current=true]")
      # The switch stays off across the mark.
      assert has_element?(view, "#{viewer}-areas[aria-checked=false]")
    end

    test "a frame links the version that its caption names, not a later stage's newer one", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_shape!(scope)

      picture = fn run, _registered ->
        png = <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>
        files = [%{filename: "home.png", binary: png}]
        by = [stage_id: run.stage_id]
        {:ok, _version} = Artifacts.push({:run, run}, reload(work_item), "mockup", files, by)
        push!(run, work_item, "spec", "The spec")
        passed!(run)
      end

      at_shape = work_item |> end_run!(picture) |> reload()
      {:ok, _at_build} = Stages.approve(scope, at_shape, nil, expect_stage: @shape)
      work_item |> reload() |> end_run!(picture)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert has_element?(view, "#work-item-tab-output-mockup", "Version 1")
      assert has_element?(view, "#work-item-tab-output-mockup-row a", "mockup v1")
    end

    test "a new version of a mockup loads in the frame, in the same figure", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)

      end_run!(work_item, fn run, _registered ->
        first = mockup!(run, work_item)
        {:ok, view, _html} = live(conn, stage(scope, work_item.number))
        viewer = "#work-item-tab-output-mockup-mockup"
        frame = &"#{viewer}-figure > iframe#{viewer}-frame-#{&1.public_id}"

        send(view.pid, {:mockup_screen_opened, first.public_id, "cart", nil})
        assert has_element?(view, "#{frame.(first)}[src*='/#{first.public_id}/']")

        second = mockup!(run, work_item)
        render(view)
        refute has_element?(view, frame.(first))

        assert has_element?(
                 view,
                 "#{frame.(second)}[src*='/#{second.public_id}/'][src$='/home.html']"
               )

        assert has_element?(view, "#{viewer}-figure[data-version=#{second.public_id}]")
        assert has_element?(view, "#{viewer}-screen-home[aria-current=true]")

        # The page sends the screen its frame shows, which marks none seen.
        render_hook(element(view, "#{viewer}-figure"), "mockup-shown", %{
          "id" => second.public_id,
          "screen" => "cart"
        })

        assert has_element?(view, "#{viewer}-screen-cart[aria-current=true]")
        assert has_element?(view, "#{viewer}-seen", "0 of 2 seen")
        passed!(run)
      end)
    end

    test "an About line's link to a criterion opens the folded criteria at its row", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{
        "outputs" => [
          %{"type" => "spec", "required" => true},
          %{"type" => "acceptance-criteria", "required" => false}
        ]
      })

      about = %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-3"}
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")

          {:ok, _criteria} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload(work_item),
              "acceptance-criteria",
              Apiary.StagesFixtures.criteria_document(),
              stage_id: run.stage_id
            )

          push_result!(
            run,
            registered,
            questions_result([
              %{"question" => "Which basket?", "options" => [], "about" => about}
            ])
          )
        end)
        |> reload()

      # The criteria are the second output: folded, and not read.
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      refute has_element?(view, "#work-item-tab-output-acceptance-criteria-fold[open]")
      refute has_element?(view, "#work-item-tab-output-acceptance-criteria-parts-ac-3")

      path =
        stage(scope, work_item.number) <>
          "?open=acceptance-criteria#work-item-tab-output-acceptance-criteria-parts-ac-3"

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(
               view,
               ~s|#work-item-questions-question-1-about a[href="#{path}"]|,
               "acceptance criteria"
             )

      # Followed, the link opens the criteria, so the row it points at is on the page.
      {:ok, view, _html} = live(conn, path |> String.split("#") |> hd())
      assert has_element?(view, "#work-item-tab-output-acceptance-criteria-fold[open]")
      assert has_element?(view, "#work-item-tab-output-acceptance-criteria-parts-ac-3", "AC-3")
      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
    end

    test "a folded output's version is not read until it opens", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert %{{"spec", "main", 1} => %{}} = :sys.get_state(view.pid).socket.assigns.frame_texts
      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute has_element?(view, "#work-item-tab-output-test-features-fold[open]")

      refute Map.has_key?(
               :sys.get_state(view.pid).socket.assigns.frame_texts,
               {"test-features", "main", 1}
             )
    end

    test "an output whose artifact is not named main has a frame with its name", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")
          push!(run, work_item, "test-features", "## Another", "other")
          passed!(run)
        end)
        |> reload()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec")
      refute has_element?(view, "#work-item-tab-output-test-features")

      assert has_element?(
               view,
               "#work-item-tab-output-test-features--other---h",
               "Test features · other"
             )

      view |> element("#work-item-tab-output-test-features--other---s") |> render_click()
      assert render(view) =~ "Another"
    end

    test "frames whose names differ by an id's suffix have no DOM id twice", %{
      conn: conn,
      scope: scope
    } do
      # Each name of the spec that Shape's run wrote has a frame: scenario-1 at version 2,
      # scenario-1-v2, h and h-s.
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          for name <- ["scenario-1", "scenario-1", "scenario-1-v2", "h", "h-s"],
              do: push!(run, work_item, "spec", "## #{name}", name)

          push!(run, work_item, "test-features", "## The features text")
          passed!(run)
        end)
        |> reload()

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      named =
        for %{type: "spec", name: name, version: version} <-
              :sys.get_state(view.pid).socket.assigns.frames,
            name != "main",
            do: {name, version}

      assert Enum.sort(named) == [
               {"h", 1},
               {"h-s", 1},
               {"scenario-1", 2},
               {"scenario-1-v2", 1}
             ]

      ids = Regex.scan(~r/\sid="([^"]+)"/, html, capture: :all_but_first) |> List.flatten()
      assert ids -- Enum.uniq(ids) == []
    end

    test "a version with no Markdown has its link alone", %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")

          {:ok, _version} =
            Artifacts.push(
              {:run, run},
              reload(work_item),
              "mockup",
              [
                %{
                  filename: "m.png",
                  content_type: "image/png",
                  binary: <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>
                }
              ],
              name: "main",
              stage_id: run.stage_id
            )

          passed!(run)
        end)
        |> reload()

      # The mockup comes first and open: a mockup of pictures shows its link.
      path = stage(scope, work_item.number)
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#work-item-tab-output-mockup-fold[open]")
      assert_link_alone(conn, scope, work_item, view, "mockup", "mockup v1", path)
    end
  end

  describe "the outputs on Explore's tab" do
    # Explore's outputs are `types`, and its gate offers Standard and Fast track.
    defp explore_outputs!(scope, types) do
      version =
        process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]}, %{}, %{
          "tracks" => ["standard", "fast-track"]
        })

      stages =
        Enum.map(version.document["stages"], fn
          %{"id" => @explore} = stage ->
            outputs = Enum.map(types, &%{"type" => &1, "required" => &1 == "proposal"})
            %{stage | "outputs" => outputs}

          %{"id" => @shape} = stage ->
            Map.put(stage, "unless", %{"track" => "fast-track"})

          stage ->
            stage
        end)

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{version.document | "stages" => stages})
    end

    defp criteria!(run, work_item) do
      {:ok, version} =
        Stages.Artifacts.push_json(
          {:run, run},
          reload(work_item),
          "acceptance-criteria",
          criteria_document(),
          stage_id: run.stage_id
        )

      version
    end

    # A work item at Explore's gate, whose run wrote a proposal and what `write` writes.
    defp explored!(scope, write) do
      work_item = taken_in_fixture(scope)

      work_item
      |> end_run!(fn run, registered ->
        write.(run, work_item)
        push_result!(run, registered, understood_result())
      end)
      |> reload()
    end

    @criteria "#work-item-tab-output-acceptance-criteria"

    test "at the gate: the criteria under the proposal, open, and the proposal once", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      work_item = explored!(scope, &criteria!/2)
      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-explore-proposal + div #{@criteria}-fold[open]")
      assert has_element?(view, "#{@criteria}-h", "Acceptance criteria")
      assert has_element?(view, "#{@criteria}-parts-ac-3", "AC-3")
      assert has_element?(view, "#{@criteria}-s", "Version 1")
      refute has_element?(view, "#work-item-tab-output-proposal")
      assert has_element?(view, "#work-item-step-go")
    end

    test "after the approval: the approved criteria, not a later version", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      work_item = explored!(scope, &criteria!/2)
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build} = work_item
      assert %{number: 2} = criteria!(newest_run(work_item), work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-explore-proposal + div #{@criteria}-fold[open]")
      assert has_element?(view, "#{@criteria}-s", "Version 1")
      refute has_element?(view, "#work-item-tab-output-proposal")
    end

    test "an output with no version shows nothing", %{conn: conn, scope: scope} do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      work_item = explored!(scope, fn _run, _work_item -> :ok end)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-explore-proposal")
      refute has_element?(view, "[id^=work-item-tab-output]")
      refute has_element?(view, "#work-item-explore .q-xp-stage")
    end

    test "an output of any type the stage declares, and no run's output of another type", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal test-features))

      work_item =
        explored!(scope, fn run, work_item ->
          push!(run, work_item, "test-features", "## The features text")
          push!(run, work_item, "spec", "## The spec text")
        end)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      assert has_element?(view, "#work-item-tab-output-test-features", "The features text")
      refute has_element?(view, "#work-item-tab-output-spec")
    end

    test "an output with no text has its link alone", %{conn: conn, scope: scope} do
      explore_outputs!(scope, ~w(proposal demo-video))
      work_item = explored!(scope, &media!(&1, &2, "demo-video", "main"))

      path = page(scope, work_item.number, "/explore")
      {:ok, view, _html} = live(conn, path)
      assert_link_alone(conn, scope, work_item, view, "demo-video", "demo-video v1", path)
    end

    test "a new version shows on the open page while the next round runs", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      work_item = explored!(scope, &criteria!/2)

      {:ok, _round} =
        WorkItems.another_round(scope, work_item, 1, %{comment: "Cover the refund too."})

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#{@criteria}-s", "Version 1")

      assert %{number: 2} = criteria!(newest_run(work_item), work_item)

      assert has_element?(view, "#{@criteria}-s", "Version 2")
      assert has_element?(view, "#{@criteria}-parts-ac-3", "AC-3")
    end

    test "a person's change that the approval records, of a type Explore does not declare", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      work_item = explored!(scope, &criteria!/2)
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "standard")

      at_shape =
        work_item
        |> reload()
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## Spec one")
          passed!(run)
        end)
        |> reload()

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = at_shape

      {:ok, _round} =
        Stages.request_changes(scope, at_shape, "Change the spec.", nil, expect_stage: @shape)

      note =
        Repo.one(
          from d in Stages.GateDecision,
            where: d.work_item_id == ^work_item.id and d.kind == :request_changes,
            select: d.public_id
        )

      at_shape
      |> reload()
      |> end_run!(fn run, _registered ->
        {:ok, %{number: 2}} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "spec",
            [%{filename: "spec.md", content_type: "text/markdown", binary: "## Spec two"}],
            stage_id: run.stage_id,
            decision: note
          )

        passed!(run)
      end)

      {:ok, _back} = Stages.move(scope, reload(work_item), @explore, nil, expect_stage: @shape)
      work_item = work_item |> reload() |> end_run!(understood_result()) |> reload()
      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#work-item-tab-output-spec-s", "Version 2")
      assert has_element?(view, "#{@criteria}-s", "Version 1")
      refute has_element?(view, "#work-item-tab-output-proposal")

      {:ok, _confirmed} =
        WorkItems.confirm(scope, work_item, attempt(work_item), track: "standard")

      assert %WorkItem{stage_id: @shape} = reload(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@explore}"))
      assert has_element?(view, "#work-item-tab-output-spec-s", "Version 2")
      assert has_element?(view, "#{@criteria}-s", "Version 1")
    end

    test "after Take in again: no output until a proposal, then those the gate approves", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal acceptance-criteria))
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)

      work_item
      |> reload()
      |> end_run!(fn run, registered ->
        criteria!(run, work_item)
        push_result!(run, registered, understood_result())
      end)

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      {:ok, _again} = WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})
      assert %WorkItem{take_in: 2, stage_id: @explore} = reload(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#work-item-explore-run")
      refute has_element?(view, "#work-item-explore-proposal")
      refute has_element?(view, "[id^=work-item-tab-output]")
      assert :sys.get_state(view.pid).socket.assigns.frame_texts == %{}

      work_item = work_item |> reload() |> end_run!(understood_result()) |> reload()
      assert %WorkItem{stage_state: :at_gate} = work_item

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#work-item-explore-proposal + div #{@criteria}-fold[open]")
      assert has_element?(view, "#{@criteria}-s", "Version 1")

      {:ok, _confirmed} =
        WorkItems.confirm(scope, work_item, attempt(work_item), track: "fast-track")

      assert %WorkItem{stage_id: @build} = reload(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#work-item-explore-proposal + div #{@criteria}-fold[open]")
      assert has_element?(view, "#{@criteria}-s", "Version 1")
    end

    test "an About line's link to a criterion opens the folded criteria at its row", %{
      conn: conn,
      scope: scope
    } do
      explore_outputs!(scope, ~w(proposal test-features acceptance-criteria))
      about = %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-3"}
      question = %{"question" => "Which basket?", "options" => [], "about" => about}

      work_item =
        explored!(scope, fn run, work_item ->
          push!(run, work_item, "test-features", "## The features text")
          criteria!(run, work_item)
        end)

      {:ok, _round} =
        WorkItems.another_round(scope, work_item, 1, %{comment: "Cover the refund too."})

      work_item |> reload() |> end_run!(questions_result([question]))

      # The criteria are the second frame: folded, and not read.
      explore = stage(scope, work_item.number, @explore)
      {:ok, view, _html} = live(conn, explore)
      assert has_element?(view, "#{@criteria}-fold")
      refute has_element?(view, "#{@criteria}-fold[open]")
      refute has_element?(view, "#{@criteria}-parts-ac-3")

      path = explore <> "?open=acceptance-criteria#{@criteria}-parts-ac-3"
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      assert has_element?(view, ~s|#work-item-questions-question-1-about a[href="#{path}"]|)

      {:ok, view, _html} = live(conn, path |> String.split("#") |> hd())
      assert has_element?(view, "#{@criteria}-fold[open]")
      assert has_element?(view, "#{@criteria}-parts-ac-3", "AC-3")
    end
  end

  describe "the approval of a gate none" do
    setup %{scope: scope} do
      process!(scope, %{"gate" => %{"kind" => "none"}})
      :ok
    end

    test "the first frame has Approved and \"Approved automatically\" with the time", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)
      assert %WorkItem{stage_id: @build} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec-s .q-xp-frame-b", "Approved")

      caption = view |> element("#work-item-tab-output-spec-approval") |> render()
      assert caption =~ "hero-check-micro"
      assert caption =~ "Version 1 · Approved automatically · "

      [%{inserted_at: at}] =
        Repo.all(
          from d in Apiary.Stages.GateDecision,
            where: d.work_item_id == ^work_item.id and d.stage_id == ^@shape
        )

      assert caption =~
               ~r|<time [^>]*datetime="[^"]+"[^>]*>#{ApiaryWeb.Format.day_time(at)}</time>|

      # The folded frames show their version alone.
      refute has_element?(view, "#work-item-tab-output-test-features-s .q-xp-frame-b")
      refute has_element?(view, "#work-item-tab-output-test-features-approval")
      assert has_element?(view, "#work-item-tab-output-test-features-s", "Version 1")
    end

    test "an accepted escalation shows \"Accepted by you\", and another member's name to others",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              "verdict",
              %{
                "verdict" => "escalate",
                "points" => [%{"text" => "Ask.", "action" => "run_again"}]
              },
              stage_id: run.stage_id
            )
        end)
        |> reload()

      assert work_item.stage_state == :escalated

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      assert work_item.stage_id == @build

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert has_element?(view, "#work-item-tab-output-spec-s .q-xp-frame-b", "Approved")

      assert has_element?(
               view,
               "#work-item-tab-output-spec-approval",
               "Version 1 · Accepted by you · "
             )

      other = Apiary.OrganisationsFixtures.member_fixture(scope, :member)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), other.user), stage(scope, work_item.number))

      name = ApiaryWeb.People.short(scope.user.email)

      assert has_element?(
               view,
               "#work-item-tab-output-spec-approval",
               "Version 1 · Accepted by #{name} · "
             )
    end

    test "a person gate's approval shows no mark", %{conn: conn, scope: scope} do
      process!(scope)
      work_item = at_gate!(scope)
      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec-s", "Version 1")
      refute has_element?(view, "#work-item-tab-output-spec-s .q-xp-frame-b")
      refute has_element?(view, "#work-item-tab-output-spec-approval")
    end

    test "an accept keeps \"Accepted by you\" after a process version makes the gate a person's",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              "verdict",
              %{
                "verdict" => "escalate",
                "points" => [%{"text" => "Ask.", "action" => "run_again"}]
              },
              stage_id: run.stage_id
            )
        end)
        |> reload()

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      process!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(
               view,
               "#work-item-tab-output-spec-approval",
               "Version 1 · Accepted by you · "
             )
    end

    # The gate is read from the approval, never from the stage as the process has it now.
    test "the line follows the gate the approval was recorded at" do
      index = fn automatic, gate_none ->
        [
          %{
            type: "spec",
            name: "main",
            approved: 1,
            approval: %{
              by: "u_1",
              automatic: automatic,
              gate_none: gate_none,
              stage_id: @shape,
              at: ~U[2026-11-15 14:20:00Z]
            }
          }
        ]
      end

      frames = [%{type: "spec", version: 1, open: true}]
      person = %{id: @shape, gate: %{"kind" => "person"}}
      none = %{id: @shape, gate: %{"kind" => "none"}}

      assert [%{approval: %{automatic: false, by: "u_1"}}] =
               ApiaryWeb.WorkItemLive.StageTab.approved(frames, person, index.(false, true))

      assert [%{approval: %{automatic: true}}] =
               ApiaryWeb.WorkItemLive.StageTab.approved(frames, person, index.(true, true))

      assert [%{approval: nil}] =
               ApiaryWeb.WorkItemLive.StageTab.approved(frames, none, index.(false, false))
    end
  end

  describe "the review comments document" do
    test "has no frame" do
      recorded =
        for {type, number} <- [{"spec", 2}, {"review-comments", 1}, {"mockup", 1}],
            do: %{
              type: type,
              name: "main",
              version: %{public_id: "av_#{type}", number: number, writer: :run}
            }

      assert [%{type: "mockup", open: true}, %{type: "spec", version: 2, open: true}] =
               ApiaryWeb.WorkItemLive.StageTab.frames(recorded)
    end
  end

  describe "the frames of a stage with a verification" do
    test "the films and pictures have none, those it wrote and those it read" do
      stage = %{outputs: ~w(verification demo-video screenshot walkthrough)}

      newest = %{"verification" => 2, "demo-video" => 1, "screenshot" => 2, "walkthrough" => 1}
      outputs = StageTab.verify_frames(stage, newest)

      assert [
               %{type: "verification", kind: :output, version: 2},
               %{type: "walkthrough", kind: :row}
             ] = outputs

      inputs =
        for {type, place} <- Enum.with_index(~w(demo-video walkthrough spec)) do
          %{type: type, name: "main", version: 1, open: place == 0, kind: :output}
        end

      assert [%{type: "verification"}, %{type: "walkthrough", kind: :row}, %{type: "spec"} = spec] =
               StageTab.with_inputs(outputs, inputs)

      refute spec.open
    end
  end

  describe "a run's questions at Shape" do
    test "the form sends the latest run's attempt, whatever the tab lists", %{scope: scope} do
      work_item = waiting!(scope)

      assert {:error, :stale} =
               WorkItems.answer(scope, work_item, attempt(work_item) - 1, [
                 %{"id" => "q1", "option" => nil, "note" => "Late."}
               ])

      assert {:ok, _answered} =
               WorkItems.answer(scope, work_item, attempt(work_item), [
                 %{"id" => "q1", "option" => nil, "note" => "In time."}
               ])
    end

    test "with the stage waiting before the run's end arrives, the run still shows running", %{
      scope: scope
    } do
      work_item = at_shape!(scope)
      steps = [%{place: :running, attempt: 1, of: 3}]
      waiting = %{work_item | stage_state: :waiting_answers}

      assert Explore.status(steps, true, waiting) == :shape

      assert Explore.status([%{place: :no_result, attempt: 1, of: 3}], true, waiting) ==
               :questions

      # The other order: the run ended and the stage still runs.
      running = %{work_item | stage_state: :running}
      assert Explore.status([%{place: :no_result, attempt: 1, of: 3}], true, running) == :shape
    end

    test "a member's answer reads the stage's state in both orders", %{scope: scope} do
      work_item = at_shape!(scope)
      current = %{status: :shape, step: %{place: :no_result}}

      assert %{status: :questions} =
               Explore.member_view(current, %{work_item | stage_state: :waiting_answers})

      assert %{status: :running} =
               Explore.member_view(
                 %{status: :shape, step: %{place: :running}},
                 %{work_item | stage_state: :waiting_answers}
               )

      assert %{status: :gate} =
               Explore.member_view(current, %{work_item | stage_state: :at_gate})

      assert %{status: :confirm} =
               Explore.member_view(
                 %{status: :confirm, step: %{place: :proposal}},
                 %{work_item | stage_state: :waiting_answers}
               )
    end

    test "a question left open in an earlier take in holds no stage at its run's end", %{
      scope: scope
    } do
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(questions_result(["An old question?"]))
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)
      assert work_item.stage_id == @shape

      {_version, document} = Apiary.Explore.Questions.newest(work_item)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          {:ok, _version} =
            Stages.Artifacts.push_json({:run, run}, reload(work_item), "questions", document,
              stage_id: run.stage_id
            )

          push!(run, work_item, "spec", "## The spec text")
          passed!(run)
        end)
        |> reload()

      assert work_item.stage_state == :at_gate
    end
  end

  describe "the current version of an output" do
    # The parts of the summary of the record block of the page at `path`: "1 run", then a
    # version of each output, such as "spec v1".
    defp summary(conn, path) do
      {:ok, view, _html} = live(conn, path)

      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#work-item-record-fold > summary .q-xp-it")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
      |> tl()
    end

    # A second round of Shape, after Request changes at its gate, whose run does `push`,
    # then is cancelled by a member.
    defp cancelled_round!(scope, push) do
      work_item = at_gate!(scope)

      {:ok, _round} =
        Stages.request_changes(scope, work_item, "Change the spec.", nil, expect_stage: @shape)

      work_item
      |> reload()
      |> end_run!(fn run, registered ->
        push.(run, registered, work_item)

        registered
        |> Ecto.Changeset.change(
          cancel_requested_at: DateTime.utc_now(),
          cancel_requested_by_id: scope.user.id
        )
        |> Repo.update!()
      end)
      |> reload()
    end

    # A version that a run a member cancelled wrote counts for no stage: the stage's tab
    # shows the version before it, as the Thread does.
    test "a version that a run a member cancelled wrote is not the current one", %{
      conn: conn,
      scope: scope
    } do
      work_item =
        cancelled_round!(scope, fn run, _registered, work_item ->
          %{number: 2} = push!(run, work_item, "spec", "## Cancelled")
        end)

      shown = summary(conn, stage(scope, work_item.number))
      assert shown == ["spec v1", "test features v1"]
      assert shown == summary(conn, page(scope, work_item.number, "/thread"))
    end
  end

  describe "what each tab lists" do
    test "Explore's tab at a later stage: Explore's runs, questions and artifacts", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope, ["A question of Shape?"])

      {:ok, view, html} = live(conn, stage(scope, work_item.number, @explore))

      assert has_element?(view, "#work-item-tabs-explore[aria-current=page]")
      assert has_element?(view, "#work-item-explore-proposal .badge", "Approved")
      refute has_element?(view, "#work-item-explore-proposal-review-add")
      refute has_element?(view, "#work-item-explore-questions-form")
      refute html =~ "A question of Shape?"
      assert has_element?(view, "#work-item-record", "1 attempt")
      assert has_element?(view, "#work-item-record", "proposal v1")
      refute has_element?(view, "#work-item-record", "spec")
      assert has_element?(view, "#work-item-artifact-list", "proposal")
      refute has_element?(view, "#work-item-artifact-list", "spec")
    end

    test "Shape's tab: its runs, its artifacts and every open question", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope, ["A question of Shape?"])

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      # Shape's tab has the question in its frame Open questions, as the Questions tab
      # has it, and no line that counts the questions.
      assert has_element?(view, "#work-item-tab-questions-open", "A question of Shape?")
      refute has_element?(view, "#work-item-tab-questions-line")

      {:ok, questions_view, _html} = live(conn, questions(scope, work_item.number))
      assert has_element?(questions_view, "#work-item-questions-open", "A question of Shape?")
      assert has_element?(view, "#work-item-record", "1 attempt")
      assert has_element?(view, "#work-item-record", "spec v1")
      refute has_element?(view, "#work-item-artifact-list", "proposal")
    end

    test "Explore's comments stay on its tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 1, "On the proposal.")
      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)

      work_item =
        work_item
        |> reload()
        |> then(fn at_shape ->
          end_run!(at_shape, fn run, _registered ->
            push!(run, at_shape, "spec", "## The spec text")
            passed!(run)
          end)
        end)
        |> reload()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      refute has_element?(view, "#work-item-review", "On the proposal.")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))
      assert has_element?(view, "#work-item-review", "On the proposal.")
      assert has_element?(view, "#work-item-review", "You, on version 1")
    end
  end

  describe "the record block" do
    test "on the stage's tab: none during a first run with no output", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> at_shape!() |> running!()

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-wait", "Shape is running")

      assert html =~
               "reads the ticket and the stage&#39;s inputs, then writes the spec, the decision record, the mockup and the test features."

      refute has_element?(view, "#work-item-record")
    end

    test "on the stage's tab: a queued first run's line lists each output with \"the\"", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-wait", "Shape is queued")

      line =
        view
        |> element("#work-item-tab-wait p:not([id])")
        |> render()
        |> String.replace(~r/<[^>]*>/, "")
        |> String.replace("&#39;", "'")
        |> String.trim()

      assert line ==
               "Shape starts when a machine is free. The agent reads the ticket and " <>
                 "the stage's inputs, then writes the spec, the decision record, the mockup and " <>
                 "the test features."
    end

    test "on the stage's tab: none with no run, no skip and no artifact", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)

      Repo.delete_all(
        from r in DispatchRun, where: r.work_item_id == ^work_item.id and r.stage_id == @shape
      )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      refute has_element?(view, "#work-item-record")
    end

    test "on the stage's tab: kept with a run", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-record-fold > summary", "1 attempt")
    end

    test "record?/2 has a fold for a run or an artifact, not for none" do
      alias ApiaryWeb.WorkItemLive.StageTab

      refute StageTab.record?([], [])
      assert StageTab.record?([], [%{type: "spec"}])
      assert StageTab.record?([%{place: :ended}], [])
      refute StageTab.record?([%{place: :running}], [])
      assert StageTab.record?([%{place: :running}], [%{type: "spec"}])
    end

    test "on the Ticket tab and the Thread: kept during a first run", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> at_shape!() |> running!()

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))
      assert has_element?(view, "#work-item-record")

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/thread"))
      assert has_element?(view, "#work-item-record")
    end
  end

  describe "a shared run's fold in the record block" do
    test "is open for the latest run and closed for an earlier one", %{conn: conn, scope: scope} do
      {work_item, first, registered} = shared_build!(scope, looped())

      # The first session fails, and the stage escalates; Run another round starts a second
      # run, in its first session.
      assert report!(first, 1, "failed") == :end
      :ok = exited!(first, registered)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
          expect_stage: @build
        )

      second = newest_run(work_item)
      refute second.id == first.id
      latest = claimed!(second)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert has_element?(view, "#work-item-record-#{registered.number}")
      refute has_element?(view, "#work-item-record-#{registered.number}[open]")
      assert has_element?(view, "#work-item-record-#{latest.number}[open]")

      assert has_element?(
               view,
               "#work-item-record-#{registered.number}-s",
               @one_workflow
             )
    end

    test "is decided by the run's process version, not the work item's current one", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      # A later version of the process runs Build without shared_run, and the work item is
      # in it: the run claimed under the first version is still a shared run.
      second =
        process!(scope, @scenarios_out, %{"sequence" => looped(), "shared_run" => false})

      assert second.id != run.process_version_id

      assert Processes.version_for(reload(work_item)).id == second.id
      assert Repo.reload!(run).process_version_id == run.process_version_id

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert has_element?(view, "details#work-item-record-#{registered.number}")
      assert has_element?(view, "#work-item-record-#{registered.number}-session-1")
      assert has_element?(view, "#work-item-record-#{registered.number}-session-4")

      assert [_plan, _checks, _implement, _review, implement] =
               run_rows(view, registered.number)

      assert implement =~ ~r/^implement-changes · review round 2 · running · started /
    end

    test "takes the round limit from the run's process version, not the current one", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, _registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      # In a later version of the process the loop has 5 rounds, and the work item is in it:
      # the run claimed under the first version keeps its limit of 3.
      [plan, checks, %{"loop" => loop}] = looped()

      second =
        process!(scope, @scenarios_out, %{
          "sequence" => [plan, checks, %{"loop" => %{loop | "rounds" => 5}}],
          "shared_run" => true
        })

      assert second.id != run.process_version_id

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | _rows] = fold_rows(view)

      assert line =~
               ~r/^Attempt 3 · 4 workflows · review round 2 of 3 · running · /
    end

    test "gives two runs under two process versions each the round limit of its version", %{
      conn: conn,
      scope: scope
    } do
      {work_item, first, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(first)
      assert report!(first, 5, "failed") == :end
      :ok = exited!(first, registered)

      # In a later version of the process the loop has 5 rounds, and the work item is in it
      # before its next run is claimed.
      [plan, checks, %{"loop" => loop}] = looped()

      second =
        process!(scope, @scenarios_out, %{
          "sequence" => [plan, checks, %{"loop" => %{loop | "rounds" => 5}}],
          "shared_run" => true
        })

      assert second.id != first.process_version_id

      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
          expect_stage: @build
        )

      run = newest_run(work_item)
      _latest = claimed!(run)
      assert Repo.reload!(run).process_version_id == second.id

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line, _plan, _checks, _implement, _review, _failed, next, _running] =
               fold_rows(view)

      assert untimed(line) ==
               "Attempt 3 · 4 workflows · review round 2 of 3 · stopped without a result"

      assert next =~
               ~r/^Attempt 4 · 1 workflow · review round 1 of 5 · running · started /
    end
  end

  describe "an entry the runner passed over in a shared run" do
    # The rows of the fold of the shared run `number`, as `fold_rows/1` joins them.
    defp run_rows(view, number) do
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#work-item-record-#{number} > .q-xp-inner > .q-xp-runrow")
      |> Enum.map(fn row ->
        row
        |> LazyHTML.query(".q-xp-it")
        |> Enum.map_join(" · ", &(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
      end)
    end

    test "passed over during the run, has no row and does not count as a workflow",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} =
        shared_verify!(scope, [
          %{"workflow" => "verify-a-ticket"},
          %{"workflow" => "capture-demos", "when" => @demos}
        ])

      :ok = verdict!(run, "passed")
      assert report!(run, 1) == :end
      :ok = exited!(run, registered)
      assert [%{workflow: "capture-demos", stage_entry: 1}] = Stages.skips(reload(work_item))

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert has_element?(view, "#work-item-record-#{registered.number}-s", @one_workflow)
      assert [verify] = run_rows(view, registered.number)
      assert verify =~ ~r/^verify-a-ticket · passed · \S/
      refute has_element?(view, "#work-item-record-fold > .q-xp-inner > .q-xp-runrow")
      refute render(view) =~ "capture-demos did not run"
    end

    test "passed over before the run started, has no row in the run or before it", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_verify!(scope, [
          %{"workflow" => "capture-demos", "when" => @demos},
          %{"workflow" => "verify-a-ticket"}
        ])

      :ok = verdict!(run, "passed")
      assert report!(run, 1) == :end
      :ok = exited!(run, registered)
      assert [_skip] = Stages.skips(reload(work_item))

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      refute has_element?(view, "#work-item-record-fold > .q-xp-inner > .q-xp-runrow")
      assert has_element?(view, "#work-item-record-#{registered.number}-s", @one_workflow)
      assert [_verify] = run_rows(view, registered.number)
      refute render(view) =~ "capture-demos did not run"
    end
  end

  describe "the outputs list's round of a shared run" do
    @outputs %{
      "outputs" => [
        %{"type" => "spec", "required" => false},
        %{"type" => "test-features", "required" => false}
      ]
    }

    # The words of the outputs list's row of the work item's artifact `type` named `name`.
    defp made_by(view, work_item, type, name) do
      artifact =
        Enum.find(Artifacts.list(reload(work_item)), &(&1.type == type and &1.name == name))

      view
      |> element("#work-item-artifact-list-#{artifact.public_id}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("span.text-muted a")
      |> LazyHTML.text()
      |> String.trim()
    end

    test "a version written in the loop has its session's round, one before it none", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped(), @outputs)
      n = registered.number

      push!(run, work_item, "spec", "## The plan")
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 2)
      push!(run, work_item, "test-features", "## Round 1")
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(run, 4)
      push!(run, work_item, "spec", "## Round 2", "second")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert made_by(view, work_item, "spec", "main") == "Run #{n}"
      assert made_by(view, work_item, "test-features", "main") == "Run #{n} · round 1"
      assert made_by(view, work_item, "spec", "second") == "Run #{n} · round 2"
    end

    test "a version before the loop of a looped stage has no round, before and after the loop starts",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = shared_build!(scope, looped(), @outputs)
      n = registered.number

      # plan-the-build still runs: no session is in the loop yet.
      push!(run, work_item, "spec", "## The plan")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))
      assert made_by(view, work_item, "spec", "main") == "Run #{n}"

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 2)
      push!(run, work_item, "test-features", "## Round 1")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))
      assert made_by(view, work_item, "spec", "main") == "Run #{n}"
      assert made_by(view, work_item, "test-features", "main") == "Run #{n} · round 1"
    end

    test "an output that has no Markdown has the round of its session, and its frame none", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, looped(), %{
          "outputs" => [%{"type" => "demo-video", "required" => false}]
        })

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 2)
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(run, 4)
      :ok = media!(run, work_item, "demo-video", "second")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert made_by(view, work_item, "demo-video", "second") ==
               "Run #{registered.number} · round 2"

      row = "#work-item-tab-output-demo-video--second---row li"
      assert has_element?(view, row, ~r/^\s*demo-video second v1\s*$/)
    end

    test "a version of a shared run with no loop is round 1; one of another run keeps its round",
         %{
           conn: conn,
           scope: scope
         } do
      {work_item, run, registered} =
        shared_build!(scope, [%{"workflow" => "plan-the-build"}], @outputs)

      push!(run, work_item, "test-features", "## The plan")
      :ok = verdict!(run, "passed")
      assert report!(run, 1) == :end

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert made_by(view, work_item, "test-features", "main") ==
               "Run #{registered.number} · round 1"

      # Shape's run is no shared run: its version keeps the round of its run.
      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
      assert made_by(view, work_item, "spec", "main") =~ ~r/^Run \d+ · round 1$/
    end

    test "a version of a run whose stage the process version does not give has no round", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [%{"workflow" => "plan-the-build"}], @outputs)

      push!(run, work_item, "test-features", "## The plan")

      for changes <- [[process_version_id: nil], [stage_id: "st_zzzzzzzzzz"]] do
        {1, nil} = Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id), set: changes)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

        assert made_by(view, work_item, "test-features", "main") == "Run #{registered.number}"

        {1, nil} =
          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [process_version_id: run.process_version_id, stage_id: run.stage_id]
          )
      end
    end
  end

  describe "the artifact page of a shared run's version" do
    test "shows the run and the round of the session that wrote the version", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, looped(), %{
          "outputs" => [%{"type" => "spec", "required" => false}]
        })

      n = registered.number
      first = push!(run, work_item, "spec", "## The plan")
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 2)
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(run, 4)
      second = push!(run, work_item, "spec", "## Round 2")

      {:ok, view, _html} =
        live(conn, ArtifactComponents.version_path(scope, work_item.number, second.public_id))

      assert has_element?(view, "#artifact-writer", "Run #{n} · round 2")

      # The history has the round of the session that wrote each version: none before the loop.
      assert has_element?(view, "#artifact-history-#{second.public_id}", "Run #{n} · round 2")

      assert view
             |> element("#artifact-history-#{first.public_id} span")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.text()
             |> String.split()
             |> Enum.take(2) == ["Run", "#{n}"]

      refute has_element?(view, "#artifact-history-#{first.public_id}", "round")
    end

    test "a version before the loop has no round while no session is in the loop yet", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, looped(), %{
          "outputs" => [%{"type" => "spec", "required" => false}]
        })

      # plan-the-build still runs: no session is in the loop yet.
      first = push!(run, work_item, "spec", "## The plan")

      {:ok, view, _html} =
        live(conn, ArtifactComponents.version_path(scope, work_item.number, first.public_id))

      assert view
             |> element("#artifact-writer")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.text()
             |> String.split()
             |> Enum.join(" ") == "Run #{registered.number}"

      refute has_element?(view, "#artifact-history-#{first.public_id}", "round")
    end
  end

  describe "the capture-demos row of a shared run" do
    @media %{
      "outputs" => [
        %{"type" => "demo-video", "required" => false},
        %{"type" => "screenshot", "required" => false}
      ]
    }

    # A version of `type`, a demo video or a picture, named `name`, that `run` pushes, with
    # `files` files.
    defp media!(run, work_item, type, name, files \\ 1) do
      {extension, content_type, bytes} =
        if type == "demo-video",
          do: {"mp4", "video/mp4", <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>},
          else: {"png", "image/png", <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>}

      files =
        for i <- 1..files//1,
            do: %{
              filename: "#{name}-#{i}.#{extension}",
              content_type: content_type,
              binary: bytes
            }

      {:ok, _version} =
        Artifacts.push({:run, run}, reload(work_item), type, files,
          name: name,
          stage_id: run.stage_id
        )

      :ok
    end

    defp capture_sequence!(scope, sequence) do
      :ok = scenarios_type!(scope)

      process!(
        scope,
        @scenarios_out,
        Map.merge(@media, %{"sequence" => sequence, "shared_run" => true})
      )
    end

    # A loop of capture-demos, which pushes no verdict, and verify-a-ticket: the loop goes
    # on after capture-demos.
    @capture_loop [
      %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "capture-demos"}, %{"workflow" => "verify-a-ticket"}]
        }
      }
    ]

    test "counts the run's demo videos and pictures, leaving out a count of 0", %{
      conn: conn,
      scope: scope
    } do
      capture_sequence!(scope, @capture_loop)

      # The files of each picture version; a demo video version counts once.
      for {videos, pictures, words} <- [
            {0, [], "stopped without a result"},
            {1, [], "recorded 1 demo video"},
            {0, [1], "recorded 1 picture"},
            {1, [1], "recorded 1 demo video and 1 picture"},
            {2, [3], "recorded 2 demo videos and 3 pictures"},
            {0, [2, 1], "recorded 3 pictures"}
          ] do
        {work_item, run, registered} = in_build!(scope)

        for i <- 1..videos//1, do: :ok = media!(run, work_item, "demo-video", "scenario-#{i}")

        for {files, i} <- Enum.with_index(pictures, 1),
            do: :ok = media!(run, work_item, "screenshot", "scenario-#{i}", files)

        {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
        :ok = verdict!(run, "passed")
        assert report!(run, 2) == :end
        :ok = exited!(run, registered)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

        assert [capture, verify] = run_rows(view, registered.number)
        assert untimed(capture) == "capture-demos · review round 1 · #{words}"
        assert verify =~ ~r/^verify-a-ticket · review round 1 · passed · /
      end
    end

    test "a session whose verdict passed reads what it recorded", %{
      conn: conn,
      scope: scope
    } do
      capture_sequence!(scope, [
        %{"workflow" => "capture-demos"},
        %{"workflow" => "verify-a-ticket"}
      ])

      {work_item, run, registered} = in_build!(scope)

      :ok = media!(run, work_item, "demo-video", "scenario-1")
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      assert report!(run, 2) == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [capture, _verify] = run_rows(view, registered.number)
      assert untimed(capture) == "capture-demos · recorded 1 demo video"
    end

    test "a session with no verdict in a run that then failed reads ended without a verdict",
         %{conn: conn, scope: scope} do
      capture_sequence!(scope, @capture_loop)
      {work_item, run, registered} = in_build!(scope)

      :ok = media!(run, work_item, "demo-video", "scenario-1")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)

      # The run fails in verify-a-ticket's session.
      registered
      |> Ecto.Changeset.change(
        state: "failed",
        exit_state: "failed",
        exited_at: DateTime.utc_now()
      )
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [capture, _verify] = run_rows(view, registered.number)
      assert untimed(capture) == "capture-demos · review round 1 · stopped without a result"
    end

    test "a session whose verdict asks for changes reads did not pass, not what it recorded", %{
      conn: conn,
      scope: scope
    } do
      capture_sequence!(scope, [
        %{"workflow" => "capture-demos"},
        %{"workflow" => "verify-a-ticket"}
      ])

      {work_item, run, registered} = in_build!(scope)

      :ok = media!(run, work_item, "demo-video", "scenario-1")
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      assert report!(run, 2) == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [capture, _verify] = run_rows(view, registered.number)
      assert untimed(capture) == "capture-demos · did not pass"
    end

    test "leaves out a withdrawn version", %{conn: conn, scope: scope} do
      capture_sequence!(scope, @capture_loop)

      {work_item, run, registered} = in_build!(scope)

      :ok = media!(run, work_item, "demo-video", "kept")
      :ok = media!(run, work_item, "demo-video", "withdrawn")

      assert {:ok, _version} =
               Artifacts.withdraw({:run, run}, reload(work_item), "demo-video",
                 name: "withdrawn",
                 stage_id: run.stage_id
               )

      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      assert report!(run, 2) == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [capture, _verify] = run_rows(view, registered.number)
      assert untimed(capture) == "capture-demos · review round 1 · recorded 1 demo video"
    end

    test "counts each session of a loop for what it recorded alone", %{
      conn: conn,
      scope: scope
    } do
      capture_sequence!(scope, [
        %{"workflow" => "plan-the-build"},
        %{
          "loop" => %{
            "rounds" => 3,
            "body" => [
              %{"workflow" => "implement-changes"},
              %{"workflow" => "capture-demos"},
              %{"workflow" => "review-changes"}
            ]
          }
        }
      ])

      {work_item, run, registered} = in_build!(scope)

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 1)
      # Another workflow of the run writes a picture, which capture-demos does not count.
      :ok = media!(run, work_item, "screenshot", "implement-picture", 4)
      {:session, %{workflow: "capture-demos"}} = report!(run, 2)
      :ok = media!(run, work_item, "demo-video", "round-1-video")
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(run, 4)
      {:session, %{workflow: "capture-demos"}} = report!(run, 5)
      :ok = media!(run, work_item, "screenshot", "round-2-picture", 2)
      :ok = media!(run, work_item, "screenshot", "round-2-other", 1)
      {:session, %{workflow: "review-changes"}} = report!(run, 6)
      :ok = verdict!(run, "passed")
      assert report!(run, 7) == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [
               _plan,
               _implement_1,
               capture_1,
               _review_1,
               _implement_2,
               capture_2,
               _review_2
             ] = run_rows(view, registered.number)

      assert untimed(capture_1) == "capture-demos · review round 1 · recorded 1 demo video"
      assert untimed(capture_2) == "capture-demos · review round 2 · recorded 3 pictures"
    end

    # A session record of the machine: the times its clock stamped for session `number`.
    defp machine_times!(run, registered, number, started_at, ended_at) do
      Repo.insert!(%Apiary.Runs.SessionRecord{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: registered.id,
        dispatch_run_id: run.id,
        work_item_id: run.work_item_id,
        session_number: number,
        started_at: started_at,
        ended_at: ended_at
      })
    end

    # When Qory Apiary wrote the version of `type` named `name` of the work item.
    defp written_at(work_item, type, name) do
      artifact =
        Enum.find(Artifacts.list(reload(work_item)), &(&1.type == type and &1.name == name))

      assert [version] = artifact.versions
      version.inserted_at
    end

    test "counts a version written 0.1 to 0.5 s past a machine's end or before its start", %{
      conn: conn,
      scope: scope
    } do
      capture_sequence!(scope, [
        %{"workflow" => "plan-the-build"},
        %{
          "loop" => %{
            "rounds" => 3,
            "body" => [
              %{"workflow" => "implement-changes"},
              %{"workflow" => "capture-demos"},
              %{"workflow" => "review-changes"}
            ]
          }
        }
      ])

      {work_item, run, registered} = in_build!(scope)

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(run, 1)
      {:session, %{workflow: "capture-demos"}} = report!(run, 2)
      :ok = media!(run, work_item, "demo-video", "round-1-video")
      {:session, %{workflow: "review-changes"}} = report!(run, 3)
      :ok = verdict!(run, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(run, 4)
      {:session, %{workflow: "capture-demos"}} = report!(run, 5)
      :ok = media!(run, work_item, "screenshot", "round-2-picture", 2)
      :ok = media!(run, work_item, "screenshot", "round-2-other", 1)
      {:session, %{workflow: "review-changes"}} = report!(run, 6)
      :ok = verdict!(run, "passed")
      assert report!(run, 7) == :end
      :ok = exited!(run, registered)

      # Round 1: the machine's clock runs behind, and stamps the end of capture-demos 0.1 s
      # before the video was written. Round 2: it runs ahead, and stamps its start 0.5 s
      # after the first picture was written.
      video = written_at(work_item, "demo-video", "round-1-video")
      picture = written_at(work_item, "screenshot", "round-2-picture")
      other = written_at(work_item, "screenshot", "round-2-other")

      machine_times!(
        run,
        registered,
        3,
        DateTime.add(video, -5, :second),
        DateTime.add(video, -100, :millisecond)
      )

      machine_times!(
        run,
        registered,
        6,
        DateTime.add(picture, 500, :millisecond),
        DateTime.add(other, 5, :second)
      )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_plan, _implement_1, capture_1, _review_1, _implement_2, capture_2, _review_2] =
               run_rows(view, registered.number)

      assert untimed(capture_1) == "capture-demos · review round 1 · recorded 1 demo video"
      assert untimed(capture_2) == "capture-demos · review round 2 · recorded 3 pictures"
    end
  end

  describe "a row of the runs fold" do
    # The rows of the runs fold at the foot of the tab, oldest first, each with its parts
    # joined by " · ", as the page shows them; inside a run's fold, its line, then its rows.
    defp fold_rows(view) do
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query(
        "#work-item-record-fold > .q-xp-inner > .q-xp-runrow, " <>
          "#work-item-record-fold > .q-xp-inner > details > summary, " <>
          "#work-item-record-fold > .q-xp-inner > details > .q-xp-inner > .q-xp-runrow"
      )
      |> Enum.map(fn row ->
        row
        |> LazyHTML.query(".q-xp-it")
        |> Enum.map_join(" · ", &(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
      end)
    end

    test "on the Ticket tab and the Thread: each run's workflow, round and verdict", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)

      for tab <- ["/ticket", "/thread"] do
        {:ok, view, _html} = live(conn, page(scope, work_item.number, tab))

        assert [explore, shape] = fold_rows(view)
        assert explore =~ ~r/^Attempt 1 · Analyze request · review round 1 · passed · \S/
        assert shape =~ ~r/^Attempt 2 · shape-a-ticket · review round 1 · passed · \S/
      end
    end

    test "on Explore's tab at a later stage: Explore's run with its workflow, round and verdict",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))

      assert [row] = fold_rows(view)
      assert row =~ ~r/^Attempt 1 · Analyze request · review round 1 · passed · \S/
    end

    test "a run with no verdict yet: running, and when it started", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> at_shape!() |> running!()

      for tab <- ["/ticket", "/thread"] do
        {:ok, view, _html} = live(conn, page(scope, work_item.number, tab))

        assert [_explore, shape] = fold_rows(view)
        assert shape =~ ~r/^Attempt 2 · shape-a-ticket · review round 1 · running · started /
      end
    end

    # A row without its last part, when the session ended ("Just now", "2 minutes ago").
    defp untimed(row) do
      [time | rest] = row |> String.split(" · ") |> Enum.reverse()
      assert time =~ ~r/^(Just now|\d+ \w+ ago)$/
      rest |> Enum.reverse() |> Enum.join(" · ")
    end

    test "on the stage's tab, a run of a stage without shared_run: one row, as before", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert [row] = fold_rows(view)
      assert row =~ ~r/^Attempt 2 · shape-a-ticket · review round 1 · passed · \S/
      refute has_element?(view, "#work-item-record-fold details")
    end

    test "a shared run of four workflows and a loop: one fold, a row for each session", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)
      {:session, %{workflow: "review-changes"}} = report!(run, 5)
      :ok = verdict!(run, "passed")
      assert report!(run, 6) == :end
      :ok = exited!(run, registered)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | rows] = fold_rows(view)

      assert line =~
               ~r/^Attempt 3 · 4 workflows · review round 2 of 3 · passed · \S/

      assert [
               "plan-the-build · passed",
               "write-acceptance-checks · passed",
               "implement-changes · review round 1 · stopped without a result",
               "review-changes · review round 1 · did not pass",
               "implement-changes · review round 2 · stopped without a result",
               "review-changes · review round 2 · passed"
             ] = Enum.map(rows, &untimed/1)
    end

    test "a shared run whose last session runs: running, and when it started", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, _registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | rows] = fold_rows(view)

      assert line =~
               ~r/^Attempt 3 · 4 workflows · review round 2 of 3 · running · started /

      assert List.last(rows) =~ ~r/^implement-changes · review round 2 · running · started \S/
      assert length(rows) == 5
    end

    test "a shared run that ended with no report of its last session: that session ended", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      # The runner steps on the run's end: review-changes runs next, in a new run.
      assert [line | rows] = fold_rows(view)

      assert untimed(line) =~
               ~r/^Attempt 3 · 4 workflows · review round 2 of 3 · stopped without a result$/

      assert [_plan, _checks, _implement, _review, implement, next] = rows
      assert untimed(implement) == "implement-changes · review round 2 · stopped without a result"
      assert next =~ ~r/^Attempt 4 · review-changes · review round 2 · queued/
    end

    test "a shared run lost in round 2: the run's state, not round 1's verdict", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      registered
      |> Ecto.Changeset.change(state: "failed", exit_state: "lost", exited_at: DateTime.utc_now())
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :lost)
      |> Repo.update!()

      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | rows] = fold_rows(view)

      assert line =~
               ~r/^Attempt 3 · 4 workflows · review round 2 of 3 · failed · /

      refute line =~ "did not pass"
      assert List.last(rows) =~ ~r/^implement-changes · review round 2 · failed · /
    end

    test "a shared run that reached its time limit reads it in lower case, line and row",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      registered
      |> Ecto.Changeset.change(state: "cancelled", reason: "timeout")
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended, result_outcome: :error)
      |> Repo.update!()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | rows] = fold_rows(view)

      assert untimed(line) ==
               "Attempt 3 · 4 workflows · review round 2 of 3 · time limit reached"

      assert untimed(List.last(rows)) == "implement-changes · review round 2 · time limit reached"
    end

    for {state, word} <- [{"lost", "lost"}, {"cancelled", "cancelled"}, {"paused", "stopped"}] do
      test "a shared run #{state} in round 2 reads #{word} in lower case", %{
        conn: conn,
        scope: scope
      } do
        state = unquote(state)
        word = unquote(word)
        {work_item, run, registered} = shared_build!(scope, looped())
        :ok = to_round_2!(run)

        registered
        |> Ecto.Changeset.change(state: state, exited_at: DateTime.utc_now())
        |> Repo.update!()

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

        assert [line | rows] = fold_rows(view)

        # The run's state is set by hand with no end, so the lines have no time.
        assert line ==
                 "Attempt 3 · 4 workflows · review round 2 of 3 · #{word}"

        assert List.last(rows) == "implement-changes · review round 2 · #{word}"
      end
    end

    test "a shared run whose every model key was refused reads stopped, line and row", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)

      registered
      |> Ecto.Changeset.change(
        state: "failed",
        exit_state: "failed",
        exit_reason: "model_key_unauthorized",
        reason: "model_key_unauthorized"
      )
      |> Repo.update!()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line | rows] = fold_rows(view)

      assert line ==
               "Attempt 3 · 4 workflows · review round 2 of 3 · stopped"

      assert List.last(rows) == "implement-changes · review round 2 · stopped"
      refute render(view) =~ "a problem in Qory"
    end

    test "a shared run with no loop reads its round, and a session row no round", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      :ok = verdict!(run, "passed")
      assert report!(run, 2) == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line, plan, verify] = fold_rows(view)

      assert line =~
               ~r/^Attempt 3 · 2 workflows · review round 1 · passed · \S/

      assert plan =~ ~r/^plan-the-build · passed · \S+/
      assert verify =~ ~r/^verify-a-ticket · passed · \S+/
    end

    test "on the Ticket tab and the Thread, a shared run is a row, with no fold of sessions", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} = shared_build!(scope, looped())
      :ok = to_round_2!(run)
      {:session, %{workflow: "review-changes"}} = report!(run, 5)
      :ok = verdict!(run, "passed")
      assert report!(run, 6) == :end
      :ok = exited!(run, registered)

      for tab <- ["/ticket", "/thread"] do
        {:ok, view, _html} = live(conn, page(scope, work_item.number, tab))

        assert has_element?(view, "div#work-item-record-#{registered.number}.q-xp-runrow")
        refute has_element?(view, "details#work-item-record-#{registered.number}")
        refute has_element?(view, "#work-item-record-#{registered.number}-session-1")
        refute has_element?(view, "#work-item-record-fold details details")
        refute render(view) =~ "4 workflows"
      end
    end

    test "a session that reported failed reads that state, and the run's line too", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      assert report!(run, 1, "failed") == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [line, plan] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · failed"
      assert line =~ ~r/^Attempt 3 · 1 workflow · review round 1 · /
    end

    for state <- ~w(failed cancelled) do
      test "a session that pushed passed and then reported #{state} reads #{state}", %{
        conn: conn,
        scope: scope
      } do
        {work_item, run, registered} =
          shared_build!(scope, [
            %{"workflow" => "plan-the-build"},
            %{"workflow" => "verify-a-ticket"}
          ])

        :ok = verdict!(run, "passed")
        assert report!(run, 1, unquote(state)) == :end
        :ok = exited!(run, registered)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

        assert [_line, plan] = fold_rows(view)
        assert untimed(plan) == "plan-the-build · #{unquote(state)}"
      end
    end

    for state <- ~w(failed cancelled) do
      test "a session that pushed escalate and then reported #{state} reads did not pass", %{
        conn: conn,
        scope: scope
      } do
        {work_item, run, registered} =
          shared_build!(scope, [
            %{"workflow" => "plan-the-build"},
            %{"workflow" => "verify-a-ticket"}
          ])

        :ok = escalate!(run)
        assert report!(run, 1, unquote(state)) == :end
        :ok = exited!(run, registered)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

        assert [_line, plan] = fold_rows(view)
        assert untimed(plan) == "plan-the-build · did not pass"
      end
    end

    test "a session that pushed escalate in a run a member cancelled reads cancelled", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      :ok = escalate!(run)
      assert report!(run, 1, "cancelled") == :end

      # A member cancelled the run, which then exits.
      registered =
        registered
        |> Ecto.Changeset.change(
          cancel_requested_at: DateTime.utc_now(),
          cancel_requested_by_id: scope.user.id
        )
        |> Repo.update!()

      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · cancelled"
    end

    test "a session that passed in a run a member cancelled reads ended without a verdict", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      assert report!(run, 2, "cancelled") == :end

      # A member cancelled the run, which then exits.
      registered =
        registered
        |> Ecto.Changeset.change(
          cancel_requested_at: DateTime.utc_now(),
          cancel_requested_by_id: scope.user.id
        )
        |> Repo.update!()

      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan, verify] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · stopped without a result"
      assert untimed(verify) == "verify-a-ticket · cancelled"
    end

    test "a session that passed in a run that then failed reads ended without a verdict", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)

      # The run fails in verify-a-ticket's session.
      registered
      |> Ecto.Changeset.change(
        state: "failed",
        exit_state: "failed",
        exited_at: DateTime.utc_now()
      )
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan, _verify] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · stopped without a result"
    end

    test "a session that pushed escalate in a run of the queue that was lost reads failed", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      # plan-the-build pushes escalate and fails; then the run of the queue is lost.
      :ok = escalate!(run)
      assert report!(run, 1, "failed") == :end

      registered
      |> Ecto.Changeset.change(state: "failed", exit_state: "lost", exited_at: DateTime.utc_now())
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :lost)
      |> Repo.update!()

      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · failed"
    end

    test "a session that pushed escalate and succeeded in a run that then failed reads did not pass",
         %{conn: conn, scope: scope} do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      # plan-the-build pushes escalate and succeeds; then the run exits failed.
      :ok = escalate!(run)
      assert report!(run, 1) == :end

      registered
      |> Ecto.Changeset.change(
        state: "failed",
        exit_state: "failed",
        exited_at: DateTime.utc_now()
      )
      |> Repo.update!()

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      run.id |> Apiary.Dispatches.Settle.settle() |> Apiary.Dispatches.broadcast()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · did not pass"
    end

    test "the sessions of a run whose end the stage ignores read escalate as did not pass", %{
      conn: conn,
      scope: scope
    } do
      {work_item, run, _registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      # plan-the-build passes; verify-a-ticket pushes escalate. Then the run of the queue
      # ends undone, an end the stage runner ignores, with no exit.
      :ok = verdict!(run, "passed")
      {:session, %{workflow: "verify-a-ticket"}} = report!(run, 1)
      :ok = escalate!(run)
      assert report!(run, 2) == :end

      run
      |> Repo.reload!()
      |> Ecto.Changeset.change(state: :ended, end_cause: :undone)
      |> Repo.update!()

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan, verify] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · stopped without a result"
      assert untimed(verify) == "verify-a-ticket · did not pass"
    end

    test "a session that reported cancelled reads cancelled", %{conn: conn, scope: scope} do
      {work_item, run, registered} =
        shared_build!(scope, [
          %{"workflow" => "plan-the-build"},
          %{"workflow" => "verify-a-ticket"}
        ])

      assert report!(run, 1, "cancelled") == :end
      :ok = exited!(run, registered)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert [_line, plan] = fold_rows(view)
      assert untimed(plan) == "plan-the-build · cancelled"
    end

    test "the run's line keeps the run's verdict where its newest session reported none", %{
      conn: conn,
      scope: scope
    } do
      # A test work item's run with no verdict goes on (`facts.test`): capture-demos, the
      # last session, stores none, and the run reaches Verify's gate.
      take_in = fn scope ->
        {:ok, test_item} = WorkItems.take_in_test(scope, "A line to test")
        reload(test_item)
      end

      {work_item, run, registered} =
        shared_verify!(
          scope,
          [%{"workflow" => "verify-a-ticket"}, %{"workflow" => "capture-demos"}],
          nil,
          take_in
        )

      assert %WorkItem{test: true} = work_item

      :ok = verdict!(run, "passed")
      {:session, %{workflow: "capture-demos"}} = report!(run, 1)
      assert report!(run, 2) == :end
      :ok = exited!(run, registered)

      # The step on session 2's end read no newer verdict: the row has session 1's number.
      assert %Stages.Session{verdict_number: number} =
               Repo.get_by!(Stages.Session, dispatch_run_id: run.id, sequence: 1)

      assert is_integer(number)

      assert %Stages.Session{state: "succeeded", verdict_number: ^number} =
               Repo.get_by!(Stages.Session, dispatch_run_id: run.id, sequence: 2)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert [line, verify, capture] = fold_rows(view)

      assert line =~
               ~r/^Attempt \d+ · 2 workflows · review round 1 · passed · \S/

      assert untimed(verify) == "verify-a-ticket · passed"
      assert untimed(capture) == "capture-demos · stopped without a result"
    end

    test "Run another round at the round limit starts the loop again: round 1 of 3", %{
      conn: conn,
      scope: scope
    } do
      {work_item, first, registered} = shared_build!(scope, looped())

      # Three rounds of implement-changes and review-changes, each review asking for changes.
      :ok = verdict!(first, "passed")
      {:session, %{workflow: "write-acceptance-checks"}} = report!(first, 1)
      :ok = verdict!(first, "passed")
      {:session, %{workflow: "implement-changes"}} = report!(first, 2)
      {:session, %{workflow: "review-changes"}} = report!(first, 3)
      :ok = verdict!(first, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(first, 4)
      {:session, %{workflow: "review-changes"}} = report!(first, 5)
      :ok = verdict!(first, "changes-requested")
      {:session, %{workflow: "implement-changes"}} = report!(first, 6)
      {:session, %{workflow: "review-changes"}} = report!(first, 7)
      blocking_finding!(first, "The total is wrong")
      :ok = verdict!(first, "changes-requested")
      assert report!(first, 8) == :end
      :ok = exited!(first, registered)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, nil,
          expect_stage: @build
        )

      _latest = claimed!(newest_run(work_item))

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert Enum.any?(
               fold_rows(view),
               &(&1 =~ ~r/^Attempt \d+ · 1 workflow · review round 1 of 3 · running/)
             )
    end
  end

  describe "a test work item" do
    test "opens on its current stage's tab, with no Ticket tab", %{conn: conn, scope: scope} do
      {:ok, test_item} = WorkItems.take_in_test(scope, "A line to test")

      assert {:error, {:live_redirect, %{to: to}}} = live(conn, page(scope, test_item.number))
      assert to == stage(scope, test_item.number, @explore)

      {:ok, view, _html} = live(conn, to)

      assert has_element?(view, "#work-item-tabs-explore[aria-current=page]")
      refute has_element?(view, "#work-item-tabs-ticket")
    end
  end

  describe "a workspace that is not a software factory" do
    test "a stage with a workflow has its tab, with no repository in sight", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec")
      refute view |> element("#work-item-tab") |> render() =~ ~r/repositor/i
    end
  end

  describe "Run another round at the current stage" do
    @options [
      %{"title" => "Redis", "explanation" => "The store the other services use."},
      %{"title" => "Postgres", "explanation" => "The database of the storefront."}
    ]

    defp decision(question) do
      %{
        "question" => question,
        "options" => @options,
        "option" => "Redis",
        "reason" => "The other services use Redis."
      }
    end

    # Explore's run wrote the proposal and decided q1, with a review comment open on the
    # proposal, confirmed; Shape's run wrote spec, decided q2 and passed: Shape's gate.
    defp decided_at_gate!(scope) do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          push_decided!(run, registered, [decision("Which store keeps the baskets?")])
        end)

      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 1, "On the proposal.")
      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)
      work_item = reload(work_item)

      work_item
      |> end_run!(fn run, registered ->
        push!(run, work_item, "spec", "## The spec text")
        push_decided!(run, registered, [decision("Which store keeps the orders?")])
        passed!(run)
      end)
      |> reload()
    end

    # A member's review comment, open, on version `version` of `type`: its id.
    defp comment_on!(scope, work_item, type, version, text) do
      earlier =
        case Apiary.Explore.ReviewComments.newest(work_item) do
          {_version, document} -> document
          nil -> nil
        end

      {id, document} =
        Apiary.Explore.ReviewComments.comment(
          earlier,
          %{"artifact" => type, "version" => version},
          text,
          "A member",
          DateTime.utc_now()
        )

      {:ok, _version} =
        Artifacts.push(
          {:member_action, scope},
          work_item,
          Apiary.Explore.ReviewComments.type_name(),
          [Apiary.Explore.ReviewComments.file(document)],
          stage_id: work_item.stage_id
        )

      id
    end

    defp round_comments(work_item) do
      %{data: data} =
        work_item.id |> Explore.events() |> Enum.filter(&(&1.kind == :answered)) |> List.last()

      data["review_comments"]
    end

    defp first_workflow(work_item) do
      Repo.one(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id,
          order_by: [asc: r.take_in, asc: r.attempt],
          limit: 1,
          select: r.workflow
      )
    end

    test "Shape waiting for answers: the answers run Shape's next round", %{scope: scope} do
      work_item = waiting!(scope, ["Which basket?"])
      round = %{answers: [%{"id" => "q1", "option" => nil, "note" => "The cart."}]}

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt(work_item), round)

      assert %DispatchRun{state: :waiting, step: "workflow", stage_id: @shape} =
               run = newest_run(work_item)

      assert run.workflow == "shape-a-ticket"
    end

    test "at Shape's gate: a changed decision of Shape's run runs Shape's next round", %{
      scope: scope
    } do
      work_item = decided_at_gate!(scope)
      assert work_item.stage_state == :at_gate
      round = %{answers: [%{"id" => "q2", "option" => "Postgres"}]}

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt(work_item), round)

      assert %DispatchRun{state: :waiting, step: "workflow", stage_id: @shape} =
               run = newest_run(work_item)

      assert run.workflow == "shape-a-ticket"
    end

    test "at Shape's gate: a member who is not among Shape's approvers runs no round", %{
      scope: scope
    } do
      process!(scope, %{
        "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      })

      work_item = decided_at_gate!(scope)
      member = Apiary.OrganisationsFixtures.member_fixture(scope)
      before = attempt(work_item)
      round = %{answers: [%{"id" => "q2", "option" => "Postgres"}]}

      assert WorkItems.another_round(member.scope, work_item, before, round) ==
               {:error, :not_approver}

      assert attempt(work_item) == before
      assert %WorkItem{stage_state: :at_gate} = reload(work_item)

      # On Shape's tab the send shows the line of a member who is not an approver.
      {:ok, view, _html} =
        live(log_in_user(build_conn(), member.user), stage(scope, work_item.number))

      gate = "#work-item-tab-gate"
      drafted = %{"number" => "#{work_item.number}", "answers" => %{"q2" => %{"option" => "2"}}}
      view |> element(gate) |> render_change(drafted)
      view |> element(gate) |> render_submit(drafted)
      confirm_spend(view)

      assert render(view) =~ "Ask an approver of Shape to act on it."
      assert attempt(work_item) == before

      # The other moves that run Shape's next round from its gate are the approvers' too.
      assert WorkItems.answer(member.scope, work_item, before, round.answers) ==
               {:error, :not_approver}

      comment_on!(scope, work_item, "spec", 1, "On the spec.")

      assert WorkItems.send_review_comments(member.scope, work_item, before) ==
               {:error, :not_approver}

      assert attempt(work_item) == before

      # An approver's run again from the gate leaves its gate.approve entry.
      assert {:ok, _work_item} = WorkItems.send_review_comments(scope, work_item, before)
      assert attempt(work_item) == before + 1
      user_id = scope.user.id

      assert [{^user_id, %{"change" => "another_round", "stage_id" => @shape}}] =
               gate_entries(work_item)
    end

    test "at Shape's gate: Explore's decision and Explore's open comment stay Explore's", %{
      scope: scope
    } do
      work_item = decided_at_gate!(scope)
      before = attempt(work_item)

      assert {:error, {:invalid, %{"q1" => _not_open}}} =
               WorkItems.another_round(scope, work_item, before, %{
                 answers: [%{"id" => "q1", "option" => "Postgres"}]
               })

      assert attempt(work_item) == before
      spec_comment = comment_on!(scope, work_item, "spec", 1, "On the spec.")

      assert {:ok, _work_item} = WorkItems.another_round(scope, work_item, before, %{})
      assert round_comments(work_item) == [spec_comment]
    end

    # As at Explore, whose run with the verdict `escalate` has no result: the escalation
    # has its Run another round (`Apiary.Stages.resolve/4`).
    test "Shape escalated by its run's verdict: the round is refused, the escalation open",
         %{scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_decided!(run, registered, [decision("Which store keeps the orders?")])

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload(work_item),
              "verdict",
              %{
                "verdict" => "escalate",
                "points" => [%{"text" => "The store is open.", "action" => "run_again"}]
              },
              stage_id: run.stage_id
            )
        end)
        |> reload()

      assert work_item.stage_state == :escalated
      before = attempt(work_item)

      assert {:error, :not_waiting} =
               WorkItems.another_round(scope, work_item, before, %{
                 answers: [%{"id" => "q1", "option" => "Postgres"}]
               })

      assert attempt(work_item) == before

      assert [%{resolution: nil}] =
               Repo.all(
                 from e in Apiary.Stages.Escalation, where: e.work_item_id == ^work_item.id
               )
    end

    # Explore again after a move back from Shape's gate, its run waiting with a question.
    defp moved_back_waiting!(scope) do
      work_item = decided_at_gate!(scope)
      spec_comment = comment_on!(scope, work_item, "spec", 1, "On the spec.")
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)
      work_item = reload(work_item)
      assert work_item.stage_id == @explore

      work_item = work_item |> end_run!(questions_result(["Which sale?"])) |> reload()
      assert work_item.stage_state == :waiting_answers
      {work_item, spec_comment}
    end

    test "Explore after a move back: its answers run Explore's next round", %{scope: scope} do
      {work_item, _spec_comment} = moved_back_waiting!(scope)
      round = %{answers: [%{"id" => "q3", "option" => nil, "note" => "The spring sale."}]}

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt(work_item), round)

      assert %DispatchRun{state: :waiting, step: "workflow", stage_id: @explore} =
               run = newest_run(work_item)

      assert run.workflow == first_workflow(work_item)
    end

    test "Explore after a move back: Shape's decision and Shape's open comment stay Shape's",
         %{scope: scope} do
      {work_item, spec_comment} = moved_back_waiting!(scope)
      before = attempt(work_item)

      assert {:error, {:invalid, %{"q2" => _not_open}}} =
               WorkItems.another_round(scope, work_item, before, %{
                 answers: [%{"id" => "q2", "option" => "Postgres"}]
               })

      assert {:ok, _work_item} = WorkItems.another_round(scope, work_item, before, %{})
      assert [explore_comment] = round_comments(work_item)
      refute explore_comment == spec_comment
    end

    # Shape's gate lists the scope's person alone.
    defp shape_approver_only!(scope) do
      process!(scope, %{
        "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      })
    end

    # Shape's run asked q1 and pushed the verdict `escalate`: Shape waits for answers, with
    # the escalation open.
    defp escalated_questions!(scope) do
      work_item = at_shape!(scope)

      work_item
      |> end_run!(fn run, registered ->
        push!(run, work_item, "spec", "## The spec text")
        push_result!(run, registered, questions_result(["Which basket?"]))

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            reload(work_item),
            "verdict",
            %{
              "verdict" => "escalate",
              "points" => [%{"text" => "The ticket has no basket.", "action" => "run_again"}]
            },
            stage_id: run.stage_id
          )
      end)
      |> reload()
    end

    defp escalations(work_item),
      do:
        Repo.all(
          from e in Apiary.Stages.Escalation,
            where: e.work_item_id == ^work_item.id,
            select: {e.resolution, e.resolved_by_id}
        )

    defp gate_entries(work_item),
      do:
        Repo.all(
          from e in Apiary.Audit.Entry,
            where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
            order_by: e.inserted_at,
            select: {e.actor_id, e.details}
        )

    test "Shape waiting for answers with its escalation open: a member who is not an approver answers nothing",
         %{scope: scope} do
      shape_approver_only!(scope)
      work_item = escalated_questions!(scope)
      assert work_item.stage_state == :waiting_answers
      member = Apiary.OrganisationsFixtures.member_fixture(scope)
      before = attempt(work_item)
      answers = [%{"id" => "q1", "option" => nil, "note" => "The cart."}]

      assert WorkItems.another_round(member.scope, work_item, before, %{answers: answers}) ==
               {:error, :not_approver}

      assert WorkItems.answer(member.scope, work_item, before, answers) ==
               {:error, :not_approver}

      assert attempt(work_item) == before
      assert escalations(work_item) == [{nil, nil}]
      assert gate_entries(work_item) == []

      # On the Questions tab the send shows the line of a member who is not an approver.
      {:ok, view, _html} =
        live(log_in_user(build_conn(), member.user), questions(scope, work_item.number))

      q = "#work-item-questions-open"

      view
      |> element("#{q}-form")
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "The cart."}}
      })

      confirm_spend(view)
      assert render(view) =~ "Ask an approver of Shape to act on it."
      assert attempt(work_item) == before
    end

    test "Shape waiting for answers with its escalation open: an approver's answer settles it",
         %{scope: scope} do
      shape_approver_only!(scope)
      work_item = escalated_questions!(scope)
      before = attempt(work_item)

      assert {:ok, _work_item} =
               WorkItems.answer(scope, work_item, before, [
                 %{"id" => "q1", "option" => nil, "note" => "The cart."}
               ])

      assert attempt(work_item) == before + 1
      user_id = scope.user.id
      assert escalations(work_item) == [{:another_round, user_id}]

      assert [{^user_id, %{"change" => "escalation_another_round", "cause" => "escalate"}}] =
               gate_entries(work_item)
    end

    test "Shape waiting for an answer: the needs block links the question on the Questions tab",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_result!(run, registered, questions_result(["Which basket?"]))

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload(work_item),
              "verdict",
              %{
                "verdict" => "escalate",
                "points" => [
                  %{
                    "text" => "The ticket has no basket.",
                    "action" => "answer",
                    "question" => "q1"
                  }
                ]
              },
              stage_id: run.stage_id
            )
        end)
        |> reload()

      assert work_item.stage_state == :waiting_answers
      anchor = "#work-item-questions-question-1"
      point = "#work-item-needs-point-1"

      # From the Ticket tab and Shape's tab, the link opens the Questions tab at the question.
      href = questions(scope, work_item.number) <> anchor

      for address <- [page(scope, work_item.number, "/ticket"), stage(scope, work_item.number)] do
        {:ok, view, _html} = live(conn, address)
        assert has_element?(view, ~s|#{point} a[href="#{href}"]|, "question 1")
      end

      # On the Questions tab, the link is the anchor of the question, which the tab has.
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      assert has_element?(view, ~s|#{point} a[href="#{anchor}"]|, "question 1")
      assert has_element?(view, anchor)
    end

    test "the Questions tab waiting for answers: the questions form, the comment and " <>
           "Run another round",
         %{conn: conn, scope: scope} do
      work_item = waiting!(scope, ["Which basket?"])
      {:ok, view, html} = live(conn, questions(scope, work_item.number))
      q = "#work-item-questions-open"

      assert has_element?(view, "#{q}-form")
      assert has_element?(view, "#{q}-go", "Send answers")
      assert has_element?(view, "#{q}-comment")

      assert has_element?(
               view,
               "label[for=work-item-questions-open-comment]",
               "Comment on Shape's outputs"
             )

      assert html =~
               "Send answers runs Shape again. The agent reads your answers and your comment, and writes the next outputs."

      refute html =~ "writes the next proposal"

      view
      |> element("#{q}-form")
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "The cart."}}
      })

      assert has_element?(view, "#spend-dialog-title", "Send answers?")
      assert has_element?(view, ~s|#spend-dialog[data-return="work-item-questions-open-go"]|)
      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @shape} = newest_run(work_item)
    end

    test "Shape's tab at its gate: the decisions, the comment and Run another round", %{
      conn: conn,
      scope: scope
    } do
      work_item = decided_at_gate!(scope)
      {:ok, view, html} = live(conn, stage(scope, work_item.number))
      gate = "#work-item-tab-gate"

      assert has_element?(view, "#work-item-tab-decisions", "Which store keeps the orders?")
      refute has_element?(view, "#work-item-tab-decisions", "Which store keeps the baskets?")
      assert has_element?(view, "#{gate}-send[disabled]", "Run Shape again")
      assert has_element?(view, "#{gate}-comment")
      refute has_element?(view, "#{gate}-go")
      assert html =~ "Run Shape again: the agent reads your comment and writes the next outputs."

      drafted = %{"number" => "#{work_item.number}", "answers" => %{"q2" => %{"option" => "2"}}}
      view |> element(gate) |> render_change(drafted)
      refute has_element?(view, "#{gate}-send[disabled]")

      view |> element(gate) |> render_submit(drafted)
      assert has_element?(view, ~s|#spend-dialog[data-return="work-item-tab-gate-send"]|)
      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @shape} = newest_run(work_item)
    end

    test "the Questions tab after a move back: its form runs Explore's next round", %{
      conn: conn,
      scope: scope
    } do
      {work_item, _spec_comment} = moved_back_waiting!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      q = "#work-item-questions-open"

      assert has_element?(view, "#{q}-go", "Send answers")

      view
      |> element("#{q}-form")
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q3" => %{"note" => "The spring sale."}}
      })

      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @explore} = newest_run(work_item)
    end
  end

  describe "the round's comment" do
    defp registered_number(dispatch_run),
      do: Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: dispatch_run.id).number

    defp comment_entry(work_item, id) do
      {_version, document} = Apiary.Explore.ReviewComments.newest(reload(work_item))
      Enum.find(document["review_comments"], &(&1["id"] == id))
    end

    defp event_comment(work_item) do
      %{data: data} =
        work_item.id |> Explore.events() |> Enum.filter(&(&1.kind == :answered)) |> List.last()

      data["review_comment"]
    end

    # Explore's proposal waits at Confirm.
    defp proposed!(scope), do: scope |> taken_in_fixture() |> end_run!(understood_result())

    test "at Shape's gate: a comment alone runs Shape's round, on Shape's newest run", %{
      scope: scope
    } do
      work_item = at_gate!(scope)
      shape_run = newest_run(work_item)

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, shape_run.attempt, %{
                 comment: "Check the totals."
               })

      id = event_comment(work_item)
      assert round_comments(work_item) == [id]

      assert %{"on" => on, "text" => "Check the totals.", "state" => "open"} =
               comment_entry(work_item, id)

      assert on == %{"run" => registered_number(shape_run)}

      assert %DispatchRun{state: :waiting, stage_id: @shape, workflow: "shape-a-ticket"} =
               newest_run(work_item)
    end

    test "at Explore's gate: the comment is on Explore's newest run", %{scope: scope} do
      work_item = proposed!(scope)
      explore_run = newest_run(work_item)

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, 1, %{comment: "Check the totals."})

      assert %{"on" => on} = comment_entry(work_item, event_comment(work_item))
      assert on == %{"run" => registered_number(explore_run)}

      # A comment on the proposal alone keeps the output's form.
      work_item = work_item |> reload() |> end_run!(understood_result())
      assert {:ok, _work_item} = WorkItems.review_comment(scope, work_item, 2, "On the text.")

      assert %{"on" => %{"artifact" => "proposal", "version" => _version}} =
               comment_entry(work_item, "c2")
    end

    test "a member's reply to a round comment of the take in is kept", %{scope: scope} do
      work_item = proposed!(scope)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{comment: "Shorter."})
      work_item = work_item |> reload() |> end_run!(understood_result())

      assert {:ok, _work_item} = WorkItems.reply(scope, work_item, 2, "c1", "Shorter still.")
      assert %{"replies" => [%{"text" => "Shorter still."}]} = comment_entry(work_item, "c1")
    end

    test "a round comment left open goes with the next round at its stage, not later", %{
      scope: scope
    } do
      work_item = proposed!(scope)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{comment: "Shorter."})
      work_item = work_item |> reload() |> end_run!(understood_result())

      # Run 2 left c1 open: Run another round with nothing new sends it again.
      assert {:ok, _work_item} = WorkItems.another_round(scope, work_item, 2, %{})
      assert round_comments(work_item) == ["c1"]

      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 3)
      work_item = reload(work_item)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")
          passed!(run)
        end)
        |> reload()

      spec_comment = comment_on!(scope, work_item, "spec", 1, "On the spec.")

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt(work_item), %{})

      assert round_comments(work_item) == [spec_comment]
    end

    test "Shape's tab at its gate: Approve is the one filled button, Run another round plain",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-gate-send", "Run Shape again")

      ids =
        view
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query(".btn-primary")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      assert ids == ["work-item-stage-gate-approve-go"]

      # Close work item's question: its red button alone is filled.
      view |> element("#work-item-head-close") |> render_click()
      assert has_element?(view, "#work-item-close-go")
      assert has_element?(view, "#work-item-tab-gate-send", "Run Shape again")

      ids =
        view
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query(".btn-primary")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      assert ids == []
    end

    test "Shape's tab: the comment box, its card on Shape's tab only", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)
      shape_run = newest_run(work_item)
      {:ok, view, html} = live(conn, stage(scope, work_item.number))
      gate = "#work-item-tab-gate"

      assert has_element?(
               view,
               ~s|label[for="work-item-tab-gate-comment"]|,
               "Comment on the stage's outputs"
             )

      refute html =~ "Comment on the whole proposal"
      assert html =~ "Run Shape again: the agent reads your comment and writes the next outputs."
      assert has_element?(view, "#{gate}-send[disabled]", "Run Shape again")

      drafted = %{"number" => "#{work_item.number}", "comment" => "Check the totals."}
      view |> element(gate) |> render_change(drafted)
      view |> element(gate) |> render_submit(drafted)
      assert has_element?(view, ~s|#spend-dialog[data-return="work-item-tab-gate-send"]|)
      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @shape} = newest_run(work_item)
      work_item = work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)

      # The card has the attempt of the round, as the Thread's line has it.
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(
               view,
               "#work-item-tab-review-c1 .q-rc-by",
               "You, on attempt #{shape_run.attempt}"
             )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))
      refute has_element?(view, "#work-item-explore-proposal-review-c1")
    end

    test "what members gave has no version field", %{scope: scope} do
      work_item = proposed!(scope)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{comment: "Shorter."})

      assert [%{kind: :comment, id: "c1", text: "Shorter."} = entry] =
               Apiary.Explore.Given.all(reload(work_item))

      refute Map.has_key?(entry, :on)
    end
  end

  describe "after a move back to Explore" do
    test "Shape's tab has the artifacts once, in its record block", %{conn: conn, scope: scope} do
      work_item = decided_at_gate!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      # The move back withdrew the confirmation, so nothing is above the tabs, as at a
      # first Explore.
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      refute has_element?(view, "#work-item-flow #work-item-artifact-list")
      assert has_element?(view, "#work-item-record #work-item-artifact-list")
    end

    test "the notes above the tabs leave out a comment that Explore's approval closed",
         %{conn: conn, scope: scope} do
      work_item = decided_at_gate!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))

      refute has_element?(view, "#work-item-flow", "On the proposal.")
    end

    test "the notes above the tabs list a note written after Explore's approval",
         %{conn: conn, scope: scope} do
      work_item = decided_at_gate!(scope)

      {:ok, _moved} =
        Stages.move(scope, work_item, @explore, "Check the totals.", expect_stage: @shape)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))

      assert has_element?(view, "#work-item-flow", "Check the totals.")
      refute has_element?(view, "#work-item-flow", "On the proposal.")
    end
  end

  describe "the stage card's link to the questions" do
    test "goes to the frame Open questions of the waiting stage's tab, from any tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope, ["A question of Shape?"])
      to = stage(scope, work_item.number) <> "#work-item-tab-questions-open"

      for address <- [
            stage(scope, work_item.number, @explore),
            stage(scope, work_item.number),
            page(scope, work_item.number, "/questions"),
            page(scope, work_item.number, "/thread")
          ] do
        {:ok, view, _html} = live(conn, address)
        assert has_element?(view, ~s|#work-item-stage-answers[href="#{to}"]|)
      end
    end
  end

  describe "a round at Shape that runs" do
    # Shape's gate again after a round with a comment, which its run left open: c1, listed
    # on Shape's tab.
    defp commented_gate!(scope) do
      work_item = at_gate!(scope)

      {:ok, _work_item} =
        WorkItems.another_round(scope, work_item, attempt(work_item), %{comment: "Shorter."})

      work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
    end

    test "the rail has the line that the run reads the comment", %{conn: conn, scope: scope} do
      work_item = commented_gate!(scope)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, attempt(work_item), %{})
      assert %DispatchRun{state: :waiting, stage_id: @shape} = newest_run(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-review-c1-reading", "is reading this comment.")
    end

    test "an open Reply keeps its draft, with the line that the run started first", %{
      conn: conn,
      scope: scope
    } do
      work_item = commented_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number) <> "?reply=c1")
      assert has_element?(view, "#work-item-review-page-form")

      {:ok, _work_item} = WorkItems.another_round(scope, work_item, attempt(work_item), %{})
      send(view.pid, {:stage_changed, work_item.id})

      assert has_element?(view, "#work-item-review-page-form")
      assert has_element?(view, "#work-item-review-page-error", "started before you sent it")
      refute has_element?(view, "#work-item-review-page-error", "changed")
    end
  end

  describe "a stage passed over whole by a track" do
    # Explore's gate offers Standard and Fast track; Shape runs shape-a-ticket on Standard
    # only.
    defp tracked!(scope) do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore, "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])}

          %{"id" => @shape} = stage ->
            Map.merge(stage, %{
              "sequence" => [%{"workflow" => "shape-a-ticket"}],
              "when" => %{"track" => "standard"}
            })

          %{"id" => @build} = stage ->
            %{
              stage
              | "sequence" => [
                  %{"workflow" => "build-it"},
                  %{"workflow" => "shape-a-ticket", "unless" => %{"track" => "fast-track"}}
                ]
            }

          stage ->
            stage
        end)

      document =
        document
        |> Map.put("stages", stages)
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"}
        ])

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    # The approval and the pass-over it caused, at noon UTC on 14 Nov 2025, a day in the year
    # before the test's now and one that every time zone shows as the same date.
    defp confirmed!(scope, track) do
      tracked!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)

      {_n, _rows} =
        Repo.update_all(from(d in Stages.GateDecision, where: d.work_item_id == ^work_item.id),
          set: [inserted_at: ~U[2025-11-14 12:00:00.000000Z]]
        )

      {_n, _rows} =
        Repo.update_all(from(k in Stages.Skip, where: k.work_item_id == ^work_item.id),
          set: [inserted_at: ~U[2025-11-14 12:00:01.000000Z]]
        )

      reload(work_item)
    end

    defp shown(view),
      do: view |> element("#work-item-tab-passed-over-why") |> render() |> text_of()

    defp text_of(html),
      do: html |> String.replace(~r/<[^>]*>/, "") |> String.replace("&#39;", "'") |> String.trim()

    test "the tab says the stage did not run, and which approval skips it", %{
      conn: conn,
      scope: scope
    } do
      work_item = confirmed!(scope, "fast-track")
      assert %WorkItem{stage_id: stage_id} = work_item
      assert stage_id != @shape

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(view, "#work-item-tab-passed-over-h", "Shape did not run")

      assert view
             |> element("#work-item-tab-passed-over-why")
             |> render() =~
               "You approved Fast track at Explore&#39;s gate on 14 Nov 2025. Fast track skips Shape."
    end

    test "the tab of a stage before the one where the take in started says it was skipped",
         %{conn: conn, scope: scope} do
      tracked!(scope)
      work_item = taken_in_fixture(scope)
      version = Processes.current(scope.workspace)

      {:ok, _started} =
        Repo.transact(fn ->
          :ok = Apiary.MachineTypes.hold()
          Stages.start_at(work_item.id, work_item.take_in, version, @build)
        end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
      assert has_element?(view, "#work-item-tab-passed-over-h", "Shape did not run")
      assert shown(view) == "Skipped"
    end

    # The Executions tab shows the workflows of each stage; on a track, a stage's tab lists
    # no entry the runner passed over outside a run.
    test "on a track, the record of a stage lists no entry the track passed over", %{
      conn: conn,
      scope: scope
    } do
      work_item =
        scope
        |> confirmed!("fast-track")
        |> end_run!(fn run, _registered -> passed!(run) end)

      assert %WorkItem{stage_id: @build} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert has_element?(view, "#work-item-record")
      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      refute render(view) =~ "it does not run on Fast track"
    end

    test "the record of a stage lists no entry a passed first attempt passed over",
         %{conn: conn, scope: scope} do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore, "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])}

          %{"id" => @shape} = stage ->
            Map.put(stage, "when", %{"track" => "standard"})

          %{"id" => @build} = stage ->
            %{
              stage
              | "sequence" => [
                  %{"workflow" => "build-it", "first_attempt" => true, "name" => "Quick fix"},
                  %{"workflow" => "shape-a-ticket"},
                  %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "build-it"}]}}
                ]
            }

          stage ->
            stage
        end)

      document =
        document
        |> Map.put("stages", stages)
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"}
        ])

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(understood_result())

      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item = work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      # The runner recorded both entries a passed first attempt passed over; the record
      # lists neither (the Executions tab shows the stage's workflows).
      assert [_shape, _build] = Stages.skips(reload(work_item))
      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      refute render(view) =~ "passed on its first attempt"
    end

    test "the tab of a stage the work item went through has no such block", %{
      conn: conn,
      scope: scope
    } do
      work_item = confirmed!(scope, "standard")
      assert %WorkItem{stage_id: @shape} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
      refute has_element?(view, "#work-item-tab-passed-over")
    end

    test "a person's move into the stage later removes the block: it runs", %{
      conn: conn,
      scope: scope
    } do
      work_item = confirmed!(scope, "fast-track")

      {:ok, moved} =
        Stages.move(scope, work_item, @shape, nil, expect_stage: reload(work_item).stage_id)

      assert %WorkItem{stage_id: @shape} = moved

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
      refute has_element?(view, "#work-item-tab-passed-over")
    end

    test "another member's approval names the member", %{scope: scope} do
      work_item = confirmed!(scope, "fast-track")
      %{user: other} = Apiary.OrganisationsFixtures.member_fixture(scope, :admin)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), other), stage(scope, work_item.number, @shape))

      assert shown(view) ==
               "#{ApiaryWeb.People.short(scope.user.email)} approved Fast track at Explore's gate on 14 Nov 2025. Fast track skips Shape."
    end

    # Explore's gate offers Fast track first; Build runs on Standard only. A person's move
    # forward past Explore's gate records the first track, and approving Shape then passes
    # Build over. The move and the pass-over are dated as `confirmed!/2` dates them.
    defp moved!(scope) do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore, "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", ["fast-track", "standard"])}

          %{"id" => @shape} = stage ->
            Map.merge(stage, %{"sequence" => [], "outputs" => []})

          %{"id" => @build} = stage ->
            Map.put(stage, "when", %{"track" => "standard"})

          stage ->
            stage
        end)

      document =
        document
        |> Map.put("stages", stages)
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"}
        ])

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)
      {:ok, _approved} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)

      {_n, _rows} =
        Repo.update_all(from(d in Stages.GateDecision, where: d.work_item_id == ^work_item.id),
          set: [inserted_at: ~U[2025-11-14 12:00:00.000000Z]]
        )

      {_n, _rows} =
        Repo.update_all(from(k in Stages.Skip, where: k.work_item_id == ^work_item.id),
          set: [inserted_at: ~U[2025-11-14 12:00:01.000000Z]]
        )

      reload(work_item)
    end

    test "a track that a move recorded reads that the person moved the work item, You", %{
      conn: conn,
      scope: scope
    } do
      work_item = moved!(scope)
      assert [%{kind: :move, track_id: "fast-track"}] = approvals_of(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert shown(view) ==
               "You moved the work item past Explore's gate on 14 Nov 2025, so it runs Fast track. Fast track skips Build."
    end

    test "a track that a move recorded reads the member's name for another reader", %{
      scope: scope
    } do
      work_item = moved!(scope)
      %{user: other} = Apiary.OrganisationsFixtures.member_fixture(scope, :admin)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), other), stage(scope, work_item.number, @build))

      assert shown(view) ==
               "#{ApiaryWeb.People.short(scope.user.email)} moved the work item past Explore's gate on 14 Nov 2025, so it runs Fast track. Fast track skips Build."
    end

    # Explore's gate offers Fast track first, then Standard and Express; Shape runs on
    # Standard only. The work item is on Express, which passed Shape over, escalated in
    # Build, and a switch puts it on Fast track, which passes Shape over too. The decisions
    # are dated before the switch, the switch and the pass-over as `moved!/1` dates them.
    defp switched!(scope) do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore, "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", ["fast-track", "standard", "express"])}

          %{"id" => @shape} = stage ->
            Map.merge(stage, %{
              "sequence" => [],
              "outputs" => [],
              "when" => %{"track" => "standard"}
            })

          %{"id" => @build} = stage ->
            Map.merge(stage, %{"sequence" => [], "outputs" => []})

          stage ->
            stage
        end)

      document =
        document
        |> Map.put("stages", stages)
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast track"},
          %{"id" => "express", "name" => "Express"}
        ])

      {:ok, version} = Processes.save(scope, scope.workspace, document)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "express")
      assert %WorkItem{stage_id: @build} = reload(work_item)

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :escalated)

      Repo.insert!(%Apiary.Stages.Escalation{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: version.id,
        stage_id: @build,
        round: 1,
        cause: :escalate,
        points: [%{"text" => "The change alters the product.", "action" => "run_again"}],
        inserted_at: DateTime.utc_now()
      })

      assert {:ok, _switched} =
               Stages.resolve_escalation(scope, reload(work_item), {:switch, "fast-track"}, nil,
                 expect_stage: @build
               )

      {_n, _rows} =
        Repo.update_all(
          from(d in Stages.GateDecision,
            where: d.work_item_id == ^work_item.id and is_nil(d.escalation_id)
          ),
          set: [inserted_at: ~U[2025-11-13 12:00:00.000000Z]]
        )

      {_n, _rows} =
        Repo.update_all(
          from(d in Stages.GateDecision,
            where: d.work_item_id == ^work_item.id and not is_nil(d.escalation_id)
          ),
          set: [inserted_at: ~U[2025-11-14 12:00:00.000000Z]]
        )

      {_n, _rows} =
        Repo.update_all(from(k in Stages.Skip, where: k.work_item_id == ^work_item.id),
          set: [inserted_at: ~U[2025-11-14 12:00:01.000000Z]]
        )

      reload(work_item)
    end

    test "a track that a switch recorded reads that the person switched the work item, not that they moved it past a gate",
         %{conn: conn, scope: scope} do
      work_item = switched!(scope)
      assert [%{kind: :move, switch: true, track_id: "fast-track"}] = approvals_of(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert shown(view) ==
               "You switched the work item to Fast track on 14 Nov 2025. Fast track skips Shape."

      refute has_element?(view, "#work-item-tab-passed-over-why", "moved the work item past")
    end

    test "a track that a switch recorded reads the member's name for another reader", %{
      scope: scope
    } do
      work_item = switched!(scope)
      %{user: other} = Apiary.OrganisationsFixtures.member_fixture(scope, :admin)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), other), stage(scope, work_item.number, @shape))

      assert shown(view) ==
               "#{ApiaryWeb.People.short(scope.user.email)} switched the work item to Fast track on 14 Nov 2025. Fast track skips Shape."
    end

    defp approvals_of(work_item),
      do: for(%{approved: %{} = a} <- Stages.stage_skips(work_item), do: a)

    test "an approval of a member whose account is gone reads Former member", %{
      conn: conn,
      scope: scope
    } do
      work_item = confirmed!(scope, "fast-track")

      {_n, _rows} =
        Repo.update_all(from(d in Stages.GateDecision, where: d.work_item_id == ^work_item.id),
          set: [user_id: nil]
        )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert shown(view) ==
               "Former member approved Fast track at Explore's gate on 14 Nov 2025. Fast track skips Shape."
    end

    test "with no approval to name, the line gives the condition that held the stage back",
         %{conn: conn, scope: scope} do
      work_item = confirmed!(scope, "fast-track")

      {_n, _rows} =
        Repo.delete_all(from(d in Stages.GateDecision, where: d.work_item_id == ^work_item.id))

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
      assert shown(view) == "Shape runs on Standard only."

      reason = fn set ->
        {1, _rows} =
          Repo.update_all(from(k in Stages.Skip, where: k.work_item_id == ^work_item.id),
            set: set
          )

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))
        shown(view)
      end

      assert reason.(negated: true, track: "fast-track") == "Shape does not run on Fast track."

      assert reason.(negated: false, track: nil, input: "test-features") ==
               "Shape runs only while the work item has test features, and it has none."

      assert reason.(negated: true) ==
               "Shape does not run while the work item has test features."
    end
  end

  describe "an approval with a track" do
    test "the gate takes the track through the page's action, and says what a refusal needs" do
      flow = %{stage: %{name: "Shape"}}

      assert ApiaryWeb.WorkItemLive.Show.refused({:track_not_offered, "express"}, flow) ==
               "Choose a track that the gate of Shape offers. It does not offer express."
    end

    test "a track that skips a stage the work item went through is refused with that stage" do
      flow = %{stage: %{name: "Explore"}}

      assert ApiaryWeb.WorkItemLive.Show.refused(
               {:track_skips_entered, "Fast track", "Shape"},
               flow
             ) ==
               "Choose another track. Fast track skips Shape, which this work item already went through."
    end

    test "an approval refused for the artifact store says to try again" do
      flow = %{stage: %{name: "Shape"}}

      assert ApiaryWeb.WorkItemLive.Show.refused(:store_unavailable, flow) ==
               "Try again in a minute. The artifact store cannot be reached."
    end

    test "a track the gate does not offer is refused through decide/4", %{scope: scope} do
      work_item = at_gate!(scope)
      page = ApiaryWeb.WorkItemLive.Workflow.page(scope, work_item)

      assert ApiaryWeb.WorkItemLive.Workflow.decide(
               scope,
               work_item,
               page,
               {:approve, nil, "express"}
             ) ==
               {:error, {:track_not_offered, "express"}}
    end
  end

  describe "an output on two stages" do
    defp two_stages!(scope) do
      process!(scope, %{}, %{
        "sequence" => [%{"workflow" => "build-it"}],
        "outputs" => [%{"type" => "spec", "required" => false}],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      })

      work_item = at_gate!(scope)
      page = ApiaryWeb.WorkItemLive.Workflow.page(scope, work_item)

      {:ok, _approved} =
        ApiaryWeb.WorkItemLive.Workflow.decide(scope, work_item, page, {:approve, nil})

      assert %DispatchRun{stage_id: @build} = newest_run(work_item)
      reload(work_item)
    end

    test "Build's tab has no frame of Shape's spec", %{conn: conn, scope: scope} do
      work_item = two_stages!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))
      refute has_element?(view, "#work-item-tab-output-spec")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert has_element?(view, "#work-item-tab-output-spec")
    end

    test "a comment on Shape's spec is on Shape's tab, not Build's" do
      stages = [
        %{id: "st_e", name: "Explore", outputs: ["proposal"]},
        %{id: "st_s", name: "Shape", outputs: ["spec"]},
        %{id: "st_b", name: "Build", outputs: ["spec"]}
      ]

      flow = %{
        explore_id: "st_e",
        at_explore: false,
        stage: Enum.at(stages, 2),
        stages: stages,
        index: [],
        tabs: for(%{id: id, name: name} <- stages, do: %{key: id, name: name})
      }

      read = %{
        item: %{run: nil},
        earlier_runs: [],
        earlier_take_ins: [],
        questions: [],
        questions_version: nil,
        review_comments: [%{id: "c1", artifact: "spec", version: 1, run: nil, state: :open}],
        artifacts: [%{type: "spec", name: "main", versions: [%{number: 1, stage_id: "st_s"}]}]
      }

      assert [%{id: "c1"}] =
               ApiaryWeb.WorkItemLive.StageTab.view("st_s", flow, read).review_comments

      assert [] = ApiaryWeb.WorkItemLive.StageTab.view("st_b", flow, read).review_comments
      assert [] = ApiaryWeb.WorkItemLive.StageTab.view(:thread, flow, read).review_comments
    end
  end

  describe "a gate after a move back" do
    test "Shape's tab and gate show the spec that a person's approval at Build listed",
         %{conn: conn, scope: scope} do
      # Shape's run pushes spec 1, and a person approves it.
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      # At Build, a run changes the spec to version 2, and Build's approval lists it.
      {at_build, _version} = change_at_build!(scope, at_build, "spec", "## Spec two")
      {:ok, at_verify} = Stages.approve(scope, at_build, nil, expect_stage: @build)
      [spec] = for a <- Artifacts.list(at_verify), a.type == "spec", do: a
      assert [%{number: 2} = two, %{number: 1}] = spec.versions

      assert two.public_id in Enum.find(gate_approvals(at_verify), &(&1.stage_id == @build)).versions

      # A person moves the work item back to Shape; its run pushes no spec.
      {:ok, moved} = Stages.move(scope, at_verify, @shape, nil, expect_stage: at_verify.stage_id)
      work_item = moved |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
      assert %WorkItem{stage_id: @shape} = work_item

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert [%{type: "spec", version: 2, open: true} | _rest] =
               :sys.get_state(view.pid).socket.assigns.frames

      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      assert html =~ "Spec two"
      refute html =~ "Spec one"
    end

    test "Shape's tab and gate show a spec that a run changed at Build, which no approval " <>
           "lists yet",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, _version} = change_at_build!(scope, at_build, "spec", "## Spec two")

      # A person moves the work item back to Shape; its run pushes no spec.
      {:ok, moved} = Stages.move(scope, at_build, @shape, nil, expect_stage: @build)
      work_item = moved |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
      assert %WorkItem{stage_id: @shape} = work_item

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert [%{type: "spec", version: 2, open: true} | _rest] =
               :sys.get_state(view.pid).socket.assigns.frames

      assert html =~ "Spec two"
      refute html =~ "Spec one"
    end

    defp gate_approvals(work_item) do
      Repo.all(
        from d in Apiary.Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :approve
      )
    end
  end

  describe "every version an approval records has a frame" do
    # The public ids of the versions whose frames the page draws on the tab.
    defp drawn(view, work_item) do
      frames = :sys.get_state(view.pid).socket.assigns.frames

      for artifact <- Artifacts.list(work_item),
          version <- artifact.versions,
          frame <- frames,
          frame.type == artifact.type and Map.get(frame, :name, "main") == artifact.name and
            frame.version == version.number,
          do: version.public_id
    end

    # The versions that the newest approval of `stage_id` records.
    defp recorded(work_item, stage_id) do
      Repo.all(
        from d in Apiary.Stages.GateDecision,
          where:
            d.work_item_id == ^work_item.id and d.kind == :approve and d.stage_id == ^stage_id,
          order_by: [desc: d.inserted_at],
          limit: 1,
          select: d.versions
      )
      |> List.first()
    end

    # The tab of `stage_id` drawn, then its gate approved: the versions the approval
    # records, and those the page drew.
    defp approved_and_drawn(conn, scope, work_item, stage_id) do
      {:ok, view, html} = live(conn, stage(scope, work_item.number, stage_id))
      drawn = drawn(view, work_item)
      {:ok, _approved} = Stages.approve(scope, reload(work_item), nil, expect_stage: stage_id)
      {recorded(work_item, stage_id), drawn, view, html}
    end

    test "a run's version", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      {recorded, drawn, _view, _html} = approved_and_drawn(conn, scope, work_item, @shape)

      assert length(recorded) == 2
      assert recorded -- drawn == []
    end

    test "two names of one type, main and other: a frame and a gate row for each, and the " <>
           "approval records both",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")
          push!(run, work_item, "test-features", "## The main features")
          push!(run, work_item, "test-features", "## The other features", "other")
          passed!(run)
        end)
        |> reload()

      features =
        for %{type: "test-features"} = artifact <- Artifacts.list(work_item),
            into: %{},
            do: {artifact.name, hd(artifact.versions).public_id}

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-test-features-h", "Test features")

      assert has_element?(
               view,
               "#work-item-tab-output-test-features--other---h",
               "Test features · other"
             )

      assert has_element?(view, "#work-item-stage-gate-output-test-features", "test features v1")

      assert has_element?(
               view,
               "#work-item-stage-gate-output-test-features--other--",
               "test features other v1"
             )

      {recorded, drawn, _view, _html} = approved_and_drawn(conn, scope, work_item, @shape)

      assert features["main"] in recorded and features["other"] in recorded
      assert length(recorded) == 3
      assert Enum.sort(recorded) == Enum.sort(drawn)
    end

    test "a version that only an earlier take in made", %{conn: conn, scope: scope} do
      process!(scope, %{"outputs" => [%{"type" => "spec", "required" => false}]})
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "spec", "## Spec of the first take in")
        passed!(run)
      end)

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      {:ok, _again} = WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)

      work_item =
        work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end) |> reload()

      assert %WorkItem{take_in: 2, stage_id: @shape} = work_item

      {recorded, drawn, _view, html} = approved_and_drawn(conn, scope, work_item, @shape)

      assert [_one] = recorded
      assert recorded -- drawn == []
      assert html =~ "Spec of the first take in"
    end

    test "a change that a person's approval lists", %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, _version} = change_at_build!(scope, at_build, "spec", "## Spec two")
      {:ok, at_verify} = Stages.approve(scope, at_build, nil, expect_stage: @build)

      {:ok, moved} = Stages.move(scope, at_verify, @shape, nil, expect_stage: at_verify.stage_id)
      work_item = moved |> end_run!(fn run, _registered -> passed!(run) end) |> reload()

      [spec] = for a <- Artifacts.list(work_item), a.type == "spec", do: a
      spec_two = Enum.find(spec.versions, &(&1.number == 2)).public_id
      {recorded, drawn, _view, _html} = approved_and_drawn(conn, scope, work_item, @shape)

      assert spec_two in recorded
      assert recorded -- drawn == []
    end

    test "a change that no approval lists yet, at a stage with no outputs",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, _version} = change_at_build!(scope, at_build, "spec", "## Spec two")

      {:ok, view, _html} = live(conn, stage(scope, at_build.number, @build))
      assert has_element?(view, "#work-item-tab-output-spec", "Version 2")

      {recorded, drawn, _view, html} = approved_and_drawn(conn, scope, at_build, @build)

      assert [_spec_two] = recorded
      assert recorded -- drawn == []
      assert html =~ "Spec two"
    end

    test "a past stage's tab frames what its approval recorded", %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, _version} = change_at_build!(scope, at_build, "spec", "## Spec two")
      {:ok, moved_on} = Stages.approve(scope, at_build, nil, expect_stage: @build)

      assert moved_on.stage_id != @build
      assert [spec_two] = recorded(work_item, @build)

      {:ok, view, html} = live(conn, stage(scope, work_item.number, @build))

      assert spec_two in drawn(view, work_item)
      assert has_element?(view, "#work-item-tab-output-spec", "Version 2")
      assert html =~ "Spec two"
    end

    # The gate card's line of `type` links to the page of `version`, as the Artifacts list
    # at the foot of the Ticket tab does.
    # Whether the gate card's row of `key`, the row's `StageComponents.frame_key/1`, links
    # to `version`.
    defp gate_link?(view, scope, work_item, key, version) do
      path = ApiaryWeb.ArtifactComponents.version_path(scope, work_item.number, version)
      has_element?(view, ~s(#work-item-stage-gate-output-#{key} a[href="#{path}"]))
    end

    test "the gate card links a run's version at a stage with a workflow",
         %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      [spec] = for a <- Artifacts.list(work_item), a.type == "spec", do: a

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert gate_link?(view, scope, work_item, "spec", hd(spec.versions).public_id)
    end

    test "after a move back to Shape, the gate card links the version a later approval " <>
           "listed, not Shape's newest",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, spec_two} = change_at_build!(scope, at_build, "spec", "## Spec two")
      {:ok, at_verify} = Stages.approve(scope, at_build, nil, expect_stage: @build)

      {:ok, moved} = Stages.move(scope, at_verify, @shape, nil, expect_stage: at_verify.stage_id)
      work_item = moved |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item

      [spec] = for a <- Artifacts.list(work_item), a.type == "spec", do: a
      assert Enum.find(spec.versions, &(&1.stage_id == @shape)).number == 1

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-gate-output-spec a", "spec v2")
      assert gate_link?(view, scope, work_item, "spec", spec_two.public_id)
    end

    test "the gate card links an output whose only artifact is not named main",
         %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, _registered ->
          push!(run, work_item, "spec", "## The spec text")
          push!(run, work_item, "test-features", "## Another", "other")
          passed!(run)
        end)
        |> reload()

      [other] = for a <- Artifacts.list(work_item), a.type == "test-features", do: a
      assert other.name == "other"

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert gate_link?(
               view,
               scope,
               work_item,
               "test-features--other--",
               hd(other.versions).public_id
             )
    end

    test "the gate card lists a version the approval records that no output line shows",
         %{conn: conn, scope: scope} do
      # Verify runs no workflow, has no outputs, and a member approves its gate. Build's
      # gate `none` lists no version with a `decision`, so Verify's approval lists Build's
      # change to the spec.
      verify = "st_m1mqbeywdg"

      version =
        process!(scope, %{}, %{
          "sequence" => [%{"workflow" => "build-it"}],
          "gate" => %{"kind" => "none"}
        })

      assert %{"outputs" => [], "gate" => %{"kind" => "person"}} =
               stage = Enum.find(version.document["stages"], &(&1["id"] == verify))

      assert Map.get(stage, "sequence", []) == []

      work_item = at_gate!(scope, "## Spec one")
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      # Build's first run escalates; a person runs another round with a note, and the
      # next run changes the spec with that note as its decision.
      at_build =
        at_build
        |> end_run!(fn run, _registered ->
          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload(at_build),
              "verdict",
              %{
                "verdict" => "escalate",
                "points" => [%{"text" => "Ask.", "action" => "run_again"}]
              },
              stage_id: run.stage_id
            )
        end)
        |> reload()

      assert at_build.stage_state == :escalated

      {:ok, _round} =
        Stages.resolve_escalation(scope, at_build, :another_round, "Change the spec.",
          expect_stage: @build
        )

      note =
        Repo.one(
          from e in Stages.Escalation,
            where: e.work_item_id == ^at_build.id,
            order_by: [desc: e.inserted_at],
            limit: 1,
            select: e.public_id
        )

      parent = self()

      at_verify =
        at_build
        |> reload()
        |> end_run!(fn run, _registered ->
          {:ok, version} =
            Artifacts.push(
              {:run, run},
              reload(at_build),
              "spec",
              [%{filename: "spec.md", content_type: "text/markdown", binary: "## Spec two"}],
              stage_id: run.stage_id,
              decision: note
            )

          send(parent, {:changed, version})
          passed!(run)
        end)
        |> reload()

      assert_received {:changed, spec_two}
      assert %WorkItem{stage_id: ^verify, stage_state: :at_gate} = at_verify

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      line = "#work-item-stage-gate-recorded-spec"

      path =
        ApiaryWeb.ArtifactComponents.version_path(scope, work_item.number, spec_two.public_id)

      assert has_element?(view, ~s(#{line} a[href="#{path}"]), "spec v2")
      refute has_element?(view, "#work-item-stage-gate-recorded li:not(#{line})")

      {:ok, _approved} = Stages.approve(scope, reload(work_item), nil, expect_stage: verify)
      assert spec_two.public_id in recorded(work_item, verify)
    end

    test "a gate with no change lists no other version", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-gate-outputs")
      refute has_element?(view, "#work-item-stage-gate-recorded")
    end

    test "after a move back, Shape's gate frames a run's change at Build, which its " <>
           "approval records",
         %{conn: conn, scope: scope} do
      process!(scope, %{}, %{"sequence" => [%{"workflow" => "build-it"}]})
      work_item = at_gate!(scope)
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      {at_build, walkthrough} = change_at_build!(scope, at_build, "walkthrough", "## Walkthrough")

      {:ok, moved} = Stages.move(scope, at_build, @shape, nil, expect_stage: @build)
      work_item = moved |> end_run!(fn run, _registered -> passed!(run) end) |> reload()
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-walkthrough", "Version 1")

      # No person's approval lists the change yet, so its caption has the mark after the
      # version, and no other words.
      assert has_element?(
               view,
               "#work-item-tab-output-walkthrough-changed.text-warning",
               "Changed on your request"
             )

      assert has_element?(
               view,
               "#work-item-tab-output-walkthrough-s .q-xp-cap",
               ~r/\A\s*Version 1\s+·\s+Changed on your request\s*\z/
             )

      {:ok, _approved} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert walkthrough.public_id in recorded(work_item, @shape)
    end
  end

  describe "a stage with a workflow and no outputs" do
    test "its run reads the ticket and the stage's inputs", %{conn: conn, scope: scope} do
      process!(scope, %{"outputs" => []})
      work_item = at_shape!(scope)

      {:ok, _view, html} = live(conn, stage(scope, work_item.number))

      assert html =~
               "starts when a machine is free. The agent reads the ticket and the stage&#39;s inputs.</p>"

      running!(work_item)
      {:ok, _view, html} = live(conn, stage(scope, work_item.number))

      assert html =~ "reads the ticket and the stage&#39;s inputs.</p>"
      refute html =~ "then writes"
    end
  end

  describe "a member's moves at a later stage" do
    # Explore's run decided q1 and wrote the proposal, with c1 open on the proposal,
    # confirmed; Shape's run wrote spec and asked q2, so Shape waits for answers.
    defp shape_waiting!(scope) do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          push_decided!(run, registered, [decision("Which store keeps the baskets?")])
        end)

      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 1, "On the proposal.")
      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)
      work_item = reload(work_item)

      work_item
      |> end_run!(fn run, registered ->
        push!(run, work_item, "spec", "## The spec text")
        push_result!(run, registered, questions_result(["Which basket?"]))
      end)
      |> reload()
    end

    defp question(work_item, id) do
      {_version, document} = Apiary.Explore.Questions.newest(reload(work_item))
      Enum.find(document["questions"], &(&1["id"] == id))
    end

    test "at Shape's questions: an answer to Explore's decided question is refused", %{
      scope: scope
    } do
      work_item = shape_waiting!(scope)
      before = attempt(work_item)

      assert {:error, {:invalid, %{"q1" => _not_open}}} =
               WorkItems.answer(scope, work_item, before, [
                 %{"id" => "q1", "option" => "Postgres"}
               ])

      assert %{"state" => "decided", "decision" => %{"option" => "Redis"}} =
               question(work_item, "q1")

      assert attempt(work_item) == before

      assert {:ok, _work_item} =
               WorkItems.answer(scope, work_item, before, [
                 %{"id" => "q2", "option" => nil, "note" => "The cart."}
               ])

      assert %{"state" => "answered"} = question(work_item, "q2")
      assert %DispatchRun{state: :waiting, stage_id: @shape} = newest_run(work_item)
    end

    test "at Shape's questions: answers by position leave Explore's open question out", %{
      scope: scope
    } do
      # Explore's run asked q1, and a member moved the work item on to Shape with q1 open;
      # Shape's run asked q2.
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(questions_result(["Which store?"]))

      {:ok, _moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)
      work_item = reload(work_item)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_result!(run, registered, questions_result(["Which basket?"]))
        end)
        |> reload()

      assert {:ok, _work_item} =
               WorkItems.answer(scope, work_item, attempt(work_item), %{"1" => "The cart."})

      assert %{"state" => "answered"} = question(work_item, "q2")
      assert %{"state" => "open"} = question(work_item, "q1")
    end

    test "at Shape's questions: a reply to a comment of Explore's is not found", %{
      scope: scope
    } do
      # c1 on the round of Explore's first run, c2 on the proposal of its second.
      work_item = proposed!(scope)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{comment: "Shorter."})
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 2, "On the proposal.")
      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 2)
      work_item = reload(work_item)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_result!(run, registered, questions_result(["Which basket?"]))
        end)
        |> reload()

      assert work_item.stage_state == :waiting_answers

      for id <- ["c1", "c2"] do
        assert {:error, :not_found} =
                 WorkItems.reply(scope, work_item, attempt(work_item), id, "Reopen it.")

        assert (comment_entry(work_item, id)["replies"] || []) == []
      end
    end

    test "a reply to a round comment of an earlier take in is not found", %{scope: scope} do
      ticket = Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{comment: "Shorter."})
      work_item = work_item |> reload() |> end_run!(understood_result())

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      work_item = work_item |> reload() |> end_run!(understood_result()) |> reload()
      assert work_item.take_in == 2

      assert {:error, :not_found} = WorkItems.reply(scope, work_item, 1, "c1", "Shorter still.")
      assert (comment_entry(work_item, "c1")["replies"] || []) == []
    end

    test "at Explore: the round carries the open comments on the proposal only", %{
      scope: scope
    } do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          push_decided!(run, registered, [decision("Which store keeps the baskets?")])
        end)
        |> reload()

      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 1, "On the proposal.")
      work_item = reload(work_item)
      "c2" = comment_on!(scope, work_item, "questions", 1, "On the questions.")

      assert {:ok, _work_item} = WorkItems.another_round(scope, work_item, 1, %{})
      assert round_comments(work_item) == ["c1"]
    end
  end

  describe "a proposal waiting at Confirm after a gate none" do
    # Explore's gate is none, so the work item passes on to Shape, whose `changes` apply,
    # while Explore's proposal waits at Confirm.
    defp passed_on!(scope, changes) do
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore} = stage -> Map.put(stage, "gate", %{"kind" => "none"})
          %{"id" => @shape} = stage -> Map.merge(stage, changes)
          stage -> stage
        end)

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      work_item = proposed!(scope) |> reload()
      assert work_item.stage_id == @shape
      work_item
    end

    test "Run another round from the proposal starts no round of Shape while Shape waits for its inputs",
         %{conn: conn, scope: scope} do
      work_item =
        passed_on!(scope, %{"inputs" => [%{"type" => "mockup", "required" => true}]})

      assert work_item.stage_state == :waiting_inputs
      assert %{status: :confirm} = WorkItems.explore(scope, work_item)
      before = attempt(work_item)

      assert WorkItems.another_round(scope, work_item, before, %{comment: "Shorter."}) ==
               {:error, :not_waiting}

      assert attempt(work_item) == before
      assert reload(work_item).stage_state == :waiting_inputs

      # Explore's tab offers Run another round on the proposal; the send starts nothing
      # and shows that the work item changed, as Approve there is refused.
      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))
      gate = "#work-item-explore-gate"

      view
      |> element(gate)
      |> render_submit(%{"number" => "#{work_item.number}", "comment" => "Shorter."})

      confirm_spend(view)
      assert render(view) =~ "The work item changed after the page showed it"
      assert attempt(work_item) == before
    end

    test "a reply to a comment on the proposal is kept", %{scope: scope} do
      work_item = passed_on!(scope, %{"sequence" => []})
      {:ok, _commented} = WorkItems.review_comment(scope, work_item, 1, "On the proposal.")

      assert {:ok, _work_item} = WorkItems.reply(scope, reload(work_item), 1, "c1", "Shorter.")
      assert %{"replies" => [%{"text" => "Shorter."}]} = comment_entry(work_item, "c1")
    end
  end

  describe "Explore's tab at a later stage" do
    test "lists Explore's comments with no Reply", %{conn: conn, scope: scope} do
      work_item = shape_waiting!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))

      assert has_element?(view, "#work-item-review", "On the proposal.")
      refute has_element?(view, "#work-item-review [id$='-reply']")
    end

    test "a Reply address opens no form page and goes back to the tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = shape_waiting!(scope)
      tab = stage(scope, work_item.number, @explore)

      assert {:error, {:live_redirect, %{to: ^tab}}} = live(conn, tab <> "?reply=c1")
    end
  end

  describe "a reply at Shape's gate" do
    test "is kept, and the page goes back to Shape's tab", %{conn: conn, scope: scope} do
      work_item = commented_gate!(scope)
      tab = stage(scope, work_item.number)
      {:ok, view, _html} = live(conn, tab <> "?reply=c1")

      view
      |> element("#work-item-review-page-form")
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "comment" => "c1",
        "text" => "Shorter still."
      })

      assert_patch(view, tab)
      assert %{"replies" => [%{"text" => "Shorter still."}]} = comment_entry(work_item, "c1")
    end

    test "a reader who loses the right goes back to Shape's tab, with no line", %{
      conn: conn,
      scope: scope
    } do
      work_item = commented_gate!(scope)
      tab = stage(scope, work_item.number)
      {:ok, view, _html} = live(conn, tab <> "?reply=c1")
      assert has_element?(view, "#work-item-review-page-form")

      # A new process version lists another member as Shape's approver.
      listed = Apiary.OrganisationsFixtures.member_fixture(scope, :member)

      process!(scope, %{
        "gate" => %{"kind" => "person", "approvers" => %{"members" => [listed.user.id]}}
      })

      send(view.pid, {:work_items_changed, [work_item.public_id]})

      assert_patch(view, tab)
      refute has_element?(view, "#work-item-review-page-form")
      refute has_element?(view, "#work-item-review-page-error")
    end
  end

  describe "the Thread at a later stage" do
    test "a Shape run has Shape's name, and its outputs are its result", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)
      shape = attempt(work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/thread"))
      thread = "#work-item-thread"

      assert has_element?(view, thread, "Shape started in attempt #{shape}")
      refute has_element?(view, thread, "Explore started again")
      refute has_element?(view, thread, "ended without a result")
    end

    test "a round comment and the round it starts", %{conn: conn, scope: scope} do
      work_item = at_gate!(scope)
      shape = attempt(work_item)
      {:ok, _work_item} = WorkItems.another_round(scope, work_item, shape, %{comment: "Shorter."})
      work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/thread"))
      thread = "#work-item-thread"

      assert has_element?(view, thread, "You wrote a comment on attempt #{shape}")
      refute has_element?(view, thread, "on the proposal")

      assert has_element?(
               view,
               thread,
               "Shape started again, with the comments, in attempt #{shape + 1}"
             )
    end

    test "a Shape run's questions", %{conn: conn, scope: scope} do
      work_item = waiting!(scope, ["Which basket?", "Which sale?"])

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/thread"))

      assert has_element?(view, "#work-item-thread", "Shape wrote 2 questions")
      refute has_element?(view, "#work-item-thread", "ended without a result")
    end
  end

  describe "the address's query" do
    test "a list for a reply on /explore patches with no query", %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore?reply[]=x"))

      assert address(view) == {:stage, :explore}
      refute has_element?(view, "#work-item-review-page")
    end
  end

  describe "the screens of a track" do
    @verify "st_m1mqbeywdg"

    # Explore's gate offers Standard and Fast track. Shape runs on Standard only. Build's
    # first entry is the Fast track's, a first attempt; its other entries and its loop run on
    # Standard only, and its gate needs no member. Verify's workflow runs on Standard only,
    # and a person approves its gate.
    defp screens!(scope, build \\ nil, report \\ "test-features") do
      document = Processes.default_document("software")

      :ok =
        Processes.record_declared(
          scope.workspace,
          Processes.qory_workflows(Apiary.Stacks.Sources.chosen(scope.workspace)) ++
            ~w(shape-a-ticket build-it review-it)
        )

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @explore, "gate" => gate} = stage ->
            %{stage | "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])}

          %{"id" => @shape} = stage ->
            Map.merge(stage, %{
              "sequence" => [%{"workflow" => "shape-a-ticket"}],
              "when" => %{"track" => "standard"}
            })

          %{"id" => @build} = stage ->
            Map.merge(stage, %{
              "sequence" =>
                build ||
                  [
                    %{
                      "workflow" => "build-it",
                      "name" => "Fast track implementation",
                      "first_attempt" => true,
                      "when" => %{"track" => "fast-track"}
                    },
                    %{"workflow" => "shape-a-ticket", "unless" => %{"track" => "fast-track"}},
                    %{
                      "loop" => %{"rounds" => 3, "body" => [%{"workflow" => "review-it"}]},
                      "unless" => %{"track" => "fast-track"}
                    }
                  ],
              "outputs" => [%{"type" => report, "required" => false}],
              "gate" => %{"kind" => "none"}
            })

          %{"id" => @verify} = stage ->
            Map.merge(stage, %{
              "inputs" => [%{"type" => report, "required" => false}],
              "sequence" => [
                %{"workflow" => "shape-a-ticket", "unless" => %{"track" => "fast-track"}}
              ],
              "outputs" => [],
              "gate" => %{"kind" => "person", "approvers" => "members"}
            })

          stage ->
            stage
        end)

      document =
        document
        |> Map.put("stages", stages)
        |> Map.put("tracks", [
          %{"id" => "standard", "name" => "Standard", "description" => "Shape writes a spec."},
          %{
            "id" => "fast-track",
            "name" => "Fast track",
            "description" => "One session.",
            "hint" => "For a small change with no spec."
          }
        ])

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    # The end of Explore's run: a proposal, and a verdict that proposes `track`.
    defp proposing(track, reason \\ "A small change.") do
      fn run, registered ->
        push_result!(run, registered, understood_result())
        proposal = %{"id" => track, "reason" => reason}

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => "passed", "track" => proposal},
            stage_id: run.stage_id
          )
      end
    end

    defp at_explore_gate!(scope, proposed \\ "fast-track") do
      screens!(scope)
      scope |> taken_in_fixture() |> end_run!(proposing(proposed))
    end

    # Explore's gate approved with the track `track`, and Build's first attempt run passed,
    # with test-features written. Verify's gate waits, and Verify started no run.
    defp at_verify_gate!(scope, track \\ "fast-track") do
      work_item = at_explore_gate!(scope)
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)

      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "test-features", "## The report text")
        passed!(run)
      end)
      |> reload()
    end

    # The reader changes the radios to `track`: they are in the step card, and fields of the
    # gate's form, whose form data takes only a track that a radio offers.
    defp pick(view, track) do
      view
      |> form("#work-item-explore-gate", %{"track" => track})
      |> render_change(%{"_target" => ["track"]})
    end

    defp track_draft(view), do: :sys.get_state(view.pid).socket.assigns.track

    defp track_decisions(work_item) do
      Repo.all(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :approve,
          order_by: d.inserted_at,
          select: {d.stage_id, d.track}
      )
    end

    test "Explore's gate lists the tracks with their descriptions, the proposed one selected, and the step card has Approve",
         %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      # The radios sit in the step card, right above Approve, as fields of the gate's form;
      # under the proposal, the comment is right above Run another round.
      assert has_element?(view, "#work-item-step #work-item-step-track + .q-wi-acts")
      refute has_element?(view, "form#work-item-explore-gate[hidden]")

      assert has_element?(
               view,
               "#work-item-step-track input[type=radio][name=track][form=work-item-explore-gate]"
             )

      refute has_element?(view, "#work-item-explore-gate input[name=track]")

      assert has_element?(
               view,
               "#work-item-explore-gate .q-xp-comment + .q-xp-form-foot #work-item-explore-gate-send"
             )

      assert has_element?(
               view,
               "#work-item-step-track legend",
               "Track to run after you approve"
             )

      assert has_element?(view, "#work-item-step-track-standard", "Standard")
      assert has_element?(view, "#work-item-step-track-standard", "Shape writes a spec.")
      assert has_element?(view, "#work-item-step-track-fast-track", "One session.")

      assert has_element?(
               view,
               "#work-item-step-track-fast-track-proposed",
               "Proposed by Explore"
             )

      refute has_element?(view, "#work-item-step-track-standard-proposed")

      assert has_element?(
               view,
               "#work-item-step-track-fast-track input[type=radio][checked]"
             )

      refute has_element?(view, "#work-item-step-track-standard input[checked]")

      assert has_element?(
               view,
               "#work-item-step-line",
               "Pick a track and approve the proposal, or add a comment and click Ask for a new proposal."
             )

      # On Explore's tab the tracks are on the page, the proposed one selected: Approve is
      # enabled and records it.
      assert has_element?(view, "#work-item-step #work-item-step-go:not([disabled])", "Approve")
      refute has_element?(view, "#work-item-explore-gate-go")
    end

    test "on another tab, Approve waits for a pick on Explore's tab, and records that pick", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      # The radios are on Explore's tab only, where the gate's form is.
      refute has_element?(view, "#work-item-step-track")

      assert has_element?(
               view,
               "#work-item-step-go[disabled][aria-describedby=work-item-step-line]",
               "Approve"
             )

      assert has_element?(
               view,
               "#work-item-step-line",
               "Pick a track and approve the proposal, or add a comment and click Ask for a new proposal."
             )

      # A click that reaches the page anyway opens no dialog and records nothing.
      render_click(view, "confirm", %{"number" => "#{work_item.number}"})
      refute has_element?(view, "#spend-dialog")
      assert track_decisions(work_item) == []

      render_patch(view, page(scope, work_item.number, "/explore"))
      assert has_element?(view, "#work-item-step-go:not([disabled])")
      pick(view, "standard")

      render_patch(view, page(scope, work_item.number, "/ticket"))
      assert has_element?(view, "#work-item-step-go:not([disabled])")
      view |> element("#work-item-step-go") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "standard"}]
    end

    test "the proposed track's badge has the reason the run gave behind its hint, and no other track has one",
         %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)

      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(
               view,
               "#work-item-step-track-fast-track-proposed .badge button#work-item-step-track-fast-track-reason[type=button][aria-label='A small change.']"
             )

      assert has_element?(
               view,
               "#work-item-step-track-fast-track-proposed .tooltip[data-tip='A small change.']"
             )

      refute has_element?(view, "#work-item-step-track-standard-reason")
      refute html =~ "reason:"
    end

    test "a track's hint is behind an icon beside its name; a track with no hint has none", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(
               view,
               "#work-item-step-track-fast-track .tooltip[data-tip='For a small change with no spec.'] button#work-item-step-track-fast-track-hint[aria-label='For a small change with no spec.']"
             )

      refute has_element?(view, "#work-item-step-track-standard-hint")
      refute has_element?(view, "#work-item-step-track-standard .tooltip")
    end

    test "the proposal names a target by its name, never by its id", %{
      conn: conn,
      scope: scope
    } do
      screens!(scope)

      target =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "github.com",
          path: "example/shop"
        })

      id = target.public_id
      message = "## Where\n\nDestination: `#{id}`\n\n- `#{id}: messages/en.json`\n"

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result(%{"message" => message}))
        end)

      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      refute html =~ id
      assert has_element?(view, "code .q-tname[title='github.com/example/shop']", "example/shop")

      assert render(view) =~
               ~r{<code><span[^>]* class="q-tname ?"[^>]*>example/shop</span>: messages/en.json</code>}
    end

    test "a question's context names a target by its name", %{
      conn: conn,
      scope: scope
    } do
      screens!(scope)

      target =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "github.com",
          path: "example/shop"
        })

      id = target.public_id

      question = %{
        "question" => "Change the label's colour?",
        "context" => "The label is in `#{id}: assets/basket.css`.",
        "options" => []
      }

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result([question]))
        end)

      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      refute html =~ id
      assert has_element?(view, "code .q-tname", "example/shop")
    end

    test "a blank reason shows no line of reason", %{conn: conn, scope: scope} do
      screens!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track", "   "))

      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-step-track-fast-track-proposed")
      refute has_element?(view, "#work-item-step-track-fast-track-reason")
      refute html =~ "reason:"
    end

    test "the gate's first track is selected when no run proposed one", %{
      conn: conn,
      scope: scope
    } do
      screens!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-step-track-standard input[checked]")
      refute has_element?(view, "#work-item-step-track-fast-track-proposed")
    end

    test "the track that the member picks is the one the approval records", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      pick(view, "standard")

      assert has_element?(view, "#work-item-step-track-standard input[checked]")
      refute has_element?(view, "#work-item-step-go[phx-value-track]")

      view |> element("#work-item-step-go") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "standard"}]
      assert Stages.track(reload(work_item)) == "standard"
      assert track_draft(view) == nil
    end

    # Explore proposed Fast track, which passes Shape over; the member picks Standard, on
    # which Shape runs.
    test "the dialog of Approve names the run on the track that the member picks", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      pick(view, "standard")
      view |> element("#work-item-step-go") |> render_click()

      assert has_element?(view, "#spend-dialog-line", "Starts Shape on ")
      view |> form("#spend-dialog-form") |> render_submit()

      assert %{workflow: "shape-a-ticket", stage_id: @shape} = newest_run(work_item)
    end

    test "a reader who may only confirm picks a track on the step card, and Approve records it",
         %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)
      :ok = Apiary.Edition.put_test_stub(ApiaryWeb.WorkItemLive.StageTabTest.ConfirmOnly)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      # The gate's form has nothing to show, so it is hidden; the radios still belong to it.
      assert has_element?(view, "form#work-item-explore-gate[hidden]")
      refute has_element?(view, "#work-item-explore-gate-send")
      refute has_element?(view, "#work-item-explore-gate-comment")

      pick(view, "standard")
      assert has_element?(view, "#work-item-step-track-standard input[checked]")

      view |> element("#work-item-step-go") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "standard"}]
    end

    test "an Approve click that carries an older value records the track the page shows", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      pick(view, "standard")

      view |> element("#work-item-step-go") |> render_click(%{"track" => "fast-track"})
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "standard"}]
    end

    test "a forged click with a track the gate does not offer records no such track", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      view |> element("#work-item-step-go") |> render_click(%{"track" => "bogus"})
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "fast-track"}]
      assert Process.alive?(view.pid)
    end

    test "a forged change with a track the gate does not offer picks nothing", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      view
      |> form("#work-item-explore-gate")
      |> render_change(%{"track" => "bogus", "_target" => ["track"]})

      assert has_element?(view, "#work-item-step-track-fast-track input[checked]")
      view |> element("#work-item-step-go") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "fast-track"}]
    end

    test "the pick is kept while the page reads the work item again", %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      pick(view, "standard")

      send(view.pid, {:stage_changed, work_item.id})
      render(view)

      assert track_draft(view) == "standard"
      assert has_element?(view, "#work-item-step-track-standard input[checked]")
    end

    # Explore's gate approved with Standard, Shape entered, then a move back to Explore whose
    # run proposes Fast track again.
    defp back_from_shape!(scope) do
      work_item = at_explore_gate!(scope)
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert %WorkItem{stage_id: @shape} = reload(work_item)
      {:ok, _back} = Stages.move(scope, reload(work_item), @explore, nil, expect_stage: @shape)
      work_item |> reload() |> end_run!(proposing("fast-track"))
    end

    test "after a move back from Shape, Explore's gate has no Fast track radio, and says why", %{
      conn: conn,
      scope: scope
    } do
      work_item = back_from_shape!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      refute has_element?(view, "#work-item-step-track-fast-track")
      refute has_element?(view, "#work-item-step-track input[value=fast-track]")
      assert has_element?(view, "#work-item-step-track-standard input[checked]")

      assert has_element?(
               view,
               "#work-item-step-track-fast-track-skipped",
               "Fast track is not offered, because this work item already went through Shape."
             )
    end

    test "Explore's gate before Shape has no line about a track left out", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-step-track-fast-track")
      refute has_element?(view, "#work-item-step-track-fast-track-skipped")
    end

    test "typing a comment is no pick of the selected track", %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      view
      |> form("#work-item-explore-gate")
      |> render_change(%{
        "comment" => "A note",
        "track" => "fast-track",
        "_target" => ["comment"]
      })

      assert track_draft(view) == nil

      pick(view, "standard")

      view
      |> form("#work-item-explore-gate")
      |> render_change(%{"comment" => "A longer note", "_target" => ["comment"]})

      assert track_draft(view) == "standard"
    end

    test "a pick ends with the stage's gate", %{conn: conn, scope: scope} do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      pick(view, "standard")
      assert track_draft(view) == "standard"

      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      send(view.pid, {:stage_changed, work_item.id})
      render(view)

      assert track_draft(view) == nil
    end

    test "the proposed track is recorded when the member picks none", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))
      refute has_element?(view, "#work-item-step-go[phx-value-track]")
      view |> element("#work-item-step-go") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert track_decisions(work_item) == [{@explore, "fast-track"}]
    end

    test "a process with no tracks has the gate as before", %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      refute has_element?(view, "#work-item-step-track")
      refute has_element?(view, ~s|#work-item-step-go[phx-value-track]|)

      assert has_element?(
               view,
               "#work-item-step-line",
               "Approve the proposal, or add a comment and click Ask for a new proposal."
             )
    end

    test "only Explore's gate offers tracks: Verify's gate shows the track and no choice", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      # The label and the badge are one row.
      assert has_element?(view, "#work-item-stage-gate-path > span", "Track")
      assert has_element?(view, "#work-item-stage-gate-path > .badge", "Fast track")
      assert has_element?(view, "#work-item-stage-gate-track", "Fast track")
      refute has_element?(view, "#work-item-stage-gate input[type=radio]")
      refute has_element?(view, "#work-item-stage-gate-track", "Standard")
      assert has_element?(view, "#work-item-stage-gate-approve-go", "Approve")
      refute has_element?(view, "#work-item-stage-gate-approve-go", "Approve Verify")
    end

    test "the stage track marks the stage that was passed over, not run", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-head-stages-#{@shape}-not-run", "not run")
      refute has_element?(view, "#work-item-head-stages-#{@build}-not-run")
    end

    test "Shape's tab says it did not run, and why", %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(view, "#work-item-tab-passed-over-h", "Shape did not run")

      assert has_element?(
               view,
               "#work-item-tab-passed-over-why",
               "approved Fast track at Explore's gate"
             )

      assert has_element?(view, "#work-item-tab-passed-over-why", "Fast track skips Shape.")
    end

    test "Shape's tab says which proposal version the next stages work to", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(
               view,
               "#work-item-tab-passed-over-proposal",
               "The exact change in proposal v1 is the work item's one criterion."
             )

      assert Gettext.with_locale(ApiaryWeb.Gettext, "en", fn ->
               Gettext.dgettext(
                 ApiaryWeb.Gettext,
                 "default",
                 "Proposal v%{version}, as approved, is what the next stages work to.",
                 version: "1"
               )
             end) ==
               "Proposal v1, as approved, is what the next stages work to."
    end

    test "Shape's tab has no such line where Explore's approval lists no proposal version", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {_n, _rows} =
        Repo.update_all(from(d in Stages.GateDecision, where: d.work_item_id == ^work_item.id),
          set: [versions: []]
        )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(view, "#work-item-tab-passed-over-h", "Shape did not run")
      refute has_element?(view, "#work-item-tab-passed-over-proposal")
    end

    test "the line of the proposal version is on Shape's tab only", %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      refute has_element?(view, "#work-item-tab-passed-over-proposal")
    end

    test "Build's tab has no table of workflows: the track and the gate keep their lines, " <>
           "and the record lists no entry that did not run",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      refute has_element?(view, "#work-item-tab-entries-table")
      refute render(view) =~ "Loop of up to"

      assert has_element?(
               view,
               "#work-item-tab-entries-track",
               "Track: Fast track, approved at Explore's gate"
             )

      assert has_element?(
               view,
               "#work-item-tab-entries-gate",
               "Approved without a member: Build's gate needs no member."
             )

      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      refute render(view) =~ "passed on its first attempt"
    end

    test "a gate that needs no member says it approved only once it has passed", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      assert has_element?(
               view,
               "#work-item-tab-entries-track",
               "Track: Fast track, approved at Explore's gate"
             )

      refute has_element?(view, "#work-item-tab-entries-gate")
      refute render(view) =~ "Approved without a member"
    end

    test "a gate that needs no member says nothing on the tab of a stage the track skipped", %{
      conn: conn,
      scope: scope
    } do
      screens!(scope)
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @shape} = stage -> %{stage | "gate" => %{"kind" => "none"}}
          stage -> stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)
      assert %WorkItem{stage_id: @verify} = reload(work_item)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(view, "#work-item-tab-passed-over")
      refute has_element?(view, "#work-item-tab-entries-gate")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))
      assert has_element?(view, "#work-item-tab-entries-gate")
    end

    test "a sequence that names one workflow twice lists no entry the track passed over", %{
      conn: conn,
      scope: scope
    } do
      screens!(scope, [
        %{"workflow" => "build-it", "first_attempt" => true},
        %{"workflow" => "shape-a-ticket", "when" => %{"track" => "standard"}},
        %{"workflow" => "shape-a-ticket", "when" => %{"track" => "standard"}}
      ])

      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      # The runner recorded the entries of shape-a-ticket it passed over; the record lists
      # none of them.
      assert [_, _ | _] =
               for(
                 %{workflow: "shape-a-ticket"} = skip <- Stages.skips(reload(work_item)),
                 do: skip
               )

      assert has_element?(view, "#work-item-record")
      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      refute render(view) =~ "passed on its first attempt"
    end

    test "a work item on no track keeps the outputs of a gate where no run started", %{
      conn: conn,
      scope: scope
    } do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @shape} = stage ->
            %{stage | "outputs" => [%{"type" => "test-features", "required" => false}]}

          %{"id" => @build} = stage ->
            Map.merge(stage, %{
              "sequence" => [
                %{"workflow" => "shape-a-ticket", "when" => %{"input" => "test-features"}}
              ],
              "outputs" => [],
              "gate" => %{"kind" => "person", "approvers" => "members"}
            })

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      work_item = at_shape!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @shape)

      assert [%{workflow: "shape-a-ticket"}] = Stages.skips(reload(work_item))
      assert Stages.track(reload(work_item)) == nil

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-stage-gate-track")
      refute has_element?(view, "#work-item-stage-gate-no-run")
      assert has_element?(view, "#work-item-stage-gate-none", "This stage has no outputs.")
    end

    test "a work item on no track lists no entry the runner passed over and has no track line", %{
      conn: conn,
      scope: scope
    } do
      document = Processes.default_document("software")

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @build} = stage ->
            %{
              stage
              | "sequence" => [
                  %{"workflow" => "build-it", "first_attempt" => true},
                  %{"workflow" => "shape-a-ticket"}
                ]
            }

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      work_item = at_shape!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @shape)
      work_item |> reload() |> end_run!(fn run, _registered -> passed!(run) end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      refute has_element?(view, "#work-item-tab-entries")
      assert [%{workflow: "shape-a-ticket"}] = Stages.skips(reload(work_item))
      refute view |> element("#work-item-record") |> render() =~ ~r/did not run/i
      refute render(view) =~ "passed on its first attempt"
    end

    test "a stage with no entry that did not run has no track or gate line", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      refute has_element?(view, "#work-item-tab-entries")
    end

    test "the person's gate has what the person decides first, then the build report", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {:ok, view, html} = live(conn, stage(scope, work_item.number, @verify))

      refute has_element?(view, "#work-item-stage-gate-no-run")
      refute html =~ "then approve."
      refute html =~ "started no run"

      refute has_element?(view, "#work-item-stage-gate-none")
      refute has_element?(view, "#work-item-stage-gate-outputs")
      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      assert has_element?(view, "#work-item-tab-output-test-features-text", "The report text")

      assert has_element?(
               view,
               "#work-item-tab-output-test-features-source",
               ~r/^Version 1 · from Build, attempt 2$/
             )

      [gate, report] =
        String.split(html, ~s(id="work-item-tab-output-test-features"), parts: 2)

      assert gate =~ ~s(id="work-item-stage-gate-approve-go")
      assert report =~ "The report text"
    end

    # The default process saved again with Build's outputs and Verify's inputs the types
    # `types`, in that order, and the harness template of the version that submits the type
    # `submit` (none for nil). The workspace's `submission` type is a structured type.
    defp reading!(scope, types, submit) do
      version = Processes.current(scope.workspace)

      stages =
        Enum.map(version.document["stages"], fn
          %{"id" => @build} = stage ->
            %{stage | "outputs" => for(type <- types, do: %{"type" => type, "required" => false})}

          %{"id" => @verify} = stage ->
            %{stage | "inputs" => for(type <- types, do: %{"type" => type, "required" => false})}

          stage ->
            stage
        end)

      {:ok, saved} =
        Processes.save(scope, scope.workspace, %{version.document | "stages" => stages})

      template = %{"commit" => String.duplicate("a", 40)}
      template = if submit, do: Map.put(template, "submit", %{"type" => submit}), else: template

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^saved.id),
          set: [template: template]
        )

      :ok
    end

    # Fast track at Verify's gate, with the build report and the submission that Build's
    # run wrote. The report's text links to the draft at the destination, or, with
    # `link: :version`, to the page of the submission's version. The process is the one
    # `screens!/1` and `reading!/3` saved.
    defp at_verify_gate_with_submission!(scope, link \\ :draft) do
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        {:ok, submission} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "submission",
            [
              %{
                filename: "submission.json",
                content_type: "application/json",
                binary:
                  Jason.encode!(%{
                    "ref" => "qory/wi_example",
                    "verdict" => "passed",
                    "repositories" => [
                      %{
                        "system" => "git.example.com",
                        "path" => "northfield/court-booking",
                        "commit" => String.duplicate("a", 40),
                        "draft" => %{
                          "number" => 48,
                          "url" => "https://git.example.com/northfield/court-booking/pull/48",
                          "title" => "Save changes",
                          "state" => "draft",
                          "action" => "opened"
                        }
                      }
                    ]
                  })
              }
            ],
            stage_id: run.stage_id
          )

        target =
          case link do
            :draft ->
              "https://git.example.com/northfield/court-booking/pull/48"

            :version ->
              page(scope, work_item.number, "/artifacts/#{submission.public_id}")
          end

        push!(
          run,
          work_item,
          "test-features",
          "The submission has the link to the draft at the destination: [submission v1](#{target})."
        )

        passed!(run)
      end)
      |> reload()
    end

    defp frame_types(view),
      do: for(%{type: type} <- :sys.get_state(view.pid).socket.assigns.frames, do: type)

    for types <- [["submission", "test-features"], ["test-features", "submission"]] do
      test "the gate's first input frame has its source and the build report is open and links the submission, listed #{Enum.join(types, " then ")}",
           %{conn: conn, scope: scope} do
        screens!(scope)
        reading!(scope, unquote(types), "submission")
        work_item = at_verify_gate_with_submission!(scope)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

        assert frame_types(view) == ["test-features"]
        assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
        refute has_element?(view, "#work-item-tab-output-submission")

        assert view
               |> element("#work-item-tab-output-test-features-source")
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.text() == "Version 1 · from Build, attempt 2"

        assert has_element?(
                 view,
                 ~s(#work-item-tab-output-test-features-text a[href="https://git.example.com/northfield/court-booking/pull/48"]),
                 "submission v1"
               )
      end
    end

    test "the report's link to the submission's version is a plain link of this Qory Apiary; a link out keeps its icon",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["test-features", "submission"], "submission")
      work_item = at_verify_gate_with_submission!(scope, :version)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      version =
        Repo.one!(
          from v in Apiary.Artifacts.Version,
            join: a in assoc(v, :artifact),
            where: a.work_item_id == ^work_item.id and a.type == "submission",
            select: v.public_id
        )

      path =
        page(scope, work_item.number, "/artifacts/#{version}")

      link = ~s(#work-item-tab-output-test-features-text a[href="#{path}"])

      assert has_element?(view, link, "submission v1")
      refute has_element?(view, "#{link}[target]")
      refute has_element?(view, "#{link} .q-ticket-ext")
      assert has_element?(view, "#work-item-tab.q-xp-stage")
    end

    defp build_run(work_item),
      do:
        Repo.one!(
          from d in DispatchRun, where: d.work_item_id == ^work_item.id and d.stage_id == ^@build
        )

    defp source_text(view, type) do
      view
      |> element("#work-item-tab-output-#{type}-source")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
    end

    test "the caption has the attempt of the run that made the version",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["test-features", "submission"], "submission")
      work_item = at_verify_gate_with_submission!(scope)
      run = build_run(work_item)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id), set: [attempt: 3])

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert source_text(view, "test-features") ==
               "Version 1 · from Build, attempt 3"
    end

    test "a run with no registered number has the caption with no run number",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["test-features", "submission"], "submission")
      work_item = at_verify_gate_with_submission!(scope)
      run = build_run(work_item)

      {1, _rows} =
        Repo.delete_all(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert source_text(view, "test-features") == "Version 1 · from Build, attempt 2"
    end

    test "a version from a stage the process version no longer has has no source",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["test-features", "submission"], "submission")
      work_item = at_verify_gate_with_submission!(scope)
      run = build_run(work_item)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [stage_id: "st_zzzzzzzzzz"]
        )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      refute has_element?(view, "#work-item-tab-output-test-features-source")
      assert has_element?(view, "#work-item-tab-output-test-features-s .q-xp-cap", "Version 1")
      refute has_element?(view, "#work-item-tab-output-test-features-s", "from Build")
    end

    test "the submission type alone keeps its frame, open, so the tab is not empty",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["submission"], "submission")
      work_item = at_verify_gate_with_submission!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert frame_types(view) == ["submission"]
      assert has_element?(view, "#work-item-tab-output-submission-fold[open]")
      assert has_element?(view, "#work-item-tab-output-submission-source", "from Build")
    end

    test "an input frame with an approval line has its source under it" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["proposal"]},
          work_item: %{number: 1, status: :confirm, run: nil},
          outputs: [
            %{
              type: "plan",
              name: "main",
              version: 1,
              open: true,
              read: nil,
              source: %{stage: "Build", attempt: 2, run: 4},
              approval: %{automatic: true, at: ~U[2026-11-15 10:00:00Z]}
            }
          ],
          current: true
        )

      frame = html |> LazyHTML.from_fragment() |> LazyHTML.query("#work-item-tab-output-plan-s")

      assert frame |> LazyHTML.query("#work-item-tab-output-plan-approval") |> LazyHTML.text() =~
               "Approved automatically"

      assert frame |> LazyHTML.query("#work-item-tab-output-plan-source") |> LazyHTML.text() ==
               "Version 1 · from Build, attempt 2"
    end

    test "a type that the harness does not submit keeps its input frame, folded, with its source",
         %{conn: conn, scope: scope} do
      screens!(scope)
      reading!(scope, ["test-features", "submission"], nil)
      work_item = at_verify_gate_with_submission!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert frame_types(view) == ["test-features", "submission"]
      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      refute has_element?(view, "#work-item-tab-output-submission-fold[open]")

      assert has_element?(
               view,
               "#work-item-tab-output-submission-source",
               ~r/^Version 1 · from Build, attempt 2$/
             )
    end

    # Build writes a film and pictures; Verify verifies them and reads them as inputs.
    defp media_inputs!(scope) do
      media = ~w(demo-video screenshot)
      screens!(scope)

      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @build} = stage ->
            %{stage | "outputs" => Enum.map(media, &%{"type" => &1, "required" => false})}

          %{"id" => @verify} = stage ->
            Map.merge(stage, %{
              "inputs" => Enum.map(media, &%{"type" => &1, "required" => false}),
              "outputs" =>
                Enum.map(["verification" | media], &%{"type" => &1, "required" => false})
            })

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
      :ok
    end

    test "Verify's gate with no Verify run shows Build's film and pictures as two inputs", %{
      conn: conn,
      scope: scope
    } do
      :ok = media_inputs!(scope)

      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, _registered ->
          pushed_media!(run, work_item, "demo-video", "scenario-1", "scenario-1.mp4")
          pushed_media!(run, work_item, "screenshot", "scenario-2", "scenario-2-step-1.png")
          passed!(run)
        end)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      # Verify has no output frame, so each input has a frame.
      refute has_element?(view, "#work-item-stage-gate-no-run")
      assert has_element?(view, "#work-item-tab-output-demo-video")
      assert has_element?(view, "#work-item-tab-output-screenshot")
    end

    # `work_item` in Build's next run, after a member cancelled the run that did `push`.
    defp cancelled_build!(scope, work_item, push) do
      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, registered ->
          push.(run)

          registered
          |> Ecto.Changeset.change(
            cancel_requested_at: DateTime.utc_now(),
            cancel_requested_by_id: scope.user.id
          )
          |> Repo.update!()
        end)
        |> reload()

      {:ok, _again} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      reload(work_item)
    end

    test "an input frame marks the film of a cancelled run, and shows a counted one's link alone",
         %{conn: conn, scope: scope} do
      :ok = media_inputs!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item =
        scope
        |> cancelled_build!(
          work_item,
          &pushed_media!(&1, work_item, "demo-video", "scenario-9", "scenario-9.mp4")
        )
        |> end_run!(fn run, _registered ->
          pushed_media!(run, work_item, "demo-video", "scenario-1", "scenario-1.mp4")
          passed!(run)
        end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      row = fn name ->
        artifact = Enum.find(Artifacts.list(reload(work_item)), &(&1.name == name))
        "#work-item-tab-output-demo-video-row-#{artifact.public_id}"
      end

      assert has_element?(view, row.("scenario-1"), ~r/^\s*demo video scenario-1 v1\s*$/)

      assert has_element?(
               view,
               row.("scenario-9"),
               ~r/^\s*demo video scenario-9 v1\s+cancelled, not counted\s*$/
             )
    end

    # Build writes the pull request, which the harness record delivers, so its name is that
    # of its target; Verify reads it as an input and outputs a verification.
    defp pull_request_process!(scope, schema \\ %{"type" => "object"}) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "pull-request",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      screens!(scope, nil, "pull-request")
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @verify} = stage ->
            # As the Qory harness has it: Verify outputs the verification off the Fast track.
            %{
              stage
              | "outputs" => [
                  %{
                    "type" => "verification",
                    "required" => false,
                    "unless" => %{"track" => "fast-track"}
                  }
                ]
            }

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "end_of_run"},
        "json_schema" => schema
      }

      {_n, _rows} =
        Repo.update_all(
          from(v in Processes.Version, where: v.workspace_id == ^scope.workspace.id),
          set: [
            template: %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
          ]
        )

      :ok
    end

    # The taken in work item on Fast track, whose run of Build pushes the pull request for
    # the target `collection` and passes: Verify's gate waits, and Verify started no run.
    defp pull_request_built!(scope, work_item, collection, content \\ "{}") do
      work_item = work_item |> reload() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        for collection <- List.wrap(collection) do
          {:ok, _version} =
            Artifacts.push(
              {:run, run},
              reload(work_item),
              "pull-request",
              [
                %{
                  filename: "pull-request.json",
                  content_type: "application/json",
                  binary: content
                }
              ],
              name: Apiary.Artifacts.Delivery.name(collection),
              stage_id: run.stage_id
            )
        end

        passed!(run)
      end)
      |> reload()
    end

    test "Verify's gate with no Verify run lists the pull request Build wrote for its target", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope)
      work_item = pull_request_built!(scope, taken_in_fixture(scope), "example/storefront")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      frame = "#work-item-tab-output-pull-request"
      refute has_element?(view, "#work-item-stage-gate-no-run")
      assert has_element?(view, "#{frame}-source", ~r/^Version 1 · from Build, attempt 2$/)
      refute has_element?(view, "#{frame}-row-empty")

      # Build wrote it: the Artifacts list on Build's tab has its run, and so has the list at
      # the foot of the Ticket tab.
      for path <- [
            stage(scope, work_item.number, @build),
            page(scope, work_item.number, "/ticket")
          ],
          do:
            assert_link_alone(
              conn,
              scope,
              work_item,
              view,
              "pull-request",
              "pull request v1",
              path
            )
    end

    # A pull request of the harness's schema, with a title and a description, for
    # `pull_request_built!/4`.
    defp titled_pull_request do
      reference = %{
        "collection" => "example-org/example-site",
        "address" => %{"system" => "git.example.com", "path" => "example-org/example-site"}
      }

      commit = %{
        reference
        | "address" => %{"system" => "git.example.com", "path" => String.duplicate("a1", 20)}
      }

      Jason.encode!(%{
        "target" => reference,
        "title" => "Show math in the note",
        "text" => "## Problem\n\nThe note says **maths**.",
        "commits" => [commit],
        "head" => commit,
        "base" => commit,
        "branch" => "qory/wi_example",
        "base_branch" => "main",
        "steps" => [%{"commit" => String.duplicate("a1", 20), "step" => "deliverable:d-1"}],
        "draft" => true
      })
    end

    test "Verify's gate and input frame show the pull request's title, not delivered yet", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

      work_item =
        pull_request_built!(
          scope,
          taken_in_fixture(scope),
          "example-org/example-site",
          titled_pull_request()
        )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      frame = "#work-item-tab-output-pull-request"

      assert has_element?(
               view,
               "#work-item-stage-gate-line-0",
               "Pull request: Show math in the note · not delivered yet"
             )

      assert has_element?(
               view,
               "#{frame}-changes li",
               "Show math in the note · not delivered yet"
             )

      refute has_element?(view, "#{frame}-changes a")
      refute has_element?(view, "#work-item-stage-gate-line-0 a")
      refute has_element?(view, "#{frame}-row")
      assert has_element?(view, "#{frame}-source", ~r/^Version 1 · from Build, attempt 2$/)
      refute has_element?(view, "#work-item-stage-gate-no-run")
      refute render(view) =~ "then approve."
    end

    test "Verify's gate and input frame link the pull request once it is delivered", %{
      conn: conn,
      scope: scope
    } do
      url = "https://git.example.com/example-org/example-site/pull/42"
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

      work_item =
        pull_request_built!(
          scope,
          taken_in_fixture(scope),
          "example-org/example-site",
          titled_pull_request()
        )

      [version] =
        Repo.all(
          from v in Artifacts.Version,
            join: a in assoc(v, :artifact),
            where: a.work_item_id == ^work_item.id and a.type == "pull-request"
        )

      Apiary.DeliveryFixtures.delivered_fixture(scope, version, url)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      for place <- ["#work-item-stage-gate-line-0", "#work-item-tab-output-pull-request-changes"] do
        assert has_element?(
                 view,
                 ~s(#{place} a[href="#{url}"][target="_blank"]),
                 "Show math in the note"
               )

        refute has_element?(view, place, "not delivered yet")
      end
    end

    for {built, target} <- [
          {["example-site"], "example-site"},
          {["example-site", "example-app"], "example-site"},
          {["example-site", "example-app"], "example-app"}
        ] do
      @built Enum.map(built, &"example-org/#{&1}")
      @target "example-org/#{target}"

      test "Verify's input frame names the version that its title shows and Approve records, " <>
             "of #{target} among #{length(built)}",
           %{conn: conn, scope: scope} do
        :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

        starts_fixture(scope.workspace, [
          %{
            "id" => "resolve-conflicts",
            "workflow" => "build-it",
            "when" => %{"event" => "change.conflicted"}
          }
        ])

        work_item =
          pull_request_built!(scope, taken_in_fixture(scope), @built, titled_pull_request())

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))
        frame = "#work-item-tab-output-pull-request"
        assert has_element?(view, "#{frame}-source", ~r/^Version 1 · from Build, attempt 2$/)
        assert has_element?(view, "#{frame}-changes", "Show math in the note")

        # Resolve conflicts makes a newer version while Verify's gate waits.
        {:ok, run} =
          Repo.transact(fn -> Stages.queue_fact_run(work_item, start_id("resolve-conflicts")) end)

        end_run_of_queue!(run, fn run, _registered ->
          file = %{
            filename: "pull-request.json",
            content_type: "application/json",
            binary: String.replace(titled_pull_request(), "Show math", "Show merged math")
          }

          {:ok, _version} =
            Artifacts.push({:run, run}, reload(work_item), "pull-request", [file],
              name: Apiary.Artifacts.Delivery.name(@target),
              stage_id: run.stage_id
            )

          passed!(run)
        end)

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

        assert has_element?(view, "#{frame}-source", ~r/^Version 2 · from Verify, attempt 3$/)

        name = Apiary.Artifacts.Delivery.name(@target)
        artifact = Enum.find(Artifacts.list(reload(work_item)), &(&1.name == name))
        [%{public_id: newest, number: 2}, %{number: 1}] = artifact.versions
        change = "#{frame}-change-#{artifact.public_id}"
        assert has_element?(view, change, "Show merged math in the note")

        {:ok, _work_item} = Stages.approve(scope, reload(work_item), nil, expect_stage: @verify)

        assert [[^newest]] =
                 Repo.all(
                   from d in Stages.GateDecision,
                     where: d.work_item_id == ^work_item.id,
                     where: d.kind == :approve and d.stage_id == @verify,
                     select: d.versions
                 )
      end
    end

    test "Verify's input frame of two targets' pull requests shows each one's title", %{
      conn: conn,
      scope: scope
    } do
      url = "https://git.example.com/example-org/example-app/pull/42"
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

      work_item =
        pull_request_built!(
          scope,
          taken_in_fixture(scope),
          ["example-org/example-site", "example-org/example-app"],
          titled_pull_request()
        )

      ids =
        Repo.all(
          from v in Artifacts.Version,
            join: a in assoc(v, :artifact),
            where: a.work_item_id == ^work_item.id and a.type == "pull-request",
            select: {a.name, {a.public_id, v}}
        )
        |> Map.new()

      {app, app_version} = ids[Apiary.Artifacts.Delivery.name("example-org/example-app")]
      {site, _site_version} = ids[Apiary.Artifacts.Delivery.name("example-org/example-site")]
      Apiary.DeliveryFixtures.delivered_fixture(scope, app_version, url)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      frame = "#work-item-tab-output-pull-request"
      refute has_element?(view, "#{frame}-row")

      assert has_element?(
               view,
               ~s(#{frame}-change-#{app} a[href="#{url}"][target="_blank"]),
               "Show math in the note"
             )

      refute has_element?(view, "#{frame}-change-#{app}", "not delivered yet")

      assert has_element?(
               view,
               "#{frame}-change-#{site}",
               "Show math in the note · not delivered yet"
             )

      refute has_element?(view, "#{frame}-change-#{site} a")
    end

    test "Verify's input frame marks the title of a cancelled run's pull request, and no other",
         %{conn: conn, scope: scope} do
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      push = fn run, collection ->
        {:ok, version} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "pull-request",
            [
              %{
                filename: "pull-request.json",
                content_type: "application/json",
                binary: titled_pull_request()
              }
            ],
            name: Apiary.Artifacts.Delivery.name(collection),
            stage_id: run.stage_id
          )

        version
      end

      work_item =
        cancelled_build!(scope, work_item, &push.(&1, "example-org/example-app"))
        |> end_run!(fn run, _registered ->
          push.(run, "example-org/example-site")
          passed!(run)
        end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      change = fn collection ->
        name = Apiary.Artifacts.Delivery.name(collection)
        artifact = Enum.find(Artifacts.list(reload(work_item)), &(&1.name == name))
        "#work-item-tab-output-pull-request-change-#{artifact.public_id}"
      end

      title = "Show math in the note · not delivered yet"
      assert has_element?(view, change.("example-org/example-site"), ~r/^\s*#{title}\s*$/)

      assert has_element?(
               view,
               change.("example-org/example-app"),
               ~r/^\s*Show math in the note\s+cancelled, not counted\s*$/
             )

      # Sent before the cancel, with no answer yet, it still says where it stands.
      Repo.update_all(
        from(v in Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.type == "pull-request"
        ),
        set: [delivery: :sent, delivery_failed_at: DateTime.utc_now()]
      )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert has_element?(
               view,
               change.("example-org/example-app"),
               ~r/^\s*#{title}\s+cancelled, not counted\s*$/
             )
    end

    test "Verify's input frame keeps the row of a pull request that failed as invalid", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

      work_item =
        pull_request_built!(
          scope,
          taken_in_fixture(scope),
          "example-org/example-site",
          titled_pull_request()
        )

      {1, _rows} =
        Repo.update_all(
          from(v in Artifacts.Version,
            join: a in assoc(v, :artifact),
            where: a.work_item_id == ^work_item.id and a.type == "pull-request"
          ),
          set: [delivery: :failed, delivery_failure: :invalid, delivery_detail: "#/title"]
        )

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      frame = "#work-item-tab-output-pull-request"
      assert has_element?(view, "#{frame}-row li", "pull request v1")
      refute has_element?(view, "#{frame}-changes")
      assert has_element?(view, "#work-item-stage-gate-line-0", "not sent:")
      refute has_element?(view, "#work-item-stage-gate-line-0", "Show math")
    end

    test "Verify's title rows say where a failed delivery stands, as the row does", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope, Apiary.QoryHarnessFixture.pull_request_schema())

      work_item =
        pull_request_built!(
          scope,
          taken_in_fixture(scope),
          "example-org/example-site",
          titled_pull_request()
        )

      now = DateTime.utc_now()
      yet = ~r/Show math in the note · not delivered yet/
      final = ~r/Show math in the note · not delivered(?! yet)/

      cases = [
        {[delivery: :failed, delivery_failure: :refused, delivery_failed_at: now], yet},
        {[
           delivery: :failed,
           delivery_failure: :refused,
           delivery_failed_at: DateTime.add(now, -25 * 3600, :second)
         ], final},
        {[delivery: :failed, delivery_failure: :too_long, delivery_failed_at: now], final}
      ]

      for {set, words} <- cases do
        {1, _rows} =
          Repo.update_all(
            from(v in Artifacts.Version,
              join: a in assoc(v, :artifact),
              where: a.work_item_id == ^work_item.id and a.type == "pull-request"
            ),
            set: set
          )

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

        assert has_element?(view, "#work-item-stage-gate-line-0", words)
        assert has_element?(view, "#work-item-tab-output-pull-request-changes li", words)
      end
    end

    test "Verify's pull request row says where a failed delivery stands", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope)
      work_item = pull_request_built!(scope, taken_in_fixture(scope), "example/storefront")
      frame = "#work-item-tab-output-pull-request-row li"
      now = DateTime.utc_now()

      cases = [
        {[delivery: :failed, delivery_failure: :refused, delivery_failed_at: now],
         ~r/pull request v1 · not delivered yet/},
        {[delivery: :sent, delivery_failure: nil, delivery_failed_at: now],
         ~r/pull request v1 · not delivered yet/},
        {[
           delivery: :failed,
           delivery_failure: :refused,
           delivery_failed_at: DateTime.add(now, -25 * 3600, :second)
         ], ~r/pull request v1 · not delivered(?! yet)/},
        {[delivery: :failed, delivery_failure: :too_long, delivery_failed_at: now],
         ~r/pull request v1 · not delivered(?! yet)/},
        # A failure stored before the first failure's time was kept: `delivery_at` is its time.
        {[
           delivery: :failed,
           delivery_failure: :refused,
           delivery_failed_at: nil,
           delivery_at: DateTime.add(now, -2 * 3600, :second)
         ], ~r/pull request v1 · not delivered yet/},
        {[
           delivery: :failed,
           delivery_failure: :refused,
           delivery_failed_at: nil,
           delivery_at: DateTime.add(now, -25 * 3600, :second)
         ], ~r/pull request v1 · not delivered(?! yet)/},
        {[delivery: :delivered, delivery_failure: nil, delivery_failed_at: nil],
         ~r/pull request v1(?! ·)/}
      ]

      for {set, words} <- cases do
        {1, _rows} =
          Repo.update_all(
            from(v in Artifacts.Version,
              join: a in assoc(v, :artifact),
              where: a.work_item_id == ^work_item.id and a.type == "pull-request"
            ),
            set: set
          )

        {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))
        assert has_element?(view, frame, words)

        # No other place on the page reads the version as delivered.
        if set[:delivery] != :delivered,
          do: refute(render(view) =~ ~r/pull request v1(?! ·)/i)

        # Build's tab, the other lists, read as before.
        {:ok, build, _html} = live(conn, stage(scope, work_item.number, @build))
        refute render(build) =~ "· not delivered"
      end
    end

    test "Verify's input frame lists no pull request of an earlier take in", %{
      conn: conn,
      scope: scope
    } do
      :ok = pull_request_process!(scope)
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = pull_request_built!(scope, work_item, "example/old-storefront")
      {:ok, _closed} = WorkItems.close(scope, work_item)

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      work_item = pull_request_built!(scope, work_item, "example/storefront")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      row = "#work-item-tab-output-pull-request-row"

      ids =
        Repo.all(
          from a in Artifacts.Artifact,
            where: a.work_item_id == ^work_item.id and a.type == "pull-request",
            select: {a.name, a.public_id}
        )
        |> Map.new()

      name = &Apiary.Artifacts.Delivery.name/1
      assert has_element?(view, "#{row}-#{ids[name.("example/storefront")]}")
      refute has_element?(view, "#{row}-#{ids[name.("example/old-storefront")]}")
    end

    test "a workspace of another domain reads the engine's wording on Verify's gate and Shape's tab",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope)
      scope = with_domain(scope, "example")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      refute has_element?(view, "#work-item-stage-gate-no-run")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      assert has_element?(
               view,
               "#work-item-tab-passed-over-proposal",
               "Proposal v1, as approved, is what the next stages work to."
             )

      refute has_element?(view, "#work-item-tab-passed-over-proposal", "exact change")
    end

    test "Approve at Verify's gate passes the stage with the track the work item is on", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      view |> form("#work-item-stage-gate-approve") |> render_submit()

      assert [{@explore, "fast-track"}, {_build, nil}, {_verify, nil}] =
               track_decisions(work_item)
    end

    test "on Standard, Shape runs and its tab has no pass-over block", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_explore_gate!(scope)
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @shape))

      refute has_element?(view, "#work-item-tab-passed-over")
      refute has_element?(view, "#work-item-head-stages-#{@shape}-not-run")
    end
  end

  describe "the person's gate's blocks" do
    @verify "st_m1mqbeywdg"

    defp track_flow(track, sequence),
      do: {%{track: track && %{id: track, name: track}}, %{sequence: sequence}}

    test "Run another round and the comment: none at Verify's gate with no entry on the track and no output frame",
         %{conn: conn, scope: scope} do
      work_item = at_verify_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      refute has_element?(view, "#work-item-stage-gate-no-run")
      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      assert has_element?(view, "#work-item-stage-gate-approve-go")
      refute has_element?(view, "#work-item-tab-gate")
      refute has_element?(view, "#work-item-tab-gate-send")
      refute has_element?(view, "#work-item-tab-gate-comment")
      refute render(view) =~ "Run Verify again"
      refute render(view) =~ "Comment on the stage&#39;s outputs"

      # No run, no skip to list and no artifact: the runs fold would be empty, so it is hidden.
      refute has_element?(view, "#work-item-record")
    end

    # The process of `screens!/1` with the keys `attrs` set on Verify.
    defp verify_process!(scope, attrs) do
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @verify} = stage -> Map.merge(stage, attrs)
          stage -> stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    end

    test "Run another round and the comment: none at a gate with an output frame and no entry on the track",
         %{conn: conn, scope: scope} do
      screens!(scope)
      verify_process!(scope, %{"outputs" => [%{"type" => "test-features", "required" => false}]})
      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      # Verify runs on Standard only, so a version made at Verify is the output of no run of
      # the track's: Build's run writes it in Verify's name.
      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "test-features", "## The report text")

        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "test-features",
            [%{filename: "test-features.md", content_type: "text/markdown", binary: "## Verify"}],
            stage_id: @verify
          )

        passed!(run)
      end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      assert :sys.get_state(view.pid).socket.assigns.output_frames
      assert has_element?(view, "#work-item-tab-output-test-features-fold")
      assert has_element?(view, "#work-item-stage-gate-approve-go")
      refute has_element?(view, "#work-item-tab-gate")
      refute has_element?(view, "#work-item-tab-gate-comment")
      refute has_element?(view, "#work-item-tab-gate-send")
      refute render(view) =~ "Run Verify again"
      refute render(view) =~ "Comment on the stage&#39;s outputs"
    end

    test "Run another round and the comment: none at a gate with an entry on the track and no output frame",
         %{conn: conn, scope: scope} do
      screens!(scope)

      verify_process!(scope, %{
        "sequence" => [%{"workflow" => "shape-a-ticket"}],
        "outputs" => []
      })

      work_item = scope |> taken_in_fixture() |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item
      |> reload()
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "test-features", "## The report text")
        passed!(run)
      end)
      |> reload()
      |> end_run!(fn run, _registered -> passed!(run) end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @verify))

      refute :sys.get_state(view.pid).socket.assigns.output_frames
      assert has_element?(view, "#work-item-stage-gate-approve-go")
      refute has_element?(view, "#work-item-tab-gate-comment")
      refute has_element?(view, "#work-item-tab-gate-send")
      refute render(view) =~ "Run Verify again"
      refute render(view) =~ "Comment on the stage&#39;s outputs"
    end

    test "the stage's tab keeps the comment and Run another round at a gate whose stage has an output frame and an entry on the track" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["spec"]},
          work_item: %{number: 1, status: :gate, run: nil},
          outputs: [%{type: "spec", version: 1, open: true, read: nil}],
          current: true,
          round_gate: true,
          can_send: true
        )

      assert html =~ ~s(id="work-item-tab-gate-comment")
      assert html =~ ~s(id="work-item-tab-gate-send")
    end

    test "has_outputs: false hides the comment and Run another round with no open review comment and no changed decision; runs_on_track: false hides both" do
      render = fn assigns ->
        render_component(
          &ApiaryWeb.WorkItemComponents.stage_tab/1,
          Keyword.merge(
            [
              stage: %{name: "Plan", outputs: ["spec"]},
              work_item: %{number: 1, status: :gate, run: nil},
              outputs: [%{type: "spec", version: 1, open: true, read: nil}],
              current: true,
              round_gate: true,
              can_send: true
            ],
            assigns
          )
        )
      end

      html = render.(has_outputs: false)
      refute html =~ ~s(id="work-item-tab-gate-comment")
      refute html =~ "Comment on the stage"
      refute html =~ ~s(id="work-item-tab-gate-send")
      refute html =~ ~r/Run \w+ again/
      refute html =~ ~s(id="work-item-tab-gate")

      html = render.(runs_on_track: false)
      refute html =~ ~s(id="work-item-tab-gate-comment")
      refute html =~ "Comment on the stage"
      refute html =~ "reads your comment"
      refute html =~ ~s(id="work-item-tab-gate-send")
      refute html =~ ~r/Run \w+ again/
      refute html =~ ~s(id="work-item-tab-gate")

      html = render.(has_outputs: false, runs_on_track: false)
      refute html =~ ~s(id="work-item-tab-gate")
    end

    test "has_outputs: false keeps Run another round, without the comment, for an open review comment" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["spec"]},
          work_item: %{number: 1, status: :gate, run: nil},
          outputs: [%{type: "spec", version: 1, open: true, read: nil}],
          review_comments: [
            %{
              id: 1,
              state: :open,
              reopened: false,
              text: "Name the file.",
              version: 1,
              replies: [],
              by: %{email: "sam@example.com", name: "Sam"}
            }
          ],
          current: true,
          round_gate: true,
          can_send: true,
          has_outputs: false
        )

      refute html =~ ~s(id="work-item-tab-gate-comment")
      assert gate_send_disabled(html) == false
    end

    test "has_outputs: false keeps Run another round for a decision the reader may change, disabled until one changes" do
      render = fn answers ->
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["spec"]},
          work_item: %{number: 1, status: :gate, run: nil},
          outputs: [%{type: "spec", version: 1, open: true, read: nil}],
          questions: [
            %{
              id: "q1",
              number: 1,
              state: :decided,
              text: "Which store keeps the orders?",
              note: nil,
              context: nil,
              decision: %{option: "Redis", reason: "The other services use Redis.", at: nil},
              options: [
                %{title: "Redis", explanation: "The store the other services use."},
                %{title: "Postgres", explanation: "The database of the storefront."}
              ]
            }
          ],
          answers: answers,
          current: true,
          round_gate: true,
          can_send: true,
          can_change: true,
          has_outputs: false
        )
      end

      html = render.(%{})
      refute html =~ ~s(id="work-item-tab-gate-comment")
      assert gate_send_disabled(html) == true

      html = render.(%{"q1" => %{"option" => "2"}})
      refute html =~ ~s(id="work-item-tab-gate-comment")
      assert gate_send_disabled(html) == false
    end

    test "has_outputs: false and no right to send: an open review comment gives no Run another round" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["spec"]},
          work_item: %{number: 1, status: :gate, run: nil},
          outputs: [%{type: "spec", version: 1, open: true, read: nil}],
          review_comments: [
            %{
              id: 1,
              state: :open,
              reopened: false,
              text: "Name the file.",
              version: 1,
              replies: [],
              by: %{email: "sam@example.com", name: "Sam"}
            }
          ],
          current: true,
          round_gate: true,
          can_send: false,
          has_outputs: false
        )

      refute html =~ ~s(id="work-item-tab-gate-send")
      refute html =~ ~r/Run \w+ again/
    end

    # Whether the gate's Run another round has the `disabled` attribute, whatever the order
    # of its attributes; fails the test where the button is missing.
    defp gate_send_disabled(html) do
      button = html |> LazyHTML.from_fragment() |> LazyHTML.query("#work-item-tab-gate-send")
      assert Enum.count(button) == 1
      LazyHTML.attribute(button, "disabled") != []
    end

    test "the gate keeps a refused move's error with both hidden" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["spec"]},
          work_item: %{number: 1, status: :gate, run: nil},
          current: true,
          round_gate: true,
          can_send: true,
          has_outputs: false,
          runs_on_track: false,
          move_error: :stale
        )

      assert html =~ ~s(id="work-item-tab-gate-error")
      refute html =~ ~s(id="work-item-tab-gate-send")
      refute html =~ ~s(id="work-item-tab-gate-comment")
    end

    test "runs_on_track?/2 is true for an entry that no condition on the track holds back" do
      alias ApiaryWeb.WorkItemLive.StageTab

      standard = %{"when" => %{"track" => "standard"}}
      not_fast = %{"unless" => %{"track" => "fast-track"}}

      for {track, sequence, expected} <- [
            # On no track, as with a process that has none: the gate keeps Run another round.
            {nil, [%{"workflow" => "shape-a-ticket", "when" => %{"track" => "standard"}}], true},
            {"fast-track", [%{"workflow" => "shape-a-ticket"}], true},
            {"fast-track", [Map.put(not_fast, "workflow", "shape-a-ticket")], false},
            {"standard", [Map.put(not_fast, "workflow", "shape-a-ticket")], true},
            {"fast-track", [Map.put(standard, "workflow", "shape-a-ticket")], false},
            {"standard", [Map.put(standard, "workflow", "shape-a-ticket")], true},
            # One entry that runs is enough.
            {"fast-track",
             [
               Map.put(standard, "workflow", "shape-a-ticket"),
               %{"workflow" => "build-it"}
             ], true},
            # A loop held back, and a loop whose body is held back, run nothing.
            {"fast-track",
             [
               Map.put(not_fast, "loop", %{
                 "rounds" => 3,
                 "body" => [%{"workflow" => "review-it"}]
               })
             ], false},
            {"fast-track",
             [
               %{
                 "loop" => %{
                   "rounds" => 3,
                   "body" => [Map.put(standard, "workflow", "review-it")]
                 }
               }
             ], false},
            {"standard",
             [%{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "review-it"}]}}], true},
            # A condition on an input holds nothing back: the page does not read the inputs.
            {"fast-track",
             [%{"workflow" => "shape-a-ticket", "when" => %{"input" => "test-features"}}], true},
            {"fast-track",
             [
               %{
                 "workflow" => "shape-a-ticket",
                 "when" => %{"input" => "test-features"},
                 "unless" => %{"track" => "fast-track"}
               }
             ], false},
            # A stage with no workflow has no entry.
            {"fast-track", [], false}
          ] do
        {flow, stage} = track_flow(track, sequence)

        assert StageTab.runs_on_track?(flow, stage) == if(track, do: expected, else: true),
               "#{inspect(track)} on #{inspect(sequence)}"
      end
    end

    test "input_frames/5 has the source of a run's version, none for a version no run made" do
      alias ApiaryWeb.WorkItemLive.StageTab

      flow = %{
        state: :at_gate,
        track: %{id: "fast-track"},
        offers: [],
        stage: %{id: "st_a"},
        stages: [%{id: "st_a", name: "Verify"}, %{id: "st_b", name: "Build"}],
        runs: [],
        skips: [%{stage_id: "st_a"}],
        inputs: [
          %{type: "report", version: 2, version_id: "av_report2"},
          %{type: "notes", version: 1, version_id: "av_notes1"},
          %{type: "plan", version: 1, version_id: "av_plan1"}
        ]
      }

      run = %{attempt: 2, stage_id: "st_b", run: %{number: 7}}

      artifacts = [
        %{
          type: "report",
          name: "main",
          versions: [
            %{public_id: "av_report2", number: 2, writer: :person, user: nil},
            %{public_id: "av_report1", number: 1, writer: :run, run: run, stage_id: "st_b"}
          ]
        },
        %{type: "notes", name: "main", versions: []},
        # Numbers count per name: the input is the version of its public id, not the first
        # with its number.
        %{
          type: "plan",
          name: "t-other",
          versions: [%{public_id: "av_other1", number: 1, writer: :person, user: nil}]
        },
        %{
          type: "plan",
          name: "t-target",
          versions: [
            %{public_id: "av_plan1", number: 1, writer: :run, run: run, stage_id: "st_b"}
          ]
        }
      ]

      assert [
               %{type: "report", source: nil, open: true, input: true},
               %{type: "notes", source: nil},
               %{type: "plan", source: %{stage: "Build", attempt: 2, run: 7}}
             ] = StageTab.input_frames(flow, %{id: "st_a"}, artifacts, nil)
    end
  end

  describe "the stage with a proposal output" do
    test "has Approve on its tab, and no Run another round" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["proposal"]},
          work_item: %{number: 1, status: :confirm, run: nil},
          current: true,
          can_act: true
        )

      assert html =~ ~s(id="work-item-tab-gate-go")
      assert html =~ "Approve"
      refute html =~ ~r/Run \w+ again/
    end

    test "an output type named gate keeps the id of the gate unique" do
      html =
        render_component(&ApiaryWeb.WorkItemComponents.stage_tab/1,
          stage: %{name: "Plan", outputs: ["proposal", "gate"]},
          work_item: %{number: 1, status: :confirm, run: nil},
          outputs: [%{type: "gate", version: 1, open: true, read: nil}],
          current: true,
          can_act: true
        )

      assert length(Regex.scan(~r/id="work-item-tab-gate"/, html)) == 1
      assert html =~ ~s(id="work-item-tab-output-gate")
    end
  end

  describe "the section Agents' working documents" do
    # The current version's harness record with the `artifact_types` entries `listed`.
    defp audiences!(scope, listed) do
      version = Processes.current(scope.workspace)
      record = %{"commit" => String.duplicate("a", 40), "artifact_types" => listed}

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [template: record]
        )

      :ok
    end

    # The page's HTML before and after the section's start.
    defp around_section(html) do
      [before, section] = String.split(html, ~s(id="work-item-tab-agents"), parts: 2)
      {before, section}
    end

    test "holds the types for agents, folded, after the outputs for people, each still opening",
         %{conn: conn, scope: scope} do
      # spec, the stage's first output, is for agents; test-features has no audience.
      audiences!(scope, [%{"name" => "spec", "audience" => "agents"}])
      work_item = at_gate!(scope)

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-agents-h", "Agents' working documents (1)")

      assert has_element?(
               view,
               "#work-item-tab-agents-line",
               "What the agents wrote for their work. You can read it here; nothing in it needs you."
             )

      refute has_element?(view, "#work-item-tab-agents-fold[open]")
      assert has_element?(view, "#work-item-tab-agents #work-item-tab-output-spec")
      refute has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute html =~ "The spec text"

      # The type with no audience stays with people, and the first of those opens.
      refute has_element?(view, "#work-item-tab-agents #work-item-tab-output-test-features")
      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      assert html =~ "The features text"

      {before, section} = around_section(html)
      assert before =~ ~s(id="work-item-tab-output-test-features")
      refute before =~ ~s(id="work-item-tab-output-spec")
      assert section =~ ~s(id="work-item-tab-output-spec")

      view |> element("#work-item-tab-output-spec-s") |> render_click()
      assert render(view) =~ "The spec text"
    end

    test "a type with audience people stays with people", %{conn: conn, scope: scope} do
      audiences!(scope, [
        %{"name" => "spec", "audience" => "people"},
        %{"name" => "test-features", "audience" => "agents"}
      ])

      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute has_element?(view, "#work-item-tab-agents #work-item-tab-output-spec")
      assert has_element?(view, "#work-item-tab-agents #work-item-tab-output-test-features")
      assert has_element?(view, "#work-item-tab-agents-h", "Agents' working documents (1)")
    end

    test "with no audience in the process, the tab is as before; with one, it has the section",
         %{conn: conn, scope: scope} do
      audiences!(scope, [%{"name" => "spec", "base_view" => "document"}])
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      refute has_element?(view, "#work-item-tab-agents")
      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute has_element?(view, "#work-item-tab-output-test-features-fold[open]")

      audiences!(scope, [%{"name" => "test-features", "audience" => "agents"}])

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert has_element?(view, "#work-item-tab-agents #work-item-tab-output-test-features")
      assert has_element?(view, "#work-item-tab-output-spec-fold[open]")
    end

    test "while the run has stored only types for agents: the run line and the folded section",
         %{conn: conn, scope: scope} do
      audiences!(scope, [
        %{"name" => "spec", "audience" => "agents"},
        %{"name" => "test-features", "audience" => "agents"}
      ])

      work_item = scope |> at_shape!() |> running!()
      run = newest_run(work_item)
      push!(run, work_item, "spec", "## The spec text")
      push!(run, work_item, "test-features", "## The features text")

      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-run")
      assert has_element?(view, "#work-item-tab-agents-h", "Agents' working documents (2)")
      refute has_element?(view, "#work-item-tab-agents-fold[open]")
      refute has_element?(view, "#work-item-tab-output-spec-fold[open]")
      refute has_element?(view, "#work-item-tab-output-test-features-fold[open]")

      {before, _section} = around_section(html)
      refute before =~ ~s(id="work-item-tab-output-)
      assert before =~ ~s(id="work-item-tab-run")
    end

    test "an input stays folded when the stage's first output is in the section" do
      frame = &%{type: &1, name: "main", version: 1, open: &2, kind: :output}
      agents = MapSet.new(["build-plan", "demo-script"])

      outputs = [frame.("build-plan", true), frame.("build-report", false)]
      inputs = [frame.("spec", true), frame.("demo-script", false)]

      # The first output for people opens; the inputs stay folded.
      assert [
               %{type: "build-report", open: true},
               %{type: "build-plan", open: false, agents: true},
               %{type: "spec", open: false},
               %{type: "demo-script", open: false, agents: true}
             ] = StageTab.with_inputs(outputs, inputs, agents)

      # With only outputs for agents, no input opens.
      assert [
               %{type: "build-plan", open: false, agents: true},
               %{type: "spec", open: false},
               %{type: "demo-script", open: false, agents: true}
             ] = StageTab.with_inputs([frame.("build-plan", true)], inputs, agents)

      # With no output, the first input for people opens where the first input was open.
      inputs = [frame.("demo-script", true), frame.("spec", false)]

      assert [
               %{type: "spec", open: true},
               %{type: "demo-script", open: false, agents: true}
             ] = StageTab.with_inputs([], inputs, agents)
    end

    test "a link that opens a type for agents opens the section and its frame", %{
      conn: conn,
      scope: scope
    } do
      audiences!(scope, [%{"name" => "test-features", "audience" => "agents"}])
      work_item = at_gate!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number) <> "?open=test-features")

      assert has_element?(view, "#work-item-tab-agents-fold[open]")
      assert has_element?(view, "#work-item-tab-output-test-features-fold[open]")
      assert render(view) =~ "The features text"
    end

    test "draws each frame in the section as the tab draws it, with its body" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.WorkItemComponents.stage_tab
          stage={%{name: "Verify", outputs: ["verification", "demo-evidence"]}}
          work_item={%{number: 1, status: :running, run: nil}}
          outputs={[
            %{type: "verification", name: "main", version: 1, open: true, read: nil},
            %{
              type: "demo-evidence",
              name: "main",
              version: 2,
              open: false,
              read: nil,
              kind: :row,
              agents: true
            }
          ]}
        >
          <:row :let={output}>
            <p id={"body-#{output.type}"}>Rows of {output.type}</p>
          </:row>
        </ApiaryWeb.WorkItemComponents.stage_tab>
        """)

      {before, section} = around_section(html)
      assert before =~ ~s(id="work-item-tab-output-verification")
      assert before =~ "Rows of verification"
      assert section =~ ~s(id="work-item-tab-output-demo-evidence")
      assert section =~ "Rows of demo-evidence"
      assert section =~ "Agents&#39; working documents (1)"
    end
  end

  describe "the order of a stage tab's frames" do
    test "Build's and Verify's tabs: Open questions after the outputs, decisions and gate" do
      decision = %{
        id: "q1",
        number: 1,
        text: "Which store keeps the orders?",
        context: nil,
        options: [
          %{title: "Postgres", explanation: "The orders stay with the shop's data."},
          %{title: "Redis", explanation: "The other services use Redis."}
        ],
        state: :decided,
        decision: %{option: "Redis", reason: "The other services use Redis.", run: 4, at: nil},
        asked_run: 4,
        run: 4,
        stage_id: @build,
        answer: nil,
        history: [],
        follows: []
      }

      for {name, type} <- [{"Build", "build-report"}, {"Verify", "verification"}] do
        assigns = %{name: name, type: type, decision: decision}

        html =
          rendered_to_string(~H"""
          <ApiaryWeb.WorkItemComponents.stage_tab
            stage={%{name: @name, outputs: [@type]}}
            work_item={%{number: 1, status: :confirm, run: nil}}
            outputs={[%{type: @type, version: 1, open: true, read: nil}]}
            questions={[@decision]}
            waiting={false}
            current
            round_gate
            can_change
            can_send
          >
            <:open_questions>
              <section id="work-item-tab-questions-open"></section>
            </:open_questions>
          </ApiaryWeb.WorkItemComponents.stage_tab>
          """)

        at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
        assert at.("work-item-tab-output-#{type}") < at.("work-item-tab-decisions"), name
        assert at.("work-item-tab-decisions") < at.("work-item-tab-gate"), name
        assert at.("work-item-tab-gate") < at.("work-item-tab-questions-open"), name
      end
    end
  end

  describe "the spend's line with a note, in a stage with feedback" do
    test "the line names the stage, and Confirm starts the workflow that the note starts", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{
        "sequence" => [
          %{"workflow" => "build-it", "when" => %{"feedback" => "new"}},
          %{"workflow" => "shape-a-ticket"}
        ]
      })

      # No feedback at Shape's entry: build-it is passed over, and shape-a-ticket stops.
      work_item = at_shape!(scope)
      assert %{workflow: "shape-a-ticket"} = newest_run(work_item)
      work_item = stopped!(work_item)
      assert %WorkItem{stage_state: :escalated} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      view
      |> form("#work-item-stage-escalation-form", %{"note" => ""})
      |> render_submit(%{"how" => "another_round"})

      assert has_element?(view, "#spend-dialog-line", "Starts Shape on ")

      # A note is feedback: the line stays on Shape, and Confirm starts build-it.
      view |> form("#spend-dialog-form") |> render_change(%{"note" => "Use the new format."})
      assert has_element?(view, "#spend-dialog-line", "Starts Shape on ")

      view
      |> form("#spend-dialog-form", %{"note" => "Use the new format."})
      |> render_submit()

      assert %{workflow: "build-it", stage_entry: 0} = newest_run(work_item)
    end

    test "where the act with no note starts no run, the dialog shows no line for it", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{
        "sequence" => [%{"workflow" => "build-it", "when" => %{"feedback" => "new"}}],
        "outputs" => []
      })

      # Shape passes build-it over and waits at its gate; Request changes with no note
      # passes it over again and starts no run.
      work_item = at_shape!(scope)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      assert Stages.starts_in(work_item, :request_changes) == :none
      assert Stages.starts_in(work_item, :request_changes, true) == {:run, "build-it", "Shape"}

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      view |> element("#work-item-stage-gate-ask-changes") |> render_click()

      view
      |> form("#work-item-stage-gate-changes", %{"note" => "Use the new format."})
      |> render_submit()

      assert has_element?(view, "#spend-dialog-line", "Starts Shape on ")

      view |> form("#spend-dialog-form") |> render_change(%{"note" => ""})
      assert has_element?(view, "#spend-dialog")
      refute has_element?(view, "#spend-dialog-line")
      refute render(view) =~ "Starts the next run of"
    end

    test "Request changes with no note or a blank one fails with its fix line", %{scope: scope} do
      process!(scope, %{
        "sequence" => [%{"workflow" => "build-it", "when" => %{"feedback" => "new"}}],
        "outputs" => []
      })

      work_item = at_shape!(scope)

      for note <- [nil, " "] do
        assert {:error, :note_missing} =
                 Stages.request_changes(scope, work_item, note, nil, expect_stage: @shape)

        assert ApiaryWeb.WorkItemLive.Show.refused(:note_missing, nil) ==
                 "Add a note that says what to change."
      end

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
    end
  end

  describe "the spend's line of Approve and Move back on a stage's tab" do
    @people_gate %{"kind" => "person", "approvers" => "members"}

    # Build with `sequence`, no inputs and no outputs, and a gate of every member.
    defp build_with(sequence),
      do: %{"inputs" => [], "outputs" => [], "sequence" => sequence, "gate" => @people_gate}

    test "Approve with a track names the run on that track, which the dialog starts", %{
      conn: conn,
      scope: scope
    } do
      tracks = ["standard", "fast-track"]

      process!(
        scope,
        %{"gate" => Map.put(@people_gate, "tracks", tracks)},
        build_with([
          %{"workflow" => "build-it", "when" => %{"track" => "fast-track"}},
          %{"workflow" => "shape-a-ticket"}
        ]),
        %{},
        %{"tracks" => tracks}
      )

      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      view
      |> form("#work-item-stage-gate-approve")
      |> render_submit(%{"track" => "fast-track"})

      assert has_element?(view, "#spend-dialog-line", "Starts Build on ")
      view |> form("#spend-dialog-form") |> render_submit()

      assert %{workflow: "build-it", stage_id: @build} = newest_run(work_item)
    end

    # Shape approves itself. The note of the escalation's Move back stays open until Build
    # is approved, so Build's build-it runs on it; a member's move's note would close with
    # Shape's approval.
    test "the escalation's Move back names the run that its note starts", %{
      conn: conn,
      scope: scope
    } do
      process!(
        scope,
        %{"sequence" => [], "gate" => %{"kind" => "none"}, "outputs" => []},
        build_with([
          %{"workflow" => "build-it", "when" => %{"feedback" => "new"}},
          %{"workflow" => "shape-a-ticket"}
        ])
      )

      work_item = at_shape!(scope)
      assert %{workflow: "shape-a-ticket", stage_id: @build} = newest_run(work_item)
      work_item = stopped!(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @build))

      view
      |> form("#work-item-stage-escalation-form", %{"note" => "Use the new format."})
      |> put_submitter("#work-item-stage-escalation-move-#{@shape}")
      |> render_submit()

      assert has_element?(view, "#spend-dialog-line", "Starts Build on ")
      view |> form("#spend-dialog-form", %{"note" => "Use the new format."}) |> render_submit()

      assert %{workflow: "build-it", stage_id: @build} = newest_run(work_item)
    end

    test "a move to a later stage opens no dialog: the act refuses it", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, %{}, build_with([%{"workflow" => "build-it"}]))
      work_item = at_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      render_hook(view, "stage_move", %{
        "number" => Integer.to_string(work_item.number),
        "seen" => @shape,
        "stage" => @build,
        "note" => ""
      })

      refute has_element?(view, "#spend-dialog")
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
    end
  end

  describe "a review's verdict of a kind Qory Apiary does not know" do
    @kind "approve-with-conditions"
    @email "The order confirmation email still shows the total before the voucher."
    @email_fix "Use the discounted total in the confirmation email."
    @voucher "An expired voucher stays in the basket until payment."

    # A work item taken in from a Backlog ticket, at Shape, whose run wrote the spec, then
    # `questions` where `asks` has some, then a verdict of the kind @kind with `points`. The
    # work item and its ticket.
    defp unknown_kind!(scope, points, asks \\ []) do
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          if asks != [], do: push_result!(run, registered, questions_result(asks))

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              reload(work_item),
              "verdict",
              %{"verdict" => @kind, "points" => points},
              stage_id: run.stage_id
            )
        end)
        |> reload()

      {work_item, ticket}
    end

    defp two_problems!(scope) do
      unknown_kind!(scope, [
        %{"text" => @email, "action" => "run_again", "fix" => @email_fix},
        %{"text" => @voucher, "action" => "run_again"}
      ])
    end

    defp line(view, selector) do
      view
      |> element(selector)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    # The verdict the work item's next run reads, as the run API serves it.
    defp served_verdict(work_item) do
      {:ok, document} =
        work_item |> Stages.counted_verdict_version() |> Stages.Artifacts.stored_json()

      document
    end

    test "is stored, and the stage waits for a person", %{scope: scope} do
      {work_item, _ticket} = two_problems!(scope)

      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      assert [%Stages.Escalation{cause: :escalate, resolution: nil, points: [_, _]}] =
               Repo.all(from e in Stages.Escalation, where: e.work_item_id == ^work_item.id)

      assert %{"verdict" => @kind, "points" => [%{"text" => @email}, %{"text" => @voucher}]} =
               served_verdict(work_item)
    end

    test "the block and the card: what the review found, and what each button does", %{
      conn: conn,
      scope: scope
    } do
      {work_item, _ticket} = two_problems!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert line(view, "#work-item-needs-h") == "Your decision on Shape"

      assert line(view, "#work-item-needs-found") ==
               "The review of Shape found 2 problems outside the acceptance criteria."

      assert line(view, "#work-item-needs-point-1-text") == @email
      assert line(view, "#work-item-needs-point-1-needs") == "To fix: " <> @email_fix
      assert line(view, "#work-item-needs-point-2-text") == @voucher
      refute has_element?(view, "#work-item-needs-point-2-needs")

      assert line(view, "#work-item-needs-kind") ==
               "The review sent the result #{@kind}, which this Qory Apiary does not know, " <>
                 "so Shape waits for you."

      assert has_element?(view, "#work-item-needs-kind code", @kind)

      assert line(view, "#work-item-stage-escalation-accept-line") ==
               "Shape counts as passed, and these 2 problems stay open."

      assert has_element?(view, "#work-item-stage-escalation-move-#{@explore}", "Explore")

      assert has_element?(
               view,
               "#work-item-stage-escalation-move-#{@shape}",
               "Shape, from its first step"
             )

      assert line(view, "#work-item-stage-escalation-move-line") ==
               "The stage you pick starts again, and the agent gets these 2 problems."
    end

    test "one problem: the singular lines", %{conn: conn, scope: scope} do
      {work_item, _ticket} =
        unknown_kind!(scope, [%{"text" => @voucher, "action" => "run_again"}])

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert line(view, "#work-item-needs-found") ==
               "The review of Shape found 1 problem outside the acceptance criteria."

      assert line(view, "#work-item-stage-escalation-accept-line") ==
               "Shape counts as passed, and this problem stays open."

      assert line(view, "#work-item-stage-escalation-move-line") ==
               "The stage you pick starts again, and the agent gets this problem."
    end

    test "a point that asks: Needs your answer, linked to the question", %{
      conn: conn,
      scope: scope
    } do
      {work_item, _ticket} =
        unknown_kind!(
          scope,
          [
            %{"text" => @email, "action" => "run_again", "fix" => @email_fix},
            %{"text" => @voucher, "action" => "answer", "question" => "q1"}
          ],
          ["Should an expired voucher come off the basket?"]
        )

      assert work_item.stage_state == :waiting_answers
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      href = questions(scope, work_item.number) <> "#work-item-questions-question-1"

      assert line(view, "#work-item-needs-h") == "Your decision on Shape"

      # A point needs an answer: the line has the step that answers it.
      assert line(view, "#work-item-needs-found") ==
               "The review of Shape found 2 problems outside the acceptance criteria. " <>
                 "Answer question 1, then click Send answers: Shape runs again on both."

      assert line(view, "#work-item-needs-point-1-needs") == "To fix: " <> @email_fix
      assert line(view, "#work-item-needs-point-2-text") == @voucher
      assert line(view, "#work-item-needs-point-2-needs") == "Needs your answer: question 1"
      assert has_element?(view, ~s|#work-item-needs-point-2-needs a[href="#{href}"]|)

      assert line(view, "#work-item-needs-point-2-question") ==
               "Should an expired voucher come off the basket?"

      assert has_element?(view, "#work-item-needs-kind", @kind)
    end

    test "a verdict escalate keeps the block it has", %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)

      work_item
      |> end_run!(fn run, _registered ->
        push!(run, work_item, "spec", "## The spec text")

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            reload(work_item),
            "verdict",
            %{
              "verdict" => "escalate",
              "points" => [%{"text" => @voucher, "action" => "run_again"}]
            },
            stage_id: run.stage_id
          )
      end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert line(view, "#work-item-needs-h") == "Your decision on Shape"
      refute has_element?(view, "#work-item-needs-found")
      refute has_element?(view, "#work-item-needs-kind")
      refute has_element?(view, "#work-item-stage-escalation-accept-line")
      refute has_element?(view, "#work-item-stage-escalation-move-line")
    end

    test "Accept as it is: Shape counts as passed, and the problems stay open", %{
      conn: conn,
      scope: scope
    } do
      {work_item, _ticket} = two_problems!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      render_hook(view, "stage_resolve", %{
        "number" => "#{work_item.number}",
        "seen" => @shape,
        "how" => "accept",
        "note" => ""
      })

      confirm_spend(view)

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)

      assert %{"verdict" => @kind, "points" => [_, _]} = served_verdict(reload(work_item))
    end

    test "Move back: the stage picked starts again, and its run gets the problems", %{
      conn: conn,
      scope: scope
    } do
      {work_item, _ticket} = two_problems!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      render_hook(view, "stage_resolve", %{
        "number" => "#{work_item.number}",
        "seen" => @shape,
        "how" => "move_back",
        "stage" => @explore,
        "note" => ""
      })

      confirm_spend(view)

      assert %WorkItem{stage_id: @explore} = work_item = reload(work_item)
      assert %DispatchRun{stage_id: @explore} = newest_run(work_item)
      assert %{"verdict" => @kind, "points" => [_, _]} = served_verdict(work_item)
    end

    test "Close: the work item ends, and Take in again brings it back", %{
      conn: conn,
      scope: scope
    } do
      {work_item, ticket} = two_problems!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      view |> element("#work-item-head-close") |> render_click()

      assert has_element?(
               view,
               "#work-item-close",
               "To bring it back, use Take in again in the Backlog."
             )

      view |> element("#work-item-close-go") |> render_click()
      assert %WorkItem{state: :closed} = Repo.get!(WorkItem, work_item.id)

      assert {:ok, _again} =
               WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      assert %WorkItem{state: :exploring, take_in: 2} = Repo.get!(WorkItem, work_item.id)
    end
  end
end

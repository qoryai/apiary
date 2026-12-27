defmodule ApiaryWeb.WorkItemLive.OutputFrameTest do
  @moduledoc """
  The output frame on the tab of a stage that outputs a delivered type
  (`ApiaryWeb.OutputComponents.frame/1`): one frame in place of the frame of the type,
  headed with the type's words, with a row for each run that stored a version of any
  target, newest first, one widget for each member of the type's schema, and the usual
  frame of the type where the work item's process version delivers no type.

  The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  not async.
  """
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.NodesFixtures, only: [collection_fixture: 2]
  import Apiary.OrganisationsFixtures, only: [with_domain: 2]
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, QoryHarnessFixture, Repo, WorkItems}
  alias Apiary.Processes.Version, as: ProcessVersion
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]
  @moduletag :tmp_dir

  @shape "st_p9w5cvh311"
  @head String.duplicate("a1", 20)
  @base String.duplicate("9f", 20)
  @change String.duplicate("4c", 20)
  @fix String.duplicate("7e", 20)
  @plan """
  ## Deliverables

  | Id | Change | Criteria | Files | Check |
  |---|---|---|---|---|
  | d-2 | Show the dates at checkout | AC-2, "Shown" | `src/page.tsx` | scenario-1 |
  """

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope, tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    workspace = scope.workspace

    :ok =
      Processes.record_declared(
        workspace,
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++
          ~w(shape-a-ticket build-it)
      )

    for workflow <- ~w(shape-a-ticket build-it) do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    # The workspace's types: `pull-request` with a schema that takes any object, used only
    # where a run's harness record has no entry of the type, and the build plan.
    Repo.delete_all(
      from t in Apiary.Artifacts.Type,
        where: t.workspace_id == ^workspace.id and t.name in ["pull-request", "build-plan"]
    )

    for {name, attrs} <- [
          {"pull-request",
           %{"base_view" => "structured", "json_schema" => %{"type" => "object"}}},
          {"build-plan",
           %{"base_view" => "document", "size_limit" => 1_048_576, "max_files" => 1}}
        ] do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, Map.put(attrs, "name", name))
    end

    :ok
  end

  # The default process with Shape running a workflow and outputting the pull request type.
  # With `delivered`, the harness record of the process version delivers `pull-request`
  # with the harness's schema. `opts`: `source`, the record's `source`.
  defp process!(scope, delivered, opts \\ []) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" => [%{"type" => "pull-request", "required" => false}],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        stage ->
          stage
      end)

    {:ok, version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    template!(scope, delivered, opts)
    version
  end

  defp template!(scope, delivered, opts) do
    template = %{"commit" => String.duplicate("a", 40)}

    template =
      if delivered,
        do: Map.put(template, "artifact_types", [delivered_entry()]),
        else: template

    template =
      if opts[:source], do: Map.put(template, "source", opts[:source]), else: template

    {_n, _rows} =
      Repo.update_all(from(v in ProcessVersion, where: v.workspace_id == ^scope.workspace.id),
        set: [template: template]
      )

    :ok
  end

  defp delivered_entry,
    do: %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => QoryHarnessFixture.pull_request_schema()
    }

  defp at_shape!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
    Repo.get!(WorkItem, work_item.id)
  end

  defp stage_path(scope, work_item),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/stages/#{@shape}"

  defp reference(path, collection \\ "northwind/storefront"),
    do: %{
      "collection" => collection,
      "address" => %{"system" => "git.example.com", "path" => path}
    }

  defp pull_request(overrides \\ %{}) do
    Map.merge(
      %{
        "target" => reference("northwind/storefront"),
        "title" => "Show delivery dates at checkout",
        "text" => "Each delivery option at checkout shows the date the order arrives.",
        "commits" => [reference(@change), reference(@fix), reference(@head)],
        "head" => reference(@head),
        "base" => reference(@base),
        "branch" => "qory/wi_qk5p97dt9vdq39a2",
        "base_branch" => "main",
        "steps" => [
          %{"commit" => @change, "step" => "deliverable:d-2"},
          %{"commit" => @fix, "step" => "fix:f1"},
          %{"commit" => @head, "step" => "fix:f2"}
        ],
        "draft" => true
      },
      overrides
    )
  end

  defp page(ctx, work_item), do: live(ctx.conn, stage_path(ctx.scope, work_item))

  defp push!(run, work_item, type, filename, content_type, binary, opts \\ []) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        work_item,
        type,
        [%{filename: filename, content_type: content_type, binary: binary}],
        [stage_id: @shape] ++ opts
      )

    version
  end

  # A version of the pull request, named after its target as qory names a delivered version.
  defp submission!(run, work_item, value \\ pull_request(), name \\ "t-1f3a9c") do
    push!(
      run,
      work_item,
      "pull-request",
      "pull-request.json",
      "application/json",
      Jason.encode!(value),
      name: name
    )
  end

  # A run of the work item at Shape, live, with a registered run, under the work item's
  # process version. The fixture's attempts stop at 3, so the run takes the attempt the
  # fixture allows and moves to a higher one.
  defp shape_run!(work_item) do
    taken =
      Repo.all(
        from d in Apiary.Dispatches.DispatchRun,
          where: d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in,
          select: d.attempt
      )

    free = Enum.find(1..3, &(&1 not in taken))

    %{dispatch_run: run, run: registered} =
      explore_run_fixture(work_item, state: :handed_over, attempt: free)

    {1, _rows} =
      Repo.update_all(from(d in Apiary.Dispatches.DispatchRun, where: d.id == ^run.id),
        set: [
          stage_id: @shape,
          attempt: 100 + rem(System.unique_integer([:positive, :monotonic]), 800),
          of: 1000,
          process_version_id: Processes.version_for(work_item).id
        ]
      )

    %{dispatch_run: Repo.reload!(run), run: registered}
  end

  # Two runs of the work item that stored a pull request each, the second after the first,
  # and the plan the first stored before it.
  defp two_runs!(work_item) do
    %{dispatch_run: first, run: first_run} = shape_run!(work_item)
    %{dispatch_run: second, run: second_run} = shape_run!(work_item)

    for run <- [first, second] do
      Repo.insert!(%Apiary.Harnesses.RunHarness{
        dispatch_run_id: run.id,
        state: :resolved,
        origin: :none,
        plan_type: "build-plan"
      })
    end

    push!(first, work_item, "build-plan", "build-plan.md", "text/markdown", @plan)
    one = submission!(first, work_item)

    two =
      submission!(
        second,
        work_item,
        pull_request(%{
          "base" => reference(@head),
          "commits" => [reference(@fix)],
          "head" => reference(@fix),
          "steps" => [%{"commit" => @fix, "step" => "fix:f3"}]
        })
      )

    %{
      one: one,
      two: two,
      first_run: first_run,
      second_run: second_run,
      first: first,
      second: second
    }
  end

  @frame "#work-item-tab-output-pull-request"

  test "the tab has one frame headed Pull request, with a row for each run, newest first", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)

    %{
      one: one,
      two: two,
      first_run: first_run,
      second_run: second_run,
      first: first,
      second: second
    } =
      two_runs!(work_item)

    {:ok, view, html} = page(ctx, work_item)

    assert has_element?(view, "#{@frame}-h", "Pull request")
    assert has_element?(view, "#{@frame} .q-xp-cap", "Newest first")

    ids =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#{@frame}-list > ul > li")
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

    assert ids == [
             "work-item-tab-output-pull-request-#{two.public_id}",
             "work-item-tab-output-pull-request-#{one.public_id}"
           ]

    run_path = fn run ->
      ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/runs/#{run.number}"
    end

    assert has_element?(
             view,
             ~s(#{@frame}-#{one.public_id} a[href="#{run_path.(first_run)}"]),
             "Attempt #{first.attempt}"
           )

    assert has_element?(
             view,
             ~s(#{@frame}-#{two.public_id} a[href="#{run_path.(second_run)}"]),
             "Attempt #{second.attempt}"
           )
  end

  test "a row has a widget for each member, labelled with the member's title", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{one: one, two: two, first: first_dispatch} = two_runs!(work_item)

    {:ok, view, _html} = page(ctx, work_item)

    first = "#{@frame}-#{one.public_id}"
    assert has_element?(view, "#{first}-m0", "northwind/storefront")
    assert has_element?(view, "#{first}-m1", "Show delivery dates at checkout")
    assert has_element?(view, "#{first}-m2", "Each delivery option at checkout")
    assert has_element?(view, "#{first}-m4", "qory/wi_qk5p97dt9vdq39a2")
    assert has_element?(view, "#{first}-m5", "main")

    labels =
      view
      |> element(first)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("dt")
      |> Enum.map(&LazyHTML.text/1)

    assert labels == ["Target", "Title", "Description", "Commits", "Branch", "Base branch"]

    assert has_element?(view, "#{first}-m3-fold", "3 commits")
    assert has_element?(view, "#{first}-m3-base", "9f9f9f9")
    assert has_element?(view, "#{first}-m3-base", "Builds on: where the branch starts")
    assert has_element?(view, "#{first}-m3-c0", "d-2 · Show the dates at checkout")
    assert has_element?(view, "#{first}-m3-c1", "Fix of review finding f1")
    assert has_element?(view, "#{first}-m3-c2 .badge", "Head")
    refute has_element?(view, "#{first}-m3-c0 .badge")

    # The second run's base is where the first run's pull request ends.
    second = "#{@frame}-#{two.public_id}"

    assert has_element?(
             view,
             "#{second}-m3-base",
             "Builds on: the head of attempt #{first_dispatch.attempt}"
           )

    refute has_element?(view, "#{first}-delivered")
  end

  test "no row shows the draft member", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    version = submission!(run, work_item)

    {:ok, view, _html} = page(ctx, work_item)

    row = "#{@frame}-#{version.public_id}"
    refute has_element?(view, "#{row} dt", "Draft")
    refute has_element?(view, "#{row} dd", "Yes")
  end

  test "an older row is a closed line, and the newest becomes one when a run stores another",
       ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{one: one, two: two} = two_runs!(work_item)

    {:ok, view, _html} = page(ctx, work_item)

    first = "#{@frame}-#{one.public_id}"
    second = "#{@frame}-#{two.public_id}"
    assert has_element?(view, "#{first} > #{first}-fold:not([open]) #{first}-m3-fold[open]")
    refute has_element?(view, "#{first}-fold > summary", "northwind/storefront")
    refute has_element?(view, "#{second}-fold")
    assert has_element?(view, "#{second}-m3-fold[open]")

    %{dispatch_run: third_run} = shape_run!(work_item)
    third = submission!(third_run, work_item)
    render(view)

    refute has_element?(view, "#{@frame}-#{third.public_id}-fold")
    assert has_element?(view, "#{@frame}-#{third.public_id}-m3-fold[open]")

    for row <- [first, second] do
      assert has_element?(view, "#{row} > #{row}-fold:not([open]) #{row}-m3-fold[open]")
    end
  end

  test "a run that stored two versions has one row, with the last one's text and commits",
       ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)

    earlier =
      submission!(
        run,
        work_item,
        pull_request(%{
          "text" => "The dates show at checkout.",
          "commits" => [reference(@change)],
          "head" => reference(@change)
        })
      )

    last = submission!(run, work_item)

    {:ok, view, _html} = page(ctx, work_item)

    row = "#{@frame}-#{last.public_id}"
    refute has_element?(view, "#{@frame}-#{earlier.public_id}")
    refute has_element?(view, "#{row}-fold")
    assert has_element?(view, row, "Each delivery option at checkout")
    assert has_element?(view, "#{row}-m3-fold > summary", "3 commits")
  end

  # The adapter of the run's target declares `links`, and its target of the collection
  # `northwind/storefront` is at `path`.
  defp links!(run, links, path \\ "northwind/storefront") do
    target = Repo.get!(Apiary.Runs.Target, run.target_id)

    target
    |> Ecto.Changeset.change(
      collection_external_ref: "northwind/storefront",
      system: path && "git.example.com",
      path: path
    )
    |> Repo.update!()

    Apiary.Nodes.Node
    |> Repo.get!(target.adapter_id)
    |> Ecto.Changeset.change(links: links)
    |> Repo.update!()
  end

  @commit_links [
    %{
      "system" => "git.example.com",
      "template" => "https://git.example.com/{collection_path}/commit/{path}"
    }
  ]

  test "each commit and the base link to their page, before a delivery too, and the target is text",
       ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    links!(run, @commit_links)
    version = submission!(run, work_item)

    {:ok, view, _html} = page(ctx, work_item)

    commits = "#{@frame}-#{version.public_id}-m3"
    href = &~s(a[href="https://git.example.com/northwind/storefront/commit/#{&1}"])
    assert has_element?(view, "#{commits}-base #{href.(@base)}", "9f9f9f9")
    assert has_element?(view, "#{commits}-c0 #{href.(@change)}", "4c4c4c4")
    assert has_element?(view, "#{commits}-c2 #{href.(@head)}", "a1a1a1a")
    refute has_element?(view, "#{@frame}-#{version.public_id}-delivered")

    target = "#{@frame}-#{version.public_id}-m0"
    assert has_element?(view, target, "northwind/storefront")
    refute has_element?(view, "#{target} a")
  end

  test "a commit is text where its target has no stored path, and on another system", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    links!(run, @commit_links, nil)

    other = put_in(reference(@change), ["address", "system"], "code.example.com")
    version = submission!(run, work_item, pull_request(%{"commits" => [other, reference(@head)]}))
    commits = "#{@frame}-#{version.public_id}-m3"

    {:ok, view, _html} = page(ctx, work_item)
    assert has_element?(view, "#{commits}-c1", "a1a1a1a")
    refute has_element?(view, "#{commits}-fold a")

    links!(run, @commit_links)
    {:ok, view, _html} = page(ctx, work_item)
    assert has_element?(view, "#{commits}-c0", "4c4c4c4")
    refute has_element?(view, "#{commits}-c0 a")
    assert has_element?(view, "#{commits}-c1 a", "a1a1a1a")
  end

  test "a commit is text where the integration has no link template", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)

    version =
      submission!(
        run,
        work_item,
        pull_request(%{
          "commits" => [reference(@head)],
          "steps" => [%{"commit" => @head, "step" => "fix:f1"}]
        })
      )

    {:ok, view, _html} = page(ctx, work_item)

    commit = "#{@frame}-#{version.public_id}-m3-c0"
    assert has_element?(view, commit, "a1a1a1a")
    refute has_element?(view, "#{commit} a")
    assert has_element?(view, "#{commit} .badge", "Head")
  end

  test "140 commits show the newest 99 and the head, and count the rest as earlier", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)

    id = fn number ->
      (number |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(7, "0")) <>
        String.duplicate("0", 33)
    end

    commits = Enum.map(1..139, &reference(id.(&1))) ++ [reference(@head)]

    version =
      submission!(run, work_item, pull_request(%{"commits" => commits, "steps" => []}))

    {:ok, view, _html} = page(ctx, work_item)

    fold = "#{@frame}-#{version.public_id}-m3"
    assert has_element?(view, "#{fold}-fold", "140 commits")
    assert has_element?(view, "#{fold}-earlier", "40 earlier commits")
    assert has_element?(view, "#{fold}-c0", "0000029")
    refute render(view) =~ "0000028"
    assert has_element?(view, "#{fold}-c98")
    assert has_element?(view, "#{fold}-c99 .badge", "Head")
    refute has_element?(view, "#{fold}-c100")
  end

  test "a run whose review did not pass says its version was not sent", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    version = submission!(run, work_item)

    push!(
      run,
      work_item,
      "verdict",
      "verdict.json",
      "application/json",
      Jason.encode!(%{"verdict" => "changes-requested"})
    )

    {:ok, view, _html} = page(ctx, work_item)

    assert has_element?(
             view,
             "#{@frame}-#{version.public_id}-unsent",
             "Not sent, because the review of this version did not pass."
           )
  end

  test "a stored string is text, never markup", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)

    evil = "<script>alert(1)</script>"

    version =
      submission!(
        run,
        work_item,
        pull_request(%{
          "title" => evil,
          "branch" => evil,
          "steps" => [%{"commit" => @head, "step" => "deliverable:<b>x</b>"}]
        })
      )

    {:ok, view, html} = page(ctx, work_item)

    refute html =~ "<script>alert(1)"
    refute html =~ "<b>x</b>"
    assert has_element?(view, "#{@frame}-#{version.public_id}-m1", "<script>alert(1)</script>")
  end

  test "a process version that delivers no type keeps the frame of the type", ctx do
    process!(ctx.scope, false)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    submission!(run, work_item)

    {:ok, view, _html} = page(ctx, work_item)

    frame = "#{@frame}--t-1f3a9c--"
    assert has_element?(view, "#{frame}-h", "Pull request")
    refute has_element?(view, "#{frame}-list > ul > li[id*=\"-m0\"]")
    assert has_element?(view, "#{frame} .q-xp-cap", "Version 1")
  end

  test "the versions of two targets show in one frame, newest first", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: run} = shape_run!(work_item)
    one = submission!(run, work_item)

    two =
      submission!(
        run,
        work_item,
        pull_request(%{"target" => reference("northwind/warehouse", "northwind/warehouse")}),
        "t-2b7d4e"
      )

    {:ok, view, html} = page(ctx, work_item)

    ids =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#{@frame}-list > ul > li")
      |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

    assert ids == [
             "work-item-tab-output-pull-request-#{two.public_id}",
             "work-item-tab-output-pull-request-#{one.public_id}"
           ]

    assert has_element?(view, "#{@frame}-#{two.public_id}-m0", "northwind/warehouse")
    refute has_element?(view, "#{@frame}--t-1f3a9c--")
    refute has_element?(view, "#{@frame}--t-2b7d4e--")
  end

  test "the newest version of each target is open, and an older one's line has its target",
       ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{dispatch_run: first} = shape_run!(work_item)
    %{dispatch_run: second} = shape_run!(work_item)

    warehouse =
      pull_request(%{"target" => reference("northwind/warehouse", "northwind/warehouse")})

    [old_one, old_two, one, two] =
      for run <- [first, second],
          {value, name} <- [{pull_request(), "t-1f3a9c"}, {warehouse, "t-2b7d4e"}],
          do: submission!(run, work_item, value, name)

    {:ok, view, _html} = page(ctx, work_item)

    for version <- [one, two],
        do: refute(has_element?(view, "#{@frame}-#{version.public_id}-fold"))

    for {version, target} <- [{old_one, "northwind/storefront"}, {old_two, "northwind/warehouse"}] do
      fold = "#{@frame}-#{version.public_id}-fold"
      assert has_element?(view, "#{fold}:not([open]) > summary", target)
    end
  end

  test "a row stored at a stage of another process of a v2 file shows that stage's name", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    %{"stages" => [%{"id" => fix, "name" => name}]} = fix_process_fixture(ctx.scope.workspace)
    %{dispatch_run: first} = shape_run!(work_item)
    %{dispatch_run: second} = shape_run!(work_item)
    submission!(first, work_item)
    version = submission!(second, work_item)

    {1, _rows} =
      Repo.update_all(from(v in Artifacts.Version, where: v.id == ^version.id),
        set: [stage_id: fix]
      )

    {:ok, view, _html} = page(ctx, work_item)

    assert has_element?(view, "#{@frame}-#{version.public_id} span", "#{name} · ")
  end

  test "the record's artifacts list the pull request", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    two_runs!(work_item)

    {:ok, view, _html} = page(ctx, work_item)

    assert has_element?(view, "#work-item-record", "pull request v2")
    refute has_element?(view, "#work-item-record", "t-1f3a9c")
  end

  test "the Ticket tab's record lists the pull request the same way", ctx do
    process!(ctx.scope, true)
    work_item = at_shape!(ctx.scope)
    two_runs!(work_item)

    {:ok, view, _html} =
      live(
        ctx.conn,
        ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/work/#{work_item.number}/ticket"
      )

    assert has_element?(view, "#work-item-record", "pull request v2")
    refute has_element?(view, "#work-item-record", "t-1f3a9c")
  end

  describe "the Delivered row" do
    defp deliver!(version, set) do
      {1, _rows} =
        Repo.update_all(from(v in Artifacts.Version, where: v.id == ^version.id), set: set)
    end

    defp stored_version!(ctx) do
      process!(ctx.scope, true)
      work_item = at_shape!(ctx.scope)
      %{dispatch_run: run} = shape_run!(work_item)
      submission!(run, work_item)
    end

    test "a version sent to the destination says it waits", ctx do
      version = stored_version!(ctx)
      deliver!(version, delivery: :sent)

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      assert has_element?(
               view,
               "#{@frame}-#{version.public_id}-delivered",
               "Sent, waiting for the destination"
             )
    end

    test "a delivered version shows its action alone, and the table of what was applied",
         ctx do
      version = stored_version!(ctx)
      collection = collection_fixture(ctx.scope, target_system: "git.example.com")

      {1, _rows} =
        Repo.update_all(
          from(n in Apiary.Nodes.Node, where: n.id == ^collection.adapter_id),
          set: [applied_titles: %{"pull-request" => "Changed file"}]
        )

      deliver!(version,
        delivery: :delivered,
        delivery_adapter_id: collection.adapter_id,
        delivery_reply: %{
          "action" => "created",
          "address" => %{"ref" => "34", "url" => "https://git.example.com/pulls/34"},
          "applied" => [
            %{
              "item" => reference("src/page.tsx"),
              "before" => "draft",
              "now" => "ready"
            }
          ]
        }
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      row = "#{@frame}-#{version.public_id}"
      assert has_element?(view, "#{row}-delivered", "Created")
      refute has_element?(view, "#{row}-delivered", "34")
      refute has_element?(view, "#{row}-delivered a")
      assert has_element?(view, "#{row} dt", "Applied")
      assert has_element?(view, "#{row}-applied th", "Changed file")
      assert has_element?(view, "#{row}-applied td", "src/page.tsx")
      assert has_element?(view, "#{row}-applied td", "draft")
      assert has_element?(view, "#{row}-applied td", "ready")
    end

    test "what the adapter applied links to its page, and the target is text", ctx do
      version = stored_version!(ctx)

      links!(Repo.get!(Apiary.Dispatches.DispatchRun, version.run_id), [
        %{"system" => "git.example.com", "template" => "https://git.example.com/{path}"}
      ])

      deliver!(version,
        delivery: :delivered,
        delivery_reply: %{
          "action" => "created",
          "applied" => [%{"item" => reference("northwind/storefront/labels/3"), "now" => "added"}]
        }
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      row = "#{@frame}-#{version.public_id}"
      href = "https://git.example.com/northwind/storefront/labels/3"
      assert has_element?(view, ~s(#{row}-applied a[href="#{href}"]))
      assert has_element?(view, "#{row}-m0", "northwind/storefront")
      refute has_element?(view, "#{row}-m0 a")
    end

    test "a failed version that keeps an earlier reply shows no table of what was applied",
         ctx do
      version = stored_version!(ctx)

      deliver!(version,
        delivery: :failed,
        delivery_failure: :target_removed,
        delivery_reply: %{
          "action" => "created",
          "applied" => [%{"item" => reference("src/page.tsx"), "now" => "ready"}]
        }
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      row = "#{@frame}-#{version.public_id}"

      assert has_element?(
               view,
               "#{row}-delivered",
               "Not delivered: the destination was removed."
             )

      refute has_element?(view, "#{row}-applied")
    end

    test "a failed delivery says why, with the target of the version", ctx do
      version = stored_version!(ctx)
      deliver!(version, delivery: :failed, delivery_failure: :target_gone)

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      assert has_element?(
               view,
               "#{@frame}-#{version.public_id}-delivered",
               "Not delivered: northwind/storefront no longer exists at the destination."
             )
    end

    test "an invalid version names the title of the member", ctx do
      version = stored_version!(ctx)

      deliver!(version,
        delivery: :failed,
        delivery_failure: :invalid,
        delivery_detail: "#/text"
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      assert has_element?(
               view,
               "#{@frame}-#{version.public_id}-delivered",
               "Not delivered: Description does not meet the delivery rules. If it fails again,"
             )
    end

    test "an invalid version with no titled member says the version fails", ctx do
      version = stored_version!(ctx)

      deliver!(version,
        delivery: :failed,
        delivery_failure: :invalid,
        delivery_detail: "#"
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      assert has_element?(
               view,
               "#{@frame}-#{version.public_id}-delivered",
               "Not delivered: the version does not meet the delivery rules. If it fails again,"
             )
    end

    test "an invalid version on the Qory harness sends the reader to support", ctx do
      version = stored_version!(ctx)
      deliver!(version, delivery: :failed, delivery_failure: :invalid, delivery_detail: "#/text")

      template!(ctx.scope, true, source: "qory")

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))

      assert has_element?(
               view,
               "#{@frame}-#{version.public_id}-delivered",
               "Description does not meet the delivery rules. If it fails again, contact support."
             )
    end

    test "a refusal shows the destination's reason under the cause", ctx do
      version = stored_version!(ctx)

      deliver!(version,
        delivery: :failed,
        delivery_failure: :refused,
        delivery_detail: "The branch is protected"
      )

      {:ok, view, _html} = page(ctx, Repo.get!(WorkItem, version_work_item(version)))
      row = "#{@frame}-#{version.public_id}-delivered"

      assert has_element?(view, "#{row} span", "Not delivered: the destination refused it")
      assert has_element?(view, "#{row} span", "The branch is protected")
    end

    defp version_work_item(version) do
      Repo.one!(
        from a in Artifacts.Artifact, where: a.id == ^version.artifact_id, select: a.work_item_id
      )
    end
  end

  describe "the words of the workspace's domain" do
    test "a software workspace reads Commits, Head and the head of the run", ctx do
      process!(ctx.scope, true)
      work_item = at_shape!(ctx.scope)
      %{two: two, first: first_dispatch} = two_runs!(work_item)

      {:ok, view, _html} = page(ctx, work_item)

      row = "#{@frame}-#{two.public_id}"

      assert has_element?(
               view,
               "#{row}-m3-base",
               "Builds on: the head of attempt #{first_dispatch.attempt}"
             )

      assert has_element?(view, "#{row}-m3-fold .badge", "Head")

      words = view |> element(@frame) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

      assert words =~ "Commits"
      refute words =~ "Latest"
      refute words =~ "Revisions"
      refute words =~ "the result of Run"
    end

    test "a workspace that is not a software factory reads the engine's words", ctx do
      process!(ctx.scope, true)
      work_item = at_shape!(ctx.scope)
      %{two: two, first: first_dispatch} = two_runs!(work_item)
      scope = with_domain(ctx.scope, "example")

      {:ok, view, _html} = live(ctx.conn, stage_path(scope, work_item))

      row = "#{@frame}-#{two.public_id}"

      assert has_element?(
               view,
               "#{row}-m3-base",
               "Builds on: the head of attempt #{first_dispatch.attempt}"
             )

      assert has_element?(view, "#{row}-m3-fold .badge", "Latest")
      assert has_element?(view, "#{row}-m3-fold", "1 revision")
    end
  end
end

defmodule ApiaryWeb.RunLive.ShowOutputTest do
  @moduledoc """
  The output block of a run's page, under the version list of Save the outputs: the row of
  each version of a delivered type that the run stored (`Apiary.OutputVersions`), one block
  for each, one widget for each member of the type's schema, and none for a run whose
  process version delivers no type. Not async: the store's root is the application's
  setting.
  """
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures, only: [with_domain: 2]
  import Apiary.RunEventsFixtures

  alias Apiary.{Artifacts, Processes, QoryHarnessFixture, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Processes.Version, as: ProcessVersion
  alias Apiary.Runs.Projector
  alias Apiary.Stages.GateDecision
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory
  @moduletag :tmp_dir

  @head String.duplicate("a1", 20)
  @base String.duplicate("9f", 20)
  @change String.duplicate("4c", 20)
  @primitives "https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/"

  setup :register_and_log_in_user

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)
    :ok
  end

  defp run_path(scope, run), do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

  # A run handed over, with its session started, and the process version it runs under
  # saved with `delivered`, the entries of the types it delivers, in its template.
  defp handed_over!(ctx, delivered) do
    pool = Apiary.NodesFixtures.pool_fixture(ctx.scope, name: "build-pool")
    %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(ctx.scope, pool)

    %{run: run, dispatch_run: dispatch_run} =
      Apiary.DispatchedRunsFixtures.handed_over_fixture(ctx.scope, key)

    work_item = Repo.get!(WorkItem, dispatch_run.work_item_id)
    version = Apiary.Processes.version_for(work_item)
    template = %{"commit" => String.duplicate("a", 40), "artifact_types" => delivered}

    {1, _rows} =
      Repo.update_all(from(v in ProcessVersion, where: v.id == ^version.id),
        set: [template: template]
      )

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
        set: [process_version_id: version.id]
      )

    # The workspace's `pull-request` type, with a schema that takes any object, used only
    # where the run's harness record has no entry of the type.
    Repo.delete_all(
      from t in Apiary.Artifacts.Type,
        where: t.workspace_id == ^work_item.workspace_id and t.name == "pull-request"
    )

    {:ok, _type} =
      Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
        "name" => "pull-request",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    events = [
      {1, "run.started", started_data()},
      {4, "session.started", session_started_data()},
      {5, "runtime.started", %{"session_id" => "session-0001"}}
    ]

    events_fixture(run, events)
    {:ok, run} = Projector.project(run)
    %{run: run, dispatch_run: Repo.reload!(dispatch_run), work_item: work_item}
  end

  defp pull_request_entry,
    do: %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => QoryHarnessFixture.pull_request_schema()
    }

  defp store!(run_ctx, value, type \\ "pull-request", name \\ "t-1f3a9c") do
    file = %{
      filename: "#{type}.json",
      content_type: "application/json",
      binary: Jason.encode!(value)
    }

    {:ok, version} =
      Artifacts.push({:run, run_ctx.dispatch_run}, run_ctx.work_item, type, [file], name: name)

    version
  end

  # An earlier attempt of the work item, which stored a pull request with the head `@head`.
  defp earlier_attempt!(run_ctx) do
    %{dispatch_run: earlier} =
      Apiary.WorkItemsFixtures.explore_run_fixture(run_ctx.work_item, state: :handed_over)

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^earlier.id),
        set: [process_version_id: Apiary.Processes.version_for(run_ctx.work_item).id]
      )

    earlier = Repo.reload!(earlier)
    store!(%{run_ctx | dispatch_run: earlier}, pull_request())
    earlier
  end

  # The block of the version `version`.
  defp block(version), do: "#prepare-machine-session-outputs-output-#{version.public_id}-row"

  defp reference(path),
    do: %{
      "collection" => "northwind/storefront",
      "address" => %{"system" => "git.example.com", "path" => path}
    }

  defp pull_request do
    %{
      "target" => reference("northwind/storefront"),
      "title" => "Show delivery dates at checkout",
      "text" => "Each delivery option at checkout shows the date the order arrives.",
      "commits" => [reference(@change), reference(@head)],
      "head" => reference(@head),
      "base" => reference(@base),
      "branch" => "qory/wi_qk5p97dt9vdq39a2",
      "base_branch" => "main",
      "steps" => [
        %{"commit" => @change, "step" => "deliverable:d-2"},
        %{"commit" => @head, "step" => "fix:f1"}
      ],
      "draft" => true
    }
  end

  test "Save the outputs has the output block under the version list", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    version = store!(run_ctx, pull_request())
    block = block(version)

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, "#prepare-machine-session-outputs dd", "Version 1")
    assert has_element?(lv, block, "Pull request v1")
    assert has_element?(lv, "#{block}-m0", "northwind/storefront")
    assert has_element?(lv, "#{block}-m1", "Show delivery dates at checkout")
    assert has_element?(lv, "#{block}-m4", "qory/wi_qk5p97dt9vdq39a2")
    assert has_element?(lv, "#{block}-m3-base", "9f9f9f9")
    assert has_element?(lv, "#{block}-m3-base", "Builds on: where the branch starts")
    assert has_element?(lv, "#{block}-m3-c0", "4c4c4c4")
    assert has_element?(lv, "#{block}-m3-c1 .badge", "Head")
    assert has_element?(lv, "#{block}-m3-fold[open]")
    refute has_element?(lv, "#{block} dt", "Draft")
  end

  # The adapter of the run's target has the link template `template` for `system`, and its
  # target of the collection `collection` is at `path` on that system.
  defp link!(run_ctx, system, template, collection, path) do
    target = Repo.get!(Apiary.Runs.Target, run_ctx.dispatch_run.target_id)

    target
    |> Ecto.Changeset.change(collection_external_ref: collection, system: system, path: path)
    |> Repo.update!()

    Apiary.Nodes.Node
    |> Repo.get!(target.adapter_id)
    |> Ecto.Changeset.change(links: [%{"system" => system, "template" => template}])
    |> Repo.update!()
  end

  test "a conversation links to its page where the integration has a template", ctx do
    reply = %{
      "name" => "reply",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => %{
        "type" => "object",
        "properties" => %{
          "conversation" => %{"title" => "Conversation", "$ref" => @primitives <> "reference"}
        }
      }
    }

    run_ctx = handed_over!(ctx, [reply])

    {:ok, _type} =
      Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
        "name" => "reply",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    template = "https://desk.example.com/conversations/{path}"
    link!(run_ctx, "desk.example.com", template, "returns", "queues/returns")

    conversation = %{
      "collection" => "returns",
      "address" => %{"system" => "desk.example.com", "path" => "48213"}
    }

    version = store!(run_ctx, %{"conversation" => conversation}, "reply")
    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    href = "https://desk.example.com/conversations/48213"
    assert has_element?(lv, ~s(#{block(version)}-m0 a[href="#{href}"]), "48213")
  end

  test "a commit links to its page where the integration has a template", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    template = "https://git.example.com/{collection_path}/commit/{path}"
    path = "northwind/storefront"
    link!(run_ctx, "git.example.com", template, path, path)

    version = store!(run_ctx, pull_request())
    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    href = "https://git.example.com/northwind/storefront/commit/#{@head}"
    assert has_element?(lv, ~s(#{block(version)}-m3-c1 a[href="#{href}"]), "a1a1a1a")
  end

  describe "a failed delivery" do
    # The version is of the first stage of the work item's process, "Explore".
    defp fail!(run_ctx, version, set) do
      [%{"id" => stage_id} | _] = Processes.version_for(run_ctx.work_item).document["stages"]

      {1, _rows} =
        Repo.update_all(from(v in Artifacts.Version, where: v.id == ^version.id),
          set: [delivery: :failed, stage_id: stage_id] ++ set
        )
    end

    defp delivered_words(lv, version),
      do:
        lv
        |> element("#{block(version)}-delivered")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()

    test "names the member and sends the reader to the harness's owner", ctx do
      run_ctx = handed_over!(ctx, [pull_request_entry()])
      version = store!(run_ctx, pull_request())
      fail!(run_ctx, version, delivery_failure: :invalid, delivery_detail: "#")

      {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

      words = delivered_words(lv, version)
      assert words =~ "Not delivered: the version does not meet the delivery rules."
      refute words =~ ~r/Run .* again/
      assert words =~ "ask whoever manages the workspace's harness to fix the output type."
    end

    test "sends the reader to support on the Qory harness", ctx do
      run_ctx = handed_over!(ctx, [pull_request_entry()])
      version = store!(run_ctx, pull_request())
      fail!(run_ctx, version, delivery_failure: :invalid, delivery_detail: "#")

      {1, _rows} =
        Repo.update_all(
          from(v in ProcessVersion, where: v.workspace_id == ^ctx.scope.workspace.id),
          set: [
            template: %{
              "commit" => String.duplicate("a", 40),
              "artifact_types" => [pull_request_entry()],
              "source" => "qory"
            }
          ]
        )

      {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

      assert delivered_words(lv, version) =~ "If it fails again, contact support."
    end

    test "names the stage in an unreachable destination's sentence", ctx do
      run_ctx = handed_over!(ctx, [pull_request_entry()])
      version = store!(run_ctx, pull_request())
      fail!(run_ctx, version, delivery_failure: :unreachable)

      {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

      words = delivered_words(lv, version)
      assert words =~ ~r/then run Explore again\. The destination did not answer\./
      refute words =~ "run the stage again"
    end
  end

  test "a version the run stores while the page is open reaches the block at once", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))
    refute has_element?(lv, "#prepare-machine-session-outputs")

    version = store!(run_ctx, pull_request())

    assert has_element?(lv, block(version), "Pull request v1")
  end

  test "a version a gate decision approved has the Approved badge, and one it did not has none",
       ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    approved = store!(run_ctx, pull_request())
    other = store!(run_ctx, pull_request())

    Repo.insert!(%GateDecision{
      organisation_id: run_ctx.work_item.organisation_id,
      workspace_id: run_ctx.work_item.workspace_id,
      work_item_id: run_ctx.work_item.id,
      process_version_id: Apiary.Processes.version_for(run_ctx.work_item).id,
      user_id: ctx.scope.user.id,
      stage_id: "st_6ns22c4pav",
      take_in: run_ctx.work_item.take_in,
      kind: :approve,
      versions: [approved.public_id],
      inserted_at: DateTime.utc_now()
    })

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, "#{block(approved)} .badge", "Approved")
    refute has_element?(lv, "#{block(other)} .badge", "Approved")
  end

  test "a run whose process version delivers no type has no block", ctx do
    run_ctx = handed_over!(ctx, [])
    version = store!(run_ctx, pull_request())

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, "#prepare-machine-session-outputs dd", "Version 1")
    refute has_element?(lv, block(version))
  end

  test "a run that stores two delivered types has one block for each", ctx do
    reply = %{
      "name" => "reply",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => %{
        "type" => "object",
        "properties" => %{"text" => %{"title" => "Reply", "$ref" => @primitives <> "text"}}
      }
    }

    run_ctx = handed_over!(ctx, [reply, pull_request_entry()])

    {:ok, _type} =
      Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
        "name" => "reply",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    change = store!(run_ctx, pull_request())
    answer = store!(run_ctx, %{"text" => "Done"}, "reply", "t-5d0e11")

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, block(change), "Pull request v1")
    assert has_element?(lv, block(answer), "Reply v1")
    assert has_element?(lv, "#{block(answer)}-m0", "Done")
  end

  test "a version of another type has no block", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])

    {:ok, _type} =
      Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
        "name" => "notes",
        "base_view" => "document",
        "size_limit" => 1000,
        "max_files" => 1
      })

    file = %{filename: "notes.md", content_type: "text/markdown", binary: "# Notes\n"}

    {:ok, version} =
      Artifacts.push({:run, run_ctx.dispatch_run}, run_ctx.work_item, "notes", [file])

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, "#prepare-machine-session-outputs dd", "Version 1")
    refute has_element?(lv, block(version))
  end

  test "a stored string is shown as text", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    version = store!(run_ctx, %{pull_request() | "title" => "<script>alert(1)</script>"})

    {:ok, lv, html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    assert has_element?(lv, "#{block(version)}-m1", "<script>")
    refute html =~ "<script>alert(1)"
  end

  defp block_words(lv, version) do
    lv
    |> element(block(version))
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
  end

  test "a software workspace reads Commits, Head and the head of the run", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    earlier = earlier_attempt!(run_ctx)
    two = store!(run_ctx, %{pull_request() | "base" => reference(@head)})

    {:ok, lv, _html} = live(ctx.conn, run_path(ctx.scope, run_ctx.run))

    words = block_words(lv, two)
    assert words =~ "Commits"
    assert words =~ "Builds on: the head of attempt #{earlier.attempt}"
    assert words =~ "Head"
    refute words =~ "Latest"
    refute words =~ "Revisions"
    refute words =~ "the result of attempt"
  end

  test "a workspace that is not a software factory reads the engine's words", ctx do
    run_ctx = handed_over!(ctx, [pull_request_entry()])
    earlier = earlier_attempt!(run_ctx)
    one = store!(run_ctx, pull_request())
    two = store!(run_ctx, %{pull_request() | "base" => reference(@head)})
    scope = with_domain(ctx.scope, "example")

    {:ok, lv, _html} = live(ctx.conn, run_path(scope, run_ctx.run))

    words = block_words(lv, two)
    assert words =~ "2 revisions"
    assert words =~ "Builds on: the head of attempt #{earlier.attempt}"
    assert words =~ "Latest"
    refute words =~ "Head commit"
    refute words =~ "where the branch starts"
    assert block_words(lv, one) =~ "Builds on: the starting point"
  end
end

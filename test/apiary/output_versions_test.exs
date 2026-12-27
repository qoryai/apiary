defmodule Apiary.OutputVersionsTest do
  # The rows of a work item's delivered versions (`Apiary.OutputVersions`): which versions
  # count, every target's versions, the Builds on line of the Commits entry, the text of
  # each change from the run's plan, the cache of a page that draws again, the integration
  # of a delivery, and the schema a version is read by. The pages that show the rows are tested in
  # test/apiary_web/live/work_item_live/output_frame_test.exs and
  # test/apiary_web/live/run_live/show_output_test.exs. Not async: the store's root is the
  # application's setting.
  use Apiary.DataCase, async: false

  import Apiary.NodesFixtures, only: [collection_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, OutputVersions, Outputs, Processes, QoryHarnessFixture}
  alias Apiary.Artifacts.{ArtifactFile, Type}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Processes.Version, as: ProcessVersion
  alias Apiary.Runs.{PushedCommit, Run}
  alias Apiary.Stages.GateDecision

  @moduletag :tmp_dir
  @moduletag needs: [:workflow_model, :factory]

  @commit String.duplicate("a", 40)
  @primitives "https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/"
  @head String.duplicate("a1", 20)
  @base String.duplicate("9f", 20)
  @change String.duplicate("4c", 20)
  @fix String.duplicate("7e", 20)
  @plan """
  ## Deliverables

  | Id | Change | Criteria | Files | Check |
  |---|---|---|---|---|
  | d-1 | Compute the delivery date | AC-1, "Date" | `src/date.ts` | `tests/date.test.ts` |
  | d-2 | Show the dates at checkout | AC-2, "Shown" | `src/page.tsx` | scenario-1 |

  ## Commands
  """

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    scope = scope_fixture()
    work_item = work_item_fixture(scope)
    %{dispatch_run: first, run: first_run} = explore_run_fixture(work_item, state: :handed_over)
    %{dispatch_run: second, run: second_run} = explore_run_fixture(work_item, state: :handed_over)

    # The workspace's types: `pull-request` with a schema that takes any object, used only
    # where the run's harness record has no entry of the type.
    Repo.delete_all(
      from t in Type,
        where: t.workspace_id == ^scope.workspace.id and t.name in ["pull-request", "build-plan"]
    )

    for {name, attrs} <- [
          {"pull-request",
           %{"base_view" => "structured", "json_schema" => %{"type" => "object"}}},
          {"build-plan",
           %{"base_view" => "document", "size_limit" => 1_048_576, "max_files" => 1}}
        ] do
      {:ok, _type} = Artifacts.create_type(scope, scope.workspace, Map.put(attrs, "name", name))
    end

    # The record of the process version of the runs and of the work item delivers
    # `pull-request` with the harness's schema, and each run's plan type is `build-plan`.
    version = Processes.version_for(work_item)

    {1, _rows} =
      Repo.update_all(from(v in ProcessVersion, where: v.id == ^version.id),
        set: [template: %{"commit" => @commit, "artifact_types" => [delivered_entry()]}]
      )

    {2, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id in ^[first.id, second.id]),
        set: [process_version_id: version.id]
      )

    plan_type!(first, "build-plan")
    plan_type!(second, "build-plan")

    %{
      scope: scope,
      work_item: work_item,
      process_version: version,
      first: Repo.reload!(first),
      second: Repo.reload!(second),
      first_run: first_run,
      second_run: second_run
    }
  end

  defp delivered_entry,
    do: %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "end_of_run"},
      "json_schema" => QoryHarnessFixture.pull_request_schema()
    }

  # The plan type of the run's walk (`run_harnesses.plan_type`).
  defp plan_type!(%DispatchRun{id: id}, type) do
    Repo.insert!(%RunHarness{
      dispatch_run_id: id,
      state: :resolved,
      origin: :none,
      plan_type: type
    })
  end

  defp reference(path),
    do: %{
      "collection" => "northwind/storefront",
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

  # A pull request with the head `head` and the base `base`.
  defp work(head, base),
    do:
      pull_request(%{
        "head" => reference(head),
        "base" => reference(base),
        "commits" => [reference(head)],
        "steps" => []
      })

  defp push!(ctx, run, type, filename, content_type, binary, opts \\ []) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        ctx.work_item,
        type,
        [%{filename: filename, content_type: content_type, binary: binary}],
        opts
      )

    version
  end

  # A version of `pull-request`, of the artifact named `name`: qory names each one after its
  # target.
  defp store!(ctx, run, value \\ pull_request(), name \\ "t-1f3a9c") do
    push!(
      ctx,
      run,
      "pull-request",
      "pull-request.json",
      "application/json",
      Jason.encode!(value),
      name: name
    )
  end

  defp plan!(ctx, run, markdown \\ @plan),
    do: push!(ctx, run, "build-plan", "build-plan.md", "text/markdown", markdown)

  defp verdict!(ctx, run, verdict) do
    push!(
      ctx,
      run,
      "verdict",
      "verdict.json",
      "application/json",
      Jason.encode!(%{"verdict" => verdict})
    )
  end

  defp workspace_schema!(ctx, schema) do
    {1, _rows} =
      Repo.update_all(
        from(t in Type,
          where: t.workspace_id == ^ctx.scope.workspace.id and t.name == "pull-request"
        ),
        set: [json_schema: schema]
      )

    :ok
  end

  defp rows(ctx, only \\ nil) do
    OutputVersions.list(ctx.work_item, "pull-request", Artifacts.list(ctx.work_item), only)
  end

  defp commits(row), do: row.rows |> Outputs.first_row(:commits) |> Map.fetch!(:value)

  # The cancellation of the run's registered run, as a member of the workspace asks for it.
  defp cancel!(dispatch_run) do
    {1, _rows} =
      Repo.update_all(
        from(r in Run,
          where: r.dispatch_run_id == ^dispatch_run.id,
          update: [set: [cancel_requested_at: fragment("timezone('utc', clock_timestamp())")]]
        ),
        []
      )
  end

  defp deliver!(version, set) do
    {1, _rows} =
      Repo.update_all(from(v in Artifacts.Version, where: v.id == ^version.id), set: set)
  end

  # The version as one that no run wrote.
  defp no_run!(version), do: deliver!(version, run_id: nil)

  defp approve!(ctx, version),
    do: Repo.insert!(%{decision(ctx) | kind: :approve, versions: [version.public_id]})

  defp first_stage(ctx), do: ctx.process_version |> Processes.stages() |> hd() |> Map.fetch!("id")

  # A gate decision on the work item at its process version's first stage.
  defp decision(ctx),
    do: %GateDecision{
      organisation_id: ctx.work_item.organisation_id,
      workspace_id: ctx.work_item.workspace_id,
      work_item_id: ctx.work_item.id,
      process_version_id: ctx.process_version.id,
      user_id: ctx.scope.user.id,
      stage_id: first_stage(ctx),
      take_in: ctx.work_item.take_in,
      inserted_at: DateTime.utc_now()
    }

  defp template!(ctx, template) do
    version = Processes.version_for(ctx.work_item)

    {1, _rows} =
      Repo.update_all(from(v in ProcessVersion, where: v.id == ^version.id),
        set: [template: template]
      )
  end

  describe "which versions are listed" do
    test "a version of a cancelled run is left out", ctx do
      store!(ctx, ctx.first)
      store!(ctx, ctx.second)
      cancel!(ctx.second)

      assert [%{run: run}] = rows(ctx)
      assert run == ctx.first_run.number
    end

    test "only the versions asked for are returned", ctx do
      first = store!(ctx, ctx.first)
      store!(ctx, ctx.second)
      third = store!(ctx, ctx.second)

      assert [%{id: id}] = rows(ctx, [first.public_id])
      assert id == first.public_id

      assert ctx |> rows([first.public_id, third.public_id]) |> Enum.map(& &1.id) ==
               [third.public_id, first.public_id]
    end

    test "51 versions give the newest 50 rows", ctx do
      for _n <- 1..51, do: ctx |> store!(ctx.first) |> no_run!()

      rows = rows(ctx)
      assert length(rows) == 50
      assert hd(rows).number == 51
      assert List.last(rows).number == 2
    end

    test "a version approved at a gate has the mark", ctx do
      version = store!(ctx, ctx.first)
      Repo.insert!(%{decision(ctx) | kind: :approve, versions: [version.public_id]})

      assert [%{approved: true}] = rows(ctx)
    end

    test "a version whose approval a later move back withdrew has no mark", ctx do
      version = store!(ctx, ctx.first)
      now = DateTime.utc_now()

      Repo.insert!(%{
        decision(ctx)
        | kind: :approve,
          versions: [version.public_id],
          inserted_at: DateTime.add(now, -1, :second)
      })

      Repo.insert!(%{
        decision(ctx)
        | kind: :move,
          to_stage_id: first_stage(ctx),
          inserted_at: now
      })

      assert [%{approved: false}] = rows(ctx)
    end

    test "a stored file over 1 MiB gives no entries, and one of 1 MiB gives them", ctx do
      exact = store!(ctx, ctx.first)
      over = store!(ctx, ctx.second)

      for {version, size} <- [{exact, 1_048_576}, {over, 1_048_577}] do
        {1, _rows} =
          Repo.update_all(from(f in ArtifactFile, where: f.version_id == ^version.id),
            set: [size: size]
          )
      end

      assert [%{id: over_id, rows: []}, %{id: exact_id, rows: [_title | _more]}] = rows(ctx)
      assert over_id == over.public_id
      assert exact_id == exact.public_id
    end
  end

  describe "a run that stored two versions" do
    # As qory stores them: each has the base the run started at and the commits since.
    defp two_sessions!(ctx, run) do
      earlier = store!(ctx, run, Map.put(work(@change, @base), "text", "After one session"))

      last =
        store!(
          ctx,
          run,
          Map.merge(work(@head, @base), %{
            "text" => "After two sessions",
            "commits" => [reference(@change), reference(@head)]
          })
        )

      {earlier, last}
    end

    test "has one row, its last version's, with the commits of both sessions", ctx do
      {_earlier, last} = two_sessions!(ctx, ctx.first)

      assert [row] = rows(ctx)
      assert row.id == last.public_id
      assert Outputs.first_row(row.rows, :text).value == "After two sessions"
      assert %{count: 2, head: @head, base: %{line: :start}} = commits(row)
    end

    test "is the attempt that a later run builds on, by its last version's head", ctx do
      two_sessions!(ctx, ctx.first)
      later = store!(ctx, ctx.second, work(String.duplicate("8a", 20), @head))

      assert [newest, oldest] = rows(ctx)
      assert newest.id == later.public_id
      assert commits(newest).base.line == {:head, ctx.first.attempt}
      assert oldest.attempt == ctx.first.attempt
    end

    test "has a row for each of its two artifacts", ctx do
      one = store!(ctx, ctx.first, pull_request(), "t-1f3a9c")
      other = store!(ctx, ctx.first, pull_request(), "t-77b0e2")

      assert ctx |> rows() |> Enum.map(& &1.id) == [other.public_id, one.public_id]
    end

    test "keeps the earlier one where it is approved and the last one is not", ctx do
      {earlier, last} = two_sessions!(ctx, ctx.first)
      approve!(ctx, earlier)

      assert [%{approved: false} = newest, %{approved: true} = kept] = rows(ctx)
      assert {newest.id, kept.id} == {last.public_id, earlier.public_id}

      approve!(ctx, last)
      assert [%{approved: true, id: id}] = rows(ctx)
      assert id == last.public_id
    end

    test "keeps the earlier one where it has a delivery and the last one has none", ctx do
      {earlier, last} = two_sessions!(ctx, ctx.first)
      deliver!(earlier, delivery: :sent)

      assert [%{delivery: nil} = newest, %{delivery: delivery} = kept] = rows(ctx)
      refute is_nil(delivery)
      assert {newest.id, kept.id} == {last.public_id, earlier.public_id}

      deliver!(last, delivery: :sent)
      assert [%{id: id}] = rows(ctx)
      assert id == last.public_id
    end

    test "has both rows where both are asked for, as on the run's page", ctx do
      {earlier, last} = two_sessions!(ctx, ctx.first)
      ids = [last.public_id, earlier.public_id]

      assert ctx |> rows(ids) |> Enum.map(& &1.id) == ids
    end
  end

  describe "qory_harness?/1" do
    test "is true for a harness saved as the Qory harness or read from its address", ctx do
      refute OutputVersions.qory_harness?(ctx.work_item)

      template!(ctx, %{"commit" => @commit, "source" => "qory"})
      assert OutputVersions.qory_harness?(ctx.work_item)

      template!(ctx, %{"commit" => @commit, "git" => Apiary.Harnesses.Qory.git()})

      assert OutputVersions.qory_harness?(ctx.work_item)

      template!(ctx, %{"commit" => @commit, "git" => "https://git.example.com/h"})

      refute OutputVersions.qory_harness?(ctx.work_item)
    end
  end

  describe "every target" do
    test "lists the versions of each artifact of the type, newest first", ctx do
      first = store!(ctx, ctx.first, pull_request(), "t-1f3a9c")
      second = store!(ctx, ctx.second, pull_request(), "t-77b0e2")
      third = store!(ctx, ctx.second, pull_request(), "t-1f3a9c")

      assert ctx |> rows() |> Enum.map(&{&1.id, &1.number}) == [
               {third.public_id, 2},
               {second.public_id, 1},
               {first.public_id, 1}
             ]
    end

    test "looks for the base only among the versions for the same target", ctx do
      store!(ctx, ctx.first, work(@base, String.duplicate("8a", 20)), "t-1f3a9c")
      store!(ctx, ctx.second, work(@head, @base), "t-77b0e2")

      assert [newest, _oldest] = rows(ctx)
      assert commits(newest).base.line == :start
    end
  end

  describe "the Builds on line" do
    test "is where the work starts when no earlier version is left out", ctx do
      store!(ctx, ctx.first)

      assert [row] = rows(ctx)
      assert %{commit: @base, line: :start} = commits(row).base
    end

    test "is the attempt of the earlier row whose head is the base", ctx do
      store!(ctx, ctx.first, work(@base, String.duplicate("8a", 20)))
      store!(ctx, ctx.second, work(@head, @base))

      assert [newest, oldest] = rows(ctx)
      assert commits(newest).base.line == {:head, ctx.first.attempt}
      assert newest.attempt == ctx.second.attempt
      assert commits(oldest).base.line == :start
    end

    # The first session of the second run changes nothing, so qory stores the branch as it
    # stands, with the head of the first run. The second session commits on that head.
    test "is the earlier attempt's head, not that of the run's first version", ctx do
      store!(ctx, ctx.first, work(@change, @base))
      store!(ctx, ctx.second, work(@change, @base))
      store!(ctx, ctx.second, work(@head, @change))

      assert [newest, _oldest] = rows(ctx)
      assert newest.attempt == ctx.second.attempt
      assert commits(newest).base.line == {:head, ctx.first.attempt}
    end

    test "is where the work starts when only the run's first version has the head", ctx do
      store!(ctx, ctx.first, work(@change, @base))
      store!(ctx, ctx.first, work(@head, @change))

      assert [row] = rows(ctx)
      assert commits(row).base.line == :start
    end

    test "is unknown when an earlier version outside the 50 rows may have the commit", ctx do
      # A version that no run wrote is read by the workspace's schema.
      workspace_schema!(ctx, delivered_entry()["json_schema"])
      for _n <- 1..51, do: ctx |> store!(ctx.first) |> no_run!()

      rows = rows(ctx)
      assert length(rows) == 50
      assert %{commit: @base, line: :unknown} = commits(List.last(rows)).base
    end

    test "is unknown when an earlier version of a cancelled run may have the commit", ctx do
      store!(ctx, ctx.first, work(@base, String.duplicate("8a", 20)))
      store!(ctx, ctx.second, work(@head, @base))
      cancel!(ctx.first)

      assert [row] = rows(ctx)
      assert %{commit: @base, line: :unknown} = commits(row).base
    end
  end

  describe "the Builds on line of a base that a run pushed" do
    test "is unknown, as the commit is no version's head and not where the work starts", ctx do
      Repo.insert!(%PushedCommit{
        organisation_id: ctx.first_run.organisation_id,
        workspace_id: ctx.first_run.workspace_id,
        run_id: ctx.first_run.id,
        sequence: 1,
        collection: "northwind/storefront",
        write_path: "qory/1-show-delivery-dates",
        system: "git.example.com",
        path: "northwind/storefront",
        commit: @base,
        at: DateTime.utc_now()
      })

      store!(ctx, ctx.first, work(@change, String.duplicate("8a", 20)))
      store!(ctx, ctx.second, work(@head, @base))

      assert [newest, oldest] = rows(ctx)
      assert %{commit: @base, line: :unknown} = commits(newest).base
      assert commits(oldest).base.line == :start
    end
  end

  describe "the text of a change" do
    test "comes from the build plan that was newest when the version was stored", ctx do
      plan!(ctx, ctx.first)
      store!(ctx, ctx.first)

      plan!(
        ctx,
        ctx.second,
        "## Deliverables\n\n| Id | Change |\n|---|---|\n| d-2 | Show the dates in the basket |\n"
      )

      assert [row] = rows(ctx)

      assert [%{step: {:change, "d-2", "Show the dates at checkout"}} | _fixes] =
               commits(row).entries
    end
  end

  describe "a page that draws again" do
    defmodule CountingStore do
      # The volume store, counting the files opened for a read.
      @behaviour Apiary.Artifacts.Store
      alias Apiary.Artifacts.Store.Volume

      @impl true
      defdelegate commit(staged), to: Volume
      @impl true
      defdelegate discard(staged), to: Volume
      @impl true
      defdelegate stage(source, limit), to: Volume

      @impl true
      def open(key) do
        :counters.add(Application.fetch_env!(:apiary, __MODULE__), 1, 1)
        Volume.open(key)
      end
    end

    defp opens(fun) do
      counter = :counters.new(1, [])
      Application.put_env(:apiary, CountingStore, counter)
      previous = Application.get_env(:apiary, Apiary.Artifacts.Store)
      Application.put_env(:apiary, Apiary.Artifacts.Store, adapter: CountingStore)

      try do
        result = fun.()
        {result, :counters.get(counter, 1)}
      after
        Application.delete_env(:apiary, CountingStore)

        if previous,
          do: Application.put_env(:apiary, Apiary.Artifacts.Store, previous),
          else: Application.delete_env(:apiary, Apiary.Artifacts.Store)
      end
    end

    test "reads each file once, and no file the second time, with the cache returned", ctx do
      plan = plan!(ctx, ctx.first)
      first = store!(ctx, ctx.first)
      second = store!(ctx, ctx.second)
      verdict = verdict!(ctx, ctx.first, "changes-requested")
      artifacts = Artifacts.list(ctx.work_item)

      {{rows, cache}, opened} =
        opens(fn ->
          OutputVersions.list_cached(ctx.work_item, "pull-request", artifacts, nil, %{})
        end)

      # Two versions, one plan and one verdict.
      assert opened == 4
      assert length(rows) == 2

      assert cache |> Map.keys() |> Enum.sort() ==
               Enum.sort([
                 {:version, first.public_id},
                 {:version, second.public_id},
                 {:plan, plan.public_id},
                 {:verdict, verdict.public_id}
               ])

      {{again, again_cache}, opened} =
        opens(fn ->
          OutputVersions.list_cached(ctx.work_item, "pull-request", artifacts, nil, cache)
        end)

      assert opened == 0
      assert again == rows
      assert again_cache == cache
    end

    test "returns only the entries the second call used, and keeps the types", ctx do
      # The versions are for two targets, so a read of one version reads no version of the
      # other target for its base.
      first = store!(ctx, ctx.first, pull_request(), "t-1f3a9c")
      second = store!(ctx, ctx.second, pull_request(), "t-77b0e2")
      artifacts = Artifacts.list(ctx.work_item)
      work_item = ctx.work_item

      {_types, cache} = OutputVersions.types_cached(work_item, %{})

      {_rows, cache} =
        OutputVersions.list_cached(work_item, "pull-request", artifacts, nil, cache)

      assert Map.has_key?(cache, {:version, first.public_id})
      assert Map.has_key?(cache, {:version, second.public_id})

      {[%{id: id}], cache} =
        OutputVersions.list_cached(
          work_item,
          "pull-request",
          artifacts,
          [second.public_id],
          cache
        )

      assert id == second.public_id
      assert Map.has_key?(cache, {:version, second.public_id})
      refute Map.has_key?(cache, {:version, first.public_id})
      assert Map.has_key?(cache, {:types, ctx.process_version.id})
    end

    test "keeps the types of a work item by the id of its process version", ctx do
      work_item = ctx.work_item

      assert {["pull-request"], cache} = OutputVersions.types_cached(work_item, %{})
      assert cache == %{{:types, ctx.process_version.id} => ["pull-request"]}

      # A second call returns what the cache has, without reading the harness record.
      poisoned = %{{:types, ctx.process_version.id} => ["kept"]}
      assert {["kept"], ^poisoned} = OutputVersions.types_cached(work_item, poisoned)
    end
  end

  describe "change/3 and gate_line/3" do
    test "are the title and the text by their primitives, and the reply's address", ctx do
      version = Artifacts.get_version!(store!(ctx, ctx.first).public_id)
      content = pull_request()

      assert OutputVersions.change(version, "pull-request", content) == %{
               title: "Show delivery dates at checkout",
               text: "Each delivery option at checkout shows the date the order arrives.",
               url: nil
             }

      url = "https://git.example.com/northwind/storefront/pull/42"
      delivered = %{version | delivery_reply: %{"address" => %{"url" => url, "ref" => "#42"}}}

      assert %{title: "Show delivery dates at checkout", url: ^url} =
               OutputVersions.gate_line(delivered, "pull-request", content)

      assert %{title: nil, text: nil} =
               OutputVersions.change(version, "pull-request", %{"title" => " "})
    end
  end

  describe "the schema of a version" do
    test "is the entry of the type in the record of the run's harness commit", ctx do
      store!(ctx, ctx.first)

      assert [%{rows: rows}] = rows(ctx)

      assert Enum.map(rows, &{&1.title, &1.primitive}) == [
               {"Target", :reference},
               {"Title", :title},
               {"Description", :text},
               {"Commits", :commits},
               {"Branch", :branch},
               {"Base branch", :branch}
             ]
    end

    test "is the workspace type's where the run's record has no entry of the type", ctx do
      template!(ctx, %{"commit" => @commit})
      version = store!(ctx, ctx.first, %{"note" => "Ready", "other" => 1})

      workspace_schema!(ctx, %{
        "type" => "object",
        "properties" => %{"note" => %{"title" => "Note"}}
      })

      assert [%{id: id, rows: rows}] =
               OutputVersions.list(
                 ctx.work_item,
                 "pull-request",
                 Artifacts.list(ctx.work_item),
                 nil
               )

      assert id == version.public_id
      assert rows == [%{title: "Note", primitive: :plain, value: "Ready"}]
    end
  end

  describe "for_run/4" do
    test "is empty for a reader of another workspace, and the rows for a reader of the run's",
         ctx do
      version = store!(ctx, ctx.first)
      outputs = [%{name: "t-1f3a9c", type: "pull-request", public_id: version.public_id}]

      assert {[%{type: "pull-request", rows: %{} = rows}], _cache} =
               OutputVersions.for_run(ctx.scope, ctx.first_run, outputs, %{})

      assert Map.keys(rows) == [version.public_id]

      other = scope_fixture()
      refute other.workspace.id == ctx.scope.workspace.id

      # The cache keeps the types of the run's queue, and no version.
      assert {[], %{{:types, ctx.first.id} => ["pull-request"]}} ==
               OutputVersions.for_run(other, ctx.first_run, outputs, %{})
    end
  end

  describe "for_run/4 of a run that delivers two types" do
    test "has one block for each type the run stored, in the order of the run's record", ctx do
      {:ok, _type} =
        Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
          "name" => "reply",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      reply = %{
        "name" => "reply",
        "base_view" => "structured",
        "deliver" => %{"send" => "end_of_run"},
        "json_schema" => %{
          "type" => "object",
          "required" => ["target", "text"],
          "properties" => %{
            "target" => %{"title" => "Target", "$ref" => @primitives <> "reference"},
            "text" => %{"title" => "Reply", "$ref" => @primitives <> "text"}
          }
        }
      }

      # The record kept at the claim, which the process version's record does not have.
      record = %{"commit" => @commit, "artifact_types" => [reply, delivered_entry()]}

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.first.id),
          set: [harness_record: record]
        )

      run = Repo.reload!(ctx.first)
      change = store!(ctx, run)
      deliver!(change, delivery: :failed, delivery_failure: :unreachable)

      answer =
        push!(
          ctx,
          run,
          "reply",
          "reply.json",
          "application/json",
          Jason.encode!(%{
            "target" => %{"collection" => "northwind/storefront"},
            "text" => "Done"
          }),
          name: "t-5d0e11"
        )

      outputs = [
        %{name: "t-1f3a9c", type: "pull-request", public_id: change.public_id},
        %{name: "t-5d0e11", type: "reply", public_id: answer.public_id}
      ]

      assert {[replies, changes], cache} =
               OutputVersions.for_run(ctx.scope, ctx.first_run, outputs, %{})

      assert %{type: "reply", rows: %{} = reply_rows, stage_names: %{}} = replies

      assert [%{rows: [%{title: "Target"}, %{title: "Reply", value: "Done"}]}] =
               Map.values(reply_rows)

      assert %{type: "pull-request", stage_names: stage_names} = changes

      assert [%{delivery: {:failed, :unreachable, %{resending: false}}}] =
               Map.values(changes.rows)

      # While the delivery is sent again, the row says so.
      deliver!(change, delivery_failed_at: DateTime.utc_now())

      assert {[_replies, %{rows: rows}], _cache} =
               OutputVersions.for_run(ctx.scope, ctx.first_run, outputs, %{})

      assert [%{delivery: {:failed, :unreachable, %{resending: true}}}] = Map.values(rows)

      # So does one the destination did not permit, until 24 hours after its first failure.
      deliver!(change, delivery_failure: :not_permitted)

      assert {[_replies, %{rows: rows}], _cache} =
               OutputVersions.for_run(ctx.scope, ctx.first_run, outputs, %{})

      assert [%{delivery: {:failed, :not_permitted, %{resending: true}}}] = Map.values(rows)

      deliver!(change, delivery_failed_at: DateTime.add(DateTime.utc_now(), -24, :hour))

      assert {[_replies, %{rows: rows}], _cache} =
               OutputVersions.for_run(ctx.scope, ctx.first_run, outputs, %{})

      assert [%{delivery: {:failed, :not_permitted, %{resending: false}}}] = Map.values(rows)

      stages = Processes.stages(ctx.process_version)
      assert stages != []
      assert stage_names == Map.new(stages, &{&1["id"], &1["name"]})

      assert cache |> Map.keys() |> Enum.sort() ==
               Enum.sort([
                 {:types, ctx.first.id},
                 {:version, change.public_id},
                 {:version, answer.public_id}
               ])

      assert cache[{:types, ctx.first.id}] == ["reply", "pull-request"]
    end
  end

  describe "the integration of a delivery" do
    test "is the adapter of the collection that has the system of the version's target", ctx do
      version = store!(ctx, ctx.first)

      collection =
        collection_fixture(ctx.scope,
          target_system: "git.example.com",
          target_path: "northwind/storefront"
        )

      name = Apiary.Adapters.title(Repo.get!(Node, collection.adapter_id))
      deliver!(version, delivery: :delivered)
      assert [row] = rows(ctx)
      assert row.system == "git.example.com"
      assert row.delivery_adapter_id == nil

      assert OutputVersions.names(ctx.work_item, [row]) == %{version.public_id => name}

      assert OutputVersions.system_names(ctx.work_item, ["git.example.com", "other"]) ==
               %{"git.example.com" => name}

      assert OutputVersions.system_names(ctx.work_item, []) == %{}
    end

    test "is the adapter the version was sent to, when it has one", ctx do
      version = store!(ctx, ctx.first)

      # A collection of the workspace draws the system of the version's target, and another
      # adapter is the one the version was sent to.
      collection_fixture(ctx.scope,
        target_system: "git.example.com",
        target_path: "northwind/storefront"
      )

      sent_to =
        collection_fixture(ctx.scope,
          target_system: "forge.example.org",
          target_path: "northwind/basket"
        )

      name = Apiary.Adapters.title(Repo.get!(Node, sent_to.adapter_id))
      deliver!(version, delivery: :delivered, delivery_adapter_id: sent_to.adapter_id)

      assert [row] = rows(ctx)
      assert row.delivery_adapter_id == sent_to.adapter_id
      assert OutputVersions.names(ctx.work_item, [row]) == %{version.public_id => name}
    end

    test "is left out for a row with no delivery", ctx do
      store!(ctx, ctx.first)
      collection_fixture(ctx.scope, target_system: "git.example.com", target_path: "x")

      assert [row] = rows(ctx)
      assert OutputVersions.names(ctx.work_item, [row]) == %{}
    end
  end

  describe "the unsent flag" do
    test "is true for a version with no delivery whose run's newest verdict did not pass",
         ctx do
      %{dispatch_run: third} = explore_run_fixture(ctx.work_item, state: :handed_over)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^third.id),
          set: [process_version_id: ctx.process_version.id]
        )

      third = Repo.reload!(third)

      # The review of the first run did not pass: one version has no delivery, the other
      # was delivered.
      delivered = store!(ctx, ctx.first)
      failed = store!(ctx, ctx.first)
      verdict!(ctx, ctx.first, "changes-requested")
      deliver!(delivered, delivery: :sent)

      # The newest verdict of the second run passed.
      passed = store!(ctx, ctx.second)
      verdict!(ctx, ctx.second, "changes-requested")
      verdict!(ctx, ctx.second, "passed")

      # The third run stored no verdict.
      none = store!(ctx, third)

      unsent = for row <- rows(ctx), into: %{}, do: {row.id, row.unsent}

      assert unsent == %{
               failed.public_id => true,
               delivered.public_id => false,
               passed.public_id => false,
               none.public_id => false
             }
    end
  end

  describe "deliverables/1" do
    test "reads the Id and Change cells of the table under Deliverables" do
      assert OutputVersions.deliverables(@plan) == %{
               "d-1" => "Compute the delivery date",
               "d-2" => "Show the dates at checkout"
             }
    end

    test "stops at the next section and ignores other tables" do
      markdown =
        "## Deliverables\n\n| Id | Change |\n|---|---|\n| d-1 | One |\n\n## Commands\n\n| d-2 | Two |\n"

      assert OutputVersions.deliverables(markdown) == %{"d-1" => "One"}
    end

    test "leaves out a row with an id outside the form or no change" do
      markdown = """
      ## Deliverables

      | Id | Change |
      |---|---|
      | <b>x</b> | Bold |
      | d-1 |  |
      | d-2 | Two \\| pieces |
      """

      assert OutputVersions.deliverables(markdown) == %{"d-2" => "Two | pieces"}
    end

    test "is empty for a plan with no table" do
      assert OutputVersions.deliverables("## Summary\n\nNothing.\n") == %{}
      assert OutputVersions.deliverables("") == %{}
    end
  end
end

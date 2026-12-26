defmodule Apiary.Runs.RunCredentialsTest do
  # The work credential entry a claim records for its run (`Apiary.Runs.RunCredentials`,
  # through `Apiary.Dispatches.claim/3`): the adapter's apply items filled with the run's
  # target path, its collection as the resource and its access level. The collection is,
  # for a run with a work item, one that can change the run's target, whether or not the
  # run builds its environment image; none where there is no such collection or no apply
  # item, and the run ended
  # `target_access_gone` where the collection or its connection ended, or the target path
  # is refused. An Explore run's claim reads every destination of its workspace in place
  # (`Apiary.Runs.ExploreEntriesTest`), so it starts where its target's collection is gone.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, RunCredential, RunCredentials, Target}
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag needs: :factory

  @apply [
    %{
      "hosts" => ["git.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    },
    %{
      "hosts" => ["api.git.example.com"],
      "scheme" => "bearer",
      "paths" => ["/repos/{target.path}", "/repos/{target.path}/*", "/repos/acme/shop"]
    }
  ]

  # The gateway's keys are allowed stored secrets: a run with a work entry ends
  # `secrets_not_allowed` under a key that is not (the last describe).
  setup do
    %{scope: scope} = sign_up_fixture()
    Map.put(handover_place_fixture(scope, allow_secrets: true), :scope, scope)
  end

  @target %{system: "forge.example.com", path: "acme/shop"}

  # A run of the queue for a new work item of the scope, whose target is acme/shop at
  # forge.example.com, whose ticket's adapter declares `apply` (nil for none), and whose
  # ticket's collection can change that target, as a code forge's issue's does
  # (`target_candidate!/1`).
  defp queued!(ctx, apply \\ @apply) do
    work_item = work_item_fixture(ctx.scope)
    set!(Node, work_item.adapter_id, source_apply: apply)
    target_candidate!(work_item)
    {work_item, queue!(work_item)}
  end

  # A run of the queue for a new work item of the scope, whose target is acme/shop at
  # forge.example.com, from a tracker's ticket: its adapter declares `@apply` but not
  # `targets`, and its collection's target is `ticket_target` (nil for none).
  defp tracker_queued!(ctx, ticket_target \\ nil) do
    work_item = work_item_fixture(ctx.scope)
    set!(Node, work_item.adapter_id, source_apply: @apply, targets: false)

    if ticket_target do
      set!(Collection, collection_of(work_item).id,
        target_collection_external_ref: ticket_target.path,
        target_system: ticket_target.system,
        target_path: ticket_target.path
      )
    end

    {work_item, queue!(work_item)}
  end

  defp queue!(work_item) do
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    run
  end

  # A live collection of the scope's workspace, on a connected connection, that can change
  # `target`, as a code forge's adapter's is, its adapter declaring `@apply`. It has no
  # environment, so a claim gives the run no build of it.
  defp forge_collection!(ctx, target \\ @target) do
    collection =
      collection_fixture(ctx.scope,
        target_system: target.system,
        target_path: target.path,
        environment_ref: nil
      )

    set!(Node, collection.adapter_id, source_apply: @apply, targets: true)
    collection
  end

  # The work item's target path set to `path`, and its ticket's collection's to match.
  defp retarget!(work_item, path) do
    set!(WorkItem, work_item.id, target_path: path)
    set!(Collection, collection_of(work_item).id, target_path: path)
  end

  defp set!(schema, id, fields),
    do: {1, _rows} = Repo.update_all(from(r in schema, where: r.id == ^id), set: fields)

  defp collection_of(%WorkItem{item_id: item_id}),
    do:
      Repo.one!(
        from c in Collection,
          join: i in Item,
          on: i.collection_id == c.id,
          where: i.id == ^item_id
      )

  defp claim(ctx), do: Apiary.DispatchedRunsFixtures.walked_claim(ctx.key, Dispatches.now())

  defp entries, do: Repo.all(from c in RunCredential, order_by: c.name)

  describe "the run of a test work item" do
    test "gets no entry, while the workspace's adapter declares apply items", ctx do
      # A work item of the workspace whose ticket's adapter declares them, its run left
      # out of the queue.
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)

      {:ok, test_item} = Apiary.WorkItems.take_in_test(ctx.scope, "Hello! Where are you running?")
      assert {:ok, %{registered: %Run{} = run, work_item: claimed}} = claim(ctx)
      assert claimed.id == test_item.id
      assert run.registration_labels == %{}
      assert entries() == []
    end
  end

  describe "an explore run whose ticket's adapter declares apply items" do
    test "gets work-1 with the filled paths, a repeat left out, its collection and read access",
         ctx do
      {work_item, queued} = queued!(ctx)
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)
      collection = collection_of(work_item)

      assert [entry] = entries()

      assert %RunCredential{
               name: "work-1",
               purpose: :work,
               access: :read,
               placeholders: nil
             } = entry

      assert entry.run_id == run.id
      assert entry.organisation_id == ctx.scope.organisation.id
      assert entry.workspace_id == ctx.scope.workspace.id
      assert entry.connection_id == work_item.connection_id
      assert entry.adapter_id == work_item.adapter_id
      assert run.dispatch_run_id == queued.id

      assert entry.resources == [
               %{
                 "collection_id" => collection.id,
                 "external_ref" => collection.external_ref,
                 "path" => "acme/shop"
               }
             ]

      assert entry.apply == [
               %{
                 "hosts" => ["git.example.com"],
                 "scheme" => "basic",
                 "username" => "token-user",
                 "paths" => ["/acme/shop.git/*", "/acme/shop/*"]
               },
               %{
                 "hosts" => ["api.git.example.com"],
                 "scheme" => "bearer",
                 "paths" => ["/repos/acme/shop", "/repos/acme/shop/*"]
               }
             ]
    end

    test "gets work-1 with each item's methods unchanged, in the run configuration's entry too",
         ctx do
      [git, api] = @apply
      read = Map.put(api, "methods", ["GET", "HEAD"])
      write = %{api | "paths" => ["/items/{target.path}/changes"]} |> Map.put("methods", ["POST"])
      queued!(ctx, [git, read, write])
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)

      assert [%RunCredential{apply: [first, second, third]}] = entries()
      assert first == %{git | "paths" => ["/acme/shop.git/*", "/acme/shop/*"]}
      refute Map.has_key?(first, "methods")
      assert second["methods"] == ["GET", "HEAD"]
      assert second["paths"] == ["/repos/acme/shop", "/repos/acme/shop/*"]
      assert third["methods"] == ["POST"]
      assert third["paths"] == ["/items/acme/shop/changes"]

      %{entry: entry} = RunCredentials.work(run)
      [listed_git, listed_read, listed_write] = entry["apply"]
      assert Enum.map(listed_git.values, &elem(&1, 0)) == ~w(hosts scheme username paths)
      assert Enum.map(listed_read.values, &elem(&1, 0)) == ~w(hosts scheme paths methods)
      assert listed_read["methods"] == ["GET", "HEAD"]
      assert listed_write["methods"] == ["POST"]
      assert Apiary.Policy.Schema.validate(document(run)) == :ok
    end

    test "takes the access level of its harness walk", ctx do
      {_work_item, queued} = queued!(ctx)

      case Repo.get_by(RunHarness, dispatch_run_id: queued.id) do
        nil ->
          Repo.insert!(%RunHarness{
            dispatch_run_id: queued.id,
            state: :resolved,
            origin: :none,
            access_level: :write
          })

        walk ->
          set!(RunHarness, walk.id, access_level: :write)
      end

      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      # The sessions' credential reads, and a push entry beside it writes.
      assert [
               %RunCredential{name: "push-1", purpose: :push, access: :write},
               %RunCredential{name: "work-1", purpose: :work, access: :read}
             ] = entries()
    end

    @tag needs: [:factory, :workflow_model]
    test "with the workflow model, a stage entry with read access lowers a write walk", ctx do
      stage = %{
        "id" => "st_r79kph11eg",
        "name" => "Explore",
        "inputs" => [],
        "sequence" => [%{"workflow" => "explore-a-ticket", "access" => "read"}],
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      }

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [stage]}
      {:ok, _version} = Apiary.Processes.save(ctx.scope, ctx.scope.workspace, document)

      {_work_item, queued} = queued!(ctx)
      assert %DispatchRun{stage_id: "st_r79kph11eg"} = Repo.get!(DispatchRun, queued.id)

      case Repo.get_by(RunHarness, dispatch_run_id: queued.id) do
        nil ->
          Repo.insert!(%RunHarness{
            dispatch_run_id: queued.id,
            state: :resolved,
            origin: :none,
            access_level: :write
          })

        walk ->
          set!(RunHarness, walk.id, access_level: :write)
      end

      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      # The adapter is asked for the entry's access when the run asks for its value
      # (`Apiary.Runs.WorkCredential`), so the row is what it reads: no push entry.
      assert [%RunCredential{name: "work-1", access: :read}] = entries()
    end

    # A version of the workspace's process, with `sequence` and `extra` in its one stage.
    defp process!(ctx, sequence, extra \\ %{}) do
      stage =
        Map.merge(
          %{
            "id" => "st_r79kph11eg",
            "name" => "Build",
            "inputs" => [],
            "sequence" => sequence,
            "outputs" => [],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          },
          extra
        )

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [stage]}
      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.scope.workspace, document)
      version
    end

    # The document of the workspace's current version, written directly, with `sequence` in
    # its one stage: a run of the version that waits keeps its place and its workflow,
    # which a save of the process renews.
    defp rewrite!(ctx, sequence) do
      %{id: id, document: document} = Apiary.Processes.current(ctx.scope.workspace)
      document = put_in(document, ["stages", Access.at(0), "sequence"], sequence)
      set!(Apiary.Processes.Version, id, document: document)
    end

    # The run's documents, changed by `change` on their decoded form.
    defp documents!(run, change) do
      documents = Repo.get!(Run, run.id).run_documents |> Jason.decode!() |> change.()
      set!(Run, run.id, run_documents: Jason.encode!(documents))
    end

    # The documents the claim sent the run of the queue `queued`, decoded.
    defp sent_documents(queued),
      do: Jason.decode!(Repo.get_by!(Run, dispatch_run_id: queued.id).run_documents)

    # A run of the queue under a version with `from`, which then has `to`.
    defp moved!(ctx, from, to) do
      process!(ctx, from)
      {_work_item, queued} = queued!(ctx)
      rewrite!(ctx, to)
      queued
    end

    # A run of the queue under a version with `from`, renewed to a saved version with `to`.
    defp renewed!(ctx, from, to) do
      process!(ctx, from)
      {_work_item, queued} = queued!(ctx)
      %{id: version_id} = process!(ctx, to)

      assert %DispatchRun{state: :waiting, process_version_id: ^version_id} =
               renewed = Repo.get!(DispatchRun, queued.id)

      renewed
    end

    # The level of the claim of `queued`, whose walk resolved `walk`, `write` unless given:
    # its documents' and its token's. The run's work entry reads whatever its level; the
    # token's level is `write` where the claim recorded a push entry, else `read`.
    defp claimed_levels(ctx, queued, walk \\ :write) do
      base = %{
        "git" => "https://code.example.com/team/stacks",
        "ref" => String.duplicate("ab", 20)
      }

      section = %{"extends" => base}
      walk_resolved!(queued, origin: :setting, document: section, access_level: walk)

      assert {:ok, %{documents: %{harness: %{access: documents}}}} = claim(ctx)
      entries = entries()
      assert %RunCredential{access: :read} = Enum.find(entries, &(&1.purpose == :work))

      token =
        case Enum.find(entries, &(&1.purpose == :push)) do
          nil -> :read
          %RunCredential{access: :write} -> :write
        end

      assert length(entries) == if(token == :write, do: 2, else: 1)
      {documents, token}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run at an entry of another workflow reads, in its documents and its token",
         ctx do
      queued =
        moved!(ctx, [%{"workflow" => "build", "access" => "read"}], [%{"workflow" => "lint"}])

      assert {"build", 0} = {queued.workflow, queued.stage_entry}
      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a version with no entry at its place reads", ctx do
      queued = moved!(ctx, [%{"workflow" => "build", "access" => "read"}], [])

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run whose stage its version does not have reads", ctx do
      process!(ctx, [%{"workflow" => "build", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)
      set!(DispatchRun, queued.id, stage_id: "st_p9w5cvh311")

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a write-no-push entry gets a read credential, and its documents write-no-push",
         ctx do
      process!(ctx, [%{"workflow" => "build", "access" => "write-no-push"}])
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued) == {:write_no_push, :read}
      assert %{"access" => "write-no-push"} = sent_documents(queued)
    end

    @tag needs: [:factory, :workflow_model]
    test "a run whose walk resolved write-no-push keeps it where its entry sets no level", ctx do
      process!(ctx, [%{"workflow" => "build"}])
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued, :write_no_push) == {:write_no_push, :read}
      assert %{"access" => "write-no-push"} = sent_documents(queued)
    end

    for {process, entry, access, token} <- [
          {"read", %{}, :read, :read},
          {"write-no-push", %{}, :write_no_push, :read},
          {"write", %{}, :write, :write},
          {"write-no-push", %{"access" => "read"}, :read, :read},
          {"read", %{"access" => "write-no-push"}, :read, :read},
          {"write", %{"access" => "read"}, :read, :read}
        ] do
      @tag needs: [:factory, :workflow_model]
      test "a run whose process sets #{process} and its entry #{entry["access"] || "nothing"} has #{access}",
           ctx do
        entry = Map.put(unquote(Macro.escape(entry)), "workflow", "build")
        process_v2!(ctx, unquote(process), entry)
        {_work_item, queued} = queued!(ctx)

        assert claimed_levels(ctx, queued) == {unquote(access), unquote(token)}
      end
    end

    # The version of `process!/3` with `entry`, as a v2 file whose one process has `access`.
    defp process_v2!(ctx, access, entry) do
      %{document: document} = process!(ctx, [entry])

      process = %{
        "id" => "pr_7whv0xsbsg",
        "name" => "Deliver",
        "start" => %{"take_in" => true},
        "access" => access,
        "stages" => document["stages"]
      }

      document = %{
        "schema" => "qory.process/v2",
        "machine" => "default",
        "processes" => [process]
      }

      {:ok, version} = Apiary.Processes.save(ctx.scope, ctx.scope.workspace, document)
      version
    end

    @tag needs: [:factory, :workflow_model]
    test "an entry never raises the level its walk resolved", ctx do
      process!(ctx, [%{"workflow" => "build", "access" => "write-no-push"}])
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued, :read) == {:read, :read}
    end

    # The Build stage as one run: `first`, then a loop of implement-changes, which writes,
    # and review-changes, which reads.
    defp shared_build!(ctx, first) do
      process!(
        ctx,
        first ++
          [
            %{
              "loop" => %{
                "rounds" => 3,
                "body" => [
                  %{"workflow" => "implement-changes"},
                  %{"workflow" => "review-changes", "access" => "read"}
                ]
              }
            }
          ],
        %{"shared_run" => true}
      )
    end

    # The levels that the stack file the walk of `queued` read declares for the Build
    # workflows, as the walk records them, `levels` merged over write for each.
    defp table!(queued, levels \\ %{}) do
      write = %{
        "plan-the-build" => :write,
        "implement-changes" => :write,
        "review-changes" => :write
      }

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [workflow_levels: Map.merge(write, levels)]
        )

      :ok
    end

    # The workspace's harness declares write for every Build workflow, as a read of it
    # after the save records them.
    defp workspace_writes!(ctx) do
      :ok =
        Apiary.Processes.record_declared(ctx.scope.workspace, %{
          "plan-the-build" => :write,
          "implement-changes" => :write,
          "review-changes" => :write
        })
    end

    # A guard against a rule that refuses read beside write: the claim of this run ends
    # `shared_access_differs` where it does. The level comes from the walk of
    # implement-changes, the run's first workflow.
    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage with a read entry beside a write entry writes, in its documents and its token",
         ctx do
      shared_build!(ctx, [])
      {_work_item, queued} = queued!(ctx)
      assert queued.workflow == "implement-changes"

      assert claimed_levels(ctx, queued) == {:write, :write}
      assert %{"access" => "write", "shared_run" => true} = sent_documents(queued)
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage that starts on a read entry writes for the later write entry",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued)
      assert queued.workflow == "plan-the-build"

      assert claimed_levels(ctx, queued) == {:write, :write}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage that starts on a read walk writes for a later write entry",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build"}])
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued)

      # The walk of plan-the-build resolved read; its harness declares implement-changes
      # write.
      assert claimed_levels(ctx, queued, :read) == {:write, :write}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads with the built-in read-only harness or no walk, and writes on a read walk of the harness",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build"}])
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued)
      walk = fn -> Repo.all(from h in RunHarness, where: h.dispatch_run_id == ^queued.id) end

      # The walk of plan-the-build in the workspace's harness resolved read.
      walk_resolved!(queued,
        origin: :setting,
        document: %{"extends" => %{"git" => "https://code.example.com/team/stacks"}},
        access_level: :read
      )

      assert RunCredentials.run_access(queued) == :write

      # The built-in harness of a test work item reads for every workflow.
      assert [%RunHarness{} = row] = walk.()
      set!(RunHarness, row.id, Apiary.Harnesses.Builtin.walked())
      assert RunCredentials.run_access(queued) == :read

      # A run with no walk reads.
      {1, _rows} = Repo.delete_all(from h in RunHarness, where: h.id == ^row.id)
      assert RunCredentials.run_access(queued) == :read
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads where its harness declares no level for its write workflow",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)

      # The stack file of the run's harness lists no level for implement-changes: a walk
      # reads it as read, whatever the workspace's harness declares.
      workspace_writes!(ctx)

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [workflow_levels: %{"plan-the-build" => :write}]
        )

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads where the stacks record read for its write workflow",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build", "access" => "read"}])

      {:ok, stack} =
        Apiary.Stacks.put_stack(
          ctx.scope,
          {:workspace, ctx.scope.workspace, "implement-changes"},
          "extends: {git: https://code.example.com/team/stacks, ref: main, path: core}\n"
        )

      set!(Apiary.Stacks.Stack, stack.id, access: :read)
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued)

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    # A shared run merges its base before its first session and pushes the merge, though no
    # workflow of its stage may push.
    for {first, second, walk} <- [
          {"implement-changes", "review-changes", :write_no_push},
          {"review-changes", "implement-changes", :read}
        ] do
      @tag needs: [:factory, :workflow_model]
      test "a run of a shared stage whose highest level is write-no-push writes, started on #{first}",
           ctx do
        entries = [%{"workflow" => unquote(first)}, %{"workflow" => unquote(second)}]
        process!(ctx, entries, %{"shared_run" => true})
        {_work_item, queued} = queued!(ctx)
        :ok = table!(queued, %{"implement-changes" => :write_no_push, "review-changes" => :read})
        assert queued.workflow == unquote(first)

        assert claimed_levels(ctx, queued, unquote(walk)) == {:write, :write}
        assert %{"access" => "write", "shared_run" => true} = sent_documents(queued)
      end
    end

    # The harness gives a workflow of the stage write, so the run's level stays the highest
    # of its entries and never rises to write for the merge of the base.
    for {workflow, access} <- [{"implement-changes", "write-no-push"}, {"review-changes", "read"}] do
      @tag needs: [:factory, :workflow_model]
      test "a run of a shared stage does not push where an entry lowers a write workflow to #{access}",
           ctx do
        lowered = %{"workflow" => unquote(workflow), "access" => unquote(access)}
        first = %{"workflow" => "plan-the-build", "access" => "write-no-push"}
        process!(ctx, [first, lowered], %{"shared_run" => true})
        {_work_item, queued} = queued!(ctx)
        :ok = table!(queued, %{"plan-the-build" => :write_no_push})

        assert claimed_levels(ctx, queued, :write_no_push) == {:write_no_push, :read}
        assert %{"access" => "write-no-push"} = sent_documents(queued)
      end
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage does not push where the stacks lower a write workflow", ctx do
      entries = [%{"workflow" => "plan-the-build"}, %{"workflow" => "implement-changes"}]
      process!(ctx, entries, %{"shared_run" => true})

      {:ok, stack} =
        Apiary.Stacks.put_stack(
          ctx.scope,
          {:workspace, ctx.scope.workspace, "implement-changes"},
          "extends: {git: https://code.example.com/team/stacks, ref: main, path: core}\n"
        )

      set!(Apiary.Stacks.Stack, stack.id, access: :read)
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued, %{"plan-the-build" => :write_no_push})

      assert claimed_levels(ctx, queued, :write_no_push) == {:write_no_push, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage whose walk kept no levels does not push at write-no-push",
         ctx do
      process!(ctx, [%{"workflow" => "build"}], %{"shared_run" => true})
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued, :write_no_push) == {:write_no_push, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage whose workflows only read reads", ctx do
      entries = [%{"workflow" => "plan-the-build"}, %{"workflow" => "review-changes"}]
      process!(ctx, entries, %{"shared_run" => true})
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued, %{"plan-the-build" => :read, "review-changes" => :read})

      assert claimed_levels(ctx, queued, :read) == {:read, :read}
    end

    # The agents of a write-no-push stage write no change that the run pushes, so Cancel
    # run's confirm does not say that its changes are not pushed.
    for {level, write?} <- [{:write_no_push, false}, {:write, true}] do
      @tag needs: [:factory, :workflow_model]
      test "Cancel run reads a run of a shared stage at #{level} as write: #{write?}", ctx do
        process!(ctx, [%{"workflow" => "build"}], %{"shared_run" => true})
        {_work_item, queued} = queued!(ctx)
        :ok = table!(queued, %{"build" => unquote(level)})
        assert claimed_levels(ctx, queued, unquote(level)) == {:write, :write}
        run = Repo.get_by!(Run, dispatch_run_id: queued.id)

        assert Apiary.Runs.Cancel.write_access?(run)
        assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run) == unquote(write?)
      end
    end

    # The work item's target row, by its adapter and its collection ref.
    defp target_row!(ctx, work_item) do
      id =
        Apiary.Runs.Target.id_of(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          WorkItem.target(work_item)
        )

      Repo.get!(Apiary.Runs.Target, id)
    end

    # A row for implement-changes at `target`, recording `access`.
    defp target_stack!(ctx, target, access) do
      {:ok, stack} =
        Apiary.Stacks.put_stack(
          ctx.scope,
          {:target, target, "implement-changes"},
          "extends: {git: https://code.example.com/team/stacks, ref: main, path: core}\n"
        )

      set!(Apiary.Stacks.Stack, stack.id, access: access)
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads where the stacks record read for its write workflow at its target",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build", "access" => "read"}])
      {work_item, queued} = queued!(ctx)
      :ok = table!(queued)
      target_stack!(ctx, target_row!(ctx, work_item), :read)

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads the stacks of its target's collection, not of another collection at the same address",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build", "access" => "read"}])
      {work_item, queued} = queued!(ctx)
      :ok = table!(queued)
      target = target_row!(ctx, work_item)

      # A collection of another adapter at the same address records read.
      other =
        target_fixture(%{
          organisation_id: ctx.scope.organisation.id,
          workspace_id: ctx.scope.workspace.id,
          system: target.system,
          path: target.path
        })

      assert other.adapter_id != target.adapter_id
      target_stack!(ctx, target, :write)
      target_stack!(ctx, other, :read)

      assert claimed_levels(ctx, queued) == {:write, :write}
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage at another workflow's entry reads", ctx do
      loop = fn body -> [%{"loop" => %{"rounds" => 3, "body" => body}}] end
      implement = %{"workflow" => "implement-changes"}
      review = %{"workflow" => "review-changes", "access" => "read"}

      process!(ctx, loop.([implement, review]), %{"shared_run" => true})
      {_work_item, queued} = queued!(ctx)
      :ok = table!(queued)
      rewrite!(ctx, loop.([review, implement]))

      queued = Repo.get!(DispatchRun, queued.id)

      assert {"implement-changes", 0, 0} =
               {queued.workflow, queued.stage_entry, queued.loop_entry}

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    # The walk of `queued` read a target's harness file, which resolved `walk` for the
    # run's workflow and declares `levels` (`workflow_levels`).
    defp file_walk!(queued, walk, levels) do
      walk_resolved!(queued, origin: :file, document: nil, access_level: walk)

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [workflow_levels: levels]
        )

      :ok
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage reads where its target's harness file sets every workflow to read, though the workspace's harness writes",
         ctx do
      shared_build!(ctx, [%{"workflow" => "plan-the-build"}])
      workspace_writes!(ctx)
      {_work_item, queued} = queued!(ctx)

      read = %{
        "plan-the-build" => :read,
        "implement-changes" => :read,
        "review-changes" => :read
      }

      :ok = file_walk!(queued, :read, read)
      assert {:ok, %{documents: %{harness: %{access: :read}}}} = claim(ctx)
      assert [%RunCredential{purpose: :work, access: :read}] = entries()
    end

    @tag needs: [:factory, :workflow_model]
    test "a run of a shared stage that starts on review-changes writes where its target's harness file sets implement-changes to write",
         ctx do
      loop = [
        %{
          "loop" => %{
            "rounds" => 3,
            "body" => [
              %{"workflow" => "review-changes", "access" => "read"},
              %{"workflow" => "implement-changes"}
            ]
          }
        }
      ]

      process!(ctx, loop, %{"shared_run" => true})
      {_work_item, queued} = queued!(ctx)
      assert queued.workflow == "review-changes"

      # The workspace's harness has no level for implement-changes.
      :ok = Apiary.Processes.record_declared(ctx.scope.workspace, %{"review-changes" => :read})

      :ok =
        file_walk!(queued, :read, %{"implement-changes" => :write, "review-changes" => :read})

      assert {:ok, %{documents: %{harness: %{access: :write}}}} = claim(ctx)
      assert Enum.any?(entries(), &match?(%RunCredential{purpose: :push, access: :write}, &1))
    end

    @tag needs: [:factory, :workflow_model]
    test "a run whose stage has no limits reads, whatever its walk resolved", ctx do
      process!(ctx, [%{"workflow" => "build"}])
      {_work_item, queued} = queued!(ctx)
      set!(DispatchRun, queued.id, stage_id: "st_p9w5cvh311")

      assert claimed_levels(ctx, queued, :write) == {:read, :read}
      assert %{"access" => "read"} = sent_documents(queued)
    end

    # Cancel run's confirm says a write run's changes are not pushed
    # (`Apiary.Runs.Cancel.write_run?/2`): a run whose entry lowers its write walk is none,
    # by its credential entries, then by the documents the claim sent it, then by its stage
    # entry.
    for {access, write?} <- [{"write-no-push", false}, {"read", false}, {nil, true}] do
      @tag needs: [:factory, :workflow_model]
      test "Cancel run reads a run of an entry with access #{inspect(access)} as write: #{write?}",
           ctx do
        entry =
          Map.reject(%{"workflow" => "build", "access" => unquote(access)}, &is_nil(elem(&1, 1)))

        process!(ctx, [entry])
        {_work_item, queued} = queued!(ctx)
        claimed_levels(ctx, queued)
        run = Repo.get_by!(Run, dispatch_run_id: queued.id)

        assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run) == unquote(write?)

        Repo.delete_all(from c in RunCredential, where: c.run_id == ^run.id)
        assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run) == unquote(write?)

        set!(Run, run.id, run_documents: nil)
        assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run) == unquote(write?)
      end
    end

    # Cancel run reads the first source the run has: its credential entries before its
    # documents, its documents before its stage entry. Each case gives the sources
    # different levels.
    @tag needs: [:factory, :workflow_model]
    test "Cancel run takes the credential entries first, then the documents", ctx do
      process!(ctx, [%{"workflow" => "build", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)
      claimed_levels(ctx, queued)
      run = Repo.get_by!(Run, dispatch_run_id: queued.id)

      # An entry of write, with documents that say read.
      {1, _rows} =
        Repo.update_all(from(c in RunCredential, where: c.run_id == ^run.id),
          set: [access: :write]
        )

      assert sent_documents(queued)["access"] == "read"
      assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run)

      # No entry, documents that say write, and a stage entry that lowers to read.
      Repo.delete_all(from c in RunCredential, where: c.run_id == ^run.id)
      documents!(run, &Map.put(&1, "access", "write"))
      assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run)

      set!(Run, run.id, run_documents: nil)
      refute Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run)
    end

    # The example domain pushes, as the software domain does (`Apiary.Lingo.Domain.pushes?/1`).
    @tag needs: [:factory, :workflow_model]
    test "Cancel run reads a write run as one that pushes in any domain that pushes", ctx do
      process!(ctx, [%{"workflow" => "build", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)
      claimed_levels(ctx, queued)
      run = Repo.get_by!(Run, dispatch_run_id: queued.id)

      {1, _rows} =
        Repo.update_all(from(c in RunCredential, where: c.run_id == ^run.id),
          set: [access: :write]
        )

      assert Apiary.Runs.Cancel.write_run?(%{ctx.scope.workspace | domain: "example"}, run)
    end

    # A text of the documents may have a NUL, which JSON writes as an escape.
    @tag needs: [:factory, :workflow_model]
    test "Cancel run reads the access of documents with a NUL in a text", ctx do
      process!(ctx, [%{"workflow" => "build"}])
      {_work_item, queued} = queued!(ctx)
      claimed_levels(ctx, queued)
      run = Repo.get_by!(Run, dispatch_run_id: queued.id)
      Repo.delete_all(from c in RunCredential, where: c.run_id == ^run.id)

      documents!(run, fn documents ->
        documents
        |> Map.put("access", "write")
        |> put_in(["subject", "title"], "Checkout \u0000 storefront")
      end)

      assert Repo.get!(Run, run.id).run_documents =~ "\\u0000"
      assert Apiary.Runs.Cancel.write_run?(ctx.scope.workspace, run)
    end

    # The claim reads the run's level once, for its documents and its entries: they take the
    # level it is given, not one read again. The work entry reads at every level, and only
    # `write` has a push entry.
    test "form_work/4 and push_from/3 form the entries of the level they are given", ctx do
      {work_item, queued} = queued!(ctx)

      case Repo.get_by(RunHarness, dispatch_run_id: queued.id) do
        nil ->
          Repo.insert!(%RunHarness{
            dispatch_run_id: queued.id,
            state: :resolved,
            origin: :none,
            access_level: :write
          })

        walk ->
          set!(RunHarness, walk.id, access_level: :write)
      end

      assert RunCredentials.run_access(queued) == :write

      for level <- [:read, :write_no_push, :write] do
        assert {:ok, %RunCredential{name: "work-1", purpose: :work, access: :read} = work} =
                 RunCredentials.form_work(queued, work_item, @target, level)

        push = RunCredentials.push_from(work, level, paths(work_item))

        if level == :write,
          do: assert(%RunCredential{name: "push-1", purpose: :push, access: :write} = push),
          else: assert(push == nil)
      end
    end

    @tag needs: [:factory, :workflow_model]
    test "a save that raises a waiting run's entry raises the run", ctx do
      queued =
        renewed!(ctx, [%{"workflow" => "build", "access" => "read"}], [%{"workflow" => "build"}])

      assert claimed_levels(ctx, queued) == {:write, :write}
    end

    @tag needs: [:factory, :workflow_model]
    test "a save that lowers a waiting run's entry lowers the run", ctx do
      queued =
        renewed!(ctx, [%{"workflow" => "build"}], [%{"workflow" => "build", "access" => "read"}])

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "a stage's run has its entry's level", ctx do
      process!(ctx, [%{"workflow" => "build"}])
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued) == {:write, :write}
    end

    @tag needs: [:factory, :workflow_model]
    test "an explore-a-ticket run at an entry of another workflow reads", ctx do
      queued = moved!(ctx, [%{"workflow" => "explore-a-ticket"}], [%{"workflow" => "lint"}])

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "an explore-a-ticket run of a version with no entry at its place reads", ctx do
      queued = moved!(ctx, [%{"workflow" => "explore-a-ticket"}], [])

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "an explore-a-ticket run whose stage its version does not have reads", ctx do
      process!(ctx, [%{"workflow" => "explore-a-ticket"}])
      {_work_item, queued} = queued!(ctx)
      set!(DispatchRun, queued.id, stage_id: "st_p9w5cvh311")

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    @tag needs: [:factory, :workflow_model]
    test "an explore-a-ticket entry with read access reads, in its documents and its token",
         ctx do
      process!(ctx, [%{"workflow" => "explore-a-ticket", "access" => "read"}])
      {_work_item, queued} = queued!(ctx)

      assert claimed_levels(ctx, queued) == {:read, :read}
    end

    test "fills the target path exactly as the adapter wrote it", ctx do
      ctx = %{ctx | scope: with_domain(ctx.scope, "example")}
      {work_item, _queued} = queued!(ctx)
      retarget!(work_item, "Team/Shop-Two")
      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      assert [%RunCredential{apply: [%{"paths" => paths} | _rest]}] = entries()
      assert paths == ["/Team/Shop-Two.git/*", "/Team/Shop-Two/*"]
    end

    test "starts with no entry when its one destination ended", ctx do
      {work_item, queued} = queued!(ctx)

      set!(Collection, collection_of(work_item).id,
        ended_at: DateTime.utc_now(),
        ended_reason: :not_listed
      )

      assert RunCredentials.form_work(queued, work_item, @target) ==
               {:end, :target_access_gone}

      assert {:ok, %{registered: %Run{}}} = claim(ctx)
      assert entries() == []
    end

    test "form_work/3 ends target_access_gone when the collection's connection is not connected",
         ctx do
      # A connection that ends closes its work items' runs before a claim takes them
      # (`end_cause` `closed`), so the claim never reaches here for one.
      {work_item, queued} = queued!(ctx)
      target = %{system: "forge.example.com", path: "acme/shop"}

      set!(Connection, work_item.connection_id,
        state: :ended,
        ended_at: DateTime.utc_now(),
        ended_reason: :adapter_reported
      )

      assert RunCredentials.form_work(queued, work_item, target) ==
               {:end, :target_access_gone}
    end

    test "ends target_access_gone for a target path the apply items refuse", ctx do
      ctx = %{ctx | scope: with_domain(ctx.scope, "example")}

      for path <- ["acme/../shop", "acme//shop", "acme/shop*", "acme/shop?x", "acme/shop#x"] do
        {work_item, queued} = queued!(ctx)
        retarget!(work_item, path)
        target = %{system: "forge.example.com", path: path}

        assert RunCredentials.form_work(queued, work_item, target) ==
                 {:end, :target_access_gone},
               inspect(path)

        # An Explore run with a destination whose path the templates refuse ends.
        assert {:ok, :none} = claim(ctx)

        assert %DispatchRun{state: :ended, end_cause: :target_access_gone} =
                 Repo.reload!(queued)
      end

      assert entries() == []
    end

    test "form_work/3 refuses each refused character class before it fills", ctx do
      {work_item, queued} = queued!(ctx)

      # No U+0000: a target is a column of text, which cannot hold one, so no collection's
      # target and no work item's has one.
      spaces =
        [0x09, 0x0A, 0x1F, 0x20, 0x7F, 0xFEFF, 0x85, 0xA0, 0x1680, 0x2000, 0x2005] ++
          [0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000]

      paths =
        ["acme/../shop", "..", "acme//shop", "acme/shop*", "acme/shop?x", "acme/shop#x"] ++
          ["Acme/Shop%2E", "acme\\shop", "/acme/shop", "acme/shop/", "acme/./shop"] ++
          ["acme/;shop", "acme/.;shop", "acme/sh{op", "acme/sh}op"] ++
          for code <- spaces, do: "acme/sh" <> <<code::utf8>> <> "op"

      for path <- paths do
        retarget!(work_item, path)

        assert RunCredentials.form_work(queued, work_item, %{
                 system: "forge.example.com",
                 path: path
               }) ==
                 {:end, :target_access_gone},
               inspect(path)
      end

      for path <- ["acme/shop", "acme/.shop", "acme./shop", "owner/my.repo", "a;b"] do
        retarget!(work_item, path)

        assert {:ok, %RunCredential{}} =
                 RunCredentials.form_work(queued, work_item, %{
                   system: "forge.example.com",
                   path: path
                 }),
               path
      end
    end
  end

  describe "the collection that can change the run's target" do
    test "is the ticket's, for a ticket from a code forge, before an older one", ctx do
      older = forge_collection!(ctx)
      set!(Collection, older.id, inserted_at: ~U[2026-01-01 00:00:00.000000Z])
      {work_item, queued} = queued!(ctx)

      # An Explore run reads both (`form_destinations/1`); the work entry of any other run
      # takes the ticket's.
      assert {:ok, %RunCredential{} = entry} =
               RunCredentials.form_work(queued, work_item, @target)

      assert entry.connection_id == work_item.connection_id
      assert entry.adapter_id == work_item.adapter_id
      assert [%{"collection_id" => id}] = entry.resources
      assert id == collection_of(work_item).id
    end

    test "is a forge's collection of the workspace, for a ticket from a tracker", ctx do
      # The tracker's ticket's collection has the same target, and its adapter declares
      # apply items, yet it never counts: its adapter has no `targets`.
      {work_item, _queued} = tracker_queued!(ctx, @target)
      forge = forge_collection!(ctx)
      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      assert [entry] = entries()
      assert entry.connection_id == forge.connection_id
      assert entry.adapter_id == forge.adapter_id
      refute entry.connection_id == work_item.connection_id

      assert entry.resources == [
               %{
                 "collection_id" => forge.id,
                 "external_ref" => forge.external_ref,
                 "path" => "acme/shop"
               }
             ]

      assert [%{"paths" => ["/acme/shop.git/*", "/acme/shop/*"]}, _api] = entry.apply
    end

    test "is found for a work item with no ticket", ctx do
      # A work item whose ticket's row is gone (`item_id` nil): the matching collections
      # are read without it. The claim ends such an explore run `ticket_gone` first.
      {work_item, queued} = tracker_queued!(ctx, @target)
      forge = forge_collection!(ctx)
      forge_id = forge.id

      assert {:ok, %RunCredential{resources: [%{"collection_id" => ^forge_id}]} = entry} =
               RunCredentials.form_work(queued, %{work_item | item_id: nil}, @target)

      assert entry.connection_id == forge.connection_id
      assert entry.adapter_id == forge.adapter_id
    end

    test "is never one of an adapter without targets, even when its target matches", ctx do
      {work_item, queued} = tracker_queued!(ctx, @target)

      for targets <- [nil, false] do
        set!(Node, work_item.adapter_id, targets: targets)
        assert RunCredentials.form_work(queued, work_item, @target) == {:ok, nil}
      end
    end

    test "is the oldest, by when it was kept, then by id", ctx do
      {work_item, queued} = tracker_queued!(ctx)
      at = ~U[2026-01-01 00:00:00.000000Z]
      [first, second, third] = for _n <- 1..3, do: forge_collection!(ctx)
      set!(Collection, first.id, inserted_at: DateTime.add(at, 1))
      set!(Collection, second.id, inserted_at: at)
      set!(Collection, third.id, inserted_at: at)
      [low, _high] = Enum.sort([second.id, third.id])

      assert {:ok, %RunCredential{resources: [%{"collection_id" => ^low}]}} =
               RunCredentials.form_work(queued, work_item, @target)
    end

    test "is a live one on a connected connection, before an older one that is not", ctx do
      {work_item, queued} = tracker_queued!(ctx)
      ended = forge_collection!(ctx)
      disconnected = forge_collection!(ctx)
      live = forge_collection!(ctx)
      set!(Collection, ended.id, ended_at: DateTime.utc_now(), ended_reason: :not_listed)

      set!(Connection, disconnected.connection_id,
        state: :ended,
        ended_at: DateTime.utc_now(),
        ended_reason: :adapter_reported
      )

      for {collection, n} <- Enum.with_index([ended, disconnected, live]) do
        set!(Collection, collection.id,
          inserted_at: DateTime.add(~U[2026-01-01 00:00:00.000000Z], n)
        )
      end

      live_id = live.id

      assert {:ok, %RunCredential{resources: [%{"collection_id" => ^live_id}]}} =
               RunCredentials.form_work(queued, work_item, @target)
    end

    test "ends the run target_access_gone where each one ended or is disconnected", ctx do
      {work_item, queued} = tracker_queued!(ctx)
      ended = forge_collection!(ctx)
      set!(Collection, ended.id, ended_at: DateTime.utc_now(), ended_reason: :not_listed)

      assert RunCredentials.form_work(queued, work_item, @target) ==
               {:end, :target_access_gone}

      {work_item, queued} = tracker_queued!(ctx)
      disconnected = forge_collection!(ctx)

      set!(Connection, disconnected.connection_id,
        state: :ended,
        ended_at: DateTime.utc_now(),
        ended_reason: :adapter_reported
      )

      assert RunCredentials.form_work(queued, work_item, @target) ==
               {:end, :target_access_gone}
    end
  end

  describe "no entry, and the run runs as before" do
    test "for an adapter that declares no apply items", ctx do
      {_work_item, _queued} = queued!(ctx, nil)
      assert {:ok, %{registered: %Run{}}} = claim(ctx)
      assert entries() == []
    end

    test "for a run with no target", ctx do
      {work_item, queued} = queued!(ctx)
      assert RunCredentials.form_work(queued, work_item, nil) == {:ok, nil}
    end

    test "for a run with no collection that can change its target", ctx do
      {work_item, queued} = tracker_queued!(ctx)

      # One of another target, of another system, and of another workspace.
      forge_collection!(ctx, %{@target | path: "acme/other"})
      forge_collection!(ctx, %{@target | system: "other.example.com"})
      other = collection_fixture(sign_up_fixture().scope, target_path: "acme/shop")
      set!(Collection, other.id, target_system: "forge.example.com")
      set!(Node, other.adapter_id, source_apply: @apply, targets: true)

      # One unassigned, and one in another workspace of the same organisation.
      unassigned = forge_collection!(ctx)
      set!(Collection, unassigned.id, workspace_id: nil)
      elsewhere = forge_collection!(ctx)
      workspace = workspace_fixture(ctx.scope.organisation)
      set!(Collection, elsewhere.id, workspace_id: workspace.id)

      assert RunCredentials.form_work(queued, work_item, @target) == {:ok, nil}

      # The Explore run reads the workspace's two destinations, and no other collection.
      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      assert entries() |> Enum.flat_map(& &1.resources) |> Enum.map(& &1["path"]) |> Enum.sort() ==
               ["acme/other", "acme/shop"]
    end

    test "for a run with no apply items, even when its collection ended", ctx do
      {work_item, _queued} = queued!(ctx, nil)

      set!(Collection, collection_of(work_item).id,
        ended_at: DateTime.utc_now(),
        ended_reason: :not_listed
      )

      assert {:ok, %{registered: %Run{}}} = claim(ctx)
      assert entries() == []
    end
  end

  describe "a run that builds its target's environment image" do
    @describetag needs: [:factory, :registry]

    test "gets the work entry of a run of its work item: the collection that can change its target, at its access level",
         ctx do
      # The collection whose environment the run builds: its adapter declares apply items
      # but has never said `targets`, so it cannot change the target.
      building =
        collection_fixture(ctx.scope,
          target_system: @target.system,
          target_path: @target.path,
          environment_ref: "env-1"
        )

      set!(Node, building.adapter_id, source_apply: @apply)
      assert Repo.get!(Node, building.adapter_id).targets == nil
      {work_item, queued} = queued!(ctx)

      assert {:ok, %{registered: %Run{}}} = claim(ctx)
      assert %DispatchRun{source_collection_id: building_id} = Repo.get!(DispatchRun, queued.id)
      assert building_id == building.id

      # The run's walk reads, so its entry is read and it has no push entry.
      assert [
               %RunCredential{
                 name: "work-1",
                 access: :read,
                 resources: [%{"path" => "acme/shop", "collection_id" => collection_id}],
                 apply: [%{"paths" => ["/acme/shop.git/*", "/acme/shop/*"]}, _api] = apply
               }
             ] = entries()

      assert collection_id == collection_of(work_item).id
      refute Enum.any?(apply, &Map.has_key?(&1, "push_refs"))
    end
  end

  describe "the branch a write run may push to" do
    # A run of the queue for a new work item, whose harness walk has `level`.
    defp queued_at!(ctx, level) do
      {work_item, queued} = queued!(ctx)

      case Repo.get_by(RunHarness, dispatch_run_id: queued.id) do
        nil ->
          Repo.insert!(%RunHarness{
            dispatch_run_id: queued.id,
            state: :resolved,
            origin: :none,
            access_level: level
          })

        walk ->
          set!(RunHarness, walk.id, access_level: level)
      end

      {work_item, queued}
    end

    defp branch(%WorkItem{place_name: name}), do: "refs/heads/qory/" <> name

    # The paths a run of `work_item` may push in a software workspace: those of its
    # `write_place` (`Apiary.Lingo.Domain.write_paths/2`); nil for no work item.
    defp paths(nil), do: nil

    defp paths(%WorkItem{place_name: name}) do
      place = Apiary.Lingo.Domain.write_place(nil, name, "R_1")
      Apiary.Lingo.Domain.write_paths(nil, place.ref)
    end

    # The run configuration with the entries of the claimed run `run`, as it is sent.
    defp document(run) do
      entries =
        for entry <- [RunCredentials.work(run), RunCredentials.push(run)], entry, do: entry.entry

      Jason.encode!(%{"version" => 1, "credentials" => entries})
    end

    defp entry!(purpose), do: Enum.find(entries(), &(&1.purpose == purpose))

    test "a write run in another target than its work item's has both entries in that target",
         ctx do
      {work_item, queued} = queued_at!(ctx, :write)

      # A confirmed work item has its targets in rows and none in its old columns; a stage
      # run after Explore runs in one of them.
      api = %{system: "forge.example.com", path: "acme/api"}
      collection = forge_collection!(ctx, api)

      shop_id =
        Target.id_of(
          work_item.organisation_id,
          work_item.workspace_id,
          WorkItem.target(work_item)
        )

      target_id =
        Target.id_of(work_item.organisation_id, work_item.workspace_id, %{
          adapter_id: collection.adapter_id,
          collection_external_ref: collection.target_collection_external_ref,
          system: api.system,
          path: api.path
        })

      {:ok, _work_item} =
        WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
          {Repo.get!(Target, shop_id), "The shop shows the export."},
          {Repo.get!(Target, target_id), "The API makes the PDF."}
        ])

      set!(WorkItem, work_item.id,
        target_collection_external_ref: nil,
        target_system: nil,
        target_path: nil
      )

      # A run of Explore reads the workspace's destinations, so the run is one after it.
      set!(DispatchRun, queued.id, target_id: target_id, explore: false)
      assert {:ok, %{registered: %Run{}}} = claim(ctx)

      for purpose <- [:work, :push] do
        entry = entry!(purpose)
        assert [%{"collection_id" => id, "path" => "acme/api"}] = entry.resources
        assert id == collection.id
        assert hd(entry.apply)["paths"] == ["/acme/api.git/*", "/acme/api/*"]
      end
    end

    test "a write run has a read work-1 with no push_refs, and a push-1 with the branch", ctx do
      {work_item, _queued} = queued_at!(ctx, :write)
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)

      assert [%RunCredential{name: "push-1"}, %RunCredential{name: "work-1"}] = entries()
      assert work_item.public_id =~ ~r/\Awi_[0-9a-z]{16}\z/

      assert %RunCredential{access: :read, apply: [_code, _api] = work_apply} = entry!(:work)
      refute Enum.any?(work_apply, &Map.has_key?(&1, "push_refs"))

      assert %RunCredential{access: :write, apply: [_code, _api] = push_apply} = entry!(:push)
      assert Enum.map(push_apply, & &1["push_refs"]) == [[branch(work_item)], [branch(work_item)]]

      # Both entries have the same connection, adapter, resource and items, but the branch.
      work = entry!(:work)
      push = entry!(:push)

      assert {work.connection_id, work.adapter_id, work.resources} ==
               {push.connection_id, push.adapter_id, push.resources}

      assert Enum.map(push_apply, &Map.delete(&1, "push_refs")) == work_apply

      # The run configuration has push_refs last in each push item, as the schema orders the
      # members, and `purpose` push on the entry.
      %{entry: %{values: values}} = RunCredentials.push(run)
      assert {"purpose", "push"} = List.keyfind(values, "purpose", 0)
      {"apply", items} = List.keyfind(values, "apply", 0)

      for item <- items,
          do: assert({"push_refs", [branch(work_item)]} == List.last(item.values))

      [work_entry, push_entry] = Jason.decode!(document(run))["credentials"]
      assert %{"name" => "work-1", "purpose" => "work"} = work_entry
      refute Map.has_key?(work_entry, "placeholders")
      refute Enum.any?(work_entry["apply"], &Map.has_key?(&1, "push_refs"))
      assert %{"name" => "push-1", "purpose" => "push"} = push_entry
      refute Map.has_key?(push_entry, "placeholders")

      assert Enum.map(push_entry["apply"], & &1["push_refs"]) == [
               [branch(work_item)],
               [branch(work_item)]
             ]
    end

    test "a write run's push-1 has each item's methods unchanged, between paths and push_refs",
         ctx do
      {work_item, _queued} = queued_at!(ctx, :write)
      [git, api] = @apply
      read = Map.put(api, "methods", ["GET", "HEAD"])
      set!(Node, work_item.adapter_id, source_apply: [git, read])
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)

      assert %RunCredential{apply: [push_git, push_read]} = entry!(:push)
      refute Map.has_key?(push_git, "methods")
      assert push_read["methods"] == ["GET", "HEAD"]
      assert push_read["push_refs"] == [branch(work_item)]

      %{entry: entry} = RunCredentials.push(run)
      [_listed_git, listed_read] = entry["apply"]

      assert Enum.map(listed_read.values, &elem(&1, 0)) ==
               ~w(hosts scheme paths methods push_refs)

      [_work_entry, push_entry] = Jason.decode!(document(run))["credentials"]
      assert Enum.map(push_entry["apply"], & &1["methods"]) == [nil, ["GET", "HEAD"]]
      assert Apiary.Policy.Schema.validate(document(run)) == :ok
    end

    for level <- [:read, :write_no_push] do
      test "a #{level} run has a read work-1 with no push_refs and no push entry", ctx do
        {_work_item, _queued} = queued_at!(ctx, unquote(level))
        assert {:ok, %{registered: %Run{} = run}} = claim(ctx)

        assert [%RunCredential{name: "work-1", access: :read, apply: apply}] = entries()
        assert length(apply) == 2
        refute Enum.any?(apply, &Map.has_key?(&1, "push_refs"))
        assert RunCredentials.push(run) == nil
        refute document(run) =~ "push_refs"
        refute document(run) =~ "push"
      end
    end

    test "the same work item has the same branch each time, another work item its own", ctx do
      {work_item, queued} = queued!(ctx)
      {other, other_queued} = queued!(ctx)
      assert work_item.public_id != other.public_id

      refs = fn work_item, queued ->
        for _again <- 1..2 do
          assert {:ok, %RunCredential{} = work} =
                   RunCredentials.form_work(queued, work_item, @target, :write)

          assert %RunCredential{apply: apply} =
                   RunCredentials.push_from(work, :write, paths(work_item))

          apply |> Enum.map(& &1["push_refs"]) |> Enum.uniq()
        end
      end

      assert refs.(work_item, queued) == [[[branch(work_item)]], [[branch(work_item)]]]
      assert refs.(other, other_queued) == [[[branch(other)]], [[branch(other)]]]
    end

    test "push_refs in an adapter's template are dropped, and only the push entry gets them",
         ctx do
      template = Enum.map(@apply, &Map.put(&1, "push_refs", ["refs/heads/main"]))
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: template)
      target_candidate!(work_item)
      queued = queue!(work_item)

      for level <- [:read, :write_no_push, :write] do
        assert {:ok, %RunCredential{apply: apply} = work} =
                 RunCredentials.form_work(queued, work_item, @target, level)

        assert length(apply) == 2
        refute Enum.any?(apply, &Map.has_key?(&1, "push_refs")), inspect(level)

        push = RunCredentials.push_from(work, level, paths(work_item))

        if level == :write do
          assert Enum.map(push.apply, & &1["push_refs"]) == [
                   [branch(work_item)],
                   [branch(work_item)]
                 ]
        else
          assert push == nil
        end
      end

      # A work item with no public id, which the database does not store, ends the run.
      nil_item = %{work_item | place_name: nil}

      assert RunCredentials.form_work(queued, nil_item, @target, :write) ==
               {:end, :write_without_work_item}
    end

    test "a write run with no work item ends write_without_work_item and has no entry", ctx do
      {work_item, queued} = queued!(ctx)
      collection = RunCredentials.work_collection(queued, work_item, @target)

      assert RunCredentials.work_from(queued, nil, collection, @target, :write) ==
               {:end, :write_without_work_item}

      assert RunCredentials.form_work(queued, nil, @target, :write) == {:ok, nil}
      assert entries() == []

      # A work item whose place has no name has no branch either: the database refuses to store
      # one, so only a struct is such.
      assert RunCredentials.work_from(
               queued,
               %{work_item | place_name: nil},
               collection,
               @target,
               :write
             ) == {:end, :write_without_work_item}

      # No work entry, so no push entry.
      assert RunCredentials.push_from(nil, :write, paths(work_item)) == nil
    end

    test "a read or write-no-push run with no work item has a read entry and no push entry",
         ctx do
      {work_item, queued} = queued!(ctx)
      collection = RunCredentials.work_collection(queued, work_item, @target)

      for level <- [:read, :write_no_push] do
        assert {:ok, %RunCredential{access: :read, apply: apply} = work} =
                 RunCredentials.work_from(queued, nil, collection, @target, level)

        assert length(apply) == 2
        refute Enum.any?(apply, &Map.has_key?(&1, "push_refs"))
        assert RunCredentials.push_from(work, level, paths(nil)) == nil
      end
    end

    test "the branch of a work item is the software type's refs/heads/qory/ and its place's name",
         ctx do
      {work_item, queued} = queued!(ctx)
      collection = RunCredentials.work_collection(queued, work_item, @target)
      pinned = %{work_item | place_name: "6-keep-the-price"}

      assert {:ok, %RunCredential{} = work} =
               RunCredentials.work_from(queued, pinned, collection, @target, :write)

      assert %RunCredential{name: "push-1", purpose: :push, access: :write, apply: apply} =
               RunCredentials.push_from(work, :write, paths(pinned))

      assert Enum.map(apply, & &1["push_refs"]) == [
               ["refs/heads/qory/6-keep-the-price"],
               ["refs/heads/qory/6-keep-the-price"]
             ]
    end

    test "the run configuration with push_refs passes the schema, one with another member fails",
         ctx do
      {_work_item, _queued} = queued_at!(ctx, :write)
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)
      assert Apiary.Policy.Schema.validate(document(run)) == :ok

      for {name, change} <- [
            {"another member", &Map.put(&1, "branch", "main")},
            {"a tag", &Map.put(&1, "push_refs", ["refs/tags/v1"])},
            {"a name that is no ref", &Map.put(&1, "push_refs", ["qory/wi_01"])},
            {"no ref", &Map.put(&1, "push_refs", [])},
            {"the member before push_refs",
             &(&1 |> Map.delete("push_refs") |> Map.put("push_ref", "refs/heads/qory/wi_01"))}
          ] do
        decoded = Jason.decode!(document(run))
        changed = update_in(decoded, ["credentials", Access.at(1), "apply", Access.at(0)], change)
        assert {:error, _} = Apiary.Policy.Schema.validate(Jason.encode!(changed)), name
      end

      # A purpose that is none of harness, work and push fails.
      decoded = Jason.decode!(document(run))
      changed = put_in(decoded, ["credentials", Access.at(1), "purpose"], "merge")
      assert {:error, _} = Apiary.Policy.Schema.validate(Jason.encode!(changed))
    end
  end

  describe "the table" do
    test "keeps a row in its run's organisation and workspace, each entry by its name", ctx do
      {work_item, _queued} = queued!(ctx)
      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)
      [entry] = entries()
      other = sign_up_fixture().scope

      connection = Repo.get!(Connection, work_item.connection_id)

      grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          connection.organisation_id,
          %{id: connection.adapter_id},
          connection,
          "G_table"
        )

      # A harness entry is linked to its grant and to no connection.
      harness = &Map.merge(%{purpose: "harness", connection_id: nil, grant_id: grant.id}, &1)

      other_connection =
        Repo.get!(Connection, work_item_fixture(other).connection_id)

      row = fn changes ->
        Map.merge(
          %{
            id: Ecto.UUID.generate(),
            organisation_id: entry.organisation_id,
            workspace_id: entry.workspace_id,
            run_id: run.id,
            connection_id: work_item.connection_id,
            adapter_id: work_item.adapter_id,
            name: "work-2",
            purpose: "work",
            access: "read",
            resources: [%{"path" => "acme/shop"}],
            apply: [%{"hosts" => ["git.example.com"], "scheme" => "bearer"}],
            inserted_at: DateTime.utc_now()
          },
          changes
        )
      end

      uuids = ~w(id organisation_id workspace_id run_id connection_id adapter_id grant_id)a

      insert = fn changes ->
        row = row.(changes)

        row =
          Enum.reduce(
            uuids,
            row,
            &Map.update(&2, &1, nil, fn id -> id && Ecto.UUID.dump!(id) end)
          )

        Repo.insert_all("run_credentials", [row])
      end

      for {changes, constraint} <- [
            {%{name: "work-1"}, "run_credentials_run_id_name_index"},
            # Another organisation's place: the run is not of that workspace.
            {harness.(%{
               name: "harness-2",
               organisation_id: other.organisation.id,
               workspace_id: other.workspace.id
             }), "run_credentials_run_id_fkey"},
            {harness.(%{name: "harness-2", workspace_id: other.workspace.id}),
             "run_credentials_workspace_id_fkey"},
            {harness.(%{name: "harness-1", access: "write"}), "run_credentials_entry_check"},
            {%{name: "harness-1"}, "run_credentials_entry_check"},
            {%{name: "work-10"}, "run_credentials_entry_check"},
            # A work entry is not named for the push, and a push entry reads nowhere.
            {%{name: "push-1"}, "run_credentials_entry_check"},
            {%{name: "push-2", purpose: "push", access: "read"}, "run_credentials_entry_check"},
            # A push entry writes, and its name starts with its purpose.
            {%{name: "push-1", purpose: "push"}, "run_credentials_entry_check"},
            {%{name: "work-2", purpose: "push", access: "write"}, "run_credentials_entry_check"},
            {%{name: "push-0", purpose: "push", access: "write"}, "run_credentials_entry_check"},
            {harness.(%{name: "harness-1", apply: []}), "run_credentials_values_check"},
            {harness.(%{name: "harness-1", resources: [1]}), "run_credentials_values_check"},
            {harness.(%{name: "harness-1", placeholders: []}), "run_credentials_values_check"},
            # A harness entry has a grant and no connection; a work or push entry the
            # other way round.
            {%{name: "harness-1", purpose: "harness"}, "run_credentials_link_check"},
            {harness.(%{name: "harness-1", grant_id: nil}), "run_credentials_link_check"},
            {%{grant_id: grant.id}, "run_credentials_link_check"},
            {%{connection_id: nil}, "run_credentials_link_check"},
            {harness.(%{name: "harness-1", connection_id: work_item.connection_id}),
             "run_credentials_link_check"}
          ] do
        error = assert_raise Postgrex.Error, fn -> insert.(changes) end

        assert error.postgres.constraint == constraint,
               inspect({changes, error.postgres.constraint})
      end

      assert {1, _rows} = insert.(harness.(%{name: "harness-1"}))

      # A push entry has push_refs on every apply item.
      pushing = %{
        name: "push-1",
        purpose: "push",
        access: "write",
        apply: [
          %{
            "hosts" => ["git.example.com"],
            "scheme" => "bearer",
            "push_refs" => ["refs/heads/qory/x"]
          }
        ]
      }

      error = assert_raise Postgrex.Error, fn -> insert.(Map.delete(pushing, :apply)) end
      assert error.postgres.constraint == "run_credentials_push_refs_check"

      # A row with a connection still has one of the run's organisation.
      error =
        assert_raise Postgrex.Error, fn ->
          insert.(Map.put(pushing, :connection_id, other_connection.id))
        end

      assert error.postgres.constraint == "run_credentials_connection_id_fkey"

      assert {1, _rows} = insert.(pushing)

      # A run has a push entry for each place it may push to.
      assert {1, _rows} = insert.(%{pushing | name: "push-2"})

      # The apply items of the first credential sealed are kept on a work or a push entry
      # alone.
      kept = fn name ->
        Repo.query!(
          "UPDATE run_credentials SET issued_apply = '[{\"hosts\": []}]'::jsonb " <>
            "WHERE run_id = $1 AND name = $2",
          [Ecto.UUID.dump!(run.id), name]
        )
      end

      assert %{num_rows: 1} = kept.("push-1")

      # A harness entry keeps the apply items of its first credential too.
      assert %{num_rows: 1} = kept.("harness-1")

      error = assert_raise Postgrex.Error, fn -> insert.(harness.(%{name: "harness-1"})) end
      assert error.postgres.constraint == "run_credentials_run_id_name_index"

      # Another organisation's connection is not this run's.
      other_connection = ticket_connection_fixture(other)

      error =
        assert_raise Postgrex.Error, fn ->
          Repo.query!(
            "UPDATE run_credentials SET connection_id = $2 WHERE run_id = $1 AND name = 'work-1'",
            [Ecto.UUID.dump!(run.id), Ecto.UUID.dump!(other_connection.id)]
          )
        end

      assert error.postgres.constraint == "run_credentials_connection_id_fkey"

      # A harness entry's grant may be of another organisation: an assigned grant.
      other_grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          other.organisation.id,
          %{id: other_connection.adapter_id},
          other_connection,
          "G_other"
        )

      assert {1, _rows} = insert.(harness.(%{name: "harness-2", grant_id: other_grant.id}))

      # The rows go with their run.
      Repo.delete!(run)
      assert entries() == []
    end
  end

  describe "the harness entries" do
    @harness_source %{"git" => "https://git.example.com/acme/harness", "ref" => "v1"}
    @tools_source %{"git" => "https://git.example.com/acme/tools", "ref" => "v2"}

    # The walk of the run of the queue `queued` resolved with `links`, its pins on
    # git.example.com.
    defp walked!(queued, links) do
      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [
            state: :resolved,
            origin: :none,
            pins: [Map.put(@harness_source, "at", "c1"), Map.put(@tools_source, "at", "c2")],
            harness_links: links
          ]
        )

      queued
    end

    # A walk's link under `grant`, for `resources`, `{ref, path, sources}` each, `path`
    # nil for none.
    defp link(grant, resources, assigned \\ false) do
      %{
        "grant_id" => grant.id,
        "adapter_id" => grant.adapter_id,
        "grant_ref" => grant.grant_ref,
        "assigned" => assigned,
        "resources" => for({ref, _path, _sources} <- resources, do: ref),
        "paths" => for({ref, path, _sources} <- resources, path, into: %{}, do: {ref, path}),
        "sources" => for({ref, _path, sources} <- resources, into: %{}, do: {ref, sources})
      }
    end

    defp own_grant!(work_item) do
      connection = Repo.get!(Connection, work_item.connection_id)

      Apiary.HarnessReadsFixtures.live_grant_fixture(
        connection.organisation_id,
        %{id: connection.adapter_id},
        connection,
        "G_harness"
      )
    end

    # A second link's grant, as the walk stores it: the entries read no more of it.
    defp other_grant(grant),
      do: %{id: Ecto.UUID.generate(), adapter_id: grant.adapter_id, grant_ref: "G_other"}

    defp formed(queued, hosts \\ ["git.example.com"]) do
      RunCredentials.form_harness(Repo.get!(DispatchRun, queued.id), hosts)
    end

    test "a link of the run's organisation is one entry, its paths filled for each resource",
         ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      queued =
        walked!(queued, [
          link(grant, [
            {"R_h", "acme/harness", [@harness_source]},
            {"R_t", "acme/tools", [@tools_source]}
          ])
        ])

      assert {:ok, [entry]} = formed(queued)
      assert %RunCredential{name: "harness-1", purpose: :harness, access: :read} = entry
      assert entry.grant_id == grant.id
      assert entry.connection_id == nil

      # The item on a host outside the stack's hosts is left out.
      assert entry.apply == [
               %{
                 "hosts" => ["git.example.com"],
                 "scheme" => "basic",
                 "username" => "token-user",
                 "paths" => [
                   "/acme/harness.git/*",
                   "/acme/harness/*",
                   "/acme/tools.git/*",
                   "/acme/tools/*"
                 ]
               }
             ]

      assert [
               %{"resource_ref" => "R_h", "path" => "acme/harness", "sources" => [_]},
               %{"resource_ref" => "R_t", "path" => "acme/tools"}
             ] = entry.resources

      # No host of the stack: no entry.
      assert formed(queued, []) == {:ok, []}
    end

    test "a harness entry keeps each item's methods unchanged", ctx do
      [git, api] = @apply
      {work_item, queued} = queued!(ctx, [Map.put(git, "methods", ["GET", "POST"]), api])
      grant = own_grant!(work_item)

      queued =
        walked!(queued, [
          link(grant, [
            {"R_h", "acme/harness", [@harness_source]},
            {"R_t", "acme/tools", [@tools_source]}
          ])
        ])

      assert {:ok, [entry]} = formed(queued)

      assert entry.apply == [
               %{
                 "hosts" => ["git.example.com"],
                 "scheme" => "basic",
                 "username" => "token-user",
                 "methods" => ["GET", "POST"],
                 "paths" => [
                   "/acme/harness.git/*",
                   "/acme/harness/*",
                   "/acme/tools.git/*",
                   "/acme/tools/*"
                 ]
               }
             ]
    end

    test "an assigned link is one entry per resource", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      queued =
        walked!(queued, [
          link(
            grant,
            [{"R_h", "acme/harness", [@harness_source]}, {"R_t", "acme/tools", [@tools_source]}],
            true
          )
        ])

      assert {:ok, [first, second]} = formed(queued)
      assert {first.name, second.name} == {"harness-1", "harness-2"}
      assert [%{"paths" => ["/acme/harness.git/*", "/acme/harness/*"]}] = first.apply
      assert [%{"paths" => ["/acme/tools.git/*", "/acme/tools/*"]}] = second.apply
    end

    test "with no path for a resource, the item has no paths, and two such entries on one host overlap",
         ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      queued = walked!(queued, [link(grant, [{"R_h", nil, [@harness_source]}])])
      assert {:ok, [entry]} = formed(queued)
      assert [item] = entry.apply
      refute Map.has_key?(item, "paths")

      queued =
        walked!(queued, [
          link(
            grant,
            [{"R_h", nil, [@harness_source]}, {"R_t", "acme/tools", [@tools_source]}],
            true
          )
        ])

      assert formed(queued) == {:error, :integration_overlap, {:host, "git.example.com"}}
    end

    test "two items of one entry on one host, with no path for the resource, overlap", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      set!(Node, work_item.adapter_id,
        source_apply: [
          %{
            "hosts" => ["git.example.com"],
            "scheme" => "basic",
            "paths" => ["/{target.path}.git/*"]
          },
          %{"hosts" => ["git.example.com"], "scheme" => "basic", "paths" => ["/{target.path}/*"]}
        ]
      )

      # With the resource's path, the two items' paths do not overlap.
      queued = walked!(queued, [link(grant, [{"R_h", "acme/harness", [@harness_source]}])])
      assert {:ok, [entry]} = formed(queued)

      assert [%{"paths" => ["/acme/harness.git/*"]}, %{"paths" => ["/acme/harness/*"]}] =
               entry.apply

      queued = walked!(queued, [link(grant, [{"R_h", nil, [@harness_source]}])])
      assert formed(queued) == {:error, :integration_overlap, {:host, "git.example.com"}}
    end

    test "a path the templates refuse, and more than 32 paths, refuse the entries", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      queued = walked!(queued, [link(grant, [{"R_h", "acme/*", [@harness_source]}])])
      assert formed(queued) == {:error, :path_refused, {:source, @harness_source["git"]}}

      # A path with a space is refused too.
      spaced = %{"git" => "https://git.example.com/acme/my harness", "ref" => "v1"}
      queued = walked!(queued, [link(grant, [{"R_h", "acme/my harness", [spaced]}])])
      assert formed(queued) == {:error, :path_refused, {:source, spaced["git"]}}

      many = for n <- 1..17, do: {"R_#{n}", "acme/repo-#{n}", [@harness_source]}
      queued = walked!(queued, [link(grant, many)])
      assert formed(queued) == {:error, :too_many_paths, {:host, "git.example.com"}}
    end

    test "overlap?/1 compares the paths of items on a shared host, of one entry or of two" do
      item = &%{"hosts" => ["git.example.com"], "paths" => &1}

      assert RunCredentials.overlap?([[item.(["/acme/a/*"])], [item.(["/acme/a/x"])]])
      assert RunCredentials.overlap?([[item.(["/acme/{}/x"])], [item.(["/acme/b/x"])]])
      assert RunCredentials.overlap?([[item.(["/acme/ab*"])], [item.(["/acme/abc/d"])]])
      assert RunCredentials.overlap?([[item.(["/acme/ab*"])], [item.(["/acme/a*"])]])
      assert RunCredentials.overlap?([[item.(nil)], [item.(["/acme/b"])]])
      assert RunCredentials.overlap?([[item.([])], [item.(["/acme/b"])]])
      refute RunCredentials.overlap?([[item.(["/acme/a/*"])], [item.(["/acme/b/*"])]])
      refute RunCredentials.overlap?([[item.(["/acme/{}/x"])], [item.(["/acme/b/y"])]])

      # A starred prefix longer than a whole segment of the other path does not meet it.
      refute RunCredentials.overlap?([[item.(["/acme/ab*"])], [item.(["/acme/a/c"])]])
      refute RunCredentials.overlap?([[item.(["/acme/a/c"])], [item.(["/acme/ab*"])]])

      # Items of one entry are compared as the gateway compares them.
      assert RunCredentials.overlap?([[item.(nil), item.(["/a"])]])
      assert RunCredentials.overlap?([[item.(["/acme/a/*"]), item.(["/acme/a/x"])]])
      refute RunCredentials.overlap?([[item.(["/acme/a.git/*"]), item.(["/acme/a/*"])]])
      refute RunCredentials.overlap?([[item.(nil)]])

      refute RunCredentials.overlap?([
               [item.(nil)],
               [%{"hosts" => ["other.example.com"]}]
             ])

      # The adapter's items cause an overlap of one entry, one with no paths, and one on
      # a path no resource fills; the paths filled from the resources of two entries
      # cause the others: of one link, nested resources, and of two links, two accounts.
      host = "git.example.com"
      entry = fn grant, items, fixed -> %{grant: grant, items: items, fixed: fixed} end
      one = fn grant, paths -> entry.(grant, [item.(paths)], []) end

      assert RunCredentials.conflict([one.("G1", nil), one.("G2", ["/a"])]) ==
               {host, :integration}

      assert RunCredentials.conflict([entry.("G1", [item.(["/a"]), item.(["/a"])], [])]) ==
               {host, :integration}

      assert RunCredentials.conflict([one.("G1", ["/a/*"]), one.("G2", ["/a/b"])]) ==
               {host, :accounts}

      assert RunCredentials.conflict([one.("G1", ["/a/*"]), one.("G1", ["/a/b"])]) ==
               {host, {:nested, 0, 1}}

      fixed = fn grant, path -> entry.(grant, [item.([path, "/info/lfs/*"])], ["/info/lfs/*"]) end

      assert RunCredentials.conflict([fixed.("G1", "/a/*"), fixed.("G1", "/b/*")]) ==
               {host, :integration}

      assert RunCredentials.conflict([fixed.("G1", "/a/*"), fixed.("G2", "/b/*")]) ==
               {host, :integration}

      assert RunCredentials.conflict([one.("G1", ["/a"]), one.("G1", ["/b"])]) == nil
    end

    test "the entries of two links whose paths overlap are two accounts on one host", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      queued =
        walked!(queued, [
          link(grant, [{"R_t", "acme/tools", [@tools_source]}]),
          link(other_grant(grant), [
            {"R_s", "acme/tools/sub", [%{"git" => "https://git.example.com/acme/tools/sub"}]}
          ])
        ])

      assert formed(queued) == {:error, :overlap, {:host, "git.example.com"}}
    end

    test "a path of the adapter's item that no resource fills overlaps in every entry", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)

      set!(Node, work_item.adapter_id,
        source_apply: [
          %{
            "hosts" => ["git.example.com"],
            "scheme" => "basic",
            "paths" => ["/{target.path}.git/*", "/info/lfs/*"]
          }
        ]
      )

      # One entry alone takes the path.
      queued = walked!(queued, [link(grant, [{"R_h", "acme/harness", [@harness_source]}])])
      assert {:ok, [entry]} = formed(queued)
      assert [%{"paths" => ["/acme/harness.git/*", "/info/lfs/*"]}] = entry.apply

      # Two entries, of one link or of two, both claim it: the adapter's items cause it.
      queued =
        walked!(queued, [
          link(
            grant,
            [{"R_h", "acme/harness", [@harness_source]}, {"R_t", "acme/tools", [@tools_source]}],
            true
          )
        ])

      assert formed(queued) == {:error, :integration_overlap, {:host, "git.example.com"}}

      queued =
        walked!(queued, [
          link(grant, [{"R_h", "acme/harness", [@harness_source]}]),
          link(other_grant(grant), [{"R_t", "acme/tools", [@tools_source]}])
        ])

      assert formed(queued) == {:error, :integration_overlap, {:host, "git.example.com"}}
    end

    test "the claim writes the entries after the work entry", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)
      walked!(queued, [link(grant, [{"R_h", "acme/harness", [@harness_source]}])])

      assert {:ok, %{registered: %Run{} = run}} = claim(ctx)
      assert [%{name: "harness-1", row: row}] = RunCredentials.harness(run)
      assert row.grant_id == grant.id
      assert [%{"paths" => ["/acme/harness.git/*", "/acme/harness/*"]}] = row.apply
    end

    test "a claim ends the run for entries the run configuration cannot take", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)
      walked!(queued, [link(grant, [{"R_h", "acme/*", [@harness_source]}])])

      assert {:ok, _claimed} = claim(ctx)
      assert %DispatchRun{end_cause: :harness_unresolved} = Repo.get!(DispatchRun, queued.id)

      assert %RunHarness{
               state: :failed,
               failure: "harness_entries",
               failed_source: "https://git.example.com/acme/harness",
               failure_rule: %{
                 "rule" => "harness_entries",
                 "values" => %{"reason" => "path_refused"}
               }
             } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)
    end

    test "a claim ends the run for a refused path of a hidden harness with no source", ctx do
      {work_item, queued} = queued!(ctx)
      grant = own_grant!(work_item)
      walked!(queued, [link(grant, [{"R_h", "acme/*", [@harness_source]}])])

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
          set: [harness_hidden: true]
        )

      assert {:ok, _claimed} = claim(ctx)

      assert %RunHarness{
               failure: "harness_entries",
               failed_source: nil,
               failure_rule: %{"values" => values}
             } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

      assert values == %{"reason" => "path_refused"}
    end

    for hidden <- [false, true] do
      test "a claim ends the run for an overlap its integration causes, hidden: #{hidden}",
           ctx do
        {work_item, queued} = queued!(ctx)
        grant = own_grant!(work_item)

        walked!(queued, [
          link(
            grant,
            [{"R_h", nil, [@harness_source]}, {"R_t", "acme/tools", [@tools_source]}],
            true
          )
        ])

        {1, _rows} =
          Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
            set: [harness_hidden: unquote(hidden)]
          )

        assert {:ok, _claimed} = claim(ctx)

        # The adapter resolved no path for R_h: its integration causes the overlap. A
        # hidden harness keeps no host.
        assert %RunHarness{
                 failure: "harness_entries",
                 failed_source: nil,
                 failure_rule: %{"values" => values}
               } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

        if unquote(hidden) do
          assert values == %{"reason" => "integration_overlap"}
        else
          assert values == %{"reason" => "integration_overlap", "host" => "git.example.com"}
        end
      end
    end

    for hidden <- [false, true] do
      test "a claim ends the run for two nested resources of one assigned link, hidden: #{hidden}",
           ctx do
        {work_item, queued} = queued!(ctx)
        grant = own_grant!(work_item)
        sub = "https://git.example.com/acme/tools/sub"
        # A long address is cut to 512 code points, as the run's page shows a source.
        long = "https://git.example.com/acme/tools/sub/" <> String.duplicate("é", 600)

        nested = [
          {"R_a", "acme/tools", [@tools_source]},
          {"R_b", "acme/tools/sub", [%{"git" => sub}]}
        ]

        queued = walked!(queued, [link(grant, nested, true)])

        assert formed(queued) ==
                 {:error, :nested_sources,
                  {:nested, "git.example.com", @tools_source["git"], sub}}

        long_nested = [
          {"R_a", "acme/tools", [@tools_source]},
          {"R_b", "acme/tools/sub", [%{"git" => long}]}
        ]

        queued = walked!(queued, [link(grant, long_nested, true)])

        {1, _rows} =
          Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
            set: [harness_hidden: unquote(hidden)]
          )

        assert {:ok, _claimed} = claim(ctx)

        assert %RunHarness{
                 failure: "harness_entries",
                 failed_source: nil,
                 failure_rule: %{"values" => values}
               } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

        if unquote(hidden) do
          assert values == %{"reason" => "nested_sources"}
        else
          assert values == %{
                   "reason" => "nested_sources",
                   "host" => "git.example.com",
                   "first" => @tools_source["git"],
                   "second" => long |> String.to_charlist() |> Enum.take(512) |> List.to_string()
                 }

          assert String.length(values["second"]) == 512
        end
      end
    end

    test "a claim through a gateway the run's organisation controls ends the run for a link of another organisation's grant",
         ctx do
      {work_item, queued} = queued!(ctx)
      instance_scope = instance_admin_scope()
      connection = Repo.get!(Connection, work_item.connection_id)
      now = DateTime.utc_now()

      instance_connection =
        Repo.insert!(%Connection{
          public_id: Apiary.PublicId.generate(Connection.prefix()),
          organisation_id: instance_scope.organisation.id,
          adapter_id: connection.adapter_id,
          created_by_id: instance_scope.user.id,
          state: :connected,
          pass_nonce: :crypto.strong_rand_bytes(16),
          pass_nonce_used_at: now,
          connected_at: now
        })

      grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          instance_scope.organisation.id,
          %{id: connection.adapter_id},
          instance_connection,
          "G_instance"
        )

      queued = walked!(queued, [link(grant, [{"R_h", "acme/harness", [@harness_source]}], true)])

      assert {:ok, _claimed} = claim(ctx)

      assert %DispatchRun{end_cause: :harness_unresolved} = Repo.get!(DispatchRun, queued.id)

      assert %RunHarness{
               state: :failed,
               failure: "assigned_gateway",
               failed_source: "https://git.example.com/acme/harness"
             } = Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

      assert entries() == []
    end

    test "a claim keeps at most 512 code points of a long source it shows", ctx do
      {work_item, queued} = queued!(ctx)
      instance_scope = instance_admin_scope()
      connection = Repo.get!(Connection, work_item.connection_id)
      now = DateTime.utc_now()

      instance_connection =
        Repo.insert!(%Connection{
          public_id: Apiary.PublicId.generate(Connection.prefix()),
          organisation_id: instance_scope.organisation.id,
          adapter_id: connection.adapter_id,
          created_by_id: instance_scope.user.id,
          state: :connected,
          pass_nonce: :crypto.strong_rand_bytes(16),
          pass_nonce_used_at: now,
          connected_at: now
        })

      grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          instance_scope.organisation.id,
          %{id: connection.adapter_id},
          instance_connection,
          "G_instance"
        )

      long = "https://git.example.com/acme/" <> String.duplicate("é", 600)
      source = %{"git" => long, "ref" => "v1"}
      walked!(queued, [link(grant, [{"R_h", "acme/harness", [source]}], true)])

      assert {:ok, _claimed} = claim(ctx)

      assert %RunHarness{failure: "assigned_gateway", failed_source: shown} =
               Repo.get_by!(RunHarness, dispatch_run_id: queued.id)

      assert String.length(shown) == 512
      assert String.starts_with?(long, shown)
    end
  end

  describe "a gateway key made without allow_secrets" do
    setup do
      %{scope: scope} = sign_up_fixture()
      Map.put(handover_place_fixture(scope), :scope, scope)
    end

    test "ends a run with a work entry secrets_not_allowed, and stores no entry", ctx do
      {_work_item, queued} = queued!(ctx)
      assert {:ok, :none} = claim(ctx)

      assert %DispatchRun{state: :ended, end_cause: :secrets_not_allowed} =
               Repo.get!(DispatchRun, queued.id)

      assert Repo.aggregate(
               from(r in Apiary.RunEventsFixtures.registered_runs(),
                 where: r.dispatch_run_id == ^queued.id
               ),
               :count
             ) == 0

      assert entries() == []
    end

    test "ends a run with harness entries alone secrets_not_allowed, and stores no entry",
         ctx do
      # The adapter's apply items fill the harness entry; no collection can change the
      # target, so the run has no work entry.
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)
      queued = queue!(work_item)
      walked!(queued, [link(own_grant!(work_item), [{"R_h", "acme/harness", [@harness_source]}])])

      assert {:ok, :none} = claim(ctx)

      assert %DispatchRun{state: :ended, end_cause: :secrets_not_allowed} =
               Repo.get!(DispatchRun, queued.id)

      assert entries() == []
    end

    test "leaves a run without a work entry as it was", ctx do
      {_work_item, queued} = queued!(ctx, nil)
      assert {:ok, %{registered: %Run{dispatch_run_id: id}}} = claim(ctx)
      assert id == queued.id
      assert entries() == []
    end
  end

  describe "why a run ended, as a stage's escalation shows it" do
    # A tracker's ticket, from one integration, whose target only a forge's collection,
    # of another integration, can change: the work entry comes from the forge's.
    defp two_integrations!(ctx, target \\ @target) do
      {work_item, queued} = tracker_queued!(ctx)
      set!(WorkItem, work_item.id, target_system: target.system, target_path: target.path)
      forge = forge_collection!(ctx, target)

      # The run runs in the work item's target as it is now: its row has that address.
      moved = Repo.get!(WorkItem, work_item.id)
      target_id = Target.id_of(moved.organisation_id, moved.workspace_id, WorkItem.target(moved))
      set!(Target, target_id, system: target.system, path: target.path)
      set!(DispatchRun, queued.id, target_id: target_id)
      tracker = Repo.get!(Node, work_item.adapter_id)
      forge_adapter = Repo.get!(Node, forge.adapter_id)
      assert Apiary.Adapters.title(tracker) != Apiary.Adapters.title(forge_adapter)

      %{
        work_item: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)),
        queued: queued,
        forge: forge,
        tracker: "the integration " <> Apiary.Adapters.title(tracker),
        integration: "the integration " <> Apiary.Adapters.title(forge_adapter)
      }
    end

    # The stop cause of the run of the queue, ended `target_access_gone` as a run other
    # than Explore's ends at its claim.
    defp text(%{queued: queued, work_item: work_item}),
      do:
        Apiary.Stages.StopCause.text(
          %{Repo.get!(DispatchRun, queued.id) | state: :ended, end_cause: :target_access_gone},
          work_item
        )

    test "a collection that ended names the target's integration, not the ticket's", ctx do
      two = two_integrations!(ctx)
      set!(Collection, two.forge.id, ended_at: DateTime.utc_now(), ended_reason: :not_listed)

      assert RunCredentials.form_work(two.queued, two.work_item, @target) ==
               {:end, :target_access_gone}

      org = ctx.scope.organisation.name

      assert text(two) ==
               "The stage did not start, because #{two.integration} no longer reaches target acme/shop.\n" <>
                 "Owners and admins of #{org} check #{two.integration} in Organisation settings › Integrations."

      refute text(two) =~ two.tracker
    end

    test "the target's deleted adapter ends the run, and the stop cause shows its integration",
         ctx do
      two = two_integrations!(ctx)
      forge_adapter = Repo.get!(Node, two.forge.adapter_id)
      {:ok, _} = Apiary.Adapters.delete_adapter(instance_admin_scope(), forge_adapter)

      assert RunCredentials.form_work(two.queued, two.work_item, @target) ==
               {:end, :target_access_gone}

      org = ctx.scope.organisation.name

      assert text(two) ==
               "The stage did not start, because #{two.integration} no longer reaches target acme/shop.\n" <>
                 "Owners and admins of #{org} check #{two.integration} in Organisation settings › Integrations."
    end

    test "a path the access rules do not take names its first refused part, and links Destinations",
         ctx do
      ws = ctx.scope.workspace.name

      fix = fn path, without ->
        "Whoever manages #{path} where it is kept renames it without #{without}, or owners and admins of #{ws} remove it on the set-up step Destinations."
      end

      for {path, part, without} <- [
            {"acme/shop?x#y", ~s(the character "?"), "that character"},
            {"acme/sh\u00A0op", "the character U+00A0", "that character"},
            {"acme/../shop", "two dots in a row", "two dots in a row"},
            {"acme//shop", "two slashes in a row", "two slashes in a row"},
            {"acme\\shop", ~s(the character "\\"), "that character"},
            {"acme/sh%6Fp", ~s(the character "%"), "that character"},
            {"acme/./shop", "a . segment", "a . segment"},
            {"acme/shop/", "a / at the start or end", "a / at the start or end"},
            {"acme/;shop", "a segment that starts with ; or .;",
             "a segment that starts with ; or .;"}
          ] do
        two = two_integrations!(ctx, %{system: "forge.example.com", path: path})

        run = %{
          Repo.get!(DispatchRun, two.queued.id)
          | state: :ended,
            end_cause: :target_access_gone
        }

        assert Apiary.Stages.StopCause.text(run, two.work_item) ==
                 "The stage did not start, because target #{path} has #{part} in its path, which Qory Apiary does not put in an access rule.\n" <>
                   fix.(path, without),
               inspect(path)

        assert Apiary.Stages.StopCause.set_up_step(run) == :destinations
      end
    end

    test "a path filled out of the grammar by the adapter's access rules sends the person to support",
         ctx do
      # A description's check refuses such apply items at the adapter's start; written
      # here directly.
      two = two_integrations!(ctx, %{system: "forge.example.com", path: "acme/shop"})

      Repo.update_all(from(n in Node, where: n.id == ^two.forge.adapter_id),
        set: [
          source_apply: [
            %{
              "hosts" => ["git.example.com"],
              "scheme" => "bearer",
              "paths" => ["/{target.path} x"]
            }
          ]
        ]
      )

      run = %{
        Repo.get!(DispatchRun, two.queued.id)
        | state: :ended,
          end_cause: :target_access_gone
      }

      assert Apiary.Stages.StopCause.text(run, two.work_item) ==
               "The stage did not start, because Qory Apiary could not grant the stage access to target acme/shop.\n" <>
                 "Contact support with work item ##{two.work_item.number}."

      assert Apiary.Stages.StopCause.set_up_step(run) == nil
    end

    test "a system that is no host name names the target's integration", ctx do
      # A stored work item's system keeps the rule (`work_items_target_shape_check`), so
      # the system is broken in memory, on the work item and the run's target, and on the
      # forge's collection, whose check allows it.
      two = two_integrations!(ctx)
      set!(Collection, two.forge.id, target_system: "forge..example.com")
      work_item = %{two.work_item | target_system: "forge..example.com"}
      run = Repo.get!(DispatchRun, two.queued.id) |> Repo.preload(:target)

      run = %{
        run
        | state: :ended,
          end_cause: :variables_invalid,
          target: %{run.target | system: "forge..example.com"}
      }

      assert Apiary.Stages.StopCause.text(run, work_item) ==
               "The stage did not start, because the address of repository acme/shop is not a host name: use a-z, 0-9, dots and dashes, with no dot at either end and no two dots in a row.\n" <>
                 "Owners and admins of #{ctx.scope.organisation.name} check #{two.integration} in Organisation settings › Integrations."
    end

    test "a run a claim registered is named to support by its number", ctx do
      {work_item, queued} = queued!(ctx)
      assert {:ok, %{registered: %Run{number: number}}} = claim(ctx)

      run = %{
        Repo.get!(DispatchRun, queued.id)
        | state: :ended,
          end_cause: :run_refused,
          end_detail: "machine_busy"
      }

      assert Apiary.Stages.StopCause.text(run, work_item) ==
               "The stage did not start. Qory Apiary cannot describe the cause (code machine_busy).\n" <>
                 "Contact support with run ##{number}."
    end
  end
end

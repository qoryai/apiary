defmodule Apiary.Runs.ListFactsTest do
  # What the runs list shows of a run beside its row's fields (`Apiary.Runs.list_facts/2`):
  # the workflow its claim handed over, the stage that placed it, its work item and how it
  # started. Not async: a test runs with the workflow model off (`with_features:`).
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.RunListFixtures

  alias Apiary.{Processes, Repo, Runs}
  alias Apiary.Runs.SessionRecord
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag needs: [:observability, :factory]

  setup do
    %{scope: scope, user: user} = sign_up_fixture()
    %{scope: scope, user: user}
  end

  defp facts(scope, run), do: Map.fetch!(Runs.list_facts(scope, [run]), run.id)

  defp walk(state, origin, workflow), do: %{state: state, origin: origin, workflow: workflow}

  describe "the workflow" do
    test "the walk's workflow, only while it is resolved from a file, a setting or the built-in",
         %{scope: scope} do
      for origin <- [:file, :setting, :builtin] do
        run = started_run(scope)
        queue_run!(scope, run, walk: walk(:resolved, origin, "explore-a-ticket"))

        assert facts(scope, run).workflow ==
                 Apiary.Stages.workflow_name(
                   Apiary.Stages.workflow_names(scope.workspace),
                   "explore-a-ticket"
                 )
      end
    end

    test "a run with session records: the workflow of its newest session", %{scope: scope} do
      run = started_run(scope)
      queued = queue_run!(scope, run, walk: walk(:resolved, :file, "explore-a-ticket"))
      Repo.delete_all(from s in SessionRecord, where: s.run_id == ^run.id)

      for {number, workflow} <- [{1, "explore-a-ticket"}, {2, "implement-changes"}] do
        Repo.insert!(%SessionRecord{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          dispatch_run_id: queued.id,
          session_number: number,
          workflow: workflow
        })
      end

      assert facts(scope, run).workflow ==
               Apiary.Stages.workflow_name(
                 Apiary.Stages.workflow_names(scope.workspace),
                 "implement-changes"
               )

      assert Runs.workflow(scope, run) == "implement-changes"
      assert Runs.workflow(sign_up_fixture().scope, run) == nil
      assert Runs.workflow(scope, started_run(scope)) == nil

      direct = started_run(scope)

      assert Runs.workflows(scope, [run, direct]) ==
               %{run.id => "implement-changes", direct.id => nil}

      assert Runs.workflows(sign_up_fixture().scope, [run]) == %{}
    end

    test "a pending or failed walk, the origin none, and no walk at all are none", %{
      scope: scope
    } do
      pending = started_run(scope)
      queue_run!(scope, pending, walk: walk(:pending, nil, "explore-a-ticket"))

      none = started_run(scope)
      queue_run!(scope, none, walk: walk(:resolved, :none, nil))

      unwalked = started_run(scope)
      queue_run!(scope, unwalked)

      direct = started_run(scope)

      for run <- [pending, none, unwalked, direct], do: assert(facts(scope, run).workflow == nil)
    end

    test "a failed walk is none", %{scope: scope} do
      run = started_run(scope)
      queue_run!(scope, run, walk: %{state: :pending, origin: nil, workflow: nil})

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness,
            where:
              h.dispatch_run_id in subquery(
                from r in Apiary.Runs.Run, where: r.id == ^run.id, select: r.dispatch_run_id
              )
          ),
          set: [state: :failed, failure: "source_unreachable", workflow: "explore-a-ticket"]
        )

      assert facts(scope, run).workflow == nil
    end

    test "a run of the step prebuild from before has no workflow, no work item and no start",
         %{scope: scope} do
      run = started_run(scope)
      queue_run!(scope, run, step: "prebuild")

      assert %{workflow: nil, work_item: nil, started_by: nil, stage: nil} =
               facts(scope, run)
    end
  end

  describe "the stage" do
    setup %{scope: scope} do
      version = Processes.current(scope.workspace)
      stage = fn name -> Enum.find(version.document["stages"], &(&1["name"] == name))["id"] end
      %{version: version, stage: stage}
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "a run of a stage named as its workflow, started again, has the stage's name", %{
      scope: scope,
      user: user,
      version: version
    } do
      [first | rest] = version.document["stages"]
      stages = [%{first | "name" => "Draft"} | rest]
      document = %{version.document | "stages" => stages}
      {:ok, version} = Processes.save(scope, scope.workspace, document)

      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      work_item_event!(work_item, :explore_again, user, %{"take_in" => 1, "attempt" => 2})
      run = started_run(scope)

      queue_run!(scope, run,
        work_item: work_item,
        attempt: 2,
        walk: walk(:resolved, :file, "draft"),
        queued: [process_version_id: version.id, stage_id: first["id"], round: 1]
      )

      facts = facts(scope, run)
      assert facts.stage == nil
      assert facts.started_by == {:explore_again, user.id, "Draft"}

      assert ApiaryWeb.RunComponents.started_by_words(facts.started_by, %{}) =~ "Draft again by"
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "the stage runner's run: the stage, with its round inside a loop", %{
      scope: scope,
      version: version,
      stage: stage
    } do
      looped = started_run(scope)

      queue_run!(scope, looped,
        attempt: 4,
        of: 6,
        walk: walk(:resolved, :file, "implement"),
        queued: [
          process_version_id: version.id,
          stage_id: stage.("Build"),
          round: 2,
          loop_entry: 0
        ]
      )

      plain = started_run(scope)

      queue_run!(scope, plain,
        attempt: 5,
        of: 6,
        walk: walk(:resolved, :file, "run-checks"),
        queued: [process_version_id: version.id, stage_id: stage.("Verify"), round: 1]
      )

      assert facts(scope, looped).stage == %{name: "Build", round: 2}
      assert facts(scope, plain).stage == %{name: "Verify", round: nil}
      assert facts(scope, looped).started_by == :process
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "a stage named as the workflow, or as its first word, adds nothing", %{
      scope: scope,
      version: version,
      stage: stage
    } do
      explore = started_run(scope)

      queue_run!(scope, explore,
        walk: walk(:resolved, :setting, "explore-a-ticket"),
        queued: [
          process_version_id: version.id,
          stage_id: stage.("Explore"),
          round: 2,
          loop_entry: 0
        ]
      )

      shape = started_run(scope)

      queue_run!(scope, shape,
        walk: walk(:resolved, :file, "shape"),
        queued: [process_version_id: version.id, stage_id: stage.("Shape"), round: 1]
      )

      assert facts(scope, explore).stage == nil
      assert facts(scope, shape).stage == nil
    end

    @tag with_features: [:observability, :security, :secrets, :factory]
    test "with the workflow model off, no stage", %{scope: scope, version: version, stage: stage} do
      run = started_run(scope)

      queue_run!(scope, run,
        walk: walk(:resolved, :file, "implement"),
        queued: [
          process_version_id: version.id,
          stage_id: stage.("Build"),
          round: 2,
          loop_entry: 0
        ]
      )

      assert facts(scope, run).stage == nil
    end
  end

  describe "the run a take in queued, through the stage runner" do
    # Runs of the queue the stage runner wrote (`Apiary.Stages`), each given a run as a
    # claim would.
    defp run_of!(scope, queued) do
      run = started_run(scope)
      :ok = Apiary.RunEventsFixtures.forget_queued!(queued.id)

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [dispatch_run_id: queued.id]
        )

      run
    end

    defp queued_of(work_item),
      do:
        Repo.all(
          from d in Apiary.Dispatches.DispatchRun,
            where: d.work_item_id == ^work_item.id,
            order_by: [d.take_in, d.attempt]
        )

    @tag needs: [:observability, :factory, :workflow_model]
    test "the first stage's start is the take in's", %{scope: scope, user: user} do
      work_item = Apiary.StagesFixtures.taken_in_fixture(scope)
      assert [%{attempt: 1, stage_entry: 0, round: 1} = queued] = queued_of(work_item)

      assert facts(scope, run_of!(scope, queued)).started_by == {:taken_in, user.id}
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "in a v2 file, the start of the first stage of the taken-in process is the take in's",
         %{scope: scope, user: user} do
      work_item = Apiary.StagesFixtures.taken_in_fixture(scope)
      Apiary.StagesFixtures.fix_process_fixture(scope.workspace)
      [queued] = queued_of(work_item)

      assert facts(scope, run_of!(scope, queued)).started_by == {:taken_in, user.id}
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "a later stage's first run, attempt 1 where the first stage queued none, is the process's",
         %{scope: scope} do
      # The first stage's one entry runs only on a member's new feedback, and the stage
      # waits at a person's gate: the take in queues no run, and Build's run after the
      # approval is attempt 1.
      gate = %{"kind" => "person", "approvers" => "members"}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          %{
            "id" => "st_p9w5cvh311",
            "name" => "Shape",
            "inputs" => [],
            "sequence" => [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
            "outputs" => [],
            "gate" => gate
          },
          %{
            "id" => "st_6ns22c4pav",
            "name" => "Build",
            "inputs" => [],
            "sequence" => [%{"workflow" => "implement"}],
            "outputs" => [],
            "gate" => gate
          }
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = Apiary.StagesFixtures.taken_in_fixture(scope)
      assert %{stage_id: "st_p9w5cvh311", stage_state: :at_gate} = work_item
      assert queued_of(work_item) == []

      assert {:ok, %{stage_id: "st_6ns22c4pav"}} =
               Apiary.Stages.approve(scope, work_item, nil, expect_stage: "st_p9w5cvh311")

      assert [%{attempt: 1, stage_id: "st_6ns22c4pav"} = queued] = queued_of(work_item)

      run = run_of!(scope, queued)
      assert facts(scope, run).started_by == :process

      # The same run, once a member has it in place of a machine, and with their account gone.
      run =
        Repo.update!(
          Ecto.Changeset.change(run,
            member_id: scope.user.id,
            member_since: DateTime.utc_now(),
            member_program: "claude"
          )
        )

      assert facts(scope, run).started_by == {:member, scope.user.id}
      run = Repo.update!(Ecto.Changeset.change(run, member_id: nil))
      assert facts(scope, run).started_by == {:member, nil}
    end
  end

  describe "how a run started" do
    test "a take in, a take in again, answers, Explore again and a missing image", %{
      scope: scope,
      user: user
    } do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)

      first = started_run(scope)
      queue_run!(scope, first, work_item: work_item)

      work_item_event!(work_item, :answered, user, %{"take_in" => 1, "attempt" => 1})
      answered = started_run(scope)
      queue_run!(scope, answered, work_item: work_item, attempt: 2)

      work_item_event!(work_item, :explore_again, user, %{"take_in" => 1, "attempt" => 3})
      again = started_run(scope)
      queue_run!(scope, again, work_item: work_item, attempt: 3)

      requeued = started_run(scope)

      queue_run!(scope, requeued,
        work_item: work_item,
        attempt: 4,
        of: 4,
        queued: [image_requeue: true]
      )

      # A second take in, whose event names no take in: counted on from the first.
      work_item_event!(work_item, :taken_in, user, %{})
      second = started_run(scope)
      queue_run!(scope, second, work_item: work_item, take_in: 2)

      assert facts(scope, first).started_by == {:taken_in, user.id}
      assert facts(scope, answered).started_by == {:answers, 2, 3, user.id}
      assert facts(scope, again).started_by == {:explore_again, user.id, nil}
      assert facts(scope, requeued).started_by == :image_requeue
      assert facts(scope, second).started_by == {:taken_in_again, user.id}

      assert %{
               number: number,
               public_id: public_id,
               title: "The checkout keeps the old price",
               here: true
             } = facts(scope, first).work_item

      assert number == work_item.number
      assert public_id == work_item.public_id
    end

    test "a comment on the proposal", %{scope: scope, user: user} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)

      first = started_run(scope)
      queue_run!(scope, first, work_item: work_item)

      work_item_event!(work_item, :answered, user, %{
        "take_in" => 1,
        "attempt" => 1,
        "comment" => true
      })

      commented = started_run(scope)
      queue_run!(scope, commented, work_item: work_item, attempt: 2)

      assert facts(scope, commented).started_by == {:comment, 2, 3, user.id}
    end

    test "a send of the review comments, at the gate and while questions wait", %{
      scope: scope,
      user: user
    } do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)

      first = started_run(scope)
      queue_run!(scope, first, work_item: work_item)

      # Run 1's proposal waits at the gate; run 2's questions wait.
      for attempt <- [1, 2] do
        work_item_event!(work_item, :answered, user, %{
          "take_in" => 1,
          "attempt" => attempt,
          "count" => 1,
          "review_comments" => ["c1"]
        })
      end

      at_gate = started_run(scope)
      queue_run!(scope, at_gate, work_item: work_item, attempt: 2)
      while_asked = started_run(scope)
      queue_run!(scope, while_asked, work_item: work_item, attempt: 3)

      assert facts(scope, at_gate).started_by == {:comment, 2, 3, user.id}
      assert facts(scope, while_asked).started_by == {:comment, 3, 3, user.id}
    end

    test "a test work item's run, a direct run, and a later run no event explains", %{
      scope: scope,
      user: user
    } do
      test_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^test_item.id),
          set: [
            test: true,
            connection_id: nil,
            adapter_id: nil,
            item_id: nil,
            external_ref: nil,
            url: nil
          ]
        )

      tested = started_run(scope)
      queue_run!(scope, tested, work_item: test_item, walk: walk(:resolved, :builtin, "hello"))

      unexplained = started_run(scope)
      queue_run!(scope, unexplained, attempt: 2)

      direct = started_run(scope)

      assert %{workflow: "hello", started_by: {:test_run, id}} = facts(scope, tested)
      assert id == user.id
      assert facts(scope, unexplained).started_by == nil
      assert %{started_by: :direct, work_item: nil, workflow: nil} = facts(scope, direct)
    end

    test "a work item that moved to another workspace: its title and public id, no number, no target",
         %{scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      run = started_run(scope)
      queue_run!(scope, run, work_item: work_item)
      elsewhere = workspace_fixture(scope.organisation)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [workspace_id: elsewhere.id]
        )

      assert facts(scope, run).work_item == %{
               number: nil,
               public_id: work_item.public_id,
               title: "Say hello",
               here: false,
               target_system: nil,
               target_path: nil
             }
    end

    test "a run with no target of its own: its work item's first target row, else its target columns",
         %{scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      run = started_run(scope)
      queue_run!(scope, run, work_item: work_item, queued: [target_id: nil])

      assert %{target_system: "forge.example.com", target_path: "acme/shop"} =
               facts(scope, run).work_item

      # A confirmed work item has its targets in rows and none in its target columns.
      web = Apiary.WorkItemsFixtures.destination_fixture(scope, %{path: "acme/web"})
      api = Apiary.WorkItemsFixtures.destination_fixture(scope, %{path: "acme/api"})

      {:ok, _work_item} =
        WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
          {web, "The page."},
          {api, "The API."}
        ])

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      assert %{target_system: "forge.example.com", target_path: "acme/web"} =
               facts = facts(scope, run).work_item

      assert Runs.work_item(scope, run) == facts
    end

    test "each stage run after Explore: its own target, the run's before its run of the queue's",
         %{scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      web = Apiary.WorkItemsFixtures.destination_fixture(scope, %{path: "acme/web"})
      api = Apiary.WorkItemsFixtures.destination_fixture(scope, %{path: "acme/api"})

      {:ok, work_item} =
        WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), [
          {web, "The page."},
          {api, "The API."}
        ])

      [web_id, api_id] = WorkItemTarget.run_targets(work_item)

      builds =
        for {target_id, attempt} <- [{web_id, 1}, {api_id, 2}] do
          run = started_run(scope)

          queue_run!(scope, run,
            work_item: work_item,
            attempt: attempt,
            queued: [target_id: target_id]
          )

          run
        end

      facts = Runs.list_facts(scope, builds)

      assert [%{target_path: "acme/web"}, %{target_path: "acme/api"}] =
               Enum.map(builds, &facts[&1.id].work_item)

      for run <- builds, do: assert(Runs.work_item(scope, run) == facts[run.id].work_item)

      [web_run, _api_run] = builds

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^web_run.id),
          set: [target_id: api_id]
        )

      assert %{target_system: "forge.example.com", target_path: "acme/api"} =
               facts(scope, web_run).work_item
    end

    test "another workspace's run has no facts", %{scope: scope} do
      other = sign_up_fixture().scope
      run = started_run(other)
      assert Runs.list_facts(scope, [run]) == %{}
    end
  end

  describe "the work item of one run (`Runs.work_item/2`)" do
    # The queries `fun` makes, in this process.
    defp queries(fun) do
      test = self()
      counter = :counters.new(1, [])
      handler = "list-facts-work-item-#{inspect(make_ref())}"

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, _metadata, _config ->
          if self() == test, do: :counters.add(counter, 1, 1)
        end,
        nil
      )

      try do
        result = fun.()
        {result, :counters.get(counter, 1)}
      after
        :telemetry.detach(handler)
      end
    end

    @tag needs: [:observability, :factory, :workflow_model]
    test "is the list's work item of the run, in one read", %{scope: scope} do
      # A run a stage placed, of a work item with a take in: the list reads the stage's
      # version and the work item's events besides the run.
      work_item = Apiary.StagesFixtures.taken_in_fixture(scope)

      [queued] =
        Repo.all(from d in Apiary.Dispatches.DispatchRun, where: d.work_item_id == ^work_item.id)

      run = started_run(scope)
      :ok = Apiary.RunEventsFixtures.forget_queued!(queued.id)

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [dispatch_run_id: queued.id]
        )

      {facts, list_reads} = queries(fn -> facts(scope, run) end)
      {one, reads} = queries(fn -> Runs.work_item(scope, run) end)

      assert %{public_id: public_id, here: true} = one
      assert public_id == work_item.public_id
      assert one == facts.work_item
      assert reads == 1
      assert list_reads == 3
    end

    test "a work item that moved, no work item, and another workspace's run", %{scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      moved = started_run(scope)
      queue_run!(scope, moved, work_item: work_item)
      elsewhere = workspace_fixture(scope.organisation)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [workspace_id: elsewhere.id]
        )

      assert Runs.work_item(scope, moved) == facts(scope, moved).work_item
      assert %{number: nil, here: false, title: "Say hello"} = Runs.work_item(scope, moved)

      direct = started_run(scope)
      assert Runs.work_item(scope, direct) == nil

      other = sign_up_fixture().scope
      theirs = started_run(other)
      queue_run!(other, theirs)
      assert Runs.work_item(scope, theirs) == nil
      assert %{here: true} = Runs.work_item(other, theirs)
    end
  end

  describe "the Machine or pool column" do
    test "names the instance's pool beside the workspace's nodes, never another workspace's",
         %{scope: scope} do
      pool = Apiary.NodesFixtures.instance_pool_fixture()
      mine = Apiary.NodesFixtures.node_fixture(scope)
      theirs = Apiary.NodesFixtures.node_fixture(sign_up_fixture().scope)

      names = Apiary.Nodes.names(scope, [pool.id, mine.id, theirs.id])

      assert names |> Map.keys() |> Enum.sort() == Enum.sort([pool.id, mine.id])
      assert ApiaryWeb.NodeComponents.shown_name(names[pool.id]) == "Qory Pool"
    end
  end
end

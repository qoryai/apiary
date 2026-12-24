defmodule Apiary.Stages.StartRunTest do
  # A take in with no stage (`Apiary.Stages.start_run/3`): its start run, a run of the
  # process that picks the stage to start at, from its queue to its end, and the work item
  # in no stage meanwhile.
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.DeliveryFixtures, only: [seen_change_request_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [run_fixture: 2]
  import Apiary.StagesFixtures, only: [start_id: 1, starts_fixture: 3]
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Dispatches.{DispatchRun, Inputs, Settle}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.Run
  alias Apiary.Stages.{Escalation, GateDecision, Session}
  alias Apiary.WorkItems.{Explore, WorkItem, WorkItemProcess}
  alias ApiaryWeb.Contract.RunApi.{Boundary, Wire}

  @moduletag needs: [:factory, :workflow_model]

  @plan "st_2qk8vcr5td"
  @build "st_6ns22c4pav"
  @triage %{
    "id" => "triage-review",
    "workflow" => "triage-review",
    "when" => %{"feedback" => "new"}
  }
  @conflicts %{
    "id" => "resolve-conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }

  setup do
    %{scope: scope} = sign_up_fixture()
    version = process!(scope)
    connection = ticket_connection_fixture(scope)

    row =
      seen_change_request_fixture(scope.workspace.organisation_id,
        adapter_id: connection.adapter_id,
        collection: "R_shop"
      )

    work_item = source_work_item_fixture(scope, row)
    %{scope: scope, version: version, row: row, work_item: work_item}
  end

  # Plan, which has no workflow, then Build.
  defp process!(scope) do
    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [stage(@plan, "Plan", []), stage(@build, "Build", ["implement-changes"])]
      })

    version
  end

  defp stage(id, name, workflows) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
  end

  # A process for each entry; the one of triage-review picks the stage to start at.
  defp starts!(scope, entries),
    do: starts_fixture(scope.workspace, entries, "triage-review")

  # The version as `starts!/2` left it, which rewrites it in place.
  defp start(ctx, take_in \\ 1) do
    version = Repo.reload!(ctx.version)
    Repo.transact(fn -> Stages.start_run(ctx.work_item.id, take_in, version) end)
  end

  # The take in's start run.
  defp start!(ctx) do
    starts!(ctx.scope, [@triage, @conflicts])
    {:ok, run} = start(ctx)
    run
  end

  # The claim of the run `run`, with its registered run, as `Apiary.Dispatches.Handover`
  # keeps its sessions.
  defp claim!(ctx, run) do
    Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
      set: [state: :resolved, origin: :none, access_level: :write]
    )

    registered = run_fixture(ctx.scope, %{dispatch_run_id: run.id})
    list = %{entries: Stages.list_entries(run), not_kept: %{}}

    {:ok, :ok} =
      Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{}, %{}, %{}, list)} end)

    registered
  end

  defp report(run, session, state \\ nil),
    do: Stages.next_session(run, %{session: session, state: state, reason: nil})

  defp push!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        type,
        document,
        stage_id: run.stage_id
      )

    :ok
  end

  # The run's exit, settled as the projection settles it, with `state`.
  defp exit!(run, registered, state \\ "completed", changes \\ %{}) do
    now = DateTime.utc_now()

    registered
    |> Ecto.Changeset.change(
      state: state,
      exit_state: state,
      started_at: DateTime.add(now, -90, :second),
      exited_at: DateTime.add(now, -60, :second),
      outcome_state: "succeeded",
      outcome_time: DateTime.add(now, -60, :second),
      outcome_received_at: DateTime.add(now, -700, :second),
      outcome_digest: :crypto.strong_rand_bytes(32)
    )
    |> Ecto.Changeset.change(changes)
    |> Repo.update!()

    run
    |> Repo.reload!()
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Settle.settle() |> Apiary.Dispatches.broadcast()
    Repo.reload!(run)
  end

  # The start run, claimed, its one session ended in `state` after `fun` was called.
  defp ended!(ctx, state \\ "succeeded", fun \\ fn _run -> :ok end) do
    run = start!(ctx)
    registered = claim!(ctx, run)
    {:session, _first} = report(run, 0)
    fun.(run)
    :end = report(run, 1, state)
    exit!(run, registered)
  end

  defp explore_status(work_item) do
    from(w in WorkItem, as: :work_item, where: w.id == ^work_item.id)
    |> Explore.with_status()
    |> select_status()
    |> Repo.one!()
    |> Explore.status_of()
  end

  defp select_status(query), do: from([explore_status: s] in query, select: s.status)

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  describe "start_run/3" do
    test "queues the run of the process that picks the stage, and leaves the work item in no stage",
         ctx do
      starts!(ctx.scope, [@conflicts, @triage])
      assert Stages.start_version(ctx.scope.workspace).id == ctx.version.id
      triage = start_id("triage-review")
      assert %{"id" => ^triage} = Stages.start_entry(ctx.scope.workspace)
      assert {:ok, run} = start(ctx)

      assert %DispatchRun{
               state: :waiting,
               stage_id: nil,
               list_entry_id: ^triage,
               workflow: "triage-review",
               explore: false,
               attempt: 1,
               of: 1
             } = run

      assert run.process_version_id == ctx.version.id
      assert Repo.get_by!(RunHarness, dispatch_run_id: run.id).workflow == "triage-review"

      assert %WorkItem{state: :exploring, stage_id: nil, stage_state: nil} =
               work_item = reload(ctx.work_item)

      assert Processes.version_for(work_item).id == ctx.version.id
      assert Stages.status(work_item) == nil
    end

    test "writes nothing where the process that picks the stage has no workflow", ctx do
      starts!(ctx.scope, [@conflicts, %{@triage | "workflow" => nil}])
      assert Stages.start_entry(ctx.scope.workspace) == nil
      before = reload(ctx.work_item)
      assert start(ctx) == {:error, :no_entry}
      assert reload(ctx.work_item) == before
      assert Repo.aggregate(DispatchRun, :count) == 0
    end

    test "refuses, and writes nothing, where no stage after the first has a workflow", ctx do
      {:ok, _version} =
        Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [stage(@plan, "Plan", ["plan-the-build"]), stage(@build, "Build", [])]
        })

      version = starts!(ctx.scope, [@triage])
      assert Stages.start_stages(version) == []
      before = reload(ctx.work_item)
      assert start(%{ctx | version: version}) == {:error, :no_start_stage}
      assert reload(ctx.work_item) == before
      assert Repo.aggregate(DispatchRun, :count) == 0
    end

    test "leaves the stage that an earlier take in was in", ctx do
      starts!(ctx.scope, [@triage])
      {:ok, work_item} = Stages.enter(ctx.work_item, @plan, :test)

      Repo.insert!(%Escalation{
        public_id: Apiary.PublicId.generate("es"),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        stage_id: @plan,
        process_version_id: ctx.version.id,
        round: 1,
        cause: :escalate,
        points: [],
        inserted_at: DateTime.utc_now()
      })

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [take_in: 2])
      assert {:ok, %DispatchRun{take_in: 2, attempt: 1, stage_id: nil}} = start(ctx, 2)
      assert %WorkItem{stage_id: nil, stage_state: nil, stage_round: nil} = reload(work_item)
      assert [%GateDecision{kind: :move, automatic: true, take_in: 2}] = Repo.all(GateDecision)
      assert [%Escalation{resolution: :close}] = Repo.all(Escalation)
    end
  end

  describe "the input of a work item taken in from a change request" do
    test "has no ticket and no comments", ctx do
      run = start!(ctx)
      destination_fixture(ctx.scope)

      about = %{
        domain: "software",
        target: WorkItem.target(ctx.work_item),
        destinations: Apiary.Targets.destinations(ctx.scope.workspace.id)
      }

      assert {:ok, inputs} = Inputs.explore(reload(ctx.work_item), run, about)
      inputs = inputs |> Jason.encode!() |> Jason.decode!()
      refute Map.has_key?(inputs, "ticket")
      assert %{"comments" => [], "comments_omitted" => 0} = inputs
      assert inputs["work_item"]["id"] == ctx.work_item.public_id
      assert Apiary.ExploreInputsSchema.validate(inputs) == :ok
    end
  end

  describe "a start run" do
    test "runs one session, of the entry's workflow, and its documents and first answer hold the base",
         ctx do
      run = start!(ctx)
      assert Stages.start_run?(run)
      assert Stages.run_workflow(run) == "triage-review"
      assert %{shared_run: true, base_held: true} = Stages.session_flags(run, :write)

      claim!(ctx, run)
      settings = Repo.one!(from r in Run, select: r.session_settings)
      key = "list:" <> start_id("triage-review")
      assert %{^key => %{"workflow" => "triage-review"}} = settings
      assert [%Session{sequence: 1, source: :list, workflow: "triage-review"}] = Repo.all(Session)

      assert {:session, first} = report(run, 0)
      assert %{session: 1, workflow: "triage-review", base_held: true} = first
      refute Map.has_key?(first.inputs, "ticket")
      assert report(run, 0) == {:session, first}

      answer = {:session, first} |> Wire.next_session() |> Jason.encode!() |> Jason.decode!()
      assert %{"base_held" => true, "must_understand" => ["/base_held"]} = answer

      assert report(run, 1, "succeeded") == :end
      assert {:error, :run_ended} = report(run, 2, "succeeded")
    end

    test "answers no request once its work item is in a stage", ctx do
      run = start!(ctx)
      claim!(ctx, run)
      {:ok, _work_item} = Stages.enter(ctx.work_item, @plan, :test)
      assert {:error, :run_ended} = report(run, 0)
    end

    test "leaves the work item in no stage at its end, and no later run starts", ctx do
      run = ended!(ctx)
      assert %DispatchRun{state: :ended, end_cause: :run_ended, result_outcome: :none} = run

      assert %WorkItem{state: :exploring, stage_id: nil, stage_state: nil} =
               work_item = reload(ctx.work_item)

      assert {:error, :not_waiting} =
               Repo.transact(fn -> Stages.next_run(work_item.id, 1) end)

      assert {:error, _refused} =
               Repo.transact(fn -> Apiary.Dispatches.queue_next(work_item, 1) end)

      assert Repo.aggregate(DispatchRun, :count) == 1
    end

    test "goes on after a pause as the start run, while its work item is in no stage", ctx do
      paused = ended!(ctx)

      requeue = fn ->
        Repo.transact(fn -> Apiary.Dispatches.requeue_for_pause(paused, nil, nil) end)
      end

      assert {:error, :refused} =
               Repo.transact(fn ->
                 {:ok, _work_item} = Stages.enter(ctx.work_item, @build, :test)
                 Repo.delete_all(from r in DispatchRun, where: not is_nil(r.stage_id))
                 assert {:error, :not_requeued} = requeue.()
                 {:error, :refused}
               end)

      assert {:ok, run} = requeue.()

      assert %DispatchRun{stage_id: nil, list_entry_id: triage, attempt: 2} = run
      assert triage == start_id("triage-review")
      assert Stages.start_run?(run)
    end

    test "that failed does not read as Explore at its run limit", ctx do
      run = start!(ctx)
      registered = claim!(ctx, run)
      exit!(run, registered, "failed", %{reason: "agent_error"})
      work_item = reload(ctx.work_item)
      assert Explore.current(work_item, DateTime.utc_now()).status == :no_result
      assert explore_status(work_item) == :no_result
    end

    test "is not swept as the run of a stage the work item entered", ctx do
      ended!(ctx)
      {:ok, _work_item} = Stages.enter(ctx.work_item, @build, :test)
      Repo.delete_all(from r in DispatchRun, where: not is_nil(r.stage_id))
      before = reload(ctx.work_item)
      assert before.stage_state == :running
      Stages.sweep(DateTime.add(DateTime.utc_now(), 3600, :second), nil)
      assert reload(ctx.work_item) == before
    end

    test "is in no stage's sessions: what it asked ends no later run", ctx do
      ended!(ctx, "succeeded", &push!(&1, "verdict", escalate("Say which price counts.")))
      {:ok, _work_item} = Stages.enter(ctx.work_item, @build, :test)
      run = newest_run(ctx.work_item)
      assert %DispatchRun{stage_id: @build, attempt: 2} = run
      claim!(ctx, run)
      assert {:session, %{workflow: "implement-changes"} = first} = report(run, 0)
      refute Map.has_key?(first, :base_held)
    end
  end

  describe "run_notes/1" do
    @said ~U[2026-12-01 09:30:00.000000Z]

    # The work item as a take in for a comment leaves it.
    defp commented!(ctx) do
      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
        set: [
          first_instruction: "Keep the price of the sale.",
          source_comment: "The basket still shows the old price.",
          source_comment_author: "Avery Example",
          source_comment_at: @said
        ]
      )

      reload(ctx.work_item)
    end

    test "have what a work item was taken in with, the comment by its author", ctx do
      work_item = commented!(ctx)
      name = Apiary.Dispatches.Inputs.person_name(ctx.scope.user.id)
      at = work_item.taken_in_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      assert work_item |> Boundary.notes() |> Wire.notes() |> Jason.encode!() |> Jason.decode!() ==
               [
                 %{
                   "id" => nil,
                   "kind" => "comment",
                   "stage_id" => nil,
                   "by" => %{"name" => "Avery Example"},
                   "acted_by" => nil,
                   "note" => "The basket still shows the old price.",
                   "artifact_version_id" => nil,
                   "at" => "2026-12-01T09:30:00Z"
                 },
                 %{
                   "id" => nil,
                   "kind" => "take_in",
                   "stage_id" => nil,
                   "by" => %{"name" => name},
                   "note" => "Keep the price of the sale.",
                   "artifact_version_id" => nil,
                   "at" => at
                 }
               ]

      assert Stages.notes(work_item) == []
    end

    test "have none where no one wrote any", ctx do
      assert Stages.run_notes(ctx.work_item) == []
    end

    test "close once a stage has an approval after the take in", ctx do
      work_item = commented!(ctx)
      {:ok, _work_item} = Stages.enter(work_item, @plan, :test)
      assert [_comment, _take_in] = Stages.run_notes(work_item)

      Repo.insert!(%GateDecision{
        public_id: Apiary.PublicId.generate("gd"),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        kind: :approve,
        take_in: 1,
        stage_id: @plan,
        automatic: true,
        process_version_id: ctx.version.id,
        inserted_at: DateTime.utc_now()
      })

      assert Stages.run_notes(work_item) == []
    end

    test "the database keeps a comment with its author and its time", ctx do
      error =
        catch_error(
          Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
            set: [source_comment: "The basket still shows the old price."]
          )
        )

      assert %Postgrex.Error{postgres: %{constraint: "work_items_source_comment_check"}} = error
    end
  end

  describe "a start run's sessions" do
    # Plan, then Build, a loop of implement-changes and review-changes.
    defp loop_process!(ctx) do
      loop = %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
        }
      }

      {:ok, version} =
        Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [
            stage(@plan, "Plan", []),
            %{stage(@build, "Build", []) | "sequence" => [loop]}
          ]
        })

      %{ctx | version: version}
    end

    test "ask no question of the stage it starts: its next round runs", ctx do
      ctx = loop_process!(ctx)
      run = start!(ctx)
      registered = claim!(ctx, run)
      {:session, _first} = report(run, 0)
      push_output!(run, registered, questions_result(["Which price counts?"]))
      :end = report(run, 1, "succeeded")
      exit!(run, registered)

      {:ok, work_item} = Stages.enter(reload(ctx.work_item), @build, :test)
      build = newest_run(work_item)
      built = claim!(ctx, build)
      {:session, _first} = report(build, 0)
      push!(build, "verdict", %{"verdict" => "passed"})
      report(build, 1, "succeeded")
      exit!(build, built)

      work_item = reload(work_item)
      refute Stages.list_question?(work_item)

      {:ok, next} =
        Repo.transact(fn -> Apiary.Dispatches.queue_next(work_item, 1, extend: true) end)

      assert %DispatchRun{stage_id: @build, list_entry_id: nil, round: 2} = next
    end
  end

  describe "the stage a start run picks" do
    test "starts when its session ends: the work item enters it, with the run's line of why",
         ctx do
      run = start!(ctx)
      registered = claim!(ctx, run)
      {:session, _first} = report(run, 0)
      push!(run, "verdict", pick(@build, "The first pick."))
      push!(run, "verdict", pick(@build))
      assert %WorkItem{stage_id: nil} = reload(ctx.work_item)

      assert report(run, 1, "succeeded") == :end

      assert %WorkItem{
               stage_id: @build,
               start_stage_id: @build,
               start_reason: "The change is built; it needs its checks."
             } = work_item = reload(ctx.work_item)

      assert [%{stage_id: @plan, reason: "started_later"}] = Stages.stage_skips(work_item)
      assert %DispatchRun{stage_id: @build, state: :waiting} = build = newest_run(work_item)

      # The start run's end leaves the stage and its run as they are.
      exit!(run, registered)
      assert %WorkItem{stage_id: @build} = reload(ctx.work_item)
      assert %DispatchRun{state: :waiting} = Repo.reload!(build)
      assert Stages.start_points(ctx.work_item) == nil
    end

    test "starts in the run's process version, though another version is current since",
         ctx do
      run = start!(ctx)
      claim!(ctx, run)
      {:session, _first} = report(run, 0)
      push!(run, "verdict", pick(@build))

      # In the version now current, Build is the first stage, so it is no stage to start at.
      {:ok, _current} =
        Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [stage(@build, "Build", ["implement-changes"]), stage(@plan, "Plan", [])]
        })

      assert report(run, 1, "succeeded") == :end
      assert %WorkItem{stage_id: @build, start_stage_id: @build} = reload(ctx.work_item)
    end

    for state <- ["failed", "cancelled"] do
      test "does not start from a session that ended #{state}", ctx do
        ended!(ctx, unquote(state), &push!(&1, "verdict", pick(@build)))
        assert %WorkItem{stage_id: nil, start_stage_id: nil} = reload(ctx.work_item)
      end
    end

    test "is refused at the push where it breaks a rule", ctx do
      run = start!(ctx)
      claim!(ctx, run)
      {:session, _first} = report(run, 0)
      work_item = reload(ctx.work_item)

      refused = fn document ->
        {:error, {:invalid, {:stage, reason}}} =
          Stages.Artifacts.push_json({:run, run}, work_item, "verdict", document, stage_id: nil)

        reason
      end

      assert refused.(%{"verdict" => "passed"}) == :add
      assert refused.(%{"verdict" => "changes-requested"}) == :passed_only
      assert refused.(pick(@plan)) == {:not_start, [@build], @plan}
      assert refused.(pick("st_0000000000")) == {:not_start, [@build], "st_0000000000"}
      :ok = push!(run, "verdict", escalate("Say which price counts."))

      # Once the work item is in a stage, no run sends one.
      :ok = push!(run, "verdict", pick(@build))
      :end = report(run, 1, "succeeded")
      build = newest_run(reload(ctx.work_item))

      assert {:error, {:invalid, {:stage, :leave_out}}} =
               Stages.Artifacts.push_json(
                 {:run, build},
                 reload(ctx.work_item),
                 "verdict",
                 pick(@build),
                 stage_id: @build
               )
    end

    test "is refused from a run that names a change request", ctx do
      run = start!(ctx)
      claim!(ctx, run)
      {:session, _first} = report(run, 0)
      seen = seen_change_request_fixture(ctx.work_item.organisation_id, write_path: "fix-total")

      {1, [named]} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id, select: d),
          set: [named_change_request_id: seen.id]
        )

      assert {:error, {:invalid, {:stage, :leave_out}}} =
               Stages.Artifacts.push_json(
                 {:run, named},
                 reload(ctx.work_item),
                 "verdict",
                 pick(@build),
                 stage_id: nil
               )

      # The same run, with no change request named, picks it.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [named_change_request_id: nil]
        )

      assert :ok = push!(Repo.reload!(run), "verdict", pick(@build))
    end
  end

  describe "start_stages/1" do
    test "are the stages with a workflow but the first", ctx do
      assert Stages.start_stages(ctx.version) == [@build]
    end
  end

  describe "start_at/4" do
    test "starts the take in at the stage, and records each stage before it as skipped", ctx do
      assert {:ok, work_item} = at(ctx, @build)

      assert %WorkItem{stage_id: @build, start_stage_id: @build, start_reason: nil} =
               reload(work_item)

      assert [%{stage_id: @plan, reason: "started_later", input: nil, track: nil}] =
               Stages.stage_skips(reload(work_item))

      assert %DispatchRun{stage_id: @build, workflow: "implement-changes"} =
               newest_run(work_item)
    end

    test "requires no input that only a stage before it makes", ctx do
      {:ok, version} =
        Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [
            %{
              stage(@plan, "Plan", [])
              | "outputs" => [%{"type" => "proposal", "required" => true}]
            },
            %{
              stage(@build, "Build", ["implement-changes"])
              | "inputs" => [
                  %{"type" => "proposal", "required" => true},
                  %{"type" => "acceptance-criteria", "required" => true}
                ]
            }
          ]
        })

      {:ok, work_item} = at(%{ctx | version: version}, @build)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_inputs} = reload(work_item)

      assert [
               %{type: "proposal", required: false},
               %{type: "acceptance-criteria", required: true}
             ] =
               Stages.status(reload(work_item)).inputs

      # A move into Plan takes its skip away, so Build requires Plan's output again.
      {:ok, _plan} = Stages.move(ctx.scope, reload(work_item), @plan, nil, expect_stage: @build)
      {:ok, _build} = Stages.move(ctx.scope, reload(work_item), @build, nil, expect_stage: @plan)
      assert %WorkItem{stage_id: @build, start_stage_id: @build} = reload(work_item)
      assert [%{type: "proposal", required: true}, _] = Stages.status(reload(work_item)).inputs
    end

    test "requires an input that a stage from the start makes, though two skipped stages make it",
         ctx do
      {shape, design} = {"st_3hd8kqw2zm", "st_8pn4tx6vbc"}
      proposal = [%{"type" => "proposal", "required" => true}]

      {:ok, version} =
        Processes.save(ctx.scope, ctx.scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "stages" => [
            %{stage(@plan, "Plan", []) | "outputs" => proposal},
            %{stage(shape, "Shape", []) | "outputs" => proposal},
            %{stage(design, "Design", ["plan-the-build"]) | "outputs" => proposal},
            %{stage(@build, "Build", ["implement-changes"]) | "inputs" => proposal}
          ]
        })

      {:ok, work_item} = at(%{ctx | version: version}, design)
      {:ok, _build} = Stages.move(ctx.scope, reload(work_item), @build, nil, expect_stage: design)
      assert %WorkItem{stage_id: @build} = reload(work_item)
      assert [%{type: "proposal", required: true}] = Stages.status(reload(work_item)).inputs
    end

    test "refuses the first stage and a stage the process does not have, with nothing written",
         ctx do
      for id <- [@plan, "st_unknown"] do
        assert at(ctx, id) == {:error, :not_start_stage}
      end

      assert %WorkItem{stage_id: nil, start_stage_id: nil} = reload(ctx.work_item)
      assert Repo.aggregate(DispatchRun, :count) == 0
    end

    test "is cleared by an undo", ctx do
      {:ok, _work_item} = at(ctx, @build)
      {:ok, _undone} = Apiary.WorkItems.Moves.undo(ctx.scope, reload(ctx.work_item))
      assert %WorkItem{start_stage_id: nil, start_reason: nil} = reload(ctx.work_item)
    end

    test "is cleared by a take in again", ctx do
      {:ok, _work_item} = at(ctx, @build)
      assert [_row] = Repo.all(WorkItemProcess)
      starts!(ctx.scope, [@triage])
      {:ok, _run} = start(ctx, 2)

      assert %WorkItem{stage_id: nil, start_stage_id: nil, start_reason: nil} =
               reload(ctx.work_item)

      assert Repo.all(WorkItemProcess) == []

      {:ok, _run} = Repo.transact(fn -> Stages.take_in(ctx.work_item.id, 3, ctx.version) end)
      {:ok, _work_item} = at(ctx, @build, 4)
      {:ok, _run} = Repo.transact(fn -> Stages.take_in(ctx.work_item.id, 5, ctx.version) end)
      assert %WorkItem{stage_id: @plan, start_stage_id: nil} = reload(ctx.work_item)
    end
  end

  describe "start_at/3" do
    test "starts a work item whose start run ended at the stage a member picks", ctx do
      ended!(ctx)

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.start_at(ctx.scope, ctx.work_item, @build)

      assert %WorkItem{start_stage_id: @build, start_reason: nil} =
               work_item = reload(ctx.work_item)

      assert [%{stage_id: @plan, reason: "started_later"}] = Stages.stage_skips(work_item)
      assert %DispatchRun{stage_id: @build} = newest_run(work_item)
    end

    test "refuses while the start run runs, a stage that is no start, and a work item in a stage",
         ctx do
      run = start!(ctx)
      assert Stages.start_at(ctx.scope, ctx.work_item, @build) == {:error, :run_active}

      exit!(run, claim!(ctx, run))
      assert Stages.start_at(ctx.scope, ctx.work_item, @plan) == {:error, :not_start_stage}

      {:ok, _work_item} = Stages.start_at(ctx.scope, ctx.work_item, @build)
      assert Stages.start_at(ctx.scope, ctx.work_item, @build) == {:error, :placed}
    end

    test "finds no work item of another organisation", ctx do
      ended!(ctx)
      assert Stages.start_at(scope_fixture(), ctx.work_item, @build) == {:error, :not_found}
      assert %WorkItem{stage_id: nil} = reload(ctx.work_item)
    end
  end

  defp at(ctx, stage_id, take_in \\ 1),
    do: Repo.transact(fn -> Stages.start_at(ctx.work_item.id, take_in, ctx.version, stage_id) end)

  describe "start_points/1" do
    test "are nil until the start run ended, and once the work item is in a stage", ctx do
      assert Stages.start_points(ctx.work_item) == nil
      run = start!(ctx)
      assert Stages.start_points(ctx.work_item) == nil
      registered = claim!(ctx, run)
      exit!(run, registered)
      assert [_point] = Stages.start_points(ctx.work_item)
      {:ok, work_item} = Stages.enter(ctx.work_item, @plan, :test)
      assert Stages.start_points(work_item) == nil
    end

    test "are the points of its verdict", ctx do
      ended!(ctx, "succeeded", &push!(&1, "verdict", escalate("Say which price counts.")))

      assert [%{"text" => "Say which price counts."}] =
               Stages.start_points(ctx.work_item)
    end

    test "say that no verdict came", ctx do
      ended!(ctx)

      assert [%{"text" => "The agent stopped before it finished."}] =
               Stages.start_points(ctx.work_item)
    end

    test "say why it stopped, not what a failed session's verdict has", ctx do
      ended!(ctx, "failed", &push!(&1, "verdict", pick(@build)))

      assert [%{"text" => "The stage ended without a result."}] =
               Stages.start_points(ctx.work_item)
    end

    test "say why the harness stopped the run, not its escalate, on Qory's harness", ctx do
      for {origin, document, escalated} <- [
            {:setting, %{"extends" => %{"stack" => "software"}}, false},
            {:file, nil, true}
          ] do
        run = start!(ctx)
        registered = claim!(ctx, run)
        {:session, _first} = report(run, 0)
        push!(run, "verdict", escalate("Say which price counts."))
        :end = report(run, 1, "succeeded")

        {1, _walks} =
          Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
            set: [state: :resolved, origin: origin, document: document]
          )

        exit!(run, registered, "failed", %{exit_reason: "harness_invalid"})
        points = Stages.start_points(ctx.work_item)
        assert [_ | _] = points
        assert Enum.any?(points, &(&1["text"] == "Say which price counts.")) == escalated
        assert Enum.any?(points, &(&1["text"] =~ "harness")) == not escalated
      end
    end

    test "say why a run that failed stopped", ctx do
      run = start!(ctx)
      registered = claim!(ctx, run)
      exit!(run, registered, "failed", %{reason: "timeout"})

      assert [%{"text" => "Attempt 1 reached its time limit, so the stage has no result."}] =
               Stages.start_points(ctx.work_item)
    end
  end

  defp pick(stage_id, reason \\ "The change is built; it needs its checks."),
    do: %{"verdict" => "passed", "stage" => %{"id" => stage_id, "reason" => reason}}

  defp escalate(text),
    do: %{"verdict" => "escalate", "points" => [%{"text" => text, "action" => "run_again"}]}

  defp newest_run(%WorkItem{id: id}) do
    Repo.one!(
      from r in DispatchRun,
        where: r.work_item_id == ^id,
        order_by: [desc: r.take_in, desc: r.attempt],
        limit: 1
    )
  end
end

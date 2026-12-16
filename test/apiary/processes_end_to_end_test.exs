defmodule Apiary.ProcessesEndToEndTest do
  # The processes of the software factory's process file, end to end, with no stub:
  # an adapter signs its events (`POST /v1/work-item-events`); a gateway claims, attaches
  # and ends each run and signs every run API request, `next-session` included, as qory
  # sends them; people act through the stage runner (`Apiary.Stages`). The file is a
  # `qory.process/v2` document with the processes of the harness's
  # `modules/software-factory/process.yaml` at commit 20833ca2, saved.
  #
  # Deliver, the taken-in process: Build, with no gate, then Verify and Release, each with
  # a person's gate. The processes that start on an event or a note, each of one stage
  # with no gate: Resolve conflicts, Analyze feedback, Fix failed checks and Update from
  # base, whose stage has no workflow. Every case starts with a work item whose runs went
  # through Build and Verify, and whose change request is the adapter's `#34`.
  #
  #   1. At Release's gate, the adapter reports a conflict: a run of Resolve conflicts
  #      starts. qory's merge at session 0 stops on conflicts; resolve-conflicts runs,
  #      makes a new version of the change and passes on a clean merge; the run ends. The
  #      adapter clears the conflict. The work item stays at Release, Verify does not run
  #      again, the gate shows the change, and Approve covers the new version.
  #   2. At Verify's gate, a member's note starts Analyze feedback. Its `passed` keeps the
  #      work item at Verify. A second note's `changes-requested` moves it to Build, as the
  #      process's `then` names, and it goes through Verify again.
  #   3. At Release's gate, the base fails and then the change's checks fail: the run of
  #      Fix failed checks waits, and no claim takes it. A member's note starts Analyze
  #      feedback in a run of its own, with its base merge held, and the checks stay open;
  #      after it, a run for the checks waits again. Once the adapter clears the base, it
  #      runs fix-failed-checks.
  #   4. At Release's gate, the adapter reports the change out of date: a run of Update
  #      from base starts. qory merges the base at session 0, and the run ends with no
  #      session. A clean merge handles the record. On a conflict, a run of Resolve
  #      conflicts goes first; then Update from base runs again, merges cleanly and
  #      handles the record.
  #
  # The harness walk is not under test: each run's walk is written resolved, as its job
  # writes it after reading the target's harness file (`@walk`). The type `pull-request`
  # is a workspace type that the process version's template delivers. The change request
  # `#34` is a stored row, not the adapter's reply to a sent version
  # (`/v1/work-items/changes/submitted`): sending one needs an adapter that lists change
  # kinds and a version with a target, which the cases do not test.
  #
  # Not async: the store's folder and the modules the stage runner and the run API call
  # are the application's settings.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkflowEndToEnd

  alias Apiary.{Dispatches, Processes, Repo, Stages, WorkItems}
  alias Apiary.Artifacts.Version
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Stages.{GateDecision, Session}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:workflow_model, :factory]
  @moduletag :tmp_dir

  # The processes and stages of the software factory's file (harness 20833ca2).
  @deliver "pr_7whv0xsbsg"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"
  @conflicts "pr_8htn51amwd"
  @feedback "pr_sh3kxwa7kb"
  @checks "pr_1s52kpm3y1"
  @update "pr_mk63qn1fdz"
  @update_stage "st_2p9202s6j9"

  @collection "R_1001"
  @ref "34"
  @draft String.duplicate("d", 40)
  @base String.duplicate("b", 40)

  # A run's harness walk as its job writes it once it read the target's harness file: the
  # level write, and the level of each workflow of the other processes, as the software
  # stack of that harness declares it (stacks/software/qory-stack.yaml).
  @walk [
    origin: :file,
    target_version: String.duplicate("0a", 20),
    access_level: :write,
    workflow_levels: %{
      "resolve-conflicts" => :write,
      "analyze-feedback" => :write,
      "fix-failed-checks" => :write
    }
  ]

  setup %{tmp_dir: tmp_dir} do
    put_env(:artifacts_dir, Path.join(tmp_dir, "store"))
    put_env(Apiary.Stages.Artifacts, Apiary.Artifacts)
    put_env(ApiaryWeb.Contract.RunApi.Boundary, [])

    unique = System.unique_integer([:positive])

    %{scope: scope} =
      sign_up_fixture(%{email: "dana-#{unique}@example.com", organisation_name: "Acme #{unique}"})

    # The adapter of the work item's ticket and change request: connected, with a key
    # that signs its events, and the event kinds of the integrations contract.
    %{adapter: adapter, access_key: key, pair: pair} =
      Apiary.NodesFixtures.connectable_adapter_fixture()

    adapter = Apiary.NodesFixtures.describe_source(adapter, "example-source-events.json")
    {connection, _nonce} = Apiary.NodesFixtures.connection_fixture(scope, adapter, :connected)

    %{
      scope: scope,
      place: Apiary.DispatchedRunsFixtures.handover_place_fixture(scope),
      adapter: adapter,
      adapter_key: {key, pair.secret},
      connection: connection
    }
  end

  ## The tests

  test "1. a conflict at Release's gate is resolved in one run; Approve covers the new version",
       ctx do
    ctx = at_release!(ctx)
    %{scope: scope} = ctx
    verify_runs = stage_runs(ctx.work_item, @verify)

    event!(ctx, "change.conflicted", "open")
    assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    assert %DispatchRun{list_entry_id: @conflicts} = waiting(ctx)

    run = claim!(ctx, @walk)

    # The run's documents name its process, what started it and the place it writes.
    assert %{
             "process" => %{"id" => @conflicts, "stage" => "st_7j81k6kkdz"},
             "trigger" => "event",
             "started_by" => %{"event" => "change.conflicted"},
             "write_place" => %{"collection" => @collection, "kind" => "work_branch"},
             "shared_run" => true
           } = documents(run)

    # qory's merge at session 0 stops on conflicts: resolve-conflicts runs first.
    assert %{"next" => "session", "session" => 1, "workflow" => "resolve-conflicts"} =
             next!(ctx, run, %{
               "session" => 0,
               "state" => nil,
               "reason" => nil,
               "base" => "conflicted",
               "base_version" => @base
             })

    pushed = push_change!(ctx, run, "Gift cards, merged with the newer checkout")
    verdict!(ctx, run, %{"verdict" => "passed"})

    # The merge before the run ends is clean, on the version the session made: the run
    # ends.
    assert next!(ctx, run, %{
             "session" => 1,
             "state" => "succeeded",
             "reason" => nil,
             "draft_version" => @draft,
             "base" => "merged",
             "base_version" => @base
           }) == %{"next" => "end"}

    assert %Fact{handled_at: %DateTime{}} = fact("change.conflicted")
    event!(ctx, "change.conflicted", "cleared")
    assert %Fact{state: :cleared} = fact("change.conflicted")
    end_run!(ctx, run)

    # The work item stays at Release, and Verify does not run again.
    work_item = reload(ctx.work_item)
    assert_place(work_item, @release, :at_gate, 1)
    assert stage_runs(work_item, @verify) == verify_runs
    assert Enum.all?(runs(work_item), &(&1.state == :ended))

    # The session and its verdict keep the version of the change it ended on.
    dispatch_run = Repo.get!(DispatchRun, run.dispatch_run_id)

    assert %{draft_version: @draft} =
             Stages.Artifacts.newest_of_run(dispatch_run, "verdict", "main")

    assert %Session{draft_version: @draft, base: "merged", workflow: "resolve-conflicts"} =
             Repo.get_by!(Session, dispatch_run_id: dispatch_run.id, sequence: 1)

    # The run made the change's second version, after the one of Build's run.
    version = Repo.get_by!(Version, public_id: pushed["version"]["id"])
    assert version.number == 2

    # The gate shows what the run of Resolve conflicts changed since Dana approved Verify.
    assert %{
             stage_id: @verify,
             user_id: user_id,
             runs: [
               %{
                 number: number,
                 version: version_id,
                 merged: true,
                 sessions: [%{process: "Resolve conflicts", list_entry_id: @conflicts}]
               }
             ]
           } =
             Stages.changes_since(
               work_item,
               Stages.Artifacts.list(work_item),
               nil,
               Processes.version_for(work_item)
             )

    assert {user_id, number, version_id} == {scope.user.id, run.number, version.public_id}

    # Approve covers the new version, not the first.
    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @release)
    assert [%GateDecision{versions: [^version_id]}] = decisions(work_item, @release)
    refute version_id == ctx.first_change.public_id
  end

  test "2. a note at Verify's gate: passed keeps the work item there; changes-requested moves it to Build",
       ctx do
    ctx = at_verify!(ctx)

    # The first note: Analyze feedback passes, and the work item stays at Verify.
    {:ok, _work_item} = note!(ctx, @verify, "Round the gift card total down.")
    assert_place(reload(ctx.work_item), @verify, :at_gate, 1)
    assert %DispatchRun{list_entry_id: @feedback} = waiting(ctx)

    run = claim!(ctx, @walk)

    assert %{"process" => %{"id" => @feedback}, "trigger" => "feedback"} = documents(run)
    assert %{"workflow" => "analyze-feedback", "session" => 1} = first_session!(ctx, run)
    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert_place(work_item, @verify, :at_gate, 1)
    assert Enum.all?(runs(work_item), &(&1.state == :ended))
    assert length(stage_runs(work_item, @verify)) == 1

    # The second note: Analyze feedback asks for changes, and its `then` moves the work
    # item to Build, whose run starts.
    {:ok, _work_item} = note!(ctx, @verify, "Show both gift cards on the receipt.")
    run = claim!(ctx, @walk)
    assert %{"workflow" => "analyze-feedback"} = first_session!(ctx, run)
    verdict!(ctx, run, %{"verdict" => "changes-requested"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

    assert %DispatchRun{state: :waiting, stage_id: @build, list_entry_id: nil} =
             newest_run(work_item)

    # Build's run passes, and the work item goes through Verify again.
    assert pass!(ctx)
    assert_place(reload(work_item), @verify, :running, 1)
    assert pass!(ctx)
    assert_place(reload(work_item), @verify, :at_gate, 1)
    assert length(stage_runs(work_item, @verify)) == 2
  end

  test "3. a red base holds the run for failing checks until the base clears",
       ctx do
    ctx = at_release!(ctx)

    # The base fails, then the change's checks: the run of Fix failed checks waits, and no
    # claim takes it.
    event!(ctx, "change.base_failed", "open")
    event!(ctx, "change.checks_failed", "open")
    held = waiting(ctx)
    assert %DispatchRun{list_entry_id: @checks} = held
    no_claim!(ctx)

    # A member's note starts Analyze feedback in a run of its own, which merges no base,
    # and the checks stay open.
    {:ok, _work_item} = note!(ctx, @release, "Keep the old receipt layout.")
    run = claim!(ctx, @walk)
    refute run.dispatch_run_id == held.id
    assert %{"process" => %{"id" => @feedback}, "base_held" => true} = documents(run)

    assert %{"workflow" => "analyze-feedback", "session" => 1} =
             next!(ctx, run, %{"session" => 0, "state" => nil, "reason" => nil})

    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)
    assert %Fact{state: :open, handled_at: nil} = fact("change.checks_failed")
    assert_place(reload(ctx.work_item), @release, :at_gate, 1)

    # The base is still red: a run for the checks waits again.
    held = waiting(ctx)
    assert %DispatchRun{list_entry_id: @checks} = held
    no_claim!(ctx)

    # The adapter clears the base: a claim takes the run, and it runs fix-failed-checks.
    event!(ctx, "change.base_failed", "cleared")
    run = claim!(ctx, @walk)
    assert run.dispatch_run_id == held.id
    refute documents(run)["base_held"]
    assert %{"workflow" => "fix-failed-checks", "session" => 1} = first_session!(ctx, run)
  end

  describe "4. an out-of-date change at Release's gate starts a run of Update from base" do
    test "whose clean merge handles the record", ctx do
      {ctx, run} = out_of_date!(ctx)
      assert next!(ctx, run, merge("merged")) == %{"next" => "end"}
      end_run!(ctx, run)

      assert %Fact{handled_at: %DateTime{}} = fact("change.out_of_date")
      assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    end

    test "whose conflict passes the record to a run of Resolve conflicts", ctx do
      {ctx, run} = out_of_date!(ctx)
      assert next!(ctx, run, merge("conflicted")) == %{"next" => "end"}
      end_run!(ctx, run)

      assert %Fact{handled_at: nil} = fact("change.out_of_date")

      # The next claim takes the run of Resolve conflicts, which resolves the conflict.
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @conflicts}} = documents(run)

      assert %{"session" => 1, "workflow" => "resolve-conflicts"} =
               next!(ctx, run, merge("conflicted"))

      push_change!(ctx, run, "Gift cards, merged with the newer checkout")
      verdict!(ctx, run, %{"verdict" => "passed"})

      assert next!(ctx, run, %{
               "session" => 1,
               "state" => "succeeded",
               "reason" => nil,
               "draft_version" => @draft,
               "base" => "merged",
               "base_version" => @base
             }) == %{"next" => "end"}

      end_run!(ctx, run)

      # Then the waiting run of Update from base merges the base cleanly, and handles the
      # record.
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @update}} = documents(run)
      assert next!(ctx, run, merge("merged")) == %{"next" => "end"}
      end_run!(ctx, run)
      assert %Fact{handled_at: %DateTime{}} = fact("change.out_of_date")
    end
  end

  # A work item at Release's gate, the adapter's `change.out_of_date` about `#34`, and the
  # run of Update from base that it starts, claimed.
  defp out_of_date!(ctx) do
    ctx = at_release!(ctx)
    event!(ctx, "change.out_of_date", "open")
    assert %DispatchRun{list_entry_id: @update} = waiting(ctx)
    run = claim!(ctx, @walk)

    assert %{
             "process" => %{"id" => @update, "stage" => @update_stage},
             "workflow" => "resolve-conflicts",
             "trigger" => "event",
             "started_by" => %{"event" => "change.out_of_date"},
             "write_place" => %{"collection" => @collection, "kind" => "work_branch"}
           } = documents(run)

    {ctx, run}
  end

  ## The way to the gates

  # The file saved, and a work item taken in, whose runs of Build and Verify passed: the
  # work item is at Verify's gate. Build's run made the first version of the change and
  # opened the change request `#34` before it ended.
  defp at_verify!(ctx) do
    %{scope: scope} = ctx
    {:ok, version} = Processes.save(scope, scope.workspace, document())
    delivers!(scope, version)

    ticket =
      Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope, %{
        connection: ctx.connection,
        collection: %{
          external_ref: @collection,
          target_system: "code.example.com",
          target_path: "acme/shop"
        },
        title: "Add gift cards to the Web shop checkout"
      })

    {:ok, taken} = WorkItems.take_in(scope, ticket.public_id)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, taken.id))
    ctx = Map.put(ctx, :work_item, work_item)
    assert_place(work_item, @build, :running, 1)

    run = claim!(ctx, @walk)
    assert %{"session" => 1, "workflow" => "implement-plan"} = first_session!(ctx, run)
    push_change!(ctx, run, "Gift cards at checkout")
    first_change = Apiary.Artifacts.newest(work_item, "pull-request")
    assert first_change.number == 1

    change_request =
      Apiary.DeliveryFixtures.change_request_fixture(work_item,
        adapter_id: ctx.adapter.id,
        collection: @collection,
        external_ref: @ref
      )

    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)
    assert_place(reload(work_item), @verify, :running, 1)
    assert pass!(ctx)
    assert_place(reload(work_item), @verify, :at_gate, 1)

    Map.merge(ctx, %{change_request: change_request, first_change: first_change})
  end

  # `at_verify!/1`, and Verify approved: the work item is at Release's gate.
  defp at_release!(ctx) do
    ctx = at_verify!(ctx)

    {:ok, _work_item} =
      Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @verify)

    assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    ctx
  end

  # The waiting run of the work item's stage claimed; it passes and ends. Where its
  # documents have `shared_run`, as for a run of a stage with `shared_run`, qory asks
  # before its session and after it: the answers are the stage's workflow, then the end.
  # Returns whether it asked.
  defp pass!(ctx) do
    run = claim!(ctx, @walk)
    %DispatchRun{workflow: workflow} = Repo.get!(DispatchRun, run.dispatch_run_id)
    shared? = documents(run)["shared_run"] == true

    if shared?,
      do: assert(%{"session" => 1, "workflow" => ^workflow} = first_session!(ctx, run))

    verdict!(ctx, run, %{"verdict" => "passed"})
    if shared?, do: assert(next!(ctx, run, ended(1)) == %{"next" => "end"})
    end_run!(ctx, run)
    shared?
  end

  # A member's note at the gate of `stage_id`.
  defp note!(ctx, stage_id, note),
    do:
      Stages.request_changes(ctx.scope, reload(ctx.work_item), note, nil, expect_stage: stage_id)

  # The software factory's file (harness 20833ca2), with Deliver's stages cut to Build,
  # Verify and Release and no `start_stage`, one workflow a stage, and no stage's inputs
  # or outputs.
  defp document do
    person = %{"kind" => "person", "approvers" => "members"}
    none = %{"kind" => "none"}

    deliver = %{
      "id" => @deliver,
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "stages" => [
        stage(@build, "Build", ["implement-plan"], none),
        stage(@verify, "Verify", ["verify-implementation"], person),
        @release |> stage("Release", [], person, false) |> Map.put("hands_over", true)
      ]
    }

    %{
      "schema" => "qory.process/v2",
      "machine" => "default",
      "chain_limit" => 5,
      "processes" => [
        deliver,
        %{
          "id" => @conflicts,
          "name" => "Resolve conflicts",
          "start" => %{"event" => "change.conflicted", "member" => true},
          "round_limit" => 2,
          "stages" => [stage("st_7j81k6kkdz", "Resolve conflicts", ["resolve-conflicts"], none)]
        },
        %{
          "id" => @feedback,
          "name" => "Analyze feedback",
          "start" => %{
            "feedback" => "new",
            "member" => true,
            "when" => %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
          },
          "round_limit" => 2,
          "stages" => [stage("st_zr4p98sye1", "Analyze feedback", ["analyze-feedback"], none)],
          "then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}
        },
        %{
          "id" => @checks,
          "name" => "Fix failed checks",
          "start" => %{"event" => "change.checks_failed", "member" => true},
          "round_limit" => 2,
          "stages" => [stage("st_dv07zvw92x", "Fix failed checks", ["fix-failed-checks"], none)]
        },
        %{
          "id" => @update,
          "name" => "Update from base",
          "start" => %{"event" => "change.out_of_date"},
          "round_limit" => 2,
          "access" => "write",
          "stages" => [
            %{
              "id" => @update_stage,
              "name" => "Update from base",
              "sequence" => [],
              "gate" => none
            }
          ]
        }
      ]
    }
  end

  defp stage(id, name, workflows, gate, shared_run \\ true) do
    %{
      "id" => id,
      "name" => name,
      "shared_run" => shared_run,
      "inputs" => [],
      "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
      "outputs" => [],
      "gate" => gate
    }
  end

  # The workspace's type `pull-request`, which the process version's template delivers
  # after the gate, as the software factory's template has it.
  defp delivers!(scope, version) do
    {:ok, _type} =
      Apiary.Artifacts.create_type(scope, scope.workspace, %{
        "name" => "pull-request",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    delivered = %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "after_gate"},
      "json_schema" => %{"type" => "object"}
    }

    template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
    version |> Ecto.Changeset.change(template: template) |> Repo.update!()
  end

  ## The adapter

  # The adapter's event of `kind` in `state`, signed, each one second later than the one
  # before: about the base of the collection for `change.base_failed`, else about the
  # change request `#34`.
  defp event!(ctx, kind, state) do
    {key, seed} = ctx.adapter_key
    second = Process.get(:event_second, 0)
    Process.put(:event_second, second + 1)

    subject =
      if kind == "change.base_failed",
        do: %{"collection_ref" => @collection},
        else: %{"change_ref" => %{"collection" => @collection, "ref" => @ref}}

    body =
      Map.merge(subject, %{
        "version" => 1,
        "time" =>
          DateTime.utc_now()
          |> DateTime.add(second, :second)
          |> DateTime.truncate(:second)
          |> DateTime.to_iso8601(),
        "kind" => kind,
        "key" => "3e2d1c0b9a8f",
        "state" => state,
        "summary" => "The change needs work."
      })

    conn =
      signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
        target: "/v1/work-item-events",
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204, conn.resp_body
  end

  defp fact(kind), do: Repo.get_by!(Fact, kind: kind)

  ## The gateway (`Apiary.WorkflowEndToEnd`)

  # A claim of the pool takes no run.
  defp no_claim!(ctx) do
    walk!(ctx, @walk)
    assert Dispatches.claim(ctx.place.key, Dispatches.now()) == {:ok, :none}
  end

  ## The run API (`Apiary.WorkflowEndToEnd`)

  # qory's request after a session, or before the first one, and the answer.
  defp next!(ctx, run, body), do: json_response(write!(ctx, run, "/next-session", body), 200)

  # The request before the first session, on a base that is current.
  defp first_session!(ctx, run),
    do:
      next!(ctx, run, %{
        "session" => 0,
        "state" => nil,
        "reason" => nil,
        "base" => "current",
        "base_version" => @base
      })

  # qory's request before the first session, after its merge of the base ended `base`.
  defp merge(base),
    do: %{
      "session" => 0,
      "state" => nil,
      "reason" => nil,
      "base" => base,
      "base_version" => @base
    }

  defp ended(session),
    do: %{"session" => session, "state" => "succeeded", "reason" => nil, "base" => "current"}

  # The run pushes a version of the change, the delivered type `pull-request`.
  defp push_change!(ctx, run, title) do
    body = push_body("pull-request", "pull-request.json", %{"title" => title})
    pushed = json_response(write!(ctx, run, "/artifacts", body), 201)
    assert %{"type" => "pull-request"} = pushed["artifact"]
    pushed["artifact"]
  end

  ## Reading

  # The work item's newest run, waiting.
  defp waiting(ctx) do
    assert %DispatchRun{state: :waiting} = run = newest_run(ctx.work_item)
    run
  end

  # The ids of the runs of Deliver at `stage_id`.
  defp stage_runs(work_item, stage_id),
    do:
      for(
        %DispatchRun{stage_id: ^stage_id, list_entry_id: nil} = run <- runs(work_item),
        do: run.id
      )
end

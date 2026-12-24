defmodule Apiary.StagesTest do
  # The stage runner with the workflow model on (`Apiary.Stages`): a take in enters the
  # first stage and queues explore-a-ticket through today's dispatch; a run's end through
  # its settle reads the proposal and the questions the run pushed; the gate, the
  # escalations, moves, and what the work item page reads.
  # Not async: a test sets the store adapter, the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Apiary.StagesFixtures
  import Apiary.MachineTypesFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Adapters.Feed
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.{DispatchRun, Settle}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.Target
  alias Apiary.Stages.{Escalation, GateDecision, Points}
  alias Apiary.WorkItems.{Confirmation, Explore, Moves, WorkItem}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  # The point of a run outside a loop that ended with no verdict (`Apiary.Stages.Points`).
  @no_verdict %{"text" => "The agent stopped before it finished.", "action" => "run_again"}

  # The exits of a run that stopped, as `Apiary.StagesFixtures.end_run!/3` takes them: failed,
  # lost (its machine stopped responding), and cancelled with no member's mark.
  @stopped_exits [
    %{state: "failed", exit_state: "failed", outcome_state: "failed"},
    %{state: "lost", exit_state: "lost", exit_reason: "session_lost", outcome_state: "failed"},
    %{state: "cancelled", exit_state: "cancelled", exit_reason: "timeout", outcome_state: nil}
  ]

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  # The points of a run that pushed a verdict and then stopped with `exit`
  # (`@stopped_exits`): why it stopped where there is a cause, else that it stopped
  # before its verdict.
  defp stopped_points(%WorkItem{target_path: target}, %{exit_reason: "session_lost"}) do
    [
      %{
        "text" =>
          "The stage stopped: it was lost, because its machine stopped responding. " <>
            "Nothing in #{target} needs to change.",
        "action" => "run_again"
      }
    ]
  end

  defp stopped_points(_work_item, _exit), do: [@no_verdict]

  defp take_in!(scope), do: taken_in_fixture(scope)

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  # Turns the workflow model on or off for this test.
  defp workflow_model(on?) do
    previous = Application.get_env(:apiary, :features)

    features =
      if on?,
        do: Enum.uniq([:workflow_model | previous]),
        else: List.delete(previous, :workflow_model)

    Application.put_env(:apiary, :features, features)
    on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
  end

  defp runs(work_item),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id,
          order_by: [r.take_in, r.attempt]
      )

  defp artifacts(work_item), do: Artifacts.list(work_item)

  defp versions(work_item, type) do
    for a <- artifacts(work_item), a.type == type, v <- a.versions, do: v
  end

  defp escalation(work_item),
    do:
      Repo.one(
        from e in Escalation, where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
      )

  defp decisions(work_item),
    do:
      Repo.all(
        from d in GateDecision, where: d.work_item_id == ^work_item.id, order_by: d.inserted_at
      )

  defp save!(scope, stages) do
    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, version} = Processes.save(scope, scope.workspace, document)
    version
  end

  defp stage(id, name, sequence, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      },
      extra
    )
  end

  # A run of the queue of the work item, after its newest, that has not ended: a run that
  # may push and withdraw.
  defp live_run!(work_item) do
    newest = newest_run(work_item)

    %DispatchRun{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id
    }
    |> DispatchRun.queue_changeset(%{
      work_item_id: work_item.id,
      step: newest.step,
      take_in: newest.take_in,
      attempt: newest.attempt + 1,
      of: max(newest.of, newest.attempt + 1),
      queued_at: DateTime.utc_now()
    })
    |> Repo.insert!()
  end

  # The registered run of the run of the queue `run`, cancelled by a member: what `run`
  # pushed or withdrew counts for nothing (`Apiary.Artifacts.cancelled?/1`).
  defp cancel_run!(scope, run) do
    Apiary.RunEventsFixtures.run_fixture(scope, %{
      dispatch_run_id: run.id,
      cancel_requested_at: DateTime.utc_now()
    })
  end

  # The approvals of the work item as a gate `none` records them: with no member, so that a
  # run may withdraw the versions they cover.
  defp automatic_approval!(work_item) do
    {1, _rows} =
      Repo.update_all(from(d in GateDecision, where: d.work_item_id == ^work_item.id),
        set: [user_id: nil, automatic: true]
      )

    :ok
  end

  # A version of the walkthrough `name` that the run of the queue `run` pushes at Explore.
  defp push_walkthrough(run, name) do
    Stages.Artifacts.push(
      {:run, run},
      Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
      "walkthrough",
      [%{filename: "walkthrough.md", content_type: "text/markdown", binary: "# A"}],
      name: name,
      stage_id: @explore
    )
  end

  # The one file of a `proposal` version, as a run pushes it: the proposal as Markdown.
  defp a_proposal do
    [
      %{
        filename: "proposal.md",
        content_type: "text/markdown",
        binary: understood_result()["message"]
      }
    ]
  end

  # The end of a run that pushes the verdict `verdict`, with `points` where given, as
  # `Apiary.StagesFixtures.end_run!/3` takes it.
  # `result` (nil for nothing), after the run raised f1, a blocking finding of its stage
  # that stays open: a loop's last round then stops at its limit.
  defp raising(result) do
    fn run, registered ->
      blocking_finding!(run, "The total is wrong")
      if result, do: result.(run, registered)
    end
  end

  # Closes every open finding of the work item, as a run that fixed them would, so that a
  # later run of its stage may pass.
  defp findings_fixed!(work_item) do
    Repo.update_all(
      from(f in Apiary.Findings.Finding,
        where: f.work_item_id == ^work_item.id and f.state == "open"
      ),
      set: [state: "fixed"]
    )
  end

  defp verdict(verdict, points \\ nil) do
    document =
      if points,
        do: %{"verdict" => verdict, "points" => points},
        else: %{"verdict" => verdict}

    fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          document,
          stage_id: run.stage_id
        )
    end
  end

  # A point that asks a person to run another round, as a run or Core writes it.
  defp again(text), do: %{"text" => text, "action" => "run_again"}

  # The point of a failed Exists check of the output type `type` in the stage named `stage`,
  # with the type's words (`Apiary.Stages.Points.check_failed/2`).
  defp stored_no(type, stage),
    do: %{
      "text" => "#{stage} wrote no #{Apiary.Artifacts.Type.words(type)}.",
      "action" => "run_again",
      "missing_type" => type
    }

  # A run of Explore that pushed proposal version 1 and a question, then a second run of
  # the take in, queued by the answer: the work item, waiting for that second run's end.
  defp answered_after_proposal!(scope) do
    work_item =
      take_in!(scope)
      |> end_run!(fn run, registered ->
        push_result!(run, registered, understood_result())
        push_result!(run, registered, questions_result(["Which basket?"]))
      end)

    assert work_item.stage_state == :waiting_answers
    {:ok, _work_item} = WorkItems.answer(scope, work_item, 1, %{"1" => "The small one."})
    assert %DispatchRun{attempt: 2, state: :waiting} = newest_run(work_item)
    reload(work_item)
  end

  # The end of a run that pushes its proposal and no verdict.
  defp proposal_only, do: &push_output!(&1, &2, understood_result())

  # The text of a version's first file.
  defp read_text(%{files: [file | _rest]}) do
    case Artifacts.open_file(file) do
      {:ok, path} when is_binary(path) -> File.read!(path)
      {:ok, stream} -> stream |> Enum.to_list() |> IO.iodata_to_binary()
    end
  end

  # Explore whose one entry runs only on a member's new feedback, with the gate none: a take
  # in passes it to the next stage, whose runs are not runs of Explore.
  defp passed_explore,
    do:
      stage(
        @explore,
        "Explore",
        [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
        %{"gate" => %{"kind" => "none"}}
      )

  # Explore whose workflow is in a loop of 3 rounds.
  defp looped_explore do
    explore_stage(%{
      "sequence" => [
        %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "explore-a-ticket"}]}}
      ]
    })
  end

  # Explore as the default process has it: explore-a-ticket, with no loop.
  defp explore_stage(extra \\ %{}) do
    stage(
      @explore,
      "Explore",
      [%{"workflow" => "explore-a-ticket"}],
      Map.merge(%{"outputs" => [%{"type" => "proposal", "required" => true}]}, extra)
    )
  end

  describe "take in" do
    test "enters the first stage and queues explore-a-ticket through today's dispatch", %{
      scope: scope
    } do
      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(scope.workspace.id))
      work_item = take_in!(scope)
      version = Processes.current(scope.workspace)

      assert %WorkItem{
               stage_id: @explore,
               stage_state: :running,
               stage_round: 1,
               stage_entry: 0,
               loop_entry: nil
             } = work_item

      assert Processes.version_for(work_item).id == version.id

      assert [run] = runs(work_item)

      assert %DispatchRun{
               step: "workflow",
               take_in: 1,
               attempt: 1,
               of: 3,
               state: :waiting,
               stage_id: @explore,
               round: 1,
               stage_entry: 0,
               loop_entry: nil,
               workflow: "explore-a-ticket",
               machine_type: "standard"
             } = run

      assert run.process_version_id == version.id

      # The process picks the default type, and the run has the seeded default's spec.
      assert run.machine_spec == %{
               "vcpus" => 2,
               "memory_mib" => 4096,
               "disk_gib" => 30,
               "arch" => "amd64",
               "virtualization" => false
             }

      # The work items' topic of the workspace gets only its message, which every Work items
      # list reads; the stage's change goes on the work item's topic (`Stages.topic/1`).
      public_id = work_item.public_id
      assert_receive {:work_items_changed, [^public_id]}
      refute_received {:stage_changed, _id}
    end

    test "with no snapshot of the harness's workflows, starts the run", %{scope: scope} do
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)

      assert work_item.stage_state == :running
      assert [%DispatchRun{workflow: "capture-demo"}] = runs(work_item)
    end

    test "starts a workflow the snapshot lists", %{scope: scope} do
      :ok = Processes.record_declared(scope.workspace, ["capture-demo"])
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])

      assert [%DispatchRun{workflow: "capture-demo"}] = scope |> take_in!() |> runs()
    end

    test "waits for a workflow the snapshot does not list, until a check finds it", %{
      scope: scope
    } do
      # A harness repository is chosen; the Qory harness has a different line (the next test).
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: scope.workspace.organisation_id,
        workspace_id: scope.workspace.id,
        choice: :repository,
        version_kind: :commit,
        version_name: String.duplicate("c3", 20),
        harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: core\n"
      })

      :ok = Processes.record_declared(scope.workspace, ["review"])
      %{read_at: read_at} = Processes.declared_snapshot(scope.workspace)
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)

      assert work_item.stage_state == :waiting_workflow
      assert runs(work_item) == []

      time = Calendar.strftime(read_at, "%Y-%m-%d %H:%M UTC")

      assert %{state: :waiting_workflow, waiting_workflow: "capture-demo", gaps: gaps} =
               Stages.status(work_item)

      assert gaps ==
               "Choose another workflow for Explore, or add capture-demo to the harness, then " <>
                 "click Check the harness again. The harness of #{scope.workspace.name} did " <>
                 "not list capture-demo at #{time}."

      read = fn names -> fn _scope, _workspace -> {:ok, names} end end

      assert Stages.check_workflows(scope, work_item, read.(["review"])) ==
               {:error, :still_missing}

      assert Stages.check_workflows(scope, work_item, fn _scope, _workspace ->
               {:error, {:limited, 30}}
             end) == {:error, {:limited, 30}}

      assert {:ok, %WorkItem{stage_state: :running}} =
               Stages.check_workflows(scope, work_item, read.(["review", "capture-demo"]))

      assert %{names: ["capture-demo", "review"]} = Processes.declared_snapshot(scope.workspace)

      assert [%DispatchRun{workflow: "capture-demo"}] = runs(work_item)

      other = sign_up_fixture().scope
      assert Stages.check_workflows(other, work_item, read.([])) == {:error, :not_found}
    end

    test "a check is for whoever may approve the stage's gate: anyone else reads nothing", %{
      scope: scope
    } do
      member = member_fixture(scope)
      :ok = Processes.record_declared(scope.workspace, ["review"])

      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "capture-demo"}], %{
          "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
        })
      ])

      work_item = take_in!(scope)
      assert work_item.stage_state == :waiting_workflow
      read = fn _scope, _workspace -> flunk("read for a person who may not approve") end

      assert Stages.check_workflows(member.scope, work_item, read) == {:error, :not_approver}
      assert %{stage_state: :waiting_workflow} = reload(work_item)

      assert {:ok, %WorkItem{stage_state: :running}} =
               Stages.check_workflows(scope, work_item, fn _scope, _workspace ->
                 {:ok, ["review", "capture-demo"]}
               end)
    end

    test "on a harness repository whose snapshot does not list the Explore workflow, Explore waits",
         %{scope: scope} do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: scope.workspace.organisation_id,
        workspace_id: scope.workspace.id,
        choice: :repository,
        version_kind: :commit,
        version_name: String.duplicate("c3", 20),
        harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: core\n"
      })

      :ok = Processes.record_declared(scope.workspace, ["review"])
      work_item = take_in!(scope)

      assert work_item.stage_state == :waiting_workflow
      assert runs(work_item) == []

      assert %{waiting_workflow: "explore-a-ticket"} = Stages.status(work_item)
    end

    test "on the Qory harness with a snapshot that does not list it, Explore starts", %{
      scope: scope
    } do
      :ok = Processes.record_declared(scope.workspace, [])
      work_item = take_in!(scope)

      assert work_item.stage_state == :running
      assert [%DispatchRun{workflow: "explore-a-ticket"}] = runs(work_item)
    end

    test "Check again on the Qory harness reads nothing and records the Qory names", %{
      scope: scope
    } do
      :ok = Processes.record_declared(scope.workspace, ["review"])
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)
      assert work_item.stage_state == :waiting_workflow

      # The waiting line has no time of a read, and Check again is not its fix.
      assert Stages.status(work_item).gaps ==
               "Choose another workflow for Explore in Workspace settings › Workflows. To " <>
                 "keep capture-demo, change the harness in Workspace settings › Harness to " <>
                 "one that lists it under workflows. Explore uses capture-demo, which the " <>
                 "Qory harness does not list."

      # No adapter and no public host is called: the default read takes the Qory names.
      for stub <- [Apiary.Adapters.Calls, Apiary.Harnesses.PublicGit] do
        Req.Test.stub(stub, fn _conn -> raise "the Qory harness was read" end)
      end

      assert Stages.check_workflows(scope, work_item) == {:error, :still_missing}
      assert %{names: ["explore-a-ticket"]} = Processes.declared_snapshot(scope.workspace)
    end

    test "is refused where the first stage has no workflow", %{scope: scope} do
      save!(scope, [
        stage("st_aaaaaaaaaa", "Intake", [], %{"gate" => %{"kind" => "none"}}),
        explore_stage()
      ])

      ticket = backlog_ticket_fixture(scope)

      assert WorkItems.take_in(scope, ticket.public_id) ==
               {:error, {:no_workflow, "Intake"}}

      assert Stages.take_in_version(scope.workspace) == {:error, {:no_workflow, "Intake"}}
    end

    test "passes through a first stage whose one entry's condition fails, with no gate", %{
      scope: scope
    } do
      intake = [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}]

      save!(scope, [
        stage("st_aaaaaaaaaa", "Intake", intake, %{"gate" => %{"kind" => "none"}}),
        explore_stage()
      ])

      assert {:ok, %Processes.Version{}} = Stages.take_in_version(scope.workspace)
      work_item = take_in!(scope)
      assert work_item.stage_id == @explore
      assert [%DispatchRun{stage_id: @explore}] = runs(work_item)
    end

    # A take in enters the first stage of a version (`Stages.take_in/3`), so every saved
    # version has one: the process schema's `stages` has `minItems: 1`.
    test "has a first stage in every version: a process with no stage is not saved", %{
      scope: scope
    } do
      current = Processes.current(scope.workspace)
      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => []}

      assert {:error, [_ | _]} = Processes.save(scope, scope.workspace, document)
      assert Processes.current(scope.workspace).id == current.id
    end

    # A take in enters the version its check read (`Stages.take_in_version/1`), which it
    # passes on, so a version saved after the check is not the one it enters.
    test "enters the version the check read, not one saved after it", %{scope: scope} do
      checked = save!(scope, [explore_stage()])
      assert {:ok, %Processes.Version{id: id}} = Stages.take_in_version(scope.workspace)
      assert id == checked.id

      # Saved between the check and the take in: a first stage with no workflow.
      newer =
        save!(scope, [
          stage("st_aaaaaaaaaa", "Intake", [], %{"gate" => %{"kind" => "none"}}),
          explore_stage()
        ])

      assert Processes.current(scope.workspace).id == newer.id
      work_item = work_item_fixture(scope)

      {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1, checked) end)

      assert %WorkItem{stage_id: @explore} =
               work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

      assert work_item.stage_workflow == "explore-a-ticket"
      assert %DispatchRun{stage_id: @explore, workflow: "explore-a-ticket"} = run
      assert run.process_version_id == checked.id
    end

    test "take_in_starts/2 reads the run a take in would queue, by the take in's rule", %{
      scope: scope
    } do
      ticket = backlog_ticket_fixture(scope)

      assert Stages.take_in_starts(scope.workspace, ticket.public_id) ==
               {:run, "explore-a-ticket"}

      save!(scope, [
        explore_stage(%{"inputs" => [%{"type" => "acceptance-criteria", "required" => true}]})
      ])

      assert Stages.take_in_starts(scope.workspace, ticket.public_id) == :none
    end

    test "waits for a required input", %{scope: scope} do
      save!(scope, [
        explore_stage(%{"inputs" => [%{"type" => "acceptance-criteria", "required" => true}]})
      ])

      work_item = take_in!(scope)
      assert work_item.stage_state == :waiting_inputs
      assert runs(work_item) == []

      assert [%{type: "acceptance-criteria", required: true, version: nil}] =
               Stages.inputs(work_item)

      assert {:ok, %WorkItem{stage_state: :waiting_inputs}} = Stages.resume(work_item)
      assert runs(work_item) == []
    end

    test "waits for no change description, and reads the newest of a work item with one", %{
      scope: scope
    } do
      save!(scope, [
        explore_stage(%{"inputs" => [%{"type" => "change-description", "required" => true}]})
      ])

      work_item = take_in!(scope)
      assert work_item.stage_state == :running
      assert [_run] = runs(work_item)

      assert [%{type: "change-description", required: false, version: nil}] =
               Stages.inputs(work_item)

      for text <- ["# One", "# Two"] do
        file = %{filename: "change-description.md", content_type: "text/markdown", binary: text}
        {:ok, _version} = Artifacts.push(:apiary, work_item, "change-description", [file])
      end

      assert [%{required: true, version: %{number: 2, writer: :apiary}}] =
               Stages.inputs(work_item)
    end
  end

  describe "the machine type of a queued run" do
    test "is the type the entry picks, with its spec, kept after the type changes", %{
      scope: scope
    } do
      large = machine_type_fixture(key: "large", disk_gib: 60)

      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "explore-a-ticket", "machine" => "large"}])
      ])

      work_item = take_in!(scope)
      assert [run] = runs(work_item)
      assert run.machine_type == "large"
      assert run.machine_spec == spec(%{disk_gib: 60})

      # A later change of the type changes no queued run.
      large |> Ecto.Changeset.change(vcpus: 8) |> Repo.update!()
      assert Repo.get!(DispatchRun, run.id).machine_spec == spec(%{disk_gib: 60})
    end

    test "is the document's type for an entry that picks none", %{scope: scope} do
      machine_type_fixture(key: "large")

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "large",
        "stages" => [stage(@explore, "Explore", [%{"workflow" => "explore-a-ticket"}])]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      assert [%DispatchRun{machine_type: "large", machine_spec: spec}] =
               scope |> take_in!() |> runs()

      assert spec == spec()
    end

    test "is the default type for a type deleted after the save", %{scope: scope} do
      large = machine_type_fixture(key: "large")

      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "explore-a-ticket", "machine" => "large"}])
      ])

      Repo.delete!(large)

      assert [%DispatchRun{machine_type: "standard", machine_spec: %{"vcpus" => 2}}] =
               scope |> take_in!() |> runs()
    end
  end

  describe "the workflow a take in starts" do
    test "is the first workflow of the first stage, Triage's draft-reply here",
         %{scope: scope} do
      version =
        save!(scope, [
          stage(@explore, "Triage", [%{"workflow" => "draft-reply"}, %{"workflow" => "classify"}]),
          stage(@build, "Reply", [%{"workflow" => "send-reply"}])
        ])

      assert Stages.first_workflow(version) == "draft-reply"

      work_item = take_in!(scope)

      assert [%DispatchRun{step: "workflow", workflow: "draft-reply", explore: true}] =
               runs(work_item)

      assert Stages.explore_stage_id(reload(work_item)) == @explore
    end

    # The case of a later stage that starts the first stage's first workflow: Verify's
    # triage-review is no run of Explore, so it gets no trigger and its verdict counts.
    test "a later stage's run of the first stage's first workflow is no run of Explore",
         %{scope: scope} do
      loop = %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "implement-changes"}]}}

      save!(scope, [
        stage(@build, "Build", [%{"workflow" => "triage-review"}, loop], %{
          "gate" => %{"kind" => "none"}
        }),
        stage(@verify, "Verify", [
          %{"workflow" => "triage-review"},
          %{"workflow" => "verify-a-ticket"}
        ])
      ])

      work_item = take_in!(scope)

      assert %DispatchRun{workflow: "triage-review", stage_id: @build, explore: true} =
               newest_run(work_item)

      work_item = work_item |> end_run!(understood_result()) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      assert %DispatchRun{workflow: "triage-review", stage_id: @verify, explore: false} =
               run = newest_run(work_item)

      refute Stages.explore_run?(%{run | explore: nil})

      # Its verdict passed counts: Verify goes on to verify-a-ticket.
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket", stage_id: @verify} = newest_run(work_item)
    end

    test "in the software factory's process, is Explore's first workflow, as before",
         %{scope: scope} do
      work_item = take_in!(scope)

      assert [%DispatchRun{step: "workflow", workflow: "explore-a-ticket", explore: true}] =
               runs(work_item)

      assert Stages.explore_stage_id(reload(work_item)) == @explore
    end
  end

  describe "whether a run is a run of Explore" do
    # No commit or file of the Qory harness kept, as before its first read.
    defp no_harness_kept! do
      {_count, _rows} = Repo.delete_all("qory_harness_heads")
      {_count, _rows} = Repo.delete_all("qory_harness_files")
      Repo.query!("UPDATE process_versions SET template = template - 'commit'")
      :ok
    end

    test "is kept when the run is queued, so its end does not wait on the stored harness files",
         %{scope: scope} do
      work_item = take_in!(scope)
      assert %DispatchRun{explore: true, workflow: "explore-a-ticket"} = newest_run(work_item)

      # The window before the first read of the Qory harness: no files are kept.
      no_harness_kept!()
      assert Stages.explore_run?(newest_run(work_item))

      work_item = end_run!(work_item, understood_result())
      assert work_item.stage_state == :at_gate
      assert [%{stage_id: @explore}] = versions(work_item, "proposal")
    end

    test "is whether the run starts its version's first workflow, with no harness files kept",
         %{scope: scope} do
      no_harness_kept!()

      version =
        save!(scope, [
          stage(@explore, "Triage", [%{"workflow" => "draft-reply"}]),
          stage(@build, "Reply", [%{"workflow" => "send-reply"}])
        ])

      assert Stages.explore_at_queue("workflow", @explore, "draft-reply", version)
      refute Stages.explore_at_queue("workflow", @explore, "send-reply", version)
      refute Stages.explore_at_queue("workflow", @build, "draft-reply", version)
      refute Stages.explore_at_queue("prebuild", @explore, "draft-reply", version)
      refute Stages.explore_at_queue("workflow", @explore, nil, version)

      run = %DispatchRun{
        step: "workflow",
        stage_id: @build,
        workflow: "send-reply",
        process_version_id: version.id
      }

      refute Stages.explore_run?(run)
      refute Stages.explore_run?(%{run | workflow: "draft-reply"})
      assert Stages.explore_run?(%{run | stage_id: @explore, workflow: "draft-reply"})
    end
  end

  describe "the end of a run of Explore" do
    test "a proposal the run pushed, with no open question, opens the gate", %{
      scope: scope
    } do
      work_item = take_in!(scope)
      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(scope.workspace.id))
      :ok = Stages.subscribe(work_item)
      assert Stages.topic(work_item) == "stages:work_item:" <> work_item.public_id
      work_item = end_run!(work_item, understood_result())

      assert work_item.stage_state == :at_gate
      run = newest_run(work_item)

      assert [%{writer: :run, number: 1, stage_id: @explore} = proposal] =
               versions(work_item, "proposal")

      assert proposal.run_id == run.id
      # The run pushed its proposal and its verdict, which the run list shows.
      assert [%{writer: :run, run_id: run_id}] = versions(work_item, "verdict")
      assert run_id == run.id

      assert [%{filename: "proposal.md", content_type: "text/markdown; charset=utf-8"}] =
               proposal.files

      assert read_text(proposal) == understood_result()["message"]

      status = Stages.status(work_item, scope)

      assert %{stage: %{id: @explore, name: "Explore"}, state: :at_gate, round: 1, rounds: nil} =
               status

      assert [%{type: "proposal", required: true, check: :passed, version: %{number: 1}}] =
               status.outputs

      assert status.gate.approvable?
      refute Stages.status(work_item).gate.approvable?

      assert [
               %{
                 workflow: "explore-a-ticket",
                 stage_id: @explore,
                 round: 1,
                 of: 3,
                 status: :ended,
                 verdict: :passed,
                 ended_at: %DateTime{}
               } = run
             ] = Stages.runs(work_item)

      assert Map.keys(run) |> Enum.sort() ==
               ~w(attempt continues dispatch_run_id end_cause ended_at exit_state id loop_entry of paused process_version_id proposal round stage_entry stage_id stage_session started_at status stopped stored_verdict take_in verdict waits workflow)a

      public_id = work_item.public_id
      assert_receive {:stage_changed, ^public_id}
      assert_receive {:work_items_changed, [^public_id]}

      # Nothing but `{:work_items_changed, ids}` reaches the work items' topic.
      refute_received {:stage_changed, _id}
    end

    test "open questions wait for answers; the answers run the same workflow again", %{
      scope: scope
    } do
      work_item = take_in!(scope)
      work_item = end_run!(work_item, questions_result())

      assert work_item.stage_state == :waiting_answers
      assert [questions] = versions(work_item, "questions")
      assert %{writer: :run} = questions

      assert %{"questions" => [%{"id" => "q1", "state" => "open"}, %{"id" => "q2"}]} =
               Stages.Artifacts.read_json(questions)

      {:ok, _work_item} =
        WorkItems.answer(scope, work_item, 1, %{"1" => "The main one", "2" => "Spring"})

      work_item = reload(work_item)

      # Explore has no loop: the same workflow runs again in the same round.
      assert %{stage_state: :running, stage_round: 1} = work_item

      assert %DispatchRun{
               attempt: 2,
               of: 3,
               round: 1,
               loop_entry: nil,
               workflow: "explore-a-ticket"
             } =
               newest_run(work_item)
    end

    test "open questions at the last run wait for answers, past the runs counted", %{
      scope: scope
    } do
      work_item = take_in!(scope)

      work_item =
        Enum.reduce(1..3, work_item, fn attempt, work_item ->
          work_item = end_run!(work_item, questions_result())
          assert work_item.stage_state == :waiting_answers
          {:ok, _} = WorkItems.answer(scope, work_item, attempt, %{"1" => "a", "2" => "b"})
          reload(work_item)
        end)

      assert %DispatchRun{attempt: 4, of: 4} = newest_run(work_item)
      work_item = end_run!(work_item, questions_result())
      assert work_item.stage_state == :waiting_answers
      refute escalation(work_item)
    end

    test "open questions in a loop's last round wait for answers", %{scope: scope} do
      save!(scope, [
        explore_stage(%{
          "sequence" => [
            %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "explore-a-ticket"}]}}
          ]
        })
      ])

      work_item = take_in!(scope) |> end_run!(questions_result())
      assert work_item.stage_state == :waiting_answers
      refute escalation(work_item)
    end

    test "a run that pushed no proposal and passed escalates check_failed", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(verdict("passed"))

      assert work_item.stage_state == :escalated

      points = [stored_no("proposal", "Explore")]
      assert %Escalation{cause: :check_failed, round: 1, points: ^points} = escalation(work_item)

      # A stored verdict that passed, from a run that ended normally.
      assert %{verdict: :passed, proposal: false, stopped: false} = hd(Stages.runs(work_item))
    end

    test "a run that pushed no proposal and changes-requested escalates check_failed", %{
      scope: scope
    } do
      work_item = take_in!(scope) |> end_run!(verdict("changes-requested"))

      assert work_item.stage_state == :escalated

      points = [stored_no("proposal", "Explore")]
      assert %Escalation{cause: :check_failed, round: 1, points: ^points} = escalation(work_item)

      assert %{verdict: :failed} = hd(Stages.runs(work_item))
    end

    test "a run with no proposal and no verdict escalates run_stopped", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(nil)

      assert work_item.stage_state == :escalated

      assert %Escalation{cause: :run_stopped, round: 1, points: [@no_verdict]} =
               escalation(work_item)

      assert %{verdict: nil, stopped: true} = hd(Stages.runs(work_item))
    end

    test "a proposal with no verdict goes on to the gate, and Confirm moves the work item on",
         %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(proposal_only())

      assert work_item.stage_state == :at_gate
      refute escalation(work_item)
      assert versions(work_item, "verdict") == []
      assert [%{number: 1}] = versions(work_item, "proposal")
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())

      # The verdict is the proposal: the run stored none, and it ended normally.
      assert %{verdict: :passed, proposal: true, stopped: false} = hd(Stages.runs(work_item))

      assert {:ok, %WorkItem{stage_id: @shape}} = WorkItems.confirm(scope, work_item, 1)
    end

    test "the run list reads a proposal with no verdict as passed where the run did not stop", %{
      scope: scope
    } do
      save!(scope, [
        explore_stage(%{
          "sequence" => [
            %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "explore-a-ticket"}]}}
          ]
        })
      ])

      work_item = take_in!(scope) |> end_run!(proposal_only())

      assert %WorkItem{stage_state: :at_gate, stage_round: 1} = work_item
      refute escalation(work_item)
      assert [%{verdict: :passed}] = Stages.runs(work_item)
    end

    test "another round after a run with no result reruns, and a proposal reaches Confirm", %{
      scope: scope
    } do
      work_item = take_in!(scope) |> end_run!(nil)
      assert %Escalation{cause: :run_stopped, points: [@no_verdict]} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :running}} =
               Stages.resolve_escalation(scope, work_item, :another_round, nil,
                 expect_stage: @explore
               )

      assert %DispatchRun{attempt: 2, round: 1} = newest_run(work_item)

      work_item = end_run!(work_item, proposal_only())

      assert work_item.stage_state == :at_gate
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())
      assert {:ok, %WorkItem{stage_id: @shape}} = WorkItems.confirm(scope, work_item, 2)
    end

    test "a rerun after a review comment with no verdict goes on: the take in has its proposal",
         %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())
      assert work_item.stage_state == :at_gate

      assert {:ok, %{}} = WorkItems.answer(scope, work_item, 1, "Also read the sale page.")
      assert %WorkItem{stage_state: :running} = reload(work_item)

      work_item = end_run!(reload(work_item), nil)

      assert work_item.stage_state == :at_gate
      refute escalation(work_item)
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())
    end

    test "open questions wait, ahead of a passed verdict", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(questions_result())

      assert [%{writer: :run}] = versions(work_item, "verdict")
      assert work_item.stage_state == :waiting_answers
      refute escalation(work_item)
    end

    test "open questions wait with no verdict too", %{scope: scope} do
      asks = &push_output!(&1, &2, questions_result())
      work_item = take_in!(scope) |> end_run!(asks)

      assert versions(work_item, "verdict") == []
      assert work_item.stage_state == :waiting_answers
      refute escalation(work_item)
    end

    test "a run that passed and then stopped: its exit comes before the verdict", %{
      scope: scope
    } do
      for {exit, n} <- Enum.with_index(@stopped_exits) do
        work_item = take_in!(scope) |> end_run!(verdict("passed"), exit)

        assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item

        assert %Escalation{cause: :run_stopped, points: [%{"text" => text}]} =
                 escalation(work_item)

        # The cause of each exit of `@stopped_exits`, in its order.
        causes = [
          "The stage ended without a result.",
          "The stage stopped: it was lost, because its machine stopped responding. " <>
            "Nothing in #{work_item.target_path} needs to change.",
          "The stage ended without a result."
        ]

        assert text == Enum.at(causes, n)
        assert %{verdict: nil, stopped: true} = hd(Stages.runs(work_item))
      end
    end

    test "a run with a proposal, passed and a failed exit has no verdict, also after Approve", %{
      scope: scope
    } do
      proposal_and_passed = fn run, registered ->
        proposal_only().(run, registered)
        verdict("passed").(run, registered)
      end

      work_item =
        take_in!(scope)
        |> end_run!(proposal_and_passed, %{exit_state: "failed", outcome_state: "failed"})

      assert %Escalation{cause: :run_stopped} = escalation(work_item)
      assert %{verdict: nil} = hd(Stages.runs(work_item))

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)

      assert %WorkItem{stage_id: @shape} = work_item
      assert %{verdict: nil} = hd(Stages.runs(work_item))
    end

    test "a confirmation is refused while the stage is escalated, and writes nothing", %{
      scope: scope
    } do
      outputs = [
        %{"type" => "proposal", "required" => true},
        %{"type" => "walkthrough", "required" => true}
      ]

      save!(scope, [explore_stage(%{"outputs" => outputs}), stage(@shape, "Shape", [])])
      work_item = take_in!(scope) |> end_run!(understood_result())
      run = newest_run(work_item)

      # The proposal waits, and the stage escalated: the walkthrough is missing.
      assert %Escalation{cause: :check_failed} = escalation(work_item)
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())

      assert {:error, :not_waiting} = WorkItems.confirm(scope, work_item, run.attempt)

      assert %WorkItem{stage_state: :escalated, stage_id: @explore} = reload(work_item)
      refute Repo.get_by(Confirmation, work_item_id: work_item.id)

      # Another round writes the walkthrough, and the stage reaches its gate.
      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @explore)

      work_item = end_run!(work_item, pushes(["walkthrough"], 1, "passed"))
      assert %WorkItem{stage_state: :at_gate, stage_id: @explore} = work_item
      run = newest_run(work_item)

      assert {:ok, %WorkItem{stage_id: @shape}} =
               WorkItems.confirm(scope, work_item, run.attempt)
    end

    test "Accept as it is at the last stage with a gate none closes the work item", %{
      scope: scope
    } do
      save!(scope, [explore_stage(%{"gate" => %{"kind" => "none"}})])

      work_item =
        take_in!(scope)
        |> end_run!(understood_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      assert %WorkItem{state: :closed, stage_id: @explore, stage_state: :done} =
               reload(work_item)
    end

    test "a verdict with another name counts as none: the run stops, with no verdict", %{
      scope: scope
    } do
      other = fn run, _registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            [
              %{
                filename: "verdict.json",
                content_type: "application/json",
                binary: Jason.encode!(%{"verdict" => "passed"})
              }
            ],
            name: "other",
            stage_id: run.stage_id
          )
      end

      work_item = take_in!(scope) |> end_run!(other)

      assert %Escalation{cause: :run_stopped, points: [@no_verdict]} = escalation(work_item)
      assert %{verdict: nil} = hd(Stages.runs(work_item))
    end

    test "another workflow's verdict file that cannot be read raises; readable, it counts", %{
      scope: scope
    } do
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "write"}])])
      work_item = take_in!(scope)
      run = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert work_item.stage_state == :at_gate

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :running, stage_entry: 0)

      [file] = hd(versions(work_item, "verdict")).files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      assert_raise Apiary.Stages.VerdictUnreadable, fn ->
        Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      end

      assert %WorkItem{stage_state: :running} = reload(work_item)
      refute escalation(work_item)

      File.rename!(path <> ".away", path)
      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      assert %WorkItem{stage_state: :at_gate} = reload(work_item)
      refute escalation(work_item)
    end

    test "Explore's escalate escalates, with its points, and a proposal with changes-requested goes on",
         %{
           scope: scope
         } do
      push = fn verdict ->
        fn run, registered ->
          proposal_only().(run, registered)
          points = if verdict == "escalate", do: [again("The ticket has no basket.")]
          verdict(verdict, points).(run, registered)
        end
      end

      escalated = take_in!(scope) |> end_run!(push.("escalate"))
      assert %Escalation{cause: :escalate} = escalation(escalated)

      gate = take_in!(scope) |> end_run!(push.("changes-requested"))
      assert gate.stage_state == :at_gate
      refute escalation(gate)
    end

    test "a test work item's run with no verdict goes on to the checks", %{scope: scope} do
      {:ok, work_item} = WorkItems.take_in_test(scope, "Hi! Where are you running?")
      work_item = end_run!(reload(work_item), nil)

      assert %WorkItem{test: true, stage_state: :escalated} = work_item
      assert %Escalation{cause: :check_failed} = escalation(work_item)
    end

    test "a verdict under another name is not the verdict of a run that did not stop", %{
      scope: scope
    } do
      {:ok, work_item} = WorkItems.take_in_test(scope, "Hi! Where are you running?")

      other = fn run, _registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            [
              %{
                filename: "verdict.json",
                content_type: "application/json",
                binary: Jason.encode!(%{"verdict" => "passed"})
              }
            ],
            name: "other",
            stage_id: run.stage_id
          )
      end

      work_item = end_run!(reload(work_item), other)

      assert %Escalation{cause: :check_failed} = escalation(work_item)
      assert %{verdict: nil} = hd(Stages.runs(work_item))
    end

    test "a test work item's run with no verdict reaches the gate with no required output", %{
      scope: scope
    } do
      save!(scope, [explore_stage(%{"outputs" => []})])
      {:ok, work_item} = WorkItems.take_in_test(scope, "Hi! Where are you running?")
      work_item = end_run!(reload(work_item), nil)

      assert %WorkItem{test: true, stage_state: :at_gate} = work_item
      refute escalation(work_item)
    end

    test "a workflow with no verdict, not the last entry, escalates; Accept starts the next", %{
      scope: scope
    } do
      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "write"}, %{"workflow" => "check"}])
      ])

      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "write"} = newest_run(work_item)
      work_item = end_run!(work_item, nil)

      assert work_item.stage_state == :escalated
      assert %Escalation{cause: :run_stopped, points: [@no_verdict]} = escalation(work_item)
      assert %DispatchRun{workflow: "write"} = newest_run(work_item)

      assert {:ok, %WorkItem{stage_state: :running, stage_entry: 1}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      assert %DispatchRun{workflow: "check"} = newest_run(work_item)

      # The last entry's run with no verdict, on a run after another round too.
      work_item = end_run!(reload(work_item), nil)
      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :running, stage_entry: 1}} =
               Stages.resolve_escalation(scope, work_item, :another_round, nil,
                 expect_stage: @explore
               )

      assert %DispatchRun{workflow: "check"} = newest_run(work_item)
      work_item = end_run!(reload(work_item), nil)
      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :at_gate, stage_entry: 2}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)
    end

    test "a workflow outside a loop goes on after passed and changes-requested", %{scope: scope} do
      save!(scope, [
        stage(@explore, "Explore", [
          %{"workflow" => "write"},
          %{"workflow" => "check"},
          %{"workflow" => "ship"}
        ])
      ])

      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item

      work_item = end_run!(work_item, verdict("changes-requested"))
      assert %WorkItem{stage_state: :running, stage_entry: 2} = work_item

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_state: :at_gate} = work_item
      refute escalation(work_item)
    end

    test "changes-requested with run_again points goes on as changes-requested does", %{
      scope: scope
    } do
      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "write"}, %{"workflow" => "check"}])
      ])

      points = [%{"text" => "The demo has no second card.", "action" => "run_again"}]
      work_item = take_in!(scope) |> end_run!(verdict("changes-requested", points))
      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item
      refute escalation(work_item)
    end

    test "in a loop, a run with no proposal and no verdict goes round to the limit", %{
      scope: scope
    } do
      save!(scope, [looped_explore()])

      work_item = take_in!(scope) |> end_run!(nil)
      assert %WorkItem{stage_state: :running, stage_round: 2} = work_item

      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_state: :running, stage_round: 3} = work_item
      refute escalation(work_item)

      work_item = end_run!(work_item, raising(nil))

      assert %Escalation{
               cause: :round_limit,
               round: 3,
               points: [
                 %{
                   "text" =>
                     "The agent used 3 of 3 review rounds, and 1 blocking finding is still open.",
                   "action" => "run_again",
                   "findings" => [
                     %{"severity" => "blocking", "text" => "f1: The total is wrong." <> _}
                   ]
                 }
               ]
             } = escalation(work_item)
    end

    test "an escalation with no stored points, at a round past the limit, shows the rounds alone",
         %{scope: scope} do
      save!(scope, [looped_explore()])

      work_item =
        take_in!(scope) |> end_run!(nil) |> end_run!(nil) |> end_run!(raising(nil))

      assert %Escalation{cause: :round_limit, round: 3} = escalation = escalation(work_item)

      # One kept before the stage runner stored points, whose round passed the limit.
      escalation |> Ecto.Changeset.change(points: [], round: 4) |> Repo.update!()

      assert [%{"text" => "The agent used 4 review rounds.", "action" => "run_again"}] =
               Stages.status(work_item).escalation.points

      escalation(work_item) |> Ecto.Changeset.change(round: 3) |> Repo.update!()

      assert [%{"text" => "The agent used 3 of 3 review rounds."}] =
               Stages.status(work_item).escalation.points
    end

    test "in a loop, a run that pushed a proposal leaves the loop at round 1", %{scope: scope} do
      save!(scope, [looped_explore()])

      work_item = take_in!(scope) |> end_run!(proposal_only())

      assert %WorkItem{stage_state: :at_gate, stage_round: 1} = work_item
      refute escalation(work_item)
      assert [%DispatchRun{round: 1}] = runs(work_item)
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())
    end

    test "in a loop, a proposal with changes-requested leaves the loop too", %{scope: scope} do
      save!(scope, [looped_explore()])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          proposal_only().(run, registered)
          verdict("changes-requested").(run, registered)
        end)

      assert %WorkItem{stage_state: :at_gate, stage_round: 1} = work_item
      refute escalation(work_item)
    end

    test "in a loop, passed with no proposal leaves the loop, and the failed check starts round 2",
         %{scope: scope} do
      save!(scope, [looped_explore()])

      work_item = take_in!(scope) |> end_run!(verdict("passed"))

      assert %WorkItem{stage_state: :running, stage_round: 2} = work_item
      refute escalation(work_item)

      # The run left the loop, so the stage checked its outputs: the missing proposal is
      # the failed check that started round 2. A run that stayed in the loop records none.
      assert [%{kind: :check, stage_id: @explore}] = Stages.notes(work_item)
    end

    test "in a loop, changes-requested with no proposal starts the next round", %{scope: scope} do
      save!(scope, [looped_explore()])

      work_item = take_in!(scope) |> end_run!(verdict("changes-requested"))

      assert %WorkItem{stage_state: :running, stage_round: 2} = work_item
      refute escalation(work_item)
    end

    test "a run that exited failed escalates run_stopped", %{scope: scope} do
      work_item = take_in!(scope)
      work_item = end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})

      assert work_item.stage_state == :escalated

      # With no proposal written, it reads as a run with no result.
      assert %Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" => "The stage ended without a result.",
                   "action" => "run_again"
                 }
               ]
             } = escalation(work_item)
    end

    test "a run that failed after it wrote a proposal escalates run_stopped with its version",
         %{scope: scope} do
      work_item = take_in!(scope)

      work_item =
        end_run!(work_item, understood_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert work_item.stage_state == :escalated

      assert %Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" => "Explore failed after it wrote proposal version 1.",
                   "action" => "run_again"
                 }
               ]
             } = escalation(work_item)

      # The proposal is the stage's output, so the member may accept it as it is.
      assert [%{type: "proposal", check: :passed}] = Stages.status(work_item).outputs

      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil,
                 expect_stage: reload(work_item).stage_id
               )
    end

    test "open questions come before a run that stopped", %{scope: scope} do
      work_item = take_in!(scope)

      work_item =
        end_run!(work_item, questions_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert work_item.stage_state == :waiting_answers
      refute escalation(work_item)
    end

    test "a run that pushed passed with an open question and then stopped has no verdict", %{
      scope: scope
    } do
      for exit <- @stopped_exits do
        work_item = take_in!(scope) |> end_run!(questions_result(), exit)

        assert work_item.stage_state == :waiting_answers
        assert [%{writer: :run}] = versions(work_item, "verdict")
        assert %{verdict: nil} = hd(Stages.runs(work_item))
      end

      # The same run that exited completed keeps its verdict.
      work_item = take_in!(scope) |> end_run!(questions_result())
      assert %{verdict: :passed} = hd(Stages.runs(work_item))
    end

    test "a run that pushed a proposal and no open question goes on to the gate", %{
      scope: scope
    } do
      work_item = take_in!(scope) |> end_run!(understood_result())
      assert work_item.stage_state == :at_gate
    end

    test "a lost run escalates run_stopped", %{scope: scope} do
      work_item = take_in!(scope)
      run = newest_run(work_item)
      run |> Ecto.Changeset.change(state: :ended, end_cause: :lost) |> Repo.update!()

      {:ok, told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      assert told == [{:work_item, work_item.workspace_id, work_item.public_id}]

      assert %Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" => "The stage stopped reporting.",
                   "action" => "run_again"
                 }
               ]
             } =
               escalation(work_item)
    end

    test "a run that writes and has no wall escalates run_stopped with its fix, for each kind of pool",
         %{scope: scope} do
      cause = "This stage writes, and the machine has no wall."

      for {pool, fix} <- [
            {Apiary.NodesFixtures.pool_fixture(scope),
             "Ask the admin of your machines to set a wall in forager.yaml, then run Explore again."},
            {Apiary.NodesFixtures.instance_pool_fixture(installed_as: "pool"), "Contact support."}
          ] do
        work_item =
          scope
          |> take_in!()
          |> end_run!(nil, %{
            state: "failed",
            exit_state: "failed",
            reason: "write_needs_wall",
            node_id: pool.id,
            outcome_state: nil,
            outcome_time: nil,
            outcome_received_at: nil,
            outcome_digest: nil
          })

        assert %Escalation{
                 cause: :run_stopped,
                 points: [%{"text" => ^cause, "action" => "run_again", "fix" => ^fix}]
               } = escalation(work_item)
      end
    end

    test "a run that reached its time limit escalates run_stopped with its attempt and stage, and no fix",
         %{scope: scope} do
      save!(scope, [stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)
      live_run!(work_item)

      work_item =
        end_run!(work_item, nil, %{
          state: "cancelled",
          exit_state: "cancelled",
          exit_code: 124,
          reason: "timeout",
          outcome_state: nil,
          outcome_time: nil,
          outcome_received_at: nil,
          outcome_digest: nil
        })

      assert work_item.stage_state == :escalated

      assert %Escalation{cause: :run_stopped, points: [point]} = escalation(work_item)

      assert point ==
               %{
                 "text" => "Attempt 2 reached its time limit, so Build has no result.",
                 "action" => "run_again"
               }
    end

    test "a run that pushed the verdict escalate escalates with its points, and nothing waits for Approve",
         %{scope: scope} do
      points = [
        %{
          "text" => "The ticket describes two baskets. Say which one to change.",
          "action" => "run_again"
        }
      ]

      work_item = scope |> answered_after_proposal!() |> end_run!(verdict("escalate", points))

      assert work_item.stage_state == :escalated
      assert %Escalation{cause: :escalate, round: 1, points: ^points} = escalation(work_item)

      assert %{state: :escalated, escalation: %{cause: :escalate, points: ^points}, gaps: nil} =
               Stages.status(work_item)

      # Proposal version 1 of the first run stays, and waits for no confirmation.
      assert [%{number: 1}] = versions(work_item, "proposal")
      assert %DispatchRun{attempt: 2, result_outcome: :none} = newest_run(work_item)
      assert %{status: :no_result} = Explore.current(work_item, DateTime.utc_now())
      refute Stages.status(work_item, scope).gate.approvable?
      assert WorkItems.confirm(scope, work_item, 2) == {:error, :not_waiting}
      assert [%{attempt: 2, verdict: :failed} | _] = Stages.runs(work_item)
    end

    test "a run with no verdict, or a verdict other than escalate, keeps the proposal's Approve",
         %{scope: scope} do
      for pushed <- [nil, verdict("passed"), verdict("changes-requested")] do
        work_item = scope |> answered_after_proposal!() |> end_run!(pushed)

        assert work_item.stage_state == :at_gate
        refute escalation(work_item)
        assert %DispatchRun{attempt: 2, result_outcome: :proposal} = newest_run(work_item)
        assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())
        assert Stages.status(work_item, scope).gate.approvable?
      end
    end

    test "open questions with escalate wait for answers and keep the escalation with its points",
         %{scope: scope} do
      points = [
        %{
          "text" => "The ticket describes two baskets.",
          "action" => "answer",
          "question" => "q1"
        },
        %{"text" => "The ticket links no sale page.", "action" => "run_again"}
      ]

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result(["Which basket?"]))
          verdict("escalate", points).(run, registered)
        end)

      # Open questions come first: the stage waits for answers, with the escalation open.
      assert work_item.stage_state == :waiting_answers
      assert %DispatchRun{result_outcome: :questions} = newest_run(work_item)

      assert %Escalation{cause: :escalate, round: 1, points: ^points, resolved_at: nil} =
               escalation(work_item)

      assert %{
               state: :waiting_answers,
               escalation: %{cause: :escalate, points: ^points},
               gaps: nil
             } =
               Stages.status(work_item, scope)

      # The answers run the next round and resolve the escalation as another round.
      {:ok, _work_item} = WorkItems.answer(scope, work_item, 1, %{"1" => "The small one."})

      assert %WorkItem{stage_state: :running} = reload(work_item)
      assert %DispatchRun{attempt: 2, state: :waiting} = newest_run(work_item)
      refute escalation(work_item)

      assert [%Escalation{resolution: :another_round, resolved_at: %DateTime{}}] =
               Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id)
    end

    test "an answer point whose question the run withdrew after its verdict asks for another round",
         %{scope: scope} do
      points = [
        %{
          "text" => "The ticket describes two baskets.",
          "action" => "answer",
          "question" => "q1"
        },
        %{"text" => "The ticket links no sale page.", "action" => "run_again"}
      ]

      # The run asks q1, gives its verdict with a point about q1, then withdraws q1.
      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result(["Which basket?"]))
          verdict("escalate", points).(run, registered)

          work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))
          {_version, document} = Apiary.Explore.Questions.newest(work_item)

          withdrawn =
            update_in(document["questions"], fn questions ->
              for question <- questions, do: %{question | "state" => "withdrawn"}
            end)

          {:ok, _version} =
            Stages.Artifacts.push_json({:run, run}, work_item, "questions", withdrawn,
              stage_id: run.stage_id
            )
        end)

      # No question is open, so the stage escalates; the point keeps its sentence and asks
      # for another round, and no point is dropped.
      assert work_item.stage_state == :escalated

      assert %Escalation{cause: :escalate, points: stored} = escalation(work_item)

      assert stored == [
               %{"text" => "The ticket describes two baskets.", "action" => "run_again"},
               %{"text" => "The ticket links no sale page.", "action" => "run_again"}
             ]
    end

    test "while answers wait, an open escalation's other actions are refused", %{scope: scope} do
      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result(["Which basket?"]))

          verdict("escalate", [
            %{"text" => "The ticket links no sale page.", "action" => "run_again"}
          ]).(run, registered)
        end)

      assert work_item.stage_state == :waiting_answers
      assert %Escalation{cause: :escalate} = escalation(work_item)

      for resolution <- [:accept, :another_round, {:move_back, @explore}, :close] do
        assert Stages.resolve_escalation(scope, work_item, resolution, nil,
                 expect_stage: work_item.stage_id
               ) == {:error, :not_escalated}
      end

      # Nothing changed: the stage still waits, with the escalation open.
      assert %WorkItem{stage_state: :waiting_answers, state: state} = reload(work_item)
      assert state != :closed
      assert %Escalation{resolved_at: nil} = escalation(work_item)
    end

    test "after an escalate, another round with no verdict keeps the proposal's Approve",
         %{scope: scope} do
      points = [%{"text" => "The ticket describes two baskets.", "action" => "run_again"}]

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          verdict("escalate", points).(run, registered)
        end)

      assert %Escalation{cause: :escalate, points: ^points} = escalation(work_item)

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil,
          expect_stage: work_item.stage_id
        )

      work_item = end_run!(reload(work_item), nil)

      assert work_item.stage_state == :at_gate
      refute escalation(work_item)

      assert [%Escalation{resolution: :another_round}] =
               Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id)

      assert %DispatchRun{attempt: 2, result_outcome: :proposal} = newest_run(work_item)
      assert %{status: :confirm} = Explore.current(work_item, DateTime.utc_now())
      assert Stages.status(work_item, scope).gate.approvable?
    end

    test "a run that pushed escalate, then passed, keeps the proposal's Approve", %{
      scope: scope
    } do
      work_item =
        scope
        |> answered_after_proposal!()
        |> end_run!(fn run, registered ->
          verdict("escalate", [%{"text" => "The ticket is unclear.", "action" => "run_again"}]).(
            run,
            registered
          )

          verdict("passed").(run, registered)
        end)

      assert work_item.stage_state == :at_gate
      refute escalation(work_item)
      assert %DispatchRun{attempt: 2, result_outcome: :proposal} = newest_run(work_item)
    end

    test "a run that pushed a proposal and escalate, then exited failed, escalates escalate",
         %{scope: scope} do
      points = [
        %{
          "text" => "The ticket describes two baskets. Say which one to change.",
          "action" => "run_again"
        }
      ]

      work_item =
        scope
        |> answered_after_proposal!()
        |> end_run!(
          fn run, registered ->
            push_result!(run, registered, understood_result(%{"message" => "Version 2."}))
            verdict("escalate", points).(run, registered)
          end,
          %{exit_state: "failed", outcome_state: "failed"}
        )

      assert [%{number: 2}, %{number: 1}] = versions(work_item, "proposal")
      assert work_item.stage_state == :escalated
      assert %Escalation{cause: :escalate, points: ^points} = escalation(work_item)
      assert %DispatchRun{attempt: 2, result_outcome: :none} = newest_run(work_item)
    end

    test "a lost run that pushed escalate escalates run_stopped", %{scope: scope} do
      work_item = take_in!(scope)
      run = newest_run(work_item)
      registered = %Apiary.Runs.Run{}

      verdict("escalate", [%{"text" => "The ticket is unclear.", "action" => "run_again"}]).(
        run,
        registered
      )

      run |> Ecto.Changeset.change(state: :ended, end_cause: :lost) |> Repo.update!()

      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)

      assert %Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" => "The stage stopped reporting.",
                   "action" => "run_again"
                 }
               ]
             } = escalation(work_item)
    end

    test "an end whose verdict the store cannot read raises and changes nothing",
         %{scope: scope} do
      # A point no other test writes, so no other test stores the same file.
      points = [again("Which basket #{System.unique_integer([:positive])}?")]
      work_item = take_in!(scope) |> end_run!(verdict("escalate", points))
      run = newest_run(work_item)
      assert %Escalation{cause: :escalate} = escalation(work_item)

      # The end again, as the stage runner reads it, with the verdict's file away.
      Repo.delete_all(from e in Escalation, where: e.work_item_id == ^work_item.id)

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :running)

      [file] = Stages.Artifacts.newest_of_run(run, "verdict", "main").files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      assert Stages.reported_verdict(run) == {:error, :store_unavailable}
      assert Apiary.Explore.Outcome.at_end(run) == nil

      assert_raise Apiary.Stages.VerdictUnreadable, fn ->
        Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      end

      assert %WorkItem{stage_state: :running} = reload(work_item)
      refute escalation(work_item)

      # Readable again, the end escalates.
      File.rename!(path <> ".away", path)
      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      assert %Escalation{cause: :escalate, points: ^points} = escalation(work_item)
    end

    test "an end whose newest questions cannot be read raises and changes nothing, lost or not",
         %{scope: scope} do
      # A question no other test asks, so no other test stores the same file.
      text = "Which basket #{System.unique_integer([:positive])}?"
      work_item = take_in!(scope)
      run = newest_run(work_item)

      # Questions pushed, then the run's end stored with what it gave, `questions`, as a
      # settle that read them writes it; then the file cannot be read.
      work_item = end_run!(work_item, questions_result([text]))
      assert work_item.stage_state == :waiting_answers

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :running)

      {version, _document} = Apiary.Explore.Questions.newest(work_item)
      [file] = version.files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      for cause <- [:run_ended, :lost] do
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [end_cause: cause, result_outcome: :questions]
        )

        assert_raise Apiary.Stages.QuestionsUnreadable, fn ->
          Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
        end

        assert %WorkItem{stage_state: :running} = reload(work_item)
        refute escalation(work_item)
      end

      # Readable again, the end is read as it is: the questions wait for answers.
      File.rename!(path <> ".away", path)
      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      assert %WorkItem{stage_state: :waiting_answers} = reload(work_item)
      refute escalation(work_item)
    end

    test "a claim's end with unreadable questions is left, then read by the stage sweep",
         %{scope: scope} do
      text = "Which basket #{System.unique_integer([:positive])}?"
      work_item = take_in!(scope)
      run = newest_run(work_item)

      # The run pushed its questions while it was live; then a claim ended it before it
      # started, as the claim's end stores it, and the questions file cannot be read.
      work_item =
        end_run!(work_item, fn run, registered ->
          push_result!(run, registered, questions_result([text]))
        end)

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :running)

      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
        set: [end_cause: :key_gone, result_outcome: :error]
      )

      {version, _document} = Apiary.Explore.Questions.newest(work_item)
      [file] = version.files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      # The claim's act is left, with one warning: the end stays stored.
      {told, log} = ExUnit.CaptureLog.with_log(fn -> Stages.claim_ended([run.id]) end)
      assert told == []
      assert log =~ "stage end left for later, newest questions unreadable dispatch_run=#{run.id}"
      assert %WorkItem{stage_state: :running} = reload(work_item)
      assert %DispatchRun{state: :ended, end_cause: :key_gone} = Repo.get!(DispatchRun, run.id)

      # The stage sweep reads it at each tick until the file can be read, with one line
      # an hour.
      {{[], nil}, log} =
        ExUnit.CaptureLog.with_log(fn -> Stages.sweep(DateTime.utc_now(), nil) end)

      assert log =~
               "stage end failed dispatch_run=#{run.id} error=Apiary.Stages.QuestionsUnreadable"

      {{[], nil}, log} =
        ExUnit.CaptureLog.with_log(fn -> Stages.sweep(DateTime.utc_now(), nil) end)

      refute log =~ "dispatch_run=#{run.id}"
      assert %WorkItem{stage_state: :running} = reload(work_item)

      File.rename!(path <> ".away", path)
      assert {[_], nil} = Stages.sweep(DateTime.utc_now(), nil)
      assert %WorkItem{stage_state: :waiting_answers} = reload(work_item)
      assert Apiary.Runs.StuckLog.lines() == %{}

      # An end the stage acted on is not read again.
      assert Stages.sweep(DateTime.utc_now(), nil) == {[], nil}
    end

    test "the stage sweep writes the text a claim writes for a gateway with no secrets",
         %{scope: scope} do
      gateway = Apiary.NodesFixtures.gateway_fixture(scope)
      Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway, %{allow_secrets: false})

      pool =
        Apiary.NodesFixtures.pool_fixture(scope, %{gateway_choice: :named, gateway_id: gateway.id})

      %{access_key: pool_key} = Apiary.AccessKeysFixtures.browser_key_fixture(scope, pool)
      {:ok, through, keys} = Apiary.Dispatches.Handover.gateway(pool)

      # Two runs a claim through the pool ended `secrets_not_allowed`.
      [by_claim, by_sweep] =
        for _n <- 1..2 do
          work_item = take_in!(scope)
          run = newest_run(work_item)
          now = DateTime.utc_now()

          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [state: :ended, end_cause: :secrets_not_allowed, result_outcome: :error]
          )

          %Apiary.Dispatches.Dispatch{
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id
          }
          |> Apiary.Dispatches.Dispatch.claim_changeset(%{
            dispatch_run_id: run.id,
            pool_id: pool.id,
            access_key_id: pool_key.id,
            claimed_at: now,
            lease_until: Apiary.Dispatches.lease_until(now)
          })
          |> Apiary.PublicId.Insert.insert!()

          work_item
        end

      # The sweep reads again the context the claim passes, for each run, and none for a
      # run with no dispatch.
      for work_item <- [by_claim, by_sweep] do
        assert Stages.claim_context(newest_run(work_item).id) == %{gateway: through, keys: keys}
      end

      assert Stages.claim_context(newest_run(take_in!(scope)).id) == %{}

      # The claim's act, with what the claim knew; the sweep's, with what it reads again.
      assert [_] = Stages.claim_ended([newest_run(by_claim).id], %{gateway: through, keys: keys})
      assert {[_], nil} = Stages.sweep(DateTime.utc_now(), nil)

      # The same text and fix: who adds a key that allows stored secrets, and where.
      for work_item <- [by_claim, by_sweep] do
        assert %Escalation{cause: :run_stopped, points: [%{"text" => text, "fix" => fix}]} =
                 escalation(work_item)

        assert text ==
                 "The stage did not start, because gateway #{gateway.name} is not allowed to receive the secrets of this stage."

        assert fix ==
                 "Owners and admins of #{scope.workspace.name} add an access key for #{gateway.name} with stored secrets allowed, on Machines › #{gateway.name} › Access key."
      end
    end

    test "the stage sweep writes that a gateway's key changed after the claim",
         %{scope: scope} do
      gateway = Apiary.NodesFixtures.gateway_fixture(scope)

      %{access_key: key} =
        Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway, %{allow_secrets: false})

      pool =
        Apiary.NodesFixtures.pool_fixture(scope, %{gateway_choice: :named, gateway_id: gateway.id})

      %{access_key: pool_key} = Apiary.AccessKeysFixtures.browser_key_fixture(scope, pool)

      # A claim through the pool ended the run `secrets_not_allowed`.
      work_item = take_in!(scope)
      run = newest_run(work_item)
      now = DateTime.utc_now()

      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
        set: [state: :ended, end_cause: :secrets_not_allowed, result_outcome: :error]
      )

      %Apiary.Dispatches.Dispatch{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id
      }
      |> Apiary.Dispatches.Dispatch.claim_changeset(%{
        dispatch_run_id: run.id,
        pool_id: pool.id,
        access_key_id: pool_key.id,
        claimed_at: now,
        lease_until: Apiary.Dispatches.lease_until(now)
      })
      |> Apiary.PublicId.Insert.insert!()

      # Before the sweep acts on the end, the gateway's key is replaced by one that allows
      # stored secrets.
      Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, gateway, %{allow_secrets: true})
      assert {:ok, _revoked} = Apiary.AccessKeys.revoke_access_key(scope, key)

      assert {[_], nil} = Stages.sweep(DateTime.utc_now(), nil)

      assert %Escalation{cause: :run_stopped, points: [%{"text" => text, "fix" => fix}]} =
               escalation(work_item)

      assert text ==
               "The stage did not start, because the access key of gateway #{gateway.name} changed after Explore started."

      assert fix == "Run Explore again. It then uses the current access key of #{gateway.name}."
    end

    test "the stage sweep reads after where the sweep before stopped", %{scope: scope} do
      # Two runs ended by a claim whose stage did not act.
      [first, second] =
        for _n <- 1..2 do
          work_item = take_in!(scope)
          run = newest_run(work_item)

          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [state: :ended, end_cause: :key_gone, result_outcome: :error]
          )

          run
        end
        |> Enum.sort_by(& &1.id)

      assert {[_], next} = Stages.sweep(DateTime.utc_now(), nil, 1)
      assert next == first.id
      assert {[_], next} = Stages.sweep(DateTime.utc_now(), first.id, 1)
      assert next == second.id
      assert Stages.sweep(DateTime.utc_now(), second.id, 1) == {[], nil}

      for run <- [first, second] do
        assert %Escalation{cause: :run_stopped} =
                 escalation(Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)))
      end
    end

    test "the stage sweep skips the ends the runner does not act on", %{scope: scope} do
      ended! = fn changes ->
        work_item = take_in!(scope)
        run = newest_run(work_item)

        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [state: :ended] ++ changes
        )

        {work_item, run}
      end

      # An end the runner ignores, one of each.
      ignored =
        for cause <- [:closed, :undone, :released, :superseded],
            do: ended!.(end_cause: cause, result_outcome: nil)

      # An exit with no outcome yet, which Settle stores first.
      unsettled = ended!.(end_cause: :run_ended, result_outcome: nil)

      # An older attempt: a newer one is queued.
      {older, run} = ended!.(end_cause: :key_gone, result_outcome: :error)

      %DispatchRun{}
      |> Ecto.Changeset.change(
        run
        |> Map.take(
          DispatchRun.__schema__(:fields) -- [:id, :public_id, :inserted_at, :updated_at]
        )
        |> Map.merge(%{
          attempt: run.attempt + 1,
          run_id: Ecto.UUID.generate(),
          state: :waiting,
          end_cause: nil,
          result_outcome: nil
        })
      )
      |> Apiary.PublicId.Insert.insert!()

      # A stage that is not running.
      {waiting, _run} = ended!.(end_cause: :key_gone, result_outcome: :error)

      Apiary.StagesFixtures.place_row!(waiting.id, stage_state: :waiting_answers)

      skipped = Enum.map(ignored ++ [unsettled, {older, run}], &elem(&1, 0)) ++ [waiting]
      before = Enum.map(skipped, &reload/1)

      assert Stages.sweep(DateTime.utc_now(), nil) == {[], nil}
      assert Enum.map(skipped, &reload/1) == before
      assert Enum.all?(skipped, &is_nil(escalation(&1)))
    end

    test "the stage sweep finds nothing with the workflow model off", %{scope: scope} do
      work_item = take_in!(scope)
      run = newest_run(work_item)

      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
        set: [state: :ended, end_cause: :key_gone, result_outcome: :error]
      )

      workflow_model(false)
      assert Stages.sweep(DateTime.utc_now(), nil) == {[], nil}
      assert %WorkItem{stage_state: :running} = reload(work_item)
    end

    test "with the workflow model back on, the stage sweep acts on one batch per call",
         %{scope: scope} do
      # Two ends while the workflow model was off: the sweep acts on neither.
      [first, second] =
        for(_n <- 1..2, do: newest_run(take_in!(scope))) |> Enum.sort_by(& &1.id)

      workflow_model(false)

      Repo.update_all(from(d in DispatchRun, where: d.id in ^[first.id, second.id]),
        set: [state: :ended, end_cause: :key_gone, result_outcome: :error]
      )

      running? = fn run ->
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)).stage_state == :running
      end

      assert Stages.sweep(DateTime.utc_now(), nil, 1) == {[], nil}
      assert {running?.(first), running?.(second)} == {true, true}

      # Back on: a batch of one acts on the first alone, and the next call on the second.
      workflow_model(true)

      assert {[_], next} = Stages.sweep(DateTime.utc_now(), nil, 1)
      assert next == first.id
      assert {running?.(first), running?.(second)} == {false, true}

      assert {[_], _next} = Stages.sweep(DateTime.utc_now(), next, 1)
      assert {running?.(first), running?.(second)} == {false, false}
    end

    test "a tick of the lost-run check keeps where the stage sweep stopped", %{scope: scope} do
      [first, second] =
        for _n <- 1..2 do
          work_item = take_in!(scope)
          run = newest_run(work_item)

          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [state: :ended, end_cause: :key_gone, result_outcome: :error]
          )

          run
        end
        |> Enum.sort_by(& &1.id)

      # The tick reads after the stage cursor it was given: the second alone, and fewer
      # than a batch, so the next tick starts from the first id again.
      state = %{interval: :timer.hours(1), cursors: %{stage: first.id}}

      assert {:noreply, %{cursors: %{stage: nil}}} =
               Apiary.Runs.Liveness.handle_info(:tick, state)

      assert %WorkItem{stage_state: :running} =
               Apiary.Stages.at_row(Repo.get!(WorkItem, first.work_item_id))

      assert %Escalation{} =
               escalation(Apiary.Stages.at_row(Repo.get!(WorkItem, second.work_item_id)))
    end

    test "a run queued before its work item was placed counts for the stage it is in", %{
      scope: scope
    } do
      work_item = take_in!(scope)

      newest_run(work_item)
      |> Ecto.Changeset.change(
        stage_id: nil,
        round: nil,
        stage_entry: nil,
        loop_entry: nil,
        workflow: nil,
        machine_type: nil,
        process_version_id: nil
      )
      |> Repo.update!()

      assert %WorkItem{stage_state: :waiting_answers} = end_run!(work_item, questions_result())
    end

    test "a run's end is read once: a second settle changes nothing", %{scope: scope} do
      work_item = take_in!(scope)
      work_item = end_run!(work_item, understood_result())
      run = newest_run(work_item)

      assert Settle.settle(run.id) == []
      assert {:ok, []} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)
      assert length(versions(work_item, "proposal")) == 1
    end

    test "a stage's missing required output escalates check_failed with no loop", %{scope: scope} do
      save!(scope, [
        stage(@explore, "Explore", [%{"workflow" => "explore-a-ticket"}], %{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "mockup", "required" => true},
            %{
              "type" => "submission",
              "required" => true,
              "check" => %{"reported" => "checks-passed"}
            }
          ]
        })
      ])

      work_item = take_in!(scope)
      assert %DispatchRun{loop_entry: nil, of: 3} = newest_run(work_item)
      work_item = end_run!(work_item, understood_result())

      points = [stored_no("mockup", "Explore")]
      assert %Escalation{cause: :check_failed, points: ^points} = escalation(work_item)

      assert [%{check: :passed}, %{check: :missing}, %{check: :not_checked}] =
               Stages.status(work_item).outputs
    end
  end

  describe "a workspace's stack" do
    defp no_stack!(scope) do
      id = scope.workspace.id

      {1, _rows} =
        Repo.update_all(from(w in Workspace, where: w.id == ^id), set: [qory_stack: nil])

      %{scope | workspace: Repo.reload!(scope.workspace)}
    end

    test "a stage waits for a workflow the stack lists no longer: core lists none", %{
      scope: scope
    } do
      scope = no_stack!(scope)
      :ok = Processes.record_declared(scope.workspace, [])

      work_item = take_in!(scope)

      assert work_item.stage_state == :waiting_workflow
      assert runs(work_item) == []

      assert %{waiting_workflow: "explore-a-ticket", gaps: gaps} = Stages.status(work_item)
      assert gaps == Stages.not_in_qory("Explore", "explore-a-ticket")
    end

    test "a stage starts on a workflow the stack lists, whatever the snapshot", %{scope: scope} do
      :ok = Processes.record_declared(scope.workspace, [])

      assert %WorkItem{stage_state: :running} = take_in!(scope)
    end

    test "a stage waits for its unlisted workflow, not for one the stack lists", %{scope: scope} do
      save!(scope, [
        stage(@explore, "Explore", [
          %{"workflow" => "explore-a-ticket"},
          %{"workflow" => "zeta"}
        ])
      ])

      :ok = Processes.record_declared(scope.workspace, [])
      work_item = take_in!(scope)

      assert work_item.stage_state == :waiting_workflow
      assert %{waiting_workflow: "zeta"} = Stages.status(work_item)
    end
  end

  describe "run_workflow/1" do
    test "is the workflow of a stage's run, Explore's among them" do
      assert Stages.run_workflow(%DispatchRun{stage_id: @explore, workflow: "explore-a-ticket"}) ==
               "explore-a-ticket"

      assert Stages.run_workflow(%DispatchRun{stage_id: @explore, workflow: "review"}) == "review"
      assert Stages.run_workflow(%DispatchRun{stage_id: nil, workflow: "review"}) == nil
      assert Stages.run_workflow(%DispatchRun{stage_id: @explore, workflow: nil}) == nil
    end
  end

  describe "failed checks in a loop" do
    test "start the next round with their gaps, which status, notes and the escalation show",
         %{scope: scope} do
      save!(scope, [
        passed_explore(),
        stage(
          @build,
          "Build",
          [%{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "capture-demo"}]}}],
          %{"outputs" => [%{"type" => "mockup", "required" => true}]}
        )
      ])

      gaps = "Build wrote no mockup."
      work_item = take_in!(scope) |> end_run!(verdict("passed"))

      assert %WorkItem{stage_state: :running, stage_round: 2} = work_item
      assert %DispatchRun{round: 2} = newest_run(work_item)
      assert %{gaps: ^gaps, escalation: nil} = Stages.status(work_item)

      assert [%{id: nil, kind: :check, stage_id: @build, user_id: nil, note: ^gaps}] =
               Stages.notes(work_item)

      work_item = work_item |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))

      # At the limit, the escalation has the point of the rounds that ran and one for each
      # failed check, and status shows the points instead of the gaps.
      points = [
        %{"text" => "The agent used 3 of 3 review rounds.", "action" => "run_again"},
        stored_no("mockup", "Build")
      ]

      assert %Escalation{cause: :round_limit, points: ^points} = escalation(work_item)
      assert %{gaps: nil, escalation: %{points: ^points}} = Stages.status(work_item)
      assert [%{kind: :check}, %{kind: :check}] = Stages.notes(work_item)
    end

    test "at the round limit, a verdict's points with no open blocking finding stop nothing",
         %{scope: scope} do
      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [
          %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "capture-demo"}]}}
        ])
      ])

      fix = "Move the work item back to Shape and agree the API first."
      point = Map.put(again("The plan and the code use two APIs."), "fix", fix)
      work_item = take_in!(scope) |> end_run!(verdict("changes-requested", [point]))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      assert escalation(work_item) == nil
    end

    test "a workflow's report reads the questions named main alone", %{scope: scope} do
      save!(scope, [
        passed_explore(),
        stage(
          @build,
          "Build",
          [%{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "capture-demo"}]}}],
          %{"outputs" => [%{"type" => "mockup", "required" => true}]}
        )
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          verdict("passed").(run, registered)
          Apiary.WorkItemsFixtures.push_result!(run, registered, questions_result())

          # Questions under another name, as a version stored before the name was checked.
          {1, _rows} =
            Repo.update_all(
              from(a in Apiary.Artifacts.Artifact,
                where: a.work_item_id == ^run.work_item_id and a.type == "questions"
              ),
              set: [name: "other"]
            )
        end)

      assert %WorkItem{stage_state: :running, stage_round: 2} = work_item
    end
  end

  describe "the end of a run of a workflow other than Explore" do
    test "the verdict escalate escalates with its points", %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]
      work_item = take_in!(scope) |> end_run!(verdict("escalate", points))

      assert work_item.stage_state == :escalated
      assert %Escalation{cause: :escalate, round: 1, points: ^points} = escalation(work_item)
      assert %DispatchRun{explore: false, result_outcome: :none} = newest_run(work_item)
    end

    # Not an end by the exit, whose end, settle and stage share one transaction
    # (`Apiary.Dispatches.SettleTest`): an exit stored with no outcome (`end_run!/3`), as
    # Settle leaves one it cannot settle yet, then its settle.
    test "an exit stored with no outcome: an unreadable verdict raises, the sweep settles it",
         %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      # A point no other test writes, so no other test stores the same file.
      points = [again("The demo skips step #{System.unique_integer([:positive])}.")]
      work_item = take_in!(scope)
      run = newest_run(work_item)
      paths = self()

      # The run pushes escalate, and its file is gone from the store at the exit.
      unreadable = fn run, registered ->
        verdict("escalate", points).(run, registered)
        [file] = Stages.Artifacts.newest_of_run(run, "verdict", "main").files
        {:ok, path} = Artifacts.open_file(file)
        File.rename!(path, path <> ".away")
        send(paths, {:path, path})
      end

      assert_raise Apiary.Stages.VerdictUnreadable, fn -> end_run!(work_item, unreadable) end

      assert_received {:path, path}
      on_exit(fn -> File.rename(path <> ".away", path) end)

      # The settle rolled back: the end has no outcome, and the stage has not moved.
      assert %DispatchRun{state: :ended, result_outcome: nil} = Repo.get!(DispatchRun, run.id)
      assert %WorkItem{stage_state: :running} = reload(work_item)
      refute escalation(work_item)

      File.rename!(path <> ".away", path)
      Settle.sweep(DateTime.utc_now())

      assert %WorkItem{stage_state: :escalated} = reload(work_item)
      assert %Escalation{cause: :escalate, points: ^points} = escalation(work_item)
    end

    test "open questions with escalate wait for answers and keep the escalation", %{
      scope: scope
    } do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result(["Which basket?"]))
          verdict("escalate", points).(run, registered)
        end)

      assert work_item.stage_state == :waiting_answers
      assert %Escalation{cause: :escalate, points: ^points} = escalation(work_item)
      assert %{escalation: %{points: ^points}} = Stages.status(work_item)

      # The next round resolves it as another round.
      {:ok, _run} = Repo.transact(fn -> Stages.next_run(work_item.id, work_item.take_in) end)
      assert %WorkItem{stage_state: :running} = reload(work_item)
      refute escalation(work_item)

      assert %Escalation{resolution: :another_round} =
               Repo.get_by(Escalation, work_item_id: work_item.id)
    end

    test "with a verdict alone, waits for a question an earlier run of the take in left open",
         %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope) |> end_run!(questions_result(["Which basket?"]))
      assert work_item.stage_state == :waiting_answers

      # The next run of the take in starts while the question is open.
      {:ok, _run} = Repo.transact(fn -> Stages.next_run(work_item.id, work_item.take_in) end)
      assert %WorkItem{stage_state: :running} = reload(work_item)
      assert [%DispatchRun{take_in: 1}, %DispatchRun{take_in: 1}] = runs(work_item)

      work_item = end_run!(work_item, verdict("passed"))

      assert work_item.stage_state == :waiting_answers
      assert escalation(work_item) == nil
    end

    test "with a verdict, does not wait for a question an earlier take in left open", %{
      scope: scope
    } do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(questions_result(["Which basket?"]))
      assert work_item.stage_state == :waiting_answers

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      assert %WorkItem{take_in: 2} = work_item = reload(work_item)

      # The run of take in 2 pushes `passed` and a version of the questions that keeps
      # take in 1's question open.
      work_item =
        end_run!(work_item, fn run, registered ->
          verdict("passed").(run, registered)
          {_version, document} = Apiary.Explore.Questions.newest(reload(work_item))

          {:ok, _version} =
            Artifacts.push(
              {:run, run},
              reload(work_item),
              "questions",
              [Apiary.Explore.Questions.file(document)],
              name: "main",
              stage_id: run.stage_id
            )
        end)

      assert %DispatchRun{take_in: 2} = run = newest_run(work_item)
      pushed = Enum.find(versions(work_item, "questions"), &(&1.run_id == run.id))

      assert %{"questions" => [%{"id" => "q1", "state" => "open"}]} =
               Stages.Artifacts.read_json(pushed)

      assert work_item.stage_state == :at_gate
    end

    test "a verdict counts only from a run that did not stop: one that stopped escalates", %{
      scope: scope
    } do
      sequence = [%{"workflow" => "capture-demo"}, %{"workflow" => "verify-a-ticket"}]
      save!(scope, [passed_explore(), stage(@build, "Build", sequence)])

      for value <- ["passed", "changes-requested"], exit <- @stopped_exits do
        work_item = take_in!(scope) |> end_run!(verdict(value), exit)

        assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 0} = work_item
        assert %Escalation{cause: :run_stopped, points: points} = escalation(work_item)
        assert points == stopped_points(work_item, exit)
        assert [%DispatchRun{workflow: "capture-demo"}] = runs(work_item)
        assert %{verdict: nil} = hd(Stages.runs(work_item))
      end

      # The same verdict from a run that exited completed moves the stage on.
      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      refute escalation(work_item)
    end

    test "a run that pushed a verdict and then stopped escalates with why it stopped", %{
      scope: scope
    } do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])

      # Its machine stopped responding.
      work_item = take_in!(scope) |> end_run!(verdict("passed"), Enum.at(@stopped_exits, 1))
      target = work_item.target_path
      assert is_binary(target)

      lost = %{
        "text" =>
          "The stage stopped: it was lost, because its machine stopped responding. Nothing in #{target} needs to change.",
        "action" => "run_again"
      }

      assert %Escalation{cause: :run_stopped, points: [^lost]} = escalation(work_item)
      assert %{escalation: %{points: [^lost], no_verdict: true}} = Stages.status(work_item)

      # qory closed it with an end code of its push, whose fix is the workspace's.
      pushed = %{
        state: "failed",
        exit_state: "failed",
        exit_reason: "push_head_changed",
        outcome_state: "failed"
      }

      work_item = take_in!(scope) |> end_run!(verdict("changes-requested"), pushed)

      head_changed = %{
        "text" =>
          "The branch of this work item in #{work_item.target_path} has commits that " <>
            "Qory Apiary has no record of, so nothing was pushed.",
        "action" => "run_again",
        "fix" => "Set the branch back to the commit that the push step shows."
      }

      assert %Escalation{cause: :run_stopped, points: [^head_changed]} = escalation(work_item)
      assert %{escalation: %{points: [^head_changed]}} = Stages.status(work_item)

      # A run with no cause ended without a result: it stopped before its verdict.
      work_item = take_in!(scope) |> end_run!(verdict("passed"), hd(@stopped_exits))
      assert %Escalation{cause: :run_stopped, points: [@no_verdict]} = escalation(work_item)
      assert %{escalation: %{points: [@no_verdict]}} = Stages.status(work_item)
    end

    test "a run that pushed escalate and then failed its push escalates with its points and why it stopped",
         %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]

      pushed = %{
        state: "failed",
        exit_state: "failed",
        exit_reason: "push_head_changed",
        outcome_state: "failed"
      }

      work_item = take_in!(scope) |> end_run!(verdict("escalate", points), pushed)

      head_changed = %{
        "text" =>
          "The branch of this work item in #{work_item.target_path} has commits that " <>
            "Qory Apiary has no record of, so nothing was pushed.",
        "action" => "run_again",
        "fix" => "Set the branch back to the commit that the push step shows."
      }

      shown = points ++ [head_changed]
      assert %Escalation{cause: :escalate, points: ^shown} = escalation(work_item)
      assert %{escalation: %{points: ^shown}} = Stages.status(work_item)
    end

    test "an escalation with no stored points for a run that pushed a verdict and then stopped shows why it stopped",
         %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])

      # Its machine stopped responding after it pushed passed: the run ended by its exit.
      work_item = take_in!(scope) |> end_run!(verdict("passed"), Enum.at(@stopped_exits, 1))
      assert %Escalation{cause: :run_stopped, run_id: run_id} = escalation = escalation(work_item)
      assert %DispatchRun{end_cause: :run_ended} = Repo.get!(DispatchRun, run_id)

      # An escalation opened before its points were stored keeps none.
      {1, _rows} =
        Repo.update_all(from(e in Escalation, where: e.id == ^escalation.id), set: [points: []])

      lost = %{
        "text" =>
          "The stage stopped: it was lost, because its machine stopped responding. Nothing in #{work_item.target_path} needs to change.",
        "action" => "run_again"
      }

      assert %{escalation: %{points: [^lost], no_verdict: true}} = Stages.status(work_item)
    end

    test "escalate counts from a run that stopped too, as Explore reads it, with why it stopped where there is a cause",
         %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]

      for exit <- @stopped_exits do
        work_item = take_in!(scope) |> end_run!(verdict("escalate", points), exit)
        shown = points ++ (stopped_points(work_item, exit) -- [@no_verdict])

        assert work_item.stage_state == :escalated
        assert %Escalation{cause: :escalate, points: ^shown} = escalation(work_item)
        # The work item's runs show it as did not pass.
        assert %{verdict: :failed} = hd(Stages.runs(work_item))
      end
    end

    test "a run that a member cancelled after it exited completed has no verdict", %{
      scope: scope
    } do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]

      for {value, shown} <- [{verdict("passed"), :passed}, {verdict("escalate", points), :failed}] do
        work_item = take_in!(scope) |> end_run!(value)
        assert %{verdict: ^shown} = hd(Stages.runs(work_item))

        {1, _rows} =
          Repo.update_all(
            from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^newest_run(work_item).id),
            set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: scope.user.id]
          )

        assert %{verdict: nil} = hd(Stages.runs(work_item))
      end
    end

    test "escalate from a run of the queue that was lost does not count", %{scope: scope} do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]
      work_item = take_in!(scope)
      run = newest_run(work_item)
      verdict("escalate", points).(run, nil)
      run |> Ecto.Changeset.change(state: :ended, end_cause: :lost) |> Repo.update!()

      # The work item's runs show no verdict, before the stage reads the end too.
      assert %{verdict: nil} = hd(Stages.runs(work_item))

      {:ok, _told} = Repo.transact(fn -> {:ok, Stages.run_ended(run.id)} end)

      assert %Escalation{
               cause: :run_stopped,
               points: [
                 %{
                   "text" => "The stage stopped reporting.",
                   "action" => "run_again"
                 }
               ]
             } = escalation(work_item)

      assert %{verdict: nil} = hd(Stages.runs(work_item))
    end

    test "escalate from a run whose end the stage ignores reads as did not pass", %{
      scope: scope
    } do
      save!(scope, [passed_explore(), stage(@build, "Build", [%{"workflow" => "capture-demo"}])])
      points = [%{"text" => "The demo needs a login.", "action" => "run_again"}]
      work_item = take_in!(scope)
      run = newest_run(work_item)
      verdict("escalate", points).(run, nil)
      run |> Ecto.Changeset.change(state: :ended, end_cause: :undone) |> Repo.update!()

      assert %{verdict: :failed} = hd(Stages.runs(work_item))
    end
  end

  describe "Explore's gate" do
    test "a confirmation approves the gate with the proposal version; Shape starts at its gate",
         %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())
      [proposal] = versions(work_item, "proposal")

      assert {:ok, %WorkItem{}} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)

      assert %{stage_id: @shape, stage_state: :at_gate} = work_item

      assert [%GateDecision{kind: :approve, stage_id: @explore, versions: [covered]}] =
               decisions(work_item)

      assert covered == proposal.public_id
      assert Repo.get_by(Confirmation, work_item_id: work_item.id)

      # The confirmation's entry is the act's one entry in the trail.
      refute Repo.exists?(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id
             )

      {:ok, _work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      assert Repo.one(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                 select: e.details
             ) == %{"change" => "approve", "stage_id" => @shape, "versions" => []}
    end

    test "approve confirms today's proposal too", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())

      assert {:ok, %WorkItem{stage_id: @shape}} =
               Stages.approve(scope, work_item, "Looks right",
                 expect_stage: reload(work_item).stage_id
               )

      assert %Confirmation{} = Repo.get_by(Confirmation, work_item_id: work_item.id)
      assert [%GateDecision{note: "Looks right"}] = decisions(work_item)
    end

    test "approve is refused away from the gate", %{scope: scope} do
      work_item = take_in!(scope)

      assert Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id) ==
               {:error, :not_at_gate}
    end

    test "request changes reruns the sequence from its start, with the note and its version", %{
      scope: scope
    } do
      work_item = take_in!(scope) |> end_run!(understood_result())
      [proposal] = versions(work_item, "proposal")

      assert Stages.request_changes(scope, work_item, "x", "av_0000000000000000",
               expect_stage: reload(work_item).stage_id
             ) ==
               {:error, :not_found}

      assert {:ok, %WorkItem{stage_state: :running, stage_round: 1}} =
               Stages.request_changes(
                 scope,
                 work_item,
                 "Leave out the invoice",
                 proposal.public_id,
                 expect_stage: reload(work_item).stage_id
               )

      assert [%GateDecision{kind: :request_changes, note: "Leave out the invoice"} = decision] =
               decisions(work_item)

      assert decision.artifact_version_id == proposal.public_id
      assert %DispatchRun{attempt: 2, of: 3, round: 1, loop_entry: nil} = newest_run(work_item)
    end

    test "a continuation of a paused run uses up none of its entry's runs", %{scope: scope} do
      work_item = take_in!(scope)
      paused = newest_run(work_item)

      # The run ends at its model keys' limit, and its continuation is queued
      # (`Apiary.Dispatches.requeue_for_pause/2`).
      {:ok, continuation} =
        Repo.transact(fn ->
          paused
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert %DispatchRun{attempt: 2, round: 1} = continuation
      assert continuation.continues_id == paused.id

      work_item = end_run!(work_item, understood_result())
      [proposal] = versions(work_item, "proposal")

      assert {:ok, %WorkItem{stage_state: :running}} =
               Stages.request_changes(
                 scope,
                 work_item,
                 "Leave out the invoice",
                 proposal.public_id,
                 expect_stage: reload(work_item).stage_id
               )

      # One run of the entry before, not two: this run and one more are left.
      assert %DispatchRun{attempt: 3, of: 4, round: 1} = newest_run(work_item)
    end

    test "a continuation of a paused run keeps its place in the queue, and its record is written when it is queued",
         %{scope: scope} do
      work_item = take_in!(scope)
      paused = newest_run(work_item)
      paused_record = Repo.one!(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^paused.id)

      # The paused run was queued an hour and a half before it paused.
      earlier = DateTime.add(DateTime.utc_now(), -5400, :second)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^paused.id),
          set: [queued_at: earlier]
        )

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^paused_record.id),
          set: [inserted_at: earlier]
        )

      before = DateTime.utc_now()

      {:ok, continuation} =
        Repo.transact(fn ->
          paused
          |> Repo.reload!()
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert DateTime.compare(continuation.queued_at, earlier) == :eq

      record =
        Repo.one!(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^continuation.id)

      assert DateTime.compare(record.inserted_at, before) != :lt
      assert DateTime.compare(record.inserted_at, earlier) == :gt
    end

    test "only the listed approvers approve", %{scope: scope} do
      member = member_fixture(scope)

      save!(scope, [
        explore_stage(%{
          "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
        }),
        stage(@shape, "Shape", [])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())

      assert Stages.approve(member.scope, work_item, nil,
               expect_stage: reload(work_item).stage_id
             ) == {:error, :not_approver}

      refute Stages.status(work_item, member.scope).gate.approvable?

      assert {:ok, %WorkItem{stage_id: @shape}} =
               Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)
    end

    test "a new output version after the last stage's approval reopens its gate", %{scope: scope} do
      save!(scope, [explore_stage()])
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      assert %{stage_state: :done} = reload(work_item)
      assert Stages.status(work_item).state == :done

      # A handed-over run at Explore (`live_stage_run!/2`) pushes a newer proposal.
      stage_version!(work_item, "proposal", a_proposal(), @explore)

      assert %{state: :at_gate, gate: %{approvals: [%{versions: [%{number: 1, newer?: true}]}]}} =
               Stages.status(work_item)
    end

    test "a version that a run a member cancelled wrote is not newer than the approved one", %{
      scope: scope
    } do
      save!(scope, [explore_stage()])
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      %{run_id: run_id} = stage_version!(work_item, "proposal", a_proposal(), @explore)

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run_id),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

      assert %{gate: %{approvals: [%{versions: [%{number: 1, newer?: false}]}]}} =
               Stages.status(work_item)
    end

    # The last stage, Explore, with the output walkthrough beside the proposal; its run
    # pushes the proposal and a walkthrough of each of `names`, and the stage is approved.
    # `by` is who approved the gate: `:automatic`, as a gate `none` records it, with no
    # member, or `:person`, the member who approved.
    defp done_with_walkthroughs!(scope, names, by \\ :automatic) do
      save!(scope, [
        explore_stage(%{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "walkthrough", "required" => false}
          ]
        })
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())

          for name <- names, do: {:ok, _version} = push_walkthrough(run, name)
        end)

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      assert Stages.status(work_item).state == :done

      if by == :automatic, do: automatic_approval!(work_item)
      work_item
    end

    test "a run does not withdraw a covered name, and the gate stays done", %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["a", "b"])

      for name <- ["a", "b"] do
        assert {:error, {:withdraw, {:approved, 1}}} =
                 Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                   name: name,
                   stage_id: @explore
                 )
      end

      assert Stages.status(work_item).state == :done
    end

    test "a withdrawal by a run a member cancelled leaves the name and the gate as they were",
         %{scope: scope} do
      # scenario-2 comes after the approval, so no approval covers it. A run of Explore's
      # workflow pushes it, so the gate none's newest outputs take it in.
      work_item = done_with_walkthroughs!(scope, ["main"])
      explore = %{live_run!(work_item) | workflow: "explore-a-ticket"}
      {:ok, %{number: 1}} = push_walkthrough(explore, "scenario-2")
      assert Stages.status(work_item).state == :at_gate
      run = live_run!(work_item)

      {:ok, _withdrawal} =
        Artifacts.withdraw({:run, run}, work_item, "walkthrough",
          name: "scenario-2",
          stage_id: @explore
        )

      assert Stages.status(work_item).state == :done
      cancel_run!(scope, run)

      assert Stages.status(work_item).state == :at_gate

      assert %{} =
               walkthrough =
               Enum.find(Artifacts.list(work_item), &(&1.name == "scenario-2"))

      refute Artifacts.withdrawn?(walkthrough)
    end

    test "a run withdraws a name again after a withdrawal by a run a member cancelled",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main"])
      {:ok, %{number: 1}} = push_walkthrough(live_run!(work_item), "scenario-2")
      cancelled = live_run!(work_item)

      {:ok, _withdrawal} =
        Artifacts.withdraw({:run, cancelled}, work_item, "walkthrough",
          name: "scenario-2",
          stage_id: @explore
        )

      cancel_run!(scope, cancelled)

      assert {:ok, %{number: 3, withdrawn: true}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 name: "scenario-2",
                 stage_id: @explore
               )
    end

    test "a name with versions only by a run a member cancelled has no version to withdraw",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, [])
      cancelled = live_run!(work_item)
      {:ok, %{number: 1}} = push_walkthrough(cancelled, "main")
      cancel_run!(scope, cancelled)

      assert {:error, {:withdraw, :no_version}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )
    end

    test "an approval covers the newest version of each name of an output type",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main", "scenario-2", "scenario-10"])

      approved =
        for %{type: "walkthrough", name: name, versions: [%{number: 1, approvals: [_one]}]} <-
              Stages.artifact_index(work_item),
            do: name

      assert Enum.sort(approved) == ["main", "scenario-10", "scenario-2"]
    end

    test "an approval and the gate's outputs leave out a withdrawn name", %{scope: scope} do
      save!(scope, [
        explore_stage(%{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "walkthrough", "required" => false}
          ]
        })
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())
          work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

          for name <- ["scenario-10", "scenario-2", "scenario-3"],
              do: {:ok, _version} = push_walkthrough(run, name)

          {:ok, _withdrawal} =
            Artifacts.withdraw({:run, run}, work_item, "walkthrough",
              name: "scenario-3",
              stage_id: @explore
            )
        end)

      assert %{outputs: outputs} = Stages.status(work_item)

      assert [%{name: "scenario-2", number: 1}, %{name: "scenario-10", number: 1}] =
               Enum.find(outputs, &(&1.type == "walkthrough")).names

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      approvals =
        for %{type: "walkthrough", name: name, versions: versions} <-
              Stages.artifact_index(work_item),
            into: %{},
            do: {name, Enum.flat_map(versions, & &1.approvals)}

      assert [_approval] = approvals["scenario-2"]
      assert [_approval] = approvals["scenario-10"]
      assert approvals["scenario-3"] == []
    end

    test "a run does not withdraw a name whose newest version a person approved",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main"], :person)

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )

      assert Stages.status(work_item).state == :done
      assert [%{number: 1}] = versions(work_item, "walkthrough")
    end

    test "a run does not withdraw a name a member approved whose account is gone",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main"], :person)

      {1, _rows} =
        Repo.update_all(from(d in GateDecision, where: d.work_item_id == ^work_item.id),
          set: [user_id: nil]
        )

      assert [%GateDecision{user_id: nil, automatic: false}] = decisions(work_item)

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )
    end

    test "a run does not withdraw a name whose approval is automatic", %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main"], :automatic)

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )

      assert [%{number: 1}] = versions(work_item, "walkthrough")
    end

    test "a run does not withdraw a name whose older version a person approved",
         %{scope: scope} do
      work_item = done_with_walkthroughs!(scope, ["main"], :person)
      {:ok, %{number: 2}} = push_walkthrough(live_run!(work_item), "main")

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )

      assert [%{number: 2}, %{number: 1}] = versions(work_item, "walkthrough")
    end
  end

  describe "a stage with no workflow (§ 4)" do
    defp people_process!(scope, gate, outputs) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{
          "outputs" => Enum.map(outputs, &%{"type" => &1, "required" => true}),
          "gate" => gate
        }),
        stage(@build, "Build", [])
      ])
    end

    defp at_shape!(scope) do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      reload(work_item)
    end

    defp file(name), do: [%{filename: name, content_type: "text/markdown", binary: "# Done"}]

    # The one file of a version of the acceptance criteria.
    defp criteria_files, do: [json_file("acceptance-criteria", criteria_document())]

    test "waits at its gate for a missing output, and approve is refused",
         %{scope: scope} do
      people_process!(scope, %{"kind" => "person", "approvers" => "members"}, [
        "acceptance-criteria"
      ])

      work_item = at_shape!(scope)

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      refute escalation(work_item)
      assert Stages.missing_outputs(work_item) == ["acceptance-criteria"]

      assert %{state: :at_gate, missing_outputs: ["acceptance-criteria"], gate: gate} =
               Stages.status(work_item, scope)

      refute gate.approvable?

      assert Stages.approve(scope, work_item, nil, expect_stage: @shape) ==
               {:error, {:outputs_missing, ["acceptance-criteria"]}}

      assert [%GateDecision{stage_id: @explore}] = decisions(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
    end
  end

  describe "required outputs at Accept as it is and Approve" do
    # Explore with `outputs`, then Shape, a stage with no workflow.
    defp outputs_process!(scope, outputs) do
      save!(scope, [
        explore_stage(%{"outputs" => outputs}),
        stage(@shape, "Shape", [])
      ])
    end

    @proposal %{"type" => "proposal", "required" => true}

    test "Approve is refused at the gate of a stage with a workflow while a required output its run was asked for is missing",
         %{scope: scope} do
      shape = fn outputs ->
        save!(scope, [
          explore_stage(),
          stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"outputs" => outputs})
        ])
      end

      shape.([])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item

      # A version whose Shape also requires a walkthrough, which no run of Shape wrote; the
      # work item keeps its gate in it. Shape's run was not asked for one, so it does not
      # count until the run is set to that version.
      version = shape.([%{"type" => "walkthrough", "required" => true}])
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
      assert Stages.missing_outputs(work_item) == []

      Repo.update_all(
        from(d in DispatchRun, where: d.work_item_id == ^work_item.id and d.stage_id == @shape),
        set: [process_version_id: version.id]
      )

      assert %{missing_outputs: ["walkthrough"], gate: %{approvable?: false}} =
               Stages.status(work_item, scope)

      assert Stages.starts_in(work_item, :approve) == :none

      assert Stages.approve(scope, work_item, nil, expect_stage: @shape) ==
               {:error, {:outputs_not_written, ["walkthrough"]}}

      # Explore's confirmation is the one decision.
      assert [%GateDecision{stage_id: @explore}] = decisions(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
    end

    test "Accept as it is before the last entry starts the next entry with a required output missing; at the last entry it is refused",
         %{scope: scope} do
      save!(scope, [
        explore_stage(%{
          "sequence" => [%{"workflow" => "explore-a-ticket"}, %{"workflow" => "triage-review"}],
          "outputs" => [@proposal]
        }),
        stage(@shape, "Shape", [])
      ])

      # The first run stops with no proposal: Accept as it is goes on to triage-review.
      work_item = take_in!(scope) |> end_run!(nil)
      assert %WorkItem{stage_entry: 0} = work_item
      assert %Escalation{cause: :run_stopped} = escalation(work_item)
      assert %{missing_outputs: ["proposal"], accept_needs: []} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "triage-review", "Explore"}

      assert {:ok, %WorkItem{stage_state: :running, stage_entry: 1}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      # The second run stops too: an accept would take the stage to its gate.
      work_item = end_run!(work_item, nil)
      assert %WorkItem{stage_entry: 1, stage_state: :escalated} = work_item

      assert %{missing_outputs: ["proposal"], accept_needs: ["proposal"]} =
               Stages.status(work_item, scope)

      assert Stages.starts_in(work_item, :accept) == :none

      assert Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore) ==
               {:error, :invalid}

      assert %Escalation{resolution: nil} = escalation(work_item)
    end

    test "Accept as it is needs no output that a later version adds and no run was asked for",
         %{scope: scope} do
      outputs_process!(scope, [@proposal])

      work_item =
        take_in!(scope)
        |> end_run!(understood_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      # Explore's run was asked for the proposal only.
      outputs_process!(scope, [@proposal, %{"type" => "walkthrough", "required" => true}])

      assert %{missing_outputs: [], accept_needs: []} = Stages.status(work_item, scope)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)
    end

    test "an optional output blocks neither Accept as it is nor Approve", %{scope: scope} do
      outputs_process!(scope, [@proposal, %{"type" => "walkthrough", "required" => false}])

      work_item =
        take_in!(scope)
        |> end_run!(understood_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert %Escalation{cause: :run_stopped} = escalation(work_item)
      assert Stages.missing_outputs(work_item) == []

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = work_item

      assert [%{type: "proposal", check: :passed}, %{type: "walkthrough", required: false}] =
               Stages.status(work_item, scope).outputs

      assert Stages.status(work_item, scope).gate.approvable?

      assert {:ok, %WorkItem{stage_id: @shape}} =
               Stages.approve(scope, work_item, nil, expect_stage: @explore)
    end
  end

  describe "the when key" do
    @verify "st_m1mqbeywdg"
    @demos %{"input" => "demo-scenarios"}
    @optional_scenarios %{"outputs" => [%{"type" => "demo-scenarios", "required" => false}]}

    # Explore; Shape, which runs shape-a-ticket and whose demo scenarios are optional;
    # Verify, whose capture-demos runs only with demo scenarios, and whose film is required
    # only then.
    defp verify_process!(scope, shape \\ @optional_scenarios) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-scenarios",
          "base_view" => "document"
        })

      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], shape),
        stage(
          @verify,
          "Verify",
          [
            %{"workflow" => "capture-demos", "when" => @demos},
            %{"workflow" => "verify-a-ticket"}
          ],
          %{
            "outputs" => [
              %{"type" => "walkthrough", "required" => true},
              %{"type" => "demo-video", "required" => true, "when" => @demos}
            ]
          }
        )
      ])
    end

    # The work item at Shape's gate after Shape's run pushed the demo scenarios `binary`
    # (nil for none) and passed; `check` reads it there; then Shape approved, so it enters
    # Verify.
    defp at_verify!(scope, binary, check \\ fn _work_item -> :ok end) do
      verify_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(shaped(binary))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      check.(work_item)
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      reload(work_item)
    end

    # The end of a run of Shape: the demo scenarios `binary` (nil for none), then the
    # verdict passed.
    defp shaped(nil), do: verdict("passed")
    defp shaped(binary), do: passed_with(binary)

    defp scenarios(binary),
      do: [%{filename: "demo-scenarios.md", content_type: "text/markdown", binary: binary}]

    # The end of a run of verify-a-ticket: a walkthrough and the verdict passed.
    defp verified(run, registered) do
      {:ok, _version} =
        Artifacts.push(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "walkthrough",
          [
            %{filename: "walkthrough.md", content_type: "text/markdown", binary: "# What changed"}
          ],
          name: "main",
          stage_id: run.stage_id
        )

      verdict("passed").(run, registered)
    end

    test "with no demo-scenarios, capture-demos starts no run and Verify's gate opens without a film",
         %{scope: scope} do
      work_item =
        at_verify!(scope, nil, fn work_item ->
          assert Stages.starts_in(work_item, :approve) == {:run, "verify-a-ticket", "Verify"}
        end)

      assert %WorkItem{stage_id: @verify, stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "verify-a-ticket", stage_entry: 1} = newest_run(work_item)
      refute Enum.any?(runs(work_item), &(&1.workflow == "capture-demos"))

      # The skip comes after attempt 2, Shape's run.
      assert [
               %{
                 stage_id: @verify,
                 workflow: "capture-demos",
                 input: "demo-scenarios",
                 round: 1,
                 after_attempt: 2
               }
             ] = Stages.skips(work_item)

      work_item = end_run!(work_item, &verified/2)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      refute escalation(work_item)
      assert Stages.missing_outputs(work_item) == []

      assert %{state: :at_gate, outputs: outputs, gate: %{approvable?: true}} =
               Stages.status(work_item, scope)

      assert [
               %{type: "walkthrough", required: true, check: :passed},
               %{type: "demo-video", required: false, version: nil, check: :missing}
             ] = outputs

      assert {:ok, %WorkItem{state: :closed}} =
               Stages.approve(scope, work_item, nil, expect_stage: @verify)
    end

    test "with demo-scenarios of more than 0 bytes, capture-demos runs and the film is required",
         %{scope: scope} do
      work_item =
        at_verify!(scope, "# Scenario 1", fn work_item ->
          assert Stages.starts_in(work_item, :approve) == {:run, "capture-demos", "Verify"}
        end)

      assert %WorkItem{stage_id: @verify, stage_state: :running, stage_entry: 0} = work_item
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)
      assert Stages.skips(work_item) == []

      assert %{outputs: [_walkthrough, %{type: "demo-video", required: true}]} =
               Stages.status(work_item, scope)
    end

    test "a version of demo-scenarios with one file of 0 bytes does not count", %{scope: scope} do
      work_item =
        at_verify!(scope, "", fn work_item ->
          assert Stages.starts_in(work_item, :approve) == {:run, "verify-a-ticket", "Verify"}
        end)

      assert [%{size: 0}] = hd(versions(work_item, "demo-scenarios")).files
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      assert [%{workflow: "capture-demos"}] = Stages.skips(work_item)
    end

    # Explore; Shape, which runs shape-a-ticket, with the gate `shape_gate`; Review
    # (`@build`), which runs review-scenarios, with a gate none; both require demo
    # scenarios; then Verify. The work item at Shape's gate, after Shape's run pushed the
    # demo scenarios `binary`.
    defp two_gates!(scope, shape_gate, binary) do
      verify_process!(scope)
      outputs = %{"outputs" => [%{"type" => "demo-scenarios", "required" => true}]}
      [explore, shape, verify] = Processes.current(scope.workspace).document["stages"]

      save!(scope, [
        explore,
        Map.merge(shape, Map.put(outputs, "gate", shape_gate)),
        stage(
          @build,
          "Review",
          [%{"workflow" => "review-scenarios"}],
          Map.put(outputs, "gate", %{"kind" => "none"})
        ),
        verify
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(passed_with(binary))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      work_item
    end

    test "after two approvals, Verify reads the nearer one: Review's empty version does not count",
         %{scope: scope} do
      work_item =
        two_gates!(scope, %{"kind" => "person", "approvers" => "members"}, "# Scenario 1")

      assert Stages.starts_in(work_item, :approve) == {:run, "review-scenarios", "Review"}
      {:ok, _work_item} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)

      # Review's run stores a version of 0 bytes, and Review's gate none passes.
      work_item = work_item |> reload() |> end_run!(passed_with(""))
      assert %WorkItem{stage_id: @verify} = work_item
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
    end

    test "skips/1 lists only the work item's skips, each stored under its work item's organisation",
         %{scope: scope} do
      work_item = at_verify!(scope, nil)
      %{scope: other} = sign_up_fixture()
      other_item = at_verify!(other, nil)

      assert [%{after_attempt: 2}] = Stages.skips(work_item)
      assert [_one] = Stages.skips(other_item)

      assert Repo.aggregate(
               from(s in Apiary.Stages.Skip,
                 where:
                   s.work_item_id == ^work_item.id and
                     s.organisation_id != ^scope.workspace.organisation_id
               ),
               :count
             ) == 0
    end
  end

  describe "the changed key" do
    @new_scenarios %{"input" => "demo-scenarios", "changed" => true}

    # Explore; Shape, which runs shape-a-ticket and whose demo scenarios are optional;
    # Verify, whose `sequence` is `entries`.
    defp changed_process!(scope, entries) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-scenarios",
          "base_view" => "document"
        })

      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "outputs" => [%{"type" => "demo-scenarios", "required" => false}]
        }),
        stage(@verify, "Verify", entries)
      ])
    end

    # The work item at Shape's gate, after Shape's run stored the demo scenarios `binary`
    # (nil for none) and passed.
    defp at_shape!(scope, binary) do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item |> reload() |> end_run!(shaped(binary))
    end

    defp approve_shape!(scope, work_item) do
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      reload(work_item)
    end

    # The work item in Verify, with the demo scenarios `binary` that Shape's run stored
    # (nil for none).
    defp in_verify!(scope, binary), do: approve_shape!(scope, at_shape!(scope, binary))

    # The end of a run that pushes the demo scenarios `binary` in its stage, then the verdict
    # passed.
    defp passed_with(binary) do
      fn run, registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "demo-scenarios",
            scenarios(binary),
            name: "main",
            stage_id: run.stage_id
          )

        verdict("passed").(run, registered)
      end
    end

    defp workflows_run(work_item), do: Enum.map(runs(work_item), & &1.workflow)

    test "an entry runs while it has no passed run, is passed over after its pass, and runs again for a new version",
         %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      # No run of capture-demos passed yet: the version from Shape's gate is new to it.
      work_item = in_verify!(scope, "# Scenario 1")
      assert %DispatchRun{workflow: "capture-demos", stage_entry: 0} = newest_run(work_item)
      assert Stages.skips(work_item) == []

      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # Request changes runs the sequence again: capture-demos passed after Scenario 1 was
      # stored, so it does not run; no key and no new version.
      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "verify-a-ticket", "Verify"}

      {:ok, again} =
        Stages.request_changes(scope, work_item, "Look again.", nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "verify-a-ticket", stage_entry: 1} = newest_run(again)

      assert [
               %{
                 stage_id: @verify,
                 workflow: "capture-demos",
                 input: "demo-scenarios",
                 changed: true,
                 negated: false,
                 track: nil
               }
             ] = Stages.skips(again)

      # A run's version of the scenarios, stored after capture-demos' pass was queued,
      # starts it again; the prediction says so before the click.
      again = end_run!(again, passed_with("# Scenario 2"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = again

      assert Stages.starts_in(again, :request_changes, true) == {:run, "capture-demos", "Verify"}

      {:ok, third} =
        Stages.request_changes(scope, again, "And again.", nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "capture-demos", stage_entry: 0} = newest_run(third)

      assert workflows_run(third) ==
               ~w(explore-a-ticket shape-a-ticket capture-demos verify-a-ticket verify-a-ticket
                  capture-demos)
    end

    test "a pass from a run that stopped is no pass: Request changes runs the entry again",
         %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, "# Scenario 1")
      work_item = end_run!(work_item, verdict("passed"), hd(@stopped_exits))
      assert %Escalation{cause: :run_stopped, points: [@no_verdict]} = escalation(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # capture-demos has no pass that counts, so the scenarios are still new to it.
      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "capture-demos", "Verify"}
    end

    test "a page reads a stage with the condition while a verdict cannot be read; a click's check raises",
         %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, "# Scenario 1")
      work_item = work_item |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # The versions may share one stored file, so each path is moved once.
      paths =
        for version <- versions(work_item, "verdict"), file <- version.files, uniq: true do
          {:ok, path} = Artifacts.open_file(file)
          path
        end

      for path <- Enum.uniq(paths) do
        File.rename!(path, path <> ".away")
        on_exit(fn -> File.rename(path <> ".away", path) end)
      end

      assert %{state: :at_gate, inputs: []} = Stages.status(work_item, scope)
      assert Stages.inputs(work_item) == []

      assert_raise Stages.VerdictUnreadable, fn ->
        Stages.starts_in(work_item, :request_changes, true)
      end
    end

    test "a version with a file of 0 bytes is a version", %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, "")
      assert [%{size: 0}] = hd(versions(work_item, "demo-scenarios")).files
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)
    end

    test "with no version of the type the entry is passed over, and the skip says it was a change",
         %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, nil)
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)

      assert [%{workflow: "capture-demos", input: "demo-scenarios", changed: true}] =
               Stages.skips(work_item)

      # The record keeps that the condition was on a change.
      assert [%Stages.Skip{input: "demo-scenarios", changed: true}] =
               Repo.all(from s in Stages.Skip, where: s.work_item_id == ^work_item.id)
    end

    test "a version that an earlier entry of the stage stored counts, though no gate approved it",
         %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "triage-review"},
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, "# Scenario 1")
      assert %DispatchRun{workflow: "triage-review"} = newest_run(work_item)

      # capture-demos has no passed run, so it runs for Scenario 1.
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # With nothing new, triage-review runs and capture-demos is passed over.
      {:ok, again} =
        Stages.request_changes(scope, work_item, "Look again.", nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "triage-review"} = newest_run(again)

      again = end_run!(again, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(again)
      assert [%{workflow: "capture-demos", changed: true}] = Stages.skips(again)
      again = end_run!(again, verdict("passed"))

      # triage-review stores Scenario 2 in its run: capture-demos, later in the same run of
      # the sequence, runs for it.
      {:ok, third} =
        Stages.request_changes(scope, again, "Once more.", nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "triage-review"} = newest_run(third)
      third = end_run!(third, passed_with("# Scenario 2"))
      assert %DispatchRun{workflow: "capture-demos", stage_entry: 1} = newest_run(third)
    end

    defp capture_then_verify!(scope) do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "when" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])
    end

    test "a run that ended changes-requested is no pass", %{scope: scope} do
      capture_then_verify!(scope)
      work_item = in_verify!(scope, "# Scenario 1")
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("changes-requested"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # Scenario 1 is older than capture-demos' run, but the run did not pass.
      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "capture-demos", "Verify"}

      {:ok, again} =
        Stages.request_changes(scope, work_item, "Look again.", nil, expect_stage: @verify)

      assert %DispatchRun{workflow: "capture-demos", stage_entry: 0} = newest_run(again)
      assert Stages.skips(again) == []
    end

    test "a pass on another work item is no pass of this one", %{scope: scope} do
      capture_then_verify!(scope)

      # This work item's scenarios were stored before the other's capture-demos was queued.
      this = at_shape!(scope, "# Scenario 1")

      other = in_verify!(scope, "# Scenario 1")
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(other)
      other = end_run!(other, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(other)

      this = approve_shape!(scope, this)
      assert %DispatchRun{workflow: "capture-demos", stage_entry: 0} = newest_run(this)
      assert Stages.skips(this) == []
    end

    test "a pass of another workflow at the entry's position is no pass of the entry",
         %{scope: scope} do
      capture_then_verify!(scope)
      work_item = in_verify!(scope, "# Scenario 1")
      work_item = work_item |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "verify-a-ticket", "Verify"}

      # The process was edited, and another workflow now sits at entry 0.
      {1, _rows} =
        Repo.update_all(
          from(d in DispatchRun,
            where: d.work_item_id == ^work_item.id and d.workflow == "capture-demos"
          ),
          set: [workflow: "old-workflow"]
        )

      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "capture-demos", "Verify"}
    end

    test "only the verdicts of the workflows with a changed condition are read", %{scope: scope} do
      capture_then_verify!(scope)
      work_item = in_verify!(scope, "# Scenario 1")

      # verify-a-ticket's verdict differs from capture-demos', so the store keeps two files.
      work_item =
        work_item
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("changes-requested"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      [run] =
        Repo.all(
          from d in DispatchRun,
            where: d.work_item_id == ^work_item.id and d.workflow == "verify-a-ticket"
        )

      [version] = for v <- versions(work_item, "verdict"), v.run_id == run.id, do: v
      [file] = version.files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      # The run of verify-a-ticket has no condition on it: its unreadable verdict is not read.
      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "verify-a-ticket", "Verify"}
    end

    test "an unless passes the entry over while the version is new", %{scope: scope} do
      changed_process!(scope, [
        %{"workflow" => "capture-demos", "unless" => @new_scenarios},
        %{"workflow" => "verify-a-ticket"}
      ])

      work_item = in_verify!(scope, "# Scenario 1")
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)

      assert [%{workflow: "capture-demos", changed: true, negated: true}] =
               Stages.skips(work_item)

      # With no version, the condition is not met, so the unless lets the entry run.
      other = in_verify!(scope, nil)
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(other)
    end

    test "a failed check's restart counts as a round of the loop it restarts, after a later loop ran again",
         %{scope: scope} do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-scenarios",
          "base_view" => "document"
        })

      # Explore lists the scenarios as an output, so a condition of Build may read them.
      explore =
        Map.put(passed_explore(), "outputs", [%{"type" => "demo-scenarios", "required" => false}])

      save!(scope, [
        explore,
        stage(
          @build,
          "Build",
          [
            %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "write-scenarios"}]}},
            %{
              "loop" => %{
                "rounds" => 3,
                "body" => [%{"workflow" => "capture-demos", "when" => @new_scenarios}]
              }
            }
          ],
          %{"outputs" => [%{"type" => "mockup", "required" => true}]}
        )
      ])

      # Each round, write-scenarios stores new scenarios and capture-demos runs on them;
      # the mockup is missing, so write-scenarios starts again at its next round.
      work_item = take_in!(scope)

      work_item =
        Enum.reduce(1..2, work_item, fn round, work_item ->
          assert %DispatchRun{workflow: "write-scenarios", round: ^round} = newest_run(work_item)
          work_item = end_run!(work_item, passed_with("# Scenario #{round}"))
          assert %DispatchRun{workflow: "capture-demos", round: 1} = newest_run(work_item)
          end_run!(work_item, verdict("passed"))
        end)

      assert %WorkItem{
               stage_state: :running,
               stage_round: 3,
               stage_loop_rounds: %{"0" => 2, "1" => 1}
             } = work_item

      assert %DispatchRun{workflow: "write-scenarios", round: 3} = newest_run(work_item)

      work_item =
        work_item |> end_run!(passed_with("# Scenario 3")) |> end_run!(verdict("passed"))

      points = [
        %{"text" => "The agent used 3 of 3 review rounds.", "action" => "run_again"},
        stored_no("mockup", "Build")
      ]

      assert %WorkItem{stage_state: :escalated, stage_round: 3} = work_item
      assert %Escalation{cause: :round_limit, round: 3, points: ^points} = escalation(work_item)
      assert %{round: 3, rounds: 3} = Stages.status(work_item)

      assert workflows_run(work_item) ==
               ~w(write-scenarios capture-demos write-scenarios capture-demos write-scenarios
                  capture-demos)
    end
  end

  describe "feedback and the changed key in Build" do
    @changed_criteria %{"input" => "acceptance-criteria", "changed" => true}

    # Explore; Shape, which runs shape-a-ticket and whose acceptance criteria are
    # optional; Build with these entries, none with a `value` condition: triage-review on
    # new feedback, plan-the-build and write-acceptance-checks when the criteria changed,
    # then a loop of implement-changes and review-changes.
    defp feedback_process!(scope) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}]
        }),
        stage(@build, "Build", [
          %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
          %{"workflow" => "plan-the-build", "when" => @changed_criteria},
          %{"workflow" => "write-acceptance-checks", "when" => @changed_criteria},
          %{
            "loop" => %{
              "rounds" => 3,
              "body" => [
                %{"workflow" => "implement-changes"},
                %{"workflow" => "review-changes"}
              ]
            }
          }
        ])
      ])
    end

    defp criteria, do: criteria_files()

    # The end of Shape's run: the criteria, then the verdict passed.
    defp criteria_passed(run, registered) do
      {:ok, _version} =
        Artifacts.push(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "acceptance-criteria",
          criteria(),
          stage_id: run.stage_id
        )

      verdict("passed").(run, registered)
    end

    # The work item at Shape's gate, after Shape's run stored the criteria.
    defp shaped_with_criteria!(scope) do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(&criteria_passed/2)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      work_item
    end

    # The work item in Build, with the criteria Shape's run stored and Shape approved.
    defp in_build!(scope) do
      work_item = shaped_with_criteria!(scope)
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      reload(work_item)
    end

    test "feedback after the round limit runs triage-review, then skips to the loop", %{
      scope: scope
    } do
      feedback_process!(scope)

      # No feedback yet: triage-review is passed over, and the criteria are new to the
      # two entries that read them.
      work_item = in_build!(scope)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)

      assert [%{workflow: "triage-review", reason: "feedback", negated: false, input: nil}] =
               Stages.skips(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))

      work_item =
        Enum.reduce(1..3, work_item, fn round, work_item ->
          review = verdict("changes-requested", [again("The export has no title.")])

          # implement-changes stores no verdict, and the ring runs review-changes.
          work_item
          |> end_run!(nil)
          |> end_run!(if round == 3, do: raising(review), else: review)
        end)

      assert %WorkItem{stage_state: :escalated, stage_round: 3} = work_item
      assert %Escalation{cause: :round_limit} = escalation(work_item)
      findings_fixed!(work_item)

      # Run another round with a note is feedback: Build starts at its first entry.
      {:ok, again} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Keep the title short.",
          expect_stage: @build
        )

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(again)

      # triage-review passes; the criteria did not change since the two entries passed,
      # so the loop runs next, round 1.
      again = end_run!(again, verdict("passed"))

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3, loop_entry: 0, round: 1} =
               newest_run(again)

      assert [
               %{workflow: "triage-review", reason: "feedback"},
               %{workflow: "plan-the-build", input: "acceptance-criteria", changed: true},
               %{workflow: "write-acceptance-checks", input: "acceptance-criteria", changed: true}
             ] = Stages.skips(again)

      # The record of a skip for no feedback has the reason and no input.
      assert [%Stages.Skip{reason: "feedback", input: nil, cause_entry: nil}] =
               Repo.all(
                 from s in Stages.Skip,
                   where: s.work_item_id == ^work_item.id and s.reason == "feedback"
               )
    end

    test "a note an earlier stage closed is no feedback when Build first runs", %{
      scope: scope
    } do
      feedback_process!(scope)
      work_item = shaped_with_criteria!(scope)

      # A request for changes at Shape's gate, closed when Shape is approved after it.
      {:ok, work_item} =
        Stages.request_changes(scope, work_item, "Name the export format.", nil,
          expect_stage: @shape
        )

      work_item = work_item |> reload() |> end_run!(verdict("passed"))
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      work_item = reload(work_item)

      assert Stages.notes(work_item) == []
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      assert [%{workflow: "triage-review", reason: "feedback"}] = Stages.skips(work_item)
    end

    # Approve at Shape's gate starts Build at plan-the-build, as the dialog reads it at the
    # click (`Stages.starts_in/4`) and as the runner queues it.
    defp approve_starts_plan!(scope, work_item) do
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      starts = Stages.starts_in(work_item, :approve)
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      assert starts == {:run, "plan-the-build", "Build"}
    end

    test "a comment of Run another round that Shape's next run handled is no feedback for Build",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = shaped_with_criteria!(scope)

      {:ok, _work_item} =
        WorkItems.another_round(scope, work_item, newest_run(work_item).attempt, %{
          comment: "Keep the library at version 2."
        })

      assert %DispatchRun{workflow: "shape-a-ticket"} = newest_run(work_item)
      approve_starts_plan!(scope, work_item |> reload() |> end_run!(&criteria_passed/2))
    end

    test "a note of Request changes that Shape's next run handled is no feedback for Build",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = shaped_with_criteria!(scope)

      {:ok, work_item} =
        Stages.request_changes(scope, work_item, "Keep the library at version 2.", nil,
          expect_stage: @shape
        )

      approve_starts_plan!(scope, work_item |> reload() |> end_run!(&criteria_passed/2))
    end

    test "a note of Run another round at Shape's escalation that Shape's next run handled is no feedback for Build",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item |> reload() |> end_run!(verdict("escalate", [again("The version is open.")]))

      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      # Run another round runs Shape again: the dialog names Shape.
      assert Stages.starts_in(work_item, :another_round, true) ==
               {:run, "shape-a-ticket", "Shape"}

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Keep version 2.",
          expect_stage: @shape
        )

      approve_starts_plan!(scope, work_item |> reload() |> end_run!(&criteria_passed/2))
    end

    # The approval closes every note of Shape, also one that no run handled.
    test "a note of Shape that no run handled is no feedback for Build once Shape is approved",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = shaped_with_criteria!(scope)

      {:ok, work_item} =
        Stages.request_changes(scope, work_item, "Keep the library at version 2.", nil,
          expect_stage: @shape
        )

      work_item = work_item |> reload() |> end_run!(nil)
      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      approve_starts_plan!(scope, reload(work_item))
    end

    # Shape with the gate none: Accept as it is at Shape's end approves Shape, which closes
    # its notes, and enters Build.
    test "Accept as it is at the end of Shape with the gate none closes Shape's notes for Build",
         %{scope: scope} do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}],
          "gate" => %{"kind" => "none"}
        }),
        stage(@build, "Build", [
          %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
          %{"workflow" => "plan-the-build", "when" => @changed_criteria},
          %{"workflow" => "implement-changes"}
        ])
      ])

      escalated = fn run, registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "acceptance-criteria",
            criteria(),
            stage_id: run.stage_id
          )

        verdict("escalate", [again("The version is open.")]).(run, registered)
      end

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(escalated)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Keep version 2.",
          expect_stage: @shape
        )

      work_item = work_item |> reload() |> end_run!(escalated)
      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item

      starts = Stages.starts_in(work_item, :accept)
      accept = Stages.accept_starts(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      assert %DispatchRun{workflow: "plan-the-build", stage_id: @build} = newest_run(work_item)
      assert starts == {:run, "plan-the-build", "Build"}
      assert %{run: {:run, "plan-the-build", "Build"}, approves: true} = accept
    end

    # The process of `feedback_process!/1` with Review between Shape and Build, `review`
    # merged into it: Review runs review-scenarios.
    defp review_between!(scope, review) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}]
        }),
        stage(@verify, "Review", [%{"workflow" => "review-scenarios"}], review),
        stage(@build, "Build", [
          %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
          %{"workflow" => "plan-the-build", "when" => @changed_criteria},
          %{"workflow" => "implement-changes"}
        ])
      ])
    end

    # The work item at Shape's gate with a note of Request changes that no run handled.
    defp shape_note_unhandled!(scope) do
      work_item = shaped_with_criteria!(scope)

      {:ok, work_item} =
        Stages.request_changes(scope, work_item, "Keep the library at version 2.", nil,
          expect_stage: @shape
        )

      work_item = work_item |> reload() |> end_run!(nil)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      reload(work_item)
    end

    test "Approve past a stage that is passed over closes Shape's notes for Build",
         %{scope: scope} do
      # Shape's criteria pass Review over.
      review_between!(scope, %{"unless" => %{"input" => "acceptance-criteria"}})
      work_item = shape_note_unhandled!(scope)

      approve_starts_plan!(scope, work_item)
      refute Enum.any?(runs(work_item), &(&1.stage_id == @verify))
    end

    # Review with the gate none and no workflow that runs: Approve at Shape enters Review,
    # which approves itself and enters Build.
    test "Approve into a stage with the gate none that approves itself closes Shape's notes for Build",
         %{scope: scope} do
      review_between!(scope, %{"gate" => %{"kind" => "none"}, "sequence" => []})
      work_item = shape_note_unhandled!(scope)

      approve_starts_plan!(scope, work_item)
      refute Enum.any?(runs(work_item), &(&1.stage_id == @verify))

      assert [%GateDecision{automatic: true}] =
               Enum.filter(decisions(work_item), &(&1.stage_id == @verify))
    end
  end

  describe "feedback that no run handled, moves and Request changes" do
    # Build in the form of the earlier describe, at its round limit: plan-the-build and
    # write-acceptance-checks passed, then three rounds whose review requested changes.
    defp at_round_limit!(scope) do
      feedback_process!(scope)
      round_limit_item!(scope)
    end

    # Another work item at Build's round limit, in the process saved already.
    defp round_limit_item!(scope) do
      work_item =
        in_build!(scope)
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))

      work_item =
        Enum.reduce(1..3, work_item, fn round, work_item ->
          review = verdict("changes-requested", [again("The export has no title.")])

          work_item
          |> end_run!(nil)
          |> end_run!(if round == 3, do: raising(review), else: review)
        end)

      assert %WorkItem{stage_state: :escalated, stage_round: 3} = work_item
      findings_fixed!(work_item)
      work_item
    end

    # Build at its gate, with no feedback written: the loop's review passed in round 1.
    defp at_build_gate!(scope) do
      feedback_process!(scope)
      build_gate_item!(scope)
    end

    # Another work item at Build's gate, in the process saved already.
    defp build_gate_item!(scope) do
      work_item =
        in_build!(scope)
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))
        |> end_run!(nil)
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      work_item
    end

    defp round!(scope, work_item, note) do
      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, note,
          expect_stage: @build
        )

      work_item
    end

    # The end of a run that asks `question`, with the verdict `escalate` that points at it
    # when `escalate?`.
    defp asking(question, escalate?) do
      fn run, registered ->
        Apiary.WorkItemsFixtures.push_output!(run, registered, questions_result([question]))

        if escalate?,
          do:
            verdict("escalate", [
              %{"text" => "The format is not chosen.", "action" => "answer", "question" => "q1"}
            ]).(run, registered)
      end
    end

    # The names the harness lists, without triage-review: Build's first workflow is missing.
    defp without_triage!(scope) do
      :ok =
        Processes.record_declared(
          scope.workspace,
          ~w(explore-a-ticket shape-a-ticket plan-the-build write-acceptance-checks
             implement-changes review-changes)
        )
    end

    test "triage-review that stopped, gave no verdict or escalated runs again on Run another round with no note",
         %{scope: scope} do
      work_item = round!(scope, at_round_limit!(scope), "Keep the title short.")
      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = newest_run(work_item)

      stops = [
        &end_run!(&1, nil, %{exit_state: "failed", outcome_state: "failed"}),
        &end_run!(&1, nil),
        &end_run!(&1, verdict("escalate", [again("The note is unclear.")]))
      ]

      work_item =
        Enum.reduce(stops, work_item, fn stop, work_item ->
          work_item = stop.(work_item)
          assert %WorkItem{stage_state: :escalated, stage_entry: 0} = work_item

          # The note is still unhandled: triage-review runs again, not the step after it.
          work_item = round!(scope, work_item, nil)

          assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
                   newest_run(work_item)

          work_item
        end)

      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 4

      # triage-review passes and handles the note; a stopped run after it reruns alone.
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3} = newest_run(work_item)
      work_item = end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})
      work_item = round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3, loop_entry: 0} =
               newest_run(work_item)

      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 4
    end

    test "Run another round with a comment at the gate starts triage-review", %{scope: scope} do
      work_item = at_build_gate!(scope)
      attempt = newest_run(work_item).attempt

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt, %{
                 comment: "Rename the export button."
               })

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)

      assert %WorkItem{stage_state: :running, stage_entry: 0} = reload(work_item)

      assert [%{kind: :answer, comment: true, note: "Rename the export button."} = note] =
               Stages.notes(reload(work_item))

      assert DateTime.after?(newest_run(work_item).queued_at, note.inserted_at)

      # triage-review passes: the comment is handled, and the sequence goes on.
      work_item = end_run!(reload(work_item), verdict("passed"))
      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3} = newest_run(work_item)
    end

    test "a comment while questions wait, with no escalation, starts triage-review", %{
      scope: scope
    } do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      assert %WorkItem{stage_state: :waiting_answers, stage_entry: 1} = work_item
      refute escalation(work_item)
      attempt = newest_run(work_item).attempt

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt, %{
                 answers: [%{"id" => "q1", "option" => nil, "note" => "PDF."}],
                 comment: "Name the file by date."
               })

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(work_item)
    end

    test "answers alone, while questions wait, run the workflow that asked", %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      attempt = newest_run(work_item).attempt

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, work_item, attempt, %{
                 answers: [%{"id" => "q1", "option" => nil, "note" => "PDF."}]
               })

      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
    end

    test "a plain answer that a later run of the stage passed is handled: a stopped run reruns alone",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      assert %WorkItem{stage_state: :waiting_answers, stage_entry: 1} = work_item
      refute escalation(work_item)

      {:ok, _work_item} =
        WorkItems.answer(scope, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      # plan-the-build runs again with the answer and passes; so does the next entry.
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      work_item = reload(work_item) |> end_run!(verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3, round: 1} =
               newest_run(work_item)

      work_item = end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})
      assert %WorkItem{stage_state: :escalated, stage_entry: 3} = work_item
      assert [%{kind: :answer, note: "PDF."}] = Stages.notes(work_item)

      # The answer is handled: the stopped workflow runs again, at the loop's round 1.
      work_item = round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3, loop_entry: 0, round: 1} =
               newest_run(work_item)

      refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))
    end

    test "an answer and a comment are kept when the harness does not list triage-review", %{
      scope: scope
    } do
      # An answer to an escalation's question.
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", true))
      assert %WorkItem{stage_state: :waiting_answers} = work_item
      assert %Escalation{resolved_at: nil} = escalation(work_item)
      without_triage!(scope)
      attempt = newest_run(work_item).attempt

      assert {:ok, _work_item} = WorkItems.answer(scope, work_item, attempt, %{"1" => "PDF."})

      assert %WorkItem{stage_state: :waiting_workflow, stage_entry: 0} = reload(work_item)
      assert newest_run(work_item).attempt == attempt
      assert [%{kind: :answer, note: "PDF."}] = Stages.notes(reload(work_item))

      # A comment at the gate.
      other = build_gate_item!(scope)
      without_triage!(scope)
      attempt = newest_run(other).attempt

      assert {:ok, _work_item} =
               WorkItems.another_round(scope, other, attempt, %{comment: "Rename the button."})

      assert %WorkItem{stage_state: :waiting_workflow, stage_entry: 0} = reload(other)
      assert newest_run(other).attempt == attempt
      assert [%{note: "Rename the button."}] = Stages.notes(reload(other))
    end

    test "a move into Build with a note starts triage-review; with no note it is passed over",
         %{scope: scope} do
      work_item = at_build_gate!(scope)

      [%Stages.Skip{id: first_skip}] =
        Repo.all(from s in Stages.Skip, where: s.reason == "feedback")

      {:ok, moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
      assert %DispatchRun{workflow: "implement-changes", stage_entry: 3} = newest_run(moved)

      # The record of the pass-over for no feedback stays, and the new pass-over writes one.
      assert Repo.get(Stages.Skip, first_skip)

      assert Repo.aggregate(from(s in Stages.Skip, where: s.reason == "feedback"), :count) ==
               2

      other = build_gate_item!(scope)

      {:ok, moved} =
        Stages.move(scope, other, @build, "Use the new export format.", expect_stage: @build)

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(moved)
    end

    test "Request changes with a note starts triage-review; with no note or a blank one it fails",
         %{scope: scope} do
      work_item = at_build_gate!(scope)
      run = newest_run(work_item)

      # No note, and a note of spaces: nothing changes, and no run is queued.
      for note <- [nil, "  \n "] do
        assert Stages.request_changes(scope, work_item, note, nil, expect_stage: @build) ==
                 {:error, :note_missing}

        assert %WorkItem{stage_state: :at_gate} = reload(work_item)
        assert newest_run(work_item).id == run.id
        assert decisions(work_item) |> Enum.filter(&(&1.kind == :request_changes)) == []
      end

      {:ok, changed} =
        Stages.request_changes(scope, work_item, "Sort the list by date.", nil,
          expect_stage: @build
        )

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0, round: 1} =
               newest_run(changed)
    end

    test "a stage with no feedback entry keeps today's Request changes and move", %{
      scope: scope
    } do
      save!(scope, [
        explore_stage(),
        stage(@build, "Build", [
          %{"workflow" => "plan-the-build"},
          %{
            "loop" => %{
              "rounds" => 3,
              "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
            }
          }
        ])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        reload(work_item)
        |> end_run!(verdict("passed"))
        |> end_run!(nil)
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      {:ok, changed} =
        Stages.request_changes(scope, work_item, "Sort the list by date.", nil,
          expect_stage: @build
        )

      assert %DispatchRun{workflow: "implement-changes", stage_entry: 1, loop_entry: 0} =
               newest_run(changed)

      {:ok, moved} =
        Stages.move(scope, reload(changed), @build, "Use the new format.", expect_stage: @build)

      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 0} = newest_run(moved)
    end

    test "a plain answer starts nothing again: Run another round with no note reruns the stopped workflow",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      refute escalation(work_item)

      {:ok, _work_item} =
        WorkItems.answer(scope, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      # plan-the-build runs again with the answer and stops: the answer is unhandled.
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)

      work_item =
        reload(work_item) |> end_run!(nil, %{exit_state: "failed", outcome_state: "failed"})

      assert %WorkItem{stage_state: :escalated, stage_entry: 1} = work_item
      assert Stages.starts_in(work_item, :another_round) == {:run, "plan-the-build", "Build"}

      work_item = round!(scope, work_item, nil)

      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1, round: 1} =
               newest_run(work_item)

      refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))

      # plan-the-build passes and handles the answer; a later stopped run reruns alone.
      work_item = reload(work_item) |> end_run!(verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)
      work_item = end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})
      work_item = round!(scope, work_item, nil)
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)
      refute Enum.any?(runs(work_item), &(&1.workflow == "triage-review"))
    end

    test "the spend's workflow is triage-review for an act with a note or a comment", %{
      scope: scope
    } do
      # At Build's gate: Request changes and a move into Build.
      work_item = at_build_gate!(scope)
      assert Stages.starts_in(work_item, :request_changes) == :none

      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "triage-review", "Build"}

      assert Stages.starts_in(work_item, {:move, @build}) == {:run, "implement-changes", "Build"}

      assert Stages.starts_in(work_item, {:move, @build}, true) ==
               {:run, "triage-review", "Build"}

      # At the round limit: Run another round, with and without a note.
      work_item = round_limit_item!(scope)
      assert Stages.starts_in(work_item, :another_round) == {:run, "implement-changes", "Build"}
      assert Stages.starts_in(work_item, :another_round, true) == {:run, "triage-review", "Build"}
      assert Stages.starts_in(work_item, :accept, true) == Stages.starts_in(work_item, :accept)

      # Questions with no escalation: answers alone, and answers with a comment.
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      assert Stages.starts_in(work_item, :next_run) == {:run, "plan-the-build", "Build"}
      assert Stages.starts_in(work_item, :next_run, true) == {:run, "triage-review", "Build"}

      # An answer to an escalation's question.
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", true))
      assert %Escalation{resolved_at: nil} = escalation(work_item)
      assert Stages.starts_in(work_item, :next_run) == {:run, "triage-review", "Build"}
    end

    # Explore; Shape with the gate none and no workflow, which approves itself when it is
    # entered; Build, whose triage-review runs on new feedback. The work item in Build,
    # which ran implement-changes.
    defp in_build_after_shape_none!(scope) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"gate" => %{"kind" => "none"}}),
        stage(@build, "Build", [
          %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
          %{"workflow" => "implement-changes"}
        ])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)
      assert %DispatchRun{workflow: "implement-changes", stage_id: @build} = newest_run(work_item)
      work_item
    end

    # The note of a move closes when the stage the move went to is approved: Shape approves
    # itself, so Build reads no feedback.
    test "a move with a note into a stage that approves itself starts the run the dialog reads",
         %{scope: scope} do
      work_item = in_build_after_shape_none!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      before = newest_run(work_item)

      starts = Stages.starts_in(work_item, {:move, @shape}, true)

      {:ok, moved} =
        Stages.move(scope, work_item, @shape, "Use the new format.", expect_stage: @build)

      assert %DispatchRun{workflow: "implement-changes", stage_id: @build} =
               run = newest_run(moved)

      assert run.id != before.id
      assert starts == {:run, "implement-changes", "Build"}
    end

    # The note of the escalation's Move back is the escalation's, which closes only when
    # Build is approved: Build reads it as feedback after Shape approves itself.
    test "the escalation's Move back with a note into a stage that approves itself starts the run the dialog reads",
         %{scope: scope} do
      work_item =
        in_build_after_shape_none!(scope)
        |> end_run!(verdict("escalate", [again("A server check reads it.")]))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      starts = Stages.starts_in(work_item, {:move_back, @shape}, true)

      {:ok, moved} =
        Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, "Use the new format.",
          expect_stage: @build
        )

      assert %DispatchRun{workflow: "triage-review", stage_id: @build} = newest_run(moved)
      assert starts == {:run, "triage-review", "Build"}
    end

    # The escalation's Move back to Build itself, at Build's second entry: Build starts
    # again at its first entry, round 1, where triage-review reads the note. Explore and
    # Shape keep their approvals, outputs and runs, and nothing runs there.
    test "the escalation's Move back to the escalated stage starts it at its first entry, round 1",
         %{scope: scope} do
      work_item =
        in_build_after_shape_none!(scope)
        |> end_run!(verdict("escalate", [again("A server check reads it.")]))

      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 1} = work_item
      %Escalation{id: escalation_id} = escalation(work_item)

      earlier = fn work_item ->
        approvals =
          from(d in GateDecision,
            as: :decision,
            where: d.work_item_id == ^work_item.id and d.stage_id in [@explore, @shape],
            select: {d.stage_id, d.id}
          )
          |> Apiary.Stages.Withdrawals.counted(work_item)
          |> Repo.all()
          |> Enum.sort()

        confirmations =
          Repo.all(
            from [confirmation: c] in Apiary.Stages.Withdrawals.confirmations(),
              where: c.work_item_id == ^work_item.id,
              select: c.id
          )

        runs = for r <- runs(work_item), r.stage_id in [@explore, @shape], do: r.id
        {approvals, confirmations, runs, versions(work_item, "proposal")}
      end

      before = earlier.(work_item)

      assert {[{@shape, _shape}, {@explore, _explore}], [_confirmed], [_explored], [_proposal]} =
               before

      starts = Stages.starts_in(work_item, {:move_back, @build}, true)

      {:ok, moved} =
        Stages.resolve_escalation(scope, work_item, {:move_back, @build}, "Check the server.",
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0, stage_round: 1} =
               reload(moved)

      assert %DispatchRun{workflow: "triage-review", stage_id: @build, round: 1} =
               newest_run(moved)

      assert starts == {:run, "triage-review", "Build"}

      assert %Escalation{resolution: :move_back, note: "Check the server."} =
               Repo.get!(Escalation, escalation_id)

      assert earlier.(reload(moved)) == before
    end
  end

  describe "the ids of answers and of the comment of Run another round" do
    # A version of the walkthrough that the newest run of the work item pushes with
    # `decision`, as the run API does.
    defp push_with(work_item, decision) do
      work_item = reload(work_item)

      Stages.Artifacts.push(
        {:run, newest_run(work_item)},
        work_item,
        "walkthrough",
        [file_of("walkthrough", "# Walkthrough")],
        stage_id: work_item.stage_id,
        decision: decision
      )
    end

    defp walkthroughs(work_item),
      do: Enum.filter(Stages.artifact_index(reload(work_item)), &(&1.type == "walkthrough"))

    # The id `Apiary.Explore.Given` would make for the comment of the newest move, had it
    # one.
    defp comment_id_of_newest_move(work_item) do
      %{id: event, data: %{"review_comment" => comment}} =
        work_item.id |> Explore.events() |> Enum.filter(&(&1.kind == :answered)) |> List.last()

      Apiary.PublicId.derive("rc", event <> ":" <> comment)
    end

    test "an answer has an id, the same at every read, that a push takes as its decision",
         %{scope: scope} do
      feedback_process!(scope)
      %{scope: member} = member_fixture(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))

      {:ok, _} =
        WorkItems.answer(member, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      member_id = member.user.id

      assert [%{kind: :answer, id: "an_" <> _ = id, user_id: ^member_id, inserted_at: at}] =
               Stages.notes(reload(work_item))

      assert Apiary.PublicId.valid?("an", id)
      assert [%{id: ^id}] = Stages.notes(reload(work_item))

      # The version has the answer as its decision, at the answer's time, by the member.
      assert {:ok, %{decision_id: ^id}} = push_with(work_item, id)
      assert [%{versions: [%{decision: ^id, decision_at: ^at}]}] = walkthroughs(work_item)
      assert Stages.Notes.writers(work_item.id, [id]) == %{id => member_id}
    end

    test "a withdrawal takes an answer's id as its decision", %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))

      {:ok, _} =
        WorkItems.answer(scope, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      assert [%{id: "an_" <> _ = id, inserted_at: at}] = Stages.notes(reload(work_item))
      {:ok, _version} = push_with(work_item, nil)
      work_item = reload(work_item)

      assert Artifacts.withdraw({:run, newest_run(work_item)}, work_item, "walkthrough",
               stage_id: work_item.stage_id,
               decision: "an_0000000000000000"
             ) == {:error, {:unknown_decision, "an_0000000000000000"}}

      assert {:ok, %{withdrawn: true, decision_id: ^id}} =
               Artifacts.withdraw({:run, newest_run(work_item)}, work_item, "walkthrough",
                 stage_id: work_item.stage_id,
                 decision: id
               )

      assert [%{versions: [%{withdrawn: true, decision: ^id, decision_at: ^at}, %{number: 1}]}] =
               walkthroughs(work_item)
    end

    test "the check of an answer's id on a work item with no answer reads no file", %{
      scope: scope
    } do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      refute Enum.any?(Explore.events(work_item.id), &(&1.kind == :answered))

      {%{files: [file]}, _document} = Apiary.Explore.Questions.newest(reload(work_item))
      {:ok, path} = Artifacts.open_file(file)
      File.rm!(path)

      # The questions file is not read, so its loss is no 503: the check of a push
      # (`Notes.find/2`) finds no note.
      for id <- ["an_0123456789abcdef", "rc_0123456789abcdef"] do
        assert Stages.Notes.find(work_item.id, id) == nil
      end
    end

    test "a push with an answer's id is store_unavailable when the questions cannot be read",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))

      {:ok, _} =
        WorkItems.answer(scope, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      assert [%{id: "an_" <> _ = id}] = Stages.notes(reload(work_item))

      {%{files: [file]}, _document} = Apiary.Explore.Questions.newest(reload(work_item))
      {:ok, path} = Artifacts.open_file(file)
      File.rm!(path)

      assert push_with(work_item, id) == {:error, :store_unavailable}

      # No version was stored. The index a run reads refuses too while the file is away.
      assert [] = for(a <- Artifacts.list(reload(work_item)), a.type == "walkthrough", do: a)
      assert_raise Stages.QuestionsUnreadable, fn -> walkthroughs(work_item) end
    end

    test "a push with a comment's id is store_unavailable when the review comments cannot " <>
           "be read",
         %{scope: scope} do
      work_item = at_build_gate!(scope)

      {:ok, _} =
        WorkItems.another_round(scope, work_item, newest_run(work_item).attempt, %{
          comment: "Rename the export button."
        })

      assert [%{id: "rc_" <> _ = id}] = Stages.notes(reload(work_item))

      {%{files: [file]}, _document} = Apiary.Explore.ReviewComments.newest(reload(work_item))
      {:ok, path} = Artifacts.open_file(file)
      File.rm!(path)

      assert push_with(work_item, id) == {:error, :store_unavailable}
      assert walkthroughs(work_item) == []
    end

    test "the check of a made-up answer's id on a work item with an answer reads no file",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))

      {:ok, _} =
        WorkItems.answer(scope, work_item, newest_run(work_item).attempt, %{"1" => "PDF."})

      assert [%{id: "an_" <> _ = id}] = Stages.notes(reload(work_item))
      [event] = for %{kind: :answered} = event <- Explore.events(work_item.id), do: event

      {%{files: [file]}, _document} = Apiary.Explore.Questions.newest(reload(work_item))
      {:ok, path} = Artifacts.open_file(file)
      File.rm!(path)

      # No move's event makes these ids: an unknown id, the id of a question the move did
      # not answer, and a comment's id from a move with no comment. The files are not
      # read, so their loss is no 503.
      for made_up <- [
            "an_0123456789abcdef",
            Apiary.PublicId.derive("an", event.id <> ":q9"),
            Apiary.PublicId.derive("rc", event.id <> ":c1")
          ] do
        assert Stages.Notes.find(work_item.id, made_up) == nil
      end

      # The answer's id is one, so the check reads the files.
      assert Stages.Notes.find(work_item.id, id) == {:error, :store_unavailable}
    end

    test "the comment of Run another round with no escalation open has an id that a push takes",
         %{scope: scope} do
      work_item = at_build_gate!(scope)

      {:ok, _} =
        WorkItems.another_round(scope, work_item, newest_run(work_item).attempt, %{
          comment: "Rename the export button."
        })

      user_id = scope.user.id

      assert [
               %{
                 kind: :answer,
                 comment: true,
                 id: "rc_" <> _ = id,
                 user_id: ^user_id,
                 inserted_at: at
               }
             ] = Stages.notes(reload(work_item))

      assert Apiary.PublicId.valid?("rc", id)
      assert [%{id: ^id}] = Stages.notes(reload(work_item))
      assert {:ok, %{decision_id: ^id}} = push_with(work_item, id)
      assert [%{versions: [%{decision: ^id, decision_at: ^at}]}] = walkthroughs(work_item)
      assert Stages.Notes.writers(work_item.id, [id]) == %{id => user_id}
    end

    test "an answer and a comment in one move are two notes with two ids; another work " <>
           "item's are refused",
         %{scope: scope} do
      feedback_process!(scope)
      other = in_build!(scope) |> end_run!(asking("Which export format?", false))
      refute escalation(other)

      {:ok, _} =
        WorkItems.another_round(scope, other, newest_run(other).attempt, %{
          answers: [%{"id" => "q1", "option" => nil, "note" => "PDF."}],
          comment: "Name the file by date."
        })

      assert [
               %{kind: :answer, comment: false, id: "an_" <> _ = answer, note: "PDF."},
               %{kind: :answer, comment: true, id: "rc_" <> _ = comment}
             ] = Stages.notes(reload(other))

      # The work item's run may not send the other work item's answer or comment.
      work_item = in_build!(scope)

      for id <- [answer, comment, "an_0000000000000000", "rc_0000000000000000", "an_x"] do
        assert push_with(work_item, id) == {:error, {:unknown_decision, id}}
      end

      assert walkthroughs(work_item) == []
    end

    test "the comment of a round that resolves an open escalation has an id too",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", true))
      assert %Escalation{resolved_at: nil} = open = escalation(work_item)

      {:ok, _} =
        WorkItems.another_round(scope, work_item, newest_run(work_item).attempt, %{
          answers: [%{"id" => "q1", "option" => nil, "note" => "PDF."}],
          comment: "Name the file by date."
        })

      # The round resolves the escalation with no note, so the comment is no escalation's
      # note: it has its id.
      assert %Escalation{resolution: :another_round, note: nil} = Repo.get!(Escalation, open.id)

      assert [
               %{comment: false, id: "an_" <> _},
               %{comment: true, id: "rc_" <> _ = id, note: "Name the file by date."}
             ] = Stages.notes(reload(work_item))

      assert {:ok, %{decision_id: ^id}} = push_with(work_item, id)
    end

    test "at an escalated stage, Run another round's text is the escalation's note, es_",
         %{scope: scope} do
      feedback_process!(scope)
      at_limit = round_limit_item!(scope)

      stopped =
        in_build!(scope) |> end_run!(nil, %{exit_state: "failed", outcome_state: "failed"})

      for work_item <- [at_limit, stopped] do
        assert %WorkItem{stage_state: :escalated} = reload(work_item)

        # The Explore tab's round is not open there: the escalation's round is.
        assert WorkItems.another_round(scope, work_item, newest_run(work_item).attempt, %{
                 comment: "Keep the title short."
               }) == {:error, :not_waiting}

        work_item = round!(scope, work_item, "Keep the title short.")

        assert [%{kind: :escalation, id: "es_" <> _, note: "Keep the title short."}] =
                 Stages.notes(reload(work_item))
      end
    end

    test "a review comment on an output and a reply have no id", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _} = WorkItems.review_comment(scope, work_item, 1, "Offer a replacement first.")
      comment = comment_id_of_newest_move(work_item)
      {:ok, _} = WorkItems.send_review_comments(scope, work_item, 1)
      work_item = end_run!(work_item, questions_result(["Which refund?"]))
      {:ok, _} = WorkItems.reply(scope, work_item, 2, "c1", "And name the rule.")
      reply = comment_id_of_newest_move(work_item)

      assert [
               %{comment: true, id: nil, note: "Offer a replacement first."},
               %{comment: true, id: nil, note: "And name the rule."}
             ] = Enum.filter(Stages.notes(reload(work_item)), & &1.comment)

      # The id each would have is no note, so a push refuses it (`Notes.find/2`).
      for id <- [comment, reply], do: assert(Stages.Notes.find(work_item.id, id) == nil)
    end

    test "the database takes an answer's and a comment's id as a version's decision, and no " <>
           "other prefix",
         %{scope: scope} do
      feedback_process!(scope)
      work_item = in_build!(scope)
      {:ok, version} = push_with(work_item, nil)

      set = fn id ->
        Repo.query!("UPDATE artifact_versions SET decision_id = $2 WHERE id = $1", [
          Ecto.UUID.dump!(version.id),
          id
        ])
      end

      for id <- ["an_0123456789abcdef", "rc_0123456789abcdef", "gd_0123456789abcdef", nil] do
        assert %{num_rows: 1} = set.(id)
      end

      for id <- ["cm_0123456789abcdef", "an_0123456789abcde", "rc_0123456789abcdeu", "an"] do
        assert_raise Postgrex.Error, ~r/artifact_versions_decision_id_check/, fn -> set.(id) end
      end
    end
  end

  describe "the track of an approval" do
    @tracks [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast track", "description" => "Skips shaping."}
    ]

    defp offering(ids),
      do: %{"gate" => %{"kind" => "person", "approvers" => "members", "tracks" => ids}}

    # Explore, whose gate offers `explore`, then Shape, whose gate offers `shape`; the
    # process declares the tracks Standard and Fast track.
    defp tracked_process!(scope, explore, shape \\ []) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [
          explore_stage(offering(explore)),
          stage(@shape, "Shape", [], offering(shape))
        ]
      }

      {:ok, version} = Processes.save(scope, scope.workspace, document)
      version
    end

    # The end of a run that pushes a proposal and a verdict that proposes the track `track`.
    defp proposing(track) do
      fn run, registered ->
        proposal_only().(run, registered)

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => "passed", "track" => %{"id" => track, "reason" => "A small change."}},
            stage_id: run.stage_id
          )
      end
    end

    defp proposing_with(track_map) do
      fn run, registered ->
        proposal_only().(run, registered)

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            %{"verdict" => "passed", "track" => track_map},
            stage_id: run.stage_id
          )
      end
    end

    test "a blank reason of a proposed track is nil", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])

      work_item =
        take_in!(scope)
        |> end_run!(proposing_with(%{"id" => "fast-track", "reason" => " "}))

      assert Stages.proposed_track_with_reason(work_item) == %{id: "fast-track", reason: nil}
      assert Stages.proposed_track(work_item) == "fast-track"
    end

    test "no proposed track has no reason", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      assert Stages.proposed_track_with_reason(work_item) == nil
    end

    defp tracks_of(work_item), do: Enum.map(decisions(work_item), & &1.track)

    test "an approval with no track records the gate's first track, and the work item is on it",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())

      assert Stages.proposed_track(work_item) == nil
      assert [%{id: "standard"}, %{id: "fast-track"}] = Stages.offered_tracks(work_item)
      assert Stages.track(work_item) == nil

      assert {:ok, %WorkItem{stage_id: @shape} = moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["standard"]
      assert Stages.track(moved) == "standard"
    end

    test "an approval with no track records the track the run proposed", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))

      assert Stages.proposed_track(work_item) == "fast-track"
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["fast-track"]
      assert Stages.track(moved) == "fast-track"
    end

    test "a run that a member cancelled after it exited completed proposes no track", %{
      scope: scope
    } do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      assert Stages.proposed_track(work_item) == "fast-track"

      {1, _rows} =
        Repo.update_all(
          from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^newest_run(work_item).id),
          set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: scope.user.id]
        )

      assert Stages.proposed_track(work_item) == nil
    end

    test "a run that has not ended proposes its track until a member cancels it", %{
      scope: scope
    } do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      run = newest_run(work_item)

      # The run goes on: it has no exit, and its run of the queue has not ended.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [state: :handed_over, end_cause: nil, result_outcome: nil]
        )

      registered = from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id)

      {1, _rows} =
        Repo.update_all(registered, set: [state: "running", exit_state: nil, exited_at: nil])

      assert Stages.proposed_track(work_item) == "fast-track"

      {1, _rows} =
        Repo.update_all(registered,
          set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: scope.user.id]
        )

      assert Stages.proposed_track(work_item) == nil
    end

    test "a run of a workflow that does not judge proposes no track", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      run = newest_run(work_item)

      # The run's walk read a stack that sets `judges: false` for the run's workflow.
      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [non_judging_workflows: [run.workflow]]
        )

      assert Stages.proposed_track(work_item) == nil
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["standard"]
    end

    test "a run with no harness walk proposes its track, as its workflow judges", %{
      scope: scope
    } do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      run = newest_run(work_item)

      Repo.delete_all(from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id))

      assert Stages.proposed_track(work_item) == "fast-track"
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["fast-track"]
    end

    test "a proposed track that the gate does not offer is not recorded: the first offered is",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))

      # The gate stops offering the track the run proposed, as a later version of the
      # process can.
      version = Processes.version_for(work_item)

      document =
        put_in(version.document, ["stages", Access.at(0), "gate", "tracks"], ["standard"])

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [document: document]
        )

      assert Stages.proposed_track(work_item) == "fast-track"
      assert [%{id: "standard"}] = Stages.offered_tracks(work_item)
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["standard"]
    end

    test "the track a person chooses wins over the proposed track, at the gate and by confirm",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))

      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert tracks_of(moved) == ["standard"]

      other = take_in!(scope) |> end_run!(proposing("standard"))

      assert {:ok, moved} =
               Stages.approve(scope, other, nil, expect_stage: @explore, track: "fast-track")

      assert tracks_of(moved) == ["fast-track"]
    end

    test "a verdict with no track proposes none", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          proposal_only().(run, registered)
          verdict("passed").(run, registered)
        end)

      assert Stages.proposed_track(work_item) == nil
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["standard"]
    end

    test "the track a person chooses is recorded, at the gate and by confirm", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())

      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      assert tracks_of(moved) == ["fast-track"]

      other = take_in!(scope) |> end_run!(understood_result())

      assert {:ok, moved} =
               Stages.approve(scope, other, nil, expect_stage: @explore, track: "fast-track")

      assert tracks_of(moved) == ["fast-track"]
    end

    test "a track the gate does not offer is refused, and nothing is written", %{scope: scope} do
      tracked_process!(scope, ["standard"])
      work_item = take_in!(scope) |> end_run!(understood_result())

      assert WorkItems.confirm(scope, work_item, 1, track: "fast-track") ==
               {:error, {:track_not_offered, "fast-track"}}

      assert Stages.approve(scope, work_item, nil, expect_stage: @explore, track: "express") ==
               {:error, {:track_not_offered, "express"}}

      work_item = reload(work_item)
      assert %{stage_id: @explore, stage_state: :at_gate} = work_item
      assert decisions(work_item) == []
      refute Repo.get_by(Confirmation, work_item_id: work_item.id)
    end

    test "a gate that offers no track refuses one, and records none without one", %{scope: scope} do
      tracked_process!(scope, ["standard"], [])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)
      assert %{stage_id: @shape} = work_item

      assert Stages.offered_tracks(work_item) == []

      assert Stages.approve(scope, work_item, nil, expect_stage: @shape, track: "standard") ==
               {:error, {:track_not_offered, "standard"}}

      assert {:ok, _done} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert tracks_of(work_item) == ["standard", nil]
      assert Stages.track(work_item) == "standard"
    end

    test "a process with no tracks records none, and behaves as before", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())
      assert Stages.offered_tracks(work_item) == []
      assert Stages.proposed_track(work_item) == nil

      assert {:ok, %WorkItem{stage_id: @shape} = moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == [nil]
      assert Stages.track(moved) == nil

      assert Stages.approve(scope, moved, nil, expect_stage: @shape, track: "standard") ==
               {:error, {:track_not_offered, "standard"}}
    end

    test "the database keeps a track to an approval, and a skip to one condition", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      [decision] = decisions(moved)

      fields =
        Map.take(decision, [
          :organisation_id,
          :workspace_id,
          :work_item_id,
          :stage_id,
          :process_version_id
        ])

      error =
        catch_error(
          Repo.insert!(
            struct(
              GateDecision,
              Map.merge(fields, %{
                kind: :request_changes,
                track: "standard",
                inserted_at: DateTime.utc_now()
              })
            )
          )
        )

      assert Exception.message(error) =~ "gate_decisions_track_check"

      skip =
        Map.merge(fields, %{
          take_in: 1,
          stage_entry: 0,
          round: 1,
          workflow: "capture-demos",
          after_attempt: 0,
          inserted_at: DateTime.utc_now()
        })

      for condition <- [%{}, %{input: "spec", track: "standard"}] do
        error = catch_error(Repo.insert!(struct(Stages.Skip, Map.merge(skip, condition))))
        assert Exception.message(error) =~ "stage_skips_condition_check"
      end

      for condition <- [%{input: "spec"}, %{track: "fast-track", negated: true}] do
        assert %Stages.Skip{} = Repo.insert!(struct(Stages.Skip, Map.merge(skip, condition)))
      end
    end

    test "the reads that take what the caller read give what the plain reads give", %{
      scope: scope
    } do
      tracked_process!(scope, ["standard", "fast-track"], ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))

      version = Processes.version_for(work_item)
      artifacts = Artifacts.list(work_item)

      assert Stages.offered_tracks(work_item, version) == Stages.offered_tracks(work_item)
      assert Stages.proposed_track(work_item, artifacts) == "fast-track"

      assert Stages.proposed_track_with_reason(work_item, artifacts) ==
               %{id: "fast-track", reason: "A small change."}

      assert Stages.proposed_track_with_reason(work_item) ==
               Stages.proposed_track_with_reason(work_item, artifacts)

      assert Stages.artifact_index(work_item, artifacts) == Stages.artifact_index(work_item)
      assert Stages.skip_records(work_item).track == nil

      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert Stages.skip_records(moved).track == "standard"

      {:ok, moved} =
        Stages.approve(scope, reload(moved), nil, expect_stage: @shape, track: "fast-track")

      assert Stages.skip_records(moved).track == Stages.track(moved)
      assert Stages.skip_records(moved).track == "fast-track"
    end

    test "a later approval with another track changes the track", %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"], ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert Stages.track(moved) == "standard"

      {:ok, moved} =
        Stages.approve(scope, reload(moved), nil, expect_stage: @shape, track: "fast-track")

      assert Stages.track(moved) == "fast-track"
      assert tracks_of(moved) == ["standard", "fast-track"]
    end

    test "a later approval at Explore's gate with another track changes the track", %{
      scope: scope
    } do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert Stages.track(moved) == "standard"

      {:ok, back} = Stages.move(scope, reload(moved), @explore, nil, expect_stage: @shape)
      assert %{stage_id: @explore} = back

      back = end_run!(back, understood_result())

      {:ok, again} =
        Stages.approve(scope, back, nil, expect_stage: @explore, track: "fast-track")

      assert Stages.track(again) == "fast-track"
      assert tracks_of(again) == ["standard", nil, "fast-track"]
    end
  end

  describe "the record of a track" do
    # `@tracks`, `offering/1`, `tracked_process!/3` and `proposing/1` are the ones of "the
    # track of an approval".

    @fast_track %{"track" => "fast-track"}
    @standard_track %{"track" => "standard"}

    # A process of Explore, Shape (a stage of people, run on Standard only) and a last stage
    # `last`, each with the gate and the conditions of the document.
    defp process_of!(scope, explore, middle, last) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [explore_stage(offering(explore)), middle, last]
      }

      {:ok, version} = Processes.save(scope, scope.workspace, document)
      version
    end

    defp people_stage(id, name, extra \\ %{}), do: stage(id, name, [], extra)

    test "an approval with no track at a later gate keeps the track the work item is on",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"], ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      assert Stages.track(moved) == "fast-track"

      assert {:ok, approved} = Stages.approve(scope, reload(moved), nil, expect_stage: @shape)
      assert tracks_of(approved) == ["fast-track", "fast-track"]
      assert Stages.track(approved) == "fast-track"
    end

    test "with no proposal and a gate that does not offer the current track, the first offered track",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"], ["standard"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      assert {:ok, approved} = Stages.approve(scope, reload(moved), nil, expect_stage: @shape)
      assert tracks_of(approved) == ["fast-track", "standard"]
    end

    # The end of a run that pushes the verdict `verdict`, with the track `track` where given.
    defp verdict_on(verdict, track) do
      fn run, _registered ->
        document =
          Map.merge(
            %{"verdict" => verdict},
            if(track,
              do: %{"track" => %{"id" => track, "reason" => "A small change."}},
              else: %{}
            )
          )

        {:ok, _version} =
          Stages.Artifacts.push_json(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verdict",
            document,
            stage_id: run.stage_id
          )
      end
    end

    test "a track from a run that stopped after its verdict is neither proposed nor recorded",
         %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        stage(
          @shape,
          "Shape",
          [%{"workflow" => "capture-demo"}, %{"workflow" => "verify-a-ticket"}],
          offering(["standard", "fast-track"])
        ),
        people_stage(@build, "Build")
      )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      work_item = reload(work_item)
      assert %DispatchRun{workflow: "capture-demo"} = newest_run(work_item)

      # Run 1 proposes Fast track with passed, then fails: its verdict does not count.
      work_item =
        end_run!(work_item, verdict_on("passed", "fast-track"), %{
          state: "failed",
          exit_state: "failed",
          outcome_state: "failed"
        })

      assert %WorkItem{stage_id: @shape, stage_state: :escalated} = work_item
      assert Stages.proposed_track(work_item) == nil

      # The member accepts, and run 2 passes with no track.
      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict_on("passed", nil))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      assert Stages.proposed_track(work_item) == nil

      # The approval records the track the work item is on, not run 1's.
      assert {:ok, approved} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert tracks_of(approved) == ["standard", "standard"]
    end

    test "a proposal counts from any of the stage's runs: the newest verdict with a track",
         %{scope: scope} do
      loop = %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "shape-it"}]}}

      process_of!(
        scope,
        ["standard", "fast-track"],
        stage(@shape, "Shape", [loop], offering(["standard", "fast-track"])),
        people_stage(@build, "Build")
      )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")

      work_item = reload(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item
      assert Stages.proposed_track(work_item) == nil

      work_item = end_run!(work_item, verdict_on("changes-requested", "fast-track"))
      assert %DispatchRun{attempt: 3} = newest_run(work_item)
      assert Stages.proposed_track(work_item) == "fast-track"

      # The newest run proposes none: the one before it still counts.
      work_item = end_run!(work_item, verdict_on("changes-requested", nil))
      assert Stages.proposed_track(work_item) == "fast-track"

      # A newer proposal replaces it.
      work_item = end_run!(work_item, verdict_on("changes-requested", "standard"))
      assert Stages.proposed_track(work_item) == "standard"
    end

    test "a run of an earlier visit to the stage proposes nothing: the current track counts",
         %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape", offering(["standard", "fast-track"])),
        people_stage(@build, "Build")
      )

      # Explore's run proposes Fast track, and the approval records it.
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)
      assert Stages.track(reload(work_item)) == "fast-track"

      # A later gate records Standard.
      {:ok, at_build} =
        Stages.approve(scope, reload(work_item), nil, expect_stage: @shape, track: "standard")

      assert Stages.track(at_build) == "standard"

      # A person moves the work item back to Explore. Its new run proposes none.
      {:ok, back} = Stages.move(scope, at_build, @explore, nil, expect_stage: @build)
      back = end_run!(back, understood_result())
      assert Stages.proposed_track(back) == nil

      {:ok, again} = Stages.approve(scope, back, nil, expect_stage: @explore)
      assert Enum.map(decisions(again), & &1.track) == ["fast-track", "standard", nil, "standard"]
      assert Stages.track(again) == "standard"
    end

    test "an approval is refused when a verdict of the stage cannot be read from the store",
         %{scope: scope} do
      tracked_process!(scope, ["standard", "fast-track"])
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))

      [file] = hd(versions(work_item, "verdict")).files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)

      assert Stages.approve(scope, work_item, nil, expect_stage: @explore) ==
               {:error, :store_unavailable}

      assert WorkItems.confirm(scope, work_item, 1) == {:error, :store_unavailable}

      work_item = reload(work_item)
      assert %{stage_id: @explore, stage_state: :at_gate} = work_item
      assert decisions(work_item) == []

      # With the file back, the approval records the proposal.
      File.rename!(path <> ".away", path)
      assert {:ok, moved} = WorkItems.confirm(scope, work_item, 1)
      assert tracks_of(moved) == ["fast-track"]
    end

    test "a move forward past a gate that offers tracks records the track an approval would",
         %{scope: scope} do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          people_stage(@shape, "Shape"),
          people_stage(@build, "Build", %{"when" => %{"track" => "fast-track"}})
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      # The proposal is Fast track: the move records it, and the later stage with
      # `when: {track: fast-track}` runs.
      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      {:ok, moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)
      assert [%GateDecision{kind: :move, track: "fast-track"}] = decisions(moved)
      assert Stages.track(moved) == "fast-track"

      {:ok, at_build} = Stages.approve(scope, reload(moved), nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = at_build
      assert Stages.stage_skips(at_build) == []

      # With no proposal the first track is recorded, Standard: the later stage is passed over.
      other = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = Stages.move(scope, other, @shape, nil, expect_stage: @explore)
      assert Stages.track(moved) == "standard"

      {:ok, closed} = Stages.approve(scope, reload(moved), nil, expect_stage: @shape)
      assert %WorkItem{state: :closed} = closed
      assert [%{stage_id: @build, track: "fast-track"}] = Stages.stage_skips(closed)

      # A move back records no track.
      third = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = Stages.move(scope, third, @shape, nil, expect_stage: @explore)
      {:ok, back} = Stages.move(scope, reload(third), @explore, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @explore} = back
      assert Enum.map(decisions(back), & &1.track) == ["standard", nil]
    end

    # The move records the proposed track, Fast track, on which Shape runs write-spec in
    # place of shape-a-ticket.
    test "the read of a move forward past a gate that offers tracks is the run on the track it records",
         %{scope: scope} do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(@shape, "Shape", [
            %{"workflow" => "shape-a-ticket", "unless" => %{"track" => "fast-track"}},
            %{"workflow" => "write-spec"}
          ])
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)

      work_item = take_in!(scope) |> end_run!(proposing("fast-track"))
      starts = Stages.starts_in(work_item, {:move, @shape})

      {:ok, moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)

      assert %DispatchRun{workflow: "write-spec", stage_id: @shape} = newest_run(moved)
      assert starts == {:run, "write-spec", "Shape"}
    end

    test "after a move back, a track that skips a stage the work item went through is refused",
         %{scope: scope} do
      version =
        process_of!(
          scope,
          ["standard", "fast-track"],
          people_stage(@shape, "Shape", %{"when" => @standard_track}),
          people_stage(@build, "Build")
        )

      work_item = take_in!(scope) |> end_run!(understood_result())

      # Before Shape, both tracks are offered.
      assert [%{id: "standard"}, %{id: "fast-track"}] = Stages.offered_tracks(work_item)
      assert Stages.track_offers(work_item, version).skipped == []

      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert %WorkItem{stage_id: @shape} = reload(moved)
      {:ok, back} = Stages.move(scope, reload(moved), @explore, nil, expect_stage: @shape)
      back = end_run!(back, understood_result())
      written = decisions(back)

      assert [%{id: "standard"}] = Stages.offered_tracks(back)

      assert Stages.track_offers(reload(back), version).skipped == [
               %{id: "fast-track", name: "Fast track", stage: "Shape"}
             ]

      refusal = {:error, {:track_skips_entered, "Fast track", "Shape"}}

      assert Stages.approve(scope, back, nil, expect_stage: @explore, track: "fast-track") ==
               refusal

      assert WorkItems.confirm(scope, back, newest_run(back).attempt, track: "fast-track") ==
               refusal

      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = reload(back)
      assert decisions(back) == written
    end

    test "after a move back, a proposed track that skips a stage the work item went through is not recorded",
         %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape", %{"unless" => @fast_track}),
        people_stage(@build, "Build")
      )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      {:ok, back} = Stages.move(scope, reload(moved), @explore, nil, expect_stage: @shape)

      # The run's verdict proposes Fast track, and it is stored.
      back = end_run!(back, proposing("fast-track"))
      assert Stages.proposed_track(back) == "fast-track"

      assert {:ok, again} = Stages.approve(scope, back, nil, expect_stage: @explore)
      assert tracks_of(again) == ["standard", nil, "standard"]
      assert %WorkItem{stage_id: @shape} = reload(again)
    end

    test "a work item taken in again chooses its track afresh", %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape", %{"when" => @standard_track}),
        people_stage(@build, "Build")
      )

      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      assert %WorkItem{stage_id: @shape} = reload(work_item)

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      {:ok, _again} = WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})
      again = work_item |> reload() |> end_run!(understood_result())

      # The take in again left Shape, which the take in before entered: that counts for none.
      assert [%{id: "standard"}, %{id: "fast-track"}] = Stages.offered_tracks(again)

      assert {:ok, approved} =
               Stages.approve(scope, again, nil, expect_stage: @explore, track: "fast-track")

      assert %WorkItem{stage_id: @build} = reload(approved)
    end

    test "a stage that a track passed over does not count: after a move back that track is still offered",
         %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape", %{"when" => @standard_track}),
        people_stage(@build, "Build")
      )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      # Fast track passes Shape over: the work item goes on to Build.
      assert %WorkItem{stage_id: @build} = reload(moved)
      {:ok, back} = Stages.move(scope, reload(moved), @explore, nil, expect_stage: @build)
      back = end_run!(back, understood_result())

      assert [%{id: "standard"}, %{id: "fast-track"}] = Stages.offered_tracks(back)

      assert {:ok, approved} =
               Stages.approve(scope, back, nil, expect_stage: @explore, track: "fast-track")

      assert %WorkItem{stage_id: @build} = reload(approved)
    end

    test "a stage with a track condition reached before any approval recorded a track is passed over",
         %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape", %{"when" => @standard_track}),
        people_stage(@build, "Build")
      )

      # The process changes after it is saved: Explore's gate offers no track, so the
      # approval records none and the work item is on no track at Shape.
      version = Repo.get!(Processes.Version, Processes.current(scope.workspace).id)
      document = put_in(version.document, ["stages", Access.at(0), "gate", "tracks"], [])

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [document: document]
        )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1)

      assert Stages.track(moved) == nil
      assert %WorkItem{stage_id: @build} = reload(moved)

      assert [%{stage_id: @shape, track: "standard", negated: false, approved: nil}] =
               Stages.stage_skips(reload(moved))
    end

    test "a work item taken in again starts with no track, and no stage passed over",
         %{scope: scope} do
      runner_process!(scope)
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)

      assert Stages.track(work_item) == "fast-track"
      assert [%{stage_id: @shape}] = Stages.stage_skips(work_item)

      {:ok, _closed} = WorkItems.close(scope, work_item)
      {:ok, _again} = WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})
      again = reload(work_item)

      assert again.take_in == 2
      assert Stages.track(again) == nil
      assert Stages.stage_skips(again) == []
    end

    test "the last stage passed over closes the work item", %{scope: scope} do
      process_of!(
        scope,
        ["standard", "fast-track"],
        people_stage(@shape, "Shape"),
        people_stage(@build, "Build", %{"when" => @standard_track})
      )

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      {:ok, closed} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)

      assert %WorkItem{state: :closed} = closed
      assert [%{stage_id: @build, track: "standard"}] = Stages.stage_skips(closed)
    end

    test "the records of stages passed over are in the order they were written, to the microsecond",
         %{scope: scope} do
      runner_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)
      [%{stage_id: @shape}] = Stages.stage_skips(work_item)

      Repo.delete_all(from(k in Stages.Skip, where: k.work_item_id == ^work_item.id))

      row = fn stage, at ->
        Repo.insert!(%Stages.Skip{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          stage_id: stage,
          process_version_id: Processes.version_for(work_item).id,
          take_in: work_item.take_in,
          round: 1,
          track: "standard",
          after_attempt: 0,
          inserted_at: at
        })
      end

      # The first was written at 12:00:01.9, the second at 12:00:02.1: as terms, 100000
      # sorts before 900000, so the second would come first.
      row.(@shape, ~U[2025-11-14 12:00:01.900000Z])
      row.(@build, ~U[2025-11-14 12:00:02.100000Z])

      assert [@shape, @build] == Enum.map(Stages.stage_skips(work_item), & &1.stage_id)
    end

    test "two stages in a row passed over, then the third runs", %{scope: scope} do
      verify = "st_m1mqbeywdg"

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          people_stage(@shape, "Shape", %{"when" => @standard_track}),
          people_stage(@build, "Build", %{"unless" => @fast_track}),
          people_stage(verify, "Verify")
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)

      assert %WorkItem{stage_id: ^verify, stage_state: :at_gate} = work_item

      assert [%{stage_id: @shape, negated: false}, %{stage_id: @build, negated: true}] =
               Stages.stage_skips(work_item)
    end

    test "a stage with a condition on an input is passed over without it and runs with it",
         %{scope: scope} do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "spec",
          "base_view" => "document"
        })

      verify = "st_m1mqbeywdg"
      held = %{"when" => %{"input" => "spec"}}

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          explore_stage(),
          people_stage(@shape, "Shape", %{"outputs" => [%{"type" => "spec", "required" => false}]}),
          people_stage(@build, "Build", held),
          people_stage(verify, "Verify", %{"unless" => %{"input" => "spec"}})
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)
      {:ok, done} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)

      # No spec: Build is passed over; Verify, which runs unless a spec exists, runs.
      assert %WorkItem{stage_id: ^verify} = done

      assert [%{stage_id: @build, input: "spec", track: nil, negated: false, approved: nil}] =
               Stages.stage_skips(done)
    end
  end

  describe "the runner on tracks" do
    @fast_track %{"track" => "fast-track"}
    @standard_track %{"track" => "standard"}

    # Explore, whose gate offers Standard and Fast track; Shape, worked by people, which only
    # Standard goes through; Build, whose input `spec` and whose entry `review` Fast track
    # does without.
    defp runner_process!(scope) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "spec",
          "base_view" => "document"
        })

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(@shape, "Shape", [], %{
            "when" => @standard_track,
            "outputs" => [%{"type" => "spec", "required" => false}]
          }),
          stage(
            @build,
            "Build",
            [%{"workflow" => "implement"}, %{"workflow" => "review", "unless" => @fast_track}],
            %{"inputs" => [%{"type" => "spec", "required" => true, "unless" => @fast_track}]}
          )
        ]
      }

      {:ok, version} = Processes.save(scope, scope.workspace, document)
      version
    end

    defp confirmed_on!(scope, track) do
      runner_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)
      reload(work_item)
    end

    test "Fast track passes Shape over and Build runs with no spec", %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")

      assert Stages.track(work_item) == "fast-track"
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %DispatchRun{workflow: "implement", stage_id: @build} = newest_run(work_item)

      # Shape has no gate decision: nobody approved it.
      assert Enum.map(decisions(work_item), & &1.stage_id) == [@explore]

      assert [%{stage_id: @shape, track: "standard", negated: false, input: nil}] =
               Stages.stage_skips(work_item)

      # Build's input is not required on Fast track, so it shows as not required.
      assert [%{type: "spec", required: false, version: nil}] = Stages.inputs(work_item)
    end

    test "Standard goes through Shape, and Build waits for its spec", %{scope: scope} do
      work_item = confirmed_on!(scope, "standard")

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      assert Stages.stage_skips(work_item) == []

      {:ok, built} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build, stage_state: :waiting_inputs} = built
      assert [%{type: "spec", required: true, version: nil}] = Stages.inputs(built)
    end

    test "an entry with an unless on the track is passed over on Fast track, with its reason",
         %{scope: scope} do
      fast = confirmed_on!(scope, "fast-track")
      assert %DispatchRun{workflow: "implement"} = newest_run(fast)

      fast = end_run!(fast, verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = fast

      assert [%{workflow: "review", track: "fast-track", negated: true, input: nil}] =
               Stages.skips(fast)
    end

    test "a person's move runs a stage whatever its condition", %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")
      assert %WorkItem{stage_id: @build} = work_item

      assert {:ok, %WorkItem{stage_id: @shape, stage_state: :at_gate}} =
               Stages.move(scope, work_item, @shape, "Shape it anyway", expect_stage: @build)

      # The stage the move enters is no stage passed over now: its record is gone.
      assert Stages.stage_skips(work_item) == []
    end

    test "a stage passed over twice has one record, which names the newer approval",
         %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")
      assert [%{stage_id: @shape, approved: first}] = Stages.stage_skips(work_item)

      {:ok, back} = Stages.move(scope, work_item, @explore, nil, expect_stage: @build)
      # No record while the work item is back at Explore: Shape is not passed over now.
      assert %WorkItem{stage_id: @explore} = back

      back = end_run!(back, understood_result())

      {:ok, again} =
        Stages.approve(scope, back, nil, expect_stage: @explore, track: "fast-track")

      assert %WorkItem{stage_id: @build} = again
      assert [%{stage_id: @shape, approved: second}] = Stages.stage_skips(again)
      assert second.track_id == "fast-track"
      assert DateTime.compare(second.at, first.at) == :gt
    end

    test "a stage run after a move back and another track has no record of a pass-over",
         %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")
      {:ok, back} = Stages.move(scope, work_item, @explore, nil, expect_stage: @build)
      back = end_run!(back, understood_result())

      {:ok, again} =
        Stages.approve(scope, back, nil, expect_stage: @explore, track: "standard")

      assert %WorkItem{stage_id: @shape} = again
      assert Stages.stage_skips(again) == []
    end

    test "a stage a person moved into and out of before it ran has no record either",
         %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")
      assert [%{stage_id: @shape}] = Stages.stage_skips(work_item)

      {:ok, in_shape} = Stages.move(scope, work_item, @shape, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @shape} = in_shape

      {:ok, out} = Stages.move(scope, in_shape, @build, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build} = out
      assert Stages.stage_skips(out) == []
    end

    test "a later approval at Explore's gate with another track changes the stages after it",
         %{scope: scope} do
      work_item = confirmed_on!(scope, "fast-track")
      assert %WorkItem{stage_id: @build} = work_item

      {:ok, back} = Stages.move(scope, work_item, @explore, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @explore} = back

      back = end_run!(back, understood_result())

      {:ok, again} =
        Stages.approve(scope, back, nil, expect_stage: @explore, track: "standard")

      assert Stages.track(again) == "standard"
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = again
    end

    test "a move from the last gate to the first stage, past a stage the track skips, " <>
           "starts the first stage and keeps the open change request",
         %{scope: scope} do
      release = "st_q4ncz8w2xe"

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "tracks" => @tracks,
          "stages" => [
            explore_stage(offering(["standard", "fast-track"])),
            stage(@shape, "Shape", [], %{"when" => @standard_track}),
            stage(@build, "Build", [%{"workflow" => "implement"}]),
            stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}]),
            stage(release, "Release", [%{"workflow" => "release-a-ticket"}])
          ]
        })

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item =
        for stage_id <- [@build, @verify], reduce: reload(work_item) do
          work_item ->
            work_item = end_run!(work_item, verdict("passed"))
            assert %WorkItem{stage_id: ^stage_id, stage_state: :at_gate} = work_item
            {:ok, next} = Stages.approve(scope, work_item, nil, expect_stage: stage_id)
            next
        end

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: ^release, stage_state: :at_gate} = work_item

      change =
        Apiary.DeliveryFixtures.change_request_fixture(work_item,
          url: "https://git.example.com/example/shop/pull/42"
        )

      shown = Apiary.ChangeRequests.for_details(work_item)
      assert [%{lines: [_line]}] = shown
      before = length(runs(work_item))

      {:ok, moved} =
        Stages.move(scope, work_item, @explore, "Read the cart again.", expect_stage: release)

      # The gate is left with no approval, and Explore's run waits for a machine. The take in
      # goes on.
      assert %WorkItem{stage_id: @explore, stage_state: :running, state: :exploring} = moved
      assert moved.take_in == work_item.take_in
      assert length(runs(work_item)) == before + 1

      assert %DispatchRun{stage_id: @explore, workflow: "explore-a-ticket", state: :waiting} =
               newest_run(moved)

      assert %GateDecision{
               kind: :move,
               stage_id: ^release,
               to_stage_id: @explore,
               note: "Read the cart again.",
               track: nil
             } = List.last(decisions(moved))

      refute Enum.any?(decisions(moved), &(&1.kind == :approve and &1.stage_id == release))

      # The note goes to Explore's run.
      assert [%{note: "Read the cart again."}] = Stages.notes(moved)

      # No earlier approval counts, Explore's confirmation included, so the next approval at
      # Explore's gate records the track again.
      assert Stages.track(moved) == nil
      moved = end_run!(moved, understood_result())
      assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = moved
      assert %{gate: %{approvals: []}} = Stages.status(moved, scope)

      # The change request stays open and linked.
      assert Repo.reload!(change).state == :open
      assert Apiary.ChangeRequests.for_details(moved) == shown

      # Fast track again passes Shape over, and Build runs again and waits at its gate.
      {:ok, again} =
        Stages.approve(scope, moved, nil, expect_stage: @explore, track: "fast-track")

      assert %WorkItem{stage_id: @build, stage_state: :running} = again

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} =
               end_run!(again, verdict("passed"))
    end

    test "a process with no tracks runs as before", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, moved} = WorkItems.confirm(scope, work_item, 1)

      assert %WorkItem{stage_id: @shape} = moved
      assert Stages.stage_skips(moved) == []
      assert Stages.track(moved) == nil
    end
  end

  describe "a gate none" do
    # A stage with a loop of two workflows and a gate none, as Build, then a stage that
    # reads its outputs, as Verify. `walkthrough` stands for Build's submission.
    defp build_then_verify!(scope, rounds \\ 3) do
      save!(scope, [
        stage(
          @explore,
          "Build",
          [
            %{
              "loop" => %{
                "rounds" => rounds,
                "body" => [
                  %{"workflow" => "implement-changes"},
                  %{"workflow" => "review-changes"}
                ]
              }
            }
          ],
          %{
            "outputs" => [
              %{"type" => "walkthrough", "required" => true},
              %{"type" => "decision-record", "required" => false}
            ],
            "gate" => %{"kind" => "none"}
          }
        ),
        stage(@shape, "Verify", [%{"workflow" => "verify-a-ticket"}], %{
          "inputs" => [
            %{"type" => "walkthrough", "required" => true},
            %{"type" => "decision-record", "required" => false}
          ]
        })
      ])
    end

    # The end of a run that pushes the version `n` of each of `types`, then `verdict`.
    defp pushes(types, n, verdict \\ nil) do
      fn run, registered ->
        for type <- types do
          {:ok, _version} =
            Stages.Artifacts.push(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              type,
              [
                %{filename: "#{type}.md", content_type: "text/markdown", binary: "# #{type} #{n}"}
              ],
              stage_id: run.stage_id
            )
        end

        if verdict, do: verdict(verdict).(run, registered)
      end
    end

    defp version_id(work_item, type, number),
      do: Enum.find(versions(work_item, type), &(&1.number == number)).public_id

    # Build, whose plan-the-build makes the build plan, with a gate none, then Verify, which
    # reads the build plan.
    defp plan_then_verify!(scope) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "build-plan",
          "base_view" => "document"
        })

      save!(scope, [
        stage(@explore, "Build", [%{"workflow" => "plan-the-build"}], %{
          "outputs" => [%{"type" => "build-plan", "required" => true}],
          "gate" => %{"kind" => "none"}
        }),
        stage(@shape, "Verify", [%{"workflow" => "verify-a-ticket"}], %{
          "inputs" => [%{"type" => "build-plan", "required" => true}]
        })
      ])
    end

    test "a Verify run does not withdraw the approved build plan", %{scope: scope} do
      plan_then_verify!(scope)
      work_item = take_in!(scope) |> end_run!(pushes(["build-plan"], 1, "passed"))
      assert %WorkItem{stage_id: @shape} = work_item

      verify = live_stage_run!(work_item, @shape)
      assert %DispatchRun{workflow: "verify-a-ticket"} = verify

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, verify}, work_item, "build-plan", stage_id: @shape)

      assert [%{number: 1, withdrawn: false}] = versions(work_item, "build-plan")
    end

    test "approves the stage workflow's build plan, not a newer one of another workflow",
         %{scope: scope} do
      plan_then_verify!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          pushes(["build-plan"], 1).(run, registered)
          # A session of Verify's workflow, which Build does not run, pushes a newer build plan.
          pushes(["build-plan"], 2).(%{run | workflow: "verify-a-ticket"}, registered)
          verdict("passed").(run, registered)
        end)

      assert [
               %{number: 2, workflow: "verify-a-ticket"},
               %{number: 1, workflow: "plan-the-build"}
             ] = versions(work_item, "build-plan")

      plan = version_id(work_item, "build-plan", 1)

      assert [%GateDecision{kind: :approve, automatic: true, versions: [^plan]}] =
               decisions(work_item)

      assert %WorkItem{stage_id: @shape} = work_item
      assert [%{type: "build-plan", version: %{id: ^plan}}] = Stages.inputs(work_item)
    end

    test "a passed run records an approval of the newest outputs, and Verify's run reads them",
         %{scope: scope} do
      build_then_verify!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(pushes(["walkthrough", "decision-record"], 1))
        |> end_run!(verdict("changes-requested"))
        |> end_run!(pushes(["walkthrough"], 2))

      assert decisions(work_item) == []
      work_item = end_run!(work_item, verdict("passed"))

      walkthrough = version_id(work_item, "walkthrough", 2)
      record = version_id(work_item, "decision-record", 1)

      assert [
               %GateDecision{
                 kind: :approve,
                 stage_id: @explore,
                 user_id: nil,
                 automatic: true,
                 versions: [^walkthrough, ^record]
               }
             ] = decisions(work_item)

      assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item
      assert %DispatchRun{stage_id: @shape, workflow: "verify-a-ticket"} = newest_run(work_item)

      assert [
               %{type: "walkthrough", version: %{id: ^walkthrough, approvals: [approval]}},
               %{type: "decision-record", version: %{id: ^record}}
             ] = Stages.inputs(work_item)

      assert %{automatic: true, user_id: nil, stage_id: @explore} = approval
      # The approval writes no entry in the audit trail: no person acted.
      refute Repo.exists?(
               from e in Entry,
                 where: e.subject_id == ^work_item.id and e.action == "gate.approve"
             )
    end

    test "an accept at the round limit is the approval, recorded with the member", %{
      scope: scope
    } do
      build_then_verify!(scope, 1)

      work_item =
        take_in!(scope)
        |> end_run!(pushes(["walkthrough"], 1))
        |> end_run!(raising(verdict("changes-requested")))

      assert %Escalation{cause: :round_limit} = escalation(work_item)
      assert decisions(work_item) == []

      assert {:ok, %WorkItem{stage_id: @shape, stage_state: :running}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      walkthrough = version_id(work_item, "walkthrough", 1)
      user_id = scope.user.id

      assert [
               %GateDecision{
                 kind: :approve,
                 stage_id: @explore,
                 user_id: ^user_id,
                 automatic: false,
                 versions: [^walkthrough]
               }
             ] = decisions(work_item)

      assert [%{type: "walkthrough", version: %{id: ^walkthrough}}, %{version: nil}] =
               Stages.inputs(work_item)
    end

    test "an accept at a person gate records no approval", %{scope: scope} do
      save!(scope, [
        stage(@explore, "Build", [%{"workflow" => "implement-changes"}], %{
          "outputs" => [%{"type" => "walkthrough", "required" => true}]
        })
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          pushes(["walkthrough"], 1).(run, registered)
          verdict("escalate", [again("Choose the wording.")]).(run, registered)
        end)

      assert %Escalation{cause: :escalate} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore)

      assert decisions(work_item) == []
    end

    test "the approval leaves out a version of a run a member cancelled", %{scope: scope} do
      build_then_verify!(scope)

      cancelled = fn run, registered ->
        pushes(["walkthrough"], 2).(run, registered)

        {1, _rows} =
          Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^registered.id),
            set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: scope.user.id]
          )
      end

      work_item =
        take_in!(scope)
        |> end_run!(pushes(["walkthrough"], 1))
        |> end_run!(verdict("changes-requested"))
        |> end_run!(cancelled)

      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @explore)

      # The next round pushes no walkthrough: the newest one that counts is version 1.
      assert %DispatchRun{workflow: "implement-changes"} = newest_run(work_item)
      work_item = work_item |> end_run!(nil) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @shape} = work_item

      assert Artifacts.cancelled?(
               Enum.find(versions(work_item, "walkthrough"), &(&1.number == 2))
             )

      walkthrough = version_id(work_item, "walkthrough", 1)
      assert [%GateDecision{automatic: true, versions: [^walkthrough]}] = decisions(work_item)
    end
  end

  describe "a work item the runner has not placed" do
    setup %{scope: scope} do
      work_item = take_in!(scope)

      Apiary.StagesFixtures.place_row!(work_item.id, stage_id: nil, stage_state: nil)

      %{work_item: reload(work_item)}
    end

    test "resume returns not_placed", %{work_item: work_item} do
      assert Stages.resume(work_item) == {:error, :not_placed}
    end

    test "check_workflows returns not_placed", %{scope: scope, work_item: work_item} do
      assert Stages.check_workflows(scope, work_item, fn _scope, _workspace -> {:ok, []} end) ==
               {:error, :not_placed}
    end
  end

  describe "inputs and the artifact index" do
    test "the next stage reads the approved version; a newer one with no decision is changed " <>
           "after approval, and no change",
         %{scope: scope} do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"inputs" => [%{"type" => "proposal", "required" => true}]})
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      [proposal] = versions(work_item, "proposal")

      assert reload(work_item).stage_state == :at_gate

      assert [
               %{
                 type: "proposal",
                 required: true,
                 version: %{id: id, writer: :run, approvals: [%{stage_id: @explore}]}
               }
             ] = Stages.inputs(work_item)

      assert id == proposal.public_id

      # A handed-over run at Explore (`live_stage_run!/2`) pushes a newer version with no
      # decision. It is no change: the next stage still reads the approved one.
      stage_version!(work_item, "proposal", a_proposal(), @explore)

      assert [%{id: ^id, decision: nil}] = Enum.map(Stages.inputs(work_item), & &1.version)

      user_id = scope.user.id

      assert [
               %{
                 type: "proposal",
                 stage_id: @explore,
                 approved_version: ^id,
                 changed_after_approval: true,
                 versions: [
                   %{number: 2, approvals: [], files: [_file]},
                   %{
                     id: ^id,
                     number: 1,
                     approvals: [%{user_id: ^user_id, stage_id: @explore}]
                   }
                 ]
               }
             ] = Enum.filter(Stages.artifact_index(work_item), &(&1.type == "proposal"))
    end

    test "a version a cancelled run wrote after an approval is not newer and marks no change",
         %{scope: scope} do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"inputs" => [%{"type" => "proposal", "required" => true}]})
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      [proposal] = versions(work_item, "proposal")
      id = proposal.public_id
      run = live_run!(work_item)

      {:ok, %{number: 2}} =
        Stages.Artifacts.push({:run, run}, work_item, "proposal", a_proposal(),
          stage_id: @explore
        )

      index = fn -> Enum.filter(Stages.artifact_index(work_item), &(&1.type == "proposal")) end
      assert [%{changed_after_approval: true}] = index.()

      cancel_run!(scope, run)

      assert [
               %{
                 stage_id: @explore,
                 approved_version: ^id,
                 changed_after_approval: false,
                 versions: [%{number: 2, cancelled: true}, %{number: 1, cancelled: false}]
               }
             ] = index.()
    end

    test "an input keeps an approved name, as a run cannot withdraw it", %{scope: scope} do
      save!(scope, [
        explore_stage(%{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "walkthrough", "required" => false}
          ]
        }),
        stage(@shape, "Shape", [], %{"inputs" => [%{"type" => "walkthrough", "required" => true}]})
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())
          {:ok, _version} = push_walkthrough(run, "main")
        end)

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      automatic_approval!(work_item)
      [walkthrough] = versions(work_item, "walkthrough")
      assert [%{version: %{id: id}}] = Stages.inputs(work_item)
      assert id == walkthrough.public_id

      # A run of the work item that has not ended cannot withdraw the walkthrough.
      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )

      assert [%{version: %{id: ^id}}] = Stages.inputs(work_item)

      assert [%{versions: [%{number: 1, withdrawn: false}]}] =
               Enum.filter(Stages.artifact_index(work_item), &(&1.type == "walkthrough"))
    end
  end

  describe "inputs after a move to an earlier stage" do
    @verify "st_m1mqbeywdg"

    # Explore, Shape (reads Explore's proposal), Build (makes a walkthrough and a spec) and
    # Verify.
    defp moved_process!(scope) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"inputs" => [%{"type" => "proposal", "required" => true}]}),
        stage(@build, "Build", [], %{
          "outputs" => [
            %{"type" => "walkthrough", "required" => false},
            %{"type" => "acceptance-criteria", "required" => false}
          ]
        }),
        stage(@verify, "Verify", [])
      ])
    end

    defp at_shape_with_proposal!(scope) do
      moved_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)
      assert %WorkItem{stage_id: @shape} = work_item = reload(work_item)
      work_item
    end

    defp at_build!(scope) do
      work_item = at_shape_with_proposal!(scope)
      {:ok, at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build} = at_build
      at_build
    end

    # A version of `type` that a live run of the work item's stage pushes.
    defp add!(work_item, type, name) do
      files = if type == "acceptance-criteria", do: criteria_files(), else: file(name)
      stage_version!(work_item, type, files)
      work_item
    end

    defp move_to!(scope, work_item, stage_id) do
      {:ok, moved} =
        Stages.move(scope, work_item, stage_id, nil, expect_stage: reload(work_item).stage_id)

      moved
    end

    # The marked inputs: the type and the number of the version.
    defp marked(work_item) do
      for %{from: :move, type: type, version: %{number: number}} <- Stages.inputs(work_item),
          do: {type, number}
    end

    defp moves(work_item), do: Enum.filter(decisions(work_item), &(&1.kind == :move))

    defp public_id(work_item, type, number) do
      Enum.find_value(versions(work_item, type), &(&1.number == number && &1.public_id))
    end

    test "a move back lists the newest version of each output of the stage it left", %{
      scope: scope
    } do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      add!(work_item, "walkthrough", "two.md")
      add!(work_item, "acceptance-criteria", "spec.md")
      assert Stages.inputs(work_item) == []

      shape = move_to!(scope, work_item, @shape)
      proposal = public_id(work_item, "proposal", 1)

      assert [
               %{type: "proposal", required: true, version: %{id: ^proposal}} = read,
               %{type: "walkthrough", required: false, from: :move, version: %{number: 2} = one},
               %{
                 type: "acceptance-criteria",
                 required: false,
                 from: :move,
                 version: %{number: 1} = two
               }
             ] = Stages.inputs(shape)

      refute Map.has_key?(read, :from)
      assert one.id == public_id(work_item, "walkthrough", 2)
      assert two.id == public_id(work_item, "acceptance-criteria", 1)
    end

    test "a version made before the work item last entered the stage is not listed", %{
      scope: scope
    } do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "old.md")
      add!(work_item, "acceptance-criteria", "old.md")
      shape = move_to!(scope, work_item, @shape)
      assert marked(shape) == [{"walkthrough", 1}, {"acceptance-criteria", 1}]

      # Shape's gate passes, so Build is entered again; only its spec is made this time.
      end_runs!(shape)
      {:ok, again} = Stages.approve(scope, shape, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build} = again
      add!(again, "acceptance-criteria", "new.md")

      shape = move_to!(scope, again, @shape)
      assert marked(shape) == [{"acceptance-criteria", 2}]
    end

    test "a version made after the work item left the stage is not listed", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      run = live_stage_run!(work_item)
      shape = move_to!(scope, work_item, @shape)

      # A late push into Build by a run that was still running at the move.
      {:ok, late} =
        Stages.Artifacts.push({:run, run}, reload(work_item), "walkthrough", file("late.md"),
          stage_id: @build
        )

      later = DateTime.add(DateTime.utc_now(), 60, :second)

      {1, _rows} =
        Repo.update_all(from(v in "artifact_versions", where: v.public_id == ^late.public_id),
          set: [inserted_at: later]
        )

      assert marked(shape) == [{"walkthrough", 1}]
    end

    test "the rule stops when the stage's gate passes again", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      shape = move_to!(scope, work_item, @shape)
      assert marked(shape) == [{"walkthrough", 1}]

      end_runs!(shape)
      {:ok, again} = Stages.approve(scope, shape, nil, expect_stage: @shape)
      {:ok, verifying} = Stages.approve(scope, again, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @verify} = verifying

      # Back at Shape, Build is not the stage that was left last, and its gate has passed.
      shape = move_to!(scope, verifying, @shape)
      assert marked(shape) == []
    end

    test "each stage a work item left, and not passed since, is listed once", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      add!(work_item, "walkthrough", "two.md")
      shape = move_to!(scope, work_item, @shape)
      end_runs!(shape)
      {:ok, build} = Stages.approve(scope, shape, nil, expect_stage: @shape)
      add!(build, "acceptance-criteria", "spec.md")
      shape = move_to!(scope, build, @shape)
      explore = move_to!(scope, shape, @explore)

      # Build was left twice: its newest departure counts, from its last entry.
      assert marked(explore) == [{"acceptance-criteria", 1}]
      assert [@build, @build] = for(d <- moves(work_item), d.stage_id == @build, do: d.stage_id)
    end

    test "no approval lists a marked version that a run made with no decision", %{
      scope: scope
    } do
      # As `moved_process!/1`, but Build runs a workflow, whose run makes the walkthrough.
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"inputs" => [%{"type" => "proposal", "required" => true}]}),
        stage(@build, "Build", [%{"workflow" => "make-a-small-change"}], %{
          "outputs" => [%{"type" => "walkthrough", "required" => false}]
        }),
        stage(@verify, "Verify", [])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)
      {:ok, at_build} = Stages.approve(scope, reload(work_item), nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build} = at_build

      at_build = end_run!(at_build, pushes_one("walkthrough", "# One", []))
      assert [%{writer: :run, decision_id: nil}] = versions(at_build, "walkthrough")

      shape = move_to!(scope, at_build, @shape)
      assert marked(shape) == [{"walkthrough", 1}]

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.approve(scope, shape, nil, expect_stage: @shape)

      # Shape's two approvals, one for each time Build was entered, list no version.
      assert [[], []] = for(d <- decisions(work_item), d.stage_id == @shape, do: d.versions)

      assert [%{type: "walkthrough", approved_version: nil, versions: [%{approvals: []}]}] =
               Enum.filter(Stages.artifact_index(work_item), &(&1.type == "walkthrough"))
    end

    test "an escalation's move back lists them too", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")

      Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :escalated)

      assert {:ok, %WorkItem{stage_id: @shape} = shape} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, "Not built",
                 expect_stage: @build
               )

      assert marked(shape) == [{"walkthrough", 1}]

      # The resolution is a move like a person's: a `move` decision that names the escalation
      # and has none of its text, which the escalation keeps.
      assert [
               %GateDecision{
                 stage_id: @build,
                 to_stage_id: @shape,
                 note: nil,
                 user_id: user_id,
                 escalation_id: escalation_id
               }
             ] = moves(work_item)

      assert user_id == scope.user.id
      assert %Escalation{id: ^escalation_id} = Repo.get_by(Escalation, work_item_id: work_item.id)

      # The notes list the escalation once, and no entry for the move.
      assert [%{kind: :escalation, note: "Not built"}] =
               Enum.filter(Stages.notes(shape), &(&1.kind in [:move, :escalation]))
    end

    test "a person's move without text is listed in the notes", %{scope: scope} do
      work_item = at_build!(scope)
      shape = move_to!(scope, work_item, @shape)

      assert [%GateDecision{escalation_id: nil, note: nil}] = moves(work_item)

      assert [%{kind: :move, stage_id: @build, note: nil}] =
               Enum.filter(Stages.notes(shape), &(&1.kind in [:move, :escalation]))
    end

    test "a move forward past the stage ends the rule", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      shape = move_to!(scope, work_item, @shape)
      assert marked(shape) == [{"walkthrough", 1}]

      # Past Build without passing its gate, then back again: the first departure is over.
      end_runs!(shape)
      verifying = move_to!(scope, shape, @verify)
      assert marked(verifying) == []
      assert marked(move_to!(scope, verifying, @shape)) == []
    end

    test "a move forward that stops at the stage does not end the rule", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      shape = move_to!(scope, work_item, @shape)
      explore = move_to!(scope, shape, @explore)

      # Explore to Shape is forward but stays before Build.
      assert marked(explore) == [{"walkthrough", 1}]
      assert marked(move_to!(scope, explore, @shape)) == [{"walkthrough", 1}]
    end

    test "a move forward, or a stage entered by a gate, leaves nothing to list", %{scope: scope} do
      work_item = at_shape_with_proposal!(scope)
      build = move_to!(scope, work_item, @build)
      add!(build, "walkthrough", "one.md")
      end_runs!(build)
      {:ok, verifying} = Stages.approve(scope, build, nil, expect_stage: @build)

      assert marked(verifying) == []
      assert Stages.inputs(verifying) == []
    end

    test "a departure of another take in is not read", %{scope: scope} do
      work_item = at_build!(scope)
      add!(work_item, "walkthrough", "one.md")
      shape = move_to!(scope, work_item, @shape)
      assert marked(shape) == [{"walkthrough", 1}]

      {1, _rows} =
        Repo.update_all(
          from(d in GateDecision, where: d.work_item_id == ^work_item.id and d.kind == :move),
          set: [take_in: shape.take_in + 1]
        )

      assert marked(shape) == []
    end

    test "a withdrawn name and a cancelled run's version are not listed", %{scope: scope} do
      work_item = at_build!(scope)
      run = live_run!(work_item)
      files = &if(&1 == "acceptance-criteria", do: criteria_files(), else: file("a.md"))
      push = &Stages.Artifacts.push({:run, &1}, work_item, &2, files.(&2), stage_id: @build)

      {:ok, _version} = push.(run, "walkthrough")
      {:ok, _version} = push.(run, "acceptance-criteria")

      {:ok, _withdrawal} =
        Artifacts.withdraw({:run, run}, work_item, "acceptance-criteria", stage_id: @build)

      cancelled = live_run!(work_item)
      {:ok, _version} = push.(cancelled, "walkthrough")
      cancel_run!(scope, cancelled)

      assert marked(move_to!(scope, work_item, @shape)) == [{"walkthrough", 1}]
    end
  end

  describe "notes" do
    test "are the requests for changes, escalation notes, moves and answers, oldest first",
         %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(questions_result())
      {:ok, _} = WorkItems.answer(scope, work_item, 1, %{"1" => "The sale price", "2" => "Yes"})
      work_item = end_run!(work_item, nil)

      {:ok, _} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Read the cart",
          expect_stage: reload(work_item).stage_id
        )

      work_item = end_run!(work_item, understood_result())
      [proposal] = versions(work_item, "proposal")

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Name the price rule", proposal.public_id,
          expect_stage: reload(work_item).stage_id
        )

      {:ok, _} =
        Stages.move(scope, work_item, @shape, "Shaped enough",
          expect_stage: reload(work_item).stage_id
        )

      user_id = scope.user.id
      proposal_id = proposal.public_id

      assert [
               %{
                 id: "an_" <> _price,
                 kind: :answer,
                 stage_id: @explore,
                 user_id: ^user_id,
                 note: "The sale price"
               },
               %{id: "an_" <> _yes, kind: :answer, note: "Yes"},
               %{
                 id: "es_" <> _escalation,
                 kind: :escalation,
                 stage_id: @explore,
                 user_id: ^user_id,
                 note: "Read the cart"
               },
               %{
                 id: "gd_" <> _request,
                 kind: :request_changes,
                 stage_id: @explore,
                 note: "Name the price rule",
                 artifact_version_id: ^proposal_id
               },
               %{id: "gd_" <> _move, kind: :move, stage_id: @explore, note: "Shaped enough"}
             ] = notes = Stages.notes(work_item)

      # Each id is the row's public id, or for an answer the id made from the member's move,
      # in the shape `Apiary.PublicId` makes, and each note has another.
      for %{id: id} when is_binary(id) <- notes do
        [prefix, _random] = String.split(id, "_")
        assert Apiary.PublicId.valid?(prefix, id)
      end

      assert length(Enum.uniq_by(notes, & &1.id)) == length(notes)
    end

    # Explore, then Shape, Build and Verify, three stages with no workflow, each at a
    # person's gate.
    defp four_stages!(scope, explore_gate \\ %{"kind" => "person", "approvers" => "members"}) do
      save!(scope, [
        explore_stage(%{"gate" => explore_gate}),
        stage(@shape, "Shape", []),
        stage(@build, "Build", []),
        stage(@verify, "Verify", [])
      ])
    end

    defp texts(work_item), do: Enum.map(Stages.notes(work_item), & &1.note)

    # The work item approved at each stage before `stage_id`, at that stage's gate.
    defp approved_up_to!(scope, work_item, stage_id) do
      Enum.reduce_while([@explore, @shape, @build], work_item, fn at, work_item ->
        if at == stage_id do
          {:halt, work_item}
        else
          {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: at)
          {:cont, reload(work_item)}
        end
      end)
    end

    # A run of Explore that stopped: the stage escalates, `run_stopped`.
    defp stopped_run, do: %{exit_state: "failed", outcome_state: "failed"}

    test "Shape's request for changes is gone once Shape is approved again", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      work_item = approved_up_to!(scope, work_item, @verify)
      {:ok, _} = Stages.move(scope, work_item, @shape, "Back to Shape", expect_stage: @verify)

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Split the plan in two", nil,
          expect_stage: @shape
        )

      assert texts(work_item) == ["Back to Shape", "Split the plan in two"]

      # Shape's first approval came before both notes; its second closes both.
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      assert %{stage_id: @build} = reload(work_item)
      assert Stages.notes(work_item) == []
    end

    test "Verify's request for changes stays open until Verify is approved", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      work_item = approved_up_to!(scope, work_item, @verify)

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Show the refund", nil, expect_stage: @verify)

      {:ok, _} = Stages.move(scope, work_item, @build, "Fix the refund", expect_stage: @verify)

      assert [
               %{kind: :request_changes, stage_id: @verify, note: "Show the refund"},
               %{kind: :move, stage_id: @verify, note: "Fix the refund"}
             ] = Stages.notes(work_item)

      # Build's approval closes the move to Build; Verify's request stays.
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      assert %{stage_id: @verify, stage_state: :at_gate} = reload(work_item)
      assert texts(work_item) == ["Show the refund"]

      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @verify)
      assert Stages.notes(work_item) == []
    end

    test "an approval before a note leaves it open", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Name the price rule", nil,
          expect_stage: @explore
        )

      work_item = end_run!(work_item, understood_result())
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      {:ok, _} = Stages.move(scope, work_item, @explore, "Read the cart", expect_stage: @shape)
      work_item = end_run!(work_item, understood_result())

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Keep the coupon", nil, expect_stage: @explore)

      # The approval came before the move and the second request: it closes only the
      # first request.
      assert texts(work_item) == ["Read the cart", "Keep the coupon"]
    end

    test "a note that a finished run already read stays open until its stage is approved",
         %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Name the price rule", nil,
          expect_stage: @explore
        )

      # The next run of Explore reads the note and ends; the note is still listed for the
      # run after it.
      work_item = end_run!(work_item, understood_result())
      assert texts(work_item) == ["Name the price rule"]

      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      assert Stages.notes(work_item) == []
    end

    test "a note that an approval closed stays closed when a newer output reopens the stage",
         %{scope: scope} do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "spec",
          "base_view" => "document"
        })

      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{"outputs" => [%{"type" => "spec", "required" => false}]})
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      work_item = reload(work_item)

      spec = fn text ->
        [%{filename: "spec.md", content_type: "text/markdown", binary: text}]
      end

      stage_version!(work_item, "spec", spec.("## The spec"), @shape)

      end_runs!(work_item)

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Split the plan in two", nil,
          expect_stage: @shape
        )

      assert texts(work_item) == ["Split the plan in two"]

      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert Stages.notes(work_item) == []
      assert Stages.status(work_item).state == :done

      # A newer version of Shape's output, the last stage's, reopens Shape's gate; the
      # closed note stays out.
      stage_version!(work_item, "spec", spec.("## The new spec"), @shape)

      assert [_first, _second] = versions(work_item, "spec")
      assert Stages.status(work_item).state == :at_gate
      assert Stages.notes(work_item) == []
    end

    test "a move closes when the stage it went to is approved, not the one it left",
         %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      {:ok, _} = Stages.move(scope, work_item, @explore, "Read the cart", expect_stage: @shape)

      assert [%GateDecision{kind: :move, stage_id: @shape, to_stage_id: @explore}] =
               Enum.filter(decisions(work_item), &(&1.kind == :move))

      work_item = end_run!(work_item, understood_result())
      assert [%{kind: :move, stage_id: @shape, note: "Read the cart"}] = Stages.notes(work_item)

      # Shape, the stage it left, is not approved again: Explore's approval closes it.
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)

      assert %{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
      assert Stages.notes(work_item) == []
    end

    test "an escalation's note closes when its stage is approved", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(nil, stopped_run())

      {:ok, _} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Read the cart",
          expect_stage: @explore
        )

      work_item = end_run!(work_item, understood_result())
      assert [%{kind: :escalation, stage_id: @explore}] = Stages.notes(work_item)

      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      assert Stages.notes(work_item) == []
    end

    test "the automatic approval of a gate none closes the notes of its stage", %{
      scope: scope
    } do
      four_stages!(scope, %{"kind" => "none"})
      work_item = take_in!(scope) |> end_run!(nil, stopped_run())

      {:ok, _} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Read the cart",
          expect_stage: @explore
        )

      assert texts(work_item) == ["Read the cart"]
      work_item = end_run!(work_item, understood_result())

      assert %{stage_id: @shape} = reload(work_item)

      assert [%GateDecision{kind: :approve, automatic: true, stage_id: @explore, user_id: nil}] =
               decisions(work_item)

      assert Stages.notes(work_item) == []
    end

    test "a move closes when the stage it went to is approved automatically", %{scope: scope} do
      four_stages!(scope, %{"kind" => "none"})
      work_item = take_in!(scope) |> end_run!(understood_result())
      assert %{stage_id: @shape} = reload(work_item)

      {:ok, _} = Stages.move(scope, work_item, @explore, "Read the cart", expect_stage: @shape)
      assert texts(work_item) == ["Read the cart"]

      work_item = end_run!(work_item, understood_result())

      assert %{stage_id: @shape, stage_state: :at_gate} = reload(work_item)
      assert Stages.notes(work_item) == []
    end

    test "an answer closes when its stage is approved after it", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(questions_result())
      {:ok, _} = WorkItems.answer(scope, work_item, 1, %{"1" => "The sale price", "2" => "Yes"})
      work_item = end_run!(work_item, understood_result())

      assert [%{kind: :answer, stage_id: @explore}, %{kind: :answer}] =
               answers = Stages.notes(work_item)

      assert texts(work_item) == ["The sale price", "Yes"]

      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @explore)

      assert %{stage_id: @shape} = reload(work_item)
      assert Stages.notes(work_item) == []

      # A closed answer keeps its id, which a push may still send as its decision.
      for %{id: "an_" <> _ = id, inserted_at: at} <- answers do
        assert Stages.Notes.find(work_item.id, id) == %{id: id, at: at}
      end
    end

    test "a move that resolves an open escalation is one note, the move's", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(nil, stopped_run())
      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      {:ok, _} = Stages.move(scope, work_item, @shape, "Shaped enough", expect_stage: @explore)

      assert %Escalation{resolution: :move_back, note: nil} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert [%{kind: :move, stage_id: @explore, note: "Shaped enough"}] =
               Stages.notes(work_item)

      # The move closes once Shape, the stage it went to, is approved.
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert Stages.notes(work_item) == []
    end

    test "open notes of several stages are listed together, oldest first", %{scope: scope} do
      four_stages!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Name the price rule", nil,
          expect_stage: @explore
        )

      work_item = end_run!(work_item, understood_result())
      {:ok, _} = Stages.move(scope, work_item, @shape, "Shaped enough", expect_stage: @explore)

      {:ok, _} =
        Stages.request_changes(scope, work_item, "Split the plan in two", nil,
          expect_stage: @shape
        )

      assert [
               %{kind: :request_changes, stage_id: @explore},
               %{kind: :move, stage_id: @explore},
               %{kind: :request_changes, stage_id: @shape}
             ] = Stages.notes(work_item)

      # Shape's approval closes the move to Shape and Shape's request; Explore's request
      # stays open, as Explore is not approved after it.
      {:ok, _} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      assert %{stage_id: @build} = reload(work_item)
      assert texts(work_item) == ["Name the price rule"]
    end
  end

  describe "escalations" do
    # A run whose registered run exited failed: the stage escalates, `run_stopped`.
    setup %{scope: scope} do
      work_item =
        take_in!(scope) |> end_run!(nil, %{exit_state: "failed", outcome_state: "failed"})

      %{work_item: work_item}
    end

    test "another round reruns the workflow, with the note", %{
      scope: scope,
      work_item: work_item
    } do
      # Explore has no loop: the workflow runs again in the same round.
      assert {:ok, %WorkItem{stage_state: :running, stage_round: 1}} =
               Stages.resolve_escalation(scope, work_item, :another_round, "Read the sale page",
                 expect_stage: reload(work_item).stage_id
               )

      assert %DispatchRun{attempt: 2, round: 1} = newest_run(work_item)

      assert %Escalation{resolution: :another_round, note: "Read the sale page"} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert Repo.one(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                 select: e.details
             ) == %{
               "change" => "escalation_another_round",
               "stage_id" => @explore,
               "cause" => "run_stopped"
             }
    end

    test "Explore again resolves it as another round", %{scope: scope, work_item: work_item} do
      assert {:ok, _} = WorkItems.explore_again(scope, work_item, 1)
      assert %{stage_state: :running, stage_round: 1} = reload(work_item)

      assert %Escalation{resolution: :another_round} =
               Repo.get_by(Escalation, work_item_id: work_item.id)
    end

    test "accept is refused while a required output is missing, and writes nothing", %{
      scope: scope,
      work_item: work_item
    } do
      # The failed run pushed no proposal, which Explore requires.
      assert Stages.missing_outputs(work_item) == ["proposal"]
      assert Stages.starts_in(work_item, :accept) == :none

      assert Stages.resolve_escalation(scope, work_item, :accept, nil,
               expect_stage: reload(work_item).stage_id
             ) == {:error, :invalid}

      assert %Escalation{cause: :run_stopped, resolution: nil} = escalation(work_item)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)
      assert runs(work_item) |> length() == 1

      refute Repo.exists?(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id
             )
    end

    test "accept counts the run as passed and opens the gate, with every required output", %{
      scope: scope
    } do
      work_item =
        take_in!(scope)
        |> end_run!(understood_result(), %{exit_state: "failed", outcome_state: "failed"})

      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :at_gate, stage_round: 1}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil,
                 expect_stage: reload(work_item).stage_id
               )

      assert %Escalation{resolution: :accept} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert escalation(work_item) == nil
      assert runs(work_item) |> length() == 1
      assert [%{type: "proposal", check: :passed}] = Stages.status(work_item).outputs
    end

    test "accept at the end of the sequence opens the gate", %{scope: scope} do
      save!(scope, [
        explore_stage(%{
          "sequence" => [
            %{"workflow" => "explore-a-ticket"},
            %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "check"}]}}
          ]
        })
      ])

      # Explore's run pushed the proposal; the loop's run asked for changes in its last round.
      work_item = take_in!(scope) |> end_run!(proposal_only())
      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item

      work_item = end_run!(work_item, raising(verdict("changes-requested")))
      assert %Escalation{cause: :round_limit} = escalation(work_item)

      assert {:ok, %WorkItem{stage_state: :at_gate, stage_entry: 2}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil,
                 expect_stage: reload(work_item).stage_id
               )

      assert escalation(work_item) == nil
      assert [%{check: :passed}] = Stages.status(work_item).outputs
    end

    test "Close work item… resolves it as a close, in the audit log too",
         %{scope: scope, work_item: work_item} do
      stage_id = reload(work_item).stage_id
      assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, work_item)

      assert %Escalation{resolution: :close, note: nil, resolved_at: %DateTime{}} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert %{"change" => "escalation_close", "stage_id" => ^stage_id} =
               Repo.one(
                 from e in Entry,
                   where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                   select: e.details
               )
    end

    test "Close work item… resolves it where the process no longer has its stage",
         %{scope: scope, work_item: work_item} do
      stage_id = reload(work_item).stage_id

      # The work item's stage is one its process no longer has.
      Apiary.StagesFixtures.place_row!(work_item.id, stage_id: "st_zzzzzzzzzz")

      assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, reload(work_item))

      assert %Escalation{resolution: :close, resolved_at: %DateTime{}} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert %{"change" => "escalation_close", "stage_id" => ^stage_id} =
               Repo.one(
                 from e in Entry,
                   where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                   select: e.details
               )
    end

    test "a close is no longer an act on the escalation", %{scope: scope, work_item: work_item} do
      assert {:error, :invalid} =
               Stages.resolve_escalation(scope, work_item, :close, nil,
                 expect_stage: reload(work_item).stage_id
               )

      assert %Escalation{resolution: nil} = Repo.get_by(Escalation, work_item_id: work_item.id)
      assert %WorkItem{state: :exploring} = reload(work_item)
    end

    test "move back goes to an earlier stage only", %{scope: scope, work_item: work_item} do
      assert Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, nil,
               expect_stage: reload(work_item).stage_id
             ) ==
               {:error, :not_earlier}

      assert Stages.resolve_escalation(scope, work_item, :accept_all, nil,
               expect_stage: reload(work_item).stage_id
             ) == {:error, :invalid}
    end

    test "is refused with nothing open", %{scope: scope} do
      work_item = take_in!(scope)

      assert Stages.resolve_escalation(scope, work_item, :accept, nil,
               expect_stage: reload(work_item).stage_id
             ) == {:error, :not_escalated}
    end
  end

  describe "work items placed by the migration" do
    # The migration that adds processes places each open work item without the runner:
    # no escalation row, and runs with no place in a stage.
    defp as_placed!(work_item, fields) do
      Repo.update_all(
        from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
        set: [
          stage_id: nil,
          round: nil,
          stage_entry: nil,
          loop_entry: nil,
          workflow: nil,
          machine_type: nil,
          process_version_id: nil
        ]
      )

      Repo.delete_all(from e in Escalation, where: e.work_item_id == ^work_item.id)
      Apiary.StagesFixtures.update_work_item!(work_item.id, fields)
      reload(work_item)
    end

    test "an escalated work item shows its stopped run and takes another round", %{
      scope: scope
    } do
      work_item =
        take_in!(scope)
        |> end_run!(nil)
        |> as_placed!(stage_state: :escalated, stage_round: 1, stage_entry: 0, loop_entry: nil)

      assert %{state: :escalated, escalation: %{cause: :run_stopped, round: 1}} =
               Stages.status(work_item)

      assert {:ok, %WorkItem{stage_state: :running, stage_round: 1}} =
               Stages.resolve_escalation(scope, work_item, :another_round, nil,
                 expect_stage: reload(work_item).stage_id
               )

      assert %Escalation{resolution: :another_round} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert %DispatchRun{attempt: 2, round: 1, stage_id: @explore} = newest_run(work_item)
    end

    test "an escalated work item explores again", %{scope: scope} do
      work_item =
        take_in!(scope)
        |> end_run!(nil)
        |> as_placed!(stage_state: :escalated, stage_round: 1, stage_entry: 0, loop_entry: nil)

      assert {:ok, _work_item} = WorkItems.explore_again(scope, work_item, 1)
      assert %DispatchRun{attempt: 2, round: 1} = newest_run(work_item)
    end

    test "a work item waiting for answers runs again", %{scope: scope} do
      work_item =
        take_in!(scope)
        |> end_run!(questions_result())
        |> as_placed!(
          stage_state: :waiting_answers,
          stage_round: 1,
          stage_entry: 0,
          loop_entry: nil
        )

      assert {:ok, _work_item} = WorkItems.answer(scope, work_item, 1, %{"1" => "a", "2" => "b"})

      assert %DispatchRun{attempt: 2, round: 1, workflow: "explore-a-ticket"} =
               newest_run(work_item)
    end

    test "a confirmed work item at Shape's gate moves on when approved", %{scope: scope} do
      work_item =
        take_in!(scope)
        |> end_run!(understood_result())

      {:ok, _work_item} = Moves.confirm(scope, work_item, 1)

      work_item =
        as_placed!(work_item,
          stage_id: @shape,
          stage_state: :at_gate,
          stage_round: 0,
          stage_entry: 0,
          loop_entry: nil
        )

      assert %{stage: %{id: @shape}, state: :at_gate} = Stages.status(work_item)

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)
    end
  end

  describe "move" do
    test "moves a work item past a stage, with the person and the note", %{scope: scope} do
      work_item = take_in!(scope)

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :at_gate}} =
               Stages.move(scope, work_item, @build, "Skip shaping",
                 expect_stage: reload(work_item).stage_id
               )

      assert Repo.one(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                 select: e.details
             ) == %{
               "change" => "move",
               "from" => @explore,
               "to" => @build,
               "note" => "Skip shaping"
             }

      assert Stages.move(scope, work_item, "st_zzzzzzzzzz", nil,
               expect_stage: reload(work_item).stage_id
             ) == {:error, :unknown_stage}
    end

    test "is refused to a person of another workspace", %{scope: scope} do
      work_item = take_in!(scope)
      other = sign_up_fixture().scope

      assert Stages.move(other, work_item, @build, nil, expect_stage: reload(work_item).stage_id) ==
               {:error, :not_found}
    end
  end

  describe "a page that shows an earlier stage" do
    # Each action names the stage the person's page showed (`expect_stage`). A work item
    # that left that stage, or an action that names none, is refused and nothing changes.
    defp unchanged!(work_item, before) do
      after_ = reload(work_item)

      assert Map.take(after_, [:stage_id, :stage_state, :stage_round, :state]) ==
               Map.take(before, [:stage_id, :stage_state, :stage_round, :state])

      after_
    end

    test "a late approve of Shape does not approve Build", %{scope: scope} do
      work_item = shape_gate_fixture(scope)

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :at_gate}} =
               Stages.approve(scope, work_item, nil, expect_stage: @shape)

      before = reload(work_item)
      count = length(decisions(work_item))

      assert Stages.approve(scope, work_item, nil, expect_stage: @shape) ==
               {:error, :stage_changed}

      assert Stages.approve(scope, work_item, nil) == {:error, :stage_changed}
      unchanged!(work_item, before)
      assert length(decisions(work_item)) == count
    end

    test "request changes, move and resolve are refused for another stage, or none", %{
      scope: scope
    } do
      work_item = shape_gate_fixture(scope)
      before = reload(work_item)

      assert Stages.request_changes(scope, work_item, "x", nil, expect_stage: @explore) ==
               {:error, :stage_changed}

      assert Stages.request_changes(scope, work_item, "x", nil) == {:error, :stage_changed}

      assert Stages.move(scope, work_item, @build, nil, expect_stage: @explore) ==
               {:error, :stage_changed}

      assert Stages.move(scope, work_item, @build, nil) == {:error, :stage_changed}
      unchanged!(work_item, before)

      escalated = take_in!(scope) |> end_run!(nil)
      before = reload(escalated)

      assert Stages.resolve_escalation(scope, escalated, :accept, nil, expect_stage: @shape) ==
               {:error, :stage_changed}

      assert Stages.resolve_escalation(scope, escalated, :accept, nil) ==
               {:error, :stage_changed}

      unchanged!(escalated, before)
      assert %Escalation{resolution: nil} = escalation(escalated)

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.move(scope, work_item, @build, nil, expect_stage: @shape)
    end

    test "a confirmation approves Explore's gate only while the work item is there", %{
      scope: scope
    } do
      work_item = explore_gate_fixture(scope)
      assert Stages.explore_stage_id(work_item) == @explore

      assert Repo.transact(fn ->
               Stages.confirmed(scope, work_item, expect_stage: @shape)
             end) == {:error, :stage_changed}

      assert reload(work_item).stage_state == :at_gate
      assert {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
      assert %{stage_id: @shape} = reload(work_item)
    end

    test "move back to the first stage itself, or a later one, is not earlier", %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(nil)

      for stage_id <- [@explore, @shape] do
        assert Stages.resolve_escalation(scope, work_item, {:move_back, stage_id}, nil,
                 expect_stage: @explore
               ) == {:error, :not_earlier}
      end

      assert %Escalation{resolution: nil} = escalation(work_item)
    end
  end

  describe "the review's rules" do
    test "approving another stage's gate confirms no proposal; a confirmation there is refused",
         %{scope: scope} do
      work_item = explore_gate_fixture(scope)

      {:ok, _moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)
      assert %{stage_id: @shape, stage_state: :at_gate} = reload(work_item)

      assert WorkItems.confirm(scope, reload(work_item), 1) == {:error, :stage_changed}
      assert Repo.get_by(Confirmation, work_item_id: work_item.id) == nil

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.approve(scope, work_item, nil, expect_stage: @shape)

      assert Repo.get_by(Confirmation, work_item_id: work_item.id) == nil

      assert Repo.all(
               from e in Entry,
                 where: e.subject_id == ^work_item.id and e.action == "work_item.confirm",
                 select: e.id
             ) == []
    end

    test "Explore again on an escalated stage needs a listed approver, and records them", %{
      scope: scope
    } do
      member = member_fixture(scope)

      save!(scope, [
        explore_stage(%{
          "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
        })
      ])

      work_item =
        take_in!(scope) |> end_run!(nil, %{exit_state: "failed", outcome_state: "failed"})

      assert reload(work_item).stage_state == :escalated

      assert WorkItems.explore_again(member.scope, work_item, 1) == {:error, :not_approver}
      assert %Escalation{resolution: nil} = escalation(work_item)

      assert {:ok, _} = WorkItems.explore_again(scope, work_item, 1)
      assert %{stage_state: :running, stage_round: 1} = reload(work_item)

      user_id = scope.user.id

      assert %Escalation{resolution: :another_round, resolved_by_id: ^user_id} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert %{"change" => "escalation_another_round", "cause" => "run_stopped"} =
               Repo.one(
                 from e in Entry,
                   where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                   select: e.details
               )
    end

    test "Explore again on an escalated stage with no escalation stored needs a listed approver",
         %{scope: scope} do
      member = member_fixture(scope)

      save!(scope, [
        explore_stage(%{
          "gate" => %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
        })
      ])

      work_item =
        take_in!(scope) |> end_run!(nil, %{exit_state: "failed", outcome_state: "failed"})

      # As the migration placed it: escalated, with no escalation stored.
      Repo.delete_all(from e in Escalation, where: e.work_item_id == ^work_item.id)
      assert reload(work_item).stage_state == :escalated

      assert WorkItems.explore_again(member.scope, work_item, 1) == {:error, :not_approver}
      assert %{stage_state: :escalated} = reload(work_item)
      assert Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id) == []

      assert {:ok, _} = WorkItems.explore_again(scope, work_item, 1)
      assert %{stage_state: :running} = reload(work_item)
      user_id = scope.user.id

      assert %Escalation{resolution: :another_round, resolved_by_id: ^user_id} =
               Repo.get_by(Escalation, work_item_id: work_item.id)
    end

    test "an answer to the last run a placed work item may have runs again", %{
      scope: scope
    } do
      work_item = take_in!(scope)
      run = newest_run(work_item)

      # As the migration placed it: waiting for answers to the last run of the take in.
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id), set: [of: 1])

      work_item = end_run!(work_item, questions_result())
      assert work_item.stage_state == :waiting_answers

      assert {:ok, _work_item} =
               WorkItems.answer(scope, reload(work_item), 1, %{"1" => "Main", "2" => "Spring"})

      assert %{stage_state: :running} = reload(work_item)
      assert %DispatchRun{attempt: 2} = newest_run(work_item)
      refute escalation(work_item)
    end

    test "a note is measured in code points, as the database measures it", %{scope: scope} do
      work_item = explore_gate_fixture(scope)
      # 2,001 letters with a combining accent: 2,001 graphemes, 4,002 code points.
      long = String.duplicate("e\u0301", 2001)

      assert Stages.approve(scope, work_item, long, expect_stage: @explore) ==
               {:error, {:invalid, :note}}

      fits = String.duplicate("e\u0301", 2000)
      assert {:ok, _} = Stages.approve(scope, work_item, fits, expect_stage: @explore)
    end
  end

  describe "the return from Verify to Build (choice 10)" do
    @verify "st_m1mqbeywdg"
    @findings [
      %{"text" => "Criterion 2 is not met: the export has no PDF.", "action" => "run_again"}
    ]

    # `before`, stages before Build, Explore passed over unless given. Build: `first` before
    # a loop of implement-changes and review-changes, gate none.
    # Verify: verify-a-ticket, which returns to Build on changes-requested, at most 2 times.
    defp returning!(scope, first \\ [], before \\ [passed_explore()]) do
      loop = %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
        }
      }

      save!(
        scope,
        before ++
          [
            stage(@build, "Build", first ++ [loop], %{"gate" => %{"kind" => "none"}}),
            stage(@verify, "Verify", [
              %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
            ])
          ]
      )
    end

    # Build's loop passes on its first run, and Verify's run starts.
    defp through_build!(work_item) do
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item
    end

    defp returned(work_item),
      do:
        Repo.all(
          from d in DispatchRun,
            where: d.work_item_id == ^work_item.id and not is_nil(d.returned_to),
            select: d.returned_to
        )

    test "after a member's Move back from the return limit, the entry has its full limit again",
         %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      at_limit = fn work_item ->
        work_item =
          Enum.reduce(1..2, work_item, fn _count, work_item ->
            work_item
            |> end_run!(verdict("changes-requested", @findings))
            |> through_build!()
          end)

        work_item = end_run!(work_item, verdict("changes-requested", @findings))
        assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
        assert %Escalation{cause: :return_limit} = escalation(work_item)
        work_item
      end

      work_item = at_limit.(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, {:move_back, @build}, nil,
          expect_stage: @verify
        )

      # The next changes requested returns the work item, and the limit is reached again
      # only after two more returns.
      work_item = work_item |> reload() |> through_build!() |> at_limit.()
      assert length(returned(work_item)) == 4
    end

    test "changes-requested from a run that stopped returns nothing: Verify escalates", %{
      scope: scope
    } do
      returning!(scope)

      for exit <- @stopped_exits do
        work_item = take_in!(scope) |> through_build!()
        work_item = end_run!(work_item, verdict("changes-requested", @findings), exit)

        assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
        assert %Escalation{cause: :run_stopped, points: points} = escalation(work_item)
        assert points == stopped_points(work_item, exit)
        assert returned(work_item) == []
      end
    end

    test "a verdict in Build's loop from a run that stopped leaves neither the loop nor the stage",
         %{scope: scope} do
      returning!(scope)

      for value <- ["passed", "changes-requested"], exit <- @stopped_exits do
        work_item = take_in!(scope) |> end_run!(verdict(value), exit)

        assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 0} = work_item
        assert %Escalation{cause: :run_stopped, points: points} = escalation(work_item)
        assert points == stopped_points(work_item, exit)
        assert [%DispatchRun{workflow: "implement-changes"}] = runs(work_item)
      end
    end

    test "a first and a second return start Build's loop; a third escalates", %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      for count <- 1..2 do
        work_item = end_run!(work_item, verdict("changes-requested", @findings))

        assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0, loop_entry: 0} =
                 work_item

        assert %DispatchRun{workflow: "implement-changes", stage_id: @build, round: 1} =
                 newest_run(work_item)

        assert returned(work_item) == List.duplicate(@build, count)
        refute escalation(work_item)
        through_build!(work_item)
      end

      work_item = end_run!(reload(work_item), verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
      assert returned(work_item) == [@build, @build]

      assert %Escalation{cause: :return_limit, stage_id: @verify, points: points} =
               escalation(work_item)

      assert points == [
               %{
                 "text" => "Went back 2 times, the limit.",
                 "action" => "run_again",
                 "return_stage" => "Build"
               }
               | @findings
             ]

      assert %{escalation: %{cause: :return_limit, points: ^points}} =
               Stages.status(reload(work_item), scope)
    end

    test "each entry with a return key counts its returns apart from the other entry's", %{
      scope: scope
    } do
      key = %{"stage" => @build, "limit" => 1}

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [%{"workflow" => "implement-changes"}], %{
          "gate" => %{"kind" => "none"}
        }),
        stage(@verify, "Verify", [
          %{"workflow" => "capture-demos", "return" => key},
          %{"workflow" => "verify-a-ticket", "return" => key}
        ])
      ])

      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)

      # capture-demos asks for changes: the work item returns to Build, whose inputs end
      # with capture-demos' verdict, marked from return.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %{type: "verdict", from: :return} = List.last(Stages.inputs(work_item))

      # verify-a-ticket's first return is under its limit of 1, though capture-demos
      # returned once.
      work_item = end_run!(work_item, verdict("passed"))
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      refute escalation(work_item)
      assert returned(work_item) == [@build, @build]

      # A second return of capture-demos is at its limit, and the stage escalates.
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "capture-demos"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    test "a return from Verify's run with no member's note passes over triage-review", %{
      scope: scope
    } do
      returning!(scope, [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}])

      # No feedback at the take in: triage-review is passed over.
      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "implement-changes"} = newest_run(work_item)
      work_item = through_build!(work_item)

      # A return with no note is no feedback: Build starts at its loop.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert Stages.notes(work_item) == []
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "implement-changes", stage_id: @build} = newest_run(work_item)
      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 0
    end

    test "Request changes with a note at Verify's gate returns to Build, whose triage-review reads the note",
         %{scope: scope} do
      feedback = %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}

      loop = %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
        }
      }

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [feedback, loop], %{"gate" => %{"kind" => "none"}}),
        stage(@verify, "Verify", [
          feedback,
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
        ])
      ])

      work_item = take_in!(scope) |> through_build!() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # With a note too, Request changes at Verify's gate returns the work item to Build.
      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "triage-review", "Build"}

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0}} =
               Stages.request_changes(scope, work_item, "Drop the CSV option.", nil,
                 expect_stage: @verify
               )

      assert %DispatchRun{workflow: "triage-review", stage_id: @build, round: 1} =
               newest_run(work_item)

      assert [%{kind: :request_changes, note: "Drop the CSV option."}] =
               Stages.notes(reload(work_item))
    end

    test "a person's Request changes starts Build's first entry and counts no return", %{
      scope: scope
    } do
      returning!(scope, [%{"workflow" => "triage-review"}])
      work_item = take_in!(scope) |> end_run!(verdict("passed")) |> through_build!()
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "triage-review", "Build"}

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0}} =
               Stages.request_changes(scope, work_item, "Drop the CSV option.", nil,
                 expect_stage: @verify
               )

      assert %DispatchRun{workflow: "triage-review", stage_id: @build} = newest_run(work_item)
      assert returned(work_item) == []

      assert [%GateDecision{kind: :request_changes, stage_id: @verify}] =
               Enum.filter(decisions(work_item), &(&1.kind == :request_changes))

      # Two returns of Verify's run still follow before the limit.
      work_item = reload(work_item)

      for count <- 1..2 do
        work_item = work_item |> end_run!(verdict("passed")) |> through_build!()
        work_item = end_run!(work_item, verdict("changes-requested", @findings))
        assert %WorkItem{stage_id: @build, stage_entry: 0} = work_item
        assert %DispatchRun{workflow: "triage-review"} = newest_run(work_item)
        assert length(returned(work_item)) == count
      end

      work_item = reload(work_item) |> end_run!(verdict("passed")) |> through_build!()
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    test "after Run another round at the round limit, the loop runs its full rounds again",
         %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope)

      rounds = fn work_item ->
        Enum.reduce(1..3, work_item, fn round, work_item ->
          assert %DispatchRun{workflow: "implement-changes", round: ^round} =
                   newest_run(work_item)

          review = verdict("changes-requested", [again("The export has no title.")])

          work_item
          |> end_run!(nil)
          |> end_run!(if round == 3, do: raising(review), else: review)
        end)
      end

      work_item = rounds.(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_round: 3} = work_item
      assert %Escalation{cause: :round_limit} = escalation(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      # The loop starts at round 1 and escalates only after its 3 rounds again.
      work_item = rounds.(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_round: 3} = work_item

      assert %Escalation{
               cause: :round_limit,
               points: [%{"text" => "The agent used 3 of 3 review rounds" <> _}]
             } =
               escalation(work_item)

      assert length(Repo.all(from e in Escalation, where: e.work_item_id == ^work_item.id)) == 2
    end

    test "a take in again counts its returns from none", %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      work_item =
        Enum.reduce(1..2, work_item, fn _count, work_item ->
          work_item
          |> end_run!(verdict("changes-requested", @findings))
          |> through_build!()
        end)

      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %Escalation{cause: :return_limit} = escalation(work_item)

      {:ok, _closed} =
        WorkItems.close(scope, work_item)

      item = Repo.get!(Apiary.Sources.Item, work_item.item_id)

      {:ok, _again} =
        WorkItems.take_in_again(scope, item.public_id, %{owner_id: scope.user.id})

      assert %WorkItem{take_in: 2, stage_id: @build} = work_item = reload(work_item)

      # Take in 1's two returns do not count: the changes return the work item to Build.
      work_item = work_item |> through_build!() |> end_run!(verdict("changes-requested"))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert length(returned(work_item)) == 3
    end

    test "the returns count by workflow: a moved workflow keeps its count, another at its place starts from 0",
         %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      work_item =
        work_item
        |> end_run!(verdict("changes-requested", @findings))
        |> through_build!()
        |> end_run!(verdict("changes-requested", @findings))

      assert %WorkItem{stage_id: @build} = work_item
      assert returned(work_item) == [@build, @build]

      # Version 2 keeps Build and puts check-a-ticket, with a return key, at entry 0, where
      # verify-a-ticket was; verify-a-ticket is entry 1.
      %{document: %{"stages" => [explore, build, verify]}} = Processes.current(scope.workspace)
      [entry] = verify["sequence"]
      check = %{"workflow" => "check-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}
      version = save!(scope, [explore, build, %{verify | "sequence" => [check, entry]}])

      work_item = end_run!(reload(work_item), verdict("passed"))
      assert %WorkItem{stage_id: @verify} = work_item
      assert Processes.version_for(work_item).id == version.id
      assert %DispatchRun{workflow: "check-a-ticket"} = newest_run(work_item)

      # The two returns were verify-a-ticket's: check-a-ticket counts from 0 and returns.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      refute escalation(work_item)
      assert returned(work_item) == [@build, @build, @build]

      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "check-a-ticket"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(work_item)

      # verify-a-ticket, moved to entry 1, keeps its two returns and escalates at the limit.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @verify, stage_state: :escalated, stage_entry: 1} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    test "a return to the entry's stage starts the stage again at its first entry and counts",
         %{scope: scope} do
      feedback = %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}

      own = %{
        "workflow" => "write-acceptance-checks",
        "return" => %{"stage" => @build, "limit" => 1}
      }

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [feedback, %{"workflow" => "plan-the-build"}, own], %{
          "gate" => %{"kind" => "none"}
        }),
        stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}])
      ])

      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("changes-requested", @findings))

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1, stage_round: 1} =
               work_item

      assert returned(work_item) == [@build]

      assert [%GateDecision{automatic: true, stage_id: @build, to_stage_id: @build}] =
               Enum.filter(decisions(work_item), &(&1.kind == :move))

      # The return is no feedback: triage-review is passed over, and plan-the-build runs
      # with the verdict as an input.
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      assert %{type: "verdict", from: :return} = List.last(Stages.inputs(work_item))
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)

      # The return counted against the entry's limit of 1: the next changes requested
      # escalates and names Build.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 2} = work_item

      assert %Escalation{cause: :return_limit, points: [limit | @findings]} =
               escalation(work_item)

      assert [limit] == Points.return_limit(1, 1, "Build")
      assert returned(work_item) == [@build]
    end

    test "a return to the entry's stage after a loop starts the loop again at round 1",
         %{scope: scope} do
      loop = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "implement-changes"}]}}

      own = %{
        "workflow" => "write-acceptance-checks",
        "return" => %{"stage" => @build, "limit" => 1}
      }

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [loop, own], %{"gate" => %{"kind" => "none"}}),
        stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}])
      ])

      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "implement-changes", round: 1} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("changes-requested", @findings))

      assert %WorkItem{stage_id: @build, stage_entry: 0, loop_entry: 0, stage_round: 1} =
               work_item

      assert %DispatchRun{workflow: "implement-changes", round: 1} = newest_run(work_item)
      assert returned(work_item) == [@build]

      # The second changes requested is over the entry's limit of 1.
      work_item = work_item |> end_run!(verdict("passed"))
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 1} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    @go_back [
      %{"text" => "A test fails.", "action" => "run_again"},
      %{
        "text" => "Criterion 2 cannot be met as worded.",
        "action" => "go_back",
        "fix" => "Word criterion 2 again."
      }
    ]

    # Build: triage-review on feedback, then a loop of plan-the-build,
    # write-acceptance-checks and review-changes, at most 3 rounds, gate none. `keys` is the
    # return key of the body entries that have one, by workflow. Verify: verify-a-ticket
    # with `verify`.
    defp go_back!(scope, keys, verify \\ %{}) do
      body =
        for name <- ~w(plan-the-build write-acceptance-checks review-changes) do
          Map.merge(
            %{"workflow" => name},
            if(key = keys[name], do: %{"return" => key}, else: %{})
          )
        end

      save!(scope, [
        passed_explore(),
        stage(
          @build,
          "Build",
          [
            %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
            %{"loop" => %{"rounds" => 3, "body" => body}}
          ],
          %{"gate" => %{"kind" => "none"}}
        ),
        stage(@verify, "Verify", [Map.merge(%{"workflow" => "verify-a-ticket"}, verify)])
      ])
    end

    defp changes!(work_item, points \\ nil),
      do: end_run!(work_item, verdict("changes-requested", points))

    test "a go-back from a loop starts the stage again at its first entry, round 1", %{
      scope: scope
    } do
      go_back!(scope, %{"write-acceptance-checks" => %{"stage" => @build, "limit" => 1}})

      # No feedback at the take in: triage-review is passed over. The loop goes round to
      # write-acceptance-checks in its round 2.
      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "plan-the-build", round: 1} = newest_run(work_item)
      work_item = work_item |> changes!() |> changes!(@findings) |> changes!() |> changes!()

      assert %DispatchRun{workflow: "write-acceptance-checks", round: 2} =
               newest_run(work_item)

      assert %WorkItem{stage_entry: 1, loop_entry: 1, stage_round: 2} = work_item
      assert returned(work_item) == []

      work_item = changes!(work_item, @go_back)

      # The go-back is no feedback: triage-review is passed over, and the loop starts at
      # its round 1, with the verdict as an input.
      assert %WorkItem{
               stage_id: @build,
               stage_state: :running,
               stage_entry: 1,
               loop_entry: 0,
               stage_round: 1,
               stage_loop_rounds: rounds
             } = work_item

      assert rounds == %{}
      assert returned(work_item) == [@build]

      assert [%GateDecision{automatic: true, stage_id: @build, to_stage_id: @build}] =
               Enum.filter(decisions(work_item), &(&1.kind == :move))

      assert %DispatchRun{workflow: "plan-the-build", stage_id: @build, round: 1} =
               newest_run(work_item)

      assert %{type: "verdict", from: :return} = List.last(Stages.inputs(work_item))
      refute escalation(work_item)

      # The return counted against the entry's limit of 1: its next go-back escalates,
      # and Move back offers Build first.
      work_item = work_item |> changes!() |> changes!(@go_back)

      assert %WorkItem{
               stage_id: @build,
               stage_state: :escalated,
               stage_entry: 1,
               loop_entry: 1,
               stage_round: 1
             } = work_item

      assert %Escalation{cause: :return_limit, points: [limit | @go_back]} =
               escalation(work_item)

      assert [limit] == Points.return_limit(1, 1, "Build")
      assert returned(work_item) == [@build]

      assert %{escalation: %{cause: :return_limit, return_to: @build}} =
               Stages.status(reload(work_item), scope)
    end

    test "in a loop, changes requested with no go_back point, or on an entry with no key, goes round",
         %{scope: scope} do
      go_back!(scope, %{"write-acceptance-checks" => %{"stage" => @build}})

      # plan-the-build has no key: its go_back point counts as run_again.
      work_item = take_in!(scope) |> changes!(@go_back)
      assert %DispatchRun{workflow: "write-acceptance-checks", round: 1} = newest_run(work_item)

      # write-acceptance-checks has the key, and its verdict has no go_back point.
      work_item = changes!(work_item, @findings)
      assert %DispatchRun{workflow: "review-changes", round: 1} = newest_run(work_item)
      assert %WorkItem{stage_id: @build, stage_entry: 1, loop_entry: 2} = work_item
      assert returned(work_item) == []

      # At the round limit a go_back point that returned nothing counts as a run_again
      # point: with no open blocking finding, the loop is left as passed leaves it.
      work_item =
        Enum.reduce(1..6, work_item, fn _count, work_item -> changes!(work_item) end)

      assert %DispatchRun{workflow: "review-changes", round: 3} = newest_run(work_item)
      work_item = changes!(work_item, @go_back)

      assert escalation(work_item) == nil
      assert returned(work_item) == []
    end

    test "the entries of one loop count their returns apart, and another stage's stay as they are",
         %{scope: scope} do
      key = %{"stage" => @build, "limit" => 1}

      go_back!(
        scope,
        %{"write-acceptance-checks" => key, "review-changes" => key},
        %{"return" => key}
      )

      # write-acceptance-checks goes back once: its limit.
      work_item = take_in!(scope) |> changes!() |> changes!(@go_back)
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      assert returned(work_item) == [@build]

      # review-changes' first go-back is under its limit of 1.
      work_item = work_item |> changes!() |> changes!()
      assert %DispatchRun{workflow: "review-changes", round: 1} = newest_run(work_item)
      work_item = changes!(work_item, @go_back)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      refute escalation(work_item)
      assert returned(work_item) == [@build, @build]

      # Verify's entry returns to Build once, though two runs of Build returned to Build.
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "verify-a-ticket", stage_id: @verify} = newest_run(work_item)
      work_item = changes!(work_item, @findings)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      assert returned(work_item) == [@build, @build, @build]

      # review-changes is at its limit of 1 by its return alone.
      work_item = work_item |> changes!() |> changes!()
      assert %DispatchRun{workflow: "review-changes"} = newest_run(work_item)
      work_item = changes!(work_item, @go_back)

      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 1, loop_entry: 2} =
               work_item

      assert %Escalation{cause: :return_limit, points: [limit | _points]} = escalation(work_item)
      assert [limit] == Points.return_limit(1, 1, "Build")
    end

    # The work item at the return limit of write-acceptance-checks, in Build's loop: one
    # go-back returned it, and the next one is at the limit of 1.
    defp at_loop_return_limit!(scope) do
      go_back!(scope, %{"write-acceptance-checks" => %{"stage" => @build, "limit" => 1}})

      work_item =
        take_in!(scope)
        |> changes!()
        |> changes!(@go_back)
        |> changes!()
        |> changes!(@go_back)

      assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_entry: 1, loop_entry: 1} =
               work_item

      assert %Escalation{cause: :return_limit} = escalation(work_item)
      work_item
    end

    test "Accept as it is at a loop's return limit leaves the loop: Build's gate opens", %{
      scope: scope
    } do
      work_item = at_loop_return_limit!(scope)
      %Escalation{id: escalation_id} = escalation(work_item)

      # The loop is Build's last entry and its gate is none, so the accept is the approval.
      assert {:ok, %WorkItem{stage_id: @verify, stage_state: :running, loop_entry: nil}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      work_item = reload(work_item)

      assert %Escalation{resolution: :accept, cause: :return_limit} =
               Repo.get!(Escalation, escalation_id)

      assert %DispatchRun{workflow: "verify-a-ticket", stage_id: @verify} = newest_run(work_item)
      assert returned(work_item) == [@build]
      refute escalation(work_item)
    end

    test "Move back at a loop's return limit starts the stage again, with the full limit", %{
      scope: scope
    } do
      work_item = at_loop_return_limit!(scope)
      %Escalation{id: escalation_id} = escalation(work_item)

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0}} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @build}, "Plan again.",
                 expect_stage: @build
               )

      work_item = reload(work_item)
      assert %WorkItem{loop_entry: nil, stage_round: 1, stage_loop_rounds: rounds} = work_item
      assert rounds == %{}
      assert %Escalation{resolution: :move_back} = Repo.get!(Escalation, escalation_id)
      refute escalation(work_item)

      # The member's move is feedback, so triage-review runs first; then the loop starts
      # at its round 1, and the entry's next go-back returns again before the limit.
      assert %DispatchRun{workflow: "triage-review", round: 1} = newest_run(work_item)
      work_item = work_item |> end_run!(verdict("passed")) |> changes!()
      assert %DispatchRun{workflow: "write-acceptance-checks", round: 1} = newest_run(work_item)

      work_item = changes!(work_item, @go_back)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      refute escalation(work_item)
      assert returned(work_item) == [@build, @build]

      work_item = work_item |> changes!() |> changes!(@go_back)

      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    test "a go-back counts for its workflow in another version, in a loop and out of it", %{
      scope: scope
    } do
      key = %{"stage" => @build, "limit" => 1}
      go_back!(scope, %{"review-changes" => key})

      # review-changes, the loop's third workflow, goes back once under version 1.
      work_item = take_in!(scope) |> changes!() |> changes!() |> changes!(@go_back)
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      assert returned(work_item) == [@build]

      # Version 2 puts review-changes first in the loop, where plan-the-build was, with
      # the key on both.
      %{document: %{"stages" => [explore, build, verify]}} = Processes.current(scope.workspace)
      [triage, %{"loop" => %{"body" => [plan, checks, review]} = loop}] = build["sequence"]
      plan = Map.put(plan, "return", key)
      moved = %{"loop" => %{loop | "body" => [review, plan, checks]}}
      save!(scope, [explore, %{build | "sequence" => [triage, moved]}, verify])

      # review-changes keeps its return at its new place: when the loop goes round to it,
      # its go-back is at the limit.
      work_item = reload(work_item) |> changes!() |> changes!()
      assert %DispatchRun{workflow: "review-changes"} = newest_run(work_item)
      assert %WorkItem{stage_entry: 1, loop_entry: 0} = work_item
      work_item = changes!(work_item, @go_back)
      assert %WorkItem{stage_state: :escalated, stage_entry: 1, loop_entry: 0} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)

      # plan-the-build, at the place review-changes returned from, counts from 0. A
      # member's answer gave every entry its full limit, so review-changes goes round.
      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      work_item = reload(work_item)
      assert %DispatchRun{workflow: "review-changes"} = newest_run(work_item)
      work_item = changes!(work_item)
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      work_item = changes!(work_item, @go_back)
      assert %WorkItem{stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "review-changes"} = newest_run(work_item)
      refute escalation(work_item)

      # Version 3 removes the loop and keeps the keys: plan-the-build, outside a loop,
      # keeps the return it made in the loop, and its next changes requested is at the limit.
      save!(scope, [explore, %{build | "sequence" => [triage, review, plan, checks]}, verify])

      work_item = end_run!(reload(work_item), verdict("passed"))
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      assert %WorkItem{stage_entry: 2, loop_entry: nil} = work_item

      work_item = changes!(work_item)
      assert %WorkItem{stage_state: :escalated, stage_entry: 2} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)
    end

    test "a cancelled run with changes requested returns nothing and counts no return", %{
      scope: scope
    } do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      cancelled = fn run, registered ->
        verdict("changes-requested", @findings).(run, registered)

        {1, _rows} =
          Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^registered.id),
            set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: scope.user.id]
          )
      end

      work_item = end_run!(work_item, cancelled)
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
      assert %Escalation{cause: :run_stopped} = escalation(work_item)
      assert returned(work_item) == []
    end

    test "accept at the limit opens Verify's gate", %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()

      work_item =
        Enum.reduce(1..2, work_item, fn _count, work_item ->
          work_item
          |> end_run!(verdict("changes-requested", @findings))
          |> through_build!()
        end)

      work_item = end_run!(work_item, verdict("changes-requested", @findings))

      assert {:ok, %WorkItem{stage_id: @verify, stage_state: :at_gate}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @verify)
    end

    test "a save with a return to a later stage, to another stage in a loop, or over 10 fails" do
      document = &%{"schema" => "qory.process/v1", "stages" => &1}
      returning = &%{"workflow" => "check", "return" => Map.merge(%{"stage" => &1}, &2)}

      assert Processes.validate(
               document.([
                 stage(@build, "Build", []),
                 stage(@verify, "Verify", [returning.(@build, %{})])
               ])
             ) == :ok

      assert {:error, [%{path: "#/stages/0/sequence/0/return/stage", error: :return_not_earlier}]} =
               Processes.validate(
                 document.([
                   stage(@build, "Build", [returning.(@verify, %{})]),
                   stage(@verify, "Verify", [])
                 ])
               )

      # A return to the entry's stage saves, in a stage whose runs share one run too.
      for extra <- [%{}, %{"shared_run" => true}] do
        assert Processes.validate(
                 document.([
                   stage(@build, "Build", []),
                   stage(@verify, "Verify", [returning.(@verify, %{})], extra)
                 ])
               ) == :ok
      end

      in_loop = &%{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "plan"}, &1]}}
      verify = &stage(@verify, "Verify", [in_loop.(&1)], &2)

      # In a loop, a return to the entry's stage saves, with a limit too, in a stage whose
      # runs share one run too.
      for key <- [%{}, %{"limit" => 1}, %{"limit" => 10}],
          extra <- [%{}, %{"shared_run" => true}] do
        assert Processes.validate(
                 document.([stage(@build, "Build", []), verify.(returning.(@verify, key), extra)])
               ) == :ok
      end

      # In a loop, a return to any other stage fails: an earlier one, a later one and one
      # the document does not have, each with the one error.
      later = "st_0000000003"
      place = "#/stages/1/sequence/0/loop/body/1/return/stage"

      for to <- [@build, later, "st_zzzzzzzzzz"] do
        assert Processes.validate(
                 document.([
                   stage(@build, "Build", []),
                   verify.(returning.(to, %{}), %{}),
                   stage(later, "Ship", [])
                 ])
               ) == {:error, [%{path: place, error: :return_in_loop_other_stage, detail: nil}]}
      end

      assert ApiaryWeb.StagesLive.Words.refusal(
               %{path: place, error: :return_in_loop_other_stage, detail: nil},
               document.([])
             ) == "In a loop, pick this stage or Do not return."

      for bad <- [%{"limit" => 0}, %{"limit" => 11}] do
        assert {:error, [_ | _] = errors} =
                 Processes.validate(
                   document.([stage(@build, "Build", []), verify.(returning.(@verify, bad), %{})])
                 )

        assert Enum.all?(errors, &(&1.error == :schema))
      end

      assert {:error, [_ | _] = errors} =
               Processes.validate(
                 document.([
                   stage(@build, "Build", []),
                   verify.(%{"workflow" => "check", "return" => %{}}, %{})
                 ])
               )

      assert Enum.all?(errors, &(&1.error == :schema))

      assert {:error, [_ | _] = errors} =
               Processes.validate(
                 document.([
                   stage(@build, "Build", []),
                   stage(@verify, "Verify", [returning.(@build, %{"limit" => 11})])
                 ])
               )

      assert Enum.all?(errors, &(&1.error == :schema))
    end
  end

  describe "a return after a member's accept, and a Move back with no note" do
    @escalated [%{"text" => "The plan needs a member.", "action" => "run_again"}]

    test "a return after a member accepted Build's escalation goes ahead", %{scope: scope} do
      returning!(scope, [%{"workflow" => "plan-the-build"}])
      work_item = take_in!(scope) |> end_run!(verdict("escalate", @escalated))

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      work_item = through_build!(work_item)
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0} = work_item
      assert returned(work_item) == [@build]
    end

    test "a Move back with no note passes over triage-review and lists the escalated run's verdict and verification",
         %{scope: scope} do
      triage = %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      returning!(scope, [triage, %{"workflow" => "plan-the-build"}])
      work_item = take_in!(scope)
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      work_item = work_item |> end_run!(verdict("passed")) |> through_build!()
      work_item = end_run!(work_item, verifying("escalate", "# Criterion 2 fails"))
      assert %Escalation{cause: :escalate} = escalation(work_item)

      verdict = newest_id(work_item, "verdict")
      verification = newest_id(work_item, "verification")

      assert Stages.starts_in(reload(work_item), {:move_back, @build}) ==
               {:run, "plan-the-build", "Build"}

      assert {:ok, %WorkItem{stage_id: @build, stage_entry: 1}} =
               Stages.resolve_escalation(scope, reload(work_item), {:move_back, @build}, nil,
                 expect_stage: @verify
               )

      work_item = reload(work_item)
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      assert from_return(work_item) == [{"verdict", verdict}, {"verification", verification}]
      assert returned(work_item) == []
    end
  end

  describe "a member's accept handles the feedback before it" do
    @triage %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}
    @unclear [%{"text" => "The note is unclear.", "action" => "run_again"}]

    # Build's plan-the-build escalates; Run another round with a comment starts
    # triage-review, which escalates too, and a member accepts it: plan-the-build runs.
    defp triage_accepted!(scope) do
      returning!(scope, [@triage, %{"workflow" => "plan-the-build"}])
      work_item = take_in!(scope) |> end_run!(verdict("escalate", @unclear))

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Keep the title short.",
          expect_stage: @build
        )

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = newest_run(work_item)
      work_item = end_run!(reload(work_item), verdict("escalate", @unclear))

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      reload(work_item)
    end

    defp stopped_round!(scope, work_item, note) do
      work_item = end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})
      assert %WorkItem{stage_state: :escalated} = work_item

      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, note,
          expect_stage: @build
        )

      work_item
    end

    test "after a member accepted triage-review's escalation, Run another round with no comment starts no triage",
         %{scope: scope} do
      work_item = scope |> triage_accepted!() |> then(&stopped_round!(scope, &1, nil))
      assert %DispatchRun{workflow: "plan-the-build", stage_entry: 1} = newest_run(work_item)
      assert Enum.count(runs(work_item), &(&1.workflow == "triage-review")) == 1
    end

    test "a new comment after the accept still starts triage-review", %{scope: scope} do
      work_item =
        scope |> triage_accepted!() |> then(&stopped_round!(scope, &1, "Name the export."))

      assert %DispatchRun{workflow: "triage-review", stage_entry: 0} = newest_run(work_item)
    end

    test "an accept in an earlier take in handles nothing in the next one", %{scope: scope} do
      work_item = triage_accepted!(scope)
      work_item = end_run!(work_item, verdict("escalate", @unclear))

      {:ok, _closed} =
        WorkItems.close(scope, work_item)

      item = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, _again} = WorkItems.take_in_again(scope, item.public_id, %{owner_id: scope.user.id})
      work_item = reload(work_item)

      # Take in 2 starts at Explore, where the open comment of take in 1 starts
      # triage-review; it passes, and Explore's gate none passes the work item on.
      assert %WorkItem{take_in: 2, stage_id: @explore} = work_item
      assert %DispatchRun{workflow: "triage-review", stage_id: @explore} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{take_in: 2, stage_id: @build, stage_state: :running} = work_item

      # The comment is still open, and no run or accept of Build in take in 2 handled it:
      # the accept of take in 1 counts for nothing, and triage-review runs first.
      assert %DispatchRun{workflow: "triage-review", stage_id: @build, stage_entry: 0} =
               newest_run(work_item)
    end
  end

  describe "the findings of a return reach Build as inputs" do
    @verify "st_m1mqbeywdg"
    @findings [%{"text" => "The export has no PDF.", "action" => "run_again"}]

    # Build: a loop of implement-changes and review-changes, gate none. Verify: one run that
    # returns to Build on changes-requested, at most 5 times.
    defp loop_process!(scope) do
      loop = %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
        }
      }

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [loop], %{"gate" => %{"kind" => "none"}}),
        stage(@verify, "Verify", [
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 5}}
        ])
      ])
    end

    # The one file of a verification whose matrix has one row, with `evidence`.
    defp checked(type \\ "verification", evidence),
      do:
        json_file(
          type,
          verification_document(%{
            "matrix" => [%{"criterion" => "ac-1", "state" => "not_met", "evidence" => evidence}]
          })
        )

    # What Verify's run pushes: a verification (unless `nil`), then its verdict.
    defp verifying(verdict, verification) do
      fn run, registered ->
        if verification do
          {:ok, _version} =
            Artifacts.push(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              "verification",
              [checked(verification)],
              name: "main",
              stage_id: run.stage_id
            )
        end

        verdict(verdict, @findings).(run, registered)
      end
    end

    defp in_verify!(scope) do
      loop_process!(scope)
      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item
    end

    # Build's gate passes again and Verify's run starts.
    defp in_verify_again!(work_item) do
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item
    end

    defp returned_by(work_item, verification, entry \\ 0) do
      work_item = end_run!(work_item, verifying("changes-requested", verification))
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: ^entry} = work_item
      work_item
    end

    defp from_return(work_item) do
      for %{from: :return, type: type, required: false, version: %{id: id}} <-
            Stages.inputs(work_item),
          do: {type, id}
    end

    # A decision of a person at `stage_id`, recorded now.
    defp decide!(work_item, kind, stage_id) do
      Repo.insert!(%GateDecision{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Processes.version_for(work_item).id,
        stage_id: stage_id,
        kind: kind,
        take_in: work_item.take_in,
        inserted_at: DateTime.utc_now()
      })
    end

    defp newest_id(work_item, type) do
      work_item |> versions(type) |> Enum.max_by(& &1.number) |> Map.fetch!(:public_id)
    end

    test "a member's Move back from an escalation lists the escalated run's verdict and verification, and counts no return",
         %{scope: scope} do
      work_item = in_verify!(scope)
      work_item = end_run!(work_item, verifying("escalate", "# Criterion 2 fails"))
      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item

      verdict = newest_id(work_item, "verdict")
      verification = newest_id(work_item, "verification")

      assert {:ok, %WorkItem{stage_id: @build, stage_entry: 0}} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @build}, nil,
                 expect_stage: @verify
               )

      work_item = reload(work_item)
      assert from_return(work_item) == [{"verdict", verdict}, {"verification", verification}]
      assert returned(work_item) == []
    end

    test "each run of Build after a return lists the newest verdict and verification",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")

      verdict = newest_id(work_item, "verdict")
      verification = newest_id(work_item, "verification")

      assert [
               %{type: "verdict", required: false, from: :return, version: %{id: ^verdict}},
               %{
                 type: "verification",
                 required: false,
                 from: :return,
                 version: %{id: ^verification}
               }
             ] = Stages.inputs(work_item)

      # The loop's next run of the entry still lists them.
      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert from_return(work_item) == [{"verdict", verdict}, {"verification", verification}]

      # The findings are no person's note.
      assert Stages.notes(work_item) == []
    end

    test "after Build's gate passes, a later run lists none", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      assert [_verdict, _verification] = from_return(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert from_return(work_item) == []

      # A second return of Verify's run lists them again.
      returned = end_run!(work_item, verifying("changes-requested", "# Again"))
      assert %WorkItem{stage_id: @build} = returned
      assert [_verdict, _verification] = from_return(returned)
    end

    test "a work item moved to Build by a person lists none through a return", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      work_item = end_run!(work_item, verdict("passed"))
      assert from_return(work_item) == []

      {:ok, moved} =
        Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

      assert %WorkItem{stage_id: @build} = moved
      assert from_return(moved) == []
    end

    test "after Build and Verify pass, a person's move back to Build lists none of the " <>
           "first return's findings",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      assert [_verdict, _verification] = from_return(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      # The move withdraws Build's approval, which still ends the return's findings.
      {:ok, moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      assert %WorkItem{stage_id: @build} = moved
      assert from_return(moved) == []
    end

    test "a move the stage runner writes out of Build ends none of the return's findings",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      returned = from_return(work_item)
      assert [_verdict, _verification] = returned

      # A move as `runner_move!/4` writes it for a run's return out of Build.
      Repo.insert!(%GateDecision{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Processes.version_for(work_item).id,
        stage_id: @build,
        to_stage_id: @build,
        kind: :move,
        automatic: true,
        take_in: work_item.take_in,
        left_stage_entered_at: work_item.stage_entered_at,
        inserted_at: DateTime.utc_now()
      })

      assert from_return(reload(work_item)) == returned
    end

    test "with no verification, only the verdict is listed", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by(nil)
      verdict = newest_id(work_item, "verdict")

      assert [%{type: "verdict", from: :return, version: %{id: ^verdict}}] =
               Enum.filter(Stages.inputs(work_item), &(&1[:from] == :return))
    end

    test "an approval lists no version through the return", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      assert [_verdict, _verification] = from_return(work_item)

      work_item = end_run!(work_item, verdict("passed"))

      # Build's gate `none` approved twice, with the versions of Build's outputs: none.
      assert [[], []] = for(d <- decisions(work_item), d.stage_id == @build, do: d.versions)

      for type <- ["verdict", "verification"] do
        assert [%{approved_version: nil, versions: versions}] =
                 Enum.filter(Stages.artifact_index(work_item), &(&1.type == type))

        assert Enum.all?(versions, &(&1.approvals == []))
      end
    end

    test "a second return lists the newer versions", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# First")
      first = from_return(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      work_item = returned_by(work_item, "# Second")
      second = from_return(work_item)

      assert [{"verdict", verdict}, {"verification", verification}] = second
      assert verdict == newest_id(work_item, "verdict")
      assert verification == newest_id(work_item, "verification")
      assert second != first
      assert length(versions(work_item, "verification")) == 2
    end

    # The run of Verify that returned the work item to Build last.
    defp returning_run(work_item),
      do:
        Repo.one!(
          from d in DispatchRun,
            where: d.work_item_id == ^work_item.id and d.returned_to == ^@build,
            order_by: [desc: d.returned_at],
            limit: 1
        )

    defp made_by(work_item, type, run) do
      for v <- versions(work_item, type), v.run_id == run.id, do: v.public_id
    end

    test "a return for a criterion that is not met lists the verdict and the verification " <>
           "of the run that returned it",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# First")
      work_item = end_run!(work_item, verdict("passed")) |> returned_by("# Second")
      run = returning_run(work_item)

      # The run wrote a verification with a criterion not met (`checked/2`), then its
      # changes-requested verdict.
      assert [verdict] = made_by(work_item, "verdict", run)
      assert [verification] = made_by(work_item, "verification", run)
      assert length(versions(work_item, "verification")) == 2

      assert from_return(work_item) == [{"verdict", verdict}, {"verification", verification}]
    end

    test "a not-met return whose run pushed the same verification again lists the new " <>
           "version",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Unchanged")
      [first] = versions(work_item, "verification")

      work_item = end_run!(work_item, verdict("passed")) |> returned_by("# Unchanged")
      run = returning_run(work_item)

      # The second push has the same files as the first and is a new version of the run.
      assert [%{number: 1}, %{number: 2} = second] =
               work_item |> versions("verification") |> Enum.sort_by(& &1.number)

      assert second.run_id == run.id and first.run_id != run.id
      assert Enum.map(second.files, & &1.store_key) == Enum.map(first.files, & &1.store_key)

      assert [verdict] = made_by(work_item, "verdict", run)
      assert from_return(work_item) == [{"verdict", verdict}, {"verification", second.public_id}]
    end

    test "a return by a run that made only a verdict lists no verification, though an " <>
           "earlier run of Verify made one",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# First")
      work_item = end_run!(work_item, verdict("passed")) |> returned_by(nil)
      run = returning_run(work_item)

      assert [verdict] = made_by(work_item, "verdict", run)
      assert made_by(work_item, "verification", run) == []
      assert [_first] = versions(work_item, "verification")

      assert from_return(work_item) == [{"verdict", verdict}]
    end

    test "the verdict and the verification of an earlier run of Verify are not listed",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# First") |> in_verify_again!()
      run = newest_run(work_item)
      assert %DispatchRun{stage_id: @verify, returned_to: nil} = run

      # Verify's second run returns the work item to Build before it makes a version.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [returned_to: @build, returned_entry: 0, returned_at: DateTime.utc_now()]
        )

      Apiary.StagesFixtures.place_row!(work_item.id,
        stage_id: @build,
        stage_state: :running,
        stage_entry: 0
      )

      # Verify's first run made a verdict and a verification; the second run made none.
      assert [_first] = for(v <- versions(work_item, "verdict"), v.stage_id == @verify, do: v)
      assert [_first] = versions(work_item, "verification")
      assert made_by(work_item, "verdict", run) == []
      assert from_return(reload(work_item)) == []
    end

    test "a Request changes at Build's gate, and a decision in another stage, end nothing",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      listed = from_return(work_item)
      assert [_verdict, _verification] = listed

      decide!(work_item, :request_changes, @build)
      assert from_return(work_item) == listed

      decide!(work_item, :approve, @verify)
      decide!(work_item, :move, @verify)
      assert from_return(work_item) == listed
    end

    test "an approval of Build, and a move out of Build, end them", %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      assert [_verdict, _verification] = from_return(work_item)

      decide!(work_item, :approve, @build)
      assert from_return(work_item) == []

      # A second return lists the newer versions again, and a move out of Build ends them.
      work_item = in_verify_again!(work_item) |> returned_by("# Second")
      assert [_verdict, _verification] = from_return(work_item)

      decide!(work_item, :move, @build)
      assert from_return(work_item) == []
    end

    test "a later update of the returning run does not change the listed inputs",
         %{scope: scope} do
      work_item = in_verify!(scope) |> returned_by("# Criterion 2 fails")
      listed = from_return(work_item)
      assert [_verdict, _verification] = listed

      run =
        Repo.one!(
          from d in DispatchRun,
            where: d.work_item_id == ^work_item.id and d.returned_to == ^@build
        )

      assert %DateTime{} = run.returned_at

      # The run is written again, long before and long after its return.
      for shift <- [-3600, 3600] do
        {1, _rows} =
          Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
            set: [updated_at: DateTime.add(DateTime.utc_now(), shift, :second)]
          )

        assert from_return(work_item) == listed
      end

      # Build's approval still ends them, whatever the run's last write.
      decide!(work_item, :approve, @build)
      assert from_return(work_item) == []
    end

    # Explore with no workflow and the gate none, then Build, which reads `inputs`, then
    # Verify, which makes a verdict and a verification, the two types that a return lists.
    defp ordered_process!(scope, inputs) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "brief",
          "base_view" => "document"
        })

      loop = %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "implement-changes"}]}}

      verify =
        stage(
          @verify,
          "Verify",
          [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 5}}],
          %{
            "outputs" => [
              %{"type" => "verdict", "required" => false},
              %{"type" => "verification", "required" => false}
            ]
          }
        )

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [loop], %{"gate" => %{"kind" => "none"}, "inputs" => inputs}),
        verify
      ])
    end

    # What Verify's run pushes when it passes: a verification, then a `passed` verdict.
    defp passing(verification) do
      fn run, registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "verification",
            [checked(verification)],
            name: "main",
            stage_id: run.stage_id
          )

        verdict("passed").(run, registered)
      end
    end

    defp typed(work_item),
      do: for(input <- Stages.inputs(work_item), do: {input.type, Map.get(input, :from)})

    test "the inputs list read, then moved, then returned, each version once", %{scope: scope} do
      ordered_process!(scope, [%{"type" => "brief", "required" => false}])
      work_item = take_in!(scope)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      # Verify's first run ends passed, and a person moves the work item back to Build.
      work_item = end_run!(work_item, verdict("passed"))
      work_item = end_run!(work_item, passing("# First"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      first = %{verdict: newest_id(work_item, "verdict"), v: newest_id(work_item, "verification")}

      {:ok, _moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      work_item = reload(work_item) |> through_build!() |> returned_by("# Second")

      second = %{
        verdict: newest_id(work_item, "verdict"),
        v: newest_id(work_item, "verification")
      }

      assert typed(work_item) == [
               {"brief", nil},
               {"verdict", :move},
               {"verification", :move},
               {"verdict", :return},
               {"verification", :return}
             ]

      # The brief has no version; each of the others is listed once.
      ids = for %{version: %{id: id}} <- Stages.inputs(work_item), do: id
      assert length(Enum.uniq(ids)) == 4
      assert ids == [first.verdict, first.v, second.verdict, second.v]
    end

    test "a version that Build already reads is listed once, from the read", %{scope: scope} do
      ordered_process!(scope, [%{"type" => "verification", "required" => false}])
      work_item = take_in!(scope)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      work_item = work_item |> in_verify_again!() |> returned_by("# Criterion 2 fails")
      verification = newest_id(work_item, "verification")
      verdict = newest_id(work_item, "verdict")

      # Explore's gate approved the verification, so Build reads it.
      Repo.insert!(%GateDecision{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Processes.version_for(work_item).id,
        stage_id: @explore,
        kind: :approve,
        versions: [verification],
        take_in: work_item.take_in,
        inserted_at: DateTime.utc_now()
      })

      assert [
               %{type: "verification", version: %{id: ^verification}} = read,
               %{type: "verdict", from: :return, version: %{id: ^verdict}}
             ] = Stages.inputs(work_item)

      refute Map.has_key?(read, :from)
    end

    test "a verification that a move back already lists is not listed again by a return",
         %{scope: scope} do
      ordered_process!(scope, [])
      work_item = take_in!(scope)
      work_item = end_run!(work_item, verdict("passed"))
      work_item = end_run!(work_item, passing("# First"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      first = newest_id(work_item, "verification")

      # A person moves the work item back to Build; Verify's second run makes no
      # verification, so its newest one is still the first.
      {:ok, _moved} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      work_item = reload(work_item) |> through_build!() |> returned_by(nil)
      assert length(versions(work_item, "verification")) == 1
      assert newest_id(work_item, "verification") == first

      assert typed(work_item) == [
               {"verdict", :move},
               {"verification", :move},
               {"verdict", :return}
             ]

      assert [^first] =
               for(
                 %{type: "verification", version: %{id: id}} <- Stages.inputs(work_item),
                 do: id
               )
    end

    # Build: triage-review on feedback, then a loop whose write-acceptance-checks may go
    # back to Build `limit` times. Verify returns to Build. The work item is in Build's loop
    # after Verify's return, which is no feedback, with Verify's verdict and verification as
    # `{type, id}`.
    defp returned_to_go_back_loop!(scope, limit) do
      go_back!(
        scope,
        %{"write-acceptance-checks" => %{"stage" => @build, "limit" => limit}},
        %{"return" => %{"stage" => @build, "limit" => 5}}
      )

      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item = returned_by(work_item, "# Criterion 2 fails", 1)

      {work_item,
       [
         {"verdict", newest_id(work_item, "verdict")},
         {"verification", newest_id(work_item, "verification")}
       ]}
    end

    # plan-the-build goes round, write-acceptance-checks goes back. A return is no
    # feedback, so triage-review is passed over.
    defp go_back_in_build(work_item) do
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      work_item = changes!(work_item)
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)
      changes!(work_item, @go_back)
    end

    test "a go-back in Build's loop after Verify's return lists its verdict first, and " <>
           "Verify's verdict and verification stay",
         %{scope: scope} do
      {work_item, from_verify} = returned_to_go_back_loop!(scope, 2)
      assert from_return(work_item) == from_verify

      work_item = go_back_in_build(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      first = {"verdict", newest_id(work_item, "verdict")}
      assert from_return(work_item) == [first | from_verify]

      # A second go-back replaces the first, as both runs are Build's.
      work_item = go_back_in_build(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      second = {"verdict", newest_id(work_item, "verdict")}
      assert second != first
      assert from_return(work_item) == [second | from_verify]

      # Build's gate passes, and Verify returns again: only that return's versions.
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item = returned_by(work_item, "# Criterion 3 fails", 1)

      assert from_return(work_item) == [
               {"verdict", newest_id(work_item, "verdict")},
               {"verification", newest_id(work_item, "verification")}
             ]
    end

    test "a return to the entry's stage outside a loop, after Verify's return, lists its " <>
           "verdict first, and Verify's verdict and verification stay",
         %{scope: scope} do
      save!(scope, [
        passed_explore(),
        stage(
          @build,
          "Build",
          [
            %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
            %{"workflow" => "plan-the-build"},
            %{
              "workflow" => "write-acceptance-checks",
              "return" => %{"stage" => @build, "limit" => 2}
            }
          ],
          %{"gate" => %{"kind" => "none"}}
        ),
        stage(@verify, "Verify", [
          %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 5}}
        ])
      ])

      work_item = take_in!(scope) |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      work_item = returned_by(work_item, "# Criterion 2 fails", 1)

      from_verify = [
        {"verdict", newest_id(work_item, "verdict")},
        {"verification", newest_id(work_item, "verification")}
      ]

      # The return is no feedback: triage-review is passed over.
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
      work_item = end_run!(work_item, verdict("passed"))
      assert %DispatchRun{workflow: "write-acceptance-checks"} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item

      assert from_return(work_item) ==
               [{"verdict", newest_id(work_item, "verdict")} | from_verify]
    end

    test "a member's Move back to Build from Build's escalation, after Verify's return, " <>
           "lists the escalated run's verdict first, and Verify's verdict and verification stay",
         %{scope: scope} do
      {work_item, from_verify} = returned_to_go_back_loop!(scope, 1)

      work_item = go_back_in_build(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      go_back = {"verdict", newest_id(work_item, "verdict")}
      assert from_return(work_item) == [go_back | from_verify]

      # The entry's second go-back is at its limit: Build escalates.
      work_item = go_back_in_build(work_item)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :return_limit} = escalation(work_item)
      escalated = {"verdict", newest_id(work_item, "verdict")}
      assert escalated != go_back

      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1}} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @build}, nil,
                 expect_stage: @build
               )

      # The Move back is a member's move from Build to Build: it ends nothing. The
      # escalated run is Build's, so its verdict replaces the go-back's.
      assert from_return(reload(work_item)) == [escalated | from_verify]
    end
  end

  describe "a work item that is not live" do
    defp closed_waiting_workflow!(scope) do
      :ok = Processes.record_declared(scope.workspace, ["review"])
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)
      assert work_item.stage_state == :waiting_workflow
      {:ok, _closed} = Moves.close(scope, work_item)
      work_item
    end

    test "check_workflows returns not_live and queues no run", %{scope: scope} do
      work_item = closed_waiting_workflow!(scope)
      read = fn _scope, _workspace -> {:ok, ["review", "capture-demo"]} end

      assert Stages.check_workflows(scope, work_item, read) == {:error, :not_live}

      assert %WorkItem{state: :closed, stage_state: :waiting_workflow} = reload(work_item)
      assert runs(work_item) == []
    end

    test "resume leaves a stage waiting for a workflow as it is", %{scope: scope} do
      work_item = closed_waiting_workflow!(scope)
      :ok = Processes.record_declared(scope.workspace, ["review", "capture-demo"])

      assert {:ok, %WorkItem{state: :closed, stage_state: :waiting_workflow}} =
               Stages.resume(work_item)

      assert runs(work_item) == []
    end

    test "enter returns not_live and leaves the stage as it is", %{scope: scope} do
      people_process!(scope, %{"kind" => "person", "approvers" => "members"}, ["mockup"])
      work_item = at_shape!(scope)
      {:ok, _closed} = Moves.close(scope, work_item)

      assert Stages.enter(work_item, @build, :moved) == {:error, :not_live}

      assert %WorkItem{state: :closed, stage_id: @shape, stage_state: :at_gate} =
               reload(work_item)
    end
  end

  describe "a first attempt, and Verify with no run" do
    @verify "st_m1mqbeywdg"
    @on_fast %{"track" => "fast-track"}
    @tracks_of_process [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast track"}
    ]

    # Explore offering both tracks; Build, whose first attempt runs on Fast track only and
    # ends its sequence when it passes, then plan-the-build and, on Fast track,
    # write-the-checks; Verify, whose run and whose output `verification` Fast track does
    # without, under the condition `verify`.
    defp first_attempt_process!(scope, verify \\ %{"unless" => @on_fast}) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks_of_process,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(@build, "Build", [
            %{"workflow" => "make-a-small-change", "when" => @on_fast, "first_attempt" => true},
            %{"workflow" => "plan-the-build"},
            %{"workflow" => "write-the-checks", "when" => @on_fast}
          ]),
          stage(@verify, "Verify", [Map.merge(%{"workflow" => "verify-a-ticket"}, verify)], %{
            "outputs" => [Map.merge(%{"type" => "verification", "required" => true}, verify)]
          })
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    defp in_build!(scope, track) do
      first_attempt_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)
      reload(work_item)
    end

    defp verified_with(type) do
      fn run, registered ->
        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            type,
            [checked(type, "Checked")],
            name: "main",
            stage_id: run.stage_id
          )

        verdict("passed").(run, registered)
      end
    end

    test "a passed first attempt ends Build's sequence, and Verify's gate opens with no run and no verification",
         %{scope: scope} do
      work_item = in_build!(scope, "fast-track")

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %DispatchRun{workflow: "make-a-small-change", stage_entry: 0} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      assert Enum.map(runs(work_item), & &1.workflow) == [
               "explore-a-ticket",
               "make-a-small-change"
             ]

      {:ok, verifying} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = verifying

      assert Enum.map(runs(verifying), & &1.workflow) == [
               "explore-a-ticket",
               "make-a-small-change"
             ]

      refute escalation(verifying)
      assert Stages.missing_outputs(verifying) == []

      assert %{state: :at_gate, outputs: [%{type: "verification", required: false}]} =
               Stages.status(verifying, scope)

      assert {:ok, %WorkItem{state: :closed}} =
               Stages.approve(scope, verifying, nil, expect_stage: @verify)
    end

    test "a version that asks Verify for a verification on Fast track leaves a gate with no Verify run approvable",
         %{scope: scope} do
      work_item = in_build!(scope, "fast-track") |> end_run!(verdict("passed"))
      {:ok, verifying} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = verifying

      # Verify runs and requires its verification on every track now; no run of Verify was
      # asked for one.
      first_attempt_process!(scope, %{})
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(verifying)
      assert Stages.missing_outputs(verifying) == []

      assert %{state: :at_gate, outputs: [%{type: "verification", required: false}]} =
               Stages.status(verifying, scope)

      assert {:ok, %WorkItem{state: :closed}} =
               Stages.approve(scope, verifying, nil, expect_stage: @verify)
    end

    test "a passed first attempt leaves one skip for each later workflow, until the stage runs again",
         %{scope: scope} do
      work_item = in_build!(scope, "fast-track") |> end_run!(verdict("passed"))

      assert [
               %{stage_id: @build, workflow: "plan-the-build", reason: "first_attempt_passed"},
               %{stage_id: @build, workflow: "write-the-checks", reason: "first_attempt_passed"}
             ] = skips = Stages.skips(work_item)

      assert Enum.all?(skips, &(&1.cause_entry == "make-a-small-change" and &1.input == nil))
      assert Enum.all?(skips, &(&1.track == nil and &1.negated == false and &1.round == 1))

      # Approving Build and moving back into it runs the stage again, from its first entry.
      {:ok, verifying} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      assert Enum.count(Stages.skips(verifying), &(&1.stage_id == @build)) == 2

      {:ok, again} = Stages.move(scope, verifying, @build, "Again.", expect_stage: @verify)
      assert %WorkItem{stage_id: @build, stage_state: :running} = again
      assert Enum.filter(Stages.skips(again), & &1.reason) == []
    end

    test "Request changes clears the skips of a first attempt, and its next pass writes them again",
         %{scope: scope} do
      work_item = in_build!(scope, "fast-track") |> end_run!(verdict("passed"))
      assert length(Stages.skips(work_item)) == 2
      [proposal] = versions(work_item, "proposal")

      {:ok, again} =
        Stages.request_changes(scope, work_item, "Redo it.", proposal.public_id,
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0} = again
      assert Stages.skips(again) == []

      again = end_run!(again, verdict("passed"))
      assert [_plan, _checks] = Stages.skips(again)
    end

    test "Another round after a failed check clears the skips of the last loop only",
         %{scope: scope} do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @tracks_of_process,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(
            @build,
            "Build",
            [
              %{"workflow" => "make-a-small-change", "when" => @on_fast, "first_attempt" => true},
              %{"workflow" => "plan-the-build"},
              %{"loop" => %{"rounds" => 3, "body" => [%{"workflow" => "check-it"}]}}
            ],
            %{"outputs" => [%{"type" => "submission", "required" => true}]}
          )
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      # The first attempt passes with no submission: the check fails and the stage escalates.
      work_item = reload(work_item) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :check_failed} = escalation(work_item)

      assert ["plan-the-build", "check-it"] ==
               for(
                 %{reason: "first_attempt_passed", workflow: w} <- Stages.skips(work_item),
                 do: w
               )

      {:ok, again} =
        Stages.resolve_escalation(scope, work_item, :another_round, nil, expect_stage: @build)

      # The loop runs again, so its skip goes; plan-the-build still does not run.
      assert %DispatchRun{workflow: "check-it"} = newest_run(again)

      assert ["plan-the-build"] ==
               for(%{reason: "first_attempt_passed", workflow: w} <- Stages.skips(again), do: w)
    end

    test "a first attempt that ends changes-requested goes on with the sequence", %{scope: scope} do
      work_item = in_build!(scope, "fast-track")
      work_item = end_run!(work_item, verdict("changes-requested"))

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)
    end

    test "on Standard the first attempt does not run, and Verify still needs verification",
         %{scope: scope} do
      work_item = in_build!(scope, "standard")

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 1} = work_item
      assert %DispatchRun{workflow: "plan-the-build"} = newest_run(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      {:ok, verifying} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      assert %WorkItem{stage_id: @verify, stage_state: :running} = verifying
      assert %DispatchRun{workflow: "verify-a-ticket"} = newest_run(verifying)

      ended = end_run!(verifying, verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :escalated} = ended
      assert %Escalation{cause: :check_failed} = escalation(ended)
      assert Stages.missing_outputs(ended) == ["verification"]

      assert %{outputs: [%{type: "verification", required: true, check: :missing}]} =
               Stages.status(ended, scope)
    end

    test "on Standard, Verify's gate opens once verification is stored", %{scope: scope} do
      work_item = in_build!(scope, "standard") |> end_run!(verdict("passed"))
      {:ok, verifying} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      ended = end_run!(verifying, verified_with("verification"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = ended
      assert Stages.missing_outputs(ended) == []
    end
  end

  describe "a switch of track at an escalation" do
    @switch_tracks [
      %{"id" => "standard", "name" => "Standard"},
      %{"id" => "fast-track", "name" => "Fast track"}
    ]
    @on_standard %{"track" => "standard"}

    # Explore offers both tracks, Shape runs on Standard only, Build offers no track.
    defp switch_process!(scope, offered \\ ["standard", "fast-track"], more \\ []) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "build-report",
          "base_view" => "document"
        })

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @switch_tracks,
        "stages" => [
          explore_stage(offering(offered)),
          stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"when" => @on_standard}),
          stage(@build, "Build", [%{"workflow" => "make-a-small-change"}], %{
            "outputs" => [%{"type" => "build-report", "required" => false}]
          })
          | more
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    # The work item escalated in its stage, on the track `track` that Explore's gate
    # recorded: Build on Fast track, which passes Shape over, else Shape.
    defp escalated!(scope, track, stage_id, more \\ []) do
      switch_process!(scope, ["standard", "fast-track"], more)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)

      work_item = reload(work_item)
      assert %WorkItem{stage_id: ^stage_id, stage_state: :running} = work_item

      if stage_id == @build do
        {:ok, _version} =
          Artifacts.push(
            {:run, newest_run(work_item)},
            work_item,
            "build-report",
            [%{filename: "build-report.md", content_type: "text/markdown", binary: "# Report"}],
            stage_id: @build
          )
      end

      escalated = end_run!(work_item, verdict("escalate", [again("A server check reads it.")]))
      assert %Escalation{cause: :escalate} = escalation(escalated)
      reload(escalated)
    end

    defp escalated_in_build!(scope, track), do: escalated!(scope, track, @build)

    defp switch(scope, work_item, track),
      do: Stages.resolve_escalation(scope, work_item, {:switch, track}, nil, expect_stage: @build)

    # On Fast track Shape was passed over. A person's move into Shape runs it: the stage's
    # condition does not pass it over.
    test "a move back into a stage that was passed over starts the run the dialog reads",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      starts = Stages.starts_in(work_item, {:move, @shape})

      {:ok, moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @build)

      assert %DispatchRun{workflow: "shape-a-ticket", stage_id: @shape} = newest_run(moved)
      assert starts == {:run, "shape-a-ticket", "Shape"}
    end

    test "Switch to Standard records the track and starts the first stage that runs it",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      assert Stages.track(work_item) == "fast-track"

      assert [
               %{
                 id: "standard",
                 name: "Standard",
                 gate: "Explore",
                 first: "Shape",
                 later: ["Build"]
               }
             ] =
               Stages.switch_tracks(work_item)

      assert Stages.starts_in(work_item, {:switch, "standard"}) ==
               {:run, "shape-a-ticket", "Shape"}

      assert {:ok, %WorkItem{stage_id: @shape, stage_state: :running}} =
               switch(scope, work_item, "standard")

      assert Stages.track(work_item) == "standard"
      assert %DispatchRun{workflow: "shape-a-ticket", stage_id: @shape} = newest_run(work_item)
      assert escalation(work_item) == nil

      assert %Escalation{resolution: :switch, resolved_by_id: by} =
               Repo.get_by(Escalation, work_item_id: work_item.id, stage_id: @build)

      assert by == scope.user.id

      # The switch is a move out of Build to the stage after Explore's gate, for the
      # escalation it resolves, so `track/1` stays its only reader; it has no note, which
      # the escalation keeps.
      assert [%GateDecision{kind: :approve, track: "fast-track"}, switched] =
               decisions(work_item)

      assert %GateDecision{
               kind: :move,
               track: "standard",
               stage_id: @build,
               to_stage_id: @shape,
               escalation_id: escalation_id,
               left_stage_entered_at: %DateTime{},
               note: nil
             } = switched

      assert escalation_id ==
               Repo.get_by!(Escalation, work_item_id: work_item.id, stage_id: @build).id

      assert Repo.one(
               from e in Entry,
                 where: e.action == "gate.approve" and e.subject_id == ^work_item.id,
                 where: fragment("? ->> 'change' = 'escalation_switch'", e.details),
                 select: e.details
             ) == %{
               "change" => "escalation_switch",
               "stage_id" => @build,
               "cause" => "escalate",
               "track" => "standard"
             }
    end

    test "after a switch, the inputs list Build's report from the move until Build is entered again",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      assert Enum.filter(Stages.inputs(work_item), & &1[:from]) == []

      {:ok, %WorkItem{stage_id: @shape}} = switch(scope, work_item, "standard")

      assert [%{type: "build-report", required: false, from: :move, version: %{number: 1}}] =
               Enum.filter(Stages.inputs(work_item), & &1[:from])

      # Shape's run ends and its gate passes: Build is entered again, and its report is no
      # longer an input of the stage the work item is in.
      shaping = end_run!(reload(work_item), verdict("passed"))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = shaping

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.approve(scope, shaping, nil, expect_stage: @shape)

      assert Enum.filter(Stages.inputs(work_item), & &1[:from]) == []
    end

    test "after a switch, the notes list one escalation and no move", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      {:ok, _moved} =
        Stages.resolve_escalation(scope, work_item, {:switch, "standard"}, "Write a spec",
          expect_stage: @build
        )

      assert [%{kind: :escalation, note: "Write a spec", stage_id: @build}] =
               Stages.notes(work_item)
    end

    test "the note of a switch goes to the next run", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      assert {:ok, _moved} =
               Stages.resolve_escalation(scope, work_item, {:switch, "standard"}, "Write a spec",
                 expect_stage: @build
               )

      assert Enum.any?(Stages.notes(work_item), &(&1.note == "Write a spec"))
    end

    test "a track the gate does not list, and the track the work item is on, are refused with nothing written",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      before = decisions(work_item)

      # A track the gate does not list, and the track the work item is on, are refused with
      # different reasons.
      assert switch(scope, work_item, "express") ==
               {:error, {:track_not_offered, "express", "Explore"}}

      assert switch(scope, work_item, "fast-track") == {:error, {:already_on, "Fast track"}}

      for track <- ["express", "fast-track"],
          do: assert(Stages.starts_in(work_item, {:switch, track}) == :none)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert %Escalation{resolution: nil} = escalation(work_item)
      assert decisions(work_item) == before
      assert Stages.track(work_item) == "fast-track"
    end

    test "the track is checked against the gate that recorded it, not Build's gate",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      # Build's gate offers no track, and Explore's gate does.
      assert Stages.offered_tracks(work_item) == []
      assert {:ok, %WorkItem{stage_id: @shape}} = switch(scope, work_item, "standard")
    end

    test "a person's move resolves an escalation that is offered a switch", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      assert {:ok, %WorkItem{stage_id: @explore}} =
               Stages.move(scope, work_item, @explore, nil, expect_stage: @build)

      assert %Escalation{resolution: :move_back} =
               Repo.get_by(Escalation, work_item_id: work_item.id)
    end

    test "a forward move is refused while the escalation is offered a switch", %{scope: scope} do
      verify = [stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}], %{})]
      work_item = escalated!(scope, "fast-track", @build, verify)

      assert Stages.move(scope, work_item, @verify, nil, expect_stage: @build) ==
               {:error, :invalid}

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert %Escalation{resolution: nil} = escalation(work_item)
    end

    test "a move to the same stage is refused while the escalation is offered a switch",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      assert Stages.move(scope, work_item, @build, nil, expect_stage: @build) ==
               {:error, :invalid}

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert %Escalation{} = escalation(work_item)
    end

    test "a forward move is allowed where the escalation is offered no switch", %{scope: scope} do
      work_item = escalated!(scope, "standard", @shape)

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.move(scope, work_item, @build, nil, expect_stage: @shape)
    end

    test "a person's move of a work item on the gate's first track still resolves the escalation",
         %{scope: scope} do
      work_item = escalated!(scope, "standard", @shape)

      assert {:ok, %WorkItem{stage_id: @explore}} =
               Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      assert %Escalation{resolution: :move_back} =
               Repo.get_by(Escalation, work_item_id: work_item.id)
    end

    # The page reads the stage in the trial its newest run ran under; a member's switch
    # runs in the current version, and the card offers the switches it has.
    test "the page offers the switches of the current version while the newest run is of a trial",
         %{scope: scope} do
      work_item = escalated!(scope, "fast-track", @build)
      assert [%{id: "standard"}] = Stages.switch_tracks(work_item)

      # A trial where Build runs on Fast track only: a switch to Standard would pass over
      # Build, which the work item entered.
      document =
        update_in(
          Processes.current(scope.workspace).document,
          ["stages", Access.at(2)],
          &Map.put(&1, "when", %{"track" => "fast-track"})
        )

      {:ok, trial} = Processes.save(scope, scope.workspace, document, trial: true)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^newest_run(work_item).id),
          set: [process_version_id: trial.id]
        )

      assert Processes.version_for(reload(work_item)).id == trial.id
      assert Stages.switch_tracks(reload(work_item)) == []

      page = ApiaryWeb.WorkItemLive.Workflow.page(scope, reload(work_item))
      assert [%{id: "standard"}] = page.switch
    end

    test "the gate that recorded the track is read from the version it was recorded under, after a save",
         %{scope: scope} do
      switch_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @build} = work_item

      # A later version, whose Explore gate no longer offers Fast track, saved between the
      # approval and the escalation.
      version = Processes.current(scope.workspace)

      document =
        version.document
        |> put_in(["stages", Access.at(0), "gate", "tracks"], ["standard"])
        |> Map.put("tracks", @switch_tracks)

      {:ok, later} = Processes.save(scope, scope.workspace, document)
      assert later.id != version.id

      escalated = end_run!(reload(work_item), verdict("escalate", [again("It is wrong.")]))
      assert %Escalation{cause: :escalate} = escalation(escalated)
      assert Processes.version_for(reload(escalated)).id == later.id

      assert [%{id: "standard", name: "Standard", gate: "Explore"}] =
               Stages.switch_tracks(reload(escalated))

      assert {:ok, %WorkItem{stage_id: @shape}} =
               Stages.resolve_escalation(scope, reload(escalated), {:switch, "standard"}, nil,
                 expect_stage: @build
               )
    end

    test "a later gate that offers the same tracks does not take the switch's place as the recording gate",
         %{scope: scope} do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"},
        %{"id" => "express", "name" => "Express"}
      ]

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track", "express"])),
          stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"when" => @on_standard}),
          stage(
            @build,
            "Build",
            [%{"workflow" => "make-a-small-change"}],
            offering(["standard", "fast-track", "express"])
          )
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "express")
      work_item = reload(work_item)

      escalated =
        end_run!(work_item, verdict("escalate", [again("A server check reads it.")]))

      assert [%{id: "standard", gate: "Explore"}, %{id: "fast-track", gate: "Explore"}] =
               Stages.switch_tracks(escalated)

      # Switch to Fast track: Shape is passed over and Build runs again, on a track that is
      # not the first. The decision of the switch is at Build, whose gate offers the same
      # tracks, and Explore's gate is still the one that recorded the track.
      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running}} =
               switch(scope, reload(escalated), "fast-track")

      assert Stages.track(work_item) == "fast-track"

      again_escalated =
        end_run!(reload(work_item), verdict("escalate", [again("It is still wrong.")]))

      assert [%{id: "standard", gate: "Explore"}, %{id: "express", gate: "Explore"}] =
               Stages.switch_tracks(again_escalated)
    end

    test "a switch to a track that skips a stage the work item went through is not offered and is refused",
         %{scope: scope} do
      switch_process!(scope, ["fast-track", "standard"])
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")
      shaped = end_run!(reload(work_item), verdict("passed"))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = shaped
      {:ok, _approved} = Stages.approve(scope, shaped, nil, expect_stage: @shape)

      escalated =
        end_run!(reload(work_item), verdict("escalate", [again("A server check reads it.")]))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = escalated
      assert Stages.track(escalated) == "standard"

      # Fast track would pass Shape over, which already ran: no switch is offered.
      assert Stages.switch_tracks(escalated) == []
      assert Stages.starts_in(escalated, {:switch, "fast-track"}) == :none

      # A switch from a page that still shows it is refused and writes nothing.
      before = decisions(escalated)

      assert switch(scope, escalated, "fast-track") ==
               {:error, {:track_skips_entered, "Fast track", "Shape"}}

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(escalated)
      assert %Escalation{resolution: nil} = escalation(escalated)
      assert decisions(escalated) == before

      # With no switch offered, Move back is kept.
      assert {:ok, %WorkItem{stage_id: @explore}} =
               Stages.resolve_escalation(scope, reload(escalated), {:move_back, @explore}, nil,
                 expect_stage: @build
               )
    end

    test "a stage that a switch only passed over does not count after a move back",
         %{scope: scope} do
      tracks = [
        %{"id" => "standard", "name" => "Standard"},
        %{"id" => "fast-track", "name" => "Fast track"},
        %{"id" => "express", "name" => "Express"}
      ]

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track", "express"])),
          stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"when" => @on_standard}),
          stage(
            @build,
            "Build",
            [%{"workflow" => "make-a-small-change"}],
            offering(["standard", "fast-track", "express"])
          )
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "express")

      escalated =
        end_run!(reload(work_item), verdict("escalate", [again("A server check reads it.")]))

      # The switch's move goes to Shape, which Fast track passes over: Build runs again.
      assert {:ok, %WorkItem{stage_id: @build, stage_state: :running}} =
               switch(scope, escalated, "fast-track")

      assert %GateDecision{kind: :move, to_stage_id: @shape} = List.last(decisions(work_item))

      built = end_run!(reload(work_item), verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = built
      {:ok, back} = Stages.move(scope, built, @explore, nil, expect_stage: @build)
      back = end_run!(back, understood_result())

      # Shape never ran: no track is left out.
      assert [%{id: "standard"}, %{id: "fast-track"}, %{id: "express"}] =
               Stages.offered_tracks(back)

      assert {:ok, approved} =
               Stages.approve(scope, back, nil, expect_stage: @explore, track: "express")

      assert %WorkItem{stage_id: @build} = reload(approved)
    end

    test "after a switch to Standard the work item is offered no switch", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      {:ok, _shape} = switch(scope, work_item, "standard")

      # On Standard the work item is on the gate's first track: it is offered no switch.
      assert Stages.switch_tracks(reload(work_item)) == []
    end

    test "a work item on the gate's first track is offered no switch and keeps Accept and Move back",
         %{scope: scope} do
      work_item = escalated!(scope, "standard", @shape)
      expect = [expect_stage: @shape]
      assert Stages.switch_tracks(work_item) == []
      assert Stages.starts_in(work_item, {:switch, "fast-track"}) == :none

      assert Stages.resolve_escalation(scope, work_item, {:switch, "fast-track"}, nil, expect) ==
               {:error, :invalid}

      assert %Escalation{resolution: nil} = escalation(work_item)

      assert {:ok, %WorkItem{stage_id: @explore}} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @explore}, nil, expect)
    end

    test "Accept as it is stays for a work item on the gate's first track", %{scope: scope} do
      work_item = escalated!(scope, "standard", @shape)

      assert {:ok, %WorkItem{stage_state: :at_gate}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)
    end

    test "an escalation that is offered a switch refuses Accept as it is", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      before = decisions(work_item)

      assert Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build) ==
               {:error, :invalid}

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
      assert %Escalation{resolution: nil} = escalation(work_item)
      assert decisions(work_item) == before

      # Run another round and Close work item… are kept.
      assert {:ok, %WorkItem{state: :closed}} =
               WorkItems.close(scope, work_item)
    end

    test "Move back beside a switch starts the stage picked again, with the note",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      note = "Agree the API first."

      assert {:ok, %WorkItem{stage_id: @shape, stage_state: :running} = moved} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, note,
                 expect_stage: @build
               )

      assert %Escalation{resolution: :move_back, note: ^note} =
               Repo.get_by(Escalation, work_item_id: work_item.id)

      assert %DispatchRun{workflow: "shape-a-ticket", stage_id: @shape} = newest_run(moved)
    end

    test "Move back to Explore beside a switch lets the person pick the track again at its gate",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      assert {:ok, %WorkItem{stage_id: @explore}} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @explore}, nil,
                 expect_stage: @build
               )

      work_item = reload(work_item)
      %DispatchRun{workflow: "explore-a-ticket", attempt: attempt} = newest_run(work_item)
      work_item = end_run!(work_item, understood_result())
      assert {:ok, _moved} = WorkItems.confirm(scope, work_item, attempt, track: "standard")

      assert %WorkItem{stage_id: @shape} = work_item = reload(work_item)
      assert Stages.track(work_item) == "standard"
    end

    test "a work item with no track, or at a stage before the gate's, is offered no switch",
         %{scope: scope} do
      switch_process!(scope)
      work_item = take_in!(scope)
      assert Stages.switch_tracks(work_item) == []
      assert Stages.starts_in(work_item, {:switch, "standard"}) == :none
    end
  end

  describe "a person's change to an approved output" do
    @verify "st_m1mqbeywdg"
    @release "st_q4ncz8w2xe"

    # Shape, whose run of shape-a-ticket makes the acceptance criteria; Build, a loop with
    # a gate none, as the software process has it, which reads the criteria and makes the
    # walkthrough; and Verify, which reads both, with a person's gate. `last` is the last
    # stage: `:build`, `:verify`, or `:release`, a stage after Verify that reads the
    # criteria. `type` is the type in place of the acceptance criteria, for a test of
    # several names of one type: the acceptance criteria take the name `main` alone. With
    # `shape_gate`, Shape's gate is that gate in place of a person's.
    defp criteria_process!(
           scope,
           last \\ :verify,
           type \\ "acceptance-criteria",
           shape_gate \\ nil
         ) do
      shape =
        Map.merge(
          %{"outputs" => [%{"type" => type, "required" => true}]},
          if(shape_gate, do: %{"gate" => shape_gate}, else: %{})
        )

      stages = [
        explore_stage(),
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], shape),
        stage(
          @build,
          "Build",
          [
            %{
              "loop" => %{
                "rounds" => 3,
                "body" => [
                  %{"workflow" => "implement-changes"},
                  %{"workflow" => "review-changes"}
                ]
              }
            }
          ],
          %{
            "inputs" => [%{"type" => type, "required" => true}],
            "outputs" => [%{"type" => "walkthrough", "required" => true}],
            "gate" => %{"kind" => "none"}
          }
        )
      ]

      verify =
        stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}], %{
          "inputs" => [
            %{"type" => type, "required" => true},
            %{"type" => "walkthrough", "required" => true}
          ]
        })

      release =
        stage(@release, "Release", [%{"workflow" => "verify-a-ticket"}], %{
          "inputs" => [%{"type" => type, "required" => true}]
        })

      save!(
        scope,
        case last do
          :build -> stages
          :verify -> stages ++ [verify]
          :release -> stages ++ [verify, release]
        end
      )
    end

    # The end of a run that pushes a version of `type` with `opts`, such as a decision.
    defp pushes_one(type, text, opts) do
      fn run, _registered ->
        {:ok, _version} =
          Stages.Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            type,
            [file_of(type, text)],
            Keyword.put(opts, :stage_id, run.stage_id)
          )
      end
    end

    # The file of a version of `type` with `text`: the acceptance criteria are a JSON
    # document with `text` as its summary, any other type a Markdown file.
    defp file_of("acceptance-criteria", text),
      do: json_file("acceptance-criteria", criteria_document(%{"summary" => text}))

    defp file_of(type, text),
      do: %{filename: "#{type}.md", content_type: "text/markdown", binary: text}

    defp both(first, second) do
      fn run, registered ->
        first.(run, registered)
        second.(run, registered)
      end
    end

    # The work item in Build after Shape's approval of the criteria Shape's run made, as a
    # version of `type`, and an escalation of Build's first round that a person answered
    # with `note`: the work item, with Build's second round running, and the escalation.
    defp asked_in_build!(scope, note, type \\ "acceptance-criteria") do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, registered ->
          {:ok, _version} =
            Stages.Artifacts.push(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              type,
              [file_of(type, "AC-1")],
              stage_id: run.stage_id
            )

          verdict("passed").(run, registered)
        end)

      # A gate `none` at Shape passes the work item on; a person's gate waits for Approve.
      work_item =
        case work_item do
          %WorkItem{stage_id: @shape} ->
            {:ok, approved} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
            approved

          passed ->
            passed
        end

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough 1", []))
        |> end_run!(verdict("escalate", [again("AC-2 does not cover the empty cart.")]))

      assert %Escalation{} = escalation = escalation(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, note, expect_stage: @build)

      {work_item, Repo.get!(Escalation, escalation.id)}
    end

    defp criteria(work_item, number),
      do: Enum.find(versions(work_item, "acceptance-criteria"), &(&1.number == number))

    test "Build's run stores a criterion's new version with the decision; Build and Verify " <>
           "read it; Verify's gate lists it, Build's automatic gate does not",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision, resolved_at: at}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      assert "es_" <> _random = decision

      changed =
        pushes_one("acceptance-criteria", "# AC-2 with the empty cart", decision: decision)

      work_item =
        end_run!(work_item, both(changed, pushes_one("walkthrough", "# Walkthrough 2", [])))

      new = criteria(work_item, 2)
      assert %{writer: :run, stage_id: @build, decision_id: ^decision} = new

      # Build's next run reads the new version.
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert %DispatchRun{workflow: "review-changes"} = newest_run(work_item)
      new_id = new.public_id

      assert [
               %{
                 type: "acceptance-criteria",
                 version: %{id: ^new_id, decision: ^decision, decision_at: ^at}
               }
             ] = Stages.inputs(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      # Build's gate none lists its walkthrough and leaves out the new criteria.
      walkthrough = Enum.find(versions(work_item, "walkthrough"), &(&1.number == 2)).public_id

      assert [
               %GateDecision{stage_id: @shape, automatic: false, versions: [shaped]},
               %GateDecision{stage_id: @build, automatic: true, versions: [^walkthrough]}
             ] =
               Enum.filter(
                 decisions(work_item),
                 &(&1.kind == :approve and &1.stage_id != @explore)
               )

      assert shaped == criteria(work_item, 1).public_id

      # Verify reads the new version in place of the one Shape's gate approved.
      assert [
               %{type: "acceptance-criteria", version: %{id: ^new_id, decision: ^decision}},
               %{type: "walkthrough", version: %{id: ^walkthrough}}
             ] = Stages.inputs(work_item)

      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)

      user_id = scope.user.id

      assert %GateDecision{automatic: false, user_id: ^user_id, versions: [^new_id]} =
               Enum.find(decisions(work_item), &(&1.stage_id == @verify))

      assert [
               %{
                 type: "acceptance-criteria",
                 approved_version: ^new_id,
                 versions: [
                   %{id: ^new_id, decision: ^decision, decision_at: ^at, approvals: [approval]},
                   %{number: 1, decision: nil, decision_at: nil}
                 ]
               }
             ] =
               Enum.filter(Stages.artifact_index(work_item), &(&1.type == "acceptance-criteria"))

      assert %{user_id: ^user_id, automatic: false, stage_id: @verify} = approval
    end

    test "a gate none leaves out its stage's output that has a decision, and the next stage " <>
           "reads it",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Name the empty cart in the walkthrough.")

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough 2", decision: decision))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      walkthrough = Enum.find(versions(work_item, "walkthrough"), &(&1.number == 2))
      assert walkthrough.decision_id == decision

      assert %GateDecision{automatic: true, versions: []} =
               Enum.find(decisions(work_item), &(&1.stage_id == @build))

      walkthrough_id = walkthrough.public_id

      assert [_criteria, %{type: "walkthrough", version: %{id: ^walkthrough_id}}] =
               Stages.inputs(work_item)
    end

    test "unapproved_changes/2 lists a change with its writer and the version a person " <>
           "approved before, through a gate none, until a person's approval lists it",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      # Before the change no version has a decision.
      assert Stages.unapproved_changes(work_item, Artifacts.list(work_item)) == %{}

      changed =
        pushes_one("acceptance-criteria", "# AC-2 with the empty cart", decision: decision)

      work_item =
        end_run!(work_item, both(changed, pushes_one("walkthrough", "# Walkthrough 2", [])))

      new_id = criteria(work_item, 2).public_id
      shaped_id = criteria(work_item, 1).public_id
      user_id = scope.user.id

      # The escalation's note asked for the version: its writer is the person who resolved
      # the escalation. The earlier version is the one Shape's approval lists.
      assert [{^new_id, change}] =
               Map.to_list(Stages.unapproved_changes(work_item, Artifacts.list(work_item)))

      assert %{
               type: "acceptance-criteria",
               name: "main",
               version: %{public_id: ^new_id},
               by: ^user_id,
               earlier: %{public_id: ^shaped_id}
             } = change

      # Build's gate none lists no change, so the change stays.
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item

      assert [^new_id] =
               Map.keys(Stages.unapproved_changes(work_item, Artifacts.list(work_item)))

      # A person's approval at Verify lists it: no change is left.
      work_item = end_run!(work_item, verdict("passed"))
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)
      assert Stages.unapproved_changes(work_item, Artifacts.list(work_item)) == %{}
    end

    test "unapproved_changes/2 lists each of several changes until a person's approval " <>
           "lists the highest",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      second = pushes_one("acceptance-criteria", "# AC-2, empty cart", decision: decision)
      third = pushes_one("acceptance-criteria", "# AC-2, empty cart, 2", decision: decision)

      work_item =
        end_run!(
          work_item,
          both(second, both(third, pushes_one("walkthrough", "# Walkthrough 2", [])))
        )

      [shaped_id, second_id, third_id] =
        for number <- 1..3, do: criteria(work_item, number).public_id

      # Both changes are marked; the earlier version of each is the one Shape's approval
      # lists.
      changes = Stages.unapproved_changes(work_item, Artifacts.list(work_item))
      assert Enum.sort(Map.keys(changes)) == Enum.sort([second_id, third_id])

      for id <- [second_id, third_id],
          do: assert(%{earlier: %{public_id: ^shaped_id}} = changes[id])

      # Verify's approval lists v3 alone, the highest: no change is left, v2 included.
      work_item = end_run!(work_item, verdict("passed"))
      work_item = end_run!(work_item, verdict("passed"))
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)

      assert %GateDecision{versions: versions} =
               Enum.find(decisions(work_item), &(&1.stage_id == @verify))

      assert third_id in versions
      refute second_id in versions

      assert Stages.unapproved_changes(work_item, Artifacts.list(work_item)) == %{}
    end

    test "unapproved_changes/2 leaves out a change by a run a member cancelled",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2, empty cart", decision: decision)

      work_item =
        end_run!(work_item, fn run, registered ->
          changed.(run, registered)

          {1, _rows} =
            Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^registered.id),
              set: [
                cancel_requested_at: DateTime.utc_now(),
                cancel_requested_by_id: scope.user.id
              ]
            )
        end)

      assert %{decision_id: ^decision} = criteria(work_item, 2)
      assert Stages.unapproved_changes(work_item, Artifacts.list(work_item)) == %{}
    end

    test "unapproved_changes/2 leaves out a change once a gate none lists a later version " <>
           "of its artifact",
         %{scope: scope} do
      criteria_process!(scope, :verify, "acceptance-criteria", %{"kind" => "none"})

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2, empty cart", decision: decision)

      work_item =
        work_item
        |> end_run!(both(changed, pushes_one("walkthrough", "# Walkthrough 2", [])))
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      second_id = criteria(work_item, 2).public_id
      shaped_id = criteria(work_item, 1).public_id

      # No person approved v1; Shape's gate none did, so v1 is the earlier version.
      assert [{^second_id, %{earlier: %{public_id: ^shaped_id}}}] =
               Map.to_list(Stages.unapproved_changes(work_item, Artifacts.list(work_item)))

      # Moved back to Shape, whose run writes v3; Shape's gate none lists v3, a later
      # version of the criteria, so v2 has no mark.
      {:ok, work_item} = Stages.move(scope, work_item, @shape, nil, expect_stage: @verify)

      work_item =
        end_run!(work_item, fn run, registered ->
          pushes_one("acceptance-criteria", "# AC-2, from Shape", []).(run, registered)
          verdict("passed").(run, registered)
        end)

      assert %WorkItem{stage_id: @build} = work_item
      third_id = criteria(work_item, 3).public_id

      assert Enum.any?(
               decisions(work_item),
               &(&1.stage_id == @shape and &1.automatic and third_id in &1.versions)
             )

      assert Stages.unapproved_changes(work_item, Artifacts.list(work_item)) == %{}
    end

    test "a change counts by the approvals that list it, not by its time", %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2", decision: decision)
      work_item = end_run!(work_item, changed)
      new = criteria(work_item, 2)

      # A push takes its time before it waits for the work item's lock, so its version can
      # have a time earlier than an approval that committed first and does not list it.
      shaped = Enum.find(decisions(work_item), &(&1.stage_id == @shape))
      earlier = DateTime.add(shaped.inserted_at, -3600, :second)

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Artifacts.Version, where: v.id == ^new.id),
          set: [inserted_at: earlier]
        )

      new_id = new.public_id
      assert [%{version: %{id: ^new_id, decision: ^decision}}] = Stages.inputs(work_item)
    end

    test "a push refuses a decision that is not a person's note on the work item", %{
      scope: scope
    } do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      run = newest_run(work_item)
      file = [file_of("acceptance-criteria", "AC-2")]

      # Another work item's request for changes, an approval, which is no note, an id of
      # no note, and malformed ids.
      other = take_in!(scope) |> end_run!(understood_result())

      {:ok, _other} =
        Stages.request_changes(scope, other, "Name the price rule.", nil, expect_stage: @explore)

      [%GateDecision{kind: :request_changes, public_id: elsewhere}] = decisions(other)
      approval = Enum.find(decisions(work_item), &(&1.stage_id == @shape))
      assert "gd_" <> _random = approval.public_id

      for id <- [elsewhere, approval.public_id, "es_0000000000000000", "es_x", "decision"] do
        assert Stages.Artifacts.push({:run, run}, work_item, "acceptance-criteria", file,
                 stage_id: @build,
                 decision: id
               ) == {:error, {:unknown_decision, id}}
      end

      assert Stages.Artifacts.push({:run, run}, work_item, "acceptance-criteria", file,
               stage_id: @build,
               decision: 42
             ) == {:error, {:invalid, :decision}}

      assert [%{number: 1}] = versions(work_item, "acceptance-criteria")

      assert {:ok, %{decision_id: ^decision}} =
               Stages.Artifacts.push({:run, run}, work_item, "acceptance-criteria", file,
                 stage_id: @build,
                 decision: decision
               )
    end

    test "a push refuses the id of a switch's move, and takes the escalation's note",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      {:ok, moved} =
        Stages.resolve_escalation(scope, work_item, {:switch, "standard"}, "Write a spec",
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @shape} = moved
      [%GateDecision{public_id: move}] = Enum.filter(decisions(moved), &(&1.kind == :move))
      # The notes list the escalation, with its id, and no move.
      assert [%{kind: :escalation, id: "es_" <> _random = note}] =
               Enum.filter(Stages.notes(moved), &(&1.kind in [:move, :escalation]))

      run = newest_run(moved)
      file = [%{filename: "report.md", content_type: "text/markdown", binary: "# Report"}]

      assert Stages.Artifacts.push({:run, run}, moved, "build-report", file,
               stage_id: @shape,
               decision: move
             ) == {:error, {:unknown_decision, move}}

      assert {:ok, %{decision_id: ^note}} =
               Stages.Artifacts.push({:run, run}, moved, "build-report", file,
                 stage_id: @shape,
                 decision: note
               )
    end

    test "after a move to Shape, Shape's gate shows the change that no approval lists, and " <>
           "its approval lists it: Build and Verify read it",
         %{scope: scope} do
      criteria_process!(scope)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2", decision: decision)
      work_item = end_run!(work_item, changed)
      new_id = criteria(work_item, 2).public_id

      # A person moves the work item to Shape, whose run pushes no criteria and passes.
      # Its gate shows version 2, the change, in place of version 1, from Shape's first
      # run.
      {:ok, work_item} = Stages.move(scope, work_item, @shape, nil, expect_stage: @build)
      work_item = work_item |> reload() |> end_run!(verdict("passed"))

      assert %{
               state: :at_gate,
               outputs: [%{type: "acceptance-criteria", version: %{id: ^new_id}}]
             } =
               Stages.status(work_item, scope)

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      shaped =
        work_item
        |> decisions()
        |> Enum.filter(&(&1.kind == :approve and &1.stage_id == @shape))
        |> List.last()

      assert shaped.versions == [new_id]

      # No change is left; the read is the higher-numbered version Shape's gate approved.
      assert [%{type: "acceptance-criteria", version: %{id: ^new_id}}] = Stages.inputs(work_item)

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough", []))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify} = work_item

      assert [%{type: "acceptance-criteria", version: %{id: ^new_id}}, _walkthrough] =
               Stages.inputs(work_item)
    end

    test "a person's approval lists the change of each name of a type, and a later stage " <>
           "reads the same name as before it",
         %{scope: scope} do
      # Decision records in place of the acceptance criteria, which take one name.
      criteria_process!(scope, :release, "decision-record")

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(
          scope,
          "Add a scenario for the empty cart and one for the coupon.",
          "decision-record"
        )

      scenarios =
        both(
          pushes_one("decision-record", "# Empty cart", decision: decision, name: "scenario-1"),
          pushes_one("decision-record", "# Coupon", decision: decision, name: "scenario-2")
        )

      work_item =
        work_item
        |> end_run!(both(scenarios, pushes_one("walkthrough", "# Walkthrough", [])))
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      ids =
        for artifact <- Apiary.Artifacts.list(work_item),
            artifact.name in ["scenario-1", "scenario-2"],
            do: hd(artifact.versions).public_id

      assert length(ids) == 2

      # Before the approval, the read is the newest change: scenario-2, pushed last.
      [first, second] = Enum.sort_by(versions_of(work_item, ids), & &1.inserted_at, DateTime)
      second_id = second.public_id
      assert first.public_id != second_id

      assert [%{type: "decision-record", version: %{id: ^second_id}}, _walkthrough] =
               Stages.inputs(work_item)

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)
      verified = Enum.find(decisions(work_item), &(&1.stage_id == @verify))
      assert ids -- verified.versions == []

      # After it, Release reads the same version through Verify's approval.
      assert %WorkItem{stage_id: @release} = work_item

      assert [%{type: "decision-record", version: %{id: ^second_id}}] =
               Stages.inputs(work_item)
    end

    test "after a move back to Build, Verify's approval no longer counts: Build reads the " <>
           "change with no approval, and Shape's approval still counts",
         %{scope: scope} do
      criteria_process!(scope, :release)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2", decision: decision)

      work_item =
        work_item
        |> end_run!(both(changed, pushes_one("walkthrough", "# Walkthrough 2", [])))
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
      old_id = criteria(work_item, 1).public_id
      new_id = criteria(work_item, 2).public_id

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)

      assert %GateDecision{versions: [^new_id]} =
               Enum.find(decisions(work_item), &(&1.stage_id == @verify))

      assert %{approved_version: ^new_id} = index_entry(work_item, "acceptance-criteria")

      # A person moves the work item from Release back to Build, before Verify's gate.
      assert %WorkItem{stage_id: @release} = work_item
      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @release)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      assert %GateDecision{kind: :move, stage_id: @release, to_stage_id: @build} =
               List.last(decisions(work_item))

      # Build's next run reads version 2, the newest version, as a change: no approval
      # that counts covers it, so it shows no Approved mark. Shape's approval of version 1
      # still counts.
      assert [%{type: "acceptance-criteria", version: %{id: ^new_id, approvals: []}}] =
               Stages.inputs(work_item)

      assert %{approved_version: ^old_id, versions: [%{id: ^new_id, approvals: []}, _first]} =
               index_entry(work_item, "acceptance-criteria")
    end

    test "after a move back to Shape, no approval of Shape or a later stage counts; Shape's " <>
           "gate shows and approves the change, and Build reads it",
         %{scope: scope} do
      criteria_process!(scope, :release)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Cover the empty cart in AC-2.")

      changed = pushes_one("acceptance-criteria", "# AC-2", decision: decision)

      work_item =
        work_item
        |> end_run!(both(changed, pushes_one("walkthrough", "# Walkthrough 2", [])))
        |> end_run!(verdict("passed"))
        |> end_run!(verdict("passed"))

      new_id = criteria(work_item, 2).public_id
      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @verify)

      # A person moves the work item from Release back to Shape: Shape's approval of
      # version 1 and Verify's of version 2 no longer count.
      {:ok, work_item} = Stages.move(scope, work_item, @shape, nil, expect_stage: @release)
      assert %{approved_version: nil} = index_entry(work_item, "acceptance-criteria")

      # Shape's run pushes no criteria and passes. Shape's newest output is version 1, from
      # Shape's first run, and its gate shows version 2, the change, with no approval.
      work_item = work_item |> reload() |> end_run!(verdict("passed"))

      assert %{
               state: :at_gate,
               outputs: [%{type: "acceptance-criteria", version: %{number: 2}}],
               gate: %{approvals: []}
             } = Stages.status(work_item, scope)

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      shaped =
        work_item
        |> decisions()
        |> Enum.filter(&(&1.kind == :approve and &1.stage_id == @shape))
        |> List.last()

      assert shaped.versions == [new_id]

      assert [%{type: "acceptance-criteria", version: %{id: ^new_id}}] = Stages.inputs(work_item)
    end

    defp index_entry(work_item, type),
      do: Enum.find(Stages.artifact_index(work_item), &(&1.type == type))

    defp versions_of(work_item, ids) do
      for artifact <- Apiary.Artifacts.list(work_item),
          v <- artifact.versions,
          v.public_id in ids,
          do: v
    end

    test "a closed work item whose last gate none left out an output with a decision stays " <>
           "done",
         %{scope: scope} do
      criteria_process!(scope, :build)

      {work_item, %Escalation{public_id: decision}} =
        asked_in_build!(scope, "Name the empty cart in the walkthrough.")

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough 2", decision: decision))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :done} = work_item
      assert work_item.closed_at != nil

      assert %GateDecision{automatic: true, versions: []} =
               Enum.find(decisions(work_item), &(&1.stage_id == @build))

      assert %{state: :done, gate: %{approvable?: false}} = Stages.status(work_item, scope)
    end
  end

  describe "a way back withdraws the approvals of the stage it lands on and of later stages" do
    # Explore, Shape with a person's gate and the acceptance criteria, Build with a gate
    # none and the walkthrough, and Verify: the work item with Verify's run running, after
    # Shape's approval of the criteria and Build's automatic approval of the walkthrough.
    defp in_verify_with_outputs!(scope) do
      criteria_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item
        |> reload()
        |> end_run!(both(pushes_one("acceptance-criteria", "AC-1", []), verdict("passed")))

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough 1", []))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [1]}
      work_item
    end

    # For each output type of the criteria process, the number of approvals that count
    # on each of its versions, newest first.
    defp counted(work_item) do
      for %{type: type, versions: versions} <- Stages.artifact_index(work_item),
          type in ["acceptance-criteria", "walkthrough"],
          into: %{},
          do: {type, Enum.map(versions, &length(&1.approvals))}
    end

    # The approvals of the gate of the stage the work item is in that count.
    defp gate_approvals(work_item, scope),
      do: Stages.status(reload(work_item), scope).gate.approvals

    # The number of approvals at `stage_id` that count (`Apiary.Stages.Withdrawals`).
    defp counting(work_item, stage_id) do
      from(d in GateDecision,
        as: :decision,
        where: d.work_item_id == ^work_item.id and d.kind == :approve and d.stage_id == ^stage_id
      )
      |> Apiary.Stages.Withdrawals.counted(reload(work_item))
      |> Repo.aggregate(:count)
    end

    # Shape with one run and gate none, before Build (`returning!/3`).
    defp shape_none,
      do:
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "gate" => %{"kind" => "none"}
        })

    # Shape's run passes, its gate none approves, and Build's loop starts.
    defp through_shape!(work_item) do
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      work_item
    end

    test "a member's Move back withdraws the approvals of the stage it lands on and of each " <>
           "later one, and a later approval counts again",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)

      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

      assert %GateDecision{kind: :move, stage_id: @verify, to_stage_id: @build, automatic: false} =
               List.last(decisions(work_item))

      # Shape is before Build: its approval of the criteria still counts.
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [0]}

      # Build's gate passes again, and its new approval counts. The old one stays stored.
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify} = work_item
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [1]}

      assert [_old, _new] =
               Enum.filter(decisions(work_item), &(&1.kind == :approve and &1.stage_id == @build))
    end

    test "in a v2 file, a member's Move back keeps the approvals of earlier stages",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)
      fix_process_fixture(scope.workspace)

      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [0]}
    end

    test "in a v2 file, a Move back in one process keeps the approvals of another",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)
      %{"stages" => [%{"id" => fix}]} = fix_process_fixture(scope.workspace)

      Repo.insert!(%GateDecision{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        process_version_id: Processes.current(scope.workspace).id,
        user_id: scope.user.id,
        stage_id: fix,
        kind: :approve,
        take_in: work_item.take_in,
        inserted_at: DateTime.utc_now()
      })

      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

      assert counting(work_item, fix) == 1
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [0]}
    end

    test "an escalation's Move back withdraws the approvals of the stage it lands on",
         %{scope: scope} do
      work_item =
        scope
        |> in_verify_with_outputs!()
        |> end_run!(verdict("escalate", [again("A server check reads it.")]))

      assert %Escalation{} = escalation(work_item)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, reload(work_item), {:move_back, @build}, nil,
          expect_stage: @verify
        )

      assert %GateDecision{kind: :move, to_stage_id: @build, escalation_id: escalation_id} =
               List.last(decisions(work_item))

      assert escalation_id
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [0]}
    end

    test "a switch of track withdraws the approvals of the stage it lands on and keeps the " <>
           "track it chose",
         %{scope: scope} do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "build-report",
          "base_view" => "document"
        })

      report = [%{"type" => "build-report", "required" => false}]

      # Explore offers Fast track first; Shape runs on both tracks and makes a report.
      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{
          "schema" => "qory.process/v1",
          "machine" => "default",
          "tracks" => @switch_tracks,
          "stages" => [
            explore_stage(offering(["fast-track", "standard"])),
            stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"outputs" => report}),
            stage(@build, "Build", [%{"workflow" => "make-a-small-change"}])
          ]
        })

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "standard")

      work_item =
        work_item
        |> reload()
        |> end_run!(both(pushes_one("build-report", "# Report", []), verdict("passed")))

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      assert [%{type: "build-report", versions: [%{approvals: [_shape]}]}] =
               Enum.filter(Stages.artifact_index(work_item), &(&1.type == "build-report"))

      work_item = end_run!(work_item, verdict("escalate", [again("A server check reads it.")]))
      assert %Escalation{} = escalation(work_item)

      # The switch lands on Shape, the stage after Explore's gate, which runs again on Fast
      # track: Shape's approval no longer counts, and the switch's track does.
      assert {:ok, %WorkItem{stage_id: @shape, stage_state: :running}} =
               Stages.resolve_escalation(scope, reload(work_item), {:switch, "fast-track"}, nil,
                 expect_stage: @build
               )

      assert %GateDecision{kind: :move, stage_id: @build, to_stage_id: @shape} =
               List.last(decisions(work_item))

      assert [%{type: "build-report", versions: [%{approvals: []}]}] =
               Enum.filter(Stages.artifact_index(work_item), &(&1.type == "build-report"))

      assert Stages.track(reload(work_item)) == "fast-track"
    end

    test "a switch's track still counts after a move back to the stage the switch landed on",
         %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      assert {:ok, %WorkItem{stage_id: @shape}} = switch(scope, work_item, "standard")

      shaping = end_run!(reload(work_item), verdict("passed"))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = shaping

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.approve(scope, shaping, nil, expect_stage: @shape)

      # The switch decided the track of Explore's gate: a move back to Shape, after that
      # gate, leaves it, and Explore's Fast track stays replaced.
      {:ok, work_item} = Stages.move(scope, reload(work_item), @shape, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @shape} = work_item
      assert Stages.track(reload(work_item)) == "standard"
    end

    test "a run's return writes a move with no member and withdraws the approvals of the " <>
           "stage it returns to",
         %{scope: scope} do
      returning!(scope, [], [passed_explore(), shape_none()])
      work_item = take_in!(scope) |> through_shape!() |> through_build!()

      work_item = end_run!(work_item, verdict("changes-requested", @findings))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

      assert %GateDecision{
               kind: :move,
               stage_id: @verify,
               to_stage_id: @build,
               automatic: true,
               user_id: nil,
               take_in: 1
             } = List.last(decisions(work_item))

      assert gate_approvals(work_item, scope) == []
      # Shape is before Build: its approval still counts.
      assert counting(work_item, @shape) == 1
    end

    test "Request changes with a return writes a move with no member and withdraws the " <>
           "approvals of the stage it returns to",
         %{scope: scope} do
      returning!(scope, [], [passed_explore(), shape_none()])

      work_item =
        take_in!(scope) |> through_shape!() |> through_build!() |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.request_changes(scope, work_item, "Drop the CSV option.", nil,
                 expect_stage: @verify
               )

      user_id = scope.user.id

      assert [
               %GateDecision{kind: :request_changes, stage_id: @verify, user_id: ^user_id},
               %GateDecision{
                 kind: :move,
                 stage_id: @verify,
                 to_stage_id: @build,
                 automatic: true,
                 user_id: nil
               }
             ] = Enum.reject(decisions(work_item), &(&1.kind == :approve))

      assert gate_approvals(work_item, scope) == []
      # Shape is before Build: its approval still counts.
      assert counting(work_item, @shape) == 1
    end

    test "a take in again writes a move with no member, and no approval of an earlier take " <>
           "in counts",
         %{scope: scope} do
      # Build is the first stage. Its first workflow is skipped, so no run is of Explore.
      returning!(scope, [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}], [])
      work_item = take_in!(scope) |> through_build!()
      assert [%GateDecision{kind: :approve, stage_id: @build, take_in: 1}] = decisions(work_item)

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      item = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, _again} = WorkItems.take_in_again(scope, item.public_id, %{owner_id: scope.user.id})
      assert %WorkItem{take_in: 2, stage_id: @build} = work_item = reload(work_item)

      assert %GateDecision{
               kind: :move,
               stage_id: @verify,
               to_stage_id: @build,
               automatic: true,
               user_id: nil,
               take_in: 2
             } = List.last(decisions(work_item))

      assert gate_approvals(work_item, scope) == []

      # A take in again lands on the first stage, so no stage before it has an approval
      # in the new take in. The move withdraws no approval made after it: Build's approval
      # of take in 2 counts, and the one of take in 1 does not.
      work_item = end_run!(work_item, verdict("passed"))
      assert %WorkItem{stage_id: @verify} = work_item
      assert counting(work_item, @build) == 1
      assert length(for d <- decisions(work_item), d.kind == :approve, do: d) == 2
    end

    test "the notes and a push leave out the move of a return", %{scope: scope} do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!()
      work_item = end_run!(work_item, verdict("changes-requested", @findings))

      assert %GateDecision{kind: :move, automatic: true, public_id: id} =
               List.last(decisions(work_item))

      assert Stages.notes(work_item) == []
      assert Apiary.Stages.Notes.find(work_item.id, id) == nil
    end

    test "the inputs after a return list the returning stage's outputs as returned, not moved",
         %{scope: scope} do
      loop = %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}]
        }
      }

      save!(scope, [
        passed_explore(),
        stage(@build, "Build", [loop], %{"gate" => %{"kind" => "none"}}),
        stage(
          @verify,
          "Verify",
          [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 5}}],
          %{"outputs" => [%{"type" => "verification", "required" => false}]}
        )
      ])

      work_item = take_in!(scope) |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify} = work_item
      work_item = returned_by(work_item, "# Criterion 2 fails")

      assert [{"verdict", :return}, {"verification", :return}] =
               for(%{from: from, type: type} <- Stages.inputs(work_item), do: {type, from})
    end

    # Explore, whose gate a person approves with the walkthrough, then Shape, a stage with
    # no workflow: the work item at Shape's gate.
    defp walkthrough_approved!(scope) do
      save!(scope, [
        explore_stage(%{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "walkthrough", "required" => false}
          ]
        }),
        stage(@shape, "Shape", [])
      ])

      work_item =
        take_in!(scope)
        |> end_run!(fn run, registered ->
          Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())
          {:ok, _version} = push_walkthrough(run, "main")
        end)

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      assert %WorkItem{stage_id: @shape} = work_item

      assert {:error, {:withdraw, {:approved, 1}}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @shape
               )

      work_item
    end

    test "a run withdraws a name whose person's approval a move back withdrew",
         %{scope: scope} do
      work_item = walkthrough_approved!(scope)
      {:ok, work_item} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      assert {:ok, %{number: 2, withdrawn: true}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )
    end

    test "a run withdraws a name a person approved in an earlier take in", %{scope: scope} do
      work_item = walkthrough_approved!(scope)
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      item = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, _again} = WorkItems.take_in_again(scope, item.public_id, %{owner_id: scope.user.id})
      assert %WorkItem{take_in: 2} = work_item = reload(work_item)

      assert {:ok, %{number: 2, withdrawn: true}} =
               Artifacts.withdraw({:run, live_run!(work_item)}, work_item, "walkthrough",
                 stage_id: @explore
               )
    end

    test "after a move back to Explore, Approve at Explore's gate confirms again",
         %{scope: scope} do
      work_item = take_in!(scope) |> end_run!(understood_result())

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
      assert %WorkItem{stage_id: @shape} = work_item
      assert Explore.current(work_item, DateTime.utc_now()).status == :shape

      # The move back withdraws the confirmation: Explore and its status in SQL agree.
      {:ok, work_item} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @explore} = work_item
      status = Explore.current(work_item, DateTime.utc_now()).status
      assert status != :shape
      assert Explore.statuses([work_item.id]) == %{work_item.id => status}
      assert Explore.confirmation(work_item.id, 1) == nil

      work_item = work_item |> reload() |> end_run!(understood_result())

      assert {:ok, %WorkItem{stage_id: @shape}} =
               Stages.approve(scope, work_item, nil, expect_stage: @explore)

      assert [%Confirmation{attempt: 1}, %Confirmation{attempt: 2} = newest] =
               Repo.all(
                 from c in Confirmation,
                   where: c.work_item_id == ^work_item.id,
                   order_by: c.confirmed_at
               )

      assert Explore.confirmation(work_item.id, 1).id == newest.id
      assert Explore.current(reload(work_item), DateTime.utc_now()).status == :shape
    end

    test "a process version without the stage a move landed on changes no place: each " <>
           "row's stage is placed in the version it was written under",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)
      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)

      work_item =
        work_item
        |> end_run!(pushes_one("walkthrough", "# Walkthrough 2", []))
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @verify} = work_item
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [1, 0]}

      # A version with no Build, saved while the work item is at Verify. The move landed on
      # Build in the version it was written under, so Shape's approval and Build's
      # approval after the move still count.
      document = Processes.version_for(work_item).document

      stages =
        for stage <- document["stages"], stage["id"] != @build do
          if stage["id"] == @verify,
            do: %{
              stage
              | "inputs" => Enum.reject(stage["inputs"], &(&1["type"] == "walkthrough"))
            },
            else: stage
        end

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      work_item = reload(work_item)
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [1, 0]}

      # Explore's confirmation still counts, so Explore's status stays Ready for Shape.
      assert %Confirmation{} = Explore.confirmation(work_item.id, work_item.take_in)
      assert Explore.current(work_item, DateTime.utc_now()).status == :shape
      assert Explore.statuses([work_item.id]) == %{work_item.id => :shape}

      # A version with Design before Build: Build is at place 4 there, and was at place 3
      # where it approved the walkthrough. A move back to Build under that version places
      # both stages in it, so it withdraws Build's approval and keeps Shape's.
      design = stage(Processes.new_stage_id(), "Design", [%{"workflow" => "shape-a-ticket"}])
      [explore, shape | later] = document["stages"]

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{
          document
          | "stages" => [explore, shape, design | later]
        })

      {:ok, work_item} = Stages.move(scope, work_item, @build, nil, expect_stage: @verify)
      assert counted(work_item) == %{"acceptance-criteria" => [1], "walkthrough" => [0, 0]}
      assert Explore.statuses([work_item.id]) == %{work_item.id => :shape}
    end

    test "a confirmation of a run with no stage is Explore's: a move back to Shape keeps it, " <>
           "a move back to Explore withdraws it",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)
      confirmation = Explore.confirmation(work_item.id, work_item.take_in)

      {1, _rows} =
        Repo.update_all(
          from(d in DispatchRun,
            where:
              d.work_item_id == ^work_item.id and d.take_in == ^work_item.take_in and
                d.attempt == ^confirmation.attempt
          ),
          set: [stage_id: nil]
        )

      {:ok, work_item} = Stages.move(scope, work_item, @shape, nil, expect_stage: @verify)
      assert Explore.confirmation(work_item.id, work_item.take_in).id == confirmation.id
      assert Explore.statuses([work_item.id]) == %{work_item.id => :shape}

      {:ok, work_item} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)
      assert Explore.confirmation(work_item.id, work_item.take_in) == nil
      refute Explore.statuses([work_item.id]) == %{work_item.id => :shape}
    end

    test "a forward Move withdraws no approval", %{scope: scope} do
      criteria_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item
        |> reload()
        |> end_run!(both(pushes_one("acceptance-criteria", "AC-1", []), verdict("passed")))

      {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      assert %WorkItem{stage_id: @build} = work_item
      assert counting(work_item, @shape) == 1

      {:ok, work_item} = Stages.move(scope, work_item, @verify, nil, expect_stage: @build)

      assert %GateDecision{kind: :move, stage_id: @build, to_stage_id: @verify} =
               List.last(decisions(work_item))

      assert counting(work_item, @shape) == 1
      assert counted(work_item)["acceptance-criteria"] == [1]
      assert %Confirmation{} = Explore.confirmation(work_item.id, work_item.take_in)
      assert Explore.statuses([work_item.id]) == %{work_item.id => :shape}
    end

    test "a move back to a stage after Explore's leaves the confirmation counting",
         %{scope: scope} do
      work_item = in_verify_with_outputs!(scope)
      confirmation = Explore.confirmation(work_item.id, work_item.take_in)
      assert %Confirmation{} = confirmation

      {:ok, work_item} = Stages.move(scope, work_item, @shape, nil, expect_stage: @verify)
      assert %WorkItem{stage_id: @shape} = work_item

      assert Explore.confirmation(work_item.id, work_item.take_in).id == confirmation.id
      assert Explore.current(work_item, DateTime.utc_now()).status == :shape
      assert Explore.statuses([work_item.id]) == %{work_item.id => :shape}
    end
  end

  describe "the fixture live_stage_run!/2" do
    test "hands a claimed run over with the registered run of its claim, which end_run! ends",
         %{scope: scope} do
      work_item = take_in!(scope)
      claimed = newest_run(work_item) |> Ecto.Changeset.change(state: :claimed) |> Repo.update!()

      %Apiary.Runs.Run{
        number:
          Apiary.RunEventsFixtures.next_run_number(claimed.organisation_id, claimed.workspace_id),
        organisation_id: claimed.organisation_id,
        workspace_id: claimed.workspace_id,
        node_run_id: claimed.run_id,
        dispatch_run_id: claimed.id
      }
      |> Ecto.Changeset.change(state: "pending")
      |> Apiary.RunEventsFixtures.insert_run!()

      assert %DispatchRun{id: id, state: :handed_over} = live_stage_run!(work_item)
      assert id == claimed.id
      assert [%{state: "running"}] = runs_of(claimed)

      end_run!(work_item, nil)
      assert [%{state: "completed"}] = runs_of(claimed)
    end

    defp runs_of(%DispatchRun{id: id}),
      do: Repo.all(from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^id)
  end

  describe "the entry an accept starts" do
    @scenarios %{"input" => "demo-scenarios"}

    # Explore, whose demo scenarios are optional and which stores none, then Shape with
    # `sequence`; the work item in Shape after the run of its first entry ended with no
    # verdict, which escalates.
    defp escalated_in_shape!(scope, sequence) do
      work_item = scope |> in_shape!(sequence) |> end_run!(nil)

      assert %WorkItem{stage_id: @shape, stage_state: :escalated, stage_entry: 0} = work_item
      assert %Escalation{cause: :run_stopped} = escalation(work_item)
      work_item
    end

    # The process of `escalated_in_shape!/2`, with `extra` on Shape; the work item with
    # the first run of Shape queued.
    defp in_shape!(scope, sequence, extra \\ %{}) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-scenarios",
          "base_view" => "document"
        })

      save!(scope, [
        explore_stage(%{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "demo-scenarios", "required" => false}
          ]
        }),
        stage(@shape, "Shape", sequence, extra)
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item
      work_item
    end

    defp loop_of(workflows),
      do: %{"loop" => %{"rounds" => 3, "body" => Enum.map(workflows, &%{"workflow" => &1})}}

    test "the next entry: its workflow, the run that starts_in/4 finds", %{scope: scope} do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "capture-demo"}
        ])

      assert %{accept_entry: "capture-demo"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "capture-demo", "Shape"}
      # At the click, the entry and the run come from one step.
      assert Map.delete(Stages.accept_starts(work_item), :version) == %{
               entry: "capture-demo",
               run: {:run, "capture-demo", "Shape"},
               approves: false
             }
    end

    test "two entries with the same workflow: the name of the entry the accept starts", %{
      scope: scope
    } do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "review-spec", "name" => "First review"},
          %{"workflow" => "review-spec", "name" => "Second review"}
        ])

      assert %{accept_entry: "First review"} = Stages.status(work_item, scope)

      {:ok, work_item} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)

      work_item = work_item |> reload() |> end_run!(nil)
      assert %WorkItem{stage_entry: 1, stage_state: :escalated} = work_item
      assert %{accept_entry: "Second review"} = Stages.status(work_item, scope)

      assert Map.delete(Stages.accept_starts(work_item), :version) == %{
               entry: "Second review",
               run: {:run, "review-spec", "Shape"},
               approves: false
             }
    end

    test "an escalation at a loop's first workflow: the entry after the loop", %{scope: scope} do
      work_item =
        scope
        |> in_shape!([
          loop_of(["write-spec", "review-spec"]),
          %{"workflow" => "plan-the-build", "name" => "Plan the build"}
        ])
        |> end_run!(
          verdict("escalate", [%{"text" => "The ticket has no goal.", "action" => "run_again"}])
        )

      assert %WorkItem{stage_entry: 0, loop_entry: 0, stage_state: :escalated} = work_item
      assert %{accept_entry: "Plan the build"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "plan-the-build", "Shape"}
    end

    test "every later entry held back, a required output missing: the loop the accept starts again",
         %{scope: scope} do
      work_item =
        scope
        |> in_shape!(
          [
            loop_of(["write-spec", "review-spec"]),
            %{"workflow" => "plan-the-build"},
            %{"workflow" => "capture-demos", "when" => @scenarios}
          ],
          %{"outputs" => [%{"type" => "walkthrough", "required" => true}]}
        )
        # In a loop, a run with no verdict runs the next workflow; `passed` leaves the loop.
        |> end_run!(nil)
        |> end_run!(verdict("passed"))
        |> end_run!(nil)

      assert %WorkItem{stage_entry: 1, stage_round: 1, stage_state: :escalated} = work_item

      # capture-demos is passed over, the walkthrough check fails, and the loop runs its
      # next round: the button reads Start write-spec, the run that starts.
      assert %{accept_entry: "write-spec", accept_needs: []} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "write-spec", "Shape"}

      assert Map.delete(Stages.accept_starts(work_item), :version) == %{
               entry: "write-spec",
               run: {:run, "write-spec", "Shape"},
               approves: false
             }
    end

    test "the next workflow not listed by the harness: that entry, which the stage waits for",
         %{scope: scope} do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "film-the-demo", "name" => "Film the demo"}
        ])

      :ok = Processes.record_declared(scope.workspace, ["shape-a-ticket"])

      assert %{accept_entry: "Film the demo"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == :none

      assert Map.delete(Stages.accept_starts(work_item), :version) == %{
               entry: "Film the demo",
               run: :none,
               approves: false
             }

      assert {:ok, %WorkItem{stage_state: :waiting_workflow, stage_entry: 1}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @shape)
    end

    test "a loop as the next entry: the loop's first workflow", %{scope: scope} do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{
            "loop" => %{
              "rounds" => 2,
              "body" => [
                %{"workflow" => "implement-the-change"},
                %{"workflow" => "review-the-change"}
              ]
            }
          }
        ])

      assert %{accept_entry: "implement-the-change"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "implement-the-change", "Shape"}
    end

    test "a named entry: its name from the process; the run is of its workflow", %{
      scope: scope
    } do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "verify-a-ticket", "name" => "Acceptance test run"}
        ])

      assert %{accept_entry: "Acceptance test run"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "verify-a-ticket", "Shape"}
    end

    test "a later entry whose condition is not met is passed over", %{scope: scope} do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "capture-demos", "when" => @scenarios},
          %{"workflow" => "verify-a-ticket"}
        ])

      assert %{accept_entry: "verify-a-ticket"} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == {:run, "verify-a-ticket", "Shape"}
    end

    test "the last entry: none, as the accept takes the stage to its gate", %{scope: scope} do
      work_item = escalated_in_shape!(scope, [%{"workflow" => "shape-a-ticket"}])

      assert %{accept_entry: nil, accept_needs: []} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == :none
    end

    # Shape requires no output: the accept passes over every later entry, the checks
    # pass and the gate follows, and no run of the stage starts.
    test "every later entry held back by its condition: none", %{scope: scope} do
      work_item =
        escalated_in_shape!(scope, [
          %{"workflow" => "shape-a-ticket"},
          %{"workflow" => "capture-demos", "when" => @scenarios}
        ])

      assert %{accept_entry: nil} = Stages.status(work_item, scope)
      assert Stages.starts_in(work_item, :accept) == :none
    end

    test "a work item that is not escalated: none", %{scope: scope} do
      save!(scope, [explore_stage(), stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}])])
      work_item = take_in!(scope)

      assert %{accept_entry: nil} = Stages.status(work_item, scope)
    end
  end

  describe "a type delivered after the gate" do
    # A process whose Explore delivers `pull-request` after its gate, with `gate` merged
    # into the stage; a work item taken in, whose adapter applies the kind and has the row
    # of the work item's target; and the content a run stores for that target.
    defp delivered_after_gate!(scope, gate, later \\ []) do
      {:ok, _type} =
        Artifacts.create_type(scope, scope.workspace, %{
          "name" => "pull-request",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      outputs = %{
        "outputs" => [
          %{"type" => "proposal", "required" => true},
          %{"type" => "pull-request", "required" => false}
        ]
      }

      version = save!(scope, [explore_stage(Map.merge(outputs, gate)) | later])

      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "after_gate"},
        "json_schema" => %{"type" => "object"}
      }

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
          set: [
            template: %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
          ]
        )

      work_item = take_in!(scope)
      %{adapter_id: adapter_id} = target = WorkItem.target(work_item)
      _row = Target.id_of(work_item.organisation_id, work_item.workspace_id, target)
      _collection = Apiary.WorkItemsFixtures.target_candidate!(work_item)

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^adapter_id),
          set: [change_kinds: ["pull-request"]]
        )

      content = %{
        "target" => %{"collection" => target.collection_external_ref},
        "title" => "Keep the sale price in the basket"
      }

      {work_item, Repo.get!(Node, adapter_id), content}
    end

    # The end of a run that pushes its result and `content` as a `pull-request`, then runs
    # `after_push` with the version.
    defp push_change(content, after_push \\ fn _version -> :ok end) do
      fn run, registered ->
        Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())

        {:ok, version} =
          Stages.Artifacts.push(
            {:run, run},
            Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
            "pull-request",
            [
              %{
                filename: "pull-request.json",
                content_type: "application/json",
                binary: Jason.encode!(content)
              }
            ],
            stage_id: @explore
          )

        after_push.(version)
      end
    end

    # The registered run with the access level `write` in its documents.
    @write %{run_documents: ~s({"access":"write"})}

    defp changes(adapter),
      do: for(%{kind: "change_request"} = entry <- Feed.entries(adapter), do: entry.data)

    # The stored file of `version` moved away until the test ends, as a store that cannot
    # read it.
    defp hide!(version) do
      [file] = Repo.preload(version, files: Artifacts.files_query()).files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")
      on_exit(fn -> File.rename(path <> ".away", path) end)
    end

    # Explore requires a `pull-request` as an output, and Shape as an input.
    defp requires_change!(scope, gate) do
      outputs = for type <- ~w(proposal pull-request), do: %{"type" => type, "required" => true}

      later =
        stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{
          "inputs" => [%{"type" => "pull-request", "required" => true}]
        })

      {work_item, _adapter, _content} =
        delivered_after_gate!(scope, Map.put(gate, "outputs", outputs), [later])

      work_item
    end

    # The work item as one taken in from a change request, of any collection.
    defp from_change_request!(work_item) do
      row =
        Apiary.DeliveryFixtures.seen_change_request_fixture(work_item.organisation_id,
          adapter_id: work_item.adapter_id,
          collection: "acme/other"
        )

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [source_change_request_id: row.id, item_id: nil, external_ref: nil]
        )

      reload(work_item)
    end

    test "no stage of a work item taken in from a change request requires the type", %{
      scope: scope
    } do
      work_item = scope |> requires_change!(%{}) |> from_change_request!()
      work_item = end_run!(work_item, understood_result(), @write)

      assert Stages.missing_outputs(work_item) == []

      assert %{state: :at_gate, gate: %{approvable?: true}, outputs: outputs} =
               Stages.status(work_item, scope)

      assert [%{required: true}, %{type: "pull-request", required: false, version: nil}] = outputs

      {:ok, work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      assert %{stage_id: @shape, stage_state: :running} = reload(work_item)

      assert [%{type: "pull-request", required: false, version: nil}] =
               Stages.inputs(work_item)
    end

    test "an approval at a gate none needs the type only for a work item with a ticket", %{
      scope: scope
    } do
      none = %{"gate" => %{"kind" => "none"}}
      taken_in = scope |> requires_change!(none) |> from_change_request!()
      assert %{stage_id: @shape} = end_run!(taken_in, understood_result(), @write)

      with_ticket = taken_in_fixture(scope)
      with_ticket = end_run!(with_ticket, understood_result(), @write)
      assert with_ticket.stage_id == @explore
      assert Stages.missing_outputs(with_ticket) == ["pull-request"]
    end

    test "an approval at the gate sends the version it covers to the adapter", %{scope: scope} do
      {work_item, adapter, content} = delivered_after_gate!(scope, %{})
      work_item = end_run!(work_item, push_change(content), @write)

      [pushed] = versions(work_item, "pull-request")
      assert pushed.delivery == nil
      assert changes(adapter) == []

      {:ok, _work_item} =
        Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

      assert %{delivery: :sent} = Repo.get!(Artifacts.Version, pushed.id)
      assert [%{"change_request_id" => id, "change_kind" => "pull-request"}] = changes(adapter)
      assert id == pushed.public_id
    end

    test "an approval whose version's file cannot be read is store_unavailable, and writes nothing",
         %{scope: scope} do
      {work_item, adapter, content} = delivered_after_gate!(scope, %{})
      work_item = end_run!(work_item, push_change(content), @write)
      [pushed] = versions(work_item, "pull-request")
      hide!(pushed)

      assert Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id) ==
               {:error, :store_unavailable}

      assert decisions(work_item) == []
      assert %{stage_id: @explore, stage_state: :at_gate} = reload(work_item)
      assert Repo.get!(Artifacts.Version, pushed.id).delivery == nil
      assert changes(adapter) == []
    end

    test "a gate none's approval sends the version it covers", %{scope: scope} do
      {work_item, adapter, content} =
        delivered_after_gate!(scope, %{"gate" => %{"kind" => "none"}})

      work_item = end_run!(work_item, push_change(content), @write)

      assert [%GateDecision{automatic: true, versions: covered}] = decisions(work_item)
      [pushed] = versions(work_item, "pull-request")
      assert pushed.public_id in covered
      assert %{delivery: :sent} = Repo.get!(Artifacts.Version, pushed.id)
      assert [%{"change_request_id" => id}] = changes(adapter)
      assert id == pushed.public_id
    end

    test "a gate none's approval sends no newer version that another workflow pushed",
         %{scope: scope} do
      {work_item, adapter, content} =
        delivered_after_gate!(scope, %{"gate" => %{"kind" => "none"}})

      other = Map.put(content, "title", "Change the sale price")

      work_item =
        end_run!(
          work_item,
          fn run, registered ->
            push_change(content).(run, registered)

            {:ok, _version} =
              Stages.Artifacts.push(
                {:run, %{run | workflow: "verify-a-ticket"}},
                Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
                "pull-request",
                [
                  %{
                    filename: "pull-request.json",
                    content_type: "application/json",
                    binary: Jason.encode!(other)
                  }
                ],
                stage_id: @explore
              )
          end,
          @write
        )

      [foreign, own] = versions(work_item, "pull-request")
      assert %{number: 2, workflow: "verify-a-ticket"} = foreign
      assert [%GateDecision{automatic: true, versions: covered}] = decisions(work_item)
      assert own.public_id in covered
      refute foreign.public_id in covered
      assert %{delivery: :sent} = Repo.get!(Artifacts.Version, own.id)
      assert Repo.get!(Artifacts.Version, foreign.id).delivery == nil
      assert [%{"change_request_id" => id}] = changes(adapter)
      assert id == own.public_id
    end

    test "a gate none's approval raises when the version's file cannot be read, and writes nothing",
         %{scope: scope} do
      {work_item, adapter, content} =
        delivered_after_gate!(scope, %{"gate" => %{"kind" => "none"}})

      assert_raise Apiary.Stages.DeliveryUnreadable, fn ->
        end_run!(work_item, push_change(content, &hide!/1), @write)
      end

      assert decisions(work_item) == []
      assert changes(adapter) == []
    end

    test "an accept that passes a gate none gets store_unavailable when the file cannot be read",
         %{scope: scope} do
      {work_item, adapter, content} =
        delivered_after_gate!(scope, %{"gate" => %{"kind" => "none"}})

      stopped = Map.merge(@write, %{exit_state: "failed", outcome_state: "failed"})
      work_item = end_run!(work_item, push_change(content, &hide!/1), stopped)
      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      assert Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @explore) ==
               {:error, :store_unavailable}

      assert decisions(work_item) == []
      assert %Escalation{} = escalation(work_item)
      assert changes(adapter) == []
    end
  end

  describe "the read at the click and the run the act starts" do
    # The run the act queued after `before`, as a read names it: `{:run, workflow,
    # stage_name}`; :none for no new run.
    defp queued_since(work_item, before) do
      case newest_run(work_item) do
        %DispatchRun{id: id} = run when is_nil(before) or id != before.id ->
          version = Processes.version_for(reload(work_item))
          {:run, run.workflow, Processes.stage(version, run.stage_id)["name"]}

        _same ->
          :none
      end
    end

    # Reads what `act` would start on `work_item`, does it with `act!`, which succeeds, and
    # compares the two.
    defp read_then_act!(work_item, act, noted, opts, act!) do
      before = newest_run(work_item)
      starts = Stages.starts_in(work_item, act, noted, opts)
      assert {:ok, _done} = act!.(reload(work_item))
      assert starts == queued_since(work_item, before)
      starts
    end

    # Reads what `act` would start on `work_item`, then does it with `act!`, which refuses
    # it with `refusal`: the act queues no run, and the read names none.
    defp read_then_refused!(work_item, act, noted, opts, act!, refusal) do
      before = newest_run(work_item)
      starts = Stages.starts_in(work_item, act, noted, opts)
      assert act!.(reload(work_item)) == {:error, refusal}
      assert queued_since(work_item, before) == :none
      assert starts == :none
    end

    # Explore with the gate that offers both tracks; Shape with `sequence`, whose gate
    # offers both too; Build.
    defp two_gates!(scope, sequence) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @switch_tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(@shape, "Shape", sequence, offering(["standard", "fast-track"])),
          stage(@build, "Build", [
            %{"workflow" => "make-a-small-change", "when" => %{"track" => "fast-track"}},
            %{"workflow" => "implement-changes"}
          ])
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
    end

    # The work item at Shape's gate, on the track that Explore's gate recorded.
    defp at_tracked_shape_gate!(scope, track) do
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: track)
      work_item = work_item |> reload() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      work_item
    end

    test "a move back reads the track the move leaves: it withdraws the track of a later gate",
         %{scope: scope} do
      two_gates!(scope, [
        %{"workflow" => "write-spec", "when" => %{"track" => "fast-track"}},
        %{"workflow" => "shape-a-ticket"}
      ])

      work_item = at_tracked_shape_gate!(scope, "standard")

      {:ok, _moved} =
        Stages.approve(scope, work_item, nil, track: "fast-track", expect_stage: @shape)

      # On Fast track Build runs make-a-small-change, then implement-changes.
      work_item =
        work_item |> reload() |> end_run!(verdict("passed")) |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      assert Stages.track(work_item) == "fast-track"

      # The move withdraws Shape's approval and its Fast track: Shape runs on Standard.
      assert {:run, "shape-a-ticket", "Shape"} =
               read_then_act!(
                 work_item,
                 {:move, @shape},
                 false,
                 [],
                 &Stages.move(scope, &1, @shape, nil, expect_stage: @build)
               )
    end

    test "Confirm's read checks what Confirm checks: an output a later version requires does not stop it",
         %{scope: scope} do
      shape = stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}])
      save!(scope, [explore_stage(), shape])
      work_item = take_in!(scope) |> end_run!(understood_result())

      required = [
        %{"type" => "proposal", "required" => true},
        %{"type" => "walkthrough", "required" => true}
      ]

      version = save!(scope, [explore_stage(%{"outputs" => required}), shape])

      # Explore's run on that version was asked for the walkthrough, so Approve is refused.
      Repo.update_all(
        from(d in DispatchRun, where: d.work_item_id == ^work_item.id),
        set: [process_version_id: version.id]
      )

      assert Stages.starts_in(work_item, :approve) == :none

      assert {:run, "shape-a-ticket", "Shape"} =
               read_then_act!(
                 work_item,
                 :confirm,
                 false,
                 [attempt: 1],
                 &WorkItems.confirm(scope, &1, 1)
               )
    end

    test "the escalation's Move back into a stage that was passed over runs it", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")

      assert {:run, "shape-a-ticket", "Shape"} =
               read_then_act!(
                 work_item,
                 {:move_back, @shape},
                 false,
                 [],
                 &Stages.resolve_escalation(scope, &1, {:move_back, @shape}, nil,
                   expect_stage: @build
                 )
               )
    end

    # Shape approves itself; Review, after it, is passed over without Shape's criteria.
    test "a move runs the stage it goes to, and a stage after it is passed over as before",
         %{scope: scope} do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", [], %{
          "gate" => %{"kind" => "none"},
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}]
        }),
        stage(@verify, "Review", [%{"workflow" => "review-scenarios"}], %{
          "when" => %{"input" => "acceptance-criteria"}
        }),
        stage(@build, "Build", [%{"workflow" => "implement-changes"}])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)
      work_item = work_item |> reload() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      assert {:run, "implement-changes", "Build"} =
               read_then_act!(
                 work_item,
                 {:move, @shape},
                 false,
                 [],
                 &Stages.move(scope, &1, @shape, nil, expect_stage: @build)
               )

      refute Enum.any?(runs(work_item), &(&1.stage_id == @verify))
    end

    # Explore; Shape, which approves itself; Review, whose run makes the walkthrough, with
    # the gate none and `review` merged into it; Build, which reads the walkthrough.
    defp review_stages(review) do
      [
        explore_stage(),
        stage(@shape, "Shape", [], %{
          "gate" => %{"kind" => "none"},
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}]
        }),
        stage(
          @verify,
          "Review",
          [%{"workflow" => "review-scenarios"}],
          Map.merge(
            %{
              "outputs" => [%{"type" => "walkthrough", "required" => true}],
              "gate" => %{"kind" => "none"}
            },
            review
          )
        ),
        stage(@build, "Build", [%{"workflow" => "implement-changes"}], %{
          "inputs" => [%{"type" => "walkthrough", "required" => true}]
        })
      ]
    end

    # The work item at Build's gate after Review approved its walkthrough, then the
    # process saved with `review` merged into Review.
    defp reviewed_then_saved!(scope, review) do
      save!(scope, review_stages(%{}))
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        work_item
        |> reload()
        |> end_run!(fn run, registered ->
          {:ok, _version} =
            Stages.Artifacts.push(
              {:run, run},
              Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              "walkthrough",
              [%{filename: "walkthrough.md", content_type: "text/markdown", binary: "# A"}],
              stage_id: run.stage_id
            )

          verdict("passed").(run, registered)
        end)
        |> end_run!(verdict("passed"))

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      save!(scope, review_stages(review))
      reload(work_item)
    end

    # No acceptance criteria count, so the move passes Review over.
    test "a move withdraws the approval of a stage it passes over: the stage after it waits",
         %{scope: scope} do
      work_item =
        reviewed_then_saved!(scope, %{"when" => %{"input" => "acceptance-criteria"}})

      assert :none =
               read_then_act!(
                 work_item,
                 {:move, @shape},
                 false,
                 [],
                 &Stages.move(scope, &1, @shape, nil, expect_stage: @build)
               )

      assert %WorkItem{stage_id: @build, stage_state: :waiting_inputs} = reload(work_item)
    end

    # No acceptance criteria count, so Review passes its run over and approves its
    # walkthrough again for Build.
    test "a move into a stage that approves itself reads its new approval in the stage after it",
         %{scope: scope} do
      work_item =
        reviewed_then_saved!(scope, %{
          "sequence" => [
            %{"workflow" => "review-scenarios", "when" => %{"input" => "acceptance-criteria"}}
          ]
        })

      assert {:run, "implement-changes", "Build"} =
               read_then_act!(
                 work_item,
                 {:move, @verify},
                 false,
                 [],
                 &Stages.move(scope, &1, @verify, nil, expect_stage: @build)
               )
    end

    test "the escalation's Move back reads no run while the stage is not escalated",
         %{scope: scope} do
      work_item = at_build_gate!(scope)
      assert Stages.starts_in(work_item, {:move_back, @shape}) == :none
      assert {:run, _workflow, "Shape"} = Stages.starts_in(work_item, {:move, @shape})

      assert {:error, _refused} =
               Stages.resolve_escalation(scope, work_item, {:move_back, @shape}, nil,
                 expect_stage: @build
               )
    end

    # An escalation offered a switch leaves only the switch and Move back.
    test "a move that the open escalation refuses reads no run", %{scope: scope} do
      work_item = escalated_in_build!(scope, "fast-track")
      assert Stages.starts_in(work_item, {:move, @build}) == :none
      assert {:error, :invalid} = Stages.move(scope, work_item, @build, nil, expect_stage: @build)
    end

    # Each act, with the work item where it acts, the read's arguments and the act.
    defp act_case(:approve, scope) do
      feedback_process!(scope)

      {shaped_with_criteria!(scope), :approve, false, [],
       &Stages.approve(scope, &1, nil, expect_stage: @shape)}
    end

    defp act_case(:approve_with_track, scope) do
      two_gates!(scope, [%{"workflow" => "shape-a-ticket"}])

      {at_tracked_shape_gate!(scope, "standard"), :approve, false, [track: "fast-track"],
       &Stages.approve(scope, &1, nil, track: "fast-track", expect_stage: @shape)}
    end

    defp act_case(:confirm, scope) do
      switch_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())

      {work_item, :confirm, false, [track: "standard", attempt: 1],
       &WorkItems.confirm(scope, &1, 1, track: "standard")}
    end

    # A move took the work item from Explore to Shape's gate, where Approve would start
    # Build: Confirm of Explore's proposal is refused there.
    defp act_case(:confirm_after_a_move, scope) do
      save!(scope, [
        explore_stage(),
        stage(@shape, "Shape", []),
        stage(@build, "Build", [%{"workflow" => "implement-changes"}])
      ])

      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @explore)
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item

      {work_item, :confirm, false, [attempt: 1], &WorkItems.confirm(scope, &1, 1),
       {:refused, :stage_changed}}
    end

    defp act_case(:request_changes, scope) do
      feedback_process!(scope)

      {shaped_with_criteria!(scope), :request_changes, true, [],
       &Stages.request_changes(scope, &1, "Keep version 2.", nil, expect_stage: @shape)}
    end

    defp act_case(:request_changes_return, scope) do
      returning!(scope)
      work_item = take_in!(scope) |> through_build!() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      {work_item, :request_changes, true, [],
       &Stages.request_changes(scope, &1, "Add the PDF.", nil, expect_stage: @verify)}
    end

    defp act_case(:accept, scope) do
      {stopped_in_build!(scope), :accept, false, [],
       &Stages.resolve_escalation(scope, &1, :accept, nil, expect_stage: @build)}
    end

    defp act_case(:another_round, scope) do
      {stopped_in_build!(scope), :another_round, false, [],
       &Stages.resolve_escalation(scope, &1, :another_round, nil, expect_stage: @build)}
    end

    defp act_case(:another_round_with_a_note, scope) do
      {stopped_in_build!(scope), :another_round, true, [],
       &Stages.resolve_escalation(scope, &1, :another_round, "Use PDF.", expect_stage: @build)}
    end

    defp act_case(:move_back, scope) do
      {at_build_gate!(scope), {:move, @shape}, false, [],
       &Stages.move(scope, &1, @shape, nil, expect_stage: @build)}
    end

    defp act_case(:move_back_with_a_note, scope) do
      {at_build_gate!(scope), {:move, @shape}, true, [],
       &Stages.move(scope, &1, @shape, "Plan again.", expect_stage: @build)}
    end

    defp act_case(:move_back_into_a_stage_passed_over, scope) do
      {escalated_in_build!(scope, "fast-track"), {:move, @shape}, false, [],
       &Stages.move(scope, &1, @shape, nil, expect_stage: @build)}
    end

    defp act_case(:escalation_move_back, scope) do
      {escalated_in_build!(scope, "fast-track"), {:move_back, @shape}, true, [],
       &Stages.resolve_escalation(scope, &1, {:move_back, @shape}, "Plan again.",
         expect_stage: @build
       )}
    end

    # At Build's gate, with no escalation: there is no Move back to resolve one.
    defp act_case(:escalation_move_back_with_no_escalation, scope) do
      {at_build_gate!(scope), {:move_back, @shape}, false, [],
       &Stages.resolve_escalation(scope, &1, {:move_back, @shape}, nil, expect_stage: @build),
       {:refused, :not_escalated}}
    end

    defp act_case(:switch, scope) do
      {escalated_in_build!(scope, "fast-track"), {:switch, "standard"}, false, [],
       &Stages.resolve_escalation(scope, &1, {:switch, "standard"}, nil, expect_stage: @build)}
    end

    defp act_case(:switch_with_a_note, scope) do
      {escalated_in_build!(scope, "fast-track"), {:switch, "standard"}, true, [],
       &Stages.resolve_escalation(scope, &1, {:switch, "standard"}, "Plan again.",
         expect_stage: @build
       )}
    end

    # At Build's gate on Fast track, with no escalation: there is no switch to resolve one.
    defp act_case(:switch_with_no_escalation, scope) do
      switch_process!(scope)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")
      work_item = work_item |> reload() |> end_run!(verdict("passed"))
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

      {work_item, {:switch, "standard"}, false, [],
       &Stages.resolve_escalation(scope, &1, {:switch, "standard"}, nil, expect_stage: @build),
       {:refused, :not_escalated}}
    end

    # Build escalated on Fast track, with the gate none and Verify after it: the escalation
    # offers a switch to Standard, so it has no Accept as it is.
    defp act_case(:accept_where_a_switch_is_offered, scope) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => @switch_tracks,
        "stages" => [
          explore_stage(offering(["standard", "fast-track"])),
          stage(@shape, "Shape", [%{"workflow" => "shape-a-ticket"}], %{"when" => @on_standard}),
          stage(@build, "Build", [%{"workflow" => "make-a-small-change"}], %{
            "gate" => %{"kind" => "none"}
          }),
          stage(@verify, "Verify", [%{"workflow" => "verify-a-ticket"}])
        ]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      work_item = take_in!(scope) |> end_run!(understood_result())
      {:ok, _moved} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

      work_item =
        work_item
        |> reload()
        |> end_run!(verdict("escalate", [again("A server check reads it.")]))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert Stages.accept_starts(work_item).run == :none

      {work_item, :accept, false, [],
       &Stages.resolve_escalation(scope, &1, :accept, nil, expect_stage: @build),
       {:refused, :invalid}}
    end

    defp act_case(:check_again, scope) do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: scope.workspace.organisation_id,
        workspace_id: scope.workspace.id,
        choice: :repository,
        version_kind: :commit,
        version_name: String.duplicate("c3", 20),
        harness: "extends:\n  git: https://code.example.com/acme/harness\n  stack: core\n"
      })

      :ok = Processes.record_declared(scope.workspace, ["review"])
      save!(scope, [stage(@explore, "Explore", [%{"workflow" => "capture-demo"}])])
      work_item = take_in!(scope)
      assert work_item.stage_state == :waiting_workflow

      {work_item, :found, false, [],
       &Stages.check_workflows(scope, &1, fn _scope, _workspace -> {:ok, ["capture-demo"]} end)}
    end

    defp act_case(:next_run, scope) do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))

      {work_item, :next_run, false, [],
       &WorkItems.answer(scope, &1, newest_run(&1).attempt, %{"1" => "PDF."})}
    end

    defp act_case(:next_run_with_a_comment, scope) do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(asking("Which export format?", false))
      round = %{answers: [%{"id" => "q1", "note" => "PDF."}], comment: "Keep the CSV too."}

      {work_item, :next_run, true, [],
       &WorkItems.another_round(scope, &1, newest_run(&1).attempt, round)}
    end

    # Build's plan-the-build stopped: Build escalated at its second entry.
    defp stopped_in_build!(scope) do
      feedback_process!(scope)
      work_item = in_build!(scope) |> end_run!(nil)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      work_item
    end

    # Each row starts a run, unless its act is refused: the read then names none.
    for act <- ~w(approve approve_with_track confirm confirm_after_a_move request_changes
                  request_changes_return accept accept_where_a_switch_is_offered another_round
                  another_round_with_a_note move_back move_back_with_a_note
                  move_back_into_a_stage_passed_over escalation_move_back
                  escalation_move_back_with_no_escalation switch
                  switch_with_a_note switch_with_no_escalation check_again next_run
                  next_run_with_a_comment)a do
      test "#{act}: the read at the click is the run the act starts", %{scope: scope} do
        act_case(unquote(act), scope) |> compared!()
      end
    end

    defp compared!({work_item, act, noted, opts, act!, {:refused, refusal}}),
      do: read_then_refused!(work_item, act, noted, opts, act!, refusal)

    defp compared!({work_item, act, noted, opts, act!}),
      do: assert({:run, _workflow, _stage} = read_then_act!(work_item, act, noted, opts, act!))
  end
end

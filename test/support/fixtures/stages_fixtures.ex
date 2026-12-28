defmodule Apiary.StagesFixtures do
  @moduledoc """
  Work items placed by the stage runner (`Apiary.Stages`), with the workflow model on: a
  take in of a Backlog ticket, and the end of a run as its projection settles it.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Processes, Repo, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.{DispatchRun, Settle}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @doc """
  `document`, a process document of either schema, with the stage `id` changed by `fun`:
  the stages of a `qory.process/v1` document, else as the Workflows page changes them
  (`ApiaryWeb.StagesLive.Draft.update_stage/3`).
  """
  def update_stage(%{"stages" => stages} = document, id, fun),
    do: %{document | "stages" => Enum.map(stages, &if(&1["id"] == id, do: fun.(&1), else: &1))}

  def update_stage(document, id, fun),
    do: ApiaryWeb.StagesLive.Draft.update_stage(document, id, fun)

  @doc """
  `fun`, a change of the Workflows page (`ApiaryWeb.StagesLive.Draft`), applied to
  `document`: the stages of a `qory.process/v1` document are changed as those of a v2
  document's one process, and `fun`'s new stage id, if it gives one, comes back with the
  document.
  """
  def on_stages(%{"stages" => stages} = document, fun) do
    shell = %{
      "schema" => "qory.process/v2",
      "processes" => [
        %{
          "id" => "pr_0000000000",
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => stages
        }
      ]
    }

    case fun.(shell) do
      {%{} = changed, id} -> {%{document | "stages" => Processes.stages(changed)}, id}
      changed -> %{document | "stages" => Processes.stages(changed)}
    end
  end

  def on_stages(document, fun), do: fun.(document)

  @doc """
  An acceptance criteria document in the format of `acceptance-criteria.schema.json`:
  criteria `ac-1` to `ac-3`, `ac-2` removed, with the words of `overrides` merged in.
  """
  def criteria_document(overrides \\ %{}) do
    Map.merge(
      %{
        "summary" => "The checkout takes a gift card.",
        "criteria" => [
          %{"id" => "ac-1", "text" => "The checkout takes a gift card code.", "check" => "Tests"},
          %{
            "id" => "ac-2",
            "text" => "A gift card pays for delivery too.",
            "check" => "Tests",
            "removed" => %{"reason" => "Delivery is outside this work item."}
          },
          %{
            "id" => "ac-3",
            "text" => "The basket shows what the gift card leaves to pay.",
            "check" => "Demo: Pay with a gift card"
          }
        ]
      },
      overrides
    )
  end

  @doc "A verification document in the format of `verification.schema.json`."
  def verification_document(overrides \\ %{}) do
    Map.merge(
      %{
        "target_version" => String.duplicate("a1", 20),
        "criteria_version" => 1,
        "matrix" => [
          %{"criterion" => "ac-1", "state" => "met", "evidence" => "gift_card_test.exs passed."},
          %{"criterion" => "ac-3", "state" => "not_met", "evidence" => "The total stays."}
        ],
        "failed_scenarios" => [],
        "model_families" => ["claude"]
      },
      overrides
    )
  end

  @doc """
  The one file of a version of `type` with `document` as JSON, as `Apiary.Artifacts.push/5`
  takes it: `acceptance-criteria.json` for the acceptance criteria and
  `verification.json` for the verification, else `<type>.json`.
  """
  def json_file(type, document),
    do: %{
      filename: "#{type}.json",
      content_type: "application/json",
      binary: Jason.encode!(document)
    }

  @doc """
  Makes the one file of `version` in the store the bytes `document`: for a document that a
  push refuses, or one that cannot be read. A version's file is written once otherwise.
  """
  def stored_document!(%Apiary.Artifacts.Version{id: id}, document) when is_binary(document) do
    store = Apiary.Artifacts.Store.impl()
    {:ok, staged} = store.stage({:binary, document}, 1_000_000)
    {:ok, key} = store.commit(staged)

    {1, _rows} =
      Repo.update_all(
        from(f in Apiary.Artifacts.ArtifactFile, where: f.version_id == ^id),
        set: [store_key: key]
      )

    :ok
  end

  @doc """
  Writes the place of a work item to its process row (`Apiary.Stages.process_row!/2`),
  where the stage runner and the pages read it, for a set-up that places a work item
  directly: for the work item `id`, the place its row has, changed by `fields`; for a work
  item given whole, the place it carries, changed by `fields`.
  """
  def place_row!(work_item, fields \\ [])

  def place_row!(%WorkItem{} = work_item, fields) do
    work_item = struct!(work_item, fields)
    version = work_item.stage_id && Processes.version_for(work_item)
    :ok = Apiary.Stages.process_row!(work_item, version)
  end

  def place_row!(id, fields) when is_binary(id),
    do: id |> then(&Repo.get!(WorkItem, &1)) |> Apiary.Stages.at_row() |> place_row!(fields)

  @doc """
  Writes `fields` to the work item `id`: its place to its process row (`place_row!/2`),
  the rest to the work item.
  """
  def update_work_item!(id, fields) do
    {place, rest} = Keyword.split(fields, Apiary.WorkItems.WorkItemProcess.place_fields())

    if rest != [],
      do: {1, _rows} = Repo.update_all(from(w in WorkItem, where: w.id == ^id), set: rest)

    if place != [], do: :ok = place_row!(id, place)
    :ok
  end

  @doc """
  A ticket of the scope's Backlog taken in: the work item as it is after the take in,
  with the target of its ticket's collection, as a confirmation of a proposal that names
  it sets it (`Apiary.WorkItemsFixtures.confirmed_target!/1`).
  """
  def taken_in_fixture(%Scope{} = scope) do
    ticket = Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope)
    {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
    Apiary.WorkItemsFixtures.confirmed_target!(work_item)
  end

  @doc """
  Gives the work item a version of its questions with one open question no other test
  asks, asked by the registered run whose number is `asked_run`, written as a member's
  action, then moves the stored copy of its file away until the test ends, as a store
  that cannot read it. Returns the stored copy's path. A question counts once the file
  can be read again where `asked_run` is a run of the work item's take in
  (`Apiary.Explore.Questions.open_in_take_in/2`, `asked_before!/1`).
  """
  def unreadable_questions!(%Scope{} = scope, %WorkItem{} = work_item, asked_run)
      when is_integer(asked_run) do
    question = %{
      "id" => "q1",
      "question" => "Which basket #{System.unique_integer([:positive])}?",
      "options" => [],
      "state" => "open",
      "about" => %{"work_item" => true},
      "asked" => %{"run" => asked_run, "at" => "2026-11-04T10:00:00Z"}
    }

    {:ok, version} =
      Apiary.Artifacts.push({:member_action, scope}, work_item, "questions", [
        Apiary.Explore.Questions.file(%{"questions" => [question]})
      ])

    [file] = version.files
    {:ok, path} = Apiary.Artifacts.open_file(file)
    File.rename!(path, path <> ".away")
    ExUnit.Callbacks.on_exit(fn -> File.rename(path <> ".away", path) end)
    path
  end

  @doc """
  Makes `dispatch_run`, the first run of its take in and not ended, the second run of
  that take in. A first run is inserted before it, which registered, ended by its exit
  and was settled, as a run that asked does before a send while its questions wait.
  Returns the number of the first run's registered run, the run that asked, for
  `unreadable_questions!/3`.
  """
  def asked_before!(%DispatchRun{attempt: 1, state: state} = dispatch_run)
      when state != :ended do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
        set: [attempt: 2, of: max(dispatch_run.of, 2)]
      )

    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    %{run: %Run{number: number}} =
      Apiary.WorkItemsFixtures.explore_run_fixture(work_item,
        take_in: dispatch_run.take_in,
        attempt: 1
      )

    number
  end

  @doc "A work item at Explore's gate: taken in, its run ended with a proposal."
  def explore_gate_fixture(%Scope{} = scope),
    do: scope |> taken_in_fixture() |> end_run!(Apiary.WorkItemsFixtures.understood_result())

  @doc "A work item at Shape's gate: Explore's proposal confirmed."
  def shape_gate_fixture(%Scope{} = scope) do
    work_item = explore_gate_fixture(scope)
    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
  end

  @doc """
  The process of the scope's workspace saved with one stage, Explore, at a person's gate:
  a confirmation there finishes the work item's last stage.
  """
  def one_stage_process_fixture(%Scope{} = scope) do
    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          %{
            "id" => "st_r79kph11eg",
            "name" => "Explore",
            "inputs" => [],
            "sequence" => [%{"workflow" => "explore-a-ticket"}],
            "outputs" => [%{"type" => "proposal", "required" => true}],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          }
        ]
      })

    version
  end

  @doc """
  The current process version of `workspace` written again as a `qory.process/v2` file,
  in place: its stages as the process that starts at take in, then Fix failed checks, a
  process of one stage, Fix, that a member starts. Returns Fix failed checks.
  """
  def fix_process_fixture(workspace) do
    version = Processes.current(workspace)

    taken_in = %{
      "id" => Processes.process_id(workspace.id),
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "stages" => version.document["stages"]
    }

    fix = %{
      "id" => "pr_3k8mwq5z2c",
      "name" => "Fix failed checks",
      "start" => %{"member" => true},
      "stages" => [
        %{
          "id" => "st_7h2xn4c9pd",
          "name" => "Fix",
          "sequence" => [%{"workflow" => "fix-checks"}],
          "gate" => %{"kind" => "none"}
        }
      ]
    }

    document =
      version.document
      |> Map.drop(["stages"])
      |> Map.merge(%{"schema" => "qory.process/v2", "processes" => [taken_in, fix]})

    version |> Ecto.Changeset.change(document: document) |> Repo.update!()
    fix
  end

  @doc """
  The current process version of `workspace` written again, in place, as a
  `qory.process/v2` file whose processes start on `entries`, as the run tests give them:
  Deliver, the stages of the version's taken-in process, which starts at take in, then
  one process for each entry, in order, of one stage with no gate that runs the entry's
  workflow, else none. A process starts on the entry's `when`, and from the "..." menu
  where it has a workflow; it has the entry's `round_limit`, `machine` and `access`, and
  one with no workflow, which merges the base, writes. Deliver may start at each stage
  but its first that has a workflow, picked by the entry `picked_by` names. A save of the
  file afterwards replaces it. Returns the version.

  A process's id is `start_id/1` of the entry's id, and its stage's id is derived the
  same way.
  """
  def starts_fixture(workspace, entries, picked_by \\ nil) do
    picked_by = picked_by && start_id(picked_by)

    version = Processes.current(workspace)
    stages = Processes.take_in_process(version)["stages"]

    deliver =
      put_start_stage(
        %{
          "id" => Processes.process_id(workspace.id),
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => stages
        },
        stages,
        picked_by
      )

    document =
      version.document
      |> Map.drop(["stages", "processes"])
      |> Map.merge(%{
        "schema" => "qory.process/v2",
        "processes" => [deliver | Enum.map(entries, &start_process/1)]
      })

    version |> Ecto.Changeset.change(document: document) |> Repo.update!()
  end

  defp put_start_stage(process, [_first | rest], picked_by) do
    case for(stage <- rest, Apiary.Stages.Runner.workflows(stage) != [], do: stage["id"]) do
      [] ->
        process

      [default | _rest] = from ->
        start = %{"from" => from, "default" => default}
        start = if picked_by, do: Map.put(start, "picked_by", picked_by), else: start
        Map.put(process, "start_stage", start)
    end
  end

  defp put_start_stage(process, [], _picked_by), do: process

  @doc "The id of the process that `starts_fixture/3` makes of the entry with the id `id`."
  def start_id(id), do: Processes.process_id("start:" <> id)

  defp start_process(%{"id" => id} = entry) do
    workflow = entry["workflow"]

    start =
      entry
      |> Map.get("when", %{})
      |> Map.take(["event", "feedback"])
      |> then(&if(workflow, do: Map.put(&1, "member", true), else: &1))

    stage = %{
      "id" => "st_" <> binary_part(Processes.process_id("stage:" <> id), 3, 10),
      "name" => workflow || id,
      "inputs" => [],
      "sequence" => if(workflow, do: [%{"workflow" => workflow}], else: []),
      "outputs" => [],
      "gate" => %{"kind" => "none"}
    }

    %{"id" => start_id(id), "name" => workflow || id, "start" => start, "stages" => [stage]}
    |> Map.merge(Map.take(entry, ["round_limit", "machine", "access"]))
    |> then(&if(workflow, do: &1, else: Map.put(&1, "access", "write")))
  end

  @doc """
  The ticket `ticket` of the scope's Backlog taken in and taken through its one stage
  (`one_stage_process_fixture/1`): the work item as it is once it finished.
  """
  def finished_fixture(%Scope{} = scope, ticket) do
    one_stage_process_fixture(scope)
    {:ok, taken} = WorkItems.take_in(scope, ticket.public_id)

    work_item =
      end_run!(
        Apiary.Stages.at_row(Repo.get!(WorkItem, taken.id)),
        Apiary.WorkItemsFixtures.understood_result()
      )

    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
  end

  @doc """
  A run of the process that starts on a conflict, queued beside `run`, a run of a stage of
  its work item, in the same target; with `state` `:ended`, it ended since. Needs a work
  item that the process has placed.
  """
  def conflict_run_fixture(%DispatchRun{} = run, state \\ :waiting) do
    starts_fixture(Repo.get!(Apiary.Organisations.Workspace, run.workspace_id), [
      %{
        "id" => "resolve-conflicts",
        "workflow" => "resolve-conflicts",
        "when" => %{"event" => "change.conflicted"}
      }
    ])

    work_item = Repo.get!(WorkItem, run.work_item_id)

    {:ok, conflict} =
      Repo.transact(fn ->
        Apiary.Stages.queue_fact_run(work_item, start_id("resolve-conflicts"),
          target: run.target_id
        )
      end)

    if state == :ended,
      do:
        conflict
        |> Ecto.Changeset.change(state: :ended, end_cause: :superseded)
        |> Repo.update!(),
      else: conflict
  end

  @doc "A waiting run of the queue at the place of `run`, a run of the queue, newer than it."
  def newer_run_fixture(%DispatchRun{} = run) do
    Repo.insert!(%{
      run
      | id: nil,
        run_id: Ecto.UUID.generate(),
        attempt: run.attempt + 1,
        of: run.of + 1,
        state: :waiting
    })
  end

  @doc "The newest run of the queue of the work item."
  def newest_run(%WorkItem{id: id}) do
    Repo.one(
      from r in DispatchRun,
        where: r.work_item_id == ^id,
        order_by: [desc: r.take_in, desc: r.attempt],
        limit: 1
    )
  end

  @doc """
  A live run of the queue at the stage `stage_id` (nil for the work item's stage), handed
  over: the work item's newest run when it is at that stage and has not ended, else a new
  run there, with the next attempt. A run not yet handed over is handed over, with a
  registered run (`Apiary.Runs.Run`) that is running, as after the run's first events.
  For a test that needs a live run where the stage runner starts none: at a stage that
  runs no workflow, or at a stage whose runs ended, for a push after them. No step of the
  stage runner follows.
  """
  def live_stage_run!(%WorkItem{} = work_item, stage_id \\ nil) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    stage_id = stage_id || work_item.stage_id

    case newest_run(work_item) do
      %DispatchRun{stage_id: ^stage_id, state: :handed_over} = run ->
        run

      %DispatchRun{stage_id: ^stage_id, state: state} = run when state != :ended ->
        hand_over!(run)

      newest ->
        attempt = if newest, do: newest.attempt + 1, else: 1

        %DispatchRun{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id
        }
        |> DispatchRun.queue_changeset(%{
          work_item_id: work_item.id,
          step: if(newest, do: newest.step, else: "build"),
          take_in: work_item.take_in || 1,
          attempt: attempt,
          of: attempt,
          queued_at: DateTime.utc_now()
        })
        # In the target its queue gives it (`Apiary.Dispatches.queue_stage/3`).
        |> Ecto.Changeset.change(
          stage_id: stage_id,
          target_id: hd(WorkItemTarget.run_targets(work_item))
        )
        |> Repo.insert!()
        |> hand_over!()
    end
  end

  # The run handed over, with a registered run that is running, as after the run's first
  # events: the registered run a claim wrote, else a new one. `insert_run!/2` writes a new
  # one onto the record written when the run was queued, where it has one.
  defp hand_over!(%DispatchRun{} = run) do
    started = %{state: "running", started_at: DateTime.utc_now()}
    claimed = from r in Run, where: r.dispatch_run_id == ^run.id and not is_nil(r.registered_at)

    case Repo.one(claimed) do
      %Run{} = claimed ->
        claimed |> Ecto.Changeset.change(started) |> Repo.update!()

      nil ->
        %Run{
          number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          node_run_id: run.run_id,
          dispatch_run_id: run.id
        }
        |> Ecto.Changeset.change(started)
        |> Apiary.RunEventsFixtures.insert_run!()
    end

    run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()
  end

  @doc """
  A version of `type` with `files` that a live run at the stage `stage_id` (nil for the
  work item's stage) pushes (`live_stage_run!/2`), raising on a refusal of
  `Apiary.Artifacts.push/5`.
  """
  def stage_version!(%WorkItem{} = work_item, type, files, stage_id \\ nil) do
    run = live_stage_run!(work_item, stage_id)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

    {:ok, version} =
      Apiary.Artifacts.push({:run, run}, work_item, type, files, stage_id: run.stage_id)

    version
  end

  @doc """
  Ends the runs of the work item that go on, such as one of a stage that a move left or
  `live_stage_run!/2`'s, with no step of the stage runner: a run that goes on holds the
  gate.
  """
  def end_runs!(%WorkItem{id: id}) do
    Repo.update_all(
      from(r in DispatchRun, where: r.work_item_id == ^id and r.state != :ended),
      set: [state: :ended, end_cause: :run_ended]
    )
  end

  @doc """
  Raises an open blocking finding of the stage of the run of the queue `run`, with the
  point `point` and the fix "Subtract the discount first.", as a reviewer's run posts it
  (`Apiary.Findings.post/3`), on the run's target. `run_id` is the registered run's id, for
  a test that reads which run raised it. Its number, such as 1 for `f1`.
  """
  def blocking_finding!(%DispatchRun{} = run, point, run_id \\ Ecto.UUID.generate()) do
    work_item = Repo.get!(WorkItem, run.work_item_id)

    :ok =
      Apiary.Runs.Target.insert_new(
        run.organisation_id,
        run.workspace_id,
        [Apiary.Runs.Target.dispatched(run.id)],
        on_conflict: :nothing
      )

    event = %{
      kind: "raise",
      by: "code-reviewer",
      ref: "r#{System.unique_integer([:positive])}",
      target_id: Apiary.Runs.Target.dispatched_id(run.workspace_id, run.id),
      stage_id: run.stage_id,
      source_kind: "reviewer",
      source_name: "code-reviewer",
      severity: "blocking",
      place: %{"quote" => "total = price + tax - discount"},
      point: point,
      problem: "The tax is charged on the full price.",
      fix: "Subtract the discount first.",
      proof: "An order of 100.00 totals 110.00."
    }

    {:ok, %{created: [{_ref, "f" <> number}]}} =
      Apiary.Findings.post(
        Apiary.Stages.at_row(work_item),
        %{run_id: run_id, dispatch_run_id: run.id},
        %{bases: [], events: [event]}
      )

    String.to_integer(number)
  end

  @doc """
  Ends the newest run of the work item by its exit, with `result` what the run pushed
  during the run, before it ended (`Apiary.WorkItemsFixtures.push_result!/3`, nil for
  nothing, or a function of the run of the queue and the registered run that pushes it), and the
  registered run's columns `run_changes` changes, settles it as the projection does (`Apiary.Dispatches.Settle.settle/1`)
  and tells what changed. The work item as it is after.
  """
  def end_run!(%WorkItem{} = work_item, result, run_changes \\ %{}),
    do: end_run_of_queue!(newest_run(work_item), result, run_changes)

  @doc """
  `end_run!/3` for the run of the queue `run`, such as one target's run of a stage whose
  entry runs once for each target. The run's work item as it is after.
  """
  def end_run_of_queue!(%DispatchRun{} = run, result, run_changes \\ %{}) do
    now = DateTime.utc_now()

    # A run that a claim registered or `live_stage_run!/2` handed over has its registered
    # run already; it ends that one.
    live =
      from r in Run,
        where: r.dispatch_run_id == ^run.id and not is_nil(r.registered_at),
        where: r.state not in ^Run.ended_states()

    registered =
      case Repo.one(live) do
        %Run{} = live ->
          live

        nil ->
          %Run{
            number:
              Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            node_run_id: run.run_id,
            dispatch_run_id: run.id
          }
      end
      |> Ecto.Changeset.change(%{
        state: "completed",
        exit_state: "completed",
        started_at: DateTime.add(now, -90, :second),
        exited_at: DateTime.add(now, -60, :second),
        outcome_state: "succeeded",
        outcome_time: DateTime.add(now, -60, :second),
        outcome_received_at: DateTime.add(now, -700, :second),
        outcome_digest: :crypto.strong_rand_bytes(32)
      })
      |> Ecto.Changeset.change(run_changes)
      |> saved_run!()

    # What the run pushes, it pushes while it is live (`Apiary.Artifacts.push/5` refuses a
    # run that ended); then it ends.
    cond do
      is_function(result, 2) -> result.(run, registered)
      result -> Apiary.WorkItemsFixtures.push_result!(run, registered, result)
      true -> nil
    end

    run
    |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
    |> Repo.update!()

    run.id |> Settle.settle() |> Apiary.Dispatches.broadcast()
    Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))
  end

  defp saved_run!(%Ecto.Changeset{data: %Run{id: nil}} = changeset),
    do: Apiary.RunEventsFixtures.insert_run!(changeset)

  defp saved_run!(changeset), do: Repo.update!(changeset)
end

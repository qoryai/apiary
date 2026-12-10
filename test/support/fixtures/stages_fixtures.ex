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
  alias Apiary.WorkItems.WorkItem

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
        "not_verified" => [],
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

  @doc "A ticket of the scope's Backlog taken in: the work item as it is after the take in."
  def taken_in_fixture(%Scope{} = scope) do
    ticket = Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope)
    {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
    Repo.get!(WorkItem, work_item.id)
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

    work_item = Repo.get!(WorkItem, dispatch_run.work_item_id)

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
    Repo.get!(WorkItem, work_item.id)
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
  The ticket `ticket` of the scope's Backlog taken in and taken through its one stage
  (`one_stage_process_fixture/1`): the work item as it is once it finished.
  """
  def finished_fixture(%Scope{} = scope, ticket) do
    one_stage_process_fixture(scope)
    {:ok, taken} = WorkItems.take_in(scope, ticket.public_id)

    work_item =
      end_run!(Repo.get!(WorkItem, taken.id), Apiary.WorkItemsFixtures.understood_result())

    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    Repo.get!(WorkItem, work_item.id)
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
    work_item = Repo.get!(WorkItem, work_item.id)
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
        |> Ecto.Changeset.change(stage_id: stage_id)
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
    work_item = Repo.get!(WorkItem, work_item.id)

    {:ok, version} =
      Apiary.Artifacts.push({:run, run}, work_item, type, files, stage_id: run.stage_id)

    version
  end

  @doc """
  Ends the newest run of the work item by its exit, with `result` what the run pushed
  during the run, before it ended (`Apiary.WorkItemsFixtures.push_result!/3`, nil for
  nothing, or a function of the run of the queue and the registered run that pushes it), and the
  registered run's columns `run_changes` changes, settles it as the projection does (`Apiary.Dispatches.Settle.settle/1`)
  and tells what changed. The work item as it is after.
  """
  def end_run!(%WorkItem{} = work_item, result, run_changes \\ %{}) do
    run = newest_run(work_item)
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
    Repo.get!(WorkItem, work_item.id)
  end

  defp saved_run!(%Ecto.Changeset{data: %Run{id: nil}} = changeset),
    do: Apiary.RunEventsFixtures.insert_run!(changeset)

  defp saved_run!(changeset), do: Repo.update!(changeset)
end

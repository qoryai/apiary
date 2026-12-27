defmodule Apiary.Stages.ApproveAnswersTest do
  # An approval that saves the answers of a stage that waits for them (`answers` of
  # `Apiary.Stages.approve/4`), and the read that offers it (`Apiary.Stages.on_answers/1`).
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages}
  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.{Confirmation, WorkItem, WorkItemEvent}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @triage %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  # Explore passes a take in on to Shape, whose workflow asks; then Build. A workflow of
  # each runs only on new feedback. `shape` changes Shape.
  defp process!(scope, shape \\ %{}) do
    stages = [
      stage(@explore, "Explore", [@triage], %{"gate" => %{"kind" => "none"}}),
      stage(@shape, "Shape", [@triage, %{"workflow" => "shape-a-ticket"}], shape),
      stage(@build, "Build", [@triage, %{"workflow" => "implement-changes"}])
    ]

    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    :ok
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

  defp loop(workflows, rounds),
    do: %{
      "loop" => %{"rounds" => rounds, "body" => Enum.map(workflows, &%{"workflow" => &1})}
    }

  defp question(text, recommended, others \\ ["Neither"], extra \\ %{}) do
    first = Map.merge(%{"recommended" => true}, extra)
    options = [{recommended, first} | Enum.map(others, &{&1, %{}})]

    %{
      "question" => text,
      "options" =>
        for(
          {title, more} <- options,
          do: Map.merge(%{"title" => title, "explanation" => "It fits."}, more)
        )
    }
  end

  defp two_questions,
    do: [question("Which cards?", "Both"), question("Which shops?", "All shops")]

  # The end of a run that asks `questions` and pushes the verdict `verdict`, nil for none.
  defp asking(questions, verdict \\ "passed") do
    fn run, registered ->
      if questions != [], do: push_output!(run, registered, questions_result(questions))
      if verdict, do: push_verdict!(run, verdict)
    end
  end

  defp push_verdict!(run, verdict) do
    points = [%{"text" => "The spec needs a price.", "action" => "run_again"}]

    document =
      if verdict == "passed",
        do: %{"verdict" => verdict},
        else: %{"verdict" => verdict, "points" => points}

    {:ok, _version} =
      Stages.Artifacts.push_json({:run, run}, at_row(run.work_item_id), "verdict", document,
        stage_id: run.stage_id
      )
  end

  # A work item in Shape whose run ended as `asking/2` says, with `shape` as `process!/2`.
  defp asked!(scope, questions, verdict \\ "passed", shape \\ %{}) do
    process!(scope, shape)
    scope |> taken_in_fixture() |> end_run!(asking(questions, verdict)) |> reload()
  end

  defp at_row(id), do: Stages.at_row(Repo.get!(WorkItem, id))
  defp reload(%WorkItem{id: id}), do: at_row(id)

  defp runs(work_item),
    do:
      Repo.all(from r in DispatchRun, where: r.work_item_id == ^work_item.id, order_by: r.attempt)

  defp answers(options),
    do: for({id, title} <- options, do: %{"id" => id, "option" => title, "note" => nil})

  defp recommended, do: answers(%{"q1" => "Both", "q2" => "All shops"})

  defp approve(scope, work_item, answers, opts \\ []) do
    read = [expect_stage: @shape, answers: answers, attempt: newest_run(work_item).attempt]
    Stages.approve(scope, work_item, nil, Keyword.merge(read, opts))
  end

  # The decisions at Shape's gate; Explore passes on with an automatic one.
  defp decisions(work_item),
    do:
      Repo.all(
        from d in GateDecision, where: d.work_item_id == ^work_item.id and d.stage_id == @shape
      )

  # Nothing of an approval, nor of its answers, is on the work item.
  defp assert_nothing_written(work_item) do
    assert decisions(work_item) == []

    assert Repo.all(
             from e in WorkItemEvent,
               where: e.work_item_id == ^work_item.id and e.kind == :answered
           ) == []

    {_version, document} = Apiary.Explore.Questions.newest(work_item)
    assert Enum.all?(document["questions"], &(&1["state"] == "open"))
    assert Stages.notes(work_item) == []
  end

  describe "an approval with the recommended option of every open question" do
    test "saves the answers, approves the stage and starts the next one", %{scope: scope} do
      work_item = asked!(scope, two_questions())
      assert %WorkItem{stage_id: @shape, stage_state: :waiting_answers} = work_item
      assert Stages.on_answers(work_item) == %{"q1" => "Both", "q2" => "All shops"}

      assert Stages.starts_in(work_item, :approve, false, answers: recommended()) ==
               {:run, "implement-changes", "Build"}

      assert {:ok, approved} = approve(scope, work_item, recommended())
      assert %WorkItem{stage_id: @build, stage_state: :running} = approved

      # No run of Shape, and none on feedback, in Shape or in Build.
      assert ["shape-a-ticket", "implement-changes"] = Enum.map(runs(work_item), & &1.workflow)

      {_version, document} = Apiary.Explore.Questions.newest(approved)

      assert [{"answered", "Both"}, {"answered", "All shops"}] =
               Enum.map(document["questions"], &{&1["state"], &1["answer"]["option"]})

      # The approval closes the answers, so the next run has none as a note.
      assert [%GateDecision{kind: :approve, stage_id: @shape} = decision] =
               decisions(work_item)

      assert %WorkItemEvent{at: answered_at} =
               Repo.get_by(WorkItemEvent, work_item_id: work_item.id, kind: :answered)

      assert DateTime.after?(decision.inserted_at, answered_at)
      assert Stages.run_notes(approved) == []

      actions =
        Repo.all(from e in Entry, where: e.subject_id == ^work_item.id, select: e.action)

      assert "work_item.answer" in actions and "gate.approve" in actions
    end

    test "is later than the answers when the clock reads the same, or an earlier, time" do
      at = ~U[2026-01-05 10:00:00.000000Z]
      assert Stages.approved_at(at, at) == ~U[2026-01-05 10:00:00.000001Z]
      assert DateTime.after?(Stages.approved_at(at, DateTime.add(at, -1)), at)

      later = DateTime.add(at, 1)
      assert Stages.approved_at(at, later) == later
      assert Stages.approved_at(nil, at) == at
    end

    test "stores a time later than the answers' where they are ahead of the clock", %{
      scope: scope
    } do
      ahead = DateTime.add(DateTime.utc_now(), 60)
      work_item = asked!(scope, two_questions())
      assert {:ok, _approved} = approve(scope, work_item, recommended(), now: ahead)

      assert %WorkItemEvent{at: ^ahead} =
               Repo.get_by(WorkItemEvent, work_item_id: work_item.id, kind: :answered)

      assert [%GateDecision{inserted_at: decided_at}] = decisions(work_item)
      assert DateTime.after?(decided_at, ahead)
    end

    test "writes nothing where the approval is refused after the answers", %{scope: scope} do
      work_item = asked!(scope, two_questions())

      assert {:error, {:track_not_offered, "small"}} =
               approve(scope, work_item, recommended(), track: "small")

      assert_nothing_written(work_item)
      assert reload(work_item).stage_state == :waiting_answers
      assert length(runs(work_item)) == 1
    end

    test "a second click is refused", %{scope: scope} do
      work_item = asked!(scope, two_questions())
      assert {:ok, _approved} = approve(scope, work_item, recommended())
      assert approve(scope, work_item, recommended(), attempt: 1) == {:error, :stage_changed}
      assert length(runs(work_item)) == 2
    end

    test "is refused after another member answered, and while the run goes on", %{scope: scope} do
      work_item = asked!(scope, two_questions())
      run = newest_run(work_item)

      {:ok, _work_item} =
        Apiary.WorkItems.answer(scope, work_item, run.attempt, %{"1" => "a", "2" => "b"})

      assert {:error, {:run_active, _number}} =
               approve(scope, work_item, recommended(), attempt: run.attempt)

      assert decisions(work_item) == []
    end

    test "is refused with other answers, and with those to a set of questions that changed", %{
      scope: scope
    } do
      work_item = asked!(scope, two_questions())

      for answers <- [
            [],
            answers(%{"q1" => "Both"}),
            answers(%{"q1" => "Both", "q2" => "All shops", "q3" => "Monday"}),
            answers(%{"q1" => "Both", "q2" => "Neither"}),
            put_in(recommended(), [Access.at(1), "note"], "The new ones too.")
          ] do
        assert approve(scope, work_item, answers) == {:error, :stage_changed}
        assert Stages.starts_in(work_item, :approve, false, answers: answers) == :none
      end

      assert approve(scope, work_item, recommended(), attempt: 7) == {:error, :stage_changed}
      assert_nothing_written(work_item)
    end

    test "with no answers, an approval of a stage that waits for them is refused", %{scope: scope} do
      work_item = asked!(scope, two_questions())
      assert approve(scope, work_item, nil) == {:error, :not_at_gate}
      assert Stages.starts_in(work_item, :approve) == :none
      assert_nothing_written(work_item)
    end

    test "is refused to a member who may not approve", %{scope: scope} do
      gate = %{"kind" => "person", "approvers" => %{"members" => [scope.user.id]}}
      work_item = asked!(scope, two_questions(), "passed", %{"gate" => gate})
      %{scope: member} = member_fixture(scope)

      assert approve(member, work_item, recommended()) == {:error, :not_approver}
      assert_nothing_written(work_item)
      assert {:ok, _approved} = approve(scope, work_item, recommended())
    end
  end

  describe "no answers approve the stage" do
    # Neither the read nor an approval with the recommended options of `questions`.
    defp assert_not_offered(scope, work_item) do
      assert reload(work_item).stage_state == :waiting_answers
      assert Stages.on_answers(work_item) == nil
      assert approve(scope, work_item, recommended()) == {:error, :stage_changed}
      assert_nothing_written(work_item)
    end

    test "where a question recommends no option", %{scope: scope} do
      [first, second] = two_questions()
      options = Enum.map(second["options"], &Map.delete(&1, "recommended"))
      assert_not_offered(scope, asked!(scope, [first, %{second | "options" => options}]))
    end

    test "where a recommended option has a proposal", %{scope: scope} do
      process!(scope)

      changes =
        "Which shops?"
        |> question("All shops", ["Neither"], %{"proposal" => "All shops take the card."})
        |> Map.put("about", %{"type" => "acceptance-criteria", "name" => "main"})

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          file = json_file("acceptance-criteria", criteria_document())

          {:ok, _version} =
            Artifacts.push({:run, run}, at_row(run.work_item_id), "acceptance-criteria", [file],
              stage_id: run.stage_id
            )

          asking([question("Which cards?", "Both"), changes]).(run, registered)
        end)

      assert_not_offered(scope, work_item)
    end

    test "where the run ended with no verdict", %{scope: scope} do
      assert_not_offered(scope, asked!(scope, two_questions(), nil))
    end

    test "where the run escalated", %{scope: scope} do
      work_item = asked!(scope, two_questions(), "escalate")
      assert Repo.get_by(Escalation, work_item_id: work_item.id)
      assert_not_offered(scope, work_item)
    end

    test "where a workflow of the stage is left to run", %{scope: scope} do
      sequence = [%{"workflow" => "shape-a-ticket"}, %{"workflow" => "review-a-ticket"}]
      work_item = asked!(scope, two_questions(), "passed", %{"sequence" => sequence})
      assert_not_offered(scope, work_item)
    end

    test "where the review of a loop asks for changes", %{scope: scope} do
      shape = %{"sequence" => [loop(["shape-a-ticket"], 3)]}
      assert_not_offered(scope, asked!(scope, two_questions(), "changes-requested", shape))
    end

    test "where a required output is missing", %{scope: scope} do
      shape = %{"outputs" => [%{"type" => "mockup", "required" => true}]}
      assert_not_offered(scope, asked!(scope, two_questions(), "passed", shape))
    end

    test "while the stage has an open blocking finding", %{scope: scope} do
      process!(scope)

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          asking(two_questions()).(run, registered)
          blocking_finding!(run, "The tax is wrong")
        end)

      assert_not_offered(scope, work_item)
    end
  end

  describe "an approval of Explore's proposal with its answers" do
    # Explore writes the proposal, asks two questions and passes; then Build.
    defp explored!(scope, result \\ nil, gate \\ %{}) do
      explore =
        stage(@explore, "Explore", [%{"workflow" => "shape-a-ticket"}], %{
          "outputs" => [%{"type" => "proposal", "required" => true}],
          "gate" => Map.merge(%{"kind" => "person", "approvers" => "members"}, gate)
        })

      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "tracks" => [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast"}
        ],
        "stages" => [explore, stage(@build, "Build", [%{"workflow" => "implement-changes"}])]
      }

      {:ok, _version} = Processes.save(scope, scope.workspace, document)
      take_in!(scope, result || proposing())
    end

    defp take_in!(scope, result),
      do: scope |> taken_in_fixture() |> end_run!(result) |> reload()

    defp proposing(verdict \\ "passed") do
      fn run, registered ->
        push_output!(run, registered, understood_result())
        asking(two_questions(), verdict).(run, registered)
      end
    end

    defp confirm(scope, work_item, opts \\ []),
      do: approve(scope, work_item, recommended(), [expect_stage: @explore] ++ opts)

    defp confirmations(%WorkItem{id: id}),
      do: Repo.all(from c in Confirmation, where: c.work_item_id == ^id)

    test "saves them, confirms the proposal and starts the next stage", %{scope: scope} do
      work_item = explored!(scope)
      assert %WorkItem{stage_id: @explore, stage_state: :waiting_answers} = work_item
      assert Stages.on_answers(work_item) == %{"q1" => "Both", "q2" => "All shops"}

      assert Stages.starts_in(work_item, :approve, false, answers: recommended()) ==
               {:run, "implement-changes", "Build"}

      assert {:ok, approved} = confirm(scope, work_item)
      assert %WorkItem{stage_id: @build, stage_state: :running} = approved
      assert ["shape-a-ticket", "implement-changes"] = Enum.map(runs(work_item), & &1.workflow)

      assert [%Confirmation{attempt: 1, result: %{"proposal_version" => 1}} = confirmation] =
               confirmations(work_item)

      assert [%GateDecision{kind: :approve} = decision] =
               Repo.all(from d in GateDecision, where: d.work_item_id == ^work_item.id)

      answered = Repo.get_by!(WorkItemEvent, work_item_id: work_item.id, kind: :answered)
      assert DateTime.after?(confirmation.confirmed_at, answered.at)
      assert DateTime.after?(decision.inserted_at, answered.at)
      assert Stages.run_notes(approved) == []
      assert Apiary.WorkItems.explore(scope, approved).status == :shape
    end

    test "stores times later than the answers' where they are ahead of the clock", %{
      scope: scope
    } do
      ahead = DateTime.add(DateTime.utc_now(), 60)
      work_item = explored!(scope)
      assert {:ok, _approved} = confirm(scope, work_item, now: ahead)

      assert [%Confirmation{confirmed_at: confirmed_at}] = confirmations(work_item)

      assert [%GateDecision{inserted_at: decided_at}] =
               Repo.all(from d in GateDecision, where: d.work_item_id == ^work_item.id)

      assert DateTime.after?(confirmed_at, ahead)
      assert DateTime.after?(decided_at, ahead)
    end

    test "records the track the member picked", %{scope: scope} do
      work_item = explored!(scope, nil, %{"tracks" => ["standard", "fast-track"]})
      assert {:ok, _approved} = confirm(scope, work_item, track: "fast-track")

      assert [%GateDecision{track: "fast-track"}] =
               Repo.all(from d in GateDecision, where: d.work_item_id == ^work_item.id)
    end

    test "writes nothing where it is refused", %{scope: scope} do
      gate = %{"tracks" => ["standard"], "approvers" => %{"members" => [scope.user.id]}}
      work_item = explored!(scope, nil, gate)
      %{scope: member} = member_fixture(scope)

      assert confirm(member, work_item) == {:error, :not_approver}

      assert confirm(scope, work_item, track: "small") ==
               {:error, {:track_not_offered, "small"}}

      assert approve(scope, work_item, answers(%{"q1" => "Both"}), expect_stage: @explore) ==
               {:error, :stage_changed}

      assert_nothing_written(work_item)
      assert confirmations(work_item) == []
      assert reload(work_item).stage_state == :waiting_answers
    end

    test "is not offered where the run did not pass, or wrote no proposal", %{scope: scope} do
      explored!(scope)

      for result <- [
            proposing(nil),
            proposing("changes-requested"),
            proposing("escalate"),
            asking(two_questions())
          ] do
        work_item = take_in!(scope, result)
        assert Stages.on_answers(work_item) == nil
        assert {:error, _refused} = confirm(scope, work_item)
        assert confirmations(work_item) == []
      end
    end
  end

  test "a passed loop with questions open is approved at once", %{scope: scope} do
    shape = %{"sequence" => [loop(["shape-a-ticket"], 3)]}
    work_item = asked!(scope, two_questions(), "passed", shape)
    assert {:ok, %WorkItem{stage_id: @build}} = approve(scope, work_item, recommended())
  end
end

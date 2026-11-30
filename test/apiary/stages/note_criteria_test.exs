defmodule Apiary.Stages.NoteCriteriaTest do
  # The acceptance criteria that a person's note changes (`Apiary.Stages.NoteCriteria`): a
  # request for changes, a move and an escalation's note keep the ids the person ticked, in
  # the order of the criteria, and only ids of the live criteria of the work item's newest
  # acceptance criteria at the time of the note.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Stages.{Escalation, GateDecision, NoteCriteria}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"
  @release "st_k9kpv17xmy"

  setup do
    %{scope: scope} = sign_up_fixture()
    gate = %{"kind" => "person", "approvers" => "members"}
    stage = %{"inputs" => [], "outputs" => [], "gate" => gate}

    # Explore, whose one workflow runs only for new feedback, with no gate, so a take in
    # enters Build; Build, one run at a person's gate; Release, with no workflow.
    document = %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        Map.merge(stage, %{
          "id" => @explore,
          "name" => "Explore",
          "sequence" => [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
          "gate" => %{"kind" => "none"}
        }),
        Map.merge(stage, %{
          "id" => @build,
          "name" => "Build",
          "sequence" => [%{"workflow" => "implement-changes"}]
        }),
        Map.merge(stage, %{"id" => @release, "name" => "Release", "sequence" => []})
      ]
    }

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    %{scope: scope}
  end

  defp reload(work_item), do: Repo.get!(WorkItem, work_item.id)

  defp push!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Repo.get!(WorkItem, run.work_item_id),
        type,
        document,
        stage_id: run.stage_id
      )
  end

  # Build's run ends with the acceptance criteria of `criteria_document/1` (`ac-1` and
  # `ac-3` live, `ac-2` removed), or none for nil, and the verdict `verdict`.
  defp build_run(criteria, verdict) do
    fn run, _registered ->
      if criteria, do: push!(run, "acceptance-criteria", criteria)
      push!(run, "verdict", verdict)
    end
  end

  defp at_gate!(scope, criteria \\ criteria_document()) do
    work_item =
      scope |> taken_in_fixture() |> end_run!(build_run(criteria, %{"verdict" => "passed"}))

    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
    work_item
  end

  defp decisions(work_item, kind),
    do:
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == ^kind,
          order_by: d.inserted_at
      )

  defp request(scope, work_item, criteria),
    do:
      Stages.request_changes(scope, work_item, "Name the price rule.", nil,
        expect_stage: @build,
        criteria: criteria
      )

  test "Request changes keeps the ticked criteria in the order of the criteria", %{scope: scope} do
    work_item = at_gate!(scope)

    assert {:ok, _work_item} = request(scope, work_item, ["ac-3", "ac-1"])
    assert [%GateDecision{criteria: ["ac-1", "ac-3"]}] = decisions(work_item, :request_changes)

    assert [%{kind: :request_changes, criteria: ["ac-1", "ac-3"]}] =
             Enum.filter(Stages.notes(work_item), &(&1.kind == :request_changes))
  end

  test "Request changes with no criteria ticked keeps an empty list", %{scope: scope} do
    work_item = at_gate!(scope)

    assert {:ok, _work_item} =
             Stages.request_changes(scope, work_item, "Name the price rule.", nil,
               expect_stage: @build
             )

    assert [%GateDecision{criteria: []}] = decisions(work_item, :request_changes)
  end

  test "an id of another shape, an id twice, an unknown id and a removed id are refused, and nothing is written",
       %{scope: scope} do
    work_item = at_gate!(scope)

    for criteria <- [
          ["AC-1"],
          ["ac-01"],
          ["ac-0"],
          ["ac-10000"],
          ["ac-1", "ac-1"],
          ["ac-9"],
          ["ac-2"],
          ["ac-1", "ac-2"],
          [nil]
        ] do
      assert request(scope, work_item, criteria) == {:error, {:invalid, :criteria}},
             inspect(criteria)
    end

    assert decisions(work_item, :request_changes) == []
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = reload(work_item)
  end

  test "a work item with no acceptance criteria takes no id", %{scope: scope} do
    work_item = at_gate!(scope, nil)

    assert request(scope, work_item, ["ac-1"]) == {:error, {:invalid, :criteria}}
    assert {:ok, _work_item} = request(scope, work_item, [])
    assert [%GateDecision{criteria: []}] = decisions(work_item, :request_changes)
  end

  test "the ids are checked against the newest version of the criteria", %{scope: scope} do
    work_item = at_gate!(scope)
    assert {:ok, _work_item} = request(scope, work_item, ["ac-1"])

    # The next run removes ac-1 and adds ac-4.
    criteria =
      criteria_document(%{
        "criteria" => [
          %{
            "id" => "ac-1",
            "text" => "The checkout takes a gift card code.",
            "check" => "Tests",
            "removed" => %{"reason" => "Gift cards are out."}
          },
          %{"id" => "ac-4", "text" => "The checkout takes a voucher.", "check" => "Tests"}
        ]
      })

    work_item = end_run!(reload(work_item), build_run(criteria, %{"verdict" => "passed"}))
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    assert request(scope, work_item, ["ac-1"]) == {:error, {:invalid, :criteria}}
    assert {:ok, _work_item} = request(scope, work_item, ["ac-4"])

    assert [%GateDecision{criteria: ["ac-1"]}, %GateDecision{criteria: ["ac-4"]}] =
             decisions(work_item, :request_changes)
  end

  test "a move with a note keeps the ticked criteria; a move with no note keeps none",
       %{scope: scope} do
    work_item = at_gate!(scope)

    assert {:ok, work_item} =
             Stages.move(scope, work_item, @explore, "Back to Explore.",
               expect_stage: @build,
               criteria: ["ac-3"]
             )

    assert [%GateDecision{criteria: ["ac-3"]}] = decisions(work_item, :move)
    assert [%{kind: :move, criteria: ["ac-3"]}] = Stages.notes(work_item)

    work_item = at_gate!(scope)

    assert {:ok, _work_item} =
             Stages.move(scope, work_item, @explore, nil,
               expect_stage: @build,
               criteria: ["ac-3"]
             )

    assert [%GateDecision{criteria: [], note: nil}] = decisions(work_item, :move)
  end

  test "a move refuses an unknown id and writes nothing", %{scope: scope} do
    work_item = at_gate!(scope)

    assert Stages.move(scope, work_item, @explore, "Back to Explore.",
             expect_stage: @build,
             criteria: ["ac-2"]
           ) == {:error, {:invalid, :criteria}}

    assert decisions(work_item, :move) == []
    assert %WorkItem{stage_id: @build} = reload(work_item)
  end

  describe "an escalation's note" do
    defp escalated!(scope) do
      verdict = %{
        "verdict" => "escalate",
        "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
      }

      work_item =
        scope |> taken_in_fixture() |> end_run!(build_run(criteria_document(), verdict))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      work_item
    end

    defp escalation(work_item),
      do: Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)

    test "keeps the ticked criteria with every resolution that has a note", %{scope: scope} do
      work_item = escalated!(scope)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, work_item, :another_round, "Use the sale price.",
                 expect_stage: @build,
                 criteria: ["ac-3", "ac-1"]
               )

      assert %Escalation{criteria: ["ac-1", "ac-3"], note: "Use the sale price."} =
               escalation(work_item)

      assert [%{kind: :escalation, criteria: ["ac-1", "ac-3"]}] = Stages.notes(work_item)

      # A move back that resolves an escalation: the escalation keeps the note and the
      # criteria, and the move's decision has neither.
      work_item = escalated!(scope)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(
                 scope,
                 work_item,
                 {:move_back, @explore},
                 "Start again.",
                 expect_stage: @build,
                 criteria: ["ac-3"]
               )

      assert %Escalation{criteria: ["ac-3"]} = escalation(work_item)
      assert [%GateDecision{criteria: [], note: nil}] = decisions(work_item, :move)
    end

    test "refuses a removed id and resolves nothing", %{scope: scope} do
      work_item = escalated!(scope)

      assert Stages.resolve_escalation(scope, work_item, :another_round, "Use the sale price.",
               expect_stage: @build,
               criteria: ["ac-2"]
             ) == {:error, {:invalid, :criteria}}

      assert %Escalation{resolved_at: nil, criteria: []} = escalation(work_item)
      assert %WorkItem{stage_state: :escalated} = reload(work_item)
    end

    test "with no note keeps no criteria", %{scope: scope} do
      work_item = escalated!(scope)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, work_item, :another_round, "  ",
                 expect_stage: @build,
                 criteria: ["ac-3"]
               )

      assert %Escalation{note: nil, criteria: []} = escalation(work_item)
    end
  end

  describe "live/1" do
    test "is the criteria with no removed, in the document's order" do
      assert NoteCriteria.live(criteria_document()) == [
               %{id: "ac-1", text: "The checkout takes a gift card code."},
               %{id: "ac-3", text: "The basket shows what the gift card leaves to pay."}
             ]

      assert NoteCriteria.live(nil) == []
      assert NoteCriteria.live(%{"criteria" => "ac-1"}) == []
    end
  end
end

defmodule Apiary.Stages.NoteCriteriaTest do
  # The acceptance criteria that a person's note changes (`Apiary.Stages.NoteCriteria`): a
  # request for changes, a move and an escalation's note keep the ids the person ticked, in
  # the order of the criteria, and only ids of the live criteria of the work item's newest
  # acceptance criteria at the time of the note.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [backlog_ticket_fixture: 1]

  alias Apiary.{Processes, Repo, Stages, WorkItems}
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
    # enters Build; Build, one run at a person's gate; Release, with no workflow. Explore
    # lists the acceptance criteria among its outputs, so they are locked at Build and
    # Release, where a note keeps its ticks (`NoteCriteria.locked?/2`).
    document = %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        Map.merge(stage, %{
          "id" => @explore,
          "name" => "Explore",
          "sequence" => [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}],
          "outputs" => [%{"type" => "acceptance-criteria", "required" => false}],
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

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp push!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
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

  # A move's note goes to the run of the stage it moves to: Release, where the criteria
  # are locked, keeps the ticks; Explore, where they are not, keeps none.
  test "a move with a note keeps the ticked criteria; a move with no note keeps none",
       %{scope: scope} do
    work_item = at_gate!(scope)

    assert {:ok, work_item} =
             Stages.move(scope, work_item, @release, "On to Release.",
               expect_stage: @build,
               criteria: ["ac-3"]
             )

    assert [%GateDecision{criteria: ["ac-3"]}] = decisions(work_item, :move)
    assert [%{kind: :move, criteria: ["ac-3"]}] = Stages.notes(work_item)

    work_item = at_gate!(scope)

    assert {:ok, _work_item} =
             Stages.move(scope, work_item, @release, nil,
               expect_stage: @build,
               criteria: ["ac-3"]
             )

    assert [%GateDecision{criteria: [], note: nil}] = decisions(work_item, :move)
  end

  test "a move refuses an unknown id and writes nothing", %{scope: scope} do
    work_item = at_gate!(scope)

    assert Stages.move(scope, work_item, @release, "On to Release.",
             expect_stage: @build,
             criteria: ["ac-2"]
           ) == {:error, {:invalid, :criteria}}

    assert decisions(work_item, :move) == []
    assert %WorkItem{stage_id: @build} = reload(work_item)
  end

  test "a move to a stage where the criteria are not locked keeps no ticks and refuses none",
       %{scope: scope} do
    work_item = at_gate!(scope)

    assert {:ok, _work_item} =
             Stages.move(scope, work_item, @explore, "Back to Explore.",
               expect_stage: @build,
               criteria: ["ac-2", "ac-3"]
             )

    assert [%GateDecision{to_stage_id: @explore, criteria: []}] = decisions(work_item, :move)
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

    test "keeps the ticked criteria with Run another round, a move back and an accept; a close keeps none",
         %{scope: scope} do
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

      # An accept.
      work_item = escalated!(scope)

      assert {:ok, _work_item} =
               Stages.resolve_escalation(scope, work_item, :accept, "Keep the coupon.",
                 expect_stage: @build,
                 criteria: ["ac-1"]
               )

      assert %Escalation{resolution: :accept, criteria: ["ac-1"]} = escalation(work_item)

      # A close is the work item's, with no note: the escalation is resolved with none.
      work_item = escalated!(scope)
      assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, work_item)
      assert %Escalation{resolution: :close, note: nil, criteria: []} = escalation(work_item)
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

  test "a store that cannot read the acceptance criteria refuses ticks and writes nothing",
       %{scope: scope} do
    work_item = at_gate!(scope)

    [artifact] =
      Enum.filter(Apiary.Artifacts.list(work_item), &(&1.type == "acceptance-criteria"))

    [file] = Apiary.Artifacts.newest_counted(artifact).files
    {:ok, path} = Apiary.Artifacts.open_file(file)
    File.rename!(path, path <> ".away")
    on_exit(fn -> File.rename(path <> ".away", path) end)

    assert NoteCriteria.checked(work_item, ["ac-1"]) == {:error, :store_unavailable}
    assert request(scope, work_item, ["ac-1"]) == {:error, :store_unavailable}
    assert decisions(work_item, :request_changes) == []

    # No tick reads no file.
    assert NoteCriteria.checked(work_item, []) == {:ok, []}
  end

  describe "how long the ticks last" do
    # What the next run of the work item reads in its notes (`GET work-item`): each note's
    # kind, text and criteria.
    defp sent(work_item) do
      for note <- ApiaryWeb.Contract.RunApi.Boundary.notes(reload(work_item)),
          do: {note.kind, note.note, note[:criteria]}
    end

    @passed %{"verdict" => "passed"}
    @escalate %{
      "verdict" => "escalate",
      "points" => [%{"text" => "The ticket names two prices.", "action" => "run_again"}]
    }

    defp resolve!(scope, work_item, note, criteria) do
      {:ok, _work_item} =
        Stages.resolve_escalation(scope, reload(work_item), :another_round, note,
          expect_stage: @build,
          criteria: criteria
        )
    end

    test "until a run delivers on them: round 2 reads the ticks, round 3 does not",
         %{scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _work_item} = request(scope, work_item, ["ac-3"])
      assert sent(work_item) == [{:request_changes, "Name the price rule.", ["ac-3"]}]

      # Round 2 ends with a result: the ticks are spent.
      work_item = end_run!(reload(work_item), build_run(nil, @passed))
      assert %WorkItem{stage_state: :at_gate} = work_item

      {:ok, _work_item} =
        Stages.request_changes(scope, work_item, "Keep the coupon.", nil, expect_stage: @build)

      # Round 3: both requests stay open with their text, and neither has criteria.
      assert sent(work_item) == [
               {:request_changes, "Name the price rule.", []},
               {:request_changes, "Keep the coupon.", []}
             ]

      assert [%GateDecision{criteria: ["ac-3"]}, %GateDecision{criteria: []}] =
               decisions(work_item, :request_changes)
    end

    test "a run that failed or was cancelled delivered nothing: the run started again reads the ticks",
         %{scope: scope} do
      # A run that failed before it gave a verdict; a run that a member cancelled after it
      # gave `passed`, which counts for nothing.
      cancelled = fn run, registered ->
        push!(run, "verdict", @passed)

        registered
        |> Ecto.Changeset.change(cancel_requested_at: DateTime.utc_now())
        |> Repo.update!()
      end

      for {result, run_changes} <- [
            {nil, %{exit_state: "failed", outcome_state: "failed"}},
            {cancelled, %{}}
          ] do
        work_item = at_gate!(scope)
        {:ok, _work_item} = request(scope, work_item, ["ac-3"])

        work_item = end_run!(reload(work_item), result, run_changes)
        assert %WorkItem{stage_state: :escalated} = work_item, inspect(run_changes)

        resolve!(scope, work_item, nil, [])

        assert sent(work_item) == [{:request_changes, "Name the price rule.", ["ac-3"]}],
               inspect(run_changes)
      end
    end

    test "a run that escalated delivered nothing: the request's and the escalation note's ticks both reach the next run",
         %{scope: scope} do
      work_item = at_gate!(scope)
      {:ok, _work_item} = request(scope, work_item, ["ac-1"])

      work_item = end_run!(reload(work_item), build_run(nil, @escalate))
      assert %WorkItem{stage_state: :escalated} = work_item
      resolve!(scope, work_item, "Use the sale price.", ["ac-3"])

      assert sent(work_item) == [
               {:request_changes, "Name the price rule.", ["ac-1"]},
               {:escalation, "Use the sale price.", ["ac-3"]}
             ]
    end

    test "a Move back to the escalated stage starts it again: its run reads the note and the ticks",
         %{scope: scope} do
      work_item =
        scope |> taken_in_fixture() |> end_run!(build_run(criteria_document(), @escalate))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, work_item, {:move_back, @build}, "Use the sale price.",
          expect_stage: @build,
          criteria: ["ac-3"]
        )

      assert %WorkItem{stage_id: @build, stage_state: :running, stage_entry: 0} =
               reload(work_item)

      assert sent(work_item) == [{:escalation, "Use the sale price.", ["ac-3"]}]
    end

    test "never beyond the take in: after Take in again, the notes of the earlier take in have none",
         %{scope: scope} do
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)

      work_item =
        work_item |> reload() |> end_run!(build_run(criteria_document(), @passed))

      {:ok, _work_item} = request(scope, work_item, ["ac-1"])
      work_item = end_run!(reload(work_item), build_run(nil, @escalate))
      resolve!(scope, work_item, "Use the sale price.", ["ac-3"])

      assert sent(work_item) == [
               {:request_changes, "Name the price rule.", ["ac-1"]},
               {:escalation, "Use the sale price.", ["ac-3"]}
             ]

      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      assert %WorkItem{take_in: 2} = reload(work_item)

      # The notes of take in 1 stay open, with their text, and with no criteria.
      assert sent(work_item) == [
               {:request_changes, "Name the price rule.", []},
               {:escalation, "Use the sale price.", []}
             ]

      assert %Escalation{criteria: ["ac-3"]} =
               Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id)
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

  describe "locked?/2" do
    # A stage of a process document: its id, its name and the types of its outputs.
    defp stage(id, name, types),
      do: %{"id" => id, "name" => name, "outputs" => Enum.map(types, &%{"type" => &1})}

    defp locked(document),
      do: for(%{"id" => id} <- document["stages"], do: {id, NoteCriteria.locked?(document, id)})

    test "locks the stages after the last stage whose outputs list the criteria" do
      document = %{
        "stages" => [
          stage("st_1", "Explore", ["proposal"]),
          stage("st_2", "Shape", ["spec", "acceptance-criteria"]),
          stage("st_3", "Build", ["pull-request"]),
          stage("st_4", "Verify", ["verification"]),
          stage("st_5", "Release", [])
        ]
      }

      assert locked(document) == [
               {"st_1", false},
               {"st_2", false},
               {"st_3", true},
               {"st_4", true},
               {"st_5", true}
             ]
    end

    test "locked_from/2 names the first locked stage from a stage on" do
      document = %{
        "stages" => [
          stage("st_1", "Explore", ["proposal"]),
          stage("st_2", "Shape", ["spec", "acceptance-criteria"]),
          stage("st_3", "Build", ["pull-request"]),
          stage("st_4", "Verify", ["verification"])
        ]
      }

      assert for(id <- ~w(st_1 st_2 st_3 st_4 st_9), do: NoteCriteria.locked_from(document, id)) ==
               ["Build", "Build", "Build", "Verify", nil]

      assert NoteCriteria.locked_from(%{"stages" => [stage("st_1", "Build", [])]}, "st_1") ==
               nil
    end

    test "in a v2 file, reads the stages of its processes" do
      document = %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{
            "id" => "pr_1",
            "start" => %{"take_in" => true},
            "stages" => [
              stage("st_1", "Shape", ["acceptance-criteria"]),
              stage("st_2", "Build", [])
            ]
          }
        ]
      }

      assert NoteCriteria.locked?(document, "st_2")
      refute NoteCriteria.locked?(document, "st_1")
      assert NoteCriteria.locked_from(document, "st_1") == "Build"
    end

    test "in a v2 file, reads only the stages of the stage's process" do
      fix = %{
        "id" => "pr_2",
        "start" => %{"member" => true},
        "stages" => [stage("st_3", "Fix", []), stage("st_4", "Review", [])]
      }

      document = %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{
            "id" => "pr_1",
            "start" => %{"take_in" => true},
            "stages" => [
              stage("st_1", "Shape", ["acceptance-criteria"]),
              stage("st_2", "Build", [])
            ]
          },
          fix
        ]
      }

      refute NoteCriteria.locked?(document, "st_3")
      refute NoteCriteria.locked?(document, "st_4")
      assert NoteCriteria.locked_from(document, "st_3") == nil
      assert NoteCriteria.locked?(document, "st_2")
    end

    test "locks no stage where no stage lists the criteria" do
      document = %{
        "stages" => [stage("st_1", "Explore", ["proposal"]), stage("st_2", "Build", [])]
      }

      assert locked(document) == [{"st_1", false}, {"st_2", false}]
    end

    test "with several stages listing the criteria, locks only after the last one" do
      document = %{
        "stages" => [
          stage("st_1", "Explore", ["acceptance-criteria"]),
          stage("st_2", "Shape", []),
          stage("st_3", "Build", ["acceptance-criteria"]),
          stage("st_4", "Verify", [])
        ]
      }

      assert locked(document) == [
               {"st_1", false},
               {"st_2", false},
               {"st_3", false},
               {"st_4", true}
             ]
    end

    test "follows the outputs, not the stage names" do
      document = %{
        "stages" => [
          stage("st_1", "Build", []),
          stage("st_2", "Draft", ["acceptance-criteria"]),
          stage("st_3", "Make", []),
          stage("st_4", "Shape", [])
        ]
      }

      assert locked(document) == [
               {"st_1", false},
               {"st_2", false},
               {"st_3", true},
               {"st_4", true}
             ]
    end

    test "reads the outputs only: a stage that lists the criteria among its inputs moves no lock" do
      document = %{
        "stages" => [
          stage("st_1", "Shape", ["acceptance-criteria"]),
          "st_2"
          |> stage("Build", ["screenshot"])
          |> Map.put("inputs", [%{"type" => "acceptance-criteria", "required" => true}]),
          stage("st_3", "Verify", [])
        ]
      }

      assert locked(document) == [{"st_1", false}, {"st_2", true}, {"st_3", true}]
    end

    test "keeps the lock at a stage after one that a track skips" do
      document = %{
        "tracks" => [%{"id" => "standard"}, %{"id" => "fast-track"}],
        "stages" => [
          stage("st_1", "Explore", ["proposal"]),
          "st_2"
          |> stage("Shape", ["acceptance-criteria"])
          |> Map.put("unless", %{"track" => "fast-track"}),
          stage("st_3", "Build", [])
        ]
      }

      assert NoteCriteria.locked?(document, "st_3")
    end

    test "locks nothing for a stage the document lacks, or a document with no stages" do
      document = %{"stages" => [stage("st_1", "Shape", ["acceptance-criteria"])]}

      refute NoteCriteria.locked?(document, "st_9")
      refute NoteCriteria.locked?(document, nil)
      refute NoteCriteria.locked?(%{}, "st_1")
      refute NoteCriteria.locked?(nil, "st_1")
    end
  end
end

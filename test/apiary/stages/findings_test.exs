defmodule Apiary.Stages.FindingsTest do
  # The gate of a stage with findings (`Apiary.Findings`): the passes that an open blocking
  # finding keeps from happening, the points of an escalation at a limit, and Accept as it
  # is.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Findings, Processes, Repo, Stages, WorkItems}
  alias Apiary.Findings.{Event, Finding}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.{Comments, Fact}
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  defp save!(scope, stages) do
    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, version} = Processes.save(scope, scope.workspace, document)
    version
  end

  defp stage(id, name, sequence, extra) do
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

  # Explore, whose one workflow runs only for new feedback, with no gate. A process that
  # starts with it takes a work item in to the next stage, and that stage's run is not a
  # run of Explore.
  # shortcut: Explore comes first, as the take in's run of the first stage gets the Explore
  # gate whatever the stage. Put Build first once that gate follows a required proposal.
  defp explore_stage do
    sequence = [%{"workflow" => "triage-review", "when" => %{"feedback" => "new"}}]
    stage(@explore, "Explore", sequence, %{"gate" => gate("none")})
  end

  # Explore, then Build, a loop of 2 rounds with no gate, then Verify, which returns to
  # Build once, then Release, at a person's gate.
  defp loop_process!(scope, build_gate \\ "none") do
    loop = %{"loop" => %{"rounds" => 2, "body" => [%{"workflow" => "implement-changes"}]}}

    save!(scope, [
      explore_stage(),
      stage(@build, "Build", [loop], %{"gate" => gate(build_gate)}),
      stage(
        @verify,
        "Verify",
        [%{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 1}}],
        %{"gate" => gate("none")}
      ),
      stage(@release, "Release", [], %{})
    ])
  end

  # Explore, then Build, one run, at a person's gate or with none, then Release.
  defp entry_process!(scope, build_gate) do
    save!(scope, [
      explore_stage(),
      stage(@build, "Build", [%{"workflow" => "implement-changes"}], %{
        "gate" => gate(build_gate)
      }),
      stage(@release, "Release", [%{"workflow" => "release-a-change"}], %{})
    ])
  end

  defp gate("none"), do: %{"kind" => "none"}
  defp gate("person"), do: %{"kind" => "person", "approvers" => "members"}

  defp take_in!(scope) do
    work_item = taken_in_fixture(scope)

    :ok =
      Target.insert_new(work_item.organisation_id, work_item.workspace_id, [
        WorkItem.target(work_item)
      ])

    work_item
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  # The end of a run that raises `findings`, each `{stage_id, severity, point}`, then pushes
  # the verdict `verdict` (nil for none), as `Apiary.StagesFixtures.end_run!/3` takes it.
  defp raising(findings, verdict) do
    fn run, registered ->
      {:ok, _answer} = post(run, registered.id, Enum.map(findings, &raise_event(run, &1)))
      if verdict, do: {:ok, _version} = push_verdict(run, verdict)
    end
  end

  defp closing(numbers, verdict) do
    fn run, registered ->
      target_id = Target.dispatched_id(run.workspace_id, run.id)

      events =
        for number <- numbers do
          %{
            kind: "close_fixed",
            by: "code-reviewer",
            number: number,
            target_id: target_id,
            reason: "Fixed."
          }
        end

      {:ok, _answer} = post(run, registered.id, events)
      {:ok, _version} = push_verdict(run, verdict)
    end
  end

  defp post(run, run_id, events) do
    Findings.post(
      Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
      %{run_id: run_id, dispatch_run_id: run.id},
      %{bases: [], events: events}
    )
  end

  defp raise_event(run, {stage_id, severity, point}) do
    %{
      kind: "raise",
      by: "code-reviewer",
      ref: "r#{System.unique_integer([:positive])}",
      target_id: Target.dispatched_id(run.workspace_id, run.id),
      stage_id: stage_id,
      source_kind: "reviewer",
      source_name: "code-reviewer",
      severity: severity,
      place: %{"quote" => "total = price + tax - discount"},
      point: point,
      problem: "The tax is charged on the full price.",
      fix: "Subtract the discount first.",
      proof: "An order of 100.00 totals 110.00."
    }
  end

  defp push_verdict(run, verdict, points \\ nil) do
    document = %{"verdict" => verdict}
    document = if points, do: Map.put(document, "points", points), else: document

    Stages.Artifacts.push_json(
      {:run, run},
      Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
      "verdict",
      document,
      stage_id: run.stage_id
    )
  end

  defp escalation(work_item),
    do:
      Repo.one(
        from e in Escalation, where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
      )

  defp resolved(work_item),
    do:
      Repo.one!(
        from e in Escalation,
          where: e.work_item_id == ^work_item.id and not is_nil(e.resolved_at)
      )

  defp finding(work_item, number),
    do: Repo.get_by!(Finding, work_item_id: work_item.id, number: number)

  defp person_events(work_item, number) do
    %Finding{id: id} = finding(work_item, number)

    Repo.all(
      from e in Event,
        where: e.finding_id == ^id and e.actor_kind == "person",
        order_by: e.position,
        select: {e.kind, e.user_id, e.round}
    )
  end

  defp resolve(scope, work_item, resolution),
    do:
      Stages.resolve_escalation(scope, work_item, resolution, nil,
        expect_stage: reload(work_item).stage_id
      )

  defp approve(scope, work_item),
    do: Stages.approve(scope, work_item, nil, expect_stage: reload(work_item).stage_id)

  # Each finding of the work item as a run's close leaves it.
  defp fixed!(work_item) do
    Repo.update_all(from(f in Finding, where: f.work_item_id == ^work_item.id),
      set: [state: "fixed"]
    )
  end

  # A work item at Build's round limit with the findings `findings` raised in round 1.
  defp at_limit!(scope, findings) do
    loop_process!(scope)

    work_item =
      take_in!(scope)
      |> end_run!(raising(findings, "changes-requested"))
      |> end_run!(fn run, _registered -> {:ok, _v} = push_verdict(run, "changes-requested") end)

    assert %WorkItem{stage_id: @build, stage_state: :escalated, stage_round: 2} = work_item
    assert %Escalation{cause: :round_limit} = escalation(work_item)
    work_item
  end

  describe "a passed verdict" do
    test "is refused while the stage owns an open blocking finding", %{scope: scope} do
      loop_process!(scope)
      work_item = take_in!(scope)

      end_run!(
        work_item,
        fn run, registered ->
          blocking = {@build, "blocking", "The discount is applied after the tax"}
          note = {@build, "non-blocking", "A name is too long"}
          {:ok, _} = post(run, registered.id, Enum.map([blocking, note], &raise_event(run, &1)))

          assert push_verdict(run, "passed") ==
                   {:error,
                    {:open_blocking_findings,
                     %{stage_id: @build, stage: "Build", findings: ["f1"], count: 1}}}

          # A verdict of another kind is stored.
          assert {:ok, _version} = push_verdict(run, "changes-requested")

          target_id = Target.dispatched_id(run.workspace_id, run.id)

          close = %{
            kind: "close_fixed",
            by: "suite",
            number: 1,
            target_id: target_id,
            reason: "Fixed."
          }

          assert {:ok, _answer} = post(run, registered.id, [close])
          assert {:ok, _version} = push_verdict(run, "passed")
        end
      )
    end

    test "is stored while a finding that Verify owns is open", %{scope: scope} do
      loop_process!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(raising([{@verify, "blocking", "The total is not shown"}], "passed"))

      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert %Finding{state: "open"} = finding(work_item, 1)
    end
  end

  test "a changes-requested verdict with no points is stored and starts the next round", %{
    scope: scope
  } do
    loop_process!(scope)

    work_item =
      take_in!(scope)
      |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))

    assert %WorkItem{stage_id: @build, stage_state: :running, stage_round: 2} = work_item

    work_item =
      end_run!(work_item, fn run, _registered ->
        assert {:ok, _version} = push_verdict(run, "changes-requested")
      end)

    assert %WorkItem{stage_state: :escalated, stage_round: 2} = work_item
  end

  describe "the escalation at a limit" do
    test "lists the open blocking findings of the stage, each with its severity and fix",
         %{scope: scope} do
      work_item =
        at_limit!(scope, [
          {@build, "non-blocking", "A name is too long"},
          {@build, "blocking", "The total is wrong"},
          {@verify, "blocking", "The page is blank"}
        ])

      assert escalation(work_item).points == [
               %{
                 "text" =>
                   "The agent used 2 of 2 review rounds, and 1 blocking finding is still open.",
                 "action" => "run_again",
                 "findings" => [
                   %{
                     "severity" => "blocking",
                     "text" => "The total is wrong. Subtract the discount first."
                   }
                 ]
               }
             ]
    end

    test "lists the open blocking findings at a return limit", %{scope: scope} do
      work_item = return_limit!(scope)

      assert [
               %{"return_stage" => "Build"},
               %{
                 "text" => "The page is blank.",
                 "action" => "run_again",
                 "severity" => "blocking"
               }
             ] =
               escalation(work_item).points
    end

    test "is not reached with no open blocking finding: the loop is left as passed leaves it",
         %{scope: scope} do
      loop_process!(scope)

      ended = fn run, _registered ->
        {:ok, _version} =
          push_verdict(run, "changes-requested", [
            %{"text" => "The demo has no card.", "action" => "run_again"}
          ])
      end

      work_item =
        take_in!(scope)
        |> end_run!(
          raising([{@build, "non-blocking", "A name is too long"}], "changes-requested")
        )
        |> end_run!(ended)

      assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
      assert escalation(work_item) == nil
    end
  end

  # A work item at Verify's return limit, with the blocking finding f1 that Verify owns.
  defp return_limit!(scope) do
    loop_process!(scope)

    work_item =
      take_in!(scope)
      |> end_run!(fn run, _registered -> {:ok, _v} = push_verdict(run, "passed") end)
      |> end_run!(raising([{@verify, "blocking", "The page is blank"}], "changes-requested"))
      |> end_run!(fn run, _registered -> {:ok, _v} = push_verdict(run, "passed") end)
      |> end_run!(fn run, _registered -> {:ok, _v} = push_verdict(run, "changes-requested") end)

    assert %WorkItem{stage_id: @verify, stage_state: :escalated} = work_item
    assert %Escalation{cause: :return_limit} = escalation(work_item)
    work_item
  end

  describe "Accept as it is" do
    test "accepts every open finding the stage owns, as the person, then passes", %{scope: scope} do
      work_item =
        at_limit!(scope, [
          {@build, "blocking", "The total is wrong"},
          {@build, "non-blocking", "A name is too long"},
          {@verify, "blocking", "The page is blank"}
        ])

      user_id = scope.user.id
      assert {:run, "verify-a-ticket", "Verify"} = Stages.starts_in(work_item, :accept)

      # A run raises a blocking finding after the page loaded: it is accepted too.
      live = live_stage_run!(work_item, @build)
      event = raise_event(live, {@build, "blocking", "The tax is wrong"})
      assert {:ok, %{created: [{_ref, "f4"}]}} = post(live, Ecto.UUID.generate(), [event])

      assert {:ok, %WorkItem{stage_id: @verify}} = resolve(scope, work_item, :accept)

      for number <- [1, 2, 4] do
        assert %Finding{state: "accepted", closed_by_person: true} = finding(work_item, number)
        assert [{"accepted", ^user_id, 2}] = person_events(work_item, number)
      end

      assert %Finding{state: "open"} = finding(work_item, 3)
      assert person_events(work_item, 3) == []

      assert %Escalation{resolution: :accept, resolved_by_id: ^user_id} = resolved(work_item)

      assert [%GateDecision{kind: :approve, user_id: ^user_id}] =
               Repo.all(
                 from d in GateDecision,
                   where: d.work_item_id == ^work_item.id and d.stage_id == ^@build
               )
    end

    test "writes no event where the accept is refused", %{scope: scope} do
      # An escalated stage that needs an output its runs did not write.
      loop = %{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "implement-changes"}]}}

      save!(scope, [
        explore_stage(),
        stage(@build, "Build", [loop], %{
          "outputs" => [%{"type" => "walkthrough", "required" => true}]
        })
      ])

      work_item =
        take_in!(scope)
        |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))

      assert %WorkItem{stage_state: :escalated} = work_item
      assert resolve(scope, work_item, :accept) == {:error, :invalid}
      assert %Finding{state: "open"} = finding(work_item, 1)
      assert person_events(work_item, 1) == []
    end
  end

  describe "an accept at the stage that a later stage returned to" do
    # Build, implement-changes then review-changes, with no gate; Verify, which returns to
    # Build at most twice; Release. The work item stands at Build, which stopped at
    # review-changes after Verify's return with `findings`.
    defp returned_and_stopped!(scope, findings) do
      process!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(raising(findings, "changes-requested"))

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      stopped!(work_item)
    end

    defp process!(scope, verify \\ %{}, release \\ []) do
      entry = %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}

      save!(scope, [
        explore_stage(),
        stage(
          @build,
          "Build",
          [%{"workflow" => "implement-changes"}, %{"workflow" => "review-changes"}],
          %{"gate" => gate("none")}
        ),
        stage(
          @verify,
          "Verify",
          [Map.merge(entry, verify)],
          %{"gate" => gate("none")}
        ),
        stage(@release, "Release", release, %{})
      ])
    end

    defp stopped!(work_item), do: work_item |> end_run!(passed()) |> escalated!()

    defp escalated!(work_item) do
      work_item =
        end_run!(work_item, fn run, _registered ->
          points = [%{"text" => "One part needs a decision.", "action" => "run_again"}]
          {:ok, _version} = push_verdict(run, "escalate", points)
        end)

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %Escalation{cause: :escalate} = escalation(work_item)
      work_item
    end

    defp passed, do: fn run, _registered -> {:ok, _version} = push_verdict(run, "passed") end

    defp returned(work_item),
      do: Stages.status(reload(work_item)).escalation.returned

    # What the card shows of the accept.
    defp shown(work_item) do
      Stages.accept_starts(reload(work_item))
      |> Map.take([:version, :entry, :run])
      |> Map.put(:returned, Enum.map(returned(work_item), & &1.id))
    end

    defp accept(scope, work_item, shown),
      do:
        Stages.resolve_escalation(scope, work_item, :accept, nil,
          expect_stage: @build,
          start: shown
        )

    test "lists what returned the work item and accepts it, and the next Verify goes through", %{
      scope: scope
    } do
      work_item =
        returned_and_stopped!(scope, [
          {@verify, "blocking", "The export has no PDF"},
          {@verify, "blocking", "The total is wrong"},
          {@verify, "non-blocking", "A name is too long"}
        ])

      assert [
               %{severity: "blocking", text: "The export has no PDF.", stage: "Verify"},
               %{severity: "blocking", text: "The total is wrong.", stage: "Verify"}
             ] = returned(work_item)

      shown = shown(work_item)
      assert %{run: {:run, "verify-a-ticket", "Verify"}} = shown
      user_id = scope.user.id

      assert {:ok, %WorkItem{stage_id: @verify, stage_state: :running} = work_item} =
               accept(scope, work_item, shown)

      for number <- [1, 2] do
        assert %Finding{state: "accepted", closed_by_person: true} = finding(work_item, number)
        assert [{"accepted", ^user_id, _round}] = person_events(work_item, number)
      end

      assert %Finding{state: "open"} = finding(work_item, 3)
      assert %WorkItem{stage_id: @release} = end_run!(work_item, passed())
    end

    test "a finding of the later stage that did not return the work item stays open", %{
      scope: scope
    } do
      work_item = returned_and_stopped!(scope, [{@verify, "blocking", "The total is wrong"}])

      # A run of the later stage that returned nothing.
      live = live_stage_run!(work_item, @verify)
      event = raise_event(live, {@verify, "blocking", "The page is blank"})
      assert {:ok, _answer} = post(live, Ecto.UUID.generate(), [event])

      assert [%{text: "The total is wrong."}] = returned(work_item)
      assert {:ok, _work_item} = accept(scope, work_item, shown(work_item))
      assert %Finding{state: "accepted"} = finding(work_item, 1)
      assert %Finding{state: "open"} = finding(work_item, 2)
      assert person_events(work_item, 2) == []
    end

    test "the run named for the accept counts the accepted findings as closed", %{scope: scope} do
      process!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(raising([{@verify, "blocking", "The total is wrong"}], "changes-requested"))
        |> stopped!()

      # In the version now current Verify passes over its one entry, so its open blocking
      # finding alone would stop it.
      process!(scope, %{"when" => %{"feedback" => "new"}}, [
        %{"workflow" => "release-a-change"}
      ])

      shown = shown(work_item)
      assert %{run: {:run, "release-a-change", "Release"}} = shown
      assert Stages.starts_in(reload(work_item), :accept) == shown.run
      assert {:ok, %WorkItem{stage_id: @release}} = accept(scope, work_item, shown)
      assert newest_run(work_item).workflow == "release-a-change"
    end

    test "changes nothing where the listed findings are not those of now", %{scope: scope} do
      work_item =
        returned_and_stopped!(scope, [
          {@verify, "blocking", "The export has no PDF"},
          {@verify, "blocking", "The total is wrong"}
        ])

      %{returned: [first, _second]} = shown = shown(work_item)

      # A finding the person did not see.
      assert accept(scope, work_item, %{shown | returned: [first]}) == {:error, :stage_changed}

      # A finding closed after the card was drawn.
      Repo.update_all(from(f in Finding, where: f.id == ^first), set: [state: "fixed"])
      assert accept(scope, work_item, shown) == {:error, :stage_changed}

      assert %Finding{state: "open"} = finding(work_item, 2)
      assert person_events(work_item, 2) == []
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = reload(work_item)
    end

    test "an accept that was shown no list accepts none of the later stage", %{scope: scope} do
      work_item = returned_and_stopped!(scope, [{@verify, "blocking", "The total is wrong"}])
      assert {:ok, _work_item} = resolve(scope, work_item, :accept)
      assert %Finding{state: "open"} = finding(work_item, 1)
    end

    test "lists an earlier return's finding that is still open, and Verify's gate opens", %{
      scope: scope
    } do
      process!(scope)

      # Verify returns with f1; Build passes and leaves it open; Verify returns with f2.
      work_item =
        take_in!(scope)
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(raising([{@verify, "blocking", "The total is wrong"}], "changes-requested"))
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(raising([{@verify, "blocking", "The page is blank"}], "changes-requested"))
        |> stopped!()

      assert [%{text: "The total is wrong."}, %{text: "The page is blank."}] = returned(work_item)

      assert {:ok, %WorkItem{stage_id: @verify} = work_item} =
               accept(scope, work_item, shown(work_item))

      assert %WorkItem{stage_id: @release} = end_run!(work_item, passed())
    end

    test "does not list an earlier return's finding that a person accepted", %{scope: scope} do
      work_item = returned_and_stopped!(scope, [{@verify, "blocking", "The total is wrong"}])

      assert {:ok, %WorkItem{stage_id: @verify} = work_item} =
               accept(scope, work_item, shown(work_item))

      work_item =
        work_item
        |> end_run!(raising([{@verify, "blocking", "The page is blank"}], "changes-requested"))
        |> stopped!()

      assert [%{text: "The page is blank."}] = returned(work_item)
    end

    # Verify returned with three findings; Build's first run replies, each `{number, kind}`,
    # then its second one stops the stage.
    defp answered_and_stopped!(scope, replies) do
      process!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(
          raising(
            for(
              point <- ["Point one", "Point two", "Point three"],
              do: {@verify, "blocking", point}
            ),
            "changes-requested"
          )
        )
        |> end_run!(fn run, registered ->
          reply!(run, registered.id, replies)
          passed().(run, registered)
        end)

      escalated!(work_item)
    end

    defp reply!(run, run_id, replies) do
      events =
        for {number, kind} <- replies do
          %{
            kind: kind,
            by: "implement-changes",
            number: number,
            target_id: Target.dispatched_id(run.workspace_id, run.id),
            reason: "Done."
          }
        end

      {:ok, _answer} = post(run, run_id, events)
    end

    test "does not list or accept a finding that the stage answered as fixed", %{scope: scope} do
      work_item = answered_and_stopped!(scope, [{1, "reply_fixed"}, {2, "reply_fixed"}])
      assert [%{text: "Point three."}] = returned(work_item)

      assert {:ok, %WorkItem{stage_id: @verify} = work_item} =
               accept(scope, work_item, shown(work_item))

      assert for(n <- 1..3, do: finding(work_item, n).state) == ["open", "open", "accepted"]
      assert length(Findings.open(work_item, @verify)) == 2
    end

    test "lists a disputed finding, and one repeated after the answer", %{scope: scope} do
      work_item =
        answered_and_stopped!(scope, [
          {1, "reply_fixed"},
          {2, "reply_disputed"},
          {3, "reply_fixed"},
          {3, "reply_disputed"}
        ])

      assert [%{text: "Point two."}, %{text: "Point three."}] = returned(work_item)

      live = live_stage_run!(work_item, @verify)
      reply!(live, Ecto.UUID.generate(), [{1, "repeat"}])

      assert ["Point one.", "Point two.", "Point three."] =
               Enum.map(returned(work_item), & &1.text)
    end

    test "changes nothing where a finding was answered as fixed since", %{scope: scope} do
      work_item = answered_and_stopped!(scope, [{1, "reply_fixed"}])
      shown = shown(work_item)

      live = live_stage_run!(work_item, @build)
      reply!(live, Ecto.UUID.generate(), [{2, "reply_fixed"}])

      assert accept(scope, work_item, shown) == {:error, :stage_changed}
      assert finding(work_item, 3).state == "open"
    end

    test "names no run where a finding answered as fixed still stops the later stage", %{
      scope: scope
    } do
      work_item = answered_and_stopped!(scope, [{1, "reply_fixed"}])

      # In the version now current Verify passes over its one entry.
      process!(scope, %{"when" => %{"feedback" => "new"}}, [
        %{"workflow" => "release-a-change"}
      ])

      shown = shown(work_item)
      assert shown.run == :none
      assert Stages.starts_in(reload(work_item), :accept) == :none

      assert {:ok, %WorkItem{stage_id: @verify, stage_state: :escalated}} =
               accept(scope, work_item, shown)
    end

    test "lists none once a member moved the work item to an earlier stage", %{scope: scope} do
      work_item = returned_and_stopped!(scope, [{@verify, "blocking", "The total is wrong"}])
      assert [_finding] = returned(work_item)

      # Explore's one entry waits for feedback, so the work item is at Build again.
      assert {:ok, %WorkItem{stage_id: @build} = work_item} =
               resolve(scope, work_item, {:move_back, @explore})

      work_item = stopped!(work_item)
      assert %Finding{state: "open"} = finding(work_item, 1)
      assert returned(work_item) == []
    end

    test "lists a finding of the paused run that the returning run continues", %{scope: scope} do
      process!(scope)
      work_item = take_in!(scope) |> end_run!(passed()) |> end_run!(passed())
      run = live_stage_run!(work_item, @verify)
      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)
      event = raise_event(run, {@verify, "blocking", "The total is wrong"})
      assert {:ok, _answer} = post(run, registered.id, [event])

      {:ok, continuation} =
        Repo.transact(fn ->
          run
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Apiary.Dispatches.requeue_for_pause(nil, nil)
        end)

      assert continuation.continues_id == run.id

      work_item = work_item |> end_run!(raising([], "changes-requested")) |> stopped!()
      assert [%{text: "The total is wrong."}] = returned(work_item)
    end

    test "a paused stage lists none, and its accept accepts none", %{scope: scope} do
      process!(scope)

      work_item =
        take_in!(scope)
        |> end_run!(passed())
        |> end_run!(passed())
        |> end_run!(raising([{@verify, "blocking", "The total is wrong"}], "changes-requested"))
        |> end_run!(nil, %{exit_fault_from: "qory"})

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      assert %{paused: true, returned: []} = Stages.status(work_item).escalation
      assert {:ok, _work_item} = accept(scope, work_item, shown(work_item))
      assert %Finding{state: "open"} = finding(work_item, 1)
    end

    test "lists none with no return, and none once the findings are closed", %{scope: scope} do
      process!(scope)
      work_item = scope |> take_in!() |> stopped!()
      assert returned(work_item) == []

      assert {:ok, %WorkItem{stage_id: @verify} = work_item} =
               accept(scope, work_item, shown(work_item))

      work_item =
        work_item
        |> end_run!(raising([{@verify, "blocking", "The total is wrong"}], "changes-requested"))
        |> stopped!()

      fixed!(work_item)
      assert returned(work_item) == []

      assert {:ok, %WorkItem{stage_id: @verify}} =
               accept(scope, work_item, shown(work_item))
    end
  end

  test "the other choices at a limit stay", %{scope: scope} do
    findings = [{@build, "blocking", "The total is wrong"}]
    at_limit!(scope, findings) |> then(&assert {:ok, _} = resolve(scope, &1, :another_round))

    %{scope: scope} = sign_up_fixture()

    at_limit!(scope, findings)
    |> then(&assert {:ok, %WorkItem{state: :closed}} = WorkItems.close(scope, &1))

    %{scope: scope} = sign_up_fixture()
    work_item = return_limit!(scope)
    assert {:ok, %WorkItem{stage_id: @build}} = resolve(scope, work_item, {:move_back, @build})
  end

  test "a stage that ends with an open blocking finding stops as a loop of one round", %{
    scope: scope
  } do
    for build_gate <- ["person", "none"] do
      %{scope: scope} = if build_gate == "person", do: %{scope: scope}, else: sign_up_fixture()
      entry_process!(scope, build_gate)

      work_item =
        take_in!(scope)
        |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      assert %Escalation{cause: :round_limit, points: [point]} = escalation(work_item)

      assert point == %{
               "text" =>
                 "The agent used 1 of 1 review round, and 1 blocking finding is still open.",
               "action" => "run_again",
               "findings" => [
                 %{
                   "severity" => "blocking",
                   "text" => "The total is wrong. Subtract the discount first."
                 }
               ]
             }

      refute Repo.exists?(
               from d in GateDecision,
                 where: d.work_item_id == ^work_item.id and d.stage_id == ^@build
             )

      # Run Build again starts the run that closes the finding.
      assert {:ok, work_item} = resolve(scope, work_item, :another_round)
      work_item = end_run!(work_item, closing([1], "passed"))

      if build_gate == "person" do
        assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
        assert {:ok, %WorkItem{stage_id: @release}} = approve(scope, work_item)
      else
        assert %WorkItem{stage_id: @release} = work_item
      end
    end
  end

  test "Approve is refused for a blocking finding raised while the stage waits at its gate", %{
    scope: scope
  } do
    entry_process!(scope, "person")

    work_item =
      take_in!(scope)
      |> end_run!(fn run, _registered -> {:ok, _version} = push_verdict(run, "passed") end)

    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    # A run of another process raises it while Build waits at its gate.
    live = live_stage_run!(work_item, @build)
    event = raise_event(live, {@build, "blocking", "The total is wrong"})
    assert {:ok, _answer} = post(live, Ecto.UUID.generate(), [event])
    end_runs!(work_item)

    assert {:error, {:open_blocking_findings, %{findings: ["f1"]}}} = approve(scope, work_item)
    assert reload(work_item).stage_state == :at_gate
    fixed!(work_item)
    assert {:ok, %WorkItem{stage_id: @release}} = approve(scope, work_item)
  end

  test "Explore with an open blocking finding stops in place of waiting for Confirm", %{
    scope: scope
  } do
    work_item =
      take_in!(scope)
      |> end_run!(fn run, registered ->
        push_result!(run, registered, understood_result())
        event = raise_event(run, {@explore, "blocking", "The proposal is too wide"})
        {:ok, _answer} = post(run, registered.id, [event])
      end)

    assert %WorkItem{stage_id: @explore, stage_state: :escalated} = work_item
    assert %Escalation{cause: :round_limit} = escalation(work_item)
  end

  describe "why a stage runs again after a return" do
    # The work item runs at Build after Verify returned it with `findings` and `points`.
    defp sent_back!(scope, findings, points \\ nil) do
      process!(scope)
      work_item = scope |> take_in!() |> end_run!(passed()) |> end_run!(passed())
      return!(work_item, findings, points)
    end

    defp return!(work_item, findings, points \\ nil) do
      work_item =
        end_run!(work_item, fn run, registered ->
          raising(findings, nil).(run, registered)
          {:ok, _version} = push_verdict(run, "changes-requested", points)
        end)

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      work_item
    end

    defp reasons(work_item) do
      with %{reasons: reasons} <- Stages.sent_back(reload(work_item)),
           do: Enum.map(reasons, &{&1.severity, &1.text})
    end

    defp replying(replies) do
      fn run, registered ->
        reply!(run, registered.id, replies)
        passed().(run, registered)
      end
    end

    @total {@verify, "blocking", "The total is wrong"}
    @page {@verify, "blocking", "The page is blank"}

    test "each run of the stage has the blocking findings, answered or not", %{scope: scope} do
      work_item = sent_back!(scope, [@total, @page, {@verify, "non-blocking", "A long name"}])
      both = [{"blocking", "The total is wrong."}, {"blocking", "The page is blank."}]
      assert %{from: [@verify]} = Stages.sent_back(work_item)
      assert reasons(work_item) == both

      work_item = end_run!(work_item, replying([{1, "reply_fixed"}]))
      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item
      assert reasons(work_item) == both
    end

    test "a second return has what stops the later stage still, not what was fixed before it", %{
      scope: scope
    } do
      work_item =
        scope
        |> sent_back!([@total, @page])
        |> end_run!(replying([{1, "reply_fixed"}]))
        |> end_run!(passed())

      assert Stages.sent_back(work_item) == nil

      work_item = return!(work_item, [{@verify, "blocking", "The export has no PDF"}])

      assert reasons(work_item) ==
               [{"blocking", "The page is blank."}, {"blocking", "The export has no PDF."}]
    end

    test "every return that the round answers counts, of each stage", %{scope: scope} do
      work_item = sent_back!(scope, [@total])
      [%{returned_at: at}] = Repo.all(from r in DispatchRun, where: not is_nil(r.returned_at))

      # Release returned it too, with no run of Build between the two returns.
      first = Repo.get_by!(DispatchRun, work_item_id: work_item.id, attempt: 1)

      release = fn at ->
        first
        |> Ecto.Changeset.change(
          stage_id: @release,
          returned_to: @build,
          returned_entry: 0,
          returned_at: at
        )
        |> Repo.update!(force: true)
      end

      release.(DateTime.add(at, -1, :microsecond))
      assert %{from: [@verify, @release], reasons: [_total]} = Stages.sent_back(work_item)

      # A return before Build passed its gate is an earlier round's.
      release.(DateTime.add(at, -1, :hour))
      assert %{from: [@verify]} = Stages.sent_back(work_item)
    end

    test "a return with no finding has the points of the verdict, or nothing", %{scope: scope} do
      points = [%{"text" => "Show the total", "action" => "run_again"}]
      work_item = sent_back!(scope, [], points)
      assert reasons(work_item) == [{nil, "Show the total."}]

      work_item = work_item |> end_run!(passed()) |> end_run!(passed()) |> return!([])
      assert reasons(work_item) == []
    end

    test "a run that stopped and runs again keeps the reason", %{scope: scope} do
      work_item = sent_back!(scope, [@total])
      work_item = end_run!(work_item, nil, %{exit_state: "failed", state: "failed"})
      assert %Escalation{cause: :run_stopped} = escalation(work_item)

      assert {:ok, work_item} = resolve(scope, work_item, :another_round)
      assert reasons(work_item) == [{"blocking", "The total is wrong."}]
    end

    test "a member's other round and Move back end it", %{scope: scope} do
      work_item = scope |> sent_back!([@total]) |> stopped!()
      assert {:ok, again} = resolve(scope, work_item, :another_round)
      assert %WorkItem{stage_id: @build, stage_state: :running} = again
      assert Stages.sent_back(again) == nil

      work_item = escalated!(again)

      # Explore's one entry waits for feedback, so the work item is at Build again.
      assert {:ok, %WorkItem{stage_id: @build} = work_item} =
               resolve(scope, work_item, {:move_back, @explore})

      assert Stages.sent_back(work_item) == nil

      # Verify's run alone sent it back: the run that the member moved it back from did not.
      sent = for r <- Repo.all(Run), %{stage: name} <- [Stages.run_sent_back(r)], do: name
      assert sent == ["Build"]
    end

    test "a member's other round on a comment from outside ends it, a Start a run does not", %{
      scope: scope
    } do
      person = %{"gate" => gate("person")}
      entry = %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @build, "limit" => 2}}

      save!(scope, [
        explore_stage(),
        stage(@build, "Build", [%{"workflow" => "implement-changes"}], person),
        stage(@verify, "Verify", [entry], person)
      ])

      work_item = scope |> take_in!() |> end_run!(passed())
      {:ok, _approved} = approve(scope, work_item)
      work_item = return!(work_item, [@total])

      # A member's Start a run on the comment of a linked change request waits for its run.
      seen = Apiary.DeliveryFixtures.seen_change_request_fixture(work_item.organisation_id)
      :ok = Comments.mark(comment!(seen, work_item), nil, DateTime.utc_now(), work_item.id)
      assert reasons(work_item) == [{"blocking", "The total is wrong."}]

      work_item = end_run!(work_item, passed())
      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      own = Apiary.DeliveryFixtures.change_request_fixture(work_item)
      comment = comment!(own, work_item)

      assert {:ok, _again} =
               WorkItems.round_on_comment(scope, work_item, comment.id, expect_stage: @build)

      assert %WorkItem{stage_id: @build, stage_state: :running} = work_item = reload(work_item)
      assert %{acted_at: %DateTime{}, acted_dispatch_run_id: nil} = Repo.reload!(comment)
      assert Stages.sent_back(work_item) == nil
    end

    defp comment!(change_request, work_item) do
      Repo.insert!(%Fact{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        change_request_id: change_request.id,
        work_item_id: work_item.id,
        kind: "change.review_commented",
        key: "c1",
        state: :open,
        summary: "The change has a comment.",
        reported_at: DateTime.utc_now(),
        comment_author_name: "Riley Example",
        comment_text: "Round the tax too.",
        comment_url: "https://example.com/pull/7#comment-1"
      })
    end

    test "the run that returned has all that it found, whatever became of it", %{scope: scope} do
      work_item = sent_back!(scope, [{@verify, "non-blocking", "A long name"}, @total])
      fixed!(work_item)

      runs = Stages.runs(work_item)
      assert %{returned: %{to: @build}, id: id} = Enum.find(runs, &(&1.stage_id == @verify))
      returning = Repo.get_by!(Run, public_id: id)

      assert Stages.run_sent_back(returning) == %{
               stage: "Build",
               reasons: [
                 %{severity: "blocking", text: "The total is wrong."},
                 %{severity: "non-blocking", text: "A long name."}
               ]
             }

      for %{stage_id: @build, id: id} when id != nil <- runs,
          do: assert(Stages.run_sent_back(Repo.get_by!(Run, public_id: id)) == nil)
    end
  end

  describe "a move" do
    setup %{scope: scope} do
      loop_process!(scope, "person")

      work_item =
        take_in!(scope)
        |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))

      %{work_item: work_item}
    end

    test "forward is refused while the stage owns an open blocking finding", %{
      scope: scope,
      work_item: item
    } do
      assert {:error, {:open_blocking_findings, %{stage: "Build", findings: ["f1"]}}} =
               Stages.move(scope, item, @verify, nil, expect_stage: @build)

      assert Stages.starts_in(item, {:move, @verify}) == :none
      assert reload(item).stage_id == @build

      fixed!(item)

      assert {:ok, %WorkItem{stage_id: @verify}} =
               Stages.move(scope, item, @verify, nil, expect_stage: @build)
    end

    test "back is allowed", %{scope: scope, work_item: item} do
      fixed!(item)
      {:ok, item} = Stages.move(scope, item, @verify, nil, expect_stage: @build)

      item =
        end_run!(item, raising([{@verify, "blocking", "The page is blank"}], "changes-requested"))

      # The return took the work item to Build, so it is moved on and back again.
      assert %WorkItem{stage_id: @build} = item
      {:ok, item} = Stages.move(scope, item, @verify, nil, expect_stage: @build)
      assert [2] = Findings.open_blocking(item, @verify)

      assert {:ok, %WorkItem{stage_id: @build}} =
               Stages.move(scope, item, @build, nil, expect_stage: @verify)
    end
  end

  test "a finding of an earlier take in gates nothing", %{scope: scope} do
    loop_process!(scope)

    work_item =
      take_in!(scope)
      |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))

    {1, _} =
      Repo.update_all(from(f in Finding, where: f.work_item_id == ^work_item.id),
        set: [take_in: 0]
      )

    work_item =
      end_run!(work_item, fn run, _registered -> assert {:ok, _} = push_verdict(run, "passed") end)

    assert %WorkItem{stage_id: @verify} = work_item
  end

  test "a close of the findings lets the next run pass", %{scope: scope} do
    loop_process!(scope)

    work_item =
      take_in!(scope)
      |> end_run!(raising([{@build, "blocking", "The total is wrong"}], "changes-requested"))
      |> end_run!(closing([1], "passed"))

    assert %WorkItem{stage_id: @verify, stage_state: :running} = work_item
  end
end

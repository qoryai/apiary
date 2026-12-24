defmodule Apiary.Stages.RunnerTest do
  use ExUnit.Case, async: true

  alias Apiary.Dispatches.{DispatchRun, RunEnd}
  alias Apiary.Stages.Runner

  @person %{"kind" => "person", "approvers" => "members"}

  defp stage(sequence, opts \\ []) do
    %{
      "id" => "st_0000000000",
      "name" => "Build",
      "inputs" => [],
      "sequence" => sequence,
      "outputs" => [],
      "gate" => Keyword.get(opts, :gate, @person)
    }
  end

  defp wf(name, extra \\ %{}), do: Map.merge(%{"workflow" => name}, extra)
  defp loop(body, rounds \\ 3), do: %{"loop" => %{"rounds" => rounds, "body" => body}}

  # Explore: a loop of explore-a-ticket, 3 rounds.
  defp explore, do: stage([loop([wf("explore-a-ticket")])])

  # Build (§ 4 Figure 2): implement, then a loop of capture-demo and fix-demo-findings.
  defp build, do: stage([wf("implement"), loop([wf("capture-demo"), wf("fix-demo-findings")])])

  defp pos(entry, loop_entry, round, loop_rounds \\ %{}),
    do: %{entry: entry, loop_entry: loop_entry, round: round, loop_rounds: loop_rounds}

  defp queued(%{actions: [{:queue, spec}]}),
    do: {spec.workflow, spec.entry, spec.loop_entry, spec.round}

  # A point a run or Core writes, with the action run_again.
  # The point of a run outside a loop that ended with no verdict.
  @no_verdict %{"text" => "The agent stopped before it finished.", "action" => "run_again"}

  defp again(text), do: %{"text" => text, "action" => "run_again"}

  # One open blocking finding of the stage, as `Apiary.Stages` reads it: for a return limit,
  # and with its fix for a round limit.
  @blocking %{
    open_blocking: [1],
    open_findings: [%{severity: "blocking", text: "The total is wrong."}],
    limit_findings: [
      %{severity: "blocking", text: "The total is wrong. Subtract the discount first."}
    ]
  }

  # A round limit's point with the open blocking finding of @blocking.
  defp limit(text),
    do:
      Map.put(again(text), "findings", [
        %{
          "severity" => "blocking",
          "text" => "The total is wrong. Subtract the discount first."
        }
      ])

  # The point of a failed Exists check of the output type `type`, with the type's words
  # (`Apiary.Stages.Points.check_failed/2`), in the stage Build.
  defp stored_no(type),
    do: %{
      "text" => "Build wrote no #{Apiary.Artifacts.Type.words(type)}.",
      "action" => "run_again",
      "missing_type" => type
    }

  defp answer(text, question), do: %{"text" => text, "action" => "answer", "question" => question}

  describe "the most sessions of one pass" do
    @cap DispatchRun.max_machine_lifetime_minutes() * 60

    # Each session weighs 1: the heaviest count is the count of the most sessions.
    defp count(stage), do: Runner.heaviest(stage, fn _workflow -> 1 end, @cap)

    # Each session weighs the seconds of a session of `minutes`; the machine's lifetime.
    defp lifetime(stage, minutes) do
      seconds = Runner.heaviest(stage, fn _workflow -> RunEnd.session_seconds(minutes) end, @cap)
      RunEnd.lifetime_minutes("workflow", seconds)
    end

    test "a stage with no loop runs each workflow once" do
      assert count(stage([wf("plan"), wf("implement")])) == 2
      assert count(stage([])) == 0
      # 25 + 2 × (30 + 15 + 90).
      assert lifetime(stage([wf("plan"), wf("implement")]), 15) == 295
    end

    test "the last loop runs its body and the entries after it once per round" do
      # plan-the-build, then three rounds of implement-changes and review-changes: 7.
      build =
        stage([
          wf("plan-the-build"),
          loop([wf("implement-changes"), wf("review-changes")])
        ])

      assert count(build) == 7
      # 25 + 7 × (30 + 30 + 90).
      assert lifetime(build, 30) == 1075

      # The entries after the last loop run again with each round a failed check starts:
      # a b a b.
      assert count(stage([loop([wf("a")], 2), wf("b")])) == 4
      assert count(explore()) == 3
    end

    test "an earlier loop that restarts runs the heaviest count of the entries after it in each round; a loop with no rounds runs 2" do
      sequence = [
        wf("plan"),
        loop([wf("a"), wf("b")], 2),
        %{"loop" => %{"body" => [wf("c")]}},
        wf("d")
      ]

      # The first loop as the one that restarts runs the second loop's two rounds, each
      # with d, in each of its own two: plan, then 2 × (a b, then 2 × c d), 13. The second
      # loop as the one that restarts runs after the first's two rounds: plan a b a b,
      # then 2 × c d, 9.
      assert count(stage(sequence)) == 13
    end

    test "an earlier loop restarts with every entry after it when a condition passes over the last" do
      # On a work item that is not on the track `t`, B is passed over, and a failed check
      # restarts A: a c d three times, 9 sessions. A as the loop that restarts counts B in
      # each round: 3 × (a b c d), 12.
      sequence = [
        loop([wf("a")], 3),
        Map.put(loop([wf("b")], 1), "when", %{"track" => "t"}),
        wf("c"),
        wf("d")
      ]

      assert count(stage(sequence)) == 12
    end

    test "a later loop whose condition a session meets restarts in a round of the earlier one" do
      # L restarts once with M passed over (a, x..v); in L's round 2, a stores `design`, M
      # starts at round 1, and a failed check restarts M twice: (m, x..v) three times, 25
      # sessions in all.
      after_m = Enum.map(~w(x y z w v), &wf/1)

      sequence =
        [
          loop([wf("a")], 2),
          Map.put(loop([wf("m")], 3), "when", %{"input" => "design"})
        ] ++ after_m

      # L's two rounds, each a then M's three rounds with x..v: 2 × (1 + 3 × 6).
      assert count(stage(sequence)) == 38

      # Sessions of 30 minutes: the lifetime covers the 25 sessions the run can reach.
      assert lifetime(stage(sequence), 30) >= 25 + 25 * (30 + 30 + 90)
    end

    test "each session weighs its workflow's weight, and the count stops at the cap" do
      sequence = [loop([wf("long")], 2), loop([wf("short")], 3)]

      weight = fn
        "long" -> 1000
        "short" -> 1
      end

      # long restarting: 2 × (long, 3 × short), 2006; short restarting after long's two
      # rounds: 2000 + 3, 2003.
      assert Runner.heaviest(stage(sequence), weight, @cap) == 2006
      assert Runner.heaviest(stage(sequence), weight, 2001) == 2001
    end

    test "a stage of 20 loops of 10 rounds stops at the contract's most lifetime at once" do
      sequence = for n <- 1..20, do: loop(Enum.map(1..10, &wf("w#{n}-#{&1}")), 10)

      {micros, minutes} = :timer.tc(fn -> lifetime(stage(sequence), 1440) end)

      assert minutes == DispatchRun.max_machine_lifetime_minutes()
      assert count(stage(sequence)) == @cap
      assert micros < 1_000_000
    end
  end

  describe "entering" do
    test "starts the sequence at once, a loop at its round 1" do
      outcome = Runner.step(explore(), nil, :enter)
      assert outcome.state == :running
      assert outcome.position == pos(0, 0, 1)
      assert queued(outcome) == {"explore-a-ticket", 0, 0, 1}

      outcome = Runner.step(build(), nil, :enter)
      assert queued(outcome) == {"implement", 0, nil, 1}
    end

    test "waits for a required input" do
      outcome = Runner.step(build(), nil, :enter, %{missing_inputs: ["acceptance-criteria"]})
      assert %{state: :waiting_inputs, position: %{entry: 0}, actions: []} = outcome
    end

    test "waits for a workflow the harness does not declare, anywhere in the sequence" do
      outcome = Runner.step(build(), nil, :enter, %{undeclared: ["capture-demo"]})
      assert %{state: :waiting_workflow, actions: []} = outcome
    end

    test "resumes once the input exists and the workflow is declared" do
      waiting = Runner.step(build(), nil, :enter, %{missing_inputs: ["mockup"]})

      assert Runner.step(build(), waiting.position, :resume, %{missing_inputs: ["mockup"]}).state ==
               :waiting_inputs

      assert queued(Runner.step(build(), waiting.position, :resume, %{})) ==
               {"implement", 0, nil, 1}

      assert Runner.step(build(), nil, :resume, %{undeclared: ["implement"]}).state ==
               :waiting_workflow
    end

    test "a stage with no workflow and a person gate starts at its gate" do
      assert %{state: :at_gate, actions: []} = Runner.step(stage([]), nil, :enter)
    end

    test "a stage with no workflow and no gate records its approval and passes through" do
      assert %{state: :done, actions: [:approve, :advance]} =
               Runner.step(stage([], gate: %{"kind" => "none"}), nil, :enter)
    end
  end

  describe "a stage with no workflow (§ 4)" do
    @none %{"kind" => "none"}

    test "with a missing required output waits at its gate and escalates nothing" do
      outcome = Runner.step(stage([]), nil, :enter, %{failed_checks: ["acceptance-criteria"]})
      assert outcome == %{state: :at_gate, position: pos(0, nil, 1), actions: []}
    end

    test "with gate none waits at its gate too while an output is missing" do
      outcome =
        Runner.step(stage([], gate: @none), nil, :enter, %{failed_checks: ["acceptance-criteria"]})

      assert %{state: :at_gate, actions: []} = outcome
    end

    test "request changes goes back to the gate while an output is missing" do
      assert %{state: :at_gate, actions: []} =
               Runner.step(stage([]), pos(0, nil, 1), :request_changes, %{failed_checks: ["x"]})
    end

    test "people?/1 is a stage with no workflow" do
      assert Runner.people?(stage([]))
      assert Runner.people?(Map.delete(stage([]), "sequence"))
      refute Runner.people?(stage([wf("a")]))
      refute Runner.people?(explore())
    end

    test "a stage that ran workflows still escalates a missing output, check_failed" do
      outcome =
        Runner.step(stage([wf("a")]), pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["proposal"]
        })

      assert outcome == %{
               state: :escalated,
               position: pos(1, nil, 1),
               actions: [
                 {:escalate, :check_failed, [stored_no("proposal")]}
               ]
             }

      seq = stage([wf("a")], gate: @none)

      # One point for each failed check.
      assert %{state: :escalated, actions: [{:escalate, :check_failed, points}]} =
               Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{
                 failed_checks: ["proposal", "submission"]
               })

      assert points == [
               stored_no("proposal"),
               stored_no("submission")
             ]
    end
  end

  describe "a run's end outside a loop" do
    test "the sequence goes on after passed and changes-requested" do
      for verdict <- [:passed, :changes_requested] do
        outcome = Runner.step(build(), pos(0, nil, 1), {:run, {:verdict, verdict, nil}})
        assert queued(outcome) == {"capture-demo", 1, 0, 1}
      end
    end

    test "a run with no verdict escalates run_stopped, with its point, at any entry" do
      seq = stage([wf("a"), wf("b")])

      for {position, points} <- [
            {pos(0, nil, 1), nil},
            {pos(1, nil, 1), nil},
            {pos(1, nil, 2), [again("x")]}
          ] do
        outcome = Runner.step(seq, position, {:run, {:verdict, nil, points}})

        assert outcome == %{
                 state: :escalated,
                 position: position,
                 actions: [{:escalate, :run_stopped, [@no_verdict]}]
               }
      end
    end

    test "a run with no verdict escalates before the checks read a failed output" do
      outcome =
        Runner.step(stage([wf("a")]), pos(0, nil, 1), {:run, {:verdict, nil, nil}}, %{
          failed_checks: ["submission"]
        })

      assert outcome.actions == [{:escalate, :run_stopped, [@no_verdict]}]
    end

    test "a test work item's run with no verdict goes on, as any other verdict" do
      facts = %{test: true}

      assert queued(Runner.step(build(), pos(0, nil, 1), {:run, {:verdict, nil, nil}}, facts)) ==
               {"capture-demo", 1, 0, 1}

      assert %{state: :at_gate, actions: []} =
               Runner.step(stage([wf("a")]), pos(0, nil, 1), {:run, {:verdict, nil, nil}}, facts)

      assert %{actions: [{:escalate, :check_failed, _points}]} =
               Runner.step(stage([wf("a")]), pos(0, nil, 1), {:run, {:verdict, nil, nil}}, %{
                 test: true,
                 failed_checks: ["proposal"]
               })
    end

    test "a run of Explore with a result and no verdict goes on; with no result it stops" do
      seq = stage([wf("a")])
      no_verdict = {:run, {:verdict, nil, nil}}

      assert %{state: :at_gate, actions: []} =
               Runner.step(seq, pos(0, nil, 1), no_verdict, %{explore_result: true})

      assert %{actions: [{:escalate, :run_stopped, [@no_verdict]}]} =
               Runner.step(seq, pos(0, nil, 1), no_verdict, %{explore_result: false})
    end

    test "a run of Explore that pushed passed or changes-requested goes on to the checks" do
      seq = stage([wf("a")])
      no_verdict = {:run, {:verdict, nil, nil}}

      assert %{state: :at_gate, actions: []} =
               Runner.step(seq, pos(0, nil, 1), no_verdict, %{explore_verdict: true})

      assert %{actions: [{:escalate, :check_failed, _points}]} =
               Runner.step(seq, pos(0, nil, 1), no_verdict, %{
                 explore_verdict: true,
                 failed_checks: ["proposal"]
               })
    end

    test "in a loop, a run of Explore with a proposal or passed leaves the loop" do
      seq = stage([loop([wf("a"), wf("b")]), wf("c")])
      no_verdict = {:run, {:verdict, nil, nil}}

      # It leaves at the loop's first workflow, as `passed` does, and the loop's round is kept.
      assert %{state: :running, position: %{entry: 1, loop_entry: nil, loop_rounds: %{0 => 1}}} =
               outcome = Runner.step(seq, pos(0, 0, 1), no_verdict, %{explore_passed: true})

      assert queued(outcome) == {"c", 1, nil, 1}

      assert %{state: :at_gate, actions: []} =
               Runner.step(stage([loop([wf("a")])]), pos(0, 0, 3), no_verdict, %{
                 explore_passed: true
               })
    end

    test "in a loop, a run of Explore with no proposal and no passed goes round to the limit" do
      seq = stage([loop([wf("a")])])
      no_verdict = {:run, {:verdict, nil, nil}}

      for facts <- [%{}, %{explore_passed: false}, %{explore_verdict: true}] do
        assert queued(Runner.step(seq, pos(0, 0, 1), no_verdict, facts)) == {"a", 0, 0, 2}

        assert %{actions: [{:escalate, :round_limit, _points}]} =
                 Runner.step(seq, pos(0, 0, 3), no_verdict, Map.merge(facts, @blocking))

        assert %{state: :at_gate} = Runner.step(seq, pos(0, 0, 3), no_verdict, facts)
      end
    end

    test "a test work item's run that gave escalate or stopped still escalates" do
      facts = %{test: true}
      blocked = [again("blocked")]
      lost = [again("lost")]

      assert %{actions: [{:escalate, :escalate, ^blocked}]} =
               Runner.step(build(), pos(0, nil, 1), {:run, {:verdict, :escalate, blocked}}, facts)

      assert %{actions: [{:escalate, :run_stopped, ^lost}]} =
               Runner.step(build(), pos(0, nil, 1), {:run, {:stopped, lost}}, facts)
    end

    test "escalate escalates with the verdict's points" do
      points = [answer("Which page shows the sale?", "q1"), again("The demo has no card.")]
      outcome = Runner.step(build(), pos(0, nil, 1), {:run, {:verdict, :escalate, points}})

      assert %{
               state: :escalated,
               position: %{entry: 0},
               actions: [{:escalate, :escalate, ^points}]
             } =
               outcome

      # A verdict file with no points still escalates, with none.
      outcome = Runner.step(build(), pos(0, nil, 1), {:run, {:verdict, :escalate, nil}})
      assert outcome.actions == [{:escalate, :escalate, []}]
    end

    test "a stopped run escalates run_stopped with the point of its cause" do
      points = [again("The run stopped: it was lost.")]
      outcome = Runner.step(build(), pos(0, nil, 1), {:run, {:stopped, points}})
      assert outcome.actions == [{:escalate, :run_stopped, points}]
    end

    test "the last workflow's end runs the checks, then the gate" do
      seq = stage([wf("a"), wf("b")])

      assert %{state: :at_gate} =
               Runner.step(seq, pos(1, nil, 1), {:run, {:verdict, :passed, nil}})

      outcome =
        Runner.step(seq, pos(1, nil, 1), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["submission"]
        })

      assert %{state: :escalated, position: %{entry: 2}, actions: [{:escalate, :check_failed, _}]} =
               outcome
    end

    test "questions wait for answers, which rerun the same workflow" do
      outcome = Runner.step(build(), pos(0, nil, 1), {:run, {:questions, "Which page?", nil}})
      assert %{state: :waiting_answers, position: %{entry: 0}, actions: []} = outcome
      assert queued(Runner.step(build(), outcome.position, :answered)) == {"implement", 0, nil, 1}
    end

    test "questions with escalate wait for answers and keep the escalation with its points" do
      points = [answer("Which page shows the sale?", "q1")]

      outcome =
        Runner.step(build(), pos(0, nil, 1), {:run, {:questions, "Which page?", points}})

      assert outcome == %{
               state: :waiting_answers,
               position: pos(0, nil, 1),
               actions: [{:escalate, :escalate, points}]
             }

      # Questions with no escalate verdict, or with no points, keep nothing.
      for none <- [nil, []] do
        assert %{state: :waiting_answers, actions: []} =
                 Runner.step(build(), pos(0, nil, 1), {:run, {:questions, "Which page?", none}})
      end
    end
  end

  describe "a workflow that does not judge (judges: false)" do
    @no_verdict_run {:run, {:verdict, nil, nil}}
    @not_judging %{judges: false}

    # Verify: capture-demos, then verify-a-ticket, which records no verdict, then review,
    # which judges.
    defp review_after, do: stage([wf("capture-demos"), wf("verify-a-ticket"), wf("review")])

    test "a judging workflow with no verdict still escalates run_stopped, at any entry" do
      for facts <- [%{}, %{judges: true}], position <- [pos(0, nil, 1), pos(1, nil, 1)] do
        assert Runner.step(review_after(), position, @no_verdict_run, facts) == %{
                 state: :escalated,
                 position: position,
                 actions: [{:escalate, :run_stopped, [@no_verdict]}]
               }
      end
    end

    test "with no verdict it goes on to the next entry" do
      assert queued(Runner.step(review_after(), pos(1, nil, 1), @no_verdict_run, @not_judging)) ==
               {"review", 2, nil, 1}

      # A later entry that is a loop starts at its round 1.
      assert queued(Runner.step(build(), pos(0, nil, 1), @no_verdict_run, @not_judging)) ==
               {"capture-demo", 1, 0, 1}
    end

    test "as the last entry, with no verdict, it escalates run_stopped" do
      position = pos(2, nil, 1)

      for facts <- [@not_judging, %{judges: false, failed_checks: ["submission"]}] do
        assert Runner.step(review_after(), position, @no_verdict_run, facts) == %{
                 state: :escalated,
                 position: position,
                 actions: [{:escalate, :run_stopped, [@no_verdict]}]
               }
      end

      assert %{actions: [{:escalate, :run_stopped, [@no_verdict]}]} =
               Runner.step(stage([wf("a")]), pos(0, nil, 1), @no_verdict_run, @not_judging)
    end

    # A gate none would approve a stage that reaches it with no verdict.
    defp held_later(later), do: stage([wf("a"), later], gate: %{"kind" => "none"})

    test "before a later entry that its condition holds back, it escalates run_stopped" do
      stage = held_later(wf("b", %{"when" => %{"input" => "demo"}}))

      assert Runner.step(stage, pos(0, nil, 1), @no_verdict_run, @not_judging) == %{
               state: :escalated,
               position: pos(0, nil, 1),
               actions: [{:escalate, :run_stopped, [@no_verdict]}]
             }
    end

    test "before a later entry whose condition is met, it goes on to that entry" do
      stage = held_later(wf("b", %{"when" => %{"input" => "demo"}}))
      facts = %{judges: false, counted: ["demo"]}
      outcome = Runner.step(stage, pos(0, nil, 1), @no_verdict_run, facts)

      assert outcome.state == :running
      assert queued(outcome) == {"b", 1, nil, 1}
    end

    test "before a later loop that is passed over, it escalates run_stopped" do
      demo = %{"when" => %{"input" => "demo"}}

      # The loop's condition holds it back, or the condition of every workflow of its body.
      for later <- [
            Map.merge(loop([wf("fix")]), demo),
            loop([wf("fix", demo), wf("check", demo)])
          ] do
        assert Runner.step(held_later(later), pos(0, nil, 1), @no_verdict_run, @not_judging) == %{
                 state: :escalated,
                 position: pos(0, nil, 1),
                 actions: [{:escalate, :run_stopped, [@no_verdict]}]
               }
      end
    end

    test "past a later entry that its condition holds back, it goes on to the next that runs" do
      stage = stage([wf("a"), wf("b", %{"when" => %{"input" => "demo"}}), wf("c")])

      assert %{
               state: :running,
               actions: [
                 {:skip, %{workflow: "b", entry: 1, input: "demo"}},
                 {:queue, %{workflow: "c", entry: 2, loop_entry: nil, round: 1}}
               ]
             } = Runner.step(stage, pos(0, nil, 1), @no_verdict_run, @not_judging)
    end

    test "a later entry with a changed condition is read at that entry's runs" do
      stage = held_later(wf("b", %{"when" => %{"input" => "demo", "changed" => true}}))
      stored = %{"demo" => [%{at: ~U[2026-11-17 10:00:00.000000Z], by: nil}]}
      queued_at = ~U[2026-11-17 11:00:00.000000Z]

      # A run of b at entry 1 passed after demo was stored: demo has not changed for b.
      facts = %{
        judges: false,
        stored: stored,
        passed: [%{entry: 1, loop_entry: nil, workflow: "b", queued_at: queued_at}]
      }

      assert Runner.step(stage, pos(0, nil, 1), @no_verdict_run, facts) == %{
               state: :escalated,
               position: pos(0, nil, 1),
               actions: [{:escalate, :run_stopped, [@no_verdict]}]
             }

      # The run that passed is a's at entry 0: demo has changed for b.
      facts = %{
        facts
        | passed: [%{entry: 0, loop_entry: nil, workflow: "a", queued_at: queued_at}]
      }

      assert queued(Runner.step(stage, pos(0, nil, 1), @no_verdict_run, facts)) ==
               {"b", 1, nil, 1}
    end

    test "before a later workflow the harness does not declare, it escalates run_stopped" do
      # The stage would wait for b (or x), the first later workflow, and a version of demo at
      # the resume would pass the rest over and take the stage to its gate with no verdict.
      # A declared workflow after it does not count.
      unless_demo = %{"unless" => %{"input" => "demo"}}
      none = %{"kind" => "none"}

      for {seq, undeclared} <- [
            {held_later(wf("b", unless_demo)), ["b"]},
            {held_later(loop([wf("b")])), ["b"]},
            {stage([wf("a"), wf("b", unless_demo), wf("c", unless_demo)], gate: none), ["b"]},
            {stage([wf("a"), loop([wf("x", unless_demo), wf("y", unless_demo)])], gate: none),
             ["x"]}
          ] do
        facts = %{judges: false, undeclared: undeclared}

        assert Runner.step(seq, pos(0, nil, 1), @no_verdict_run, facts) == %{
                 state: :escalated,
                 position: pos(0, nil, 1),
                 actions: [{:escalate, :run_stopped, [@no_verdict]}]
               }
      end
    end

    test "in a loop, judges: false and judges: true give the same ring step" do
      for position <- [pos(1, 0, 1), pos(1, 1, 1), pos(1, 1, 3)] do
        assert Runner.step(build(), position, @no_verdict_run, @not_judging) ==
                 Runner.step(build(), position, @no_verdict_run, %{judges: true})
      end

      assert queued(Runner.step(build(), pos(1, 0, 1), @no_verdict_run, @not_judging)) ==
               {"fix-demo-findings", 1, 1, 1}
    end

    test "a first attempt with no verdict goes on to the next entry and passes nothing over" do
      stage = stage([wf("draft-notes", %{"first_attempt" => true}), wf("check-notes"), wf("c")])

      assert %{state: :running, actions: [{:queue, %{workflow: "check-notes", entry: 1}}]} =
               Runner.step(stage, pos(0, nil, 1), @no_verdict_run, @not_judging)
    end

    test "an entry with a return key and no verdict goes on and does not return" do
      key = %{"stage" => "st_6ns22c4pav"}
      stage = stage([wf("implement-changes", %{"return" => key}), wf("review-changes")])
      facts = %{judges: false, earlier: %{"st_6ns22c4pav" => "Build"}, returns: 0}

      assert queued(Runner.step(stage, pos(0, nil, 1), @no_verdict_run, facts)) ==
               {"review-changes", 1, nil, 1}
    end

    test "a recorded verdict, a stopped run and open questions act as for a judging workflow" do
      stopped = [again("The run stopped: it was lost.")]
      blocked = [again("blocked")]

      for result <- [
            {:verdict, :passed, nil},
            {:verdict, :changes_requested, nil},
            {:verdict, :escalate, blocked},
            {:stopped, stopped},
            {:questions, "Which page?", []}
          ] do
        assert Runner.step(review_after(), pos(1, nil, 1), {:run, result}, @not_judging) ==
                 Runner.step(review_after(), pos(1, nil, 1), {:run, result}, %{})
      end

      assert %{actions: [{:escalate, :run_stopped, ^stopped}]} =
               Runner.step(
                 review_after(),
                 pos(1, nil, 1),
                 {:run, {:stopped, stopped}},
                 @not_judging
               )
    end
  end

  describe "a first attempt" do
    defp attempt,
      do: stage([wf("small-change", %{"first_attempt" => true}), wf("plan"), wf("check")])

    defp first_attempt_skip(workflow, entry, loop_entry \\ nil, cause \\ "small-change"),
      do:
        {:skip,
         %{
           workflow: workflow,
           input: nil,
           track: nil,
           negated: false,
           reason: "first_attempt_passed",
           cause_entry: cause,
           entry: entry,
           loop_entry: loop_entry,
           round: 1
         }}

    test "passed ends the sequence: the rest is passed over and the gate follows" do
      assert %{
               state: :at_gate,
               position: %{entry: 3, loop_entry: nil},
               actions: [skip_plan, skip_check]
             } = Runner.step(attempt(), pos(0, nil, 1), {:run, {:verdict, :passed, nil}})

      assert skip_plan == first_attempt_skip("plan", 1)
      assert skip_check == first_attempt_skip("check", 2)
    end

    test "passed writes a skip for each workflow of a later loop, and names the entry by its name" do
      stage =
        stage([
          wf("small-change", %{"first_attempt" => true, "name" => "Quick fix"}),
          loop([wf("review"), wf("fix")])
        ])

      assert %{state: :at_gate, actions: skips} =
               Runner.step(stage, pos(0, nil, 1), {:run, {:verdict, :passed, nil}})

      assert skips == [
               first_attempt_skip("review", 1, 0, "Quick fix"),
               first_attempt_skip("fix", 1, 1, "Quick fix")
             ]
    end

    test "no skip for an entry before the first attempt, or when it does not pass" do
      stage = stage([wf("a"), wf("b", %{"first_attempt" => true}), wf("c")])

      assert %{actions: [{:skip, %{workflow: "c", entry: 2}}]} =
               Runner.step(stage, pos(1, nil, 1), {:run, {:verdict, :passed, nil}})

      assert %{actions: [{:queue, %{workflow: "c"}}]} =
               Runner.step(stage, pos(1, nil, 1), {:run, {:verdict, :changes_requested, nil}})
    end

    test "passed goes to a gate none's approval and advance" do
      stage = %{attempt() | "gate" => %{"kind" => "none"}}

      assert %{state: :done, actions: [{:skip, _}, {:skip, _}, :approve, :advance]} =
               Runner.step(stage, pos(0, nil, 1), {:run, {:verdict, :passed, nil}})
    end

    test "passed runs the Exists checks before the gate" do
      assert %{
               state: :escalated,
               actions: [{:skip, _}, {:skip, _}, {:escalate, :check_failed, _}]
             } =
               Runner.step(attempt(), pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{
                 failed_checks: ["submission"]
               })
    end

    test "a failed check after a passed first attempt escalates check_failed, with no loop restart" do
      stage =
        stage([
          wf("small-change", %{"first_attempt" => true}),
          loop([wf("review"), wf("fix")])
        ])
        |> Map.put("outputs", [%{"type" => "submission", "required" => true}])

      outcome =
        Runner.step(stage, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["submission"]
        })

      assert %{state: :escalated, position: %{entry: 2, loop_entry: nil}} = outcome

      assert [
               {:skip, %{workflow: "review"}},
               {:skip, %{workflow: "fix"}},
               {:escalate, :check_failed, [_point]}
             ] = outcome.actions

      refute Enum.any?(outcome.actions, &match?({:queue, _}, &1))
      refute Enum.any?(outcome.actions, &match?({:checks_failed, _, _}, &1))
    end

    test "changes-requested goes on with the sequence" do
      assert queued(
               Runner.step(attempt(), pos(0, nil, 1), {:run, {:verdict, :changes_requested, nil}})
             ) ==
               {"plan", 1, nil, 1}
    end

    test "escalate escalates and a run with no verdict escalates run_stopped" do
      assert %{actions: [{:escalate, :escalate, _points}]} =
               Runner.step(attempt(), pos(0, nil, 1), {:run, {:verdict, :escalate, nil}})

      assert %{actions: [{:escalate, :run_stopped, _points}]} =
               Runner.step(attempt(), pos(0, nil, 1), {:run, {:verdict, nil, nil}})
    end

    test "an entry after a first attempt that passed is not a first attempt" do
      stage = stage([wf("a"), wf("b", %{"first_attempt" => true}), wf("c")])

      assert queued(Runner.step(stage, pos(0, nil, 1), {:run, {:verdict, :passed, nil}})) ==
               {"b", 1, nil, 1}

      assert %{state: :at_gate} =
               Runner.step(stage, pos(1, nil, 1), {:run, {:verdict, :passed, nil}})
    end

    test "first_attempt: false, or none, goes on" do
      stage = stage([wf("a", %{"first_attempt" => false}), wf("b")])

      assert queued(Runner.step(stage, pos(0, nil, 1), {:run, {:verdict, :passed, nil}})) ==
               {"b", 1, nil, 1}
    end
  end

  describe "whether the sequence goes on to a later entry after passed" do
    test "an entry before another goes on, and the last does not" do
      stage = stage([wf("a"), wf("b")])
      assert Runner.goes_on_after_passed?(stage, pos(0, nil, 1), %{})
      refute Runner.goes_on_after_passed?(stage, pos(1, nil, 1), %{})
    end

    test "no entry of the last loop goes on, as passed leaves the loop" do
      stage = stage([loop([wf("a"), wf("b")]), loop([wf("c"), wf("d")])])
      assert Runner.goes_on_after_passed?(stage, pos(0, 0, 1), %{})
      assert Runner.goes_on_after_passed?(stage, pos(0, 1, 1), %{})
      refute Runner.goes_on_after_passed?(stage, pos(1, 0, 1), %{})
      refute Runner.goes_on_after_passed?(stage, pos(1, 1, 1), %{})
    end

    test "a later loop that its condition holds back does not count" do
      small = Map.put(loop([wf("c")]), "when", %{"track" => "small"})
      stage = stage([loop([wf("a"), wf("b")]), small])
      refute Runner.goes_on_after_passed?(stage, pos(0, 0, 1), %{track: "standard"})
      assert Runner.goes_on_after_passed?(stage, pos(0, 0, 1), %{track: "small"})
    end

    test "a first attempt does not go on" do
      refute Runner.goes_on_after_passed?(attempt(), pos(0, nil, 1), %{})
      assert Runner.goes_on_after_passed?(attempt(), pos(1, nil, 1), %{})
    end
  end

  describe "a stage with an open blocking finding" do
    @none %{"kind" => "none"}
    @passed {:run, {:verdict, :passed, nil}}

    @changes {:run, {:verdict, :changes_requested, nil}}

    test "escalates at the sequence's end as a loop of one round, a gate none too" do
      for gate <- [@none, @person] do
        seq = stage([wf("a")], gate: gate)

        assert %{
                 state: :escalated,
                 position: %{entry: 1},
                 actions: [{:escalate, :round_limit, [point]}]
               } = Runner.step(seq, pos(0, nil, 1), @changes, @blocking)

        assert point ==
                 limit(
                   "The agent used 1 of 1 review round, and 1 blocking finding is still open."
                 )
      end

      assert %{state: :done, actions: [:approve, :advance]} =
               Runner.step(stage([wf("a")], gate: @none), pos(0, nil, 1), @passed, %{
                 open_blocking: []
               })
    end

    test "its stop at the sequence's end is resolved as a stop at the end with no loop" do
      for gate <- [@none, @person] do
        seq = stage([wf("a")], gate: gate)
        at_end = pos(1, nil, 1)

        # Another round runs the sequence from its start.
        assert queued(Runner.step(seq, at_end, {:another_round, :round_limit}, @blocking)) ==
                 {"a", 0, nil, 1}

        # An accept accepts the open findings first (`Apiary.Stages`), then goes to the gate.
        accepted = Runner.step(seq, at_end, {:accept, :round_limit}, %{open_blocking: []})

        if gate == @none,
          do: assert(%{state: :done, actions: [:approve, :advance]} = accepted),
          else: assert(%{state: :at_gate, actions: []} = accepted)
      end
    end
  end

  describe "a run's end in a loop" do
    test "passed from any workflow leaves the loop at once" do
      assert %{state: :at_gate} =
               Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :passed, nil}})

      assert %{state: :at_gate} =
               Runner.step(build(), pos(1, 1, 2), {:run, {:verdict, :passed, nil}})
    end

    test "passed leaves the loop for the next entry" do
      seq = stage([loop([wf("a")]), wf("b")])

      assert queued(Runner.step(seq, pos(0, 0, 2), {:run, {:verdict, :passed, nil}})) ==
               {"b", 1, nil, 2}
    end

    test "changes-requested runs the next workflow of the ring" do
      outcome = Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :changes_requested, nil}})
      assert queued(outcome) == {"fix-demo-findings", 1, 1, 1}
    end

    test "changes-requested with run_again points steps as changes-requested without them" do
      with_points = {:run, {:verdict, :changes_requested, [again("The demo has no card.")]}}
      without = {:run, {:verdict, :changes_requested, nil}}

      for {seq, position} <- [
            {build(), pos(1, 0, 1)},
            {explore(), pos(0, 0, 1)},
            {build(), pos(0, nil, 1)}
          ] do
        assert Runner.step(seq, position, with_points) == Runner.step(seq, position, without)
      end

      # At the round limit with no open blocking finding, both leave the loop.
      limit_with = Runner.step(build(), pos(1, 1, 3), with_points)
      limit_without = Runner.step(build(), pos(1, 1, 3), without)
      assert Map.delete(limit_with, :actions) == Map.delete(limit_without, :actions)
    end

    test "after the last workflow the ring starts the next round from the first" do
      outcome = Runner.step(build(), pos(1, 1, 1), {:run, {:verdict, nil, nil}})
      assert queued(outcome) == {"capture-demo", 1, 0, 2}
    end

    test "a loop of one workflow reruns it as the next round" do
      outcome = Runner.step(explore(), pos(0, 0, 1), {:run, {:verdict, :changes_requested, nil}})
      assert queued(outcome) == {"explore-a-ticket", 0, 0, 2}
    end

    test "at the round limit the stage escalates with a point that says so" do
      outcome =
        Runner.step(build(), pos(1, 1, 3), {:run, {:verdict, :changes_requested, nil}}, @blocking)

      assert outcome.state == :escalated

      assert outcome.actions == [
               {:escalate, :round_limit,
                [
                  limit(
                    "The agent used 3 of 3 review rounds, and 1 blocking finding is still open."
                  )
                ]}
             ]

      assert outcome.position == pos(1, 1, 3)

      outcome = Runner.step(explore(), pos(0, 0, 3), {:run, {:verdict, nil, nil}}, @blocking)

      assert [{:escalate, :round_limit, [_point]}] = outcome.actions
    end

    test "at the round limit with no open blocking finding the loop is left as passed leaves it" do
      points = [again("The demo has no card.")]

      for verdict <- [{:verdict, :changes_requested, nil}, {:verdict, :changes_requested, points}] do
        assert %{state: :at_gate, actions: []} =
                 Runner.step(build(), pos(1, 1, 3), {:run, verdict})

        seq = stage([loop([wf("a")]), wf("b")])

        assert queued(Runner.step(seq, pos(0, 0, 3), {:run, verdict}, %{open_blocking: []})) ==
                 {"b", 1, nil, 3}
      end
    end

    test "at the round limit a failed required check still escalates, with no open finding" do
      outcome =
        Runner.step(build(), pos(1, 1, 3), {:run, {:verdict, :changes_requested, nil}}, %{
          failed_checks: ["demo-video"]
        })

      assert outcome.actions == [
               {:escalate, :round_limit,
                [again("The agent used 3 of 3 review rounds."), stored_no("demo-video")]}
             ]
    end

    test "a loop of one round escalates at once" do
      seq = stage([loop([wf("a")], 1)])

      outcome = Runner.step(seq, pos(0, 0, 1), {:run, {:verdict, nil, nil}}, @blocking)
      assert outcome.state == :escalated

      assert outcome.actions == [
               {:escalate, :round_limit,
                [
                  limit(
                    "The agent used 1 of 1 review round, and 1 blocking finding is still open."
                  )
                ]}
             ]
    end

    test "questions wait; the answers run the same workflow as the next round" do
      outcome = Runner.step(explore(), pos(0, 0, 1), {:run, {:questions, "Which page?", nil}})
      assert outcome.state == :waiting_answers

      assert queued(Runner.step(explore(), outcome.position, :answered)) ==
               {"explore-a-ticket", 0, 0, 2}
    end

    test "questions in the loop's last round wait for answers too" do
      outcome = Runner.step(explore(), pos(0, 0, 3), {:run, {:questions, "Which page?", nil}})
      assert %{state: :waiting_answers, actions: []} = outcome
    end

    test "answers to questions of the last round run round 4 of 3, whose point has no limit" do
      outcome = Runner.step(explore(), pos(0, 0, 3), {:run, {:questions, "Which page?", nil}})
      outcome = Runner.step(explore(), outcome.position, :answered)
      assert queued(outcome) == {"explore-a-ticket", 0, 0, 4}

      outcome = Runner.step(explore(), outcome.position, {:run, {:verdict, nil, nil}}, @blocking)

      assert outcome.actions == [
               {:escalate, :round_limit,
                [limit("The agent used 4 review rounds, and 1 blocking finding is still open.")]}
             ]
    end

    test "escalate and a stopped run escalate inside a loop too" do
      points = [again("The demo has no card.")]

      assert [{:escalate, :escalate, ^points}] =
               Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :escalate, points}}).actions

      assert [{:escalate, :run_stopped, ^points}] =
               Runner.step(build(), pos(1, 1, 2), {:run, {:stopped, points}}).actions
    end
  end

  describe "the checks at the sequence's end" do
    test "a failure starts another round of the last loop, with the failed checks as gaps" do
      outcome =
        Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["demo-video"]
        })

      assert [{:checks_failed, 2, "Build wrote no demo video."} | queue] =
               outcome.actions

      assert queued(%{outcome | actions: queue}) == {"capture-demo", 1, 0, 2}
    end

    test "a failure that starts a round waiting for its workflow still keeps the gaps" do
      outcome =
        Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["demo-video"],
          undeclared: ["capture-demo"]
        })

      assert %{state: :waiting_workflow, position: %{round: 2}} = outcome
      assert [{:checks_failed, 2, "Build wrote no demo video."}] = outcome.actions
    end

    test "a failure at the round limit escalates round_limit at the end" do
      outcome =
        Runner.step(build(), pos(1, 0, 3), {:run, {:verdict, :passed, nil}}, %{
          failed_checks: ["demo-video", "submission"]
        })

      assert outcome.state == :escalated
      assert outcome.position.entry == 2

      # The point of the rounds that ran, then one for each failed check.
      assert outcome.actions == [
               {:escalate, :round_limit,
                [
                  again("The agent used 3 of 3 review rounds."),
                  stored_no("demo-video"),
                  stored_no("submission")
                ]}
             ]
    end

    test "a failure with the loop not last reruns the last loop" do
      seq = stage([loop([wf("a")]), wf("b")])

      outcome =
        Runner.step(seq, pos(1, nil, 1), {:run, {:verdict, :passed, nil}}, %{failed_checks: ["x"]})

      assert [{:checks_failed, 2, _gaps} | queue] = outcome.actions
      assert queued(%{outcome | actions: queue}) == {"a", 0, 0, 2}
    end

    test "passing checks go to a person gate, or record the approval and pass on with gate none" do
      assert %{state: :at_gate} =
               Runner.step(build(), pos(1, 0, 1), {:run, {:verdict, :passed, nil}})

      seq = stage([wf("a")], gate: %{"kind" => "none"})

      assert %{state: :done, actions: [:approve, :advance]} =
               Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}})
    end
  end

  describe "request changes" do
    test "runs again from the first loop, round 1" do
      assert queued(Runner.step(build(), pos(2, nil, 3), :request_changes)) ==
               {"capture-demo", 1, 0, 1}

      assert queued(Runner.step(explore(), pos(1, nil, 2), :request_changes)) ==
               {"explore-a-ticket", 0, 0, 1}
    end

    test "runs from the start with no loop" do
      seq = stage([wf("a"), wf("b")])
      assert queued(Runner.step(seq, pos(2, nil, 1), :request_changes)) == {"a", 0, nil, 1}
    end

    test "a stage with no workflow goes back to its gate" do
      assert %{state: :at_gate} = Runner.step(stage([]), pos(0, nil, 1), :request_changes)
    end
  end

  describe "the return to an earlier stage (choice 10)" do
    @build_id "st_6ns22c4pav"
    @earlier %{"st_r79kph11eg" => "Explore", @build_id => "Build"}

    # Verify: capture-demos, then verify-a-ticket, which returns to Build, at most `limit`.
    defp verify(key \\ %{"stage" => @build_id}) do
      %{
        stage([wf("capture-demos"), wf("verify-a-ticket", %{"return" => key})])
        | "name" => "Verify"
      }
    end

    defp changes(points \\ nil), do: {:run, {:verdict, :changes_requested, points}}

    test "changes-requested returns to the key's stage, while the returns are under the limit" do
      for returns <- [0, 1] do
        assert Runner.step(verify(), pos(1, nil, 1), changes(), %{
                 earlier: @earlier,
                 returns: returns
               }) == %{state: :done, position: pos(1, nil, 1), actions: [{:return, @build_id}]}
      end
    end

    test "at the limit escalates return_limit: the action, the count, then the findings" do
      findings = [again("Criterion 2 is not met: the export has no PDF option.")]

      assert %{state: :escalated, actions: [{:escalate, :return_limit, points}]} =
               Runner.step(verify(), pos(1, nil, 1), changes(findings), %{
                 earlier: @earlier,
                 returns: 2
               })

      assert points == [
               %{
                 "text" => "Went back 2 times, the limit.",
                 "action" => "run_again",
                 "return_stage" => "Build"
               }
               | findings
             ]
    end

    test "at the limit the stage's open findings take the place of the verdict's points" do
      open = for i <- 1..25, do: %{severity: "blocking", text: "Point #{i}."}

      assert %{actions: [{:escalate, :return_limit, [_action | points]}]} =
               Runner.step(verify(), pos(1, nil, 1), changes([again("Of the verdict.")]), %{
                 earlier: @earlier,
                 returns: 2,
                 open_findings: open
               })

      assert points ==
               for(f <- Enum.take(open, 20), do: Map.put(again(f.text), "severity", "blocking"))
    end

    test "the limit is the key's setting" do
      key = %{"stage" => @build_id, "limit" => 1}
      facts = %{earlier: @earlier, returns: 1}

      assert %{actions: [{:escalate, :return_limit, [point]}]} =
               Runner.step(verify(key), pos(1, nil, 1), changes(), facts)

      assert point["text"] == "Went back 1 time, the limit."

      assert %{actions: [{:return, @build_id}]} =
               Runner.step(verify(%{key | "limit" => 3}), pos(1, nil, 1), changes(), facts)
    end

    test "past the limit, as after a version lowered it, the point has the returns alone" do
      key = %{"stage" => @build_id, "limit" => 1}

      assert %{actions: [{:escalate, :return_limit, [point]}]} =
               Runner.step(verify(key), pos(1, nil, 1), changes(), %{
                 earlier: @earlier,
                 returns: 3
               })

      assert point["text"] == "Went back 3 times."
    end

    test "passed and no verdict go on as on an entry with no key" do
      facts = %{earlier: @earlier, returns: 0}

      assert %{state: :at_gate} =
               Runner.step(verify(), pos(1, nil, 1), {:run, {:verdict, :passed, nil}}, facts)

      assert %{actions: [{:escalate, :run_stopped, _points}]} =
               Runner.step(verify(), pos(1, nil, 1), {:run, {:verdict, nil, nil}}, facts)
    end

    test "a key to a stage that is not earlier goes on as with no key" do
      assert %{state: :at_gate} =
               Runner.step(verify(), pos(1, nil, 1), changes(), %{earlier: %{}, returns: 0})
    end

    test "Request changes at the gate returns to the key's stage, whatever the count" do
      for returns <- [0, 2, 5] do
        assert %{state: :done, actions: [{:return, @build_id}]} =
                 Runner.step(verify(), pos(2, nil, 1), :request_changes, %{
                   earlier: @earlier,
                   returns: returns
                 })
      end
    end

    test "an entry before the key's entry still runs on and does not return" do
      assert queued(
               Runner.step(verify(), pos(0, nil, 1), changes(), %{earlier: @earlier, returns: 0})
             ) == {"verify-a-ticket", 1, nil, 1}
    end

    test "a key to the entry's stage returns to that stage, and at the limit names it" do
      # Build: plan-the-build, then write-acceptance-checks, which returns to Build.
      own = %{"stage" => "st_0000000000"}
      build = stage([wf("plan-the-build"), wf("write-acceptance-checks", %{"return" => own})])

      assert Runner.step(build, pos(1, nil, 1), changes(), %{earlier: @earlier, returns: 0}) ==
               %{state: :done, position: pos(1, nil, 1), actions: [{:return, "st_0000000000"}]}

      assert %{actions: [{:escalate, :return_limit, [point]}]} =
               Runner.step(build, pos(1, nil, 1), changes(), %{earlier: %{}, returns: 4})

      assert point["return_stage"] == "Build"

      # Request changes at the gate runs the stage again: the key is to no earlier stage.
      assert Runner.gate_return(build, %{earlier: @earlier}) == nil

      assert queued(Runner.step(build, pos(2, nil, 1), :request_changes, %{earlier: @earlier})) ==
               {"plan-the-build", 0, nil, 1}

      # An earlier key after it is the one Request changes reads.
      build = %{
        build
        | "sequence" => build["sequence"] ++ [wf("c", %{"return" => %{"stage" => @build_id}})]
      }

      assert Runner.gate_return(build, %{earlier: @earlier}) == @build_id
    end
  end

  describe "a go-back from a loop" do
    @stage_id "st_0000000000"
    @to_stage %{"return" => %{"stage" => @stage_id}}

    # Build: triage-review, then a loop of plan-the-build, write-acceptance-checks and
    # review-changes. `keyed` is the body entries with a return key, each with its key.
    defp ring_stage(keyed) do
      body =
        for {name, j} <-
              Enum.with_index(~w(plan-the-build write-acceptance-checks review-changes)),
            do: wf(name, if(key = keyed[j], do: %{"return" => key}, else: %{}))

      stage([wf("triage-review"), loop(body)])
    end

    defp back(text, extra \\ %{}),
      do: Map.merge(%{"text" => text, "action" => "go_back"}, extra)

    defp went_back(count),
      do: %{
        "text" => "Went back #{count} times, the limit.",
        "action" => "run_again",
        "return_stage" => "Build"
      }

    test "under the limit returns to the stage, from any body entry in any round" do
      key = %{"stage" => @stage_id}
      seq = ring_stage(%{0 => key, 1 => key, 2 => key})
      points = [again("A test fails."), back("Criterion 2 cannot be met as worded.")]

      for j <- 0..2, round <- 1..3, returns <- [0, 1] do
        assert Runner.step(seq, pos(1, j, round), changes(points), %{returns: returns}) ==
                 %{state: :done, position: pos(1, j, round), actions: [{:return, @stage_id}]}
      end
    end

    test "a changes-requested with no go_back point goes round as on an entry with no key" do
      keyed = ring_stage(%{0 => %{"stage" => @stage_id}, 2 => %{"stage" => @stage_id}})
      plain = ring_stage(%{})

      for points <- [nil, [again("A test fails.")]],
          {j, round} <- [{0, 1}, {2, 1}, {2, 3}],
          facts <- [%{returns: 0}, %{returns: 2}] do
        assert Runner.step(keyed, pos(1, j, round), changes(points), facts) ==
                 Runner.step(plain, pos(1, j, round), changes(points), facts)
      end

      assert queued(Runner.step(keyed, pos(1, 0, 1), changes([again("A test fails.")]))) ==
               {"write-acceptance-checks", 1, 1, 1}

      assert queued(Runner.step(keyed, pos(1, 2, 1), changes())) == {"plan-the-build", 1, 0, 2}
    end

    test "a go_back point on an entry with no key goes round" do
      seq = ring_stage(%{2 => %{"stage" => @stage_id}})
      points = [back("Criterion 2 cannot be met as worded.")]

      assert queued(Runner.step(seq, pos(1, 0, 1), changes(points), %{returns: 0})) ==
               {"write-acceptance-checks", 1, 1, 1}

      assert queued(Runner.step(ring_stage(%{}), pos(1, 2, 1), changes(points), %{returns: 0})) ==
               {"plan-the-build", 1, 0, 2}
    end

    test "passed, escalate and no verdict act as on an entry with no key" do
      keyed = ring_stage(%{1 => %{"stage" => @stage_id}})
      plain = ring_stage(%{})
      points = [again("A person must decide.")]

      for result <- [
            {:verdict, :passed, nil},
            {:verdict, :escalate, points},
            {:verdict, nil, nil}
          ] do
        assert Runner.step(keyed, pos(1, 1, 2), {:run, result}, %{returns: 0}) ==
                 Runner.step(plain, pos(1, 1, 2), {:run, result}, %{returns: 0})
      end
    end

    test "a key in a loop to another stage is not read" do
      seq = ring_stage(%{1 => %{"stage" => @build_id}})
      facts = %{earlier: @earlier, returns: 0}

      assert queued(Runner.step(seq, pos(1, 1, 1), changes([back("Plan again.")]), facts)) ==
               {"review-changes", 1, 2, 1}

      assert Runner.return_key(seq, pos(1, 1, 1), facts) == nil
    end

    test "at the limit escalates return_limit: the count, then the run's points" do
      seq = ring_stage(%{1 => %{"stage" => @stage_id}})

      points = [
        again("A test fails."),
        back("Plan again.", %{"fix" => "Word criterion 2 again."})
      ]

      assert Runner.step(seq, pos(1, 1, 2), changes(points), %{returns: 2}) == %{
               state: :escalated,
               position: pos(1, 1, 2),
               actions: [{:escalate, :return_limit, [went_back(2) | points]}]
             }
    end

    test "at the limit with open findings: the count, the go_back points, then the findings" do
      seq = ring_stage(%{1 => %{"stage" => @stage_id}})
      asked = back("Plan again.", %{"fix" => "Word criterion 2 again."})

      assert %{actions: [{:escalate, :return_limit, points}]} =
               Runner.step(seq, pos(1, 1, 1), changes([again("A test fails."), asked]), %{
                 returns: 2,
                 open_findings: [
                   %{severity: "blocking", text: "The total is wrong."},
                   %{severity: "blocking", text: "No PDF option."}
                 ]
               })

      assert points == [
               went_back(2),
               asked,
               Map.put(again("The total is wrong."), "severity", "blocking"),
               Map.put(again("No PDF option."), "severity", "blocking")
             ]
    end

    test "the limit is the key's, 2 by default" do
      one = ring_stage(%{2 => %{"stage" => @stage_id, "limit" => 1}})
      three = ring_stage(%{2 => %{"stage" => @stage_id, "limit" => 3}})
      points = [back("Plan again.")]

      assert %{actions: [{:escalate, :return_limit, [point | ^points]}]} =
               Runner.step(one, pos(1, 2, 1), changes(points), %{returns: 1})

      assert point["text"] == "Went back 1 time, the limit."

      assert %{actions: [{:return, @stage_id}]} =
               Runner.step(three, pos(1, 2, 1), changes(points), %{returns: 2})

      assert %{actions: [{:escalate, :return_limit, _points}]} =
               Runner.step(three, pos(1, 2, 1), changes(points), %{returns: 3})
    end

    test "at the round limit a go_back point counts and reads as a run_again point" do
      # review-changes has no key, so its go_back point counts as run_again.
      seq = ring_stage(%{1 => %{"stage" => @stage_id}})
      asked = back("Plan again.", %{"fix" => "Word criterion 2 again."})
      as_again = %{asked | "action" => "run_again"}

      for first <- [again("A test fails."), back("A test fails.")], facts <- [@blocking, %{}] do
        outcome = Runner.step(seq, pos(1, 2, 3), changes([first, asked]), facts)

        if facts == @blocking,
          do: assert(%{state: :escalated, actions: [{:escalate, :round_limit, [_]}]} = outcome),
          else: assert(%{state: :at_gate} = outcome)

        assert outcome ==
                 Runner.step(
                   seq,
                   pos(1, 2, 3),
                   changes([again("A test fails."), as_again]),
                   facts
                 )
      end
    end

    test "at the round limit with open findings the verdict's go_back points are not listed" do
      seq = ring_stage(%{})
      points = [again("Of the verdict."), back("Plan again.")]

      assert %{actions: [{:escalate, :round_limit, [point]}]} =
               Runner.step(seq, pos(1, 2, 3), changes(points), @blocking)

      assert point ==
               limit("The agent used 3 of 3 review rounds, and 1 blocking finding is still open.")
    end

    test "a keyed entry's changes-requested with no go_back point reaches the round limit" do
      seq = ring_stage(%{2 => %{"stage" => @stage_id}})

      assert Runner.step(seq, pos(1, 2, 3), changes(), Map.put(@blocking, :returns, 0)).actions ==
               [
                 {:escalate, :round_limit,
                  [
                    limit(
                      "The agent used 3 of 3 review rounds, and 1 blocking finding is still open."
                    )
                  ]}
               ]
    end

    test "outside a loop an entry with the key returns whatever the points' actions" do
      build = stage([wf("plan-the-build"), wf("check", @to_stage), loop([wf("review")])])

      for points <- [nil, [again("A test fails.")], [back("Plan again.")]] do
        assert Runner.step(build, pos(1, nil, 1), changes(points), %{returns: 0}) ==
                 %{state: :done, position: pos(1, nil, 1), actions: [{:return, @stage_id}]}
      end

      # At the limit the verdict's points follow the count as they are, and the stage's
      # open findings take their place, as before.
      points = [back("Plan again."), again("A test fails.")]

      assert %{actions: [{:escalate, :return_limit, [_count | ^points]}]} =
               Runner.step(build, pos(1, nil, 1), changes(points), %{returns: 2})

      assert %{actions: [{:escalate, :return_limit, [_count, finding]}]} =
               Runner.step(build, pos(1, nil, 1), changes(points), %{
                 returns: 2,
                 open_findings: [%{severity: "blocking", text: "The total is wrong."}]
               })

      assert finding == Map.put(again("The total is wrong."), "severity", "blocking")
    end
  end

  describe "resolving an escalation" do
    test "accept counts the loop as passed and goes on" do
      seq = stage([loop([wf("a")]), wf("b")])
      assert queued(Runner.step(seq, pos(0, 0, 3), {:accept, :round_limit})) == {"b", 1, nil, 3}
      assert %{state: :at_gate} = Runner.step(build(), pos(1, 1, 3), {:accept, :round_limit})

      # After the last loop, the gate opens without the checks; a failed one stays shown.
      assert %{state: :at_gate, actions: []} =
               Runner.step(build(), pos(1, 1, 3), {:accept, :round_limit}, %{
                 failed_checks: ["demo"]
               })
    end

    test "accept at the end goes to the gate without the checks" do
      outcome =
        Runner.step(build(), pos(2, nil, 3), {:accept, :round_limit}, %{failed_checks: ["x"]})

      assert %{state: :at_gate, actions: []} = outcome

      outcome = Runner.step(stage([wf("a")]), pos(1, nil, 1), {:accept, :check_failed})
      assert outcome.state == :at_gate
    end

    test "accept of a stopped run outside a loop goes on to the next workflow" do
      assert queued(Runner.step(build(), pos(0, nil, 1), {:accept, :run_stopped})) ==
               {"capture-demo", 1, 0, 1}
    end

    test "accept of a stopped run at the last entry goes to the gate, with no checks" do
      assert %{state: :at_gate, position: %{entry: 1}} =
               Runner.step(stage([wf("a")]), pos(0, nil, 1), {:accept, :run_stopped}, %{
                 failed_checks: ["submission"]
               })
    end

    test "accept of a stopped run at the last entry approves a gate none and passes on, with no checks" do
      assert %{state: :done, actions: [:approve, :advance]} =
               Runner.step(
                 stage([wf("a")], gate: %{"kind" => "none"}),
                 pos(0, nil, 1),
                 {:accept, :run_stopped},
                 %{failed_checks: ["submission"]}
               )
    end

    test "another round reruns a stopped run's workflow at round 1" do
      assert queued(Runner.step(build(), pos(1, 1, 2), {:another_round, :run_stopped})) ==
               {"fix-demo-findings", 1, 1, 1}
    end

    test "another round after a stopped run in a shared stage's loop starts the loop's first workflow" do
      shared = Map.put(build(), "shared_run", true)

      assert queued(
               Runner.step(shared, pos(1, 1, 2), {:another_round, :run_stopped}, %{
                 shared_run: true
               })
             ) == {"capture-demo", 1, 0, 1}
    end

    test "another round after a stopped run that ran alone in a shared stage reruns its workflow" do
      # The stage's newest run ran alone, not as a session of the stage's one run.
      shared =
        stage([loop([wf("critique"), wf("explore-a-ticket")])]) |> Map.put("shared_run", true)

      assert queued(
               Runner.step(shared, pos(0, 1, 2), {:another_round, :run_stopped}, %{
                 shared_run: false
               })
             ) == {"explore-a-ticket", 0, 1, 1}
    end

    test "another round in a shared stage with unhandled feedback starts its first entry" do
      shared =
        stage([
          wf("triage-review", %{"when" => %{"feedback" => "new"}}),
          loop([wf("capture-demo"), wf("fix-demo-findings")])
        ])
        |> Map.put("shared_run", true)

      facts = %{feedback: true, feedback_noted: true, shared_run: true}

      assert queued(Runner.step(shared, pos(1, 1, 2), {:another_round, :run_stopped}, facts)) ==
               {"triage-review", 0, nil, 1}
    end

    test "another round after a stopped run outside a shared stage's loop reruns its workflow" do
      shared = Map.put(build(), "shared_run", true)

      assert queued(
               Runner.step(shared, pos(0, nil, 1), {:another_round, :run_stopped}, %{
                 shared_run: true
               })
             ) == {"implement", 0, nil, 1}
    end

    # `check-draft` has access `read` beside `write-draft`: it only runs after it in one run.
    defp draft do
      [
        wf("collect-sources"),
        wf("write-draft"),
        wf("check-draft", %{"access" => "read"})
      ]
      |> stage()
      |> Map.put("shared_run", true)
    end

    @levels %{
      "collect-sources" => :write_no_push,
      "write-draft" => :write_no_push,
      "check-draft" => :read
    }

    test "a new run of a shared stage starts at the nearest earlier entry that can start one" do
      shared = draft()

      for event <- [
            {:another_round, :run_stopped},
            {:another_round, :escalate},
            :answered,
            :resume
          ] do
        assert queued(Runner.step(shared, pos(2, nil, 1), event, %{levels: @levels})) ==
                 {"write-draft", 1, nil, 1}

        # An entry that can start a run starts again itself.
        assert queued(Runner.step(shared, pos(1, nil, 1), event, %{levels: @levels})) ==
                 {"write-draft", 1, nil, 1}

        # A stage that is not shared starts the entry it is at.
        apart = Map.delete(shared, "shared_run")

        assert queued(Runner.step(apart, pos(2, nil, 1), event, %{levels: @levels})) ==
                 {"check-draft", 2, nil, 1}
      end
    end

    test "the level the harness declares counts where the entry sets none" do
      shared = stage([wf("write-draft"), wf("check-draft")]) |> Map.put("shared_run", true)
      step = &Runner.step(shared, pos(1, nil, 1), {:another_round, :run_stopped}, %{levels: &1})

      assert queued(step.(@levels)) == {"write-draft", 0, nil, 1}

      # Every entry reads: each can start a run.
      assert queued(step.(%{"write-draft" => :read, "check-draft" => :read})) ==
               {"check-draft", 1, nil, 1}
    end

    test "an accept joins a run only where the entry it starts runs after another in one run" do
      joins? = &Runner.accept_joins?(&1, pos(&2, nil, 1), &3)
      facts = %{levels: @levels}

      refute joins?.(draft(), 0, facts)
      assert joins?.(draft(), 1, facts)
      # From the last entry the accept goes to the gate.
      refute joins?.(draft(), 2, facts)
      refute joins?.(Map.delete(draft(), "shared_run"), 1, facts)

      # The stage would wait for the entry's workflow.
      assert joins?.(draft(), 1, Map.put(facts, :undeclared, ["check-draft"]))
    end

    test "an entry that a condition holds back is no start of a new run" do
      shared =
        [
          wf("collect-sources"),
          wf("write-draft", %{"unless" => %{"track" => "short"}}),
          wf("check-draft")
        ]
        |> stage()
        |> Map.put("shared_run", true)

      facts = %{levels: @levels, track: "short"}

      assert queued(Runner.step(shared, pos(2, nil, 1), {:another_round, :run_stopped}, facts)) ==
               {"collect-sources", 0, nil, 1}
    end

    test "another round after a failed check of a shared stage with no loop starts its sequence" do
      facts = %{levels: @levels, failed_checks: ["draft"]}

      assert queued(Runner.step(draft(), pos(3, nil, 1), {:another_round, :check_failed}, facts)) ==
               {"collect-sources", 0, nil, 1}
    end

    test "answers in a shared loop start the next round at the entry before the one that asked" do
      shared =
        stage([wf("collect-sources"), loop([wf("write-draft"), wf("check-draft")])])
        |> Map.put("shared_run", true)

      assert queued(Runner.step(shared, pos(1, 1, 1), :answered, %{levels: @levels})) ==
               {"write-draft", 1, 0, 2}
    end

    test "a review after a shared loop starts that loop again, at round 1" do
      shared =
        stage([loop([wf("write-draft"), wf("check-draft")]), wf("check-draft")])
        |> Map.put("shared_run", true)

      facts = %{levels: @levels}

      assert queued(Runner.step(shared, pos(1, nil, 2), {:another_round, :run_stopped}, facts)) ==
               {"write-draft", 0, 0, 1}
    end

    test "the end of a session starts the next entry, whatever its access" do
      result = {:run, {:verdict, :passed, nil}}

      assert queued(Runner.step(draft(), pos(1, nil, 1), result, %{levels: @levels})) ==
               {"check-draft", 2, nil, 1}
    end

    # A paused stage (`facts.paused`): the run stopped on a fault in Qory, so another round
    # runs the same round again and uses up none of the loop's rounds.
    test "another round of a paused stage in a shared run's loop starts its first workflow, at round 1" do
      shared = Map.put(build(), "shared_run", true)

      assert queued(
               Runner.step(shared, pos(1, 1, 2), {:another_round, :run_stopped}, %{
                 paused: true,
                 shared_run: true
               })
             ) == {"capture-demo", 1, 0, 1}
    end

    test "another round of a paused stage in a loop reruns the stopped workflow, at round 1" do
      assert queued(
               Runner.step(build(), pos(1, 1, 2), {:another_round, :run_stopped}, %{
                 paused: true,
                 shared_run: false
               })
             ) == {"fix-demo-findings", 1, 1, 1}
    end

    test "another round after the limit or an escalate starts the loop's first workflow" do
      assert queued(Runner.step(build(), pos(1, 1, 3), {:another_round, :round_limit})) ==
               {"capture-demo", 1, 0, 1}

      assert queued(Runner.step(build(), pos(1, 0, 1), {:another_round, :escalate})) ==
               {"capture-demo", 1, 0, 1}
    end

    test "another round at the end reruns the last loop, or the sequence with no loop" do
      assert queued(Runner.step(build(), pos(2, nil, 3), {:another_round, :round_limit})) ==
               {"capture-demo", 1, 0, 1}

      seq = stage([wf("a"), wf("b")])

      assert queued(Runner.step(seq, pos(2, nil, 1), {:another_round, :check_failed})) ==
               {"a", 0, nil, 1}
    end

    test "another round outside a loop reruns the same workflow" do
      assert queued(Runner.step(build(), pos(0, nil, 1), {:another_round, :run_stopped})) ==
               {"implement", 0, nil, 1}
    end

    test "another round waits for a workflow the harness no longer declares" do
      outcome =
        Runner.step(build(), pos(1, 0, 1), {:another_round, :escalate}, %{
          undeclared: ["capture-demo"]
        })

      assert outcome.state == :waiting_workflow
    end
  end

  describe "the when key" do
    @demos %{"when" => %{"input" => "demo-scenarios"}}

    # Verify: capture-demos only with demo scenarios, then verify-a-ticket.
    defp verify_demos(gate \\ @person),
      do: stage([wf("capture-demos", @demos), wf("verify-a-ticket")], gate: gate)

    defp skip(workflow, entry, loop_entry, round),
      do:
        {:skip,
         %{
           workflow: workflow,
           input: "demo-scenarios",
           track: nil,
           negated: false,
           entry: entry,
           loop_entry: loop_entry,
           round: round
         }}

    test "with no demo scenarios, capture-demos starts no run and verify-a-ticket starts" do
      outcome = Runner.step(verify_demos(), nil, :enter, %{counted: []})

      capture = skip("capture-demos", 0, nil, 1)
      assert %{state: :running} = outcome
      assert outcome.position == pos(1, nil, 1)
      assert [^capture, {:queue, %{workflow: "verify-a-ticket"}}] = outcome.actions

      # With no facts on the input, the condition is not met either.
      assert [{:skip, _spec}, {:queue, _run}] = Runner.step(verify_demos(), nil, :enter).actions
    end

    test "with demo scenarios, capture-demos runs first" do
      outcome = Runner.step(verify_demos(), nil, :enter, %{counted: ["demo-scenarios"]})
      assert queued(outcome) == {"capture-demos", 0, nil, 1}
    end

    test "the gate waits after verify-a-ticket passes with no film; with demo scenarios the missing film fails its check" do
      film = Map.merge(%{"type" => "demo-video", "required" => true}, @demos)

      # The failed checks as `Apiary.Stages` reads them: each required output, missing.
      failed = fn counted ->
        for o <- [film], Runner.required?(o, %{counted: counted}), do: o["type"]
      end

      assert failed.([]) == []

      outcome =
        Runner.step(verify_demos(), pos(1, nil, 1), {:run, {:verdict, :passed, nil}}, %{
          counted: [],
          failed_checks: failed.([])
        })

      assert outcome == %{state: :at_gate, position: pos(2, nil, 1), actions: []}

      assert failed.(["demo-scenarios"]) == ["demo-video"]

      outcome =
        Runner.step(verify_demos(), pos(1, nil, 1), {:run, {:verdict, :passed, nil}}, %{
          counted: ["demo-scenarios"],
          failed_checks: failed.(["demo-scenarios"])
        })

      assert %{state: :escalated, actions: [{:escalate, :check_failed, _points}]} = outcome
    end

    test "a stage does not wait for an undeclared workflow whose condition is not met" do
      facts = %{counted: [], undeclared: ["capture-demos"]}
      outcome = Runner.step(verify_demos(), nil, :enter, facts)

      assert %{state: :running} = outcome

      assert [{:skip, %{workflow: "capture-demos"}}, {:queue, %{workflow: "verify-a-ticket"}}] =
               outcome.actions

      assert %{state: :running} = Runner.step(verify_demos(), pos(0, nil, 1), :resume, facts)

      # With demo scenarios, capture-demos runs, so the stage waits for it.
      assert %{state: :waiting_workflow, actions: []} =
               Runner.step(verify_demos(), nil, :enter, %{facts | counted: ["demo-scenarios"]})

      assert Runner.workflows(verify_demos(), []) == ["verify-a-ticket"]

      assert Runner.workflows(verify_demos(), ["demo-scenarios"]) == [
               "capture-demos",
               "verify-a-ticket"
             ]
    end

    test "a skip at the sequence's end goes to the gate; a gate none passes on" do
      seq = stage([wf("verify-a-ticket"), wf("capture-demos", @demos)])

      capture = skip("capture-demos", 1, nil, 1)

      assert %{state: :at_gate, actions: [^capture]} =
               Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{})

      none = Map.put(seq, "gate", %{"kind" => "none"})

      assert %{state: :done, actions: [^capture, :approve, :advance]} =
               Runner.step(none, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{})
    end

    test "Request changes and Run another round pass over the entry again" do
      capture = skip("capture-demos", 0, nil, 1)

      assert [^capture, {:queue, %{workflow: "verify-a-ticket"}}] =
               Runner.step(verify_demos(), pos(2, nil, 1), :request_changes, %{}).actions

      assert [^capture, {:queue, %{workflow: "verify-a-ticket"}}] =
               Runner.step(verify_demos(), pos(2, nil, 1), {:another_round, :check_failed}, %{}).actions
    end

    test "in a loop, the ring goes on past a workflow whose condition is not met" do
      seq = stage([loop([wf("implement"), wf("capture-demos", @demos)])])

      outcome =
        Runner.step(seq, pos(0, 0, 1), {:run, {:verdict, :changes_requested, nil}}, %{})

      assert outcome.position == pos(0, 0, 2)

      capture = skip("capture-demos", 0, 1, 1)
      assert [^capture, {:queue, %{workflow: "implement"}}] = outcome.actions
    end

    test "a loop whose every workflow is passed over is passed over whole" do
      seq = stage([loop([wf("capture-demos", @demos), wf("fix", @demos)]), wf("verify-a-ticket")])
      outcome = Runner.step(seq, nil, :enter, %{})
      capture = skip("capture-demos", 0, 0, 1)

      assert outcome.position == pos(1, nil, 1, %{0 => 1})

      assert [
               ^capture,
               {:skip, %{workflow: "fix", loop_entry: 1}},
               {:queue, %{workflow: "verify-a-ticket"}}
             ] = outcome.actions
    end

    test "a loop passed over whole is passed over once: a failed check uses no round and escalates check_failed" do
      seq = stage([wf("verify-a-ticket"), loop([wf("capture-demos", @demos)], 2)])
      capture = skip("capture-demos", 1, 0, 1)
      facts = %{counted: [], failed_checks: ["walkthrough"]}

      outcome = Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, facts)

      assert %{state: :escalated, position: %{round: 1}} = outcome
      assert [^capture, {:escalate, :check_failed, _points}] = outcome.actions
      refute Enum.any?(outcome.actions, &match?({:checks_failed, _round, _gaps}, &1))

      # Run another round at the end runs the sequence from its start, as with no loop.
      outcome = Runner.step(seq, pos(2, nil, 1), {:another_round, :check_failed}, facts)
      assert [{:queue, %{workflow: "verify-a-ticket", round: 1}}] = outcome.actions

      # With demo scenarios, the loop runs, and a failed check at the end starts its next
      # round.
      facts = %{facts | counted: ["demo-scenarios"]}
      outcome = Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, facts)
      assert [{:queue, %{workflow: "capture-demos", round: 1}}] = outcome.actions

      outcome = Runner.step(seq, pos(1, 0, 1), {:run, {:verdict, :passed, nil}}, facts)

      assert [{:checks_failed, 2, _gaps}, {:queue, %{workflow: "capture-demos", round: 2}}] =
               outcome.actions
    end

    # Enters `seq` with `facts`, then ends each queued run `passed`, at most `limit` times:
    # the last outcome and the queued runs as `{workflow, round}`, in order.
    defp drive(seq, facts, limit) do
      first = Runner.step(seq, nil, :enter, facts)

      {last, outcomes} =
        Enum.reduce_while(1..limit, {first, [first]}, fn _step, {outcome, seen} ->
          if outcome.state == :running do
            next = Runner.step(seq, outcome.position, {:run, {:verdict, :passed, nil}}, facts)
            {:cont, {next, [next | seen]}}
          else
            {:halt, {outcome, seen}}
          end
        end)

      queued =
        for %{actions: actions} <- Enum.reverse(outcomes),
            {:queue, %{workflow: workflow, round: round}} <- actions,
            do: {workflow, round}

      {last, queued}
    end

    defp round_limit?(%{state: :escalated, actions: actions}),
      do: Enum.any?(actions, &match?({:escalate, :round_limit, _points}, &1))

    defp round_limit?(_outcome), do: false

    @failing %{counted: [], failed_checks: ["walkthrough"]}

    test "a loop passed over after a loop keeps that loop's round: a failing check ends in round_limit after round 3" do
      seq = stage([loop([wf("implement")], 3), loop([wf("capture-demos", @demos)])])
      {last, queued} = drive(seq, @failing, 10)

      assert queued == [{"implement", 1}, {"implement", 2}, {"implement", 3}]
      assert round_limit?(last)
      assert last.position.round == 3
    end

    test "a loop passed over before a loop: a failing check ends in round_limit after round 3" do
      seq = stage([loop([wf("capture-demos", @demos)]), loop([wf("implement")], 3)])
      {last, queued} = drive(seq, @failing, 10)

      assert queued == [{"implement", 1}, {"implement", 2}, {"implement", 3}]
      assert round_limit?(last)
    end

    test "a loop passed over between two loops: the last loop's rounds count, then round_limit" do
      seq =
        stage([
          loop([wf("plan")], 3),
          loop([wf("capture-demos", @demos)]),
          loop([wf("implement")], 3)
        ])

      {last, queued} = drive(seq, @failing, 10)

      assert queued == [{"plan", 1}, {"implement", 1}, {"implement", 2}, {"implement", 3}]
      assert round_limit?(last)
    end

    test "Request changes passes over a loop passed over whole, with no round counted" do
      seq = stage([loop([wf("capture-demos", @demos)], 2), wf("verify-a-ticket")])
      outcome = Runner.step(seq, pos(2, nil, 1), :request_changes, %{counted: []})

      assert outcome.position == pos(1, nil, 1, %{0 => 1})

      assert [
               {:skip, %{workflow: "capture-demos", round: 1}},
               {:queue, %{workflow: "verify-a-ticket"}}
             ] =
               outcome.actions
    end

    test "an output with a condition is required only while its input counts" do
      output = %{"type" => "demo-video", "required" => true} |> Map.merge(@demos)

      refute Runner.required?(output, %{counted: []})
      assert Runner.required?(output, %{counted: ["demo-scenarios"]})
      assert Runner.required?(%{"type" => "verification", "required" => true}, %{counted: []})

      refute Runner.required?(%{"type" => "walkthrough", "required" => false}, %{
               counted: ["demo-scenarios"]
             })
    end

    test "condition_inputs/1 lists the input types of the stage's conditions once" do
      seq =
        stage([wf("capture-demos", @demos), loop([wf("fix", @demos)]), wf("verify-a-ticket")])
        |> Map.put("outputs", [Map.merge(%{"type" => "demo-video", "required" => true}, @demos)])

      assert Runner.condition_inputs(seq) == ["demo-scenarios"]
      assert Runner.condition_inputs(build()) == []
    end
  end

  describe "tracks and unless" do
    @fast %{"track" => "fast-track"}

    defp track_skip(workflow, track, negated, entry, loop_entry \\ nil),
      do:
        {:skip,
         %{
           workflow: workflow,
           input: nil,
           track: track,
           negated: negated,
           entry: entry,
           loop_entry: loop_entry,
           round: 1
         }}

    test "unmet/2 is the reason: a when held back while its condition is not met, an unless while it is met" do
      standard = %{track: "standard", counted: []}
      fast = %{track: "fast-track", counted: ["spec"]}
      none = %{counted: []}

      when_fast = %{"when" => @fast}
      unless_fast = %{"unless" => @fast}

      assert Runner.unmet(when_fast, standard) == %{
               kind: :track,
               value: "fast-track",
               negated: false
             }

      assert Runner.unmet(when_fast, none) == %{kind: :track, value: "fast-track", negated: false}
      assert Runner.unmet(when_fast, fast) == nil

      assert Runner.unmet(unless_fast, fast) == %{
               kind: :track,
               value: "fast-track",
               negated: true
             }

      assert Runner.unmet(unless_fast, standard) == nil
      assert Runner.unmet(unless_fast, none) == nil

      assert Runner.unmet(%{"unless" => %{"input" => "spec"}}, fast) ==
               %{kind: :input, value: "spec", negated: true}

      assert Runner.unmet(%{"when" => %{"input" => "spec"}}, standard) ==
               %{kind: :input, value: "spec", negated: false}

      assert Runner.unmet(%{"workflow" => "x"}, fast) == nil
    end

    test "a stage with a condition that holds it back is passed over when it is entered, before it waits" do
      shape = stage([wf("write-specs")]) |> Map.put("when", %{"track" => "standard"})
      facts = %{track: "fast-track", missing_inputs: ["proposal"], undeclared: ["write-specs"]}

      outcome = Runner.step(shape, nil, :enter, facts)

      assert %{state: :done, actions: [{:skip_stage, spec}, :advance]} = outcome
      assert spec == %{input: nil, track: "standard", negated: false}

      # With the condition met, it waits as before.
      assert %{state: :waiting_inputs, actions: []} =
               Runner.step(shape, nil, :enter, %{facts | track: "standard"})
    end

    test "an unless on a stage passes it over while its condition is met" do
      shape = stage([wf("write-specs")]) |> Map.put("unless", @fast)

      assert %{actions: [{:skip_stage, %{track: "fast-track", negated: true}}, :advance]} =
               Runner.step(shape, nil, :enter, %{track: "fast-track"})

      assert %{actions: [{:queue, %{workflow: "write-specs"}}]} =
               Runner.step(shape, nil, :enter, %{track: "standard"})
    end

    test "a person's move runs the stage whatever its condition (forced)" do
      shape = stage([wf("write-specs")]) |> Map.put("when", %{"track" => "standard"})

      assert %{state: :running, actions: [{:queue, %{workflow: "write-specs"}}]} =
               Runner.step(shape, nil, :enter, %{track: "fast-track", forced: true})
    end

    test "an entry with a track condition is passed over, and the next entry starts" do
      seq = stage([wf("write-specs", %{"when" => @fast}), wf("review")])
      outcome = Runner.step(seq, nil, :enter, %{track: "standard"})

      assert outcome.position == pos(1, nil, 1)
      assert [skip, {:queue, %{workflow: "review"}}] = outcome.actions
      assert skip == track_skip("write-specs", "fast-track", false, 0)

      assert [{:queue, %{workflow: "write-specs"}}] =
               Runner.step(seq, nil, :enter, %{track: "fast-track"}).actions

      outcome =
        Runner.step(stage([wf("a", %{"unless" => @fast}), wf("b")]), nil, :enter, %{
          track: "fast-track"
        })

      unless_skip = track_skip("a", "fast-track", true, 0)

      assert [^unless_skip, {:queue, %{workflow: "b"}}] =
               outcome.actions
    end

    test "a loop with a condition that holds it back is passed over whole, each entry with the reason" do
      seq =
        stage([
          Map.put(loop([wf("fix"), wf("check")], 2), "unless", @fast),
          wf("verify")
        ])

      outcome = Runner.step(seq, nil, :enter, %{track: "fast-track"})

      assert [
               {:skip, %{workflow: "fix", loop_entry: 0, track: "fast-track", negated: true}},
               {:skip, %{workflow: "check", loop_entry: 1, track: "fast-track", negated: true}},
               {:queue, %{workflow: "verify"}}
             ] = outcome.actions

      assert [{:queue, %{workflow: "fix", loop_entry: 0}}] =
               Runner.step(seq, nil, :enter, %{track: "standard"}).actions
    end

    test "a loop passed over by its condition is not run again by Request changes" do
      seq = stage([Map.put(loop([wf("fix")], 2), "when", @fast), wf("verify")])
      outcome = Runner.step(seq, pos(1, nil, 1), :request_changes, %{track: "standard"})

      assert outcome.position == pos(1, nil, 1, %{0 => 1})
      assert [{:skip, %{workflow: "fix"}}, {:queue, %{workflow: "verify"}}] = outcome.actions
    end

    test "a stage does not wait for an undeclared workflow that a track holds back" do
      seq = stage([wf("write-specs", %{"when" => @fast}), wf("review")])

      assert %{state: :running} =
               Runner.step(seq, nil, :enter, %{track: "standard", undeclared: ["write-specs"]})

      assert %{state: :waiting_workflow} =
               Runner.step(seq, nil, :enter, %{track: "fast-track", undeclared: ["write-specs"]})

      assert Runner.workflows(seq, [], "standard") == ["review"]
      assert Runner.workflows(seq, [], "fast-track") == ["write-specs", "review"]
    end

    test "an input is waited for only while its condition does not hold it back" do
      required = %{"type" => "spec", "required" => true}
      optional = %{"type" => "spec", "required" => false}
      held = Map.put(required, "when", %{"track" => "standard"})
      unless_fast = Map.put(required, "unless", @fast)

      assert Runner.input_required?(required, %{})
      refute Runner.input_required?(optional, %{})
      assert Runner.input_required?(held, %{track: "standard"})
      refute Runner.input_required?(held, %{track: "fast-track"})
      refute Runner.input_required?(unless_fast, %{track: "fast-track"})
      assert Runner.input_required?(unless_fast, %{track: "standard"})
    end

    test "condition_inputs/1 lists the input types of a stage, a loop and an input as well" do
      seq =
        stage([
          Map.put(loop([wf("fix")]), "unless", %{"input" => "a"}),
          wf("b", %{"when" => %{"input" => "b"}})
        ])
        |> Map.put("when", %{"input" => "c"})
        |> Map.put("inputs", [%{"type" => "d", "required" => true, "unless" => %{"input" => "d"}}])

      assert Enum.sort(Runner.condition_inputs(seq)) == ["a", "b", "c", "d"]
    end
  end

  describe "the changed key" do
    @criteria %{"input" => "acceptance-criteria", "changed" => true}
    @t0 ~U[2026-11-17 10:00:00.000000Z]
    @t1 ~U[2026-11-17 11:00:00.000000Z]
    @t2 ~U[2026-11-17 12:00:00.000000Z]

    # Build's entries in this test: triage-review, then two entries that run when the
    # criteria changed.
    defp changing do
      stage([
        wf("triage-review"),
        wf("plan-the-build", %{"when" => @criteria}),
        wf("write-acceptance-checks", %{"when" => @criteria})
      ])
    end

    @plan {1, nil, "plan-the-build"}
    @checks {2, nil, "write-acceptance-checks"}

    defp stored(at, by \\ nil), do: %{"acceptance-criteria" => [%{at: at, by: by}]}

    # A run of `workflow` at the position `entry` (and `loop_entry`) that ended passed.
    defp passed(workflow, entry, queued_at, loop_entry \\ nil),
      do: %{entry: entry, loop_entry: loop_entry, workflow: workflow, queued_at: queued_at}

    # The run of triage-review at entry 0 passed.
    defp after_triage(facts),
      do: Runner.step(changing(), pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, facts)

    defp changed_skip(workflow, entry, negated \\ false) do
      {:skip,
       %{
         workflow: workflow,
         input: "acceptance-criteria",
         track: nil,
         negated: negated,
         changed: true,
         entry: entry,
         loop_entry: nil,
         round: 1
       }}
    end

    test "with no run of the entry that passed, a version starts it, whatever its files" do
      outcome = after_triage(%{stored: stored(@t0), passed: [], counted: []})
      assert queued(outcome) == {"plan-the-build", 1, nil, 1}
    end

    test "with no version of the type, the entry is passed over" do
      outcome = after_triage(%{stored: %{"acceptance-criteria" => []}, passed: []})

      assert [{:skip, %{workflow: "plan-the-build", changed: true, negated: false}}, _skip] =
               outcome.actions

      # With no facts on the type the condition is not met either.
      assert [{:skip, _spec}, {:skip, _other}] = after_triage(%{}).actions
    end

    test "a version stored after the entry's newest passed run was queued starts it" do
      passes = [passed("plan-the-build", 1, @t0), passed("plan-the-build", 1, @t1)]
      outcome = after_triage(%{stored: stored(@t2), passed: passes})
      assert queued(outcome) == {"plan-the-build", 1, nil, 1}
    end

    test "a version stored before the entry's newest passed run was queued passes it over" do
      passes = [passed("plan-the-build", 1, @t0), passed("plan-the-build", 1, @t2)]
      outcome = after_triage(%{stored: stored(@t1), passed: passes})

      skip_plan = changed_skip("plan-the-build", 1)

      # write-acceptance-checks has no passed run, so its condition is met.
      assert [^skip_plan, {:queue, %{workflow: "write-acceptance-checks", entry: 2}}] =
               outcome.actions
    end

    test "a version stored at the very moment the run was queued is not new" do
      passes = [passed("plan-the-build", 1, @t1), passed("write-acceptance-checks", 2, @t1)]
      outcome = after_triage(%{stored: stored(@t1), passed: passes})
      assert [{:skip, _plan}, {:skip, _checks}] = outcome.actions
    end

    test "a version that an earlier entry's run stored in the same stage counts" do
      # triage-review at entry 0 stored the criteria at @t2, after entry 1 last passed.
      by = {0, nil, "triage-review"}
      passes = [passed("plan-the-build", 1, @t1), passed("write-acceptance-checks", 2, @t1)]
      facts = %{stored: stored(@t2, by), passed: passes}
      assert queued(after_triage(facts)) == {"plan-the-build", 1, nil, 1}
    end

    test "a version that the entry's run stored is the entry's output, not a change" do
      facts = %{stored: stored(@t2, @plan), passed: [passed("plan-the-build", 1, @t1)]}
      refute Runner.changed?("acceptance-criteria", @plan, facts)
      assert Runner.changed?("acceptance-criteria", @checks, facts)
    end

    test "only a run of the same workflow at the same position counts as the entry's run" do
      facts = %{
        stored: stored(@t1),
        passed: [
          passed("write-acceptance-checks", 2, @t2),
          passed("plan-the-build", 1, @t2, 0),
          # Another workflow ran at entry 1 before the process was edited.
          passed("old-workflow", 1, @t2)
        ]
      }

      assert Runner.changed?("acceptance-criteria", @plan, facts)
      refute Runner.changed?("acceptance-criteria", @checks, facts)
      assert Runner.changed?("acceptance-criteria", {1, 1, "plan-the-build"}, facts)
      refute Runner.changed?("acceptance-criteria", {1, 0, "plan-the-build"}, facts)
      assert Runner.changed?("acceptance-criteria", {2, nil, "write-the-checks"}, facts)
    end

    test "an unless passes the entry over while the version is new" do
      seq = stage([wf("triage-review", %{"unless" => @criteria}), wf("verify")])

      new = Runner.step(seq, nil, :enter, %{stored: stored(@t1), passed: []})
      skip = changed_skip("triage-review", 0, true)
      assert [^skip, {:queue, %{workflow: "verify"}}] = new.actions

      passes = [passed("triage-review", 0, @t1)]
      old = Runner.step(seq, nil, :enter, %{stored: stored(@t0), passed: passes})
      assert queued(old) == {"triage-review", 0, nil, 1}
    end

    test "a stage, a loop, an input and an output with the condition hold nothing back" do
      facts = %{stored: stored(@t2), passed: []}
      none = %{stored: %{"acceptance-criteria" => []}, passed: []}

      input = %{"type" => "spec", "required" => true, "when" => @criteria}
      output = %{"type" => "submission", "required" => true, "unless" => @criteria}

      for f <- [facts, none] do
        assert Runner.input_required?(input, f)
        assert Runner.required?(output, f)
        assert Runner.unmet(%{"when" => @criteria}, f) == nil
        assert Runner.unmet(%{"unless" => @criteria}, f) == nil
      end

      seq = stage([wf("review")]) |> Map.put("when", @criteria)
      assert queued(Runner.step(seq, nil, :enter, none)) == {"review", 0, nil, 1}
    end

    test "a loop with the condition goes on after a run of its body" do
      body = [wf("fix"), wf("check")]
      seq = stage([Map.put(loop(body), "when", @criteria)])
      facts = %{stored: stored(@t0), passed: [passed("fix", 0, @t1, 0)]}

      assert queued(Runner.step(seq, nil, :enter, facts)) == {"fix", 0, 0, 1}

      assert queued(Runner.step(seq, pos(0, 0, 1), {:run, {:verdict, nil, nil}}, facts)) ==
               {"check", 0, 1, 1}
    end

    test "the entries of a loop's body read the runs of their workflow at their position" do
      body = [wf("fix", %{"when" => @criteria}), wf("check")]
      seq = stage([loop(body)])

      facts = %{stored: stored(@t1), passed: [passed("fix", 0, @t2, 0)]}

      assert [{:skip, %{workflow: "fix", loop_entry: 0, changed: true}}, {:queue, _run}] =
               Runner.step(seq, nil, :enter, facts).actions

      facts = %{stored: stored(@t2), passed: [passed("fix", 0, @t1, 0)]}
      assert queued(Runner.step(seq, nil, :enter, facts)) == {"fix", 0, 0, 1}
    end

    test "workflows_met/2, condition_inputs/1, changed_inputs/1 and changed_workflows/1" do
      facts = %{stored: stored(@t1), passed: [passed("write-acceptance-checks", 2, @t2)]}
      assert Runner.workflows_met(changing(), facts) == ["triage-review", "plan-the-build"]
      assert Runner.workflows_met(changing(), %{}) == ["triage-review"]

      assert Runner.changed_inputs(changing()) == ["acceptance-criteria"]
      assert Runner.changed_workflows(changing()) == ["plan-the-build", "write-acceptance-checks"]
      assert Runner.condition_inputs(changing()) == []

      mixed =
        stage([
          wf("a", %{"when" => %{"input" => "acceptance-criteria"}}),
          wf("b", %{"when" => @criteria}),
          wf("c")
        ])

      assert Runner.condition_inputs(mixed) == ["acceptance-criteria"]
      assert Runner.changed_inputs(mixed) == ["acceptance-criteria"]
      assert Runner.changed_workflows(mixed) == ["b"]
      assert Runner.changed_workflows(stage([wf("a"), wf("c")])) == []

      # A condition that is no workflow entry's is not read: a save refuses it.
      stage_level = stage([wf("a")]) |> Map.put("when", @criteria)
      assert Runner.changed_workflows(stage_level) == []
      assert Runner.changed_inputs(stage_level) == []
    end

    test "unmet/3 is the reason, with changed, for a workflow entry only" do
      facts = %{stored: stored(@t0), passed: [passed("plan-the-build", 1, @t1)]}

      assert Runner.unmet(%{"when" => @criteria}, facts, @plan) ==
               %{kind: :input, value: "acceptance-criteria", negated: false, changed: true}

      assert Runner.unmet(%{"unless" => @criteria}, %{stored: stored(@t2), passed: []}, @plan) ==
               %{kind: :input, value: "acceptance-criteria", negated: true, changed: true}

      assert Runner.unmet(%{"when" => @criteria}, %{stored: stored(@t2), passed: []}, @plan) ==
               nil

      assert Runner.unmet(%{"when" => @criteria}, facts) == nil
    end
  end

  describe "a restart of a loop" do
    @criteria_changed %{"when" => %{"input" => "acceptance-criteria", "changed" => true}}
    @implement {0, 0, "implement"}

    # A loop of implement, then a loop of check-criteria that runs while the criteria
    # changed since its last passed run. The output check fails at every end.
    defp restarting do
      stage([
        loop([wf("implement")], 3),
        loop([wf("check-criteria", @criteria_changed)], 3)
      ])
    end

    # The facts once implement stored the criteria at `stored` and check-criteria last
    # passed on a run queued at `checked` (nil for none).
    defp criteria_facts(stored, checked) do
      passed =
        if checked,
          do: [%{entry: 1, loop_entry: 0, workflow: "check-criteria", queued_at: checked}],
          else: []

      %{
        stored: %{"acceptance-criteria" => [%{at: stored, by: @implement}]},
        passed: passed,
        failed_checks: ["walkthrough"]
      }
    end

    defp at_minute(minute), do: DateTime.add(~U[2026-11-28 10:00:00.000000Z], minute, :minute)

    defp pass(outcome, facts),
      do: Runner.step(restarting(), outcome.position, {:run, {:verdict, :passed, nil}}, facts)

    test "a later loop that runs again on a new version does not reset the round of the loop that restarts" do
      outcome = Runner.step(restarting(), nil, :enter, criteria_facts(at_minute(0), nil))
      assert queued(outcome) == {"implement", 0, 0, 1}

      # Each round: implement stores new criteria, check-criteria runs on them and passes,
      # then the failed check starts implement again.
      {outcome, runs} =
        Enum.reduce(1..3, {outcome, [queued(outcome)]}, fn round, {outcome, runs} ->
          stored = at_minute(round * 10)
          checking = pass(outcome, criteria_facts(stored, at_minute(round * 10 - 5)))
          assert queued(checking) == {"check-criteria", 1, 0, 1}

          ended = pass(checking, criteria_facts(stored, at_minute(round * 10 + 1)))
          restart = for {:queue, spec} <- ended.actions, do: {spec.workflow, spec.round}
          {ended, runs ++ [queued(checking) | restart]}
        end)

      assert runs == [
               {"implement", 0, 0, 1},
               {"check-criteria", 1, 0, 1},
               {"implement", 2},
               {"check-criteria", 1, 0, 1},
               {"implement", 3},
               {"check-criteria", 1, 0, 1}
             ]

      assert %{state: :escalated, position: %{entry: 2, round: 3}} = outcome

      assert [
               {:escalate, :round_limit,
                [%{"text" => "The agent used 3 of 3 review rounds."}, _check]}
             ] =
               outcome.actions
    end

    test "a restart records the round each loop left with" do
      facts = criteria_facts(at_minute(10), at_minute(5))
      checking = Runner.step(restarting(), pos(0, 0, 2), {:run, {:verdict, :passed, nil}}, facts)

      assert checking.position == pos(1, 0, 1, %{0 => 2})

      ended = pass(checking, criteria_facts(at_minute(10), at_minute(11)))

      assert [{:checks_failed, 3, _gaps}, {:queue, %{workflow: "implement", round: 3}}] =
               ended.actions

      assert ended.position == pos(0, 0, 3, %{0 => 2, 1 => 1})
    end

    test "Run another round at the end restarts the loop at round 1" do
      facts = criteria_facts(at_minute(10), at_minute(11))
      at_end = pos(2, nil, 1, %{0 => 2, 1 => 1})
      outcome = Runner.step(restarting(), at_end, {:another_round, :round_limit}, facts)

      assert [{:queue, %{workflow: "implement", entry: 0, round: 1}}] = outcome.actions
    end

    test "after Run another round at the round limit, a failed check restarts the loop at round 2" do
      at_limit = pos(2, nil, 3, %{0 => 3, 1 => 1})

      again =
        Runner.step(
          restarting(),
          at_limit,
          {:another_round, :round_limit},
          criteria_facts(at_minute(40), at_minute(41))
        )

      assert queued(again) == {"implement", 0, 0, 1}

      checking = pass(again, criteria_facts(at_minute(50), at_minute(45)))
      assert queued(checking) == {"check-criteria", 1, 0, 1}
      ended = pass(checking, criteria_facts(at_minute(50), at_minute(51)))

      assert [{:checks_failed, 2, _gaps}, {:queue, %{workflow: "implement", round: 2}}] =
               ended.actions
    end

    test "after a member's accept in a loop, a failed check restarts the loop at round 1" do
      facts = criteria_facts(at_minute(50), at_minute(45))
      accepted = Runner.step(restarting(), pos(0, 0, 3), {:accept, :escalate}, facts)
      assert queued(accepted) == {"check-criteria", 1, 0, 1}
      assert accepted.position.loop_rounds == %{0 => 0}

      ended = pass(accepted, criteria_facts(at_minute(50), at_minute(51)))

      assert [{:checks_failed, 1, _gaps}, {:queue, %{workflow: "implement", round: 1}}] =
               ended.actions
    end

    test "a position with no loop rounds restarts a failed check from its round, and Run another round at round 1" do
      facts = criteria_facts(at_minute(10), at_minute(11))
      checking = Map.delete(pos(1, 0, 1), :loop_rounds)

      outcome = Runner.step(restarting(), checking, {:run, {:verdict, :passed, nil}}, facts)

      assert [{:checks_failed, 2, _gaps}, {:queue, %{workflow: "implement", round: 2}}] =
               outcome.actions

      at_end = Map.delete(pos(2, nil, 1), :loop_rounds)
      outcome = Runner.step(restarting(), at_end, {:another_round, :round_limit}, facts)
      assert [{:queue, %{workflow: "implement", round: 1}}] = outcome.actions
    end
  end

  describe "feedback and the open findings" do
    @feedback %{"feedback" => "new"}

    # Build in this test, without other conditions: triage-review on new feedback,
    # plan-the-build, then a loop of implement-changes and review-changes.
    defp with_feedback do
      stage([
        wf("triage-review", %{"when" => @feedback}),
        wf("plan-the-build"),
        loop([wf("implement-changes"), wf("review-changes")])
      ])
    end

    defp feedback_skip(negated) do
      {:skip,
       %{
         workflow: "triage-review",
         input: nil,
         track: nil,
         negated: negated,
         reason: "feedback",
         entry: 0,
         loop_entry: nil,
         round: 1
       }}
    end

    test "triage-review runs with new feedback, and is passed over without it" do
      outcome = Runner.step(with_feedback(), nil, :enter, %{feedback: true})
      assert queued(outcome) == {"triage-review", 0, nil, 1}

      outcome = Runner.step(with_feedback(), nil, :enter, %{feedback: false})
      skip = feedback_skip(false)
      assert [^skip, {:queue, %{workflow: "plan-the-build", entry: 1}}] = outcome.actions

      unless_feedback =
        stage([wf("triage-review", %{"unless" => @feedback}), wf("plan-the-build")])

      outcome = Runner.step(unless_feedback, nil, :enter, %{feedback: true})
      skip = feedback_skip(true)
      assert [^skip, {:queue, %{workflow: "plan-the-build", entry: 1}}] = outcome.actions
    end

    test "the condition holds nothing back on an item that is no workflow entry" do
      assert Runner.unmet(%{"when" => @feedback}, %{feedback: false}) == nil

      assert Runner.unmet(%{"when" => @feedback}, %{feedback: false}, {0, nil, "a"}) ==
               %{kind: :feedback, value: "new", negated: false}
    end

    test "Another round with new feedback enters the stage at its first entry, round 1" do
      noted = %{feedback: true, feedback_noted: true}

      for cause <- [:round_limit, :escalate, :run_stopped, :check_failed] do
        outcome = Runner.step(with_feedback(), pos(2, 1, 3), {:another_round, cause}, noted)
        assert queued(outcome) == {"triage-review", 0, nil, 1}
      end

      # At the gate, a send with new feedback does the same.
      outcome =
        Runner.step(with_feedback(), pos(3, nil, 2), {:another_round, :run_stopped}, noted)

      assert queued(outcome) == {"triage-review", 0, nil, 1}
    end

    test "Another round leaves a plain answer out: with no other feedback it runs as before" do
      facts = %{feedback: true, feedback_noted: false}

      assert queued(
               Runner.step(with_feedback(), pos(1, nil, 1), {:another_round, :run_stopped}, facts)
             ) == {"plan-the-build", 1, nil, 1}

      assert queued(
               Runner.step(with_feedback(), pos(2, 1, 3), {:another_round, :round_limit}, facts)
             ) == {"implement-changes", 2, 0, 1}
    end

    test "Another round with no new feedback runs as before: the failed workflow, or the loop" do
      facts = %{feedback: false}

      # A stopped run reruns its workflow.
      assert queued(
               Runner.step(with_feedback(), pos(1, nil, 1), {:another_round, :run_stopped}, facts)
             ) == {"plan-the-build", 1, nil, 1}

      assert queued(
               Runner.step(with_feedback(), pos(2, 1, 2), {:another_round, :run_stopped}, facts)
             ) == {"review-changes", 2, 1, 1}

      # The round limit runs the loop from its first workflow, at round 1.
      assert queued(
               Runner.step(with_feedback(), pos(2, 1, 3), {:another_round, :round_limit}, facts)
             ) == {"implement-changes", 2, 0, 1}
    end

    test "answers that resolve an escalation are feedback; other answers run the same workflow" do
      position = pos(2, 1, 2)

      outcome =
        Runner.step(with_feedback(), position, :answered, %{
          feedback: true,
          escalation_answer: true
        })

      assert queued(outcome) == {"triage-review", 0, nil, 1}

      # Answers run the loop's next round; answers that resolve an escalation, its round 1.
      facts = %{feedback: true, escalation_answer: false}

      assert queued(Runner.step(with_feedback(), position, :answered, facts)) ==
               {"review-changes", 2, 1, 3}

      facts = %{feedback: false, escalation_answer: true}

      assert queued(Runner.step(with_feedback(), position, :answered, facts)) ==
               {"review-changes", 2, 1, 1}
    end

    test "a stage without the condition ignores the feedback" do
      plain = stage([wf("plan-the-build"), loop([wf("implement-changes"), wf("review-changes")])])
      facts = %{feedback: true, escalation_answer: true}

      assert queued(Runner.step(plain, pos(1, 1, 3), {:another_round, :round_limit}, facts)) ==
               {"implement-changes", 1, 0, 1}

      assert queued(Runner.step(plain, pos(1, 1, 2), :answered, facts)) ==
               {"review-changes", 1, 1, 1}

      refute Runner.feedback_stage?(plain)
      assert Runner.feedback_stage?(with_feedback())

      assert Runner.feedback_stage?(
               stage([loop([wf("implement-changes", %{"unless" => @feedback})])])
             )
    end

    test "a comment or a reply that no run handled makes answers feedback" do
      position = pos(2, 1, 2)

      outcome =
        Runner.step(with_feedback(), position, :answered, %{
          feedback: true,
          feedback_comment: true
        })

      assert queued(outcome) == {"triage-review", 0, nil, 1}
    end

    test "Request changes with a note is feedback; with none it starts the first loop" do
      assert queued(
               Runner.step(with_feedback(), pos(3, nil, 2), :request_changes, %{
                 feedback: true,
                 feedback_note: true
               })
             ) == {"triage-review", 0, nil, 1}

      for facts <- [%{feedback: true, feedback_note: false}, %{feedback: false}] do
        assert queued(Runner.step(with_feedback(), pos(3, nil, 2), :request_changes, facts)) ==
                 {"implement-changes", 2, 0, 1}
      end

      plain = stage([wf("plan-the-build"), loop([wf("implement-changes"), wf("review-changes")])])

      assert queued(
               Runner.step(plain, pos(2, nil, 2), :request_changes, %{
                 feedback: true,
                 feedback_note: true
               })
             ) == {"implement-changes", 1, 0, 1}
    end

    test "Request changes with a note at the gate of a stage with a return key returns the work item" do
      build_id = "st_6ns22c4pav"

      verify =
        stage([
          wf("triage-review", %{"when" => @feedback}),
          wf("verify-a-ticket", %{"return" => %{"stage" => build_id}})
        ])

      assert %{state: :done, actions: [{:return, ^build_id}]} =
               Runner.step(verify, pos(2, nil, 1), :request_changes, %{
                 earlier: %{build_id => "Build"},
                 feedback: true,
                 feedback_note: true
               })
    end

    test "feedback starts the first entry with no check of the workflows first" do
      facts = %{
        feedback: true,
        feedback_noted: true,
        undeclared: ["plan-the-build"],
        escalation_answer: true
      }

      # A workflow after the first that the harness does not list holds nothing back.
      for event <- [{:another_round, :round_limit}, :answered] do
        assert queued(Runner.step(with_feedback(), pos(2, 1, 3), event, facts)) ==
                 {"triage-review", 0, nil, 1}
      end

      # A first workflow that the harness does not list waits, at the first entry.
      outcome =
        Runner.step(with_feedback(), pos(2, 1, 3), {:another_round, :round_limit}, %{
          feedback: true,
          feedback_noted: true,
          undeclared: ["triage-review"]
        })

      assert outcome == %{
               state: :waiting_workflow,
               position: pos(0, nil, 1),
               actions: []
             }
    end

    test "a stopped run's workflow runs again while its condition is met, as before" do
      gated = stage([wf("capture-demo", %{"when" => %{"input" => "demo"}}), wf("b")])

      assert queued(
               Runner.step(gated, pos(0, nil, 1), {:another_round, :run_stopped}, %{
                 counted: ["demo"]
               })
             ) == {"capture-demo", 0, nil, 1}

      # Another round reads the entry's condition again: with no demo it is passed over.
      for cause <- [:run_stopped, :escalate] do
        outcome = Runner.step(gated, pos(0, nil, 1), {:another_round, cause}, %{counted: []})

        assert [{:skip, %{workflow: "capture-demo"}}, {:queue, %{workflow: "b", entry: 1}}] =
                 outcome.actions
      end

      # A stopped triage-review runs again while the feedback is unhandled.
      outcome =
        Runner.step(with_feedback(), pos(0, nil, 1), {:another_round, :run_stopped}, %{
          feedback: true
        })

      assert queued(outcome) == {"triage-review", 0, nil, 1}
    end

    test "feedback_keys/1 is the place of each entry with the condition" do
      assert Runner.feedback_keys(with_feedback()) == [{0, nil, "triage-review"}]

      assert Runner.feedback_keys(
               stage([wf("a"), loop([wf("b"), wf("c", %{"unless" => @feedback})])])
             ) == [{1, 1, "c"}]
    end

    test "a verdict's points with no open blocking finding do not stop the loop at its limit" do
      points = [again("The export has no title."), again("The list does not sort by date.")]

      for result <- [
            {:verdict, :changes_requested, points},
            {:verdict, :changes_requested, nil},
            {:verdict, :changes_requested, []},
            {:verdict, nil, nil}
          ] do
        outcome = Runner.step(with_feedback(), pos(2, 1, 3), {:run, result})
        refute Enum.any?(outcome.actions, &match?({:escalate, _cause, _points}, &1))
      end
    end

    test "at the round limit the point lists the open blocking findings, whatever the verdict" do
      for verdict <- [:changes_requested, nil] do
        ended = {:run, {:verdict, verdict, [again("Of the verdict.")]}}

        assert [{:escalate, :round_limit, [point]}] =
                 Runner.step(with_feedback(), pos(2, 1, 3), ended, @blocking).actions

        assert point ==
                 limit(
                   "The agent used 3 of 3 review rounds, and 1 blocking finding is still open."
                 )
      end

      many = %{
        open_blocking: Enum.to_list(1..25),
        limit_findings: for(i <- 1..25, do: %{severity: "blocking", text: "Point #{i}."})
      }

      outcome = Runner.step(with_feedback(), pos(2, 1, 3), {:run, {:verdict, nil, nil}}, many)

      assert [{:escalate, :round_limit, [%{"text" => text, "findings" => listed}]}] =
               outcome.actions

      assert text =~ "25 blocking findings are still open."
      assert length(listed) == 20
      assert List.last(listed) == %{"severity" => "blocking", "text" => "Point 20."}
    end

    test "the open blocking findings are in the point of a failed check at the round limit" do
      facts = Map.put(@blocking, :failed_checks, ["criteria"])

      assert [{:escalate, :round_limit, [point | checks]}] =
               Runner.step(build(), pos(1, 1, 3), {:run, {:verdict, :passed, nil}}, facts).actions

      assert point ==
               limit("The agent used 3 of 3 review rounds, and 1 blocking finding is still open.")

      assert checks == [stored_no("criteria")]
    end

    test "one open blocking finding, and a loop of one round, use the singular words" do
      ended = {:run, {:verdict, :changes_requested, [again("The export has no title.")]}}
      seq = stage([loop([wf("review-changes")], 1)])

      assert [{:escalate, :round_limit, [point]}] =
               Runner.step(seq, pos(0, 0, 1), ended, @blocking).actions

      assert point ==
               limit("The agent used 1 of 1 review round, and 1 blocking finding is still open.")
    end

    test "accept_to_gate?/3 follows where an accept goes" do
      seq = stage([wf("implement"), loop([wf("capture-demo")])])

      refute Runner.accept_to_gate?(seq, pos(0, nil, 1), %{})
      assert Runner.accept_to_gate?(seq, pos(1, 0, 3), %{})
      assert Runner.accept_to_gate?(seq, pos(2, nil, 3), %{})
    end

    test "entry_name/2 is the entry's name, else its workflow" do
      seq =
        stage([
          wf("plan", %{"name" => "Plan the build"}),
          loop([wf("implement"), wf("review", %{"name" => "Review the change"})])
        ])

      assert Runner.entry_name(seq, pos(0, nil, 1)) == "Plan the build"
      assert Runner.entry_name(seq, pos(1, 0, 1)) == "implement"
      assert Runner.entry_name(seq, pos(1, 1, 1)) == "Review the change"
      assert Runner.entry_name(seq, pos(2, nil, 1)) == nil
    end
  end

  describe "the queued run" do
    test "takes the entry's machine type, else the document's, else default" do
      seq = stage([wf("a", %{"machine" => "large"}), wf("b")])
      [{:queue, a}] = Runner.step(seq, nil, :enter, %{machine: "small"}).actions
      assert a.machine_type == "large"

      [{:queue, b}] =
        Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}, %{machine: "small"}).actions

      assert b.machine_type == "small"

      [{:queue, c}] = Runner.step(seq, pos(0, nil, 1), {:run, {:verdict, :passed, nil}}).actions
      assert c.machine_type == "default"
    end

    test "takes the lower access level of the entry and the declaration, and no time limit" do
      seq = stage([wf("a", %{"time_limit" => "10m", "access" => "read"})])

      [{:queue, spec}] =
        Runner.step(seq, nil, :enter, %{declarations: %{"a" => %{access: :write}}}).actions

      assert spec.access == :read
      refute Map.has_key?(spec, :time_limit)

      seq = stage([wf("a")])

      [{:queue, spec}] =
        Runner.step(seq, nil, :enter, %{declarations: %{"a" => %{access: :write}}}).actions

      assert spec.access == :write

      [{:queue, spec}] =
        Runner.step(seq, nil, :enter, %{declarations: %{"a" => %{access: :read}}}).actions

      assert spec.access == :read
    end

    test "limits/3 is the lowered access level of the entry at a position" do
      seq = build()
      declaration = %{access: :write}

      seq =
        put_in(seq, ["sequence"], [
          wf("implement", %{"time_limit" => "1h"}),
          loop([wf("capture-demo", %{"access" => "read"}), wf("fix-demo-findings")])
        ])

      # A time limit an older document has on its entry is not read.
      assert Runner.limits(seq, pos(0, nil, 1), declaration) == %{access: :write}
      assert Runner.limits(seq, pos(1, 0, 2), nil) == %{access: :read}
      assert Runner.limits(seq, pos(1, 1, 2), nil) == %{access: nil}
      assert Runner.limits(seq, pos(2, nil, 2), nil) == nil
    end

    test "limits/3 lowers to write-no-push for an entry of that level, and to read below it" do
      seq = put_in(build(), ["sequence"], [wf("verify", %{"access" => "write-no-push"})])

      assert Runner.limits(seq, pos(0, nil, 1), %{time_limit: nil, access: :write}).access ==
               :write_no_push

      assert Runner.limits(seq, pos(0, nil, 1), nil).access == :write_no_push
      assert Runner.limits(seq, pos(0, nil, 1), %{time_limit: nil, access: :read}).access == :read

      # An entry value the schema does not take counts as read.
      other = put_in(build(), ["sequence"], [wf("verify", %{"access" => "push"})])

      assert Runner.limits(other, pos(0, nil, 1), %{time_limit: nil, access: :write}).access ==
               :read

      [{:queue, spec}] =
        Runner.step(seq, nil, :enter, %{
          declarations: %{"verify" => %{time_limit: nil, access: :write}}
        }).actions

      assert spec.access == :write_no_push
    end

    test "limits/3 takes a declared write-no-push level: an entry with none keeps it, read lowers it" do
      none = put_in(build(), ["sequence"], [wf("verify", %{})])
      read = put_in(build(), ["sequence"], [wf("verify", %{"access" => "read"})])
      same = put_in(build(), ["sequence"], [wf("verify", %{"access" => "write-no-push"})])
      declared = %{time_limit: nil, access: :write_no_push}

      assert Runner.limits(none, pos(0, nil, 1), declared).access == :write_no_push
      assert Runner.limits(same, pos(0, nil, 1), declared).access == :write_no_push
      assert Runner.limits(read, pos(0, nil, 1), declared).access == :read
    end

    test "limits/4 reads for a stage's run whose position has another workflow or no entry" do
      seq =
        put_in(build(), ["sequence"], [
          wf("implement"),
          loop([wf("capture-demo"), wf("fix-demo-findings")])
        ])

      declaration = %{access: :write}

      assert Runner.limits(seq, pos(0, nil, 1), declaration, "lint") == %{access: :read}
      assert Runner.limits(seq, pos(1, 1, 1), declaration, "lint").access == :read

      for {position, stage} <- [{pos(2, nil, 1), seq}, {pos(0, nil, 1), %{}}] do
        assert Runner.limits(stage, position, declaration, "lint") == %{access: :read}
      end
    end

    test "limits/4 leaves a run alone at an entry of its workflow, or with no workflow" do
      seq = put_in(build(), ["sequence"], [wf("implement")])
      declaration = %{access: :write}
      limits = %{access: :write}

      assert Runner.limits(seq, pos(0, nil, 1), declaration, "implement") == limits
      assert Runner.limits(seq, pos(0, nil, 1), declaration, nil) == limits
      assert Runner.limits(seq, pos(1, nil, 1), declaration, nil) == nil
      assert Runner.limits(%{}, pos(0, nil, 1), declaration, nil) == nil
    end
  end

  test "the document's loops and rounds" do
    assert Runner.first_loop(build()) == 1
    assert Runner.last_loop(stage([loop([wf("a")]), wf("b"), loop([wf("c")], 5), wf("d")])) == 2
    assert Runner.last_loop(stage([wf("a")])) == nil
    assert Runner.rounds(build(), 1) == 3
    assert Runner.rounds(build(), 0) == nil
    assert Runner.rounds(stage([%{"loop" => %{"body" => [wf("a")]}}]), 0) == 2
    assert Runner.workflows(build()) == ["implement", "capture-demo", "fix-demo-findings"]
  end
end

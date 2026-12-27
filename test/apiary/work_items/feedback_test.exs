defmodule Apiary.WorkItems.FeedbackTest do
  # The comments that a person writes one at a time and sends together
  # (`Apiary.WorkItems.Feedback`): who reads and writes one that is not sent, the checks of
  # its place (`Apiary.WorkItems.Spot`), and what Send does at Explore, with questions open
  # and at the gates after it, up to what the next run reads (`GET work-item`).
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Explore.{Questions, ReviewComments}
  alias Apiary.Runs.Run
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.{Explore, Feedback, FeedbackDraft, WorkItem}
  alias ApiaryWeb.Contract.RunApi.{Boundary, Wire}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @passed %{"verdict" => "passed"}
  @mp4 <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>

  @page ~s(<!doctype html><html><head><meta charset="utf-8"><title>Cart</title></head>) <>
          ~s(<body><main><p>One gift card</p><button>Pay now</button></main></body></html>)

  @index %{
    "start" => "cart",
    "screens" => [
      %{
        "id" => "cart",
        "title" => "Cart",
        "file" => "cart.html",
        "criteria" => [],
        "links" => []
      }
    ]
  }

  @pay %{"words" => "Pay now", "selector" => "body > main:nth-child(1) > :nth-child(2)"}

  @decided %{
    "question" => "Which store keeps the baskets?",
    "options" => [
      %{"title" => "Redis", "explanation" => "The store the other services use."},
      %{"title" => "Postgres", "explanation" => "The database of the storefront."}
    ],
    "option" => "Redis",
    "reason" => "The other services use Redis."
  }

  # Explore; Shape, which writes the criteria; Build, which starts with triage-review where
  # there is new feedback and has no gate; and Verify, whose return goes to Build.
  setup do
    %{scope: scope} = sign_up_fixture()
    gate = %{"kind" => "person", "approvers" => "members"}

    stage = fn id, name, sequence, outputs, gate ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => for(type <- outputs, do: %{"type" => type, "required" => false}),
        "gate" => gate
      }
    end

    document = %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        stage.(@explore, "Explore", [%{"workflow" => "analyze-request"}], ["proposal"], gate),
        stage.(
          @shape,
          "Shape",
          [%{"workflow" => "write-specification"}],
          ["acceptance-criteria", "mockup"],
          gate
        ),
        stage.(
          @build,
          "Build",
          [
            %{"workflow" => "triage-review", "when" => %{"feedback" => "new"}},
            %{"workflow" => "implement-changes"}
          ],
          [],
          %{"kind" => "none"}
        ),
        stage.(
          @verify,
          "Verify",
          [
            %{
              "workflow" => "verify-a-ticket",
              "return" => %{"stage" => @build, "limit" => 2}
            }
          ],
          ["walkthrough"],
          gate
        )
      ]
    }

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    %{scope: scope}
  end

  ## Helpers

  defp reload(work_item), do: Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp push!(run, type, files) do
    {:ok, version} =
      Artifacts.push({:run, run}, reload(%{id: run.work_item_id}), type, files,
        stage_id: run.stage_id
      )

    version
  end

  defp file(type),
    do: %{filename: "#{type}.md", content_type: "text/markdown", binary: "# #{type}"}

  defp mockup,
    do: [
      %{filename: "screens.json", binary: Jason.encode!(@index)},
      %{filename: "cart.html", binary: @page}
    ]

  defp verdict!(run, verdict \\ @passed),
    do: push!(run, "verdict", [json_file("verdict", verdict)])

  defp at_shape!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    work_item = reload(work_item)
    assert %WorkItem{stage_id: @shape, stage_state: :running} = work_item
    work_item
  end

  defp at_shape_gate!(scope) do
    work_item =
      scope
      |> at_shape!()
      |> end_run!(fn run, _registered ->
        push!(run, "acceptance-criteria", [json_file("acceptance-criteria", criteria_document())])
        push!(run, "mockup", mockup())
        verdict!(run)
      end)

    assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
    work_item
  end

  # Build passes and Verify's run, which `result` ends, brings the work item to its gate.
  defp at_verify_gate!(scope, result \\ fn _run, _registered -> :ok end) do
    work_item = at_shape_gate!(scope)
    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    work_item = work_item |> reload() |> through_build_and_verify!(result)
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
    work_item
  end

  defp through_build_and_verify!(work_item, result \\ fn _run, _registered -> :ok end) do
    work_item
    |> end_run!(fn run, _registered -> verdict!(run) end)
    |> end_run!(fn run, registered ->
      push!(run, "walkthrough", [file("walkthrough")])
      result.(run, registered)
      verdict!(run)
    end)
  end

  defp version(work_item, type), do: Artifacts.newest(work_item, type).public_id

  defp stage(work_item), do: [expect_stage: work_item.stage_id]

  defp add!(scope, work_item, attrs) do
    {:ok, draft} = Feedback.add(scope, work_item, attrs, stage(work_item))
    draft
  end

  # The take in's latest run, as the page reads it.
  defp attempt(work_item),
    do: Explore.current(reload(work_item), DateTime.utc_now()).step.attempt

  defp send_all(scope, work_item, given \\ %{}),
    do:
      Feedback.send_all(
        scope,
        work_item,
        attempt(work_item),
        given,
        stage(work_item)
      )

  defp plan(scope, work_item, given \\ %{}) do
    {:ok, plan} =
      Feedback.plan(scope, work_item, attempt(work_item), given, stage(work_item))

    plan
  end

  defp comments(work_item) do
    case ReviewComments.newest(reload(work_item)) do
      {_version, document} -> ReviewComments.entries(document)
      nil -> []
    end
  end

  defp count_runs(work_item),
    do: Repo.aggregate(from(r in DispatchRun, where: r.work_item_id == ^work_item.id), :count)

  defp requests(work_item),
    do:
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :request_changes,
          order_by: d.inserted_at
      )

  # The notes that the work item's next run reads, as the run API sends them.
  defp sent(work_item) do
    work_item
    |> reload()
    |> Boundary.notes()
    |> Wire.notes()
    |> Jason.encode!()
    |> Jason.decode!()
  end

  defp changed_decision(option \\ "Postgres"),
    do: [%{"id" => "q1", "option" => option, "note" => nil}]

  ## The comments not yet sent

  describe "a comment that is not sent" do
    test "is written, changed and deleted by its author, whose pages hear of it", %{scope: scope} do
      work_item = at_shape_gate!(scope)
      :ok = Feedback.subscribe(scope, work_item)
      id = work_item.public_id

      draft = add!(scope, work_item, %{text: " Name the price rule.\r\nOnce. "})
      assert_received {:feedback_changed, ^id}

      assert %FeedbackDraft{
               text: "Name the price rule.\nOnce.",
               stage_id: @shape,
               take_in: 1,
               version_id: nil,
               spot: nil,
               change_criterion: false
             } = draft

      assert {:ok, %{text: "Name the rule."}} =
               Feedback.change(scope, work_item, draft.public_id, %{text: "Name the rule."})

      assert_received {:feedback_changed, ^id}
      assert [%{text: "Name the rule."}] = Feedback.list(scope, work_item)

      assert Feedback.delete(scope, work_item, draft.public_id) == :ok
      assert_received {:feedback_changed, ^id}
      assert Feedback.list(scope, work_item) == []
      assert Feedback.delete(scope, work_item, draft.public_id) == {:error, :not_found}
      assert comments(work_item) == []
    end

    test "is no other person's, and no other organisation's", %{scope: scope} do
      work_item = at_shape_gate!(scope)
      draft = add!(scope, work_item, %{text: "Name the price rule."})
      %{scope: member} = member_fixture(scope)
      %{scope: outside} = sign_up_fixture()

      assert Feedback.list(member, work_item) == []
      assert Feedback.list(outside, work_item) == []

      for other <- [member, outside] do
        assert Feedback.change(other, work_item, draft.public_id, %{text: "Mine."}) ==
                 {:error, :not_found}

        assert Feedback.delete(other, work_item, draft.public_id) == {:error, :not_found}
      end

      assert Feedback.add(outside, work_item, %{text: "Mine."}, stage(work_item)) ==
               {:error, :not_found}

      assert Feedback.subscribe(outside, work_item) == {:error, :not_found}
      assert send_all(outside, work_item, %{text: "Mine."}) == {:error, :not_found}

      # Another member's Send sends their comments alone.
      assert send_all(member, work_item) == {:error, :nothing_to_send}
      assert [%{text: "Name the price rule."}] = Feedback.list(scope, work_item)
    end

    test "has 1 to 4,000 characters that a run can read", %{scope: scope} do
      work_item = at_shape_gate!(scope)
      longest = String.duplicate("é", 4000)
      assert %{text: ^longest} = add!(scope, work_item, %{text: longest})

      for {text, error} <- [
            {longest <> "é", {:too_long, 4000}},
            {"  \n ", :blank},
            {"Bell \a", :characters}
          ] do
        assert Feedback.add(scope, work_item, %{text: text}, stage(work_item)) ==
                 {:error, {:invalid, %{text: error}}}
      end

      assert {:ok, _work_item} = send_all(scope, work_item)
      assert [%{"text" => ^longest}] = comments(work_item)
    end

    test "is on the stage the page showed, and stays there once the stage is approved", %{
      scope: scope
    } do
      work_item = at_shape_gate!(scope)
      draft = add!(scope, work_item, %{text: "Name the price rule."})
      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      now = reload(work_item)

      assert Feedback.add(scope, now, %{text: "Later."}, expect_stage: @shape) ==
               {:error, :stage_changed}

      assert Feedback.change(scope, now, draft.public_id, %{text: "Later."}) ==
               {:error, :stage_changed}

      assert [%{stage_id: @shape}] = Feedback.list(scope, now)
      assert %{comments: 0, possible: {:error, :nothing_to_send}} = plan(scope, now)

      # Back in Shape, it can be sent.
      now = through_build_and_verify!(now)
      {:ok, _work_item} = Stages.move(scope, now, @shape, nil, expect_stage: @verify)
      now = now |> reload() |> end_run!(fn run, _registered -> verdict!(run) end)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = now
      assert {:ok, _work_item} = send_all(scope, now)
      assert [%{"text" => "Name the price rule."}] = comments(now)
      assert Feedback.list(scope, now) == []
    end
  end

  describe "the place of a comment" do
    test "is a screen, an element, a sentence, a criterion or a file that the version has", %{
      scope: scope
    } do
      work_item = at_shape_gate!(scope)
      mockup = version(work_item, "mockup")
      criteria = version(work_item, "acceptance-criteria")

      long = String.duplicate("word ", 50)

      for {version, spot, kept} <- [
            {mockup, %{"screen" => "cart"}, %{"screen" => "cart"}},
            {mockup, %{"screen" => "cart", "element" => @pay},
             %{"screen" => "cart", "element" => @pay}},
            {mockup, %{"screen" => "cart", "element" => %{@pay | "words" => long}},
             %{
               "screen" => "cart",
               "element" => %{@pay | "words" => long |> String.slice(0, 200) |> String.trim()}
             }},
            {mockup, %{"screen" => "cart", "element" => %{@pay | "words" => "Image"}},
             %{"screen" => "cart", "element" => %{@pay | "words" => "Image"}}},
            {criteria, %{"quote" => " A gift card\n pays. "}, %{"quote" => "A gift card pays."}},
            {criteria, %{"criterion" => "ac-3"}, %{"criterion" => "ac-3"}},
            {criteria, %{"file" => "acceptance-criteria.json"},
             %{"file" => "acceptance-criteria.json"}}
          ] do
        draft = add!(scope, work_item, %{text: "Change it.", version: version, spot: spot})
        assert draft.spot == kept
      end

      for {version, spot} <- [
            {mockup, %{"screen" => "basket"}},
            {mockup, %{"element" => @pay}},
            {mockup,
             %{"screen" => "cart", "element" => %{@pay | "selector" => "body > :nth-child(9)"}}},
            {mockup, %{"screen" => "cart", "element" => %{@pay | "selector" => "main button"}}},
            {mockup, %{"screen" => "cart", "element" => %{@pay | "words" => " "}}},
            {mockup, %{"screen" => "cart", "quote" => "Pay now"}},
            {mockup, %{"criterion" => "ac-3"}},
            {criteria, %{"criterion" => "ac-2"}},
            {criteria, %{"criterion" => "ac-9"}},
            {criteria, %{"screen" => "cart"}},
            {criteria, %{"file" => "ac-3.png"}},
            {criteria, %{"file" => "acceptance-criteria.json", "criterion" => "ac-3"}},
            {criteria, %{"quote" => ""}},
            {criteria, %{}},
            {nil, %{"quote" => "A gift card pays."}}
          ] do
        assert Feedback.add(
                 scope,
                 work_item,
                 %{text: "Change it.", version: version, spot: spot},
                 stage(work_item)
               ) == {:error, {:invalid, :spot}},
               inspect(spot)
      end

      quote = String.duplicate("a", 2001)

      assert Feedback.add(
               scope,
               work_item,
               %{text: "Change it.", version: criteria, spot: %{"quote" => quote}},
               stage(work_item)
             ) == {:error, {:invalid, %{quote: {:too_long, 2000}}}}
    end

    test "loses the characters of the page's text that a review comment refuses", %{
      scope: scope
    } do
      work_item = at_shape_gate!(scope)

      add!(scope, work_item, %{
        text: "Shorter.",
        version: version(work_item, "mockup"),
        spot: %{
          "screen" => "cart",
          "element" => %{@pay | "words" => "Pay\u00AD now\u200E \u00AD please"}
        }
      })

      add!(scope, work_item, %{
        text: "Any amount.",
        version: version(work_item, "acceptance-criteria"),
        spot: %{"quote" => "A gift\u00ADcard\u2028pays.\u202E"}
      })

      # The text a person types is refused when it is added, not at Send.
      assert Feedback.add(scope, work_item, %{text: "Short\u00ADer."}, stage(work_item)) ==
               {:error, {:invalid, %{text: :characters}}}

      assert {:ok, _work_item} = send_all(scope, work_item)

      assert [
               %{"on" => %{"element" => %{"words" => "Pay now please"}}},
               %{"on" => %{"quote" => "A giftcard pays."}}
             ] = comments(work_item)
    end

    test "is in a version of the work item's outputs", %{scope: scope} do
      work_item = at_shape_gate!(scope)
      other = at_shape_gate!(scope)

      for id <- [version(other, "mockup"), "av_0123456789abcdef", "mockup"] do
        assert Feedback.add(scope, work_item, %{text: "Here.", version: id}, stage(work_item)) ==
                 {:error, {:invalid, :version}}
      end
    end

    test "opens a criterion only where the criteria are locked", %{scope: scope} do
      work_item = at_shape_gate!(scope)

      attrs = %{
        text: "Drop it.",
        version: version(work_item, "acceptance-criteria"),
        spot: %{"criterion" => "ac-1"},
        change_criterion: true
      }

      assert Feedback.add(scope, work_item, attrs, stage(work_item)) ==
               {:error, {:invalid, :criteria}}

      work_item = at_verify_gate!(scope)
      attrs = %{attrs | version: version(work_item, "acceptance-criteria")}
      assert %{change_criterion: true} = add!(scope, work_item, attrs)

      assert Feedback.add(
               scope,
               work_item,
               %{attrs | spot: %{"quote" => "A gift card pays."}},
               stage(work_item)
             ) == {:error, {:invalid, :criteria}}
    end
  end

  ## Send

  describe "Send at Explore" do
    test "runs one round with every comment", %{scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      add!(scope, work_item, %{text: "Name the rule.", version: version(work_item, "proposal")})
      add!(scope, work_item, %{text: "Shorter, please."})

      assert %{act: :next_run, comments: 2, noted: true, possible: :ok} = plan(scope, work_item)
      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item, %{text: "And a picture."})
      assert count_runs(work_item) == runs + 1

      assert [
               %{
                 "id" => "c1",
                 "text" => "Name the rule.",
                 "on" => %{"artifact" => "proposal", "version" => 1}
               },
               %{"id" => "c2", "text" => "Shorter, please.", "on" => %{"run" => number}},
               %{"id" => "c3", "text" => "And a picture.", "on" => %{"run" => number}}
             ] = comments(work_item)

      assert [%{"comment" => "c1"}, %{"comment" => "c2"}, %{"comment" => "c3"}] = sent(work_item)
      assert Feedback.list(scope, work_item) == []
      assert requests(work_item) == []

      # The Thread has the move.
      assert Enum.any?(
               WorkItems.explore_thread(scope, reload(work_item)),
               &(&1.kind == :answered)
             )
    end

    test "with questions open sends the answers and the comments in one round", %{scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result(["Which basket?"]))
      add!(scope, work_item, %{text: "Ask about the sale too."})
      answers = [%{"id" => "q1", "option" => nil, "note" => "The saved one."}]

      assert %{answers: 1, decisions: 0, comments: 1, possible: :ok} =
               plan(scope, work_item, %{answers: answers})

      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item, %{answers: answers})
      assert count_runs(work_item) == runs + 1

      assert [
               %{"id" => "an_" <> _, "note" => "The saved one."} = answer,
               %{"id" => "rc_" <> _, "note" => "Ask about the sale too.", "comment" => "c1"}
             ] = sent(work_item)

      refute is_map_key(answer, "comment")
      refute is_map_key(answer, "on")
    end
  end

  test "Send with questions open at a later stage runs one round there", %{scope: scope} do
    work_item =
      scope
      |> at_shape!()
      |> end_run!(fn run, registered ->
        push!(run, "mockup", mockup())
        push_output!(run, registered, questions_result(["Which basket?"]))
      end)

    assert %WorkItem{stage_id: @shape, stage_state: :waiting_answers} = work_item

    add!(scope, work_item, %{
      text: "Green.",
      version: version(work_item, "mockup"),
      spot: %{"screen" => "cart"}
    })

    runs = count_runs(work_item)
    assert {:ok, _work_item} = send_all(scope, work_item)
    assert count_runs(work_item) == runs + 1
    assert %DispatchRun{stage_id: @shape} = newest_run(work_item)

    assert %{"stage_id" => @shape, "on" => %{"artifact" => "mockup", "screen" => "cart"}} =
             List.last(sent(work_item))

    assert requests(work_item) == []
  end

  describe "Send at a stage whose run escalated" do
    setup %{scope: scope} do
      work_item = at_shape_gate!(scope)
      {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
      %{work_item: reload(work_item)}
    end

    test "with a question resolves the escalation and gives the run each comment once", %{
      scope: scope,
      work_item: work_item
    } do
      work_item =
        end_run!(work_item, fn run, registered ->
          push_output!(run, registered, questions_result(["Which size?"]))

          verdict!(run, %{
            "verdict" => "escalate",
            "points" => [
              %{"text" => "No size is chosen.", "action" => "answer", "question" => "q1"}
            ]
          })
        end)

      assert %WorkItem{stage_id: @build, stage_state: :waiting_answers} = work_item

      assert %Escalation{resolved_at: nil} =
               escalation = Repo.get_by!(Escalation, stage_id: @build)

      %{number: run} = Repo.get_by!(Run, dispatch_run_id: newest_run(work_item).id)

      add!(scope, work_item, %{
        text: "Make this bigger.",
        version: version(work_item, "mockup"),
        spot: %{"screen" => "cart", "element" => @pay}
      })

      add!(scope, work_item, %{
        text: "Any amount.",
        version: version(work_item, "acceptance-criteria"),
        spot: %{"criterion" => "ac-3"}
      })

      add!(scope, work_item, %{text: "Fewer words."})
      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item)
      assert count_runs(work_item) == runs + 1

      # The escalation keeps no note, so no text of a comment is a note of it.
      assert %Escalation{resolution: :another_round, note: nil} =
               Repo.get!(Escalation, escalation.id)

      assert [
               %{
                 "id" => "rc_" <> _,
                 "kind" => "answer",
                 "note" => "Make this bigger.",
                 "comment" => "c1",
                 "on" => %{"artifact" => "mockup", "screen" => "cart", "element" => @pay}
               },
               %{
                 "id" => "rc_" <> _,
                 "kind" => "answer",
                 "note" => "Any amount.",
                 "comment" => "c2",
                 "on" => %{"artifact" => "acceptance-criteria", "criterion" => "ac-3"}
               },
               %{
                 "id" => "rc_" <> _,
                 "kind" => "answer",
                 "note" => "Fewer words.",
                 "comment" => "c3",
                 "on" => %{"run" => ^run}
               }
             ] = sent(work_item)
    end

    test "with no question is refused; the escalation's note is on nothing", %{
      scope: scope,
      work_item: work_item
    } do
      work_item =
        end_run!(work_item, nil, %{exit_state: "failed", outcome_state: "failed"})

      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      add!(scope, work_item, %{
        text: "Make this bigger.",
        version: version(work_item, "mockup"),
        spot: %{"screen" => "cart", "element" => @pay}
      })

      assert %{possible: {:error, :not_waiting}} = plan(scope, work_item)
      assert send_all(scope, work_item) == {:error, :not_waiting}
      assert [%{text: "Make this bigger."}] = Feedback.list(scope, work_item)

      {:ok, _work_item} =
        Stages.resolve_escalation(scope, work_item, :another_round, "Try again.",
          expect_stage: @build
        )

      assert [%{"id" => "es_" <> _, "kind" => "escalation", "note" => "Try again."} = note] =
               sent(work_item)

      refute is_map_key(note, "comment")
      refute is_map_key(note, "on")
      assert comments(work_item) == []
    end
  end

  describe "Send at a later gate" do
    test "puts every comment in one version and asks for changes once, with no note", %{
      scope: scope
    } do
      work_item = at_shape_gate!(scope)
      mockup = version(work_item, "mockup")
      spot = %{"screen" => "cart", "element" => @pay}

      # Two with the same words: each is a comment and a note.
      for _n <- 1..2,
          do: add!(scope, work_item, %{text: "Green.", version: mockup, spot: spot})

      add!(scope, work_item, %{text: "Fewer screens."})

      assert %{act: :request_changes, comments: 3, noted: true, possible: :ok} =
               plan(scope, work_item)

      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item)
      assert count_runs(work_item) == runs + 1
      assert %DispatchRun{stage_id: @shape} = newest_run(work_item)

      {version, _document} = ReviewComments.newest(reload(work_item))
      assert version.number == 1
      on = Map.merge(%{"artifact" => "mockup", "version" => 1}, spot)

      assert [%{"on" => ^on}, %{"on" => ^on}, %{"on" => %{"run" => _number}}] =
               comments(work_item)

      assert [%GateDecision{note: nil, criteria: []}] = requests(work_item)

      assert [first, second, third, request] = sent(work_item)

      assert %{
               "id" => "rc_" <> _,
               "kind" => "answer",
               "stage_id" => @shape,
               "note" => "Green.",
               "comment" => "c1",
               "on" => ^on
             } = first

      assert %{"note" => "Green.", "comment" => "c2", "on" => ^on} = second
      assert %{"note" => "Fewer screens.", "comment" => "c3"} = third
      assert length(Enum.uniq(for(note <- [first, second, third], do: note["id"]))) == 3

      assert %{"id" => "gd_" <> _, "kind" => "request_changes", "note" => nil, "criteria" => []} =
               request

      refute is_map_key(request, "comment")

      # The next run replies to a comment with a place, for the note that asked for it.
      work_item =
        end_run!(reload(work_item), fn run, registered ->
          reply_as_run!(run, registered)

          {:ok, _version} =
            Artifacts.push({:run, run}, reload(work_item), "mockup", mockup(),
              stage_id: run.stage_id,
              decision: first["id"]
            )

          verdict!(run)
        end)

      assert Enum.all?(comments(work_item), &(&1["state"] == "closed"))
      assert [%{"on" => ^on} | _rest] = comments(work_item)
    end

    test "from Verify starts Build at its feedback step, with the one ticked criterion", %{
      scope: scope
    } do
      work_item = at_verify_gate!(scope)
      criteria = version(work_item, "acceptance-criteria")

      add!(scope, work_item, %{
        text: "Any amount, please.",
        version: criteria,
        spot: %{"criterion" => "ac-3"},
        change_criterion: true
      })

      add!(scope, work_item, %{
        text: "Is this tested?",
        version: criteria,
        spot: %{"criterion" => "ac-1"}
      })

      assert Stages.starts_in(work_item, :request_changes, true) ==
               {:run, "triage-review", "Build"}

      assert {:ok, _work_item} = send_all(scope, work_item)

      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(work_item)

      assert %DispatchRun{workflow: "triage-review", stage_id: @build, state: :waiting} =
               newest_run(work_item)

      assert [%GateDecision{note: nil, criteria: ["ac-3"]}] = requests(work_item)
      notes = sent(work_item)

      assert [%{"kind" => "request_changes", "criteria" => ["ac-3"]}] =
               Enum.filter(notes, &is_map_key(&1, "criteria"))

      assert ["ac-3", "ac-1"] =
               for(%{"on" => %{"criterion" => id}, "stage_id" => @verify} <- notes, do: id)
    end

    test "reaches an output whose artifact is not named main", %{scope: scope} do
      outputs = [
        {"demo-video", "demo", "demo.mp4", @mp4},
        {"screenshot", "checks", "a.png", @png}
      ]

      work_item =
        at_verify_gate!(scope, fn run, _registered ->
          for {type, name, filename, bytes} <- outputs do
            {:ok, _version} =
              Artifacts.push(
                {:run, run},
                reload(%{id: run.work_item_id}),
                type,
                [%{filename: filename, binary: bytes}],
                name: name,
                stage_id: run.stage_id
              )
          end
        end)

      for {type, name, _filename, _bytes} <- outputs do
        id = Artifacts.newest(work_item, type, name).public_id
        add!(scope, work_item, %{text: "Show the #{name} again.", version: id})
      end

      assert {:ok, _work_item} = send_all(scope, work_item)

      on = [
        %{"artifact" => "demo-video", "name" => "demo", "version" => 1},
        %{"artifact" => "screenshot", "name" => "checks", "version" => 1}
      ]

      assert Enum.map(comments(work_item), & &1["on"]) == on
      assert for(%{"on" => on} <- sent(work_item), do: on) == on

      # Build's feedback step replies to both, and the page shows each on its output.
      work_item =
        end_run!(reload(work_item), fn run, registered ->
          reply_as_run!(run, registered)
          verdict!(run)
        end)

      assert [
               %{artifact: "demo-video", name: "demo", version: 1, replies: [%{version: 1}]},
               %{artifact: "screenshot", name: "checks", version: 1, replies: [%{version: 1}]}
             ] = WorkItems.explore(scope, work_item).review_comments
    end

    test "with changed decisions stores both and starts one run", %{scope: scope} do
      work_item =
        at_verify_gate!(scope, fn run, registered ->
          push_decided!(run, registered, [@decided])
        end)

      add!(scope, work_item, %{text: "Show the total."})
      given = %{answers: changed_decision()}

      assert %{act: :request_changes, answers: 0, decisions: 1, comments: 1, possible: :ok} =
               plan(scope, work_item, given)

      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item, given)
      assert count_runs(work_item) == runs + 1

      {_version, questions} = Questions.newest(reload(work_item))

      assert %{"state" => "answered", "answer" => %{"option" => "Postgres"}} =
               Questions.entry(questions, "q1")

      assert ["an_" <> _, "rc_" <> _, "gd_" <> _] = for(note <- sent(work_item), do: note["id"])
      assert [%GateDecision{note: nil}] = requests(work_item)
    end

    test "with only changed decisions runs a round; the decision's option again is nothing", %{
      scope: scope
    } do
      work_item =
        at_verify_gate!(scope, fn run, registered ->
          push_decided!(run, registered, [@decided])
        end)

      assert send_all(scope, work_item, %{answers: changed_decision("Redis")}) ==
               {:error, :nothing_to_send}

      assert %{act: :next_run, decisions: 1, comments: 0, noted: false, possible: :ok} =
               plan(scope, work_item, %{answers: changed_decision()})

      runs = count_runs(work_item)
      assert {:ok, _work_item} = send_all(scope, work_item, %{answers: changed_decision()})
      assert count_runs(work_item) == runs + 1
      assert requests(work_item) == []
    end

    test "that is refused keeps the comments and writes nothing", %{scope: scope} do
      work_item = at_verify_gate!(scope)
      criteria = version(work_item, "acceptance-criteria")

      draft =
        add!(scope, work_item, %{
          text: "Drop it.",
          version: criteria,
          spot: %{"criterion" => "ac-3"},
          change_criterion: true
        })

      runs = count_runs(work_item)

      # The criterion is removed before the Send.
      document =
        criteria_document(%{
          "criteria" =>
            for criterion <- criteria_document()["criteria"] do
              if criterion["id"] == "ac-3",
                do: Map.put(criterion, "removed", %{"reason" => "Out."}),
                else: criterion
            end
        })

      run = live_stage_run!(work_item)
      push!(run, "acceptance-criteria", [json_file("acceptance-criteria", document)])

      run
      |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
      |> Repo.update!()

      assert send_all(scope, work_item) == {:error, {:invalid, :criteria}}
      assert [%{id: id}] = Feedback.list(scope, work_item)
      assert id == draft.id
      assert comments(work_item) == []
      assert requests(work_item) == []
      assert count_runs(work_item) == runs + 1
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)
    end

    test "while a run that reads notes is going gives it the comments and starts no run", %{
      scope: scope
    } do
      work_item =
        at_verify_gate!(scope, fn run, registered ->
          push_decided!(run, registered, [@decided])
        end)

      starts_fixture(scope.workspace, [
        %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      ])

      runs = count_runs(work_item)
      add!(scope, work_item, %{text: "Show the total."})
      assert {:ok, _work_item} = send_all(scope, work_item)
      assert count_runs(work_item) == runs + 1
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = reload(work_item)

      # The run goes on: the next comment goes to it.
      work_item = reload(work_item)
      add!(scope, work_item, %{text: "And the tax."})
      assert %{act: :request_changes, possible: :ok} = plan(scope, work_item)
      assert {:ok, _work_item} = send_all(scope, work_item)
      assert count_runs(work_item) == runs + 1

      assert ["Show the total.", "And the tax."] =
               for(%{"comment" => _id, "note" => note} <- sent(work_item), do: note)

      # A changed decision waits for the run.
      add!(scope, work_item, %{text: "And the date."})
      given = %{answers: changed_decision()}
      assert %{possible: {:error, :running}} = plan(scope, work_item, given)
      assert send_all(scope, work_item, given) == {:error, :running}
      assert [%{text: "And the date."}] = Feedback.list(scope, work_item)
    end

    test "takes what is typed and not added, or names what it refuses and keeps all", %{
      scope: scope
    } do
      work_item = at_shape_gate!(scope)
      draft = add!(scope, work_item, %{text: "Name the rule."})
      change = %{id: draft.public_id, text: "Name the price rule.", change_criterion: false}
      new = %{text: "Bigger.", version: version(work_item, "mockup"), spot: %{"screen" => "cart"}}

      for {given, refused} <- [
            {%{changes: [%{change | id: "fd_gone"}]}, {:form, "fd_gone", :not_found}},
            {%{changes: [%{change | change_criterion: true}], new: new},
             {:form, draft.public_id, {:invalid, :criteria}}},
            {%{changes: [change], new: %{new | version: "av_gone"}},
             {:form, nil, {:invalid, :version}}},
            {%{changes: [change], new: %{new | spot: %{"screen" => "gone"}}},
             {:form, nil, {:invalid, :spot}}},
            {%{text: "And the date.", about: %{version: "av_gone", spot: nil}},
             {:invalid, :version}}
          ] do
        assert send_all(scope, work_item, given) == {:error, refused}
        assert [%{text: "Name the rule."}] = Feedback.list(scope, work_item)
        assert comments(work_item) == []
      end

      about = Map.delete(new, :text)
      given = %{changes: [change], new: new, text: "And the date.", about: about}
      assert %{comments: 3, possible: :ok} = plan(scope, work_item, given)
      assert {:ok, _work_item} = send_all(scope, work_item, given)
      assert Feedback.list(scope, work_item) == []

      assert [
               %{"text" => "Name the price rule."},
               %{"text" => "Bigger.", "on" => on},
               %{"text" => "And the date.", "on" => on}
             ] = comments(work_item)

      assert %{"artifact" => "mockup", "screen" => "cart"} = on
    end

    test "asks for the stage's approvers", %{scope: scope} do
      work_item = at_shape_gate!(scope)
      %{scope: member} = member_fixture(scope)
      document = Processes.current(scope.workspace).document

      stages =
        for stage <- document["stages"] do
          if stage["id"] == @shape,
            do: put_in(stage, ["gate", "approvers"], %{"members" => [scope.user.id]}),
            else: stage
        end

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      assert Feedback.add(member, work_item, %{text: "Mine."}, stage(work_item)) ==
               {:error, :not_approver}

      assert %{possible: {:error, :not_approver}} = plan(member, work_item, %{text: "Mine."})
      assert send_all(member, work_item, %{text: "Mine."}) == {:error, :not_approver}
    end
  end

  describe "Send at the gate of a stage that ran no agent" do
    # Shape's sequence is `sequence`, and Explore's gate `explore_gate`.
    defp shape!(scope, sequence, explore_gate) do
      document = Processes.current(scope.workspace).document

      stages =
        for stage <- document["stages"] do
          case stage["id"] do
            @explore -> %{stage | "gate" => explore_gate}
            @shape -> %{stage | "sequence" => sequence}
            _other -> stage
          end
        end

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    end

    defp person, do: %{"kind" => "person", "approvers" => "members"}

    defp quiet_gate!(scope) do
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
      work_item = reload(work_item)
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      assert count_runs(work_item) == 1
      work_item
    end

    # Where the work item is and what its newest run reads.
    defp after_request(work_item) do
      run = newest_run(work_item)

      %{
        place: Map.take(reload(work_item), [:stage_id, :stage_state]),
        run: Map.take(run, [:stage_id, :workflow, :attempt, :state]),
        notes: for(note <- sent(work_item), do: Map.drop(note, ["id", "at", "by"]))
      }
    end

    test "the stage's comments are the note of Request changes, for the same run", %{scope: scope} do
      for sequence <- [
            [%{"workflow" => "write-specification", "when" => %{"feedback" => "new"}}],
            []
          ] do
        shape!(scope, sequence, person())

        asked = quiet_gate!(scope)

        {:ok, _asked} =
          Stages.request_changes(scope, asked, "Shorter.\n\nIn euros.", nil, stage(asked))

        work_item = quiet_gate!(scope)
        add!(scope, work_item, %{text: "Shorter."})

        assert %{act: :request_changes, comments: 2, possible: :ok} =
                 plan(scope, work_item, %{text: "In euros."})

        assert {:ok, _work_item} = send_all(scope, work_item, %{text: "In euros."})

        assert after_request(work_item) == after_request(asked)
        assert comments(work_item) == []
        assert Feedback.list(scope, work_item) == []
      end
    end

    test "is refused where the note is too long, and keeps the comments", %{scope: scope} do
      shape!(scope, [], person())
      work_item = quiet_gate!(scope)
      add!(scope, work_item, %{text: String.duplicate("a", 4000)})

      assert send_all(scope, work_item, %{text: "And."}) ==
               {:error, {:invalid, %{text: {:too_long, 4000}}}}

      assert [_comment] = Feedback.list(scope, work_item)
      assert requests(work_item) == []
    end

    test "where Explore's proposal still waits: the comments go to the stage, and nothing asks for a new proposal",
         %{scope: scope} do
      shape!(scope, [], %{"kind" => "none"})
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result()) |> reload()
      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      assert Explore.current(work_item, DateTime.utc_now()).status == :confirm

      assert %{act: :request_changes, possible: :ok} = plan(scope, work_item, %{text: "Shorter."})
      assert {:ok, _work_item} = send_all(scope, work_item, %{text: "Shorter."})
      assert [%GateDecision{note: "Shorter."}] = requests(work_item)
    end
  end

  test "where a gate of none left the proposal behind and the stage waits, Send is not possible",
       %{scope: scope} do
    document = Processes.current(scope.workspace).document

    stages =
      for stage <- document["stages"] do
        case stage["id"] do
          @explore -> %{stage | "gate" => %{"kind" => "none"}}
          @shape -> %{stage | "inputs" => [%{"type" => "spec", "required" => true}]}
          _other -> stage
        end
      end

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result()) |> reload()
    assert %WorkItem{stage_id: @shape, stage_state: :waiting_inputs} = work_item

    assert %{possible: {:error, :not_waiting}} = plan(scope, work_item, %{text: "Shorter."})
    assert send_all(scope, work_item, %{text: "Shorter."}) == {:error, :not_waiting}
  end

  test "a comment that no run answered is open, whichever stage wrote what it is on", %{
    scope: scope
  } do
    work_item =
      at_verify_gate!(scope, fn run, registered -> push_decided!(run, registered, [@decided]) end)

    starts_fixture(scope.workspace, [
      %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
    ])

    assert %{open: 0} = plan(scope, work_item)

    add!(scope, work_item, %{
      text: "Name the currency.",
      version: version(work_item, "acceptance-criteria"),
      spot: %{"criterion" => "ac-3"}
    })

    add!(scope, work_item, %{text: "Show the total."})
    assert {:ok, _work_item} = send_all(scope, work_item)
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item = reload(work_item)
    assert %{open: 2, comments: 0, reopened: 0} = plan(scope, work_item)
  end

  test "a comment that a reply opened again counts; one that no run answered does not", %{
    scope: scope
  } do
    work_item = at_shape_gate!(scope)

    add!(scope, work_item, %{text: "Fewer screens.", version: version(work_item, "mockup")})
    {:ok, _work_item} = send_all(scope, work_item)

    # A run that replies to nothing leaves the comment open.
    work_item = end_run!(reload(work_item), fn run, _registered -> verdict!(run) end)
    assert %{reopened: 0, possible: {:error, :nothing_to_send}} = plan(scope, work_item)
    assert send_all(scope, work_item) == {:error, :nothing_to_send}

    add!(scope, work_item, %{text: "Fewer words."})
    {:ok, _work_item} = send_all(scope, work_item)

    work_item =
      end_run!(reload(work_item), fn run, registered ->
        reply_as_run!(run, registered)
        verdict!(run)
      end)

    assert %{reopened: 0} = plan(scope, work_item)

    {:ok, _work_item} =
      WorkItems.reply(scope, work_item, attempt(work_item), "c1", "Still too many.")

    assert %{act: :next_run, comments: 0, reopened: 1, noted: true, possible: :ok} =
             plan(scope, work_item)

    runs = count_runs(work_item)
    assert {:ok, _work_item} = send_all(scope, work_item)
    assert count_runs(work_item) == runs + 1
  end

  test "a comment written before its round has no id and tells the run what it is on", %{
    scope: scope
  } do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _work_item} = WorkItems.review_comment(scope, work_item, 1, "Name the rule.")
    {:ok, _work_item} = WorkItems.send_review_comments(scope, reload(work_item), 1)

    assert [%{"id" => nil, "kind" => "answer", "comment" => "c1", "on" => on}] =
             for(%{"note" => "Name the rule."} = note <- sent(work_item), do: note)

    assert %{"artifact" => "proposal", "version" => 1} = on
  end

  test "a reply to a closed comment tells the run which comment it is", %{scope: scope} do
    work_item = at_verify_gate!(scope)

    add!(scope, work_item, %{
      text: "Any amount, please.",
      version: version(work_item, "acceptance-criteria"),
      spot: %{"criterion" => "ac-3"}
    })

    {:ok, _work_item} = send_all(scope, work_item)

    # Build's feedback step replies, and the work item comes back to Verify's gate.
    work_item =
      work_item
      |> reload()
      |> end_run!(fn run, registered ->
        reply_as_run!(run, registered)
        verdict!(run)
      end)
      |> through_build_and_verify!()

    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
    assert %{possible: {:error, :nothing_to_send}} = plan(scope, work_item)
    {:ok, _work_item} = WorkItems.reply(scope, work_item, attempt(work_item), "c1", "Not yet.")
    assert %{reopened: 1, possible: :ok} = plan(scope, work_item)
    assert {:ok, _work_item} = send_all(scope, work_item)

    on = %{"artifact" => "acceptance-criteria", "version" => 1, "criterion" => "ac-3"}

    assert [
             %{"id" => "rc_" <> _rest, "note" => "Any amount, please.", "on" => ^on},
             %{"id" => nil, "kind" => "answer", "note" => "Not yet.", "on" => ^on}
           ] = for(%{"comment" => "c1"} = note <- sent(work_item), do: note)

    # The next run's reply closes the comment again.
    end_run!(reload(work_item), fn run, registered ->
      reply_as_run!(run, registered)
      verdict!(run)
    end)

    assert [%{"id" => "c1", "state" => "closed", "replies" => [_run, _person, _again]}] =
             comments(work_item)
  end
end

defmodule ApiaryWeb.WorkItemLive.GateChangesTest do
  # The comparison of two versions of the acceptance criteria that the gate card shows
  # under a changed version (`GateChanges.compare/2`), and the mark for each reader.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Apiary.Artifacts.Verification
  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.GateChanges

  @ac1 %{"id" => "ac-1", "text" => "A member cancels a booking.", "check" => "Demo: Cancel one"}

  defp criteria(list), do: Verification.criteria(%{"summary" => "Bookings.", "criteria" => list})

  defp compare(earlier, new), do: GateChanges.compare(criteria(earlier), criteria(new))

  test "a changed text with a changed check: both texts, then both checks" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours.", "check" => "Demo: Try 25 and 23"}
    new = %{"id" => "ac-2", "text" => "Up to 12 hours.", "check" => "Demo: Try 11"}

    assert compare([@ac1, earlier], [@ac1, new]) ==
             {:ok,
              %{
                changes: [
                  %{
                    id: "ac-2",
                    kind: :text,
                    earlier: "Up to 24 hours.",
                    new: "Up to 12 hours.",
                    earlier_check: "Demo: Try 25 and 23",
                    new_check: "Demo: Try 11",
                    reason: nil
                  }
                ],
                unchanged: ["ac-1"]
              }}
  end

  test "a changed text with the same check: no check line" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours.", "check" => "Demo: Try it"}
    new = %{"id" => "ac-2", "text" => "Up to 12 hours.", "check" => "Demo: Try it"}

    assert {:ok, %{changes: [change], unchanged: ["ac-1"]}} =
             compare([@ac1, earlier], [@ac1, new])

    assert %{kind: :text, earlier_check: nil, new_check: nil} = change
  end

  test "a changed check alone: the text once, then both checks" do
    earlier = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 13"}
    new = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 11"}

    assert compare([earlier], [new]) ==
             {:ok,
              %{
                changes: [
                  %{
                    id: "ac-5",
                    kind: :check,
                    earlier: nil,
                    new: "Up to 12 hours.",
                    earlier_check: "Demo: Try 13",
                    new_check: "Demo: Try 11",
                    reason: nil
                  }
                ],
                unchanged: []
              }}
  end

  test "an added criterion: its text and its check" do
    added = %{"id" => "ac-4", "text" => "The court is free.", "check" => "Demo: Open the page"}

    assert compare([@ac1], [@ac1, added]) ==
             {:ok,
              %{
                changes: [
                  %{
                    id: "ac-4",
                    kind: :added,
                    earlier: nil,
                    new: "The court is free.",
                    earlier_check: nil,
                    new_check: "Demo: Open the page",
                    reason: nil
                  }
                ],
                unchanged: ["ac-1"]
              }}
  end

  test "a removed criterion: its earlier text and the reason, no check" do
    live = %{"id" => "ac-3", "text" => "An email confirms it.", "check" => "Demo: Read the inbox"}
    removed = Map.put(live, "removed", %{"reason" => "The club sends no emails yet."})

    assert compare([@ac1, live], [@ac1, removed]) ==
             {:ok,
              %{
                changes: [
                  %{
                    id: "ac-3",
                    kind: :removed,
                    earlier: "An email confirms it.",
                    new: nil,
                    earlier_check: nil,
                    new_check: nil,
                    reason: "The club sends no emails yet."
                  }
                ],
                unchanged: ["ac-1"]
              }}
  end

  test "the changes and the unchanged ids follow the new version's order" do
    two = %{"id" => "ac-2", "text" => "Two.", "check" => "Demo: Check two"}
    three = %{"id" => "ac-3", "text" => "Three.", "check" => "Demo: Check three"}
    four = %{"id" => "ac-4", "text" => "Four.", "check" => "Demo: Check four"}

    assert {:ok, %{changes: changes, unchanged: ["ac-3", "ac-1"]}} =
             compare([@ac1, two, three], [three, %{two | "text" => "Two again."}, four, @ac1])

    assert ["ac-2", "ac-4"] = Enum.map(changes, & &1.id)
  end

  test "unchanged criteria, a removed criterion kept as it was, are no change" do
    removed = %{
      "id" => "ac-3",
      "text" => "Gone.",
      "check" => "Demo: No",
      "removed" => %{"reason" => "R."}
    }

    assert compare([@ac1, removed], [@ac1, removed]) == :none
  end

  test "the cases with no text show the mark only" do
    live = %{"id" => "ac-3", "text" => "Three.", "check" => "Demo: Check three"}
    removed = Map.put(live, "removed", %{"reason" => "R."})

    # A criterion that the new version leaves out.
    assert compare([@ac1, live], [@ac1]) == :none
    # A removed criterion that is live again.
    assert compare([removed], [live]) == :none
    # A removed criterion whose reason changed.
    assert compare([removed], [Map.put(live, "removed", %{"reason" => "S."})]) == :none
    # A criterion added as removed.
    assert compare([@ac1], [@ac1, removed]) == :none
    # An id twice in one version.
    assert compare([@ac1], [@ac1, %{@ac1 | "text" => "Again."}]) == :none
    # A document that is not acceptance criteria.
    assert GateChanges.compare(nil, criteria([@ac1])) == :none

    assert GateChanges.compare(criteria([@ac1]), Verification.criteria(%{"text" => "# AC"})) ==
             :none
  end

  # Rich text as words, its bold parts between "**".
  defp words(pieces) when is_list(pieces), do: Enum.map_join(pieces, &words/1)
  defp words({:b, inner}), do: "**#{words(inner)}**"
  defp words(text) when is_binary(text), do: text

  test "the line of what to do contains the controls the card shows, and none with no text" do
    assert words(GateChanges.action(:request, :you, 3, [:approve, :changes])) ==
             "Check that these 3 changes to the acceptance criteria match your request, then pick **Approve** or **Request changes**."

    assert words(GateChanges.action(:request, {:name, "sam"}, 3, [:approve, :changes])) ==
             "Check that these 3 changes to the acceptance criteria match sam's request, then pick **Approve** or **Request changes**."

    assert words(GateChanges.action(:request, :you, 1, [:approve, :changes])) ==
             "Check that this change to the acceptance criteria matches your request, then pick **Approve** or **Request changes**."

    assert words(GateChanges.action(:request, {:name, "sam"}, 1, [:approve, :changes])) ==
             "Check that this change to the acceptance criteria matches sam's request, then pick **Approve** or **Request changes**."

    assert words(GateChanges.action(:request, :member, 3, [:approve, :changes])) ==
             "Check that these 3 changes to the acceptance criteria match a member's request, then pick **Approve** or **Request changes**."

    assert words(GateChanges.action(:request, :you, 3, [:changes])) ==
             "Check that these 3 changes to the acceptance criteria match your request. If they do not, pick **Request changes**."

    assert words(GateChanges.action(:request, {:name, "sam"}, 1, [:changes])) ==
             "Check that this change to the acceptance criteria matches sam's request. If it does not, pick **Request changes**."

    assert GateChanges.action(:request, :you, 3, [:form]) == nil
    assert GateChanges.action(:request, :you, 3, [:approve]) == nil
    assert GateChanges.action(:request, :you, 3, []) == nil
  end

  test "the block of a check that alone changed: the text once, then the two checks" do
    earlier = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 13"}
    new = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 11"}
    {:ok, compared} = compare([@ac1, earlier], [@ac1, new])

    html =
      render_component(&GateChanges.changes/1,
        id: "gate-criteria",
        lead: GateChanges.action(:request, :you, length(compared.changes), [:approve, :changes]),
        lead_id: "gate-criteria-action",
        changes: compared.changes,
        unchanged: compared.unchanged,
        mark: GateChanges.mark(:request, :you)
      )

    doc = LazyHTML.from_fragment(html)

    lines =
      doc
      |> LazyHTML.query("#gate-criteria-ac-5 p")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))

    assert lines == [
             "AC-5 · Changed on your request",
             "Text: Up to 12 hours.",
             "Earlier check: Demo: Try 13",
             "New check: Demo: Try 11"
           ]

    assert doc |> LazyHTML.query("#gate-criteria-action") |> LazyHTML.text() ==
             "Check that this change to the acceptance criteria matches your request, then pick Approve or Request changes."

    assert doc |> LazyHTML.query("#gate-criteria-unchanged") |> LazyHTML.text() |> String.trim() ==
             "AC-1 is unchanged."

    assert doc |> LazyHTML.query("#gate-criteria-ac-5-earlier") |> Enum.to_list() == []
    assert doc |> LazyHTML.query("#gate-criteria-ac-5-new") |> Enum.to_list() == []
  end

  # The acceptance criteria schema requires a check, so a pushed version always has one;
  # `Verification.criteria/1` reads a criterion with none as a check of nil.
  test "a criterion with no check: its two texts, and the mark alone where a check comes " <>
         "or goes" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours."}
    new = %{"id" => "ac-2", "text" => "Up to **12** hours."}
    {:ok, compared} = compare([@ac1, earlier], [@ac1, new])

    assert compared.changes == [
             %{
               id: "ac-2",
               kind: :text,
               earlier: "Up to 24 hours.",
               new: "Up to **12** hours.",
               earlier_check: nil,
               new_check: nil,
               reason: nil
             }
           ]

    html =
      render_component(&GateChanges.changes/1,
        id: "gate-criteria",
        changes: compared.changes,
        unchanged: compared.unchanged,
        mark: GateChanges.mark(:request, :you)
      )

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#gate-criteria-ac-2 p")
           |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" "))) == [
             "AC-2 · Changed on your request",
             "Earlier: Up to 24 hours.",
             "New: Up to 12 hours."
           ]

    # A check that comes or goes, and an added criterion with no check.
    assert compare([earlier], [Map.put(new, "check", "Try 11.")]) == :none
    assert compare([Map.put(earlier, "check", "Try 25.")], [new]) == :none
    assert compare([@ac1], [@ac1, new]) == :none
  end

  # On a page, a stage's gate lists each change it reads, so the change's frame is one of
  # the gate's, with no source; an input frame with a source and a mark is drawn here.
  test "a frame's caption with the run that made the version, then the mark" do
    html =
      render_component(&WorkItemComponents.output_frame/1,
        id: "frame",
        number: 1,
        output: %{
          type: "build-report",
          name: "main",
          version: 2,
          open: false,
          read: :unread,
          kind: :output,
          source: %{stage: "Build", attempt: 2, run: 7},
          changed: GateChanges.mark(:request, :you)
        }
      )

    doc = LazyHTML.from_fragment(html)

    assert doc |> LazyHTML.query("#frame-s .q-xp-cap") |> LazyHTML.text() |> String.split() ==
             String.split("Version 2 · from Build, attempt 2 · Changed on your request")

    assert doc
           |> LazyHTML.query("#frame-changed.text-warning")
           |> LazyHTML.text()
           |> String.trim() ==
             "Changed on your request"
  end

  test "two unchanged criteria: one line for both" do
    two = %{"id" => "ac-2", "text" => "Two.", "check" => "Demo: Check two"}
    five = %{@ac1 | "id" => "ac-5"}

    {:ok, compared} =
      compare([@ac1, two, five], [@ac1, %{two | "text" => "Two again."}, five])

    assert compared.unchanged == ["ac-1", "ac-5"]

    html =
      render_component(&GateChanges.changes/1,
        id: "gate-criteria",
        changes: compared.changes,
        unchanged: compared.unchanged,
        mark: GateChanges.mark(:request, :member)
      )

    doc = LazyHTML.from_fragment(html)

    assert doc |> LazyHTML.query("#gate-criteria-unchanged") |> LazyHTML.text() |> String.trim() ==
             "AC-1 and AC-5 are unchanged."

    assert doc |> LazyHTML.query("#gate-criteria-ac-2 .text-warning") |> LazyHTML.text() ==
             "Changed on a member's request"
  end

  test "the mark for the reader who asked, another reader, and an account that is gone" do
    assert GateChanges.mark(:request, :you) == "Changed on your request"
    assert GateChanges.mark(:request, {:name, "sam"}) == "Changed on sam's request"
    assert GateChanges.mark(:request, :member) == "Changed on a member's request"
  end

  test "the mark after an answer or a comment of Run another round, by the decision's id" do
    assert GateChanges.of("an_0123456789abcdef") == :answer
    assert GateChanges.of("rc_0123456789abcdef") == :comment

    for id <- ["gd_0123456789abcdef", "es_0123456789abcdef", "an_x", nil],
        do: assert(GateChanges.of(id) == :request)

    assert GateChanges.mark(:answer, :you) == "Changed after your answer"
    assert GateChanges.mark(:answer, {:name, "sam"}) == "Changed after sam's answer"
    assert GateChanges.mark(:comment, :you) == "Changed after your comment"
    assert GateChanges.mark(:comment, {:name, "sam"}) == "Changed after sam's comment"

    # An account that is gone: a member's answer, comment or request.
    assert GateChanges.mark(:answer, :member) == "Changed after a member's answer"
    assert GateChanges.mark(:comment, :member) == "Changed after a member's comment"
    assert GateChanges.mark(:request, :member) == "Changed on a member's request"
  end

  test "the line of what to do reads \"your answer\" or \"your comment\" by what asked for the changes" do
    for {of, word} <- [answer: "answer", comment: "comment"] do
      assert words(GateChanges.action(of, :you, 3, [:approve, :changes])) ==
               "Check that these 3 changes to the acceptance criteria match your #{word}, then pick **Approve** or **Request changes**."

      assert words(GateChanges.action(of, {:name, "sam"}, 1, [:approve, :changes])) ==
               "Check that this change to the acceptance criteria matches sam's #{word}, then pick **Approve** or **Request changes**."

      assert words(GateChanges.action(of, :member, 3, [:approve, :changes])) ==
               "Check that these 3 changes to the acceptance criteria match a member's #{word}, then pick **Approve** or **Request changes**."

      assert words(GateChanges.action(of, :you, 1, [:changes])) ==
               "Check that this change to the acceptance criteria matches your #{word}. If it does not, pick **Request changes**."

      assert words(GateChanges.action(of, {:name, "sam"}, 3, [:changes])) ==
               "Check that these 3 changes to the acceptance criteria match sam's #{word}. If they do not, pick **Request changes**."

      assert words(GateChanges.action(of, :member, 1, [:changes])) ==
               "Check that this change to the acceptance criteria matches a member's #{word}. If it does not, pick **Request changes**."

      assert GateChanges.action(of, :you, 3, [:approve]) == nil
    end

    # A request for changes and an escalation keep "request".
    assert words(GateChanges.action(:request, :member, 1, [:changes])) ==
             "Check that this change to the acceptance criteria matches a member's request. If it does not, pick **Request changes**."
  end

  describe "note_lines/4" do
    # A page question with a run's decision: `changed` the kind, made by run `run`, its
    # reason the record's sentence.
    defp decided(number, changed, about, opts \\ []) do
      %{
        number: number,
        text: "Question #{number}?",
        about: about,
        follows: [],
        state: Keyword.get(opts, :state, :decided),
        decision: %{
          option: "A",
          reason: "Sentence #{number}.",
          run: Keyword.get(opts, :run, 7),
          changed: changed
        }
      }
    end

    @ac2 %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-2"}
    @ac3 %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-3"}
    @change %{id: "ac-2", kind: :text, earlier: "Old.", new: "New."}
    @other_change %{id: "ac-2", kind: :text, earlier: "Other old.", new: "Other new."}

    defp lines(questions) do
      compared = %{"main" => [@change], "mobile" => [@other_change]}
      GateChanges.note_lines(questions, MapSet.new([7]), compared, fn q -> "#q#{q.number}" end)
    end

    test "one line per record of the runs given, with its sentence, in the questions' order" do
      lines =
        lines([
          decided(1, "check", @ac3),
          decided(2, "lock", %{"work_item" => true}),
          decided(3, nil, @ac3),
          decided(4, "check", @ac3, run: 3),
          decided(5, "check", @ac3, state: :withdrawn)
        ])

      assert Enum.map(lines, &{&1.number, &1.text, &1.path, &1.change}) == [
               {1, "Sentence 1.", "#q1", nil},
               {2, "Sentence 2.", "#q2", nil}
             ]
    end

    test "Earlier and New come from about, whatever the kind" do
      for kind <- ["criterion", "check", "answer", "already_met", "lock"] do
        assert [%{text: "Sentence 1.", change: @change}] = lines([decided(1, kind, @ac2)])
        assert [%{change: nil}] = lines([decided(1, kind, @ac3)])
      end
    end

    test "a record about a second criteria artifact shows that artifact's change" do
      mobile = %{@ac2 | "name" => "mobile"}

      assert [%{change: @change}, %{change: @other_change}, %{change: nil}] =
               lines([
                 decided(1, "criterion", @ac2),
                 decided(2, "criterion", mobile),
                 decided(3, "criterion", %{@ac2 | "name" => "tablet"})
               ])
    end

    test "the list shows each record's sentence and no words of its own" do
      html =
        render_component(&GateChanges.note/1,
          id: "note",
          lines: lines([decided(1, "already_met", @ac3), decided(2, "lock", @ac3)])
        )

      assert html =~ "Sentence 1."
      assert html =~ "Sentence 2."
      refute html =~ "AC-3"
    end

    test "no line, no list" do
      assert String.trim(render_component(&GateChanges.note/1, id: "note", lines: [])) == ""
    end
  end
end

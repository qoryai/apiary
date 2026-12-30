defmodule ApiaryWeb.WorkItemLive.GateChangesTest do
  # The comparison of two versions of the acceptance criteria (`GateChanges.compare/2`), the
  # mark and the changed words that a criterion's row shows at a gate
  # (`GateChanges.marked/1`), and the mark for each reader.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Apiary.Artifacts.Verification
  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.RichText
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
              [
                %{
                  id: "ac-2",
                  kind: :text,
                  earlier: "Up to 24 hours.",
                  new: "Up to 12 hours.",
                  earlier_check: "Demo: Try 25 and 23",
                  new_check: "Demo: Try 11",
                  reason: nil
                }
              ]}
  end

  test "a changed text with the same check: no check line" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours.", "check" => "Demo: Try it"}
    new = %{"id" => "ac-2", "text" => "Up to 12 hours.", "check" => "Demo: Try it"}

    assert {:ok, [change]} =
             compare([@ac1, earlier], [@ac1, new])

    assert %{kind: :text, earlier_check: nil, new_check: nil} = change
  end

  test "a changed check alone: the text once, then both checks" do
    earlier = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 13"}
    new = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 11"}

    assert compare([earlier], [new]) ==
             {:ok,
              [
                %{
                  id: "ac-5",
                  kind: :check,
                  earlier: nil,
                  new: "Up to 12 hours.",
                  earlier_check: "Demo: Try 13",
                  new_check: "Demo: Try 11",
                  reason: nil
                }
              ]}
  end

  test "an added criterion: its text and its check" do
    added = %{"id" => "ac-4", "text" => "The court is free.", "check" => "Demo: Open the page"}

    assert compare([@ac1], [@ac1, added]) ==
             {:ok,
              [
                %{
                  id: "ac-4",
                  kind: :added,
                  earlier: nil,
                  new: "The court is free.",
                  earlier_check: nil,
                  new_check: "Demo: Open the page",
                  reason: nil
                }
              ]}
  end

  test "a removed criterion: its earlier text and the reason, no check" do
    live = %{"id" => "ac-3", "text" => "An email confirms it.", "check" => "Demo: Read the inbox"}
    removed = Map.put(live, "removed", %{"reason" => "The club sends no emails yet."})

    assert compare([@ac1, live], [@ac1, removed]) ==
             {:ok,
              [
                %{
                  id: "ac-3",
                  kind: :removed,
                  earlier: "An email confirms it.",
                  new: nil,
                  earlier_check: nil,
                  new_check: nil,
                  reason: "The club sends no emails yet."
                }
              ]}
  end

  test "the changes follow the new version's order" do
    two = %{"id" => "ac-2", "text" => "Two.", "check" => "Demo: Check two"}
    three = %{"id" => "ac-3", "text" => "Three.", "check" => "Demo: Check three"}
    four = %{"id" => "ac-4", "text" => "Four.", "check" => "Demo: Check four"}

    assert {:ok, changes} =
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

  # The words of `GateChanges.words/2`, each part as text.
  defp words(earlier, new) do
    case GateChanges.words(Markdown.inline(earlier), Markdown.inline(new)) do
      {:rewritten, _earlier, _new} -> :rewritten
      parts -> for {kind, text} <- parts, do: {kind, RichText.plain_text(text)}
    end
  end

  test "the changed words of a text, in any language, and a marked part as one word" do
    assert words("Up to 24 hours before.", "Up to 12 hours before.") ==
             [eq: " Up to", del: " 24", ins: " 12", eq: " hours before."]

    assert words("予約 は 24 時間 前", "予約 は 12 時間 前") ==
             [eq: " 予約 は", del: " 24", ins: " 12", eq: " 時間 前"]

    # Scripts written without spaces between the words.
    assert words("会員は24時間前まで予約を取り消せます。", "会員は12時間前まで予約を取り消せます。") ==
             [eq: " 会員は", del: "24", ins: "12", eq: "時間前まで予約を取り消せます。"]

    assert words("ยกเลิกภายในสองวัน", "ยกเลิกภายในสามวัน") ==
             [eq: " ยกเลิกภายในส", del: "อง", ins: "าม", eq: "วัน"]

    assert words("See `a b`, then\n**stop** here.", "Now see `a c`, then **stop** here.") ==
             [
               del: " See",
               ins: " Now see",
               eq: " ",
               del: "a b",
               ins: "a c",
               eq: ", then stop here."
             ]

    assert words("One two.", "One  two.") == [eq: " One two."]
  end

  test "a text of which less than half of the words stayed was written anew" do
    assert words("One two three four.", "One two or three.") ==
             [eq: " One two", del: " three four.", ins: " or three."]

    assert words("One two three four.", "One of them.") == :rewritten
    # Half of the words are there, and too few stand in the same order.
    assert words("a b c d e f", "f e d") == :rewritten
    # A text that only grew keeps all of its words.
    assert words("One.", "One. Two. Three. Four.") == [eq: " One.", ins: " Two. Three. Four."]
  end

  # Not a limit of the page: a text of the longest criterion, all of it other words.
  test "the comparison of two long texts ends" do
    long = fn from -> Enum.map_join(1..1000, " ", &<<rem(&1 * from, 26) + ?a>>) end
    {time, _words} = :timer.tc(fn -> words(long.(7), long.(11)) end)
    assert time < 2_000_000
  end

  defp marked(versions) do
    GateChanges.marked(for {list, mark} <- versions, do: {list && criteria(list), mark})
  end

  test "each criterion has the mark of the version that changed it" do
    two = %{"id" => "ac-2", "text" => "Up to 24 hours.", "check" => "Demo: Try 25"}
    three = %{"id" => "ac-3", "text" => "Within 5 minutes.", "check" => "Demo: Wait"}
    four = %{"id" => "ac-4", "text" => "On a small window.", "check" => "Demo: Look"}

    two_new = %{two | "text" => "Up to 12 hours."}
    three_new = %{three | "check" => "Demo: Wait and look"}
    four_new = %{four | "text" => "On a very small window."}
    one_new = %{@ac1 | "text" => "Any member cancels a booking."}

    # Two requests of the reader, then an answer of another, then a run of no one's note.
    assert [
             {"ac-1", "Changed by Qory"},
             {"ac-2", "Changed on your request"},
             {"ac-3", "Changed on your request"},
             {"ac-4", "Changed after sam's answer"}
           ] ==
             [
               {[@ac1, two, three, four], nil},
               {[@ac1, two_new, three, four], GateChanges.mark(:request, :you)},
               {[@ac1, two_new, three_new, four], GateChanges.mark(:request, :you)},
               {[@ac1, two_new, three_new, four_new], GateChanges.mark(:answer, {:name, "sam"})},
               {[one_new, two_new, three_new, four_new], GateChanges.by_qory()}
             ]
             |> marked()
             |> Enum.map(&{&1.id, &1.mark})

    # A version that could not be read: the next one has its changes.
    assert [%{id: "ac-2", mark: "Changed after your answer"}] =
             marked([
               {[@ac1, two], nil},
               {nil, GateChanges.mark(:request, :you)},
               {[@ac1, two_new], GateChanges.mark(:answer, :you)}
             ])

    # A change taken back is none, nor is one version.
    assert marked([{[two], nil}, {[two_new], "Later"}, {[two], "Last"}]) == []
    assert marked([{[two], nil}]) == []
  end

  defp lines(change) do
    html =
      render_component(&GateChanges.marked_words/1, words: change.text) <>
        render_component(&GateChanges.change_lines/1, id: "row", change: change)

    doc = LazyHTML.from_fragment("<p>#{String.replace(html, "<div", "</p><div", global: false)}")

    text = fn node -> node |> LazyHTML.text() |> String.split() |> Enum.join(" ") end
    {doc, doc |> LazyHTML.query("p, summary") |> Enum.map(text) |> Enum.reject(&(&1 == ""))}
  end

  defp change(earlier, new) do
    [change] = marked([{[@ac1 | earlier], nil}, {[@ac1 | new], "Changed on your request"}])
    change
  end

  test "a row's lines: a changed check is marked as the text is" do
    earlier = %{"id" => "ac-5", "text" => "Up to 12 hours.", "check" => "Demo: Try 13"}
    new = %{earlier | "check" => "Demo: Try 11"}

    {doc, lines} = lines(change([earlier], [new]))

    assert lines == [
             "Up to 12 hours.",
             "Changed on your request",
             "Check: Demo: Try Removed: 13 Added: 11"
           ]

    assert doc |> LazyHTML.query("#row-check del.q-word-del") |> LazyHTML.text() == "Removed: 13"
    assert doc |> LazyHTML.query("#row-check ins.q-word-ins") |> LazyHTML.text() == "Added: 11"
  end

  test "a row's lines: a new criterion with its check, and a removed one with the reason" do
    three = %{"id" => "ac-3", "text" => "An email confirms it.", "check" => "Demo: Read it"}
    removed = Map.put(three, "removed", %{"reason" => "The club sends **no** emails yet."})

    assert {_doc,
            ["An email confirms it.", "New · Changed on your request", "Check: Demo: Read it"]} =
             lines(change([], [three]))

    assert {doc,
            [
              "Removed: An email confirms it.",
              "Removed · Changed on your request",
              "The club sends no emails yet."
            ]} = lines(change([three], [removed]))

    assert doc |> LazyHTML.query("#row-reason b") |> LazyHTML.text() == "no"
  end

  test "a row's lines: a text written anew, with the earlier one folded" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours before.", "check" => "Demo: Try"}
    new = %{earlier | "text" => "The rule of the club counts."}

    {doc, lines} = lines(change([earlier], [new]))

    assert lines == [
             "The rule of the club counts.",
             "Earlier",
             "Up to 24 hours before.",
             "Changed on your request"
           ]

    assert doc |> LazyHTML.query("details#row-earlier:not([open])") |> Enum.count() == 1
  end

  # The acceptance criteria schema requires a check, so a pushed version always has one;
  # `Verification.criteria/1` reads a criterion with none as a check of nil.
  test "a criterion with no check: its two texts, and no change where a check comes or goes" do
    earlier = %{"id" => "ac-2", "text" => "Up to 24 hours."}
    new = %{"id" => "ac-2", "text" => "Up to **12** hours."}

    assert {:ok, [%{kind: :text, earlier_check: nil, new_check: nil}]} =
             compare([@ac1, earlier], [@ac1, new])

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

  describe "note_lines/4" do
    # A page question with a run's decision: `changed` the kind, made by run `run`, its
    # `option` what changed and its `reason` why.
    defp decided(number, changed, about, opts \\ []) do
      %{
        number: number,
        text: "Question #{number}?",
        about: about,
        follows: [],
        state: Keyword.get(opts, :state, :decided),
        decision: %{
          option: Keyword.get(opts, :option, "Change #{number}."),
          reason: Keyword.get(opts, :reason, "Reason #{number}."),
          run: Keyword.get(opts, :run, 7),
          changed: changed
        }
      }
    end

    @ac2 %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-2"}
    @ac3 %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-3"}
    @change %{id: "ac-2", kind: :text, earlier: "Old.", new: "New."}
    @other_change %{id: "ac-2", kind: :text, earlier: "Other old.", new: "Other new."}

    defp note(questions) do
      compared = %{"main" => [@change], "mobile" => [@other_change]}
      GateChanges.note_lines(questions, MapSet.new([7]), compared, fn q -> "#q#{q.number}" end)
    end

    test "one line per record of the runs given, with what changed, in the questions' order" do
      lines =
        note([
          decided(1, "check", @ac3),
          decided(2, "lock", %{"work_item" => true}),
          decided(3, nil, @ac3),
          decided(4, "check", @ac3, run: 3),
          decided(5, "check", @ac3, state: :withdrawn)
        ])

      assert Enum.map(lines, &{&1.number, &1.text, &1.path, &1.change}) == [
               {1, "Change 1.", "#q1", nil},
               {2, "Change 2.", "#q2", nil}
             ]
    end

    test "the change comes from about, whatever the kind" do
      for kind <- ["criterion", "check", "answer", "already_met", "lock"] do
        assert [%{text: "Change 1.", change: @change}] = note([decided(1, kind, @ac2)])
        assert [%{change: nil}] = note([decided(1, kind, @ac3)])
      end
    end

    test "a record about a second criteria artifact shows that artifact's change" do
      mobile = %{@ac2 | "name" => "mobile"}

      assert [%{change: @change}, %{change: @other_change}, %{change: nil}] =
               note([
                 decided(1, "criterion", @ac2),
                 decided(2, "criterion", mobile),
                 decided(3, "criterion", %{@ac2 | "name" => "tablet"})
               ])
    end

    test "the list has what changed, not why, and a link to the row of a changed criterion" do
      met = [option: "AC-3 was already met.", reason: "The product already does this."]

      html =
        render_component(&GateChanges.note/1,
          id: "note",
          lines: note([decided(1, "already_met", @ac3, met), decided(2, "criterion", @ac2)]),
          row: &"#row-#{&1.id}"
        )

      doc = LazyHTML.from_fragment(html)
      text = fn id -> doc |> LazyHTML.query(id) |> LazyHTML.text() |> String.split() end

      assert text.("#note-1") == ["AC-3", "was", "already", "met."]
      assert text.("#note-2") == ["Change", "2.", "·", "AC-2"]
      assert doc |> LazyHTML.query("#note-2-row") |> LazyHTML.attribute("href") == ["#row-ac-2"]
      refute html =~ "The product already does this."
      refute html =~ "Old."
    end
  end
end

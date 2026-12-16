defmodule Apiary.Stages.OrderTest do
  use ExUnit.Case, async: true

  alias Apiary.Stages.Order

  @conflicts %{
    "id" => "conflicts",
    "workflow" => "workflow-one",
    "when" => %{"event" => "change.conflicted"},
    "round_limit" => 3
  }
  @notes %{
    "id" => "notes",
    "workflow" => "workflow-two",
    "when" => %{"feedback" => "new"},
    "round_limit" => 3
  }
  @checks %{
    "id" => "checks",
    "workflow" => "workflow-three",
    "when" => %{"event" => "change.checks_failed"},
    "round_limit" => 2
  }
  @out_of_date %{
    "id" => "out-of-date",
    "when" => %{"event" => "change.out_of_date"},
    "round_limit" => 2
  }
  @list [@conflicts, @notes, @checks, @out_of_date]

  @next %{entry: 1, loop_entry: nil, round: 1}
  @qory_conflict %{kind: "change.conflicted", key: nil, handled_on: nil, entry_id: nil}

  # The round count reads the list sessions of `sessions`, unless `counted` is given.
  defp input(overrides \\ []) do
    sessions = Keyword.get(overrides, :sessions, [])

    Map.merge(
      %{
        facts: [],
        base: :current,
        base_red: false,
        entries: @list,
        started_for: :stage,
        sessions: [],
        counted: Enum.filter(sessions, &(&1.source == :list)),
        next_entry: @next,
        shared_run: true
      },
      Map.new(overrides)
    )
  end

  defp fact(entry, opts \\ []) do
    %{
      kind: Keyword.get(opts, :kind, kind(entry)),
      key: Keyword.get(opts, :key, "key-1"),
      handled_on: Keyword.get(opts, :handled_on),
      entry_id: entry["id"]
    }
  end

  defp kind(%{"when" => %{"event" => kind}}), do: kind
  defp kind(%{"when" => %{"feedback" => "new"}}), do: "feedback"

  defp stage_session, do: %{source: :stage, list_entry_id: nil}

  defp list_session(entry, opts \\ []) do
    %{
      source: :list,
      list_entry_id: entry["id"],
      still_open: Keyword.get(opts, :still_open, false)
    }
  end

  describe "a red base" do
    test "passes over the records of an event entry, not a note's" do
      facts = [fact(@conflicts), fact(@notes), fact(@checks)]
      assert Order.next(input(facts: facts, base_red: true)) == {:list, @notes}
      assert Order.next(input(facts: [fact(@checks)], base_red: true)) == {:stage, @next}
      held = input(facts: [fact(@checks)], base_red: true, next_entry: nil)
      assert Order.next(held) == :end
    end

    test "keeps the round count of an entry it passes over" do
      assert Order.still_open?(input(facts: [fact(@checks)], base_red: true), "checks")
    end

    test "leaves qory's conflict its entry" do
      assert Order.next(input(base: :conflicted, base_red: true)) == {:list, @conflicts}
    end
  end

  describe "the sources" do
    test "a list entry comes before the stage" do
      assert Order.next(input(facts: [fact(@notes)])) == {:list, @notes}
    end

    test "a list entry comes before the end" do
      assert Order.next(input(facts: [fact(@notes)], next_entry: nil)) == {:list, @notes}
    end

    test "the stage continues before the end" do
      assert Order.next(input()) == {:stage, @next}
    end

    test "the run ends with nothing due" do
      assert Order.next(input(next_entry: nil)) == :end
    end

    test "list entries rank in list order, not in the order of their facts" do
      facts = [fact(@checks), fact(@notes)]
      assert Order.next(input(facts: facts)) == {:list, @notes}

      assert Order.next(input(facts: facts, entries: [@checks, @notes])) == {:list, @checks}
    end

    test "the round-limit question comes before the stage" do
      sessions = List.duplicate(list_session(@notes, still_open: true), 3)
      facts = [fact(@notes, key: "key-4")]

      assert Order.next(input(facts: facts, sessions: sessions)) ==
               {:ask, %{entry: @notes, facts: facts, count: 3}}
    end
  end

  describe "a list session's result" do
    test "an event entry's fact still open after its session counts toward the limit" do
      # The fact stays open and not handled, so the request after the session marks it
      # still open, and @checks (round_limit 2) runs again, then asks.
      facts = [fact(@checks)]
      one = [list_session(@checks)]
      assert Order.still_open?(input(started_for: :list, facts: facts, sessions: one), "checks")

      one = [list_session(@checks, still_open: true)]

      assert Order.next(input(started_for: :list, facts: facts, sessions: one)) ==
               {:list, @checks}

      assert Order.next(input(started_for: :list, facts: [], sessions: one)) == :end

      two = one ++ [list_session(@checks, still_open: true)]

      assert Order.next(input(started_for: :list, facts: facts, sessions: two)) ==
               {:ask, %{entry: @checks, facts: facts, count: 2}}
    end
  end

  describe "facts" do
    test "a handled fact stays handled after a base merge" do
      sessions = [list_session(@conflicts)]
      facts = [fact(@conflicts, handled_on: "v2")]

      assert Order.next(input(facts: facts, sessions: sessions, base: :merged)) ==
               {:stage, @next}
    end

    test "a new key of a handled kind is due" do
      facts = [fact(@checks, handled_on: "v2"), fact(@checks, key: "key-2")]

      assert Order.next(input(facts: facts, sessions: [list_session(@checks)])) ==
               {:list, @checks}
    end

    test "a fact whose kind no entry names starts nothing" do
      facts = [%{kind: "change.review_commented", key: "c1", handled_on: nil, entry_id: nil}]
      assert Order.next(input(facts: facts)) == {:stage, @next}
    end

    test "a fact naming an entry removed from the list starts nothing" do
      facts = [%{kind: "change.checks_failed", key: "k", handled_on: nil, entry_id: "gone"}]
      assert Order.next(input(facts: facts)) == {:stage, @next}
    end

    test "two open facts of one entry run one session, and the question shows both" do
      facts = [fact(@checks, key: "key-1"), fact(@checks, key: "key-2")]
      assert Order.next(input(facts: facts)) == {:list, @checks}

      sessions = List.duplicate(list_session(@checks, still_open: true), 2)

      assert Order.next(input(facts: facts, sessions: sessions)) ==
               {:ask, %{entry: @checks, facts: facts, count: 2}}
    end

    test "an entry with no workflow is passed over" do
      facts = [fact(@out_of_date), fact(@notes)]
      assert Order.next(input(facts: facts, entries: [@out_of_date, @notes])) == {:list, @notes}
      assert Order.next(input(facts: [fact(@out_of_date)], base: nil)) == {:stage, @next}
    end

    test "an empty list runs the stage" do
      assert Order.next(input(entries: [])) == {:stage, @next}
    end
  end

  describe "qory's conflicted" do
    test "is an open change.conflicted fact, ranked by the list" do
      assert Order.next(input(base: :conflicted)) == {:list, @conflicts}

      assert Order.next(input(base: :conflicted, facts: [fact(@notes)])) == {:list, @conflicts}

      entries = [@notes, @conflicts]

      assert Order.next(input(base: :conflicted, facts: [fact(@notes)], entries: entries)) ==
               {:list, @notes}
    end

    test "is due even when the adapter's record of the conflict is handled" do
      facts = [fact(@conflicts, handled_on: "v2")]
      sessions = [list_session(@conflicts)]

      assert Order.next(input(base: :conflicted, facts: facts, sessions: sessions)) ==
               {:list, @conflicts}
    end

    test "with no entry for the kind, the run asks a person at once" do
      entries = [@notes, @checks]

      assert Order.next(input(base: :conflicted, entries: entries, facts: [fact(@notes)])) ==
               {:ask, %{entry: nil, facts: [@qory_conflict], count: 0}}
    end

    test "with an empty list, the run asks a person at once" do
      assert Order.next(input(base: :conflicted, entries: [])) ==
               {:ask, %{entry: nil, facts: [@qory_conflict], count: 0}}
    end

    test "an entry for the kind with no workflow counts as no entry" do
      entry = %{"id" => "conflicts", "when" => %{"event" => "change.conflicted"}}

      assert Order.next(input(base: :conflicted, entries: [entry, @notes])) ==
               {:ask, %{entry: nil, facts: [@qory_conflict], count: 0}}
    end
  end

  describe "the round count" do
    test "adds 1 for each session after which the entry's fact was still open" do
      # @checks has round_limit 2: two sessions in a row run, then a question.
      facts = [fact(@checks, key: "key-3")]
      assert Order.next(input(facts: facts)) == {:list, @checks}

      one = [list_session(@checks, still_open: true)]
      assert Order.next(input(facts: facts, sessions: one)) == {:list, @checks}

      two = one ++ [list_session(@checks, still_open: true)]

      assert Order.next(input(facts: facts, sessions: two)) ==
               {:ask, %{entry: @checks, facts: facts, count: 2}}
    end

    test "a request with none breaks the row" do
      # Three notes, each handled before the next arrived: each starts at 0.
      sessions = [
        list_session(@notes, still_open: false),
        list_session(@notes, still_open: false),
        list_session(@notes, still_open: false)
      ]

      assert Order.next(input(facts: [fact(@notes, key: "key-4")], sessions: sessions)) ==
               {:list, @notes}

      sessions = [
        list_session(@checks, still_open: true),
        list_session(@checks, still_open: false),
        list_session(@checks, still_open: true)
      ]

      assert Order.next(input(facts: [fact(@checks)], sessions: sessions)) == {:list, @checks}
    end

    test "counts qory's conflicted again" do
      sessions = List.duplicate(list_session(@conflicts, still_open: true), 2)
      assert Order.next(input(base: :conflicted, sessions: sessions)) == {:list, @conflicts}

      sessions = sessions ++ [list_session(@conflicts, still_open: true)]

      assert Order.next(input(base: :conflicted, sessions: sessions)) ==
               {:ask,
                %{
                  entry: @conflicts,
                  facts: [%{@qory_conflict | entry_id: "conflicts"}],
                  count: 3
                }}
    end

    test "counts only the entry's list sessions" do
      sessions = [
        list_session(@notes, still_open: true),
        list_session(@notes, still_open: true),
        list_session(@notes, still_open: true)
      ]

      assert Order.next(input(base: :conflicted, sessions: sessions)) == {:list, @conflicts}
    end

    test "counts the sessions of `counted`, whatever ran in the run" do
      facts = [fact(@checks)]
      row = list_session(@checks, still_open: true)

      assert Order.next(input(facts: facts, sessions: [row, row], counted: [])) ==
               {:list, @checks}

      assert Order.next(input(facts: facts, sessions: [], counted: [row, row])) ==
               {:ask, %{entry: @checks, facts: facts, count: 2}}
    end

    test "an entry at its limit asks before a lower entry runs" do
      facts = [fact(@notes), fact(@checks)]
      sessions = List.duplicate(list_session(@notes, still_open: true), 3)

      assert Order.next(input(facts: facts, sessions: sessions)) ==
               {:ask, %{entry: @notes, facts: [fact(@notes)], count: 3}}
    end

    test "still_open? reads the entry's open facts that are not handled" do
      facts = [fact(@notes, handled_on: "v2"), fact(@checks)]
      refute Order.still_open?(input(facts: facts), "notes")
      assert Order.still_open?(input(facts: facts), "checks")
      assert Order.still_open?(input(base: :conflicted), "conflicts")
      refute Order.still_open?(input(base: :merged), "conflicts")
    end
  end

  describe "a stage" do
    test "with shared_run continues after a stage session" do
      assert Order.next(input(sessions: [stage_session()])) == {:stage, @next}
    end

    test "without shared_run runs its own entry first, then ends" do
      assert Order.next(input(shared_run: false)) == {:stage, @next}
      assert Order.next(input(shared_run: false, sessions: [stage_session()])) == :end
    end

    test "without shared_run, a run started for a list entry runs no stage entry" do
      sessions = [list_session(@conflicts)]
      facts = [fact(@conflicts, handled_on: "v2")]

      assert Order.next(
               input(shared_run: false, started_for: :list, sessions: sessions, facts: facts)
             ) == :end

      assert Order.next(input(shared_run: false, started_for: :list)) == :end
    end

    test "with shared_run, a run started for a list entry ends after its list sessions" do
      # An out-of-date run whose merge was clean: the entry has no workflow, nothing runs.
      assert Order.next(input(started_for: :list, facts: [fact(@out_of_date)], base: :merged)) ==
               :end

      # A run for failing checks.
      sessions = [list_session(@checks)]
      facts = [fact(@checks, handled_on: "v2")]

      assert Order.next(input(started_for: :list, sessions: sessions, facts: facts)) == :end
    end
  end
end

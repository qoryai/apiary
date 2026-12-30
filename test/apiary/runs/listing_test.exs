defmodule Apiary.Runs.ListingTest do
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Runs
  alias Apiary.Runs.{Filters, Projector}

  @now ~U[2026-09-20 14:00:00.000000Z]

  setup do
    %{scope: scope_fixture(), other: scope_fixture()}
  end

  # A run that started `ago` seconds before @now, with its labels and one session,
  # projected.
  defp started(scope, labels, ago, extra \\ []) do
    run = run_fixture(scope)
    time = DateTime.add(@now, -ago, :second)

    data =
      started_data(
        Map.merge(
          %{"labels" => labels},
          Map.new(Keyword.take(extra, [:about, :host]), fn {k, v} ->
            {to_string(k), v}
          end)
        )
      )

    session = if runtime = extra[:runtime], do: %{"runtime" => runtime}, else: %{}

    event_fixture(run, 2, "run.started", data, time: time)
    event_fixture(run, 3, "session.started", session_started_data(session), time: time)

    for {egress, n} <- Enum.with_index(Keyword.get(extra, :egress, []), 4) do
      event_fixture(run, n, "run.egress", egress_data(egress),
        time: DateTime.add(time, n, :second)
      )
    end

    if exit = extra[:exit],
      do: event_fixture(run, 50, "run.exited", exit, time: DateTime.add(time, 60, :second))

    {:ok, run} = Projector.project(run)
    run
  end

  # Two ids in the shape Qory Apiary gives a target (`Apiary.PublicId`), for the parse
  # alone, which reads their shape and never the database.
  @tg_a "tg_0123456789abcdef"
  @tg_b "tg_ghjkmnpqrstvwxyz"

  defp shop(system \\ "github.example"), do: %{"forge" => system, "repository" => "acme/shop"}
  defp parse(params), do: Filters.parse(params, :runs)
  defp target_of(scope, system, path), do: Apiary.Targets.get(scope, system, path)

  defp tg(scope, system \\ "github.example", path \\ "acme/shop"),
    do: target_of(scope, system, path).public_id

  defp ids(runs), do: Enum.map(runs, & &1.id)

  describe "Filters" do
    test "unknown values are dropped and the canonical query leaves the defaults out" do
      filters =
        parse(%{
          "group" => "colour",
          "state" => "failed,bogus,lost,failed",
          "target" => @tg_a,
          "task" => "none",
          "since" => "90d",
          "denials" => "yes",
          "sort" => "loudest",
          "per" => "30",
          "page" => "-3",
          "other" => "x"
        })

      assert filters.states == ["failed", "lost"]
      assert filters.target == [@tg_a]
      assert filters.since == "all"
      assert filters.sort == "newest"
      assert filters.per == 50
      refute filters.denials
      assert filters.page == 1

      assert Filters.to_params(filters) == %{"state" => "failed,lost", "target" => @tg_a}

      # A task is an ordinary label, no filter: an old address's `task` is not read, nor
      # named as refused.
      refute Map.has_key?(%Filters{}, :task)
      refute "task" in filters.dropped

      assert Filters.to_params(parse(%{})) == %{}
      assert Filters.to_params(parse(%{"since" => "all"})) == %{}
      refute Filters.any?(parse(%{"sort" => "oldest", "per" => "100", "page" => "2"}))
      assert Filters.any?(parse(%{"since" => "7d"}))
      assert Filters.any?(parse(%{"q" => "checkout"}))
      assert Filters.any?(parse(%{"node" => "build-01"}))
      # The access key is no filter of the runs: an old address's `key` is not read.
      refute Map.has_key?(%Filters{}, :key)
      assert Filters.to_params(parse(%{"key" => "ci-fleet"})) == %{}

      assert Filters.to_params(parse(%{"sort" => "longest", "per" => "100", "q" => " fix "})) ==
               %{"sort" => "longest", "per" => "100", "q" => "fix"}

      # Clearing keeps the order and the page size.
      assert Filters.clear(parse(%{"sort" => "oldest", "per" => "25", "state" => "failed"})) ==
               %{parse(%{}) | sort: "oldest", per: 25}
    end

    test "dates replace the range, are inclusive and are put in order" do
      filters = parse(%{"from" => "2026-09-16", "to" => "2026-09-14", "since" => "1h"})
      assert filters.since == nil
      assert {filters.from, filters.to} == {~D[2026-09-14], ~D[2026-09-16]}

      assert Filters.bounds(filters, @now, "Etc/UTC") ==
               {~U[2026-09-14 00:00:00.000000Z], ~U[2026-09-17 00:00:00.000000Z]}

      # The dates are the reader's days: in Los Angeles (PDT, UTC-7) they start at 07:00 UTC.
      assert Filters.bounds(filters, @now, "America/Los_Angeles") ==
               {~U[2026-09-14 07:00:00.000000Z], ~U[2026-09-17 07:00:00.000000Z]}

      assert Filters.range_label(filters) == "14 Sept 2026 to 16 Sept 2026"
      assert parse(%{"from" => "yesterday"}).since == "all"
      assert Filters.bounds(parse(%{}), @now, "Etc/UTC") == {nil, nil}
    end

    test "a refused value is dropped and named, so the page can say so" do
      filters =
        parse(%{
          "runtime" => ["claude"],
          "host" => String.duplicate("a", 1025),
          "task" => "a\0b",
          "state" => "failed,bogus",
          "since" => "90d",
          "page" => "99999999999999999999",
          "from" => "2026-13-45",
          "q" => String.duplicate("q", 257),
          "per" => "7",
          "zzz" => "ignored"
        })

      assert %{filters | dropped: []} == %{parse(%{"state" => "failed"}) | dropped: []}
      assert Enum.sort(filters.dropped) == ~w(from host page per q runtime since state)
      assert parse(%{"zzz" => "1"}).dropped == []
    end

    test "the states read as five families, and whole families are named as such" do
      assert Enum.map(Filters.families(), & &1.key) ==
               ~w(alive ended_well cancelled paused ended_badly)

      assert Enum.map(Filters.families(), & &1.label) ==
               ["Alive", "Ended well", "Cancelled", "Stopped", "Ended badly"]

      # Every state the filter offers is in exactly one family: the seven, queued and
      # cancelling.
      states = Filters.families() |> Enum.flat_map(& &1.states)
      assert Enum.sort(states) == Enum.sort(Filters.states())

      assert Enum.sort(Filters.states()) ==
               Enum.sort(["cancelling" | Apiary.Runs.Run.shown_states()])

      assert length(states) == length(Enum.uniq(states))

      assert Filters.family_states("alive") == ~w(queued pending running cancelling)
      assert Filters.family_states("ended_well") == ~w(completed)
      assert Filters.family_states("cancelled") == ~w(cancelled)
      assert Filters.family_states("paused") == ~w(paused)
      assert Filters.family_states("ended_badly") == ~w(failed lost)
      assert Filters.family_states("ended") == nil

      for family <- Filters.families() do
        assert Filters.families_of(family.states) == [family.key]
        assert Filters.families_of(Enum.reverse(family.states)) == [family.key]
      end

      assert Filters.families_of(~w(completed cancelled running cancelling pending queued)) ==
               ~w(alive ended_well cancelled)

      assert Filters.families_of(Filters.states()) ==
               ~w(alive ended_well cancelled paused ended_badly)

      # Alive without Queued is no whole family.
      assert Filters.families_of(~w(completed cancelled running pending)) == nil
      assert Filters.families_of(~w(completed failed running pending)) == nil
      assert Filters.families_of(~w(failed)) == nil
      assert Filters.families_of(~w(running completed)) == nil
      assert Filters.families_of(~w(running completed lost)) == nil
      assert Filters.families_of([]) == nil
    end

    test "a family heading in the State section fills its states in, and the URL never names it" do
      on = %{
        "_filter" => "state",
        "_target" => ["family_ended_badly"],
        "family_ended_badly" => "1",
        "state" => ["running"]
      }

      filters = Filters.change(parse(%{"state" => "running"}), on)
      assert filters.states == ~w(running failed lost)
      assert Filters.to_params(filters) == %{"state" => "running,failed,lost"}

      # The page's script has already ticked the family's boxes: the same result.
      ticked = %{on | "state" => ~w(running failed lost)}
      assert Filters.change(parse(%{"state" => "running"}), ticked) == filters

      off = %{
        "_filter" => "state",
        "_target" => ["family_ended_badly"],
        "state" => ~w(running failed lost)
      }

      assert Filters.change(filters, off).states == ["running"]

      # Unticking the last family leaves no state, and no `state=`.
      last = %{"_filter" => "state", "_target" => ["family_ended_well"], "state" => ["completed"]}
      assert Filters.to_params(Filters.change(parse(%{"state" => "completed"}), last)) == %{}

      for f <- [filters, Filters.change(filters, off)], {key, value} <- Filters.to_params(f) do
        refute key =~ "family"
        refute value =~ ~r/family|alive|ended/
      end
    end

    test "the sections that are on or off, the node and the range change the URL alone" do
      f = parse(%{"state" => "failed", "page" => "3"})

      assert Filters.to_params(Filters.change(f, %{"_filter" => "denials", "denials" => "1"})) ==
               %{"state" => "failed", "denials" => "1"}

      assert Filters.change(parse(%{"denials" => "1"}), %{"_filter" => "denials"}).denials ==
               false

      assert Filters.change(f, %{"_filter" => "node", "node" => "build-01"}).node == "build-01"

      assert Filters.change(f, %{"_filter" => "key", "key" => "ci-fleet"}) |> Filters.to_params() ==
               %{"state" => "failed"}

      assert Filters.change(f, %{"_filter" => "since", "since" => "all", "_target" => ["since"]})
             |> Filters.to_params() == %{"state" => "failed"}
    end

    test "what can be stored can be filtered by: 1024 bytes, and no control characters" do
      long = String.duplicate("h", 1024)
      assert parse(%{"host" => long}).host == long
      assert parse(%{"host" => long <> "h"}).host == nil

      for bad <- ["a\0", "a\nb", "\e[0m", "a\x7F", <<255>>] do
        assert %{runtime: nil, dropped: ["runtime"]} = parse(%{"runtime" => bad})
        assert %{q: nil, dropped: ["q"]} = parse(%{"q" => bad})
      end
    end

    test "a target is the id Qory Apiary gives it, several joined by commas, none for no target" do
      assert parse(%{"target" => @tg_a}).target == [@tg_a]
      assert Filters.to_params(parse(%{"target" => @tg_a})) == %{"target" => @tg_a}

      both = parse(%{"target" => "#{@tg_a},#{@tg_b}"})
      assert %{target: [@tg_a, @tg_b], dropped: []} = both
      assert Filters.to_params(both) == %{"target" => "#{@tg_a},#{@tg_b}"}
      # An id given twice is read once.
      assert parse(%{"target" => "#{@tg_a},#{@tg_a}"}).target == [@tg_a]

      assert %{target: :none, dropped: []} = parse(%{"target" => "none"})
      assert Filters.to_params(parse(%{"target" => "none"})) == %{"target" => "none"}

      assert Filters.target_params([@tg_a]) == %{"target" => @tg_a}
      assert Filters.target_params([@tg_a, @tg_b]) == %{"target" => "#{@tg_a},#{@tg_b}"}
      assert Filters.target_params(:none) == %{"target" => "none"}
      assert Filters.target_params(nil) == %{}

      # The section's one value is what the address writes, and reads back the same.
      for target <- [[@tg_a], [@tg_a, @tg_b], :none] do
        value = Filters.target_value(target)
        changed = Filters.change(parse(%{}), %{"_filter" => "target", "target" => value})
        assert changed.target == target
      end
    end

    test "a target's older address, by its system and path, is dropped and named" do
      for params <- [
            %{"system" => "github.example", "target" => "acme/shop"},
            %{"system" => "github.example", "target" => @tg_a},
            %{"system" => "github.example"},
            %{"target" => "acme/shop"},
            %{"target" => "github.example/acme/shop"}
          ] do
        assert %{target: nil, dropped: ["target"]} = filters = parse(params)
        assert Filters.to_params(filters) == %{}
      end
    end

    test "an id not of the shape is dropped and named; the others are kept" do
      assert %{target: [@tg_a], dropped: ["target"]} =
               parse(%{"target" => "#{@tg_a},acme/shop"})

      for bad <- [
            "",
            ",",
            "tg_0123456789ABCDEF",
            "tg_0123456789abcdei",
            "rn_0123456789abcdef",
            "tg_0123456789abcde",
            "tg_0123456789abcdef0",
            "NONE",
            ["tg_0123456789abcdef"],
            %{"a" => "b"}
          ] do
        assert %{target: nil, dropped: ["target"]} = parse(%{"target" => bad})
      end

      # Bytes that are not text are refused, never raised over: the shape is read byte by
      # byte.
      for bad <- [<<255>>, "tg_" <> <<255, 254>> <> "0123456789abcd", @tg_a <> "," <> <<192>>] do
        assert %{dropped: ["target"]} = filters = parse(%{"target" => bad})
        assert filters.target in [nil, [@tg_a]]
      end

      # More ids than a link gives are read up to the most it gives, and the rest named.
      many = for n <- 1..25, do: "tg_" <> String.pad_leading(Integer.to_string(n), 16, "0")
      assert %{target: kept, dropped: ["target"]} = parse(%{"target" => Enum.join(many, ",")})
      assert kept == Enum.take(many, 20)
    end

    test "the workspace's connections are read over at most 90 days, the last fourteen unless set" do
      cx = &Filters.parse(&1, :connections)
      assert %{since: "14d", sort: "denied", dropped: []} = cx.(%{})
      assert Filters.to_params(cx.(%{})) == %{}
      assert %{since: "14d", dropped: ["since"]} = cx.(%{"since" => "all"})
      assert cx.(%{"since" => "90d"}).since == "90d"
      assert cx.(%{"sort" => "recent"}).sort == "recent"
      assert %{sort: "denied", dropped: ["sort"]} = cx.(%{"sort" => "newest"})

      assert {~U[2026-06-22 14:00:00.000000Z], nil} =
               Filters.bounds(cx.(%{"since" => "90d"}), @now, "Etc/UTC")

      wide = cx.(%{"from" => "2020-01-01", "to" => "2026-09-20"})
      assert {wide.from, wide.to} == {~D[2026-06-23], ~D[2026-09-20]}
      assert cx.(%{"from" => "2026-01-01"}).to == ~D[2026-03-31]
      assert parse(%{"from" => "2020-01-01", "to" => "2026-09-20"}).from == ~D[2020-01-01]
    end
  end

  describe "the query" do
    defp query(text, params \\ %{}, opts \\ []),
      do: Filters.apply_query(parse(params), text, opts)

    test "qualifiers set their filters, the other words are the free text" do
      {f, []} =
        query(
          ~s(state:failed,lost repo:#{@tg_a} runtime:"claude code" host:gpu-01 node:build-01 denied:yes checkout totals)
        )

      assert f.states == ~w(failed lost)
      assert f.target == [@tg_a]
      assert f.runtime == "claude code"
      assert f.host == "gpu-01"
      assert f.node == "build-01"
      assert f.denials
      assert f.q == "checkout totals"
      assert f.page == 1
    end

    test "machine: keeps a machine's or a pool's runs, and node:, its older word, still does" do
      {f, []} = query("machine:build-01")
      assert f.node == "build-01"
      assert Filters.to_params(f) == %{"node" => "build-01"}

      {f, []} = query("node:spot-runners")
      assert f.node == "spot-runners"
      assert [%{key: :node, value: "spot-runners"}] = Filters.tokens(f)
    end

    test "machine-type: is a machine type's name, apart from machine:" do
      {f, []} = query("machine-type:large")
      assert {f.machine_type, f.node} == {"large", nil}
      assert Filters.to_params(f) == %{"machine_type" => "large"}
      assert [%{key: :machine_type, value: "large"}] = Filters.tokens(f)
      assert Filters.any?(f)
      assert parse(%{"machine_type" => "large"}).machine_type == "large"
    end

    test "workflow: is a workflow's id" do
      {f, []} = query("workflow:analyze-ticket")
      assert f.workflow == "analyze-ticket"
      assert Filters.to_params(f) == %{"workflow" => "analyze-ticket"}
      assert [%{key: :workflow, value: "analyze-ticket"} = token] = Filters.tokens(f)
      assert token.without.workflow == nil
      assert Filters.any?(f)
      assert parse(%{"workflow" => "analyze-ticket"}).workflow == "analyze-ticket"
      assert "workflow" in parse(%{"workflow" => ""}).dropped
    end

    test "item: is a work item's number, typed with or without #, and nothing else" do
      {f, []} = query("item:3")
      assert f.item == 3
      assert Filters.to_params(f) == %{"item" => "3"}
      assert [%{key: :item, value: "3"}] = Filters.tokens(f)
      assert Filters.any?(f)

      {f, []} = query("item:#12 state:failed")
      assert f.item == 12
      assert f.states == ["failed"]

      for bad <- ["0", "-1", "x", "3.5", "9223372036854775808"] do
        {f, dropped} = query("item:" <> bad)
        assert f.item == nil
        assert dropped != []
      end

      assert parse(%{"item" => "7"}).item == 7
      filters = parse(%{"item" => "0"})
      assert filters.item == nil
      assert "item" in filters.dropped
    end

    test "a qualifier replaces its filter and keeps the others; the free text is what is typed now" do
      {f, []} = query("state:running", %{"state" => "failed", "host" => "a", "q" => "old"})
      assert f.states == ["running"]
      assert f.host == "a"
      assert f.q == nil

      {f, []} = query("", %{"q" => "old", "runtime" => "t"})
      assert Filters.to_params(f) == %{"runtime" => "t"}
    end

    test "a typed task: is free text, as any word whose qualifier the page does not know" do
      {f, []} = query(~s(task:"Fix the build" state:failed))
      assert f.states == ["failed"]
      assert f.q == "task:Fix the build"
      refute Map.has_key?(f, :task)
      assert Filters.tokens(f) |> Enum.map(& &1.key) == [:state]
    end

    test "a state may be a family, words are folded, and the URL says the states" do
      {f, []} = query("state:ended-badly")
      assert f.states == ~w(failed lost)

      {f, []} = query("state:ended-well")
      assert f.states == ~w(completed)

      {f, []} = query("state:cancelled")
      assert f.states == ~w(cancelled)

      {f, []} = query("STATE:Completed,alive")
      assert f.states == ~w(queued pending running cancelling completed)
      assert Filters.to_params(f) == %{"state" => "queued,pending,running,cancelling,completed"}
    end

    test "started: a preset, a day, from, up to, and two days" do
      range = fn text ->
        {f, []} = query("started:" <> text)
        {f.since, f.from, f.to}
      end

      assert range.("7d") == {"7d", nil, nil}
      assert range.("2026-09-01") == {nil, ~D[2026-09-01], ~D[2026-09-01]}
      assert range.(">=2026-09-01") == {nil, ~D[2026-09-01], nil}
      assert range.(">2026-09-01") == {nil, ~D[2026-09-02], nil}
      assert range.("<=2026-09-01") == {nil, nil, ~D[2026-09-01]}
      assert range.("<2026-09-01") == {nil, nil, ~D[2026-08-31]}
      assert range.("2026-09-01..2026-09-07") == {nil, ~D[2026-09-01], ~D[2026-09-07]}
      assert range.("2026-09-01..*") == {nil, ~D[2026-09-01], nil}

      # A date replaces a preset, and the other way round.
      {f, []} = Filters.apply_query(parse(%{"since" => "7d"}), "started:>=2026-09-01")
      assert Filters.to_params(f) == %{"from" => "2026-09-01"}
    end

    test "a known qualifier with a value it cannot read is refused and named; an unknown one is text" do
      {f, refused} =
        query("state:bogus started:>tomorrow denied:perhaps host:a\u0000b foo:bar ticket:#12")

      assert refused == ["state:bogus", "started:>tomorrow", "denied:perhaps", "host:a\u0000b"]
      assert f.q == "foo:bar ticket:#12"
      assert f.states == []

      # A qualifier with nothing after it does nothing.
      assert {%{states: []}, []} = query("state:")

      # Free text too long for a query is refused as a whole.
      {f, [refused]} = query(String.duplicate("x", 300))
      assert f.q == nil
      assert String.ends_with?(refused, "…")
    end

    test "repo: is resolved by the page, and none is the runs without a target" do
      resolve = fn
        "shop" -> [@tg_a]
        "both" -> [@tg_a, @tg_b]
        _none -> nil
      end

      assert {%{target: [@tg_a]}, []} = query("repo:shop", %{}, resolve: resolve)
      assert {%{target: [@tg_a, @tg_b]}, []} = query("repo:both", %{}, resolve: resolve)
      assert {%{target: :none}, []} = query("target:none")

      # A name that names no target is search text: read, never refused, it takes the
      # place of the target before it and stays in the query, never in `target`.
      assert {%{target: {:name, "nowhere"}, q: nil} = f, []} =
               query("repo:nowhere", %{"target" => @tg_b}, resolve: resolve)

      assert Filters.to_params(f) == %{"q" => "target:nowhere"}
      assert Filters.target_params(f.target) == %{"q" => "target:nowhere"}
      assert parse(Filters.to_params(f)) == f

      # The free text beside it is kept after it; a name with a space is quoted.
      {f, []} = query(~s(fix repo:"acme/no where" totals), %{}, resolve: resolve)
      assert %{target: {:name, "acme/no where"}, q: "fix totals"} = f
      assert Filters.to_params(f) == %{"q" => ~s(target:"acme/no where" fix totals)}
      assert parse(Filters.to_params(f)) == f

      # More free text keeps the name; a name or an id typed later takes its place.
      {g, []} = Filters.apply_query(f, "mirror", resolve: resolve)
      assert %{target: {:name, "acme/no where"}, q: "mirror"} = g

      assert {%{target: [@tg_a], q: nil}, []} =
               Filters.apply_query(f, "repo:shop", resolve: resolve)

      assert {%{target: :none}, []} = Filters.apply_query(f, "target:none", resolve: resolve)

      # Its token is the name, and reads back to it; taking it away keeps the free text.
      assert [%{key: :target, value: ~s("acme/no where"), without: without}] = Filters.tokens(f)
      assert without.target == nil and without.q == "fix totals"

      # Without the page, the text is read as ids, else as a name.
      assert {%{target: [@tg_a]}, []} = query("repository:#{@tg_a}")
      assert {%{target: [@tg_a, @tg_b]}, []} = query("repo:#{@tg_a},#{@tg_b}")
      assert {%{target: {:name, "acme/shop"}}, []} = query("repo:acme/shop")
    end

    test "a target's qualifier is target: in every domain, and the words of the page's domain" do
      typed = fn word, kind ->
        {f, []} = Filters.apply_query(Filters.new(kind), "#{word}:#{@tg_a}")
        {f.target, f.q}
      end

      for kind <- [:runs, :connections] do
        for word <- ~w(target repo repository Repository),
            do: assert(typed.(word, kind) == {[@tg_a], nil}, word)

        Gettext.with_locale(ApiaryWeb.Gettext, "en@example", fn ->
          assert typed.("target", kind) == {[@tg_a], nil}

          # The software domain's words are free text in another domain.
          for word <- ~w(repo repository),
              do: assert(typed.(word, kind) == {nil, "#{word}:#{@tg_a}"}, word)
        end)
      end
    end

    test "a name in the query is the target filter only where the address names no target" do
      assert %{target: {:name, "acme/x"}, q: "fix", dropped: []} =
               parse(%{"q" => "fix repo:acme/x"})

      assert %{target: {:name, "acme/x"}} = Filters.parse(%{"q" => "target:acme/x"}, :connections)

      # With a target in the address, or an older one, the word stays free text.
      assert %{target: [@tg_a], q: "target:acme/x"} =
               parse(%{"target" => @tg_a, "q" => "target:acme/x"})

      assert %{target: nil, q: "target:acme/x", dropped: ["target"]} =
               parse(%{"system" => "x", "q" => "target:acme/x"})

      # none, and a word with no value, stay free text; a second name is free text too.
      assert %{target: nil, q: "target:none"} = parse(%{"q" => "target:none"})
      assert %{target: {:name, "a"}, q: "target:b"} = parse(%{"q" => "target:a target:b"})

      # The free text beside a name holds what a query holds; the name what a label holds.
      long = String.duplicate("x", 257)

      assert %{target: {:name, "a"}, q: nil, dropped: ["q"]} =
               parse(%{"q" => "target:a " <> long})

      assert %{target: nil, dropped: ["q"]} = parse(%{"q" => long})
    end

    test "the connections read their own qualifiers" do
      cx = Filters.parse(%{}, :connections)

      {f, []} =
        Filters.apply_query(cx, "decision:denied tools:yes seen:24h host:registry.example cdn")

      assert f.decision == "denied"
      assert f.tools
      assert f.since == "24h"
      assert f.host == "registry.example"
      assert f.q == "cdn"

      # The runs list's qualifiers are text there, and the range is bounded.
      {f, []} = Filters.apply_query(cx, "state:failed")
      assert f.q == "state:failed"
      assert {_f, ["seen:all"]} = Filters.apply_query(cx, "seen:all")
    end

    test "tokens write the filters back as the query, a view's own left out" do
      f =
        parse(%{
          "state" => "failed,timed_out,lost",
          "target" => @tg_a,
          "runtime" => "claude code",
          "from" => "2026-09-01",
          "denials" => "1",
          "q" => "free"
        })

      tokens = Filters.tokens(f)

      assert Enum.map(tokens, &{&1.key, &1.value}) == [
               {:target, @tg_a},
               {:state, "ended_badly"},
               {:runtime, ~s("claude code")},
               {:started, ">=2026-09-01"},
               {:denied, "yes"}
             ]

      assert Enum.all?(tokens, &(&1.without.page == 1))
      assert hd(tokens).without.target == nil
      assert hd(tokens).without.q == "free"

      assert Filters.tokens(f,
               except: [:state, :denied],
               target_text: fn [_id] -> "acme/shop" end
             )
             |> Enum.map(&{&1.key, &1.value}) == [
               {:target, "acme/shop"},
               {:runtime, ~s("claude code")},
               {:started, ">=2026-09-01"}
             ]

      # What a token says reads back to the same filter.
      for token <- tokens do
        {again, []} = Filters.apply_query(token.without, "#{token.key}:#{token.value}")
        assert Filters.same?(again, %{f | q: nil})
      end
    end
  end

  describe "page_runs/3 and its filters" do
    test "reads the scope's workspace only, newest first, every run unless a range is set", %{
      scope: scope,
      other: other
    } do
      old = started(scope, shop(), 9 * 86_400)
      yesterday = started(scope, shop(), 86_400)
      recent = started(scope, shop(), 120)
      _theirs = started(other, shop(), 60)

      assert %{runs: runs, total: 3, page: 1, per: 50} = Runs.page_runs(scope, parse(%{}), @now)
      assert ids(runs) == [recent.id, yesterday.id, old.id]

      assert %{total: 2} = Runs.page_runs(scope, parse(%{"since" => "7d"}), @now)

      assert %{runs: [only]} =
               Runs.page_runs(scope, parse(%{"from" => "2026-09-11", "to" => "2026-09-11"}), @now)

      assert only.id == old.id
    end

    test "a run that has only pinged is placed by when its ping arrived", %{scope: scope} do
      pending = run_fixture(scope)
      assert %{runs: [run]} = Runs.page_runs(scope, parse(%{}))
      assert run.id == pending.id
    end

    test "state, target, runtime, host, node and denials; a task is no filter", %{
      scope: scope,
      other: other
    } do
      node = Apiary.NodesFixtures.node_fixture(scope, %{name: "build-01"})

      a =
        started(scope, shop(), 100,
          about: %{"title" => "checkout-tax"},
          egress: [%{"decision" => "denied", "rule" => ""}]
        )

      b =
        started(scope, shop("gitlab.example"), 200,
          about: %{"title" => "mirror-sync"},
          host: "build-03"
        )

      c =
        started(scope, %{}, 300,
          runtime: "otherrt",
          exit: %{"state" => "failed", "exit_code" => 1}
        )

      Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^a.id),
        set: [node_id: node.id]
      )

      by = fn params ->
        Runs.page_runs(scope, parse(params), @now).runs |> ids() |> Enum.sort()
      end

      assert by.(%{"state" => "failed"}) == [c.id]
      assert by.(%{"state" => "running,failed"}) == Enum.sort([a.id, b.id, c.id])
      first = tg(scope)
      gitlab = tg(scope, "gitlab.example")
      assert by.(%{"target" => first}) == [a.id]
      assert by.(%{"target" => gitlab}) == [b.id]
      assert by.(%{"target" => "#{first},#{gitlab}"}) == Enum.sort([a.id, b.id])
      assert by.(%{"target" => "none"}) == [c.id]
      assert by.(%{"task" => "mirror-sync"}) == Enum.sort([a.id, b.id, c.id])
      assert by.(%{"runtime" => "otherrt"}) == [c.id]
      assert by.(%{"host" => "build-03"}) == [b.id]
      assert by.(%{"node" => "build-01"}) == [a.id]
      assert by.(%{"node" => node.public_id}) == [a.id]
      assert by.(%{"node" => "nobody"}) == []
      assert by.(%{"denials" => "1"}) == [a.id]
      assert by.(%{"target" => "tg_0000000000000000"}) == []

      # The target of another workspace's id, same system and path, names none of these runs.
      started(other, shop(), 100)
      theirs = tg(other)
      assert by.(%{"target" => theirs}) == []
      assert by.(%{"target" => "#{theirs},#{gitlab}"}) == [b.id]

      # A typed name is search text: the runs whose target's path it is, here none.
      assert by.(%{"q" => "target:acme/shop"}) == Enum.sort([a.id, b.id])
      assert by.(%{"q" => "target:acme/nowhere"}) == []
    end

    test "the free text finds the start of a run's id, its title and its target, as text", %{
      scope: scope
    } do
      a = started(scope, shop(), 100, about: %{"title" => "Fix checkout 100%"})
      b = started(scope, shop("gitlab.example"), 200, about: %{"title" => "mirror-sync"})

      c =
        started(
          scope,
          %{"forge" => "git.example", "repository" => "data/etl", "task" => "nightly-load"},
          300
        )

      by = fn q ->
        Runs.page_runs(scope, parse(%{"q" => q}), @now).runs |> ids() |> Enum.sort()
      end

      assert by.("CHECKOUT") == [a.id]
      assert by.("100%") == [a.id]
      assert by.("0%") == [a.id]
      assert by.("%") == [a.id]
      assert by.("gitlab.example/acme") == [b.id]
      assert by.("data/etl") == [c.id]
      assert by.(String.slice(b.node_run_id, 0, 8)) == [b.id]
      assert by.(String.upcase(String.slice(c.node_run_id, 0, 6))) == [c.id]
      # The run's `rn_` id: its start, `rn_` and eight characters as a list shows it, and
      # whole; a run page's address names it.
      assert by.(String.slice(a.public_id, 0, 11)) == [a.id]
      assert by.(String.upcase(b.public_id)) == [b.id]
      assert by.("https://qory.example/acme/main/runs/#{c.public_id}/network") == [c.id]
      assert by.("rn_") == []
      assert by.("' OR 1=1 --") == []
      # A task is an ordinary label: the free text does not read it.
      assert by.("nightly") == []
    end

    test "the orders: newest, oldest, longest, most denials", %{scope: scope} do
      short =
        started(scope, shop(), 300,
          exit: %{"state" => "succeeded", "exit_code" => 0, "duration_ms" => 1_000}
        )

      long =
        started(scope, shop(), 200,
          exit: %{"state" => "failed", "exit_code" => 1, "duration_ms" => 90_000}
        )

      denied =
        started(scope, shop(), 100,
          egress: [
            %{"decision" => "denied", "rule" => ""},
            %{"decision" => "denied", "rule" => "", "host" => "b.example"}
          ]
        )

      order = fn sort -> Runs.page_runs(scope, parse(%{"sort" => sort}), @now).runs |> ids() end

      assert order.("newest") == [denied.id, long.id, short.id]
      assert order.("oldest") == [short.id, long.id, denied.id]
      assert order.("longest") == [long.id, short.id, denied.id]
      assert order.("denials") == [denied.id, long.id, short.id]
    end

    test "pages of 25, 50 or 100 keep the total, and a page past the end is the last", %{
      scope: scope
    } do
      for _ <- 1..52, do: run_fixture(scope)

      assert %{runs: runs, total: 52, pages: 2, page: 1} = Runs.page_runs(scope, parse(%{}))
      assert length(runs) == 50
      assert %{runs: [_, _], page: 2} = Runs.page_runs(scope, parse(%{"page" => "2"}))
      assert %{runs: [_, _], page: 2} = Runs.page_runs(scope, parse(%{"page" => "9"}))
      assert %{pages: 3, per: 25} = Runs.page_runs(scope, parse(%{"per" => "25"}))
      assert %{pages: 1, runs: all} = Runs.page_runs(scope, parse(%{"per" => "100"}))
      assert length(all) == 52
    end

    test "jump to a date: the page of the first run started on or before that day", %{
      scope: scope
    } do
      # One run a day at noon, for sixty days back from @now's day.
      for day <- 0..59 do
        at = DateTime.new!(Date.add(~D[2026-09-20], -day), ~T[12:00:00.000000], "Etc/UTC")
        run_fixture(scope, %{state: "completed", started_at: at})
      end

      newest = parse(%{"per" => "25"})
      # 20 Sept to 14 Sept are the first seven runs: the eighth, 13 Sept, is on page 1.
      assert Runs.jump_page(scope, newest, ~D[2026-09-13], @now) == 1
      # 26 runs start after 25 Aug: the 27th is on page 2.
      assert Runs.jump_page(scope, newest, ~D[2026-08-25], @now) == 2
      assert Runs.jump_page(scope, newest, ~D[2026-10-01], @now) == 1
      assert Runs.jump_page(scope, newest, ~D[2020-01-01], @now) == 3

      oldest = parse(%{"per" => "25", "sort" => "oldest"})
      # Oldest first, the page of the first run on or after the day: 23 Jul is the first,
      # and 25 runs start before 17 Aug.
      assert Runs.jump_page(scope, oldest, ~D[2026-07-22], @now) == 1
      assert Runs.jump_page(scope, oldest, ~D[2026-08-16], @now) == 1
      assert Runs.jump_page(scope, oldest, ~D[2026-08-17], @now) == 2
      assert Runs.jump_page(scope, parse(%{"sort" => "longest"}), ~D[2026-08-16], @now) == 1
    end
  end

  describe "the page is read from its index" do
    test "page_runs orders and ranges by the expression index, without a sort", %{scope: scope} do
      %{organisation: organisation, workspace: workspace} = scope

      rows =
        for n <- 1..4000 do
          at = DateTime.add(@now, -n * 60, :second)

          %{
            id: Ecto.UUID.generate(),
            node_run_id: Ecto.UUID.generate(),
            organisation_id: organisation.id,
            workspace_id: workspace.id,
            state: "completed",
            # Every third run has only pinged: it is placed by inserted_at.
            started_at: if(rem(n, 3) == 0, do: nil, else: at),
            inserted_at: at,
            updated_at: at
          }
        end

      for chunk <- Enum.chunk_every(rows, 1000), do: Repo.insert_all(Apiary.Runs.Run, chunk)
      Repo.query!("ANALYZE runs")

      plan =
        Ecto.Adapters.SQL.explain(Repo, :all, Runs.page_runs_query(scope, parse(%{}), @now))

      assert plan =~ "runs_workspace_id_started_or_first_heard_index"
      refute plan =~ "Sort"

      # And it is the same page a sort would give.
      %{runs: runs} = Runs.page_runs(scope, parse(%{}), @now)
      assert length(runs) == 50
      times = Enum.map(runs, &(&1.started_at || &1.inserted_at))
      assert times == Enum.sort(times, {:desc, DateTime})
    end
  end

  describe "the six states" do
    test "every state counts in its family", %{scope: scope} do
      at = DateTime.add(@now, -60, :second)

      for state <- ~w(pending running completed failed cancelled lost paused),
          do: run_fixture(scope, %{state: state, started_at: at})

      facets = Runs.run_facets(scope, parse(%{}), now: @now)

      assert facets.state.options == [
               {"pending", "pending", 1},
               {"running", "running", 1},
               {"completed", "completed", 1},
               {"failed", "failed", 1},
               {"cancelled", "cancelled", 1},
               {"lost", "lost", 1},
               {"paused", "paused", 1}
             ]

      assert Runs.view_counts(scope, parse(%{}), @now) ==
               %{all: 7, alive: 2, ended_badly: 2, with_denials: 0}

      # Each family holds its runs, and together they hold every run once.
      counts = %{alive: 2, ended_well: 1, cancelled: 1, paused: 1, ended_badly: 2}

      for family <- Filters.families() do
        params = %{"state" => Enum.join(family.states, ",")}
        count = Map.fetch!(counts, String.to_existing_atom(family.key))
        assert Runs.count_runs(scope, parse(params), @now) == count
      end
    end
  end

  describe "views, the rail and facets" do
    setup %{scope: scope, other: other} do
      runs = %{
        shop:
          started(scope, shop(), 100,
            about: %{"title" => "checkout-tax"},
            egress: [
              %{"decision" => "denied", "rule" => ""},
              %{"decision" => "denied", "rule" => "", "host" => "b.example"}
            ]
          ),
        shop_old:
          started(scope, shop(), 5000,
            about: %{"title" => "fix-cart"},
            exit: %{"state" => "succeeded", "exit_code" => 0}
          ),
        gitlab: started(scope, shop("gitlab.example"), 50, about: %{"title" => "checkout-tax"}),
        api:
          started(scope, %{"forge" => "github.example", "repository" => "acme/api"}, 70,
            exit: %{"state" => "failed", "exit_code" => 1}
          ),
        plain: started(scope, %{}, 10)
      }

      started(other, shop(), 10)
      %{runs: runs}
    end

    test "the views count under the other filters, never the states or denials", %{scope: scope} do
      counts = %{all: 5, alive: 3, ended_badly: 1, with_denials: 1}
      assert Runs.view_counts(scope, parse(%{}), @now) == counts

      assert Runs.view_counts(scope, parse(%{"state" => "failed", "denials" => "1"}), @now) ==
               counts

      assert Runs.view_counts(scope, parse(%{"q" => "checkout-tax"}), @now) ==
               %{all: 2, alive: 2, ended_badly: 0, with_denials: 1}

      assert Runs.count_runs(scope) == 5
      assert Runs.count_runs(scope, parse(%{"state" => "failed"}), @now) == 1
    end

    test "the rail counts the targets under every filter but the target, pinned first", %{
      scope: scope
    } do
      shop = target_of(scope, "github.example", "acme/shop")
      gitlab = target_of(scope, "gitlab.example", "acme/shop")
      api = target_of(scope, "github.example", "acme/api")
      pin = &Map.take(&1, [:id, :public_id, :system, :path])

      filters = parse(%{"target" => shop.public_id})
      rail = Runs.target_counts(scope, filters, now: @now)

      assert rail.all == 5
      assert rail.unassigned == 1
      assert rail.pinned == []
      assert rail.more == 0

      assert rail.targets == [
               %{public_id: shop.public_id, system: "github.example", path: "acme/shop", runs: 2},
               %{public_id: api.public_id, system: "github.example", path: "acme/api", runs: 1},
               %{
                 public_id: gitlab.public_id,
                 system: "gitlab.example",
                 path: "acme/shop",
                 runs: 1
               }
             ]

      pinned =
        Runs.target_counts(scope, parse(%{"state" => "running"}),
          now: @now,
          pinned: [pin.(gitlab), pin.(api)],
          limit: 1
        )

      assert pinned.pinned == [
               %{
                 public_id: gitlab.public_id,
                 system: "gitlab.example",
                 path: "acme/shop",
                 runs: 1
               },
               %{public_id: api.public_id, system: "github.example", path: "acme/api", runs: 0}
             ]

      assert pinned.targets == [
               %{public_id: shop.public_id, system: "github.example", path: "acme/shop", runs: 1}
             ]

      assert pinned.more == 0

      more = Runs.target_counts(scope, parse(%{}), now: @now, limit: 1)
      assert [%{path: "acme/shop", runs: 2}] = more.targets
      assert more.more == 2

      # A search lists every target that holds it, pinned or not, as text.
      found =
        Runs.target_counts(scope, parse(%{}),
          now: @now,
          narrow: "GITLAB",
          pinned: [pin.(gitlab)]
        )

      assert found.pinned == []

      assert found.targets == [
               %{
                 public_id: gitlab.public_id,
                 system: "gitlab.example",
                 path: "acme/shop",
                 runs: 1
               }
             ]

      assert Runs.target_counts(scope, parse(%{}), now: @now, narrow: "%").targets == []
    end

    test "a path on two systems is written with its system; repo: finds it by its ids", %{
      scope: scope,
      other: other
    } do
      assert Runs.shared_paths(scope) == MapSet.new(["acme/shop"])
      api = tg(scope, "github.example", "acme/api")

      assert Runs.resolve_target(scope, "acme/api") == [api]
      assert Runs.resolve_target(scope, "ACME/API") == [api]
      assert Runs.resolve_target(scope, "github.example/acme/api") == [api]

      # A path on two systems is each of its targets, in the order of their systems.
      assert Runs.resolve_target(scope, "acme/shop") ==
               [tg(scope), tg(scope, "gitlab.example")]

      assert Runs.resolve_target(scope, "gitlab.example/acme/shop") ==
               [tg(scope, "gitlab.example")]

      # A name that names no target of the workspace names none, another workspace's too.
      assert Runs.resolve_target(scope, "nothing/here") == nil
      assert Runs.resolve_target(scope_fixture(), "acme/api") == nil
      assert Runs.resolve_target(other, "acme/shop") == [tg(other)]
    end

    test "facets are counted from the data, each under the other filters", %{scope: scope} do
      facets = Runs.run_facets(scope, parse(%{"state" => "running"}), now: @now)

      assert facets.state.options == [
               {"running", "running", 3},
               {"completed", "completed", 1},
               {"failed", "failed", 1}
             ]

      assert facets.target == %{
               options: [
                 {{"github.example", "acme/shop"}, tg(scope), 1},
                 {{"gitlab.example", "acme/shop"}, tg(scope, "gitlab.example"), 1},
                 {"Unassigned", "none", 1}
               ],
               total: 3
             }

      # A chosen target the most frequent leave out comes first, counted, with its value.
      api = tg(scope, "github.example", "acme/api")

      chosen =
        Runs.run_facets(scope, parse(%{"state" => "running", "target" => api}), now: @now)

      assert hd(chosen.target.options) == {{"github.example", "acme/api"}, api, 0}

      refute Map.has_key?(facets, :task)
      assert facets.runtime.options == [{"claude", "claude", 3}]
      assert facets.host == %{options: [{"dev-laptop", "dev-laptop", 3}], total: 1}
      assert facets.node == %{options: [], total: 0}
    end

    test "a facet holds the fifty most frequent values and the chosen one, more when asked, and narrows as text",
         %{scope: scope} do
      for n <- 1..55,
          do: run_fixture(scope, %{state: "running", host: "host-#{n}", started_at: @now})

      run_fixture(scope, %{state: "running", host: "100%_done", started_at: @now})
      run_fixture(scope, %{state: "running", host: "100x-done", started_at: @now})

      facets = Runs.run_facets(scope, parse(%{"host" => "host-55"}), now: @now)
      assert facets.host.total == 58
      assert length(facets.host.options) == 51
      assert {"host-55", "host-55", 1} == hd(facets.host.options)

      more = Runs.run_facets(scope, parse(%{}), now: @now, limits: %{"host" => 100}).host
      assert length(more.options) == 58

      narrowed = fn q ->
        Runs.run_facets(scope, parse(%{}), now: @now, narrow: %{"host" => q}).host
      end

      assert Enum.map(narrowed.("HOST-5").options, &elem(&1, 0)) ==
               ~w(host-5 host-50 host-51 host-52 host-53 host-54 host-55)

      # The pattern's own characters are text: "%" and "_" find themselves only.
      assert narrowed.("%").options == [{"100%_done", "100%_done", 1}]
      assert narrowed.("0%_d").options == [{"100%_done", "100%_done", 1}]
      assert narrowed.("_").options == [{"100%_done", "100%_done", 1}]
      assert narrowed.("\\").options == []
      assert narrowed.("' OR 1=1 --").options == []
      assert narrowed.(<<0>>).total == 58
      assert Runs.like("50%_\\") == "%50\\%\\_\\\\%"
    end

    test "the nodes are a facet: one in use by its name, a deleted one by its id", %{
      scope: scope,
      runs: runs
    } do
      node = Apiary.NodesFixtures.node_fixture(scope, %{name: "build-01"})
      pool = Apiary.NodesFixtures.pool_fixture(scope, %{name: "spot-runners"})

      Repo.update_all(from(r in Apiary.Runs.Run, where: r.id in ^[runs.shop.id, runs.api.id]),
        set: [node_id: node.id]
      )

      Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^runs.gitlab.id),
        set: [node_id: pool.id]
      )

      facets = fn params, opts ->
        Runs.run_facets(scope, parse(params), [now: @now] ++ opts).node
      end

      assert facets.(%{}, []) ==
               %{
                 options: [{"build-01", "build-01", 2}, {"spot-runners", "spot-runners", 1}],
                 total: 2
               }

      # Chosen by its id, as a node's page links, the node's own option is checked.
      assert {"build-01", node.public_id, 2} in facets.(%{"node" => node.public_id}, []).options

      # A value the data no longer offers still shows.
      assert hd(facets.(%{"node" => "gone"}, []).options) == {"gone", "gone", 0}

      assert facets.(%{}, narrow: %{"node" => "BUILD"}).options == [{"build-01", "build-01", 2}]

      assert facets.(%{}, narrow: %{"node" => "spot"}).options == [
               {"spot-runners", "spot-runners", 1}
             ]

      # A deleted node keeps its runs, offered by its id under its name, marked deleted.
      {:ok, _deleted} = Apiary.Nodes.delete_node(scope, node)

      assert {"build-01 (deleted)", node.public_id, 2} in facets.(%{}, []).options
    end

    test "matches?/4 tells whether a changed run belongs to the view", %{
      scope: scope,
      other: other,
      runs: runs
    } do
      assert Runs.matches?(scope, parse(%{"q" => "checkout-tax"}), runs.shop, @now)
      refute Runs.matches?(scope, parse(%{"q" => "fix-cart"}), runs.shop, @now)
      refute Runs.matches?(other, parse(%{}), runs.shop, @now)
    end
  end

  describe "the end of a run's log" do
    test "the last lines as plain text, read from the end of the chunks", %{scope: scope} do
      run = run_fixture(scope)

      chunks = [
        "\e]0;title\a\e[1;32m✓\e[0m first\r\n",
        "progress 10%\rprogress 100%\n\e[2Kdone\n",
        "tab\there\n\n\n"
      ]

      for {bytes, n} <- Enum.with_index(chunks, 2) do
        event_fixture(run, n, "run.log", %{"stream" => "stdout", "bytes" => Base.encode64(bytes)})
      end

      {:ok, run} = Projector.project(run)

      assert Apiary.Runs.Record.log_tail(scope, run) ==
               ["✓ first", "progress 100%", "done", "tab\there"]

      assert Apiary.Runs.Record.log_tail(scope, run, 2) == ["done", "tab\there"]
      assert Apiary.Runs.Record.log_tail(other_scope(scope), run) == []
      assert Apiary.Runs.Record.log_tail(scope, run_fixture(scope)) == []
    end

    test "bytes that are not text are replaced, and control characters go" do
      assert Apiary.Runs.Record.plain_lines(<<"a", 255, "b\e[31mc\x07\x00d\n">>) == ["a�bcd"]
      assert Apiary.Runs.Record.plain_lines("") == []
    end
  end

  # A scope of another workspace of the same organisation.
  defp other_scope(scope) do
    %{scope | workspace: %{scope.workspace | id: Ecto.UUID.generate()}}
  end

  describe "get_run_by_public_id!/2" do
    test "by the `rn_` id, in the scope's workspace only; the node's run id is not found", %{
      scope: scope,
      other: other
    } do
      run = run_fixture(scope)
      assert Runs.get_run_by_public_id!(scope, run.public_id).id == run.id

      for {scope, id} <- [
            {other, run.public_id},
            {scope, run.node_run_id},
            {scope, run.id},
            {scope, "rn_0000000000000000"},
            {scope, "rn_000000000000000u"},
            {scope, String.upcase(run.public_id)},
            {scope, nil}
          ] do
        assert_raise Ecto.NoResultsError, fn -> Runs.get_run_by_public_id!(scope, id) end
      end
    end
  end

  describe "the workspace's destinations" do
    setup %{scope: scope, other: other} do
      denied = %{
        "host" => "files.cdn.example",
        "decision" => "denied",
        "rule" => "",
        "outcome" => "refused"
      }

      registry = %{"host" => "registry.example", "rule" => "registry.example"}

      a =
        started(scope, shop(), 1000,
          about: %{"title" => "checkout-tax"},
          egress: [registry, denied, denied]
        )

      b =
        started(scope, shop("gitlab.example"), 500,
          egress: [
            registry,
            Map.merge(registry, %{"decision" => "denied", "outcome" => "refused"}),
            registry
          ]
        )

      started(other, shop(), 100, egress: [denied])
      %{a: a, b: b}
    end

    defp cx(params), do: Filters.parse(params, :connections)

    test "one row per destination across runs, denied first, the last attempt's reason", %{
      scope: scope
    } do
      assert %{rows: [cdn, registry], summary: summary, page: 1} =
               Runs.page_destinations(scope, cx(%{}), @now)

      assert %{
               host: "files.cdn.example",
               port: 443,
               path: "",
               runs: 1,
               attempts: 2,
               allowed: 0,
               denied: 2,
               last_decision: "denied",
               last_mode: "enforce"
             } = cdn

      assert %{
               host: "registry.example",
               runs: 2,
               attempts: 4,
               allowed: 3,
               denied: 1,
               last_decision: "allowed",
               last_rule: "registry.example"
             } = registry

      assert summary == %{destinations: 2, denied: 2, attempts: 6, runs: 2}
    end

    test "the page and its totals come from one pass; a page past the end is the last", %{
      scope: scope
    } do
      egress = for n <- 1..55, do: %{"host" => "h#{n}.example", "rule" => "*.example"}
      started(scope, shop(), 100, egress: egress)

      assert %{
               rows: rows,
               page: 1,
               pages: 2,
               summary: %{destinations: 57, denied: 2, attempts: 61}
             } =
               Runs.page_destinations(scope, cx(%{}), @now)

      assert length(rows) == 50

      for page <- ["2", "9"] do
        assert %{rows: rest, page: 2, pages: 2, summary: %{destinations: 57}} =
                 Runs.page_destinations(scope, cx(%{"page" => page}), @now)

        assert length(rest) == 7
      end

      assert %{
               rows: [],
               page: 1,
               pages: 1,
               summary: %{destinations: 0, denied: 0, attempts: 0, runs: 0}
             } =
               Runs.page_destinations(
                 scope,
                 cx(%{"host" => "nowhere.example", "page" => "3"}),
                 @now
               )
    end

    test "filters: decision, target, host and the range", %{scope: scope} do
      hosts = fn params ->
        Runs.page_destinations(scope, cx(params), @now).rows |> Enum.map(& &1.host)
      end

      assert hosts.(%{"decision" => "allowed"}) == ["registry.example"]
      assert hosts.(%{"decision" => "denied"}) == ["files.cdn.example", "registry.example"]

      assert hosts.(%{"target" => tg(scope, "gitlab.example")}) == ["registry.example"]
      assert hosts.(%{"target" => "none"}) == []

      assert hosts.(%{"host" => "files.cdn.example"}) == ["files.cdn.example"]
      assert hosts.(%{"since" => "90d"}) == ["files.cdn.example", "registry.example"]
      assert hosts.(%{"since" => "1h"}) == ["files.cdn.example", "registry.example"]
      assert hosts.(%{"from" => "2026-01-01", "to" => "2026-01-02"}) == []
    end

    test "a tool invocation is a destination with its tool and answer; tools=1 keeps those",
         %{scope: scope} do
      call = tool_invocation_data(%{})
      started(scope, shop(), 300, egress: [call, Map.put(call, "status", 404)])

      assert %{rows: rows} = Runs.page_destinations(scope, cx(%{}), @now)

      assert %{runs: 1, attempts: 2, last_tool: "files", last_status: 404} =
               Enum.find(rows, &(&1.host == "files.tools.internal"))

      assert %{last_tool: nil, last_status: nil} =
               Enum.find(rows, &(&1.host == "registry.example"))

      assert %Filters{tools: true} = filters = cx(%{"tools" => "1"})
      assert Filters.to_params(filters) == %{"tools" => "1"}
      assert Filters.any?(filters)
      assert %Filters{tools: false, dropped: ["tools"]} = cx(%{"tools" => "yes"})

      assert %{rows: [%{host: "files.tools.internal"}], summary: %{destinations: 1, runs: 1}} =
               Runs.page_destinations(scope, filters, @now)
    end

    test "across runs, the tool and the answer are those of the most recently seen run", %{
      scope: scope
    } do
      call = tool_invocation_data(%{})
      # Seen 300 seconds ago, answered 500; then 100 seconds ago, answered 201.
      started(scope, shop(), 300, egress: [Map.put(call, "status", 500)])
      started(scope, shop(), 100, egress: [Map.put(call, "status", 201)])

      assert %{rows: rows} = Runs.page_destinations(scope, cx(%{}), @now)

      assert %{runs: 2, attempts: 2, last_tool: "files", last_status: 201} =
               Enum.find(rows, &(&1.host == "files.tools.internal"))
    end

    test "tools=1 keeps a destination whole: its counts are those without the filter", %{
      scope: scope
    } do
      call = tool_invocation_data(%{})
      # One run's last attempt was handed to the tool, another's to the same destination
      # was not.
      started(scope, shop(), 300, egress: [Map.drop(call, ["tool", "status"])])
      started(scope, shop(), 200, egress: [call, call])

      find = fn filters ->
        %{rows: rows, summary: summary} = Runs.page_destinations(scope, cx(filters), @now)
        {Enum.find(rows, &(&1.host == "files.tools.internal")), summary}
      end

      {all, _} = find.(%{})
      {tools, summary} = find.(%{"tools" => "1"})

      assert %{runs: 2, attempts: 3} = all

      assert Map.take(tools, [:runs, :attempts, :allowed, :denied, :last_tool]) ==
               Map.take(all, [:runs, :attempts, :allowed, :denied, :last_tool])

      assert summary == %{destinations: 1, denied: 0, attempts: 3, runs: 2}
    end

    test "tools=1 keeps only tool invocations: a request a path rule refused is none", %{
      scope: scope
    } do
      call = tool_invocation_data(%{})

      refused =
        tool_invocation_data(%{
          "path" => "/media/acme/other/checkout.png",
          "path_rule" => "",
          "decision" => "denied",
          "outcome" => "refused"
        })
        |> Map.delete("status")

      started(scope, shop(), 300, egress: [call, refused])

      # One host: its last attempt, the refused request, keeps the tool whose host it was
      # for.
      assert %{rows: rows} = Runs.page_destinations(scope, cx(%{}), @now)
      assert [row] = Enum.filter(rows, &(&1.host == "files.tools.internal"))

      assert %{
               last_tool: "files",
               last_decision: "denied",
               path: "/media/acme/other/checkout.png",
               attempts: 2
             } = row

      # The host of a tool invocation is kept whole.
      assert %{rows: [%{host: "files.tools.internal", attempts: 2}], summary: %{destinations: 1}} =
               Runs.page_destinations(scope, cx(%{"tools" => "1"}), @now)

      # A host with refused requests alone is none.
      started(scope, shop(), 200, egress: [%{refused | "host" => "media.tools.internal"}])

      assert ["files.tools.internal"] =
               Runs.page_destinations(scope, cx(%{"tools" => "1"}), @now).rows
               |> Enum.map(& &1.host)
    end

    test "tool_invocation?/2 is a request that names a tool and was allowed" do
      assert Runs.tool_invocation?("files", "allowed")
      refute Runs.tool_invocation?("files", "denied")
      refute Runs.tool_invocation?(nil, "allowed")
      refute Runs.tool_invocation?("", "allowed")
      refute Runs.tool_invocation?("files", nil)
    end

    test "one row per host across runs: its ports and paths, its paths as patterns", %{
      scope: scope,
      other: other
    } do
      pull = fn n, port ->
        %{
          "host" => "forge.example",
          "port" => port,
          "path" => "/repos/acme/shop/pulls/pr_#{n}",
          "rule" => "forge.example"
        }
      end

      started(scope, shop(), 300, egress: [pull.(41, 443), pull.(41, 443), pull.(38, 8443)])

      started(scope, shop("gitlab.example"), 200,
        egress: [%{pull.(7, 443) | "path" => "/repos/acme/shop/issues/is_7/comments"}]
      )

      assert [forge] =
               Runs.page_destinations(scope, cx(%{"host" => "forge.example"}), @now).rows

      assert %{host: "forge.example", runs: 2, attempts: 4, paths: true, run_api: false} = forge

      assert Runs.destination_paths(scope, cx(%{}), "forge.example", now: @now) == [
               {"/repos/acme/shop/pulls/{pull}", 3},
               {"/repos/acme/shop/issues/{issue}/comments", 1}
             ]

      # The filters hold: the target's runs alone; another workspace's none.
      assert Runs.destination_paths(
               scope,
               cx(%{"target" => tg(scope, "gitlab.example")}),
               "forge.example",
               now: @now
             ) == [{"/repos/acme/shop/issues/{issue}/comments", 1}]

      assert Runs.destination_paths(other, cx(%{}), "forge.example", now: @now) == []

      # The targets that reached the host, on any port and path, the most runs first.
      assert [%{system: "github.example", runs: 1}, %{system: "gitlab.example", runs: 1}] =
               Runs.destination_targets(scope, cx(%{}), {:host, "forge.example"}, now: @now)

      # Those that reached a path of a pattern, each counting its runs there.
      assert [%{system: "gitlab.example", runs: 1, on_path: true, connection_id: id}] =
               Runs.destination_targets(
                 scope,
                 cx(%{}),
                 {:pattern, "forge.example", "/repos/acme/shop/issues/{issue}/comments"},
                 now: @now
               )

      assert {:ok, %{path: "/repos/acme/shop/issues/is_7/comments"}} =
               Runs.fetch_connection(scope, id)

      assert [%{system: "github.example", runs: 1}] =
               Runs.destination_targets(
                 scope,
                 cx(%{}),
                 {:pattern, "forge.example", "/repos/acme/shop/pulls/{pull}"},
                 now: @now
               )

      # A pattern's text is matched exactly: its `.` and `+` are themselves.
      started(scope, shop("bitbucket.example"), 100,
        egress: [%{pull.(1, 443) | "path" => "/acme/shop+.git/info/1"}]
      )

      started(scope, shop("codeberg.example"), 100,
        egress: [%{pull.(2, 443) | "path" => "/acme/shoppXgit/info/2"}]
      )

      assert [%{system: "bitbucket.example", runs: 1}] =
               Runs.destination_targets(
                 scope,
                 cx(%{}),
                 {:pattern, "forge.example", "/acme/shop+.git/info/{info}"},
                 now: @now
               )
    end

    test "a run's harness fetch to a destination counts neither the run nor its attempts", %{
      scope: scope
    } do
      forge = %{"host" => "forge.example", "rule" => "forge.example"}
      stack = Map.put(forge, "channel", "stack")
      run = started(scope, shop(), 300, egress: [stack, forge, stack])
      key = {"forge.example", 443, ""}

      assert [%{host: "forge.example", port: 443, path: "", runs: 1, attempts: 1, allowed: 1}] =
               Runs.page_destinations(scope, cx(%{"host" => "forge.example"}), @now).rows

      assert [%{runs: 1, connection_id: id}] =
               Runs.destination_targets(scope, cx(%{}), key, now: @now)

      assert {:ok, %{run_id: run_id, channel: "session"}} = Runs.fetch_connection(scope, id)
      assert run_id == run.id

      # A destination reached by the harness fetch alone is none of the workspace's.
      started(scope, shop(), 200, egress: [%{stack | "host" => "fetch.example"}])

      assert [] =
               Runs.destination_targets(scope, cx(%{}), {:host, "fetch.example"}, now: @now)

      refute "fetch.example" in Enum.map(
               Runs.page_destinations(scope, cx(%{}), @now).rows,
               & &1.host
             )
    end

    test "the window is a token, seen:14d by default; taking it away leaves the widest" do
      default = cx(%{})
      assert [%{key: :started, value: "14d", without: wide}] = Filters.tokens(default)
      assert wide.since == "90d"
      assert Filters.to_params(wide) == %{"since" => "90d"}
      refute Filters.any_range?(default)
      assert Filters.any_range?(wide)

      # The widest window is said, and cannot be taken away.
      assert [%{key: :started, value: "90d", without: nil}] = Filters.tokens(wide)

      # The runs list's every run is no token.
      assert Filters.tokens(parse(%{})) == []
    end

    test "Denied first: the most denied attempts first, then the most recently seen", %{
      scope: scope
    } do
      denied = &%{"host" => &1, "decision" => "denied", "rule" => "", "outcome" => "refused"}
      # One attempt, seen last; five attempts, seen earlier; three, seen in between.
      started(scope, shop(), 50, egress: [denied.("once.example")])
      started(scope, shop(), 900, egress: List.duplicate(denied.("noisy.example"), 5))
      started(scope, shop(), 400, egress: List.duplicate(denied.("middle.example"), 3))

      hosts = Runs.page_destinations(scope, cx(%{}), @now).rows |> Enum.map(& &1.host)

      assert hosts == [
               "noisy.example",
               "middle.example",
               "files.cdn.example",
               "once.example",
               "registry.example"
             ]
    end

    test "the rail counts each target's destinations, as the views count", %{scope: scope} do
      gitlab = target_of(scope, "gitlab.example", "acme/shop")

      rail =
        Runs.destination_target_counts(scope, cx(%{}),
          now: @now,
          pinned: [Map.take(gitlab, [:id, :public_id, :system, :path])]
        )

      assert rail.all == 2

      assert rail.pinned == [
               %{
                 public_id: gitlab.public_id,
                 system: "gitlab.example",
                 path: "acme/shop",
                 runs: 1
               }
             ]

      assert rail.targets == [
               %{public_id: tg(scope), system: "github.example", path: "acme/shop", runs: 2}
             ]
    end

    test "facets of the page", %{scope: scope} do
      facets = Runs.destination_facets(scope, cx(%{}), now: @now)
      assert {"registry.example", "registry.example", 2} in facets.host.options

      # A target counts the destinations its runs reached, as the rail does.
      assert {{"github.example", "acme/shop"}, tg(scope), 2} in facets.target.options

      narrowed =
        Runs.destination_facets(scope, cx(%{}),
          now: @now,
          narrow: %{"host" => "CDN", "target" => "gitlab"}
        )

      assert narrowed.host.options == [{"files.cdn.example", "files.cdn.example", 1}]
      assert [{{"gitlab.example", "acme/shop"}, _, 1}] = narrowed.target.options
    end
  end

  test "the denied filter and view leave out run API requests that were asked to wait", %{
    scope: scope,
    other: other
  } do
    api = %{
      "host" => "run-api.qory.invalid",
      "port" => 80,
      "rule" => "wall:run-api",
      "decision" => "denied",
      "status" => 429
    }

    started(scope, shop(), 100, egress: [api])
    started(other, shop(), 100, egress: [%{api | "status" => 403}, api])

    denied = cx(%{"decision" => "denied"})

    assert [%{attempts: 1, allowed: 0, denied: 0, run_api: true}] =
             Runs.page_destinations(scope, cx(%{}), @now).rows

    assert Runs.page_destinations(scope, denied, @now).rows == []
    assert Runs.destination_views(scope, cx(%{}), @now) == %{all: 1, denied: 0, allowed: 0}

    assert [%{attempts: 2, denied: 1}] = Runs.page_destinations(other, denied, @now).rows
    assert Runs.destination_views(other, cx(%{}), @now) == %{all: 1, denied: 1, allowed: 0}
  end

  test "run_api_refused: only while a path's last attempt was denied, on both pages", %{
    scope: scope
  } do
    api = fn path, decision, status ->
      %{
        "host" => "run-api.qory.invalid",
        "port" => 80,
        "path" => path,
        "rule" => "wall:run-api",
        "decision" => decision,
        "status" => status
      }
    end

    # `{on the run's tab, on the workspace's page}`, with `stored` set on the connections
    # of /a as they were stored before a request asked to wait was no denial.
    refused = fn egress, stored ->
      run = started(scope, shop(), 100, egress: egress)
      connections = from(c in Apiary.Runs.Connection, where: c.run_id == ^run.id)

      if stored != [],
        do: Repo.update_all(where(connections, [c], c.path == "/a"), set: stored)

      [%{run_api_refused: tab}] = Apiary.Runs.Record.hosts(scope, run).rows
      [%{run_api_refused: page}] = Runs.page_destinations(scope, cx(%{}), @now).rows
      Repo.delete_all(connections)
      {tab, page}
    end

    assert refused.([api.("/a", "allowed", 200)], denied: 2) == {false, false}

    assert refused.([api.("/a", "denied", 429)], denied: 1, last_decision: "denied") ==
             {false, false}

    assert refused.([api.("/a", "denied", 403), api.("/b", "allowed", 200)], []) == {true, true}

    # Denied, with no status stored.
    assert refused.([api.("/a", "denied", nil), api.("/b", "allowed", 200)], []) == {true, true}
  end

  describe "the requests to the run API" do
    # Forager records a run's requests to the run API with the placeholder host and the
    # rule `wall:run-api`; the page shows the instance's host in its place
    # (`Apiary.Runs.RunApi`), so the filters find them by either host.
    @run_api %{
      "host" => "run-api.qory.invalid",
      "port" => 80,
      "method" => "HTTP",
      "rule" => "wall:run-api"
    }

    setup %{scope: scope} do
      read = Map.merge(@run_api, %{"request_method" => "GET", "path" => "/v1/runs/r1/work-item"})

      outside =
        Map.merge(@run_api, %{
          "request_method" => "POST",
          "path" => "outside",
          "decision" => "denied",
          "outcome" => "refused"
        })

      registry = %{"host" => "registry.example", "rule" => "registry.example"}
      started(scope, shop(), 100, egress: [read, outside, registry])
      :ok
    end

    # The hosts a page lists, each with whether it is the run API's requests, which are one.
    defp hosts(scope, params) do
      %{rows: rows} = Runs.page_destinations(scope, cx(params), @now)
      rows |> Enum.map(&{&1.host, &1.run_api}) |> Enum.sort()
    end

    @found [{"run-api.qory.invalid", true}]

    test "host: finds them by the instance's host, in any case, and by the placeholder", %{
      scope: scope
    } do
      instance = Apiary.Instance.host()

      assert hosts(scope, %{"host" => instance}) == @found
      assert hosts(scope, %{"host" => String.upcase(instance)}) == @found
      assert hosts(scope, %{"host" => "run-api.qory.invalid"}) == @found
      assert hosts(scope, %{"host" => "registry.example"}) == [{"registry.example", false}]
    end

    test "they are one row, last, though denied", %{scope: scope} do
      assert [%{host: "registry.example"}, %{host: "run-api.qory.invalid", run_api: true} = api] =
               Runs.page_destinations(scope, cx(%{}), @now).rows

      assert %{attempts: 2, denied: 1, paths: true} = api

      assert Runs.destination_paths(scope, cx(%{}), "run-api.qory.invalid", now: @now) == [
               {"/v1/runs/r1/work-item", 1},
               {"outside", 1}
             ]
    end

    test "they are last by most attempts too, with the most", %{scope: scope} do
      assert [%{host: "registry.example", attempts: 1}, %{run_api: true, attempts: 2}] =
               Runs.page_destinations(scope, cx(%{"sort" => "attempts"}), @now).rows
    end

    test "the free text finds them by the instance's host and by the placeholder", %{
      scope: scope
    } do
      instance = Apiary.Instance.host()

      assert hosts(scope, %{"q" => instance}) == @found
      assert hosts(scope, %{"q" => "run-api.qory"}) == @found
      assert hosts(scope, %{"q" => "registry"}) == [{"registry.example", false}]
    end

    test "the Host facet and its suggestions list them under the instance's host", %{
      scope: scope
    } do
      instance = Apiary.Instance.host()
      facets = Runs.destination_facets(scope, cx(%{}), now: @now)

      assert Enum.sort(facets.host.options) == [
               {instance, instance, 1},
               {"registry.example", "registry.example", 1}
             ]

      assert facets.host.total == 2

      narrowed =
        Runs.destination_facets(scope, cx(%{}),
          now: @now,
          narrow: %{"host" => String.slice(instance, 0, 4)}
        )

      assert narrowed.host.options == [{instance, instance, 1}]

      # The suggestions keep the hosts of the denied destinations: the run API's denied
      # request is one.
      decided =
        Runs.destination_facets(scope, cx(%{"decision" => "denied"}),
          now: @now,
          decided: true
        )

      assert decided.host.options == [{instance, instance, 1}]
    end

    test "the Host menu's box finds them by the placeholder too", %{scope: scope} do
      instance = Apiary.Instance.host()

      for narrow <- ["run-api", "QORY.INVALID", String.slice(instance, 0, 4)] do
        facets = Runs.destination_facets(scope, cx(%{}), now: @now, narrow: %{"host" => narrow})
        assert facets.host.options == [{instance, instance, 1}]
        assert facets.host.total == 1
      end
    end

    test "each host finds the rows that show it; the instance's in any case is one entry", %{
      scope: scope
    } do
      instance = Apiary.Instance.host()

      # Beside the run API's requests: a CONNECT to the placeholder another rule denied,
      # which shows the placeholder, and a pull from the instance itself.
      started(scope, shop(), 60,
        egress: [
          %{
            "host" => "run-api.qory.invalid",
            "port" => 443,
            "decision" => "denied",
            "outcome" => "refused",
            "rule" => ""
          }
        ]
      )

      started(scope, shop(), 50, egress: [%{"host" => instance, "rule" => instance}])

      registry = {"registry.example", "registry.example", 1}
      facets = Runs.destination_facets(scope, cx(%{}), now: @now)

      assert Enum.sort(facets.host.options) == [
               {instance, instance, 2},
               registry,
               {"run-api.qory.invalid", "run-api.qory.invalid", 1}
             ]

      # The instance's host, in any case: its rows and the run API's requests, one entry.
      for chosen <- [instance, String.upcase(instance)] do
        facets = Runs.destination_facets(scope, cx(%{"host" => chosen}), now: @now)

        assert Enum.sort(facets.host.options) == [
                 {instance, chosen, 2},
                 registry,
                 {"run-api.qory.invalid", "run-api.qory.invalid", 1}
               ]

        assert hosts(scope, %{"host" => chosen}) == [{instance, false} | @found]
      end

      # The placeholder, in any case: the rows recorded with it, an entry apart.
      for chosen <- ["run-api.qory.invalid", "RUN-API.qory.invalid"] do
        facets = Runs.destination_facets(scope, cx(%{"host" => chosen}), now: @now)

        assert Enum.sort(facets.host.options) == [
                 {instance, instance, 2},
                 registry,
                 {"run-api.qory.invalid", chosen, 2}
               ]

        # The rows recorded with it are one host with the run API's requests.
        assert hosts(scope, %{"host" => chosen}) == @found
      end
    end

    test "a row recorded with the instance's host in other case is under that host", %{
      scope: scope
    } do
      instance = Apiary.Instance.host()
      mixed = String.capitalize(instance)
      started(scope, shop(), 50, egress: [%{"host" => mixed, "rule" => instance}])

      facets = Runs.destination_facets(scope, cx(%{}), now: @now)

      assert Enum.sort(facets.host.options) == [
               {instance, instance, 2},
               {"registry.example", "registry.example", 1}
             ]

      for chosen <- [instance, String.upcase(instance)] do
        assert hosts(scope, %{"host" => chosen}) == Enum.sort([{mixed, false} | @found])
      end
    end

    test "a chosen host past the facet's first 50 is counted by the instance's host too", %{
      scope: scope
    } do
      egress = for n <- 1..50, do: %{"host" => "a#{n}.example", "rule" => "*.example"}
      started(scope, shop(), 50, egress: egress)
      instance = Apiary.Instance.host()

      facets = Runs.destination_facets(scope, cx(%{"host" => instance}), now: @now)

      assert [{^instance, ^instance, 1} | _] = facets.host.options
    end
  end

  test "a change of a run is announced on the touched topic", %{scope: scope} do
    Runs.subscribe_touched(scope)
    run = run_fixture(scope)
    workspace_id = run.workspace_id
    Runs.broadcast_changed(run)
    assert_receive {:runs_touched, ^workspace_id}
  end
end

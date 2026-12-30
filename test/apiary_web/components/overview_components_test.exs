defmodule ApiaryWeb.OverviewComponentsTest do
  @moduledoc """
  What the workspace overview draws (`ApiaryWeb.OverviewComponents`): the four lists, the
  fourteen days and Where the work was, from what `Apiary.Overview` would read in
  workspaces of different kinds; and the line of a silent test run with no workspace name
  (`test_failed/1`). Every figure is invented.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Connections.Connection
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias ApiaryWeb.OverviewComponents

  @now ~U[2026-11-12 12:00:00Z]
  @today ~D[2026-11-12]
  @scope %Scope{
    organisation: %Organisation{slug: "acme", name: "Acme"},
    workspace: %Workspace{slug: "main", name: "Main"}
  }

  defp draw(component, assigns),
    do: component |> render_component([scope: @scope] ++ assigns) |> LazyHTML.from_fragment()

  defp texts(html, selector) do
    for node <- LazyHTML.query(html, selector),
        do:
          node
          |> LazyHTML.text()
          |> String.split([" ", "\n", "\u00A0"], trim: true)
          |> Enum.join(" ")
  end

  defp attr(html, selector, name),
    do: html |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  defp ago(n, unit), do: DateTime.add(@now, -n, unit)
  defp item(number, title), do: %{id: "wi_#{number}", number: number, title: title}

  defp waits(number, title, ask, since),
    do: %{work_item: item(number, title), ask: ask, since: since}

  defp runs_on(number, title, stage, doing, since),
    do: %{work_item: item(number, title), stage: stage, doing: doing, since: since}

  defp done(number, title, result, at),
    do: %{work_item: item(number, title), result: result, at: at}

  defp lists(parts) do
    Map.merge(
      %{
        waiting: %{count: 0, rows: []},
        progress: %{count: 0, rows: []},
        stopped: [],
        done: %{rows: [], more?: false}
      },
      parts
    )
  end

  defp draw_lists(parts),
    do: draw(&OverviewComponents.lists/1, lists: lists(parts), now: @now)

  describe "the lists" do
    test "a software workspace: what waits and its one act, what runs, what stopped, what is done" do
      node = %Node{public_id: "no_1", name: "build-01"}

      html =
        draw_lists(%{
          waiting: %{
            count: 5,
            rows: [
              waits(41, "Sort the menu", {:approve, "Plan"}, ago(20, :hour)),
              waits(42, "Print a label", {:answer, 3}, ago(3, :hour)),
              waits(43, "Smaller pictures", {:answer, 1}, ago(2, :day)),
              waits(44, "New footer", {:decide, "Make"}, ago(5, :minute)),
              waits(45, "Login page", {:add, "Make"}, ago(10, :second))
            ]
          },
          progress: %{
            count: 4,
            rows: [
              runs_on(51, "Dark colours", "Plan", {:workflow, "Read it"}, ago(6, :minute)),
              runs_on(52, "Export", "Make", :queued, ago(7, :minute)),
              runs_on(
                53,
                "Import",
                "Make",
                {:member, %User{email: "noor@example.com"}},
                ago(8, :minute)
              ),
              runs_on(54, "Undo", "Make", nil, ago(9, :minute))
            ]
          },
          stopped: [
            %{subject: {:work_item, item(61, "Search")}, why: :paused, since: ago(30, :minute)},
            %{
              subject: {:work_item, item(62, "Filter")},
              why: {:no_machine, "Make"},
              since: ago(1, :day)
            },
            %{subject: {:node, node}, why: {:waits, 2}, since: ago(1, :hour)},
            %{subject: {:node, %{node | name: "build-02"}}, why: {:waits, 1}, since: nil},
            %{
              subject: {:provider, %Connection{name: "Models"}},
              why: :sign_in,
              since: ago(2, :day)
            }
          ],
          done: %{
            more?: true,
            rows: [
              done(
                71,
                "Fonts",
                %{
                  label: "#9",
                  noun: %{one: "offer", other: "offers"},
                  url: "https://forge.example/9",
                  artifact: nil
                },
                ago(1, :hour)
              ),
              done(72, "Icons", nil, ago(3, :day))
            ]
          }
        })

      assert texts(html, "#overview-waiting .q-ovw-do") ==
               ["Approve Plan", "Answer 3 questions", "Answer 1 question", "Decide on Make"] ++
                 ["Add what Make needs"]

      assert texts(html, "#overview-waiting time") == ["20 h", "3 h", "2 d", "5 min", "1 min"]
      assert texts(html, "#waiting-41 .q-ovw-ttl") == ["Sort the menu #41"]

      assert attr(html, "#overview-waiting a", "href") |> Enum.uniq() == [
               "/acme/main/work/41",
               "/acme/main/work/42",
               "/acme/main/work/42/questions",
               "/acme/main/work/43",
               "/acme/main/work/43/questions",
               "/acme/main/work/44",
               "/acme/main/work/45"
             ]

      # All five are here, so nothing more to show.
      refute attr(html, "#waiting-all", "href") != []

      assert texts(html, "#overview-progress .q-ovw-at") ==
               ["PlanRead it", "MakeQueued", "Makewith noor", "Make"]

      assert texts(html, "#overview-stopped .q-ovw-do") ==
               ["Paused: a problem in Qory", "No machine can start Make"] ++
                 ["2 work items wait", "1 work item waits", "Needs a new sign-in"]

      assert texts(html, "#overview-stopped time") ==
               ["30 min", "1 d", "Last seen 1 h ago", "2 d"]

      assert texts(html, "#done-71 .q-ovw-do a bdi") == ["#9"]
      assert ["Offer #9" <> _] = texts(html, "#done-71 .q-ovw-do a")
      assert attr(html, "#done-71 .q-ovw-do a", "href") == ["https://forge.example/9"]
      assert texts(html, "#done-72 .q-ovw-do") == []
      assert attr(html, "#done-all", "href") == ["/acme/main/work?view=closed"]
    end

    test "a gate that waits for another system links to what it waits for, by its name" do
      result = %{label: "#31", noun: nil, url: "https://forge.example/31", artifact: nil}

      html =
        draw_lists(%{
          progress: %{
            count: 2,
            rows: [
              runs_on(55, "Menu", "Release", {:result, result}, ago(2, :hour)),
              runs_on(
                56,
                "Letter",
                "Send",
                {:result, %{result | noun: %{one: "offer", other: "offers"}}},
                ago(3, :hour)
              )
            ]
          }
        })

      assert ["Release Change request #31" <> _, "Send Offer #31" <> _] =
               texts(html, "#overview-progress .q-ovw-at")

      assert attr(html, "#progress-55 .q-ovw-at a", "href") == ["https://forge.example/31"]
      assert texts(html, "#progress-55 time") == ["2 h"]
    end

    test "a test work item has the mark of the Work items list, in each list" do
      item = Map.put(item(7, "Say hello"), :test, true)

      html =
        draw_lists(%{
          waiting: %{count: 1, rows: [%{work_item: item, ask: {:approve, "Plan"}, since: @now}]},
          progress: %{
            count: 1,
            rows: [%{work_item: item, stage: "Plan", doing: :queued, since: @now}]
          },
          stopped: [%{subject: {:work_item, item}, why: :paused, since: @now}],
          done: %{
            more?: false,
            rows: [%{work_item: item, result: nil, at: @now}, done(8, "Fonts", nil, @now)]
          }
        })

      assert texts(html, ".q-ovw-test") == ["Test", "Test", "Test", "Test"]
      assert texts(html, "#done-8 .q-ovw-test") == []
    end

    test "customer care: more than five wait, and Done shows up to eight beside the longer lists" do
      rows = fn row -> for n <- 1..5, do: row.(n) end

      html =
        draw_lists(%{
          waiting: %{
            count: 1240,
            rows: rows.(&waits(&1, "Parcel #{&1}", {:approve, "Reply"}, @now))
          },
          progress: %{
            count: 6,
            rows: rows.(&runs_on(10 + &1, "Refund #{&1}", "Read", :queued, @now))
          },
          done: %{
            more?: false,
            rows:
              for(
                n <- 21..28,
                do:
                  done(
                    n,
                    "Thanks",
                    %{
                      label: "short-reply",
                      noun: nil,
                      url: nil,
                      artifact: %{type: "short-reply", number: 2, version_id: "av_#{n}"}
                    },
                    @now
                  )
              )
          }
        })

      assert texts(html, "#waiting-all") == ["Show all 1,240"]
      assert attr(html, "#waiting-all", "href") == ["/acme/main/work?view=you"]
      assert texts(html, "#progress-all") == ["Show all 6"]
      assert attr(html, "#progress-all", "href") == ["/acme/main/work"]
      assert length(texts(html, "#overview-done li")) == 8

      assert attr(html, "#done-21 .q-ovw-do a", "href") == ["/acme/main/work/21/artifacts/av_21"]
      assert texts(html, "#done-21 .q-ovw-do") == ["Short reply, version 2"]
      # Nothing stopped, so there is no Stopped.
      assert texts(html, "#overview-stopped") == []
    end

    test "a quiet workspace: nothing waits, and Done keeps to five and leads to the rest" do
      html =
        draw_lists(%{
          progress: %{count: 1, rows: [runs_on(5, "Newsletter", "Draft", :queued, @now)]},
          done: %{more?: false, rows: for(n <- 11..18, do: done(n, "Banner #{n}", nil, @now))}
        })

      assert texts(html, "#overview-waiting p") == ["Nothing waits"]
      assert length(texts(html, "#overview-done li")) == 5
      assert texts(html, "#done-all") == ["Show all"]
    end

    test "a title from another system is isolated and escaped, and one with nothing to show is its number" do
      html =
        draw_lists(%{
          waiting: %{
            count: 2,
            rows: [
              waits(1, "<script>x</script>", {:approve, "<b>Plan</b>"}, @now),
              waits(2, <<0x202E::utf8>>, {:approve, "Plan"}, @now)
            ]
          }
        })

      assert texts(html, "#waiting-1 bdi") == ["<script>x</script>"]
      assert texts(html, "#waiting-1 .q-do") == ["Approve <b>Plan</b>"]
      assert texts(html, "#waiting-2 .q-ovw-ttl") == ["#2"]
    end

    test "a workspace with no process has no stage to name, and questions that can't be read no number" do
      html =
        draw_lists(%{
          waiting: %{
            count: 3,
            rows: [
              waits(1, "One", {:approve, nil}, @now),
              waits(2, "Two", {:decide, nil}, @now),
              waits(3, "Three", {:answer, nil}, @now)
            ]
          }
        })

      assert texts(html, ".q-do") == ["Approve", "Decide", "Answer questions"]
    end

    test "while they load, the lists are busy and say nothing is empty" do
      html = draw(&OverviewComponents.lists/1, lists: nil, now: @now)
      assert attr(html, "#overview-lists", "aria-busy") == ["true"]
      assert texts(html, "p") == []
    end
  end

  # Fourteen days ending today: the last ones as given, the rest with nothing.
  defp days(last, totals \\ %{}) do
    none = %{cost: nil, runs: 0, failed: 0, done: 0, agents: nil, waiting: nil}

    rows =
      (List.duplicate(%{}, 14 - length(last)) ++ last)
      |> Enum.with_index(fn day, i ->
        none |> Map.merge(day) |> Map.put(:date, Date.add(@today, i - 13))
      end)

    sum = fn key -> Enum.sum_by(rows, & &1[key]) end

    Map.merge(
      %{
        days: rows,
        cost: nil,
        runs: sum.(:runs),
        failed: sum.(:failed),
        done: sum.(:done),
        cost_per_done: nil,
        to_done: nil,
        agents: nil,
        waiting: nil,
        without_cost: []
      },
      totals
    )
  end

  defp draw_days(days, assigns \\ []),
    do: draw(&OverviewComponents.vitals/1, [days: days] ++ assigns)

  defp busy do
    days(
      [
        %{cost: Decimal.new("41.20"), runs: 8, failed: 2, done: 1, agents: 3600, waiting: 82_800},
        %{cost: Decimal.new("3.5"), runs: 1}
      ],
      %{
        cost: Decimal.new("1402.70"),
        cost_per_done: Decimal.new("88.4"),
        to_done: 1_000_000,
        agents: 95_000,
        waiting: 905_000,
        without_cost: [%{program: "Codex", runs: 1}]
      }
    )
  end

  describe "the fourteen days" do
    test "each graph has its figure, what stands beside it, and a column a day" do
      html = draw_days(busy())

      assert texts(html, ".q-vit h3") == ["Cost", "Runs", "Done", "Time to done"]
      assert texts(html, ".q-vit strong") == ["$1,403", "9", "1", "11.6 d"]

      assert texts(html, ".q-vit-fig li") ==
               ["$100 a day", "$88 per work item done", "0.6 a day", "2 failed"] ++
                 ["Agents 1.1 d", "Waiting 10.5 d"]

      assert texts(html, ".q-vit-note") == ["At API prices, without 1 Codex run."]
      assert length(texts(html, "#overview-cost .q-vit-day")) == 14

      # The highest day carries its value; one work item says nothing the figure doesn't.
      assert texts(html, ".q-vit-col em") == ["$41", "8", "1.0 d"]
      # The parts of a column, from its head down.
      assert attr(html, "#overview-runs-2026-11-11 i", "class") ==
               ["q-fill-agents", "q-fill-failed"]

      assert attr(html, "#overview-to-done-2026-11-11 i", "class") ==
               ["q-fill-waiting", "q-fill-agents"]

      # A day without a finished work item has no column.
      assert texts(html, "#overview-to-done-2026-11-12 .q-vit-col") == []
    end

    test "a day's words are the same for the tooltip and a screen reader, one stop for Tab a graph" do
      html = draw_days(busy())

      assert attr(html, "#overview-runs-2026-11-11", "aria-label") == ["11 Nov: 8 runs 2 failed"]

      assert attr(html, "#overview-runs-2026-11-11", "data-tip") |> Enum.map(&Jason.decode!/1) ==
               [["11 Nov", [["8 runs", nil], ["2 failed", "failed"]]]]

      assert attr(html, "#overview-to-done-2026-11-11", "aria-label") ==
               ["11 Nov: 1.0 d Agents 1.0 h Waiting 23.0 h"]

      assert attr(html, "#overview-done-days-2026-11-12", "aria-label") == ["Today: None"]

      assert attr(html, "#overview-cost .q-vit-day[tabindex='0']", "id") == [
               "overview-cost-2026-11-12"
             ]
    end

    test "a day of Cost and Runs opens that day's runs, a day of the others the closed work items" do
      html = draw_days(busy())
      day = "/acme/main/runs?from=2026-11-11&to=2026-11-11"

      assert attr(html, "#overview-cost-2026-11-11", "href") == [day]
      assert attr(html, "#overview-runs-2026-11-11", "href") == [day]

      for graph <- ~w(done-days to-done),
          do:
            assert(
              attr(html, "#overview-#{graph}-2026-11-11", "href") == [
                "/acme/main/work?view=closed"
              ]
            )
    end

    test "with no cost at all, no zero is invented" do
      html = draw_days(days([%{runs: 2}], %{without_cost: [%{program: "Codex", runs: 2}]}))

      assert texts(html, "#overview-cost strong") == ["–"]
      assert texts(html, "#overview-cost li") == []
      assert texts(html, "#overview-cost .q-vit-col") == []
      assert texts(html, ".q-vit-note") == ["At API prices, without 2 Codex runs."]
      assert texts(html, "#overview-to-done strong") == ["–"]
      assert texts(html, "#overview-to-done li") == []

      assert html = draw_days(days([]))
      assert texts(html, ".q-vit-note") == []
    end

    test "a reported cost of nought is $0, and none reported a dash" do
      days =
        days([%{runs: 1, cost: nil}, %{runs: 1, cost: Decimal.new(0)}], %{cost: Decimal.new(0)})

      html = draw_days(days)
      assert texts(html, "#overview-cost strong") == ["$0"]

      assert [none, "Today: $0"] =
               html |> attr("#overview-cost .q-vit-day", "aria-label") |> Enum.take(-2)

      assert none =~ ": –"
      assert texts(html, "#overview-cost .q-vit-col") == []

      assert [["–"], ["$0"]] =
               for(
                 date <- ["2026-11-11", "2026-11-12"],
                 do:
                   draw_days(days, table?: true)
                   |> texts("#overview-day-#{date} td:nth-child(2)")
               )
    end

    test "the parts of the time to done add up to it as they are shown" do
      # 1.15 d and 10.45 d would round to 1.2 d and 10.5 d, and 11.6 d.
      html =
        draw_days(days([], %{agents: 99_360, waiting: 902_880, to_done: 1_002_240}))

      assert texts(html, "#overview-to-done strong") == ["11.6 d"]
      assert ["Agents " <> agents, "Waiting " <> waiting] = texts(html, "#overview-to-done li")
      tenths = &(&1 |> String.replace([".", " d"], "") |> String.to_integer())
      assert tenths.(agents) + tenths.(waiting) == 116
    end

    test "as a table: a row a day with the same figures" do
      html = draw_days(busy(), table?: true)

      assert texts(html, ".q-vit-day") == []
      assert texts(html, ".q-vit strong") == ["$1,403", "9", "1", "11.6 d"]
      assert length(texts(html, "#overview-days-table tbody tr")) == 14

      assert texts(html, "#overview-day-2026-11-11 :is(th, td)") ==
               ["11 Nov", "$41", "8", "2", "1", "1.0 d", "1.0 h", "23.0 h"]

      assert texts(html, "#overview-day-2026-11-12 :is(th, td)") ==
               ["Today", "$3.50", "1", "0", "0", "–", "–", "–"]
    end

    test "without work items, Cost and Runs alone" do
      html = draw_days(busy(), items?: false)
      assert texts(html, ".q-vit h3") == ["Cost", "Runs"]
      refute "$88 per work item done" in texts(html, "li")
      html = draw_days(busy(), items?: false, table?: true)
      assert texts(html, "thead th") == ["Day", "Cost", "Runs", "Failed"]
    end
  end

  defp flow(id, name, seconds, runs, cost),
    do: %{id: id, name: name, seconds: seconds, runs: runs, cost: cost && Decimal.new(cost)}

  defp stage(key, name, workflows, attrs \\ %{}) do
    costs = for %{cost: %Decimal{} = cost} <- workflows, do: cost

    Map.merge(
      %{
        key: key,
        name: name,
        kind: :stage,
        seconds: Enum.sum_by(workflows, & &1.seconds),
        runs: workflows |> Enum.map(& &1.runs) |> Enum.max(),
        cost: if(costs != [], do: Enum.reduce(costs, &Decimal.add/2)),
        workflows: workflows
      },
      attrs
    )
  end

  defp draw_work(work, assigns \\ []),
    do:
      draw(
        &OverviewComponents.work/1,
        Keyword.merge([work: work, from: ~D[2026-10-30], to: @today, by: "time"], assigns)
      )

  defp process do
    [
      stage("s1", "Plan", [flow("w1", "Read it", 1500, 4, "2.10")]),
      stage(
        "s2",
        "Make",
        [
          flow("w2", "Test it", 7200, 9, "12"),
          flow("w3", "Write it", 40_000, 7, "61.5"),
          flow("w4", nil, 40, 1, nil)
        ],
        %{runs: 11}
      ),
      stage("p1", "Tidy up", [flow("w5", "Tidy up", 600, 2, "0.004")], %{kind: :process}),
      stage("s0", "Polish", [flow("w6", "Polish it", 300, 1, nil)], %{kind: :removed})
    ]
  end

  describe "where the work was" do
    test "a bar a stage in the process's order, its workflows the longest first" do
      html = draw_work(process())

      assert texts(html, ".q-wk-name") == ["Plan", "Make", "Tidy up", "Polishremoved"]
      assert texts(html, ".q-wk-sum") == ["25 min", "13.1 h", "10 min", "5 min"]

      assert attr(html, "#overview-work-s2 .q-wk-seg", "id") ==
               ["overview-work-s2-w3", "overview-work-s2-w2", "overview-work-s2-w4"]

      # The names, once inside and once behind the bar, for the browser to choose; a
      # workflow without a name by its id.
      names = ["Write it11.1 h", "Test it2 h", "w440 s"]
      assert texts(html, "#overview-work-s2 .q-wk-seg > span") == names
      assert texts(html, "#overview-work-s2 .q-wk-tail > span") == names
      # The one workflow of a stage has the stage's figure, and that of a process its name.
      assert texts(html, "#overview-work-s1 .q-wk-tail > span") == ["Read it"]
      assert texts(html, "#overview-work-p1 .q-wk-tail") == []
      # A space before the first process and the first stage taken out.
      assert attr(html, ".q-wk-next", "id") == ["overview-work-p1", "overview-work-s0"]

      assert attr(html, "#overview-work-s2-w3", "aria-label") == ["Write it: 11.1 h 7 runs $62"]

      assert attr(html, "#overview-work-s2-w3", "href") ==
               ["/acme/main/runs?workflow=w3&from=2026-10-30&to=2026-11-12"]
    end

    test "by runs, a stage's figure counts each run once, though its workflows add up to more" do
      html = draw_work(process(), by: "runs")

      assert texts(html, ".q-wk-sum") == ["4", "11", "2", "1"]

      assert texts(html, "#overview-work-s2 .q-wk-tail > span") == [
               "Test it9",
               "Write it7",
               "w41"
             ]

      assert attr(html, "#overview-work-by-runs", "aria-pressed") == ["true"]
      # Its length is its own runs' too.
      assert [style] = attr(html, "#overview-work-s1 .q-wk-line", "style")
      assert style =~ "--w: 0.36364"
    end

    test "by cost, a workflow that reported none has no segment, and a stage with none no bar" do
      html = draw_work(process(), by: "cost")

      assert texts(html, ".q-wk-sum") == ["$2.10", "$74", "$0.0040", "–"]
      assert length(texts(html, "#overview-work-s2 .q-wk-seg")) == 2
      assert texts(html, "#overview-work-s0 .q-wk-bar") == []

      # With no cost anywhere, every stage still has its row.
      html = draw_work([stage("s1", "Plan", [flow("w1", "Read it", 90, 1, nil)])], by: "cost")
      assert texts(html, ".q-wk-sum") == ["–"]
    end

    test "by cost, a stage whose reported cost is nought says $0" do
      bars = [stage("s1", "Plan", [flow("w1", "Read it", 90, 1, "0")])]
      assert texts(draw_work(bars, by: "cost"), ".q-wk-sum") == ["$0"]

      assert ["$0"] =
               bars |> draw_work(table?: true) |> texts("#overview-work-row-s1 td:last-child")
    end

    test "as a table: all three measures of each stage and workflow" do
      html = draw_work(process(), table?: true)

      assert texts(html, ".q-wk-row, .q-seg") == []
      assert length(texts(html, "#overview-work-table tbody tr")) == 7

      assert texts(html, "#overview-work-row-s2 :is(th, td)") ==
               ["Make", "", "13.1 h", "11", "$74"]

      # One workflow stands in its stage's row.
      assert texts(html, "#overview-work-row-s1 :is(th, td)") ==
               ["Plan", "Read it", "25 min", "4", "$2.10"]

      assert texts(html, "#overview-work-row-s0 th") == ["Polishremoved"]
    end

    test "one stage is one bar, eight with long names are eight, and none is no block" do
      assert [_] = texts(draw_work([hd(process())]), ".q-wk-row")

      long = "Agree on what the brochure says with everyone who sells it"

      eight =
        for n <- 1..8, do: stage("s#{n}", "#{long} #{n}", [flow("w", "Write", n * 100, n, "1")])

      assert texts(draw_work(eight), ".q-wk-name") == for(n <- 1..8, do: "#{long} #{n}")

      # No run in these days: the stages stand there with nothing.
      none = %{
        key: "s1",
        name: "Plan",
        kind: :stage,
        seconds: 0,
        runs: 0,
        cost: nil,
        workflows: []
      }

      assert texts(draw_work([none]), "section") == []
      assert texts(draw_work([]), "section") == []

      # One that did not run has its place, with no bar and no figure.
      html = draw_work([hd(process()), %{none | key: "s2", name: "Ship"}])
      assert texts(html, "#overview-work-s2") == ["Ship –"]
    end
  end

  test "a silent test run of the Qory Pool with no workspace name says to run the test again" do
    html =
      render_component(&OverviewComponents.test_failed/1,
        cause: :silent,
        run: %Apiary.Runs.Run{state: "lost", node: %Apiary.Nodes.Node{organisation_id: nil}}
      )

    assert html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim() ==
             "The test run was lost, because its machine stopped responding. " <>
               "Press Run the test again."
  end
end

defmodule Apiary.Runs.OverviewTest do
  use Apiary.DataCase, async: true

  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Runs
  alias Apiary.Runs.{Filters, Run}

  @now ~U[2026-09-20 14:00:00.000000Z]

  setup do
    %{scope: scope_fixture(), other: scope_fixture()}
  end

  # A run placed `ago` seconds before @now in `state`, with what the overview counts.
  defp run(scope, ago, state, attrs \\ %{}) do
    at = DateTime.add(@now, -ago, :second)

    run_fixture(
      scope,
      Map.merge(
        %{state: state, started_at: at, inserted_at: at, last_heartbeat_at: at},
        Map.new(attrs)
      )
    )
  end

  describe "days in the reader's zone" do
    # The scope as a reader in `zone` reads it.
    defp in_zone(scope, zone), do: %{scope | user: %{scope.user | time_zone: zone}}

    # @now is 14:00 UTC on 20 September 2026. Midnight in Los Angeles (PDT, UTC-7) was at
    # 07:00 UTC; the 21st starts in Auckland (NZST, UTC+12) at 12:00 UTC. A run a minute
    # either side of each: all four on the 20th in UTC.
    defp around_midnights(scope) do
      for at <- [
            ~U[2026-09-20 06:59:00Z],
            ~U[2026-09-20 07:01:00Z],
            ~U[2026-09-20 11:59:00Z],
            ~U[2026-09-20 12:01:00Z]
          ] do
        run(scope, DateTime.diff(@now, at), "completed")
      end
    end

    test "from and to a day list the runs that started on it for the reader", %{scope: scope} do
      around_midnights(scope)

      for {zone, days} <- [
            {"Etc/UTC", [{"2026-09-19", 0}, {"2026-09-20", 4}, {"2026-09-21", 0}]},
            {"America/Los_Angeles", [{"2026-09-19", 1}, {"2026-09-20", 3}]},
            {"Pacific/Auckland", [{"2026-09-20", 3}, {"2026-09-21", 1}]}
          ],
          {day, runs} <- days do
        filters = Filters.parse(%{"from" => day, "to" => day})
        assert Runs.count_runs(in_zone(scope, zone), filters, @now) == runs, "#{zone} #{day}"
      end
    end

    test "jump_page lands on the reader's day", %{scope: scope} do
      around_midnights(scope)
      filters = %{Filters.parse(%{"sort" => "oldest"}) | per: 1}

      # Oldest first, the first run on or after the day's start: on the 20th in UTC that is
      # the first run; in Los Angeles the second, the first being on the 19th there.
      assert Runs.jump_page(scope, filters, ~D[2026-09-20], @now) == 1

      assert Runs.jump_page(in_zone(scope, "America/Los_Angeles"), filters, ~D[2026-09-20], @now) ==
               2

      assert Runs.jump_page(in_zone(scope, "Pacific/Auckland"), filters, ~D[2026-09-21], @now) ==
               4

      # Newest first, the first run on or before the day's end: in Los Angeles, the 19th
      # ends at 07:00 UTC, after three later runs.
      newest = %{filters | sort: "newest"}

      assert Runs.jump_page(in_zone(scope, "America/Los_Angeles"), newest, ~D[2026-09-19], @now) ==
               4

      assert Runs.jump_page(scope, newest, ~D[2026-09-20], @now) == 1
    end

    test "the organisation's fourteen days are the reader's", %{scope: scope} do
      for at <- [~U[2026-09-20 11:59:00Z], ~U[2026-09-20 12:01:00Z]] do
        Apiary.RunListFixtures.started_run(
          scope,
          %{"forge" => "github.example", "repository" => "acme/shop"},
          now: @now,
          ago: DateTime.diff(@now, at)
        )
      end

      facts = fn zone ->
        scope = in_zone(scope, zone)
        %{days: days} = Runs.workspace_facts(scope, [scope.workspace], @now)[scope.workspace.id]
        days
      end

      assert length(facts.("Etc/UTC")) == 14
      assert Enum.take(facts.("Etc/UTC"), -2) == [0, 2]
      assert Enum.take(facts.("Pacific/Auckland"), -2) == [1, 1]
    end
  end

  describe "the alive and the last" do
    test "alive rows are the most recently started first, bounded", %{scope: scope, other: other} do
      old = run(scope, 300, "running")
      new = run(scope, 30, "running")
      pinged = run(scope, 10, "pending", %{started_at: nil})
      run(scope, 5, "completed")
      run(other, 1, "running")

      assert Enum.map(Runs.list_alive(scope), & &1.id) == [pinged.id, new.id, old.id]
      assert Enum.map(Runs.list_alive(scope, 2), & &1.id) == [pinged.id, new.id]
    end

    test "the last runs are by start, alive ones included", %{scope: scope} do
      first = run(scope, 300, "completed")
      second = run(scope, 30, "running")
      third = run(scope, 20, "failed")

      assert Enum.map(Runs.recent_runs(scope, 2), & &1.id) == [third.id, second.id]
      assert Enum.map(Runs.recent_runs(scope), & &1.id) == [third.id, second.id, first.id]
    end
  end

  describe "hosts_by_key/3" do
    test "counts the distinct hosts of each key's runs in the window, naming the only one", %{
      scope: scope,
      other: other
    } do
      %{access_key: pool} = access_key_fixture(scope)
      %{access_key: laptop} = access_key_fixture(scope)
      %{access_key: idle} = access_key_fixture(scope)
      %{access_key: theirs} = access_key_fixture(other)

      for host <- ~w(ci-01 ci-02 ci-02 ci-03),
          do: run(scope, 600, "completed", %{access_key_id: pool.id, host: host})

      run(scope, 8 * 86_400, "completed", %{access_key_id: pool.id, host: "ci-old"})
      run(scope, 60, "running", %{access_key_id: laptop.id, host: "dev-laptop"})
      run(scope, 30, "pending", %{access_key_id: laptop.id, started_at: nil, host: nil})
      run(other, 30, "running", %{access_key_id: theirs.id, host: "elsewhere"})

      since = DateTime.add(@now, -7 * 86_400, :second)
      assert %{} = Runs.hosts_by_key(scope, [], since)

      assert Runs.hosts_by_key(scope, [pool.id, laptop.id, idle.id, theirs.id], since) == %{
               pool.id => %{count: 3, host: nil},
               laptop.id => %{count: 1, host: "dev-laptop"}
             }
    end
  end

  describe "last_runs_by_key/2" do
    test "one run per key, the most recently started, and only the workspace's", %{
      scope: scope,
      other: other
    } do
      %{access_key: a} = access_key_fixture(scope)
      %{access_key: b} = access_key_fixture(scope)
      %{access_key: idle} = access_key_fixture(scope)
      %{access_key: theirs} = access_key_fixture(other)

      run(scope, 300, "completed", %{access_key_id: a.id})
      newest_a = run(scope, 30, "running", %{access_key_id: a.id})
      only_b = run(scope, 600, "failed", %{access_key_id: b.id})
      run(other, 1, "running", %{access_key_id: theirs.id})

      assert %{} = Runs.last_runs_by_key(scope, [])
      last = Runs.last_runs_by_key(scope, [a.id, b.id, idle.id, theirs.id])
      assert Map.keys(last) |> Enum.sort() == Enum.sort([a.id, b.id])
      assert %Run{id: id} = last[a.id]
      assert id == newest_a.id
      assert last[b.id].id == only_b.id
    end
  end
end

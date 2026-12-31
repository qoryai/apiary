defmodule ApiaryWeb.WorkspaceLive.OverviewBudgetTest do
  # Not async: the query counter hears every query of the node.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.RunListFixtures
  import Apiary.StagesFixtures

  @moduletag needs: :factory

  # A workspace's set-up is finished: a link to it leads to its first page.
  setup do
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
  end

  setup :register_and_log_in_user

  # With both set, no draw of the page's frame reads the saved sign-up settings. The
  # sidebar's timer draws it at a time that no test controls.
  setup do
    ApiaryPro.SignUpFixtures.put_variables(organisations: "open", operators: "closed")
  end

  setup do
    Application.put_env(:apiary, ApiaryWeb.WorkspaceLive.Overview,
      coalesce: 3_600_000,
      refresh: 3_600_000
    )

    :ok
  end

  defp open(conn, scope) do
    {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
    render_async(view, 5_000)
    view
  end

  # The queries of the page's process and of its tasks while `fun` runs, but the sidebar's.
  defp count_queries(view, fun) do
    handler = {__MODULE__, make_ref()}
    counter = :counters.new(1, [])

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        ours? = view.pid in [self() | Process.get(:"$callers", [])]

        if ours? and metadata[:options][:sidebar] != true,
          do: :counters.add(counter, 1, 1)
      end,
      nil
    )

    fun.()
    :telemetry.detach(handler)
    :counters.get(counter, 1)
  end

  defp read_again(view) do
    count_queries(view, fn ->
      send(view.pid, :flush)
      render_async(view, 5_000)
    end)
  end

  test "a read costs the same on a workspace of many runs and work items", ctx do
    fill(ctx.scope, 1)
    view = open(ctx.conn, ctx.scope)
    fill(ctx.scope, 1)
    few = read_again(view)

    fill(ctx.scope, 12)
    assert read_again(view) == few
    assert few <= 80
  end

  defp fill(scope, n) do
    for _ <- 1..n do
      started_run(scope, shop())
      taken_in_fixture(scope)
      explore_gate_fixture(scope)
    end
  end
end

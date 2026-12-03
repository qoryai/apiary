defmodule ApiaryWeb.RunLive.ShowWithoutConversationTest do
  @moduledoc """
  The header line of a run that continues a paused run and started again without the
  paused run's conversation (`Apiary.Runs.Record.without_conversation?/2`): read from the
  run's last `dev.qory.session.resume`, with no word of its `fix` or its `cause`.
  """
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.RunEventsFixtures
  import Apiary.WorkItemsFixtures, only: [work_item_fixture: 1]

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Projector

  @moduletag needs: :factory

  @line "#run-without-conversation"
  @text "This run started again without its earlier conversation."
  @fix "Check that Qory Apiary has the transcript of run 7c1d2e3f"
  @cause "the gateway returned 404 not_found to the transcript request"

  setup :register_and_log_in_user

  # A run of a new work item's queue. With `continues: true`, the run of the queue that
  # continues the first one, as a pause queues it; else that first run, which continues
  # no run.
  defp run!(scope, opts) do
    work_item = work_item_fixture(scope)
    {:ok, first} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)

    if Keyword.fetch!(opts, :continues) do
      fields = Map.take(first, DispatchRun.__schema__(:fields) -- [:id, :run_id, :continues_id])
      id = Ecto.UUID.generate()

      {1, nil} =
        Repo.insert_all(DispatchRun, [
          Map.merge(fields, %{
            id: id,
            run_id: Ecto.UUID.generate(),
            continues_id: first.id,
            attempt: first.attempt + 1,
            of: first.of + 1
          })
        ])

      run_fixture(scope, dispatch_run_id: id)
    else
      run_fixture(scope, dispatch_run_id: first.id)
    end
  end

  defp resume(session, "not_restored"),
    do: %{"session" => session, "state" => "not_restored", "fix" => @fix, "cause" => @cause}

  defp resume(session, state), do: %{"session" => session, "state" => state}

  defp open(conn, scope, run) do
    {:ok, lv, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

    lv
  end

  # A run with one `session.resume` of `state` from its session 1.
  defp resumed!(scope, state, opts) do
    run = run!(scope, opts)
    event_fixture(run, 3, "session.resume", resume(1, state))
    run
  end

  test "not_restored shows the line in the header", %{conn: conn, scope: scope} do
    lv = open(conn, scope, resumed!(scope, "not_restored", continues: true))

    assert lv |> element(@line) |> render() =~ @text
  end

  test "not_asked shows the line", %{conn: conn, scope: scope} do
    lv = open(conn, scope, resumed!(scope, "not_asked", continues: true))

    assert lv |> element(@line) |> render() =~ @text
  end

  test "the page shows neither the fix nor the cause", %{conn: conn, scope: scope} do
    lv = open(conn, scope, resumed!(scope, "not_restored", continues: true))
    html = render(lv)

    assert html =~ @text
    refute html =~ @fix
    refute html =~ @cause
  end

  test "restored shows no line", %{conn: conn, scope: scope} do
    refute conn
           |> open(scope, resumed!(scope, "restored", continues: true))
           |> has_element?(@line)

    assert conn
           |> open(scope, resumed!(scope, "not_restored", continues: true))
           |> has_element?(@line)
  end

  test "a continuing run with no such event shows no line", %{conn: conn, scope: scope} do
    run = run!(scope, continues: true)
    event_fixture(run, 3, "session.started", session_started_data())

    refute conn |> open(scope, run) |> has_element?(@line)

    assert conn
           |> open(scope, resumed!(scope, "not_restored", continues: true))
           |> has_element?(@line)
  end

  test "a run that continues no run shows no line", %{conn: conn, scope: scope} do
    refute conn
           |> open(scope, resumed!(scope, "not_restored", continues: false))
           |> has_element?(@line)

    assert conn
           |> open(scope, resumed!(scope, "not_restored", continues: true))
           |> has_element?(@line)
  end

  test "the line reads the last session's event: the one that tried the restore",
       %{conn: conn, scope: scope} do
    # Session 1's runtime has no resume, so its event is not_restored; session 2 restored.
    run = run!(scope, continues: true)
    event_fixture(run, 3, "session.resume", resume(1, "not_restored"))
    assert conn |> open(scope, run) |> has_element?(@line)

    event_fixture(run, 8, "session.resume", resume(2, "restored"))
    refute conn |> open(scope, run) |> has_element?(@line)
  end

  test "an open page shows the line once the session's runtime starts",
       %{conn: conn, scope: scope} do
    run = run!(scope, continues: true)
    events_fixture(run, [{1, "run.started", started_data()}])
    {:ok, run} = Projector.project(run)
    lv = open(conn, scope, run)
    refute has_element?(lv, @line)

    events_fixture(run, [
      {2, "session.started", session_started_data()},
      {3, "session.resume", resume(1, "not_asked")},
      {4, "runtime.started", %{"session_id" => "session-0001"}}
    ])

    {:ok, _run} = Projector.project(run)
    send(lv.pid, :flush)

    assert lv |> element(@line) |> render() =~ @text
  end
end

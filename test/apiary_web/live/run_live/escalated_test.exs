defmodule ApiaryWeb.RunLive.EscalatedTest do
  # A run whose agent ended it with the verdict `escalate`, read where the run's state shows:
  # its row and its preview in the runs list, and its page's header and rail. It reads
  # Failed, whether or not it delivered output first, with the first point of its newest
  # verdict as its end reason and no "How it ended" line; its exit stays as recorded
  # (`Apiary.Runs.Fold.settle/1`), and a rebuild reads the same. A run that ends waiting on
  # the answer to a question it asked or reopened, a run that passed, a run whose verdict
  # is of a kind Qory Apiary does not know, and a run whose run of the queue ended another
  # way before its exit, read Completed.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.RunEventsFixtures
  import Apiary.WorkItemsFixtures
  import Ecto.Query, only: [from: 2]

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Explore.Questions
  alias Apiary.Repo
  alias Apiary.Runs.{Projector, Run}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup :register_and_log_in_user

  setup %{scope: scope} do
    pool = Apiary.NodesFixtures.pool_fixture(scope)
    %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(scope, pool)
    %{handed: Apiary.DispatchedRunsFixtures.handed_over_fixture(scope, key)}
  end

  @first_point "The change of the step is not finished yet."
  @agent_point "The change of the step did not finish, so the run pushed no change."
  @suite_point "The full test suite failed."
  @points [@first_point, @agent_point, @suite_point]
  @at "2026-12-01T10:00:00Z"

  defp dispatch_run!(%{dispatch_run: %DispatchRun{id: id}}), do: Repo.get!(DispatchRun, id)
  defp run!(%{run: %Run{id: id}}), do: Repo.get!(Run, id)

  # A verdict of the run, as the run API stores it.
  defp verdict!(handed, document) do
    dispatch_run = dispatch_run!(handed)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    {:ok, _version} =
      Apiary.Stages.Artifacts.push_json({:run, dispatch_run}, work_item, "verdict", document,
        stage_id: dispatch_run.stage_id
      )
  end

  # The agent's `escalate`, then a newer one with another first point and the suite's
  # point after it.
  defp escalated!(handed) do
    first = %{"text" => @first_point, "action" => "run_again"}
    verdict!(handed, %{"verdict" => "escalate", "points" => [first]})
    agent = %{"text" => @agent_point, "action" => "run_again"}
    suite = %{"text" => @suite_point, "action" => "run_again"}
    verdict!(handed, %{"verdict" => "escalate", "points" => [agent, suite]})
  end

  # A version of the work item's questions, pushed by `writer` with `opts`.
  defp questions!(writer, handed, questions, opts \\ []) do
    dispatch_run = dispatch_run!(handed)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    file = Questions.file(%{"questions" => questions})
    {:ok, _version} = Apiary.Artifacts.push(writer, work_item, "questions", [file], opts)
  end

  # The run's own push of the questions, as the run API stores it.
  defp run_questions!(handed, questions) do
    dispatch_run = dispatch_run!(handed)

    questions!({:run, dispatch_run}, handed, questions,
      name: "main",
      stage_id: dispatch_run.stage_id
    )
  end

  # The question q1, asked by a run other than `handed`'s, open, or answered with `answer`.
  defp other_question(handed, answer \\ nil) do
    question = %{
      "id" => "q1",
      "question" => "Which basket?",
      "options" => [],
      "about" => %{"work_item" => true},
      "asked" => %{"run" => handed.run.number + 1, "at" => @at}
    }

    if answer,
      do: Map.merge(question, %{"state" => "answered", "answer" => answer}),
      else: Map.put(question, "state", "open")
  end

  # The run's exit, completed with exit 0, after a tool call of the agent that failed,
  # projected.
  defp exited!(handed) do
    event_fixture(handed.run, 2, "runtime.tool_started", %{"tool" => "Bash", "tool_use_id" => "t"})

    event_fixture(handed.run, 3, "runtime.tool_failed", %{"tool" => "Bash", "tool_use_id" => "t"})
    event_fixture(handed.run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
    {:ok, _run} = Projector.project(handed.run)
    run!(handed)
  end

  defp page(conn, scope, run) do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/runs/#{run.number}"))
    view
  end

  # The runs list with `run`'s preview open.
  defp list(conn, scope, run) do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/runs?run=#{run.number}"))
    render_hook(view, "viewport", %{"wide" => true})
    render_async(view)
    view
  end

  defp row(run), do: "#run-#{run.public_id}"

  defp assert_failed(conn, scope, run, point \\ @agent_point) do
    assert %Run{state: "failed", exit_state: "completed", exit_code: 0, reason: nil} = run

    view = page(conn, scope, run)
    assert has_element?(view, "#run-state", "Failed")
    assert has_element?(view, "#run-reason", point)
    assert has_element?(view, "#run-facts", "Failed")
    assert has_element?(view, "#rail-reason", point)
    assert has_element?(view, "#e-9 .hero-x-mark-micro")
    assert has_element?(view, "#e-9", point)
    refute has_element?(view, "#run-why")
    for other <- @points -- [point], do: refute(render(view) =~ other)

    view = list(conn, scope, run)
    assert has_element?(view, "#{row(run)} .q-st-failed", "Failed")
    assert has_element?(view, "#runs-preview .q-st-failed", "Failed")
    assert has_element?(view, "#runs-preview .q-st-code", point)
  end

  defp assert_completed(conn, scope, run) do
    assert %Run{state: "completed", exit_state: "completed"} = run

    view = page(conn, scope, run)
    assert has_element?(view, "#run-state", "Completed")
    refute has_element?(view, "#run-reason")
    refute has_element?(view, "#rail-reason")
    refute has_element?(view, "#e-9 .hero-x-mark-micro")

    view = list(conn, scope, run)
    assert has_element?(view, "#{row(run)} .q-st-completed")
    refute has_element?(view, "#{row(run)} .q-st-failed")
  end

  test "a run whose agent escalated reads Failed, with the first point of its newest verdict",
       %{conn: conn, scope: scope, handed: handed} do
    escalated!(handed)
    assert_failed(conn, scope, exited!(handed))

    assert {:ok, %Run{state: "failed", exit_state: "completed"}} =
             Projector.rebuild(run!(handed))
  end

  test "a run that delivered output, then escalated, reads Failed",
       %{conn: conn, scope: scope, handed: handed} do
    push_output!(dispatch_run!(handed), run!(handed), understood_result())
    escalated!(handed)
    assert_failed(conn, scope, exited!(handed))
  end

  test "a run that escalated to wait on the answer to its open question reads Completed",
       %{conn: conn, scope: scope, handed: handed} do
    push_output!(dispatch_run!(handed), run!(handed), questions_result(["Which basket?"]))

    verdict!(handed, %{
      "verdict" => "escalate",
      "points" => [
        %{"text" => "The basket is not named.", "action" => "answer", "question" => "q1"}
      ]
    })

    assert_completed(conn, scope, exited!(handed))

    # Answered since, the question no longer waits: a rebuild reads the run as it ended.
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, handed.dispatch_run.work_item_id))
    {:ok, _answered} = Apiary.WorkItems.answer(scope, work_item, 1, %{"1" => "The small one."})
    assert {:ok, %Run{state: "completed"}} = Projector.rebuild(run!(handed))
  end

  test "a run that escalated while another run's question is open reads Failed",
       %{conn: conn, scope: scope, handed: handed} do
    questions!({:member_action, scope}, handed, [other_question(handed)])
    run_questions!(handed, [other_question(handed)])
    escalated!(handed)
    assert_failed(conn, scope, exited!(handed))
  end

  test "a run that escalated to wait on the answer to a question it reopened reads Completed",
       %{conn: conn, scope: scope, handed: handed} do
    answer = %{
      "option" => nil,
      "note" => "The small one.",
      "by" => %{"name" => "Ada"},
      "at" => @at
    }

    questions!({:member_action, scope}, handed, [other_question(handed, answer)])

    reopened =
      handed
      |> other_question()
      |> Map.put("history", [
        Map.put(answer, "reopened", %{"run" => handed.run.number, "at" => @at})
      ])

    run_questions!(handed, [reopened])

    verdict!(handed, %{
      "verdict" => "escalate",
      "points" => [
        %{"text" => "The basket is not named.", "action" => "answer", "question" => "q1"}
      ]
    })

    assert_completed(conn, scope, exited!(handed))
  end

  test "a run whose agent passed and qory then escalated reads Failed, with qory's point",
       %{conn: conn, scope: scope, handed: handed} do
    verdict!(handed, %{"verdict" => "passed"})
    suite = %{"text" => @suite_point, "action" => "run_again"}
    verdict!(handed, %{"verdict" => "escalate", "points" => [suite]})
    assert_failed(conn, scope, exited!(handed), @suite_point)
  end

  test "a run that passed reads Completed", %{conn: conn, scope: scope, handed: handed} do
    verdict!(handed, %{"verdict" => "passed"})
    assert_completed(conn, scope, exited!(handed))
  end

  test "a run whose verdict is of a kind Qory Apiary does not know reads Completed",
       %{conn: conn, scope: scope, handed: handed} do
    verdict!(handed, %{
      "verdict" => "approve-with-conditions",
      "points" => [%{"text" => @agent_point, "action" => "run_again"}]
    })

    assert_completed(conn, scope, exited!(handed))
  end

  test "a run whose run of the queue ended another way before its exit reads Completed",
       %{conn: conn, scope: scope, handed: handed} do
    escalated!(handed)

    {1, _ended} =
      Repo.update_all(
        from(d in DispatchRun, where: d.id == ^handed.dispatch_run.id),
        set: [state: :ended, end_cause: :closed]
      )

    assert_completed(conn, scope, exited!(handed))
  end
end

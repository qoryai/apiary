defmodule ApiaryWeb.WorkItemLive.QuestionsTabTest.NoSendRight do
  # A reader who may answer but may not send review comments: the form has no comment.
  def check(_scope, :"work_item.review_comment", _subject), do: {:error, :forbidden}
  def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
end

defmodule ApiaryWeb.WorkItemLive.QuestionsTabTest.NoAnswerRight do
  # A reader without `work_item.answer`: the questions are text.
  def check(_scope, :"work_item.answer", _subject), do: {:error, :forbidden}
  def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
end

defmodule ApiaryWeb.WorkItemLive.QuestionsTabTest do
  # The Questions tab of a work item's page (`ApiaryWeb.WorkItemLive.Show`, `/work/:number/
  # questions`): the open questions with the form that answers them, the answered questions
  # in groups by stage, the count in the tab bar, the line that points to the tab from a
  # stage's tab and from Explore's, the opening tab, and the texts of the form, which name
  # the stage that waits. A work item with a stage card (`taken_in_fixture/1`) and one with
  # none (`work_item_fixture/1`, the page as before the workflow model).
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake
  alias ApiaryWeb.WorkItemLive.QuestionsTabTest.{NoAnswerRight, NoSendRight}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"

  @options [
    %{"title" => "Redis", "explanation" => "The store the other services use."},
    %{"title" => "Postgres", "explanation" => "The database of the storefront."}
  ]

  @proposal """
  ## Facts

  The invoice PDF shows the shop's currency, not the order's.

  ## Proposed solution

  Read the currency from the order.
  """

  @open "#work-item-questions-open"
  @form "#work-item-questions-open-form"

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope} do
    workspace = scope.workspace

    :ok =
      Processes.record_declared(
        workspace,
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++
          ~w(shape-a-ticket build-it)
      )

    for workflow <- ~w(shape-a-ticket build-it) do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    for name <- ~w(spec test-features) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope)
    :ok
  end

  # The default process with Shape running a workflow, `outputs` its outputs.
  defp process!(scope, outputs \\ nil) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" =>
              outputs ||
                [
                  %{"type" => "spec", "required" => true},
                  %{"type" => "decision-record", "required" => false},
                  %{"type" => "mockup", "required" => false},
                  %{"type" => "test-features", "required" => false}
                ],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        stage ->
          stage
      end)

    {:ok, version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    version
  end

  ## Addresses and reads

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp page(scope, number, rest \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> rest

  defp questions(scope, number), do: page(scope, number, "/questions")
  defp stage(scope, number, id \\ @shape), do: page(scope, number, "/stages/#{id}")

  defp run_path(scope, number),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{number}"

  defp attempt(work_item), do: newest_run(work_item).attempt

  # The text of the element, white space folded.
  defp line(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # The texts of the elements the selector matches, white space folded, in the page's order.
  defp texts(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  # The DOM ids of the elements the selector matches, in the page's order.
  defp ids(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> hd()))
  end

  # The stage labels of the rows of Answered questions, in the page's order.
  defp stage_labels(view),
    do: texts(view, ~s(#work-item-questions-answered-list details > summary > [id$="-stage"]))

  # The line "Asked in <stage>, Run N" under the question `number`.
  defp asked(view, number) do
    view
    |> texts("#work-item-questions-question-#{number} .q-xp-by")
    |> Enum.find(&String.starts_with?(&1, "Asked in"))
  end

  # As `line/2`, with a link's text followed by the full stop that ends the sentence.
  defp sentence(view, selector),
    do: view |> line(selector) |> String.replace(~r/\s+\./, ".")

  defp question_document(work_item) do
    {_version, document} = Apiary.Explore.Questions.newest(work_item)
    document
  end

  # The number of the run that asked the question `id`, or reopened it last.
  defp run_of(work_item, id) do
    question = Enum.find(question_document(work_item)["questions"], &(&1["id"] == id))

    reopened =
      for entry <- question["history"] || [],
          run = get_in(entry, ["reopened", "run"]),
          do: run

    List.last(reopened) || question["asked"]["run"]
  end

  ## Work items with a stage card

  defp push!(run, work_item, type, text) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        reload(work_item),
        type,
        [%{filename: "#{type}.md", content_type: "text/markdown", binary: text}],
        name: "main",
        stage_id: run.stage_id
      )

    version
  end

  defp passed!(run) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "verdict",
        %{"verdict" => "passed"},
        stage_id: run.stage_id
      )
  end

  # A work item at Shape: Explore's proposal confirmed, and Shape's first run queued.
  defp at_shape!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
    reload(work_item)
  end

  # A work item whose Shape run wrote spec and `questions`, so Shape waits for answers.
  defp waiting!(scope, questions \\ ["Which basket?", "Which sale?"]) do
    work_item = at_shape!(scope)

    work_item
    |> end_run!(fn run, registered ->
      push!(run, work_item, "spec", "## The spec text")
      push_result!(run, registered, questions_result(questions))
    end)
    |> reload()
  end

  defp decision(question) do
    %{
      "question" => question,
      "options" => @options,
      "option" => "Redis",
      "reason" => "The other services use Redis."
    }
  end

  # As `waiting!/2`, with a decision of the run, chosen and not answered, after the questions.
  defp waiting_with_decision!(scope) do
    work_item = at_shape!(scope)

    work_item
    |> end_run!(fn run, registered ->
      push!(run, work_item, "spec", "## The spec text")
      push_result!(run, registered, questions_result(["Which basket?"]))
      push_decided!(run, registered, [decision("Which store keeps the baskets?")])
    end)
    |> reload()
  end

  # Answers every open question of `work_item` with a note: queues the next run.
  defp answer_all!(scope, work_item) do
    answers =
      for %{"id" => id, "state" => "open"} <- question_document(work_item)["questions"],
          do: %{"id" => id, "option" => nil, "note" => "Answer to #{id}."}

    {:ok, _answered} = WorkItems.answer(scope, work_item, attempt(work_item), answers)
    reload(work_item)
  end

  # A work item at Shape's gate whose two questions, asked by Shape's first run, a member
  # answered.
  defp answered_at_gate!(scope) do
    work_item = scope |> waiting!() |> then(&answer_all!(scope, &1))

    work_item
    |> end_run!(fn run, _registered ->
      push!(run, work_item, "spec", "## The spec text")
      passed!(run)
    end)
    |> reload()
  end

  # Shape asked q1 and q2 and a member answered both; Shape reached its gate; the work item
  # moved back to Explore, whose run asked q3, and a member answered q3. The questions were
  # asked in the order q1 (Shape), q2 (Shape), q3 (Explore), the process order is Explore,
  # Shape.
  defp asked_at_two_stages!(scope) do
    work_item = answered_at_gate!(scope)
    assert work_item.stage_state == :at_gate
    {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

    work_item = work_item |> reload() |> end_run!(questions_result(["Which store?"])) |> reload()
    assert work_item.stage_state == :waiting_answers
    answer_all!(scope, work_item)
  end

  # Explore asked q1 and q2 and a member answered both; Shape's first run reopened q1 and
  # a member answered it again. q1 belongs to Shape's group now, q2 to Explore's.
  defp reopened_at_shape!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(questions_result())
    work_item = scope |> answer_all!(work_item) |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, attempt(work_item))
    work_item = reload(work_item)

    work_item =
      work_item
      |> end_run!(fn run, registered ->
        questions =
          Enum.map(question_document(work_item)["questions"], fn
            %{"id" => "q1", "answer" => answer} = question ->
              at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
              reopened = Map.put(answer, "reopened", %{"run" => registered.number, "at" => at})

              question
              |> Map.delete("answer")
              |> Map.put("state", "open")
              |> Map.put("history", (question["history"] || []) ++ [reopened])

            question ->
              question
          end)

        push!(run, work_item, "spec", "## The spec text")

        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "questions",
            [Apiary.Explore.Questions.file(%{"questions" => questions})],
            name: "main",
            stage_id: run.stage_id
          )

        passed!(run)
      end)
      |> reload()

    assert work_item.stage_state == :waiting_answers
    answer_all!(scope, work_item)
  end

  ## Work items with no stage card

  # Run 1 proposes, run 2 writes two questions: the proposal waits and the questions are open.
  defp asked_after_proposal!(scope, opts \\ []) do
    work_item = work_item_fixture(scope)
    explore_run_fixture(work_item, result: understood_result(%{"message" => @proposal}))

    explore_run_fixture(
      work_item,
      [result: questions_result(["Which currency?", "Should the credit note change too?"])] ++
        opts
    )

    work_item
  end

  # The workspace with one stack row with a workflow, `explore-a-ticket`, in place of the
  # two rows of the setup: the next run of a work item in no stage has that row's
  # workflow, and with two rows it would end when it is queued.
  defp one_workflow_row!(scope) do
    Repo.delete_all(
      from s in Apiary.Stacks.Stack,
        where: s.workspace_id == ^scope.workspace.id and not is_nil(s.workflow)
    )

    Repo.insert!(%Apiary.Stacks.Stack{
      organisation_id: scope.workspace.organisation_id,
      workspace_id: scope.workspace.id,
      workflow: "explore-a-ticket",
      access: :read
    })
  end

  # A work item whose first run asked a question: no proposal yet.
  defp asked_first!(scope) do
    work_item = work_item_fixture(scope)
    explore_run_fixture(work_item, result: questions_result(["Which currency?"]))
    work_item
  end

  describe "the open and answered questions of a work item with a stage card" do
    test "an open question: the stage and the run that asked it, the run linked", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      run = run_of(work_item, "q1")

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#{@open}-h", "Open questions")
      refute has_element?(view, "#{@open} h3", "Open questions")
      refute has_element?(view, "#work-item-questions-answered")

      assert asked(view, 1) == "Asked in Shape, attempt 2"
      assert asked(view, 2) == "Asked in Shape, attempt 2"

      assert has_element?(
               view,
               ~s|#work-item-questions-question-1 .q-xp-by a.q-link[href="#{run_path(scope, run)}"]|,
               "attempt 2"
             )

      assert has_element?(view, "#{@open}-answer-1")
      assert has_element?(view, "#{@open}-answer-2")
    end

    test "the answered questions of two stages: one list in the order asked, each with its stage",
         %{conn: conn, scope: scope} do
      work_item = asked_at_two_stages!(scope)

      # The agents asked q1 and q2 at Shape before they asked q3 at Explore.
      assert run_of(work_item, "q1") < run_of(work_item, "q3")

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      refute has_element?(view, @open)
      assert has_element?(view, "#work-item-questions-answered-h", "Answered questions")

      # No groups: the rows read 1, 2, 3, and each names its stage.
      list = "#work-item-questions-answered-list"
      refute has_element?(view, "#{list} h3")

      assert ids(view, "#{list} .q-xp-closed > details") == [
               "work-item-questions-question-1",
               "work-item-questions-question-2",
               "work-item-questions-question-3"
             ]

      assert stage_labels(view) == ["Shape", "Shape", "Explore"]

      assert has_element?(view, "#work-item-questions-question-1-answer", "Answer to q1.")
      assert has_element?(view, "#work-item-questions-question-1-answer-who", "You answered")
    end

    test "each answered question: the stage and the linked run that asked it", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_two_stages!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      for {n, id, stage, attempt} <- [
            {1, "q1", "Shape", 2},
            {2, "q2", "Shape", 2},
            {3, "q3", "Explore", 4}
          ] do
        run = run_of(work_item, id)

        assert asked(view, n) == "Asked in #{stage}, attempt #{attempt}"

        assert has_element?(
                 view,
                 ~s|#work-item-questions-question-#{n} a.q-link[href="#{run_path(scope, run)}"]|,
                 "attempt #{attempt}"
               )
      end
    end

    test "a question that a later run reopened: in its place, with that run's stage",
         %{conn: conn, scope: scope} do
      work_item = reopened_at_shape!(scope)

      # q1 was asked at Explore, and Shape's run reopened it.
      shape_run = run_of(work_item, "q1")
      explore_run = run_of(work_item, "q2")
      assert shape_run > explore_run

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      # q1 keeps its place, first, and names the stage of the run that reopened it.
      assert ids(view, "#work-item-questions-answered-list .q-xp-closed > details") == [
               "work-item-questions-question-1",
               "work-item-questions-question-2"
             ]

      assert stage_labels(view) == ["Shape", "Explore"]

      assert asked(view, 1) == "Asked in Shape, attempt 3"
      assert asked(view, 2) == "Asked in Explore, attempt 1"

      assert has_element?(
               view,
               ~s|#work-item-questions-question-1 a.q-link[href="#{run_path(scope, shape_run)}"]|
             )
    end

    test "open questions beside answered ones: both frames, the form only over the open", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_two_stages!(scope)

      # Explore's next run asks one more question.
      work_item = work_item |> end_run!(questions_result(["Which plan?"])) |> reload()
      assert work_item.stage_state == :waiting_answers

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#{@open}-h", "Open questions")
      assert has_element?(view, "#{@form} #work-item-questions-question-4")
      refute has_element?(view, "#{@form} #work-item-questions-question-3")
      assert has_element?(view, "#work-item-questions-answered-h", "Answered questions")
      assert has_element?(view, "#work-item-questions-answered #work-item-questions-question-3")
    end

    test "the form lists the decisions of the stage that waits; an earlier stage's stay on its tab",
         %{conn: conn, scope: scope} do
      explore_decision = "Which store keeps the baskets?"
      shape_decision = "Which store keeps the orders?"

      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          push_decided!(run, registered, [decision(explore_decision)])
        end)

      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)
      work_item = reload(work_item)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_result!(run, registered, questions_result(["Which basket?"]))
          push_decided!(run, registered, [decision(shape_decision)])
        end)
        |> reload()

      assert work_item.stage_state == :waiting_answers

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      # Shape waits: its decision is in the form, Explore's is not.
      decisions = "#{@form} #{@open}-decisions"
      assert has_element?(view, decisions, shape_decision)
      refute has_element?(view, @open, explore_decision)
      assert has_element?(view, "#{@open}-decision-3", shape_decision)
      refute has_element?(view, "#{@open}-decision-1")

      # Explore's decision stays in the Decisions frame of Explore's tab, and only there.
      {:ok, explore_view, _html} = live(conn, stage(scope, work_item.number, @explore))
      assert has_element?(explore_view, "#work-item-explore-decisions", explore_decision)
      refute has_element?(explore_view, "#work-item-explore-decisions", shape_decision)

      listed = fn html, text -> length(String.split(html, text)) - 1 end
      assert listed.(render(view), explore_decision) == 0
      assert listed.(render(view), shape_decision) == 1
      assert listed.(render(explore_view), explore_decision) == 1
    end

    test "a withdrawn question: under Answered questions with its stage and the Withdrawn badge",
         %{conn: conn, scope: scope} do
      work_item = waiting!(scope)
      withdraw!(newest_run(work_item), work_item, "q1")

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      answered = "#work-item-questions-answered"
      assert line(view, "#work-item-questions-question-1-stage") == "Shape"
      assert has_element?(view, "#{answered} #work-item-questions-question-1", "Which basket?")
      assert has_element?(view, "#{answered} #work-item-questions-question-1 .badge", "Withdrawn")

      # The other question stays open, with its field.
      assert has_element?(view, "#{@form} #work-item-questions-question-2")
      refute has_element?(view, "#{@form} #work-item-questions-question-1")
      refute has_element?(view, "#{@open}-answer-1")
      assert has_element?(view, "#{@open}-answer-2")
    end
  end

  describe "the open and answered questions of a work item with no stage card" do
    test "each question names Explore and its run", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      one_workflow_row!(scope)
      run = run_of(work_item, "q1")

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert asked(view, 1) == "Asked in Explore, attempt 2"

      assert has_element?(
               view,
               ~s|#work-item-questions-question-1 a.q-link[href="#{run_path(scope, run)}"]|,
               "attempt 2"
             )

      # Answered, each question names Explore.
      {:ok, _answered} =
        WorkItems.answer(scope, work_item, 2, [
          %{"id" => "q1", "option" => nil, "note" => "The order's."},
          %{"id" => "q2", "option" => nil, "note" => "Yes."}
        ])

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert ids(view, "#work-item-questions-answered-list .q-xp-closed > details") == [
               "work-item-questions-question-1",
               "work-item-questions-question-2"
             ]

      assert stage_labels(view) == ["Explore", "Explore"]
    end

    test "a withdrawn question: with Explore and the Withdrawn badge", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      withdraw!(newest_run(work_item), work_item, "q1")

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      answered = "#work-item-questions-answered"
      assert line(view, "#work-item-questions-question-1-stage") == "Explore"
      assert has_element?(view, "#{answered} #work-item-questions-question-1 .badge", "Withdrawn")
      assert has_element?(view, "#{@form} #work-item-questions-question-2")
    end
  end

  describe "the tab bar" do
    test "the open questions are counted beside Questions, before the Thread", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      assert has_element?(view, "#work-item-tabs-questions", "Questions")
      assert line(view, "#work-item-tabs-questions .q-tabs-n") == "2"
      assert has_element?(view, "#work-item-tabs-questions .hero-question-mark-circle")

      assert has_element?(
               view,
               ~s|#work-item-tabs-questions[href="#{questions(scope, work_item.number)}"]|
             )

      tabs = view |> element("#work-item-tabs") |> render()
      [before_questions, after_questions] = String.split(tabs, ~s|id="work-item-tabs-questions"|)
      assert before_questions =~ ~s|id="work-item-tabs-ticket"|
      assert after_questions =~ ~s|id="work-item-tabs-thread"|
    end

    test "the count has no digit once no question is open, and the tab stays", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_two_stages!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      assert has_element?(view, "#work-item-tabs-questions", "Questions")
      refute has_element?(view, "#work-item-tabs-questions .q-tabs-n")
    end

    test "a work item with no question has no Questions tab", %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      refute has_element?(view, "#work-item-tabs-questions")
    end

    test "with no stage card: Ticket, Explore, Questions and Thread, as soon as a question exists",
         %{conn: conn, scope: scope} do
      proposed = work_item_fixture(scope)
      explore_run_fixture(proposed, result: understood_result(%{"message" => @proposal}))

      {:ok, view, _html} = live(conn, page(scope, proposed.number, "/ticket"))
      refute has_element?(view, "#work-item-tabs-questions")

      work_item = asked_first!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      tabs = view |> element("#work-item-tabs") |> render()

      assert Regex.scan(~r/id="work-item-tabs-([a-z]+)"/, tabs, capture: :all_but_first) ==
               [["ticket"], ["explore"], ["questions"], ["thread"]]

      assert line(view, "#work-item-tabs-questions .q-tabs-n") == "1"
    end
  end

  describe "the Open questions frame on a stage's tab and on Explore's" do
    test "the waiting stage's tab: its open questions with the form, below the outputs", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      {:ok, view, html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-questions-open-h", "Open questions")
      assert has_element?(view, "#work-item-tab-questions-open-form")
      assert has_element?(view, "#work-item-tab-questions-question-1", "Which basket?")
      assert has_element?(view, "#work-item-tab-questions-question-2", "Which sale?")

      assert has_element?(
               view,
               "#work-item-tab-questions-open-go",
               "Send answers"
             )

      refute has_element?(view, "#work-item-tab-questions-line")

      # The outputs, then the questions, then the runs fold.
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
      assert at.("work-item-tab-output-spec") < at.("work-item-tab-questions-open")
      assert at.("work-item-tab-questions-open") < at.("work-item-record")
    end

    test "a run's decision sits in the frame's form while a question is open", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_with_decision!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      # While a question is open, the run's decision is in the frame's form, as on the
      # Questions tab, and the tab has no Decisions frame.
      assert has_element?(view, "#work-item-tab-questions-open-decisions")
      refute has_element?(view, "#work-item-tab-decisions")
    end

    test "every question's last answer reads Give your own option, on both tabs", %{
      conn: conn,
      scope: scope
    } do
      work_item =
        waiting!(scope, [
          %{"question" => "Which store keeps the baskets?", "options" => @options},
          %{"question" => "Which sale?", "options" => @options}
        ])

      for {address, prefix} <- [
            {stage(scope, work_item.number), "work-item-tab-questions"},
            {questions(scope, work_item.number), "work-item-questions"}
          ] do
        {:ok, view, _html} = live(conn, address)

        for n <- [1, 2] do
          assert texts(view, "##{prefix}-question-#{n} .q-xp-opt-t") ==
                   ["Redis", "Postgres", "Give your own option"]
        end
      end
    end

    test "one draft: an answer picked on the stage's tab shows on the Questions tab, and back",
         %{conn: conn, scope: scope} do
      work_item =
        waiting!(scope, [%{"question" => "Which store?", "options" => @options}, "Which sale?"])

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_change(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"option" => "2", "note" => "The storefront's."}}
      })

      render_patch(view, questions(scope, work_item.number))

      assert has_element?(view, "#work-item-questions-open-answer-1-2[checked]")
      assert has_element?(view, "#work-item-questions-open-answer-1", "The storefront's.")

      view
      |> element(@form)
      |> render_change(%{
        "number" => "#{work_item.number}",
        "answers" => %{
          "q1" => %{"option" => "2", "note" => "The storefront's."},
          "q2" => %{"note" => "The spring sale."}
        }
      })

      render_patch(view, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-questions-open-answer-1-2[checked]")
      assert has_element?(view, "#work-item-tab-questions-open-answer-1", "The storefront's.")
      assert has_element?(view, "#work-item-tab-questions-open-answer-2", "The spring sale.")
    end

    test "a round sent from the stage's tab stores the answer and queues the next run", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope, ["Which basket?"])
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      before = attempt(work_item)

      view
      |> element("#work-item-tab-questions-open-form")
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "The cart."}}
      })

      assert has_element?(view, "#spend-dialog-title", "Send answers?")
      assert has_element?(view, "#spend-dialog-go", "Send answers")

      assert has_element?(
               view,
               ~s|#spend-dialog[data-return="work-item-tab-questions-open-go"]|
             )

      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @shape, attempt: attempt} =
               newest_run(work_item)

      assert attempt == before + 1

      assert %{"state" => "answered", "answer" => %{"option" => nil, "note" => "The cart."}} =
               Enum.find(question_document(reload(work_item))["questions"], &(&1["id"] == "q1"))

      refute has_element?(view, "#work-item-tab-questions-open-form")
    end

    test "Answer the questions opens the stage's tab at the frame", %{conn: conn, scope: scope} do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))

      assert has_element?(
               view,
               ~s|a[href="#{stage(scope, work_item.number)}#work-item-tab-questions-open"]|,
               "Answer the questions"
             )
    end

    test "a stage whose questions are all answered keeps the line to the Questions tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = answered_at_gate!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      refute has_element?(view, "#work-item-tab-questions-open")

      assert sentence(view, "#work-item-tab-questions-line") ==
               "The agents of this stage asked 2 questions. See them on the Questions tab."

      assert has_element?(
               view,
               ~s|#work-item-tab-questions-line a[href="#{questions(scope, work_item.number)}"]|,
               "Questions tab"
             )
    end

    test "a stage's tab counts only the answered questions of that stage", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_at_two_stages!(scope)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert sentence(view, "#work-item-tab-questions-line") =~ "asked 2 questions. See them"

      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))
      assert sentence(view, "#work-item-explore-questions-line") =~ "asked 1 question. See it"
    end

    test "a move back to Explore: Shape's tab shows Shape's open questions as text", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)
      work_item = reload(work_item)
      assert work_item.stage_id == @explore

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      assert has_element?(view, "#work-item-tab-questions-question-1", "Which basket?")
      assert has_element?(view, "#work-item-tab-questions-question-2", "Which sale?")
      refute has_element?(view, "#work-item-tab-questions-open-form")
      refute has_element?(view, "#work-item-tab-questions-line")
    end

    test "a stage with no question has neither the frame nor the line", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      refute has_element?(view, "#work-item-tab-questions-open")
      refute has_element?(view, "#work-item-tab-questions-line")
    end

    test "Explore's tab at Explore: the frame with the form", %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result(["Which basket?"]))
      {:ok, view, _html} = live(conn, stage(scope, work_item.number, @explore))

      assert has_element?(view, "#work-item-explore-questions-open-form")
      assert has_element?(view, "#work-item-explore-questions-question-1", "Which basket?")

      assert has_element?(
               view,
               "#work-item-explore-questions-open-go",
               "Send answers"
             )

      refute has_element?(view, "#work-item-explore-questions-line")
    end

    test "Explore's tab with no stage card: the frame with the form", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      {:ok, view, html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-explore-questions-open-form")
      assert has_element?(view, "#work-item-explore-questions-open", "Which currency?")
      refute has_element?(view, "#work-item-explore-questions-line")

      # The proposal, then the questions.
      at = &(:binary.match(html, ~s|id="#{&1}"|) |> elem(0))
      assert at.("work-item-explore-proposal") < at.("work-item-explore-questions-open")
    end
  end

  describe "the order of the Questions tab" do
    test "the unanswered questions come first, then the answered ones", %{
      conn: conn,
      scope: scope
    } do
      # Explore asked q1, which a member answered; Shape's first run asks q2.
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result(["Which currency?"]))
      work_item = scope |> answer_all!(work_item) |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, attempt(work_item))
      work_item = reload(work_item)

      work_item
      |> end_run!(fn run, registered ->
        push!(run, work_item, "spec", "## The spec text")
        push_result!(run, registered, questions_result(["Which basket?"]))
      end)

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert ids(view, "#work-item-questions > section") ==
               ["work-item-questions-open", "work-item-questions-answered"]
    end
  end

  describe "the numbers of the questions" do
    # A run's decision whose second option names question 1.
    defp names_question_1(question) do
      %{
        "question" => question,
        "options" => [
          %{"title" => "Under the cart", "explanation" => "Fits on a phone."},
          %{"title" => "Next to the cart", "explanation" => "The answer to question 1."}
        ],
        "option" => "Under the cart",
        "reason" => "On a phone, the two don't fit on one line."
      }
    end

    test "with no open question: the answered question keeps 1, the later decision 2", %{
      conn: conn,
      scope: scope
    } do
      # Shape's first run asked q1, which a member answered; Shape's next run decided q2,
      # whose option names question 1, and passed.
      work_item = scope |> waiting!(["Which basket?"]) |> then(&answer_all!(scope, &1))

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_decided!(run, registered, [names_question_1("Where does the basket show?")])
          passed!(run)
        end)
        |> reload()

      assert work_item.stage_state == :at_gate

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(
               view,
               "#work-item-questions-answered #work-item-questions-question-1",
               "Which basket?"
             )

      refute has_element?(view, "#work-item-questions-question-2")

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      row = "#work-item-tab-decisions-decision-2"
      assert has_element?(view, row, "2. Where does the basket show?")
      assert has_element?(view, row, "The answer to question 1.")
      refute has_element?(view, "#work-item-tab-decisions-decision-1")
    end

    test "with an open question: decided, answered and open questions keep the order asked", %{
      conn: conn,
      scope: scope
    } do
      # Shape's first run decided q1, whose option names question 1, and asked q2, which a
      # member answered; Shape's next run asked q3.
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_decided!(run, registered, [names_question_1("Where does the basket show?")])
          push_result!(run, registered, questions_result(["Which basket?"]))
        end)
        |> reload()

      work_item = answer_all!(scope, work_item)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_result!(run, registered, questions_result(["Which shelf?"]))
        end)
        |> reload()

      assert work_item.stage_state == :waiting_answers

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#{@open}-decision-1", "1. Where does the basket show?")
      assert has_element?(view, "#{@open}-decision-1", "The answer to question 1.")

      assert has_element?(
               view,
               "#work-item-questions-answered #work-item-questions-question-2",
               "Which basket?"
             )

      assert has_element?(view, "#{@form} #work-item-questions-question-3", "Which shelf?")
    end
  end

  describe "the output frame and the version of the questions" do
    test "a stage's tab lists the output Questions again, after the others", %{
      conn: conn,
      scope: scope
    } do
      process!(scope, [
        %{"type" => "spec", "required" => true},
        %{"type" => "questions", "required" => false}
      ])

      work_item = waiting!(scope)
      assert "questions" in Enum.map(Stages.status(work_item).outputs, & &1.type)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-tab-output-spec")
      assert has_element?(view, "#work-item-tab-output-questions-h", "Questions")

      assert ids(view, "[id^=work-item-tab-output-][id$=-h]") ==
               ["work-item-tab-output-spec-h", "work-item-tab-output-questions-h"]
    end

    test "the runs fold line has no questions vN, on the stage tab, Ticket, Thread and Explore's tab",
         %{conn: conn, scope: scope} do
      work_item = waiting!(scope)

      for {address, version} <- [
            {stage(scope, work_item.number), "spec v1"},
            {stage(scope, work_item.number, @explore), "proposal v1"},
            {page(scope, work_item.number, "/ticket"), "spec v1"},
            {page(scope, work_item.number, "/thread"), "spec v1"}
          ] do
        {:ok, view, _html} = live(conn, address)

        assert has_element?(view, "#work-item-record-fold > summary", version)
        refute has_element?(view, "#work-item-record-fold > summary", "questions v")
      end
    end

    test "Explore's runs fold line with no stage card has no questions vN", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/explore"))

      assert has_element?(view, "#work-item-record-fold > summary", "2 attempts")
      assert has_element?(view, "#work-item-record-fold > summary", "proposal v1")
      refute has_element?(view, "#work-item-record-fold > summary", "questions v")
    end

    test "the gate card's output list has no questions vN", %{conn: conn, scope: scope} do
      process!(scope, [
        %{"type" => "spec", "required" => true},
        %{"type" => "questions", "required" => false}
      ])

      work_item = answered_at_gate!(scope)
      assert work_item.stage_state == :at_gate
      assert "questions" in Enum.map(Stages.status(work_item).outputs, & &1.type)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-stage-gate-output-spec", "spec v")
      refute has_element?(view, "#work-item-stage-gate-output-questions")
      refute has_element?(view, "#work-item-stage-gate", "questions v")
    end

    test "the About list of Request changes has no questions vN", %{conn: conn, scope: scope} do
      process!(scope, [
        %{"type" => "spec", "required" => true},
        %{"type" => "questions", "required" => false}
      ])

      work_item = answered_at_gate!(scope)

      # The questions have a version, so the list could name them.
      assert %{version: %{number: _number}} =
               Enum.find(Stages.status(work_item).outputs, &(&1.type == "questions"))

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      view |> element("#work-item-stage-gate-ask-changes") |> render_click()

      assert has_element?(view, "#work-item-stage-gate-changes-version option", "spec v")
      refute has_element?(view, "#work-item-stage-gate-changes-version option", "questions")
    end

    test "the Artifacts list still lists questions vN", %{conn: conn, scope: scope} do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, stage(scope, work_item.number))

      assert has_element?(view, "#work-item-artifact-list", "questions v1")
    end
  end

  describe "the tab a work item opens on" do
    test "Shape's tab, with its questions frame, while Shape waits for answers", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]")
      assert has_element?(view, "#work-item-tab-questions-open-form")
    end

    test "Shape's tab once the questions are answered and Shape is at its gate", %{
      conn: conn,
      scope: scope
    } do
      work_item = answered_at_gate!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]")
      refute has_element?(view, "#work-item-tabs-questions[aria-current=page]")
    end

    test "Shape's tab with no question", %{conn: conn, scope: scope} do
      work_item = at_shape!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-#{@shape}[aria-current=page]")
    end

    test "Explore's stage waiting for answers opens on Explore's tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result(["Which basket?"]))
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-explore[aria-current=page]")
      assert has_element?(view, "#work-item-explore-questions-open-form")
    end

    test "a work item whose run is closed over its questions opens on the usual tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      {:ok, _closed} = WorkItems.close(scope, work_item)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-ticket[aria-current=page]")
      refute has_element?(view, "#work-item-tabs-questions[aria-current=page]")
    end

    test "with no stage card: Explore's tab while the work item needs answers", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-explore[aria-current=page]")
      assert has_element?(view, "#work-item-explore-questions-open-form")
    end

    test "with no stage card: the usual tab once the questions are answered", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      one_workflow_row!(scope)

      {:ok, _answered} =
        WorkItems.answer(scope, work_item, 2, [
          %{"id" => "q1", "option" => nil, "note" => "The order's."},
          %{"id" => "q2", "option" => nil, "note" => "Yes."}
        ])

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-tabs-questions[aria-current=page]")
      assert has_element?(view, "#work-item-tabs-questions")
    end

    test "with no stage card and no question: the usual tab", %{conn: conn, scope: scope} do
      work_item = work_item_fixture(scope)
      explore_run_fixture(work_item, result: understood_result(%{"message" => @proposal}))

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      refute has_element?(view, "#work-item-tabs-questions")
      assert has_element?(view, "#work-item-tabs [aria-current=page]")
    end
  end

  describe "/questions" do
    test "a work item with no question patches to the work item's address", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)
      to = page(scope, work_item.number)

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, questions(scope, work_item.number))
    end

    test "with no stage card, a work item with no question patches to the work item's address",
         %{conn: conn, scope: scope} do
      work_item = work_item_fixture(scope)
      explore_run_fixture(work_item, result: understood_result(%{"message" => @proposal}))
      to = page(scope, work_item.number)

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, questions(scope, work_item.number))
    end

    test "a work item whose only question is a decision of the run has no Questions tab", %{
      conn: conn,
      scope: scope
    } do
      work_item = at_shape!(scope)

      work_item =
        work_item
        |> end_run!(fn run, registered ->
          push!(run, work_item, "spec", "## The spec text")
          push_decided!(run, registered, [decision("Which store keeps the baskets?")])
          passed!(run)
        end)
        |> reload()

      to = page(scope, work_item.number)

      assert {:error, {:live_redirect, %{to: ^to}}} =
               live(conn, questions(scope, work_item.number))

      {:ok, view, _html} = live(conn, page(scope, work_item.number, "/ticket"))
      refute has_element?(view, "#work-item-tabs-questions")
    end
  end

  # The eight variants of the form's caption, by whether the form has the comment, whether a
  # decision of the run is open to change, and what the next run updates.
  @captions [
    {true, true, :outputs,
     "Send answers runs Shape again. The agent reads your answers, your changed decisions and your comment, and writes the next outputs."},
    {true, false, :outputs,
     "Send answers runs Shape again. The agent reads your answers and your comment, and writes the next outputs."},
    {false, true, :outputs,
     "Send answers runs Shape again. The agent reads your answers and your changed decisions, and writes the next outputs."},
    {false, false, :outputs,
     "Send answers runs Shape again. The agent reads your answers and writes the next outputs."},
    {true, true, :proposal,
     "Send answers runs Explore again. The agent reads your answers, your changed decisions and your comment, and writes the next proposal."},
    {true, false, :proposal,
     "Send answers runs Explore again. The agent reads your answers and your comment, and writes the next proposal."},
    {false, true, :proposal,
     "Send answers runs Explore again. The agent reads your answers and your changed decisions, and writes the next proposal."},
    {false, false, :proposal,
     "Send answers runs Explore again. The agent reads your answers and writes the next proposal."}
  ]

  describe "the form's texts name the stage" do
    for {commenting, change, updates, caption} <- @captions do
      test "the caption with commenting #{commenting}, changed decisions #{change}, #{updates}",
           %{conn: conn, scope: scope} do
        view = form_view(conn, scope, unquote(commenting), unquote(change), unquote(updates))

        assert line(view, "#{@open}-cap") == unquote(caption)
      end
    end

    test "the comment label and the button at a stage after Explore", %{conn: conn, scope: scope} do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert line(view, "#{@form} .q-xp-comment label") == "Comment on Shape's outputs"
      assert has_element?(view, "#{@open}-go[disabled]", "Send answers")
      refute has_element?(view, "#{@open}-go", "Run Shape again")
    end

    test "the comment label and the button at Explore, over a proposal", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert line(view, "#{@form} .q-xp-comment label") == "Comment on the whole proposal"
      assert has_element?(view, "#{@open}-go[disabled]", "Send answers")
    end

    test "the button at Explore with a stage card, over no proposal", %{conn: conn, scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result(["Which basket?"]))
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#{@open}-go", "Send answers")
      refute has_element?(view, "#{@form} .q-xp-comment")
    end

    test "the button and the caption name the stage after a move back to Explore", %{
      conn: conn,
      scope: scope
    } do
      work_item = answered_at_gate!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      work_item =
        work_item |> reload() |> end_run!(questions_result(["Which store?"])) |> reload()

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#{@open}-go", "Send answers")

      assert line(view, "#{@open}-cap") =~
               "Send answers runs Explore again."
    end
  end

  # The Questions tab of a work item that waits for answers, as a view, with the form's
  # comment (`commenting`), a decision of the run that a reader may change (`change`), and
  # a next run that updates Shape's `:outputs` or Explore's `:proposal`.
  defp form_view(conn, scope, commenting, change, updates) do
    work_item =
      case {updates, change} do
        {:outputs, false} ->
          waiting!(scope, ["Which basket?"])

        {:outputs, true} ->
          waiting_with_decision!(scope)

        {:proposal, change} ->
          opts =
            if change, do: [decisions: [decision("Which store keeps the baskets?")]], else: []

          asked_after_proposal!(scope, opts)
      end

    if not commenting, do: :ok = Apiary.Edition.put_test_stub(NoSendRight)

    {:ok, view, _html} = live(conn, questions(scope, work_item.number))
    assert has_element?(view, @form)
    assert has_element?(view, "#{@open}-decisions") == change
    assert has_element?(view, "#{@form} .q-xp-comment") == commenting
    view
  end

  describe "answering from the Questions tab" do
    test "the answer asks to spend, then queues Shape's next run", %{conn: conn, scope: scope} do
      work_item = waiting!(scope, ["Which basket?"])
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      before = attempt(work_item)

      view
      |> element(@form)
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "The cart."}}
      })

      assert has_element?(view, "#spend-dialog-title", "Send answers?")
      assert has_element?(view, "#spend-dialog-go", "Send answers")
      assert has_element?(view, ~s|#spend-dialog[data-return="work-item-questions-open-go"]|)
      assert attempt(work_item) == before

      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @shape, attempt: attempt} =
               newest_run(work_item)

      assert attempt == before + 1
      assert has_element?(view, "#work-item-questions-question-1-answer", "The cart.")
      refute has_element?(view, @form)
    end

    test "cancel in the dialog starts nothing and keeps the draft", %{conn: conn, scope: scope} do
      work_item = waiting!(scope, ["Which basket?"])
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      before = attempt(work_item)

      drafted = %{
        "number" => "#{work_item.number}",
        "answers" => %{"q1" => %{"note" => "The cart."}},
        "comment" => "Name the field."
      }

      view |> element(@form) |> render_change(drafted)
      view |> element(@form) |> render_submit(drafted)
      assert has_element?(view, "#spend-dialog-title", "Send answers?")

      view |> element("#spend-dialog-cancel") |> render_click()
      refute has_element?(view, "#spend-dialog")
      assert attempt(work_item) == before
      assert has_element?(view, "#{@open}-comment", "Name the field.")
      assert has_element?(view, "#{@open}-answer-1", "The cart.")
    end

    test "with no stage card: the dialog names Explore, and Explore's next run is queued", %{
      conn: conn,
      scope: scope
    } do
      work_item = asked_after_proposal!(scope)
      one_workflow_row!(scope)

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      view
      |> element(@form)
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q2" => %{"note" => "Yes."}}
      })

      assert has_element?(view, "#spend-dialog-title", "Send answers?")
      assert has_element?(view, "#spend-dialog-go", "Send answers")
      assert has_element?(view, ~s|#spend-dialog[data-return="work-item-questions-open-go"]|)

      confirm_spend(view)

      assert %DispatchRun{state: :waiting, attempt: 3} = newest_run(work_item)
      # The answered question keeps its number, 2, the place it was asked in.
      assert has_element?(view, "#work-item-questions-question-2-answer", "Yes.")
    end

    test "Run another round at Explore after a move back runs Explore's next round", %{
      conn: conn,
      scope: scope
    } do
      work_item = answered_at_gate!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)

      work_item =
        work_item |> reload() |> end_run!(questions_result(["Which store?"])) |> reload()

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      view
      |> element(@form)
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{"q3" => %{"note" => "The spring sale."}}
      })

      assert has_element?(view, "#spend-dialog-title", "Send answers?")
      confirm_spend(view)

      assert %DispatchRun{state: :waiting, stage_id: @explore} = newest_run(work_item)
    end

    test "questions that changed after the page showed them: no answer, the error names the stage, the draft stays",
         %{conn: conn, scope: scope} do
      work_item = waiting!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      shown = :sys.get_state(view.pid).socket.assigns.questions
      before = attempt(work_item)

      # Another member's run withdraws q1. The click comes before the page reads the
      # questions again, so the page still has the questions it showed.
      withdraw!(newest_run(work_item), work_item, "q1")
      render(view)
      :sys.replace_state(view.pid, &put_in(&1.socket.assigns.questions, shown))

      view
      |> element(@form)
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{
          "q1" => %{"option" => nil, "note" => "The cart."},
          "q2" => %{"note" => "The spring sale."}
        }
      })

      confirm_spend(view)

      assert line(view, "#{@open}-error") ==
               "Check the questions and your answers, then click Send answers. The questions changed after the page showed them, so no answer was sent."

      # The questions read again: q1 is withdrawn, q2 open with its draft.
      refute has_element?(view, "#{@open}-answer-1")
      assert has_element?(view, "#{@open}-answer-2", "The spring sale.")

      assert attempt(work_item) == before
      document = question_document(work_item)
      assert Enum.map(document["questions"], & &1["state"]) == ["withdrawn", "open"]
    end

    test "with no stage card: the error names Explore", %{conn: conn, scope: scope} do
      work_item = asked_after_proposal!(scope)
      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      shown = :sys.get_state(view.pid).socket.assigns.questions

      withdraw!(newest_run(work_item), work_item, "q1")
      render(view)
      :sys.replace_state(view.pid, &put_in(&1.socket.assigns.questions, shown))

      view
      |> element(@form)
      |> render_submit(%{
        "number" => "#{work_item.number}",
        "answers" => %{
          "q1" => %{"option" => nil, "note" => "The order's."},
          "q2" => %{"note" => "Yes."}
        }
      })

      confirm_spend(view)

      assert line(view, "#{@open}-error") ==
               "Check the questions and your answers, then click Send answers. The questions changed after the page showed them, so no answer was sent."
    end
  end

  describe "a reader who may not answer" do
    test "sees the questions as text, with no form, and the tab is listed", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting!(scope)
      :ok = Apiary.Edition.put_test_stub(NoAnswerRight)

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-questions[aria-current=page]")
      assert has_element?(view, "#{@open}-h", "Open questions")
      assert has_element?(view, "#work-item-questions-question-1", "Which basket?")
      assert has_element?(view, "#work-item-questions-question-2", "Which sale?")

      assert asked(view, 1) =~ "Asked in Shape, attempt "

      refute has_element?(view, @form)
      refute has_element?(view, "#{@open}-go")
      refute has_element?(view, "#{@open}-cap")
      refute has_element?(view, "#{@open} textarea")
      refute has_element?(view, "#{@open} input[type=radio]")
    end

    test "with no stage card: the questions as text", %{conn: conn, scope: scope} do
      work_item = asked_after_proposal!(scope)
      :ok = Apiary.Edition.put_test_stub(NoAnswerRight)

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs-questions")
      assert has_element?(view, "#work-item-questions-question-1", "Which currency?")
      refute has_element?(view, @form)
      refute has_element?(view, "#{@open} textarea")
    end
  end

  ## A new version of the questions pushed by the run of the queue `dispatch_run`, with the
  ## question `id` withdrawn.

  defp withdraw!(dispatch_run, work_item, id) do
    questions =
      Enum.map(question_document(work_item)["questions"], fn
        %{"id" => ^id} = question -> Map.put(question, "state", "withdrawn")
        question -> question
      end)

    {:ok, _version} =
      while_live(dispatch_run, fn ->
        Artifacts.push(
          {:run, dispatch_run},
          reload(work_item),
          "questions",
          [Apiary.Explore.Questions.file(%{"questions" => questions})],
          name: "main",
          stage_id: dispatch_run.stage_id
        )
      end)
  end

  describe "the decisions, the references and the refreshes of the tab" do
    @explore_decision "Which store keeps the baskets?"

    # Explore decided a question and its proposal is confirmed; Shape's run asked "Which
    # basket?" and Shape waits for answers.
    defp decided_then_asked!(scope) do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          push_decided!(run, registered, [decision(@explore_decision)])
        end)

      {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)
      work_item = reload(work_item)

      work_item
      |> end_run!(fn run, registered ->
        push!(run, work_item, "spec", "## The spec text")
        push_result!(run, registered, questions_result(["Which basket?"]))
      end)
      |> reload()
    end

    # How often the decision's text shows on the tab of its stage and on the Questions tab.
    defp decision_places(conn, scope, work_item, stage_id, text) do
      {:ok, stage_view, _html} = live(conn, stage(scope, work_item.number, stage_id))
      {:ok, tab, _html} = live(conn, questions(scope, work_item.number))

      count = fn view -> length(String.split(render(view), text)) - 1 end
      {count.(stage_view), count.(tab)}
    end

    defp build_id do
      Enum.find_value(
        Processes.default_document("software")["stages"],
        &(&1["name"] == "Build" && &1["id"])
      )
    end

    test "Explore's decision shows once while Explore's question is open and Build is current",
         %{conn: conn, scope: scope} do
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, questions_result(["Which basket?"]))
          push_decided!(run, registered, [decision(@explore_decision)])
        end)
        |> reload()

      {:ok, _moved} =
        Stages.move(scope, reload(work_item), build_id(), nil, expect_stage: @explore)

      assert reload(work_item).stage_id == build_id()

      {here, there} = decision_places(conn, scope, work_item, @explore, @explore_decision)
      assert {here, there} == {1, 0}
    end

    test "Shape's decision shows once while Shape's question is open and Build is current", %{
      conn: conn,
      scope: scope
    } do
      work_item = waiting_with_decision!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, build_id(), nil, expect_stage: @shape)
      assert reload(work_item).stage_id == build_id()

      {here, there} =
        decision_places(conn, scope, work_item, @shape, "Which store keeps the baskets?")

      assert {here, there} == {1, 0}
    end

    test "Explore's decision shows once on each tab after a move back to Explore, with Shape's question open",
         %{conn: conn, scope: scope} do
      work_item = decided_then_asked!(scope)
      {:ok, _moved} = Stages.move(scope, work_item, @explore, nil, expect_stage: @shape)
      assert reload(work_item).stage_id == @explore

      # Explore is current and a question is open: the decision is in the frame Open
      # questions, which Explore's tab and the Questions tab both draw, once each.
      {here, there} = decision_places(conn, scope, work_item, @explore, @explore_decision)
      assert {here, there} == {1, 1}
    end

    test "Follows question is text where the tab draws no such question", %{
      conn: conn,
      scope: scope
    } do
      work_item = decided_then_asked!(scope)

      document = question_document(work_item)

      added = %{
        "id" => "q4",
        "question" => "Which shelf?",
        "options" => [],
        "state" => "open",
        "about" => %{"work_item" => true},
        "asked" => %{"run" => run_of(work_item, "q2"), "at" => "2026-11-04T10:00:00Z"},
        "follows" => ["q1"]
      }

      {:ok, _version} =
        while_live(newest_run(work_item), fn ->
          Artifacts.push(
            {:run, newest_run(work_item)},
            reload(work_item),
            "questions",
            [Apiary.Explore.Questions.file(%{"questions" => document["questions"] ++ [added]})],
            name: "main",
            stage_id: newest_run(work_item).stage_id
          )
        end)

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))

      follows = "#{@form} .q-xp-qs .q-xp-cm-m"
      assert has_element?(view, follows, "Follows question 1")
      refute has_element?(view, "#{follows} a", "Follows question")
    end

    test "on a stage's tab, Follows question opens an answered question on the Questions tab",
         %{conn: conn, scope: scope} do
      work_item = answer_all!(scope, decided_then_asked!(scope))
      document = question_document(work_item)

      follow = fn run, id, text, follows ->
        %{
          "id" => id,
          "question" => text,
          "options" => [],
          "state" => "open",
          "about" => %{"work_item" => true},
          "asked" => %{"run" => run.number, "at" => "2026-11-04T10:00:00Z"},
          "follows" => follows
        }
      end

      # q1 is Explore's decision, which the Questions tab does not draw here.
      end_run!(work_item, fn run, registered ->
        added = [
          follow.(registered, "q3", "Which shelf?", ["q1", "q2"]),
          follow.(registered, "q4", "Which aisle?", ["q3"])
        ]

        {:ok, _version} =
          Artifacts.push(
            {:run, run},
            reload(work_item),
            "questions",
            [Apiary.Explore.Questions.file(%{"questions" => document["questions"] ++ added})],
            name: "main",
            stage_id: run.stage_id
          )
      end)

      {:ok, view, _html} = live(conn, stage(scope, work_item.number))
      row = "#work-item-tab-questions-question"
      path = questions(scope, work_item.number)
      target = "#work-item-questions-question-2"

      link = ~s|#{row}-3 a.text-accent[href="#{path}#{target}"]|
      assert has_element?(view, link, "Follows question 2")
      assert has_element?(view, "#{row}-3", "Follows question 1")
      refute has_element?(view, "#{row}-3 a", "Follows question 1")
      assert has_element?(view, ~s|#{row}-4 a[href="#{row}-3"]|, "Follows question 3")

      # The link keeps the answers typed in the frame.
      draft = %{
        "number" => "#{work_item.number}",
        "answers" => %{"q3" => %{"note" => "The top one."}}
      }

      view |> element("#work-item-tab-questions-open-form") |> render_change(draft)
      view |> element(link) |> render_click()

      assert has_element?(view, "#work-item-questions-answered #{target}", "Which basket?")
      assert has_element?(view, ~s|#work-item-questions-question-3 a[href="#{target}"]|)
      assert has_element?(view, "#{@form} textarea", "The top one.")
    end

    test "a reader on the tab lands on the work item's address once no question is left", %{
      conn: conn,
      scope: scope
    } do
      ticket = backlog_ticket_fixture(scope)
      {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)
      work_item = work_item |> reload() |> end_run!(questions_result(["Which basket?"]))

      {:ok, view, _html} = live(conn, questions(scope, work_item.number))
      assert has_element?(view, "#work-item-questions")

      # A take in again starts a take in with no question.
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      send(view.pid, {:work_items_changed, [work_item.public_id]})

      assert_patch(view, page(scope, work_item.number))
      refute has_element?(view, "#work-item-questions")
      refute has_element?(view, "#work-item-tabs-questions")
    end
  end

  # Runs `push` with the run of the queue `dispatch_run` live, as a run pushes before it
  # ends (`Apiary.Artifacts.push/5` returns `{:error, :run_ended}` for a run that ended),
  # then sets the run back to its state, end and outcome.
  defp while_live(dispatch_run, push) do
    was = Repo.get!(DispatchRun, dispatch_run.id)
    set_run!(was, state: :handed_over, end_cause: nil, result_outcome: nil, result: nil)
    value = push.()

    set_run!(
      was,
      Keyword.new([:state, :end_cause, :result_outcome, :result], &{&1, Map.fetch!(was, &1)})
    )

    value
  end

  defp set_run!(dispatch_run, changes) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id), set: changes)
  end
end

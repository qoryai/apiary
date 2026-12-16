defmodule ApiaryWeb.WorkItemLive.TestWorkItemTest do
  # A test work item (`Apiary.WorkItems.take_in_test/2`) on the pages: the Work items list
  # shows it with its number and the mark Test, and its page opens on Explore's tab with
  # its run, as for any work item, with no ticket, no integration and no Take in again;
  # a work item taken in from a ticket stays as it was.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.WorkItemsFixtures

  alias Apiary.{Edition, EditionStubs, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @line "Hello! Where are you running?"

  setup :register_and_log_in_user

  # A ready pool, for the tests that read a queued run's words: without one, the page
  # shows that no pool can take the run (`ApiaryWeb.WorkItemLive.NoPoolTest`).
  defp ready_pool(%{scope: scope}) do
    _place = Apiary.DispatchedRunsFixtures.handover_place_fixture(scope)
    :ok
  end

  defp list(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/work"

  defp page(scope, number, tail \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> tail

  defp test_item!(scope) do
    {:ok, work_item} = WorkItems.take_in_test(scope, @line)
    work_item
  end

  # The test work item with its queued run replaced by one written as `opts` say.
  defp ran!(scope, opts) do
    work_item = test_item!(scope)
    Repo.delete_all(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
    %{run: run} = explore_run_fixture(work_item, opts)
    {work_item, run}
  end

  defp state(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).state

  # No part of the page has the word ticket or label, or Take in again. A row of
  # the runs fold has the run's workflow by the workflow's name, `explore-a-ticket`, as the
  # Runs list has it, so the check leaves that name out.
  defp no_ticket!(view) do
    page = view |> render() |> LazyHTML.from_document()

    for part <- ~w(#work-item-head #work-item-step #work-item-details #work-item-explore),
        words <- [~r/ticket/i, ~r/label/i, ~r/Take in again/] do
      text = page |> LazyHTML.query(part) |> LazyHTML.text()
      refute String.replace(text, "explore-a-ticket", "") =~ words
    end
  end

  describe "the Work items list" do
    test "shows a test work item with its number, its line and the mark Test", %{
      conn: conn,
      scope: scope
    } do
      # The rows of the list; `ApiaryWeb.WorkItemLive.WorkflowTest` tests the board, which
      # replaces them under the feature `workflow_model`.
      :ok = Edition.put_test_stub(EditionStubs.HidesNamed)
      :ok = EditionStubs.HidesNamed.put([:workflow_model])
      test_item = test_item!(scope)
      listed = work_item_fixture(scope)

      {:ok, view, _html} = live(conn, list(scope))

      row = "#work-item-#{test_item.public_id}"
      assert has_element?(view, "#{row} .q-wl-no", "##{test_item.number}")
      assert has_element?(view, "#{row} .q-wl-ttl b", @line)
      assert has_element?(view, "#{row} .q-wl-ttl .badge", "Test")
      refute has_element?(view, "#{row} .q-bl-tile")

      assert has_element?(
               view,
               "#{row} a[href='#{page(scope, test_item.number)}']"
             )

      # A work item taken in from a ticket keeps its integration's mark and no Test.
      other = "#work-item-#{listed.public_id}"
      assert has_element?(view, "#{other} .q-bl-tile")
      refute has_element?(view, "#{other} .badge")
    end
  end

  describe "its page" do
    setup :ready_pool

    test "opens on Explore's tab, with the mark Test and no Ticket tab", %{
      conn: conn,
      scope: scope
    } do
      test_item = test_item!(scope)

      tab = page(scope, test_item.number, "/stages/#{Stages.explore_stage_id(test_item)}")

      assert {:error, {:live_redirect, %{to: ^tab}}} = live(conn, page(scope, test_item.number))

      {:ok, view, _html} = live(conn, tab)

      assert has_element?(view, "#work-item-head-title", @line)
      assert has_element?(view, "#work-item-head-title .badge", "Test")
      refute has_element?(view, "#work-item-head .q-wi-ref")
      refute has_element?(view, "#work-item-tabs a", "Ticket")
      assert has_element?(view, "#work-item-tabs a", "Explore")
      assert has_element?(view, "#work-item-tabs a", "Thread")

      # Its first run waits, and the person who started it may undo it until it starts.
      assert has_element?(view, "#work-item-step .q-wi-badge", "Queued")

      assert has_element?(
               view,
               "#work-item-step-undo-line",
               "Until a run starts, you can undo the take in."
             )

      assert has_element?(
               view,
               "#work-item-step",
               "When the run starts, the agent writes a reply to the line."
             )

      assert has_element?(
               view,
               "#work-item-explore-wait",
               "The agent writes a reply to the line."
             )

      refute has_element?(view, "#work-item-explore", "the code")
      no_ticket!(view)

      # Details: no ticket, no collection and no first instruction.
      refute has_element?(view, "#work-item-details-ticket")
      refute has_element?(view, "#work-item-details-repository")
      refute has_element?(view, "#work-item-details-instruction")
    end

    test "shows its run, with a link to the run's page, and its result", %{
      conn: conn,
      scope: scope
    } do
      {test_item, run} = ran!(scope, run: %{exit_state: "failed", state: "failed"})

      {:ok, view, _html} = live(conn, page(scope, test_item.number, "/explore"))

      run_path = ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"
      assert has_element?(view, "#work-item-details-runs a[href='#{run_path}']")
      assert has_element?(view, "#work-item-step .q-wi-badge", "No result")
      assert has_element?(view, "#work-item-step-again")
      refute has_element?(view, "#work-item-ended-again")
      no_ticket!(view)

      view |> element("#work-item-step-again") |> render_click()
      confirm_spend(view)
      assert has_element?(view, "#work-item-step .q-wi-badge", "Queued")
    end

    test "its Thread says who started the test run, with no ticket", %{
      conn: conn,
      scope: scope
    } do
      test_item = test_item!(scope)

      {:ok, view, _html} = live(conn, page(scope, test_item.number, "/thread"))

      assert has_element?(view, "#work-item-thread", "You started a test run")
      refute has_element?(view, "#work-item-thread .q-bl-tile")
      assert has_element?(view, "#work-item-thread", "First instruction: #{@line}")
    end

    test "Close asks with no ticket in its words, then closes, with no Take in again", %{
      conn: conn,
      scope: scope
    } do
      test_item = test_item!(scope)
      {:ok, view, _html} = live(conn, page(scope, test_item.number, "/explore"))

      view |> element("#work-item-head-close") |> render_click()
      assert has_element?(view, "#work-item-close-question", "Close work item #")
      refute has_element?(view, "#work-item-close-sub", ~r/\S/)

      view |> element("#work-item-close-go") |> render_click()

      assert state(test_item) == :closed
      assert has_element?(view, "#work-item-ended", "You closed this work item")
      refute has_element?(view, "#work-item-ended-again")
    end

    test "the questions' line has no ticket in its words", %{conn: conn, scope: scope} do
      {test_item, _run} = ran!(scope, result: questions_result())
      {:ok, view, _html} = live(conn, page(scope, test_item.number, "/questions"))

      assert has_element?(
               view,
               "#work-item-questions-open-cap",
               "Run another round of Explore starts Explore's next run. That run reads your answers and updates Explore's proposal."
             )

      refute has_element?(view, "#work-item-questions-open", "ticket")
      refute has_element?(view, "#work-item-questions-open", "its comments")
    end
  end

  describe "a work item taken in from a ticket" do
    test "keeps its Ticket tab, its ticket in the header and Details, and no mark Test", %{
      conn: conn,
      scope: scope
    } do
      work_item = work_item_fixture(scope)
      explore_run_fixture(work_item, state: :waiting)

      {:ok, view, _html} = live(conn, page(scope, work_item.number))

      assert has_element?(view, "#work-item-tabs a", "Ticket")
      assert has_element?(view, "#work-item-head .q-wi-ref")
      refute has_element?(view, "#work-item-head-title .badge")
      assert has_element?(view, "#work-item-details-ticket")
      assert has_element?(view, "#work-item-details-repository")
    end
  end
end

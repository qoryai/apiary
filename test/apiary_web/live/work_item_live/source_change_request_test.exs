defmodule ApiaryWeb.WorkItemLive.SourceChangeRequestTest do
  # A work item taken in from a change request, on the pages: its page has the change
  # request where another's has its ticket, in its integration's word, with no ticket
  # word; the Work items list shows it and finds it by its ref.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.{Processes, Repo, WorkItems}
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @url "https://code.example.com/example/shop/pull/44"
  @head "#work-item-head"
  @details "#work-item-details"
  @source "#work-item-source"

  setup :register_and_log_in_user

  # A collection of an integration that calls a change request a pull request.
  setup %{scope: scope} do
    connection = ticket_connection_fixture(scope)

    Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
      set: [
        title: "GitHub",
        change_kinds: ["pull-request"],
        change_nouns: %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}
      ]
    )

    source_collection_fixture(scope, connection, %{external_ref: "R_shop"})
    %{connection: connection, place: [adapter_id: connection.adapter_id, collection: "R_shop"]}
  end

  # A work item taken in from change request #44, which the adapter reported as `attrs`
  # say.
  defp taken_in!(ctx, attrs \\ []) do
    row =
      seen_change_request_fixture(
        ctx.scope.organisation.id,
        ctx.place ++
          Keyword.merge(
            [
              external_ref: "#44",
              url: @url,
              title: "Keep the sale price",
              author_name: "Riley Example",
              # Under an hour, the age names no day, so it reads the same at any time of day.
              created_at: DateTime.add(DateTime.utc_now(:second), -30, :minute),
              body: "Keeps the **sale** price.",
              body_format: "markdown"
            ],
            attrs
          )
      )

    source_work_item_fixture(ctx.scope, row, collection_title: "example/shop")
  end

  # `work_item` in the second stage of its workspace's process, which waits at its gate.
  defp staged!(ctx, work_item) do
    version = Processes.current(ctx.scope.workspace)
    stage = Enum.at(version.document["stages"], 1)

    work_item =
      work_item
      |> Ecto.Changeset.change(
        stage_id: stage["id"],
        stage_state: :at_gate,
        stage_round: 1,
        stage_entry: 0
      )
      |> Repo.update!()

    Apiary.StagesFixtures.place_row!(work_item)
    work_item
  end

  defp uninstall!(ctx) do
    now = DateTime.utc_now()
    id = ctx.connection.id

    Repo.update_all(from(c in Collection, where: c.connection_id == ^id),
      set: [ended_at: now, ended_reason: :connection_ended]
    )

    Repo.update_all(from(k in Connection, where: k.id == ^id),
      set: [state: :ended, ended_at: now, ended_reason: :adapter_reported]
    )
  end

  defp list(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/work"

  defp page!(%{conn: conn, scope: scope}, work_item, tail \\ "") do
    {:ok, view, _html} = live(conn, list(scope) <> "/#{work_item.number}" <> tail)
    view
  end

  defp words(view, part) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(part)
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # No word of the work item's page, read or heard, is one for a ticket or for what Qory
  # Apiary does on one. A run's workflow has its name, `explore-a-ticket`.
  defp no_ticket!(view) do
    page = view |> render() |> LazyHTML.from_document() |> LazyHTML.query(".q-wi")

    attributes =
      for name <- ~w(title aria-label placeholder data-tip),
          value <- page |> LazyHTML.query("[#{name}]") |> LazyHTML.attribute(name),
          do: value

    text =
      [words(view, ".q-wi") | attributes]
      |> Enum.join(" ")
      |> String.replace("explore-a-ticket", "")

    assert text =~ "Keep the sale price"
    refute text =~ ~r/ticket|label|Backlog|issue/i
  end

  describe "the work item's page" do
    test "shows the change request in the header, in Details and in the first tab", ctx do
      work_item = taken_in!(ctx)
      view = page!(ctx, work_item)
      link = ~s( a[href="#{@url}"])

      assert has_element?(view, @head <> " a.q-wi-ref[href='#{@url}']", "#44")
      assert has_element?(view, @head <> " [title='Open example/shop#44 on GitHub']")

      assert words(view, @details <> " dt") =~ "Pull request"
      assert has_element?(view, @details <> "-ticket .q-cr-tip" <> link, "#44")

      assert has_element?(
               view,
               @details <> "-ticket .sr-only",
               "#44: Open, not handed over for review yet"
             )

      assert has_element?(
               view,
               @details <> "-ticket .q-wi-sub",
               "On GitHub · Riley Example opened it 30 minutes ago"
             )

      # It is the source, so it is not among the change requests.
      refute has_element?(view, @details <> "-change-requests .q-cr-line")

      assert has_element?(view, "#work-item-tabs [aria-current='page']", "Pull request")
      assert has_element?(view, @source <> " .q-cr-tip" <> link, "#44")
      assert words(view, @source <> " .q-wi-tkt-meta") =~ "example/shop"

      assert words(view, @source <> " .q-wi-tkt-meta") =~
               "· Riley Example opened it 30 minutes ago"

      assert has_element?(view, @source <> "-out[href='#{@url}']", "Open on GitHub")
      assert has_element?(view, @source <> "-text-formatted strong", "sale")
    end

    test "leaves out who opened it and the text that its integration did not report", ctx do
      for missing <- [[author_name: nil], [created_at: nil]] do
        view = page!(ctx, taken_in!(ctx, missing ++ [external_ref: "#{inspect(missing)}"]))
        refute has_element?(view, @details <> "-ticket .q-wi-sub")
        refute words(view, ".q-wi") =~ "opened it"
      end

      for body <- [nil, "", " \n "] do
        view = page!(ctx, taken_in!(ctx, body: body, external_ref: "b#{inspect(body)}"))
        assert has_element?(view, @source <> "-out")
        refute has_element?(view, @source <> " .q-wi-text")
        refute words(view, ".q-wi") =~ "description"
      end
    end

    test "shows its checks and an ended one", ctx do
      work_item = taken_in!(ctx)

      Repo.update_all(
        from(c in ChangeRequest, where: c.id == ^work_item.source_change_request_id),
        set: [state: :accepted, ended_at: DateTime.utc_now()]
      )

      view = page!(ctx, work_item)
      assert has_element?(view, @details <> "-ticket .sr-only", "#44: Merged")
    end

    test "shows the texts of the other system as data", ctx do
      work_item =
        taken_in!(ctx,
          external_ref: "<b>#44\u202E",
          author_name: "<script>alert(1)</script>\u202E",
          body: "<script>alert(2)</script> [link](javascript:alert(3)) ![x](https://x.example/p)",
          title: "<script>alert(5)</script>"
        )

      for tail <- ["/ticket", "/thread"] do
        html = ctx |> page!(work_item, tail) |> render()
        refute html =~ "<script>alert"
        refute html =~ "javascript:alert(3)\""
        refute html =~ "href=\"javascript:"
        refute html =~ "src=\"https://x.example"
        refute html =~ "\u202E"
      end

      view = page!(ctx, work_item)
      assert words(view, @details <> "-ticket .q-wi-sub") =~ "<script>alert(1)</script>"
    end

    test "has no word of a ticket, on any tab, whether it runs, is stopped or ended", ctx do
      work_item = taken_in!(ctx)
      tails = ["", "/ticket", "/explore", "/thread"]

      for tail <- tails, do: ctx |> page!(work_item, tail) |> no_ticket!()

      for {opts, runs} <- [
            {[state: :waiting], 1},
            {[state: :handed_over], 1},
            {[result: questions_result()], 1},
            {[result: understood_result()], 1},
            {[end_cause: :lost], 1},
            {[end_cause: :lost], 3},
            {[], 1}
          ] do
        Repo.delete_all(from d in DispatchRun, where: d.work_item_id == ^work_item.id)
        for _run <- 1..runs, do: explore_run_fixture(work_item, opts)
        for tail <- tails, do: ctx |> page!(work_item, tail) |> no_ticket!()
      end

      view = page!(ctx, work_item)
      view |> element("#work-item-head-close") |> render_click()
      no_ticket!(view)

      for state <- [:undone, :closed] do
        {1, _rows} =
          Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
            set: [state: state, closed_at: if(state == :closed, do: DateTime.utc_now())]
          )

        for tail <- tails, do: ctx |> page!(work_item, tail) |> no_ticket!()
      end
    end

    @tag needs: [:factory, :workflow_model]
    test "has no word of a ticket in a stage", ctx do
      work_item = staged!(ctx, taken_in!(ctx))

      for tail <- ["", "/ticket", "/thread", "/executions"],
          do: ctx |> page!(work_item, tail) |> no_ticket!()
    end

    test "says on the Thread what it was taken in from", ctx do
      work_item = taken_in!(ctx)
      view = page!(ctx, work_item, "/thread")

      assert has_element?(
               view,
               "#work-item-thread-ev-1 .q-wi-ev-ref .q-cr-tip a[href='#{@url}']",
               "#44"
             )

      assert words(view, "#work-item-thread-ev-1") =~ "You took this in from"
    end

    test "says of an undo that it undoes the take in, and no more", ctx do
      work_item = taken_in!(ctx)
      view = page!(ctx, work_item)

      assert words(view, "#work-item-step") =~
               ~r/Until Explore starts, you can undo the take in\.(?! )/

      assert {:ok, %WorkItem{state: :undone}} = WorkItems.undo(ctx.scope, work_item)
      view = page!(ctx, work_item)
      assert words(view, "#work-item-ended") =~ "You undid the take in"
      refute has_element?(view, "#work-item-ended-again")
    end

    test "after an uninstall says that it ended, and no more", ctx do
      work_item = taken_in!(ctx)
      uninstall!(ctx)
      view = page!(ctx, work_item)

      assert words(view, "#work-item-uninstalled") =~
               ~r/^The GitHub installation ended on .*, when GitHub reported it gone\.$/

      no_ticket!(view)
    end
  end

  test "once another workspace has its collection, the page shows nothing of it", ctx do
    work_item = taken_in!(ctx)
    other = Apiary.OrganisationsFixtures.workspace_fixture(ctx.scope.organisation)

    Repo.update_all(from(c in Collection, where: c.connection_id == ^ctx.connection.id),
      set: [workspace_id: other.id]
    )

    for tail <- ["", "/ticket", "/explore", "/thread"] do
      view = page!(ctx, work_item, tail)
      no_ticket!(view)
      text = words(view, ".q-wi")
      refute text =~ "#44"
      refute text =~ "Riley Example"
      refute has_element?(view, ".q-cr-tip")
      refute has_element?(view, @source)
      assert words(view, "#work-item-tabs") =~ "Pull request"
      assert words(view, @details <> " dt") =~ "Pull request"
    end
  end

  test "the Work items list shows the change request with its icons, and finds it", ctx do
    work_item = taken_in!(ctx)
    other = work_item_fixture(ctx.scope)
    {:ok, view, _html} = live(ctx.conn, list(ctx.scope))

    row = "#work-item-#{work_item.public_id}"
    assert has_element?(view, "#{row} .q-wl-tk .q-cr-tip", "#44")
    assert has_element?(view, "#{row} .q-wl-tk .sr-only", "#44: Open, not handed over")
    # The row is one link.
    refute has_element?(view, "#{row} a a, #{row} .q-wl-tk a")
    refute has_element?(view, "#work-item-#{other.public_id} .q-cr-tip")

    {:ok, view, _html} = live(ctx.conn, list(ctx.scope) <> "?q=%2344")
    assert has_element?(view, row)
    refute has_element?(view, "#work-item-#{other.public_id}")
  end

  test "a run with no stage that is not Explore's is not read as one at Explore's stage", ctx do
    work_item = taken_in!(ctx)

    %{dispatch_run: %DispatchRun{id: id}} =
      explore_run_fixture(work_item, state: :waiting)

    at_explore = fn ->
      Repo.exists?(
        from d in DispatchRun,
          as: :dispatch,
          where: d.id == ^id,
          where: ^Apiary.WorkItems.Explore.at_stage("st_explore", true)
      )
    end

    for {explore, at?} <- [{nil, true}, {true, true}, {false, false}] do
      Repo.update_all(from(d in DispatchRun, where: d.id == ^id), set: [explore: explore])
      assert at_explore.() == at?
    end
  end
end

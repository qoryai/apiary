defmodule ApiaryWeb.ChangeRequestLive.IndexTest do
  # A workspace's Change requests (`ApiaryWeb.ChangeRequestLive.Index`): read by its
  # members and not found to anyone else; its empty state; its rows, a seen one, a run's
  # and one that a run cannot change; a comment's text; each filter from the menu and from the address, with
  # its token; the pager; a forged address; the list read again as a change request, its
  # facts or a work item changes; and the icons and the words of each kind of workspace.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{ChangeRequests, Repo, WorkItems}
  alias Apiary.ChangeRequests.{Link, Page}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace

  @moduletag needs: :factory

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = ticket_connection_fixture(scope)

    Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
      set: [
        collection_noun_one: "repository",
        collection_noun_other: "repositories",
        change_kinds: ["pull-request"],
        change_nouns: %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}
      ]
    )

    shop =
      source_collection_fixture(scope, connection, %{
        external_ref: "R_shop",
        title: "example/shop"
      })

    %{connection: connection, shop: shop}
  end

  defp page(scope, query \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/change-requests" <> query

  # A work item of the adapter that the collection is of.
  defp work_item!(ctx) do
    work_item_fixture(ctx.scope,
      connection_id: ctx.connection.id,
      external_ref: "t-#{System.unique_integer([:positive])}"
    )
  end

  defp seen!(ctx, attrs \\ []) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      Keyword.merge(
        [
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          path: "example/shop",
          write_path: "fix"
        ],
        attrs
      )
    )
  end

  defp run!(ctx, work_item, opened_at \\ two_hours_ago()) do
    change_request_fixture(work_item,
      adapter_id: ctx.connection.adapter_id,
      collection: "R_shop",
      path: "example/shop",
      url: "https://code.example.com/example/shop/pull/31",
      external_ref: "#31",
      opened_at: opened_at
    )
  end

  defp two_hours_ago, do: DateTime.add(DateTime.utc_now(), -2, :hour)

  # How the page says when a change request opened at `at`: "2 hours ago", or "yesterday,
  # 22:10" when two hours back is yesterday, as `ApiaryWeb.Format.time_ago/3` says it.
  defp ago(at), do: ApiaryWeb.Format.time_ago(at, DateTime.utc_now(), case: :inline)

  defp link!(work_item, row) do
    Repo.insert!(%Link{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      change_request_id: row.id,
      evidence: :key
    })
  end

  defp fact!(row, kind, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: row.organisation_id,
          adapter_id: row.adapter_id,
          change_request_id: row.id,
          kind: kind,
          key: "k",
          state: :open,
          summary: "A line.",
          reported_at: DateTime.add(DateTime.utc_now(), -20, :minute)
        },
        attrs
      )
    )
  end

  # The page reads its list now, with no wait for the messages it gathers.
  defp read_again(view), do: send(view.pid, :reload)

  defp row(change_request), do: "#change-request-#{change_request.public_id}"

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  describe "who reads it" do
    test "a member of the workspace", ctx do
      seen = seen!(ctx)
      %{user: member} = member_fixture(ctx.scope, :member)
      {:ok, view, _html} = live(log_in_user(build_conn(), member), page(ctx.scope))
      assert has_element?(view, "h1", "Change requests")
      assert has_element?(view, row(seen))
      assert has_element?(view, "#nav-change_requests[aria-current=page]")
    end

    test "is not found to anyone else", ctx do
      seen!(ctx, title: "Retry a declined card once")
      %{user: outsider} = sign_up_fixture()
      conn = build_conn() |> log_in_user(outsider) |> get(page(ctx.scope))
      assert conn.status == 404
      refute conn.resp_body =~ "declined card"
    end
  end

  describe "with no change request" do
    test "it says so, with no list and no filter", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      assert has_element?(view, "#change-requests-empty", "No open change requests")
      refute has_element?(view, "#change-requests")
      refute has_element?(view, "#change-requests-empty-connect")
    end

    test "a workspace with no collection leads to its work sources, for who may", ctx do
      Repo.delete!(ctx.shop)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      assert has_element?(
               view,
               "#change-requests-empty-connect[href='/#{ctx.scope.organisation.slug}/#{ctx.scope.workspace.slug}/set-up/sources']"
             )

      %{user: member} = member_fixture(ctx.scope, :member)
      {:ok, view, _html} = live(log_in_user(build_conn(), member), page(ctx.scope))
      assert has_element?(view, "#change-requests-empty")
      refute has_element?(view, "#change-requests-empty-connect")
    end
  end

  describe "a row" do
    test "a seen one, linked to two work items or to none", ctx do
      [one, two] = for _n <- 1..2, do: work_item!(ctx)
      linked = seen!(ctx, external_ref: "#40", title: "Show the delivery address")
      alone = seen!(ctx, external_ref: "#43")
      link!(one, linked)
      link!(two, linked)

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      assert text(view, "#change-requests-match") == "2 change requests"
      assert text(view, row(linked)) =~ "#40"
      assert text(view, row(linked)) =~ "Show the delivery address"
      assert has_element?(view, "#{row(linked)} a[href='#{linked.url}'][target=_blank]")

      for work_item <- [one, two] do
        assert has_element?(
                 view,
                 "#{row(linked)} a[href='/#{ctx.scope.organisation.slug}/#{ctx.scope.workspace.slug}/work/#{work_item.number}']",
                 "##{work_item.number}"
               )
      end

      refute text(view, row(linked)) =~ "Not linked"
      assert text(view, row(alone)) =~ "Not linked"
      assert text(view, "#{row(alone)} .q-crl-sub") == "example/shop"
      refute has_element?(view, "#{row(alone)}-reason")
    end

    test "a run's has when it opened and no Take in, with a link to its work item", ctx do
      work_item = work_item!(ctx)
      opened_at = two_hours_ago()
      run = run!(ctx, work_item, opened_at)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      assert text(view, "#change-requests-match") == "1 change request"
      assert text(view, "#{row(run)} .q-crl-sub") == "example/shop · opened #{ago(opened_at)}"
      assert text(view, "#{row(run)} .q-crl-links") =~ "##{work_item.number}"
      assert text(view, "#{row(run)} .q-crl-links") =~ "Opened by its run"
      assert text(view, "#{row(run)} .q-crl-act") == ""
    end

    test "a seen one has who opened it and when, as text", ctx do
      created_at = DateTime.truncate(two_hours_ago(), :second)

      seen =
        seen!(ctx,
          author_name: "Riley <b>Example</b>",
          created_at: created_at
        )

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      assert text(view, "#{row(seen)} .q-crl-sub") ==
               "example/shop · Riley <b>Example</b> opened it #{ago(created_at)}"
    end

    test "one that a run cannot write to can't be taken in, with the reason", ctx do
      seen = seen!(ctx, write_path: nil)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      assert text(view, "#{row(seen)}-refused") == "Can't take in"

      assert text(view, "#{row(seen)}-reason") == "Qory can't change this pull request."

      # An integration with no word for one.
      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [change_kinds: nil, change_nouns: nil]
      )

      read_again(view)
      assert text(view, "#{row(seen)}-reason") == "Qory can't change this change request."
    end

    test "an unsafe address is text, not a link", ctx do
      seen = seen!(ctx, external_ref: "#43", url: "javascript:alert(1)")
      {:ok, view, html} = live(ctx.conn, page(ctx.scope))
      assert text(view, row(seen)) =~ "#43"
      refute has_element?(view, "#{row(seen)} .q-cr-line a")
      refute html =~ "javascript:alert"
    end

    test "a comment, as text", ctx do
      seen = seen!(ctx, title: "<b>Bold</b> title")

      fact!(seen, "change.review_commented",
        comment_author_name: "Riley Example",
        comment_text: "@qory finish <script>this</script>.\nOrders abroad show no date.",
        comment_url: "https://code.example.com/example/shop/pull/8#c1"
      )

      {:ok, view, html} = live(ctx.conn, page(ctx.scope))

      assert text(view, "#{row(seen)}-comment") =~ "Riley Example commented 20 minutes ago:"

      assert text(view, "#{row(seen)}-comment bdi.whitespace-pre-line") ==
               "@qory finish <script>this</script>. Orders abroad show no date."

      refute html =~ "<script>this"
      assert text(view, "#{row(seen)} .q-crl-title") == "<b>Bold</b> title"
    end

    test "its icons are the workspace's", ctx do
      seen = seen!(ctx)
      fact!(seen, "change.conflicted")
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      assert has_element?(view, "#{row(seen)} .lucide-git-merge-conflict")
      assert has_element?(view, "#{row(seen)} [data-tip='Has conflicts with its base branch']")

      Repo.update_all(from(w in Workspace, where: w.id == ^ctx.scope.workspace.id),
        set: [domain: "example"]
      )

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      assert has_element?(view, "h1", "Change requests")
      assert has_element?(view, "#{row(seen)} .hero-exclamation-triangle-micro")
      assert has_element?(view, "#{row(seen)} [data-tip='Has conflicts with its base']")
      assert has_element?(view, "#nav-change_requests .hero-paper-airplane")
    end
  end

  describe "Link to a work item" do
    setup ctx, do: %{seen: seen!(ctx, external_ref: "#43"), work_item: work_item!(ctx)}

    defp open_form(view, seen), do: view |> element("#{row(seen)}-link") |> render_click()

    defp link(view, seen, number),
      do: view |> element("#{row(seen)}-link-form") |> render_submit(%{"number" => number})

    test "by its number, and the row then has it", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      refute has_element?(view, "#{row(ctx.seen)}-link-form")
      open_form(view, ctx.seen)
      assert has_element?(view, "#{row(ctx.seen)}-link-form label", "Work item")
      link(view, ctx.seen, " ##{ctx.work_item.number} ")

      refute has_element?(view, "#{row(ctx.seen)}-link-form")
      assert text(view, "#{row(ctx.seen)} .q-crl-links") =~ "##{ctx.work_item.number}"
      assert has_element?(view, "[id^=change-requests-focus-]")

      assert [%Link{evidence: :member} = link] = Repo.all(Link)
      assert {link.work_item_id, link.change_request_id} == {ctx.work_item.id, ctx.seen.id}
      assert link.added_by_id == ctx.user.id
    end

    test "each refusal, in the form", ctx do
      closed = work_item!(ctx)
      {:ok, _closed} = WorkItems.close(ctx.scope, closed)
      link!(ctx.work_item, ctx.seen)
      elsewhere = %{ctx.scope | workspace: workspace_fixture(ctx.scope.organisation)}

      # A number that only the other workspace has.
      for n <- 1..3, do: work_item_fixture(elsewhere, external_ref: "elsewhere-#{n}")

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      open_form(view, ctx.seen)

      for number <- ["#{closed.number}", "3", "0", "-1", "x", "<b>", "99999999999999999999"] do
        link(view, ctx.seen, number)
        assert text(view, "#{row(ctx.seen)}-link-error") == "No open work item ##{number}."
        assert has_element?(view, "#{row(ctx.seen)}-link-number[aria-invalid]")
      end

      for number <- ["", " ", "#"] do
        link(view, ctx.seen, number)
        assert text(view, "#{row(ctx.seen)}-link-error") == "Enter a number."
      end

      link(view, ctx.seen, "#{ctx.work_item.number}")
      assert text(view, "#{row(ctx.seen)}-link-error") == "Already linked."

      link(view, ctx.seen, " ")
      assert Repo.aggregate(Link, :count) == 1
    end

    test "one form at a time, kept as the page is read again, until its row is gone", ctx do
      other = seen!(ctx)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      open_form(view, ctx.seen)
      open_form(view, other)
      refute has_element?(view, "#{row(ctx.seen)}-link-form")

      view |> element("#{row(other)}-link-form") |> render_change(%{"number" => "12"})
      read_again(view)
      assert has_element?(view, "#{row(other)}-link-number[value='12']")

      view |> element("#{row(other)}-link-form button", "Cancel") |> render_click()
      refute has_element?(view, "#{row(other)}-link-form")

      open_form(view, other)

      end!(other)

      # The row is gone, and the page has not heard of it yet.
      link(view, other, "#{ctx.work_item.number}")
      refute has_element?(view, row(other))
      assert has_element?(view, row(ctx.seen))
      assert Repo.all(Link) == []
    end

    test "the focus goes to the menu, or to the Filter button where the row is gone", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, "?linked=no"))
      open_form(view, ctx.seen)
      view |> element("#{row(ctx.seen)}-link-form button", "Cancel") |> render_click()
      assert focus(view) =~ "#{row(ctx.seen)}-more-button"

      # The link takes the row out of the list that is filtered.
      other = seen!(ctx)
      read_again(view)
      open_form(view, ctx.seen)
      link(view, ctx.seen, "#{ctx.work_item.number}")
      refute has_element?(view, row(ctx.seen))
      assert focus(view) =~ "#change-requests-filter-button"

      # The row of the open form leaves the list.
      open_form(view, other)
      end!(other)
      read_again(view)
      refute has_element?(view, row(other))
      assert focus(view) =~ "#change-requests-filter-button"

      # And so does the last row of all, with no filter.
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      open_form(view, ctx.seen)
      end!(ctx.seen)
      read_again(view)
      assert has_element?(view, "#change-requests-empty[tabindex='-1']")
      assert focus(view) =~ "#change-requests-empty"
    end

    defp focus(view), do: view |> element("[id^=change-requests-focus-]") |> render()

    defp end!(change_request) do
      Repo.update_all(from(c in ChangeRequests.ChangeRequest, where: c.id == ^change_request.id),
        set: [state: :closed, ended_at: DateTime.utc_now()]
      )
    end

    test "not for a run's, nor for a reader who may not", ctx do
      run = run!(ctx, ctx.work_item)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      refute has_element?(view, "#{row(run)}-more")
      assert has_element?(view, "#{row(ctx.seen)}-more")
      render_hook(view, "link", %{"change" => run.public_id})
      refute has_element?(view, "#{row(run)}-link-form")

      for event <- ["link_draft", "link_number", "cancel_link"] do
        render_hook(view, event, %{"number" => "1"})
      end

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoLinkChange)
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      assert has_element?(view, row(ctx.seen))
      refute has_element?(view, "#{row(ctx.seen)}-more")
      render_hook(view, "link", %{"change" => ctx.seen.public_id})
      refute has_element?(view, "#{row(ctx.seen)}-link-form")
      assert Repo.all(Link) == []
    end
  end

  describe "the filters" do
    setup ctx do
      work_item = work_item!(ctx)
      alone = seen!(ctx)
      linked = seen!(ctx)
      link!(work_item, linked)
      fact!(linked, "change.out_of_date")
      %{alone: alone, linked: linked}
    end

    test "Linked, from the menu", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      refute has_element?(view, "#change-requests-tokens")

      view
      |> element("#change-requests-filter-linked-form")
      |> render_change(%{"linked" => "no"})

      assert_patch(view, page(ctx.scope, "?linked=no"))
      assert has_element?(view, row(ctx.alone))
      refute has_element?(view, row(ctx.linked))
      assert text(view, "#change-requests-token-linked") =~ "Linked: Not linked"
      assert text(view, "#change-requests-match") == "1 change request"

      view |> element("#change-requests-token-linked a") |> render_click()
      assert_patch(view, page(ctx.scope))
      assert has_element?(view, row(ctx.linked))
    end

    test "State and the collection, from the address, with Clear", ctx do
      {:ok, view, _html} =
        live(ctx.conn, page(ctx.scope, "?state[]=behind&collection[]=#{ctx.shop.id}"))

      assert has_element?(view, row(ctx.linked))
      refute has_element?(view, row(ctx.alone))
      assert text(view, "#change-requests-token-state") =~ "State: Behind its base branch"
      assert text(view, "#change-requests-token-collection") =~ "Repository: example/shop"

      view |> element("#change-requests-tokens-clear") |> render_click()
      assert has_element?(view, row(ctx.alone))
      refute has_element?(view, "#change-requests-tokens")
    end

    test "the menu's values, and several of a section", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      assert text(view, "#change-requests-filter-sections") == "Filter byRepositoryLinkedState"
      assert text(view, "#change-requests-filter-collection-form") == "example/shop 2"

      view
      |> element("#change-requests-filter-state-form")
      |> render_change(%{"state" => ["behind", "open"]})

      assert has_element?(view, row(ctx.linked))
      assert has_element?(view, row(ctx.alone))
    end

    test "that nothing matches leave the filters and no row", ctx do
      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, "?state[]=handed_over"))
      assert text(view, "#change-requests-match") == "0 change requests"
      refute has_element?(view, "#change-requests-rows")
      refute has_element?(view, "#change-requests-empty")
    end

    test "a collection with no open change request left keeps its name", ctx do
      empty =
        source_collection_fixture(ctx.scope, ctx.connection, %{
          external_ref: "R_pay",
          title: "example/payments"
        })

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope, "?collection[]=#{empty.id}"))
      assert text(view, "#change-requests-token-collection") =~ "Repository: example/payments"
      assert text(view, "#change-requests-match") == "0 change requests"

      # The menu has it as it is chosen, and else only those with an open one.
      form = "#change-requests-filter-collection-form"
      assert text(view, form) =~ "example/payments"
      view |> element("#change-requests-tokens-clear") |> render_click()
      refute text(view, form) =~ "example/payments"
    end

    test "a forged address breaks nothing", ctx do
      for query <- [
            "?state=x&linked[]=no&linked[]=yes",
            "?collection[a]=b&state[]=",
            "?after[]=x",
            "?after=1.cr_x&before=x"
          ] do
        assert {:ok, _view, _html} = live(ctx.conn, page(ctx.scope, query))
      end

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
      render_hook(view, "filter", %{"_filter" => "x"})
      render_hook(view, "filter", %{})
      render_hook(view, "narrow", %{"_filter" => "state", "q" => "x"})
      assert has_element?(view, row(ctx.alone))
    end

    test "the collections narrow to the words in them", ctx do
      for n <- 1..8 do
        source_collection_fixture(ctx.scope, ctx.connection, %{
          external_ref: "R_#{n}",
          title: "example/more-#{n}"
        })

        seen!(ctx, collection: "R_#{n}")
      end

      {:ok, view, _html} = live(ctx.conn, page(ctx.scope))

      view
      |> element("#change-requests-filter-collection-narrow")
      |> render_change(%{"q" => "MORE-3"})

      assert text(view, "#change-requests-filter-collection-form") == "example/more-3 1"
    end
  end

  test "the pager keeps the filters", ctx do
    for n <- 1..(Page.page_size() + 1) do
      seen!(ctx, created_at: DateTime.add(~U[2026-11-20 08:00:00Z], n, :second))
    end

    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, "?linked=no"))

    assert text(view, "#change-requests-pager-footer") ==
             "1–#{Page.page_size()} of #{Page.page_size() + 1}"

    view |> element("#change-requests-pager-next") |> render_click()
    assert text(view, "#change-requests-token-linked") =~ "Not linked"

    assert view
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query(".q-crl-row")
           |> Enum.count() == 1

    view |> element("#change-requests-pager-previous") |> render_click()
    assert has_element?(view, "#change-requests-pager-previous[disabled]")

    # The rows of the last page are gone, and the first page shows in their place.
    view |> element("#change-requests-pager-next") |> render_click()
    last = Repo.one(from c in ChangeRequests.ChangeRequest, order_by: c.created_at, limit: 1)
    Repo.delete!(last)
    read_again(view)

    assert view
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query(".q-crl-row")
           |> Enum.count() == Page.page_size()

    refute has_element?(view, "#change-requests-pager")
  end

  test "it reads the list again when a change request, a link or a work item changes", ctx do
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope))
    seen = seen!(ctx)
    ChangeRequests.broadcast([seen], [])
    eventually(fn -> has_element?(view, row(seen)) end)

    work_item = work_item!(ctx)
    link!(work_item, seen)
    ChangeRequests.broadcast([seen], [])
    eventually(fn -> text(view, "#{row(seen)} .q-crl-links") =~ "##{work_item.number}" end)

    Repo.update_all(from(w in Apiary.WorkItems.WorkItem, where: w.id == ^work_item.id),
      set: [state: :undone]
    )

    Phoenix.PubSub.broadcast(
      Apiary.PubSub,
      Apiary.WorkItems.topic(ctx.scope.workspace.id),
      {:work_items_changed, [work_item.public_id]}
    )

    eventually(fn -> text(view, "#{row(seen)} .q-crl-links") == "Not linked" end)
  end

  test "a hundred messages are one read", ctx do
    {:ok, %{pid: pid} = view, _html} = live(ctx.conn, page(ctx.scope))
    seen = seen!(ctx)
    test = self()
    handler = "change-requests-reads-#{inspect(test)}"

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        if self() == pid and metadata.query =~ "\"change_requests\"",
          do: send(test, :query)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    for _n <- 1..100, do: send(pid, {:change_requests_changed, [seen.public_id]})
    refute has_element?(view, row(seen))
    refute_received :query
    eventually(fn -> has_element?(view, row(seen)) end)
    queries = queries()
    assert queries > 0

    # As many as one read takes.
    read_again(view)
    assert has_element?(view, row(seen))
    assert queries() == queries
  end

  defp queries(n \\ 0) do
    receive do
      :query -> queries(n + 1)
    after
      0 -> n
    end
  end

  # Waits for what the page shows once it has gathered its messages.
  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() ->
        :ok

      tries > 0 ->
        Process.sleep(20)
        eventually(fun, tries - 1)

      true ->
        flunk("the page did not show the change")
    end
  end
end

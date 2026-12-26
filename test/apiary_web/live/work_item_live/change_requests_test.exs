defmodule ApiaryWeb.WorkItemLive.ChangeRequestsTest do
  # A work item's change requests in Details, on its page
  # (`ApiaryWeb.WorkItemLive.Show`): the line as the page reads it, and the line after an
  # adapter's event, posted to `POST /v1/work-item-events`, with no reload; and a member's
  # acts there: Link a change request and Remove link.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.ContractFixtures, only: [signed_post: 5]
  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures

  import Apiary.WorkItemsFixtures,
    only: [work_item_fixture: 2, source_collection_fixture: 3, source_item_fixture: 2]

  alias Apiary.ChangeRequests.{Link, Links}
  alias Apiary.{ChangeRequests, Edition, EditionStubs, Repo, WorkItems}

  @moduletag needs: :factory

  @collection "R_1001"
  @url "https://code.example.com/acme/shop/pull/34"

  setup :register_and_log_in_user

  # An adapter that lists the contract's kinds, connected, with a collection linked to the
  # workspace; a work item taken in from it; and an open change request of the work item
  # at that collection, with an address and one version sent there.
  setup %{scope: scope} do
    %{adapter: adapter, access_key: key, pair: pair} = connectable_adapter_fixture()
    adapter = describe_source(adapter, "example-source-events.json")
    {connection, _nonce} = connection_fixture(scope, adapter, :connected)
    collection = source_collection_fixture(scope, connection, %{external_ref: @collection})
    source_item_fixture(scope, collection: collection, external_ref: "R_1001#1", key: "#1")
    work_item = work_item_fixture(scope, connection_id: connection.id)

    change_request =
      change_request_fixture(work_item,
        adapter_id: adapter.id,
        collection: @collection,
        path: "acme/shop",
        external_ref: "#34",
        url: @url
      )

    version =
      work_item
      |> artifact_fixture("pull-request", "t-1")
      |> version_fixture(1,
        delivery: :delivered,
        delivery_adapter_id: adapter.id,
        delivery_collection_ref: @collection,
        change_request_id: change_request.id
      )

    %{key: key, seed: pair.secret, work_item: work_item, version: version, row: change_request}
  end

  defp post_event(ctx, kind, state) do
    post_event(ctx, kind, state, %{
      "change_request_id" => ctx.version.public_id,
      "target" => %{"collection" => @collection}
    })
  end

  defp post_event(ctx, kind, state, subject) do
    conn =
      signed_post(
        build_conn(),
        ctx.key.key_id,
        ctx.seed,
        %{
          "version" => 1,
          "time" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
          "kind" => kind,
          "key" => "3e2d1c0b9a8f",
          "state" => state,
          "summary" => "A line about the change request."
        }
        |> Map.merge(subject),
        target: "/v1/work-item-events",
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204
  end

  test "an adapter's event changes the line with no reload", %{conn: conn, scope: scope} = ctx do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{ctx.work_item.number}")

    line = "#work-item-details-cr-#{ctx.row.public_id}"
    link = line <> ~s( a[href="#{@url}"])

    assert has_element?(view, "#work-item-details-change-requests .q-cr-place", "acme/shop")
    assert has_element?(view, link, "#34")

    assert has_element?(
             view,
             link <> " .sr-only",
             "#34: Open, not handed over for review yet"
           )

    refute has_element?(view, line <> " .q-cr-dot")

    post_event(ctx, "change.checks_running", "open")

    assert has_element?(
             view,
             link <> " .sr-only",
             "#34: Open, not handed over for review yet. Checks are running"
           )

    assert has_element?(view, line <> " .q-cr-dot")

    post_event(ctx, "change.conflicted", "open")

    assert has_element?(
             view,
             link <> " .sr-only",
             "#34: Has conflicts with its base branch. Checks are running"
           )

    assert has_element?(view, line <> " .lucide-git-merge-conflict")
  end

  test "the page has nothing of a failed check", %{conn: conn, scope: scope} = ctx do
    post_event(ctx, "change.checks_failed", "open", %{
      "change_request_id" => ctx.version.public_id,
      "target" => %{"collection" => @collection},
      "failed_checks" => [%{"name" => "prices-check", "log" => "prices_test: want 1200"}]
    })

    {:ok, view, html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{ctx.work_item.number}")

    assert has_element?(view, "#work-item-details-cr-#{ctx.row.public_id}")

    for page <- [html, render(view)] do
      refute page =~ "prices-check"
      refute page =~ "prices_test"
    end
  end

  test "a run's change request shows with no reload once its adapter gives its address",
       %{conn: conn, scope: scope} = ctx do
    %{version: version, row: row} = ctx

    row = row |> Ecto.Changeset.change(url: nil, external_ref: nil) |> Repo.update!()
    version |> Ecto.Changeset.change(delivery: :sent) |> Repo.update!()

    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{ctx.work_item.number}")

    {:ok, list, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/change-requests")

    line = "#work-item-details-cr-#{row.public_id}"
    refute has_element?(view, line)
    assert has_element?(list, "#change-requests-empty")

    {:ok, :stored} =
      Apiary.Artifacts.Delivery.delivered(row.adapter_id, %{
        change_request_id: version.public_id,
        collection: @collection,
        reply: %{"action" => "created", "address" => %{"url" => @url, "ref" => "#34"}}
      })

    assert has_element?(view, line <> ~s( a[href="#{@url}"]), "#34")
    send(list.pid, :reload)
    assert has_element?(list, "#change-request-#{row.public_id} a[href='#{@url}']")
  end

  test "no change request, and none held of the workspace's collections: no row",
       %{conn: conn, scope: scope} = ctx do
    Apiary.Repo.delete!(ctx.version)
    Apiary.Repo.delete!(ctx.row)

    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{ctx.work_item.number}")

    assert has_element?(view, "#work-item-details-ticket")
    refute has_element?(view, "#work-item-details-change-requests")
  end

  describe "a member's acts" do
    @seen_url "https://code.example.com/acme/shop/pull/8"
    @d "#work-item-details-cr"

    # A change request of the collection that no run opened.
    setup %{scope: scope, row: row} do
      seen =
        seen_change_request_fixture(scope.organisation.id,
          adapter_id: row.adapter_id,
          collection: @collection,
          external_ref: "#8",
          url: @seen_url,
          path: "acme/shop"
        )

      %{seen: seen, cr: "#{@d}-#{seen.public_id}"}
    end

    defp open(%{conn: conn, scope: scope, work_item: work_item}) do
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}")

      view
    end

    defp submit(view, address),
      do: view |> form("#{@d}-link-form", %{"address" => address}) |> render_submit()

    defp click(view, selector), do: view |> element(selector) |> render_click()

    # Where the page last moved the focus.
    defp focus(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#work-item-details-change-requests > [hidden][phx-mounted]")
      |> LazyHTML.attribute("phx-mounted")
      |> List.last()
    end

    defp delete_run_row(ctx) do
      Repo.delete!(ctx.version)
      Repo.delete!(ctx.row)
    end

    test "Link a change request: the form, each error, then the line", ctx do
      Apiary.Nodes.Node
      |> Repo.get!(ctx.row.adapter_id)
      |> Ecto.Changeset.change(
        collection_noun_one: "repository",
        collection_noun_other: "repositories"
      )
      |> Repo.update!()

      view = open(ctx)
      refute has_element?(view, ctx.cr)
      click(view, "#{@d}-link")
      assert has_element?(view, "#{@d}-link-form label", "Change request address")

      # The form's Link is the page's one filled button.
      assert view |> render() |> filled() == ["Link"]

      submit(view, "https://code.example.com/acme/shop/pull/99")
      assert has_element?(view, "#{@d}-link-error[role=alert]", "Not in the linked repositories.")
      assert focus(view) =~ "link-address"

      submit(view, @url)
      assert has_element?(view, "#{@d}-link-error", "Already linked.")

      submit(view, "  #{@seen_url}")
      refute has_element?(view, "#{@d}-link-form")
      assert has_element?(view, "#{ctx.cr} a[href='#{@seen_url}']", "#8")
      assert focus(view) =~ "#{@d}-link\""

      # The run's change request has no menu.
      assert has_element?(view, "#{ctx.cr}-more")
      refute has_element?(view, "#{@d}-#{ctx.row.public_id}-more")
    end

    defp filled(html) do
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".btn-primary")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    end

    test "the form keeps what is typed while the page is read again, and Cancel closes it",
         ctx do
      view = open(ctx)
      click(view, "#{@d}-link")
      view |> form("#{@d}-link-form", %{"address" => "https://code"}) |> render_change()
      send(view.pid, {:work_items_changed, [ctx.work_item.public_id]})
      assert has_element?(view, "#{@d}-link-form input[value='https://code']")

      click(view, "#{@d}-link-form button[type=button]")
      refute has_element?(view, "#{@d}-link-form")
      assert focus(view) =~ "#{@d}-link\""
      refute Repo.exists?(Link)
    end

    test "Remove link: the confirmation, Cancel, then the line gone and the note", ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      view = open(ctx)

      click(view, "#{ctx.cr}-remove")
      refute has_element?(view, ctx.cr)
      assert has_element?(view, "#{@d}-remove-question", "Remove the link to #8?")
      assert view |> render() |> filled() == []

      click(view, "#{@d}-remove-cancel")
      assert has_element?(view, ctx.cr)
      assert focus(view) =~ "#{ctx.seen.public_id}-more-button"

      click(view, "#{ctx.cr}-remove")
      click(view, "#{@d}-remove-go")
      refute has_element?(view, ctx.cr)
      refute has_element?(view, "#{@d}-remove")
      assert has_element?(view, "#{@d}-unlinked[role=status]", "Link to #8 removed.")
      assert focus(view) =~ "#{@d}-link\""

      # A report of it, and another read, leave the note and the removal.
      ChangeRequests.Matching.after_seen([ctx.seen.id])
      send(view.pid, {:work_items_changed, [ctx.work_item.public_id]})
      refute has_element?(view, ctx.cr)
      assert has_element?(view, "#{@d}-unlinked")

      click(view, "#{@d}-link")
      submit(view, @seen_url)
      assert has_element?(view, ctx.cr)
      refute has_element?(view, "#{@d}-unlinked")
    end

    test "one red confirmation at a time", ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      view = open(ctx)
      click(view, "#work-item-head-close")
      click(view, "#{ctx.cr}-remove")
      assert has_element?(view, "#{@d}-remove")
      refute has_element?(view, "#work-item-close-go")

      click(view, "#work-item-head-close")
      assert has_element?(view, "#work-item-close-go")
      refute has_element?(view, "#{@d}-remove")
    end

    test "an adapter's event changes the line of one that no run opened, with no reload",
         ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      view = open(ctx)
      words = "#{ctx.cr} .q-wi-tkr .sr-only"
      assert has_element?(view, words, "#8: Open, not handed over for review yet")
      subject = %{"change_ref" => %{"collection" => @collection, "ref" => "#8"}}

      post_event(ctx, "change.checks_running", "open", subject)
      assert has_element?(view, words, "Checks are running")

      post_event(ctx, "change.accepted", "open", subject)
      assert has_element?(view, words, "#8: Merged")
    end

    test "another member's act shows on an open page, and closes what it makes void", ctx do
      view = open(ctx)
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      assert has_element?(view, ctx.cr)

      click(view, "#{ctx.cr}-remove")
      {:ok, _link} = Links.remove_link(ctx.scope, ctx.work_item, ctx.seen)
      refute has_element?(view, "#{@d}-remove")
      refute has_element?(view, "#{@d}-unlinked")
      assert focus(view) =~ "#{@d}-link\""
    end

    test "a removal refused, its link gone already: the focus is on Link a change request",
         ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      view = open(ctx)
      click(view, "#{ctx.cr}-remove")

      # With no message to the page.
      Repo.delete_all(Link)
      click(view, "#{@d}-remove-go")
      refute has_element?(view, "#{@d}-remove")
      refute has_element?(view, "#{@d}-unlinked")
      assert focus(view) =~ "#{@d}-link\""
    end

    test "the menu's event for a run's change request, or an unknown one, opens nothing", ctx do
      view = open(ctx)

      for id <- [ctx.row.public_id, "cr_0000000000000000"] do
        render_click(view, "remove_link", %{"change" => id})
        refute has_element?(view, "#{@d}-remove")
      end

      render_click(view, "confirm_remove_link", %{})
      render_click(view, "cancel_remove_link", %{})
      refute Repo.exists?(Link)
    end

    test "a reader who may not act sees the list alone", ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      :ok = Edition.put_test_stub(EditionStubs.NoLinkChange)
      view = open(ctx)

      assert has_element?(view, ctx.cr)
      refute has_element?(view, "#{@d}-link")
      refute has_element?(view, "#{ctx.cr}-more")

      render_click(view, "link_change", %{})
      refute has_element?(view, "#{@d}-link-form")
      render_click(view, "link_change_address", %{"address" => @seen_url})
      render_click(view, "remove_link", %{"change" => ctx.seen.public_id})
      refute has_element?(view, "#{@d}-remove")
    end

    test "a finished work item has the list alone, and an act from an open page does nothing",
         ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.seen)
      view = open(ctx)
      click(view, "#{ctx.cr}-remove")
      {:ok, _closed} = WorkItems.close(ctx.scope, ctx.work_item)

      assert has_element?(view, ctx.cr)
      refute has_element?(view, "#{@d}-link")
      refute has_element?(view, "#{@d}-remove")
      render_click(view, "confirm_remove_link", %{})
      assert has_element?(view, ctx.cr)
    end

    test "no change request: the row with the button, where one can be linked", ctx do
      delete_run_row(ctx)
      view = open(ctx)
      assert has_element?(view, "#work-item-details-change-requests #{@d}-link")
      refute has_element?(view, ".q-cr-group")

      click(view, "#{@d}-link")
      submit(view, @seen_url)
      assert has_element?(view, ctx.cr)

      # The last link removed: the note and the button.
      click(view, "#{ctx.cr}-remove")
      click(view, "#{@d}-remove-go")
      refute has_element?(view, ".q-cr-group")
      assert has_element?(view, "#{@d}-unlinked", "Link to #8 removed.")
      assert has_element?(view, "#{@d}-link")
    end

    test "no change request: no row for a reader who may not act", ctx do
      delete_run_row(ctx)
      :ok = Edition.put_test_stub(EditionStubs.NoLinkChange)
      refute has_element?(open(ctx), "#work-item-details-change-requests")
    end

    test "an adapter's report links a change request with no reload", ctx do
      %{row: row} = ctx
      ticket_url = "https://code.example.com/acme/shop/issues/12"
      item = Repo.get!(Apiary.Sources.Item, ctx.work_item.item_id)
      item |> Ecto.Changeset.change(url: ticket_url) |> Repo.update!()
      view = open(ctx)

      conn =
        signed_post(
          build_conn(),
          ctx.key.key_id,
          ctx.seed,
          %{
            "version" => 1,
            "time" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
            "collection_ref" => row.collection,
            "changes" => [
              %{
                "ref" => "#35",
                "url" => "https://code.example.com/acme/shop/pull/35",
                "change_kind" => "pull-request",
                "title" => "Delivery date on the order page",
                "links" => [ticket_url],
                "urls" => [],
                "texts" => []
              }
            ]
          },
          target: "/v1/changes-seen",
          content_type: "application/json",
          delivery: nil
        )

      assert conn.status == 204
      assert has_element?(view, ".q-cr-line a", "#35")
    end
  end
end

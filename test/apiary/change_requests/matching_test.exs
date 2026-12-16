defmodule Apiary.ChangeRequests.MatchingTest do
  # The links that Qory Apiary makes between work items and change requests from what the
  # adapters reported (`Apiary.ChangeRequests.Matching`): each kind of evidence, what
  # becomes of a link when the evidence changes, the order in which the reports and the
  # take ins arrive, an undo, and who is told. The tickets are of a tracker, and the change
  # requests of a code host.
  use Apiary.DataCase, async: true

  import Apiary.AccountsFixtures, only: [user_fixture: 0]
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.Collection
  alias Apiary.{ChangeRequests, Facts, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Matching}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    tracker = tracker(scope)
    code = ticket_connection_fixture(scope)
    source_collection_fixture(scope, code, %{external_ref: "R_code"})
    %{scope: scope, tracker: tracker, code: code, workspace_id: scope.workspace.id}
  end

  # A connection to an adapter whose source declares unique keys.
  defp tracker(scope) do
    connection = ticket_connection_fixture(scope)
    set_node(connection, keys_unique: true)
    connection
  end

  defp set_node(connection, set),
    do: Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id), set: set)

  defp url(n), do: "https://tickets.example.com/t/#{n}"

  defp ticket!(ctx, n, attrs \\ []) do
    backlog_ticket_fixture(
      ctx.scope,
      [connection: ctx.tracker, key: "SHOP-#{n}", url: url(n)] ++ attrs
    )
  end

  defp take_in!(ctx, ticket) do
    {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
    work_item
  end

  defp work_item!(ctx, n, attrs \\ []), do: take_in!(ctx, ticket!(ctx, n, attrs))

  defp seen!(ctx, attrs) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      [adapter_id: ctx.code.adapter_id, collection: "R_code"] ++ attrs
    )
  end

  # A new report of the change request.
  defp report!(row, set) do
    {1, _rows} = Repo.update_all(from(c in ChangeRequest, where: c.id == ^row.id), set: set)
    Matching.after_seen([row.id])
  end

  defp seen_and_matched!(ctx, attrs) do
    row = seen!(ctx, attrs)
    :ok = Matching.after_seen([row.id])
    row
  end

  defp link(row, work_item),
    do: Repo.get_by(Link, change_request_id: row.id, work_item_id: work_item.id)

  defp evidence(row, work_item),
    do: with(%Link{evidence: evidence} <- link(row, work_item), do: evidence)

  defp set_link!(row, work_item, set) do
    {1, _rows} =
      Repo.update_all(from(l in Link, where: l.id == ^link(row, work_item).id), set: set)
  end

  defp ended!(ctx, work_item, how) do
    Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    {:ok, ended} = apply(WorkItems, how, [ctx.scope, work_item])
    ended
  end

  # An open record that the tracker links the work item to the address `url`.
  defp recorded!(work_item, url, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          adapter_id: work_item.adapter_id,
          kind: "ticket.change_linked",
          key: String.duplicate("a", 64),
          state: :open,
          summary: "A change request is linked.",
          reported_at: ~U[2026-12-01 09:30:00.000000Z],
          url: url
        },
        attrs
      )
    )
  end

  describe "the evidence" do
    test "an address in the links of the change request is recorded", ctx do
      work_item = work_item!(ctx, 1)
      assert evidence(seen_and_matched!(ctx, links: [url(1)]), work_item) == :recorded
    end

    test "an open record of the work item with the change request's url is recorded", ctx do
      work_item = work_item!(ctx, 1)
      row = seen!(ctx, [])
      fact = recorded!(work_item, row.url)
      :ok = Matching.after_ticket_link(work_item.public_id, row.url)
      assert evidence(row, work_item) == :recorded

      fact |> Ecto.Changeset.change(state: :cleared) |> Repo.update!()
      :ok = Matching.after_ticket_link(work_item.public_id, row.url)
      assert link(row, work_item) == nil
    end

    test "an address in the text of the change request is an address", ctx do
      work_item = work_item!(ctx, 1)
      row = seen_and_matched!(ctx, urls: [url(1)])
      assert evidence(row, work_item) == :address
      assert %Link{removed_at: nil, added_by_id: nil, workspace_id: id} = link(row, work_item)
      assert id == ctx.workspace_id
    end

    test "an address is compared character for character", ctx do
      work_item = work_item!(ctx, 1)
      row = seen_and_matched!(ctx, links: [url(1) <> "/"], urls: [String.upcase(url(1))])
      assert link(row, work_item) == nil
    end

    test "the ticket's key in the title, or in a text, is a key", ctx do
      work_item = work_item!(ctx, 12)
      assert evidence(seen_and_matched!(ctx, title: "Fixes SHOP-12."), work_item) == :key
      assert evidence(seen_and_matched!(ctx, texts: ["shop-12-date"]), work_item) == :key
      assert link(seen_and_matched!(ctx, texts: ["SHOP-123"]), work_item) == nil
    end

    test "an address and a key in the change request's body are none", ctx do
      work_item = work_item!(ctx, 12)
      row = seen_and_matched!(ctx, body: "Fixes SHOP-12, #{url(12)}", body_format: "markdown")
      assert link(row, work_item) == nil

      seen_and_matched!(ctx, body: "Fixes SHOP-13, #{url(13)}", body_format: "markdown")
      work_item!(ctx, 13)
      assert Repo.all(Link) == []
    end

    test "a key of another form matches too, and one of a source without unique keys does not",
         ctx do
      for key <- ["CASE-00042", "BR-17"] do
        work_item = work_item!(ctx, 1, key: key, url: url(key))
        row = seen_and_matched!(ctx, title: "#{key}: keep the price")
        assert evidence(row, work_item) == :key
        set_node(ctx.tracker, keys_unique: false)
        Matching.recompute(row.id)
        assert link(row, work_item) == nil
        set_node(ctx.tracker, keys_unique: true)
      end
    end

    test "the strongest is kept, and follows the reports", ctx do
      work_item = work_item!(ctx, 1)
      row = seen_and_matched!(ctx, links: [url(1)], urls: [url(1)], title: "SHOP-1")
      assert evidence(row, work_item) == :recorded
      report!(row, links: [])
      assert evidence(row, work_item) == :address
      report!(row, urls: [])
      assert evidence(row, work_item) == :key
      report!(row, urls: [url(1)])
      assert evidence(row, work_item) == :address
      assert Repo.aggregate(Link, :count) == 1
    end

    test "a change request names several tickets, and a ticket is named by several", ctx do
      one = work_item!(ctx, 1)
      two = work_item!(ctx, 2)
      first = seen_and_matched!(ctx, title: "SHOP-1 and SHOP-2")
      second = seen_and_matched!(ctx, links: [url(1)])

      assert {evidence(first, one), evidence(first, two)} == {:key, :key}
      assert {evidence(second, one), evidence(second, two)} == {:recorded, nil}
    end

    test "a work item of a workspace without the collection, or a test, is no candidate", ctx do
      there = workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation))
      work_item = take_in!(%{ctx | scope: there}, ticket!(%{ctx | scope: there}, 1))
      row = seen_and_matched!(ctx, links: [url(1)], urls: [url(1)], title: "SHOP-1")
      assert link(row, work_item) == nil

      # Once that workspace has the collection, the next report links it.
      Repo.update_all(from(c in Collection, where: c.external_ref == "R_code"),
        set: [workspace_id: there.workspace.id]
      )

      :ok = Matching.recompute(row.id)
      assert evidence(row, work_item) == :recorded
    end

    test "a ticket of another organisation is no candidate", ctx do
      %{scope: other} = sign_up_fixture()
      theirs = %{ctx | scope: other, tracker: tracker(other)}
      work_item = work_item!(theirs, 1)
      row = seen_and_matched!(ctx, links: [url(1)], title: "SHOP-1")
      assert link(row, work_item) == nil
    end
  end

  describe "the key of two tickets" do
    test "in two workspaces that have the collection matches neither", ctx do
      there = workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation))
      here = work_item!(ctx, 1)
      far = %{ctx | scope: there, tracker: tracker(ctx.scope)}
      other = work_item!(far, 1, url: url("other"))
      row = seen_and_matched!(ctx, title: "SHOP-1")
      assert {evidence(row, here), link(row, other)} == {:key, nil}

      # The second workspace has the collection too, as a target.
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: there.workspace.id,
        adapter_id: ctx.code.adapter_id,
        collection_external_ref: "R_code"
      })

      :ok = Matching.recompute(row.id)
      assert {link(row, here), link(row, other)} == {nil, nil}
    end

    test "a second open ticket with the key ends the first's link, and its end brings it back",
         ctx do
      first = work_item!(ctx, 1)
      row = seen_and_matched!(ctx, title: "SHOP-1")
      assert evidence(row, first) == :key

      # Of another tracker, whose keys are not unique.
      other = %{ctx | tracker: ticket_connection_fixture(ctx.scope)}
      second = work_item!(other, 1, key: "shop-1", url: url("other"))
      assert {link(row, first), link(row, second)} == {nil, nil}

      ended!(ctx, second, :close)
      :ok = Matching.recompute(row.id)
      assert {evidence(row, first), link(row, second)} == {:key, nil}
    end

    test "the ticket of the run that opened the change request counts", ctx do
      run = work_item!(ctx, 1)
      other = work_item!(%{ctx | tracker: tracker(ctx.scope)}, 1, url: url("other"))

      row =
        change_request_fixture(run,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          title: "SHOP-1"
        )

      :ok = Matching.recompute(row.id)
      assert {link(row, run), link(row, other)} == {nil, nil}
    end
  end

  describe "a finished work item" do
    test "is linked by a recorded link and by an address, and not by a key", ctx do
      work_item = ended!(ctx, work_item!(ctx, 1), :close)
      assert evidence(seen_and_matched!(ctx, links: [url(1)]), work_item) == :recorded
      assert evidence(seen_and_matched!(ctx, urls: [url(1)]), work_item) == :address
      assert link(seen_and_matched!(ctx, title: "SHOP-1"), work_item) == nil
    end

    test "is linked by nothing once it is undone, until it is taken in again", ctx do
      ticket = ticket!(ctx, 1)
      work_item = ended!(ctx, take_in!(ctx, ticket), :undo)

      rows =
        for seen <- [[links: [url(1)]], [urls: [url(1)]], [title: "SHOP-1"], []],
            do: seen!(ctx, seen)

      recorded!(work_item, List.last(rows).url)
      ids = Enum.map(rows, & &1.id)
      :ok = Matching.after_seen(ids)
      assert Repo.all(Link) == []

      {:ok, _again} = WorkItems.take_in_again(ctx.scope, ticket.public_id, %{})

      assert Enum.map(rows, &evidence(&1, work_item)) ==
               [:recorded, :address, :key, :recorded]
    end

    test "keeps its link whatever the evidence was, once it is gone", ctx do
      for {n, seen, evidence} <- [
            {1, [title: "SHOP-1"], :key},
            {2, [urls: [url(2)]], :address},
            {3, [links: [url(3)]], :recorded}
          ] do
        work_item = work_item!(ctx, n)
        row = seen_and_matched!(ctx, seen)
        ended!(ctx, work_item, :close)
        report!(row, title: "Nothing", urls: [], links: [])
        assert evidence(row, work_item) == evidence
      end
    end
  end

  describe "a link" do
    test "with no evidence left is removed", ctx do
      work_item = work_item!(ctx, 1)
      row = seen_and_matched!(ctx, links: [url(1)])
      report!(row, links: [])
      assert link(row, work_item) == nil
    end

    test "that a member made stays, and one that a member removed stays removed", ctx do
      [made, removed] = [work_item!(ctx, 1), work_item!(ctx, 2)]
      row = seen_and_matched!(ctx, links: [url(1), url(2)])
      at = ~U[2026-12-01 09:30:00.000000Z]
      set_link!(row, made, evidence: :member, added_by_id: user_fixture().id)
      set_link!(row, removed, removed_at: at)

      for links <- [[], [url(1), url(2)]] do
        report!(row, links: links)
        assert %Link{evidence: :member, removed_at: nil} = link(row, made)
        assert %Link{evidence: :recorded, removed_at: ^at} = link(row, removed)
      end
    end

    test "of an ended change request stays, and another is still added", ctx do
      for {state, n} <- [accepted: 1, closed: 2] do
        work_item = work_item!(ctx, n)
        row = seen_and_matched!(ctx, links: [url(n)])
        report!(row, state: state, ended_at: DateTime.utc_now(), links: [url("later#{n}")])
        assert evidence(row, work_item) == :recorded

        later = work_item!(ctx, "later#{n}")
        assert evidence(row, later) == :recorded
      end
    end

    test "of a work item that moves goes with it, and is matched in the new workspace", ctx do
      there = workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation))
      ticket = ticket!(ctx, 1)
      work_item = take_in!(ctx, ticket)
      row = seen_and_matched!(ctx, links: [url(1)])
      kept = seen_and_matched!(ctx, links: [url(1)])
      set_link!(kept, work_item, evidence: :member)

      %{work_item: %WorkItem{workspace_id: moved_to}} =
        moved_work_item_fixture(ctx.scope, work_item, ticket, ctx.tracker, there)

      assert moved_to == there.workspace.id
      assert link(row, work_item) == nil
      assert %Link{workspace_id: ^moved_to} = link(kept, work_item)
    end
  end

  describe "the change request of a run" do
    test "links another work item, and never the run's", ctx do
      [run, other] = [work_item!(ctx, 1), work_item!(ctx, 2)]

      row =
        change_request_fixture(run,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          links: [url(1), url(2)],
          title: "SHOP-1"
        )

      :ok = Matching.recompute(row.id)
      assert {link(row, run), evidence(row, other)} == {nil, :recorded}
    end

    test "with nothing reported of it is linked by a record alone", ctx do
      [run, other] = [work_item!(ctx, 1), work_item!(ctx, 2)]

      row =
        change_request_fixture(run,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          url: "https://code.example.com/p/1"
        )

      recorded!(other, row.url)
      :ok = Matching.recompute(row.id)
      assert evidence(row, other) == :recorded
    end

    test "that is gone, or whose adapter is gone, is left", ctx do
      assert Matching.recompute(Ecto.UUID.generate()) == :ok
      row = change_request_fixture(work_item!(ctx, 1), links: [url(1)])
      assert Matching.recompute(row.id) == :ok
    end
  end

  describe "the order" do
    test "a take in after the report gives the links that a report after the take in gives",
         ctx do
      rows = [
        seen!(ctx, links: [url(1)]),
        seen!(ctx, urls: [url(1)]),
        seen!(ctx, title: "Fixes shop-1."),
        seen!(ctx, texts: ["main", "ſhop-1"]),
        seen!(ctx, title: "SHOP-12", texts: ["S HOP-1"])
      ]

      work_item = work_item!(ctx, 1)
      linked = [:recorded, :address, :key, :key, nil]
      assert Enum.map(rows, &evidence(&1, work_item)) == linked

      Repo.delete_all(Link)
      :ok = Matching.after_seen(Enum.map(rows, & &1.id))
      assert Enum.map(rows, &evidence(&1, work_item)) == linked
    end

    test "a take in of a ticket whose key is not ASCII links too", ctx do
      row = seen!(ctx, title: "ärger-1")
      work_item = work_item!(ctx, 1, key: "ÄRGER-1")
      assert evidence(row, work_item) == :key
    end

    test "a take in from a change request, with no ticket, changes no link", ctx do
      source = seen!(ctx, [])
      work_item = source_work_item_fixture(ctx.scope, source)
      row = seen!(ctx, links: [source.url], urls: [source.url])
      fact = recorded!(work_item, row.url)

      assert Matching.after_take_in(work_item) == :ok
      assert Repo.all(Link) == []
      assert Repo.reload!(fact).change_request_id == nil
    end

    test "a take in links an ended change request by its address and by its key", ctx do
      ended = [state: :accepted, ended_at: DateTime.utc_now()]

      [address, key] = [
        seen!(ctx, [urls: [url(1)]] ++ ended),
        seen!(ctx, [title: "SHOP-1"] ++ ended)
      ]

      work_item = work_item!(ctx, 1)
      assert {evidence(address, work_item), evidence(key, work_item)} == {:address, :key}
    end

    test "a ticket's link that comes before the change request joins when it arrives", ctx do
      work_item = work_item!(ctx, 1)
      url = "https://code.example.com/p/7"
      recorded!(work_item, url)
      :ok = Matching.after_ticket_link(work_item.public_id, url)
      assert Repo.all(Link) == []

      assert evidence(seen_and_matched!(ctx, url: url), work_item) == :recorded
    end

    test "an event of the tracker links the change request", ctx do
      work_item = work_item!(ctx, 1)
      row = seen!(ctx, [])
      kind = "ticket.change_linked"
      set_node(ctx.tracker, event_kinds: [%{"kind" => kind, "label" => "Linked"}])
      key = %Apiary.AccessKeys.AccessKey{node_id: ctx.tracker.adapter_id}
      key = %{key | node: Repo.get!(Node, ctx.tracker.adapter_id)}

      for {state, minute, evidence} <- [{:open, 30, :recorded}, {:cleared, 31, nil}] do
        event = %{
          time: DateTime.new!(~D[2026-12-01], Time.new!(9, minute, 0, {0, 6})),
          kind: kind,
          key: String.duplicate("a", 64),
          state: state,
          summary: "A change request is linked.",
          subject: {:work_item, work_item.public_id},
          comment: nil,
          url: row.url
        }

        scope = %Apiary.Accounts.Scope{access_key: key}
        assert Facts.report(scope, event) == {:ok, :accepted}
        assert evidence(row, work_item) == evidence

        # The event is sent again, after its match was lost.
        Repo.delete_all(Link)
        assert Facts.report(scope, event) == {:ok, :accepted}
        assert evidence(row, work_item) == evidence
      end
    end
  end

  describe "an undo" do
    test "removes the links of the work item, and keeps the mark of a removed one", ctx do
      ticket = ticket!(ctx, 1)
      work_item = take_in!(ctx, ticket)
      rows = for _n <- 1..3, do: seen_and_matched!(ctx, links: [url(1)])
      [matched, made, removed] = rows
      set_link!(made, work_item, evidence: :member)
      set_link!(removed, work_item, removed_at: DateTime.utc_now())

      :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, ChangeRequests.topic(ctx.workspace_id))
      assert {:ok, %WorkItem{state: :undone}} = WorkItems.undo(ctx.scope, work_item)

      assert {link(matched, work_item), link(made, work_item)} == {nil, nil}
      assert %Link{} = link(removed, work_item)

      told = for row <- [matched, made], do: row.public_id
      for id <- told, do: assert_received({:change_requests_changed, [^id]})
      refute_received {:change_requests_changed, _ids}

      # A take in again matches again, with a record of the ticket's too.
      recorded = seen!(ctx, [])
      recorded!(work_item, recorded.url)
      {:ok, _again} = WorkItems.take_in_again(ctx.scope, ticket.public_id, %{})

      assert Enum.map([matched, made, recorded], &evidence(&1, work_item)) ==
               [:recorded, :recorded, :recorded]

      assert %Link{removed_at: %DateTime{}} = link(removed, work_item)
    end

    test "of a take in again that goes back to closed keeps the links", ctx do
      ticket = ticket!(ctx, 1)
      work_item = take_in!(ctx, ticket)
      row = seen_and_matched!(ctx, links: [url(1)])
      ended!(ctx, work_item, :close)
      {:ok, again} = WorkItems.take_in_again(ctx.scope, ticket.public_id, %{})
      assert {:ok, %WorkItem{state: :closed}} = WorkItems.undo(ctx.scope, again)
      assert evidence(row, work_item) == :recorded
    end
  end

  describe "who is told" do
    setup ctx do
      there = workspace_fixture(ctx.scope.organisation)

      for id <- [ctx.workspace_id, there.id] do
        :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, ChangeRequests.topic(id))
        :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(id))
      end

      %{there: there}
    end

    defp flush do
      receive do
        _message -> flush()
      after
        0 -> :ok
      end
    end

    test "of a seen change request, the workspaces of its collection and of the work item", ctx do
      work_item = work_item!(ctx, 1)
      flush()
      row = seen_and_matched!(ctx, links: [url(1)])
      {cr, wi} = {row.public_id, work_item.public_id}
      assert_received {:change_requests_changed, [^cr]}
      refute_received {:change_requests_changed, _ids}
      assert_received {:work_items_changed, [^wi]}

      # A report that changes no link tells nobody.
      :ok = Matching.recompute(row.id)
      refute_received {:change_requests_changed, _ids}
      refute_received {:work_items_changed, _ids}

      report!(row, links: [])
      assert_received {:change_requests_changed, [^cr]}
      assert_received {:work_items_changed, [^wi]}
    end

    test "of a run's change request, its workspace too", ctx do
      [run, other] = [work_item!(ctx, 1), work_item!(ctx, 2)]

      row =
        change_request_fixture(run,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          links: [url(2)]
        )

      # The collection is another workspace's, where the other work item is.
      Repo.update_all(from(c in Collection, where: c.external_ref == "R_code"),
        set: [workspace_id: ctx.there.id]
      )

      Repo.update_all(from(w in WorkItem, where: w.id == ^other.id),
        set: [workspace_id: ctx.there.id]
      )

      flush()
      :ok = Matching.recompute(row.id)
      {cr, wi} = {row.public_id, other.public_id}
      assert_received {:change_requests_changed, [^cr]}
      assert_received {:change_requests_changed, [^cr]}
      refute_received {:change_requests_changed, _ids}
      assert_received {:work_items_changed, [^wi]}
    end

    test "a person who may read the workspace's work items subscribes", ctx do
      assert ChangeRequests.subscribe(ctx.scope) == :ok
      assert ChangeRequests.subscribe(%{ctx.scope | workspace: nil}) == {:error, :not_found}
      %{scope: other} = sign_up_fixture()

      assert {:error, _refusal} =
               ChangeRequests.subscribe(%{other | workspace: ctx.scope.workspace})
    end
  end
end

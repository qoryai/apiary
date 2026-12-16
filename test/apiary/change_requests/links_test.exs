defmodule Apiary.ChangeRequests.LinksTest do
  # A member's acts on a work item's links to change requests
  # (`Apiary.ChangeRequests.Links`): the link by address and by the change request, the
  # removal, each refusal, what a recompute leaves, the entries and who is told; and the
  # list of the work item's page after them (`Apiary.ChangeRequests.for_details/1`).
  use Apiary.DataCase, async: true

  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Audit.Entry
  alias Apiary.{ChangeRequests, Edition, EditionStubs, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Links, Matching}
  alias Apiary.Nodes.Node

  @moduletag needs: :factory

  @url "https://forge.example.com/example/shop/pull/8"
  @ticket_url "https://tickets.example.com/t/12"

  # A work item taken in from a tracker, and a change request of a code host that no run
  # opened, with no evidence of the ticket.
  setup do
    %{scope: scope} = sign_up_fixture()
    tracker = ticket_connection_fixture(scope)
    code = ticket_connection_fixture(scope)
    source_collection_fixture(scope, code, %{external_ref: "R_code", title: "Shop"})

    ticket =
      backlog_ticket_fixture(scope, connection: tracker, key: "SHOP-12", url: @ticket_url)

    {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: code.adapter_id,
        collection: "R_code",
        external_ref: "#8",
        url: @url
      )

    %{scope: scope, work_item: work_item, code: code, row: row, owner_id: scope.user.id}
  end

  defp link(ctx),
    do: Repo.get_by(Link, change_request_id: ctx.row.id, work_item_id: ctx.work_item.id)

  defp entries(ctx) do
    Repo.all(
      from e in Entry,
        where: e.action == "work_item.link_change" and e.subject_id == ^ctx.work_item.id,
        order_by: e.id,
        select: e.details
    )
  end

  defp lines(ctx) do
    for group <- ChangeRequests.for_details(ctx.work_item),
        line <- group.lines,
        do: {line.ref, line.linked_by}
  end

  # A new report of the change request, whose text has the ticket's address.
  defp report!(ctx) do
    Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
      set: [urls: [@ticket_url]]
    )

    Matching.after_seen([ctx.row.id])
  end

  defp close!(ctx) do
    Repo.update_all(
      from(r in Apiary.Dispatches.DispatchRun, where: r.work_item_id == ^ctx.work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    {:ok, _closed} = WorkItems.close(ctx.scope, ctx.work_item)
  end

  describe "link_by_address/3" do
    test "links the change request, with the member; the spaces around the address go", ctx do
      assert {:ok, %Link{} = made} =
               Links.link_by_address(ctx.scope, ctx.work_item, " \n#{@url} ")

      assert made.id == link(ctx).id

      assert %{evidence: :member, added_by_id: added_by, removed_at: nil} = made
      assert added_by == ctx.owner_id
      assert made.workspace_id == ctx.work_item.workspace_id
      assert lines(ctx) == [{"#8", :member}]
      assert entries(ctx) == [%{"change_request_id" => ctx.row.public_id, "linked" => true}]
    end

    test "a plain member may", ctx do
      %{scope: member} = member_fixture(ctx.scope)
      assert {:ok, %Link{added_by_id: id}} = Links.link_by_address(member, ctx.work_item, @url)
      assert id == member.user.id
    end

    test "an address that no change request has, character for character", ctx do
      for address <- ["", "8", @url <> "/", String.upcase(@url), @url <> "\0"] do
        assert Links.link_by_address(ctx.scope, ctx.work_item, address) == {:error, :not_held}
      end

      assert entries(ctx) == []
    end

    test "a change request of a collection that the workspace does not have", ctx do
      other = sign_up_fixture().scope
      other_code = ticket_connection_fixture(other)
      source_collection_fixture(other, other_code, %{external_ref: "R_other"})

      seen_change_request_fixture(other.organisation.id,
        adapter_id: other_code.adapter_id,
        collection: "R_other",
        url: @url <> "9"
      )

      seen_change_request_fixture(ctx.scope.organisation.id,
        adapter_id: ctx.code.adapter_id,
        collection: "R_unknown",
        url: @url <> "1"
      )

      for n <- ~w(9 1) do
        assert Links.link_by_address(ctx.scope, ctx.work_item, @url <> n) == {:error, :not_held}
      end

      assert Links.link_by_address(other, ctx.work_item, @url <> "9") == {:error, :not_found}
    end

    test "one that the work item is linked to, by a member, by evidence or by its run", ctx do
      {:ok, _link} = Links.link_by_address(ctx.scope, ctx.work_item, @url)

      assert Links.link_by_address(ctx.scope, ctx.work_item, @url) == {:error, :already_linked}
      Repo.delete_all(Link)
      report!(ctx)
      assert lines(ctx) == [{"#8", :evidence}]
      assert Links.link_by_address(ctx.scope, ctx.work_item, @url) == {:error, :already_linked}
      assert link(ctx).evidence == :address

      change_request_fixture(ctx.work_item,
        adapter_id: ctx.code.adapter_id,
        collection: "R_code",
        external_ref: "#31",
        url: @url <> "31"
      )

      assert Links.link_by_address(ctx.scope, ctx.work_item, @url <> "31") ==
               {:error, :already_linked}

      assert length(entries(ctx)) == 1
    end

    test "the change request that the work item was taken in from", ctx do
      work_item = source_work_item_fixture(ctx.scope, ctx.row)

      assert Links.link_by_address(ctx.scope, work_item, @url) == {:error, :already_linked}
      assert Links.remove_link(ctx.scope, work_item, ctx.row) == {:error, :not_linked}
      assert ChangeRequests.for_details(work_item) == []
    end

    test "a change request that another work item's run opened", ctx do
      %{public_id: id} = backlog_ticket_fixture(ctx.scope)
      {:ok, other} = WorkItems.take_in(ctx.scope, id)

      change_request_fixture(other,
        adapter_id: ctx.code.adapter_id,
        collection: "R_code",
        external_ref: "#31",
        url: @url <> "31"
      )

      assert {:ok, %Link{}} = Links.link_by_address(ctx.scope, ctx.work_item, @url <> "31")
      assert lines(ctx) == [{"#31", :member}]
      assert lines(%{work_item: other}) == [{"#31", :run}]
    end

    test "two change requests with one address: the one opened last", ctx do
      for {ref, opened_at} <- [
            {"#9", ~U[2026-11-22 09:00:00.000000Z]},
            {"#10", ~U[2026-11-21 09:00:00.000000Z]}
          ] do
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          external_ref: ref,
          url: @url <> "/one",
          opened_at: opened_at
        )
      end

      assert {:ok, %Link{}} = Links.link_by_address(ctx.scope, ctx.work_item, @url <> "/one")
      assert lines(ctx) == [{"#9", :member}]
    end

    test "a test work item", ctx do
      Repo.update_all(from(w in WorkItems.WorkItem, where: w.id == ^ctx.work_item.id),
        set: [
          test: true,
          connection_id: nil,
          adapter_id: nil,
          item_id: nil,
          external_ref: nil,
          url: nil
        ]
      )

      assert Links.link_by_address(ctx.scope, ctx.work_item, @url) == {:error, :not_found}
      assert Links.remove_link(ctx.scope, ctx.work_item, ctx.row) == {:error, :not_found}
      assert entries(ctx) == []
    end

    test "a reader who may not", ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.row)
      :ok = Edition.put_test_stub(EditionStubs.NoLinkChange)

      assert Links.link_by_address(ctx.scope, ctx.work_item, @url) == {:error, :forbidden}
      assert Links.remove_link(ctx.scope, ctx.work_item, ctx.row) == {:error, :forbidden}
      assert lines(ctx) == [{"#8", :member}]
    end

    test "a finished work item", ctx do
      close!(ctx)
      assert Links.link_by_address(ctx.scope, ctx.work_item, @url) == {:error, :not_live}
      assert Links.remove_link(ctx.scope, ctx.work_item, ctx.row) == {:error, :not_live}
      assert entries(ctx) == []
    end
  end

  describe "link_by_member/3" do
    test "a change request, one of no collection of the workspace, and one gone", ctx do
      assert {:ok, %Link{evidence: :member}} =
               Links.link_by_member(ctx.scope, ctx.work_item, ctx.row)

      assert Links.link_by_member(ctx.scope, ctx.work_item, ctx.row) ==
               {:error, :already_linked}

      elsewhere =
        seen_change_request_fixture(ctx.scope.organisation.id, adapter_id: ctx.code.adapter_id)

      assert Links.link_by_member(ctx.scope, ctx.work_item, elsewhere) == {:error, :not_held}

      Repo.delete!(ctx.row)
      assert Links.link_by_member(ctx.scope, ctx.work_item, ctx.row) == {:error, :not_held}
    end
  end

  describe "remove_link/3" do
    test "the link leaves the list, and a recompute with evidence keeps it removed", ctx do
      report!(ctx)
      assert lines(ctx) == [{"#8", :evidence}]

      assert {:ok, %Link{} = removed} =
               Links.remove_link(ctx.scope, ctx.work_item, ctx.row.public_id)

      assert %{evidence: :address, removed_at: %DateTime{}, removed_by_id: removed_by} = removed
      assert removed_by == ctx.owner_id
      assert lines(ctx) == []
      assert entries(ctx) == [%{"change_request_id" => ctx.row.public_id, "linked" => false}]

      report!(ctx)
      assert lines(ctx) == []
      assert link(ctx).removed_at == removed.removed_at
    end

    test "a link again by the address clears the removal, as a member's", ctx do
      report!(ctx)
      {:ok, %Link{id: id}} = Links.remove_link(ctx.scope, ctx.work_item, ctx.row)

      assert {:ok, %Link{id: ^id} = again} =
               Links.link_by_address(ctx.scope, ctx.work_item, @url)

      assert %{evidence: :member, removed_at: nil, removed_by_id: nil} = again
      assert again.added_by_id == ctx.owner_id
      assert lines(ctx) == [{"#8", :member}]
      assert Enum.map(entries(ctx), & &1["linked"]) == [false, true]
    end

    test "one with no link, one removed, the run's, and an unknown one", ctx do
      assert Links.remove_link(ctx.scope, ctx.work_item, ctx.row) == {:error, :not_linked}
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.row)
      {:ok, _link} = Links.remove_link(ctx.scope, ctx.work_item, ctx.row)
      assert Links.remove_link(ctx.scope, ctx.work_item, ctx.row) == {:error, :not_linked}

      opened = change_request_fixture(ctx.work_item, url: @url <> "31")
      assert Links.remove_link(ctx.scope, ctx.work_item, opened) == {:error, :not_linked}

      for id <- ["", "cr_\0", "cr_0000000000000000"] do
        assert Links.remove_link(ctx.scope, ctx.work_item, id) == {:error, :not_linked}
      end
    end

    test "a link to a change request of another work item's run: its line there stays", ctx do
      %{public_id: id} = backlog_ticket_fixture(ctx.scope)
      {:ok, other} = WorkItems.take_in(ctx.scope, id)
      %{public_id: id} = backlog_ticket_fixture(ctx.scope)
      {:ok, third} = WorkItems.take_in(ctx.scope, id)

      opened =
        change_request_fixture(other,
          adapter_id: ctx.code.adapter_id,
          collection: "R_code",
          external_ref: "#31",
          url: @url <> "31"
        )

      for work_item <- [ctx.work_item, third],
          do: {:ok, _link} = Links.link_by_member(ctx.scope, work_item, opened)

      assert {:ok, %Link{}} = Links.remove_link(ctx.scope, ctx.work_item, opened)
      assert lines(ctx) == []
      assert lines(%{work_item: other}) == [{"#31", :run}]
      assert lines(%{work_item: third}) == [{"#31", :member}]
    end

    test "a link of a collection that the workspace has no more", ctx do
      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, ctx.row)

      Repo.update_all(
        from(c in Apiary.Adapters.Collection, where: c.external_ref == "R_code"),
        set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
      )

      assert lines(ctx) == [{"#8", :member}]
      assert {:ok, %Link{}} = Links.remove_link(ctx.scope, ctx.work_item, ctx.row)
    end
  end

  test "each act tells the work item's page and the workspace", ctx do
    :ok = WorkItems.subscribe(ctx.scope)
    :ok = ChangeRequests.subscribe(ctx.scope)
    work_item = ctx.work_item.public_id
    row = ctx.row.public_id

    {:ok, _link} = Links.link_by_address(ctx.scope, ctx.work_item, @url)
    assert_receive {:work_items_changed, [^work_item]}
    assert_receive {:change_requests_changed, [^row]}

    {:ok, _link} = Links.remove_link(ctx.scope, ctx.work_item, ctx.row)
    assert_receive {:work_items_changed, [^work_item]}
    assert_receive {:change_requests_changed, [^row]}
  end

  test "linkable?/1: a change request with an address, of a collection the workspace has", ctx do
    workspace_id = ctx.work_item.workspace_id
    assert Links.linkable?(workspace_id)

    Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
      set: [collection: "R_unknown"]
    )

    refute Links.linkable?(workspace_id)

    run = [adapter_id: ctx.code.adapter_id, collection: "R_code"]
    opened = change_request_fixture(ctx.work_item, run)
    refute Links.linkable?(workspace_id)
    opened |> Ecto.Changeset.change(url: @url <> "31") |> Repo.update!()
    assert Links.linkable?(workspace_id)
  end

  test "a linked seen row in the list: its collection's title, and handed over as reported",
       ctx do
    {:ok, _link} = Links.link_by_address(ctx.scope, ctx.work_item, @url)

    assert [%{heading: "Shop", lines: [%{state: :open, url: @url}]}] =
             ChangeRequests.for_details(ctx.work_item)

    Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
      set: [handed_over_reported: true, path: "example/shop"]
    )

    assert [%{heading: "example/shop", lines: [%{state: :handed_over}]}] =
             ChangeRequests.for_details(ctx.work_item)
  end

  test "collection_nouns/1: the words of the sources of the workspace's collections", ctx do
    workspace_id = ctx.work_item.workspace_id

    Repo.update_all(from(n in Node, where: n.id == ^ctx.code.adapter_id),
      set: [collection_noun_one: "repository", collection_noun_other: "repositories"]
    )

    assert Enum.sort(Links.collection_nouns(workspace_id)) ==
             Enum.sort([nil, %{one: "repository", other: "repositories"}])
  end
end

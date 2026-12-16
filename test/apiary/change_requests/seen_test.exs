defmodule Apiary.ChangeRequests.SeenTest do
  # A change request that no run opened (`Apiary.ChangeRequests.ChangeRequest`, origin
  # `:seen`): what the table takes, what a report writes (`seen_changeset/2`), its end and
  # its reopening with no work item (`finish/3`, `reopen/1`), a work item's links to
  # change requests (`Apiary.ChangeRequests.Link`), and the reads by the collections that
  # a workspace has (`collections_of/1`, `workspaces_of/1`, `open_in_workspace_query/1`,
  # `work_items_of/2`).
  use Apiary.DataCase, async: true

  import Apiary.AccountsFixtures, only: [user_fixture: 0]
  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Nodes.Node

  @moduletag needs: :factory

  @report %{
    title: "Keep the sale price in the basket",
    change_kind: "pull-request",
    links: ["https://tickets.example.com/t/1"],
    urls: [],
    texts: ["t-1-sale-price"],
    seen_at: ~U[2026-11-21 10:00:00Z],
    url: "https://forge.example.com/acme/shop/pull/8"
  }

  defp link!(work_item, change_request, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: change_request.id,
          evidence: :recorded
        },
        attrs
      )
    )
  end

  defp refused(fun) do
    assert %Ecto.ConstraintError{constraint: constraint} =
             catch_error(Repo.transact(fn -> {:ok, fun.()} end, mode: :savepoint))

    constraint
  end

  describe "what the table takes" do
    setup do
      scope = scope_fixture()
      %{scope: scope, work_item: work_item_fixture(scope)}
    end

    test "a seen row has no work item, and a run's row has one", ctx do
      seen = seen_change_request_fixture(ctx.scope.organisation.id)
      assert {seen.origin, seen.work_item_id, seen.workspace_id} == {:seen, nil, nil}

      assert refused(fn ->
               seen_change_request_fixture(ctx.scope.organisation.id,
                 work_item_id: ctx.work_item.id,
                 workspace_id: ctx.work_item.workspace_id
               )
             end) == "change_requests_origin_work_item_check"

      assert refused(fn ->
               change_request_fixture(ctx.work_item, work_item_id: nil, workspace_id: nil)
             end) == "change_requests_origin_work_item_check"

      # Both columns are set or neither is.
      assert refused(fn -> change_request_fixture(ctx.work_item, workspace_id: nil) end) ==
               "change_requests_work_item_id_fkey"
    end

    test "a seen row has a ref, a url, a title, a kind and the time of its report", ctx do
      for field <- [:external_ref, :url, :title, :change_kind, :seen_at] do
        assert refused(fn ->
                 seen_change_request_fixture(ctx.scope.organisation.id, [{field, nil}])
               end) == "change_requests_seen_check"
      end
    end

    test "a field past its limit is refused", ctx do
      for attrs <- [
            [title: ""],
            [title: String.duplicate("a", 257)],
            [change_kind: "Pull Request"],
            [links: List.duplicate("https://tickets.example.com/t/1", 33)],
            [urls: List.duplicate("https://tickets.example.com/t/1", 33)],
            [texts: List.duplicate("t-1", 65)]
          ] do
        assert refused(fn -> seen_change_request_fixture(ctx.scope.organisation.id, attrs) end) ==
                 "change_requests_seen_fields_check"
      end
    end

    test "a link's evidence is one of four, and a pair has one link", ctx do
      seen = seen_change_request_fixture(ctx.scope.organisation.id)

      for evidence <- [:member, :recorded, :address, :key] do
        link = link!(ctx.work_item, seen, evidence: evidence)
        Repo.delete!(link)
      end

      assert %Postgrex.Error{postgres: %{constraint: "change_request_links_evidence_check"}} =
               catch_error(
                 Repo.query!(
                   """
                   INSERT INTO change_request_links (id, organisation_id, workspace_id,
                     work_item_id, change_request_id, evidence, inserted_at, updated_at)
                   VALUES (gen_random_uuid(), $1, $2, $3, $4, 'guess', now(), now())
                   """,
                   Enum.map(
                     [
                       ctx.work_item.organisation_id,
                       ctx.work_item.workspace_id,
                       ctx.work_item.id,
                       seen.id
                     ],
                     &Ecto.UUID.dump!/1
                   ),
                   mode: :savepoint
                 )
               )

      link!(ctx.work_item, seen)

      assert refused(fn -> link!(ctx.work_item, seen, evidence: :key) end) ==
               "change_request_links_work_item_id_change_request_id_index"
    end

    test "a seen row and a run's row never have one ref at one adapter and collection", ctx do
      adapter = bare_adapter_fixture()
      place = [adapter_id: adapter.id, collection: "example/shop", external_ref: "#8"]
      change_request_fixture(ctx.work_item, place)

      assert refused(fn -> seen_change_request_fixture(ctx.scope.organisation.id, place) end) ==
               "change_requests_adapter_id_collection_external_ref_index"
    end

    test "a work item is never linked to a change request of another organisation", ctx do
      elsewhere = seen_change_request_fixture(scope_fixture().organisation.id)

      assert refused(fn -> link!(ctx.work_item, elsewhere) end) ==
               "change_request_links_change_request_id_fkey"
    end

    test "a removed link stays removed once the member's account is gone", ctx do
      seen = seen_change_request_fixture(ctx.scope.organisation.id)
      member = user_fixture()
      at = ~U[2026-11-22 08:00:00.000000Z]

      link =
        link!(ctx.work_item, seen,
          evidence: :member,
          added_by_id: member.id,
          removed_at: at,
          removed_by_id: member.id
        )

      Repo.delete!(member)

      assert %Link{evidence: :member, added_by_id: nil, removed_by_id: nil, removed_at: ^at} =
               Repo.get!(Link, link.id)
    end

    test "a link goes with its change request, and with its work item", ctx do
      seen = seen_change_request_fixture(ctx.scope.organisation.id)
      other = seen_change_request_fixture(ctx.scope.organisation.id)
      link!(ctx.work_item, seen)
      kept = link!(work_item_fixture(ctx.scope), other)

      Repo.delete!(seen)
      Repo.delete!(Apiary.Stages.at_row(Repo.get!(Apiary.WorkItems.WorkItem, ctx.work_item.id)))

      assert [%Link{id: id}] = Repo.all(Link)
      assert id == kept.id
      assert Repo.get(ChangeRequest, other.id)
    end
  end

  describe "seen_changeset/2" do
    setup do
      scope = scope_fixture()
      %{scope: scope, seen: seen_change_request_fixture(scope.organisation.id)}
    end

    test "writes the report to a seen row, with its url", ctx do
      row = ctx.seen |> ChangeRequest.seen_changeset(@report) |> Repo.update!()

      assert Map.take(row, Map.keys(@report)) == @report
    end

    test "writes the report to a run's row, which keeps the url of the reply", ctx do
      run =
        change_request_fixture(work_item_fixture(ctx.scope), url: "https://forge.example.com/p/7")

      row = run |> ChangeRequest.seen_changeset(@report) |> Repo.update!()

      assert row.url == "https://forge.example.com/p/7"
      assert Map.take(row, Map.keys(@report) -- [:url]) == Map.delete(@report, :url)
    end

    test "writes the report's write path, and a report with none removes it", ctx do
      longest = String.duplicate("\u{1F41D}", 255)
      report = Map.put(@report, :write_path, longest)
      row = ctx.seen |> ChangeRequest.seen_changeset(report) |> Repo.update!()
      assert Repo.reload!(row).write_path == longest

      changeset = ChangeRequest.seen_changeset(row, %{report | write_path: longest <> "a"})
      assert Keyword.has_key?(changeset.errors, :write_path)

      row = row |> ChangeRequest.seen_changeset(%{report | write_path: nil}) |> Repo.update!()
      assert Repo.reload!(row).write_path == nil
    end

    test "writes the base, the author, the time and the text, and a report with none removes each",
         ctx do
      with_body = from c in ChangeRequest, select_merge: %{body: c.body}
      stored = fn row -> Repo.get!(with_body, row.id) end
      none = Map.from_keys([:base_ref, :author_name, :created_at, :body, :body_format], nil)

      longest = %{
        base_ref: String.duplicate("\u{1F41D}", 255),
        author_name: String.duplicate("\u{1F41D}", 100),
        created_at: ~U[2026-11-20 08:30:00Z],
        body: String.duplicate("\u{1F41D}", 65_536),
        body_format: String.duplicate("a", 40)
      }

      newer = %{
        base_ref: "main",
        author_name: "Dana Example",
        created_at: ~U[2026-11-21 08:30:00Z],
        body: "Closes #12.",
        body_format: "markdown"
      }

      # The newest replaces, and one with none removes.
      Enum.reduce([longest, newer, none], ctx.seen, fn report, row ->
        row |> ChangeRequest.seen_changeset(Map.merge(@report, report)) |> Repo.update!()
        row = stored.(row)
        assert Map.take(row, Map.keys(none)) == report
        row
      end)

      for {member, value} <- [
            base_ref: longest.base_ref <> "a",
            author_name: longest.author_name <> "a",
            body: longest.body <> "a",
            body_format: longest.body_format <> "a",
            body_format: "Markdown"
          ] do
        report = @report |> Map.merge(longest) |> Map.put(member, value)
        changeset = ChangeRequest.seen_changeset(ctx.seen, report)
        assert Keyword.keys(changeset.errors) == [member]
      end
    end

    test "a query reads the body only where it asks for it", ctx do
      report = Map.merge(@report, %{body: "Closes #12.", body_format: "text"})
      %{id: id} = ctx.seen |> ChangeRequest.seen_changeset(report) |> Repo.update!()

      assert [%ChangeRequest{id: ^id, body: nil, body_format: "text"}] = Repo.all(ChangeRequest)

      assert [%ChangeRequest{id: ^id, body: "Closes #12."}] =
               Repo.all(from c in ChangeRequest, select_merge: %{body: c.body})
    end

    test "takes empty lists, and refuses a report with a member missing or past its limit",
         ctx do
      assert ChangeRequest.seen_changeset(ctx.seen, %{@report | links: [], texts: []}).valid?

      # Each at its limit is written, the indexed addresses too.
      address = "https://forge.example.com/" <> String.duplicate("a", 2022)
      longest = %{@report | url: address, links: [address], urls: [address]}
      longest = %{longest | texts: [String.duplicate("é", 300)]}

      assert %ChangeRequest{} =
               ctx.seen |> ChangeRequest.seen_changeset(longest) |> Repo.update!()

      for {field, value} <- [
            {:title, nil},
            {:title, String.duplicate("a", 257)},
            {:change_kind, "Pull Request"},
            {:change_kind, String.duplicate("a", 65)},
            {:links, nil},
            {:urls, List.duplicate("https://tickets.example.com/t/1", 33)},
            {:texts, List.duplicate("t-1", 65)},
            {:seen_at, nil},
            {:url, nil},
            {:url, "https://forge.example.com/" <> String.duplicate("a", 2023)},
            {:links, ["https://tickets.example.com/" <> String.duplicate("a", 2021)]},
            {:urls, ["https://tickets.example.com/" <> String.duplicate("a", 2021)]},
            # 2,048 characters and more bytes: the indexes hold bytes.
            {:url, "https://forge.example.com/" <> String.duplicate("é", 2022)},
            {:links, ["https://tickets.example.com/" <> String.duplicate("é", 2020)]},
            {:urls, ["https://tickets.example.com/" <> String.duplicate("é", 2020)]},
            {:texts, [""]},
            {:texts, [String.duplicate("a", 301)]}
          ] do
        changeset = ChangeRequest.seen_changeset(ctx.seen, Map.put(@report, field, value))
        assert Keyword.has_key?(changeset.errors, field), "#{field} #{inspect(value)}"
      end
    end
  end

  describe "finish/3 and reopen/1 on a seen row" do
    test "end it and open it again, with no work item" do
      seen = seen_change_request_fixture(scope_fixture().organisation.id)
      at = ~U[2026-11-22 08:00:00.000000Z]

      assert {:ok, %ChangeRequest{state: :closed, ended_at: ^at} = closed} =
               ChangeRequests.finish(seen, :closed, at)

      assert {:ok, %ChangeRequest{state: :open, ended_at: nil} = open} =
               ChangeRequests.reopen(closed)

      assert {:ok, %ChangeRequest{state: :accepted, ended_at: ^at}} =
               ChangeRequests.finish(open, :accepted, at)
    end

    test "a row that is gone is not found" do
      seen = seen_change_request_fixture(scope_fixture().organisation.id)
      Repo.delete!(seen)

      assert ChangeRequests.finish(seen, :closed, DateTime.utc_now()) == {:error, :not_found}
      assert ChangeRequests.reopen(seen) == {:error, :not_found}
    end
  end

  describe "the collections that a workspace has" do
    # An adapter connected to the organisation, with one collection linked to the
    # workspace, and a second workspace of the organisation.
    setup do
      %{scope: scope} = sign_up_fixture()
      %{adapter: adapter} = connectable_adapter_fixture()
      {connection, _nonce} = connection_fixture(scope, adapter, :connected)
      linked = source_collection_fixture(scope, connection, %{external_ref: "R_linked"})
      elsewhere = workspace_fixture(scope.organisation)

      %{
        scope: scope,
        adapter: adapter,
        connection: connection,
        linked: linked,
        elsewhere: elsewhere,
        workspace_id: scope.workspace.id
      }
    end

    defp place(ctx, ref),
      do: %{
        organisation_id: ctx.scope.organisation.id,
        adapter_id: ctx.adapter.id,
        collection: ref
      }

    defp open_ids(workspace_id) do
      workspace_id
      |> ChangeRequests.open_in_workspace_query()
      |> Repo.all()
      |> Enum.map(& &1.id)
      |> Enum.sort()
    end

    defp seen!(ctx, ref, attrs \\ []) do
      seen_change_request_fixture(
        ctx.scope.organisation.id,
        [adapter_id: ctx.adapter.id, collection: ref] ++ attrs
      )
    end

    test "a linked collection", ctx do
      assert ChangeRequests.workspaces_of(place(ctx, "R_linked")) == [ctx.workspace_id]
      assert [%Collection{id: id}] = ChangeRequests.collections_of(ctx.workspace_id)
      assert id == ctx.linked.id
      assert ChangeRequests.collections_of(ctx.elsewhere.id) == []
    end

    test "a collection that is not linked: no workspace, no backlog, no items, or ended", ctx do
      row = from c in Collection, where: c.id == ^ctx.linked.id
      adapter = from n in Node, where: n.id == ^ctx.adapter.id

      for {query, off, on} <- [
            {row, [workspace_id: nil], [workspace_id: ctx.workspace_id]},
            {row, [backlog: false], [backlog: true]},
            {row, [items: false], [items: true]},
            {adapter, [items: false], [items: true]},
            {row, [ended_at: DateTime.utc_now(), ended_reason: :not_listed],
             [ended_at: nil, ended_reason: nil]}
          ] do
        Repo.update_all(query, set: off)
        assert ChangeRequests.workspaces_of(place(ctx, "R_linked")) == [], inspect(off)
        assert ChangeRequests.collections_of(ctx.workspace_id) == [], inspect(off)
        Repo.update_all(query, set: on)
      end

      assert ChangeRequests.workspaces_of(place(ctx, "R_linked")) == [ctx.workspace_id]
    end

    test "a collection that a workspace has a target of, with no items", ctx do
      only_target =
        source_collection_fixture(ctx.scope, ctx.connection, %{
          external_ref: "R_target",
          workspace_id: nil,
          items: false
        })

      assert ChangeRequests.workspaces_of(place(ctx, "R_target")) == []

      for workspace_id <- [ctx.workspace_id, ctx.elsewhere.id] do
        target_fixture(%{
          organisation_id: ctx.scope.organisation.id,
          workspace_id: workspace_id,
          adapter_id: ctx.adapter.id,
          collection_external_ref: "R_target"
        })
      end

      assert Enum.sort(ChangeRequests.workspaces_of(place(ctx, "R_target"))) ==
               Enum.sort([ctx.workspace_id, ctx.elsewhere.id])

      assert [%Collection{id: id}] = ChangeRequests.collections_of(ctx.elsewhere.id)
      assert id == only_target.id

      assert ChangeRequests.collections_of(ctx.workspace_id) |> Enum.map(& &1.id) |> Enum.sort() ==
               Enum.sort([ctx.linked.id, only_target.id])

      # A target of a ref that no live collection has makes no place.
      target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.workspace_id,
        adapter_id: ctx.adapter.id,
        collection_external_ref: "R_gone"
      })

      assert ChangeRequests.workspaces_of(place(ctx, "R_gone")) == []
    end

    test "a place with no adapter or no collection has no workspace", ctx do
      assert ChangeRequests.workspaces_of(%{place(ctx, "R_linked") | adapter_id: nil}) == []
      assert ChangeRequests.workspaces_of(place(ctx, nil)) == []
    end

    test "open_in_workspace_query/1: the open rows of the workspace's collections", ctx do
      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_elsewhere",
        workspace_id: ctx.elsewhere.id
      })

      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_target",
        workspace_id: nil,
        items: false
      })

      target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.workspace_id,
        adapter_id: ctx.adapter.id,
        collection_external_ref: "R_target"
      })

      seen = seen!(ctx, "R_linked")
      at_target = seen!(ctx, "R_target")
      of_elsewhere = seen!(ctx, "R_elsewhere")

      _ended =
        seen!(ctx, "R_linked", state: :closed, ended_at: ~U[2026-11-22 08:00:00.000000Z])

      run =
        change_request_fixture(work_item_fixture(ctx.scope),
          adapter_id: ctx.adapter.id,
          collection: "R_linked"
        )

      # A collection that is both linked and a target gives each row once.
      target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.workspace_id,
        adapter_id: ctx.adapter.id,
        collection_external_ref: "R_linked"
      })

      assert open_ids(ctx.workspace_id) == Enum.sort([seen.id, at_target.id, run.id])
      assert open_ids(ctx.elsewhere.id) == [of_elsewhere.id]
    end

    test "work_items_of/2: the run's work item and the links that stand, of one workspace",
         ctx do
      opener = work_item_fixture(ctx.scope)
      linked = work_item_fixture(ctx.scope)
      removed = work_item_fixture(ctx.scope)

      run = change_request_fixture(opener, adapter_id: ctx.adapter.id, collection: "R_linked")
      seen = seen!(ctx, "R_linked")
      alone = seen!(ctx, "R_linked")

      link!(linked, run, evidence: :address)
      link!(linked, seen, evidence: :key)
      link!(removed, seen, removed_at: DateTime.utc_now())

      of = ChangeRequests.work_items_of([run.id, seen.id, alone.id], ctx.workspace_id)

      assert of |> Map.keys() |> Enum.sort() == Enum.sort([run.id, seen.id])
      assert of[run.id] |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort([opener.id, linked.id])
      assert Enum.map(of[seen.id], & &1.id) == [linked.id]

      assert ChangeRequests.work_items_of([run.id, seen.id], ctx.elsewhere.id) == %{}

      # A work item whose take in was undone is in no list.
      Repo.update_all(from(w in Apiary.WorkItems.WorkItem, where: w.id == ^linked.id),
        set: [state: :undone]
      )

      assert ChangeRequests.work_items_of([run.id, seen.id], ctx.workspace_id)
             |> Map.new(fn {id, items} -> {id, Enum.map(items, & &1.id)} end) ==
               %{run.id => [opener.id]}

      assert ChangeRequests.work_items_of([], ctx.workspace_id) == %{}
    end
  end
end

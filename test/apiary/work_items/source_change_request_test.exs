defmodule Apiary.WorkItems.SourceChangeRequestTest do
  # A work item taken in from a change request, with no ticket behind it: what the database
  # holds it to, its undo and its close, who is told of its change request's change, and
  # the purge of its organisation.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{ChangeRequests, Deletion, Repo, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Feed}
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.WorkItems.{Moves, WorkItem}

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    connection = ticket_connection_fixture(scope)
    source_collection_fixture(scope, connection, %{external_ref: "R_shop"})
    row = seen!(scope.organisation, connection)

    %{
      scope: scope,
      connection: connection,
      row: row,
      work_item: source_work_item_fixture(scope, row)
    }
  end

  defp seen!(organisation, connection) do
    seen_change_request_fixture(organisation.id,
      adapter_id: connection.adapter_id,
      collection: "R_shop"
    )
  end

  defp update!(id, set, params \\ []) do
    Repo.transact(
      fn ->
        Repo.query!("UPDATE work_items SET #{set} WHERE id = $1", [Ecto.UUID.dump!(id) | params])
        {:ok, nil}
      end,
      mode: :savepoint
    )
  end

  # The database refuses what `fun` writes, by the constraint `name`.
  defp refused(name, fun) do
    assert %Postgrex.Error{postgres: %{constraint: ^name}} = catch_error(fun.())
  end

  describe "the database" do
    test "holds it to a connection, an adapter and an address, and to no ticket", ctx do
      %{id: id} = ctx.work_item

      for set <-
            ["url = NULL", "external_ref = 'acme/shop#12'", "test = true"] ++
              ["connection_id = NULL", "adapter_id = NULL"] do
        refused("work_items_test_check", fn -> update!(id, set) end)
      end

      ticket = source_item_fixture(ctx.scope, connection: ctx.connection)

      refused("work_items_test_check", fn ->
        update!(id, "item_id = $2", [Ecto.UUID.dump!(ticket.id)])
      end)
    end

    test "holds any other to no change request with its ticket", ctx do
      %{id: id} = work_item_fixture(ctx.scope)
      row = seen!(ctx.scope.organisation, ctx.connection)

      refused("work_items_test_check", fn ->
        update!(id, "source_change_request_id = $2", [Ecto.UUID.dump!(row.id)])
      end)
    end

    test "keeps one work item of a change request, whatever its state", ctx do
      for state <- [:exploring, :closed, :undone] do
        closed_at = if state == :closed, do: DateTime.utc_now()

        ctx.work_item
        |> Repo.reload!()
        |> Ecto.Changeset.change(state: state, closed_at: closed_at)
        |> Repo.update!()

        error = catch_error(source_work_item_fixture(ctx.scope, ctx.row))

        assert %{source_change_request_id: ["has already been taken"]} =
                 errors_on(error.changeset)
      end
    end

    test "refuses a change request of another organisation", ctx do
      %{scope: other} = sign_up_fixture()
      theirs = seen!(other.organisation, ctx.connection)

      error =
        catch_error(
          source_work_item_fixture(ctx.scope, %{
            theirs
            | organisation_id: ctx.scope.organisation.id
          })
        )

      assert %{source_change_request_id: ["does not exist"]} = errors_on(error.changeset)
    end
  end

  test "source_change_request_changeset/2 asks for the change request, not for a ticket" do
    required = WorkItem.source_change_request_changeset(%WorkItem{}, %{}) |> errors_on()

    assert required |> Map.keys() |> Enum.sort() ==
             [:adapter_id, :collection_title, :connection_id, :owner_id] ++
               [:source_change_request_id, :title, :url]
  end

  describe "its source, as the page reads it" do
    test "is the change request, with no ticket and no comments", ctx do
      noun = %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}

      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [change_kinds: ["pull-request"], change_nouns: noun]
      )

      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
        set: [author_name: "Riley Example", body: "The text.", body_format: "markdown"]
      )

      %{external_ref: ref, public_id: id, url: url} = ctx.row
      source = WorkItems.ticket(ctx.scope, ctx.work_item, :all)

      assert %{ticket: nil, comments: [], uninstalled: false, adapter_removed: false} = source

      assert %{
               line: %{id: ^id, ref: ^ref, url: ^url, state: :open},
               noun: %{one: "pull request"},
               author_name: "Riley Example"
             } = source.change_request

      assert WorkItems.source_text(ctx.scope, ctx.work_item) ==
               %{body: "The text.", format: "markdown"}

      assert WorkItems.ticket_names(ctx.scope, [ctx.work_item])[ctx.work_item.id].key == ref
    end

    test "has the end of its connection", ctx do
      now = DateTime.utc_now()
      id = ctx.connection.id

      Repo.update_all(from(c in Collection, where: c.connection_id == ^id),
        set: [ended_at: now, ended_reason: :connection_ended]
      )

      ctx.connection
      |> Ecto.Changeset.change(state: :ended, ended_at: now, ended_reason: :adapter_reported)
      |> Repo.update!()

      assert %{uninstalled: true, uninstalled_at: ^now, change_request: %{line: %{}}} =
               WorkItems.ticket(ctx.scope, ctx.work_item)
    end

    # Whether the work item's page and the Work items list show its change request.
    defp shown(ctx) do
      names = WorkItems.ticket_names(ctx.scope, [ctx.work_item])[ctx.work_item.id]
      [row] = WorkItems.list_work_items(ctx.scope, %{}).rows
      %{rows: found} = WorkItems.list_work_items(ctx.scope, %{search: ctx.row.external_ref})
      source = WorkItems.ticket(ctx.scope, ctx.work_item).change_request

      shown =
        [source, WorkItems.source_text(ctx.scope, ctx.work_item), names.key] ++
          [row.key, row.change_request, List.first(found)]

      case Enum.uniq(Enum.map(shown, &is_nil/1)) do
        [nil?] -> not nil?
      end
    end

    defp collection!(ctx, changes) do
      Collection
      |> Repo.get_by!(connection_id: ctx.connection.id, external_ref: "R_shop")
      |> Ecto.Changeset.change(changes)
      |> Repo.update!()
    end

    test "is not shown once another workspace has its collection, and an ended one shows it",
         ctx do
      # A ref that no number search finds.
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
        set: [external_ref: "!xyz", body: "The text."]
      )

      ctx = %{ctx | row: Repo.reload!(ctx.row)}
      assert shown(ctx)

      other = workspace_fixture(ctx.scope.organisation)
      collection!(ctx, workspace_id: other.id)
      refute shown(ctx)

      # What its integration calls it stays.
      assert %{source_noun: nil, uninstalled: false} = WorkItems.ticket(ctx.scope, ctx.work_item)

      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [
          change_kinds: ["pull-request"],
          change_nouns: %{
            "pull-request" => %{"one" => "pull request", "other" => "pull requests"}
          }
        ]
      )

      assert %{source_noun: %{one: "pull request"}} =
               WorkItems.ticket(ctx.scope, ctx.work_item)

      collection!(ctx,
        workspace_id: ctx.scope.workspace.id,
        ended_at: DateTime.utc_now(),
        ended_reason: :not_listed
      )

      assert shown(ctx)
    end

    test "is shown of a collection that its workspace has as a target alone", ctx do
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
        set: [external_ref: "!xyz", body: "The text."]
      )

      ctx = %{ctx | row: Repo.reload!(ctx.row)}
      collection!(ctx, workspace_id: nil)
      refute shown(ctx)
      target!(ctx)
      assert shown(ctx)
    end

    test "is shown of a collection of another workspace that its workspace has as a target",
         ctx do
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.row.id),
        set: [external_ref: "!xyz", body: "The text."]
      )

      ctx = %{ctx | row: Repo.reload!(ctx.row)}
      collection!(ctx, workspace_id: workspace_fixture(ctx.scope.organisation).id)
      refute shown(ctx)
      target!(ctx)
      assert shown(ctx)
    end

    defp target!(ctx) do
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        system: "code.example.com",
        path: "example/shop",
        adapter_id: ctx.connection.adapter_id,
        collection_external_ref: "R_shop"
      })
    end

    test "is nil of any other work item", ctx do
      other = work_item_fixture(ctx.scope)

      assert %{change_request: nil, ticket: %{}} = WorkItems.ticket(ctx.scope, other)

      assert WorkItems.source_text(ctx.scope, other) == nil
    end
  end

  describe "a move" do
    setup ctx do
      :ok = WorkItems.subscribe(ctx.scope)
    end

    test "an undo tells the adapter nothing, and keeps the change request", ctx do
      id = ctx.work_item.public_id

      assert {:ok, %WorkItem{state: :undone} = undone} = WorkItems.undo(ctx.scope, ctx.work_item)
      assert undone.source_change_request_id == ctx.row.id
      assert Feed.entries(Repo.get!(Node, ctx.connection.adapter_id)) == []
      assert_received {:work_items_changed, [^id]}
    end

    test "a close tells the adapter nothing, and keeps the change request", ctx do
      id = ctx.work_item.public_id

      assert {:ok, %WorkItem{state: :closed} = closed} = WorkItems.close(ctx.scope, ctx.work_item)
      assert closed.source_change_request_id == ctx.row.id
      assert Feed.entries(Repo.get!(Node, ctx.connection.adapter_id)) == []
      assert_received {:work_items_changed, [^id]}
    end

    test "tell/1 tells of it", ctx do
      id = ctx.work_item.public_id
      assert Moves.tell(ctx.work_item) == :ok
      assert_received {:work_items_changed, [^id]}
    end

    test "a change of its change request tells of it", ctx do
      id = ctx.work_item.public_id
      assert ChangeRequests.broadcast(ctx.row) == :ok
      assert_received {:work_items_changed, [^id]}
    end
  end

  describe "a purge" do
    # The change request of a run of the work item, which is its source after a fold.
    defp with_run!(ctx) do
      run =
        change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop"
        )

      ctx.work_item
      |> Ecto.Changeset.change(source_change_request_id: run.id)
      |> Repo.update!()
    end

    defp overdue!(schema, id) do
      past = DateTime.add(DateTime.utc_now(), -60, :second)
      {1, _} = Repo.update_all(from(r in schema, where: r.id == ^id), set: [purge_after: past])
    end

    defp left(schema, id),
      do: Repo.aggregate(from(r in schema, where: r.organisation_id == ^id), :count)

    for source <- [:seen, :run] do
      @tag source: source
      test "of a workspace takes the work item, whose source is a #{source} row", ctx do
        %{id: id} = organisation = ctx.scope.organisation
        workspace = workspace_fixture(organisation)
        inside = workspace_scope(ctx.scope.user, workspace)
        row = seen!(organisation, ctx.connection)
        there = source_work_item_fixture(inside, row)
        if ctx.source == :run, do: with_run!(%{ctx | work_item: there})

        {:ok, _} = Deletion.delete_workspace(ctx.scope, workspace.id, workspace.slug)
        overdue!(Workspace, workspace.id)

        assert {:ok, :purged} =
                 Deletion.purge_workspace(Scope.for_instance(organisation, workspace))

        # The other workspace's work item stays, and so do the seen change requests.
        assert left(WorkItem, id) == 1
        assert left(ChangeRequest, id) == 2

        # A run's change request, gone with its work item, is counted.
        assert %Entry{details: %{"rows" => rows}} =
                 Repo.get_by!(Entry, action: "workspace.purge", subject_id: workspace.id)

        counted = if ctx.source == :run, do: 1, else: 0
        assert %{"work_items" => 1, "change_requests" => ^counted} = rows
      end

      @tag source: source
      test "of an organisation takes the work item, whose source is a #{source} row", ctx do
        %{id: id, slug: slug} = organisation = ctx.scope.organisation
        if ctx.source == :run, do: with_run!(ctx)

        {:ok, _} = Deletion.delete_organisation(ctx.scope, slug)
        overdue!(Organisation, id)

        assert {:ok, :purged} = Deletion.purge_organisation(Scope.for_instance(organisation))
        assert {left(WorkItem, id), left(ChangeRequest, id)} == {0, 0}
      end
    end
  end
end

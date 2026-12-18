defmodule Apiary.WorkItemsTest do
  # How the work item pages name a work item's ticket (`Apiary.WorkItems.ticket_names/2`):
  # its key and the title of its collection, as the Backlog draws them, and the public id
  # of its live record, which the Backlog opens it by, from the record of
  # the work item's organisation, adapter and ref in a collection of its workspace, the
  # live one first, else the one that ended last; one query for a list; nothing for
  # another workspace or a person who may not read the workspace's work items; the ref
  # never.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Edition, EditionStubs, Repo, WorkItems}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  # Opaque, as a source's ref is: never in what the pages are given.
  @ref "123456#42"

  setup do
    %{scope: scope} = sign_up_fixture()
    connection = ticket_connection_fixture(scope)
    collection = source_collection_fixture(scope, connection, %{title: "acme/shop"})
    %{scope: scope, connection: connection, collection: collection}
  end

  # A record of the ticket `ref` in `collection`, with `attrs`.
  defp ticket(ctx, collection, attrs) do
    source_item_fixture(
      ctx.scope,
      Map.merge(%{collection: collection, external_ref: @ref}, attrs)
    )
  end

  defp work_item(ctx, item, ref \\ @ref) do
    work_item_fixture(ctx.scope, %{
      connection_id: ctx.connection.id,
      item_id: item.id,
      external_ref: ref,
      collection_title: "acme/shop as taken in"
    })
  end

  defp end_collection(collection, at) do
    collection
    |> Ecto.Changeset.change(ended_at: at, ended_reason: :disconnected)
    |> Repo.update!()
  end

  defp disconnect(item, at),
    do: item |> Ecto.Changeset.change(disconnected_at: at) |> Repo.update!()

  # How many queries `fun` makes, by this process.
  defp queries(fun) do
    handler = "work-item-names-#{System.unique_integer()}"
    parent = self()

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, _meta, _config ->
        if self() == parent, do: send(parent, :query)
      end,
      nil
    )

    try do
      result = fun.()
      {result, count_queries(0)}
    after
      :telemetry.detach(handler)
    end
  end

  defp count_queries(n) do
    receive do
      :query -> count_queries(n + 1)
    after
      0 -> n
    end
  end

  describe "ticket_names/2" do
    test "the key and the collection's title, never the ref", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)

      names = WorkItems.ticket_names(ctx.scope, [w])

      assert names == %{
               w.id => %{key: "#1204", collection_title: "acme/shop", ticket_id: item.public_id}
             }

      refute inspect(names) =~ "123456"
    end

    test "no key: none, and never the ref in its place", ctx do
      item = ticket(ctx, ctx.collection, %{key: nil})
      w = work_item(ctx, item)

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: nil, collection_title: "acme/shop", ticket_id: item.public_id}}
    end

    test "the live record of the ref first, else the one that ended last", ctx do
      now = DateTime.utc_now()
      older = source_collection_fixture(ctx.scope, ctx.connection, %{title: "acme/older"})
      earlier = ticket(ctx, older, %{key: "#1"})
      w = work_item(ctx, earlier)
      end_collection(older, DateTime.add(now, -3600))

      later = source_collection_fixture(ctx.scope, ctx.connection, %{title: "acme/later"})
      ticket(ctx, later, %{key: "#2"})
      end_collection(later, DateTime.add(now, -60))

      # No record is live: the one that ended last, which the Backlog does not open.
      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: "#2", collection_title: "acme/later", ticket_id: nil}}

      # A live record, whenever it was made.
      live = ticket(ctx, ctx.collection, %{key: "#3"})

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: "#3", collection_title: "acme/shop", ticket_id: live.public_id}}

      # A disconnected record has ended too, at the time it was disconnected.
      disconnect(live, DateTime.add(now, -30))

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: "#3", collection_title: "acme/shop", ticket_id: nil}}

      disconnect(live, DateTime.add(now, -7200))

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: "#2", collection_title: "acme/later", ticket_id: nil}}
    end

    test "only a record of the work item's workspace, adapter and ref", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)

      # The same ref in a collection of another workspace, and of another adapter.
      second = workspace_fixture(ctx.scope.organisation, "Second")

      elsewhere =
        source_collection_fixture(ctx.scope, ctx.connection, %{
          title: "acme/elsewhere",
          workspace_id: second.id
        })

      ticket(ctx, elsewhere, %{key: "#9"})
      other_connection = ticket_connection_fixture(ctx.scope)
      ticket(ctx, source_collection_fixture(ctx.scope, other_connection), %{key: "#8"})

      # Another ref, in the work item's collection.
      ticket(ctx, ctx.collection, %{external_ref: "123456#43", key: "#7"})

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{
                 w.id => %{
                   key: "#1204",
                   collection_title: "acme/shop",
                   ticket_id: item.public_id
                 }
               }

      # Its only record moves to the other workspace: no key, and the collection's title
      # as it was taken in.
      ctx.collection
      |> Ecto.Changeset.change(workspace_id: second.id)
      |> Repo.update!()

      assert WorkItems.ticket_names(ctx.scope, [w]) ==
               %{w.id => %{key: nil, collection_title: "acme/shop as taken in", ticket_id: nil}}
    end

    test "one query for a list, whatever its length", ctx do
      work_items =
        for n <- 1..5 do
          ref = "123456##{n}"
          item = ticket(ctx, ctx.collection, %{external_ref: ref, key: "##{n}"})
          work_item(ctx, item, ref)
        end

      {one, one_count} =
        queries(fn -> WorkItems.ticket_names(ctx.scope, Enum.take(work_items, 1)) end)

      {all, all_count} = queries(fn -> WorkItems.ticket_names(ctx.scope, work_items) end)

      assert {one_count, all_count} == {1, 1}
      assert map_size(one) == 1
      assert Enum.map(work_items, &all[&1.id].key) == ["#1", "#2", "#3", "#4", "#5"]
      assert {%{}, 0} == queries(fn -> WorkItems.ticket_names(ctx.scope, []) end)
    end

    test "nothing for another workspace's work item, or for a person who may not read them",
         ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)

      second = workspace_fixture(ctx.scope.organisation, "Second")
      there = workspace_scope(ctx.scope.user, second)
      assert WorkItems.ticket_names(there, [w]) == %{}

      %{scope: other} = sign_up_fixture()
      foreign = %{other | organisation: ctx.scope.organisation, workspace: ctx.scope.workspace}

      :ok = Edition.put_test_stub(EditionStubs.HidesNamed)
      :ok = EditionStubs.HidesNamed.put([:factory])
      hidden = Apiary.Access.reload(ctx.scope)

      for scope <- [foreign, hidden, other, %{ctx.scope | workspace: nil}] do
        assert WorkItems.ticket_names(scope, [w]) == %{}
      end
    end
  end

  describe "backlog_off/2" do
    defp put(record, fields), do: record |> Ecto.Changeset.change(fields) |> Repo.update!()

    test "while its ticket's collection is assigned and not linked: its switch off, or no items",
         ctx do
      w = work_item(ctx, ticket(ctx, ctx.collection, %{}))
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new()

      collection = put(ctx.collection, backlog: false)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new([w.id])

      collection = put(collection, backlog: true, items: false)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new([w.id])

      put(collection, items: true)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new()

      adapter = Repo.get!(Apiary.Nodes.Node, ctx.connection.adapter_id)
      put(adapter, items: false)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new([w.id])
    end

    test "not while its ticket has no live record in a collection of the workspace", ctx do
      item = ticket(ctx, ctx.collection, %{})
      w = work_item(ctx, item)
      collection = put(ctx.collection, items: false)

      item = disconnect(item, DateTime.utc_now())
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new()

      put(item, disconnected_at: nil)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new([w.id])

      other = workspace_fixture(ctx.scope.organisation, "Second")
      collection = put(collection, workspace_id: other.id)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new()

      collection = put(collection, workspace_id: ctx.scope.workspace.id)
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new([w.id])
      end_collection(collection, DateTime.utc_now())
      assert WorkItems.backlog_off(ctx.scope, [w]) == MapSet.new()
    end

    test "nothing for another workspace, or a person who may not read its work items", ctx do
      w = work_item(ctx, ticket(ctx, ctx.collection, %{}))
      put(ctx.collection, backlog: false)

      %{scope: stranger} = sign_up_fixture()
      assert WorkItems.backlog_off(stranger, [w]) == MapSet.new()

      other = workspace_fixture(ctx.scope.organisation, "Second")
      assert WorkItems.backlog_off(workspace_scope(ctx.scope.user, other), [w]) == MapSet.new()
      assert WorkItems.backlog_off(ctx.scope, []) == MapSet.new()
    end
  end

  describe "ticket/3" do
    defp comment!(item, n, at, deleted_at \\ nil) do
      Repo.insert!(%Apiary.Sources.Comment{
        organisation_id: item.organisation_id,
        item_id: item.id,
        external_ref: "c#{n}",
        url: "https://forge.example.com/acme/shop/issues/12#c#{n}",
        author_name: "Author #{n}",
        author_kind: :person,
        body: "Comment #{n}",
        body_format: "markdown",
        source_created_at: at,
        source_updated_at: at,
        deleted_at: deleted_at
      })
    end

    test "the record, its latest comments, and the integration's name", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204", labels: ["bug", "checkout"]})
      w = work_item(ctx, item)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      comments =
        for n <- 1..5, do: comment!(item, n, DateTime.add(now, n - 10, :minute))

      comment!(item, 6, now, DateTime.utc_now())

      seen = WorkItems.ticket(ctx.scope, w)
      adapter = Repo.get!(Apiary.Nodes.Node, w.adapter_id)

      assert seen.integration == adapter.name
      assert seen.adapter_removed == false
      assert seen.uninstalled == false
      assert seen.uninstalled_at == nil
      assert seen.item_noun == nil
      # No process version delivers a kind its adapter applies: the default word.
      assert seen.change_noun == nil

      assert seen.ticket == %{
               filer: %{name: "Avery Example"},
               filed_at: item.source_created_at,
               updated_at: item.source_updated_at,
               labels: ["bug", "checkout"],
               body: item.body,
               format: "markdown",
               comment_count: 5,
               received_at: item.updated_at
             }

      assert Enum.map(seen.comments, & &1.body) == ["Comment 3", "Comment 4", "Comment 5"]
      assert hd(seen.comments).public_id == Enum.at(comments, 2).id

      all = WorkItems.ticket(ctx.scope, w, :all)
      assert Enum.map(all.comments, & &1.author) == Enum.map(1..5, &"Author #{&1}")
      refute inspect(all) =~ "123456"
    end

    test "each comment's post: a member's comment in each state, nil for a source's", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)
      at = DateTime.utc_now() |> DateTime.truncate(:second)
      source = comment!(item, 1, DateTime.add(at, -10, :minute))

      members =
        for {{state, failure}, n} <-
              Enum.with_index(
                [posting: nil, posted: nil, not_posted: :unreachable, kept: nil],
                2
              ) do
          {ref, url} =
            if state == :posted,
              do: {"c#{n}", "https://forge.example.com/acme/shop/issues/12#c#{n}"},
              else: {nil, nil}

          Repo.insert!(%Apiary.Sources.Comment{
            organisation_id: item.organisation_id,
            item_id: item.id,
            external_ref: ref,
            url: url,
            author_name: "Member #{n}",
            author_kind: :person,
            author_id: ctx.scope.user.id,
            comment_id: "sc_000000000000000#{n}",
            post_state: state,
            post_failure: failure,
            body: "Comment #{n}",
            body_format: "markdown",
            source_created_at: DateTime.add(at, n - 10, :minute),
            source_updated_at: DateTime.add(at, n - 10, :minute)
          })
        end

      seen = WorkItems.ticket(ctx.scope, w, :all).comments
      fields = [:comment_id, :post_state, :post_failure, :author_id, :url]
      assert Enum.map(seen, & &1.public_id) == Enum.map([source | members], & &1.id)

      assert Map.take(hd(seen), fields) == %{
               comment_id: nil,
               post_state: nil,
               post_failure: nil,
               author_id: nil,
               url: source.url
             }

      assert Enum.map(tl(seen), &Map.take(&1, fields)) ==
               Enum.map(members, &Map.take(&1, fields))

      assert Enum.map(tl(seen), &{&1.post_state, &1.post_failure, &1.author_id}) == [
               {:posting, nil, ctx.scope.user.id},
               {:posted, nil, ctx.scope.user.id},
               {:not_posted, :unreachable, ctx.scope.user.id},
               {:kept, nil, ctx.scope.user.id}
             ]

      assert Enum.map(tl(seen), & &1.url) ==
               [nil, "https://forge.example.com/acme/shop/issues/12#c3", nil, nil]
    end

    test "after the integration's uninstall, and once the adapter is removed", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)
      now = DateTime.utc_now()

      ctx.connection
      |> Ecto.Changeset.change(state: :ended, ended_at: now, ended_reason: :adapter_reported)
      |> Repo.update!()

      assert %{uninstalled: true, uninstalled_at: ^now, ticket: %{}} =
               WorkItems.ticket(ctx.scope, w)

      Apiary.Nodes.Node
      |> Repo.get!(w.adapter_id)
      |> Ecto.Changeset.change(deleted_at: now)
      |> Repo.update!()

      assert %{adapter_removed: true} = WorkItems.ticket(ctx.scope, w)
    end

    test "the integration's word for the change request of the types the template delivers",
         ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)
      pull = %{"one" => "pull request", "other" => "pull requests"}

      {1, _rows} =
        Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^w.adapter_id),
          set: [change_kinds: ["pull-request"], change_nouns: %{"pull-request" => pull}]
        )

      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "after_gate"}
      }

      template = %{"artifact_types" => [delivered]}
      word = %{one: "pull request", other: "pull requests"}

      assert WorkItems.ticket(ctx.scope, w, :latest, template).change_noun == word

      # No template, or one that delivers no kind the adapter applies: the default word.
      assert WorkItems.ticket(ctx.scope, w).change_noun == nil
      assert WorkItems.ticket(ctx.scope, w, :latest, %{"artifact_types" => []}).change_noun == nil

      # A work item with no target sends its changes nowhere.
      {1, _rows} =
        Repo.update_all(from(x in WorkItem, where: x.id == ^w.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      assert WorkItems.ticket(ctx.scope, w, :latest, template).change_noun == nil

      {1, _rows} =
        Repo.update_all(from(x in WorkItem, where: x.id == ^w.id),
          set: [
            target_collection_external_ref: w.target_collection_external_ref,
            target_system: w.target_system,
            target_path: w.target_path
          ]
        )

      assert WorkItems.ticket(ctx.scope, w, :latest, template).change_noun == word

      # A removed adapter takes no change.
      Apiary.Nodes.Node
      |> Repo.get!(w.adapter_id)
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now())
      |> Repo.update!()

      assert %{adapter_removed: true, change_noun: nil} =
               WorkItems.ticket(ctx.scope, w, :latest, template)
    end

    test "the word of the target's integration, where the target is of another adapter",
         ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)
      other = destination_fixture(ctx.scope, path: "acme/blog")
      assert other.adapter_id != w.adapter_id
      pull = %{"one" => "pull request", "other" => "pull requests"}
      word = %{one: "pull request", other: "pull requests"}

      {1, _rows} =
        Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^other.adapter_id),
          set: [change_kinds: ["pull-request"], change_nouns: %{"pull-request" => pull}]
        )

      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "after_gate"}
      }

      template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
      version = Apiary.Processes.current(ctx.scope.workspace)

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^version.id),
          set: [template: template]
        )

      # The ticket's integration has no word for it.
      assert WorkItems.ticket(ctx.scope, w, :latest, template).change_noun == nil
      assert WorkItems.change_nouns(ctx.scope.organisation.id, [w.id]) == %{}

      # A confirmation sets the work item's first target to `other`.
      {:ok, _w} =
        Apiary.WorkItems.WorkItemTarget.set(Repo.get!(WorkItem, w.id), [{other, "The blog."}])

      assert %{integration: integration, change_noun: ^word} =
               WorkItems.ticket(ctx.scope, w, :latest, template)

      assert integration == Apiary.Adapters.title(Repo.get!(Apiary.Nodes.Node, w.adapter_id))
      assert WorkItems.change_nouns(ctx.scope.organisation.id, [w.id]) == %{w.id => word}
    end

    test "change_nouns/2: each work item's word, with one read of each version's harness record",
         ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)
      other_item = ticket(ctx, ctx.collection, %{key: "#1205", external_ref: "123456#43"})
      second = work_item(ctx, other_item, "123456#43")
      organisation_id = ctx.scope.organisation.id
      pull = %{"one" => "pull request", "other" => "pull requests"}
      word = %{one: "pull request", other: "pull requests"}

      {1, _rows} =
        Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^w.adapter_id),
          set: [change_kinds: ["pull-request"], change_nouns: %{"pull-request" => pull}]
        )

      # No version delivers a kind the adapter applies: no word, so "change request".
      version = Apiary.Processes.current(ctx.scope.workspace)
      assert WorkItems.change_nouns(organisation_id, [w.id]) == %{}
      assert WorkItems.change_nouns(organisation_id, []) == %{}

      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "after_gate"}
      }

      template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}

      {1, _rows} =
        Repo.update_all(from(v in Apiary.Processes.Version, where: v.id == ^version.id),
          set: [template: template]
        )

      # Each work item reads its workspace's current version.
      assert WorkItems.change_nouns(organisation_id, [w.id]) == %{w.id => word}

      assert WorkItems.change_nouns(organisation_id, [w.id, second.id]) ==
               %{w.id => word, second.id => word}

      # Two work items of one version read as many times as one.
      {_both, read_for_two} =
        queries(fn -> WorkItems.change_nouns(organisation_id, [w.id, second.id]) end)

      {_one, read_for_one} = queries(fn -> WorkItems.change_nouns(organisation_id, [w.id]) end)
      assert read_for_two == read_for_one

      # Another organisation's work items are not read.
      %{scope: other} = sign_up_fixture()
      assert WorkItems.change_nouns(other.organisation.id, [w.id]) == %{}

      # A work item with no target and a removed adapter have no word.
      {1, _rows} =
        Repo.update_all(from(x in WorkItem, where: x.id == ^w.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      assert WorkItems.change_nouns(organisation_id, [w.id, second.id]) == %{second.id => word}

      Apiary.Nodes.Node
      |> Repo.get!(w.adapter_id)
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now())
      |> Repo.update!()

      assert WorkItems.change_nouns(organisation_id, [second.id]) == %{}
    end

    test "no record: no ticket and no comments", ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)

      Repo.update_all(Ecto.Query.from(w in Apiary.WorkItems.WorkItem, where: w.id == ^w.id),
        set: [external_ref: "other"]
      )

      assert %{ticket: nil, comments: [], uninstalled: false} = WorkItems.ticket(ctx.scope, w)
    end

    test "nothing for another workspace, or for a person who may not read its work items",
         ctx do
      item = ticket(ctx, ctx.collection, %{key: "#1204"})
      w = work_item(ctx, item)

      second = workspace_fixture(ctx.scope.organisation, "Second")
      assert WorkItems.ticket(workspace_scope(ctx.scope.user, second), w) == nil

      %{scope: other} = sign_up_fixture()
      foreign = %{other | organisation: ctx.scope.organisation, workspace: ctx.scope.workspace}

      for scope <- [foreign, other, %{ctx.scope | workspace: nil}] do
        assert WorkItems.ticket(scope, w) == nil
      end
    end
  end
end

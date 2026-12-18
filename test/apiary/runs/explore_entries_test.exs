defmodule Apiary.Runs.ExploreEntriesTest do
  # The read entries of an Explore run (`Apiary.Runs.RunCredentials.form_destinations/1`):
  # one for each connection of the workspace's destinations, in place of the target's
  # `work-1`, its apply items filled for every destination as the integration contract
  # fills them for a run with no target (`explore_apply/2`), a covered path dropped.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, RunCredential, RunCredentials, Target}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @apply [
    %{
      "hosts" => ["git.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    },
    %{
      "hosts" => ["api.git.example.com"],
      "scheme" => "bearer",
      "paths" => ["/repos/{target.path}", "/user"]
    }
  ]

  defp set!(schema, id, fields),
    do: {1, _rows} = Repo.update_all(from(r in schema, where: r.id == ^id), set: fields)

  # A destination of the scope's workspace at `path` through `connection`, whose adapter
  # declares `apply`.
  defp destination!(scope, connection, path, apply \\ @apply) do
    target = destination_fixture(scope, connection: connection, path: path)
    set!(Node, target.adapter_id, source_apply: apply)
    Repo.get_by!(Collection, target_collection_external_ref: target.collection_external_ref)
  end

  defp resource(collection),
    do: %{
      "collection_id" => collection.id,
      "external_ref" => collection.external_ref,
      "path" => collection.target_path
    }

  defp formed(scope),
    do:
      RunCredentials.form_destinations(%DispatchRun{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id
      })

  describe "form_destinations/1" do
    setup do
      %{scope: scope} = sign_up_fixture()
      %{scope: scope, connection: ticket_connection_fixture(scope)}
    end

    test "is one read entry over every destination of the connection, by path", ctx do
      shop = destination!(ctx.scope, ctx.connection, "acme/shop")
      api = destination!(ctx.scope, ctx.connection, "acme/api")

      assert [%RunCredential{} = entry] = formed(ctx.scope)
      assert %RunCredential{name: "work-1", purpose: :work, access: :read} = entry
      assert entry.connection_id == ctx.connection.id
      assert entry.adapter_id == ctx.connection.adapter_id
      assert entry.resources == [resource(api), resource(shop)]

      assert entry.apply == [
               %{
                 "hosts" => ["git.example.com"],
                 "scheme" => "basic",
                 "username" => "token-user",
                 "paths" => ["/acme/api.git/*", "/acme/shop.git/*", "/acme/api/*", "/acme/shop/*"]
               },
               %{
                 "hosts" => ["api.git.example.com"],
                 "scheme" => "bearer",
                 "paths" => ["/repos/acme/api", "/repos/acme/shop", "/user"]
               }
             ]
    end

    test "has an entry for each connection, and none for another workspace, an ended destination or a connection not connected",
         ctx do
      first = destination!(ctx.scope, ctx.connection, "acme/shop")
      second_connection = ticket_connection_fixture(ctx.scope)
      second = destination!(ctx.scope, second_connection, "beta/app")

      ended = destination!(ctx.scope, ctx.connection, "acme/gone")
      set!(Collection, ended.id, ended_at: DateTime.utc_now(), ended_reason: :not_listed)

      ended_connection = ticket_connection_fixture(ctx.scope)
      destination!(ctx.scope, ended_connection, "gamma/app")

      set!(Connection, ended_connection.id,
        state: :ended,
        ended_at: DateTime.utc_now(),
        ended_reason: :adapter_reported
      )

      %{scope: other} = sign_up_fixture()
      destination!(other, ticket_connection_fixture(other), "delta/app")

      assert [one, two] = formed(ctx.scope)

      assert {one.name, one.connection_id, one.resources} ==
               {"work-1", ctx.connection.id, [resource(first)]}

      assert {two.name, two.connection_id, two.resources} ==
               {"work-2", second_connection.id, [resource(second)]}
    end

    test "ends the run where a destination's path the templates refuse", ctx do
      destination!(ctx.scope, ctx.connection, "acme/shop")
      refused = destination!(ctx.scope, ctx.connection, "acme/blog")
      set!(Collection, refused.id, target_path: "acme/./blog")

      assert formed(ctx.scope) == {:end, :target_access_gone}
    end

    test "fills no template with a destination with no address, and lists it", ctx do
      queue = destination_fixture(ctx.scope, connection: ctx.connection, system: :no_address)
      set!(Node, queue.adapter_id, source_apply: @apply)
      shop = destination!(ctx.scope, ctx.connection, "acme/shop")

      assert [%RunCredential{resources: [first, second], apply: [git, api]}] = formed(ctx.scope)
      assert first == resource(shop)
      assert %{"path" => nil} = second
      assert git["paths"] == ["/acme/shop.git/*", "/acme/shop/*"]
      assert api["paths"] == ["/repos/acme/shop", "/user"]
    end

    test "is none for a connection whose entry would need more than 16 apply items", ctx do
      templates = for n <- 1..32, do: "/{target.path}/part-#{n}"
      apply = [%{"hosts" => ["git.example.com"], "scheme" => "bearer", "paths" => templates}]

      for n <- 1..16, do: destination!(ctx.scope, ctx.connection, "acme/p#{n}", apply)
      assert [%RunCredential{apply: items}] = formed(ctx.scope)
      assert length(items) == 16

      destination!(ctx.scope, ctx.connection, "acme/p17", apply)
      assert formed(ctx.scope) == []
    end

    test "is none for a workspace with no destination", ctx do
      assert formed(ctx.scope) == []
    end
  end

  describe "explore_apply/2" do
    @a "code.example.com"
    @b "other.example.com"

    defp bearer(hosts \\ [@a], templates),
      do: %{"hosts" => hosts, "scheme" => "bearer", "paths" => templates}

    defp reads(methods, templates),
      do: Map.put(bearer(templates), "methods", methods)

    test "drops a path under a path with a star, in any order of the destinations" do
      item = bearer(["/{target.path}/*"])

      assert RunCredentials.explore_apply([item], ["group", "group/sub/repo"]) ==
               [bearer(["/group/*"])]

      assert RunCredentials.explore_apply([item], ["group/sub/repo", "group"]) ==
               [bearer(["/group/*"])]
    end

    test "keeps a longer path where the shorter one has no star" do
      assert RunCredentials.explore_apply([bearer(["/{target.path}"])], ["group", "group/sub"]) ==
               [bearer(["/group", "/group/sub"])]
    end

    test "keeps the first of two equal paths, of one item or of two" do
      assert RunCredentials.explore_apply(
               [bearer(["/projects/{target.path}", "/projects/acme"])],
               ["acme"]
             ) == [bearer(["/projects/acme"])]

      assert RunCredentials.explore_apply([bearer(["/user"]), bearer(["/user"])], ["a", "b"]) ==
               [bearer(["/user"])]
    end

    test "drops an item whose paths another item of its group covers" do
      assert RunCredentials.explore_apply(
               [bearer(["/{target.path}/*"]), bearer(["/{target.path}/issues"])],
               ["group"]
             ) == [bearer(["/group/*"])]
    end

    test "drops a covered path that would fall in a second item before it splits the paths" do
      paths = for n <- 1..40, do: "example/project-#{String.pad_leading("#{n}", 2, "0")}"
      paths = paths |> List.replace_at(31, "group") |> List.replace_at(39, "group/sub/repo")
      kept = for path <- paths, path != "group/sub/repo", do: "/#{path}/*"

      assert RunCredentials.explore_apply([bearer(["/{target.path}/*"])], paths) ==
               [bearer(Enum.take(kept, 32)), bearer(Enum.drop(kept, 32))]
    end

    test "drops a path covered on every host of its item, and keeps one covered on one host only" do
      assert RunCredentials.explore_apply(
               [
                 bearer([@a, @b], ["/{target.path}/issues"]),
                 bearer([@a, @b], ["/{target.path}/*"])
               ],
               ["group"]
             ) == [bearer([@a, @b], ["/group/*"])]

      assert RunCredentials.explore_apply(
               [bearer([@a, @b], ["/{target.path}/issues"]), bearer(["/{target.path}/*"])],
               ["group"]
             ) == [bearer([@a, @b], ["/group/issues"]), bearer(["/group/*"])]
    end

    test "groups items by methods in any order, and keeps a covered path of other methods" do
      assert RunCredentials.explore_apply(
               [reads(["GET", "HEAD"], ["/user"]), reads(["HEAD", "GET"], ["/user"])],
               ["a"]
             ) == [reads(["GET", "HEAD"], ["/user"])]

      assert RunCredentials.explore_apply(
               [reads(["GET"], ["/{target.path}/*"]), reads(["POST"], ["/{target.path}/issues"])],
               ["group"]
             ) == [reads(["GET"], ["/group/*"]), reads(["POST"], ["/group/issues"])]

      assert RunCredentials.explore_apply([reads(["GET"], ["/user"]), bearer(["/user"])], ["a"]) ==
               [reads(["GET"], ["/user"]), bearer(["/user"])]
    end

    test "keeps an equal path of another host, of another scheme, and an item with no paths" do
      header = %{
        "hosts" => [@a],
        "scheme" => "header",
        "header" => "X-Api-Key",
        "paths" => ["/b/{target.path}"]
      }

      every = %{"hosts" => [@b], "scheme" => "bearer"}

      assert RunCredentials.explore_apply(
               [bearer(["/a/{target.path}"]), header, bearer([@b], ["/a/{target.path}"]), every],
               ["x"]
             ) == [
               bearer(["/a/x"]),
               %{header | "paths" => ["/b/x"]},
               bearer([@b], ["/a/x"]),
               every
             ]
    end

    test "leaves no item that overlaps another" do
      result =
        RunCredentials.explore_apply(
          [bearer(["/{target.path}/*"]), bearer(["/{target.path}/issues", "/user"])],
          ["group", "group/sub", "other"]
        )

      assert result == [bearer(["/group/*", "/other/*"]), bearer(["/user"])]
      refute RunCredentials.overlap?([result])
    end
  end

  describe "covers?/2" do
    test "is an equal path, or a path under one that ends with a star" do
      assert RunCredentials.covers?("/a", "/a")
      assert RunCredentials.covers?("/a/*", "/a/b")
      assert RunCredentials.covers?("/a/*", "/a/b/*")
      assert RunCredentials.covers?("/a*", "/ab")
      refute RunCredentials.covers?("/a", "/a/b")
      refute RunCredentials.covers?("/a/*", "/a")
      refute RunCredentials.covers?("/a/b", "/a/*")
      refute RunCredentials.covers?("/a/b*", "/a/*")
    end
  end

  describe "an Explore run's claim" do
    setup do
      %{scope: scope} = sign_up_fixture()
      Map.put(handover_place_fixture(scope, allow_secrets: true), :scope, scope)
    end

    test "records a read entry over every destination of the workspace, none of another, and no target's work-1",
         ctx do
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)
      target_candidate!(work_item)

      ticket =
        Repo.one!(
          from c in Collection,
            where: c.target_collection_external_ref == ^work_item.target_collection_external_ref
        )

      connection = Repo.get!(Connection, work_item.connection_id)
      other = destination!(ctx.scope, connection, "acme/api")

      %{scope: elsewhere} = sign_up_fixture()
      destination!(elsewhere, ticket_connection_fixture(elsewhere), "acme/other")

      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      assert Apiary.Stages.explore_run?(queued)
      assert {:ok, %{registered: %Run{} = run}} = walked_claim(ctx.key, Dispatches.now())

      assert [entry] = Repo.all(from c in RunCredential, where: c.run_id == ^run.id)
      assert %RunCredential{name: "work-1", access: :read, purpose: :work} = entry
      assert entry.resources == [resource(other), resource(ticket)]
      assert RunCredentials.push(run) == nil
    end

    test "of a work item with no target, as a take in leaves it, records the entry too", ctx do
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)
      connection = Repo.get!(Connection, work_item.connection_id)
      blog = destination!(ctx.scope, connection, "acme/blog")

      set!(WorkItem, work_item.id,
        target_collection_external_ref: nil,
        target_system: nil,
        target_path: nil
      )

      {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(Repo.reload!(work_item), 1) end)
      assert {:ok, %{registered: %Run{} = run}} = walked_claim(ctx.key, Dispatches.now())

      assert [entry] = Repo.all(from c in RunCredential, where: c.run_id == ^run.id)
      assert %RunCredential{name: "work-1", access: :read} = entry
      assert entry.resources == [resource(blog)]
      assert RunCredentials.push(run) == nil
    end

    test "of a work item with no target ends for a destination path the templates refuse, and says which",
         ctx do
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)
      connection = Repo.get!(Connection, work_item.connection_id)
      blog = destination!(ctx.scope, connection, "acme/blog")
      set!(Collection, blog.id, target_path: "acme/./blog")

      set!(WorkItem, work_item.id,
        target_collection_external_ref: nil,
        target_system: nil,
        target_path: nil
      )

      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(Repo.reload!(work_item), 1) end)
      assert {:ok, :none} = walked_claim(ctx.key, Dispatches.now())

      ended = Repo.reload!(queued)
      assert %DispatchRun{state: :ended, end_cause: :target_access_gone} = ended
      ws = ctx.scope.workspace.name

      assert Apiary.Stages.StopCause.text(ended, Repo.reload!(work_item)) ==
               "The stage did not start, because target acme/./blog has a . segment in its path, which Qory Apiary does not put in an access rule.\n" <>
                 "Whoever manages acme/./blog where it is kept renames it without a . segment, or owners and admins of #{ws} remove it on the set-up step Destinations."

      assert Apiary.Stages.StopCause.set_up_step(ended) == :destinations
    end

    test "lets the run's proposal name a destination its claim listed, and no other", ctx do
      work_item = work_item_fixture(ctx.scope)
      set!(Node, work_item.adapter_id, source_apply: @apply)
      connection = Repo.get!(Connection, work_item.connection_id)
      blog = destination!(ctx.scope, connection, "acme/blog")
      listed = Repo.one!(from t in Target, where: t.collection_external_ref == ^blog.external_ref)

      {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
      assert {:ok, %{registered: %Run{}}} = walked_claim(ctx.key, Dispatches.now())

      push = fn id ->
        Apiary.Artifacts.push({:run, Repo.reload!(queued)}, Repo.reload!(work_item), "proposal", [
          %{filename: "proposal.md", content_type: "text/markdown", binary: "# Blog"},
          %{
            filename: "targets.json",
            content_type: "application/json",
            binary: Jason.encode!(%{"targets" => [%{"id" => id, "why" => "The blog."}]})
          }
        ])
      end

      assert {:error, {:invalid, {:schema, 1, _detail}}} = push.("tg_0123456789abcdef")
      assert {:ok, _version} = push.(listed.public_id)
    end
  end
end

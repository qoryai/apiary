defmodule Apiary.Adapters.CollectionsDestinationsTest do
  # The rules of a workspace's destinations, the collections linked to it: at most 250,
  # and each with a clean path. An assign and a choice in set-up's chooser keep both, and
  # a refused save changes nothing.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections, Grant, GrantRule}
  alias Apiary.Nodes.Node

  @moduletag needs: :factory

  @started ~U[2026-10-15 11:00:00Z]

  setup do
    %{scope: scope} = sign_up_fixture()
    connectable = connectable_adapter_fixture(%{name: unique_adapter_name("Acme tracker")})
    {connection, _nonce} = connection_fixture(scope, connectable.adapter, :connected)

    {1, _} =
      Repo.update_all(from(n in Node, where: n.id == ^connectable.adapter.id),
        set: [targets: true]
      )

    %{
      scope: scope,
      workspace: scope.workspace,
      adapter: connectable.adapter,
      key_scope: key_scope(connectable.access_key),
      connection: connection
    }
  end

  defp key_scope(key) do
    {:ok, verified} = AccessKeys.fetch_for_verification(key.key_id)
    Scope.for_access_key(verified)
  end

  # One part of a listing of `collections`, `{ref, path}` each, at one address, or with
  # no address for the path `:no_address`, and with no target for the path nil.
  defp post(ctx, collections) do
    connection = ctx.connection

    Collections.post_listing(ctx.key_scope, %{
      time: DateTime.utc_now(:second),
      connection_id: connection.public_id,
      collections:
        for {ref, path} <- collections do
          %{
            ref: ref,
            url: "https://tracker.acme.example/" <> ref,
            title: ref,
            grant_ref: listing_grant(connection),
            target: target(ref, path)
          }
        end,
      listing: %{id: "listing-1", part: 1, started_at: @started, complete: false}
    })
  end

  defp target(_ref, nil), do: nil
  defp target(ref, :no_address), do: %{collection: ref, system: nil, path: nil}
  defp target(ref, path), do: %{collection: ref, system: "code.example.com", path: path}

  defp repos(from, to), do: for(n <- from..to, do: {"R#{n}", "acme/repo-#{n}"})

  defp ids(ctx, refs) do
    Repo.all(
      from c in Collection,
        where: c.connection_id == ^ctx.connection.id and c.external_ref in ^refs,
        where: is_nil(c.ended_at),
        select: c.id
    )
  end

  defp assign(ctx, refs, workspace \\ nil),
    do:
      Collections.assign_collections(
        ctx.scope,
        ctx.connection,
        ids(ctx, refs),
        workspace || ctx.workspace
      )

  defp linked(ctx) do
    Repo.aggregate(from(c in Collection, where: c.workspace_id == ^ctx.workspace.id), :count)
  end

  defp grant_of(ctx) do
    Repo.get_by!(Grant,
      connection_id: ctx.connection.id,
      grant_ref: listing_grant(ctx.connection),
      state: :live
    )
  end

  defp choose(ctx, choice, list \\ :destinations),
    do: Collections.choose(ctx.scope, grant_of(ctx), ctx.workspace, list, choice)

  # The refs of the live collections of the workspace.
  defp live_linked(ctx) do
    Repo.all(
      from c in Collection,
        where: c.workspace_id == ^ctx.workspace.id and is_nil(c.ended_at),
        select: c.external_ref
    )
  end

  defp refs(from, to), do: for({ref, _path} <- repos(from, to), do: ref)

  describe "the count" do
    test "250 destinations save, and one more is refused with its count and its text", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))
      refs = for {ref, _path} <- repos(1, 250), do: ref

      assert assign(ctx, refs) == {:ok, 250}
      assert linked(ctx) == 250

      assert assign(ctx, ["R251"]) == {:error, {:too_many_destinations, 251}}
      assert linked(ctx) == 250

      assert Collections.refusal_text({:too_many_destinations, 251}) ==
               "Remove destinations until the workspace has at most 250. This save would give it 251."

      # Moving a collection out leaves room for the next.
      {:ok, 1} = Collections.assign_collections(ctx.scope, ctx.connection, ids(ctx, ["R1"]), nil)
      assert assign(ctx, ["R251"]) == {:ok, 1}
    end

    test "251 sources with no target save", ctx do
      {:ok, :accepted} = post(ctx, for(n <- 1..251, do: {"S#{n}", nil}))

      assert assign(ctx, for(n <- 1..251, do: "S#{n}")) == {:ok, 251}
      assert linked(ctx) == 251
    end

    test "250 destinations and 1 source save, and a 251st destination is refused", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251) ++ [{"SRC", nil}])

      assert assign(ctx, refs(1, 250)) == {:ok, 250}
      assert assign(ctx, ["SRC"]) == {:ok, 1}
      assert linked(ctx) == 251

      assert assign(ctx, ["R251"]) == {:error, {:too_many_destinations, 251}}
    end

    test "a target with no address counts toward 250 and is listed as a destination", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 249) ++ [{"Q1", :no_address}, {"Q2", :no_address}])

      assert assign(ctx, refs(1, 249) ++ ["Q1"]) == {:ok, 250}
      assert assign(ctx, ["Q2"]) == {:error, {:too_many_destinations, 251}}

      listed =
        Collections.list_collections(ctx.scope, ctx.connection, list: :destinations)
        |> Enum.map(& &1.id)

      assert hd(ids(ctx, ["Q1"])) in listed
      assert hd(ids(ctx, ["Q2"])) in listed
    end

    test "one save of 251 is refused whole", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))
      refs = for {ref, _path} <- repos(1, 251), do: ref

      assert assign(ctx, refs) == {:error, {:too_many_destinations, 251}}
      assert linked(ctx) == 0
    end

    test "a choice of all that would leave 251 is refused, and keeps no rule", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))

      assert choose(ctx, :all) == {:error, {:too_many_destinations, 251}}
      assert linked(ctx) == 0
      assert Repo.get_by(GrantRule, grant_id: grant_of(ctx).id) == nil
    end

    test "a choice of selected ones counts the ones it unticks", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))
      refs = for {ref, _path} <- repos(1, 250), do: ref
      {:ok, 250} = assign(ctx, refs)

      assert choose(ctx, {:only, ids(ctx, ["R1", "R251"])}) == {:ok, 250}
      assert linked(ctx) == 2
    end

    test "250 again plus one more is refused with 251, and the same 250 again changes nothing",
         ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))
      {:ok, 250} = assign(ctx, refs(1, 250))

      assert assign(ctx, refs(1, 250)) == {:ok, 0}
      assert assign(ctx, refs(1, 251)) == {:error, {:too_many_destinations, 251}}
      assert linked(ctx) == 250
    end

    test "a move from another workspace into a full one is refused", ctx do
      other = workspace_fixture(ctx.scope.organisation)
      {:ok, :accepted} = post(ctx, repos(1, 251))
      {:ok, 250} = assign(ctx, refs(1, 250))
      {:ok, 1} = assign(ctx, ["R251"], other)

      assert Collections.assign_collections(
               ctx.scope,
               ctx.connection,
               ids(ctx, ["R251"]),
               ctx.workspace,
               from: other.id
             ) == {:error, {:too_many_destinations, 251}}

      assert Repo.get_by!(Collection, external_ref: "R251").workspace_id == other.id
      assert linked(ctx) == 250
    end

    test "a save with no arriving collection is never refused, over 250 or not", ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251))
      # A race of two saves left the workspace at 251.
      {251, _} =
        Repo.update_all(from(c in Collection, where: is_nil(c.ended_at)),
          set: [workspace_id: ctx.workspace.id]
        )

      assert assign(ctx, refs(1, 251)) == {:ok, 0}
      assert choose(ctx, :all) == {:ok, 0}
      assert choose(ctx, {:only, ids(ctx, refs(1, 250))}) == {:ok, 1}

      assert Collections.assign_collections(ctx.scope, ctx.connection, ids(ctx, refs(1, 3)), nil) ==
               {:ok, 3}

      assert linked(ctx) == 247
    end

    test "a choice in Work sources: 251 sources with no target save, an untick too", ctx do
      {:ok, :accepted} = post(ctx, for(n <- 1..251, do: {"R#{n}", nil}))

      assert choose(ctx, {:only, ids(ctx, refs(1, 251))}, :sources) == {:ok, 251}
      assert linked(ctx) == 251

      assert choose(ctx, {:only, ids(ctx, refs(2, 251))}, :sources) == {:ok, 1}
      assert "R1" not in live_linked(ctx)
      assert linked(ctx) == 250
    end

    test "a choice in Work sources: a source with a target counts, and its path is checked",
         ctx do
      {:ok, :accepted} = post(ctx, repos(1, 251) ++ [{"BAD", "acme/;x"}, {"PLAIN", nil}])

      # A source with no target saves, with whatever path rule: it has no path.
      assert choose(ctx, {:only, ids(ctx, ["PLAIN"])}, :sources) == {:ok, 1}

      # A tick of 250 with a target fills the workspace; the 251st is refused whole.
      assert choose(ctx, {:only, ids(ctx, refs(1, 250))}, :sources) == {:ok, 251}

      assert choose(ctx, {:only, ids(ctx, refs(1, 251))}, :sources) ==
               {:error, {:too_many_destinations, 251}}

      assert linked(ctx) == 250

      # A tick of an unclean path is refused, whatever the count: once in the workspace,
      # a source with a target is a destination.
      assert choose(ctx, {:only, ids(ctx, ["BAD"])}, :sources) ==
               {:error, {:unclean_path, "acme/;x"}}

      assert linked(ctx) == 250
    end
  end

  describe "the path" do
    @unclean [
      {"a segment that is .", "acme/./shop"},
      {"a segment that is ..", "acme/../shop"},
      {"a backslash", "acme\\shop"},
      {"a percent sign", "acme/sh%6Fp"},
      {"a final slash", "acme/shop/"},
      {"a first slash", "/acme/shop"},
      {"a segment that starts with a semicolon", "acme/;shop"},
      {"a segment that starts with a dot and a semicolon", "acme/.;shop"},
      {"two slashes in a row", "a//b"},
      {"two dots inside a segment", "c..d"},
      {"two dots at the end of a segment", "owner/a..b"},
      {"a space character", "a b"},
      {"a star", "a*b"},
      {"a question mark", "a?b"},
      {"a number sign", "a#b"},
      {"a brace", "a{b}"}
    ]

    for {form, path} <- @unclean do
      test "an assign refuses #{form}", ctx do
        path = unquote(path)
        {:ok, :accepted} = post(ctx, [{"BAD", path}, {"GOOD", "acme/shop"}])

        assert assign(ctx, ["GOOD", "BAD"]) == {:error, {:unclean_path, path}}
        assert linked(ctx) == 0
      end

      test "a choice refuses #{form}", ctx do
        path = unquote(path)
        {:ok, :accepted} = post(ctx, [{"BAD", path}, {"GOOD", "acme/shop"}])

        assert choose(ctx, {:only, ids(ctx, ["GOOD", "BAD"])}) == {:error, {:unclean_path, path}}
        assert linked(ctx) == 0
      end
    end

    test "a clean path, and none, save", ctx do
      {:ok, :accepted} =
        post(ctx, [
          {"DOTS", "a.b/c.d/e"},
          {"GITHUB", "owner/.github"},
          {"REPO", "owner/my.repo"},
          {"DEEP", "acme/team/shop"},
          {"NONE", nil}
        ])

      assert assign(ctx, ["DOTS", "GITHUB", "REPO", "DEEP", "NONE"]) == {:ok, 5}
    end

    test "the text is one line with the forms a path cannot have, then the path" do
      assert Collections.refusal_text({:unclean_path, "acme/;shop"}) ==
               "Pick a destination whose path has no .. anywhere, no . segment, no //, no backslash, %, space, *, ?, #, { or }, no / at the start or end, and no segment that starts with ; or .;. The path is: acme/;shop"
    end

    test "a choice of all refuses the first unclean collection by title, with its text", ctx do
      {:ok, :accepted} =
        post(ctx, [{"R9", "acme/ok"}, {"B2", "a//b"}, {"A1", "acme/;a"}, {"A0", "acme/fine"}])

      assert choose(ctx, :all) == {:error, {:unclean_path_all, "A1", "acme/;a"}}
      assert linked(ctx) == 0
      assert Repo.get_by(GrantRule, grant_id: grant_of(ctx).id) == nil

      assert Collections.refusal_text({:unclean_path_all, "A1", "acme/;a"}) ==
               "Pick Only selected and leave out A1. Its path acme/;a has a form a path cannot have: .. anywhere, a . segment, //, a backslash, %, a space, *, ?, #, { or }, a / at the start or end, or a segment that starts with ; or .;."

      # Under Only selected, the unclean one alone is refused with the path text.
      assert choose(ctx, {:only, ids(ctx, ["A0", "A1"])}) == {:error, {:unclean_path, "acme/;a"}}
      assert linked(ctx) == 0
    end

    test "a collection with no target is never path-checked, in a choice of all", ctx do
      {:ok, :accepted} = post(ctx, [{"NONE", nil}, {"DEEP", "acme/team/shop"}])

      assert choose(ctx, :all, :sources) == {:ok, 2}
      assert linked(ctx) == 2
    end

    test "the text shows a path from an adapter as a page shows it" do
      text = Collections.refusal_text({:unclean_path, "acme/;sh\u202Eop"})

      assert text =~ "The path is: acme/;sh"
      refute text =~ "\u202E"
    end
  end
end

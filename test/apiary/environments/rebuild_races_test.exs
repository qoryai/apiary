defmodule Apiary.Environments.RebuildRacesTest do
  # A member's Rebuild (`Apiary.Environments.rebuild/2`) beside a listing's part that
  # changes the collection's `environment_ref`, each on a separate connection, outside the
  # SQL sandbox, so each commits and each waits on the other's locks as it would in
  # production. Not async: what these tests commit is visible to every other test while
  # they run, and they delete it again before they end; the adapter the collection came
  # through, which outlives the organisation, by what it made.
  #
  # The rule under test: a Rebuild holds the collections' connections, then the
  # collections, before their environment records, in the order a part and an assign keep
  # (`Apiary.Dispatches.Slots`), so a part that holds its connection `FOR UPDATE` and its
  # collections `FOR NO KEY UPDATE` and then changes them, and a Rebuild, take turns, and
  # neither deadlocks. The Rebuild marks the records stale and queues no run.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Ecto.Query
  import Apiary.NodesFixtures
  import Apiary.Races

  alias Apiary.{Edition, Environments, Repo, Targets}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Audit.Entry
  alias Apiary.Environments.Record
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Runs.Target
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: [:factory, :registry]

  @system "code.example.com"
  @path "acme/shop"

  setup_all :clean_up_leftovers
  setup :setup_races

  # A node pool, a target of the workspace, and a collection assigned there with it and
  # the `environment_ref` `env-1`, whose record for the pool keeps an image built for
  # that ref and target: a Rebuild marks it stale. All committed.
  setup do
    started = database_now()
    %{scope: scope} = sign_up()
    pool = pool_fixture(scope, name: "mac-pool")

    collection =
      collection_fixture(scope,
        external_ref: "SHOP",
        target_system: @system,
        target_path: @path,
        environment_ref: "env-1"
      )

    # Before the clean up of `setup_races`: the organisation, then what outlives it, the
    # adapter the collection came through and the entries it left in the instance's trail.
    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      adapters = [collection.adapter_id]
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)

      adapter_keys =
        Repo.all(from k in AccessKey, where: k.node_id in ^adapters, select: k.key_id)

      Repo.delete_all(from p in PublicKey, where: p.key_id in ^adapter_keys)
      Repo.delete_all(from c in Connection, where: c.adapter_id in ^adapters)
      Repo.delete_all(from k in AccessKey, where: k.node_id in ^adapters)
      Repo.delete_all(from c in EnrolmentCode, where: c.node_id in ^adapters)
      Repo.delete_all(from n in Node, where: n.id in ^adapters)

      Repo.delete_all(
        from e in Entry,
          where: e.organisation_id == ^Edition.instance_organisation_id(),
          where: e.inserted_at >= ^started
      )

      Sandbox.checkin(Repo)
    end)

    recorded!(scope, pool, collection)

    :ok =
      Target.insert_new(scope.organisation.id, scope.workspace.id, [
        Collection.target(collection)
      ])

    %{
      scope: scope,
      pool: pool,
      collection: collection,
      target: Targets.get(scope, @system, @path)
    }
  end

  # The record of `collection` for `pool`, with an image built for the target from
  # `env-1`.
  defp recorded!(scope, pool, collection) do
    now = DateTime.utc_now()

    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      pool_id: pool.id,
      source_collection_id: collection.id,
      image:
        Apiary.DispatchedRunsFixtures.registry_image(
          scope.organisation.id,
          String.duplicate("3b9d", 16)
        ),
      size: 734_003_200,
      commit: String.duplicate("4e1c9b0a", 5),
      built_at: now,
      reported_ref: "env-1",
      built_ref: "env-1",
      built_target_system: @system,
      built_target_path: @path,
      built_queued_at: now
    })
  end

  # The pools whose record of `collection` is stale, by id.
  defp stale(%Collection{id: id}) do
    Repo.all(
      from r in Record,
        where: r.source_collection_id == ^id and not is_nil(r.stale_at),
        order_by: r.pool_id,
        select: r.pool_id
    )
  end

  test "a part holds the collection, a Rebuild waits for it, then the part commits: neither deadlocks",
       ctx do
    connection = Repo.get!(Connection, ctx.collection.connection_id)
    key_scope = listing_key!(connection)

    # A listing's part, held open once it wrote the collection's `environment_ref`: it
    # holds its connection `FOR UPDATE`, then the collection `FOR NO KEY UPDATE`, by ref
    # (`Apiary.Adapters.Collections.post_listing/2`).
    {part, part_backend} = hold(listing_part(key_scope, connection, [ctx.collection], "env-2"))
    assert part.result == {:ok, :accepted}

    rebuild = start(fn -> Environments.rebuild(ctx.scope, ctx.target) end)

    # The Rebuild waits on the part, at the part's connection.
    await_waited(rebuild.backend, part_backend)
    assert statement(rebuild.backend) =~ ~s(FROM "adapter_connections")
    commit(part)

    # The Rebuild marked the collection's record for the pool stale once the part
    # committed.
    assert Task.await(rebuild.task, 10_000) == {:ok, 1}
    assert stale(ctx.collection) == [ctx.pool.id]
    assert %Collection{environment_ref: "env-2"} = Repo.get!(Collection, ctx.collection.id)
  end

  test "a part of one connection holds its collections by ref, a Rebuild of two of them waits at the connection: neither deadlocks",
       ctx do
    %{scope: scope, pool: pool, collection: first} = ctx

    # A second collection of the same connection, with the target, and its record for the
    # pool. Then their refs are given in the reverse of their ids' order: a part holds the
    # higher id first, a lock by id the lower.
    second =
      Repo.insert!(
        struct!(first,
          id: nil,
          public_id: Apiary.PublicId.generate(Collection.prefix()),
          external_ref: "SHOP-2"
        )
      )

    recorded!(scope, pool, second)

    [low, high] = Enum.sort([first.id, second.id])

    for {id, ref} <- [{low, "Z"}, {high, "Y"}] do
      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^id), set: [external_ref: ref])
    end

    connection = Repo.get!(Connection, first.connection_id)
    key_scope = listing_key!(connection)
    named = Repo.all(from c in Collection, where: c.id in ^[low, high])

    # A listing's part of both, held open once it wrote their `environment_ref`: it holds
    # its connection `FOR UPDATE`, then, by ref, `Y`, the higher id, and `Z`, in one
    # statement (`Apiary.Adapters.Collections.post_listing/2`). The part cannot be
    # stopped between `Y` and `Z`, so it is held once it holds both.
    {part, part_backend} = hold(listing_part(key_scope, connection, named, "env-2"))
    assert part.result == {:ok, :accepted}

    rebuild = start(fn -> Environments.rebuild(scope, ctx.target) end)

    # The Rebuild waits on the part. Had it held the lower id without the connection, it
    # could hold `Z` while a part held `Y` and waited on `Z`, and Postgres would roll back
    # one of the two transactions with `deadlock_detected`.
    await_waited(rebuild.backend, part_backend)
    assert statement(rebuild.backend) =~ ~s(FROM "adapter_connections")
    commit(part)

    # The Rebuild marked both collections' records for the pool stale once the part
    # committed.
    assert Task.await(rebuild.task, 10_000) == {:ok, 2}

    for collection <- [first, second],
        do: assert(stale(collection) == [pool.id])
  end
end

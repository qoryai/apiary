defmodule Apiary.Adapters.ClearTargetsMigrationTest do
  # The migration that deletes the targets, clears the target of each collection, ticket
  # and work item, and ends every live grant of a connection except the newest, so that
  # the two migrations after it run. Run down and up again inside the test's transaction,
  # which rolls it all back, with the index of one live grant per connection dropped and
  # made again around it. It changes `targets` and `adapter_grants` under every other
  # test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :factory

  import Ecto.Query, only: [from: 2]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.{Collection, Connection, Grant}
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.WorkItem

  @clear {20_261_121_150_000, Apiary.Repo.Migrations.ClearTheTargetsAndEndTheExtraLiveGrants,
          "clear_the_targets_and_end_the_extra_live_grants"}
  @one_live {20_261_121_160_000, Apiary.Repo.Migrations.KeepOneLiveGrantPerConnection,
             "keep_one_live_grant_per_connection"}

  setup_all do
    for {version, migration, name} <- [@clear, @one_live],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  defp grant!(connection, ref),
    do: Repo.get_by!(Grant, connection_id: connection.id, grant_ref: ref)

  defp count(table), do: Repo.aggregate(table, :count)

  @tables ~w(work_items source_items source_collections adapter_connections adapter_grants)

  test "targets go, the target columns are cleared, and each connection keeps its newest live grant" do
    %{scope: scope} = sign_up_fixture()

    collection = collection_fixture(scope)

    item =
      source_item_fixture(scope,
        collection: collection,
        target_system: "code.example.com",
        target_path: "acme/app"
      )

    work_item = work_item_fixture(scope)

    target =
      target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "code.example.com",
        path: "acme/app"
      })

    Repo.query!(
      "INSERT INTO target_pins (id, organisation_id, workspace_id, user_id, target_id, inserted_at) " <>
        "VALUES (gen_random_uuid(), $1, $2, $3, $4, now())",
      Enum.map(
        [scope.organisation.id, scope.workspace.id, scope.user.id, target.id],
        &Ecto.UUID.dump!/1
      )
    )

    down!(@one_live)
    down!(@clear)

    # The collection's connection: two live grants, the older one an hour before.
    two = Repo.get!(Connection, collection.connection_id)
    older = grant!(two, listing_grant(two, "G_OLDER"))
    newer = grant!(two, listing_grant(two, "G_NEWER"))
    hour_ago = DateTime.add(DateTime.utc_now(), -3600)
    Repo.update_all(from(g in Grant, where: g.id == ^older.id), set: [inserted_at: hour_ago])

    # The work item's connection: one live grant and one ended grant.
    one = Repo.get!(Connection, work_item.connection_id)
    gone = grant!(one, listing_grant(one, "G_GONE"))

    Repo.update_all(from(g in Grant, where: g.id == ^gone.id),
      set: [state: :ended, ended_at: hour_ago, ended_reason: :adapter_reported]
    )

    live = grant!(one, listing_grant(one, "G_LIVE"))
    gone = Repo.get!(Grant, gone.id)

    counts = Map.new(@tables, &{&1, count(&1)})

    up!(@clear)
    up!(@one_live)

    assert count("targets") == 0
    assert count("target_pins") == 0
    assert Map.new(@tables, &{&1, count(&1)}) == counts

    assert %Collection{target_system: nil, target_path: nil} =
             Repo.get!(Collection, collection.id)

    assert %Item{target_system: nil, target_path: nil} = Repo.get!(Item, item.id)
    assert %WorkItem{target_system: nil, target_path: nil} = Repo.get!(WorkItem, work_item.id)

    assert %Grant{state: :ended, ended_reason: :adapter_reported, ended_at: %DateTime{}} =
             Repo.get!(Grant, older.id)

    assert %Grant{state: :live, ended_at: nil} = Repo.get!(Grant, newer.id)
    assert Repo.get!(Grant, live.id) == live
    assert Repo.get!(Grant, gone.id) == gone
  end
end

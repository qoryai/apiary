defmodule Apiary.Adapters.FeedMigrationTest do
  # The two migrations that take the kind `watch` out of an adapter's change feed, run
  # down and up again inside the test's transaction, which rolls it all back. Not async:
  # the migrations lock `adapter_feed`, which other tests read.
  use Apiary.DataCase, async: false

  import Apiary.NodesFixtures

  alias Apiary.Adapters.Feed

  # Running a migration up again while later ones are applied makes Ecto warn that an
  # older migration ran after a newer one. The log is shown only when a test fails.
  @moduletag :capture_log

  @remove {20_261_231_160_100, Apiary.Repo.Migrations.TakeWatchOutOfAnAdapterSFeed,
           "take_watch_out_of_an_adapter_s_feed"}
  @validate {20_261_231_160_200, Apiary.Repo.Migrations.ValidateTheFeedKindCheckWithoutWatch,
             "validate_the_feed_kind_check_without_watch"}
  @options [log: false, migration_lock: false]

  setup_all do
    for {version, migration, name} <- [@remove, @validate],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  defp sync!(adapter, interval) do
    {:ok, seq} =
      Repo.transaction(fn ->
        elem(Feed.append(adapter, %{kind: "sync", interval: interval}), 1)
      end)

    seq
  end

  test "the stored watch entries go, and every cursor of the feed reads on" do
    adapter = adapter_fixture()
    down!(@validate)
    down!(@remove)

    for interval <- 61..64, do: sync!(adapter, interval)

    # The entries 2 and 4, the feed's last, are of the kind.
    Repo.query!(
      "UPDATE adapter_feed SET kind = 'watch' WHERE adapter_id = $1 AND seq IN (2, 4)",
      [
        Ecto.UUID.dump!(adapter.id)
      ]
    )

    up!(@remove)
    up!(@validate)

    assert Enum.map(Feed.entries(adapter), & &1.seq) == [1, 3]

    # From the start, from a deleted entry's cursor, and from the last one's.
    assert {:ok, %{seq: 3, changes: [_, _]}} = Feed.read(adapter, 0, 1)
    assert {:ok, %{seq: 3, changes: [_]}} = Feed.read(adapter, 2, 1)
    assert {:ok, %{seq: 4, changes: []}} = Feed.read(adapter, 4, 1)

    assert sync!(adapter, 65) == 5
    assert {:ok, %{seq: 5, changes: [_]}} = Feed.read(adapter, 4, 1)
  end
end

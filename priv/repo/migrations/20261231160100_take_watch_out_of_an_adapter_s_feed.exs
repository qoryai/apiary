defmodule Apiary.Repo.Migrations.TakeWatchOutOfAnAdapterSFeed do
  use Ecto.Migration

  # The adapter's change feed no longer has the kind `watch` (`Apiary.Adapters.Feed`).
  # Qory Apiary writes no such entry; the stored ones are deleted, as the feed cannot read
  # them. No row references an entry of the kind, and each other entry keeps its number,
  # so an adapter's cursor stays good.
  #
  # The check is added NOT VALID, so adding it takes no scan of the feed under its lock;
  # the next migration validates it. Rolled back, the check takes the kind again; the
  # deleted entries do not come back.
  def up do
    execute "DELETE FROM adapter_feed WHERE kind = 'watch'"
    drop constraint(:adapter_feed, :adapter_feed_kind_check)

    create constraint(:adapter_feed, :adapter_feed_kind_check,
             check:
               "kind IN ('work_item', 'comment', 'collection', 'sync', 'grant', 'change_request')",
             validate: false
           )
  end

  def down do
    drop constraint(:adapter_feed, :adapter_feed_kind_check)

    create constraint(:adapter_feed, :adapter_feed_kind_check,
             check:
               "kind IN ('work_item', 'comment', 'collection', 'sync', 'grant', 'watch', 'change_request')"
           )
  end
end

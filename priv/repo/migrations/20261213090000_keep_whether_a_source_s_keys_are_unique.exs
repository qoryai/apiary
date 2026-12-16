defmodule Apiary.Repo.Migrations.KeepWhetherASourceSKeysAreUnique do
  use Ecto.Migration

  # Whether the key of an item of an adapter's source is unique among all the source's
  # collections, as the source role of its latest start's description says
  # (`keys_unique`, the integration contract's `description.schema.json`): on a node
  # (`Apiary.Nodes.Node`), `keys_unique`. False while the description says false or
  # nothing, for a source that reports no items, and on every other node
  # (`nodes_keys_unique_check`).
  #
  # Adding a column with a constant default rewrites no row. The check is added NOT VALID,
  # so adding it takes no scan of `nodes` under its lock; the next migration validates it.
  # An adapter's next start stores the value, as it stores `event_kinds`.
  def up do
    alter table(:nodes) do
      add :keys_unique, :boolean, null: false, default: false
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_keys_unique_check CHECK (
      NOT keys_unique OR kind = 'adapter'
    ) NOT VALID
    """
  end

  def down do
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_keys_unique_check"

    alter table(:nodes) do
      remove :keys_unique
    end
  end
end

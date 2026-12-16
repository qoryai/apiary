defmodule Apiary.Repo.Migrations.KeepTheChangeNounsOfAnAdapter do
  use Ecto.Migration

  # An adapter's words for one change request of a kind and for many, as the source role
  # of its latest start's description lists them (`change_nouns`, the integration
  # contract's `description.schema.json`): on an adapter's node (`Apiary.Nodes.Node`),
  # `change_nouns`, a JSON object as the description has it, which the description's schema
  # has checked. NULL while the description lists none, and on every other node
  # (`nodes_change_nouns_check`).
  #
  # Adding a column with no default rewrites no row. The check is added NOT VALID, so
  # adding it takes no scan of `nodes` under its lock; the next migration validates it.
  # An adapter's next start stores the words, as it stores `applied_titles`.
  def up do
    alter table(:nodes) do
      add :change_nouns, :jsonb
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_change_nouns_check CHECK (
      change_nouns IS NULL OR (kind = 'adapter' AND jsonb_typeof(change_nouns) = 'object')
    ) NOT VALID
    """
  end

  def down do
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_change_nouns_check"

    alter table(:nodes) do
      remove :change_nouns
    end
  end
end

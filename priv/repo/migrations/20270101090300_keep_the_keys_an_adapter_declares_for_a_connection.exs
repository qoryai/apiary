defmodule Apiary.Repo.Migrations.KeepTheKeysAnAdapterDeclaresForAConnection do
  use Ecto.Migration

  # What the application_adapter role of an adapter's latest start-up says, on its node
  # (`Apiary.Nodes.Node`):
  #
  # - `connection_secret_names`, the names of the keys that it stores for each connection,
  #   in the form of `secret_names`; NULL for none;
  # - `disconnect`, its sentence on where to end them, 1 to 300 characters; NULL for none;
  # - `collections`, false for an adapter that reports no collections, which reports no
  #   items either.
  #
  # The first two are NULL and the third is true on every other node, and for every row there
  # already, and a constant default rewrites no row.
  def up do
    alter table(:nodes) do
      add :connection_secret_names, {:array, :text}
      add :disconnect, :text
      add :collections, :boolean, null: false, default: true
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_connection_secret_names_check CHECK (
      connection_secret_names IS NULL OR (
        kind = 'adapter' AND
        cardinality(connection_secret_names) BETWEEN 1 AND 16 AND
        array_position(connection_secret_names, NULL) IS NULL AND
        array_to_string(connection_secret_names, ' ') ~ '^[a-z0-9][a-z0-9_.-]{0,63}( [a-z0-9][a-z0-9_.-]{0,63})*$'
      )
    )
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_disconnect_check CHECK (
      disconnect IS NULL OR (kind = 'adapter' AND char_length(disconnect) BETWEEN 1 AND 300)
    )
    """

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_collections_check CHECK (
      collections OR (kind = 'adapter' AND NOT items)
    )
    """
  end

  def down do
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_collections_check"
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_disconnect_check"
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_connection_secret_names_check"

    alter table(:nodes) do
      remove :collections
      remove :disconnect
      remove :connection_secret_names
    end
  end
end

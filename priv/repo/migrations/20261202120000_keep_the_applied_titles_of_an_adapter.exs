defmodule Apiary.Repo.Migrations.KeepTheAppliedTitlesOfAnAdapter do
  use Ecto.Migration

  # The titles an adapter gives the things it changed for a change request, one for each
  # kind of change request, as the source role of its latest start's description lists
  # them (`applied_titles`, the integration contract's `description.schema.json`): on an
  # adapter's node (`Apiary.Nodes.Node`), `applied_titles`, a JSON object as the
  # description has it, which the description's schema has checked. NULL while the
  # description lists none, and on every other node (`nodes_applied_titles_check`).
  #
  # Adding a column with no default rewrites no row. The check is added NOT VALID, so
  # adding it takes no scan of `nodes` under its lock; the next migration validates it.
  # An adapter's next start stores the titles, as it stores `change_kinds`.
  def up do
    alter table(:nodes) do
      add :applied_titles, :jsonb
    end

    execute """
    ALTER TABLE nodes ADD CONSTRAINT nodes_applied_titles_check CHECK (
      applied_titles IS NULL OR (kind = 'adapter' AND jsonb_typeof(applied_titles) = 'object')
    ) NOT VALID
    """
  end

  def down do
    execute "ALTER TABLE nodes DROP CONSTRAINT nodes_applied_titles_check"

    alter table(:nodes) do
      remove :applied_titles
    end
  end
end

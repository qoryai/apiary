defmodule Apiary.Repo.Migrations.KeepTheLinksOfAnAdapter do
  use Ecto.Migration

  # The link templates that an adapter's latest start's description lists (`links`, the
  # integration contract's `description.schema.json`): on an adapter's node
  # (`Apiary.Nodes.Node`), `links`, a JSON array of objects of `system` and `template`,
  # which the description's schema has checked. NULL while the description lists none, and
  # on every other node (`nodes_links_check`).
  #
  # Every row there already gets NULL: an adapter's next start writes its list.
  def up do
    alter table(:nodes) do
      add :links, :jsonb
    end

    create constraint(:nodes, :nodes_links_check,
             check: "links IS NULL OR (kind = 'adapter' AND jsonb_typeof(links) = 'array')"
           )
  end

  def down do
    drop constraint(:nodes, :nodes_links_check)

    alter table(:nodes) do
      remove :links
    end
  end
end

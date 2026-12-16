defmodule Apiary.Repo.Migrations.KeepTheEventKindsOfAnAdapter do
  use Ecto.Migration

  # The kinds of work item event that an adapter sends, as the source role of its latest
  # start's description lists them (`event_kinds`, the integration contract's
  # `description.schema.json`): on a node (`Apiary.Nodes.Node`), `event_kinds`, a JSON
  # array of the description's items, each an object of `kind` and `label`, which the
  # description's schema has checked. `[]` while the description lists none, and on every
  # other node.
  #
  # Adding a column with a constant default rewrites no row. An adapter's next start
  # stores the kinds, as it stores `change_kinds`; until then its events are refused
  # (`POST /v1/work-item-events`).
  def change do
    alter table(:nodes) do
      add :event_kinds, :jsonb, null: false, default: fragment("'[]'::jsonb")
    end
  end
end

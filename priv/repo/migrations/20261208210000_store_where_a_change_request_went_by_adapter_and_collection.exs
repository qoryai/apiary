defmodule Apiary.Repo.Migrations.StoreWhereAChangeRequestWentByAdapterAndCollection do
  use Ecto.Migration

  # A version's change request goes to an adapter's collection, which belongs to the
  # organisation, not to the workspace's target row. The version stores that place
  # itself, so a take in again into another workspace, which moves the version and not
  # the target row, keeps it:
  #
  # - `delivery_adapter_id`: the adapter (`nodes`) the entry went to, nil until it is sent
  #   and once the adapter's row is gone (`ON DELETE SET NULL`). A deletion of a workspace
  #   or an organisation deletes its nodes' rows. A partial index on the column, where it
  #   is set, serves that delete.
  # - `delivery_collection_ref`: the adapter's ref of the collection, as
  #   `targets.collection_external_ref` has it; nil until the entry is sent.
  #
  # Each version with `delivery_target_id` gets the two from that target row. Then
  # `delivery_target_id` and its key to `targets` (`(delivery_target_id, workspace_id)`,
  # which had no ON UPDATE rule) go. No check ties the delivery columns to each other
  # (20261122093000), so none is restated. The migration locks `artifact_versions` until
  # it commits, and `nodes` too, `SHARE ROW EXCLUSIVE`, from the new key on: writes to
  # `nodes` wait for the fill to end. The drop of `delivery_target_id`, the last step,
  # locks `targets` `ACCESS EXCLUSIVE` until the commit: reads and writes of `targets`
  # wait.
  #
  # Rolled back, `delivery_target_id` comes back, set from the target row of the version's
  # workspace with the same adapter and collection ref, nil where the workspace has none,
  # as for a version moved to another workspace; the two columns and the index go. The
  # rollback locks `targets` `SHARE ROW EXCLUSIVE` from the key it adds back until it
  # commits. The drop of `delivery_adapter_id`, its last step, locks `nodes` `ACCESS
  # EXCLUSIVE` until the commit: reads and writes of `nodes` wait.

  def up do
    alter table(:artifact_versions) do
      add :delivery_adapter_id, references(:nodes, type: :binary_id, on_delete: :nilify_all)
      add :delivery_collection_ref, :text
    end

    create index(:artifact_versions, [:delivery_adapter_id],
             where: "delivery_adapter_id IS NOT NULL"
           )

    execute """
    UPDATE artifact_versions v
    SET delivery_adapter_id = t.adapter_id, delivery_collection_ref = t.collection_external_ref
    FROM targets t
    WHERE t.id = v.delivery_target_id
    """

    alter table(:artifact_versions) do
      remove :delivery_target_id
    end
  end

  def down do
    alter table(:artifact_versions) do
      add :delivery_target_id,
          references(:targets,
            type: :binary_id,
            with: [workspace_id: :workspace_id],
            on_delete: {:nilify, [:delivery_target_id]}
          )
    end

    execute """
    UPDATE artifact_versions v
    SET delivery_target_id = t.id
    FROM targets t
    WHERE t.workspace_id = v.workspace_id
      AND t.adapter_id = v.delivery_adapter_id
      AND t.collection_external_ref = v.delivery_collection_ref
    """

    drop index(:artifact_versions, [:delivery_adapter_id])

    alter table(:artifact_versions) do
      remove :delivery_collection_ref
      remove :delivery_adapter_id
    end
  end
end

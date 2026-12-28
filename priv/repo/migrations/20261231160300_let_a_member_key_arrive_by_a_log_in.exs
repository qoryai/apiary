defmodule Apiary.Repo.Migrations.LetAMemberKeyArriveByALogIn do
  use Ecto.Migration

  # A member key may arrive by a log-in from the terminal (`Apiary.AccessKeys`,
  # `arrived_by: :login`), with the enrolment code it arrived by. The check on how a key
  # arrived takes the new value: added NOT VALID, so adding it takes no scan of the keys
  # under its lock; the next migration validates it.
  #
  # A member's keys of a log-in have names of their own: the unique index on a node's key
  # names counts them apart from the member's other keys. It keeps its name, which the
  # release before this one refuses a name by, and refuses that release's keys what it
  # refused before. The table has a few keys for each node, so the index is made in the
  # transaction that drops the one before.
  #
  # No row changes.
  def up do
    drop constraint(:access_keys, :access_keys_arrived_by_check)

    create constraint(:access_keys, :access_keys_arrived_by_check,
             check:
               "arrived_by = 'browser' OR " <>
                 "(arrived_by IN ('code', 'login') AND enrolment_code_id IS NOT NULL)",
             validate: false
           )

    drop index(:access_keys, [:node_id, :label], name: :access_keys_node_label_index)

    create unique_index(:access_keys, [:node_id, :label, "(arrived_by = 'login')"],
             where: "revoked_at IS NULL AND node_id IS NOT NULL",
             name: :access_keys_node_label_index
           )
  end

  # The keys that arrived by a log-in have no place under the check before: they are
  # deleted, and their public keys stay refused in the ledger, tombstones, `revoked`.
  def down do
    execute("""
    UPDATE access_key_public_keys
    SET state = 'tombstone', retired_at = now(), retired_reason = 'revoked', updated_at = now()
    WHERE state <> 'tombstone'
      AND key_id IN (SELECT key_id FROM access_keys WHERE arrived_by = 'login')
    """)

    execute("DELETE FROM access_keys WHERE arrived_by = 'login'")

    drop index(:access_keys, [:node_id, :label], name: :access_keys_node_label_index)

    create unique_index(:access_keys, [:node_id, :label],
             where: "revoked_at IS NULL AND node_id IS NOT NULL",
             name: :access_keys_node_label_index
           )

    drop constraint(:access_keys, :access_keys_arrived_by_check)

    create constraint(:access_keys, :access_keys_arrived_by_check,
             check:
               "arrived_by = 'browser' OR " <>
                 "(arrived_by = 'code' AND enrolment_code_id IS NOT NULL)"
           )
  end
end

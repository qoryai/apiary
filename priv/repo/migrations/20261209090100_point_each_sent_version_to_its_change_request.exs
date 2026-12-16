defmodule Apiary.Repo.Migrations.PointEachSentVersionToItsChangeRequest do
  use Ecto.Migration

  # `artifact_versions.change_request_id` is the row of `change_requests` that the version
  # was sent for, NULL for a version that was never sent. The key references
  # `change_requests (id)` alone, `ON DELETE SET NULL`: a version and its row both follow
  # their work item to another workspace through their keys to `work_items`. The key is
  # added NOT VALID, and the next migration validates it. A partial index on the column,
  # where it is set, serves the reads by row and the delete of a row.
  #
  # Then each artifact gets one row, `open`, for each place its versions were sent to, and
  # every sent version points to the row of its place, as a send does it
  # (`Apiary.ChangeRequests.current/2`). A place is a `delivery_adapter_id` and a
  # `delivery_collection_ref`; NULL is a value of either. A version counts as sent when
  # its `delivery_adapter_id`, `delivery_collection_ref` or `delivery_seq` is set, whatever
  # its `delivery` is now. Of the row, each read among the artifact's sent versions of
  # that place alone:
  #
  # - the organisation, workspace and work item are the artifact's;
  # - `adapter_id` and `collection` are the place;
  # - `path` is the `target.address.path` of the newest version's entry in the adapter's
  #   feed (`adapter_feed`, by `delivery_seq`), NULL where the version has no entry there:
  #   the version's content is a file in the store, which SQL does not read;
  # - `url` is the url of the newest reply whose address has one, by `delivery_at` and then
  #   `inserted_at`, and `external_ref` the ref of the newest reply whose address has one,
  #   as a reply sets them (`Apiary.ChangeRequests.addressed/2`). Where several artifacts
  #   have the same ref at one adapter and collection, the one opened first keeps it, and
  #   the others get neither. Rows with no adapter all keep theirs: the unique index
  #   takes them;
  # - `opened_at` is the `delivery_at` of the first version, or that version's
  #   `inserted_at`.
  #
  # The fill reads `artifact_versions` once and writes each sent version. The new column
  # locks `artifact_versions` `ACCESS EXCLUSIVE` until the migration commits: reads and
  # writes of `artifact_versions` wait for the fill to end.
  #
  # Rolled back, the column, its key and its index go, and every row of `change_requests`
  # is deleted, so a second run of the migration makes each row once.

  @sent "(v.delivery_adapter_id IS NOT NULL OR v.delivery_collection_ref IS NOT NULL " <>
          "OR v.delivery_seq IS NOT NULL)"

  def up do
    alter table(:artifact_versions) do
      add :change_request_id, :binary_id
    end

    execute """
    ALTER TABLE artifact_versions ADD CONSTRAINT artifact_versions_change_request_id_fkey
      FOREIGN KEY (change_request_id) REFERENCES change_requests (id)
      ON DELETE SET NULL NOT VALID
    """

    create index(:artifact_versions, [:change_request_id], where: "change_request_id IS NOT NULL")

    execute """
    WITH sent AS (
      SELECT v.* FROM artifact_versions v WHERE #{@sent}
    ),
    newest AS (
      SELECT DISTINCT ON (artifact_id, delivery_adapter_id, delivery_collection_ref)
             artifact_id, delivery_adapter_id, delivery_collection_ref, delivery_seq
      FROM sent
      ORDER BY artifact_id, delivery_adapter_id, delivery_collection_ref, number DESC
    ),
    first AS (
      SELECT DISTINCT ON (artifact_id, delivery_adapter_id, delivery_collection_ref)
             artifact_id, delivery_adapter_id, delivery_collection_ref,
             COALESCE(delivery_at, inserted_at) AS opened_at
      FROM sent
      ORDER BY artifact_id, delivery_adapter_id, delivery_collection_ref, number ASC
    ),
    url AS (
      SELECT DISTINCT ON (artifact_id, delivery_adapter_id, delivery_collection_ref)
             artifact_id, delivery_adapter_id, delivery_collection_ref,
             delivery_reply -> 'address' ->> 'url' AS url
      FROM sent
      WHERE jsonb_typeof(delivery_reply -> 'address') = 'object'
        AND delivery_reply -> 'address' ->> 'url' IS NOT NULL
      ORDER BY artifact_id, delivery_adapter_id, delivery_collection_ref,
               delivery_at DESC NULLS LAST, inserted_at DESC
    ),
    ref AS (
      SELECT DISTINCT ON (artifact_id, delivery_adapter_id, delivery_collection_ref)
             artifact_id, delivery_adapter_id, delivery_collection_ref,
             delivery_reply -> 'address' ->> 'ref' AS ref
      FROM sent
      WHERE jsonb_typeof(delivery_reply -> 'address') = 'object'
        AND delivery_reply -> 'address' ->> 'ref' IS NOT NULL
      ORDER BY artifact_id, delivery_adapter_id, delivery_collection_ref,
               delivery_at DESC NULLS LAST, inserted_at DESC
    ),
    made AS MATERIALIZED (
      SELECT a.id AS artifact_id,
             gen_random_uuid() AS id,
             sha256(uuid_send(gen_random_uuid())) AS random,
             a.organisation_id,
             a.workspace_id,
             a.work_item_id,
             n.delivery_adapter_id AS adapter_id,
             n.delivery_collection_ref AS collection,
             f.data -> 'target' -> 'address' ->> 'path' AS path,
             r.ref AS external_ref,
             u.url,
             o.opened_at,
             row_number() OVER (
               PARTITION BY n.delivery_adapter_id, n.delivery_collection_ref, r.ref
               ORDER BY o.opened_at, a.id
             ) AS turn
      FROM newest n
      JOIN artifacts a ON a.id = n.artifact_id
      JOIN first o
        ON o.artifact_id = n.artifact_id
       AND o.delivery_adapter_id IS NOT DISTINCT FROM n.delivery_adapter_id
       AND o.delivery_collection_ref IS NOT DISTINCT FROM n.delivery_collection_ref
      LEFT JOIN url u
        ON u.artifact_id = n.artifact_id
       AND u.delivery_adapter_id IS NOT DISTINCT FROM n.delivery_adapter_id
       AND u.delivery_collection_ref IS NOT DISTINCT FROM n.delivery_collection_ref
      LEFT JOIN ref r
        ON r.artifact_id = n.artifact_id
       AND r.delivery_adapter_id IS NOT DISTINCT FROM n.delivery_adapter_id
       AND r.delivery_collection_ref IS NOT DISTINCT FROM n.delivery_collection_ref
      LEFT JOIN adapter_feed f
        ON f.adapter_id = n.delivery_adapter_id
       AND f.seq = n.delivery_seq
       AND f.kind = 'change_request'
    ),
    inserted AS (
      INSERT INTO change_requests
        (id, public_id, organisation_id, workspace_id, work_item_id, adapter_id, collection,
         path, external_ref, url, opened_at)
      SELECT m.id,
             -- 16 characters of the alphabet of `Apiary.PublicId`, 5 random bits each.
             'cr_' || (
               SELECT string_agg(
                        substr('0123456789abcdefghjkmnpqrstvwxyz', get_byte(m.random, i) % 32 + 1, 1),
                        ''
                      )
               FROM generate_series(0, 15) AS i
             ),
             m.organisation_id,
             m.workspace_id,
             m.work_item_id,
             m.adapter_id,
             m.collection,
             m.path,
             CASE WHEN m.adapter_id IS NULL OR m.turn = 1 THEN m.external_ref END,
             CASE
               WHEN m.adapter_id IS NULL OR m.turn = 1 OR m.external_ref IS NULL THEN m.url
             END,
             m.opened_at
      FROM made m
    )
    UPDATE artifact_versions v
    SET change_request_id = m.id
    FROM made m
    WHERE v.artifact_id = m.artifact_id
      AND v.delivery_adapter_id IS NOT DISTINCT FROM m.adapter_id
      AND v.delivery_collection_ref IS NOT DISTINCT FROM m.collection
      AND #{@sent}
    """
  end

  def down do
    alter table(:artifact_versions) do
      remove :change_request_id
    end

    execute "DELETE FROM change_requests"
  end
end

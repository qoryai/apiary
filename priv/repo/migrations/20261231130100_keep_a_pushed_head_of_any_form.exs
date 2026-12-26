defmodule Apiary.Repo.Migrations.KeepAPushedHeadOfAnyForm do
  use Ecto.Migration

  # `pushed_head` of `write_places` is the last reference a run reported it pushed to the
  # place: widened, and added NOT VALID, as the migration before this one does for
  # `run_pushed_commits`. The next migration validates both.
  def up do
    drop constraint(:write_places, :write_places_pushed_head_check)

    create constraint(:write_places, :write_places_pushed_head_check,
             check:
               "pushed_head IS NULL OR (octet_length(pushed_head) BETWEEN 1 AND 256 AND pushed_at IS NOT NULL)",
             validate: false
           )
  end

  # Rolled back, a place whose head is no commit id has no head.
  def down do
    drop constraint(:write_places, :write_places_pushed_head_check)

    execute """
    UPDATE write_places SET pushed_head = NULL, pushed_at = NULL
    WHERE pushed_head !~ '^([0-9a-f]{40}|[0-9a-f]{64})$'
    """

    create constraint(:write_places, :write_places_pushed_head_check,
             check:
               "pushed_head IS NULL OR (pushed_head ~ '^([0-9a-f]{40}|[0-9a-f]{64})$' AND pushed_at IS NOT NULL)"
           )
  end
end

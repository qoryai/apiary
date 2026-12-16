defmodule Apiary.Repo.Migrations.KeepWhoRanAnotherRoundOnAComment do
  use Ecto.Migration

  # The member who clicked Run another round on a comment from outside, a
  # `change.review_commented` record (`Apiary.Facts.Comments`): `acted_by_id`, NULL once
  # the account is gone, and `acted_at`, when the member clicked it. Only such a record has
  # `acted_at` (`work_item_facts_acted_check`). The key and the check are added NOT VALID,
  # so adding them scans no row; the next migration validates them. The partial index
  # serves the key when an account is deleted.
  def change do
    alter table(:work_item_facts) do
      add :acted_by_id,
          references(:users, type: :binary_id, on_delete: :nilify_all, validate: false)

      add :acted_at, :utc_datetime_usec
    end

    create index(:work_item_facts, [:acted_by_id], where: "acted_by_id IS NOT NULL")

    create constraint(:work_item_facts, :work_item_facts_acted_check,
             check: "acted_at IS NULL OR kind = 'change.review_commented'",
             validate: false
           )
  end
end

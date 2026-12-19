defmodule Apiary.Repo.Migrations.KeepWhenADeliveryFirstFailed do
  use Ecto.Migration

  # A version keeps when its adapter first reported its delivery failed since it was last
  # delivered (`delivery_failed_at`), so Qory Apiary sends a delivery that the adapter
  # reported `refused` or `unreachable` again for 24 hours from then
  # (`Apiary.Artifacts.Delivery.resend/2`).
  #
  # The column takes NULL, so it is added without a scan of `artifact_versions`. The
  # partial index `artifact_versions_failed_delivery_index` finds the failed deliveries to
  # an adapter's collection that the resend reads.
  def change do
    alter table(:artifact_versions) do
      add :delivery_failed_at, :utc_datetime_usec
    end

    create index(:artifact_versions, [:delivery_adapter_id, :delivery_collection_ref],
             name: :artifact_versions_failed_delivery_index,
             where: "delivery_failed_at IS NOT NULL"
           )
  end
end

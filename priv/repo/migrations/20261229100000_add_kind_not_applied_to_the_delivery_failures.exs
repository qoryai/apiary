defmodule Apiary.Repo.Migrations.AddKindNotAppliedToTheDeliveryFailures do
  use Ecto.Migration

  # `delivery_failure` of `artifact_versions` takes a third value of Qory Apiary beside
  # `invalid` and `target_removed`: `kind_not_applied`, the adapter's `change_kinds`
  # listed other kinds, not the version's, so nothing was sent. Rolled back, the check
  # takes the seven values again, and the rollback fails while a version has
  # `kind_not_applied`.
  @failures ~w(not_permitted unreachable target_gone too_long refused invalid target_removed)

  def up do
    drop constraint(:artifact_versions, :artifact_versions_delivery_failure_check)
    create_check(@failures ++ ["kind_not_applied"])
  end

  def down do
    drop constraint(:artifact_versions, :artifact_versions_delivery_failure_check)
    create_check(@failures)
  end

  defp create_check(failures) do
    create constraint(:artifact_versions, :artifact_versions_delivery_failure_check,
             check:
               "delivery_failure IS NULL OR delivery_failure IN (" <>
                 Enum.map_join(failures, ", ", &"'#{&1}'") <> ")"
           )
  end
end

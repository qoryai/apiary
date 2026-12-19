defmodule Apiary.Repo.Migrations.AddKindNotAppliedToTheDeliveryFailures do
  use Ecto.Migration

  # `delivery_failure` of `artifact_versions` takes a third value of Qory Apiary beside
  # `invalid` and `target_removed`: `kind_not_applied`, the adapter's `change_kinds`
  # listed other kinds, not the version's, so nothing was sent.
  #
  # The check is added NOT VALID, so adding it takes no scan of `artifact_versions` under
  # its lock; the next migration validates it. Rolled back, the check takes the seven values
  # again, NOT VALID as well, so the rollback takes no scan under the lock either, and a
  # version that has `kind_not_applied` keeps it.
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
                 Enum.map_join(failures, ", ", &"'#{&1}'") <> ")",
             validate: false
           )
  end
end

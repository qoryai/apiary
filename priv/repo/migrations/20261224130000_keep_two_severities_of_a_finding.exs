defmodule Apiary.Repo.Migrations.KeepTwoSeveritiesOfAFinding do
  use Ecto.Migration

  # A finding's `severity` is `blocking` or `non-blocking`. A finding stored with
  # `needs-approval` becomes `non-blocking`: it never refused a run's `passed` verdict.
  def up do
    drop constraint(:findings, :findings_severity_check)
    execute "UPDATE findings SET severity = 'non-blocking' WHERE severity = 'needs-approval'"

    create constraint(:findings, :findings_severity_check,
             check: "severity IN ('blocking', 'non-blocking')"
           )
  end

  # Rolled back, the check takes `needs-approval` again. The rows stay `non-blocking`.
  def down do
    drop constraint(:findings, :findings_severity_check)

    create constraint(:findings, :findings_severity_check,
             check: "severity IN ('blocking', 'non-blocking', 'needs-approval')"
           )
  end
end

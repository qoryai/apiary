defmodule Apiary.Repo.Migrations.LetAFindingNeedApproval do
  use Ecto.Migration

  # A finding's `severity` may be `needs-approval`: a change that a member accepts when
  # approving the stage's gate (`Apiary.Findings.accept_approval/3`). Such a finding never
  # refuses a run's `passed` verdict.
  def up do
    drop constraint(:findings, :findings_severity_check)

    create constraint(:findings, :findings_severity_check,
             check: "severity IN ('blocking', 'non-blocking', 'needs-approval')"
           )
  end

  # Rolled back, a finding that needs approval becomes blocking, so its stage still waits
  # for a person.
  def down do
    drop constraint(:findings, :findings_severity_check)
    execute "UPDATE findings SET severity = 'blocking' WHERE severity = 'needs-approval'"

    create constraint(:findings, :findings_severity_check,
             check: "severity IN ('blocking', 'non-blocking')"
           )
  end
end

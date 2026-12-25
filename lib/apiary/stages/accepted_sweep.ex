defmodule Apiary.Stages.AcceptedSweep do
  # Passes the gates whose change requests are all accepted
  # (`Apiary.Stages.sweep_accepted/0`), where no event does: after the run that held the
  # draft ends, after a reply matches a change request already accepted, and for a work
  # item that waited there before Qory Apiary passed such gates. Oban's cron plugin
  # enqueues it every minute, from the crontab the application starts Oban with; it is the
  # instance's work and names no organisation. Run twice, the second run passes nothing
  # more.
  @moduledoc false
  use Apiary.Job, scope: :instance, queue: :default, max_attempts: 3

  @impl Apiary.Job
  def perform(_scope, %Oban.Job{}), do: Apiary.Stages.sweep_accepted()
end

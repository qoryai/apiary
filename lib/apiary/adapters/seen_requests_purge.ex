defmodule Apiary.Adapters.SeenRequestsPurge do
  @moduledoc false

  # Deletes the signatures of adapters' requests kept past their time
  # (`Apiary.Adapters.SeenRequests.purge/1`), and the bookkeeping of listings of
  # collections, of listings of items and of listings of change requests kept past a day
  # (`Apiary.Adapters.Collections.purge_listings/1`, `Apiary.Sources.purge_listings/1`,
  # `Apiary.ChangeRequests.Seen.purge_listings/1`), and what is over of the sign-ins to the
  # connected applications (`Apiary.ConnectedApplications.purge/1`), and the keys of the
  # connections with no account (`Apiary.Adapters.ConnectionSecrets.delete_unused/1`).
  # Oban's cron plugin enqueues it every ten minutes, from the crontab the application
  # starts Oban with; it is the instance's work and names no organisation. Run twice, the
  # second run deletes nothing more.
  use Apiary.Job, scope: :instance, queue: :default, max_attempts: 3

  @impl Apiary.Job
  def perform(_scope, %Oban.Job{}) do
    now = DateTime.utc_now()
    _count = Apiary.Adapters.SeenRequests.purge(now)
    _listings = Apiary.Adapters.Collections.purge_listings(now)
    _item_listings = Apiary.Sources.purge_listings(now)
    _change_request_listings = Apiary.ChangeRequests.Seen.purge_listings(now)
    _sign_ins = Apiary.ConnectedApplications.purge(now)
    _sets = Apiary.Adapters.ConnectionSecrets.delete_unused(now)
    :ok
  end
end

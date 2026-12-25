defmodule Apiary.Stages.DeliveryUnreadable do
  # Raised when a gate `none` approves a stage (`Apiary.Stages`, `approve_none!/4`) and the
  # store cannot read the file of a version that the approval sends to an adapter
  # (`Apiary.Artifacts.Delivery.approved/2`), so the approval is not stored without its
  # send. At a run's end it is handled as `Apiary.Stages.VerdictUnreadable` is: the end
  # rolls back and is tried again later. A member's accept or approval gets
  # `{:error, :store_unavailable}`.
  #
  # Raised too where a run of a stage after Explore is queued for a work item with no
  # target and the store cannot read the `targets.json` of its proposal
  # (`Apiary.WorkItems.WorkItemTarget.settled/2`), so no run is queued without its target.
  @moduledoc false

  defexception message:
                 "a version that the approval sends, or a proposal's targets.json, cannot be read"
end

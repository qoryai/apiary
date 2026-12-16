defmodule Apiary.ChangeRequests.Link do
  # A link of a work item to a change request (`Apiary.ChangeRequests`): one row for each
  # pair. A link is shown and starts nothing.
  #
  # `evidence` is why the pair is linked, the strongest reason that applies: `:member`, a
  # member linked it; `:recorded`, the other system has the ticket linked to the change
  # request; `:address`, the change request's text has the ticket's address; `:key`, its
  # title or one of its texts has the ticket's key. `added_by_id` is the member who linked
  # it, nil for a link that a report made and once the member's account is gone.
  #
  # `removed_at` is when a member removed the link, nil for a link that stands. A link
  # with `removed_at` stays removed whatever the reports say, also once `removed_by_id`,
  # the member who removed it, is nil because the account is gone.
  #
  # The change request that a run opened is linked to that run's work item by
  # `change_requests.work_item_id`, and has no row here for it.
  #
  # A row is of its work item's workspace, held to it by the composite key, and follows
  # the work item to another workspace.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A link of a work item to a change request."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "change_request_links" do
    field :evidence, Ecto.Enum, values: [:member, :recorded, :address, :key]
    field :removed_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :change_request, Apiary.ChangeRequests.ChangeRequest
    belongs_to :added_by, Apiary.Accounts.User
    belongs_to :removed_by, Apiary.Accounts.User

    timestamps(type: :utc_datetime_usec)
  end
end

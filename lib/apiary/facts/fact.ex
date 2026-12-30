defmodule Apiary.Facts.Fact do
  # What an adapter reported about one subject with `POST /v1/work-item-events`
  # (`Apiary.Facts`): one row for each subject, `kind` and `key`.
  #
  # The subject is one of three. A change request: `change_request_id`, with
  # `work_item_id` and `workspace_id` copied from its row for reads, both nil for a
  # change request that no run opened, so a read by work item never finds its records. A
  # work item: `work_item_id` alone. A place: `collection_id` alone, the adapter's
  # collection.
  #
  # `adapter_id` is the adapter that sent the event, nil once the adapter's row is gone.
  # `state` is `:open` or `:cleared`, `summary` the event's line, an adapter's words, and
  # `reported_at` the event's `time`. `comment_author_name`, `comment_text` and
  # `comment_url` are the comment of a `change.review_commented` event, a person's text
  # that is shown as data, and nil for every other kind. `url` is the address of a
  # `ticket.change_linked` event, and nil for every other kind.
  #
  # `failed_checks` is the failed checks of an open `change.checks_failed` record, each a
  # map with `name` and, where the adapter sent one, `log`. It is nil for an event without
  # them, for every other kind, and once the record is cleared. A log is text from outside
  # that can have anything in it, so no query loads the column unless it selects it, and
  # no inspect prints it: `Apiary.Facts.Reader` alone reads it, for a run.
  #
  # `checks` is every check of an open `change.checks_passed` record, each a map with `name`
  # and `state`, `passed` or `no_result`. It is nil for every other kind and once the record
  # is cleared. It can have 1,000 checks, so no query loads the column unless it selects it:
  # `Apiary.Facts.Reader.change_requests/2` alone reads it, for a run.
  #
  # `handled_at` is when a session of a run handled the open record
  # (`Apiary.Stages.Order`), or, for a comment, when a take in took it with the
  # work item (`Apiary.WorkItems.Moves`) or when a run that no member's act sent it to read
  # it (`Apiary.Facts.Comments`), nil until then and again once the record opens again
  # after it was cleared.
  #
  # `handled_by` is when a session of each process handled the open record, by the
  # process's id, as one event can start several (`Apiary.Facts.Reader`): `handled_at`
  # is set once each did. `started_by` is the run and process whose result started the
  # process of a `process.start` record (`Apiary.Facts.MemberStart`), nil for any other.
  #
  # `acted_by_id` and `acted_at` are the member who clicked Run another round on a
  # `change.review_commented` record, and when (`Apiary.Facts.Comments`); nil until a
  # member did, and again once the record opens again after it was cleared.
  # `acted_dispatch_run_id` is the run the comment went to at that act: the run of the
  # `feedback` entry or the escalation's next round that the act queued, or the run that
  # had not ended, which reads it; nil for an act that worked like Request changes, and
  # again once the record opens again. On a change request linked to a work item, it is
  # the run that Start a run queued, nil while that start waits for a run to end. With no
  # act, it is the run that read the comment.
  # `acted_work_item_id` is the work item on whose page the member acted, nil before an
  # act and again once the record opens again.
  #
  # A row with a workspace is of it, and a row with a work item follows the work item to
  # another workspace.
  @moduledoc false
  use Ecto.Schema

  @typedoc "What an adapter reported about one subject, kind and key."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "work_item_facts" do
    field :kind, :string
    field :key, :string
    field :state, Ecto.Enum, values: [:open, :cleared]
    field :summary, :string
    field :reported_at, :utc_datetime_usec
    field :comment_author_name, :string
    field :comment_text, :string
    field :comment_url, :string
    field :url, :string
    field :failed_checks, {:array, :map}, load_in_query: false, redact: true
    field :checks, {:array, :map}, load_in_query: false
    field :handled_at, :utc_datetime_usec
    field :handled_by, :map, default: %{}
    field :started_by, :map
    field :acted_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :adapter, Apiary.Nodes.Node
    belongs_to :change_request, Apiary.ChangeRequests.ChangeRequest
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :collection, Apiary.Adapters.Collection
    belongs_to :acted_by, Apiary.Accounts.User
    belongs_to :acted_dispatch_run, Apiary.Dispatches.DispatchRun
    belongs_to :acted_work_item, Apiary.WorkItems.WorkItem

    timestamps(type: :utc_datetime_usec)
  end
end

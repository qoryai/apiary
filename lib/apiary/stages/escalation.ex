defmodule Apiary.Stages.Escalation do
  # A stage of a work item that waits for a person (`Apiary.Stages`): at `round`, for
  # `cause`, with the `points` a person reads, from the run of the queue `run_id` (nil for
  # the output checks). Each point is `%{"text", "action", "question"?, "fix"?,
  # "missing_type"?, "without_accept"?, "open_findings"?, "findings"?, "severity"?,
  # "return_stage"?, "side_workflow"?}` (`Apiary.Stages.Points`): the run's verdict writes
  # them for `escalate`, and the stage runner writes them for the causes it sets
  # (`Apiary.Stages.Runner`); `return_limit` has the runner's point, then the points of the
  # verdict of the run that reached the limit, or a point for each open blocking finding of
  # the stage, with its `severity`. A `round_limit` point lists those findings in
  # `findings`. The points of a question that a run of a process that starts besides at take
  # in asks have `side_workflow`: it is an escalation `round_limit`, or `escalate` for a
  # session of such a run that ended with that verdict, or its points join those of the
  # escalation that is open (`Apiary.Stages`).
  # `work_item_process_id` is the row of the process whose stage asks
  # (`Apiary.WorkItems.WorkItemProcess`); nil counts for the taken-in row. Open while
  # `resolved_at` is nil, at most one per row. A person resolves it with
  # `resolution`, with their `note` and the ids of the acceptance criteria the note changes,
  # `criteria` (`Apiary.Stages.NoteCriteria`), empty for none.
  #
  # `public_id` is `es_` and sixteen lowercase Crockford base32 characters
  # (`Apiary.PublicId`): the id of the escalation in the run API's notes
  # (`Apiary.Stages.Notes`), which a run's version may have as its `decision`.
  @moduledoc false
  use Ecto.Schema

  @causes [:round_limit, :escalate, :check_failed, :run_stopped, :return_limit]
  @resolutions [:accept, :another_round, :move_back, :switch, :close]
  @prefix "es"

  @typedoc "An escalation of a work item's stage."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "escalations" do
    field :public_id, :string, read_after_writes: true
    field :stage_id, :string
    field :round, :integer
    field :cause, Ecto.Enum, values: @causes
    field :points, {:array, :map}, default: []
    field :resolution, Ecto.Enum, values: @resolutions
    field :note, :string
    field :criteria, {:array, :string}, default: []
    field :resolved_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
    field :work_item_process_id, :binary_id

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :process_version, Apiary.Processes.Version
    belongs_to :run, Apiary.Dispatches.DispatchRun
    belongs_to :resolved_by, Apiary.Accounts.User
  end

  # causes/0 and resolutions/0 are every cause and every resolution.
  @doc false
  @spec causes() :: [atom]
  def causes, do: @causes

  @doc false
  @spec resolutions() :: [atom]
  def resolutions, do: @resolutions

  # prefix/0 is the prefix of an escalation's public id, `es`.
  @doc false
  @spec prefix() :: String.t()
  def prefix, do: @prefix
end

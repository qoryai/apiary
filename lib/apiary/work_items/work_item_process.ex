defmodule Apiary.WorkItems.WorkItemProcess do
  # Where a work item is in one process of its workspace's process file: `process_id`, the
  # process's id (`Apiary.Processes.process_id/2`), and its place there, as
  # `Apiary.WorkItems.WorkItem` keeps it: the stage, its state, the round, the entry of the
  # stage's sequence and of a loop's body, the round each loop ended with, the workflow at
  # the place and when the stage was entered. `ended_at` is when the process ended at
  # its last stage, nil while it goes on: a work item has at most one live row per
  # process, and a start after the end makes a new one. `chain` counts the starts in a
  # row that other processes' results made, up to this one. `start_run_id` is the run of
  # the taken-in row whose session started the process, and `asked` the ids of the
  # questions that session asked, which this row waits on (`Apiary.Stages.row_questions/2`).
  #
  # The take in writes the row of the process it enters, the taken-in row that
  # `Apiary.WorkItems.WorkItem` names in `taken_in_work_item_process_id`
  # (`Apiary.Stages.take_in/3`, `Apiary.Stages.start_at/4`), and a take in again, a move
  # to another workspace and an undo bring it in line with the place
  # (`Apiary.Stages.process_row!/2`): a work item in no stage has none. Each start of
  # another process of a v2 file writes that process's row, which the stage runner steps
  # through the process's stages, as it steps the taken-in row, until the process ends at
  # its last stage (`Apiary.Stages.at_row/2`). The pages read the place
  # from the taken-in row (`Apiary.Stages.at_row/1`).
  # `work_item_id` may be nil, for a process with no work item.
  # A row goes with its work item, and only its `workspace_id` follows the work item to
  # another workspace.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A work item's place in one process."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "work_item_processes" do
    field :process_id, :string
    field :stage_id, :string
    field :stage_state, Ecto.Enum, values: Apiary.Processes.Version.stage_states()
    field :stage_round, :integer
    field :stage_entered_at, :utc_datetime_usec
    field :stage_entry, :integer
    field :loop_entry, :integer
    field :stage_loop_rounds, :map, default: %{}
    field :stage_workflow, :string
    field :ended_at, :utc_datetime_usec
    field :chain, :integer, default: 0
    field :start_run_id, :binary_id
    field :asked, {:array, :string}, default: []

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem

    timestamps(type: :utc_datetime_usec)
  end

  # place_fields/0 is the fields of the place, as `Apiary.WorkItems.WorkItem` carries
  # them.
  @doc false
  @spec place_fields() :: [atom]
  def place_fields,
    do: [
      :stage_id,
      :stage_state,
      :stage_round,
      :stage_entered_at,
      :stage_entry,
      :loop_entry,
      :stage_loop_rounds,
      :stage_workflow
    ]
end

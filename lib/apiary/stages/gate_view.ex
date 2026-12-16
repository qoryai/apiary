defmodule Apiary.Stages.GateView do
  # When a person, by the account id `user_id`, last saw the gate of a work item's process
  # row asking (`seen_at`): its stage at a gate that no run holds. The gate card lists what
  # changed since (`Apiary.Stages.changes_since/4`). One per row and person; it goes with
  # the row and with the account.
  @moduledoc false
  use Ecto.Schema

  @typedoc "When a person last saw a gate asking."
  @type t :: %__MODULE__{}

  @primary_key false
  @foreign_key_type :binary_id
  schema "gate_views" do
    belongs_to :work_item_process, Apiary.WorkItems.WorkItemProcess, primary_key: true
    belongs_to :user, Apiary.Accounts.User, primary_key: true
    field :seen_at, :utc_datetime_usec
  end
end

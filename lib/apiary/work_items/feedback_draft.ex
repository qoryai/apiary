defmodule Apiary.WorkItems.FeedbackDraft do
  # A comment that a person wrote on a stage's outputs and has not sent
  # (`Apiary.WorkItems.Feedback`). Only its author sees it. `public_id` is `fd_` and sixteen
  # lowercase Crockford base32 characters (`Apiary.PublicId`). `take_in` and `stage_id` are
  # where it was written, `stage_id` nil for a work item in no stage. `version` is the output
  # it is on, nil for the whole stage; `spot` the place in that output
  # (`Apiary.WorkItems.Spot`), nil for the whole output; `text` the comment, 1 to 4,000
  # characters; and `change_criterion` whether it lets a run change the criterion of `spot`.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A comment not yet sent."
  @type t :: %__MODULE__{}

  @prefix "fd"

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "feedback_drafts" do
    field :public_id, :string
    field :take_in, :integer
    field :stage_id, :string
    field :spot, :map
    field :text, :string
    field :change_criterion, :boolean, default: false

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :author, Apiary.Accounts.User
    belongs_to :version, Apiary.Artifacts.Version

    timestamps(type: :utc_datetime_usec)
  end

  # prefix/0 is the prefix of a draft's public id, `fd`.
  @doc false
  @spec prefix() :: String.t()
  def prefix, do: @prefix
end

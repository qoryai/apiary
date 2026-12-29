defmodule Apiary.Stages.Session do
  # A session of a run of a stage with `shared_run: true` (`Apiary.Processes.shared_run?/1`):
  # one row for each session the stage runner started in the run (`Apiary.Stages.next_session/2`).
  # `sequence` is Qory Apiary's number for the session in the run, from 1; the claim writes
  # the first, at the run's position (`Apiary.Stages.claim_sessions!/5`). `forager_session`,
  # `state` and `reason` are the session's end as the run reported it, nil until then.
  # `verdict_number` is the number of the run's newest `verdict` version at the step on
  # that end, so the next step reads only a newer one. `response` is the step's result, in
  # the form `next_session/2` returns it: `next` is `session`, with the next session's
  # members, or `end`. A row with a `response` is not written again. A session of a run of
  # a stage without `shared_run` (`Apiary.Stages.claim_sessions!/5`) has no `response`,
  # `state` or `reason`, unless a question to a person follows it (`ask!/2`): its end
  # steps nothing, and the run's end steps the stage. In a run that a member has, it keeps
  # `state` and `reason`, for an end of the run that names none.
  #
  # `draft_version`, `base` and `base_version` are those of the next-session request that
  # reported the session's end, each nil where the request had none: the version of the
  # change request the session worked on, and what the merge of the base after it did
  # (`current`, `merged` or `conflicted`) with the base's version.
  #
  # `source` is what the session ran for: `:stage`, an entry of the run's stage, or
  # `:list`, a process that starts besides at take in
  # (`Apiary.Processes.start_entries/1`), with the process's id as `list_entry_id` and, as
  # `still_open`, whether the requests since the session still showed its entry's fact
  # open and not handled (`Apiary.Stages.Order`). A `:list` session has no place in the
  # stage's sequence: its `stage_entry`, `loop_entry` and `round` are nil. A run has
  # sessions of one source: `:list` in a run of a process that starts besides at take in,
  # else `:stage`.
  #
  # The row with `sequence` 0 is no session: it keeps the answer to the request before the
  # first session (`response`), with `forager_session` 0 and that request's `base` and
  # `base_version`, so a repeat of the request gets the same answer.
  # Every read of a run's sessions leaves it out.
  @moduledoc false
  use Ecto.Schema

  @typedoc "A session of a shared run."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "shared_run_sessions" do
    field :sequence, :integer
    field :forager_session, :integer
    field :stage_entry, :integer
    field :loop_entry, :integer
    field :round, :integer
    field :workflow, :string
    field :state, :string
    field :reason, :string
    field :verdict_number, :integer
    field :response, :map
    field :draft_version, :string
    field :base, :string
    field :base_version, :string
    field :source, Ecto.Enum, values: [:stage, :list], default: :stage
    field :list_entry_id, :string
    field :still_open, :boolean

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :dispatch_run, Apiary.Dispatches.DispatchRun

    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Apiary.Runs.Step do
  @moduledoc """
  One step of a run's host work or of a session's join, such as a fetch, a compose, the
  start of a wall or the push after the last session, folded from its
  `dev.qory.run.step_started` and its `dev.qory.run.step_exited` by `step`, its number in
  the run from 1. A projection: rebuilt from `events`.

  `name`, `kind`, `started_sequence` and `started_at` are the start's, nil until the start
  is folded; `kind` is `fetch`, `compose`, `image`, `build`, `setup`, `join`, `wall`,
  `push`, `machine`, `copy`, `build_join`, `merge`, `commit`, `after`, `app` or `host`,
  nil for any other value.
  A `machine` step is the start of the run's machine, which `qory run` sends after the
  redemption, one line per part of the start. A `copy` step is the copy of the run's work
  back from the wall after its last agent session, which `qory run` sends around the
  session that makes the copy. A `build_join` step is the build of the run's environment
  image, at most one in a run, which Forager writes before the run's first agent session;
  it is no session. A `merge` step brings the run's work up to date with its base, and a
  `commit` step records what an agent session left and checks it: `qory run` may send a
  merge before the first agent session, and after each agent session a commit, a merge
  and the push, in that order. An `after` step is the session's after command, such as the
  full test suite: `qory run` runs it outside every session, between a merge and the push,
  and an earlier Forager ran it before the session's `dev.qory.session.exited`. An `app`
  step is the start of the run's app container between sessions, with the pulls of its
  images. A `host` step is any other host work of `qory run` outside the sessions, such as
  its stop before a session or a hook; its name says what it does.
  `exit_code`, `duration_ms`, `exited_sequence` and `exited_at` are the exit's, nil until
  the exit is folded. `state` is `running` until then, and the exit's `succeeded`,
  `failed` or `cancelled` after. A step whose run's `dev.qory.run.exited` is folded
  without the step's exit is `cancelled` and keeps no exit (`Apiary.Runs.Projector`). The
  step's log lines are the run's log chunks with its number as `step`
  (`Apiary.Runs.Record.step_log/4`).
  """
  use Ecto.Schema

  @typedoc "One step of one run."
  @type t :: %__MODULE__{}

  @states ~w(running succeeded failed cancelled)
  @kinds ~w(fetch compose image build setup join wall push machine copy build_join merge commit after app host)

  @doc "The states a step can be in."
  def states, do: @states

  @doc "The kinds of step kept: every kind of Forager's contract but `container`."
  def kinds, do: @kinds

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "run_steps" do
    field :step, :integer
    field :name, :string
    field :kind, :string
    field :state, :string, default: "running"
    field :exit_code, :integer
    field :duration_ms, :integer
    field :started_sequence, :integer
    field :started_at, :utc_datetime_usec
    field :exited_sequence, :integer
    field :exited_at, :utc_datetime_usec

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :run, Apiary.Runs.Run
  end
end

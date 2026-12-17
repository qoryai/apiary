defmodule Apiary.Harnesses.RunHarness do
  # The harness walk of an explore run of the queue (`Apiary.Harnesses.Walk`), one per run
  # of the queue, written when the run is queued (`Apiary.Dispatches`) and by the walk's
  # job (`Apiary.Harnesses.WalkJob`). The table and its rules are
  # `20261025150000_keep_each_run_s_harness_walk`'s.
  #
  #   * `state`: `:pending` until the job ends, then `:resolved` or `:failed`. A claim
  #     takes no run whose walk is pending.
  #   * `origin`, once resolved: `:file`, the target's harness file, whose harness section
  #     has `extends` or lists modules without it; `:setting`, the harness document of the
  #     most specific level of the stacks (`Apiary.Stacks.Resolution`), its row `stack_id`
  #     and its owner `owner_organisation_id`, the section in `document`; `:builtin`, a
  #     test work item's run, the built-in section (`Apiary.Harnesses.Builtin`) in
  #     `document`, with no stack, owner or link, read only; `:none`, a run with no
  #     workflow queued before such a run ended at its queue
  #     (`Apiary.Harnesses.WalkJob.queue/2`), for which nothing is read.
  #   * `workflow` and `harness_hidden`: the run's workflow and whether its harness is
  #     hidden.
  #   * `access_level`: what the run may do on its target, `:read`, `:write_no_push` (a
  #     writable checkout that has no push credential) or `:write`, the level the walk
  #     resolved; `:read` until it resolves, and for a run with no workflow. The column
  #     has `write-no-push` for `:write_no_push`.
  #   * `target_version`: the version at which the walk read the target's harness file, nil
  #     where it read none.
  #   * `pins`: one `%{"git", "ref", "at"}` per remote source, `at` the version its read
  #     returned, the commit for a public source read from its host, or its `ref` for a
  #     source with no link that the walk does not read.
  #   * `harness_links`: one `%{"grant_id", "adapter_id", "grant_ref", "resources"}` per
  #     link the run reads its harness sources through (`Apiary.Harnesses.entries/1`).
  #   * `failure`, once failed: the code (`Apiary.Harnesses.Walk.failures/0`), with
  #     `failed_source`, the source as shown, nil for none or for a hidden harness;
  #     `failure_rule`, `%{"message", "values"}`, the format rule an `invalid` source
  #     breaks, or `%{"rule" => "fetch", "values"}` with the host, port and seconds of a
  #     public repository's failed read (`too_large`, `source_unreachable`,
  #     `host_not_allowed`, `rate_limited`, `fetch_failed`), or `%{"rule" => "claim",
  #     "values"}` with the address and the ref a claim read, and the cause, host and
  #     port of a read that failed (`ref_missing`, `harness_unreadable`); and, for
  #     `adapter_unavailable` and `adapter_failed`, `failure_adapter`,
  #     the adapter's name then, and `failure_adapter_id`, the adapter (`failed_adapter`),
  #     nil for a walk that failed before walks kept it and once the adapter's row is
  #     gone; a page shows the adapter's title (`Apiary.Adapters.title/1`), else that
  #     name.
  #   * `attempts`: the job's attempts so far.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false
  use Ecto.Schema

  @typedoc "The harness walk of a run of the queue."
  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "run_harnesses" do
    field :state, Ecto.Enum, values: [:pending, :resolved, :failed]
    field :origin, Ecto.Enum, values: [:file, :setting, :builtin, :none]
    field :workflow, :string

    field :access_level, Ecto.Enum,
      values: [read: "read", write_no_push: "write-no-push", write: "write"],
      default: :read

    field :target_version, :string
    field :document, :map
    field :pins, {:array, :map}, default: []
    field :harness_links, {:array, :map}, default: []
    field :harness_hidden, :boolean, default: false
    # The artifact type of the run's plan: `workflows.<workflow>.plan` of the stack file
    # the walk read (`Apiary.Harnesses.Reader.workflow_plan/2`), nil where the stack file
    # sets none or an invalid value, and for a walk that did not read one.
    field :plan_type, :string
    # The access level that the stack file the walk read declares for each workflow of its
    # `workflows`, by name (`Apiary.Harnesses.Reader.workflow_access/2`), unlowered by
    # the stacks' recorded level; nil for a walk made before the column. A run of a stage
    # whose workflows share one run takes the level of its other workflows from it
    # (`Apiary.Stages.run_access/3`).
    field :workflow_levels, {:map, Ecto.Enum},
      values: [read: "read", write_no_push: "write-no-push", write: "write"]

    # The tier of each workflow of the stack file the walk read that names one, by name
    # (`Apiary.Harnesses.Reader.workflow_tiers/1`); nil for a walk made before the column
    # and the built-in harness. A claim runs a session of a workflow it leaves out on
    # `thinking` (`Apiary.Dispatches.RunSettings`).
    field :workflow_tiers, :map

    # The names of the workflows whose entry in the stack the walk read, a stack file or a
    # harness section without `extends`, has `judges: false`
    # (`Apiary.Harnesses.Reader.non_judging/1`): `[]` for none; nil for a walk made before
    # the column, a walk that read no stack and the built-in harness, whose workflows
    # judge. Read by `Apiary.Stages.run_judges?/2` and by `Apiary.Stages.proposal/2`, which
    # takes no track from a verdict that such a workflow pushed.
    field :non_judging_workflows, {:array, :string}

    field :failure, :string
    field :failed_source, :string
    field :failure_rule, :map
    field :failure_adapter, :string
    field :attempts, :integer, default: 0
    # Whether the `ref` of the document's base is a branch, a tag or a commit, as the
    # harness settings chose it (`Apiary.Stacks.Resolution`), nil where not recorded.
    field :ref_kind, Ecto.Enum, values: [:branch, :tag, :commit]
    # When a claim's read of the harness first timed out, met the host's limit on reads or
    # a server error (`Apiary.Dispatches.HarnessReads`), nil for none and after a read
    # that succeeds; `updated_at` is the time of the last such read.
    field :read_failed_at, :utc_datetime_usec

    belongs_to :dispatch_run, Apiary.Dispatches.DispatchRun
    belongs_to :failed_adapter, Apiary.Nodes.Node, foreign_key: :failure_adapter_id
    belongs_to :stack, Apiary.Stacks.Stack
    belongs_to :owner_organisation, Apiary.Organisations.Organisation

    timestamps(type: :utc_datetime_usec)
  end
end

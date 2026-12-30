defmodule Apiary.Dispatches.DispatchRun do
  # A run of the provisioner contract, waiting in its workspace's queue: one queue per
  # workspace, which any node pool of the workspace may claim from, or, while the
  # workspace has no node pool in use, the instance's pool.
  #
  # `run_id` is the run's id, a UUID Qory gives it when it queues the run, unique on the
  # instance: the `run_id` the contract carries, and, once the run is claimed, the run id
  # of the run its claim registered (`Apiary.Runs.Run`, whose `dispatch_run_id` names this
  # row). A run released before its handover, or whose lease lapsed, waits
  # again with the same `run_id`; any other new run is a new row with a new one.
  #
  # `step` is the step the run is for, in the contract's pattern. `take_in` is the take in
  # of the work item the run is for, and `attempt` counts its runs within that take in,
  # from 1 to `of`: the database holds `1 <= attempt <= of`, and one row per work item,
  # take in and attempt.
  #
  # A run of a work item that builds its target's environment image (`builds?/1`) names,
  # as the claim that took it set them, the collection whose environment it builds
  # (`source_collection_id`), the pool that claimed it (`pool_id`) and the collection's
  # `environment_ref` it builds, with `environment_ref_at` the claim, and the CPU
  # architecture it builds for (`environment_arch`, `arch/2` at the claim, nil on an
  # instance with no default machine type for a run with no machine spec), and the
  # prebuild image of that claim (`environment_prebuild_image`), or none. A claim that
  # takes a run which builds nothing clears them. Any other run has no
  # `source_collection_id`, `pool_id`, `environment_ref` or `environment_arch`
  # (`dispatch_runs_step_shape_check`). `build_over_at` is when such a run's build was
  # over, set once: by the transaction that writes the record of the run's
  # `dev.qory.run.built` report, recorded or refused (`Apiary.Dispatches.Built`), by the
  # one that stores its first `dev.qory.session.started` while it has no stored report
  # (`Apiary.Runs.Ingest`), or by its end, which records a report stored and not yet
  # recorded (`Apiary.Dispatches.RunEnd`), whichever comes first; every claim clears it.
  # A run whose build is over builds no more for the runs that wait on it, though it goes
  # on (`Apiary.Environments.held/2`).
  #
  # A run of the step `prebuild` has no work item and no take in: it built the
  # environment of a collection's target for one node pool, before a run built it itself.
  # Each has ended; the lists and pages still read them.
  #
  # `image_requeue` is true for a run queued after the run before it in its take in
  # ended by an exit that found its image missing from the registry, or by a failed build
  # of an image that still serves, with one more attempt in its take in
  # (`Apiary.Dispatches.RunEnd`); false for any other.
  #
  # `state` is `:waiting`, `:claimed`, `:handed_over` or `:ended`. An ended run has its
  # end cause, `end_cause`, and only an ended one has it (`end_causes/0`). `end_detail` is
  # the refusal's code of a run ended `run_refused`, the failure code of a run ended
  # `harness_unresolved`, or `names_<count>` or `bytes_<bytes>` of a run ended
  # `variables_invalid` for the variables of its workspace and target, nil for any other.
  # `queued_at`
  # orders the queue, oldest first.
  #
  # `result_outcome` is what the run gave once Qory reads it as decided
  # (`Apiary.Dispatches.Settle`, `result_outcomes/0`), and `result` the run's result, a
  # JSON object, for a `:proposal` or `:questions` only, until retention clears it
  # (`Apiary.Retention`). Only a run of a work item has an outcome: one ended
  # `run_ended`, once decided, and `:error` for one whose claim could not form it
  # (`Apiary.Dispatches.Handover`). Qory writes both; no changeset casts them
  # (`20261019001000_keep_what_a_run_of_the_queue_gave`).
  #
  # Left out of the documentation at `/docs` (`@moduledoc false`), as the work items are.
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  @typedoc "A run of a workspace's queue."
  @type t :: %__MODULE__{}

  @states [:waiting, :claimed, :handed_over, :ended]
  # The causes a run of the queue, or a dispatch of one, ends for, and where each is named:
  # `released`, the starter's release (release.schema.json); `closed` and `undone`, its
  # work item closed or undone before its handover (refusal.schema.json, 410 gone);
  # `run_ended`, the run ended by its exit after its handover, or by an outcome stored on
  # it before a run of the queue was refused one, and a stale dispatch with its run;
  # `lost`, a handed-over run the liveness check ended, or, from before, a waiting
  # prebuild of a deleted node pool; `collection_ended`, from before, a prebuild whose
  # collection ended before its handover; `superseded`, a waiting run of a stage that its
  # work item left, or whose event is open no more (`Apiary.Dispatches.end_waiting/2`), one
  # that a new process version has no place for (`Apiary.Stages.renew_run/1`), or, from
  # before, a prebuild that another prebuild of its collection, pool and
  # `environment_ref` replaced, or that was still live when runs came to build their environment themselves
  # (`20261205100000_build_the_environment_in_the_run_that_needs_it`);
  # `variables_invalid`, `ticket_gone` and `inputs_invalid`, a claimed run whose claim
  # could not form its run variables, its work item's ticket, or the step's input
  # (`Apiary.Dispatches.Handover`), 410 gone;
  # `prebuilt`, a prebuild handed over that a report of the image it built ended, which
  # no request makes any more; `provider_gone`,
  # `runtime_unserved`, `key_gone` and `model_gone`, a claimed explore run whose model
  # choice its claim could not form: its model provider is gone, fails its integrity code,
  # does not apply to the workspace, has settings that no longer fit the catalogue's entry
  # of its kind or a kind the catalogue no longer has, or has an endpoint address that
  # fails the endpoint rule (`provider_gone`); no longer serves the runtime
  # (`runtime_unserved`); has no key (`key_gone`); or has no model for
  # the run (`model_gone`)
  # (`Apiary.Dispatches.RunSettings`), 410 gone;
  # `secrets_not_allowed`, a claimed run whose gateway may not receive a secret it needs
  # (`Apiary.Gateways.receives_secrets?/2`, `Apiary.Dispatches.Handover`), 410 gone;
  # `run_refused`, a run
  # its gateway refused before it started (`dev.qory.run.refused`), not queued again, with
  # the refusal's code kept as `end_detail` (`Apiary.Dispatches.RunEnd.refused/1`);
  # `build_failed`, a waiting run held for its target's build, whose build failed, or was
  # lost twice, while no node pool had an image for its target (`Apiary.Environments`),
  # with the outcome `error`; `harness_unresolved`, a waiting explore run whose harness
  # walk failed (`Apiary.Harnesses.WalkJob`), with the outcome `error` and the walk's
  # failure code kept as `end_detail`; `target_access_gone`, a claimed run that could not
  # be given access to its target, because the integration that brings in the target no
  # longer reaches it, with the outcome `error`, which no code gives yet;
  # `write_without_work_item`, a claimed run with write access and no work item, so with
  # no branch to limit its push credential to (`Apiary.Runs.RunCredentials`), with the
  # outcome `error`; `shared_access_differs`, a claimed run of a stage whose workflows
  # share one run, whose workflows would run with access levels that one run cannot have,
  # as an update from the harness changed a level after the process was saved
  # (`Apiary.Stages.shared_access/1`), with the outcome `error`; `model_choice_missing`
  # and `too_many_providers`, a claimed run of such a stage whose workflows' model
  # choices no longer fit one run, as a choice, a provider or the harness changed after
  # the process was saved: a workflow with no model choice whose runtime cannot use the
  # provider the run starts on, or more than 6 model providers
  # (`Apiary.Stages.shared_models/1`), with the outcome `error`; `session_key_missing`, a
  # claimed run of such a stage where a workflow's session would have no key in the run:
  # its provider has no model key, or its runtime uses another API of a provider that an
  # earlier workflow uses (`Apiary.Stages.shared_models/1`,
  # `Apiary.Dispatches.RunSettings`), with the outcome `error`;
  # `change_request_unwritable`, a claimed run that names a change request it may not
  # write to (`Apiary.Dispatches.WritableChanges`), with the outcome `error`.
  @end_causes [
    :released,
    :closed,
    :undone,
    :run_ended,
    :lost,
    :collection_ended,
    :superseded,
    :variables_invalid,
    :ticket_gone,
    :inputs_invalid,
    :prebuilt,
    :provider_gone,
    :runtime_unserved,
    :key_gone,
    :model_gone,
    :secrets_not_allowed,
    :run_refused,
    :build_failed,
    :harness_unresolved,
    :target_access_gone,
    :write_without_work_item,
    :shared_access_differs,
    :model_choice_missing,
    :too_many_providers,
    :session_key_missing,
    :change_request_unwritable
  ]

  # What a run of Explore gave once it ended (`Apiary.Explore.Outcome`); `:error` and
  # `:refused` only on runs that ended before Explore's runs pushed artifacts.
  @result_outcomes [:proposal, :questions, :error, :none, :refused]

  # The step of the runs that built a collection's environment for a node pool before a
  # run built it itself: such a run of the queue has ended (the moduledoc).
  @prebuild "prebuild"

  # The contract's step pattern, definitions.schema.json `$defs.step`.
  @step ~r/\A[a-z][a-z_]{0,39}\z/

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "dispatch_runs" do
    field :run_id, Ecto.UUID
    field :step, :string
    field :take_in, :integer
    field :attempt, :integer
    field :of, :integer
    field :state, Ecto.Enum, values: @states, default: :waiting
    field :end_cause, Ecto.Enum, values: @end_causes
    field :end_detail, :string
    field :queued_at, :utc_datetime_usec
    field :environment_ref, :string
    field :environment_ref_at, :utc_datetime_usec
    # The CPU architecture a run that builds builds for, written by its claim with the
    # build (the moduledoc). No changeset casts it.
    field :environment_arch, :string
    field :environment_prebuild_image, :string
    field :build_over_at, :utc_datetime_usec
    field :result_outcome, Ecto.Enum, values: @result_outcomes
    field :result, :map
    field :image_requeue, :boolean, default: false
    # The call to an adapter the run stopped at, nil for none (`Apiary.Adapters.Calls`,
    # `dispatch_runs_adapter_failure_check`): the adapter, the cause, the call's path, and
    # the code of the adapter's refusal for the cause `:refused`. Qory writes them
    # (`Apiary.Adapters.Calls.record_failure/3`); no changeset casts them.
    belongs_to :failed_adapter, Apiary.Nodes.Node, foreign_key: :adapter_failure_id
    # The run's harness walk (`Apiary.Harnesses.RunHarness`), read for a run whose walk
    # failed (`Apiary.WorkItems.Explore`).
    has_one :harness_walk, Apiary.Harnesses.RunHarness
    field :adapter_failure, Ecto.Enum, values: Apiary.Adapters.CallFailure.causes()
    field :adapter_failure_call, :string
    field :adapter_failure_code, :string
    # Where the run is in its work item's process (`Apiary.Processes`): the version it
    # started under, the stage, the round, the entry of the stage's sequence and, inside a
    # loop, the entry of the loop's body, the workflow. Nil for a run the process did not
    # start. No changeset casts them.
    belongs_to :process_version, Apiary.Processes.Version
    # The record of the harness commit the run composes, written at its claim where that
    # is another commit than the one its process version came from
    # (`Apiary.Processes.run_record/1`); nil otherwise.
    field :harness_record, :map
    field :stage_id, :string
    # Whether the stage's sequence in the run's process version has a loop. Not stored:
    # `Apiary.Artifacts.with_sessions/1` sets it for a run with sessions and a process
    # version whose document has the stage; nil is unknown, for any other run.
    field :loop, :boolean, virtual: true
    field :round, :integer
    field :stage_entry, :integer
    field :loop_entry, :integer
    field :workflow, :string
    # The id of the process that starts besides at take in that the run was started for:
    # such a run runs that process's sessions alone, at its work item's stage, and has no
    # `stage_entry`; with no `stage_id` either, it is the run that starts a
    # work item in no stage (`Apiary.Stages.start_run/3`). Nil for every other run. No
    # changeset casts it.
    field :list_entry_id, :string
    # What started the run's process, as the run's documents have them
    # (`ApiaryWeb.Contract.DispatchAnswer`): `trigger`, and `started_by`, `%{"event" =>
    # kind}` for an event and `%{"run" => run_id, "process" => id}` for another process's
    # result; nil for a run that nothing recorded a trigger for. For an event that an
    # adapter reported, `started_by` has the id of its record too, `fact`, which the
    # documents leave out (`Apiary.Facts.Starter`). No changeset casts them.
    field :trigger, Ecto.Enum, values: [:take_in, :event, :feedback, :process, :member]
    field :started_by, :map
    # The row of a process other than the work item's taken-in one that the run steps
    # (`Apiary.WorkItems.WorkItemProcess`, `Apiary.Stages`); nil for a run of the taken-in
    # process. No changeset casts it.
    field :work_item_process_id, :binary_id
    # Whether the run passed over an `event` record of its work item because the base was
    # red (`Apiary.Facts.Base`): such a run did not try that record
    # (`Apiary.Facts.Starter`). No changeset casts it.
    field :held_by_base, :boolean, default: false
    # The stage the run returned its work item to, at the end of a run of an entry with a
    # return key that asked for changes, or, in a loop, asked to go back
    # (`Apiary.Stages.Runner`), or the stage that the `then` of its process moved the work
    # item to; nil for every other run.
    # No changeset casts it.
    field :returned_to, :string
    # The sequence position of the workflow entry whose run asked for changes and returned
    # the work item, written with `returned_to`; nil for every other run. A session of a
    # shared run returns at its entry, which is not the run's `stage_entry`. For a return
    # from a loop's body it is the loop's position. The stage
    # runner counts an entry's returns by it. For a `then`, it is set only where the run's
    # verdict has a `go_back` point, which the stage's runs then read, and counts as no
    # return. No changeset casts it.
    field :returned_entry, :integer
    # When the run returned its work item, written with `returned_to` and never again.
    field :returned_at, :utc_datetime_usec
    # The machine type the run is queued on, and its spec as the provisioner contract
    # writes it, both as they were when the run was queued (`Apiary.MachineTypes.resolve/1`),
    # and whether the type was the default type then: a pool without offers takes such a
    # run. A run queued before machine types has no spec, and its claim reads it as the
    # default type. No changeset casts them.
    field :machine_type, :string
    field :machine_spec, :map
    field :machine_type_was_default, :boolean, default: false
    # Whether the run is a run of Explore, as it was when the run was queued: whether it
    # starts the first workflow of the first stage of its process version
    # (`Apiary.Stages.explore_at_queue/4`).
    field :explore, :boolean
    # The model providers of the run's model choice when the run was queued: the choice's
    # provider, then its fallbacks in their order; empty for a run with none. A claim
    # passes the run while every key of each of them is in cooldown
    # (`Apiary.ModelKeys.claimable/1`). No changeset casts them.
    field :model_provider_ids, {:array, :binary_id}, default: []
    # A run that continues a paused run (`Apiary.Dispatches.Pause`): the paused run of the
    # queue, nil for every other run; at most one run continues a paused run. And, on a
    # paused run whose provider had every key in cooldown when it ended, the earliest end
    # of those cooldowns, nil for every other run. No changeset casts them.
    belongs_to :continues, __MODULE__
    field :paused_until, :utc_datetime_usec
    # The change request that a member named for the run, which its documents list and it
    # may write to (`Apiary.Dispatches.WritableChanges`), nil for none. A run that
    # continues a paused run, or is queued again for its image, has that run's; any other
    # new run has none. No changeset casts it.
    belongs_to :named_change_request, Apiary.ChangeRequests.ChangeRequest
    # On a run that continues a run whose exit paused it with `model_key_switch`, the end
    # of the window after that exit in which Qory Apiary still records the paused run's
    # model keys report (`Apiary.ModelKeys.Report.after_exit_seconds/0`): a claim takes the
    # run only once it has passed (`Apiary.Dispatches.requeue_for_pause/3`). Nil for every
    # other run. No changeset casts it.
    field :report_wait_until, :utc_datetime_usec
    # On a run that continues a run whose verdict asked a person to add variables to its
    # target, the names its agent did not receive when it was queued: a claim takes the
    # run only once it is nil, which a write of the variables sets once the agent receives
    # every name (`Apiary.Dispatches.requeue_for_variables/2`,
    # `Apiary.Dispatches.release_variables/1`). Nil for every other run. No changeset
    # casts it.
    field :waits_for_variables, {:array, :string}
    # The target the run runs in, set at its queue (`Apiary.Dispatches.queue_stage/3`):
    # for a stage run after Explore, one target of its work item, as each target gets a
    # run (`Apiary.Stages`); for any other run, its work item's first target. A requeued
    # run keeps the target of the run before it. Nil for a run with no target. No
    # changeset casts it.
    belongs_to :target, Apiary.Runs.Target

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :source_collection, Apiary.Adapters.Collection
    belongs_to :pool, Apiary.Nodes.Node

    has_many :dispatches, Apiary.Dispatches.Dispatch
    has_one :run, Apiary.Runs.Run
    # The sessions of a run of a stage with `shared_run: true` (`Apiary.Stages.Session`).
    has_many :sessions, Apiary.Stages.Session

    timestamps(type: :utc_datetime_usec)
  end

  # states/0 is every state a run of the queue can be in.
  @doc false
  @spec states() :: [atom]
  def states, do: @states

  # end_causes/0 is every cause a run of the queue, or a dispatch, ends for.
  @doc false
  @spec end_causes() :: [atom]
  def end_causes, do: @end_causes

  # result_outcomes/0 is every outcome a run of the queue can have given.
  @doc false
  @spec result_outcomes() :: [atom]
  def result_outcomes, do: @result_outcomes

  # queue_changeset/2 is the changeset of a new run of the queue: its work item, its step,
  # its take in, its attempt and the attempts it is of, and when it was queued, each
  # within the bounds above, waiting, with a fresh `run_id`. A value the database refuses
  # all the same is an error on its field. The organisation and the workspace are the
  # caller's to put.
  @doc false
  @spec queue_changeset(t, map) :: Ecto.Changeset.t()
  def queue_changeset(%__MODULE__{} = run, attrs) do
    run
    |> cast(attrs, [:work_item_id, :step, :take_in, :attempt, :of, :queued_at])
    |> validate_required([:work_item_id, :step, :take_in, :attempt, :of, :queued_at])
    |> validate_format(:step, @step)
    |> validate_number(:take_in, greater_than_or_equal_to: 1)
    |> validate_number(:of, greater_than_or_equal_to: 1)
    |> validate_number(:attempt, greater_than_or_equal_to: 1)
    |> validate_attempt()
    |> put_change(:run_id, Ecto.UUID.generate())
    |> put_change(:state, :waiting)
    |> check_constraint(:step, name: :dispatch_runs_step_check)
    |> check_constraint(:take_in, name: :dispatch_runs_take_in_check)
    |> check_constraint(:attempt, name: :dispatch_runs_attempt_check)
    |> unique_constraint(:run_id, name: :dispatch_runs_run_id_index)
    |> unique_constraint(:attempt, name: :dispatch_runs_work_item_id_take_in_attempt_index)
    |> foreign_key_constraint(:work_item_id, name: :dispatch_runs_work_item_id_fkey)
  end

  # builds?/1 is whether `run`, a run of a work item, builds its target's environment
  # image: its claim gave it the build (the moduledoc).
  @doc false
  @spec builds?(t) :: boolean
  def builds?(%__MODULE__{step: step, environment_ref: ref}),
    do: step != @prebuild and is_binary(ref)

  # arch/2 is the CPU architecture of the machine `run` runs on, with `default_type` the
  # default machine type a claim read: its machine spec's `arch`, else, for a run queued
  # before machine types, the default type's, nil where there is none. A claim writes it
  # on the run it gives the build (`environment_arch`), and the environment records and
  # the runs held on a build are kept per architecture (`Apiary.Environments`).
  @doc false
  @spec arch(%{machine_spec: map | nil}, Apiary.MachineTypes.MachineType.t() | nil) ::
          String.t() | nil
  def arch(%{machine_spec: %{"arch" => arch}}, _default_type) when is_binary(arch), do: arch
  def arch(%{machine_spec: _no_spec}, %{arch: arch}) when is_binary(arch), do: arch
  def arch(%{machine_spec: _no_spec}, _no_default_type), do: nil

  # prebuild/0 is the step of the runs that built a collection's environment for a node
  # pool before a run built it itself, all ended.
  @doc false
  @spec prebuild() :: String.t()
  def prebuild, do: @prebuild

  # machine_lifetime_minutes/0 is the minutes the slot net gives the machine of a claim
  # whose dispatch keeps no lifetime (`dispatches.machine_lifetime_minutes`): 1470
  # (`Apiary.Dispatches.Slots`). Only a dispatch whose claim ended its run before it
  # registered it has none: the claim inserts the dispatch first, and only a registration
  # keeps a lifetime (`Apiary.Dispatches.Handover.end_claimed/3`). A claim that registers
  # its run gives the lifetime of `Apiary.Dispatches.RunEnd.lifetime_minutes/2`.
  @doc false
  @spec machine_lifetime_minutes() :: pos_integer
  def machine_lifetime_minutes, do: 1470

  # max_machine_lifetime_minutes/0 is the contract's most, 10080, 7 days: the longest
  # lifetime the machine of a claim is given.
  @doc false
  @spec max_machine_lifetime_minutes() :: pos_integer
  def max_machine_lifetime_minutes, do: 10_080

  # At most `of`, in the words Ecto gives a bound.
  defp validate_attempt(changeset) do
    case get_field(changeset, :of) do
      of when is_integer(of) -> validate_number(changeset, :attempt, less_than_or_equal_to: of)
      _of -> changeset
    end
  end
end

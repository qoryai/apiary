defmodule Apiary.Runs.Run do
  @moduledoc """
  A run as the workspace knows it: the projection of the run's events.

  `number` is the run's number, unique in its workspace, from a counter of the workspace's
  runs: the console shows a run by it and uses it in the run's address, "Run 3" at
  `/:org/:workspace/runs/3`. `public_id` is the run's id on the whole server and in the
  API, `rn_` and sixteen characters (`Apiary.PublicId`), by which support and diagnostics
  find a run. The application sets it when it creates the row; the column's default,
  `run_public_id()`, is the same shape.

  `node_run_id` is the node's run id, an external id: the run's id as its node gave it,
  `run_id` and the subject of the run's events in the server contract, unique within the
  workspace. The row is
  created in state `pending` when a run of a workspace's queue is queued, with its number
  and no registration (`queued?/1`), and a claim registers it; when the run registers
  (`Apiary.Runs.Registration`); or by the receiver on the first event of an unknown
  subject. The folded fields are folded
  from the events by the projector, so they can be rebuilt from `events` alone. The
  registration fields (`registered_at`, `registration_labels`, `registration_about`,
  `registration_digest`, `registration_interval_seconds`, `registration_answer_digest`,
  `registration_variables`) are the registration's: written once, when the run registers,
  and kept by a rebuild. A run that registered is projected from sequence 1, which its
  registration stands for (`projected_from/1`). A run that registered through a gateway
  keeps its run key and its attach beside them (`through_gateway?/1`), kept by a rebuild
  as well.
  """
  use Ecto.Schema
  require Ecto.Query

  @typedoc "A run of a workspace."
  @type t :: run()

  # The struct, whose fields include one of a feature the documentation does not differ by
  # (`docs: false`): the run of a workspace's queue a run is. A private type, so the served
  # docs show its name alone.
  @typep run :: %__MODULE__{}

  @states ~w(pending running completed failed cancelled lost paused)
  @ended_states ~w(completed failed cancelled paused)

  # The most a `bigint` holds: the highest number a run can have.
  @max_number 9_223_372_036_854_775_807

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @derive {Phoenix.Param, key: :number}
  schema "runs" do
    field :public_id, :string, read_after_writes: true
    # The run's number in its workspace, from 1, never twice. This release's code takes it
    # from `Apiary.Runs.Number` in the insert's transaction. An insert with no number gets
    # one from the trigger `runs_number_from_counter`, and Ecto reads it back. The console
    # shows a run by it and uses it in the run's address ("Run 3", `/:org/:workspace/runs/3`).
    field :number, :integer, read_after_writes: true
    field :node_run_id, Ecto.UUID

    # The run's target as its labels named it (`Apiary.Lingo.Domain`): the system and the
    # path, kept on the run beside `target_id`, both nil when the labels name none.
    field :target_system, :string
    field :target_path, :string
    field :labels, :map, default: %{}
    # What the run said it is about: `about` of `run.started`, each member as the fold
    # kept it (`Apiary.Runs.Fold`), nil or empty when it said none. A subject is a map
    # with "type" and "ref", and "url" and "title" only when it carried them.
    field :about_kind, :string
    field :about_title, :string
    field :about_subjects, {:array, :map}, default: []
    field :about_details, :map
    # What the run runs, from one `session.started`: its last one that is not bare, else,
    # with only bare sessions, its first (`Apiary.Runs.Fold`): `runtime`, `runtime_version`,
    # `command`, `args`, `dir`, `interactive` and `image`.
    field :runtime, :string
    field :runtime_version, :string
    field :forager_version, :string
    # The version of qory that opened the run, `qory_version` of its `dev.qory.run.started`,
    # folded; null when the start names none.
    field :qory_version, :string
    field :contract_version, :integer
    field :command, :string
    field :args, {:array, :string}, default: []
    field :dir, :string
    field :interactive, :boolean
    # The pseudo-terminal's size: the later by sequence of the `terminal` of that same
    # `session.started` and the last `run.resized` that counts (`Apiary.Runs.Fold`). Null on
    # pipes, and when Forager reported no size.
    field :terminal_cols, :integer
    field :terminal_rows, :integer
    field :host, :string
    field :wall, :string
    field :image, :string

    field :state, :string, default: "pending"
    # The names of the instance's features when the run was claimed or registered
    # (`Apiary.Features.recorded/0`): its requests are checked against these until it
    # has ended (`kept_features/1`, `Apiary.Features.on?/2`). Nil for a run
    # claimed before they were kept, which follows the instance's features, as an ended
    # run does.
    field :features, {:array, :string}
    field :started_at, :utc_datetime_usec
    field :exited_at, :utc_datetime_usec
    field :exit_code, :integer
    field :signal, :string
    field :reason, :string
    field :duration_ms, :integer

    field :last_event_at, :utc_datetime_usec
    # When the last heartbeat counts as heard, by its own time and the clock offset below
    # (`Apiary.Runs.Liveness.heard_at/3`).
    field :last_heartbeat_at, :utc_datetime_usec
    field :elapsed_seconds, :integer
    field :heartbeat_interval_seconds, :integer
    # The smallest arrival less own time over the run's heartbeats, in milliseconds
    # (`Apiary.Runs.Fold`); nil until the first.
    field :clock_offset_ms, :integer

    field :policy_digest, :string
    field :run_configuration_digest, :string
    field :reported_run_configuration_digest, :string

    field :lost_at, :utc_datetime_usec

    # Set by `Apiary.Retention` when it deleted the run's events, or its log bytes alone.
    field :events_pruned_at, :utc_datetime_usec
    field :log_pruned_at, :utc_datetime_usec

    field :event_count, :integer, default: 0
    field :denied_count, :integer, default: 0
    # The secrets found in the run's output and events beyond the 1,000 kept
    # (`Apiary.Runs.LeakedSecrets`).
    field :leaked_secrets_omitted, :integer, default: 0
    field :projected_sequence, :integer, default: 0

    # The cost the run reported: the sum, over its sessions, of the `cost_usd` of each
    # session's last result event (`Apiary.Runs.Fold`, `Apiary.Runs.Sessions`). Null until a
    # result carried one; never zero for "unknown".
    field :cost_usd, :decimal

    # What the run's sessions used, from their `dev.qory.session.exited`
    # (`Apiary.Runs.Fold`), measured over everything behind each session's wall: the
    # highest peak memory, in bytes, and the sum of the CPU time, in milliseconds. Null
    # until a session reported one.
    field :peak_memory_bytes, :integer
    field :cpu_time_ms, :integer
    # The number of the session that paused at the limit of the run's model keys, from its
    # `dev.qory.session.exited` (`Apiary.Runs.Fold`); null while no session paused. The run
    # that continues a paused run resumes this session (`Apiary.Runs.Transcript`).
    field :paused_session, :integer

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :access_key, Apiary.AccessKeys.AccessKey
    # The node of the key the run's registration came with, and the node's instance id it
    # claimed: copied when the run is created and never moved, both nil for a key that names
    # no node.
    belongs_to :node, Apiary.Nodes.Node
    field :node_instance_id, :string
    belongs_to :target, Apiary.Runs.Target

    # The run's registration, as `Apiary.Runs.Registration` stored it: when it registered;
    # its labels, `about` and heartbeat interval as the body sent them (the interval the run
    # is held to, before its heartbeats', `Apiary.Runs.Liveness`); the SHA-256 of
    # the body's bytes, by which a repeat of the same registration is told from another;
    # and the digest of the run configuration it was given, which a repeat is given again.
    # All nil for a run that did not register. Not folded: a rebuild keeps them.
    field :registered_at, :utc_datetime_usec
    field :registration_labels, :map
    field :registration_about, :map
    field :registration_digest, :binary
    field :registration_interval_seconds, :integer
    field :registration_answer_digest, :string

    # The run variables Qory set for a run of a workspace's queue when it registered it,
    # each name with its value (`Apiary.Runs.RunVariables`): given to the run after its run
    # configuration's last member at its attach and at every reload it is answered, under
    # the stored configuration's digest (`Apiary.Runs.Attach`,
    # `Apiary.Runs.Registration.fetch/3`). Written once with the registration and never
    # changed; nil for every other run. Not folded: a rebuild keeps it.
    field :registration_variables, :map

    # The `resume` member of the run configuration of a run of the queue that continues a
    # paused run (`Apiary.Runs.Transcript.resume_at_claim/2`): `"run_id"`, the paused
    # run's id, `"session_id"` and `"path"` of its transcript, and `"runs"`, the paused
    # runs it continues, oldest first (absent for a run claimed before `"runs"` was
    # kept). Written once with the registration and never changed, so every run
    # configuration of the run has the same one; nil for every other run, which starts a
    # new session. Not folded.
    field :resume, :map

    # Whether the run of the queue that registered the run pushed its questions or a
    # proposal during this run, not during an earlier attempt: an artifact version of
    # either type whose `run_id` is the run's `dispatch_run_id`. Not stored: the
    # projector reads it for a pass that folds the run's exit, so `Apiary.Runs.Fold.settle/1`
    # ends such a run that paused completed, with its result and no continuation.
    field :result_pushed, :boolean, virtual: true, default: false

    # Whether the run of the queue that registered the run ended it with the verdict
    # `escalate`, and the run left no question it asked or reopened open
    # (`Apiary.Stages.escalated_at_exit?/1`). Not stored: the projector reads it for a
    # pass that folds the run's exit, so `Apiary.Runs.Fold.settle/1` ends such a run that
    # completed failed. Its exit stays as it was.
    field :escalated, :boolean, virtual: true, default: false

    # The text of the first point of that verdict, for a run that failed so
    # (`Apiary.Stages.escalate_point/1`). Not stored: the run page loads it with the run
    # (`Apiary.Runs.Record`), and it reads as the run's end reason.
    field :escalate_point, :string, virtual: true

    # What that verdict asks a person to add to the run's target's variables
    # (`Apiary.Stages.escalate_variables/1`), `%{names: names, target: target}`, which
    # reads as the run's end reason in place of the first point; nil for none. Not
    # stored: the run page loads it with the run.
    field :escalate_variables, :map, virtual: true

    # The name of the person who freed the run's work item from the member who had it
    # (`freed?/1`, `Apiary.Runs.Cancel.canceller/1`), which reads as the run's end reason;
    # nil for none. Not stored: a page that shows the reason sets it.
    field :freed_by, :string, virtual: true

    # Whether the run stopped on a fault in Qory, or as the provider refused every model
    # key it had (`Apiary.Stages.StopCause.paused_condition/0`): stored failed, it reads
    # Stopped. Not stored: a list selects it with the run.
    field :qory_paused, :boolean, virtual: true, default: false

    # The run settings Qory wrote for a run of a workspace's queue when it registered it
    # (`Apiary.Dispatches.RunSettings`), as its documents have them, with no key, and the
    # model provider of the run's default model provider credential
    # (`provider_connection_id`). The keys the claim stored for the run, at most 6, of
    # one or more providers, are its `model_keys`, rows of `run_model_keys`
    # (`Apiary.Runs.ModelKey`) in the order of the run configuration's `credentials`.
    # Written once with the registration and never changed; nil for every other run, and
    # for an explore run with `factory` or `secrets` off. The provider is nil where no
    # provider was chosen, and becomes nil should its row be deleted. Not folded: a
    # rebuild keeps them.
    field :run_settings, :map
    belongs_to :provider_connection, Apiary.Connections.Connection
    has_many :model_keys, Apiary.Runs.ModelKey, preload_order: [asc: :position]

    # For a run of a stage with `shared_run: true`, the settings of each workflow entry of
    # the stage as the claim read them (`Apiary.Stages.claim_sessions!/5`): by the entry's
    # place, `"0"`, or `"2.1"` for an entry of a loop's body, a map of `"workflow"`,
    # `"time_limit_minutes"`, `"type_settings"` (nil for a domain whose runs have none),
    # `"session_access"` (only where the entry of a shared stage sets `access`),
    # `"model_choice"` and `"model_provider_credential_name"`
    # (`Apiary.Dispatches.RunSettings.build/2`). A run of any other stage that
    # answers from the processes that start besides at take in has the same of the one
    # entry it runs. For a run that answers from them (`Apiary.Stages`), also:
    #   * `"shared_mark"`, true for a run of a stage that its process marks for a
    #     shared run (`shared_run: true`);
    #   * `"list:<id>"`, the same map for the run's process, where the claim kept it, by
    #     the process's id;
    #   * `"list_not_kept"`, where the claim left entries out: each such entry's id with
    #     the code of why, `provider_gone`, `session_key_missing`, `too_many_providers`,
    #     `no_key_slot`, `key_cooling`, `provider_unchecked`, `choice_changed` or
    #     `sign_in_due`. No session of the run starts for such an entry.
    # Written by the claim; nil for every other run. Not folded: a rebuild keeps it.
    field :session_settings, :map

    # The run's outcome, as its starter gave it (`Apiary.Runs.Outcome`): its state,
    # `succeeded`, `failed` or `cancelled`, and its reason, nil when it gave none; the
    # `time` its body was built at, on the starter's clock; when this server took it; and
    # the SHA-256 of the body's bytes. A repeat, the same state and reason again, changes
    # none of them. All
    # nil for a run that was given none. Not folded: a rebuild keeps them, and the fold
    # reads them, so the outcome decides `state` and `reason` whenever it arrives
    # (`Apiary.Runs.Fold`).
    field :outcome_state, :string
    field :outcome_reason, :string
    field :outcome_time, :utc_datetime_usec
    field :outcome_received_at, :utc_datetime_usec
    field :outcome_digest, :binary

    # What the run's `dev.qory.run.exited` said, folded and kept beside an outcome, which
    # decides `state` and `reason` once there is one: the state the exit means
    # (`Apiary.Runs.Fold.exit_state/2`), Forager's reason, and, only with the reason
    # `outputs_invalid`, the names of the outputs that failed qory's check; and the side
    # of the harness module that wrote the run's fault, `qory` or `workspace`
    # (`Apiary.Stages.StopCause`). Nil until an exit is folded; `exit_outputs` nil for an
    # exit that names none, `exit_fault_from` for an exit with no fault.
    field :exit_state, :string
    field :exit_reason, :string
    field :exit_outputs, {:array, :string}
    field :exit_fault_from, :string

    # When the run's `dev.qory.run.refused` said it did not start, folded, and nil once an
    # exit decides over it, in whichever order the two are folded. The outcome leaves it as
    # it is: a run refused and then given an outcome still never started.
    field :refused_at, :utc_datetime_usec

    # A run that goes through a gateway (`Apiary.Runs.Registration`, `Apiary.Runs.Attach`):
    # the gateway its node's choice resolved to at its registration, nil should the
    # gateway's row be purged; the exact bytes of its run key's payload and its signature,
    # so a repeat is given the same run key, when the run key was made and the end of its
    # attach window; and, once the gateway attached it, when, the heartbeat interval it
    # announced, which the run is held to, the digest of the run configuration it was
    # given, which a repeat of the attach is given again, and the instance id of the
    # gateway that attached it, the one instance that may attach it again and send for it
    # (`Apiary.Runs.Sender`), nil until it is known. All nil for a direct run. Not folded: a
    # rebuild keeps them. The run key's payload and signature are redacted when a run is
    # inspected, so a log of a run never holds what its run key is assembled from.
    belongs_to :gateway, Apiary.Nodes.Node
    field :run_key_payload, :binary, redact: true
    field :run_key_signature, :binary, redact: true
    field :run_key_issued_at, :utc_datetime_usec
    field :attach_by, :utc_datetime_usec
    field :attached_at, :utc_datetime_usec
    field :attach_interval_seconds, :integer
    field :attach_answer_digest, :string
    field :gateway_instance_id, :string
    # A run registered with a run code (`Apiary.Runs.RunCode`), in place of a run key:
    # the code's SHA-256, never the code; when the code expires, 15 minutes after the
    # claim; what its run key grants, fixed at the claim; and the public key that redeemed
    # the code first, nil until then. Until the redemption the run has no run key
    # payload, its `run_key_issued_at` is the claim and its `attach_by` the code's
    # expiry; the redemption sets the run key's four fields and the public key together.
    # All nil for every other run. Not folded: a rebuild keeps them.
    field :run_code_sha256, :binary, redact: true
    field :run_code_expires_at, :utc_datetime_usec
    field :run_code_grant, :map
    field :run_code_public_key, :binary
    # For such a run: the timestamp of the proof of the newest accepted redemption of its
    # code, the first or a retry, in Unix seconds; a retry by the same public key needs a
    # newer one. Nil until the first redemption.
    field :run_code_proof_timestamp, :integer
    # For such a run: its documents, encoded at the claim, which every redemption of its
    # code answers byte for byte. Nil for every other run. Not folded.
    field :run_documents, :binary
    # With the `registry` feature: the SHA-256 of the registry credential the secrets
    # request sealed for the run's gateway last (`Apiary.Registry.Credential`), never the
    # credential; nil until then. Not folded: a rebuild keeps it.
    field :registry_credential_sha256, :binary, redact: true
    # For a run that builds its environment image: the SHA-256 of its second registry
    # credential, the one that may push (`Apiary.Registry.Credential`), as above.
    field :registry_build_credential_sha256, :binary, redact: true

    # The run of a workspace's queue this run is, set when its claim registers it, unique;
    # nil for every other run.
    belongs_to :dispatch_run, Apiary.Dispatches.DispatchRun
    # For such a run: `released_at`, when its starter released it after the handover,
    # which the run reads as cancelled with the reason `released` (`Apiary.Runs.Fold`).
    # Nothing writes it since a release after the handover is refused (`machine_exists`);
    # a run released before that keeps it. `backstop_at`, set at its attach: when the run
    # is lost should it have no exit by then (`Apiary.Runs.Liveness`); a run of the queue
    # takes no outcome. Nil for every other run. Not folded: a rebuild keeps them.
    field :released_at, :utc_datetime_usec
    field :backstop_at, :utc_datetime_usec
    # For such a run: when the lost-run check ended it for 600 s without a heartbeat and
    # moved its `backstop_at` back to the end of that silence (`Apiary.Dispatches.RunEnd`).
    # Nil for every other run. Not folded: a rebuild keeps it.
    field :silenced_at, :utc_datetime_usec
    # A run a node pool's claim registered whose machine never started it
    # (`Apiary.Dispatches.Handover.fail_start/3`): why, `start_failure`, one of
    # `start_failures/0`, and when, `start_failed_at`, set together; and the dispatch
    # whose claim registered it, `dispatch_id`, nil once the dispatch is deleted. The run
    # reads as failed with `start_failure` as its reason (`Apiary.Runs.Fold.settle/1`).
    # Nil for every other run. Not folded: a rebuild keeps them.
    field :start_failure, :string
    field :start_failed_at, :utc_datetime_usec
    belongs_to :dispatch, Apiary.Dispatches.Dispatch
    # For such a run, not a prebuild: the image its attach gave it, the image recorded for
    # its target and its machine's architecture (`Apiary.Environments.image_for/3`), named at the top level of
    # every run configuration it is answered from then on
    # (`Apiary.Policy.ComposedConfiguration`). Nil for a run given none, and for every
    # other run. Not folded: a rebuild keeps it.
    field :configured_image, :string
    # Set at its attach, for every run that attaches: what the run started in, which its
    # reloads carry as the gateway checks it (`Apiary.Policy.ComposedConfiguration`).
    # `started_image_from` is `top_level`, the image beside the `security_policy`, the one
    # in `configured_image`; or `none`, the machine's default image. `policy`, the image
    # the `security_policy` set, is only on runs that attached while a run could start
    # in its policy's image. `started_image` is the image, nil for `none`. Both nil for a
    # run that did not attach, whose reloads are answered as they were. Not folded.
    field :started_image_from, :string
    field :started_image, :string

    # A member's cancel (`Apiary.Runs.cancel/2`): when they pressed Cancel run, and who,
    # nil once their account is deleted. From that moment the run changes nothing more
    # (`cancel_requested?/1`), whatever its exit. Nil for every other run, but for one of a
    # work item freed from the member who had it (`member_since`): who freed it, with no
    # time, as what that run gave counts. Not folded: a rebuild keeps them.
    field :cancel_requested_at, :utc_datetime_usec
    belongs_to :cancel_requested_by, Apiary.Accounts.User

    # A run that a member has in a program on their computer, in place of a machine: the
    # member, nil once their account's row is gone; when they took it, nil for every other
    # run; and the program, such as `claude`. Its access key is that of the computer
    # (`access_key_id`). Such a run has no node, no gateway, no registration, no run key,
    # no run code and no deadline of a machine's run, which the database checks
    # (`runs_member_check`). Not folded: a rebuild keeps them.
    belongs_to :member, Apiary.Accounts.User
    field :member_since, :utc_datetime_usec
    field :member_program, :string

    has_many :events, Apiary.Runs.Event
    has_many :log_chunks, Apiary.Runs.LogChunk
    has_many :connections, Apiary.Runs.Connection

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Every state a run can be in: pending, running, completed, failed, cancelled, lost and
  paused. The `CHECK` on the column allows these seven and no other.
  """
  def states, do: @states

  @doc "The states of a run that has not ended: the workspace counts these as alive."
  def alive_states, do: ~w(pending running)

  @doc """
  The states of a run that has ended: completed, failed, cancelled and paused. No start or
  heartbeat brings such a run back (`Apiary.Runs.Fold`). A lost run has ended only once it
  has its exit or is lost for good (`ended?/2`).
  """
  def ended_states, do: @ended_states

  @doc """
  Whether `run` has ended at `at`: its state is one of `ended_states/0`, or it is lost and
  either has its exit (`exited_at`) or is lost for good (`lost_for_good?/2`). A lost run
  that has neither can still be revived by a heartbeat or a start.
  """
  @spec ended?(t() | map(), DateTime.t()) :: boolean()
  def ended?(run, at \\ DateTime.utc_now())
  def ended?(%{state: state}, _at) when state in @ended_states, do: true

  def ended?(%{state: "lost"} = run, at),
    do: match?(%DateTime{}, Map.get(run, :exited_at)) or lost_for_good?(run, at)

  def ended?(_run, _at), do: false

  @doc """
  Whether a lost run is lost for good at `at`: no heartbeat or start revives it
  (`Apiary.Runs.Fold`). The lost-run check ended it for its silence (`silenced_at`); `at`
  is past its `backstop_at` (`Apiary.Runs.Liveness.past_backstop?/2`); or its gateway never
  attached it and `at` is past its `attach_by`, the end of its attach window: nobody sends
  for a run before its attach, and the attach is refused after the window
  (`Apiary.Runs.Attach`).
  """
  @spec lost_for_good?(t() | map(), DateTime.t()) :: boolean()
  def lost_for_good?(run, %DateTime{} = at),
    do:
      match?(%DateTime{}, Map.get(run, :silenced_at)) or
        Apiary.Runs.Liveness.past_backstop?(run, at) or
        attach_closed?(run, at)

  @doc """
  `ended?/2` negated, as a query's condition on the run, the query's first binding: the
  run has not ended at `at`.
  """
  @spec not_ended(DateTime.t()) :: Ecto.Query.dynamic_expr()
  def not_ended(%DateTime{} = at) do
    Ecto.Query.dynamic(
      [r],
      r.state not in ^@ended_states and
        not (r.state == "lost" and
               (not is_nil(r.exited_at) or not is_nil(r.silenced_at) or
                  (not is_nil(r.backstop_at) and r.backstop_at < ^at) or
                  (is_nil(r.attached_at) and not is_nil(r.attach_by) and r.attach_by < ^at)))
    )
  end

  @doc """
  kept_features/1 is the names of the features `run` was claimed or registered with
  (`features`) until it has ended (`ended?/2`); nil once it has ended, or for a run that
  kept none, so its requests follow the instance's features (`Apiary.Features.on?/2`).
  """
  @spec kept_features(t() | map() | nil) :: [String.t()] | nil
  def kept_features(%{} = run), do: if(ended?(run), do: nil, else: Map.get(run, :features))
  def kept_features(nil), do: nil

  @doc """
  Whether the run waits in its workspace's queue for a machine: pending, a run of the
  queue (`dispatch_run_id`) with no node and no registration, as it was written when it
  was queued. The pages show it as queued, which is no stored state: the claim that
  takes it registers it, and it stays pending until it starts.
  """
  @spec queued?(t() | map()) :: boolean()
  def queued?(%{state: "pending", dispatch_run_id: id, node_id: nil, registered_at: nil})
      when is_binary(id),
      do: true

  def queued?(_run), do: false

  @doc """
  `queued?/1` as a query's condition on the run, the binding named `:run`.
  """
  @spec queued_condition() :: Ecto.Query.dynamic_expr()
  def queued_condition,
    do:
      Ecto.Query.dynamic(
        [run: r],
        r.state == "pending" and not is_nil(r.dispatch_run_id) and is_nil(r.node_id) and
          is_nil(r.registered_at)
      )

  # member?/1 is whether a member has the run in a program on their computer, in place of a
  # machine (`member_since`): it has no node, no gateway, no events and no heartbeat.
  @doc false
  @spec member?(t() | map()) :: boolean()
  def member?(%{member_since: %DateTime{}}), do: true
  def member?(_run), do: false

  # freed?/1 is whether the run of a member (`member?/1`) ended as a person freed its work
  # item from them: `cancel_requested_by_id` is that person, with no `cancel_requested_at`,
  # as nobody cancelled the run. False once that person's row is gone.
  @doc false
  @spec freed?(t() | map()) :: boolean()
  def freed?(%{cancel_requested_at: nil, cancel_requested_by_id: id} = run) when is_binary(id),
    do: member?(run)

  def freed?(_run), do: false

  @doc """
  Whether a claim or a registration wrote the run: it has a registration time or a node.
  The record of a run of the queue that no claim registered, waiting or ended while it
  waited (`queued?/1`), has neither. A reader of "the run a claim registered" for a run
  of the queue reads only such a run (`registered/0`).
  """
  # Or a member took it (`member?/1`): it has the time they took it.
  @spec registered?(t() | map()) :: boolean()
  def registered?(%{registered_at: %DateTime{}}), do: true
  def registered?(%{node_id: id}) when is_binary(id), do: true
  def registered?(run), do: member?(run)

  @doc """
  The runs `registered?/1` is true of, as a query to read or join from.
  """
  @spec registered() :: Ecto.Query.t()
  def registered do
    import Ecto.Query, only: [from: 2]

    from r in __MODULE__,
      where: not is_nil(r.registered_at) or not is_nil(r.node_id) or not is_nil(r.member_since)
  end

  @doc """
  The state the pages show: `queued` for a queued run (`queued?/1`), else the run's
  `state`.
  """
  @spec shown_state(t() | map()) :: String.t()
  def shown_state(run), do: if(queued?(run), do: "queued", else: run.state)

  @doc "Every state the pages show: `queued`, then the seven stored states (`states/0`)."
  def shown_states, do: ["queued" | @states]

  @doc """
  The run's number in the form that texts show it, "#15", from the run or from its
  number. The number is unique in the run's workspace.
  """
  @spec number_ref(t() | %{number: pos_integer()} | pos_integer()) :: String.t()
  def number_ref(%{number: number}), do: number_ref(number)
  def number_ref(number) when is_integer(number), do: "#" <> Integer.to_string(number)

  @doc "The states of a run that ended well: completed, its outcome a success."
  def ended_well_states, do: ~w(completed)

  @doc """
  The states of a run that was stopped before it said how it went: cancelled, by a person,
  by a rule such as its time limit, or because its work was no longer needed.
  """
  def cancelled_states, do: ~w(cancelled)

  @doc """
  The states of a run that ended badly: failed and lost. The five families, alive, ended
  well, cancelled, paused and ended badly, are `Apiary.Runs.Filters.families/0`.
  """
  def ended_badly_states, do: ~w(failed lost)

  @doc """
  The states of a run that paused: its gateway ended it with the reason
  `model_key_limit`, as every model key it had was at its limit, or `model_key_switch`,
  as the provider refused a key while the run has another usable key or the key's sign-in
  is renewing, and its work
  goes on in the run that continues it, which the end of the paused run queues. Not a failure, and
  never a person's cancel.
  """
  def paused_states, do: ~w(paused)

  @doc """
  The reason in the `end` of each `202` to a run's batches once a member cancelled it
  (`Apiary.Runs.cancel/2`): its gateway ends it `cancelled` with this reason. A
  starter's outcome may not have it (`Apiary.Runs.Outcome.reserved_reasons/0`).
  """
  def cancel_reason, do: "cancelled_by_member"

  @doc """
  Whether a member cancelled the run (`Apiary.Runs.cancel/2`): its `cancel_requested_at`
  is set. From then the run changes nothing more, whatever its state or its exit: each
  request of the run that writes fails, and what the run pushed does not count for its
  stage. The one check of the mark, which each route of the run calls.
  """
  @spec cancel_requested?(t() | map() | nil) :: boolean()
  def cancel_requested?(%{cancel_requested_at: %DateTime{}}), do: true
  def cancel_requested?(_run), do: false

  @push_failures ~w(push_head_changed push_refused push_not_recorded)

  @doc """
  The reasons of a run that ended as its push of its work failed: the target's branch
  changed outside the run, the target refused the push, or the push was not recorded.
  """
  @spec push_failures() :: [String.t()]
  def push_failures, do: @push_failures

  @doc """
  Whether the versions the run wrote count for nothing: a member cancelled the run
  (`cancel_requested?/1`), or it ended with a reason of `push_failures/0`. Such a version
  stays, marked, and counts for no stage.
  """
  @spec versions_not_counted?(t() | map() | nil) :: boolean()
  def versions_not_counted?(%{reason: reason}) when reason in @push_failures, do: true
  def versions_not_counted?(run), do: cancel_requested?(run)

  @doc """
  The run whose versions count for nothing (`versions_not_counted?/1`), of the run of the
  queue whose id is the field `field` of the named binding `binding` of the outer query: a
  subquery for `exists/1`, for a condition on what that run of the queue wrote. Reads one
  row by the unique index on `dispatch_run_id`, so a query with it scans no runs.
  """
  @spec not_counted_dispatch_run(atom(), atom()) :: Ecto.Query.t()
  def not_counted_dispatch_run(binding, field) when is_atom(binding) and is_atom(field) do
    import Ecto.Query, only: [from: 2]

    from r in __MODULE__,
      where:
        r.dispatch_run_id == field(parent_as(^binding), ^field) and
          (not is_nil(r.cancel_requested_at) or r.reason in @push_failures),
      select: 1
  end

  @doc """
  The ids of the model providers whose keys the session number `session` of `run` runs on:
  those of a key group (`Apiary.ModelKeys.Group`), the rows of one key group identity
  (`Apiary.ModelKeys.Group.identity/1`), chain and API among the run's keys. Session 1
  runs on the group of the run's default model provider credential: the provider of the
  run's model choice (`provider_connection_id`) first, then the other providers of that
  group's keys. A later session, and a session 1 of a run of a process that starts
  besides at take in, runs on the group of the run's key whose name is that
  session's `model_provider_credential_name` in `session_settings`, that key's provider
  first, else on the default model provider credential's group. For a nil `session`, not
  known, every provider of the run's keys (`Apiary.Runs.ModelKey`). None for a run with no
  key. The end of a paused run, with `session` the session that paused (`paused_session`),
  keeps the earliest end of a cooldown among the keys of these providers alone as
  `dispatch_runs.paused_until` of the run's run of the queue, and the run that continues
  it waits for them. A run whose session 1 runs on the machine's local model provider
  credential has no default model provider credential, so session 1 has no provider and
  runs on none. Reads the run's key rows, unless `model_keys` is loaded, and its sessions,
  as Apiary.Stages.session_rows_by_dispatch_run/1 reads them.
  """
  @spec session_provider_ids(t() | map(), pos_integer() | nil) :: [Ecto.UUID.t()]
  def session_provider_ids(run, nil) do
    run
    |> Apiary.Runs.ProviderCredential.rows()
    |> Enum.map(& &1.connection_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] -> start_provider_ids(run)
      ids -> ids
    end
  end

  def session_provider_ids(run, session) when is_integer(session) do
    rows = Apiary.Runs.ProviderCredential.rows(run)

    with true <- session > 1 or Apiary.Stages.list_session?(run, session),
         name when is_binary(name) <- Apiary.Stages.session_credential(run, session),
         %{connection_id: id} = row when is_binary(id) <- Enum.find(rows, &(&1.name == name)) do
      Enum.uniq([id | group_provider_ids(rows, row)])
    else
      _start -> start_provider_ids(run)
    end
  end

  defp start_provider_ids(%{provider_connection_id: id} = run) when is_binary(id) do
    rows = Apiary.Runs.ProviderCredential.rows(run)

    case Enum.find(rows, & &1.default_credential) do
      nil -> [id]
      row -> Enum.uniq([id | group_provider_ids(rows, row)])
    end
  end

  defp start_provider_ids(_run), do: []

  # The providers of the keys of the key group of the key row `row`, in the rows' order,
  # grouped as the run configuration groups them (`ProviderCredential.key_groups/2`). A
  # provider row that fails its integrity code (`Apiary.Connections.intact?/1`) is left out
  # of the map, so its rows have no key group identity.
  defp group_provider_ids(rows, row) do
    ids = rows |> Enum.map(& &1.connection_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    providers =
      Ecto.Query.from(c in Apiary.Connections.Connection, where: c.id in ^ids)
      |> Apiary.Repo.all()
      |> Enum.filter(&Apiary.Connections.intact?/1)
      |> Map.new(&{&1.id, &1})

    rows
    |> Apiary.Runs.ProviderCredential.key_groups(providers)
    |> Enum.find([], &(row in &1))
    |> Enum.map(& &1.connection_id)
    |> Enum.reject(&is_nil/1)
  end

  @doc "Whether the run paused (`paused_states/0`)."
  @spec paused?(t() | map()) :: boolean()
  def paused?(%{state: "paused"}), do: true
  def paused?(_run), do: false

  @doc """
  The days a lost run counts as lost recently, from its `lost_at`: the Overview lists it
  that long, and retention prunes nothing of it before (`Apiary.Retention`), so the record
  a gateway kept through a shorter outage still finds the run.
  """
  def lost_days, do: 7

  @doc """
  Why a run a node pool's claim registered never started (`start_failure`):
  `machine_not_made`, its pool's starter released its dispatch; `lease_lapsed`, the
  dispatch's lease lapsed before its handover; `machine_stopped`, the machine's log
  arrived before the machine redeemed the run's code. The `CHECK` on the column allows
  these three and no other.
  """
  def start_failures, do: ~w(machine_not_made lease_lapsed machine_stopped)

  @doc """
  Whether the run was refused at its start and never started: failed with no exit time, as
  the fold stores a `dev.qory.run.refused` (`Apiary.Runs.Fold`), its `reason` the refusal's
  code, if it gave one. An exit decides over a refusal, so a run with an exit time is not,
  and so does its starter's outcome, so a run given one is not either. A run whose
  machine never started it (`start_failure`) is failed with no exit time too, its
  `reason` that cause, and reads the same.
  """
  @spec refused?(t() | map()) :: boolean()
  def refused?(%{state: "failed", exited_at: nil} = run),
    do: is_nil(Map.get(run, :outcome_state))

  def refused?(_run), do: false

  @doc """
  Whether the run's state is its starter's outcome and says something other than its exit
  did: given an outcome, and either no exit folded yet, or one whose state differs
  (`exit_state`). A run whose outcome agrees with its exit reads as the exit alone, and so
  does one whose exit was folded before `exit_state` was kept, which has none.
  """
  @spec outcome_differs?(t() | map()) :: boolean()
  def outcome_differs?(%{outcome_state: outcome} = run) when is_binary(outcome) do
    case Map.get(run, :exited_at) do
      nil ->
        true

      _exited_at ->
        exit_state = Map.get(run, :exit_state)
        not is_nil(exit_state) and exit_state != Map.get(run, :state)
    end
  end

  def outcome_differs?(_run), do: false

  @doc """
  Whether the run's agent ended it with the verdict `escalate`, so the fold stored it
  failed while its exit says completed (`Apiary.Runs.Fold`): a run of a workspace's queue
  (`dispatch_run_id`), with no starter's outcome, failed with a completed exit and no
  reason.
  """
  @spec escalated_end?(t() | map()) :: boolean()
  def escalated_end?(
        %{state: "failed", exit_state: "completed", reason: nil, dispatch_run_id: id} = run
      )
      when is_binary(id),
      do: is_nil(Map.get(run, :outcome_state))

  def escalated_end?(_run), do: false

  # Never attached, and past the end of its attach window: strictly, as the attach's
  # refusal and the lost-run check count it.
  defp attach_closed?(run, at) do
    case {Map.get(run, :attached_at), Map.get(run, :attach_by)} do
      {nil, %DateTime{} = attach_by} -> DateTime.compare(at, attach_by) == :gt
      _attached_or_none -> false
    end
  end

  @doc """
  Whether the run goes through a gateway: its registration was given a run key, whatever
  has become of the gateway since.
  """
  # A run registered with a run code (`Apiary.Runs.RunCode`) goes through a gateway
  # before its code is redeemed too, with no run key payload until then.
  @spec through_gateway?(t() | map()) :: boolean()
  def through_gateway?(%{run_key_payload: payload}) when is_binary(payload), do: true
  def through_gateway?(%{run_code_sha256: hash}) when is_binary(hash), do: true
  def through_gateway?(_run), do: false

  @doc """
  The sequence a run's projection starts from: 1 for a run that registered, whose
  registration stands for the record's sequence 1, `dev.qory.run.registered`, which is
  never posted, as the ping did before it; 0 for a run its batches created.
  """
  @spec projected_from(map) :: 0 | 1
  def projected_from(%{registered_at: %DateTime{}}), do: 1
  def projected_from(_run), do: 0

  @doc "new_public_id/0 is a fresh `public_id` for a run: `rn_` and 16 characters."
  @spec new_public_id() :: String.t()
  def new_public_id, do: Apiary.PublicId.generate("rn")

  @doc """
  parse_number/1 reads a run's number as an address carries it: `{:ok, number}` for digits
  with no leading zero, from 1 up to #{@max_number}, the most a `bigint` holds; `:error`
  for anything else, a sign, a space, `#` and `rn_…` among them.
  """
  @spec parse_number(term) :: {:ok, pos_integer} | :error
  def parse_number(value) when is_binary(value) do
    with true <- Regex.match?(~r/\A[1-9][0-9]{0,18}\z/, value),
         number when number <= @max_number <- String.to_integer(value) do
      {:ok, number}
    else
      _other -> :error
    end
  end

  def parse_number(_value), do: :error

  @doc "public_id?/1 says whether `value` is a run's `public_id` in shape, `rn_…`."
  @spec public_id?(term) :: boolean
  def public_id?(value), do: Apiary.PublicId.valid?("rn", value)
end

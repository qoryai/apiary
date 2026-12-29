defmodule Apiary.Dispatches.RunEnd do
  @moduledoc false

  # The end of a run of the queue once it was handed over (`Apiary.Dispatches.DispatchRun`,
  # `:handed_over`), with its dispatches and the slot its dispatch holds. The run registered
  # for it (`Apiary.Runs.Run`, whose `dispatch_run_id` names it) ends in one of four ways,
  # and the first to come decides the end cause:
  #
  # - its exit once folded, whatever its state: `run_ended`, by the projection that folded
  #   it, right after its pass (`run_ended/1`, from `Apiary.Runs.Projector`). A run ended
  #   so has what it gave stored on the run of the queue in the
  #   same transaction (`Apiary.Dispatches.Settle`), read from the artifacts it pushed.
  #   No outcome is given to a run of the queue (`Apiary.Runs.Outcome` refuses
  #   one); a run that has an outcome given before that rule ends
  #   `run_ended` as by its exit;
  # - its gateway's refusal, once folded (`refused/1`, from `Apiary.Runs.Projector`):
  #   `run_refused`. The run did not start
  #   (`dev.qory.run.refused`), so no retry can help: it is not queued again, and the
  #   refusal's code is kept as `end_detail`. The registered run stays failed with that
  #   code as its reason (`Apiary.Runs.Fold`). A refusal that comes after an exit or any
  #   other end changes nothing;
  # - the lost-run check (`lose/3`, from `Apiary.Runs.Liveness`): `lost`, for a run its
  #   gateway never attached by its `attach_by`, or with no exit by its `backstop_at`
  #   (**The backstop**). The check
  #   marks the registered run lost by its rules first; this ends the run of the queue. It
  #   also ends `lost` an attached run with no exit whose last heartbeat, or its attach
  #   when it has none, is more than `silence_seconds/0` (600) before `now` (**silent**):
  #   with the gateway down, no exit reaches Qory Apiary, and the end frees the slot. A
  #   silent run is lost for good: its state is set `lost` (`lost_at` kept where it has
  #   one) and its `backstop_at` moved back to the end of its silence, so no later
  #   heartbeat or start revives it (`Apiary.Runs.Liveness`), with `silenced_at` set to
  #   when it ended; a run already past its backstop keeps it. It also ends, `run_ended`,
  #   one whose exit came and whose end was not written, should a projection have stopped
  #   between its pass and its end, and one whose exit its projection skipped unfolded
  #   (`Apiary.Runs.Projector`). A run whose refusal was folded and whose end was not
  #   written ends `run_refused` the same way;
  # - its machine's log, when it arrives before the machine redeemed the run's code
  #   (`machine_stopped/1`, from `Apiary.Dispatches.MachineLogs`): `lost`, as the lost-run
  #   check ends it at the code's expiry, at once. The registered run fails,
  #   `machine_stopped` (`runs.start_failure`), where the check would mark it lost; the
  #   check ends `lost` such a run whose end was not written.
  #
  # A run that a member has in a program on their computer (`Apiary.Runs.Run.member?/1`)
  # has no gateway and no machine, so none of the four ends it: its program says how it
  # ended, and that is its exit (`member_ended/3`), `run_ended`; or the member leaves it,
  # `released`, and its stage waits for a machine (`member_left/3`); or its work item
  # closes, `closed` (`member_closed/2`).
  #
  # **A build.** A run that builds its target's environment image
  # (`Apiary.Dispatches.DispatchRun.builds?/1`) and that the check ends `lost` records
  # that end as its last build's failure, on the environment record of its collection
  # and of the CPU architecture its claim wrote (`environment_arch`), which its claim
  # made where there was none
  # (`Apiary.Environments.record_end_failure/3`): `lost` when its gateway never attached
  # it by its run key's `attach_by`, its machine stopped before it redeemed the run's code
  # or it went silent, `timed_out` when nothing ended it by its backstop. Its run of the
  # queue and its dispatch end `lost` either way. Such a run its exit ends, `run_ended`,
  # records its last build's failure there too when the exit is `lost`, or `failed` with
  # one of the reasons of a build (`@build_failures`), as that state, or, where an image
  # still serves its target, `cancelled` with `timeout`, as `timed_out`; any other
  # exit records no failure, and the next claim gives the build to a waiting run. Nor does
  # any end of a run whose build was over before it (`build_over_at`), or that stored a
  # report of its image before it, which the end then records (`reported/4`), or sets
  # its `build_over_at` alone where the record raises. The record keeps its last good
  # build. The runs held on the build then go on as `Apiary.Environments.build_failed/6`
  # says: after the first loss of the collection's `environment_ref` (`lost`) they wait,
  # and the next claim gives the build to one of
  # them; a failure (`failed` or `timed_out`) or a second loss ends the runs of that
  # architecture held on it `build_failed`, with the outcome `error`. Where a record of
  # the target for that architecture keeps an image that serves, as while an image a week
  # old is built again, no run is held on the build: in the same transaction, the next run
  # of the take in is queued as after a missing image (below), with no attempt lost, and
  # takes that image; a run a member cancelled, or that came from such a requeue, ends with
  # none. A run whose ref is older than the record's image's records no failure
  # (`Apiary.Environments.newer_build?/2`, asked under the record's lock), and ends all
  # the same; so does a run whose reported image is the record's
  # (`Apiary.Environments.built_by?/2`, `Apiary.Dispatches.Built`), as its build is the
  # last good one, whether its report came before its end or comes after it. Every other
  # end of such a run ends it as any run.
  #
  # A build whose exit is `failed` with the reason `environment_image_missing`, after its
  # claim sent it an environment image to start from (`environment_image` in its
  # documents' `build` member, `Apiary.Dispatches.Built.sent/1`), records that failure as
  # above, and then, in the same transaction, the environment image is cleared on every
  # record of the run's workspace whose environment image has that image's registry
  # name, at any digest (`Apiary.Environments.forget_environment_image/3`,
  # `FOR UPDATE SKIP LOCKED`), so the next claim of a build with that name sends it
  # `environment_destination`, and that build pushes the image again.
  #
  # **An image missing.** A run whose exit is `failed` with the
  # reason `image_missing` and that started in the image a record gave it
  # (`runs.configured_image`), ends `run_ended` as any exit ends it, and then, in the same
  # transaction, the records of the run's workspace, of any architecture, whose image
  # is that image, built for the run's target, have their build cleared
  # (`Apiary.Environments.forget_image/3`). The next run of its take in is then queued
  # with the attempt total raised by one, so the take in loses no attempt, and a claim
  # gives it, or the run it waits on, the build of that image (`Apiary.Dispatches.requeue_for_image/1`); a run that came from such a
  # requeue ends with no requeue. An end that finds such an exit with that image not held
  # (`hold/1` read the run before the exit was folded) ends nothing; the projection's end
  # or the next check ends it with the image held. An exit with one of Forager's other
  # image codes, `image_access_denied`, `image_rate_limited` or
  # `image_registry_unreachable`, ends as any exit ends it: a build or a new run pulls
  # from the same registry, so nothing is cleared or queued again.
  #
  # **A pause.** A run whose folded exit paused it
  # (`Apiary.Runs.Run.paused?/1`: the reason `model_key_limit`, at its model keys' limit,
  # or `model_key_switch`), ends `run_ended` as any exit ends it, and then, in the same
  # transaction, the run that continues it is queued
  # (`Apiary.Dispatches.requeue_for_pause/3`). After `model_key_switch` the continuation
  # waits until the end of the paused run's report window, `now` plus
  # `Apiary.ModelKeys.Report.after_exit_seconds/0`, as the exit has no key and the report
  # can arrive after it. The continuation is queued with the earliest
  # end of a cooldown of the keys of the provider of the session that paused
  # (`Apiary.Runs.Run.session_provider_ids/2`) kept on it when every one of them is in
  # cooldown then (`Apiary.ModelKeys.cooling_until/2`). The stage runner then reads the
  # continuation as the stage's newest run, so the paused run's end moves no stage. Its
  # work item is held `FOR UPDATE` (`hold/1`), as for a missing image; an end that finds
  # such an exit with its work item not held so, as `hold/1` read the run before its exit
  # was folded, ends nothing, and the next check ends it with the work item held.
  #
  # **Variables asked for.** A run whose agent ended it with the verdict `escalate`, with a
  # point that asks a person to add variables to the run's target, ends `run_ended` as any
  # exit ends it, and then, in the same transaction, the run that continues it is queued
  # at its place, waiting for the names its agent does not receive
  # (`Apiary.Variables.not_for_agent/3`, `Apiary.Dispatches.requeue_for_variables/2`). A
  # claim takes it once a write of the variables gives the agent each name
  # (`Apiary.Dispatches.release_variables/1`). The
  # stage runner reads the continuation as the stage's newest run, so the end moves no
  # stage and opens no escalation.
  #
  # **The backstop.** The attach sets `backstop_at` to the attach and
  # `backstop_seconds/1`: the setup, the time limit and the margin of the run's first
  # session (`session_seconds/1`), or 87,300 for a run with no time limit; a run that
  # builds its target's environment image has `build_seconds/0` more, for the build
  # before its first session. Each next-session answer of a shared run (`Apiary.Stages`) moves it to
  # the answer's time and `session_seconds/1` of the next session's limit, where that is
  # later (`extend/3`): the next session's setup starts after the answer. Neither sets it
  # past the end of the lifetime the claim gave the run's machine (`capped/3`,
  # `lifetime_minutes/2`), which counts the most sessions the run's stage can run, so the
  # run is lost before its machine powers off.
  #
  # The run of the queue ends once: `ended`, with its end cause. Its live dispatch, the one
  # handed over, ends with it with the same cause; a stale dispatch of it not yet ended ends
  # with it, `run_ended`; `ended_at` and `end_cause` are set together. The slot the dispatch
  # took at its claim is freed then, once, only when no machine is left for it
  # (`Apiary.Dispatches.Slots.free/2`, which sets `slot_freed_at` only where it is nil):
  # a dispatch handed over had a machine, so its slot waits for the starter's report that
  # the machine is `gone` (`Apiary.Dispatches.MachineEnds`). An end after the first
  # changes neither the run of the queue nor its dispatches, and frees nothing again; the
  # registered run still
  # takes what comes as before: a run lost takes its later exit, as any run does.
  #
  # The end by a refusal, as the end by an exit, is written after the projection's pass
  # has committed, in a separate transaction (`refused/1`): the pass holds the registered
  # run, and the run of the queue is locked before it.
  #
  # **Locks.** The lost-run check and a projection's end first hold what `hold/1` holds,
  # from the run of the queue read without a lock, for its columns that never change. For
  # a run that builds (`Apiary.Environments.hold_build/4`), in the order of
  # `Apiary.Dispatches.Slots`: the connections and then the collections of its target
  # that name an `environment_ref` `FOR SHARE`, by id; then its
  # work item and the work items in Explore whose runs wait on its build, `FOR UPDATE`,
  # by id, in one statement, as the end may write the work item's place in its stage or
  # queue the run that continues a pause; then its environment record `FOR UPDATE`: so
  # the end and the store of a build's report (`Apiary.Dispatches.Built`) take turns at
  # the record, and a listing's part that holds a
  # collection `FOR NO KEY UPDATE` and a close that holds a work item `FOR UPDATE` take
  # turns with the end before the record. A claim waits for the end at one of those work
  # items once it writes a run of that work item a second time in its transaction, as
  # its registration and an end at the claim do: Postgres then checks
  # `dispatch_runs.work_item_id` with a `FOR KEY SHARE` lock on the work item. A claim's
  # free that sets a lapsed run of that work item back to waiting, then takes it, can so
  # wait at the work item while the end waits for that run: Postgres aborts one side
  # (40P01), an aborted claim returns `{:error, :unavailable}`, and its caller retries.
  # A claim also takes its workspace's run counter in its free before the record of a
  # build, so it can wait at the record while an end that holds it waits at the counter:
  # the end of a run that builds once its build is over or its collection's ref moved
  # on, with the workflow model, for the next run of its stage, and the end of a run
  # whose image was missing, for the next run of its take in. Postgres refuses one side; a refused end writes nothing, and the lost-run check
  # ends the run at its next tick (the lock order in `Apiary.Dispatches.Slots`).
  # The end of a build whose exit is `environment_image_missing` locks the records it
  # clears last, after the run counter, `FOR UPDATE SKIP LOCKED`, so it waits on no path.
  # For any other run, its work item
  # `FOR KEY SHARE`, which a release and a close hold `FOR UPDATE` before the run of the
  # queue: so the end and either of them take turns at the work item. A run whose folded
  # exit says its image was missing (**An image missing**) holds more, in the order of
  # `Apiary.Dispatches.Slots`: the connections of the collections whose records keep that
  # image, `FOR SHARE`, by id, then those collections `FOR SHARE`, by id
  # (`Apiary.Environments.hold_missing/3`); then its work item
  # `FOR UPDATE`, as `Apiary.Dispatches.queue_next/3` holds it before it reads the take
  # in's runs, since the end inserts the next run of the take in; then those records
  # `FOR UPDATE` (`Apiary.Environments.lock_missing/3`): a listing's part or an assign,
  # which holds its collections `FOR NO KEY UPDATE`, waits for the end at the connection
  # or at the collection, and never holds what the end waits for. A release, a close or a next run of the work item waits
  # for the end at the work item. For any other run with the workflow model off,
  # `FOR KEY SHARE` is enough on the work item: the end writes no work item and inserts
  # no run of it, it only writes the run of the queue, and a release or a close still
  # waits for it there with its `FOR UPDATE`. With the workflow model on, the end writes
  # the work item's place in its stage and may queue its next run
  # (`Apiary.Stages.run_ended/1`), so the work item is locked `FOR UPDATE`.
  # An end by an exit writes the run of the queue a second time when it stores what the
  # run gave on a row that holds no outcome yet (`settled/4`,
  # `Apiary.Dispatches.Settle`, which writes only while the row holds none), and
  # Postgres then checks that write's foreign key with a `FOR KEY SHARE` lock on the
  # work item. Taken there alone, after the run of the queue, that lock waits on a
  # release that holds the work item and waits on the run of the queue: a deadlock
  # (40P01). Then the run of the queue is locked `FOR UPDATE`, then the registered run,
  # then the dispatches are written. The record of a building run's stored report at its
  # end (`reported/4`) writes, under a savepoint, the environment record and the run of
  # the queue the end holds already, and locks nothing more. With the workflow model off,
  # `refused/1` holds nothing first: it writes the run of the queue once. With it on, it
  # holds the work item `FOR UPDATE` first (`Apiary.Stages.hold_work_item/1`), since the
  # end writes the work item's place in its stage.
  # Every path that locks a run of the queue together with its dispatches or its
  # registered run locks the run of the queue first (`Apiary.Dispatches.Slots`), so two
  # ends of one run take turns there and the second finds it ended. A projection and an
  # attach lock the registered run and nothing of the queue, so an end that waits for one
  # of them is never waited for by it. A caller that locks anything of the run of the
  # queue before it calls here locks the run of the queue first.

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Apiary.{Dispatches, Environments, ModelKeys, Processes, Repo}
  alias Apiary.Dispatches.{Built, Dispatch, DispatchRun, MemberRun, Settle, Slots}
  alias Apiary.Environments.Record
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{Event, Fold, Run}
  alias Apiary.WorkItems.WorkItem

  @typedoc false
  @type held_missing :: {:image_missing, [Record.t()], [Apiary.Adapters.Collection.t()]}
  @typedoc false
  @type held_build ::
          {:build, Record.t() | nil, [Apiary.Adapters.Collection.t()], [Ecto.UUID.t()]}

  # The reasons of a `failed` exit that end a run's build of its environment image as
  # failed (the run contract's outcome): the repository's `build_config_missing`,
  # `build_config_refused`, `build_commands_failed` and `prebuilt_image_too_large`, Qory's
  # `build_platform_failed` and `environment_image_missing`, and `prebuild_failed`, the
  # code of builds recorded before those that name the side.
  @build_failures ~w(build_config_missing build_config_refused build_commands_failed
                     build_platform_failed prebuilt_image_too_large environment_image_missing
                     prebuild_failed)
  # The reason of a run's exit whose image the registry does not have.
  @image_missing "image_missing"
  # The reason of a build's exit whose environment image to start from the registry does
  # not have.
  @environment_image_missing "environment_image_missing"

  # The seconds from its attach by which a run with no time limit has its exit, or is
  # lost: 24 hours and 15 minutes, the longest time limit (1440 minutes,
  # `Apiary.TimeLimits`) and a margin. Its claim lets its machine live the attach window
  # and these (`lifetime_minutes/3`).
  @default_backstop 87_300
  # The seconds a run that builds its target's environment image has beside its sessions
  # for the build: 1 hour and 15 minutes.
  @build_seconds 4500
  # The minutes a run takes beside its sessions' time limits, from qory's limits:
  # - the attach window, 25 minutes, once per run: the run code works for 15 minutes
  #   after the claim (`Apiary.Runs.RunCode.ttl_seconds/0`), and the run key its
  #   redemption makes allows 600 seconds to attach (`Apiary.Runs.RunCode`, its
  #   `attach_by`, which the attach checks, `Apiary.Runs.Attach`);
  # - the setup before each session's limit starts, up to 30 minutes per session (qory's
  #   `setupLimit`);
  # - the margin for qory's steps outside a session's limit, 90 minutes per session, at
  #   qory's worst case: the push, 2 (`pushAfterLimit`); the next-session request with its
  #   retries, 10 (`nextSessionLimit`); a walled run's copy back, 10 (`copyStepLimit`); the
  #   check of the copied-back bundles, up to 60 (`stepLimitFor`, `maxStepLimit`); and the
  #   exit, 8.
  #   shortcut: exit time has no qory constant; replace with the measured value after the
  #   first run
  @attach_minutes 25
  @setup_minutes 30
  @margin_minutes 90
  # The seconds without a heartbeat after which an attached run with no exit is lost for
  # good, and its dispatch ends.
  @silence 600
  @exited "dev.qory.run.exited"
  @heartbeat "dev.qory.run.heartbeat"
  # The runs of the queue one check looks at at most; the rest wait for the next.
  @batch 100

  # backstop_seconds/1 is the seconds after its attach by which a run whose first session
  # has the time limit `minutes` has its exit, or is lost: the setup, the limit and the
  # margin of one session (`session_seconds/1`). A run with no time limit (nil) has the
  # fixed backstop.
  @doc false
  @spec backstop_seconds(pos_integer | nil) :: pos_integer
  def backstop_seconds(minutes) when is_integer(minutes), do: session_seconds(minutes)
  def backstop_seconds(nil), do: @default_backstop

  # build_seconds/0 is the seconds a run that builds its target's environment image has
  # beside its sessions for the build, from its attach (`@build_seconds`).
  @doc false
  @spec build_seconds() :: pos_integer
  def build_seconds, do: @build_seconds

  # build_failures/0 is the reasons of a `failed` exit that end a run's build of its
  # environment image as failed (`@build_failures`), which `Apiary.Stages.StopCause` words.
  @doc false
  @spec build_failures() :: [String.t()]
  def build_failures, do: @build_failures

  # session_seconds/1 is the seconds a session whose time limit is `minutes` may take from
  # the attach, or from the next-session answer that starts it: its setup, its limit and
  # the margin.
  @doc false
  @spec session_seconds(pos_integer) :: pos_integer
  def session_seconds(minutes) when is_integer(minutes) and minutes > 0,
    do: (@setup_minutes + minutes + @margin_minutes) * 60

  # lifetime_minutes/3 is the minutes the machine of a claim of a run of the queue of
  # `step` may live, the claim answer's `max_lifetime_minutes`, for `seconds`, the seconds
  # of the most sessions the run can run, each session's setup, limit and margin
  # (`Apiary.Stages.session_seconds/4`): the attach window once, then those sessions, at
  # most the contract's most
  # (`Apiary.Dispatches.DispatchRun.max_machine_lifetime_minutes/0`), and never below the
  # contract's least, 15, as one session takes more than 120. A run with no limits (nil)
  # has the attach window and the fixed backstop: 1480 minutes. A run that builds
  # (`builds?` true) has `build_seconds/0` more, within the same most. So the run's
  # backstop, set at its attach and moved at each next session,
  # comes before its machine powers off, however late in the attach window the run
  # attaches.
  @doc false
  @spec lifetime_minutes(String.t(), pos_integer | nil, boolean) :: pos_integer
  def lifetime_minutes(step, seconds, builds? \\ false)

  def lifetime_minutes(step, seconds, builds?)
      when is_binary(step) and is_integer(seconds) and is_boolean(builds?),
      do:
        min(
          @attach_minutes + div(seconds + build(builds?), 60),
          DispatchRun.max_machine_lifetime_minutes()
        )

  def lifetime_minutes(step, nil, builds?) when is_binary(step) and is_boolean(builds?),
    do: @attach_minutes + div(backstop_seconds(nil) + build(builds?), 60)

  defp build(true), do: @build_seconds
  defp build(false), do: 0

  # capped/3 is `at`, a backstop, or the end of the lifetime of the machine of the claim
  # made at `claimed_at` when that comes first: `minutes`, the lifetime the claim kept on
  # its dispatch, which every handed-over dispatch has. `at` as it is with no claim.
  @doc false
  @spec capped(DateTime.t(), nil, pos_integer | nil) :: DateTime.t()
  @spec capped(DateTime.t(), DateTime.t(), pos_integer) :: DateTime.t()
  def capped(%DateTime{} = at, nil, _minutes), do: at

  def capped(%DateTime{} = at, %DateTime{} = claimed_at, minutes) when is_integer(minutes),
    do: Enum.min([at, DateTime.add(claimed_at, minutes * 60, :second)], DateTime)

  # silence_seconds/0 is the seconds without a heartbeat after which an attached run with
  # no exit is lost for good (the moduledoc).
  @doc false
  @spec silence_seconds() :: pos_integer
  def silence_seconds, do: @silence

  # extend/3 moves the backstop of the registered run of the run of the queue
  # `dispatch_run_id`, at the next-session answer `answered_at` that starts a session whose
  # time limit is `minutes`, to `answered_at` and `session_seconds/1` of `minutes`, at most
  # the end of the lifetime of its machine (`capped/3`), inside the caller's transaction,
  # which holds the run's work item `FOR UPDATE` (`Apiary.Stages`). It locks the run of the
  # queue `FOR UPDATE`, then the registered run, as an end does, and moves the backstop
  # only later, and only for a run whose backstop is after `answered_at` and that did not
  # go silent (`silenced_at`): a run past its backstop or lost for good stays so. Nothing
  # for nil `minutes`, a run with no time limit, whose backstop stays fixed.
  @doc false
  @spec extend(Ecto.UUID.t(), pos_integer | nil, DateTime.t()) :: :ok
  def extend(_dispatch_run_id, nil, %DateTime{}), do: :ok

  def extend(dispatch_run_id, minutes, %DateTime{} = answered_at)
      when is_binary(dispatch_run_id) and is_integer(minutes) and minutes > 0 do
    with %DispatchRun{} <- lock(dispatch_run_id),
         %Run{backstop_at: %DateTime{} = backstop_at, silenced_at: nil} = run <-
           Repo.one(
             from r in Run, where: r.dispatch_run_id == ^dispatch_run_id, lock: "FOR UPDATE"
           ),
         :gt <- DateTime.compare(backstop_at, answered_at) do
      {claimed_at, lifetime} = handed_over_claim(dispatch_run_id)

      extended =
        answered_at
        |> DateTime.add(session_seconds(minutes), :second)
        |> capped(claimed_at, lifetime)

      if DateTime.compare(extended, backstop_at) == :gt do
        {1, _rows} =
          Repo.update_all(from(r in Run, where: r.id == ^run.id),
            set: [backstop_at: extended, updated_at: answered_at]
          )
      end
    end

    :ok
  end

  # When the dispatch of the run of the queue `dispatch_run_id` that was handed over was
  # claimed, and the lifetime its claim gave the machine; nils for none.
  defp handed_over_claim(dispatch_run_id) do
    Repo.one(
      from d in Dispatch,
        where: d.dispatch_run_id == ^dispatch_run_id and not is_nil(d.handed_over_at),
        order_by: [desc: d.handed_over_at],
        limit: 1,
        select: {d.claimed_at, d.machine_lifetime_minutes}
    ) || {nil, nil}
  end

  # lock/1 locks the run of the queue `id` `FOR UPDATE`, inside the caller's transaction:
  # the row, or nil for none.
  @doc false
  @spec lock(Ecto.UUID.t() | nil) :: DispatchRun.t() | nil
  def lock(nil), do: nil

  def lock(id) when is_binary(id) do
    in_transaction!()
    Repo.one(from d in DispatchRun, where: d.id == ^id, lock: "FOR UPDATE")
  end

  # hold/1 locks what an end of the run of the queue `dispatch_run_id` locks before the
  # run of the queue, inside the caller's transaction, from the run of the queue read
  # without a lock, for its columns that are fixed from its handover on: its work item
  # and the build its claim set (`source_collection_id`, `pool_id`, `environment_ref`,
  # `environment_arch`). The ends that call it end only a run handed over. For a run that
  # builds, what `Apiary.Environments.hold_build/4` holds: the collections of its target
  # `FOR SHARE`, its work item and the work items whose runs wait on its build
  # `FOR UPDATE`, then its environment record, of its collection and architecture,
  # `FOR UPDATE`, returned as `{:build, record, collections,
  # work_item_ids}`, the ids of the waiting ones. Such a run's configuration names no
  # image, so its exit never says its image was missing. For any other run, its work item `FOR KEY SHARE`, or `FOR UPDATE` with the workflow model
  # on, and nil returned: an end
  # that writes the run of the queue twice in its transaction makes Postgres check
  # `dispatch_runs_work_item_id_fkey` again at the second write, with that same lock on
  # the work item, which then comes after the run of the queue unless taken here. For
  # such a run whose folded exit says its image was missing (`missing/1`), the
  # collections of the records of the run's workspace with that image `FOR SHARE`
  # after their connections (`Apiary.Environments.hold_missing/3`), then its work item
  # `FOR UPDATE`, then those records `FOR UPDATE` (`Apiary.Environments.lock_missing/3`),
  # returned as `{:image_missing, records, collections}`; both empty when the run's
  # target is not found. For such a run whose registered run paused (`paused?/1`), its work item
  # `FOR UPDATE`, returned as `:paused`. nil for no run, and for a run of the step
  # `prebuild`, which has no work item and has ended.
  @doc false
  @spec hold(Ecto.UUID.t() | nil) :: held_build | held_missing | :paused | nil
  def hold(nil), do: nil

  def hold(dispatch_run_id) when is_binary(dispatch_run_id) do
    in_transaction!()

    from(d in DispatchRun,
      where: d.id == ^dispatch_run_id,
      select:
        {d.environment_ref, d.pool_id, d.source_collection_id, d.environment_arch, d.work_item_id,
         d.workspace_id}
    )
    |> Repo.one()
    |> case do
      {ref, pool_id, collection_id, arch, work_item_id, workspace_id}
      when is_binary(ref) and is_binary(pool_id) and is_binary(collection_id) and
             is_binary(work_item_id) ->
        Environments.hold_build(workspace_id, collection_id, arch, work_item_id)

      {_ref, _pool_id, _collection_id, _arch, work_item_id, _workspace_id}
      when is_binary(work_item_id) ->
        case missing(dispatch_run_id) do
          nil ->
            if paused?(dispatch_run_id) do
              :ok = lock_work_item(work_item_id)
              :paused
            else
              hold_work_item(work_item_id)
            end

          :unknown ->
            :ok = lock_work_item(work_item_id)
            {:image_missing, [], []}

          %{workspace_id: workspace_id, target: target, image: image} ->
            collections = Environments.hold_missing(workspace_id, target, image)
            :ok = lock_work_item(work_item_id)

            {:image_missing, Environments.lock_missing(workspace_id, target, image), collections}
        end

      _other ->
        nil
    end
  end

  # Hand-over: with the workflow model, the end writes the work item's place in its
  # stage (`Apiary.Stages.run_ended/1`), so it is locked `FOR UPDATE` here.
  defp hold_work_item(work_item_id) do
    :ok =
      if Apiary.Stages.on?(),
        do: lock_work_item(work_item_id),
        else: share_work_item(work_item_id)

    nil
  end

  # Whether the registered run of the run of the queue `dispatch_run_id`, read without a
  # lock, paused (`Apiary.Runs.Run.paused?/1`).
  defp paused?(dispatch_run_id) do
    Repo.exists?(
      from r in Run, where: r.dispatch_run_id == ^dispatch_run_id and r.state == "paused"
    )
  end

  defp share_work_item(work_item_id) do
    _id =
      Repo.one(
        from w in WorkItem, where: w.id == ^work_item_id, select: w.id, lock: "FOR KEY SHARE"
      )

    :ok
  end

  # The work item of a run whose image was missing, `FOR UPDATE`, as
  # `Apiary.Dispatches.queue_next/3` holds it: its end may queue the next run of the take
  # in (`Apiary.Dispatches.requeue_for_image/1`).
  defp lock_work_item(work_item_id) do
    _id =
      Repo.one(from w in WorkItem, where: w.id == ^work_item_id, select: w.id, lock: "FOR UPDATE")

    :ok
  end

  # finish/5 ends `dispatch_run`, locked by `lock/1` in the caller's transaction, with
  # `cause`, when it is still handed over and `run` is its registered run, locked after it,
  # and, for a run that builds and ends `lost` or by an exit that fails its build,
  # records its last build as failed on the record of `held`, what `hold/1` held before,
  # then leaves the runs held on it waiting for one more build or ends them (the
  # moduledoc). Ended `run_ended`, or
  # `lost` with questions left open, what the run gave is stored
  # (`Apiary.Dispatches.Settle`); a run
  # whose exit says its image was missing, with `held` `{:image_missing, records,
  # collections}`, then has that image cleared and the next run of its take in queued
  # (the moduledoc). Such a run whose image `hold/1` did not hold ends
  # nothing. The ids of the workspaces whose slots or queue changed, and the work items
  # to tell, for the caller to tell once its transaction commits
  # (`Apiary.Dispatches.broadcast/1`); none otherwise.
  @doc false
  @spec finish(
          DispatchRun.t() | nil,
          Run.t(),
          atom,
          DateTime.t(),
          held_build | held_missing | :paused | nil
        ) ::
          [Ecto.UUID.t() | Settle.told()]
  def finish(
        %DispatchRun{state: :handed_over, id: id} = dispatch_run,
        %Run{dispatch_run_id: id} = run,
        cause,
        %DateTime{} = now,
        held
      ) do
    in_transaction!()

    if missing_unheld?(dispatch_run, run, held) or paused_unheld?(dispatch_run, run, held) do
      []
    else
      dispatch_run = reported(dispatch_run, run, held, now)
      changed = end_locked(dispatch_run, cause, now, detail(cause, run))
      built = build_ended(held, dispatch_run, cause, run, now)
      settled = settled(dispatch_run, run, cause, now)
      requeued = image_missing(held, dispatch_run, run, cause, now)
      continued = paused(held, dispatch_run, run, cause, now)
      waiting = variables_asked(dispatch_run, run, cause)
      told = changed ++ built ++ settled ++ requeued ++ continued ++ waiting
      told = told ++ Enum.reject(staged(dispatch_run), &(&1 in told))
      # Last, after the run counter `staged/1` takes: its records wait on nothing.
      :ok = environment_missing(held, run, cause, now)
      told
    end
  end

  def finish(_dispatch_run, %Run{}, _cause, %DateTime{}, _held), do: []

  # A run that builds with a stored report of its image (`Apiary.Dispatches.Built`) and
  # no `build_over_at`: the report's record has not committed yet, or never ran, as its
  # projection stopped. The end records the report in its transaction
  # (`Apiary.Dispatches.Built.record_locked/3`) on the record `held` holds, which sets
  # `build_over_at` to `now`, so the runs held on the build are given the image from the
  # end's commit, and the end records no build failure. With no record held, or when the
  # record raises, the end sets `build_over_at` to `now` alone, and the runs held on the
  # build are given the build. The registered run is locked, so a report stored before
  # the end is read here.
  defp reported(
         %DispatchRun{build_over_at: nil} = dispatch_run,
         %Run{id: run_id} = run,
         held,
         now
       ) do
    if DispatchRun.builds?(dispatch_run) and
         Repo.exists?(from e in Event, where: e.run_id == ^run_id and e.type == ^Built.type()) do
      :ok = report_over(held, dispatch_run, run, now)
      %{dispatch_run | build_over_at: now}
    else
      dispatch_run
    end
  end

  defp reported(dispatch_run, %Run{}, _held, _now), do: dispatch_run

  # The record runs under a savepoint, so a record that raises cannot stop the end: the
  # end rolls back to it, logs the run and the exception (`Built.error_words/2`), and sets
  # `build_over_at` alone. The record takes no lock that the end does not hold already
  # (`Apiary.Dispatches.Built`), so the savepoint changes no lock order.
  defp report_over({:build, %Record{} = record, _collections, _ids}, dispatch_run, run, now) do
    Repo.query!("SAVEPOINT run_end_report")

    try do
      Built.record_locked(run, record, now)
    rescue
      error ->
        Repo.query!("ROLLBACK TO SAVEPOINT run_end_report")
        Repo.query!("RELEASE SAVEPOINT run_end_report")

        Logger.error(
          "a build's report was not recorded at the run's end run=#{run.id} " <>
            Built.error_words(error, __STACKTRACE__)
        )

        report_over(nil, dispatch_run, run, now)
    else
      _recorded ->
        Repo.query!("RELEASE SAVEPOINT run_end_report")
        :ok
    end
  end

  defp report_over(_held, %DispatchRun{id: id}, %Run{}, now) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^id), set: [build_over_at: now])

    :ok
  end

  # Hand-over: with the workflow model, the stage runner acts on the run's end
  # (`Apiary.Stages.run_ended/1`), after a requeue for a missing image, which it then reads
  # as the stage's newest run.
  defp staged(%DispatchRun{id: id}),
    do: if(Apiary.Stages.on?(), do: Apiary.Stages.run_ended(id), else: [])

  defp settled(dispatch_run, _run, cause, _now) when cause in [:run_ended, :lost],
    do: Settle.settle_locked(%{dispatch_run | state: :ended, end_cause: cause})

  defp settled(%DispatchRun{work_item_id: work_item_id}, _run, :run_refused, _now),
    do: Settle.told(work_item_id)

  defp settled(_dispatch_run, _run, _cause, _now), do: []

  # A run whose locked registered run says its image was missing,
  # while `held` is not what `hold/1` holds for such a run: `hold/1` read the run before
  # its exit was folded, and neither that image's records nor their collections are
  # held.
  defp missing_unheld?(_dispatch_run, _run, {:image_missing, _records, _collections}), do: false

  defp missing_unheld?(_dispatch_run, %Run{} = run, _held), do: missing_exit?(run)

  defp missing_exit?(%Run{
         exit_state: "failed",
         exit_reason: @image_missing,
         configured_image: image
       }),
       do: is_binary(image)

  defp missing_exit?(%Run{}), do: false

  # A run ended by its exit, `failed` with the reason
  # `image_missing`, whose records and collections `hold/1` held: that image cleared, and
  # the next run of its take in queued with one more attempt, unless
  # the run came from such a requeue (the moduledoc) or a member cancelled it
  # (`Apiary.Runs.Run.cancel_requested?/1`): its image is still cleared, as the registry
  # lacks it, and no run follows it. The workspaces whose queue changed, and the work
  # item to tell.
  defp image_missing(
         {:image_missing, records, collections},
         %DispatchRun{} = dispatch_run,
         %Run{} = run,
         :run_ended,
         now
       ) do
    if missing_exit?(run) do
      :ok = Environments.forget_image(records, collections, now)
      requeue_for_image(dispatch_run, run)
    else
      []
    end
  end

  defp image_missing(_held, _dispatch_run, _run, _cause, _now), do: []

  defp requeue_for_image(dispatch_run, run) do
    with false <- Run.cancel_requested?(run),
         {:ok, next} <- Dispatches.requeue_for_image(dispatch_run) do
      :ok = Apiary.Stages.row_goes_on!(dispatch_run, next)
      [next.workspace_id | Settle.told(next.work_item_id)]
    else
      _cancelled_or_not_requeued -> []
    end
  end

  # A run whose locked registered run paused, while its work item
  # is not held `FOR UPDATE`: `hold/1` read the run before its exit was folded, with the
  # workflow model off.
  defp paused_unheld?(_dispatch_run, _run, :paused), do: false
  defp paused_unheld?(_dispatch_run, _run, {:build, _record, _collections, _ids}), do: false

  defp paused_unheld?(_dispatch_run, %Run{} = run, _held),
    do: Run.paused?(run) and not Apiary.Stages.on?()

  # A run ended by its exit at its model keys' limit: the run that
  # continues it queued (the moduledoc), unless a member cancelled it
  # (`Apiary.Runs.Run.cancel_requested?/1`), which then changes nothing more. The
  # workspaces whose queue changed, and the work item to tell.
  defp paused(_held, %DispatchRun{} = dispatch_run, %Run{} = run, :run_ended, now) do
    if Run.paused?(run) and not Run.cancel_requested?(run) do
      providers = Run.session_provider_ids(run, run.paused_session)
      paused_until = ModelKeys.cooling_until(providers, now)

      case Dispatches.requeue_for_pause(dispatch_run, paused_until, report_wait_until(run, now)) do
        {:ok, next} ->
          :ok = Apiary.Stages.row_goes_on!(dispatch_run, next)
          [next.workspace_id | Settle.told(next.work_item_id)]

        {:error, _not_requeued} ->
          []
      end
    else
      []
    end
  end

  defp paused(_held, _dispatch_run, _run, _cause, _now), do: []

  # A run ended by its exit whose agent ended it with the verdict `escalate`
  # (`Apiary.Runs.Run.escalated_end?/1`), asking a person to add variables to its target
  # (`Apiary.Stages.variables_asked/1`): the run that continues it queued, waiting for the
  # names its agent does not receive (the moduledoc). A run a member cancelled never ends
  # so (`Apiary.Stages.escalated_at_exit?/1`). With the workflow model and the `secrets`
  # feature only: the stage runner holds
  # the work item `FOR UPDATE` (`hold/1`), and only with `secrets` can a person add a
  # variable. With every name set already, nothing is queued, and the stage escalates.
  # The workspaces whose queue changed, and the work item to tell.
  # So does the stage at the end of a member's run, which gets no variables: the run that
  # continues it would wait for names that the member's program never gets.
  defp variables_asked(%DispatchRun{} = dispatch_run, %Run{} = run, :run_ended) do
    with false <- Run.member?(run),
         true <- Apiary.Stages.on?() and Apiary.Features.on?(:secrets),
         true <- Run.escalated_end?(run),
         %{names: names, target: target} <- Apiary.Stages.variables_asked(dispatch_run),
         [_ | _] = missing <- missing_variables(dispatch_run, target, names),
         {:ok, next} <- Dispatches.requeue_for_variables(dispatch_run, missing) do
      [next.workspace_id | Settle.told(next.work_item_id)]
    else
      _none -> []
    end
  end

  defp variables_asked(_dispatch_run, _run, _cause), do: []

  # The names of `names` that a run of `target` does not give its agent
  # (`Apiary.Variables.not_for_agent/3`), read with the workspace's row held `FOR SHARE`,
  # so a write of its variables, which holds it `FOR NO KEY UPDATE`, either comes before
  # and is read here, or comes after and reads the continuation
  # (`Apiary.Dispatches.release_variables/1`).
  defp missing_variables(%DispatchRun{workspace_id: workspace_id}, target, names) do
    workspace = Repo.one!(from w in Workspace, where: w.id == ^workspace_id, lock: "FOR SHARE")
    Apiary.Variables.not_for_agent(workspace, target, names)
  end

  # The end of the report window of a run that paused with `model_key_switch`; nil for a
  # pause at the limit.
  defp report_wait_until(%Run{exit_reason: "model_key_switch"}, now),
    do: DateTime.add(now, Apiary.ModelKeys.Report.after_exit_seconds(), :second)

  defp report_wait_until(_run, _now), do: nil

  # For the run of the queue `dispatch_run_id`, read without a lock, when its registered
  # run's folded exit is `failed` with the reason `image_missing` and it started in the
  # image a record gave it: the run's workspace, the run's target, read from its
  # registration labels by its workspace's domain (`Apiary.Lingo.Domain.target/2`), and
  # that image; `:unknown` when the target is not found. nil otherwise.
  defp missing(dispatch_run_id) do
    from(r in Run,
      where: r.dispatch_run_id == ^dispatch_run_id,
      where: r.exit_state == "failed" and r.exit_reason == ^@image_missing,
      where: not is_nil(r.configured_image),
      limit: 1,
      select: {r.workspace_id, r.registration_labels, r.configured_image}
    )
    |> Repo.one()
    |> case do
      nil ->
        nil

      {workspace_id, labels, image} ->
        case Domain.target(Repo.get(Workspace, workspace_id), labels) do
          {:ok, target} -> %{workspace_id: workspace_id, target: target, image: image}
          :none -> :unknown
        end
    end
  end

  # The refusal's code, which the fold kept as the run's reason (`Apiary.Runs.Fold`); nil
  # for any other cause.
  defp unformed_outcome(%DispatchRun{}, cause),
    do: if(cause in Apiary.Dispatches.Handover.unformed(), do: [result_outcome: :error], else: [])

  defp detail(:run_refused, %Run{reason: reason}), do: reason
  defp detail(_cause, _run), do: nil

  # run_ended/1 ends the run of the queue of `run`, `run_ended`, once a projection folded
  # its exit, in a separate transaction: the ids of the workspaces whose slots changed,
  # and the work item whose run settled, for the caller to tell
  # (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec run_ended(Run.t()) :: [Ecto.UUID.t() | Settle.told()]
  def run_ended(%Run{id: run_id, dispatch_run_id: dispatch_run_id})
      when is_binary(dispatch_run_id) do
    {:ok, changed} =
      Repo.transact(fn ->
        held = hold(dispatch_run_id)

        with %DispatchRun{state: :handed_over} = dispatch_run <- lock(dispatch_run_id),
             %Run{} = run <- locked_run(run_id),
             true <- ends?(dispatch_run, run) do
          {:ok, finish(dispatch_run, run, :run_ended, now(), held)}
        else
          _not_ended -> {:ok, []}
        end
      end)

    changed
  end

  def run_ended(%Run{}), do: []

  # member_ended/3 ends `run`, a run that a member has in a program on their computer
  # (`Apiary.Runs.Run.member?/1`), at `now`, as its program says it ended: what an exit's
  # event and its projection do for a run on a machine, in one transaction with the locks
  # of `run_ended/1`, as no gateway sends an event of it. `outcome` is the members of the
  # exit, or `:kept` for the state and reason of the run's last next-session request,
  # which must have got the end as its answer (`Apiary.Stages.closing_report/1`).
  #
  # `:ok`, also for a run that ended so before; `{:error, :run_ended}` for one that ended
  # in another way; `{:error, :invalid_request}` for `:kept` with no such answer, with
  # nothing changed.
  @doc false
  @spec member_ended(Run.t(), %{String.t() => term} | :kept, DateTime.t()) ::
          :ok | {:error, :run_ended | :invalid_request}
  def member_ended(%Run{id: run_id, dispatch_run_id: dispatch_run_id}, outcome, now)
      when is_binary(dispatch_run_id) do
    result =
      Repo.transact(fn ->
        held = hold(dispatch_run_id)
        dispatch_run = lock(dispatch_run_id)
        run = locked_run(run_id)

        with {:ok, data} <- member_outcome(dispatch_run, outcome) do
          cond do
            same_end?(run, data) ->
              {:ok, :repeated}

            dispatch_run.state != :handed_over or not is_nil(run.exited_at) ->
              {:error, :run_ended}

            true ->
              run = member_exit!(run, data, now)
              {:ok, {:ended, finish(dispatch_run, run, :run_ended, now, held)}}
          end
        end
      end)

    case result do
      {:ok, {:ended, changed}} ->
        after_member_end(run_id, changed)

      {:ok, :repeated} ->
        :ok

      {:error, _refused} = refused ->
        refused
    end
  end

  defp member_outcome(_dispatch_run, %{} = data), do: {:ok, data}

  defp member_outcome(dispatch_run, :kept) do
    case Apiary.Stages.closing_report(dispatch_run) do
      {state, reason} ->
        reserved? = reason in Apiary.Runs.Outcome.reserved_reasons()
        {:ok, %{"state" => state, "reason" => if(reserved?, do: nil, else: reason)}}

      nil ->
        {:error, :invalid_request}
    end
  end

  # Whether the run's exit was the one that `data` describes, by its state, its reason
  # and its exit code.
  defp same_end?(%Run{exit_state: nil}, _data), do: false

  defp same_end?(%Run{} = run, data) do
    {run.exit_state, run.exit_reason, run.exit_code} ==
      {Fold.exit_state(data["state"], data["reason"]), data["reason"], data["exit_code"]}
  end

  # The registered run with the exit `data` at `now`, written as a projection writes an
  # exit it folded.
  defp member_exit!(%Run{} = run, data, now) do
    changes =
      Fold.member_end(
        %{run | escalated: Apiary.Stages.escalated_at_exit?(run)},
        data,
        now
      )

    run |> Ecto.Changeset.change(Map.put(changes, :updated_at, now)) |> Repo.update!()
  end

  # member_left/3 ends the run that a member has of the run of the queue
  # `dispatch_run_id`, at `now`, as its member has the work item no more, in the caller's
  # transaction, which holds the work item `FOR UPDATE`
  # (`Apiary.Dispatches.MemberRun.leave!/3`). `how` is why: the member handed it back
  # (`:handed_back`), their account is deleted (`:taken_back`), or the person `user_id`
  # freed the work item (`{:freed, user_id}`). The run ends:
  #
  #   * `released`, its record cancelled, with that reason where the member handed it back,
  #     with who freed it where a person did, and with neither for a deleted account. The
  #     place of the session that no report ended is queued again
  #     (`Apiary.Dispatches.requeue_for_hand_back/1`), so a machine goes on from there;
  #   * where the run's sessions had ended, and only the end was not sent, as that end
  #     (`Apiary.Stages.closing_report/1`), and the stage steps: nothing of it is left to
  #     do again;
  #   * where the entry of its stage ended and a session after it did not, `run_ended` too,
  #     its record cancelled: the stage steps by the entry's result
  #     (`Apiary.Stages.entry_ended?/1`).
  #
  # What to tell once the transaction commits (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec member_left(
          Ecto.UUID.t(),
          DateTime.t(),
          :handed_back | :taken_back | {:freed, Ecto.UUID.t()}
        ) :: [Ecto.UUID.t() | Settle.told()]
  def member_left(dispatch_run_id, %DateTime{} = now, how) do
    in_transaction!()
    dispatch_run = lock(dispatch_run_id)
    run = member_run!(dispatch_run_id)

    case member_outcome(dispatch_run, :kept) do
      {:ok, data} ->
        finish(dispatch_run, member_exit!(run, data, now), :run_ended, now, nil)

      {:error, :invalid_request} ->
        run = member_over!(run, left_over(run, how, now), now)
        ended? = Apiary.Stages.entry_ended?(dispatch_run)
        told = finish(dispatch_run, run, if(ended?, do: :run_ended, else: :released), now, nil)
        if ended?, do: told, else: told ++ handed_back(dispatch_run)
    end
  end

  # What the end of a member's run writes on its record: that the member handed the work
  # item back, or who freed it.
  defp left_over(run, :handed_back, now) do
    %{run | released_at: now} |> Fold.settle() |> Map.take(~w(state reason released_at)a)
  end

  defp left_over(_run, {:freed, user_id}, _now),
    do: %{state: "cancelled", reason: nil, cancel_requested_by_id: user_id}

  defp left_over(_run, :taken_back, _now), do: %{state: "cancelled", reason: nil}

  # A place whose stage does not run any more, or that a newer run has taken, is not queued
  # again; the comment that started the run waits for its run again.
  defp handed_back(%DispatchRun{work_item_id: work_item_id} = dispatch_run) do
    case Dispatches.requeue_for_hand_back(dispatch_run) do
      {:ok, %DispatchRun{workspace_id: workspace_id} = next} ->
        :ok = Apiary.Stages.row_goes_on!(dispatch_run, next)
        [workspace_id | Settle.told(work_item_id)]

      {:error, :not_requeued} ->
        Apiary.Stages.start_again(dispatch_run)
    end
  end

  # member_closed/2 ends the runs that members have of the work items `work_item_ids`,
  # `closed`, at `now`, in the caller's transaction, which closes the work items and holds
  # them `FOR UPDATE`: no gateway ends them. Their records are cancelled, with the reason
  # `closed`, as a waiting run's is. The ids of the workspaces whose queue changed.
  @doc false
  @spec member_closed([Ecto.UUID.t()], DateTime.t()) :: [Ecto.UUID.t()]
  def member_closed(work_item_ids, %DateTime{} = now) do
    in_transaction!()

    for id <- member_runs(work_item_ids), reduce: [] do
      told ->
        dispatch_run = lock(id)
        _run = id |> member_run!() |> member_over!(%{state: "cancelled", reason: "closed"}, now)
        Enum.uniq(told ++ end_locked(dispatch_run, :closed, now, nil))
    end
  end

  # member_runs/1 is the runs of the queue of `work_item_ids` whose run a member has now,
  # by id.
  @doc false
  @spec member_runs([Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def member_runs(work_item_ids) do
    Repo.all(
      from d in DispatchRun,
        join: r in Run,
        on: r.dispatch_run_id == d.id,
        where: d.work_item_id in ^work_item_ids and d.state == :handed_over,
        where: not is_nil(r.member_since),
        order_by: d.id,
        select: d.id
    )
  end

  # member_leaving/1 is what follows once the member of `work_item` has it no more
  # (`Apiary.Dispatches.MemberRun.free/2`, `hand_back/2`), for the page that asks before it,
  # read with no lock: whether their live run ends cancelled (`cancelled`), and the name of
  # the stage that a machine then starts (`stage`), nil where none starts for sure or none
  # can until a person acts (`Apiary.Runs.Waiting.needs_person?/1`). A live run that lacks
  # only its end keeps its results, and the stage steps by them, as by those of a run whose
  # entry of its stage ended (`member_left/3`). With no live run, the stage is that of the
  # run that waits, else of the machine's run that the member took the work item from.
  @doc false
  @spec member_leaving(WorkItem.t()) :: %{cancelled: boolean, stage: String.t() | nil}
  def member_leaving(%WorkItem{id: id} = work_item) do
    case member_runs([id]) do
      [run_id | _rest] ->
        run = Repo.get!(DispatchRun, run_id)

        if match?({:ok, _end}, member_outcome(run, :kept)),
          do: %{cancelled: false, stage: nil},
          else: %{cancelled: true, stage: if(goes_on?(run, work_item), do: starting(run))}

      [] ->
        run = waiting_run(work_item) || List.first(MemberRun.restarting(work_item))
        %{cancelled: false, stage: run && starting(run)}
    end
  end

  # The name of the stage that a machine starts in the place of `run`.
  defp starting(run) do
    name = stage_name(run)
    if name && not Apiary.Runs.Waiting.needs_person?(run), do: name
  end

  # Whether the place of `run`, which a member has, is queued again as its member leaves it
  # (`Apiary.Dispatches.requeue_for_hand_back/1`).
  defp goes_on?(run, work_item) do
    place = Apiary.Stages.at_row(work_item, run.work_item_process_id)

    not Apiary.Stages.entry_ended?(run) and place.stage_id == run.stage_id and
      place.stage_state == :running
  end

  # The first waiting run of the work item that waits for no variables.
  defp waiting_run(%WorkItem{id: id, take_in: take_in}) do
    Repo.one(
      from d in DispatchRun,
        where: d.work_item_id == ^id and d.take_in == ^take_in and d.state == :waiting,
        where: is_nil(d.waits_for_variables),
        order_by: [asc: d.queued_at, asc: d.id],
        limit: 1
    )
  end

  # The name of the stage of `run`; nil for a run in no stage, and for one of a process that
  # starts besides at take in, which does not start its stage.
  defp stage_name(%DispatchRun{stage_id: id, list_entry_id: nil, process_version_id: version_id})
       when is_binary(id) and is_binary(version_id) do
    with %{} = stage <- Processes.stage(Repo.get!(Processes.Version, version_id), id),
         do: stage["name"]
  end

  defp stage_name(_run), do: nil

  defp member_run!(dispatch_run_id) do
    %Run{member_since: %DateTime{}} =
      Repo.one!(from r in Run, where: r.dispatch_run_id == ^dispatch_run_id, lock: "FOR UPDATE")
  end

  # A member's run over with no exit, as `changes`.
  defp member_over!(%Run{started_at: started_at} = run, changes, now) do
    duration = max(DateTime.diff(now, started_at, :millisecond), 0)
    changes = Map.merge(changes, %{duration_ms: duration, lost_at: nil, updated_at: now})
    run |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  # What follows the end of a member's run once it committed: the pages are told. Its
  # program sends no events, so it has no session records to write.
  defp after_member_end(run_id, changed) do
    Dispatches.broadcast(changed)
    Run |> Repo.get!(run_id) |> Apiary.Runs.broadcast_changed()
  end

  # unformed/2 ends the run of the queue of `run`, a run of a stage whose workflows run
  # as sessions of one run, with `cause`, `ticket_gone` or `inputs_invalid`, when the
  # input of its next session cannot be formed (`Apiary.Stages.next_session/2`), in a
  # separate transaction, with the locks of `run_ended/1`, and the outcome `error` as at
  # a claim that cannot form a run's input. The registered run is left as it is: its
  # gateway closes it. One that a member has, which has no gateway, fails here. The ids of
  # the workspaces whose slots changed, and the work item to tell, for the caller to tell
  # (`Apiary.Dispatches.broadcast/1`); none for a run of the queue no longer handed over.
  # Once the end has committed the run's session records are written again, outside it
  # (`Apiary.Runs.Sessions.write_after_end/1`).
  @doc false
  @spec unformed(Run.t(), :ticket_gone | :inputs_invalid) :: [Ecto.UUID.t() | Settle.told()]
  def unformed(%Run{id: run_id, dispatch_run_id: dispatch_run_id}, cause)
      when is_binary(dispatch_run_id) and cause in [:ticket_gone, :inputs_invalid] do
    {:ok, {changed, ended}} =
      Repo.transact(fn ->
        held = hold(dispatch_run_id)

        with %DispatchRun{state: :handed_over} = dispatch_run <- lock(dispatch_run_id),
             %Run{} = run <- locked_run(run_id) do
          now = now()

          run =
            if Run.member?(run),
              do: member_exit!(run, %{"state" => "failed"}, now),
              else: run

          {:ok, {finish(dispatch_run, run, cause, now, held), true}}
        else
          _not_handed_over -> {:ok, {[], false}}
        end
      end)

    # The records are written once the end has committed (`Apiary.Runs.Sessions`).
    if ended, do: Apiary.Runs.Sessions.write_after_end(run_id)
    changed
  end

  # refused/1 ends the run of the queue of `run`, a run whose projection folded a
  # refusal, `run_refused`, in a separate transaction: with the
  # workflow model, its work item locked first; then the run of the queue, then the
  # registered run. It changes nothing when the run of the
  # queue is not handed over any more, or when an exit came, stored or folded, which ends
  # it `run_ended`. The ids of the workspaces whose slots changed, and the
  # work item whose run ended, for the caller to tell (`Apiary.Dispatches.broadcast/1`).
  @doc false
  @spec refused(Run.t()) :: [Ecto.UUID.t() | Settle.told()]
  def refused(%Run{id: run_id, dispatch_run_id: dispatch_run_id})
      when is_binary(dispatch_run_id) do
    {:ok, changed} =
      Repo.transact(fn ->
        # Hand-over: with the workflow model, the end writes the work item's place in its
        # stage (`Apiary.Stages.run_ended/1`), so the work item is locked first, in the
        # order every path keeps.
        if Apiary.Stages.on?(), do: :ok = Apiary.Stages.hold_work_item(dispatch_run_id)

        with %DispatchRun{state: :handed_over} = dispatch_run <-
               lock(dispatch_run_id),
             %Run{} = run <- locked_run(run_id),
             true <- refused?(run) do
          {:ok, finish(dispatch_run, run, :run_refused, now(), nil)}
        else
          _not_ended -> {:ok, []}
        end
      end)

    changed
  end

  def refused(%Run{}), do: []

  # machine_stopped/1 ends at once, once the machine log of `dispatch` arrived
  # (`Apiary.Dispatches.MachineLogs.upload/3`), the run the dispatch was handed over for
  # whose machine never redeemed the run's code: still `pending`, never attached, its
  # code unredeemed, with no exit, refusal, outcome or release. The registered run fails,
  # `machine_stopped` (`start_failure`), with the dispatch as its `dispatch_id`, and the
  # run of the queue and the dispatch end `lost`, as the lost-run check ends them at the
  # code's expiry (`lose/3`), with what that end does for a run's build. In a
  # separate transaction, the run of the queue locked first, then the registered run.
  # Nothing changes for a dispatch not handed over, of a run of the queue not handed over
  # any more, or of a run that redeemed its code. The ids of the workspaces whose slots
  # changed, for the caller to tell (`Apiary.Dispatches.broadcast/1`). Once the end has
  # committed the run's session records are written again, outside it
  # (`Apiary.Runs.Sessions.write_after_end/1`).
  @doc false
  @spec machine_stopped(Dispatch.t()) :: [Ecto.UUID.t() | Settle.told()]
  def machine_stopped(%Dispatch{
        id: dispatch_id,
        dispatch_run_id: id,
        handed_over_at: %DateTime{}
      }) do
    {:ok, {changed, failed}} =
      Repo.transact(fn ->
        held = hold(id)
        now = now()

        with %DispatchRun{state: :handed_over} = dispatch_run <- lock(id),
             %Run{} = run <-
               Repo.one(from r in Run, where: r.dispatch_run_id == ^id, lock: "FOR UPDATE"),
             true <- unstarted?(run) do
          failed =
            run
            |> Ecto.Changeset.change(
              state: "failed",
              reason: "machine_stopped",
              lost_at: nil,
              start_failure: "machine_stopped",
              start_failed_at: now,
              dispatch_id: dispatch_id,
              updated_at: now
            )
            |> Repo.update!()

          {:ok, {finish(dispatch_run, failed, :lost, now, held), failed}}
        else
          _started_or_ended -> {:ok, {[], nil}}
        end
      end)

    if failed do
      Apiary.Runs.broadcast_changed(failed)
      Apiary.Runs.Sessions.write_after_end(failed.id)
    end

    changed
  end

  def machine_stopped(%Dispatch{}), do: []

  # A registered run through a gateway whose code was never redeemed, that never
  # attached, and that has no exit, refusal, outcome, release or start failure.
  defp unstarted?(%Run{} = run) do
    run.state == "pending" and is_nil(run.attached_at) and not is_nil(run.run_code_sha256) and
      is_nil(run.run_code_public_key) and is_nil(run.start_failure) and
      is_nil(run.released_at) and not outcome_or_exit?(run) and is_nil(run.refused_at)
  end

  # lose/1 ends, at `now`, the runs of the queue handed over whose registered run its
  # gateway never attached by its `attach_by`, or that has no exit by its `backstop_at`,
  # or that is silent (`lost`), or whose exit came and whose end was not written
  # (`run_ended`), or whose refusal was folded and whose end was not written
  # (`run_refused`): at most `@batch`, each in a separate transaction. One that
  # raises is logged by its id and the exception's module, in one line, and the rest are
  # still ended. The ids of the workspaces whose slots changed, and the work items whose
  # run settled, for the caller to tell (`Apiary.Dispatches.broadcast/1`). After each end
  # has committed, its run's session records are written again, outside it
  # (`Apiary.Runs.Sessions.write_after_end/1`).
  @doc false
  @spec lose(DateTime.t()) :: [Ecto.UUID.t() | Settle.told()]
  def lose(%DateTime{} = now), do: now |> lose(nil) |> elem(0)

  # lose/3 is `lose/1` for the runs whose id comes after `after_id`, or from the first
  # for nil, at most `limit`, in the order of their ids: `{changed, next}`, `next` the
  # `after_id` of the next call, the last id read when it read `limit`, nil when it read
  # fewer. So runs whose end raises at every tick, such as one whose newest questions
  # cannot be read (`Apiary.Stages`), do not keep the runs after them from their end:
  # the lost-run check keeps `next` between its ticks (`Apiary.Runs.Liveness`).
  @doc false
  @spec lose(DateTime.t(), Ecto.UUID.t() | nil, pos_integer) ::
          {[Ecto.UUID.t() | Settle.told()], Ecto.UUID.t() | nil}
  def lose(%DateTime{} = now, after_id, limit \\ @batch) do
    ids =
      from(d in DispatchRun,
        join: r in Run,
        on: r.dispatch_run_id == d.id,
        where: fragment("? = 'handed_over'", d.state),
        where:
          not is_nil(r.outcome_state) or not is_nil(r.exited_at) or not is_nil(r.exit_state) or
            not is_nil(r.refused_at) or
            not is_nil(r.released_at) or not is_nil(r.start_failure) or
            (is_nil(r.attached_at) and r.attach_by < ^now) or
            r.backstop_at < ^now or
            (not is_nil(r.attached_at) and is_nil(r.exited_at) and is_nil(r.exit_state) and
               fragment(
                 "GREATEST(?, ?) + make_interval(secs => ?) < ?",
                 r.last_heartbeat_at,
                 r.attached_at,
                 @silence,
                 ^now
               )),
        order_by: d.id,
        limit: ^limit,
        select: d.id
      )
      |> after_id(after_id)
      |> Repo.all()

    next = if length(ids) == limit, do: List.last(ids)
    {ids |> Enum.flat_map(&lose_guarded(&1, now)) |> Enum.uniq(), next}
  end

  defp after_id(query, nil), do: query
  defp after_id(query, id), do: from(d in query, where: d.id > ^id)

  # A silent run lost for good is broadcast as changed once its end commits.
  defp lose_guarded(id, now) do
    {:ok, {changed, silenced, run_id}} = Repo.transact(fn -> {:ok, lose_one(id, now)} end)
    if silenced, do: Apiary.Runs.broadcast_changed(silenced)
    if run_id, do: Apiary.Runs.Sessions.write_after_end(run_id)
    Apiary.Runs.StuckLog.clear({:lose, id})
    changed
  rescue
    error ->
      module = error.__struct__

      Apiary.Runs.StuckLog.log(:error, {:lose, id}, module, fn ->
        "run end failed dispatch_run=#{id} error=#{inspect(module)}"
      end)

      []
  end

  # The rules again, under the locks: an exit that came meanwhile ends it as its run's
  # end, and an attach that came meanwhile leaves it to its backstop. The record of a run
  # that builds is held first, and such a run lost records its build as failed.
  # A silent run is lost for good first (`silenced/2`), and returned beside the ids.
  defp lose_one(id, now) do
    held = hold(id)

    with %DispatchRun{state: :handed_over} = dispatch_run <- lock(id),
         %Run{} = run <-
           Repo.one(from r in Run, where: r.dispatch_run_id == ^id, lock: "FOR UPDATE"),
         cause when not is_nil(cause) <- cause(dispatch_run, run, now) do
      silenced = if cause == :lost and silent?(run, now), do: silenced(run, now)
      {finish(dispatch_run, run, cause, now, held), silenced, run.id}
    else
      _nothing -> {[], nil, nil}
    end
  end

  # An attached run with no exit whose last heartbeat, or its attach when it has none, is
  # more than `@silence` seconds before `now`, counting the heartbeats stored and not yet
  # folded (`heard/1`): a heartbeat that arrived in time keeps the run, though its
  # projection has not run yet.
  defp silent?(
         %Run{attached_at: %DateTime{} = attached_at, exited_at: nil, exit_state: nil} = run,
         now
       ),
       do:
         past?(DateTime.add(last_heard(run, attached_at), @silence, :second), now) and
           past?(DateTime.add(heard(run), @silence, :second), now)

  defp silent?(%Run{}, _now), do: false

  defp last_heard(%Run{last_heartbeat_at: %DateTime{} = beat}, attached_at),
    do: later(beat, attached_at)

  defp last_heard(%Run{}, attached_at), do: attached_at

  # When the run was last heard, its heartbeats not yet folded counted by their arrival:
  # the latest of its folded last heartbeat, its attach and the arrival of a heartbeat
  # stored and not yet projected. Such a heartbeat counts whichever instance sent it; its
  # projection, within seconds, folds it or leaves it out (`Apiary.Runs.Fold`), and the
  # next check reads the folded heartbeat.
  defp heard(%Run{id: id, attached_at: attached_at} = run) do
    folded = last_heard(run, attached_at)

    case Repo.one(
           from e in Event,
             where: e.run_id == ^id and is_nil(e.projected_at) and e.type == @heartbeat,
             select: max(e.received_at)
         ) do
      %DateTime{} = arrived -> later(arrived, folded)
      nil -> folded
    end
  end

  defp later(a, b), do: if(DateTime.compare(a, b) == :gt, do: a, else: b)

  # The silent run lost for good: `lost`, with the `lost_at` it has or `now`, and its
  # `backstop_at` moved back to the end of its silence, which no later heartbeat or start
  # passes (`Apiary.Runs.Liveness.past_backstop?/2`). `silenced_at` is set to `now` only
  # when the silence ended before that deadline, which then moves: a run past the
  # deadline its attach set ended there.
  defp silenced(%Run{} = run, now) do
    silence_end = DateTime.add(heard(run), @silence, :second)

    moved =
      if past?(run.backstop_at, silence_end),
        do: [],
        else: [backstop_at: silence_end, silenced_at: now]

    changes =
      if run.state in ["pending", "running"],
        do: [state: "lost", lost_at: now],
        else: []

    run
    |> Ecto.Changeset.change([updated_at: now] ++ moved ++ changes)
    |> Repo.update!()
  end

  # A run that builds, lost: its build failed, `lost` at its run key's `attach_by`, never
  # attached, once its machine stopped before it redeemed the run's code, or once silent,
  # else `timed_out` at its backstop. Such a run its exit ended: its build failed,
  # `failed` for a `failed` exit with a reason of a build, `lost` for a `lost` exit, and
  # `timed_out` for a `cancelled` exit with `timeout` where an image serves (`failure/4`);
  # any other exit records nothing. The last good build kept either way; the runs held on the
  # build go on as `Apiary.Environments.build_failed/6` says. A run whose ref is older
  # than the record's image's, or whose reported image is the record's, records nothing,
  # and so does a run whose build was over before its end (`build_over_at`): its end is
  # its work's, and the runs that waited on it were let go then. Where an image still
  # serves the target, the run is queued again and takes it (the moduledoc).
  defp build_ended(_held, %DispatchRun{build_over_at: %DateTime{}}, _cause, %Run{}, _now),
    do: []

  defp build_ended(
         {:build, %Record{} = record, collections, work_item_ids},
         %DispatchRun{} = dispatch_run,
         cause,
         %Run{} = run,
         now
       )
       when cause in [:lost, :run_ended] do
    serves? = Environments.image_serves?(dispatch_run, collections)

    case failure(cause, run, now, serves?) do
      nil ->
        []

      failure ->
        if Environments.newer_build?(record, dispatch_run) or
             Environments.built_by?(record, dispatch_run) do
          []
        else
          :ok = Environments.record_end_failure(record, failure, now)
          held = %{record | failure_cause: failure}

          if serves?,
            do: requeue_for_image(dispatch_run, run),
            else:
              Environments.build_failed(
                held,
                dispatch_run,
                failure,
                collections,
                work_item_ids,
                now
              )
        end
    end
  end

  defp build_ended(_held, _dispatch_run, _cause, %Run{}, _now), do: []

  # A run that builds, ended by its exit `failed` with the reason
  # `environment_image_missing`, after its claim sent it an environment image to start
  # from: the environment images of that name are cleared on the records of the run's
  # workspace, whatever the run's build recorded
  # (`Apiary.Environments.forget_environment_image/3`).
  defp environment_missing(
         {:build, _record, _collections, _work_item_ids},
         %Run{exit_state: "failed", exit_reason: @environment_image_missing} = run,
         :run_ended,
         now
       ) do
    case Built.sent(run) do
      {:ok, _image_destination, {:image, image}} ->
        _count = Environments.forget_environment_image(run.workspace_id, image, now)
        :ok

      _no_image_sent ->
        :ok
    end
  end

  defp environment_missing(_held, %Run{}, _cause, _now), do: :ok

  # A build fails by the run's exit, `failed` with one of the reasons of a build
  # (`@build_failures`), or `lost`; any other exit leaves the build as it was, and the
  # next claim gives a waiting run the build. Where an image serves the target, an exit
  # `cancelled` with `timeout` fails it too, `timed_out`: qory ends so a run whose build
  # passed its limit, and each next claim would give a run the same build.
  defp failure(:run_ended, %Run{exit_state: "failed", exit_reason: reason}, _now, _serves?)
       when reason in @build_failures,
       do: :failed

  defp failure(:run_ended, %Run{exit_state: "lost"}, _now, _serves?), do: :lost

  defp failure(:run_ended, %Run{exit_state: "cancelled", exit_reason: "timeout"}, _now, true),
    do: :timed_out

  defp failure(:run_ended, _run, _now, _serves?), do: nil

  defp failure(:lost, run, now, _serves?),
    do:
      if(stopped?(run) or unattached_past?(run, now) or silent?(run, now),
        do: :lost,
        else: :timed_out
      )

  defp cause(%DispatchRun{}, run, now) do
    cond do
      outcome_or_exit?(run) -> :run_ended
      not is_nil(run.released_at) -> :released
      refused?(run) -> :run_refused
      stopped?(run) -> :lost
      true -> by_exit(exit_stored(run), run, now)
    end
  end

  # What ends the run of the queue as its registered run's end once a projection folded an
  # exit: its exit, or an outcome given before a run of the queue was refused one.
  defp ends?(%DispatchRun{}, %Run{} = run), do: outcome_or_exit?(run)

  # A refusal folded, and no exit, stored or folded, when the run of the queue is locked:
  # the refusal ends the run of the queue. An exit that comes after the fold and before
  # that end decides over the refusal, and the run ends
  # `run_ended`; an exit stored and not yet projected ends it when its projection folds it.
  defp refused?(%Run{} = run),
    do: not is_nil(run.refused_at) and not outcome_or_exit?(run) and is_nil(exit_stored(run))

  # An exit stored and not yet projected: its projection ends the run as its exit. One
  # projected that its fold did not take, skipped by its projection (`Apiary.Runs.Projector`):
  # it came first, so it ends the run of the queue as its exit, and no projection will.
  defp by_exit(:unprojected, _run, _now), do: nil
  defp by_exit(:projected, _run, _now), do: :run_ended

  defp by_exit(nil, run, now),
    do:
      if(unattached_past?(run, now) or past?(run.backstop_at, now) or silent?(run, now),
        do: :lost
      )

  # An exit, or an outcome given before a run of the queue was refused one.
  defp outcome_or_exit?(%Run{} = run),
    do: not is_nil(run.outcome_state) or not is_nil(run.exited_at) or not is_nil(run.exit_state)

  # :unprojected for an exit stored and not yet projected, :projected for one projected
  # only, nil for none.
  defp exit_stored(%Run{id: id}) do
    from(e in Event,
      where: e.run_id == ^id and e.type == @exited,
      select: is_nil(e.projected_at)
    )
    |> Repo.all()
    |> case do
      [] -> nil
      unprojected -> if true in unprojected, do: :unprojected, else: :projected
    end
  end

  # Its machine stopped before it redeemed the run's code (`machine_stopped/1`).
  defp stopped?(%Run{start_failure: "machine_stopped"}), do: true
  defp stopped?(%Run{}), do: false

  defp unattached_past?(%Run{attached_at: nil, attach_by: attach_by}, now),
    do: past?(attach_by, now)

  defp unattached_past?(%Run{}, _now), do: false

  # At or before `now` is not past: as the lost-run check and the attach window have it.
  defp past?(%DateTime{} = at, now), do: DateTime.compare(at, now) == :lt
  defp past?(nil, _now), do: false

  defp locked_run(id), do: Repo.one(from r in Run, where: r.id == ^id, lock: "FOR UPDATE")

  # The run of the queue ended with `cause`, and `detail` kept on it, its live dispatch
  # with the cause, a stale one not yet ended `run_ended`, and the slot freed once where
  # no machine is left (`Apiary.Dispatches.Slots`). Its workspace's queue changed,
  # whether or not the slot was freed. Its end may leave its workflow's overrides unused
  # (`Apiary.Processes.delete_leftovers_after_runs/1`).
  # A cause of a handover that cannot form a run (`Apiary.Dispatches.Handover.unformed/0`)
  # comes with the outcome `error`, as at the claim.
  defp end_locked(%DispatchRun{id: id, workspace_id: workspace_id} = run, cause, now, detail) do
    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^id),
        set:
          [state: :ended, end_cause: cause, end_detail: detail, updated_at: now] ++
            unformed_outcome(run, cause)
      )

    :ok = Apiary.Processes.delete_leftovers_after_runs([id])

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^id,
          where: is_nil(d.ended_at) and is_nil(d.stale_at) and not is_nil(d.handed_over_at)
        ),
        set: [ended_at: now, end_cause: cause, updated_at: now]
      )

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^id,
          where: is_nil(d.ended_at) and not is_nil(d.stale_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    Enum.uniq([workspace_id | Slots.free({:runs, [id]}, now)])
  end

  defp now, do: Apiary.Dispatches.now()

  defp in_transaction! do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "a run of the queue ends inside the caller's transaction")
  end
end

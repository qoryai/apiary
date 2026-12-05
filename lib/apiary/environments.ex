defmodule Apiary.Environments do
  @moduledoc false

  # The environment records of the collections (`Apiary.Environments.Record`), one per
  # node pool and collection: what the last run that built a collection's environment
  # image for a pool built, for which `environment_ref`, whether a Rebuild marked it
  # stale, and how its last build failed.
  #
  # The reads here serve the paths that give, record and use a build: they ask nothing
  # of `Apiary.Access`, and whoever answers a person with them asks it first. A person's
  # Rebuild (`rebuild/2`) and what a target's page says (`section/2`) ask it themselves.
  #
  # ## Who builds: `claim_image/2`, `held/1` and `make_record/2`
  #
  # A pool builds a collection's `environment_ref` when a run needs it, and never ahead
  # of one: a listing, an assign and a new node pool start no build. A build pushes its
  # image to the instance's registry, so an instance without one
  # (`Apiary.Registry.configured?/0`) gives no build and holds no run, and a Rebuild there
  # answers `{:error, :not_found}`: the rules here that ask whether a domain builds
  # environment images (`holds?/1`) read no, and the runs start in the pool's default
  # image. A target's page shows that, with no Rebuild (`section/2`, `:no_registry`).
  #
  # In a workspace whose domain builds environment images (`holds?/1`,
  # `Apiary.Lingo.Domain.prebuilds?/1`), a run of a work item whose target a live
  # collection of the workspace with an `environment_ref` has needs that collection's
  # image for the pool that claims it: the image of a record of the pool, not stale,
  # whose `built_ref` is its collection's `environment_ref`, built for the target. The
  # first run a claim of the pool takes while there is no such image and no run builds
  # it is the run that builds it: `claim_image(pool, work_item)` answers
  # `{:build, collection}`, the first named collection of the target by id, and the
  # claim (`Apiary.Dispatches.claim/4`) writes on the run of the queue the collection
  # (`source_collection_id`), the pool (`pool_id`) and the collection's
  # `environment_ref` with `environment_ref_at`, the run's build marker
  # (`Apiary.Dispatches.DispatchRun.builds?/1`), and makes the record of the collection
  # and pool where there is none (`make_record/2`). Any run may build: its claim gives it
  # the `build` member and the registry's push credential
  # (`Apiary.Dispatches.Handover`, `Apiary.Registry.RunAccess`), and its configuration
  # names no image. The claim holds the pool's row, and the index
  # `dispatch_runs_live_build_index` keeps one run claimed or handed over whose build is
  # not over per collection, pool and `environment_ref`.
  #
  # A run's build is over once the run stored its first `dev.qory.run.built` or
  # `dev.qory.session.started` event: the receiver sets its `build_over_at` in the
  # transaction that stores that event (`Apiary.Runs.Ingest`), the moment its push ends
  # (`Apiary.Registry.RunAccess`). The run goes on, and builds for no other run.
  #
  # Every other waiting run of that target is held on the building run while it is
  # claimed or handed over, its build is not over, and no image serves the target
  # (`held/1`, a subquery on the run as `:run`): a claim of the pool takes no held run,
  # and `claim_image/2` answers `:held` for one a build started for after the claim's
  # read, so the claim leaves it waiting. A run whose target no collection names, or of a
  # workspace whose domain builds no environment images, is never held and starts in the
  # pool's default image. With no live building run, a waiting run is not held: the next
  # claim gives it the build. So a key change while runs wait is built by the next run
  # that a claim of each pool takes, and so is an image that serves no run once a build
  # is over: one a Rebuild during the build left stale, one the registry lost
  # (`forget_image/3`), or none, for a run that started its session with no report.
  # The instance's pool (`workspace_id` nil) does the same for the runs of every
  # workspace it serves, and its records are in their collection's workspace.
  #
  # `claim_image/2` answers `{:ok, image}` for the image `image_for/3` reads in the work
  # item's workspace, and `{:ok, nil}` for the pool's default where nothing holds the
  # run. `Apiary.Dispatches.Handover` writes the image on the registered run
  # (`configured_image`), which its attach gives the run (`Apiary.Runs.Attach`).
  #
  # ## A build ended: `hold_build/3`, `record_end_failure/3` and `build_failed/6`
  #
  # The end of a run that builds, after its handover (`Apiary.Dispatches.RunEnd`), first
  # calls `hold_build(pool_id, collection_id, work_item_id)`: the connections of the live
  # collections of the target that name an `environment_ref` `FOR SHARE`, by id, then
  # those collections `FOR SHARE`, by id, as a Rebuild holds them; then the run's work
  # item and the work items in Explore of the workspace with that target and a waiting
  # run, read without a lock, `FOR UPDATE`, by id, in one statement; then the record
  # `FOR UPDATE` (`lock_record/2`), before the run of the queue. The end of the runs held
  # on the build writes each one's place in its stage (`Apiary.Stages.run_ended/2`), so
  # their work items are locked `FOR UPDATE` from the start.
  #
  # Only a build that did not land counts as one that ended badly: a run whose image was
  # recorded (`Apiary.Dispatches.Built`), or whose build is over (`build_over_at`), ends
  # as any other run, whatever its work did after.
  # `record_end_failure(record, cause, now)` records the last build as failed,
  # with `now` and no reason: `lost` when the run's gateway never attached it by its run
  # key's `attach_by`, or its exit was `lost`; `timed_out` when it had no exit by its
  # backstop; `failed` when its exit is `failed` with a reason of the build
  # (`prebuild_failed`, `prebuilt_image_too_large`, `environment_image_missing`). The last
  # good build is left as it was. A run whose ref is older than the image's, or that made
  # the image, records nothing (`newer_build?/2`, `built_by?/2`).
  #
  # `build_failed(record, dispatch_run, cause, collections, work_item_ids, now)` then
  # acts on the runs held on the build, only while the run's `environment_ref` is still
  # its collection's. The first loss of that ref, `lost` with a `lost_ref` that is not the
  # ref, on a live pool, sets `lost_ref` and ends no run: the held runs wait, and the next
  # claim of the pool gives one of them the build again. A failure (`failed`, or
  # `timed_out`), a second loss, or a loss on a deleted pool clears `lost_ref`; then,
  # unless a live pool keeps an image of the target from its collection's
  # `environment_ref`, or another run builds that `environment_ref` for a live pool, its
  # build not over (`live_builds/2`), the waiting runs of those work items, held for the
  # target, end `build_failed` with the outcome `error` (`Apiary.Dispatches.end_held/4`):
  # a failure on one pool ends no run that another pool's build may still serve. A run
  # that comes to wait later gives the next claim of each pool a build again.
  #
  # ## A run's image: `image_for/2`
  #
  # `image_for(pool, target)` is the image a run of `pool` for `target` starts in: of the
  # live collections assigned to the pool's workspace with that target and an
  # `environment_ref`, and of their records for the pool, not stale, built for that
  # target (`built_target_system`, `built_target_path`) whose `built_ref` is the
  # collection's `environment_ref`, the one built last (`built_at`) gives its `image`; nil
  # when there is none, and nil when that image is not under the organisation's place in
  # the registry, `<QORY_REGISTRY>/<instance>/<organisation>/` (`Apiary.Registry.Names`):
  # a build's image is checked against the place its run was sent
  # (`Apiary.Dispatches.Built`), and an image stored before that check may be elsewhere.
  # Such an image still counts as built for `held/1`, so a claim gives its run the pool's
  # default.
  #
  # ## A build recorded: `record_build/4`
  #
  # `record_build(dispatch_run, build, built_target, now)` records the build of a run
  # that builds on the record of its pool and collection, which the caller locked first
  # (`lock_record/2`): `image`, `size`, `commit`, `reported_ref`, the `environment_ref`
  # the job reported, kept as it is, `built_ref`, the `environment_ref` the claim gave the
  # run, `built_at`, `now`, the built target (`built_target_system`,
  # `built_target_path`), the registered run's target, and `built_queued_at`, when the
  # run took the `environment_ref` it built (`environment_ref_at`). The last failure and
  # `lost_ref` are cleared, and so is `stale_at`, unless it is later than the run's
  # `environment_ref_at`: a Rebuild pressed while the run built asked for a build after
  # it, so the record stays stale, its image serves no run, and the next run builds
  # again. A record that is missing is made with the build. The image serves a run only through `built_ref`: the reported ref is stored as
  # the job reports it, with no check. The runs held on the build then wait for no build,
  # and the next claims give them the image.
  #
  # ## A build whose ref is older than the image's: `newer_build?/2`
  #
  # `newer_build?(record, dispatch_run)` is whether the image `record` keeps was made by
  # a run that took its `environment_ref` after `dispatch_run` took its
  # (`built_queued_at` later than the run's `environment_ref_at`), asked under the record's
  # lock: an older build never replaces a newer one. Then neither a build nor a failure
  # of `dispatch_run` is written on the record, and the run ends as it would otherwise. A
  # record that is missing, or keeps no `built_queued_at`, is never newer.
  #
  # `built_by?(record, dispatch_run)` is whether the image `record` keeps was made by
  # `dispatch_run`: its `built_queued_at` is the run's `environment_ref_at`. The end of
  # that run by a `failed` or `lost` exit then records no failure, so its build stays the
  # last good one in either order of its report and its exit
  # (`Apiary.Dispatches.RunEnd`), and a second report of it writes nothing
  # (`Apiary.Dispatches.Built`).
  #
  # ## An image missing: `hold_missing/3`, `lock_missing/3` and `forget_image/3`
  #
  # A run started in the image its pool's record gave it (`runs.configured_image`), whose
  # exit is `failed` with the reason `image_missing`: the registry has no such image. The
  # end of its run of the queue (`Apiary.Dispatches.RunEnd`) first calls
  # `hold_missing(pool_id, target, image)`: the collections of the records of the pool
  # that claimed the run whose image is that image, built for the run's target, read
  # without a lock, held `FOR SHARE`, by id, after their connections, `FOR SHARE`, by id,
  # as a Rebuild holds them. It then locks its work item `FOR UPDATE`, then calls
  # `lock_missing(pool_id, target, image)`: those records `FOR UPDATE`, by collection,
  # before the run of the queue. `forget_image(records, collections, now)` then clears
  # the build of each record, `image`, `size`, `commit`, `built_at`, `reported_ref`,
  # `built_ref`, the built target and `built_queued_at`, so `image_for/2` gives that image
  # to no run; the last failure is left as it is. The run that made the image does not
  # store it again: a projection stores a run's build only in the pass that folds its
  # report of the lowest sequence, and a rebuild of the run's projection stores none
  # (`Apiary.Runs.Projector`). The end then queues the next run of the take in with the
  # attempt total raised by one (`Apiary.Dispatches.requeue_for_image/1`), unless the
  # run that ended came from such a requeue: the next claim of each pool gives a run of
  # the target the build.
  #
  # ## A member's Rebuild: `rebuild/2`
  #
  # `rebuild(scope, target)` is the Rebuild of a target's page
  # (`target.rebuild_environment`, asked of the target's workspace): for each live
  # collection assigned to the target's workspace with the target's system and path and an
  # `environment_ref`, and each live node pool of that workspace, it marks the record
  # stale (`stale_at`), with an image or not, where it is not stale yet or a run that
  # builds it took its ref since it was marked, and clears its `lost_ref`, so a loss
  # after it is a first loss. A stale image serves no run, so the next run of the target that a
  # claim of each pool takes builds it again, changed or not; a build running while the
  # Rebuild is pressed stores its image stale (`record_build/4`), so the run after it
  # builds again. Before the records, it locks the connections of the
  # collections `FOR SHARE`, by id, then the collections `FOR SHARE`, by id, in the order
  # a Backlog switch holds them (`Apiary.Adapters.Collections`); then their records
  # `FOR UPDATE`, by collection and then pool, in one statement: the order of
  # `Apiary.Dispatches.Slots`. One audit entry about the target, with how many records it
  # marked, and none when it marked none. It answers `{:ok, count}`, `Apiary.Access`'s
  # refusal, or `{:error, :not_found}` for a target that names no environment in its
  # workspace, whose workspace has no node pool, or whose workspace's domain builds no
  # environment images.
  #
  # ## What a target's page says: `section/2`
  #
  # `section(scope, target)` is the environment of a target of the scope's workspace, to a
  # person who may read the workspace's work items (`work_item.read`, the feature
  # `factory`'s), in a workspace whose domain builds environment images, nil for anyone
  # else and in any other workspace: `state`, `:no_pool` where the workspace has no live
  # node pool, `:no_environment` where no live collection assigned to the workspace with
  # the target names an `environment_ref`, no pool's record of one keeps an image, and no
  # run builds one, `:no_registry` where one of those collections names an
  # `environment_ref` on an instance without a registry (`Apiary.Registry.configured?/0`),
  # with no pool lines: no build runs there and the target's runs start in the pool's
  # default image; else `:pools`; `named`, whether one of those collections names an
  # `environment_ref`; and `pools`, one line for each live pool of the workspace, by id.
  # Where the target names an environment, a pool's line gives the image a run of the
  # target on the pool is given (`image_for/2`): the newest record of those collections
  # for the pool, not stale, built for the target whose `built_ref` is its collection's
  # `environment_ref`, with its image, `built_at` and `commit`, and `serves` `:image`;
  # where that record's image is outside the organisation's place in the registry
  # (`own?/2`), `serves` `:default`, with no image, as the run starts in the pool's
  # default; where there is none, `serves` is `:held`, as the target's next run builds the
  # image and the others wait for it (`held/1`), with no image, whatever older image a
  # record keeps. Where the target names none, `serves` is `:retired` where a record of
  # the pool keeps an image, else `:default`. `failure` is the cause of the last failure
  # those records keep, where it failed after the newest build any of them keeps, nil for
  # none; `running` is whether a run of those collections builds for the pool, claimed or
  # handed over, its build not over.

  import Ecto.Query, only: [dynamic: 2, from: 2, update: 3]

  alias Apiary.{Access, Audit, Dispatches, InstanceConfig, Registry, Repo}

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Registry.Names
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  # fetch/2 is the record of the pool `pool_id` and the collection `collection_id`, or nil.
  @doc false
  @spec fetch(Ecto.UUID.t(), Ecto.UUID.t()) :: Record.t() | nil
  def fetch(pool_id, collection_id) when is_binary(pool_id) and is_binary(collection_id),
    do: Repo.get_by(Record, pool_id: pool_id, source_collection_id: collection_id)

  # for_collection/1 is every record of the collection `collection_id`, of any pool and
  # workspace, the oldest first.
  @doc false
  @spec for_collection(Ecto.UUID.t()) :: [Record.t()]
  def for_collection(collection_id) when is_binary(collection_id) do
    Repo.all(
      from r in Record,
        where: r.source_collection_id == ^collection_id,
        order_by: [asc: r.inserted_at, asc: r.id]
    )
  end

  ## The record of a build

  # lock_record/2 locks the record of the pool `pool_id` and the collection
  # `collection_id` `FOR UPDATE`, inside the caller's transaction: the record, or nil.
  @doc false
  @spec lock_record(Ecto.UUID.t(), Ecto.UUID.t()) :: Record.t() | nil
  def lock_record(pool_id, collection_id) when is_binary(pool_id) and is_binary(collection_id) do
    in_transaction!("lock_record/2")

    Repo.one(
      from r in Record,
        where: r.pool_id == ^pool_id and r.source_collection_id == ^collection_id,
        lock: "FOR UPDATE"
    )
  end

  # hold_build/3 holds, inside the caller's transaction, what the end of a run that builds
  # for the node pool `pool_id` and the collection `collection_id` holds before its run of the
  # queue (the moduledoc): the connections of the target's collections `FOR SHARE`, then
  # those collections `FOR SHARE`, by id (`hold_named/1`); then the work items in Explore
  # with the collection's target and a waiting run, in its workspace, read without a lock,
  # with the run's work item `FOR UPDATE`, by id; then the record `FOR UPDATE`
  # (`lock_record/2`):
  # `{:build, record, collections, work_item_ids}`. A collection with no workspace or no
  # target holds its record alone.
  @doc false
  @spec hold_build(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:build, Record.t() | nil, [Collection.t()], [Ecto.UUID.t()]}
  def hold_build(pool_id, collection_id, work_item_id)
      when is_binary(pool_id) and is_binary(collection_id) and is_binary(work_item_id) do
    in_transaction!("hold_build/3")

    case Repo.get(Collection, collection_id) do
      %Collection{workspace_id: workspace_id, target_system: system, target_path: path} =
          collection
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) ->
        collections =
          hold_named(%Target{
            organisation_id: collection.organisation_id,
            workspace_id: workspace_id,
            system: system,
            path: path
          })

        waiting =
          from r in DispatchRun,
            where: r.work_item_id == parent_as(:work_item).id,
            where: r.step != ^DispatchRun.prebuild() and fragment("? = 'waiting'", r.state),
            select: 1

        work_item_ids =
          Repo.all(
            from w in WorkItem,
              as: :work_item,
              where: w.workspace_id == ^workspace_id and w.state == :exploring,
              where: w.target_system == ^system and w.target_path == ^path,
              where: exists(waiting),
              select: w.id
          )

        locked = lock_waiting(work_item_ids, work_item_id)

        {:build, lock_record(pool_id, collection_id), collections, locked}

      _no_workspace_or_target ->
        [] = lock_waiting([], work_item_id)
        {:build, lock_record(pool_id, collection_id), [], []}
    end
  end

  # build_failed/6 applies the end of the run that builds `dispatch_run`, whose last build
  # `record_end_failure/3` recorded as failed by `failure`, to the runs held for its
  # build, inside the caller's transaction, under what `hold_build/3` held: `collections`
  # and the work items `work_item_ids` (the moduledoc). The first loss (`:lost`) of an
  # `environment_ref` that is still its collection's sets `lost_ref` and ends no run, so
  # the next claim of the pool gives a held run the build again; a failure (`:failed` or `:timed_out`), a second loss, or a loss on a
  # deleted pool ends the waiting runs held for the target `build_failed`, unless a live
  # pool has an image for the target from its collection's `environment_ref`, or another
  # run builds it for a live pool. What changed, for `Apiary.Dispatches.broadcast/1`.
  @doc false
  @spec build_failed(
          Record.t(),
          DispatchRun.t(),
          :lost | :timed_out | :failed,
          [Collection.t()],
          [Ecto.UUID.t()],
          DateTime.t()
        ) :: [Ecto.UUID.t() | tuple]
  def build_failed(
        %Record{} = record,
        %DispatchRun{environment_ref: ref} = dispatch_run,
        failure,
        collections,
        work_item_ids,
        %DateTime{} = now
      ) do
    in_transaction!("build_failed/6")
    pool = Repo.get(Node, record.pool_id)

    case Enum.find(collections, &(&1.id == dispatch_run.source_collection_id)) do
      %Collection{environment_ref: ^ref} = collection ->
        if failure == :lost and record.lost_ref != ref and
             match?(%Node{kind: :pool, deleted_at: nil}, pool) do
          {1, _rows} =
            Repo.update_all(from(r in Record, where: r.id == ^record.id),
              set: [lost_ref: ref, updated_at: now]
            )

          []
        else
          {_count, _rows} =
            Repo.update_all(
              from(r in Record, where: r.id == ^record.id and not is_nil(r.lost_ref)),
              set: [lost_ref: nil, updated_at: now]
            )

          end_held(collection, dispatch_run, work_item_ids, now)
        end

      _no_longer_its_ref ->
        []
    end
  end

  # The waiting runs held for the target of `collection` end `build_failed`, unless a
  # live pool of its workspace has an image for the target from its collection's
  # `environment_ref`, which a claim of that pool gives them, or a run other than
  # `dispatch_run`, the one whose build failed, builds that `environment_ref` for a live
  # pool, its build not over (`live_builds/0`), and they wait on it.
  defp end_held(%Collection{} = collection, %DispatchRun{id: failed_id}, work_item_ids, now) do
    target = %{system: collection.target_system, path: collection.target_path}

    served? =
      Repo.exists?(
        from [r, c] in served(collection.workspace_id, target.system, target.path),
          join: n in Node,
          on: n.id == r.pool_id and n.kind == :pool and is_nil(n.deleted_at),
          where: r.built_ref == c.environment_ref
      )

    building? =
      Repo.exists?(
        from [b, c] in live_builds(),
          join: n in Node,
          on: n.id == b.pool_id and n.kind == :pool and is_nil(n.deleted_at),
          where: b.id != ^failed_id,
          where: c.workspace_id == ^collection.workspace_id and is_nil(c.ended_at),
          where: c.target_system == ^target.system and c.target_path == ^target.path
      )

    if served? or building?,
      do: [],
      else: Dispatches.end_held(work_item_ids, collection.workspace_id, target, now)
  end

  # The work items whose runs wait for a build, and the work item of the run that built,
  # `FOR UPDATE`, by id, in one statement (the moduledoc): the ids of the first that were
  # found.
  defp lock_waiting(work_item_ids, builder_work_item_id) do
    ids = Enum.uniq([builder_work_item_id | work_item_ids])

    locked =
      Repo.all(
        from w in WorkItem,
          where: w.id in ^ids,
          order_by: w.id,
          select: w.id,
          lock: "FOR UPDATE"
      )

    Enum.filter(locked, &(&1 in work_item_ids))
  end

  # make_record/2 inserts the environment record of `collection` for the node pool
  # `pool_id`, where there is none, inside the caller's transaction: a claim makes it for
  # the run it gives the build (`Apiary.Dispatches.claim/4`), so the run's end can record
  # its failure there (`record_end_failure/3`). Where there is one whose `lost_ref` is not
  # the collection's `environment_ref`, the key changed since that loss, so it clears
  # `lost_ref`: a loss of the new key is a first loss.
  @doc false
  @spec make_record(Collection.t(), Ecto.UUID.t()) :: :ok
  def make_record(%Collection{} = collection, pool_id) when is_binary(pool_id) do
    in_transaction!("make_record/2")
    now = DateTime.utc_now()

    {_count, _rows} =
      Repo.insert_all(
        Record,
        [
          %{
            id: Ecto.UUID.generate(),
            organisation_id: collection.organisation_id,
            workspace_id: collection.workspace_id,
            pool_id: pool_id,
            source_collection_id: collection.id,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: other_key_lost(collection.environment_ref, now),
        conflict_target: [:pool_id, :source_collection_id]
      )

    :ok
  end

  # The update of a record whose `lost_ref` is not `ref`; nothing for a collection with no
  # `environment_ref`.
  defp other_key_lost(ref, now) when is_binary(ref),
    do:
      from(r in Record,
        where: not is_nil(r.lost_ref) and r.lost_ref != ^ref,
        update: [set: [lost_ref: nil, updated_at: ^now]]
      )

  defp other_key_lost(nil, _now), do: :nothing

  # record_end_failure/3 records the last build of `record`, locked by `lock_record/2`,
  # as failed by the end of its run that builds, `cause` (`:lost`, `:timed_out` or `:failed`), at
  # `now`, inside the caller's transaction (the moduledoc).
  @doc false
  @spec record_end_failure(Record.t(), :lost | :timed_out | :failed, DateTime.t()) :: :ok
  def record_end_failure(%Record{id: id}, cause, %DateTime{} = now)
      when is_binary(id) and cause in [:lost, :timed_out, :failed] do
    in_transaction!("record_end_failure/3")

    {1, _rows} =
      Repo.update_all(from(r in Record, where: r.id == ^id),
        set: [failure_cause: cause, failure_reason: nil, failed_at: now, updated_at: now]
      )

    :ok
  end

  ## A run's image

  # image_for/2 is the image a run of `pool`, a workspace's pool, for `target` starts in,
  # or nil (the moduledoc).
  @doc false
  @spec image_for(Node.t(), %{system: String.t(), path: String.t()}) :: String.t() | nil
  def image_for(%Node{kind: :pool, workspace_id: workspace_id} = pool, target)
      when is_binary(workspace_id),
      do: image_for(pool, workspace_id, target)

  # image_for/3 is the image a run of `pool` in the workspace `workspace_id` for `target`
  # starts in, or nil: the instance's pool's runs are in many workspaces. Only an image
  # under the workspace's organisation in the registry (`own?/2`) is given.
  @doc false
  @spec image_for(Node.t(), Ecto.UUID.t(), %{system: String.t(), path: String.t()}) ::
          String.t() | nil
  def image_for(%Node{kind: :pool} = pool, workspace_id, %{system: system, path: path} = target)
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) do
    image = stored_image(pool, workspace_id, target)
    if own?(image, workspace_id), do: image
  end

  # The image the newest build of `target` for `pool` stored, whatever its place: what
  # holds a run (`held/1`) reads too.
  defp stored_image(%Node{id: pool_id}, workspace_id, %{system: system, path: path}) do
    Repo.one(
      from [r, c] in served(workspace_id, system, path),
        where: r.pool_id == ^pool_id and r.built_ref == c.environment_ref,
        order_by: [desc: r.built_at, desc: r.id],
        limit: 1,
        select: r.image
    )
  end

  # Whether `image` is under the registry's place of the organisation of the workspace
  # `workspace_id`, `<QORY_REGISTRY>/<instance>/<organisation>/`
  # (`Apiary.Registry.Names`): the only place a run of the organisation that builds is
  # sent to push (`Apiary.Dispatches.Built`). An image stored before that check, at another
  # place, is given to no run. False on an instance without a registry (`placed?/2`
  # alone does not ask).
  defp own?(image, workspace_id), do: Registry.configured?() and placed?(image, workspace_id)

  # Whether `image` is under that place, whatever the feature `registry` says: false
  # where `QORY_REGISTRY` is unset, and where the instance's registry name is not made
  # yet, as no image can be under it. The name is read, never made, here.
  defp placed?(image, workspace_id) when is_binary(image) do
    with {:ok, %{service: service}} <-
           Registry.parse(Application.get_env(:apiary, :registry_setting)),
         instance when is_binary(instance) <- InstanceConfig.read_registry_instance(),
         organisation_id when is_binary(organisation_id) <-
           Repo.one(from w in Workspace, where: w.id == ^workspace_id, select: w.organisation_id) do
      String.starts_with?(
        image,
        "#{service}/#{instance}/#{Names.organisation(organisation_id)}/"
      )
    else
      _no_registry_name_or_workspace -> false
    end
  end

  defp placed?(nil, _workspace_id), do: false

  # The records of the workspace `workspace_id` that keep an image built for the target
  # `system` and `path`, of a live collection with that target and an `environment_ref`,
  # each joined to its collection (the moduledoc): `image_for/2` gives the newest of a
  # pool's whose `built_ref` is its collection's `environment_ref`, and `section/2`
  # shows the newest of a pool's.
  defp served(workspace_id, system, path) do
    from r in Record,
      join: c in Collection,
      on: c.id == r.source_collection_id,
      where: not is_nil(r.image) and is_nil(r.stale_at),
      where: r.built_target_system == ^system and r.built_target_path == ^path,
      where: c.workspace_id == ^workspace_id and is_nil(c.ended_at),
      where: not is_nil(c.environment_ref),
      where: c.target_system == ^system and c.target_path == ^path
  end

  # claim_image/2 is the image a claim of `pool` gives a run of `work_item` (the
  # moduledoc): `{:ok, image}` for the image `image_for/2` reads for its target,
  # `{:ok, nil}` for a run that starts in the pool's default, `:held` for a run held on a
  # run that builds its target's image for the pool (`held/1`), and `{:build, collection}`
  # for a run that builds it, the first one a claim of the pool takes while no image and
  # no building run serve its target: the collection whose `environment_ref` it builds,
  # the first by id of the target's named collections. A stored image outside the
  # organisation's place in the registry (`own?/2`) holds no run, as `held/1` reads it,
  # and is not given: the run starts in the pool's default. The claim holds the pool's
  # row, so two claims of one pool never give two runs the same build.
  @doc false
  @spec claim_image(Node.t(), WorkItem.t()) ::
          {:ok, String.t() | nil} | :held | {:build, Collection.t()}
  def claim_image(
        %Node{kind: :pool} = pool,
        %WorkItem{workspace_id: workspace_id, target_system: system, target_path: path}
      )
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) do
    target = %{system: system, path: path}

    cond do
      not prebuilt?(workspace_id) ->
        {:ok, nil}

      image = stored_image(pool, workspace_id, target) ->
        {:ok, own_image(image, workspace_id)}

      true ->
        case named(workspace_id, target) do
          [] ->
            {:ok, nil}

          [first | _rest] = collections ->
            if Repo.exists?(live_builds(pool.id, Enum.map(collections, & &1.id))),
              do: :held,
              else: {:build, first}
        end
    end
  end

  def claim_image(%Node{}, %WorkItem{}), do: {:ok, nil}

  # own_image/2 is `image` where it is under the registry's place of the organisation of
  # the workspace `workspace_id` (`placed?/2`), else nil: what a run is given of an image
  # a claim read. An attach reads its run's `configured_image` through it too: the claim
  # that set it had a registry, and the attach checks the image's place alone.
  @doc false
  @spec own_image(String.t() | nil, Ecto.UUID.t()) :: String.t() | nil
  def own_image(image, workspace_id) when is_binary(workspace_id),
    do: if(placed?(image, workspace_id), do: image)

  # built_for_target?/3 is whether `image`, pinned by its digest, is at the place where a
  # build for the target `target_id` of the organisation `organisation_id` pushes its
  # image (`Apiary.Registry.RunAccess.destinations/1`): the one place a build's image is
  # recorded from (`Apiary.Dispatches.Built`). False without a registry name or target.
  @doc false
  @spec built_for_target?(String.t() | nil, Ecto.UUID.t(), Ecto.UUID.t() | nil) :: boolean
  def built_for_target?(image, organisation_id, target_id)
      when is_binary(image) and is_binary(organisation_id) and is_binary(target_id) do
    with [place, digest] <- String.split(image, "@sha256:"),
         true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, digest),
         {:ok, %{service: service}} <-
           Registry.parse(Application.get_env(:apiary, :registry_setting)),
         instance when is_binary(instance) <- InstanceConfig.read_registry_instance(),
         public_id when is_binary(public_id) <-
           Repo.one(from t in Target, where: t.id == ^target_id, select: t.public_id) do
      place == "#{service}/#{Names.target_name(instance, organisation_id, public_id)}"
    else
      _none -> false
    end
  end

  def built_for_target?(_image, _organisation_id, _target_id), do: false

  # The live collections assigned to the workspace `workspace_id` with the target and an
  # `environment_ref`, by id.
  defp named(workspace_id, %{system: system, path: path}) do
    Repo.all(
      from c in Collection,
        where: c.workspace_id == ^workspace_id and is_nil(c.ended_at),
        where: c.target_system == ^system and c.target_path == ^path,
        where: not is_nil(c.environment_ref),
        order_by: c.id
    )
  end

  ## A build whose ref is older than the image's

  # newer_build?/2 is whether the image of `record`, locked by `lock_record/2`, was made by
  # a run that took its `environment_ref` after `dispatch_run` took its (the
  # moduledoc).
  @doc false
  @spec newer_build?(Record.t() | nil, Apiary.Dispatches.DispatchRun.t()) :: boolean
  def newer_build?(
        %Record{built_queued_at: %DateTime{} = built_queued_at},
        %Apiary.Dispatches.DispatchRun{environment_ref_at: %DateTime{} = ref_at}
      ),
      do: DateTime.compare(ref_at, built_queued_at) == :lt

  def newer_build?(_record, %Apiary.Dispatches.DispatchRun{}), do: false

  # built_by?/2 is whether the image of `record`, locked by `lock_record/2`, was made by
  # the run `dispatch_run`: the record's `built_queued_at` is when `dispatch_run`
  # took its `environment_ref` (the moduledoc).
  @doc false
  @spec built_by?(Record.t() | nil, Apiary.Dispatches.DispatchRun.t()) :: boolean
  def built_by?(
        %Record{built_queued_at: %DateTime{} = built_queued_at},
        %Apiary.Dispatches.DispatchRun{environment_ref_at: %DateTime{} = ref_at}
      ),
      do: DateTime.compare(ref_at, built_queued_at) == :eq

  def built_by?(_record, %Apiary.Dispatches.DispatchRun{}), do: false

  ## An image missing

  # hold_missing/3 holds `FOR SHARE`, inside the caller's transaction, the collections of
  # the records of the node pool `pool_id` whose image is `image`, built for `target`,
  # read without a lock, by id, after their connections `FOR SHARE`, by id (the
  # moduledoc): the collections held. A collection of a connection the first read did not
  # find is left out, as its connection is not held.
  @doc false
  @spec hold_missing(Ecto.UUID.t(), %{system: String.t(), path: String.t()}, String.t()) ::
          [Collection.t()]
  def hold_missing(pool_id, %{system: system, path: path}, image)
      when is_binary(pool_id) and is_binary(system) and is_binary(path) and is_binary(image) do
    in_transaction!("hold_missing/3")

    collection_ids =
      from r in Record,
        where: r.pool_id == ^pool_id and r.image == ^image,
        where: r.built_target_system == ^system and r.built_target_path == ^path,
        select: r.source_collection_id

    collections = from c in Collection, where: c.id in subquery(collection_ids), order_by: c.id

    connection_ids =
      Repo.all(from c in collections, select: c.connection_id)
      |> Enum.uniq()
      |> Enum.sort()

    held =
      Repo.all(
        from k in Connection,
          where: k.id in ^connection_ids,
          order_by: k.id,
          lock: "FOR SHARE",
          select: k.id
      )

    Repo.all(from c in collections, where: c.connection_id in ^held, lock: "FOR SHARE")
  end

  # lock_missing/3 locks `FOR UPDATE`, inside the caller's transaction, the records of the
  # node pool `pool_id` whose image is `image`, built for `target`, by collection: the
  # records (the moduledoc).
  @doc false
  @spec lock_missing(Ecto.UUID.t(), %{system: String.t(), path: String.t()}, String.t()) ::
          [Record.t()]
  def lock_missing(pool_id, %{system: system, path: path}, image)
      when is_binary(pool_id) and is_binary(system) and is_binary(path) and is_binary(image) do
    in_transaction!("lock_missing/3")

    Repo.all(
      from r in Record,
        where: r.pool_id == ^pool_id and r.image == ^image,
        where: r.built_target_system == ^system and r.built_target_path == ^path,
        order_by: [r.source_collection_id, r.pool_id],
        lock: "FOR UPDATE"
    )
  end

  # forget_image/3 clears the image of `records`, locked by `lock_missing/3`, at `now`,
  # inside the caller's transaction (the moduledoc): the next claim of each pool gives a
  # run of the target the build again. `collections` are those `hold_missing/3` held.
  @doc false
  @spec forget_image([Record.t()], [Collection.t()], DateTime.t()) :: :ok
  def forget_image([], _collections, %DateTime{}), do: :ok

  def forget_image(records, collections, %DateTime{} = now)
      when is_list(records) and is_list(collections) do
    in_transaction!("forget_image/3")
    ids = Enum.map(records, & &1.id)

    {_count, _rows} =
      Repo.update_all(from(r in Record, where: r.id in ^ids),
        set: [
          image: nil,
          size: nil,
          commit: nil,
          built_at: nil,
          reported_ref: nil,
          built_ref: nil,
          built_target_system: nil,
          built_target_path: nil,
          built_queued_at: nil,
          updated_at: now
        ]
      )

    :ok
  end

  ## A build recorded

  # record_build/4 records the build of the run that builds `dispatch_run`, built for
  # `built_target` (nil for none), at `now`, inside the caller's transaction, which locked
  # the record first (the moduledoc).
  @doc false
  @spec record_build(
          Apiary.Dispatches.DispatchRun.t(),
          %{
            image: String.t(),
            size: pos_integer,
            commit: String.t(),
            environment_ref: String.t()
          },
          %{system: String.t(), path: String.t()} | nil,
          DateTime.t()
        ) :: :ok
  def record_build(
        %Apiary.Dispatches.DispatchRun{pool_id: pool_id, source_collection_id: collection_id} =
          run,
        %{image: image, size: size, commit: commit, environment_ref: reported_ref},
        built_target,
        %DateTime{} = now
      )
      when is_binary(pool_id) and is_binary(collection_id) do
    in_transaction!("record_build/4")

    {system, path} =
      if built_target, do: {built_target.system, built_target.path}, else: {nil, nil}

    built = [
      image: image,
      size: size,
      commit: commit,
      built_at: now,
      reported_ref: reported_ref,
      built_ref: run.environment_ref,
      built_target_system: system,
      built_target_path: path,
      built_queued_at: run.environment_ref_at,
      failure_cause: nil,
      failure_reason: nil,
      failed_at: nil,
      lost_ref: nil,
      updated_at: now
    ]

    # A Rebuild pressed after the run took its ref asked for a build after this one: the
    # record stays stale.
    ref_at = run.environment_ref_at

    on_conflict =
      from(r in Record, update: [set: ^built])
      |> update([r],
        set: [
          stale_at:
            fragment(
              "CASE WHEN ? > ? THEN ? END",
              r.stale_at,
              type(^ref_at, :utc_datetime_usec),
              r.stale_at
            )
        ]
      )

    row =
      Map.new(built)
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        pool_id: pool_id,
        source_collection_id: collection_id,
        inserted_at: now
      })

    {1, _rows} =
      Repo.insert_all(Record, [row],
        on_conflict: on_conflict,
        conflict_target: [:pool_id, :source_collection_id]
      )

    :ok
  end

  ## A member's Rebuild

  # rebuild/2 marks stale the records of `target`'s named collections for each live node
  # pool of its workspace, so the next run of the target on that pool builds the image
  # again (the moduledoc): how many it marked. It locks the records of
  # the target's collections after the collections, in the lock order of
  # `Apiary.Dispatches.Slots`.
  @doc false
  @spec rebuild(Scope.t(), Target.t()) :: {:ok, non_neg_integer} | {:error, Access.reason()}
  def rebuild(%Scope{} = scope, %Target{} = target) do
    Repo.transact(fn ->
      with :ok <- Access.authorize(scope, :"target.rebuild_environment", target),
           true <- prebuilt?(target.workspace_id) || [],
           [_ | _] = collections <- hold_named(target),
           :ok <- lock_records(collections),
           [_ | _] = pools <- Map.get(pools([target.workspace_id]), target.workspace_id, []) do
        now = DateTime.utc_now()
        count = mark_stale(collections, pools, now)
        :ok = audit_rebuild(scope, target, count)
        {:ok, count}
      else
        [] -> {:error, :not_found}
        {:error, _reason} = refused -> refused
      end
    end)
  end

  # Marks stale, at `now`, the records of `collections` for `pools`, with an image or
  # not, that are not stale yet, or whose run that builds took its ref after they were
  # marked, so that build stores an image that serves no run (`record_build/4`); and
  # clears their `lost_ref`, so the next loss is a first one: how many.
  defp mark_stale(collections, pools, now) do
    {count, _rows} =
      Repo.update_all(
        from(r in Record,
          as: :record,
          where: r.source_collection_id in ^Enum.map(collections, & &1.id),
          where: r.pool_id in ^Enum.map(pools, & &1.id),
          where:
            is_nil(r.stale_at) or
              exists(
                from d in DispatchRun,
                  where: d.source_collection_id == parent_as(:record).source_collection_id,
                  where: d.pool_id == parent_as(:record).pool_id,
                  where: d.state in [:claimed, :handed_over],
                  where: d.environment_ref_at >= parent_as(:record).stale_at
              )
        ),
        set: [stale_at: now, lost_ref: nil, updated_at: now]
      )

    count
  end

  # The live collections assigned to the workspace of `target` with its system and path,
  # by id.
  defp target_collections(%Target{} = target) do
    from c in Collection,
      where: c.organisation_id == ^target.organisation_id,
      where: c.workspace_id == ^target.workspace_id and is_nil(c.ended_at),
      where: c.target_system == ^target.system and c.target_path == ^target.path,
      order_by: c.id
  end

  # Those of them that name an `environment_ref`.
  defp named_collections(%Target{} = target),
    do: from(c in target_collections(target), where: not is_nil(c.environment_ref))

  # The named collections of `target`, held `FOR SHARE`, by id, after their connections,
  # `FOR SHARE`, by id, as a Backlog switch holds them (`Apiary.Adapters.Collections`): a
  # listing's part holds its connection `FOR UPDATE` before its collections, by ref, so
  # the Rebuild waits for the part at the connection, before it holds any collection. A
  # collection of a connection the first read did not find is left out, as its
  # connection is not held.
  defp hold_named(%Target{organisation_id: organisation_id} = target) do
    connection_ids =
      Repo.all(from c in named_collections(target), select: c.connection_id)
      |> Enum.uniq()
      |> Enum.sort()

    held =
      Repo.all(
        from k in Connection,
          where: k.id in ^connection_ids and k.organisation_id == ^organisation_id,
          order_by: k.id,
          lock: "FOR SHARE",
          select: k.id
      )

    Repo.all(
      from c in named_collections(target),
        where: c.connection_id in ^held,
        order_by: c.id,
        lock: "FOR SHARE"
    )
  end

  # The one entry of a Rebuild that marked `count` records stale, about the target; none
  # when it marked none.
  defp audit_rebuild(_scope, _target, 0), do: :ok

  defp audit_rebuild(scope, target, count) do
    {:ok, _entry} =
      Audit.record(Repo, scope, :"target.rebuild_environment", target, %{
        details: %{count: count}
      })

    :ok
  end

  ## What a target's page says

  @typedoc "A node pool's line of a target's environment (the moduledoc)."
  @type pool_line :: %{
          id: Ecto.UUID.t(),
          name: String.t(),
          serves: :image | :held | :default | :retired,
          image: String.t() | nil,
          built_at: DateTime.t() | nil,
          commit: String.t() | nil,
          failure: :released | :lost | :timed_out | :failed | nil,
          running: boolean
        }

  @typedoc "A target's environment, as its page says it (the moduledoc)."
  @type section :: %{
          state: :no_pool | :no_environment | :no_registry | :pools,
          named: boolean,
          pools: [pool_line]
        }

  # section/2 is the environment of `target`, a target of the scope's workspace, to a
  # person who may read its work items, nil for anyone else (the moduledoc).
  @doc false
  @spec section(Scope.t(), Target.t()) :: section | nil
  def section(
        %Scope{
          organisation: %{id: organisation_id},
          workspace: %Workspace{id: workspace_id} = workspace
        } = scope,
        %Target{organisation_id: organisation_id, workspace_id: workspace_id} = target
      ) do
    if Access.can?(scope, :"work_item.read", workspace) and Domain.prebuilds?(workspace),
      do: read_section(target)
  end

  def section(%Scope{}, %Target{}), do: nil

  defp read_section(%Target{} = target) do
    collections = Repo.all(target_collections(target))
    named = for %Collection{environment_ref: ref, id: id} <- collections, ref != nil, do: id
    pools = Map.get(pools([target.workspace_id]), target.workspace_id, [])
    ids = Enum.map(collections, & &1.id)
    pool_ids = Enum.map(pools, & &1.id)

    records =
      Repo.all(
        from r in Record,
          where: r.source_collection_id in ^ids and r.pool_id in ^pool_ids,
          order_by: r.id
      )
      |> Enum.group_by(& &1.pool_id)

    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.source_collection_id in ^ids and r.pool_id in ^pool_ids,
          where: r.step != ^DispatchRun.prebuild(),
          where: r.state in [:claimed, :handed_over] and is_nil(r.build_over_at),
          select: {r.pool_id, r.source_collection_id, r.state}
      )
      |> Enum.group_by(&elem(&1, 0))

    served =
      Repo.all(
        from [r, c] in served(target.workspace_id, target.system, target.path),
          where: r.pool_id in ^pool_ids and r.built_ref == c.environment_ref,
          distinct: r.pool_id,
          order_by: [desc: r.built_at, desc: r.id]
      )
      |> Map.new(&{&1.pool_id, &1})

    lines =
      for pool <- pools do
        pool_line(
          pool,
          named,
          Map.get(records, pool.id, []),
          Map.get(runs, pool.id, []),
          given(Map.get(served, pool.id), target.workspace_id)
        )
      end

    case section_state(pools, named, lines) do
      :pools when named != [] ->
        if Registry.configured?(),
          do: %{state: :pools, named: true, pools: lines},
          else: %{state: :no_registry, named: true, pools: []}

      state ->
        %{state: state, named: named != [], pools: lines}
    end
  end

  # The record a pool's line shows as the image runs start in: `record` where its image
  # is under the organisation's place in the registry (`own?/2`), `:foreign` where it is
  # not, as no run is given it; nil for none.
  defp given(%Record{image: image} = record, workspace_id),
    do: if(own?(image, workspace_id), do: record, else: :foreign)

  defp given(nil, _workspace_id), do: nil

  defp section_state([], _named, _lines), do: :no_pool

  defp section_state(_pools, [], lines) do
    if Enum.all?(lines, &(&1.serves == :default and not &1.running)),
      do: :no_environment,
      else: :pools
  end

  defp section_state(_pools, _named, _lines), do: :pools

  # A pool's line: of the records and building runs of the collections that name an
  # `environment_ref`, where one does; of every collection of the target, where none does.
  # `served` is the record `image_for/2` reads for the pool, whose `built_ref` is its
  # collection's `environment_ref`, `:foreign` for one outside the organisation's place
  # in the registry, nil for none.
  defp pool_line(%Node{} = pool, named, records, runs, served) do
    {records, runs} =
      if named == [],
        do: {records, runs},
        else:
          {Enum.filter(records, &(&1.source_collection_id in named)),
           Enum.filter(runs, &(elem(&1, 1) in named))}

    built = if match?(%Record{}, served), do: served

    %{
      id: pool.id,
      name: pool.name,
      serves: serves(served, named, records),
      image: built && built.image,
      built_at: built && built.built_at,
      commit: built && built.commit,
      failure: last_failure(records, newest_built_at(records)),
      running: runs != []
    }
  end

  defp serves(_served, [], records) do
    if Enum.any?(records, &(&1.image != nil)), do: :retired, else: :default
  end

  defp serves(%Record{}, _named, _records), do: :image
  defp serves(:foreign, _named, _records), do: :default
  defp serves(nil, _named, _records), do: :held

  # The newest `built_at` of `records`, nil where none keeps a build.
  defp newest_built_at(records) do
    records
    |> Enum.map(& &1.built_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  # The cause of the newest failure of `records`, where it failed after `built_at`, the
  # newest build any of them keeps; nil otherwise.
  defp last_failure(records, built_at) do
    case records
         |> Enum.filter(&(&1.failure_cause != nil))
         |> Enum.max_by(& &1.failed_at, DateTime, fn -> nil end) do
      %Record{failure_cause: cause, failed_at: failed_at} ->
        if is_nil(built_at) or DateTime.after?(failed_at, built_at), do: cause

      nil ->
        nil
    end
  end

  ## A run held for its build

  # holds?/1 is whether the runs of the workspace `workspace_id` wait for their target's
  # build: its domain builds environment images, on an instance with a registry (the
  # moduledoc).
  @doc false
  @spec holds?(Ecto.UUID.t()) :: boolean
  def holds?(workspace_id) when is_binary(workspace_id), do: prebuilt?(workspace_id)

  # held/1 is the query of the work item of a run of the queue bound `:run`, for
  # `exists/1`, when the run is held for the node pool `pool_id`: the run's workspace has
  # a domain that builds environment images, its work item's target has a live collection
  # assigned to the run's workspace with an `environment_ref`, no such collection has a
  # record for the pool whose image was built for the target from that `environment_ref`,
  # and a run claimed or handed over whose build is not over builds that
  # `environment_ref` of such a collection for the pool (`live_builds/2`): held on a
  # building run (the moduledoc). It reads the run's workspace, so one query serves the
  # instance's pool, whose runs are in many workspaces.
  @doc false
  @spec held(Ecto.UUID.t()) :: Ecto.Query.t()
  def held(pool_id) when is_binary(pool_id) do
    from w in WorkItem,
      as: :work_item,
      join: s in Workspace,
      as: :workspace,
      on: s.id == parent_as(:run).workspace_id,
      join: c in Collection,
      on:
        c.workspace_id == s.id and is_nil(c.ended_at) and
          not is_nil(c.environment_ref) and c.target_system == w.target_system and
          c.target_path == w.target_path,
      left_join: e in Record,
      on:
        e.source_collection_id == c.id and e.pool_id == ^pool_id and not is_nil(e.image) and
          is_nil(e.stale_at) and e.built_ref == c.environment_ref and
          e.built_target_system == w.target_system and e.built_target_path == w.target_path,
      left_join: b in DispatchRun,
      on:
        b.source_collection_id == c.id and b.pool_id == ^pool_id and
          b.environment_ref == c.environment_ref and b.step != ^DispatchRun.prebuild() and
          b.state in [:claimed, :handed_over] and is_nil(b.build_over_at),
      where: w.id == parent_as(:run).work_item_id,
      where: ^prebuilt_domain(),
      group_by: w.id,
      having: count(e.id) == 0 and count(b.id) > 0,
      select: w.id
  end

  # The runs claimed or handed over whose build is not over (`build_over_at`) that build,
  # for the node pool `pool_id`, the `environment_ref` of one of the collections
  # `collection_ids` that is still that collection's: the runs a run held on a building
  # run waits for, as `dispatch_runs_live_build_index` counts them.
  defp live_builds(pool_id, collection_ids) do
    from [b, _c] in live_builds(),
      where: b.pool_id == ^pool_id and b.source_collection_id in ^collection_ids
  end

  # The runs claimed or handed over whose build is not over that build the
  # `environment_ref` of their collection that is still its, each joined to its
  # collection, of any pool.
  defp live_builds do
    from b in DispatchRun,
      join: c in Collection,
      on: c.id == b.source_collection_id and c.environment_ref == b.environment_ref,
      where: b.step != ^DispatchRun.prebuild() and b.state in [:claimed, :handed_over],
      where: is_nil(b.build_over_at)
  end

  # The condition, on a workspace bound `:workspace`, that its domain builds environment
  # images (`Apiary.Lingo.Domain.prebuilds?/1`), on an instance with a registry
  # (`Apiary.Registry.configured?/0`): a stored name no domain has any more reads as the
  # default's, as `Apiary.Lingo.Domain.for_workspace/1` reads it.
  defp prebuilt_domain do
    prebuilt = for {name, domain} <- Domain.domains(), domain.prebuilds?(), do: name
    default = Domain.default().prebuilds?()

    if Registry.configured?() do
      dynamic(
        [workspace: s],
        s.domain in ^prebuilt or
          (type(^default, :boolean) and (s.domain not in ^Domain.names() or is_nil(s.domain)))
      )
    else
      dynamic([workspace: _s], false)
    end
  end

  ## Helpers

  # Those of `workspace_ids` whose domain builds environment images
  # (`Apiary.Lingo.Domain.prebuilds?/1`),
  # read without a lock: a workspace's domain never changes. None on an instance without
  # a registry (`Apiary.Registry.configured?/0`): a build pushes its image there.
  defp prebuilt_workspaces(workspace_ids) do
    if Registry.configured?() do
      Repo.all(from w in Workspace, where: w.id in ^workspace_ids)
      |> Enum.filter(&Domain.prebuilds?/1)
      |> MapSet.new(& &1.id)
    else
      MapSet.new()
    end
  end

  defp prebuilt?(workspace_id),
    do: MapSet.member?(prebuilt_workspaces([workspace_id]), workspace_id)

  # The live node pools of `workspace_ids`, by workspace, each list by id.
  defp pools(workspace_ids) do
    Repo.all(
      from n in Node,
        where: n.workspace_id in ^workspace_ids and n.kind == :pool and is_nil(n.deleted_at),
        order_by: n.id
    )
    |> Enum.group_by(& &1.workspace_id)
  end

  # Locks the records of `collections`, of every pool, `FOR UPDATE`, by collection and
  # then pool, in one statement, before any of them is written (the moduledoc).
  defp lock_records(collections) do
    ids = Enum.map(collections, & &1.id)

    _locked =
      Repo.all(
        from r in Record,
          where: r.source_collection_id in ^ids,
          order_by: [r.source_collection_id, r.pool_id],
          lock: "FOR UPDATE",
          select: r.id
      )

    :ok
  end

  defp in_transaction!(what) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "Apiary.Environments.#{what} runs inside the caller's transaction")
  end
end

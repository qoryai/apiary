defmodule Apiary.Environments do
  @moduledoc false

  # The environment records of the collections (`Apiary.Environments.Record`), one per
  # collection and CPU architecture of a run's machine (`arch`, `amd64` or `arm64`; nil
  # for a run with no machine spec on an instance with no default machine type, one value
  # in the key): what the last run that built a collection's environment for that
  # architecture built, for which `environment_ref`, whether a Rebuild marked it stale,
  # and how its last build failed. Every node pool reads the record of the architecture
  # of the run it claims, so the pools of one architecture share a target's image, and a
  # second pool builds nothing.
  #
  # The reads here serve the paths that give, record and use a build: they ask nothing
  # of `Apiary.Access`, and whoever answers a person with them asks it first. A person's
  # Rebuild (`rebuild/2`) and what a target's page says (`section/2`) ask it themselves.
  #
  # ## Who builds: `claim_image/3`, `held/1` and `make_record/2`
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
  # image for the CPU architecture of its machine, which the claim reads once, with the
  # default machine type (`Apiary.Dispatches.DispatchRun.arch/2`): the image of a record
  # of that architecture, not stale, whose `built_ref` is its collection's
  # `environment_ref`, built for the target. The first run of that architecture that a
  # claim of any pool takes while there is no such image and no run builds it is the run
  # that builds it: `claim_image(arch, work_item)` answers `{:build, collection}`, the
  # first named collection of the target by id, and the claim
  # (`Apiary.Dispatches.claim/4`) writes on the run of the queue the collection
  # (`source_collection_id`), the pool that claimed it (`pool_id`), the architecture
  # (`environment_arch`) and the collection's `environment_ref` with
  # `environment_ref_at`, the run's build marker
  # (`Apiary.Dispatches.DispatchRun.builds?/1`). The architecture is stored so that the
  # record, the environment image's name and the run's end read the one the claim read,
  # whatever default machine type an instance admin sets later. Any run may build: its
  # claim gives it the `build` member and the registry's push credential
  # (`Apiary.Dispatches.Handover`, `Apiary.Registry.RunAccess`), and its configuration
  # names no image. The index `dispatch_runs_live_build_index` keeps one run claimed or
  # handed over whose build is not over per workspace, collection, architecture and
  # `environment_ref`, and `environments_source_collection_id_arch_workspace_id_index`
  # one record per collection, architecture and workspace, both with a missing
  # architecture one value (`NULLS NOT DISTINCT`). Every read and lock of the records and
  # the live builds names the run's or the target's workspace, so a record a collection
  # left behind in another workspace serves, holds and builds nothing there. Only
  # `fetch/2` and `for_collection/1` read the records of a collection in any workspace:
  # tests read them, and no path of a run or a member does.
  #
  # Two claims of two pools of one architecture hold two pools' rows, so both can read
  # that no run builds. Before `claim_image/3` answers `{:build, collection}`, inside the
  # claim's transaction, it takes the build lock of the run's workspace, its target and
  # the architecture without waiting: the second claim, which cannot take it while
  # the first holds it, answers `:skip` and leaves its run waiting. With the lock, it
  # reads the live builds again, in a new statement, which sees a build a claim committed
  # meanwhile, and answers `:held`. The claim then makes the record of the collection
  # and architecture where there is none (`make_record/2`), so the run's end can record a
  # failure there, and holds it until it commits; a claim holds one record at most.
  #
  # A run's build is over once the record of its `dev.qory.run.built` report committed,
  # whether the report was stored on its record or refused (`Apiary.Dispatches.Built`);
  # at its first stored `dev.qory.session.started` event when it has no stored report; or
  # at the end of a run whose report is stored and not yet recorded. The transaction that
  # writes the report's record, or that stores the session start (`Apiary.Runs.Ingest`),
  # sets its `build_over_at`, so a held run is let go in the commit that stores the image,
  # and the next claim gives it the stored image, or the build where no image serves it.
  # The run's end records a report stored and not yet recorded, and sets it, or sets it
  # alone where the record raises (`Apiary.Dispatches.RunEnd`). The run's push ends at the
  # stored event (`Apiary.Registry.RunAccess`). The run goes on, and builds for no other
  # run.
  #
  # Every other waiting run of that target on that architecture is held on the building
  # run while it is claimed or handed over, its build is not over, and no image serves
  # the target (`held/1`, a subquery on the run as `:run`): a claim of any pool takes no
  # held run, and `claim_image/3` answers `:held` for one a build started for after the
  # claim's read, so the claim leaves it waiting. A waiting run of the other architecture
  # is not held on that build. A run whose target no collection names, or of a
  # workspace whose domain builds no environment images, is never held and starts in the
  # pool's default image. With no live building run, a waiting run is not held: the next
  # claim gives it the build. So a key change while runs wait is built by the next run of
  # each architecture that a claim takes, and so is an image that serves no run once a
  # build is over: one a Rebuild during the build left stale, one the registry lost
  # (`forget_image/3`), or none, for a run that started its session with no report.
  # The instance's pool (`workspace_id` nil) does the same for the runs of every
  # workspace it serves, and reads and fills the same records as the workspace's pools.
  #
  # `claim_image/3` answers `{:ok, image}` for the image `image_for/3` reads in the work
  # item's workspace, and `{:ok, nil}` for the pool's default where nothing holds the
  # run. `Apiary.Dispatches.Handover` writes the image on the registered run
  # (`configured_image`), which its attach gives the run (`Apiary.Runs.Attach`).
  #
  # ## A build ended: `hold_build/4`, `record_end_failure/3` and `build_failed/6`
  #
  # The end of a run that builds, after its handover (`Apiary.Dispatches.RunEnd`), first
  # calls `hold_build(workspace_id, collection_id, arch, work_item_id)`, with
  # `workspace_id` the run's workspace and `arch` its `environment_arch`: the connections
  # of the live collections of the target that name an `environment_ref` `FOR SHARE`, by
  # id, then those collections `FOR SHARE`, by id, as a Rebuild holds them; then the
  # run's work item and the work items in Explore of the workspace with that target and a
  # waiting run, read without a lock, `FOR UPDATE`, by id, in one statement; then the
  # record `FOR UPDATE` (`lock_record/3`), before the run of the queue. The end of the
  # runs held on the build writes each one's place in its stage
  # (`Apiary.Stages.run_ended/2`), so their work items are locked `FOR UPDATE` from the
  # start.
  #
  # Only a build that did not land counts as one that ended badly: a run whose image was
  # recorded (`Apiary.Dispatches.Built`), or whose build is over (`build_over_at`), ends
  # as any other run, whatever its work did after.
  # `record_end_failure(record, cause, now)` records the last build as failed,
  # with `now` and no reason: `lost` when the run's gateway never attached it by its run
  # key's `attach_by`, or its exit was `lost`; `timed_out` when it had no exit by its
  # backstop; `failed` when its exit is `failed` with a reason of the build
  # (`Apiary.Dispatches.RunEnd.build_failures/0`). The last
  # good build is left as it was. A run whose ref is older than the image's, or that made
  # the image, records nothing (`newer_build?/2`, `built_by?/2`).
  #
  # `build_failed(record, dispatch_run, cause, collections, work_item_ids, now)` then acts
  # on the runs held on the build, only while the run's `environment_ref` is still its
  # collection's. The first loss of that ref, `lost` with a `lost_ref` that is not the ref,
  # while a live pool that serves the workspace runs machines of that architecture, whether
  # or not the pool that claimed the run is deleted, sets `lost_ref` and ends no run: the
  # held runs wait, and the next claim of such a pool gives one of them the build again. A
  # failure (`failed`, or `timed_out`), a second loss, or a loss while no live pool serves
  # the workspace on that architecture clears `lost_ref`; then, unless a record of the
  # target's collections for that architecture keeps an image of the target from its
  # collection's `environment_ref`, not stale, the waiting runs of those work items on that
  # architecture, held for the target, end `build_failed` with the outcome `error`
  # (`Apiary.Dispatches.end_held/5`). A waiting run of the other architecture is left as it
  # is. A run that comes to wait later gives the next claim of a pool of its architecture a
  # build again.
  #
  # ## A run's image: `image_for/3`
  #
  # `image_for(arch, workspace_id, target)` is the image a run on the CPU architecture
  # `arch` in the workspace `workspace_id` for `target` starts in, whichever pool claimed
  # it: of the live collections assigned to the workspace with that target and an
  # `environment_ref`, and of their records for `arch`, not stale, built for that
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
  # that builds on the record of its collection and architecture (`environment_arch`),
  # which the caller locked first (`lock_record/3`): `image`, `size`, `commit`,
  # `reported_ref`, the `environment_ref` the job reported, kept as it is,
  # `environment_image`, the environment image the build reported, or none, `built_ref`,
  # the `environment_ref` the claim gave the run, `built_at`, `now`, the built target
  # (`built_target_system`, `built_target_path`), the registered run's target, and
  # `built_queued_at`, when the run took the `environment_ref` it built
  # (`environment_ref_at`). The last failure and `lost_ref` are cleared, and so is
  # `stale_at`, unless it is later than the run's `environment_ref_at`: a Rebuild pressed
  # while the run built asked for a build after it, so the record stays stale, its image
  # serves no run, and the next run builds again. A record that is missing is made with
  # the build. The image serves a run only through `built_ref`: the reported ref is
  # stored as the job reports it, with no check. The runs held on the build then wait for
  # no build, and the next claims give them the image.
  #
  # `environment_image` is shared inside a workspace: `Apiary.Registry.RunAccess` reads it
  # on any record of the workspace, of any collection or architecture, under the
  # environment image's name, which has the organisation, the workspace, the
  # `environment_ref` and the architecture. So a claim of a build for another target of
  # the workspace, by any pool, with the same `environment_ref` and architecture sends
  # the build that image to start from (`environment_image` in its documents' `build`
  # member), and that build builds only its target's layer on it. Two workspaces never
  # share an environment image.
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
  # A run started in the image a record gave it (`runs.configured_image`), whose exit is
  # `failed` with the reason `image_missing`: the registry has no such image. The end of
  # its run of the queue (`Apiary.Dispatches.RunEnd`) first calls
  # `hold_missing(workspace_id, target, image)`: the collections of the records of the
  # run's workspace, of any architecture, whose image is that image, built for the run's
  # target, read without a lock, held `FOR SHARE`, by id, after their connections,
  # `FOR SHARE`, by id, as a Rebuild holds them. It then locks its work item
  # `FOR UPDATE`, then calls `lock_missing(workspace_id, target, image)`: those records
  # `FOR UPDATE`, by collection, architecture and workspace, before the run of the
  # queue. `forget_image(records, collections, now)` then clears the build of each
  # record, `image`, `size`, `commit`, `built_at`, `reported_ref`, `built_ref`, the built
  # target and `built_queued_at`, so `image_for/3` gives that image to no run; the last
  # failure is left as it is. The run that made the image does not store it again: a
  # projection stores a run's build only in the pass that folds its report of the lowest
  # sequence, and a rebuild of the run's projection stores none
  # (`Apiary.Runs.Projector`). The end then queues the next run of the take in with the
  # attempt total raised by one (`Apiary.Dispatches.requeue_for_image/1`), unless the
  # run that ended came from such a requeue: the next claim of a pool of each record's
  # architecture gives a run of the target the build.
  #
  # ## An environment image missing: `forget_environment_image/3`
  #
  # A build whose claim sent it an environment image to start from (`environment_image`
  # in its documents' `build` member), whose exit is `failed` with the reason
  # `environment_image_missing`: the registry no longer has that image. Its end
  # (`Apiary.Dispatches.RunEnd`) records the failure as for any build that failed, then
  # calls `forget_environment_image(workspace_id, image, now)`: it clears
  # `environment_image` on every record of the run's workspace whose environment image
  # has that image's registry name, at any digest, so the next claim sends a build
  # `environment_destination` and that build pushes the image again. It locks those
  # records `FOR UPDATE SKIP LOCKED`, in one statement, outside the lock order of
  # `Apiary.Dispatches.Slots`, so it waits on no path: a record another transaction
  # holds keeps the image until a build sent it from there ends the same way.
  #
  # ## A member's Rebuild: `rebuild/2`
  #
  # `rebuild(scope, target)` is the Rebuild of a target's page
  # (`target.rebuild_environment`, asked of the target's workspace): for each live
  # collection assigned to the target's workspace with the target's system and path and an
  # `environment_ref`, it marks each record of the collection, of every architecture,
  # stale (`stale_at`), with an image or not, where it is not stale yet or a run that
  # builds it for that architecture took its ref since it was marked, and clears its
  # `lost_ref`, so a loss after it is a first loss. A stale image serves no run, so the
  # next run of the target on each architecture builds it again, changed or not; a build
  # running while the Rebuild is pressed stores its image stale (`record_build/4`), so
  # the run after it builds again. Before the records, it locks the connections of the
  # collections `FOR SHARE`, by id, then the collections `FOR SHARE`, by id, in the order
  # a Backlog switch holds them (`Apiary.Adapters.Collections`); then their records
  # `FOR UPDATE`, by collection and then architecture, in one statement: the order of
  # `Apiary.Dispatches.Slots`. One audit entry about the target, with how many records it
  # marked, and none when it marked none. It answers `{:ok, count}`, `Apiary.Access`'s
  # refusal, or `{:error, :not_found}` for a target that names no environment in its
  # workspace, whose workspace no live node pool serves, neither one of its pools nor the
  # instance's pool, or whose workspace's domain builds no environment images.
  #
  # ## What a target's page says: `section/2`
  #
  # `section(scope, target)` is the environment of a target of the scope's workspace, to a
  # person who may read the workspace's work items (`work_item.read`, the feature
  # `factory`'s), in a workspace whose domain builds environment images, nil for anyone else
  # and in any other workspace: `state`, `:no_pool` where no live node pool serves the
  # workspace, neither one of its pools nor the instance's pool, `:no_environment` where no
  # live collection assigned to the workspace with the target names an `environment_ref`, no
  # record of a line's architecture keeps an image, and no run builds one, `:no_registry`
  # where one of those collections names an `environment_ref` on an instance without a
  # registry (`Apiary.Registry.configured?/0`), with no lines: no build runs there and the
  # target's runs start in the pool's default image; else `:pools`; `named`, whether one of
  # those collections names an `environment_ref`; and `arches`, one line for each CPU
  # architecture of the instance's machine types, in the order of
  # `Apiary.MachineTypes.MachineType.arches/0`, or one line with `arch` nil on an instance
  # with no machine type, or, after the others, where a record or a building run of the
  # target has no architecture. A record of another architecture has no line. Where the
  # target names an environment, a line gives the image a run of the target on that
  # architecture is given (`image_for/3`): the newest record of those collections for the
  # architecture, not stale, built for the target whose `built_ref` is its collection's
  # `environment_ref`, with its image, `built_at` and `commit`, and `serves` `:image`; where
  # that record's image is outside the organisation's place in the registry (`own?/2`),
  # `serves` `:default`, with no image, as the run starts in the pool's default; where there
  # is none, `serves` is `:held`, as the target's next run builds the image and the others
  # wait for it (`held/1`), with no image, whatever older image a record keeps. Where the
  # target names none, `serves` is `:retired` where a record of the architecture keeps an
  # image, else `:default`. `failure` is the cause of the last failure those records keep,
  # where it failed after the newest build any of them keeps, nil for none; `running` is
  # whether a run of those collections builds for the architecture, claimed or handed over,
  # its build not over.

  import Ecto.Query, only: [dynamic: 2, from: 2, update: 3]

  alias Apiary.{Access, Audit, Dispatches, InstanceConfig, MachineTypes, Registry, Repo}

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Lingo.Domain
  alias Apiary.MachineTypes.MachineType
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Registry.Names
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  # A CPU architecture of a machine type, or nil for a run with none to read.
  defguardp is_arch(arch) when is_binary(arch) or is_nil(arch)

  # fetch/2 is the record of the collection `collection_id` and the CPU architecture
  # `arch` in any workspace, nil for none (nil `arch` is one value); for tests, which keep
  # one workspace's records of a collection.
  @doc false
  @spec fetch(Ecto.UUID.t(), String.t() | nil) :: Record.t() | nil
  def fetch(collection_id, arch) when is_binary(collection_id) and is_arch(arch),
    do:
      Repo.one(
        from r in Record, where: r.source_collection_id == ^collection_id, where: ^arch_is(arch)
      )

  # for_collection/1 is every record of the collection `collection_id`, of any
  # architecture and workspace, the oldest first.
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

  # lock_record/3 locks the record of the workspace `workspace_id`, the collection
  # `collection_id` and the CPU architecture `arch` `FOR UPDATE`, inside the caller's
  # transaction: the record, or nil.
  @doc false
  @spec lock_record(Ecto.UUID.t(), Ecto.UUID.t(), String.t() | nil) :: Record.t() | nil
  def lock_record(workspace_id, collection_id, arch)
      when is_binary(workspace_id) and is_binary(collection_id) and is_arch(arch) do
    in_transaction!("lock_record/3")

    Repo.one(
      from r in Record,
        where: r.workspace_id == ^workspace_id,
        where: r.source_collection_id == ^collection_id,
        where: ^arch_is(arch),
        lock: "FOR UPDATE"
    )
  end

  # hold_build/4 holds, inside the caller's transaction, what the end of a run of the
  # workspace `workspace_id` that builds for the collection `collection_id` and the CPU
  # architecture `arch` holds before its run of the queue (the moduledoc): the
  # connections of the target's collections `FOR SHARE`, then those collections
  # `FOR SHARE`, by id (`hold_named/1`); then the work items in Explore with a waiting
  # run in the collection's target, in that workspace, read without a lock, with
  # the run's work item `FOR UPDATE`, by id; then the record of that workspace
  # `FOR UPDATE` (`lock_record/3`): `{:build, record, collections, work_item_ids}`. A
  # collection with no target, or no longer in that workspace, holds its record alone.
  @doc false
  @spec hold_build(Ecto.UUID.t(), Ecto.UUID.t(), String.t() | nil, Ecto.UUID.t()) ::
          {:build, Record.t() | nil, [Collection.t()], [Ecto.UUID.t()]}
  def hold_build(workspace_id, collection_id, arch, work_item_id)
      when is_binary(workspace_id) and is_binary(collection_id) and is_arch(arch) and
             is_binary(work_item_id) do
    in_transaction!("hold_build/4")

    case Repo.get(Collection, collection_id) do
      %Collection{workspace_id: ^workspace_id, target_system: system, target_path: path} =
          collection
      when is_binary(system) and is_binary(path) ->
        collections =
          hold_named(%Target{
            organisation_id: collection.organisation_id,
            workspace_id: workspace_id,
            system: system,
            path: path
          })

        waiting =
          from r in DispatchRun,
            join: t in Target,
            on: t.id == r.target_id,
            where: r.work_item_id == parent_as(:work_item).id,
            where: r.step != ^DispatchRun.prebuild() and fragment("? = 'waiting'", r.state),
            where: t.system == ^system and t.path == ^path,
            select: 1

        work_item_ids =
          Repo.all(
            from w in WorkItem,
              as: :work_item,
              where: w.workspace_id == ^workspace_id and w.state == :exploring,
              where: exists(waiting),
              select: w.id
          )

        locked = lock_waiting(work_item_ids, work_item_id)

        {:build, lock_record(workspace_id, collection_id, arch), collections, locked}

      _moved_or_no_target ->
        [] = lock_waiting([], work_item_id)
        {:build, lock_record(workspace_id, collection_id, arch), [], []}
    end
  end

  # build_failed/6 applies the end of the run that builds `dispatch_run`, whose last build
  # `record_end_failure/3` recorded as failed by `failure`, to the runs held for its build,
  # inside the caller's transaction, under what `hold_build/4` held: `collections` and the
  # work items `work_item_ids` (the moduledoc). The first loss (`:lost`) of an
  # `environment_ref` that is still its collection's, while a live pool that serves the
  # workspace runs machines of that architecture (`pool_serves?/2`), whether or not the pool
  # that claimed the run is deleted, sets `lost_ref` and ends no run, so the next claim of
  # such a pool gives a held run the build again; a failure (`:failed` or `:timed_out`), a
  # second loss, or a loss while no live pool serves the workspace on that architecture ends
  # the waiting runs of that architecture held for the target `build_failed`, unless a
  # record of the target's collections for that architecture has an image for the target
  # from its collection's `environment_ref`. What changed, for
  # `Apiary.Dispatches.broadcast/1`.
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

    case Enum.find(collections, &(&1.id == dispatch_run.source_collection_id)) do
      %Collection{environment_ref: ^ref} = collection ->
        if failure == :lost and record.lost_ref != ref and
             pool_serves?(record.workspace_id, dispatch_run.environment_arch) do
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

          end_held(
            record.workspace_id,
            collection,
            dispatch_run.environment_arch,
            work_item_ids,
            now
          )
        end

      _no_longer_its_ref ->
        []
    end
  end

  # The waiting runs of the CPU architecture `arch` held for the target of `collection`
  # end `build_failed`, unless a record of the target's collections for `arch` has an
  # image for the target from its collection's `environment_ref`, which a claim of any
  # pool of `arch` gives them.
  defp end_held(workspace_id, %Collection{} = collection, arch, work_item_ids, now) do
    target = %{system: collection.target_system, path: collection.target_path}

    served? =
      Repo.exists?(
        from [r, c] in served(workspace_id, target.system, target.path),
          where: ^arch_is(arch),
          where: r.built_ref == c.environment_ref
      )

    if served?,
      do: [],
      else: Dispatches.end_held(work_item_ids, workspace_id, target, arch, now)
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

  # make_record/2 inserts the environment record of `collection` for the CPU architecture
  # `arch`, in the workspace the claim read the collection in, the run's, where there is
  # none, inside the caller's transaction: a claim makes it when it
  # gives a run the build (`Apiary.Dispatches.claim/4`), so the run's end can record its
  # failure there (`record_end_failure/3`). Where there is one, it waits for any
  # transaction that holds it and then locks it, whether it changes it or not; where its
  # `lost_ref` is not the collection's `environment_ref`, the key changed since that
  # loss, so it clears `lost_ref`: a loss of the new key is a first loss.
  @doc false
  @spec make_record(Collection.t(), String.t() | nil) :: :ok
  def make_record(%Collection{} = collection, arch) when is_arch(arch) do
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
            arch: arch,
            source_collection_id: collection.id,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: other_key_lost(collection.environment_ref, now),
        conflict_target: [:source_collection_id, :arch, :workspace_id]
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

  # record_end_failure/3 records the last build of `record`, locked by `lock_record/3`,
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

  # image_for/3 is the image a run on the CPU architecture `arch` in the workspace
  # `workspace_id` for `target` starts in, or nil (the moduledoc): any pool of the
  # workspace, and the instance's pool, whose runs are in many workspaces, gives it. Only
  # an image under the workspace's organisation in the registry (`own?/2`) is given.
  @doc false
  @spec image_for(String.t() | nil, Ecto.UUID.t(), %{system: String.t(), path: String.t()}) ::
          String.t() | nil
  def image_for(arch, workspace_id, %{system: system, path: path} = target)
      when is_arch(arch) and is_binary(workspace_id) and is_binary(system) and is_binary(path) do
    image = stored_image(arch, workspace_id, target)
    if own?(image, workspace_id), do: image
  end

  # The image the newest build of `target` for `arch` stored, whatever its place: what
  # holds a run (`held/1`) reads too.
  defp stored_image(arch, workspace_id, %{system: system, path: path}) do
    Repo.one(
      from [r, c] in served(workspace_id, system, path),
        where: ^arch_is(arch),
        where: r.built_ref == c.environment_ref,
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
  # each joined to its collection (the moduledoc): `image_for/3` gives the newest of an
  # architecture's whose `built_ref` is its collection's `environment_ref`, and
  # `section/2` shows the newest of an architecture's.
  defp served(workspace_id, system, path) do
    from r in Record,
      join: c in Collection,
      on: c.id == r.source_collection_id,
      where: not is_nil(r.image) and is_nil(r.stale_at),
      where: r.built_target_system == ^system and r.built_target_path == ^path,
      where: r.workspace_id == ^workspace_id,
      where: c.workspace_id == ^workspace_id and is_nil(c.ended_at),
      where: not is_nil(c.environment_ref),
      where: c.target_system == ^system and c.target_path == ^path
  end

  # claim_image/3 is the image a claim gives a run of `work_item`, whose target columns
  # the claim sets to the target the run runs in, on the CPU architecture `arch` (the
  # moduledoc): `{:ok, image}` for the image `image_for/3` reads for its
  # target, `{:ok, nil}` for a run that starts in the pool's default, `:held` for a run
  # held on a run that builds its target's image for `arch` (`held/1`), and
  # `{:build, collection}` for a run that builds it, the first one a claim of any pool of
  # `arch` takes while no image and no building run serve its target: the collection
  # whose `environment_ref` it builds, the first by id of the target's named collections.
  # A stored image outside the organisation's place in the registry (`own?/2`) holds no
  # run, as `held/1` reads it, and is not given: the run starts in the pool's default.
  #
  # Before it answers `{:build, collection}`, inside the claim's transaction, it takes the
  # build lock of the workspace, the target and `arch` (`build_lock/3`), which waits on
  # nothing: where a claim of another pool of `arch` holds it, that claim may be giving the
  # build, and the run is `:skip`, left waiting for a later claim. The lock names the
  # target, not a collection, so a collection listed with the target between two claims
  # gives them one lock. With the lock, it reads the live builds of every named collection
  # of the target again, in a new statement, which sees a build that a claim committed after
  # the first read: the run is then `:held`. So two claims of any pools of one architecture
  # never give two runs of one target a build, and a claim never waits on another for a
  # build, whatever it does after (`Apiary.Dispatches.Slots`). The claim makes the record
  # when it writes the build on the run (`make_record/2`). With `may_build` false, for a
  # claim that holds the record of another build, a run that would build is `:skip` before
  # the build lock is taken, so the claim takes no lock of that build.
  @doc false
  @spec claim_image(String.t() | nil, WorkItem.t(), boolean) ::
          {:ok, String.t() | nil} | :held | :skip | {:build, Collection.t()}
  def claim_image(arch, work_item, may_build \\ true)

  def claim_image(
        arch,
        %WorkItem{workspace_id: workspace_id, target_system: system, target_path: path},
        may_build
      )
      when is_arch(arch) and is_binary(workspace_id) and is_binary(system) and is_binary(path) and
             is_boolean(may_build) do
    target = %{system: system, path: path}

    cond do
      not prebuilt?(workspace_id) ->
        {:ok, nil}

      image = stored_image(arch, workspace_id, target) ->
        {:ok, own_image(image, workspace_id)}

      true ->
        case named(workspace_id, target) do
          [] ->
            {:ok, nil}

          [first | _rest] = collections ->
            ids = Enum.map(collections, & &1.id)

            cond do
              Repo.exists?(live_builds(workspace_id, arch, ids)) -> :held
              not may_build -> :skip
              not try_build_lock(workspace_id, target, arch) -> :skip
              Repo.exists?(live_builds(workspace_id, arch, ids)) -> :held
              true -> {:build, first}
            end
        end
    end
  end

  def claim_image(arch, %WorkItem{}, may_build) when is_arch(arch) and is_boolean(may_build),
    do: {:ok, nil}

  # Takes the transaction-level advisory lock on the build of `target` for `arch` in the
  # workspace `workspace_id`, `hashtextextended(build_lock(...), 0)`, without waiting:
  # whether it took it. A hash two builds share only makes one of them wait for a later
  # claim.
  defp try_build_lock(workspace_id, target, arch) do
    %{rows: [[taken]]} =
      Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))", [
        build_lock(workspace_id, target, arch)
      ])

    taken
  end

  # build_lock/3 is the name of the build lock of the target `target` on the CPU
  # architecture `arch` in the workspace `workspace_id`: the target's identity in the
  # workspace, as JSON, so no system or path can make the name of another target.
  @doc false
  @spec build_lock(Ecto.UUID.t(), %{system: String.t(), path: String.t()}, String.t() | nil) ::
          String.t()
  def build_lock(workspace_id, %{system: system, path: path}, arch)
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) and is_arch(arch),
      do: Jason.encode!(["apiary:environment-build", workspace_id, system, path, arch])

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

  # newer_build?/2 is whether the image of `record`, locked by `lock_record/3`, was made by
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

  # built_by?/2 is whether the image of `record`, locked by `lock_record/3`, was made by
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
  # the records of the workspace `workspace_id` whose image is `image`, built for
  # `target`, of any architecture, read without a lock, by id, after their connections
  # `FOR SHARE`, by id (the moduledoc): the collections held. A collection of a
  # connection the first read did not find is left out, as its connection is not held.
  @doc false
  @spec hold_missing(Ecto.UUID.t(), %{system: String.t(), path: String.t()}, String.t()) ::
          [Collection.t()]
  def hold_missing(workspace_id, %{system: system, path: path}, image)
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) and
             is_binary(image) do
    in_transaction!("hold_missing/3")

    collection_ids =
      from r in Record,
        where: r.workspace_id == ^workspace_id and r.image == ^image,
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
  # workspace `workspace_id` whose image is `image`, built for `target`, by collection,
  # architecture and workspace: the records (the moduledoc).
  @doc false
  @spec lock_missing(Ecto.UUID.t(), %{system: String.t(), path: String.t()}, String.t()) ::
          [Record.t()]
  def lock_missing(workspace_id, %{system: system, path: path}, image)
      when is_binary(workspace_id) and is_binary(system) and is_binary(path) and
             is_binary(image) do
    in_transaction!("lock_missing/3")

    Repo.all(
      from r in Record,
        where: r.workspace_id == ^workspace_id and r.image == ^image,
        where: r.built_target_system == ^system and r.built_target_path == ^path,
        order_by: [r.source_collection_id, r.arch, r.workspace_id],
        lock: "FOR UPDATE"
    )
  end

  # forget_image/3 clears the image of `records`, locked by `lock_missing/3`, at `now`,
  # inside the caller's transaction (the moduledoc): the next claim of any pool of each
  # record's architecture gives a run of the target the build again. `collections` are
  # those `hold_missing/3` held.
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

  # forget_environment_image/3 clears, at `now`, inside the caller's transaction, the
  # environment image on every record of the workspace `workspace_id` whose environment
  # image has the registry name of `image`, at any digest, after a build sent `image`
  # ended because the registry does not have it (`Apiary.Dispatches.RunEnd`): the next
  # claim sends a build of that name the environment image's destination, and the build
  # pushes it again. Records of other workspaces keep theirs. It locks those records
  # `FOR UPDATE SKIP LOCKED`, in one statement, so it waits on no other path: a record
  # another transaction holds keeps the image, and a build sent it from there clears it
  # again when it ends the same way. How many it cleared; 0 for an image with no digest.
  #
  # The name prefix has no `%` or `_`: a registry address and a name of the layout have
  # neither.
  @doc false
  @spec forget_environment_image(Ecto.UUID.t(), String.t(), DateTime.t()) :: non_neg_integer
  def forget_environment_image(workspace_id, image, %DateTime{} = now)
      when is_binary(workspace_id) and is_binary(image) do
    in_transaction!("forget_environment_image/3")

    case String.split(image, "@", parts: 2) do
      [name, _digest] ->
        free =
          from r in Record,
            where: r.workspace_id == ^workspace_id,
            where: like(r.environment_image, ^"#{name}@%"),
            order_by: [r.source_collection_id, r.arch],
            lock: "FOR UPDATE SKIP LOCKED",
            select: r.id

        {count, _rows} =
          Repo.update_all(from(r in Record, where: r.id in subquery(free)),
            set: [environment_image: nil, updated_at: now]
          )

        count

      [_no_digest] ->
        0
    end
  end

  ## A build recorded

  # record_build/4 records the build of the run that builds `dispatch_run`, built for
  # `built_target` (nil for none), at `now`, inside the caller's transaction, which locked
  # the record first (the moduledoc).
  @doc false
  @spec record_build(
          Apiary.Dispatches.DispatchRun.t(),
          %{
            required(:image) => String.t(),
            required(:size) => pos_integer,
            required(:commit) => String.t(),
            required(:environment_ref) => String.t(),
            optional(:environment_image) => String.t() | nil
          },
          %{system: String.t(), path: String.t()} | nil,
          DateTime.t()
        ) :: :ok
  def record_build(
        %Apiary.Dispatches.DispatchRun{source_collection_id: collection_id} = run,
        %{image: image, size: size, commit: commit, environment_ref: reported_ref} = build,
        built_target,
        %DateTime{} = now
      )
      when is_binary(collection_id) do
    in_transaction!("record_build/4")

    {system, path} =
      if built_target, do: {built_target.system, built_target.path}, else: {nil, nil}

    built = [
      image: image,
      size: size,
      commit: commit,
      built_at: now,
      reported_ref: reported_ref,
      environment_image: Map.get(build, :environment_image),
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
        arch: run.environment_arch,
        source_collection_id: collection_id,
        inserted_at: now
      })

    {1, _rows} =
      Repo.insert_all(Record, [row],
        on_conflict: on_conflict,
        conflict_target: [:source_collection_id, :arch, :workspace_id]
      )

    :ok
  end

  ## A collection moved

  # forget_moved/2 deletes, inside the caller's transaction, which holds the collections
  # `collection_ids`, the environment records of those collections kept for a workspace
  # other than `workspace_id`, the one they now belong to, or nil for none, so no record
  # stays behind for a workspace a collection left. Every read of the records names a
  # workspace, so a record left by a build that ends after the move serves nothing in
  # the new one. It locks them `FOR UPDATE`, by collection, architecture and workspace,
  # in one statement, as `Apiary.Dispatches.Slots` orders the records. How many it
  # deleted.
  @doc false
  @spec forget_moved([Ecto.UUID.t()], Ecto.UUID.t() | nil) :: non_neg_integer
  def forget_moved([], _workspace_id), do: 0

  def forget_moved(collection_ids, workspace_id)
      when is_list(collection_ids) and (is_binary(workspace_id) or is_nil(workspace_id)) do
    in_transaction!("forget_moved/2")

    moved =
      from r in Record,
        where: r.source_collection_id in ^collection_ids,
        where: fragment("? IS DISTINCT FROM ?", r.workspace_id, type(^workspace_id, :binary_id)),
        order_by: [r.source_collection_id, r.arch, r.workspace_id],
        lock: "FOR UPDATE",
        select: r.id

    {count, _rows} = Repo.delete_all(from(r in Record, where: r.id in subquery(moved)))
    count
  end

  ## A member's Rebuild

  # rebuild/2 marks stale the records of `target`'s named collections, of every CPU
  # architecture, so the next run of the target on each architecture builds the image
  # again (the moduledoc): how many it marked. It locks the records of the target's
  # collections after the collections, in the lock order of `Apiary.Dispatches.Slots`.
  # A workspace no live node pool serves, neither one of its pools nor the instance's
  # pool, marks none: `{:error, :not_found}`.
  @doc false
  @spec rebuild(Scope.t(), Target.t()) :: {:ok, non_neg_integer} | {:error, Access.reason()}
  def rebuild(%Scope{} = scope, %Target{} = target) do
    Repo.transact(fn ->
      with :ok <- Access.authorize(scope, :"target.rebuild_environment", target),
           true <- prebuilt?(target.workspace_id) || [],
           [_ | _] = collections <- hold_named(target),
           :ok <- lock_records(target.workspace_id, collections),
           true <- pool_serves?(target.workspace_id) || [] do
        now = DateTime.utc_now()
        count = mark_stale(target.workspace_id, collections, now)
        :ok = audit_rebuild(scope, target, count)
        {:ok, count}
      else
        [] -> {:error, :not_found}
        {:error, _reason} = refused -> refused
      end
    end)
  end

  # Marks stale, at `now`, the records of `collections`, of every architecture, with an
  # image or not, that are not stale yet, or whose run that builds took its ref after
  # they were marked, so that build stores an image that serves no run
  # (`record_build/4`); and clears their `lost_ref`, so the next loss is a first one: how
  # many.
  defp mark_stale(workspace_id, collections, now) do
    {count, _rows} =
      Repo.update_all(
        from(r in Record,
          as: :record,
          where: r.workspace_id == ^workspace_id,
          where: r.source_collection_id in ^Enum.map(collections, & &1.id),
          where:
            is_nil(r.stale_at) or
              exists(
                from d in DispatchRun,
                  where: d.workspace_id == parent_as(:record).workspace_id,
                  where: d.source_collection_id == parent_as(:record).source_collection_id,
                  where:
                    fragment(
                      "? IS NOT DISTINCT FROM ?",
                      d.environment_arch,
                      parent_as(:record).arch
                    ),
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

  @typedoc "A CPU architecture's line of a target's environment (the moduledoc)."
  @type arch_line :: %{
          arch: String.t() | nil,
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
          arches: [arch_line]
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
    served_by_pool = pool_serves?(target.workspace_id)
    ids = Enum.map(collections, & &1.id)

    records =
      Repo.all(
        from r in Record,
          where: r.workspace_id == ^target.workspace_id and r.source_collection_id in ^ids,
          order_by: r.id
      )
      |> Enum.group_by(& &1.arch)

    runs =
      Repo.all(
        from r in DispatchRun,
          where: r.workspace_id == ^target.workspace_id,
          where: r.source_collection_id in ^ids,
          where: r.step != ^DispatchRun.prebuild(),
          where: r.state in [:claimed, :handed_over] and is_nil(r.build_over_at),
          select: {r.environment_arch, r.source_collection_id, r.state}
      )
      |> Enum.group_by(&elem(&1, 0))

    served =
      Repo.all(
        from [r, c] in served(target.workspace_id, target.system, target.path),
          where: r.built_ref == c.environment_ref,
          distinct: r.arch,
          order_by: [desc: r.built_at, desc: r.id]
      )
      |> Map.new(&{&1.arch, &1})

    lines =
      for arch <- arches(records, runs) do
        arch_line(
          arch,
          named,
          Map.get(records, arch, []),
          Map.get(runs, arch, []),
          given(Map.get(served, arch), target.workspace_id)
        )
      end

    case section_state(served_by_pool, named, lines) do
      :pools when named != [] ->
        if Registry.configured?(),
          do: %{state: :pools, named: true, arches: lines},
          else: %{state: :no_registry, named: true, arches: []}

      state ->
        %{state: state, named: named != [], arches: lines}
    end
  end

  # The CPU architectures of the instance's machine types, in the order
  # `Apiary.MachineTypes.MachineType.arches/0` has them; `[nil]` on an instance with no
  # machine type, whose runs have no architecture (`Apiary.Dispatches.DispatchRun.arch/2`).
  # nil comes last too where a record or a building run of the target has no
  # architecture, as a run queued before the instance had a machine type left one.
  defp arches(records, runs) do
    kept = MapSet.new(MachineTypes.list(), & &1.arch)

    case Enum.filter(MachineType.arches(), &MapSet.member?(kept, &1)) do
      [] ->
        [nil]

      arches ->
        if Map.has_key?(records, nil) or Map.has_key?(runs, nil),
          do: arches ++ [nil],
          else: arches
    end
  end

  # The record an architecture's line shows as the image runs start in: `record` where its image
  # is under the organisation's place in the registry (`own?/2`), `:foreign` where it is
  # not, as no run is given it; nil for none.
  defp given(%Record{image: image} = record, workspace_id),
    do: if(own?(image, workspace_id), do: record, else: :foreign)

  defp given(nil, _workspace_id), do: nil

  defp section_state(false, _named, _lines), do: :no_pool

  defp section_state(true, [], lines) do
    if Enum.all?(lines, &(&1.serves == :default and not &1.running)),
      do: :no_environment,
      else: :pools
  end

  defp section_state(true, _named, _lines), do: :pools

  # An architecture's line: of the records and building runs of the collections that
  # name an `environment_ref`, where one does; of every collection of the target, where
  # none does. `served` is the record `image_for/3` reads for the architecture, whose
  # `built_ref` is its collection's `environment_ref`, `:foreign` for one outside the
  # organisation's place in the registry, nil for none.
  defp arch_line(arch, named, records, runs, served) do
    {records, runs} =
      if named == [],
        do: {records, runs},
        else:
          {Enum.filter(records, &(&1.source_collection_id in named)),
           Enum.filter(runs, &(elem(&1, 1) in named))}

    built = if match?(%Record{}, served), do: served

    %{
      arch: arch,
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
  # `exists/1`, when the run is held for its CPU architecture: its machine spec's `arch`,
  # else `default_arch`, the default machine type's, nil for none
  # (`Apiary.Dispatches.DispatchRun.arch/2`). The run's workspace has a domain that
  # builds environment images, the run's target has a live collection assigned to
  # the run's workspace with an `environment_ref`, no such collection has a record for
  # that architecture whose image was built for the target from that `environment_ref`,
  # and a run claimed or handed over whose build is not over builds that
  # `environment_ref` of such a collection for that architecture (`live_builds/3`): held
  # on a building run (the moduledoc). It reads the run's workspace and machine spec, so
  # one query serves every pool, and the instance's pool, whose runs are in many
  # workspaces.
  @doc false
  @spec held(String.t() | nil) :: Ecto.Query.t()
  def held(default_arch) when is_arch(default_arch) do
    from w in WorkItem,
      as: :work_item,
      join: s in Workspace,
      as: :workspace,
      on: s.id == parent_as(:run).workspace_id,
      join: t in Target,
      on: t.id == parent_as(:run).target_id,
      join: c in Collection,
      on:
        c.workspace_id == s.id and is_nil(c.ended_at) and
          not is_nil(c.environment_ref) and c.target_system == t.system and
          c.target_path == t.path,
      left_join: e in Record,
      on:
        e.workspace_id == s.id and e.source_collection_id == c.id and
          fragment(
            "? IS NOT DISTINCT FROM coalesce(?->>'arch', ?)",
            e.arch,
            parent_as(:run).machine_spec,
            type(^default_arch, :string)
          ) and not is_nil(e.image) and
          is_nil(e.stale_at) and e.built_ref == c.environment_ref and
          e.built_target_system == t.system and e.built_target_path == t.path,
      left_join: b in DispatchRun,
      on:
        b.workspace_id == s.id and b.source_collection_id == c.id and
          fragment(
            "? IS NOT DISTINCT FROM coalesce(?->>'arch', ?)",
            b.environment_arch,
            parent_as(:run).machine_spec,
            type(^default_arch, :string)
          ) and
          b.environment_ref == c.environment_ref and b.step != ^DispatchRun.prebuild() and
          b.state in [:claimed, :handed_over] and is_nil(b.build_over_at),
      where: w.id == parent_as(:run).work_item_id,
      where: ^prebuilt_domain(),
      group_by: w.id,
      having: count(e.id) == 0 and count(b.id) > 0,
      select: w.id
  end

  # The runs of the workspace `workspace_id` claimed or handed over whose build is not
  # over (`build_over_at`) that build, for the CPU architecture `arch`, the
  # `environment_ref` of one of the collections `collection_ids` that is still that
  # collection's: the runs a run held on a building run waits for, as
  # `dispatch_runs_live_build_index` counts them.
  defp live_builds(workspace_id, arch, collection_ids) do
    from b in DispatchRun,
      join: c in Collection,
      on: c.id == b.source_collection_id and c.environment_ref == b.environment_ref,
      where: b.workspace_id == ^workspace_id,
      where: fragment("? IS NOT DISTINCT FROM ?", b.environment_arch, type(^arch, :string)),
      where: b.source_collection_id in ^collection_ids,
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

  # The condition that the record of the first binding is for the CPU architecture
  # `arch`, nil one value, as `environments_source_collection_id_arch_workspace_id_index`
  # has it.
  defp arch_is(arch),
    do: dynamic([r], fragment("? IS NOT DISTINCT FROM ?", r.arch, type(^arch, :string)))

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

  # Whether a live node pool serves the runs of the workspace `workspace_id`: a pool of
  # the workspace, or the instance's pool (`workspace_id` nil), which takes the runs of a
  # workspace with no pool in use (`Apiary.Dispatches.no_pool_in_use/0`).
  defp pool_serves?(workspace_id), do: serving_pools(workspace_id) != []

  # Whether a live node pool that serves the runs of the workspace `workspace_id` runs
  # machines of the CPU architecture `arch`: a pool with offers, where one of its offers
  # is of `arch`; a pool with none, which takes the runs of the default machine type,
  # where `arch` is the default type's (`Apiary.Dispatches.DispatchRun.arch/2`), as a
  # claim fits a run to a pool.
  defp pool_serves?(workspace_id, arch) do
    default_arch = DispatchRun.arch(%{machine_spec: nil}, MachineTypes.default_type())

    Enum.any?(serving_pools(workspace_id), fn
      %Node{offers: offers} when is_list(offers) -> Enum.any?(offers, &(&1["arch"] == arch))
      %Node{} -> arch == default_arch
    end)
  end

  # The live node pools that serve the runs of the workspace `workspace_id`: its pools,
  # or the instance's pools where it has none.
  defp serving_pools(workspace_id) do
    pools =
      Repo.all(
        from n in Node,
          where: n.workspace_id == ^workspace_id or is_nil(n.workspace_id),
          where: n.kind == :pool and is_nil(n.deleted_at),
          order_by: n.id
      )

    case Enum.filter(pools, &(&1.workspace_id == workspace_id)) do
      [] -> pools
      workspace_pools -> workspace_pools
    end
  end

  # Locks the records of the workspace `workspace_id` of `collections`, of every
  # architecture, `FOR UPDATE`, by collection and then architecture, in one statement,
  # before any of them is written (the moduledoc).
  defp lock_records(workspace_id, collections) do
    ids = Enum.map(collections, & &1.id)

    _locked =
      Repo.all(
        from r in Record,
          where: r.workspace_id == ^workspace_id,
          where: r.source_collection_id in ^ids,
          order_by: [r.source_collection_id, r.arch],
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

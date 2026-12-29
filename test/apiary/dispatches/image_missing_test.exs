defmodule Apiary.Dispatches.ImageMissingTest do
  # A run of a work item whose exit says the registry has no copy of the image a record
  # gave it (`failed`, `image_missing`): the end of its run of the queue clears that image
  # from the records of the run's workspace for the run's target, of any CPU
  # architecture, and queues no other run; the run
  # of the queue ends as any failed run does, and the next run of its take in is queued
  # with the attempt total raised by one, once, and the next claim gives it the build of
  # the image (`Apiary.Dispatches.RunEnd`, `Apiary.Environments.forget_image/3`,
  # `Apiary.Dispatches.requeue_for_image/1`).
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{Dispatches, ExploreInputsSchema}
  alias Apiary.Dispatches.{DispatchRun, Inputs, RunEnd}
  alias Apiary.Environments
  alias Apiary.Environments.Record
  alias Apiary.Facts.Comments
  alias Apiary.Runs.{Liveness, Projector, Run}
  alias Apiary.StagesFixtures
  alias Apiary.WorkItems.WorkItem

  # A run is given only an image under its organisation's place in the registry.
  @moduletag needs: [:factory, :registry]

  @digest String.duplicate("3b9d", 16)
  @missing %{"state" => "failed", "reason" => "image_missing", "exit_code" => -1}
  # The target of a work item of `work_item_fixture/2`.
  @target %{system: "forge.example.com", path: "acme/shop"}
  # The labels of that target.
  @labels %{"forge" => "forge.example.com", "repository" => "acme/shop"}

  # A node pool with its key, a collection of the work items' target with `env-1`, and
  # its record for the default machine type's architecture with a good build of the image
  # for that target, under the organisation's place in the registry.
  setup do
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)

    collection =
      collection_fixture(scope, target_system: @target.system, target_path: @target.path)

    record = Repo.insert!(built_record(scope, collection))
    Apiary.WorkItemsFixtures.destination_fixture(scope)

    %{
      scope: scope,
      pool: pool,
      key: key,
      collection: collection,
      record: record,
      given: %{configured_image: image(scope), registration_labels: @labels}
    }
  end

  defp image(scope), do: registry_image(scope.organisation.id, @digest)

  # The architecture of a run with no machine spec: the default machine type's.
  defp default_arch,
    do: DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

  defp built_record(scope, collection, arch \\ default_arch()) do
    now = DateTime.utc_now()

    %Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      arch: arch,
      source_collection_id: collection.id,
      image: image(scope),
      size: 734_003_200,
      commit: "9c1e4a7b",
      built_at: now,
      reported_ref: "env-1",
      built_ref: "env-1",
      prebuild_image: Apiary.DispatchedRunsFixtures.prebuild_image(),
      built_target_system: @target.system,
      built_target_path: @target.path,
      built_queued_at: now
    }
  end

  defp record!(%{record: %Record{id: id}}), do: Repo.get!(Record, id)

  # The image recorded again on the record, as a build that landed since writes it.
  defp rebuilt!(ctx) do
    {1, _rows} =
      Repo.update_all(from(r in Record, where: r.id == ^ctx.record.id),
        set:
          Map.take(
            built_record(ctx.scope, ctx.collection),
            ~w(image size commit built_at reported_ref built_ref prebuild_image built_target_system
               built_target_path built_queued_at)a
          )
          |> Map.to_list()
      )
  end

  # The run's exit, stored and folded onto it, which ends its run of the queue.
  defp exit!(run, data) do
    event_fixture(run, 9, "run.exited", data)
    assert {:ok, %Run{exited_at: %DateTime{}}} = Projector.project(run)
  end

  defp runs_of(work_item_id) do
    Repo.all(
      from d in DispatchRun,
        where: d.work_item_id == ^work_item_id,
        order_by: d.attempt,
        select: {d.attempt, d.state, d.end_cause}
    )
  end

  # The run of the queue of `work_item_id` with `attempt`.
  defp run_of(work_item_id, attempt),
    do:
      Repo.one!(
        from d in DispatchRun, where: d.work_item_id == ^work_item_id and d.attempt == ^attempt
      )

  # The runs of the queue given the build of the collection: none until a claim gives one
  # the build.
  defp builds(ctx) do
    Repo.all(
      from d in DispatchRun,
        where: d.source_collection_id == ^ctx.collection.id,
        select: {d.state, d.environment_ref}
    )
  end

  # The next claim of the pool takes the run of the queue `queued` and gives it the build
  # of the collection's `env-1`, with no image.
  defp assert_claim_builds(ctx, %DispatchRun{id: id}) do
    assert {:ok, %{run: %DispatchRun{id: ^id}, registered: registered}} =
             walked_claim(ctx.key, Dispatches.now())

    assert %DispatchRun{environment_ref: "env-1"} = claimed = Repo.get!(DispatchRun, id)
    assert DispatchRun.builds?(claimed)
    assert Repo.get!(Run, registered.id).configured_image == nil
  end

  defp assert_cleared(ctx) do
    assert %Record{
             image: nil,
             size: nil,
             commit: nil,
             built_at: nil,
             reported_ref: nil,
             prebuild_image: nil,
             built_target_system: nil,
             built_target_path: nil,
             built_queued_at: nil
           } = record!(ctx)

    assert Environments.image_for(default_arch(), ctx.scope.workspace.id, @target) == nil
  end

  test "clears the image, queues the next attempt with one more, and the next claim gives it the build",
       ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    assert Environments.image_for(default_arch(), ctx.scope.workspace.id, @target) ==
             image(ctx.scope)

    exit!(run, @missing)

    assert %Run{state: "failed", exit_reason: "image_missing"} = Repo.get!(Run, run.id)
    assert_cleared(ctx)
    assert builds(ctx) == []

    assert runs_of(dispatch_run.work_item_id) == [
             {1, :ended, :run_ended},
             {2, :waiting, nil}
           ]

    of = dispatch_run.of + 1

    assert %DispatchRun{take_in: take_in, of: ^of, image_requeue: true} =
             requeued = run_of(dispatch_run.work_item_id, 2)

    assert take_in == dispatch_run.take_in
    assert Dispatches.requeued_for_image?(Repo.get!(Run, run.id))
    assert_claim_builds(ctx, requeued)
  end

  test "the next attempt keeps the change request a member named for the run, and reads its comments",
       ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    {change_request, comment} = Apiary.DeliveryFixtures.named_comment_fixture(dispatch_run)
    exit!(run, @missing)

    requeued = run_of(dispatch_run.work_item_id, 2)
    assert requeued.named_change_request_id == change_request.id
    assert Repo.reload!(comment).acted_dispatch_run_id == requeued.id

    work_item = Repo.get!(WorkItem, dispatch_run.work_item_id)
    assert [%{note: "Round the tax too."}] = Comments.named_notes(work_item, requeued)
    assert Comments.named_notes(work_item, Repo.reload!(dispatch_run)) == []
  end

  # Forager's other image codes: a build or a new run pulls from the same registry, so
  # the image stays in its record and nothing is built or queued again.
  for code <- ~w(image_access_denied image_rate_limited image_registry_unreachable) do
    test "an exit #{code} ends as any failed run: nothing cleared, built or queued again",
         ctx do
      %{dispatch_run: dispatch_run, run: run} =
        handed_over_fixture(ctx.scope, ctx.key, ctx.given)

      exit!(run, %{@missing | "reason" => unquote(code)})

      assert %Run{state: "failed", exit_reason: unquote(code)} = Repo.get!(Run, run.id)

      assert Environments.image_for(default_arch(), ctx.scope.workspace.id, @target) ==
               image(ctx.scope)

      assert builds(ctx) == []
      assert runs_of(dispatch_run.work_item_id) == [{1, :ended, :run_ended}]
      refute Dispatches.requeued_for_image?(Repo.get!(Run, run.id))
    end
  end

  test "the next attempt keeps the machine type, its spec, and whether it was the default",
       ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    # Queued on large while large was the default; standard is the default again since.
    spec = %{
      "vcpus" => 4,
      "memory_mib" => 16_384,
      "disk_gib" => 60,
      "arch" => "amd64",
      "virtualization" => false
    }

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
        set: [machine_type: "large", machine_spec: spec, machine_type_was_default: true]
      )

    exit!(run, @missing)

    assert %DispatchRun{
             image_requeue: true,
             machine_type: "large",
             machine_spec: ^spec,
             machine_type_was_default: true
           } = run_of(dispatch_run.work_item_id, 2)
  end

  test "a run a member cancelled clears the image and queues no next attempt", ctx do
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [cancel_requested_at: DateTime.utc_now(), cancel_requested_by_id: ctx.scope.user.id]
      )

    exit!(run, @missing)

    # The registry lacks the image, so it is cleared; the cancelled run changes nothing more,
    # so no attempt follows it, and no run builds the image until another run of the
    # target is claimed.
    assert_cleared(ctx)
    assert builds(ctx) == []
    assert runs_of(dispatch_run.work_item_id) == [{1, :ended, :run_ended}]
    refute Dispatches.requeued_for_image?(Repo.get!(Run, run.id))
  end

  test "an image_missing of the run that requeue queued ends it without a requeue", ctx do
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    exit!(run, @missing)
    requeued = run_of(dispatch_run.work_item_id, 2)

    # A build of another run recorded the image again, and the requeued run was claimed
    # and started in it.
    rebuilt!(ctx)
    %{run: again, dispatch_run: taken} = handed_over(ctx.scope, ctx.key, requeued, ctx.given)
    refute DispatchRun.builds?(taken)
    exit!(again, @missing)

    assert_cleared(ctx)

    assert runs_of(dispatch_run.work_item_id) == [
             {1, :ended, :run_ended},
             {2, :ended, :run_ended}
           ]

    refute Dispatches.requeued_for_image?(Repo.get!(Run, again.id))
  end

  describe "beside a run of another process of the work item" do
    @describetag needs: [:factory, :registry, :workflow_model]

    # A run of a stage of a work item taken in, handed over in the image.
    defp staged!(ctx) do
      queued = StagesFixtures.newest_run(StagesFixtures.taken_in_fixture(ctx.scope))
      handed_over(ctx.scope, ctx.key, queued, ctx.given)
    end

    for {state, cause} <- [waiting: nil, ended: :superseded] do
      test "a stage's run is queued again while that run is #{state}, and the stage goes on",
           ctx do
        %{dispatch_run: dispatch_run, run: run} = staged!(ctx)
        conflict = StagesFixtures.conflict_run_fixture(dispatch_run, unquote(state))
        exit!(run, @missing)

        assert runs_of(dispatch_run.work_item_id) == [
                 {1, :ended, :run_ended},
                 {2, unquote(state), unquote(cause)},
                 {3, :waiting, nil}
               ]

        next = run_of(dispatch_run.work_item_id, 3)
        assert %DispatchRun{image_requeue: true, list_entry_id: nil} = next
        assert {next.stage_id, next.of} == {dispatch_run.stage_id, dispatch_run.of + 2}
        assert Repo.reload!(conflict).image_requeue == false
        assert Dispatches.requeued_for_image?(Repo.get!(Run, run.id))

        work_item = Repo.get!(WorkItem, dispatch_run.work_item_id)
        assert Apiary.Stages.at_row(work_item).stage_state == :running
      end
    end

    test "that run is queued again while the stage's run waits", ctx do
      stage_run = StagesFixtures.newest_run(StagesFixtures.taken_in_fixture(ctx.scope))
      conflict = StagesFixtures.conflict_run_fixture(stage_run)

      # The conflict's run is claimed first.
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^conflict.id),
          set: [queued_at: DateTime.add(stage_run.queued_at, -60)]
        )

      %{run: run} = handed_over(ctx.scope, ctx.key, conflict, ctx.given)
      exit!(run, @missing)

      assert runs_of(stage_run.work_item_id) == [
               {1, :waiting, nil},
               {2, :ended, :run_ended},
               {3, :waiting, nil}
             ]

      next = run_of(stage_run.work_item_id, 3)
      assert {next.image_requeue, next.list_entry_id} == {true, conflict.list_entry_id}
    end

    test "a stage's run is not queued again while its stage waits for a person", ctx do
      %{dispatch_run: dispatch_run, run: run} = staged!(ctx)
      StagesFixtures.conflict_run_fixture(dispatch_run, :ended)
      StagesFixtures.place_row!(dispatch_run.work_item_id, stage_state: :escalated)
      exit!(run, @missing)

      assert runs_of(dispatch_run.work_item_id) == [
               {1, :ended, :run_ended},
               {2, :ended, :superseded}
             ]
    end

    for {name, place} <- [
          {"while the stage waits for a person", [stage_state: :escalated]},
          {"after the work item left its stage", [stage_id: "st_0000000000"]}
        ] do
      test "that run is queued again #{name}", ctx do
        stage_run = StagesFixtures.newest_run(StagesFixtures.taken_in_fixture(ctx.scope))
        conflict = StagesFixtures.conflict_run_fixture(stage_run)
        StagesFixtures.place_row!(stage_run.work_item_id, unquote(place))

        ended = conflict |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)

        assert {:ok, %DispatchRun{attempt: 3, image_requeue: true} = next} =
                 Repo.transact(fn -> Dispatches.requeue_for_image(Repo.update!(ended)) end)

        assert next.list_entry_id == conflict.list_entry_id
      end
    end

    test "the take in's run, queued again after that run, is the take in's still", ctx do
      %{dispatch_run: dispatch_run, run: run} = staged!(ctx)
      conflict = StagesFixtures.conflict_run_fixture(dispatch_run, :ended)
      exit!(run, @missing)

      next = run_of(dispatch_run.work_item_id, 3)
      assert Dispatches.take_in_run?(%{next | explore: true})
      refute Dispatches.take_in_run?(%{conflict | explore: true})
    end

    test "a run with a newer run at its place is not queued again", ctx do
      %{dispatch_run: dispatch_run, run: run} = staged!(ctx)
      newer = StagesFixtures.newer_run_fixture(dispatch_run)
      exit!(run, @missing)

      assert runs_of(dispatch_run.work_item_id) == [
               {1, :ended, :run_ended},
               {2, :waiting, nil}
             ]

      refute Repo.reload!(newer).image_requeue
      refute Dispatches.requeued_for_image?(Repo.get!(Run, run.id))
    end
  end

  # The explore input of the run of the queue `queued`, decoded, after it is checked
  # against the explore contract's `inputs.schema.json`.
  defp input!(queued) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, queued.work_item_id))
    target = WorkItem.target(work_item)
    destinations = Apiary.Targets.destinations(work_item.workspace_id)
    run = %{domain: "software", target: target, destinations: destinations}
    {:ok, inputs} = Inputs.explore(work_item, queued, run)
    inputs = inputs |> Jason.encode!() |> Jason.decode!()
    assert ExploreInputsSchema.validate(inputs) == :ok
    inputs
  end

  test "the input of the requeued run counts only the runs that started: attempt 1", ctx do
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    assert input!(dispatch_run)["run"] == %{"attempt" => 1}
    exit!(run, @missing)

    requeued = run_of(dispatch_run.work_item_id, 2)
    assert %DispatchRun{attempt: 2, of: 4, image_requeue: true} = requeued
    assert input!(requeued)["run"] == %{"attempt" => 1}
  end

  test "the input of the run after a requeued run that started: attempt 2", ctx do
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    exit!(run, @missing)
    requeued = run_of(dispatch_run.work_item_id, 2)

    # A build of another run recorded the image again, and the requeued run was claimed,
    # started in it, and failed.
    rebuilt!(ctx)
    %{run: again} = handed_over(ctx.scope, ctx.key, requeued, ctx.given)
    exit!(again, %{"state" => "failed", "exit_code" => 1})

    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    {:ok, next} =
      Repo.transact(fn -> Dispatches.queue_next(work_item, dispatch_run.take_in) end)

    # Explore has no loop: the next run's `of` is its attempt plus the runs left of the
    # three its entry may have, which do not count the requeued run (`Apiary.Stages`).
    assert %DispatchRun{attempt: 3, of: 4, image_requeue: false} = next
    assert input!(next)["run"] == %{"attempt" => 2}
  end

  test "an image recorded again and missing again is cleared again, and the next claim builds it",
       ctx do
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    exit!(run, @missing)

    # A build recorded the image again, which is missing again for a run of another work
    # item; the requeued run of the first ended.
    {1, _rows} =
      Repo.update_all(
        from(d in DispatchRun,
          where: d.work_item_id == ^dispatch_run.work_item_id and d.state == :waiting
        ),
        set: [state: :ended, end_cause: :superseded]
      )

    rebuilt!(ctx)

    %{dispatch_run: second, run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    exit!(run, @missing)

    assert_cleared(ctx)
    assert builds(ctx) == []
    assert_claim_builds(ctx, run_of(second.work_item_id, 2))
  end

  test "an end that read the run before its exit was folded ends nothing", ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [
          state: "failed",
          exit_state: "failed",
          exit_reason: "image_missing",
          exited_at: DateTime.utc_now()
        ]
      )

    # What `hold/1` returns for a run whose exit is not folded yet: nil.
    {:ok, changed} =
      Repo.transact(fn ->
        locked = RunEnd.lock(dispatch_run.id)
        locked_run = Repo.one(from r in Run, where: r.id == ^run.id, lock: "FOR UPDATE")
        {:ok, RunEnd.finish(locked, locked_run, :run_ended, DateTime.utc_now(), nil)}
      end)

    assert changed == []
    assert runs_of(dispatch_run.work_item_id) == [{1, :handed_over, nil}]
    assert record!(ctx) == ctx.record

    # The next check holds the image and ends it.
    Liveness.check(DateTime.utc_now())

    assert_cleared(ctx)

    assert runs_of(dispatch_run.work_item_id) == [
             {1, :ended, :run_ended},
             {2, :waiting, nil}
           ]
  end

  test "a record whose collection the end does not hold is cleared, and no run is queued",
       ctx do
    {:ok, :ok} =
      Repo.transact(fn ->
        {:ok, Environments.forget_image([record!(ctx)], [], DateTime.utc_now())}
      end)

    assert_cleared(ctx)
    assert builds(ctx) == []
    assert Repo.aggregate(DispatchRun, :count) == 0
  end

  test "an image_missing whose end the lost-run check writes acts the same", ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    # The exit folded, and the projection stopped before the end of the run of the queue.
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: [
          state: "failed",
          exit_state: "failed",
          exit_reason: "image_missing",
          exited_at: DateTime.utc_now()
        ]
      )

    Liveness.check(DateTime.utc_now())

    assert_cleared(ctx)
    assert builds(ctx) == []

    assert runs_of(dispatch_run.work_item_id) == [
             {1, :ended, :run_ended},
             {2, :waiting, nil}
           ]

    assert_claim_builds(ctx, run_of(dispatch_run.work_item_id, 2))
  end

  test "a run that started in no recorded image clears nothing and queues nothing", ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, Map.put(ctx.given, :configured_image, nil))

    exit!(run, @missing)

    assert record!(ctx) == ctx.record
    assert builds(ctx) == []
    assert runs_of(dispatch_run.work_item_id) == [{1, :ended, :run_ended}]
  end

  test "a failed exit for another reason clears nothing and queues nothing", ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, ctx.given)

    exit!(run, %{"state" => "failed", "reason" => "no_session", "exit_code" => -1})

    assert record!(ctx) == ctx.record
    assert builds(ctx) == []
    assert runs_of(dispatch_run.work_item_id) == [{1, :ended, :run_ended}]
  end

  test "the image is cleared on every record of the run's organisation, of any architecture; another organisation's record is left",
       ctx do
    arm64 = Repo.insert!(built_record(ctx.scope, ctx.collection, "arm64"))

    # A record of another organisation with the same image name and target.
    %{scope: elsewhere} = sign_up_fixture()

    theirs =
      Repo.insert!(%{
        built_record(
          elsewhere,
          collection_fixture(elsewhere, target_system: @target.system, target_path: @target.path)
        )
        | image: image(ctx.scope)
      })

    %{run: run} = handed_over_fixture(ctx.scope, ctx.key, ctx.given)
    exit!(run, @missing)

    assert_cleared(ctx)
    assert %Record{image: nil, built_target_path: nil} = Repo.get!(Record, arm64.id)
    assert Repo.get!(Record, theirs.id) == theirs
  end

  test "a run whose labels name no target clears nothing, and the next attempt is queued",
       ctx do
    %{dispatch_run: dispatch_run, run: run} =
      handed_over_fixture(ctx.scope, ctx.key, %{ctx.given | registration_labels: %{}})

    exit!(run, @missing)

    assert record!(ctx) == ctx.record

    assert runs_of(dispatch_run.work_item_id) == [
             {1, :ended, :run_ended},
             {2, :waiting, nil}
           ]
  end
end

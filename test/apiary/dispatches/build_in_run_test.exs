defmodule Apiary.Dispatches.BuildInRunTest do
  # A run builds its target's environment image itself (`Apiary.Environments`): the first
  # waiting run a claim of a pool takes while no image serves its target is given the
  # build, with the `build` member and both registry credentials; the target's other runs
  # wait on it; its report records the image, which the next claim gives them; its
  # failure ends them `build_failed`; a first loss lets the next claim give the build to
  # one of them. A run's build is over once its report is recorded, or at its first
  # session start with no report stored, and the runs held on it are let go then, while it
  # goes on. An image a week old is built again by the next run, while it serves the
  # others and that run too after a failed build. No run of the step `prebuild` is queued.
  # The image, its build and the runs held on it are per CPU architecture of the run's
  # machine, as its claim wrote it: the pools of one architecture share them.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures, only: [attach_body: 1, instance_id: 0, wire_event: 4]
  import Apiary.DispatchedRunsFixtures

  import Apiary.MachineTypesFixtures,
    only: [machine_type_fixture: 1, make_default!: 1, spec: 1]

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.MachineTypes.MachineType
  alias Apiary.Registry.{Names, RunAccess}
  alias Apiary.Runs.{Attach, Batch, Ingest, Liveness, Run, Waiting}
  alias Apiary.WorkItems.WorkItem

  # A build pushes to the registry, and a run is given only an image there.
  @moduletag needs: [:factory, :registry]

  @vendored Path.expand("../../fixtures/contract", __DIR__)
  @base "https://qory.dev/contracts/"
  @digest String.duplicate("7a1c", 16)

  # The offer of a pool whose machines are arm64.
  @arm spec(arch: "arm64")

  defmodule Resolver do
    @moduledoc false
    @behaviour JSV.Resolver

    @base "https://qory.dev/contracts/"

    @impl JSV.Resolver
    def resolve(@base <> path, roots) do
      Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
        file = Path.expand(path, root)

        with true <- String.starts_with?(file, root <> "/"),
             {:ok, body} <- File.read(file),
             {:ok, schema} <- Jason.decode(body) do
          {:ok, schema}
        else
          _ -> nil
        end
      end)
    end

    def resolve(url, _roots), do: {:error, {:not_vendored, url}}
  end

  # The directory of Forager's contracts, which the run documents' schema refers to.
  defp forager do
    case Apiary.ContractFixtures.contract_dir() do
      nil -> []
      dir -> [Path.expand("../..", dir)]
    end
  end

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, place: handover_place_fixture(scope)}
  end

  defp claim!(ctx), do: walked_claim(ctx.place.key, Dispatches.now())

  defp queued(%{id: work_item_id}),
    do: Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item_id)

  # The record of the collection `build` builds, for the architecture its claim wrote.
  defp record!(_ctx, build) do
    %Record{} =
      Environments.fetch(
        build.collection.id,
        Repo.reload!(build.dispatch_run).environment_arch
      )
  end

  # The architecture of a run with no machine spec: the default machine type's.
  defp default_arch,
    do: DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

  defp prebuilds,
    do: Repo.aggregate(from(r in DispatchRun, where: r.step == ^DispatchRun.prebuild()), :count)

  # Whether the run of the queue `queued` is held on a build for the architecture of its
  # machine.
  defp held?(_ctx, %DispatchRun{id: id}) do
    Repo.exists?(
      from r in DispatchRun,
        as: :run,
        where: r.id == ^id,
        where: exists(Environments.held(default_arch()))
    )
  end

  # The registered run of `build`, attached by its gateway.
  defp attach!(ctx, build) do
    {gateway_key, _seed} = ctx.place.gateway_key
    {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(build.run_code)))

    assert {:ok, %{run: %Run{}}} =
             Attach.attach(gateway_key, build.dispatch_run.run_id, body, %{
               instance_id: instance_id()
             })

    Repo.get!(Run, build.run.id)
  end

  # The event `type` of the run of `build`, at `sequence`, stored as its gateway sends it,
  # through the receiver, which projects it.
  defp deliver!(ctx, build, sequence, type, data) do
    {gateway_key, _seed} = ctx.place.gateway_key
    event = wire_event(build.dispatch_run.run_id, sequence, type, data)
    {:ok, batch} = Batch.parse(Jason.encode!([event]))
    meta = %{contract_version: 1, instance_id: instance_id()}
    assert {:ok, %{status: 202, inserted: 1}} = Ingest.ingest(gateway_key, batch, meta)
  end

  defp report!(ctx, build) do
    deliver!(ctx, build, 5, "run.built", %{
      "image" => destination_image(build.run, @digest),
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    })
  end

  defp session!(ctx, build, sequence),
    do: deliver!(ctx, build, sequence, "session.started", session_started_data())

  defp exit!(ctx, build, data) do
    deliver!(ctx, build, 9, "run.exited", data)
    assert %Run{exited_at: %DateTime{}} = Repo.get!(Run, build.run.id)
  end

  defp build_over_at(build), do: Repo.reload!(build.dispatch_run).build_over_at

  describe "who builds" do
    test "the first waiting run of a target with no image, with the build and both registry credentials",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      collection = build.collection
      pool_id = ctx.place.pool.id

      assert %DispatchRun{
               step: "workflow",
               source_collection_id: collection_id,
               pool_id: ^pool_id,
               environment_ref: "env-1",
               environment_ref_at: %DateTime{}
             } = build.dispatch_run

      assert collection_id == collection.id
      assert DispatchRun.builds?(build.dispatch_run)

      # The claim made the record its end may record a failure on.
      assert %Record{image: nil} = record!(ctx, build)

      # The build member, with must_understand naming it, as the run contract has them.
      assert %{
               "environment_ref" => "env-1",
               "image_destination" => image_destination,
               "environment_destination" => environment_destination
             } = sent(build.run, "build")

      # The places: the target's image, and the environment image of the organisation, the
      # workspace, the ref and the architecture of the run's machine type.
      instance = Apiary.InstanceConfig.registry_instance()
      organisation_id = ctx.scope.organisation.id
      service = Apiary.Registry.service()
      target = target_of(ctx, build)

      assert image_destination ==
               "#{service}/#{Names.target_name(instance, organisation_id, target.public_id)}"

      %{"arch" => arch} =
        build.dispatch_run.machine_spec ||
          Apiary.MachineTypes.spec(Apiary.MachineTypes.default_type())

      key = Names.environment_key(organisation_id, ctx.scope.workspace.id, "env-1", arch)

      assert environment_destination ==
               "#{service}/#{Names.environment_name(instance, organisation_id, key)}"

      assert "/build" in sent(build.run, "must_understand")
      documents = Jason.decode!(build.run.run_documents)

      # The members as the run contract's documents schema has them.
      for member <- ["build", "must_understand"] do
        validator =
          JSV.build!(%{"$ref" => @base <> "run/v1/documents.schema.json#/properties/#{member}"},
            resolver: {Resolver, [@vendored | forager()]},
            formats: true
          )

        assert {:ok, _} = JSV.validate(documents[member], validator)
      end

      # Both registry credentials, the second for the build alone.
      assert RunAccess.credentials(build.run) == [:registry, :registry_build]

      # The run's configuration names no image: it builds the one it runs in.
      assert Repo.get!(Run, build.run.id).configured_image == nil

      assert prebuilds() == 0
    end

    test "the target's next run waits on the building run, and the waiting line names it", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))

      assert held?(ctx, second)
      assert claim!(ctx) == {:ok, :none}
      assert %DispatchRun{state: :waiting, environment_ref: nil} = Repo.reload!(second)

      number = build.run.number
      public_id = build.run.public_id
      path = build.collection.target_path

      assert {:image, ^path, {:running, %{number: ^number, public_id: ^public_id}}} =
               Waiting.reason(Repo.reload!(second))

      # A run that does not build has the pull credential alone.
      reader = handed_over_fixture(ctx.scope, ctx.place.key)
      refute DispatchRun.builds?(reader.dispatch_run)
      assert RunAccess.credentials(reader.run) == [:registry]
      assert prebuilds() == 0
    end

    test "with no live building run a waiting run is not held: the next claim gives it the build",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      assert held?(ctx, second)

      # A key change: the building run builds a ref its collection no longer names.
      {1, _rows} =
        Repo.update_all(
          from(c in Apiary.Adapters.Collection, where: c.id == ^build.collection.id),
          set: [environment_ref: "env-2"]
        )

      refute held?(ctx, second)
      assert {:ok, %{run: %DispatchRun{id: id} = taken}} = claim!(ctx)
      assert id == second.id
      assert %DispatchRun{environment_ref: "env-2"} = Repo.get!(DispatchRun, taken.id)
      assert DispatchRun.builds?(Repo.get!(DispatchRun, taken.id))
    end
  end

  describe "a build recorded" do
    test "a building run's report stores the image, and the held run is then given it", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      report!(ctx, build)
      image = destination_image(build.run, @digest)
      assert %Record{image: ^image, built_ref: "env-1"} = record!(ctx, build)

      # The report ends nothing of the queue.
      assert %DispatchRun{state: :handed_over} = Repo.reload!(build.dispatch_run)

      refute held?(ctx, second)
      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == second.id
      refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == image
      assert RunAccess.credentials(Repo.get!(Run, registered.id)) == [:registry]
    end
  end

  describe "a build refused" do
    test "a building run's refused report lets the held run go, and the next claim gives it the build",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)
      assert held?(ctx, second)

      image = sent(build.run, "build")["image_destination"] <> "-x@sha256:" <> @digest

      ExUnit.CaptureLog.capture_log(fn ->
        deliver!(ctx, build, 5, "run.built", %{
          "image" => image,
          "size" => 734_003_200,
          "commit" => String.duplicate("4e1c9b0a", 5),
          "environment_ref" => build.collection.environment_ref
        })
      end)

      assert %Record{image: nil} = record!(ctx, build)
      assert %DateTime{} = build_over_at(build)
      refute held?(ctx, second)

      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == second.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == nil
    end
  end

  describe "a build that fails" do
    test "a failed exit with a build reason ends the held runs build_failed", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(ctx, build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed, lost_ref: nil} = record!(ctx, build)

      assert %DispatchRun{state: :ended, end_cause: :build_failed, result_outcome: :error} =
               Repo.reload!(second)
    end

    test "a failed exit for another reason leaves the build as it was, and the next claim gives it again",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(ctx, build, %{"state" => "failed", "exit_code" => 1})

      assert %Record{failure_cause: nil} = record!(ctx, build)
      assert %DispatchRun{state: :waiting} = Repo.reload!(second)
      assert {:ok, %{run: %DispatchRun{id: id}}} = claim!(ctx)
      assert id == second.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
    end

    test "a first loss lets the next claim give the build to a held run; a second loss ends the rest",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      third = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(ctx, build, %{"state" => "failed", "reason" => "session_lost"})

      assert %Record{failure_cause: :lost, lost_ref: "env-1"} = record!(ctx, build)
      assert %DispatchRun{state: :waiting} = Repo.reload!(second)
      assert %DispatchRun{state: :waiting} = Repo.reload!(third)
      refute held?(ctx, second)

      # The next claim gives the oldest held run the build; the other waits on it.
      %{run: retry, registered: registered, run_code: code} = dispatched!(ctx.place.key)
      assert retry.id == second.id
      assert DispatchRun.builds?(retry)
      assert %DispatchRun{state: :handed_over, environment_ref: "env-1"} = retry
      assert held?(ctx, third)

      retried = %{build | dispatch_run: retry, run: registered, run_code: code}
      _run = attach!(ctx, retried)
      exit!(ctx, retried, %{"state" => "failed", "reason" => "session_lost"})

      assert %Record{failure_cause: :lost, lost_ref: nil} = record!(ctx, build)

      assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(third)
      assert prebuilds() == 0
    end
  end

  describe "an image a week old" do
    # A build of a fresh collection recorded `days` days ago, by a run that then ended.
    defp aged!(ctx, days) do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      report!(ctx, build)
      exit!(ctx, build, %{"state" => "succeeded", "exit_code" => 0})
      at = DateTime.add(DateTime.utc_now(), -days, :day)

      {1, _rows} =
        Repo.update_all(from(r in Record, where: r.id == ^record!(ctx, build).id),
          set: [built_at: at, built_queued_at: at]
        )

      build
    end

    defp next_run!(ctx, build), do: queued(target_work_item!(ctx.scope, build.collection))

    # The build that the next claim gives: it must take `queued` and give it the build.
    defp taken_build!(ctx, %DispatchRun{id: id}, build) do
      %{run: run, registered: registered, run_code: code} = dispatched!(ctx.place.key)
      assert {run.id, DispatchRun.builds?(run)} == {id, true}
      assert registered.configured_image == nil
      %{build | dispatch_run: run, run: registered, run_code: code}
    end

    # The next claim must take the run of the queue `id` and give it the image of `build`,
    # with no build.
    defp assert_takes_image(ctx, id, build) do
      assert {:ok, %{run: %DispatchRun{id: ^id}, registered: registered}} = claim!(ctx)
      refute DispatchRun.builds?(Repo.get!(DispatchRun, id))

      assert Repo.get!(Run, registered.id).configured_image ==
               destination_image(build.run, @digest)
    end

    defp fail!(ctx, build, reason \\ "build_commands_failed", state \\ "failed") do
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => state, "reason" => reason, "exit_code" => 1})
    end

    defp runs_of(%DispatchRun{work_item_id: id}),
      do:
        Repo.all(from r in DispatchRun, where: r.work_item_id == ^id, order_by: [asc: r.attempt])

    test "is built again by the next run, while the others take the old one at once", ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      second = next_run!(ctx, old)
      third = next_run!(ctx, old)

      again = taken_build!(ctx, first, old)
      refute held?(ctx, second)
      assert Waiting.reason(Repo.reload!(second)) |> elem(0) != :image
      assert_takes_image(ctx, second.id, old)

      _run = attach!(ctx, again)
      new = String.duplicate("5e2d", 16)

      deliver!(ctx, again, 5, "run.built", %{
        "image" => destination_image(again.run, new),
        "size" => 734_003_200,
        "commit" => String.duplicate("4e1c9b0a", 5),
        "environment_ref" => "env-1"
      })

      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == third.id
      refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == destination_image(again.run, new)
    end

    test "is not built again before it is 7 days old", ctx do
      old = aged!(ctx, 6)
      assert_takes_image(ctx, next_run!(ctx, old).id, old)
    end

    test "a claim with no prebuild image gives the old one", ctx do
      old = aged!(ctx, 8)
      queued = next_run!(ctx, old)
      :ok = walks_resolved!()

      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} =
               Dispatches.claim(ctx.place.key, Dispatches.now(), "", nil, nil)

      assert id == queued.id
      refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == destination_image(old.run, @digest)
    end

    for {name, state, reason, cause} <- [
          {"failed", "failed", "build_commands_failed", :failed},
          {"lost", "lost", "session_lost", :lost},
          {"timed-out", "cancelled", "timeout", :timed_out}
        ] do
      test "a #{name} build queues its run again once, which takes the old image; no new build within a day, one after it",
           ctx do
        old = aged!(ctx, 8)
        first = next_run!(ctx, old)
        waiting = next_run!(ctx, old)
        fail!(ctx, taken_build!(ctx, first, old), unquote(reason), unquote(state))

        # No attempt is lost, and the image and the failure are both on the record.
        assert [
                 %DispatchRun{attempt: 1, of: of, state: :ended},
                 %DispatchRun{attempt: 2, state: :waiting, image_requeue: true} = requeued
               ] = runs_of(first)

        assert requeued.of == of + 1
        assert Dispatches.take_in_run?(%{requeued | explore: true})

        assert %Record{failure_cause: unquote(cause), lost_ref: nil, image: image} =
                 record!(ctx, old)

        assert image == destination_image(old.run, @digest)
        assert %DispatchRun{state: :waiting} = Repo.reload!(waiting)

        assert %{arches: [%{serves: :image, failure: unquote(cause), running: false} | _]} =
                 Environments.section(ctx.scope, Repo.get!(Apiary.Runs.Target, first.target_id))

        assert_takes_image(ctx, waiting.id, old)
        assert_takes_image(ctx, requeued.id, old)

        # A day later.
        {1, _rows} =
          Repo.update_all(from(r in Record, where: r.id == ^record!(ctx, old).id),
            set: [failed_at: DateTime.add(DateTime.utc_now(), -25, :hour)]
          )

        _build = taken_build!(ctx, next_run!(ctx, old), old)
      end
    end

    test "a build that ends with no failure of a build waits for no day", ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      build = taken_build!(ctx, first, old)
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "cancelled", "reason" => "stopped"})

      assert [%DispatchRun{state: :ended}] = runs_of(first)
      assert %Record{failed_at: nil} = record!(ctx, old)
      _build = taken_build!(ctx, next_run!(ctx, old), old)
    end

    test "a first build past its limit records no failure and queues no run", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      fail!(ctx, build, "timeout", "cancelled")

      assert [%DispatchRun{state: :ended}] = runs_of(build.dispatch_run)
      assert %Record{failed_at: nil, image: nil} = record!(ctx, build)
    end

    test "the run queued again keeps the change request a member named, and its comments", ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      build = taken_build!(ctx, first, old)
      {change_request, comment} = Apiary.DeliveryFixtures.named_comment_fixture(first)
      fail!(ctx, build)

      assert [_first, %DispatchRun{} = requeued] = runs_of(first)
      assert requeued.named_change_request_id == change_request.id
      assert Repo.reload!(comment).acted_dispatch_run_id == requeued.id
    end

    test "a failed build of a run a member cancelled queues no run", ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      build = taken_build!(ctx, first, old)

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^build.run.id),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

      fail!(ctx, build)
      assert [%DispatchRun{state: :ended}] = runs_of(first)
    end

    test "a failed build whose image the registry lost meanwhile fails as one with no image",
         ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      build = taken_build!(ctx, first, old)

      {:ok, :ok} =
        Repo.transact(fn ->
          {:ok, Environments.forget_image([record!(ctx, old)], [], DateTime.utc_now())}
        end)

      held = next_run!(ctx, old)
      assert held?(ctx, held)
      fail!(ctx, build)

      assert [%DispatchRun{state: :ended}] = runs_of(first)
      assert %DispatchRun{end_cause: :build_failed} = Repo.reload!(held)
    end

    test "a run queued again for its image, or one that continues another, takes the old one",
         ctx do
      old = aged!(ctx, 8)

      for change <- [
            [image_requeue: true, attempt: 2, of: 4],
            [continues_id: old.dispatch_run.id]
          ] do
        queued = next_run!(ctx, old)

        {1, _rows} =
          Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id), set: change)

        assert_takes_image(ctx, queued.id, old)
      end
    end

    @tag needs: [:factory, :registry, :workflow_model]
    test "a failed build is no failure of the stage: its work item waits for the next run", ctx do
      old = aged!(ctx, 8)
      first = next_run!(ctx, old)
      fail!(ctx, taken_build!(ctx, first, old))

      refute Repo.get_by(Apiary.Stages.Escalation, work_item_id: first.work_item_id)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, first.work_item_id))
      assert work_item.stage_state == :running

      explore = Apiary.WorkItems.ExploreView.explore(work_item, Dispatches.now())
      assert {explore.status, explore.run.attempt, explore.run.build} == {:queued, 2, nil}

      # The run queued again reads as the process's: its image was not missing.
      assert {:ok, %{run: %DispatchRun{}, registered: registered}} = claim!(ctx)
      run = Repo.get!(Run, registered.id)
      assert %{started_by: :process} = Apiary.Runs.ListFacts.of(ctx.scope, [run])[run.id]
    end
  end

  describe "an image a week old, built beside a run of another process" do
    @describetag needs: [:factory, :registry, :workflow_model]

    for state <- [:waiting, :ended] do
      test "a failed build queues its run again while that run is #{state}", ctx do
        old = aged!(ctx, 8)
        first = next_run!(ctx, old)
        build = taken_build!(ctx, first, old)
        conflict = Apiary.StagesFixtures.conflict_run_fixture(first, unquote(state))
        fail!(ctx, build)

        assert [%DispatchRun{state: :ended}, %DispatchRun{id: id}, requeued] = runs_of(first)
        assert id == conflict.id
        assert %DispatchRun{state: :waiting, image_requeue: true, list_entry_id: nil} = requeued

        refute Repo.get_by(Apiary.Stages.Escalation, work_item_id: first.work_item_id)

        # The run queued again reads as the process's: its image was not missing.
        forget_queued!(requeued.id)
        run = run_fixture(ctx.scope)

        {1, _rows} =
          Repo.update_all(from(r in Run, where: r.id == ^run.id),
            set: [dispatch_run_id: requeued.id]
          )

        assert %{started_by: :process} = Apiary.Runs.ListFacts.of(ctx.scope, [run])[run.id]
      end
    end
  end

  describe "why a failed build stopped the runs" do
    # Why the run of the queue `queued` stopped, after "The run stopped:", and its fix
    # (`Apiary.Stages.StopCause.parts/2`), read again from the database.
    defp stopped(%DispatchRun{} = queued) do
      queued = Repo.reload!(queued)

      Apiary.Stages.StopCause.parts(
        queued,
        Apiary.Stages.at_row(Repo.get!(WorkItem, queued.work_item_id))
      )
    end

    defp fails!(ctx, build, reason) do
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => reason, "exit_code" => 1})
    end

    test "a failed build: the run that built and the held run name the build's run, with no fix",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      fails!(ctx, build, "prebuild_failed")

      line =
        "The stage did not start, because the environment for #{build.collection.target_path} could not be built. " <>
          "Its development container configuration, for example .devcontainer/devcontainer.json, may need a change; " <>
          "run ##{build.run.number}'s log shows why."

      assert stopped(held) == {line, nil}
      assert stopped(build.dispatch_run) == {line, nil}
    end

    test "an image too large: the repository makes it smaller, or asks support", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      fails!(ctx, build, "prebuilt_image_too_large")

      line =
        "The stage did not start, because the environment image of #{build.collection.target_path} is larger than Qory accepts. " <>
          "Make it smaller, for example with a smaller base image in .devcontainer/devcontainer.json, " <>
          "or ask support to accept a larger image."

      assert stopped(held) == {line, nil}
      assert stopped(build.dispatch_run) == {line, nil}
    end

    test "a missing image to build from is Qory's: nothing in the repository changes", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      fails!(ctx, build, "environment_image_missing")
      path = build.collection.target_path

      line =
        "The stage did not start, because Qory could not prepare the environment for repository #{path}. " <>
          "Nothing in #{path} needs to change."

      assert stopped(held) == {line, nil}
      assert stopped(build.dispatch_run) == {line, nil}
    end

    # The line of each code that says on whose side the cause is, for the shop at `path`
    # and the run that built, number `number`, after "The stage did not start, because".
    defp side_line("build_config_missing", path, _number),
      do:
        "#{path} has no development container configuration. " <>
          "Add one on its default branch, for example .devcontainer/devcontainer.json."

    defp side_line("build_config_refused", path, number),
      do:
        "the development container configuration of #{path} asks for something Qory does not build, " <>
          "for example dockerComposeFile. Change it; " <>
          "run ##{number}'s log shows what was refused."

    defp side_line("build_commands_failed", path, number),
      do:
        "a build command in the development container configuration of #{path} failed. " <>
          "Fix it; run ##{number}'s log shows which command and why."

    defp side_line("build_platform_failed", path, _number),
      do:
        "Qory could not prepare the environment for repository #{path}. " <>
          "Nothing in #{path} needs to change."

    for reason <-
          ~w(build_config_missing build_config_refused build_commands_failed build_platform_failed) do
      test "#{reason}: the run that built and the held run get its line, with no fix", ctx do
        reason = unquote(reason)
        build = build_handed_over!(ctx.scope, ctx.place.key)
        held = queued(target_work_item!(ctx.scope, build.collection))
        fails!(ctx, build, reason)

        assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(held)

        line =
          "The stage did not start, because " <>
            side_line(reason, build.collection.target_path, build.run.number)

        assert stopped(held) == {line, nil}
        assert stopped(build.dispatch_run) == {line, nil}
        refute line =~ "could not be built"
      end
    end

    test "a build past its time is Qory's", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      run = attach!(ctx, build)

      # Heard 100 s before its backstop, and nothing after it: the run ran out of time.
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^run.id),
          set: [last_heartbeat_at: DateTime.add(run.backstop_at, -100, :second)]
        )

      Liveness.check(DateTime.add(run.backstop_at, 1, :microsecond))
      assert %Record{failure_cause: :timed_out} = record!(ctx, build)
      path = build.collection.target_path

      assert stopped(held) ==
               {"The stage did not start, because Qory could not prepare the environment for repository #{path}. " <>
                  "Nothing in #{path} needs to change.", nil}
    end

    test "a second loss is Qory's, and the lost run reads as any run whose machine stopped responding",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      third = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => "session_lost"})

      %{run: retry, registered: registered, run_code: code} = dispatched!(ctx.place.key)
      assert retry.id == second.id
      retried = %{build | dispatch_run: retry, run: registered, run_code: code}
      _run = attach!(ctx, retried)
      exit!(ctx, retried, %{"state" => "failed", "reason" => "session_lost"})

      path = build.collection.target_path

      assert stopped(third) ==
               {"The stage did not start, because Qory could not prepare the environment for repository #{path}. " <>
                  "Nothing in #{path} needs to change.", nil}

      assert stopped(retry) ==
               {:whole,
                "The stage stopped: it was lost, because its machine stopped responding. " <>
                  "Nothing in #{path} needs to change."}
    end

    test "each held run names the build that ended it, not a later one", ctx do
      first = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, first.collection))
      fails!(ctx, first, "prebuild_failed")

      # The target's next run is given the build again, and fails for another reason.
      _queued = target_work_item!(ctx.scope, first.collection)
      %{run: again, registered: registered, run_code: code} = dispatched!(ctx.place.key)
      assert DispatchRun.builds?(again)
      later = queued(target_work_item!(ctx.scope, first.collection))

      fails!(
        ctx,
        %{first | dispatch_run: again, run: registered, run_code: code},
        "prebuilt_image_too_large"
      )

      assert Apiary.Stages.StopCause.build_run(Repo.reload!(held), first.work_item).public_id ==
               first.run.public_id

      assert {"The stage did not start, because the environment for " <> _rest, nil} =
               stopped(held)

      assert elem(stopped(held), 0) =~ "run ##{first.run.number}'s log shows why."

      assert {"The stage did not start, because the environment image of " <> _rest, nil} =
               stopped(later)
    end
  end

  describe "why a failed build stopped the runs, as stored and on Explore's tab" do
    # The point the work item of the run of the queue `queued` stores for its escalation,
    # written when the run ended.
    defp stored_points(%DispatchRun{work_item_id: id}) do
      assert %Apiary.Stages.Escalation{cause: :run_stopped, points: points} =
               Repo.get_by!(Apiary.Stages.Escalation, work_item_id: id)

      points
    end

    # Why a build stopped the run of the queue `queued`, as Explore's tab of its work item
    # has it (`Apiary.WorkItems.ExploreView`).
    defp explore_build(%DispatchRun{work_item_id: id}),
      do:
        Apiary.WorkItems.ExploreView.explore(
          Apiary.Stages.at_row(Repo.get!(WorkItem, id)),
          Dispatches.now()
        ).run.build

    @tag needs: [:factory, :registry, :workflow_model]
    test "a failed build: the held run and the run that built store the line", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      point = [
        %{
          "text" =>
            "The stage did not start, because the environment for #{build.collection.target_path} could not be built. " <>
              "Its development container configuration, for example .devcontainer/devcontainer.json, may need a change; " <>
              "run ##{build.run.number}'s log shows why.",
          "action" => "run_again"
        }
      ]

      assert stored_points(held) == point
      assert stored_points(build.dispatch_run) == point
    end

    @tag needs: [:factory, :registry, :workflow_model]
    test "an image too large: the held run and the run that built store the line", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(ctx, build, %{
        "state" => "failed",
        "reason" => "prebuilt_image_too_large",
        "exit_code" => 1
      })

      point = [
        %{
          "text" =>
            "The stage did not start, because the environment image of #{build.collection.target_path} is larger than Qory accepts. " <>
              "Make it smaller, for example with a smaller base image in .devcontainer/devcontainer.json, " <>
              "or ask support to accept a larger image.",
          "action" => "run_again"
        }
      ]

      assert stored_points(held) == point
      assert stored_points(build.dispatch_run) == point
    end

    for reason <-
          ~w(build_config_missing build_config_refused build_commands_failed build_platform_failed) do
      @tag needs: [:factory, :registry, :workflow_model]
      test "#{reason}: the held run and the run that built store its line", ctx do
        reason = unquote(reason)
        build = build_handed_over!(ctx.scope, ctx.place.key)
        held = queued(target_work_item!(ctx.scope, build.collection))
        _run = attach!(ctx, build)
        exit!(ctx, build, %{"state" => "failed", "reason" => reason, "exit_code" => 1})

        point = [
          %{
            "text" =>
              "The stage did not start, because " <>
                side_line(reason, build.collection.target_path, build.run.number),
            "action" => "run_again"
          }
        ]

        assert stored_points(held) == point
        assert stored_points(build.dispatch_run) == point
      end
    end

    for reason <- ~w(build_config_missing build_config_refused build_commands_failed
                     build_platform_failed prebuild_failed prebuilt_image_too_large
                     environment_image_missing) do
      test "Explore's tab of the run that built and of the held run, after #{reason}", ctx do
        reason = unquote(reason)
        build = build_handed_over!(ctx.scope, ctx.place.key)
        held = queued(target_work_item!(ctx.scope, build.collection))
        _run = attach!(ctx, build)
        exit!(ctx, build, %{"state" => "failed", "reason" => reason, "exit_code" => 1})

        expected = %{
          number: build.run.number,
          exit_state: "failed",
          exit_reason: reason,
          workspace_id: ctx.scope.workspace.id,
          target: build.collection.target_path
        }

        assert explore_build(build.dispatch_run) == expected
        assert Map.delete(explore_build(held), :public_id) == expected
      end
    end

    test "Explore's tab of a run that built and lost its session has no build line", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => "session_lost"})

      assert explore_build(build.dispatch_run) == nil
    end
  end

  describe "a build over" do
    test "at the first session's start with no report: the held runs are let go, and the run's end records no failure",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      second = queued(target_work_item!(ctx.scope, build.collection))
      assert held?(ctx, second)
      assert [%{running: true}] = Environments.section(ctx.scope, target_of(ctx, build)).arches

      session!(ctx, build, 4)
      assert %DateTime{} = build_over_at(build)
      assert %Record{image: nil} = record!(ctx, build)
      refute held?(ctx, second)
      refute match?({:image, _path, _build}, Waiting.reason(Repo.reload!(second)))
      assert [%{running: false}] = Environments.section(ctx.scope, target_of(ctx, build)).arches

      # The next claim gives the build of the same ref, on the same pool, to the held run,
      # while the run whose build is over goes on.
      %{run: retry, registered: registered, run_code: code} = dispatched!(ctx.place.key)
      assert retry.id == second.id
      assert %DispatchRun{state: :handed_over, environment_ref: "env-1"} = retry
      assert %DispatchRun{state: :handed_over} = Repo.reload!(build.dispatch_run)

      # A third run waits on the second build, and the first run's end, even with a reason
      # of a build, records no failure and ends no run.
      third = queued(target_work_item!(ctx.scope, build.collection))
      assert held?(ctx, third)
      exit!(ctx, build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})
      assert %Record{failure_cause: nil, lost_ref: nil} = record!(ctx, build)
      assert %DispatchRun{state: :waiting} = Repo.reload!(third)
      assert held?(ctx, third)

      # The second build's failure ends it.
      retried = %{build | dispatch_run: retry, run: registered, run_code: code}
      _run = attach!(ctx, retried)
      exit!(ctx, retried, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})
      assert %Record{failure_cause: :failed} = record!(ctx, build)
      assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(third)
    end

    test "at the same stored event as the run's push, and once", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      run = attach!(ctx, build)
      target = Map.keys(RunAccess.rights(run, :registry))

      assert build_over_at(build) == nil
      assert Enum.any?(Map.values(RunAccess.rights(run, :registry_build)), &("push" in &1))

      session!(ctx, build, 4)
      over = build_over_at(build)
      assert %DateTime{} = over
      assert Map.keys(RunAccess.rights(run, :registry_build)) == target
      assert Enum.all?(Map.values(RunAccess.rights(run, :registry_build)), &(&1 == ["pull"]))

      # A later report, or a second start, changes nothing.
      report!(ctx, build)
      session!(ctx, build, 6)
      assert build_over_at(build) == over
    end
  end

  describe "the environment image's place" do
    # A fresh workspace of the organisation of `ctx`, with a scope in it and what a claim
    # needs (`handover_place_fixture/1`).
    defp other_workspace!(ctx) do
      workspace = workspace_fixture(ctx.scope.organisation)
      scope = workspace_scope(ctx.scope.user, workspace)
      %{scope: scope, place: handover_place_fixture(scope)}
    end

    # The environment place in the documents the claim sent the run of `build`.
    defp environment_place(build), do: sent(build.run, "build")["environment_destination"]

    @tag needs: [:factory, :registry, :secrets]
    test "is one for the workspace, the ref and the architecture, whatever the egress hosts or model keys",
         ctx do
      keyed = other_workspace!(ctx)

      # A run of the workspace before it has a model key or an allowed egress host.
      plain_build = build_handed_over!(keyed.scope, keyed.place.key)
      refute Repo.exists?(from k in Apiary.Runs.ModelKey, where: k.run_id == ^plain_build.run.id)

      {:ok, provider} =
        Apiary.Connections.create_provider(
          keyed.scope,
          %{
            provider: "anthropic",
            keys: [%{value_id: "main", value: Apiary.SealedRunsFixtures.model_key()}]
          },
          :organisation
        )

      {:ok, _choice} =
        Apiary.ModelChoices.put_choice(keyed.scope, :workspace, %{
          provider: provider.public_id,
          tiers: Apiary.ModelChoicesFixtures.every_tier(provider)
        })

      {:ok, _rule} = Apiary.Policy.allow(keyed.scope, nil, %{host: "git.example"})
      keyed_build = build_handed_over!(keyed.scope, keyed.place.key)

      assert Repo.exists?(from k in Apiary.Runs.ModelKey, where: k.run_id == ^keyed_build.run.id)

      assert keyed_build.dispatch_run.environment_ref == plain_build.dispatch_run.environment_ref
      place = environment_place(keyed_build)
      assert place =~ ~r|/environments/[0-9a-f]{16}\z|
      assert environment_place(plain_build) == place

      # Another workspace of the organisation has another place for the same ref.
      other = other_workspace!(ctx)
      other_build = build_handed_over!(other.scope, other.place.key)
      assert other_build.dispatch_run.environment_ref == keyed_build.dispatch_run.environment_ref
      assert environment_place(other_build) =~ ~r|/environments/[0-9a-f]{16}\z|
      refute environment_place(other_build) == place

      # The same ref on an arm64 machine type, taken by a pool whose machines are arm64,
      # has another place.
      collection = Apiary.NodesFixtures.collection_fixture(keyed.scope)
      arm_queued = on_arm!(target_work_item!(keyed.scope, collection))
      arm = taken!(pool_key!(keyed), [@arm], collection)
      assert arm.dispatch_run.id == arm_queued.id
      assert DispatchRun.builds?(arm.dispatch_run)
      assert arm.dispatch_run.environment_ref == keyed_build.dispatch_run.environment_ref
      assert environment_place(arm) =~ ~r|/environments/[0-9a-f]{16}\z|
      refute environment_place(arm) == place
    end

    test "of a run queued without a machine spec is the default machine type's architecture's",
         ctx do
      with_spec = build_handed_over!(ctx.scope, ctx.place.key)
      %{"arch" => arch} = with_spec.dispatch_run.machine_spec
      assert arch == Apiary.MachineTypes.default_type().arch

      # A run of another collection of the workspace with the same ref, queued before
      # machine types.
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _bare = bare!(ctx, collection)

      %{run: queued, registered: run} = dispatched!(ctx.place.key)
      assert DispatchRun.builds?(queued)
      assert queued.machine_spec == nil
      assert queued.environment_ref == with_spec.dispatch_run.environment_ref
      assert environment_place(%{run: run}) == environment_place(with_spec)
    end
  end

  # The target the run that builds runs in.
  defp target_of(_ctx, build),
    do: Repo.get!(Apiary.Runs.Target, Repo.reload!(build.dispatch_run).target_id)

  describe "per architecture" do
    # The key of a fresh node pool of the workspace of `ctx`, which claims through its
    # default gateway.
    defp pool_key!(ctx) do
      pool = Apiary.NodesFixtures.pool_fixture(ctx.scope)
      %{access_key: key} = Apiary.AccessKeysFixtures.enrolled_key_fixture(ctx.scope, pool)
      key
    end

    # A claim of the pool of `key` with `offers`, once the walks resolved. The pool keeps
    # the offers of its latest claim, so each claim of an arm64 pool sends them.
    defp claim_with(key, offers) do
      :ok = walks_resolved!()

      Dispatches.claim(
        key,
        Dispatches.now(),
        "",
        offers,
        Apiary.DispatchedRunsFixtures.prebuild_image()
      )
    end

    # The run the claim of `key` with `offers` took, its machine started, as a build of
    # `collection`, in the shape `build_handed_over!/3` returns.
    defp taken!(key, offers, collection) do
      {:ok, %{dispatch: dispatch, registered: registered, run_code: code}} =
        claim_with(key, offers)

      :ok = Dispatches.dispatched(key, dispatch.public_id, %{external: nil})

      %{
        collection: collection,
        dispatch_run: Repo.get!(DispatchRun, dispatch.dispatch_run_id),
        run: Repo.get!(Run, registered.id),
        run_code: code
      }
    end

    # The run of `work_item` moved to an arm64 machine type, as a queue on that type
    # writes it.
    defp on_arm!(work_item) do
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
          set: [machine_type: "arm", machine_spec: @arm, machine_type_was_default: false]
        )

      queued(work_item)
    end

    # A fresh work item of the target of `collection`, its run queued with no machine
    # spec, as a run queued before machine types.
    defp bare!(ctx, collection) do
      work_item = target_work_item!(ctx.scope, collection)

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
          set: [machine_spec: nil]
        )

      work_item
    end

    # The architectures of the records of `collection`, sorted.
    defp arches(collection),
      do:
        Repo.all(
          from r in Record,
            where: r.source_collection_id == ^collection.id,
            order_by: r.arch,
            select: r.arch
        )

    test "two pools of one architecture build once: the second pool's claim holds its run, then gives it the image",
         ctx do
      assert default_arch() == "amd64"
      b = pool_key!(ctx)
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      first = target_work_item!(ctx.scope, collection)
      second = queued(target_work_item!(ctx.scope, collection))

      build = taken!(ctx.place.key, nil, collection)
      assert build.dispatch_run.work_item_id == first.id
      assert %DispatchRun{environment_arch: "amd64"} = build.dispatch_run
      assert DispatchRun.builds?(build.dispatch_run)

      assert claim_with(b, nil) == {:ok, :none}
      assert %DispatchRun{state: :waiting, environment_ref: nil} = Repo.reload!(second)
      assert held?(ctx, second)

      number = build.run.number
      public_id = build.run.public_id
      path = collection.target_path

      assert {:image, ^path, {:running, %{number: ^number, public_id: ^public_id}}} =
               Waiting.reason(Repo.reload!(second))

      _run = attach!(ctx, build)
      report!(ctx, build)
      image = destination_image(build.run, @digest)
      assert arches(collection) == ["amd64"]
      assert %Record{image: ^image} = Environments.fetch(collection.id, "amd64")

      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim_with(b, nil)
      assert id == second.id
      refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == image
    end

    test "a pool of the other architecture builds a second image", ctx do
      c = pool_key!(ctx)
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _first = target_work_item!(ctx.scope, collection)
      amd = taken!(ctx.place.key, nil, collection)
      _run = attach!(ctx, amd)
      report!(ctx, amd)
      assert arches(collection) == ["amd64"]

      arm_queued = on_arm!(target_work_item!(ctx.scope, collection))

      # A pool without offers takes runs of the default type alone.
      assert claim_with(ctx.place.key, nil) == {:ok, :none}

      arm = taken!(c, [@arm], collection)
      assert arm.dispatch_run.id == arm_queued.id
      assert %DispatchRun{environment_arch: "arm64"} = arm.dispatch_run
      assert DispatchRun.builds?(arm.dispatch_run)
      assert arm.run.configured_image == nil
      assert environment_place(arm) =~ ~r|/environments/[0-9a-f]{16}\z|
      refute environment_place(arm) == environment_place(amd)

      _run = attach!(ctx, arm)
      report!(ctx, arm)
      assert arches(collection) == ["amd64", "arm64"]

      assert %Record{image: amd_image} = Environments.fetch(collection.id, "amd64")
      assert %Record{image: arm_image} = Environments.fetch(collection.id, "arm64")
      assert amd_image == destination_image(amd.run, @digest)
      assert arm_image == destination_image(arm.run, @digest)
    end

    test "a failed build ends only the held runs of its architecture", ctx do
      c = pool_key!(ctx)
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _amd_builder = target_work_item!(ctx.scope, collection)
      amd_held = queued(target_work_item!(ctx.scope, collection))
      _arm_builder = on_arm!(target_work_item!(ctx.scope, collection))
      arm_held = on_arm!(target_work_item!(ctx.scope, collection))

      amd = taken!(ctx.place.key, nil, collection)
      arm = taken!(c, [@arm], collection)

      assert {amd.dispatch_run.environment_arch, arm.dispatch_run.environment_arch} ==
               {"amd64", "arm64"}

      assert held?(ctx, amd_held)
      assert held?(ctx, arm_held)

      _run = attach!(ctx, amd)
      exit!(ctx, amd, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed} = Environments.fetch(collection.id, "amd64")
      assert %Record{failure_cause: nil} = Environments.fetch(collection.id, "arm64")

      assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(amd_held)
      assert %DispatchRun{state: :waiting} = Repo.reload!(arm_held)
      assert held?(ctx, arm_held)
    end

    test "the architecture stays the claim's after the default machine type changes: the record and the environment image's place",
         ctx do
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _bare = bare!(ctx, collection)
      build = taken!(ctx.place.key, nil, collection)
      assert %DispatchRun{machine_spec: nil, environment_arch: "amd64"} = build.dispatch_run

      make_default!(machine_type_fixture(arch: "arm64"))
      assert default_arch() == "arm64"

      instance = Apiary.InstanceConfig.registry_instance()
      organisation_id = ctx.scope.organisation.id
      key = Names.environment_key(organisation_id, ctx.scope.workspace.id, "env-1", "amd64")

      assert environment_place(build) ==
               "#{Apiary.Registry.service()}/#{Names.environment_name(instance, organisation_id, key)}"

      _run = attach!(ctx, build)
      report!(ctx, build)
      assert arches(collection) == ["amd64"]

      assert %Record{image: image} = Environments.fetch(collection.id, "amd64")
      assert image == destination_image(build.run, @digest)
    end

    test "the architecture stays the claim's after the default machine type changes: the end",
         ctx do
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _bare = bare!(ctx, collection)
      held = queued(target_work_item!(ctx.scope, collection))
      build = taken!(ctx.place.key, nil, collection)
      assert %DispatchRun{machine_spec: nil, environment_arch: "amd64"} = build.dispatch_run

      # The held run keeps the amd64 spec it was queued with.
      make_default!(machine_type_fixture(arch: "arm64"))
      assert held?(ctx, held)

      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed} = Environments.fetch(collection.id, "amd64")
      assert Environments.fetch(collection.id, "arm64") == nil
      assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(held)
    end

    test "with no default machine type, a run with no spec builds for no architecture, which is one value",
         ctx do
      {1, _rows} =
        Repo.update_all(from(t in MachineType, where: t.is_default), set: [is_default: false])

      assert default_arch() == nil
      collection = Apiary.NodesFixtures.collection_fixture(ctx.scope)
      _first = target_work_item!(ctx.scope, collection)
      second = queued(target_work_item!(ctx.scope, collection))

      build = taken!(ctx.place.key, nil, collection)
      assert %DispatchRun{machine_spec: nil, environment_arch: nil} = build.dispatch_run
      assert DispatchRun.builds?(build.dispatch_run)
      assert arches(collection) == [nil]

      # A second claim while the build is live holds the target's next run.
      assert held?(ctx, second)
      assert claim_with(ctx.place.key, nil) == {:ok, :none}
      assert %DispatchRun{state: :waiting} = Repo.reload!(second)

      # The build is over at its session's start: the next claim gives the held run the
      # build again, of the same record.
      _run = attach!(ctx, build)
      session!(ctx, build, 4)
      again = taken!(ctx.place.key, nil, collection)
      assert again.dispatch_run.id == second.id
      assert %DispatchRun{environment_arch: nil} = again.dispatch_run
      assert DispatchRun.builds?(again.dispatch_run)

      _run = attach!(ctx, again)
      report!(ctx, again)
      assert arches(collection) == [nil]
      assert %Record{image: image} = Environments.fetch(collection.id, nil)
      assert image == destination_image(again.run, @digest)
    end
  end
end

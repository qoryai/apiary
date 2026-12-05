defmodule Apiary.Dispatches.BuildInRunTest do
  # A run builds its target's environment image itself (`Apiary.Environments`): the first
  # waiting run a claim of a pool takes while no image serves its target is given the
  # build, with the `build` member and both registry credentials; the target's other runs
  # wait on it; its report records the image, which the next claim gives them; its
  # failure ends them `build_failed`; a first loss lets the next claim give the build to
  # one of them; a Rebuild marks the image stale, so the next run builds again. No run of
  # the step `prebuild` is queued.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures, only: [attach_body: 1, instance_id: 0]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Registry.RunAccess
  alias Apiary.Runs.{Attach, Projector, Run, Waiting}

  # A build pushes to the registry, and a run is given only an image there.
  @moduletag needs: [:factory, :registry]

  @vendored Path.expand("../../fixtures/contract", __DIR__)
  @base "https://qory.dev/contracts/"
  @digest String.duplicate("7a1c", 16)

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

  defp record!(ctx, build),
    do:
      Repo.get_by!(Record, pool_id: ctx.place.pool.id, source_collection_id: build.collection.id)

  defp prebuilds,
    do: Repo.aggregate(from(r in DispatchRun, where: r.step == ^DispatchRun.prebuild()), :count)

  # Whether the run of the queue `queued` is held on a build for the pool of `ctx`.
  defp held?(ctx, %DispatchRun{id: id}) do
    Repo.exists?(
      from r in DispatchRun,
        as: :run,
        where: r.id == ^id,
        where: exists(Environments.held(ctx.place.pool.id))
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

  defp report!(build) do
    event_fixture(build.run, 5, "run.built", %{
      "image" => destination_image(build.run, @digest),
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    })

    assert {:ok, %Run{}} = Projector.project(build.run)
  end

  defp exit!(build, data) do
    event_fixture(build.run, 9, "run.exited", data)
    assert {:ok, %Run{exited_at: %DateTime{}}} = Projector.project(build.run)
  end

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
      assert %Record{image: nil, stale_at: nil} = record!(ctx, build)

      # The build member, with must_understand naming it, as the run contract has them.
      assert %{
               "environment_ref" => "env-1",
               "image_destination" => image_destination,
               "environment_destination" => _environment_destination
             } = sent(build.run, "build")

      assert is_binary(image_destination)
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

      report!(build)
      image = destination_image(build.run, @digest)
      assert %Record{image: ^image, built_ref: "env-1", stale_at: nil} = record!(ctx, build)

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

  describe "a build that fails" do
    test "a failed exit with a build reason ends the held runs build_failed", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      assert %Record{failure_cause: :failed, lost_ref: nil} = record!(ctx, build)

      assert %DispatchRun{state: :ended, end_cause: :build_failed, result_outcome: :error} =
               Repo.reload!(second)
    end

    test "a failed exit for another reason leaves the build as it was, and the next claim gives it again",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      second = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)

      exit!(build, %{"state" => "failed", "exit_code" => 1})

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

      exit!(build, %{"state" => "failed", "reason" => "session_lost"})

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
      exit!(retried, %{"state" => "failed", "reason" => "session_lost"})

      assert %Record{failure_cause: :lost, lost_ref: nil} = record!(ctx, build)

      assert %DispatchRun{state: :ended, end_cause: :build_failed} = Repo.reload!(third)
      assert prebuilds() == 0
    end
  end

  describe "a Rebuild" do
    test "marks the image stale, so the next run builds again", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      report!(build)
      assert %Record{stale_at: nil, image: image} = record!(ctx, build)

      target =
        Apiary.NodesFixtures.address_target!(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          build.collection.target_system,
          build.collection.target_path
        )

      assert {:ok, 1} = Environments.rebuild(ctx.scope, target)
      assert %Record{stale_at: %DateTime{}, image: ^image} = record!(ctx, build)

      # A second Rebuild marks nothing more.
      assert {:ok, 0} = Environments.rebuild(ctx.scope, target)

      # The building run ended: the next run of the target is given the build again, with
      # no image.
      exit!(build, %{"state" => "succeeded", "exit_code" => 0})
      next = queued(target_work_item!(ctx.scope, build.collection))
      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == next.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == nil

      assert prebuilds() == 0
    end

    # The address target of the collection `build` builds.
    defp target_of(ctx, build),
      do:
        Apiary.NodesFixtures.address_target!(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          build.collection.target_system,
          build.collection.target_path
        )

    test "pressed while a run builds, with no image yet, keeps the image that run reports stale, so the run after it builds again",
         ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      held = queued(target_work_item!(ctx.scope, build.collection))
      assert %Record{image: nil, stale_at: nil} = record!(ctx, build)

      # The record with no image yet is marked, and its lost ref cleared.
      Repo.update_all(from(r in Record, where: r.source_collection_id == ^build.collection.id),
        set: [lost_ref: "env-1"]
      )

      assert {:ok, 1} = Environments.rebuild(ctx.scope, target_of(ctx, build))
      assert %Record{image: nil, stale_at: %DateTime{}, lost_ref: nil} = record!(ctx, build)

      # A second Rebuild while the same run builds marks nothing more.
      assert {:ok, 0} = Environments.rebuild(ctx.scope, target_of(ctx, build))

      # The image the run reports is stored stale, so it serves no run.
      report!(build)
      assert %Record{image: image, stale_at: %DateTime{}} = record!(ctx, build)
      assert image == destination_image(build.run, @digest)

      assert Environments.image_for(ctx.place.pool, %{
               system: build.collection.target_system,
               path: build.collection.target_path
             }) == nil

      # The held run waits for the building run, then is given the build again.
      assert held?(ctx, held)
      exit!(build, %{"state" => "succeeded", "exit_code" => 0})
      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == held.id
      assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
      assert Repo.get!(Run, registered.id).configured_image == nil
    end

    test "pressed before a run took its ref leaves the image that run reports serving", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)

      before = DateTime.add(build.dispatch_run.environment_ref_at, -60, :second)

      Repo.update_all(from(r in Record, where: r.source_collection_id == ^build.collection.id),
        set: [stale_at: before]
      )

      report!(build)
      assert %Record{stale_at: nil, image: image} = record!(ctx, build)

      assert Environments.image_for(ctx.place.pool, %{
               system: build.collection.target_system,
               path: build.collection.target_path
             }) == image
    end
  end
end

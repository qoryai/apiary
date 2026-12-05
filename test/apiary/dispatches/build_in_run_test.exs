defmodule Apiary.Dispatches.BuildInRunTest do
  # A run builds its target's environment image itself (`Apiary.Environments`): the first
  # waiting run a claim of a pool takes while no image serves its target is given the
  # build, with the `build` member and both registry credentials; the target's other runs
  # wait on it; its report records the image, which the next claim gives them; its
  # failure ends them `build_failed`; a first loss lets the next claim give the build to
  # one of them; a Rebuild marks the image stale, so the next run builds again. A run's
  # build is over at its first stored report or session start, and the runs held on it
  # are let go then, while it goes on. No run of the step `prebuild` is queued.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures, only: [attach_body: 1, instance_id: 0, wire_event: 4]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Registry.RunAccess
  alias Apiary.Runs.{Attach, Batch, Ingest, Liveness, Run, Waiting}
  alias Apiary.WorkItems.WorkItem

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

      report!(ctx, build)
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

  describe "why a failed build stopped the runs" do
    # Why the run of the queue `queued` stopped, after "The run stopped:", and its fix
    # (`Apiary.Stages.StopCause.parts/3`), read again from the database.
    defp stopped(%DispatchRun{} = queued) do
      queued = Repo.reload!(queued)
      Apiary.Stages.StopCause.parts(queued, Repo.get!(WorkItem, queued.work_item_id))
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
        "The run did not start, because the environment for #{build.collection.target_path} could not be built. " <>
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
        "The run did not start, because the environment image of #{build.collection.target_path} is larger than Qory accepts. " <>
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
        "The run did not start, because Qory could not prepare the environment for repository #{path}. " <>
          "Nothing in #{path} needs to change."

      assert stopped(held) == {line, nil}
      assert stopped(build.dispatch_run) == {line, nil}
    end

    # The line of each code that says on whose side the cause is, for the shop at `path`
    # and the run that built, number `number`, after "The run did not start, because".
    defp side_line("build_config_missing", path, _number),
      do:
        "#{path} has no development container configuration. " <>
          "Add one on its default branch, for example .devcontainer/devcontainer.json."

    defp side_line("build_config_refused", path, number),
      do:
        "the development container configuration of #{path} asks for something Qory does not build, " <>
          "for example dockerComposeFile. Change it to name an image or a Dockerfile; " <>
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
          "The run did not start, because " <>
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
               {"The run did not start, because Qory could not prepare the environment for repository #{path}. " <>
                  "Nothing in #{path} needs to change.", nil}
    end

    test "a second loss is Qory's, and the lost run keeps its line", ctx do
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
               {"The run did not start, because Qory could not prepare the environment for repository #{path}. " <>
                  "Nothing in #{path} needs to change.", nil}

      assert stopped(retry) == {"The run ended without a result.", nil}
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

      assert {"The run did not start, because the environment for " <> _rest, nil} = stopped(held)
      assert elem(stopped(held), 0) =~ "run ##{first.run.number}'s log shows why."

      assert {"The run did not start, because the environment image of " <> _rest, nil} =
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
        Apiary.WorkItems.ExploreView.explore(Repo.get!(WorkItem, id), Dispatches.now()).run.build

    @tag needs: [:factory, :registry, :workflow_model]
    test "a failed build: the held run and the run that built store the line", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      held = queued(target_work_item!(ctx.scope, build.collection))
      _run = attach!(ctx, build)
      exit!(ctx, build, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

      point = [
        %{
          "text" =>
            "The run stopped: it did not start, because the environment for #{build.collection.target_path} could not be built. " <>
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
            "The run stopped: it did not start, because the environment image of #{build.collection.target_path} is larger than Qory accepts. " <>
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
              "The run stopped: it did not start, because " <>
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
      assert [%{running: true}] = Environments.section(ctx.scope, target_of(ctx, build)).pools

      session!(ctx, build, 4)
      assert %DateTime{} = build_over_at(build)
      assert %Record{image: nil} = record!(ctx, build)
      refute held?(ctx, second)
      refute match?({:image, _path, _build}, Waiting.reason(Repo.reload!(second)))
      assert [%{running: false}] = Environments.section(ctx.scope, target_of(ctx, build)).pools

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

  describe "a Rebuild" do
    test "marks the image stale, so the next run builds again", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)
      report!(ctx, build)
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
      exit!(ctx, build, %{"state" => "succeeded", "exit_code" => 0})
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
      assert held?(ctx, held)

      # The image the run reports is stored stale, so it serves no run.
      report!(ctx, build)
      assert %Record{image: image, stale_at: %DateTime{}} = record!(ctx, build)
      assert image == destination_image(build.run, @digest)

      assert Environments.image_for(ctx.place.pool, %{
               system: build.collection.target_system,
               path: build.collection.target_path
             }) == nil

      # The run's build is over at its report: the held run is let go, and the next claim
      # gives it the build while the run that built goes on with its session.
      assert %DateTime{} = build_over_at(build)
      session!(ctx, build, 6)
      refute held?(ctx, held)
      assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
      assert id == held.id
      assert %DispatchRun{state: :handed_over} = Repo.reload!(build.dispatch_run)

      assert %DispatchRun{environment_ref: "env-1", build_over_at: nil} =
               second = Repo.get!(DispatchRun, id)

      assert DispatchRun.builds?(second)
      assert Repo.get!(Run, registered.id).configured_image == nil
    end

    test "pressed before a run took its ref leaves the image that run reports serving", ctx do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      _run = attach!(ctx, build)

      before = DateTime.add(build.dispatch_run.environment_ref_at, -60, :second)

      Repo.update_all(from(r in Record, where: r.source_collection_id == ^build.collection.id),
        set: [stale_at: before]
      )

      report!(ctx, build)
      assert %Record{stale_at: nil, image: image} = record!(ctx, build)

      assert Environments.image_for(ctx.place.pool, %{
               system: build.collection.target_system,
               path: build.collection.target_path
             }) == image
    end
  end
end

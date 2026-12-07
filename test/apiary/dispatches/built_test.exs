defmodule Apiary.Dispatches.BuiltTest do
  # The image a run that builds its target's environment image reports in its record,
  # `dev.qory.run.built` (`Apiary.Dispatches.Built`): stored on the environment record of
  # its collection and CPU architecture once a projection folds it, whether its run of the queue has
  # ended or not, from such a run alone, and only at the place in the registry its claim
  # sent it. The record of the report, stored or refused, ends the run's build.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Dispatches.{Built, DispatchRun, RunEnd}
  alias Apiary.Environments.Record
  alias Apiary.Runs.{Event, Liveness, Projector, Run}

  # A claim gives a run the build, with its destinations, only with the registry.
  @moduletag needs: [:factory, :registry]

  @old_digest String.duplicate("3b9d", 16)
  @digest String.duplicate("7a1c", 16)
  @commit String.duplicate("4e1c9b0a", 5)

  # The data of a report of the image at the run's `image_destination`.
  defp built(ctx, attrs \\ %{}) do
    Map.merge(
      %{
        "image" => ctx.image,
        "size" => 734_003_200,
        "commit" => @commit,
        "environment_ref" => "env-1"
      },
      attrs
    )
  end

  # A run of a fresh work item that builds the image of a fresh collection with a target,
  # `env-1`, claimed through a pool with a gateway and handed over; then the record its
  # claim made keeps a good build of an older image of `env-1`, marked stale, and a lost
  # build: its registered run, and the image at its `image_destination`.
  setup do
    %{scope: scope} = sign_up_fixture()
    place = handover_place_fixture(scope)
    build = build_handed_over!(scope, place.key, %{target_system: "code.example.com"})
    now = DateTime.utc_now()
    # The Rebuild that asked for this build, before its claim.
    marked = DateTime.add(build.dispatch_run.environment_ref_at, -60, :second)

    {1, _rows} =
      Repo.update_all(
        from(r in Record, where: r.source_collection_id == ^build.collection.id),
        set: [
          image: registry_image(scope.organisation.id, @old_digest),
          size: 1000,
          commit: "9c1e4a7b",
          built_at: now,
          reported_ref: "env-1",
          built_ref: "env-1",
          stale_at: marked,
          failure_cause: :lost,
          failed_at: now
        ]
      )

    %{
      scope: scope,
      place: place,
      collection: build.collection,
      record: Apiary.Environments.fetch(build.collection.id, build.dispatch_run.environment_arch),
      dispatch_run: build.dispatch_run,
      run: build.run,
      image: destination_image(build.run, @digest)
    }
  end

  # The member `member` of the `build` the claim sent the run.
  defp build_sent(%Run{} = run, member), do: sent(run, "build")[member]

  defp record!(%{record: %Record{id: id}}), do: Repo.get!(Record, id)
  defp queue_run!(%{dispatch_run: %DispatchRun{id: id}}), do: Repo.get!(DispatchRun, id)

  defp report!(ctx, data \\ nil, sequence \\ 5) do
    event_fixture(ctx.run, sequence, "run.built", data || built(ctx))
    assert {:ok, %Run{}} = Projector.project(ctx.run)
  end

  # The event as its projection's pass leaves it, folded.
  defp projected!(%Event{id: id}) do
    {1, _rows} =
      Repo.update_all(from(e in Event, where: e.id == ^id),
        set: [projected_at: DateTime.utc_now()]
      )
  end

  defp exit!(ctx, data) do
    event_fixture(ctx.run, 9, "run.exited", data)
    assert {:ok, %Run{exited_at: %DateTime{}}} = Projector.project(ctx.run)
  end

  # The record has the build the run of `ctx` reported, no failure, no lost ref, and is
  # not stale.
  defp assert_stored(ctx) do
    collection = ctx.collection

    assert %Record{
             image: image,
             size: 734_003_200,
             commit: @commit,
             reported_ref: "env-1",
             built_ref: "env-1",
             built_at: %DateTime{},
             built_target_system: "code.example.com",
             built_target_path: path,
             built_queued_at: built_queued_at,
             failure_cause: nil,
             failure_reason: nil,
             failed_at: nil,
             lost_ref: nil,
             stale_at: nil
           } = record!(ctx)

    assert image == ctx.image
    assert path == collection.target_path
    assert built_queued_at == queue_run!(ctx).environment_ref_at
  end

  test "a building run's report, once folded, stores its image on the record of its collection and architecture",
       ctx do
    # Stored and not yet recorded, the report leaves the build live.
    event_fixture(ctx.run, 5, "run.built", built(ctx))
    assert %DispatchRun{build_over_at: nil} = queue_run!(ctx)

    assert {:ok, %Run{}} = Projector.project(ctx.run)
    assert_stored(ctx)

    # The report ends nothing of the queue, and its record ends the build.
    assert %DispatchRun{state: :handed_over, build_over_at: %DateTime{}} = queue_run!(ctx)

    # A run on that architecture for that target is given the image.
    assert Apiary.Environments.image_for(
             ctx.dispatch_run.environment_arch,
             ctx.scope.workspace.id,
             %{system: "code.example.com", path: ctx.collection.target_path}
           ) == ctx.image
  end

  test "a report and a failed build's exit folded together store the image and record no failure",
       ctx do
    event_fixture(ctx.run, 5, "run.built", built(ctx))
    exit!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

    assert %DispatchRun{state: :ended, end_cause: :run_ended} = queue_run!(ctx)
    assert_stored(ctx)
  end

  test "a report that arrives after the exit ended the building run is stored, the exit's failure cleared",
       ctx do
    exit!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})
    assert %DispatchRun{state: :ended, end_cause: :run_ended} = queue_run!(ctx)
    assert %Record{failure_cause: :failed, image: old_image} = record!(ctx)
    assert old_image == ctx.record.image

    # Its sequence is lower than the exit's: it was sent first and arrived last. The ended
    # run's build stays not over, so the line of its failed build stays on the runs held
    # on it (`Apiary.Stages.StopCause`).
    report!(ctx)
    assert_stored(ctx)

    assert %DispatchRun{state: :ended, end_cause: :run_ended, build_over_at: nil} =
             queue_run!(ctx)
  end

  test "a report that arrives after the lost-run check ended the building run is stored, the loss cleared",
       ctx do
    Liveness.check(DateTime.add(ctx.run.attach_by, 1, :second))
    assert %DispatchRun{state: :ended, end_cause: :lost} = queue_run!(ctx)
    assert %Record{failure_cause: :lost, lost_ref: "env-1"} = record!(ctx)

    report!(ctx)
    assert_stored(ctx)
    assert %DispatchRun{state: :ended, build_over_at: nil} = queue_run!(ctx)
  end

  test "a report stored and not recorded when the lost-run check ends the run is recorded by the end, with no failure",
       ctx do
    event_fixture(ctx.run, 5, "run.built", built(ctx))
    RunEnd.lose(DateTime.add(ctx.run.attach_by, 1, :second))

    # The end records the report in its transaction, which ends the build, and records no
    # loss.
    assert %DispatchRun{state: :ended, end_cause: :lost, build_over_at: %DateTime{}} =
             queue_run!(ctx)

    assert_stored(ctx)

    # The lost-run check's sweep projects the report no task projected, and its record
    # keeps the build the end stored.
    stored = record!(ctx)
    assert Liveness.sweep() == 1
    assert record!(ctx) == stored
  end

  test "a report stored and not recorded when a failed build's exit ends the run is recorded by the end, with no failure",
       ctx do
    # Its pass committed and its record did not run, as a node that stopped between them.
    projected!(event_fixture(ctx.run, 5, "run.built", built(ctx)))
    exit!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

    assert %DispatchRun{state: :ended, end_cause: :run_ended, build_over_at: %DateTime{}} =
             queue_run!(ctx)

    assert_stored(ctx)
  end

  test "a report stored and not recorded when a failed build's exit ends a run with no record ends the build and records nothing",
       ctx do
    projected!(event_fixture(ctx.run, 5, "run.built", built(ctx)))
    Repo.delete!(ctx.record)
    exit!(ctx, %{"state" => "failed", "reason" => "prebuild_failed", "exit_code" => 1})

    assert %DispatchRun{state: :ended, end_cause: :run_ended, build_over_at: %DateTime{}} =
             queue_run!(ctx)

    refute Repo.exists?(from r in Record, where: r.source_collection_id == ^ctx.collection.id)
  end

  test "a report stored and not recorded when the lost-run check ends a run with no record ends the build and records nothing",
       ctx do
    projected!(event_fixture(ctx.run, 5, "run.built", built(ctx)))
    Repo.delete!(ctx.record)
    RunEnd.lose(DateTime.add(ctx.run.attach_by, 1, :second))

    assert %DispatchRun{state: :ended, end_cause: :lost, build_over_at: %DateTime{}} =
             queue_run!(ctx)

    refute Repo.exists?(from r in Record, where: r.source_collection_id == ^ctx.collection.id)
  end

  test "the lost-run check records a report no projection recorded once it is 10 seconds old",
       ctx do
    now = DateTime.utc_now()
    Apiary.Dispatches.subscribe(ctx.scope.workspace.id)

    # Its pass committed and its record did not run, as a node that stopped between them.
    projected!(event_fixture(ctx.run, 5, "run.built", built(ctx), received_at: now))

    Liveness.check(DateTime.add(now, 10, :second))
    assert %DispatchRun{build_over_at: nil} = queue_run!(ctx)
    assert record!(ctx) == ctx.record
    refute_received {Apiary.Dispatches, :changed}

    Liveness.check(DateTime.add(now, 11, :second))
    assert %DispatchRun{state: :handed_over, build_over_at: %DateTime{}} = queue_run!(ctx)
    assert_stored(ctx)
    assert_received {Apiary.Dispatches, :changed}
  end

  test "a refused report ends the run's build, records nothing and tells the workspace",
       ctx do
    image = build_sent(ctx.run, "image_destination") <> "-x@sha256:" <> @digest
    Apiary.Dispatches.subscribe(ctx.scope.workspace.id)
    log = capture_log(fn -> report!(ctx, built(ctx, %{"image" => image})) end)

    assert log =~ "a build's report was not recorded"
    assert record!(ctx) == ctx.record
    assert %DispatchRun{state: :handed_over, build_over_at: %DateTime{}} = queue_run!(ctx)
    assert_received {Apiary.Dispatches, :changed}
  end

  test "a second projection of the report writes nothing again", ctx do
    report!(ctx)
    stored = record!(ctx)

    assert Built.record(Repo.get!(Run, ctx.run.id)) == :kept
    assert {:ok, _run} = Projector.rebuild(Repo.get!(Run, ctx.run.id))
    assert record!(ctx) == stored
  end

  test "an image cleared as missing is not stored again by a later projection or a rebuild",
       ctx do
    report!(ctx)

    {:ok, :ok} =
      Repo.transact(fn ->
        {:ok, Apiary.Environments.forget_image([record!(ctx)], [], DateTime.utc_now())}
      end)

    assert %Record{image: nil, built_queued_at: nil} = cleared = record!(ctx)

    # A second report, with a higher sequence, folded by a later pass.
    report!(ctx, built(ctx), 7)
    assert record!(ctx) == cleared

    assert {:ok, _run} = Projector.rebuild(Repo.get!(Run, ctx.run.id))
    assert record!(ctx) == cleared
  end

  test "a report of a ref older than the record's image's leaves the record", ctx do
    newer = DateTime.add(ctx.dispatch_run.environment_ref_at, 60, :second)

    {1, _rows} =
      Repo.update_all(from(r in Record, where: r.id == ^ctx.record.id),
        set: [built_queued_at: newer]
      )

    kept = record!(ctx)
    Apiary.Dispatches.subscribe(ctx.scope.workspace.id)
    report!(ctx)
    assert record!(ctx) == kept

    # The record ends the run's build, and the workspace is told.
    assert %DispatchRun{build_over_at: %DateTime{}} = queue_run!(ctx)
    assert_received {Apiary.Dispatches, :changed}
  end

  test "a report that breaks its rules records nothing", ctx do
    for data <- [
          built(ctx, %{"image" => "registry.example.com/acme/shop-env:latest"}),
          built(ctx, %{
            "image" => "Registry.example.com/acme/env@sha256:" <> String.duplicate("a", 64)
          }),
          built(ctx, %{"size" => 0}),
          built(ctx, %{"size" => "734003200"}),
          built(ctx, %{"commit" => String.upcase(@commit)}),
          built(ctx, %{"commit" => String.duplicate("a", 39)}),
          built(ctx, %{"environment_ref" => ""}),
          built(ctx, %{"environment_ref" => String.duplicate("e", 201)}),
          built(ctx, %{"environment_image" => "registry.example.com/acme/env:latest"}),
          built(ctx, %{"environment_image" => 1}),
          Map.delete(built(ctx), "environment_ref"),
          %{}
        ] do
      Repo.delete_all(from e in Apiary.Runs.Event, where: e.run_id == ^ctx.run.id)
      event_fixture(ctx.run, 5, "run.built", data)
      assert Built.record(Repo.get!(Run, ctx.run.id)) == :refused
      assert record!(ctx) == ctx.record
    end
  end

  test "of two reports of one run, the lower sequence counts", ctx do
    event_fixture(ctx.run, 6, "run.built", built(ctx, %{"size" => 1}))
    report!(ctx, built(ctx), 5)
    assert_stored(ctx)
  end

  test "the report of a run that builds nothing records nothing", ctx do
    %{access_key: key} = enrolled_key_fixture(ctx.scope, ctx.place.pool)
    %{run: explore, dispatch_run: other} = handed_over_fixture(ctx.scope, key)
    refute DispatchRun.builds?(other)

    event_fixture(explore, 5, "run.built", built(ctx))
    assert {:ok, %Run{}} = Projector.project(explore)
    assert Built.record(Repo.get!(Run, explore.id)) == :refused
    assert record!(ctx) == ctx.record
    assert %DispatchRun{build_over_at: nil} = Repo.reload!(other)

    # Nor does a run a node registered itself.
    node_run = run_fixture(ctx.scope)
    event_fixture(node_run, 5, "run.built", built(ctx))
    assert {:ok, %Run{}} = Projector.project(node_run)
    assert Built.record(Repo.get!(Run, node_run.id)) == :refused
    assert record!(ctx) == ctx.record
  end

  test "a refused report shows on the page of the run that sent it, whether it builds or not",
       ctx do
    destination = build_sent(ctx.run, "image_destination")
    report!(ctx, built(ctx, %{"image" => destination <> "-x@sha256:" <> @digest}))
    run = Repo.get!(Run, ctx.run.id)

    # The page of a run that builds is no prebuild's: no Save the outputs step, but its
    # header has the check's line.
    preparation = Apiary.Runs.Preparation.read(ctx.scope, run)
    refute preparation.prebuild

    assert %{refused: {:image_place, reported, ^destination}, fix: nil} = preparation.built
    assert reported == destination <> "-x"

    assert ApiaryWeb.PreparationComponents.built_line(preparation) ==
             "The image was not saved: the run reported it at #{destination}-x, but this run " <>
               "saves images only under #{destination}."

    # A run that was not asked to build reports an image all the same.
    %{access_key: key} = enrolled_key_fixture(ctx.scope, ctx.place.pool)
    %{run: explore} = handed_over_fixture(ctx.scope, key)
    event_fixture(explore, 5, "run.built", built(ctx))
    assert {:ok, %Run{}} = Projector.project(explore)
    explore = Repo.get!(Run, explore.id)
    preparation = Apiary.Runs.Preparation.read(ctx.scope, explore)

    assert %{refused: :not_build, fix: {:support, number}} = preparation.built
    assert number == Run.number_ref(explore)

    assert ApiaryWeb.PreparationComponents.built_line(preparation) ==
             "The environment image was not saved, because this run was not asked to build " <>
               "it. Later runs are not affected."

    # A run with no report has none.
    %{run: quiet} = handed_over_fixture(ctx.scope, key)
    assert Apiary.Runs.Preparation.read(ctx.scope, quiet).built == nil
  end

  describe "an image away from the run's destinations" do
    # The run's `image_destination` with its part `index` replaced: 0 the registry's
    # address, 1 the instance, 2 the organisation.
    defp moved(ctx, index, value) do
      ctx.run
      |> build_sent("image_destination")
      |> String.split("/")
      |> List.replace_at(index, value)
      |> Enum.join("/")
    end

    # The run's report of `data`, alone, as `Built.record/1` takes it, and the log it wrote.
    defp record_alone(ctx, data) do
      Repo.delete_all(from e in Apiary.Runs.Event, where: e.run_id == ^ctx.run.id)
      event_fixture(ctx.run, 5, "run.built", data)

      capture_log(fn ->
        send(self(), {:recorded, Built.record(Repo.get!(Run, ctx.run.id))})
      end)
    end

    test "records nothing, and logs the run and the member, never the image", ctx do
      destination = build_sent(ctx.run, "image_destination")
      [host, instance, organisation, "targets", _target] = String.split(destination, "/")
      assert host == Apiary.Registry.service()
      assert instance == Apiary.InstanceConfig.registry_instance()
      assert organisation == Apiary.Registry.Names.organisation(ctx.scope.organisation.id)

      for place <- [
            moved(ctx, 2, Apiary.Registry.Names.organisation(Ecto.UUID.generate())),
            moved(ctx, 1, String.duplicate("0", 16)),
            moved(ctx, 0, "registry.other.example"),
            destination <> "-x",
            destination <> "/x",
            destination <> "x",
            String.slice(destination, 0..-2//1),
            String.replace(destination, "/targets/", "/environments/")
          ] do
        image = place <> "@sha256:" <> @digest
        log = record_alone(ctx, built(ctx, %{"image" => image}))
        assert_received {:recorded, :refused}
        assert record!(ctx) == ctx.record
        assert log =~ "its image is not at the run's image_destination (run #{ctx.run.public_id})"
        refute log =~ "@sha256:"
      end
    end

    test "records nothing for a tag in place of a digest, or a path that leaves the destination",
         ctx do
      destination = build_sent(ctx.run, "image_destination")

      for image <- [
            destination <> ":latest",
            destination <> "/../x@sha256:" <> @digest,
            destination <> "@sha256:" <> String.upcase(@digest)
          ] do
        record_alone(ctx, built(ctx, %{"image" => image}))
        assert_received {:recorded, :refused}
        assert record!(ctx) == ctx.record
      end
    end

    test "an environment image is stored with its report only at the run's environment_destination",
         ctx do
      place = build_sent(ctx.run, "environment_destination")
      assert place =~ ~r"/environments/[0-9a-f]{16}\z"
      assert build_sent(ctx.run, "environment_image") == nil

      for wrong <- [
            build_sent(ctx.run, "image_destination"),
            place <> "-x",
            String.replace(place, Apiary.Registry.service(), "registry.other.example")
          ] do
        log =
          record_alone(ctx, built(ctx, %{"environment_image" => wrong <> "@sha256:" <> @digest}))

        assert_received {:recorded, :refused}
        assert record!(ctx) == ctx.record
        assert log =~ "its environment_image is not the environment image the run was sent"
      end

      record_alone(ctx, built(ctx, %{"environment_image" => place <> "@sha256:" <> @digest}))
      assert_received {:recorded, :recorded}
      assert_stored(ctx)
    end

    test "a run sent an environment image reports exactly that one", ctx do
      sent_image = build_sent(ctx.run, "environment_destination") <> "@sha256:" <> @old_digest

      # The run's documents with the build's environment_destination replaced by the image
      # the build starts from.
      documents =
        ctx.run.run_documents
        |> Jason.decode!(objects: :ordered_objects)
        |> then(fn %{values: values} = object ->
          values =
            Enum.map(values, fn
              {"build", %{values: build} = member} ->
                build =
                  Enum.map(build, fn
                    {"environment_destination", _place} -> {"environment_image", sent_image}
                    other -> other
                  end)

                {"build", %{member | values: build}}

              member ->
                member
            end)

          %{object | values: values}
        end)
        |> Jason.encode!()

      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [run_documents: documents]
        )

      ctx = %{ctx | run: Repo.get!(Run, ctx.run.id)}

      record_alone(
        ctx,
        built(ctx, %{"environment_image" => String.replace(sent_image, @old_digest, @digest)})
      )

      assert_received {:recorded, :refused}
      assert record!(ctx) == ctx.record

      record_alone(ctx, built(ctx, %{"environment_image" => sent_image}))
      assert_received {:recorded, :recorded}
      assert_stored(ctx)
    end

    test "a run whose documents have no image_destination, registered before the claim sent one, records nothing",
         ctx do
      {1, _rows} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [run_documents: ~s({"step":"workflow"})]
        )

      log = record_alone(ctx, built(ctx))
      assert_received {:recorded, :refused}
      assert record!(ctx) == ctx.record
      assert log =~ "its image cannot be checked: the run's documents have no image_destination"
    end
  end

  describe "check/2" do
    test "passes a report that record/1 stores", ctx do
      assert Built.check(ctx.run, built(ctx)) == :ok
    end

    test "returns the first member that breaks its rules", ctx do
      for {data, member} <- [
            {built(ctx, %{"image" => "registry.example.com/acme/shop-env:latest"}), "image"},
            {Map.delete(built(ctx), "image"), "image"},
            {built(ctx, %{"size" => 0, "commit" => "x"}), "size"},
            {built(ctx, %{"size" => "734003200"}), "size"},
            {built(ctx, %{"commit" => String.upcase(@commit)}), "commit"},
            {built(ctx, %{"environment_ref" => String.duplicate("e", 201)}), "environment_ref"},
            {Map.delete(built(ctx), "environment_ref"), "environment_ref"},
            {built(ctx, %{"environment_image" => 1}), "environment_image"},
            {%{}, "image"}
          ] do
        assert Built.check(ctx.run, data) == {:refused, {:form, member}}
      end
    end

    test "returns the place the image was reported at and the run's image_destination",
         ctx do
      destination = build_sent(ctx.run, "image_destination")
      image = destination <> "-x@sha256:" <> @digest

      assert Built.check(ctx.run, built(ctx, %{"image" => image})) ==
               {:refused, {:image_place, destination <> "-x", destination}}
    end

    test "returns the environment image's place and the run's environment_destination",
         ctx do
      place = build_sent(ctx.run, "environment_destination")
      image = place <> "-x@sha256:" <> @digest

      assert Built.check(ctx.run, built(ctx, %{"environment_image" => image})) ==
               {:refused, {:environment_image, place <> "-x", {:destination, place}}}
    end

    test "returns the environment image and the one the run was sent to start from", ctx do
      sent_image = build_sent(ctx.run, "environment_destination") <> "@sha256:" <> @old_digest
      other = String.replace(sent_image, @old_digest, @digest)

      run = %{
        ctx.run
        | run_documents:
            Jason.encode!(%{
              "build" => %{
                "image_destination" => build_sent(ctx.run, "image_destination"),
                "environment_image" => sent_image
              }
            })
      }

      assert Built.check(run, built(ctx, %{"environment_image" => other})) ==
               {:refused, {:environment_image, other, {:image, sent_image}}}
    end

    test "returns :no_destination for documents with none, and :not_build for a run that builds nothing",
         ctx do
      assert Built.check(%{ctx.run | run_documents: ~s({"step":"workflow"})}, built(ctx)) ==
               {:refused, :no_destination}

      assert Built.check(run_fixture(ctx.scope), built(ctx)) == {:refused, :not_build}
    end
  end

  test "a run with no report records nothing", ctx do
    assert Built.record(ctx.run) == :none
    assert record!(ctx) == ctx.record
  end

  test "error_words/2 names a database error by its SQLSTATE, and any other error by its top frame, with no value" do
    refused = %Postgrex.Error{
      postgres: %{code: :raise_exception, pg_code: "P0001", message: "image of acme/shop"}
    }

    assert Built.error_words(refused, []) ==
             "error=Postgrex.Error sqlstate=P0001 code=raise_exception"

    # A frame with its arguments, as a FunctionClauseError has, is named by its arity.
    frame = {Acme.Store, :write, [%{image: "acme/shop"}, 2], [file: ~c"lib/a.ex", line: 3]}

    assert Built.error_words(%Postgrex.Error{message: "connection closed"}, [frame]) ==
             ~s(error=Postgrex.Error at="lib/a.ex:3: Acme.Store.write/2")

    assert Built.error_words(%KeyError{key: :image, term: %{image: "acme/shop"}}, [
             {Acme.Store, :write, 1, [file: ~c"lib/a.ex", line: 7]}
           ]) == ~s(error=KeyError at="lib/a.ex:7: Acme.Store.write/1")

    assert Built.error_words(%ArgumentError{message: "acme/shop"}, []) ==
             ~s(error=ArgumentError at="unknown")

    # The stacktrace of a raise, as a rescue passes it, whose top frame has the value.
    words =
      try do
        String.to_integer(Process.get(:size, "acme/shop"))
      rescue
        error -> Built.error_words(error, __STACKTRACE__)
      end

    assert words == ~s(error=ArgumentError at=":erlang.binary_to_integer/1")
  end

  # The fixture's image is at a place no claim sends: its digest is moved to the run's
  # `image_destination`.
  @tag :contract
  test "the data of Forager's fixture of the report is stored", ctx do
    [%{"type" => "dev.qory.run.built", "data" => data}] =
      Apiary.ContractFixtures.contract_dir()
      |> Path.join("fixtures/batch/built-sha256-commit.json")
      |> File.read!()
      |> Jason.decode!()

    [_place, digest] = String.split(data["image"], "@sha256:")
    data = %{data | "image" => destination_image(ctx.run, digest)}
    report!(ctx, data)

    assert %Record{image: image, size: size, commit: commit, reported_ref: ref} = record!(ctx)

    assert {image, size, commit, ref} ==
             {data["image"], data["size"], data["commit"], data["environment_ref"]}
  end
end

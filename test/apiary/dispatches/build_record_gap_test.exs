defmodule Apiary.Dispatches.BuildRecordGapTest do
  # A run held on a build waits until the report of the image is recorded, not only
  # stored: the receiver stores the report, and a projection records it later, in another
  # transaction (`Apiary.Dispatches.Built`). A claim between the two commits keeps the
  # held run waiting, and the claim after the record gives it the stored image, with no
  # second build. A session start stored between the two commits keeps it waiting too.
  # A run's end that cannot record the report still ends the run and lets the held run go.
  # The lost-run check's sweep records the reports no projection recorded, past one whose
  # record raises, and only those of building runs still handed over.
  #
  # Not async: the test replaces the projector's fold for its duration, which is global,
  # and two tests make the record raise by a trigger, created inside the test's
  # transaction and rolled back with it, which locks `environments` meanwhile.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Apiary.ContractFixtures, only: [attach_body: 1, instance_id: 0, wire_event: 4]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures

  import Apiary.RunEventsFixtures,
    only: [event_fixture: 4, event_fixture: 5, session_started_data: 0]

  alias Apiary.{Dispatches, Environments, Repo}
  alias Apiary.Dispatches.{Built, DispatchRun, RunEnd}
  alias Apiary.Environments.Record
  alias Apiary.Runs.{Attach, Batch, Fold, Ingest, Projector, Run}

  @moduletag needs: [:factory, :registry]

  @digest String.duplicate("7a1c", 16)
  @other_digest String.duplicate("3b9d", 16)

  defmodule StoppedFold do
    @moduledoc "The fold, except that a pass with a report of an image exits, as a task that dies."
    def fold(run, events, latest, projected) do
      if Enum.any?(events, &(&1.type == "dev.qory.run.built")), do: exit(:stopped)
      Fold.fold(run, events, latest, projected)
    end
  end

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope, place: handover_place_fixture(scope)}
  end

  defp with_fold(module, fun) do
    config = Application.get_env(:apiary, Projector, [])
    Application.put_env(:apiary, Projector, Keyword.put(config, :fold, module))

    try do
      fun.()
    after
      Application.put_env(:apiary, Projector, config)
    end
  end

  defp claim!(ctx), do: walked_claim(ctx.place.key, Dispatches.now())

  defp held?(%DispatchRun{id: id}) do
    arch = DispatchRun.arch(%{machine_spec: nil}, Apiary.MachineTypes.default_type())

    Repo.exists?(
      from r in DispatchRun,
        as: :run,
        where: r.id == ^id,
        where: exists(Environments.held(arch))
    )
  end

  test "a claim between the stored report and its record keeps the held run waiting; the next claim gives it the image",
       ctx do
    build = build_handed_over!(ctx.scope, ctx.place.key)
    work_item = target_work_item!(ctx.scope, build.collection)
    second = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

    {gateway_key, _seed} = ctx.place.gateway_key
    {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(build.run_code)))
    meta = %{contract_version: 1, instance_id: instance_id()}

    assert {:ok, %{run: %Run{}}} =
             Attach.attach(gateway_key, build.dispatch_run.run_id, body, meta)

    assert held?(second)

    image = destination_image(build.run, @digest)

    report = %{
      "image" => image,
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    }

    {:ok, batch} =
      Batch.parse(Jason.encode!([wire_event(build.dispatch_run.run_id, 5, "run.built", report)]))

    # The receiver stores the report; its projection stops before the record.
    with_fold(StoppedFold, fn ->
      capture_log(fn ->
        assert {:ok, %{status: 202, inserted: 1}} = Ingest.ingest(gateway_key, batch, meta)
      end)
    end)

    assert held?(second)
    assert claim!(ctx) == {:ok, :none}
    assert %DispatchRun{state: :waiting, environment_ref: nil} = Repo.reload!(second)
    assert %DispatchRun{build_over_at: nil} = Repo.reload!(build.dispatch_run)
    assert %Record{image: nil} = Environments.fetch(build.collection.id, default_arch(build))

    # The next projection records the report and ends the build in one commit.
    assert {:ok, %Run{}} = Projector.project(Repo.get!(Run, build.run.id))
    assert %DispatchRun{build_over_at: %DateTime{}} = Repo.reload!(build.dispatch_run)
    assert %Record{image: ^image} = Environments.fetch(build.collection.id, default_arch(build))
    refute held?(second)

    assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
    assert id == second.id
    refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
    assert Repo.get!(Run, registered.id).configured_image == image
  end

  test "a session start stored between the report and its record keeps the held run waiting; the next claim after the record gives it the image",
       ctx do
    build = build_handed_over!(ctx.scope, ctx.place.key)
    work_item = target_work_item!(ctx.scope, build.collection)
    second = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

    {gateway_key, _seed} = ctx.place.gateway_key
    {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(build.run_code)))
    meta = %{contract_version: 1, instance_id: instance_id()}

    assert {:ok, %{run: %Run{}}} =
             Attach.attach(gateway_key, build.dispatch_run.run_id, body, meta)

    image = destination_image(build.run, @digest)

    report = %{
      "image" => image,
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    }

    deliver = fn sequence, type, data ->
      {:ok, batch} =
        Batch.parse(Jason.encode!([wire_event(build.dispatch_run.run_id, sequence, type, data)]))

      assert {:ok, %{status: 202, inserted: 1}} = Ingest.ingest(gateway_key, batch, meta)
    end

    # The receiver stores the report, then the first session's start; each projection
    # stops before the record, as its pass has the report.
    with_fold(StoppedFold, fn ->
      capture_log(fn ->
        deliver.(5, "run.built", report)
        deliver.(6, "session.started", session_started_data())
      end)
    end)

    assert %DispatchRun{build_over_at: nil} = Repo.reload!(build.dispatch_run)
    assert held?(second)
    assert claim!(ctx) == {:ok, :none}
    assert %DispatchRun{state: :waiting, environment_ref: nil} = Repo.reload!(second)

    # The record ends the build in the commit that stores the image.
    assert {:ok, %Run{}} = Projector.project(Repo.get!(Run, build.run.id))
    assert %DispatchRun{build_over_at: %DateTime{}} = Repo.reload!(build.dispatch_run)
    refute held?(second)

    assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} = claim!(ctx)
    assert id == second.id
    refute DispatchRun.builds?(Repo.get!(DispatchRun, id))
    assert Repo.get!(Run, registered.id).configured_image == image
  end

  test "a report and a session start in one batch keep the held run waiting until the report is recorded",
       ctx do
    build = build_handed_over!(ctx.scope, ctx.place.key)
    work_item = target_work_item!(ctx.scope, build.collection)
    second = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

    {gateway_key, _seed} = ctx.place.gateway_key
    {:ok, body} = Attach.parse(attach_body(redeemed_run_key!(build.run_code)))
    meta = %{contract_version: 1, instance_id: instance_id()}

    assert {:ok, %{run: %Run{}}} =
             Attach.attach(gateway_key, build.dispatch_run.run_id, body, meta)

    image = destination_image(build.run, @digest)
    subject = build.dispatch_run.run_id

    {:ok, batch} =
      Batch.parse(
        Jason.encode!([
          wire_event(subject, 5, "run.built", report(build, image)),
          wire_event(subject, 6, "session.started", session_started_data())
        ])
      )

    # The receiver stores both; the projection stops before the record.
    with_fold(StoppedFold, fn ->
      capture_log(fn ->
        assert {:ok, %{status: 202, inserted: 2}} = Ingest.ingest(gateway_key, batch, meta)
      end)
    end)

    assert %DispatchRun{build_over_at: nil} = Repo.reload!(build.dispatch_run)
    assert held?(second)
    assert claim!(ctx) == {:ok, :none}

    # The record ends the build in the commit that stores the image.
    assert {:ok, %Run{}} = Projector.project(Repo.get!(Run, build.run.id))
    assert %DispatchRun{build_over_at: %DateTime{}} = Repo.reload!(build.dispatch_run)
    assert %Record{image: ^image} = Environments.fetch(build.collection.id, default_arch(build))
    refute held?(second)
  end

  test "a record that raises at the run's end still ends the run; the held run is let go and the next claim gives it the build",
       ctx do
    build = build_handed_over!(ctx.scope, ctx.place.key)
    work_item = target_work_item!(ctx.scope, build.collection)
    second = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)
    image = destination_image(build.run, @digest)

    # The report is stored and not recorded, as a projection that stopped left it.
    event_fixture(build.run, 5, "run.built", %{
      "image" => image,
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    })

    # Every write of that image to an environment record raises.
    Repo.query!("""
    CREATE FUNCTION refuse_build_record_for_test() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'refused'; END $$
    """)

    Repo.query!("""
    CREATE TRIGGER refuse_build_record BEFORE INSERT OR UPDATE ON environments
    FOR EACH ROW WHEN (NEW.image = '#{image}')
    EXECUTE FUNCTION refuse_build_record_for_test()
    """)

    assert held?(second)

    log =
      capture_log(fn ->
        assert RunEnd.lose(DateTime.add(build.run.attach_by, 1, :second)) != []
      end)

    assert log =~
             "a build's report was not recorded at the run's end run=#{build.run.id} " <>
               "error=Postgrex.Error sqlstate=P0001 code=raise_exception"

    refute log =~ "run end failed"

    # The end set the build over alone, and recorded neither the image nor a failure.
    assert %DispatchRun{state: :ended, end_cause: :lost, build_over_at: %DateTime{}} =
             Repo.reload!(build.dispatch_run)

    assert %Record{image: nil, failure_cause: nil} =
             Environments.fetch(build.collection.id, default_arch(build))

    refute held?(second)

    assert {:ok, %{run: %DispatchRun{id: id}}} = claim!(ctx)
    assert id == second.id
    assert DispatchRun.builds?(Repo.get!(DispatchRun, id))
  end

  describe "the lost-run check's sweep" do
    # A run that builds the image of a fresh collection, handed over, with its report of
    # an image stored long before, or at `received_at`, and not recorded, as a projection
    # that stopped left it.
    defp reported_build!(ctx, digest, received_at \\ nil) do
      build = build_handed_over!(ctx.scope, ctx.place.key)
      image = destination_image(build.run, digest)
      event_fixture(build.run, 5, "run.built", report(build, image), received_at: received_at)
      Map.put(build, :image, image)
    end

    defp recorded?(build) do
      %DispatchRun{build_over_at: over} = Repo.reload!(build.dispatch_run)
      %Record{image: image} = Environments.fetch(build.collection.id, default_arch(build))
      over != nil and image == build.image
    end

    defp in_sweep_order(builds), do: Enum.sort_by(builds, & &1.dispatch_run.id)

    test "a report whose record raises is logged with its SQLSTATE, and the next report is still recorded",
         ctx do
      [first, next] =
        in_sweep_order([reported_build!(ctx, @digest), reported_build!(ctx, @other_digest)])

      # Every write of the first run's image to an environment record raises.
      Repo.query!("""
      CREATE FUNCTION refuse_build_record_for_test() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN RAISE EXCEPTION 'refused'; END $$
      """)

      Repo.query!("""
      CREATE TRIGGER refuse_build_record BEFORE INSERT OR UPDATE ON environments
      FOR EACH ROW WHEN (NEW.image = '#{first.image}')
      EXECUTE FUNCTION refuse_build_record_for_test()
      """)

      log = capture_log(fn -> assert Built.sweep(DateTime.utc_now()) == :ok end)

      assert log =~
               "a build's report was not recorded run=#{first.run.id} " <>
                 "error=Postgrex.Error sqlstate=P0001 code=raise_exception"

      refute recorded?(first)
      assert %DispatchRun{build_over_at: nil} = Repo.reload!(first.dispatch_run)
      assert recorded?(next)
    end

    test "passes over an ended run", ctx do
      # Ended with no report stored, so its end set no build_over_at; the report comes after.
      ended = build_handed_over!(ctx.scope, ctx.place.key)
      assert RunEnd.lose(DateTime.add(ended.run.attach_by, 1, :second)) != []
      assert %DispatchRun{state: :ended, build_over_at: nil} = Repo.reload!(ended.dispatch_run)
      ended_image = destination_image(ended.run, @other_digest)
      event_fixture(ended.run, 5, "run.built", report(ended, ended_image))
      ended_record = Environments.fetch(ended.collection.id, default_arch(ended))

      building = reported_build!(ctx, @digest)

      assert Built.sweep(DateTime.utc_now()) == :ok

      assert %DispatchRun{build_over_at: nil} = Repo.reload!(ended.dispatch_run)
      assert Environments.fetch(ended.collection.id, default_arch(ended)) == ended_record
      assert recorded?(building)
    end

    test "records only a report received before its time, as the check passes 10 seconds ago",
         ctx do
      received_at = DateTime.utc_now()
      build = reported_build!(ctx, @digest, received_at)

      # Received at the time itself: not before it.
      assert Built.sweep(received_at) == :ok
      refute recorded?(build)

      assert Built.sweep(DateTime.add(received_at, 1, :second)) == :ok
      assert recorded?(build)
    end

    test "passes over a run whose build is already over", ctx do
      build = reported_build!(ctx, @digest)
      over = DateTime.add(DateTime.utc_now(), -60, :second) |> DateTime.truncate(:microsecond)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^build.dispatch_run.id),
          set: [build_over_at: over]
        )

      record = Environments.fetch(build.collection.id, default_arch(build))

      assert Built.sweep(DateTime.utc_now()) == :ok

      assert %DispatchRun{build_over_at: ^over} = Repo.reload!(build.dispatch_run)
      assert Environments.fetch(build.collection.id, default_arch(build)) == record
    end

    test "records at most its limit of reports at a time, in the order of the runs", ctx do
      [first, next] =
        in_sweep_order([reported_build!(ctx, @digest), reported_build!(ctx, @other_digest)])

      assert Built.sweep(DateTime.utc_now(), 1) == :ok
      assert recorded?(first)
      refute recorded?(next)

      assert Built.sweep(DateTime.utc_now(), 1) == :ok
      assert recorded?(next)
    end
  end

  defp report(build, image) do
    %{
      "image" => image,
      "size" => 734_003_200,
      "commit" => String.duplicate("4e1c9b0a", 5),
      "environment_ref" => build.collection.environment_ref
    }
  end

  defp default_arch(build), do: Repo.reload!(build.dispatch_run).environment_arch
end

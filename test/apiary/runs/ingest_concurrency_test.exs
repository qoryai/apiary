defmodule Apiary.Runs.IngestConcurrencyTest do
  # Real transactions on real connections: the sandbox would run the two first
  # batches one after the other on one connection and prove nothing. What the
  # test commits goes with its organisation and its user when it ends.
  use ExUnit.Case, async: false

  @before_compile Apiary.TestSetup

  import Apiary.AccessKeysFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Ecto.Query

  alias Apiary.Repo
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode, PublicKey}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Attach, Batch, Event, Ingest, Run}
  alias Ecto.Adapters.SQL.Sandbox

  # What the gateway's request says beside its body: the revision of the contract.
  @meta %{contract_version: 1}

  setup do
    Sandbox.mode(Repo, :auto)
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)
  end

  # A scope whose organisation and user are deleted when the test ends, with what
  # outlives the organisation: the adapters its fixtures made, the public halves of its
  # keys, the audit entries of the instance's organisation written since, and the
  # instance's row a claim of a build makes for the registry's name of the instance
  # (`Apiary.InstanceConfig.registry_instance/0`), where the test began without one.
  defp committed_scope do
    %{rows: [[started]]} = Repo.query!("SELECT clock_timestamp()")
    settings? = Repo.exists?(from s in "instance_settings", select: 1)
    %{scope: scope, user: user} = sign_up_fixture()

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)

      organisation_id = scope.organisation.id

      public_keys =
        Repo.all(
          from k in AccessKey, where: k.organisation_id == ^organisation_id, select: k.public_key
        )

      # The instance's adapters the fixtures made for the organisation's connections.
      adapters =
        Repo.all(
          from c in Apiary.Adapters.Connection,
            where: c.organisation_id == ^organisation_id,
            select: c.adapter_id
        )

      Repo.delete_all(
        from o in Apiary.Organisations.Organisation, where: o.id == ^organisation_id
      )

      nodes =
        Repo.all(
          from n in Node,
            where: n.created_by_id == ^user.id or n.id in ^adapters,
            select: n.id
        )

      key_ids = Repo.all(from k in AccessKey, where: k.node_id in ^nodes, select: k.key_id)
      Repo.delete_all(from p in PublicKey, where: p.key_id in ^key_ids)
      Repo.delete_all(from k in AccessKey, where: k.node_id in ^nodes)
      Repo.delete_all(from c in EnrolmentCode, where: c.node_id in ^nodes)
      Repo.delete_all(from n in Node, where: n.id in ^nodes)
      Repo.delete_all(from p in PublicKey, where: p.public_key in ^public_keys)
      Repo.delete_all(from u in Apiary.Accounts.User, where: u.id == ^user.id)

      Repo.delete_all(
        from e in Apiary.Audit.Entry,
          where: e.organisation_id == ^Apiary.Edition.instance_organisation_id(),
          where: e.inserted_at >= ^started
      )

      unless settings?, do: Repo.query!("DELETE FROM instance_settings")
      Sandbox.mode(Repo, :manual)
    end)

    scope
  end

  test "the first batches of one run, at once, make one run and lose no event" do
    scope = committed_scope()

    %{access_key: key} = access_key_fixture(scope)
    subject = Ecto.UUID.generate()

    batches =
      for n <- 1..8 do
        {:ok, batch} =
          [wire_event(subject, n, "run.log", %{"stream" => "stdout", "bytes" => "aGk="})]
          |> Jason.encode!()
          |> Batch.parse()

        batch
      end

    results =
      batches
      |> Task.async_stream(&Ingest.ingest(key, &1, @meta), max_concurrency: 8, timeout: 30_000)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, %{status: 202, inserted: 1}}, &1))

    assert [run] = Repo.all(from r in Run, where: r.workspace_id == ^scope.workspace.id)
    assert run.node_run_id == subject
    assert run.event_count == 8
    assert Repo.aggregate(from(e in Event, where: e.run_id == ^run.id), :count) == 8
  end

  # A run that builds: batches that end its build, at once with its exit, whose end locks
  # the run of the queue before the run, as each of these batches does.
  @tag needs: [:factory, :registry]
  test "the batches that end a run's build, at once with its exit, set its build over once" do
    scope = committed_scope()
    place = Apiary.DispatchedRunsFixtures.handover_place_fixture(scope)
    build = Apiary.DispatchedRunsFixtures.build_handed_over!(scope, place.key)
    {gateway_key, _seed} = place.gateway_key
    subject = build.dispatch_run.run_id
    meta = Map.put(@meta, :instance_id, instance_id())
    run_key = Apiary.DispatchedRunsFixtures.redeemed_run_key!(build.run_code)
    {:ok, body} = Attach.parse(attach_body(run_key))
    assert {:ok, %{run: %Run{}}} = Attach.attach(gateway_key, subject, body, meta)

    events =
      for(
        n <- 3..9,
        do:
          wire_event(
            subject,
            n,
            "session.started",
            Apiary.RunEventsFixtures.session_started_data()
          )
      ) ++
        [wire_event(subject, 10, "run.exited", %{"state" => "succeeded", "exit_code" => 0})]

    results =
      events
      |> Enum.map(fn event ->
        {:ok, batch} = Batch.parse(Jason.encode!([event]))
        batch
      end)
      |> Task.async_stream(&Ingest.ingest(gateway_key, &1, meta),
        max_concurrency: 8,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, %{status: 202, inserted: 1}}, &1))

    received =
      Repo.all(
        from e in Event,
          where: e.run_id == ^build.run.id and e.type == "dev.qory.session.started",
          select: e.received_at
      )

    assert %DispatchRun{build_over_at: %DateTime{} = over} = Repo.reload!(build.dispatch_run)
    assert over in received
  end
end

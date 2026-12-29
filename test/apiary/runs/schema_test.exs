defmodule Apiary.Runs.SchemaTest do
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Runs.{Event, Run}

  defp run_fixture(scope, attrs \\ %{}) do
    Repo.insert!(
      struct(
        %Run{
          number:
            Apiary.RunEventsFixtures.next_run_number(scope.organisation.id, scope.workspace.id),
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          node_run_id: Ecto.UUID.generate()
        },
        attrs
      )
    )
  end

  test "a run starts pending and keeps its args and labels as sent" do
    %{scope: scope} = sign_up_fixture()
    run = run_fixture(scope, %{args: ["--print", "hello"], labels: %{"task" => "T-1"}})

    assert %Run{state: "pending", args: ["--print", "hello"], labels: %{"task" => "T-1"}} =
             Repo.get!(Run, run.id)

    assert Repo.get!(Run, run_fixture(scope).id).args == []
  end

  test "the database refuses a state outside the list" do
    %{scope: scope} = sign_up_fixture()
    run = run_fixture(scope)

    assert_raise Postgrex.Error, ~r/runs_state_check/, fn ->
      Repo.query!("UPDATE runs SET state = 'resting' WHERE id = $1", [Ecto.UUID.dump!(run.id)])
    end
  end

  test "the database takes every state of the list" do
    %{scope: scope} = sign_up_fixture()

    for state <- Run.states() do
      assert %Run{state: ^state} = Repo.get!(Run, run_fixture(scope, %{state: state}).id)
    end
  end

  describe "a run that a member has" do
    defp member_attrs(scope) do
      %{
        state: "running",
        started_at: DateTime.utc_now(),
        member_id: scope.user.id,
        member_since: DateTime.utc_now(),
        member_program: "claude"
      }
    end

    defp set!(run, assignments, params \\ []) do
      Repo.query!("UPDATE runs SET #{assignments} WHERE id = $1", [
        Ecto.UUID.dump!(run.id) | params
      ])
    end

    test "has when they took it and the program, all three or none" do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, member_attrs(scope))
      member = Ecto.UUID.dump!(scope.user.id)

      for {assignments, params} <- [
            {"member_since = NULL", []},
            {"member_program = NULL", []},
            {"member_program = ''", []}
          ] do
        assert_raise Postgrex.Error, ~r/runs_member_check/, fn ->
          set!(run, assignments, params)
        end
      end

      assert_raise Postgrex.Error, ~r/runs_member_check/, fn ->
        set!(run_fixture(scope), "member_id = $2", [member])
      end

      # The account's row is gone.
      assert %{num_rows: 1} = set!(run, "member_id = NULL")
    end

    test "counts as registered, as a run that a claim registered does" do
      %{scope: scope} = sign_up_fixture()
      run = run_fixture(scope, member_attrs(scope))
      waiting = run_fixture(scope)

      assert Run.member?(run) and Run.registered?(run)
      refute Run.member?(waiting) or Run.registered?(waiting)
      assert [%Run{id: id}] = Repo.all(Run.registered())
      assert id == run.id
    end

    test "has nothing of a machine's run" do
      %{scope: scope} = sign_up_fixture()
      node = Apiary.NodesFixtures.pool_fixture(scope)
      run = run_fixture(scope, member_attrs(scope))

      for {assignments, params} <- [
            {"node_id = $2", [Ecto.UUID.dump!(node.id)]},
            {"registered_at = now(), registration_labels = '{}', registration_about = '{}', " <>
               "registration_digest = $2, registration_interval_seconds = 30, " <>
               "registration_answer_digest = 'sha256:0'", [:binary.copy(<<0>>, 32)]},
            {"backstop_at = now()", []}
          ] do
        assert_raise Postgrex.Error, ~r/runs_member_check/, fn ->
          set!(run, assignments, params)
        end
      end
    end
  end

  test "the subject is unique within a workspace, and free in another" do
    %{scope: scope} = sign_up_fixture()
    %{scope: other} = sign_up_fixture()
    run = run_fixture(scope)

    assert %Run{} = run_fixture(other, %{node_run_id: run.node_run_id})

    assert_raise Ecto.ConstraintError, ~r/runs_workspace_id_node_run_id_index/, fn ->
      run_fixture(scope, %{node_run_id: run.node_run_id})
    end
  end

  test "a row cannot name the workspace of one organisation and the id of another" do
    %{scope: scope} = sign_up_fixture()
    %{scope: other} = sign_up_fixture()

    assert_raise Ecto.ConstraintError, ~r/runs_workspace_id_fkey/, fn ->
      Repo.insert!(%Run{
        number: 1,
        organisation_id: other.organisation.id,
        workspace_id: scope.workspace.id,
        node_run_id: Ecto.UUID.generate()
      })
    end
  end

  test "an event is unique by sequence in its run and by id in its workspace; it goes with the run" do
    %{scope: scope} = sign_up_fixture()
    run = run_fixture(scope)

    event = %Event{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      run_id: run.id,
      sequence: 1,
      node_event_id: Ecto.UUID.generate(),
      type: "dev.qory.ping",
      time: DateTime.utc_now(),
      received_at: DateTime.utc_now(),
      data: %{}
    }

    Repo.insert!(event)

    assert_raise Ecto.ConstraintError, ~r/events_run_id_sequence_index/, fn ->
      Repo.insert!(%{event | node_event_id: Ecto.UUID.generate()})
    end

    assert_raise Ecto.ConstraintError, ~r/events_workspace_id_node_event_id_index/, fn ->
      Repo.insert!(%{event | sequence: 2})
    end

    Repo.delete!(run)
    assert Repo.aggregate(Event, :count) == 0
  end

  test "a child of a run cannot name another workspace than its run's" do
    %{scope: scope} = sign_up_fixture()
    %{scope: other} = sign_up_fixture()
    run = run_fixture(scope)

    assert_raise Ecto.ConstraintError, ~r/events_run_id_fkey/, fn ->
      Repo.insert!(%Event{
        organisation_id: other.organisation.id,
        workspace_id: other.workspace.id,
        run_id: run.id,
        sequence: 1,
        node_event_id: Ecto.UUID.generate(),
        type: "dev.qory.ping",
        time: DateTime.utc_now(),
        received_at: DateTime.utc_now()
      })
    end

    for table <- ~w(log_chunks connections) do
      %{rows: [[definition]]} =
        Repo.query!(
          "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = $1",
          [table <> "_run_id_fkey"]
        )

      assert definition =~ "FOREIGN KEY (run_id, workspace_id) REFERENCES runs(id, workspace_id)"
    end
  end

  test "a run cannot name a target of another workspace" do
    %{scope: scope} = sign_up_fixture()
    %{scope: other} = sign_up_fixture()
    now = DateTime.utc_now()

    target =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: other.organisation.id,
        workspace_id: other.workspace.id,
        system: "git.example.com",
        path: "acme/shop",
        first_seen_at: now
      })

    assert_raise Ecto.ConstraintError, ~r/runs_target_id_fkey/, fn ->
      run_fixture(scope, %{target_id: target.id})
    end

    # In its own workspace it may, and the run outlives the target.
    run = run_fixture(other, %{target_id: target.id})
    Repo.delete!(target)
    assert %Run{target_id: nil, workspace_id: workspace_id} = Repo.get!(Run, run.id)
    assert workspace_id == other.workspace.id
  end

  test "a delivery keeps its key: the key cannot be deleted from under it, the workspace can go" do
    %{scope: scope} = sign_up_fixture()
    %{access_key: key} = Apiary.AccessKeysFixtures.access_key_fixture(scope)

    Repo.insert!(%Apiary.Runs.Delivery{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      access_key_id: key.id,
      node_delivery_id: Ecto.UUID.generate(),
      node_run_id: Ecto.UUID.generate(),
      received_at: DateTime.utc_now(),
      status: 202
    })

    assert_raise Postgrex.Error, ~r/deliveries_access_key_id_fkey/, fn ->
      Repo.query!("DELETE FROM access_keys WHERE id = $1", [Ecto.UUID.dump!(key.id)])
    end

    Repo.query!("DELETE FROM organisations WHERE id = $1", [
      Ecto.UUID.dump!(scope.organisation.id)
    ])

    assert Repo.aggregate(Apiary.Runs.Delivery, :count) == 0
  end

  test "the liveness scan has its index" do
    %{rows: [[definition]]} =
      Repo.query!("SELECT indexdef FROM pg_indexes WHERE indexname = 'runs_alive_index'")

    assert definition =~ "(state, last_heartbeat_at)"
    assert definition =~ "WHERE"
  end
end

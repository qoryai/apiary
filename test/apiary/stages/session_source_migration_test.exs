defmodule Apiary.Stages.SessionSourceMigrationTest do
  # The migration that keeps what a session ran for, run down and up again inside the
  # test's transaction, which rolls it all back: up adds `source`, `list_entry_id` and
  # `still_open` to `shared_run_sessions`, with every row from before a `stage` session,
  # lets a list session alone have no `stage_entry` and no `round`, and adds
  # `handled_at` to `work_item_facts`; down deletes the rows of list sessions and
  # takes the columns away. It changes `shared_run_sessions` under every other test, so
  # this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: [:factory, :workflow_model]

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Stages}
  alias Apiary.Stages.Session

  @version 20_261_214_090_000
  @migration Apiary.Repo.Migrations.KeepWhatASessionRanFor

  setup_all do
    if not Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_keep_what_a_session_ran_for.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  @stage %{
    "id" => "st_6ns22c4pav",
    "name" => "Build",
    "sequence" => [%{"workflow" => "plan-the-build"}, %{"workflow" => "implement-changes"}],
    "inputs" => [],
    "outputs" => [],
    "gate" => %{"kind" => "person", "approvers" => "members"},
    "shared_run" => true
  }

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  defp refused(pattern, fun), do: assert_raise(Postgrex.Error, pattern, fun)

  defp update!(sequence, assignments, run) do
    Repo.query!(
      "UPDATE shared_run_sessions SET #{assignments} WHERE dispatch_run_id = $1 AND sequence = $2",
      [Ecto.UUID.dump!(run.id), sequence]
    )
  end

  # A row written as the code from before the migration writes it: no source named.
  defp insert!(run, sequence) do
    Repo.query!(
      """
      INSERT INTO shared_run_sessions
        (id, organisation_id, workspace_id, dispatch_run_id, sequence, stage_entry, round,
         workflow, inserted_at, updated_at)
      VALUES ($1, $2, $3, $4, $5, 1, 1, 'implement-changes', now(), now())
      """,
      [
        Ecto.UUID.bingenerate(),
        Ecto.UUID.dump!(run.organisation_id),
        Ecto.UUID.dump!(run.workspace_id),
        Ecto.UUID.dump!(run.id),
        sequence
      ]
    )
  end

  defp sources(run) do
    Repo.all(
      from s in "shared_run_sessions",
        where: s.dispatch_run_id == type(^run.id, :binary_id),
        order_by: s.sequence,
        select: {s.sequence, s.source, s.list_entry_id, s.still_open}
    )
  end

  defp sequences(run) do
    Repo.all(
      from s in "shared_run_sessions",
        where: s.dispatch_run_id == type(^run.id, :binary_id),
        order_by: s.sequence,
        select: s.sequence
    )
  end

  defp fact_columns do
    %{rows: rows} =
      Repo.query!(
        "SELECT data_type, is_nullable FROM information_schema.columns WHERE table_name = 'work_item_facts' AND column_name = 'handled_at'"
      )

    rows
  end

  setup do
    %{scope: scope} = sign_up_fixture()

    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [@stage]}
    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    run = scope |> taken_in_fixture() |> newest_run()
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{})} end)

    assert {:session, %{session: 1}} =
             Stages.next_session(run, %{session: 0, state: nil, reason: nil, base: "current"})

    %{run: run}
  end

  test "up keeps a source of the two, and an entry for a list session only", %{run: run} do
    # The row of the answer before the first session, and the claim's session.
    assert sources(run) == [{0, "stage", nil, nil}, {1, "stage", nil, nil}]

    assert [%Session{source: :stage}, %Session{source: :stage}] =
             Repo.all(from s in Session, where: s.dispatch_run_id == ^run.id)

    insert!(run, 2)
    assert {2, "stage", nil, nil} = run |> sources() |> List.last()

    refused(~r/shared_run_sessions_source_check/, fn -> update!(2, "source = 'repeat'", run) end)

    refused(~r/shared_run_sessions_list_entry_id_check/, fn ->
      update!(2, "list_entry_id = 'notes'", run)
    end)

    # A list session names its entry and has no place in the stage; a stage session has one.
    refused(~r/shared_run_sessions_list_entry_id_check/, fn ->
      update!(2, "source = 'list', stage_entry = NULL, round = NULL", run)
    end)

    refused(~r/shared_run_sessions_place_check/, fn ->
      update!(2, "source = 'list', list_entry_id = 'notes'", run)
    end)

    refused(~r/shared_run_sessions_place_check/, fn ->
      update!(2, "source = 'list', list_entry_id = 'notes', stage_entry = NULL", run)
    end)

    refused(~r/shared_run_sessions_place_check/, fn -> update!(2, "round = NULL", run) end)
    refused(~r/shared_run_sessions_place_check/, fn -> update!(2, "stage_entry = NULL", run) end)
    refused(~r/null value in column "workflow"/, fn -> update!(2, "workflow = NULL", run) end)

    refused(~r/null value in column "source"/, fn -> update!(2, "source = NULL", run) end)

    assert %{num_rows: 1} =
             update!(
               2,
               "source = 'list', list_entry_id = 'notes', stage_entry = NULL, round = NULL, still_open = true",
               run
             )

    assert %Session{
             source: :list,
             list_entry_id: "notes",
             still_open: true,
             stage_entry: nil,
             round: nil
           } =
             Repo.get_by!(Session, dispatch_run_id: run.id, sequence: 2)

    assert fact_columns() == [["timestamp without time zone", "YES"]]
  end

  test "down deletes the list sessions and the columns, and up brings the columns back", %{
    run: run
  } do
    insert!(run, 2)

    update!(
      2,
      "source = 'list', list_entry_id = 'notes', stage_entry = NULL, round = NULL, still_open = false",
      run
    )

    assert sequences(run) == [0, 1, 2]

    down!()
    assert sequences(run) == [0, 1]
    refused(~r/column "source" of relation/, fn -> update!(1, "source = 'stage'", run) end)
    refused(~r/column "still_open" of relation/, fn -> update!(1, "still_open = true", run) end)
    refused(~r/null value in column "round"/, fn -> update!(1, "round = NULL", run) end)
    assert fact_columns() == []

    up!()
    assert sources(run) == [{0, "stage", nil, nil}, {1, "stage", nil, nil}]
    assert fact_columns() == [["timestamp without time zone", "YES"]]
  end
end

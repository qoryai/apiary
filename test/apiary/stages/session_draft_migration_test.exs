defmodule Apiary.Stages.SessionDraftMigrationTest do
  # The migration that keeps the draft and the base of a session, run down and up again
  # inside the test's transaction, which rolls it all back: up adds `draft_version`, `base`
  # and `base_version` to `shared_run_sessions` and lets the row of the answer before the
  # first session have `sequence` 0 and `forager_session` 0, together only; down deletes
  # that row, and the rows of a run of a stage without `shared_run`, and takes the columns
  # away. It changes `shared_run_sessions` under every
  # other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: [:factory, :workflow_model]

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Stages}
  alias Apiary.Stages.Session

  @version 20_261_209_120_000
  @migration Apiary.Repo.Migrations.KeepTheDraftAndBaseOfASession

  setup_all do
    if not Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_keep_the_draft_and_base_of_a_session.exs")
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

  defp sequences(run) do
    Repo.all(
      from s in "shared_run_sessions",
        where: s.dispatch_run_id == type(^run.id, :binary_id),
        order_by: s.sequence,
        select: {s.sequence, s.forager_session}
    )
  end

  setup do
    %{scope: scope} = sign_up_fixture()

    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [@stage]}
    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    run = scope |> taken_in_fixture() |> newest_run()
    {:ok, :ok} = Repo.transact(fn -> {:ok, Stages.claim_sessions!(run, %{})} end)

    assert {:session, %{session: 1}} =
             Stages.next_session(run, %{session: 0, state: nil, reason: nil, base: "current"})

    %{run: run, scope: scope}
  end

  test "up lets 0 in for the answer's row alone, and keeps a base of the three", %{run: run} do
    assert sequences(run) == [{0, 0}, {1, nil}]

    refused(~r/shared_run_sessions_forager_session_check/, fn ->
      update!(1, "forager_session = 0", run)
    end)

    refused(~r/shared_run_sessions_forager_session_check/, fn ->
      update!(0, "forager_session = 1", run)
    end)

    refused(~r/shared_run_sessions_base_check/, fn -> update!(1, "base = 'rebased'", run) end)
    refused(~r/shared_run_sessions_sequence_check/, fn -> update!(1, "sequence = -1", run) end)

    assert %{num_rows: 1} =
             update!(1, "forager_session = 1, base = 'merged', draft_version = 'abc'", run)
  end

  test "down deletes the answer's row and the columns, and up brings the columns back", %{
    run: run
  } do
    # A run of a stage without `shared_run`, with the row its claim kept, in another
    # workspace: a save here would move the waiting run to the new version.
    %{scope: scope} = sign_up_fixture()

    document = %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [Map.delete(@stage, "shared_run")]
    }

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
    other = scope |> taken_in_fixture() |> newest_run()
    refute other.process_version_id == run.process_version_id

    Repo.insert!(%Session{
      organisation_id: other.organisation_id,
      workspace_id: other.workspace_id,
      dispatch_run_id: other.id,
      sequence: 1,
      stage_entry: 0,
      round: 1,
      workflow: other.workflow
    })

    assert sequences(other) == [{1, nil}]

    down!()
    assert sequences(run) == [{1, nil}]
    assert sequences(other) == []
    refused(~r/shared_run_sessions_sequence_check/, fn -> update!(1, "sequence = 0", run) end)
    refused(~r/column "base" of relation/, fn -> update!(1, "base = 'merged'", run) end)

    up!()

    assert [%Session{sequence: 1, base: nil, draft_version: nil, base_version: nil}] =
             Repo.all(from s in Session, where: s.dispatch_run_id == ^run.id)

    assert {:session, %{session: 1}} =
             Stages.next_session(run, %{session: 0, state: nil, reason: nil})

    assert sequences(run) == [{0, 0}, {1, nil}]
  end
end

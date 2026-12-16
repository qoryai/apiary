defmodule Apiary.Dispatches.ChangeRequestMigrationTest do
  # The migration of a run's named change request and of the end cause
  # `change_request_unwritable`, run down and up again inside the test's transaction,
  # which rolls it all back: up lets a run of the queue end with the cause with the
  # outcome `error`, and its dispatch end with it, and a run have more than one work and
  # push entry; down refuses while a row has the cause or a run has two entries of one
  # purpose, then takes the cause and the column away. It changes `dispatch_runs`,
  # `dispatches` and `run_credentials` under every other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :factory

  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Runs.{RunCredential, RunCredentials}

  @version 20_261_216_090_000
  @migration Apiary.Repo.Migrations.NameTheChangeRequestARunMayWriteTo
  @validate {20_261_216_090_100, Apiary.Repo.Migrations.ValidateTheChangeRequestARunNames,
             "validate_the_change_request_a_run_names"}
  @index {20_261_216_090_200, Apiary.Repo.Migrations.IndexTheChangeRequestARunNames,
          "index_the_change_request_a_run_names"}
  @cause "change_request_unwritable"
  @refusal ~r/Delete the runs of the queue and dispatches ended change_request_unwritable, then roll back again/

  setup_all do
    for {version, migration, name} <- [
          {@version, @migration, "name_the_change_request_a_run_may_write_to"},
          @validate,
          @index
        ],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  defp refused(pattern, fun), do: assert_raise(Postgrex.Error, pattern, fun)

  defp update!(table, id, assignments) do
    Repo.query!("UPDATE #{table} SET #{assignments} WHERE id = $1", [Ecto.UUID.dump!(id)])
  end

  setup do
    %{scope: scope} = sign_up_fixture()
    %{key: key} = handover_place_fixture(scope)
    {:ok, _queued} = Repo.transact(fn -> Dispatches.queue(work_item_fixture(scope), 1) end)
    %{dispatch: dispatch, run: run} = dispatched!(key)
    %{run: run, dispatch: dispatch}
  end

  defp ended, do: "state = 'ended', end_cause = '#{@cause}'"

  # Whether `dispatch_runs` has the column of the change request a run names.
  defp column? do
    Repo.query!(
      "SELECT 1 FROM information_schema.columns WHERE table_name = 'dispatch_runs' " <>
        "AND column_name = 'named_change_request_id'"
    ).num_rows == 1
  end

  defp one_each do
    Repo.query!(
      "SELECT indexname FROM pg_indexes WHERE tablename = 'run_credentials' AND indexname " <>
        "IN ('run_credentials_work_index', 'run_credentials_push_index') ORDER BY 1"
    ).rows
    |> List.flatten()
  end

  test "the column goes down and up, and the indexes of one entry of a purpose up and down" do
    assert {column?(), one_each()} == {true, []}
    down!()

    assert {column?(), one_each()} ==
             {false, ~w(run_credentials_push_index run_credentials_work_index)}

    up!()
    assert {column?(), one_each()} == {true, []}
  end

  # The key and the checks that are not validated.
  defp not_validated do
    Repo.query!(
      "SELECT conname FROM pg_constraint WHERE NOT convalidated AND conrelid IN " <>
        "('dispatch_runs'::regclass, 'dispatches'::regclass) ORDER BY conname"
    ).rows
    |> List.flatten()
  end

  test "up adds the key and the checks not validated, which the next migration validates" do
    {version, migration, _name} = @validate
    assert not_validated() == []
    down!()
    up!()

    assert not_validated() ==
             ~w(dispatch_runs_end_cause_check dispatch_runs_named_change_request_id_fkey
                dispatch_runs_result_outcome_check dispatch_runs_result_outcome_error_check
                dispatches_end_cause_check)

    assert :ok = Ecto.Migrator.down(Repo, version, migration, @options)
    assert :ok = Ecto.Migrator.up(Repo, version, migration, @options)
    assert not_validated() == []
  end

  test "the key's index is made concurrently, outside a transaction, of the rows that name one" do
    {_version, migration, _name} = @index
    assert migration.__migration__()[:disable_ddl_transaction] == true
    assert migration.__migration__()[:disable_migration_lock] == true

    assert Repo.query!(
             "SELECT indexdef FROM pg_indexes WHERE indexname = " <>
               "'dispatch_runs_named_change_request_id_index'"
           ).rows == [
             [
               "CREATE INDEX dispatch_runs_named_change_request_id_index ON " <>
                 "public.dispatch_runs USING btree (named_change_request_id) " <>
                 "WHERE (named_change_request_id IS NOT NULL)"
             ]
           ]
  end

  test "down refuses while a run has two push entries" do
    %{scope: scope} = sign_up_fixture()

    apply = [
      %{"hosts" => ["git.example.com"], "scheme" => "bearer", "paths" => ["/{target.path}/*"]}
    ]

    %{run: run} = Apiary.SealedRunsFixtures.sealed_run_fixture(scope, work: apply)
    work = Repo.get_by!(RunCredential, run_id: run.id, purpose: :work)
    push = RunCredentials.push_from(work, :write, ["refs/heads/qory/wi_0123456789abcdef"])
    push = %{Ecto.put_meta(push, state: :built) | id: nil}
    Repo.insert!(push)
    Repo.insert!(%{push | name: "push-2"})

    refused(~r/run_credentials_push_index/, &down!/0)
  end

  test "up takes change_request_unwritable with the outcome error, and on a dispatch", ctx do
    refused(~r/dispatch_runs_result_outcome_error_check/, fn ->
      update!("dispatch_runs", ctx.run.id, ended())
    end)

    assert %{num_rows: 1} =
             update!("dispatch_runs", ctx.run.id, ended() <> ", result_outcome = 'error'")

    assert %DispatchRun{result_outcome: :error, end_cause: :change_request_unwritable} =
             Repo.get!(DispatchRun, ctx.run.id)

    assert %{num_rows: 1} =
             update!("dispatches", ctx.dispatch.id, "ended_at = now(), end_cause = '#{@cause}'")

    assert Repo.get!(Dispatch, ctx.dispatch.id).end_cause == :change_request_unwritable
  end

  test "down refuses while a row has change_request_unwritable, then takes the cause away", ctx do
    update!("dispatch_runs", ctx.run.id, ended() <> ", result_outcome = 'error'")
    refused(@refusal, &down!/0)

    update!("dispatch_runs", ctx.run.id, "end_cause = 'released', result_outcome = NULL")
    update!("dispatches", ctx.dispatch.id, "ended_at = now(), end_cause = '#{@cause}'")
    refused(@refusal, &down!/0)

    update!("dispatches", ctx.dispatch.id, "end_cause = 'released'")
    down!()

    refused(~r/dispatch_runs_end_cause_check/, fn ->
      update!("dispatch_runs", ctx.run.id, ended() <> ", result_outcome = 'error'")
    end)

    refused(~r/dispatches_end_cause_check/, fn ->
      update!("dispatches", ctx.dispatch.id, "end_cause = '#{@cause}'")
    end)

    # The causes before it keep the outcome error.
    for cause <- ~w(too_many_providers session_key_missing) do
      assert %{num_rows: 1} =
               update!(
                 "dispatch_runs",
                 ctx.run.id,
                 "end_cause = '#{cause}', result_outcome = 'error'"
               )
    end

    up!()

    assert %{num_rows: 1} =
             update!("dispatch_runs", ctx.run.id, ended() <> ", result_outcome = 'error'")
  end
end

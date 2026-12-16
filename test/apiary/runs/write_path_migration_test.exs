defmodule Apiary.Runs.WritePathMigrationTest do
  # The migration that locks the place a run writes, run down and up again inside the
  # test's transaction, which rolls it all back: up gives each stored pushed commit its
  # work item's place as `write_path` and deletes a row whose run has no work item; down
  # keeps one row per run, repository and commit. Not async: it changes the schema under
  # other tests.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :factory

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.RunEventsFixtures

  @version 20_261_222_140_600
  @migration Apiary.Repo.Migrations.LockThePlaceARunWrites

  @a String.duplicate("a", 40)
  @b String.duplicate("b", 40)

  setup_all do
    if not Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_lock_the_place_a_run_writes.exs")
      |> Code.require_file()
    end

    :ok
  end

  @options [log: false, migration_lock: false]

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  setup do
    %{scope: scope} = sign_up_fixture()
    work_item = work_item_fixture(scope)

    queued =
      Repo.insert!(%DispatchRun{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        work_item_id: work_item.id,
        run_id: Ecto.UUID.generate(),
        step: "build",
        take_in: 1,
        attempt: 1,
        of: 1,
        queued_at: Apiary.Dispatches.now()
      })

    run = RunEventsFixtures.run_fixture(scope, %{dispatch_run_id: queued.id})
    %{scope: scope, work_item: work_item, run: run}
  end

  # Stores a pushed commit past the schema, with `write_path` when the column is there.
  defp insert!(scope, run, sequence, commit, write_path \\ :none) do
    ids = Enum.map([scope.organisation.id, scope.workspace.id, run.id], &Ecto.UUID.dump!/1)

    {columns, values, params} =
      case write_path do
        :none -> {"", "", []}
        path -> {", write_path", ", $6", [path]}
      end

    Repo.query!(
      "INSERT INTO run_pushed_commits (id, organisation_id, workspace_id, run_id, sequence, " <>
        "system, path, commit, at, collection#{columns}) " <>
        "VALUES (gen_random_uuid(), $1, $2, $3, $4, 'code.example.com', 'acme/app', $5, " <>
        "now(), 'R_1'#{values})",
      ids ++ [sequence, commit] ++ params
    )
  end

  defp rows(run) do
    Repo.query!(
      "SELECT sequence, commit, write_path FROM run_pushed_commits WHERE run_id = $1 " <>
        "ORDER BY sequence",
      [Ecto.UUID.dump!(run.id)]
    ).rows
  end

  test "up gives each stored commit its work item's place, and deletes one with no work item",
       ctx do
    down!()
    insert!(ctx.scope, ctx.run, 1, @a)
    insert!(ctx.scope, ctx.run, 2, @b)
    lone = RunEventsFixtures.run_fixture(ctx.scope)
    insert!(ctx.scope, lone, 1, @a)
    up!()

    place = "qory/#{ctx.work_item.public_id}"
    assert rows(ctx.run) == [[1, @a, place], [2, @b, place]]
    assert rows(lone) == []
  end

  test "down keeps one row of a commit stored for two places", ctx do
    insert!(ctx.scope, ctx.run, 1, @a, "qory/wi_8kx2mq4vt9a3b7c1")
    insert!(ctx.scope, ctx.run, 2, @a, "qory/wi_8kx2mq4vt9a3b7c1/fix-checks")
    insert!(ctx.scope, ctx.run, 3, @b, "qory/wi_8kx2mq4vt9a3b7c1")
    down!()

    assert Repo.query!(
             "SELECT sequence, commit FROM run_pushed_commits WHERE run_id = $1 ORDER BY sequence",
             [Ecto.UUID.dump!(ctx.run.id)]
           ).rows == [[1, @a], [3, @b]]

    up!()
  end
end

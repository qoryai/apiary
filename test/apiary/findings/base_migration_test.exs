defmodule Apiary.Findings.BaseMigrationTest do
  # The migration that names the folder of a findings base, run down and up again inside
  # the test's transaction, which rolls it all back: up makes every stored base the base
  # of the working folder, "."; down refuses while a base has another name. It changes
  # `finding_bases` under every other test, so this is not async.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: [:factory, :workflow_model]

  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.Findings
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  @version 20_261_216_110_000
  @migration Apiary.Repo.Migrations.NameTheFolderOfAFindingsBase
  @base String.duplicate("a", 40)
  @options [log: false, migration_lock: false]

  setup_all do
    if not Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_name_the_folder_of_a_findings_base.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  setup do
    %{scope: scope} = sign_up_fixture()
    work_item = taken_in_fixture(scope)

    :ok =
      Target.insert_new(work_item.organisation_id, work_item.workspace_id, [
        WorkItem.target(work_item)
      ])

    target_id = Target.dispatched_id(work_item.workspace_id, newest_run(work_item).id)
    run = %{run_id: Ecto.UUID.generate(), dispatch_run_id: newest_run(work_item).id}
    %{work_item: work_item, target_id: target_id, run: run}
  end

  defp names(ctx) do
    Repo.query!(
      "SELECT name, base FROM finding_bases WHERE work_item_id = $1",
      [Ecto.UUID.dump!(ctx.work_item.id)]
    ).rows
  end

  test "up makes every stored base the base of the working folder", ctx do
    down!()

    Repo.query!(
      "INSERT INTO finding_bases (id, organisation_id, work_item_id, take_in, target_id, base, " <>
        "inserted_at) VALUES ($1, $2, $3, 1, $4, $5, now())",
      [
        Ecto.UUID.bingenerate(),
        Ecto.UUID.dump!(ctx.work_item.organisation_id),
        Ecto.UUID.dump!(ctx.work_item.id),
        Ecto.UUID.dump!(ctx.target_id),
        @base
      ]
    )

    up!()
    assert names(ctx) == [[".", @base]]
  end

  test "down refuses while a base has a name, and goes once none has", ctx do
    batch = fn name ->
      %{bases: [%{target_id: ctx.target_id, name: name, base: @base}], events: []}
    end

    assert {:ok, _} = Findings.post(ctx.work_item, ctx.run, batch.("r-1001-34-5d41402a"))

    assert_raise Postgrex.Error, ~r/Delete the findings bases with a name other than/, &down!/0

    Repo.query!("DELETE FROM finding_bases WHERE name <> '.'")
    assert {:ok, _} = Findings.post(ctx.work_item, ctx.run, batch.("."))
    down!()
    assert Repo.query!("SELECT base FROM finding_bases").rows == [[@base]]
    up!()
  end
end

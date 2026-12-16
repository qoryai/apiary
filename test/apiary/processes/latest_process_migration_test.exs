defmodule Apiary.Processes.LatestProcessMigrationTest do
  # The migration that drops a work item's process version, run down and up again inside
  # the test's transaction, which rolls it all back, after the later migration that drops
  # the place columns of `work_items` runs down. It changes the table under every other
  # test, so this is not async.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  # Running a migration up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: [:factory, :workflow_model]

  @version 20_261_211_120_000
  @migration Apiary.Repo.Migrations.DropAWorkItemSProcessVersion
  @options [log: false, migration_lock: false]
  @drop_version 20_261_220_120_000
  @drop Apiary.Repo.Migrations.DropThePlaceColumnsOfAWorkItem

  @explore "st_r79kph11eg"

  setup_all do
    for {version, migration, name} <- [
          {@version, @migration, "drop_a_work_item_s_process_version"},
          {@drop_version, @drop, "drop_the_place_columns_of_a_work_item"}
        ],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  # The current version runs plan, then a loop of build and review, in Explore.
  setup do
    %{scope: scope} = sign_up_fixture()
    work_items = for _i <- 1..4, do: taken_in_fixture(scope)

    sequence = [
      %{"workflow" => "plan"},
      %{
        "loop" => %{
          "rounds" => 3,
          "body" => [%{"workflow" => "build"}, %{"workflow" => "review"}]
        }
      }
    ]

    document =
      Map.update!(Apiary.Processes.current(scope.workspace).document, "stages", fn [first | rest] ->
        [%{first | "sequence" => sequence} | rest]
      end)

    {:ok, version} = Apiary.Processes.save(scope, scope.workspace, document)
    assert :ok = Ecto.Migrator.down(Repo, @drop_version, @drop, @options)
    %{work_items: work_items, version: version}
  end

  defp place!(work_item, entry, loop_entry) do
    Repo.query!(
      "UPDATE work_items SET stage_id = $2, stage_entry = $3, loop_entry = $4 WHERE id = $1",
      [
        Ecto.UUID.dump!(work_item.id),
        @explore,
        entry,
        loop_entry
      ]
    )
  end

  defp column(name, work_item) do
    %{rows: [[value]]} =
      Repo.query!("SELECT #{name} FROM work_items WHERE id = $1", [Ecto.UUID.dump!(work_item.id)])

    value
  end

  test "down puts each work item on the current version; up keeps the workflow of its place",
       %{work_items: [plan, review, ended, none] = work_items, version: version} do
    assert :ok = Ecto.Migrator.down(Repo, @version, @migration, @options)

    for work_item <- work_items,
        do: assert(column("process_version_id", work_item) == Ecto.UUID.dump!(version.id))

    place!(plan, 0, nil)
    place!(review, 1, 1)
    place!(ended, 2, nil)
    place!(none, nil, nil)

    assert :ok = Ecto.Migrator.up(Repo, @version, @migration, @options)

    assert column("stage_workflow", plan) == "plan"
    assert column("stage_workflow", review) == "review"
    assert column("stage_workflow", ended) == ""
    assert column("stage_workflow", none) == nil
  end
end

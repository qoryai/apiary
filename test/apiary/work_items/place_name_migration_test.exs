defmodule Apiary.WorkItems.PlaceNameMigrationTest do
  # The migration that keeps the name of a work item's place, run down and up again inside
  # the test's transaction, which rolls it all back: up gives each work item that is there
  # its public id, the name its branch had. Not async: it changes the schema under other
  # tests.
  use Apiary.DataCase, async: false

  # Running a migration down and up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :factory

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches.WritePlace
  alias Apiary.WorkItems
  alias Apiary.WorkItems.WorkItem

  @version 20_261_231_110_000
  @migration Apiary.Repo.Migrations.KeepTheNameOfAWorkItemSPlace
  @options [log: false, migration_lock: false]

  setup_all do
    unless Code.ensure_loaded?(@migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{@version}_keep_the_name_of_a_work_item_s_place.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!, do: assert(:ok = Ecto.Migrator.down(Repo, @version, @migration, @options))
  defp up!, do: assert(:ok = Ecto.Migrator.up(Repo, @version, @migration, @options))

  defp column do
    Repo.query!(
      "SELECT is_nullable FROM information_schema.columns " <>
        "WHERE table_name = 'work_items' AND column_name = 'place_name'"
    ).rows
  end

  test "each work item there keeps its branch, and a new one has a name of its title" do
    %{scope: scope} = sign_up_fixture()
    old = work_item_fixture(scope)
    {:ok, untargeted} = WorkItems.take_in_test(scope, "Keep the price")

    down!()
    assert column() == []

    up!()
    assert column() == [["NO"]]

    for %WorkItem{id: id, public_id: public_id} <- [old, untargeted] do
      assert %WorkItem{place_name: ^public_id} = Repo.get!(WorkItem, id)
    end

    kept = Repo.get!(WorkItem, old.id)
    assert WritePlace.work_place(kept, WorkItem.target(kept)).path == "qory/" <> old.public_id

    new = work_item_fixture(scope, external_ref: "acme/shop#13", title: "Keep the price")

    assert WritePlace.work_place(new, WorkItem.target(new)).path ==
             "qory/#{new.number}-keep-the-price"
  end
end

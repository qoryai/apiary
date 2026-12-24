defmodule Apiary.Artifacts.SeenScreensTest do
  # The screens of a mockup that a person opened (`Apiary.Artifacts.SeenScreens`): per
  # person and per version, each once, heard by the person's pages of that version.
  # Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Artifacts
  alias Apiary.Artifacts.SeenScreens
  alias Apiary.Repo

  @moduletag :tmp_dir
  @moduletag needs: :workflow_model

  @page ~s(<!doctype html><html><head><meta charset="utf-8"><title>Home</title></head>) <>
          ~s(<body><p>Home</p></body></html>)

  @index Jason.encode!(%{
           "start" => "home",
           "screens" => [
             %{
               "id" => "home",
               "title" => "Home",
               "file" => "home.html",
               "criteria" => [],
               "links" => []
             }
           ]
         })

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)
    :ok
  end

  # A person's work item with a mockup of one screen, and the version.
  defp mockup do
    %{scope: scope} = sign_up_fixture()
    work_item = work_item_fixture(scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)
    {scope, work_item, push!(run, work_item), run}
  end

  defp push!(run, work_item) do
    {:ok, version} =
      Artifacts.push({:run, run}, work_item, "mockup", [
        %{filename: "screens.json", binary: @index},
        %{filename: "home.html", binary: @page}
      ])

    version
  end

  test "a screen is seen once per person and version, and the person's pages hear of it" do
    {scope, work_item, version, _run} = mockup()
    # A second subscription of the same page is the same one: each screen is heard once.
    :ok = SeenScreens.subscribe(scope, version)
    :ok = SeenScreens.subscribe(scope, version)

    assert SeenScreens.seen(scope, version) == MapSet.new()
    assert :ok = SeenScreens.record(scope, work_item, version, "home")
    version_id = version.public_id
    assert_received {:mockup_screen_opened, ^version_id, "home", nil}
    refute_received {:mockup_screen_opened, _version_id, _screen, _window}

    # Opened again: still one row, and heard again, as the screen the window shows.
    assert :ok = SeenScreens.record(scope, work_item, version, "home", "window")
    assert SeenScreens.seen(scope, version) == MapSet.new(["home"])
    assert Repo.aggregate("seen_mockup_screens", :count) == 1
    assert_received {:mockup_screen_opened, ^version_id, "home", "window"}
  end

  test "a new version starts unseen" do
    {scope, work_item, version, run} = mockup()
    :ok = SeenScreens.record(scope, work_item, version, "home")
    newer = push!(run, work_item)

    assert newer.number == version.number + 1
    assert SeenScreens.seen(scope, newer) == MapSet.new()
  end

  test "another person's or another organisation's marks are not reachable" do
    {scope, work_item, version, _run} = mockup()
    :ok = SeenScreens.record(scope, work_item, version, "home")

    {other_scope, _other_item, other_version, _run} = mockup()
    assert SeenScreens.seen(other_scope, other_version) == MapSet.new()
    assert SeenScreens.seen(other_scope, version) == MapSet.new()

    assert SeenScreens.seen(%{scope | organisation: other_scope.organisation}, version) ==
             MapSet.new()

    assert {:error, _reason} = SeenScreens.record(other_scope, work_item, version, "home")
  end
end

defmodule ApiaryWeb.TargetLive.EnvironmentNoMachineTypeTest do
  # The Environment card of a target on an instance with no machine type: runs there have
  # no CPU architecture, so their records have none, and the card has one line, with no
  # heading. Not async: the test removes the instance's machine types, which other tests
  # read and change.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.DispatchedRunsFixtures, only: [registry_image: 2]
  import Apiary.NodesFixtures
  import Apiary.RunListFixtures

  alias Apiary.{Repo, Targets}
  alias Apiary.Environments.Record
  alias Apiary.MachineTypes.MachineType

  @moduletag needs: [:factory, :registry]

  @system "code.example.com"
  @path "acme/shop"
  @digest "3a1b9c2d4e5f" <> String.duplicate("0", 52)

  setup :register_and_log_in_user

  setup %{scope: scope} do
    started_run(scope, %{"forge" => @system, "repository" => @path})
    shop = Targets.get(scope, @system, @path)
    %{path: workspace_path(scope, "/targets/#{shop.public_id}")}
  end

  defp line, do: "#target-environment-arch-none"

  test "no machine type: one line with no heading, of the records with no architecture",
       %{conn: conn, scope: scope, path: path} do
    Repo.delete_all(MachineType)
    pool_fixture(scope)

    collection =
      collection_fixture(scope,
        external_ref: "SHOP",
        target_system: @system,
        target_path: @path,
        environment_ref: "env-1"
      )

    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      arch: nil,
      source_collection_id: collection.id,
      image: registry_image(scope.organisation.id, @digest),
      size: 734_003_200,
      commit: "9c1e4a7b2d5f8e0a3c6b9d2f5a8c1e4b7d0a3f6c",
      built_at: DateTime.utc_now(),
      reported_ref: "env-1",
      built_ref: "env-1",
      built_target_system: @system,
      built_target_path: @path
    })

    {:ok, view, _html} = live(conn, path)
    render_async(view, 2_000)

    assert has_element?(view, "#{line()}-image")
    assert has_element?(view, "#{line()}-built")
    refute has_element?(view, "#{line()} h3")
    refute has_element?(view, "#target-environment-arch-amd64")
    refute has_element?(view, "#target-environment-arch-arm64")
  end
end

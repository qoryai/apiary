defmodule ApiaryWeb.TargetLive.EnvironmentWithoutFactoryTest do
  # An instance without the feature a target's environment belongs to: the page of a
  # target whose collection names an environment has no Environment card. Not async: the
  # features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.NodesFixtures
  import Apiary.RunListFixtures

  alias Apiary.Targets

  @moduletag with_features: [:observability, :security]

  setup :register_and_log_in_user

  setup %{scope: scope} do
    started_run(scope, %{"forge" => "code.example.com", "repository" => "acme/shop"})
    # A node pool serves the workspace, and a collection assigned there with the target
    # names an environment: made with every feature, as an instance had them before it
    # was launched without one, since no adapter is made where the feature is off.
    _pool = pool_fixture(scope)
    previous = Application.get_env(:apiary, :features)
    Application.put_env(:apiary, :features, Apiary.Features.all())

    collection =
      try do
        collection_fixture(scope,
          target_system: "code.example.com",
          target_path: "acme/shop",
          environment_ref: "env-1"
        )
      after
        Application.put_env(:apiary, :features, previous)
      end

    %{
      shop: Targets.get(scope, "code.example.com", "acme/shop"),
      collection: collection
    }
  end

  test "the target's page has no card", %{conn: conn, scope: scope, shop: shop} do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/targets/#{shop.public_id}"))
    render_async(view, 2_000)

    assert has_element?(view, "#target-overview")
    refute has_element?(view, "#target-environment")
  end
end

defmodule ApiaryWeb.TargetLive.EnvironmentWithoutFactoryTest do
  # An instance without the feature a target's environment belongs to: the target's page
  # has no Environment card and no Rebuild, and a Rebuild, an owner's included, of a target
  # whose collection names an environment, is not found and marks no image stale. Not
  # async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.NodesFixtures
  import Apiary.RunListFixtures

  alias Apiary.{Environments, Repo, Targets}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record

  @moduletag with_features: [:observability, :security]

  setup :register_and_log_in_user

  setup %{scope: scope} do
    started_run(scope, %{"forge" => "code.example.com", "repository" => "acme/shop"})
    # A node pool serves the workspace, and a collection assigned there with the target
    # names an environment: made with every feature, as an instance had them before it
    # was launched without one, since no adapter is made where the feature is off.
    pool = pool_fixture(scope)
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
      pool: pool,
      collection: collection
    }
  end

  # A record of the pool and the collection that keeps an image built for the target.
  defp built!(scope, pool, collection) do
    Repo.insert!(%Record{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      pool_id: pool.id,
      source_collection_id: collection.id,
      image: "registry.example.com:5000/acme/shop-env@sha256:" <> String.duplicate("7e0a", 16),
      size: 734_003_200,
      commit: "9c1e4a7b2d5f8e0a3c6b9d2f5a8c1e4b7d0a3f6c",
      built_at: DateTime.utc_now(),
      reported_ref: "env-1",
      built_ref: "env-1",
      built_target_system: "code.example.com",
      built_target_path: "acme/shop"
    })
  end

  test "the target's page has no card and no Rebuild", %{conn: conn, scope: scope, shop: shop} do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/targets/#{shop.public_id}"))
    render_async(view, 2_000)

    assert has_element?(view, "#target-overview")
    refute has_element?(view, "#target-environment")
    refute has_element?(view, "#target-environment-rebuild")
  end

  test "an owner's Rebuild is not found, marks no image stale and queues nothing", ctx do
    %{scope: scope, shop: shop, pool: pool, collection: collection} = ctx
    record = built!(scope, pool, collection)

    assert Environments.rebuild(scope, shop) == {:error, :not_found}
    assert Environments.section(scope, shop) == nil
    assert %Record{stale_at: nil} = Repo.reload!(record)

    assert Repo.aggregate(
             from(r in DispatchRun, where: r.step == ^DispatchRun.prebuild()),
             :count
           ) == 0
  end
end

defmodule ApiaryWeb.TargetLive.VariablesTest do
  @moduledoc """
  A target's Secrets and variables tab (`ApiaryWeb.SecretLive.Index` at a target's level):
  the target's secrets and variables alone, under the target's header and tabs, with New
  secret and its changes, its hosts among them, New variable, Change value and Delete
  variable, and no lock, Targets column, Filter of the variables or `AGENT_` line.
  """
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  alias Apiary.{Repo, Secrets, Targets, Variables}

  @moduletag needs: :secrets

  setup :register_and_log_in_user

  setup %{scope: scope} do
    target =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "github.example",
        path: "example/shop",
        first_seen_at: DateTime.utc_now()
      })

    %{target: target}
  end

  defp tab_path(scope, target, rest \\ ""),
    do: workspace_path(scope, "/targets/#{target.public_id}/variables#{rest}")

  defp secrets_tab(scope, target, rest \\ ""),
    do: workspace_path(scope, "/targets/#{target.public_id}/secrets#{rest}")

  defp variable!(scope, holder, name, value) do
    {:ok, variable} = Variables.create_variable(scope, holder, %{name: name, value: value})
    variable
  end

  defp member_conn(scope, level) do
    %{user: user} = member_fixture(scope, level)
    log_in_user(build_conn(), user)
  end

  defp refused_at(conn, path) do
    assert {:error, {:live_redirect, %{flash: flash, to: to}}} = live(conn, path)
    refute String.contains?(to, ["/new", "/delete", "/change"])
    flash["error"]
  end

  test "the target's page has the tab after Overview and Policy",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/targets/#{target.public_id}"))

    assert view |> element("#target-tabs") |> render() =~
             ~r/target-tabs-overview.*target-tabs-policy.*target-tabs-variables/s

    assert has_element?(
             view,
             "#target-tabs-variables[href='#{tab_path(scope, target)}']",
             "Secrets and variables"
           )
  end

  test "lists the target's variables alone, without the workspace's parts",
       %{conn: conn, scope: scope, target: target} do
    own = variable!(scope, target, "SITE_URL", "https://shop.example.com")
    workspace = variable!(scope, :workspace, "NPM_REGISTRY", "https://registry.example.com")

    {:ok, view, html} = live(conn, tab_path(scope, target))
    render_async(view)

    assert has_element?(view, "#target-header", "example/shop")
    assert has_element?(view, "#target-tabs-variables[aria-current=page]")
    assert has_element?(view, "#breadcrumb a", "example/shop")
    assert page_title(view) =~ "Secrets and variables · example/shop"

    assert has_element?(view, "#variable-#{own.id}-value", "https://shop.example.com")
    refute has_element?(view, "#variable-#{workspace.id}")

    refute has_element?(view, "#variable-#{own.id}-lock")
    refute has_element?(view, "#variable-#{own.id}-targets")
    refute has_element?(view, "#variable-#{own.id}-lock-item")
    refute has_element?(view, "#variables-filter")
    refute has_element?(view, "#variables-agent")
    refute html =~ "A secret is never shown again"

    # The section's two tabs, each the target's.
    assert has_element?(view, "#secrets-tabs a[href='#{secrets_tab(scope, target)}']", "Secrets")
    assert has_element?(view, "#secrets-tabs a[href='#{tab_path(scope, target)}']", "Variables")
    assert has_element?(view, "#not-on-runs", "A run receives these variables when it starts.")
  end

  test "with none, the empty view leads to New variable",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, tab_path(scope, target))

    assert has_element?(view, "#variables-empty", "No variables yet")
    assert has_element?(view, "#variables-empty a[href='#{tab_path(scope, target, "/new")}']")
  end

  test "a software workspace's examples name a package registry; another workspace's do not",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, tab_path(scope, target, "/new"))

    assert has_element?(
             view,
             "#variable-page",
             "A variable is a named plain value, such as the address of a package registry."
           )

    assert has_element?(view, "#variable_name[placeholder=NPM_REGISTRY]")
    assert has_element?(view, "#variable_value[placeholder='https://registry.example.com']")

    Repo.update!(Ecto.Changeset.change(scope.workspace, domain: "example"))
    {:ok, view, _html} = live(conn, tab_path(scope, target))

    assert has_element?(view, "#variables-empty", "A variable is a named plain value.")
    refute has_element?(view, "#variables-empty", "package registry")

    {:ok, view, _html} = live(conn, tab_path(scope, target, "/new"))
    assert has_element?(view, "#variable_name[placeholder=API_URL]")
    assert has_element?(view, "#variable_value[placeholder='https://api.example.com']")
  end

  test "New variable is a page that saves at the target's level",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, tab_path(scope, target))

    view |> element("#new-variable") |> render_click()
    assert_patch(view, tab_path(scope, target, "/new"))
    assert has_element?(view, "#variable-page-title", "New variable")

    assert has_element?(
             view,
             "#breadcrumb a[href='#{tab_path(scope, target)}']",
             "Secrets and variables"
           )

    assert has_element?(view, "#breadcrumb [aria-current=page]", "New variable")

    assert has_element?(
             view,
             "#variable_name-hint",
             "Letters, digits and _, starting with a letter or _."
           )

    refute view |> element("#variable_name-hint") |> render() =~ "AGENT_"
    refute has_element?(view, "#variable_locked")
    refute has_element?(view, "#variables-agent")

    view
    |> form("#variable-form", variable: %{name: "SITE_URL", value: "https://shop.example.com"})
    |> render_submit()

    assert_patch(view, tab_path(scope, target))
    assert render(view) =~ "SITE_URL is saved."
    assert {:ok, [variable]} = Variables.list_variables(scope, target)
    assert {variable.name, variable.value} == {"SITE_URL", "https://shop.example.com"}
    assert {:ok, []} = Variables.list_variables(scope, :workspace)
  end

  test "Change value changes the target's variable",
       %{conn: conn, scope: scope, target: target} do
    variable = variable!(scope, target, "SITE_URL", "https://old.example.com")
    {:ok, view, _html} = live(conn, tab_path(scope, target))

    view |> element("#variable-#{variable.id}-change") |> render_click()
    assert_patch(view, tab_path(scope, target, "/#{variable.id}/change"))
    assert has_element?(view, "#variable-page-title", "Change the value of SITE_URL")

    view
    |> form("#variable-form", variable: %{value: "https://shop.example.com"})
    |> render_submit()

    assert_patch(view, tab_path(scope, target))
    assert render(view) =~ "SITE_URL is changed."
    assert Repo.reload!(variable).value == "https://shop.example.com"
  end

  test "deletes a variable on its row", %{conn: conn, scope: scope, target: target} do
    variable = variable!(scope, target, "SITE_URL", "https://shop.example.com")
    {:ok, view, _html} = live(conn, tab_path(scope, target))

    view |> element("#variable-#{variable.id}-delete") |> render_click()
    assert_patch(view, tab_path(scope, target, "/#{variable.id}/delete"))
    assert has_element?(view, "#variable-#{variable.id}-confirm", "Delete SITE_URL?")
    assert has_element?(view, "#variable-#{variable.id}-confirm", "This cannot be undone.")
    refute has_element?(view, "#variable-#{variable.id}-confirm", "The workspace's value")

    view
    |> element("#variable-#{variable.id}-confirm button", "Yes, delete")
    |> render_click()

    assert render(view) =~ "SITE_URL is deleted."
    assert {:ok, []} = Variables.list_variables(scope, target)
  end

  test "a member reads the variables and changes nothing",
       %{scope: scope, target: target} do
    variable = variable!(scope, target, "SITE_URL", "https://shop.example.com")
    conn = member_conn(scope, :member)

    {:ok, view, _html} = live(conn, tab_path(scope, target))
    assert has_element?(view, "#variable-#{variable.id}-value", "https://shop.example.com")
    assert has_element?(view, "#secrets-read-only", "Only owners and admins change this.")
    refute has_element?(view, "#new-variable")
    refute has_element?(view, "#variable-#{variable.id}-menu")

    for rest <- ["/new", "/#{variable.id}/change", "/#{variable.id}/delete"] do
      assert refused_at(conn, tab_path(scope, target, rest)) ==
               "Only owners and admins change this."
    end

    {:ok, view, _html} = live(conn, tab_path(scope, target))

    assert render_hook(view, "create_variable", %{
             "variable" => %{"name" => "SNEAKY", "value" => "x"}
           }) =~ "Only owners and admins change this."

    assert {:ok, [_one]} = Variables.list_variables(scope, target)
  end

  test "another level's variable is not the tab's, and another id is not found",
       %{conn: conn, scope: scope, target: target} do
    workspace = variable!(scope, :workspace, "NPM_REGISTRY", "https://registry.example.com")

    other =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "github.example",
        path: "example/docs",
        first_seen_at: DateTime.utc_now()
      })

    others = variable!(scope, other, "SITE_URL", "https://docs.example.com")

    for variable <- [workspace, others], rest <- ["/change", "/delete"] do
      assert refused_at(conn, tab_path(scope, target, "/#{variable.id}#{rest}")) ==
               "That variable is no longer in this workspace."
    end

    assert Repo.reload!(workspace).value == "https://registry.example.com"
    assert Repo.reload!(others).value == "https://docs.example.com"

    assert_raise Ecto.NoResultsError, fn ->
      live(conn, workspace_path(scope, "/targets/tg_none/variables"))
    end
  end

  test "lists the target's secrets alone, with no lock",
       %{conn: conn, scope: scope, target: target} do
    {:ok, own} = Secrets.create_secret(scope, %{name: "DEPLOY_KEY", value: "v"}, target)
    {:ok, workspace} = Secrets.create_secret(scope, %{name: "FORGE_TOKEN", value: "v"})

    {:ok, view, _html} = live(conn, secrets_tab(scope, target))

    assert has_element?(view, "#target-tabs-variables[aria-current=page]")
    assert has_element?(view, "#secret-#{own.public_id}", "DEPLOY_KEY")
    refute has_element?(view, "#secret-#{workspace.public_id}")
    refute has_element?(view, "#secret-#{own.public_id}-lock")
    refute has_element?(view, "#secret-#{own.public_id}-lock-item")
    refute has_element?(view, "#secrets-filter-lock-yes")
  end

  test "New secret is a page that saves at the target's level, and Delete on its row",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, secrets_tab(scope, target))
    assert has_element?(view, "#secrets-empty a[href='#{secrets_tab(scope, target, "/new")}']")

    view |> element("#new-secret") |> render_click()
    assert_patch(view, secrets_tab(scope, target, "/new"))
    assert has_element?(view, "#secret-page-title", "New secret")
    assert has_element?(view, "#breadcrumb a[href='#{secrets_tab(scope, target)}']")

    view
    |> form("#secret-form", secret: %{name: "DEPLOY_KEY", value: "v"})
    |> render_submit()

    assert_patch(view, secrets_tab(scope, target))
    assert render(view) =~ "DEPLOY_KEY is saved."
    assert {:ok, [secret]} = Secrets.list_secrets(scope, target)
    assert {:ok, []} = Secrets.list_secrets(scope)

    view |> element("#secret-#{secret.public_id}-delete") |> render_click()
    assert_patch(view, secrets_tab(scope, target, "/#{secret.public_id}/delete"))

    view
    |> element("#secret-#{secret.public_id}-confirm button", "Yes, delete")
    |> render_click()

    assert render(view) =~ "DEPLOY_KEY is deleted."
    assert {:ok, []} = Secrets.list_secrets(scope, target)
  end

  @tag needs: [:secrets, :factory]
  test "New secret with hosts saves them at the target's level, and the list marks the row",
       %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, secrets_tab(scope, target, "/new"))

    view
    |> form("#secret-form",
      secret: %{
        name: "NPM_TOKEN",
        value: "v",
        hosts: "npm.example.com",
        paths: "/npm/*",
        scheme: "bearer",
        reads_only: "true"
      }
    )
    |> render_submit()

    assert_patch(view, secrets_tab(scope, target))
    assert {:ok, [secret]} = Secrets.list_secrets(scope, target)
    assert {:ok, []} = Secrets.list_secrets(scope)

    assert %{
             hosts: ["npm.example.com"],
             paths: ["/npm/*"],
             scheme: :bearer,
             reads_only: true
           } = secret.package_source

    assert has_element?(view, "#secret-#{secret.public_id}", "Hosts · One value")
    refute has_element?(view, "#secret-#{secret.public_id}-add")

    # Hosts cleared on Edit name and note removes them.
    {:ok, view, _html} = live(conn, secrets_tab(scope, target, "/#{secret.public_id}/edit"))
    assert view |> element("#secret_hosts") |> render() =~ "npm.example.com"

    view
    |> form("#secret-form", secret: %{name: "NPM_TOKEN", hosts: ""})
    |> render_submit()

    assert_patch(view, secrets_tab(scope, target))
    assert {:ok, [%{package_source: nil}]} = Secrets.list_secrets(scope, target)
    assert has_element?(view, "#secret-#{secret.public_id}-add")
  end

  test "New secret is refused for a name the workspace locks",
       %{conn: conn, scope: scope, target: target} do
    {:ok, locked} = Secrets.create_secret(scope, %{name: "DEPLOY_KEY", value: "v"})
    {:ok, _locked} = Secrets.lock_secret(scope, locked)

    {:ok, view, _html} = live(conn, secrets_tab(scope, target, "/new"))

    html =
      view
      |> form("#secret-form", secret: %{name: "deploy_key", value: "v"})
      |> render_submit()

    assert html =~ "is locked above, so it cannot be set here"
    assert {:ok, []} = Secrets.list_secrets(scope, target)
  end

  test "a secret of the workspace is not the tab's",
       %{conn: conn, scope: scope, target: target} do
    {:ok, workspace} = Secrets.create_secret(scope, %{name: "FORGE_TOKEN", value: "v"})

    assert {:error, {:live_redirect, %{flash: %{"error" => error}}}} =
             live(conn, secrets_tab(scope, target, "/#{workspace.public_id}/edit"))

    assert error == "That secret is no longer in this workspace."
  end

  test "a target of another workspace is not found", %{conn: conn, scope: scope} do
    workspace = workspace_fixture(scope.organisation)

    elsewhere =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: workspace.id,
        system: "github.example",
        path: "example/blog",
        first_seen_at: DateTime.utc_now()
      })

    assert_raise Ecto.NoResultsError, fn -> live(conn, tab_path(scope, elsewhere)) end
  end

  test "the header's pin works on the tab", %{conn: conn, scope: scope, target: target} do
    {:ok, view, _html} = live(conn, tab_path(scope, target))
    refute Targets.pinned?(scope, target)

    view |> element("#target-pin") |> render_click()
    assert Targets.pinned?(scope, target)
  end
end

defmodule ApiaryWeb.TargetLive.VariablesWithoutSecretsTest do
  # Without the `secrets` feature a target's page has no Secrets and variables tab. Not
  # async: the features are the whole node's.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @moduletag with_features: [:observability, :security]

  setup :register_and_log_in_user

  test "a target's page has no Secrets and variables tab", %{conn: conn, scope: scope} do
    target =
      Apiary.NodesFixtures.target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "github.example",
        path: "example/shop",
        first_seen_at: DateTime.utc_now()
      })

    {:ok, view, _html} = live(conn, workspace_path(scope, "/targets/#{target.public_id}"))

    assert has_element?(view, "#target-tabs-overview")
    refute has_element?(view, "#target-tabs-variables")
  end
end

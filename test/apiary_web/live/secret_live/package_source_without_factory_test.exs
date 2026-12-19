defmodule ApiaryWeb.SecretLive.PackageSourceWithoutFactoryTest do
  # A secret's hosts belong to the factory feature: without it, New secret and Edit name
  # and note have no hosts part, the list marks no row, and the context marks no secret. The test sets the instance's features itself, so it is not async.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Apiary.Secrets

  @moduletag with_features: [:observability, :security, :secrets]

  setup :register_and_log_in_user

  @source %{hosts: ["npm.example.com"], paths: ["/npm/*"], scheme: "bearer"}

  defp secrets_path(scope, rest),
    do: "/#{scope.organisation.slug}/#{scope.workspace.slug}/settings/secrets#{rest}"

  test "the forms have no hosts part, and a sent one is not read",
       %{conn: conn, scope: scope} do
    {:ok, lv, _html} = live(conn, secrets_path(scope, "/new"))
    refute has_element?(lv, "#secret-hosts")
    refute has_element?(lv, "#secret_hosts")
    refute has_element?(lv, "#secret_reads_only")

    render_submit(lv, "create_secret", %{
      "secret" => %{
        "name" => "NPM_TOKEN",
        "value" => "a-token-for-tests-only",
        "values_kind" => "one",
        "hosts" => "npm.example.com",
        "paths" => "/npm/*",
        "scheme" => "bearer",
        "reads_only" => "true"
      }
    })

    assert {:ok, [secret]} = Secrets.list_secrets(scope)
    assert secret.package_source == nil

    assert has_element?(lv, "#secret-#{secret.public_id}", "One value")
    refute has_element?(lv, "#secret-#{secret.public_id}", "Hosts")

    {:ok, lv, _html} = live(conn, secrets_path(scope, "/#{secret.public_id}/edit"))
    refute has_element?(lv, "#secret-hosts")
  end

  test "the context marks no secret", %{scope: scope} do
    {:ok, secret} = Secrets.create_secret(scope, %{name: "NPM_TOKEN", value: "a-token"})

    assert Secrets.mark_package_source(scope, secret, @source) == {:error, :not_found}
    assert Secrets.unmark_package_source(scope, secret) == {:error, :not_found}

    assert Secrets.create_secret(scope, %{
             name: "OTHER",
             value: "a-token",
             package_source: @source
           }) == {:error, :not_found}

    assert Secrets.update_secret(scope, secret, %{package_source: @source}) ==
             {:error, :not_found}

    # Without the key, a secret is written as before.
    assert {:ok, _secret} = Secrets.update_secret(scope, secret, %{note: "Reads packages"})
  end
end

defmodule ApiaryWeb.WorkspaceSettingsTest do
  # The workspace's settings in the frame: its sections are the frame's second column,
  # beside the workspace's sidebar, and each section is a page of its own.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures

  defp settings_path(scope, rest \\ ""),
    do: "/#{scope.organisation.slug}/#{scope.workspace.slug}/settings#{rest}"

  defp member_conn(scope, level) do
    %{user: user} = member_fixture(scope, level)
    log_in_user(build_conn(), user)
  end

  describe "General" do
    setup :register_and_log_in_user

    test "says the workspace's type, read only, beside its name and its address",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, settings_path(scope))

      assert has_element?(lv, "#settings-tabs #settings-tab-general[aria-current=page]")
      refute has_element?(lv, "#main #settings-tabs")
      assert has_element?(lv, "#workspace-name #workspace-type dt", "Type")
      assert has_element?(lv, "#workspace-type-value", "Software factory")

      assert has_element?(
               lv,
               "#workspace-type-description",
               "For work on code. Each ticket needs a repository, and Qory reads the repository's code."
             )

      assert has_element?(
               lv,
               "#workspace-type-fixed",
               "Chosen when the workspace was created, and can't be changed. The type sets the words on the workspace's pages and the integrations offered to the workspace."
             )

      # Read only: no field for it, and the form sends none.
      refute has_element?(lv, "#workspace-type input, #workspace-type select")
      refute has_element?(lv, "#workspace-form #workspace-type")
    end

    test "names a workspace of another domain by that domain's name and line",
         %{conn: conn, scope: scope} do
      for {domain, label, line} <- [{"example", "Example", "For the tests only."}] do
        Apiary.Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [domain: domain]
        )

        {:ok, lv, _html} = live(conn, settings_path(scope))

        assert lv |> element("#workspace-type-value") |> render() =~
                 ~r{>\s*#{label}\s*</dd>}

        assert has_element?(lv, "#workspace-type-description", line)
        refute has_element?(lv, "#workspace-type-value", "software")
      end
    end

    test "says it to a member too, who changes nothing", %{scope: scope} do
      {:ok, lv, _html} = live(member_conn(scope, :member), settings_path(scope))

      assert has_element?(lv, "#workspace-type-value", "Software factory")
      assert has_element?(lv, "input#workspace_name[disabled]")
    end

    test "holds the danger zone, whose paths open it in place on General",
         %{conn: conn, scope: scope} do
      workspace = workspace_fixture(scope.organisation, "Platform")
      general = "/#{scope.organisation.slug}/#{workspace.slug}/settings"

      {:ok, lv, _html} = live(conn, general)
      assert has_element?(lv, "#settings-section-general #danger-zone #delete-workspace")
      refute has_element?(lv, "#settings-tab-danger")

      for path <- [general <> "/danger", general <> "/delete"] do
        {:ok, lv, _html} = live(conn, path)
        assert has_element?(lv, "#settings-tab-general[aria-current=page]")
        assert has_element?(lv, "#settings-section-general #delete-workspace-form")
        assert has_element?(lv, "#workspace-type-value", "Software factory")
      end
    end
  end

  describe "the other sections" do
    setup :register_and_log_in_user

    test "People and Runs are each the current entry of the second column",
         %{conn: conn, scope: scope} do
      for {key, rest, title} <- [
            {:people, "/people", "People"},
            {:runs, "/runs", "Runs"}
          ] do
        {:ok, lv, _html} = live(conn, settings_path(scope, rest))

        assert has_element?(lv, "#settings-tabs #settings-tab-#{key}[aria-current=page]")
        refute has_element?(lv, "#main #settings-tabs")
        refute has_element?(lv, "#main h1", "Workspace settings")
        assert has_element?(lv, "#main h1#settings-section-title", title)
        assert has_element?(lv, "#breadcrumb-section[aria-current='page']", title)
        assert has_element?(lv, "aside#sidebar #nav-settings[aria-current=true]")
      end
    end

    test "Runs keeps what the job pruned beside the retention, read only",
         %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, settings_path(scope, "/runs"))

      assert has_element?(lv, "#settings-section-runs #retention-form")
      assert has_element?(lv, "#settings-section-runs #retention-pruned h2", "Pruned")
      refute has_element?(lv, "#retention-pruned form, #retention-pruned button")
    end

    @tag needs: :secrets
    test "Secrets and variables, and each of its pages, are the section's",
         %{conn: conn, scope: scope} do
      # The section is the page on both its tabs, Secrets and Variables, as the breadcrumb
      # says; it is the parent on a page under them.
      secrets_words =
        "A run receives these secrets when it starts. A change reaches the next run."

      variables_words =
        "A run receives these variables when it starts. A change reaches the next run."

      for {rest, current, words} <- [
            {"/secrets", "page", secrets_words},
            {"/variables", "page", variables_words},
            {"/secrets/new", "true", secrets_words},
            {"/variables/new", "true", variables_words}
          ] do
        {:ok, lv, _html} = live(conn, settings_path(scope, rest))

        assert has_element?(
                 lv,
                 "#settings-tabs #settings-tab-secrets[aria-current=#{current}]"
               ),
               rest

        assert has_element?(lv, "#not-on-runs", words)
      end
    end
  end
end

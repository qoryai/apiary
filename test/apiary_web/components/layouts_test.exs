defmodule ApiaryWeb.LayoutsTest do
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Phoenix.Component, only: [sigil_H: 2]
  import Apiary.AccountsFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.Organisations

  # A workspace's set-up is finished: a link to it leads to its first page.
  setup do
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
  end

  defmodule NoLimitSetUpFinished do
    # Nobody sets a pool's instance limit (`Apiary.EditionStubs.NoLimit`), and every
    # workspace's set-up is finished (`Apiary.EditionStubs.SetUpFinished`).
    defdelegate check(scope, action, subject), to: Apiary.EditionStubs.NoLimit
    defdelegate test_run_passed?(workspace), to: Apiary.EditionStubs.SetUpFinished
  end

  defp attribute(html, selector, name) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute(name)
    |> List.first()
  end

  # The words of the first element `selector` finds, its spaces collapsed.
  defp text(html, selector) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.take(1)
    |> Enum.map_join(&LazyHTML.text/1)
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # The breadcrumb's segments, each as its words: the items of its trail alone, not those
  # of the switcher the breadcrumb also holds, whose places and edition's entries
  # (`ApiaryWeb.Edition.switcher_entries/1`) are no segments.
  defp trail(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#breadcrumb ol.q-trail > li")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.replace(~r/[\s\/]+/, " ") |> String.trim()))
  end

  defp count(html, selector),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> Enum.count()

  defp before?(html, first, second) do
    {a, _} = :binary.match(html, first)
    {b, _} = :binary.match(html, second)
    a < b
  end

  describe "the app shell" do
    setup :register_and_log_in_user

    test "the top bar comes first and spans the window; the sidebar, then main, below it",
         %{conn: conn, scope: scope} do
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      assert has_element?(view, "#shell > header#top-bar[aria-label='Top bar']")
      assert before?(html, ~s(id="top-bar"), ~s(id="sidebar"))
      assert before?(html, ~s(id="sidebar"), ~s(id="main"))
      assert has_element?(view, "#shell-content > main#main")
      assert has_element?(view, "aside#sidebar[aria-label='Workspace'] nav[aria-label='Main']")
      assert has_element?(view, "aside#sidebar nav[aria-label='Record']")
    end

    test "the top bar: where the page is, the organisation first, Search or jump to, New, then the account menu",
         %{conn: conn, user: user, scope: scope} do
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      # No mark: Qory Apiary is the sidebar's foot. The bar starts with the organisation.
      refute has_element?(view, "#top-bar-home")
      refute has_element?(view, "#top-bar #brand-menu")

      # the breadcrumb: the organisation and the workspace, each a link to its home
      assert has_element?(
               view,
               "#top-bar nav#breadcrumb[aria-label='Where you are'] li:first-child a[href='/#{scope.organisation.slug}']",
               scope.organisation.name
             )

      assert before?(html, ~s(id="nav-drawer-open"), ~s(id="breadcrumb"))

      assert has_element?(
               view,
               "#breadcrumb a[href='#{workspace_path(scope)}']",
               scope.workspace.name
             )

      assert has_element?(
               view,
               "#top-bar button#palette-open[aria-controls='palette'][aria-keyshortcuts='Meta+K Control+K /']"
             )

      assert has_element?(view, "#top-bar #new-menu[phx-hook='Menu'] #new-menu-button")

      assert has_element?(
               view,
               "#top-bar #user-menu-button[aria-haspopup='menu'][aria-label='Account menu, #{user.email}']"
             )

      assert before?(html, ~s(id="breadcrumb"), ~s(id="palette-open"))
      assert before?(html, ~s(id="palette-open"), ~s(id="new-menu-button"))
      assert before?(html, ~s(id="new-menu-button"), ~s(id="user-menu-button"))

      # below 768 px the bar opens the drawer; the theme is in the account menu now
      assert has_element?(view, "#top-bar #nav-drawer-open[aria-label='Open menu'].md\\:hidden")
      refute has_element?(view, "#theme-menu-button")
    end

    @tag :feature_sets
    test "New offers what the reader may start here", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      # A workspace's keys are its nodes': New offers no access key of its own.
      refute has_element?(view, "#new-menu-key")
      refute render(view) =~ "New access key"

      assert has_element?(
               view,
               "#new-menu a#new-menu-invite[href='/#{scope.organisation.slug}/settings/people/invite']",
               "Invite people"
             )

      # A workspace's things, for an owner: a node, a node pool, a secret and a variable
      # (with the secrets feature), each its own form page.
      assert has_element?(
               view,
               "#new-menu-node[href='#{workspace_path(scope, "/machines/new")}']"
             )

      assert has_element?(
               view,
               "#new-menu-node_pool[href='#{workspace_path(scope, "/machines/new-pool")}']"
             )

      assert has_element?(
               view,
               "#new-menu-secret[href='#{workspace_path(scope, "/settings/secrets/new")}']"
             ) == Apiary.Features.on?(:secrets)

      assert has_element?(
               view,
               "#new-menu-variable[href='#{workspace_path(scope, "/settings/variables/new")}']"
             ) == Apiary.Features.on?(:secrets)

      assert before?(render(view), ~s(id="new-menu-node"), ~s(id="new-menu-invite"))

      # a member adds no node, no key and no secret, and invites nobody
      %{user: member} = member_fixture(scope, :member)
      {:ok, view, _html} = live(log_in_user(build_conn(), member), workspace_path(scope))
      refute has_element?(view, "#new-menu-invite")

      for key <- ~w(key node node_pool secret variable),
          do: refute(has_element?(view, "#new-menu-#{key}"), key)

      # an organisation's own page offers what the organisation holds: no key of a
      # workspace the page is not on
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/settings")
      assert has_element?(view, "#new-menu-invite")
      refute has_element?(view, "#new-menu-key")
      refute has_element?(view, "#new-menu-node")
    end

    test "New offers no pool to one an edition keeps a pool's limit from",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(NoLimitSetUpFinished)
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      assert has_element?(
               view,
               "#new-menu-node[href='#{workspace_path(scope, "/machines/new")}']"
             )

      refute has_element?(view, "#new-menu-node_pool")
    end

    test "the account menu: who you are, your settings and organisations, the theme, log out",
         %{conn: conn, user: user, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      assert has_element?(view, "#user-menu[phx-hook='Menu']")
      menu = view |> element("#user-menu ul[role='menu'][aria-label='Account']") |> render()

      # The email, then "Your personal account" beneath it (an account has no name), then
      # Settings, the account's own: GitHub's pattern. No level of the place.
      assert before?(menu, user.email, "Your personal account")
      assert has_element?(view, "#user-menu-account", "Your personal account")
      assert before?(menu, "Your personal account", "Settings")
      assert has_element?(view, "#user-menu-settings", "Settings")
      refute has_element?(view, "#user-menu-settings", "Your settings")
      refute menu =~ "Owner of"
      refute has_element?(view, "#user-menu-level")
      assert before?(menu, "Settings", "Your organisations")
      assert before?(menu, "Your organisations", "Theme")
      assert before?(menu, "Theme", "Log out")
      refute menu =~ "Switch organisation"

      # Nothing about Qory Apiary: that is the brand menu's, at the sidebar's foot.
      refute menu =~ "Docs"
      refute menu =~ "Qory Apiary"

      for id <- ~w(user-menu-docs user-menu-changelog user-menu-source user-menu-version),
          do: refute(has_element?(view, "##{id}"), id)

      # a keyboard open focuses the first item: it is the first focusable thing in the list
      assert has_element?(
               view,
               "#user-menu .dropdown-content li:nth-child(3) a#user-menu-settings[role='menuitem'][href='/users/settings']"
             )

      assert has_element?(
               view,
               "#user-menu a#user-menu-organisations[href='/users/organisations']"
             )

      # the theme: three options in a group, the root layout's script sets it
      for theme <- ~w(system light dark) do
        assert has_element?(
                 view,
                 "#user-menu [role='group'] button#theme-menu-#{theme}[role='menuitemradio'][data-phx-theme='#{theme}']"
               )
      end

      assert has_element?(
               view,
               "#user-menu a#user-menu-log-out[href='/users/log-out'][data-method='delete']"
             )
    end

    @tag needs: :security
    test "what the edition hides from the reader leaves the sidebar and New", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:security, :secrets])
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      assert has_element?(view, "#sidebar a#nav-runs")
      assert has_element?(view, "#new-menu-node")
      refute has_element?(view, "#nav-policy")

      for key <- ~w(rule integration secret variable),
          do: refute(has_element?(view, "#new-menu-#{key}"), key)
    end

    test "a member's account menu names the account, not the level", %{
      conn: _conn,
      scope: scope
    } do
      %{user: member} = member_fixture(scope, :member)
      conn = log_in_user(build_conn(), member)
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      assert has_element?(view, "#user-menu-account", "Your personal account")
      refute render(view) =~ "Member of #{scope.organisation.name}"
    end

    @tag :feature_sets
    test "a workspace's sidebar: its pages in groups, Settings at the foot, Qory Apiary, the fold",
         %{conn: conn, scope: scope} do
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      # The policy's entry is there only on an instance with the security policy.
      policy = if Apiary.Features.on?(:security), do: [policy: workspace_path(scope, "/policy")]

      for {key, href} <-
            [
              overview: workspace_path(scope),
              runs: workspace_path(scope, "/runs"),
              targets: workspace_path(scope, "/targets"),
              nodes: workspace_path(scope, "/machines"),
              network: workspace_path(scope, "/network")
            ] ++ List.wrap(policy) ++ [settings: workspace_path(scope, "/settings")] do
        assert has_element?(view, "#sidebar a#nav-#{key}[href='#{href}']"), "#{key}"
      end

      assert has_element?(view, "#nav-overview[aria-current='page']")
      assert before?(html, ~s(id="nav-group-home"), ~s(id="nav-group-record"))
      assert has_element?(view, "#nav-group-record #nav-runs")

      # Record: Runs, Targets, then the nodes they run on.
      assert has_element?(view, "#nav-group-record #nav-nodes")
      assert before?(html, ~s(id="nav-targets"), ~s(id="nav-nodes"))
      assert before?(html, ~s(id="nav-nodes"), ~s(id="nav-group-guard"))

      # Guard: Network access, then the rules that decide it.
      assert has_element?(view, "#nav-group-guard #nav-network")
      refute has_element?(view, "#nav-group-record #nav-network")

      if policy,
        do: assert(before?(html, ~s(id="nav-network"), ~s(id="nav-policy")))

      assert has_element?(view, ".q-sidebar-foot #nav-settings")

      # the organisation's pages and the pages of Settings are not a workspace's entries
      for key <- ~w(keys members activity organisation),
          do: refute(has_element?(view, "#nav-#{key}"), key)

      # The foot: Settings, then the Qory Apiary menu, opening upward, and the fold.
      assert has_element?(
               view,
               "#sidebar .q-sidebar-foot #brand-menu.dropdown-top[phx-hook='Menu'] button#brand-menu-button[aria-haspopup='menu']"
             )

      # The button names the edition and nothing else; the version is the Changelog
      # line's, faint at its right.
      product = ApiaryWeb.Edition.product_name()
      assert text(html, "#brand-menu-button") == product
      assert has_element?(view, "#brand-menu-button[aria-label='#{product} menu']")
      assert has_element?(view, "#brand-menu ul[role='menu'][aria-label='#{product}']")
      refute has_element?(view, "#brand-menu-button #brand-version")

      version = :apiary |> Application.spec(:vsn) |> List.to_string()

      assert has_element?(
               view,
               "#brand-menu-changelog #brand-version.q-brand-version[title='Version #{version}']",
               version
             )

      assert text(html, "#brand-menu-changelog") == "Changelog #{version}"

      assert has_element?(view, "#brand-menu a#brand-menu-docs[role='menuitem'][href='/docs']")
      # Instance settings is only for whoever may open a section of the Instance level.
      refute has_element?(view, "#brand-menu-instance")

      # Every instance's documentation has the release notes.
      assert has_element?(view, "#brand-menu a#brand-menu-changelog[href='/docs/changelog.html']")

      assert has_element?(
               view,
               "#brand-menu a#brand-menu-source[href='https://github.com/qoryai/apiary'][rel='noopener'][target='_blank']"
             )

      # The fold is an icon: its name in its label and its tooltip, and the [ key.
      assert has_element?(
               view,
               "#brand-foot button#sidebar-collapse[data-sidebar-collapse][aria-keyshortcuts='['][aria-label='Collapse sidebar'][data-tip='Collapse sidebar'][data-label-folded='Expand sidebar']"
             )

      refute has_element?(view, "#sidebar-collapse .q-nav-text, #sidebar-collapse kbd")
      assert before?(html, ~s(id="nav-settings"), ~s(id="brand-menu"))
      assert before?(html, ~s(id="brand-menu"), ~s(id="sidebar-collapse"))

      # The drawer's head is its close button; the mark is the foot's.
      assert has_element?(
               view,
               "#sidebar .q-drawer-head button[data-drawer-close][aria-label='Close menu']"
             )

      refute has_element?(view, "#sidebar .q-drawer-head svg:not(.hero-x-mark)")
    end

    test "a workspace's settings keep the workspace's sidebar, Settings current, and list their own sections only",
         %{conn: conn, scope: scope} do
      org = scope.organisation
      ws = scope.workspace
      {:ok, view, _html} = live(conn, ~p"/#{org}/#{ws}/settings/runs")

      # The sidebar is the workspace's, its Settings the current entry, as the page's
      # parent: the page is the second column's entry; nothing replaces it.
      assert has_element?(view, "aside#sidebar[aria-label='Workspace']")
      assert has_element?(view, "#nav-group-record #nav-runs:not([aria-current])")

      assert has_element?(
               view,
               ".q-sidebar-foot #nav-settings.q-nav-parent[aria-current='true']"
             )

      refute has_element?(view, "#nav-keys")
      refute has_element?(view, "#settings-back")

      # The page: the section is its one h1; the level leaves the page. The list of its
      # sections is the frame's second column, beside the sidebar and before the page, not
      # in it.
      assert has_element?(view, "#main h1#settings-section-title", "Runs")
      refute has_element?(view, "#main h1", "Workspace settings")

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#main h1")
             |> Enum.count() ==
               1

      refute has_element?(view, "#main #settings-tabs")

      for {key, href} <- [
            general: ~p"/#{org}/#{ws}/settings",
            people: ~p"/#{org}/#{ws}/settings/people",
            runs: ~p"/#{org}/#{ws}/settings/runs"
          ] do
        assert has_element?(
                 view,
                 "#shell-content > nav#settings-tabs.q-second a#settings-tab-#{key}[href='#{href}']"
               ),
               "#{key}"
      end

      # The column's heading names the level, the workspace beneath it, and names the
      # column's navigation: "Workspace settings", not "Settings".
      assert has_element?(
               view,
               "nav#settings-tabs[aria-labelledby='settings-tabs-heading'] #settings-tabs-heading",
               "Workspace settings"
             )

      assert has_element?(view, "#settings-tabs #settings-tabs-place", ws.name)
      assert has_element?(view, "#settings-tab-runs[aria-current='page']")
      refute has_element?(view, "#settings-tab-keys")

      # The drawer holds the sidebar alone: no copy of the sections.
      refute has_element?(view, "#drawer-sections")

      # No other kind of settings, no cross-link, and nothing that cannot be undone: the
      # workspace's People is its own, the organisation's is not in the list.
      refute has_element?(view, "#settings-tab-organisation, #settings-tab-audit_log")
      refute has_element?(view, "#settings-tabs a[href='/#{org.slug}/settings/people']")
      refute has_element?(view, "#settings-tabs a[href='/#{org.slug}/settings']")
      refute has_element?(view, "#settings-tabs a[href='/users/settings']")
      refute has_element?(view, "#settings-tabs a[href$='/danger']")
      refute render(view) =~ "Elsewhere"

      # The breadcrumb: the organisation, the workspace, Workspace settings leading to its
      # General, then the section, the page.
      assert has_element?(view, "#breadcrumb a[href='#{workspace_path(scope)}']", ws.name)

      assert has_element?(
               view,
               "#breadcrumb a#breadcrumb-settings[href='/#{org.slug}/#{ws.slug}/settings']:not([aria-current])",
               "Workspace settings"
             )

      assert has_element?(
               view,
               "#breadcrumb span#breadcrumb-section[aria-current='page']",
               "Runs"
             )

      assert tl(trail(render(view))) == [ws.name, "Workspace settings", "Runs"]

      # The sidebar's foot names its level.
      assert has_element?(view, ".q-sidebar-foot #nav-settings .q-nav-text", "Workspace settings")

      # The browser title, the most specific first.
      assert page_title(view) ==
               "Runs · Workspace settings · #{ws.name} · #{org.name} · Qory Apiary"
    end

    test "an organisation's settings keep the organisation's sidebar and list their own sections",
         %{conn: conn, scope: scope} do
      org = scope.organisation

      for path <- [~p"/#{org}/settings", ~p"/#{org}/settings/people"] do
        {:ok, view, _html} = live(conn, path)

        assert has_element?(view, "aside#sidebar[aria-label='Organisation']")
        refute has_element?(view, "#sidebar #nav-activity")

        assert has_element?(
                 view,
                 ".q-sidebar-foot a#nav-organisation[href='/#{org.slug}/settings'][aria-current='true']"
               )

        for key <- ~w(overview runs network policy settings members),
            do: refute(has_element?(view, "#nav-#{key}"), "#{path} #{key}")

        refute has_element?(view, "#main h1", "Organisation settings")

        assert has_element?(
                 view,
                 "#settings-tabs #settings-tabs-heading",
                 "Organisation settings"
               )

        assert has_element?(view, "#settings-tabs #settings-tabs-place", org.name)

        assert has_element?(
                 view,
                 ".q-sidebar-foot #nav-organisation .q-nav-text",
                 "Organisation settings"
               )

        for key <- ~w(organisation people workspaces),
            do: assert(has_element?(view, "#settings-tabs #settings-tab-#{key}"), key)

        refute has_element?(
                 view,
                 "#settings-tab-general, #settings-tab-keys, #settings-tab-danger, #settings-tab-audit_log"
               )

        # the breadcrumb names the organisation, no workspace, then Organisation settings
        # and the section
        assert has_element?(view, "#breadcrumb", org.name)
        refute has_element?(view, "#breadcrumb a[href='#{workspace_path(scope)}']")

        assert has_element?(
                 view,
                 "#breadcrumb a#breadcrumb-settings[href='/#{org.slug}/settings']",
                 "Organisation settings"
               )

        section = if path =~ "people", do: "People", else: "General"
        assert has_element?(view, "#breadcrumb-section[aria-current='page']", section)
        assert has_element?(view, "#main h1#settings-section-title", section)
        assert tl(trail(render(view))) == ["Organisation settings", section]

        assert page_title(view) ==
                 "#{section} · Organisation settings · #{org.name} · Qory Apiary"
      end
    end

    test "an organisation's page shows the organisation's sidebar", %{conn: conn, scope: scope} do
      for {path, current} <- [
            {~p"/#{scope.organisation}", "nav-organisation_overview"},
            {~p"/#{scope.organisation}/audit-log", "nav-audit_log"}
          ] do
        {:ok, view, _html} = live(conn, path)

        assert has_element?(view, "aside#sidebar[aria-label='Organisation']")
        assert has_element?(view, "##{current}[aria-current='page']")

        # The audit log is an entry of the sidebar, beside the overview.
        assert has_element?(
                 view,
                 "#nav-group-home #nav-audit_log[href='/#{scope.organisation.slug}/audit-log']"
               )

        refute has_element?(view, "#sidebar #nav-activity")

        assert has_element?(
                 view,
                 ".q-sidebar-foot a#nav-organisation[href='/#{scope.organisation.slug}/settings']"
               )

        for key <- ~w(overview runs network policy settings members),
            do: refute(has_element?(view, "#nav-#{key}"), "#{path} #{key}")

        # the breadcrumb names the organisation and no workspace
        assert has_element?(view, "#breadcrumb", scope.organisation.name)
        refute has_element?(view, "#breadcrumb a[href='#{workspace_path(scope)}']")
      end
    end

    test "a person's own page keeps the workspace's sidebar, and their sections are the second column",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/users/settings")

      # The sidebar is the one they came from: the workspace's, nothing current in it.
      assert has_element?(view, "aside#sidebar[aria-label='Workspace']")
      assert has_element?(view, "#sidebar #nav-runs[href='#{workspace_path(scope, "/runs")}']")
      refute has_element?(view, "#sidebar [aria-current='page']")
      refute has_element?(view, "#sidebar #nav-group-account")

      # Their sections, the second column, under Your settings.
      assert has_element?(
               view,
               "#shell-content > nav#nav-group-account.q-second[aria-labelledby='nav-group-account-heading']"
             )

      assert has_element?(view, "#nav-group-account-heading", "Your settings")

      assert has_element?(
               view,
               "#nav-group-account #nav-user_settings[href='/users/settings'][aria-current='page']"
             )

      assert has_element?(view, "#nav-user_preferences[href='/users/settings/preferences']")
      assert has_element?(view, "#nav-user_organisations[href='/users/organisations']")

      # The sidebar's foot is the workspace's, named after its level, and not current.
      assert has_element?(
               view,
               ".q-sidebar-foot #nav-settings:not([aria-current]) .q-nav-text",
               "Workspace settings"
             )

      # Profile is Account; the drawer has no copy of the sections.
      assert has_element?(view, "#nav-user_settings", "Account")
      refute has_element?(view, "#drawer-sections")

      # No other kind of settings, and no list in the page.
      refute has_element?(view, "#settings-tabs, #settings-back")
      assert has_element?(view, "#main h1", "Account")
      assert has_element?(view, "#breadcrumb a[href='/users/settings']", "Your settings")
      assert has_element?(view, "#breadcrumb [aria-current='page']", "Account")
      refute has_element?(view, "#breadcrumb-settings")
      refute render(view) =~ "Profile"
      assert page_title(view) == "Account · Your settings · Qory Apiary"
    end

    test "one place: the breadcrumb's segments are links, with no menu", %{
      conn: conn,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      case {ApiaryWeb.Edition.switcher_entries(scope),
            ApiaryWeb.Edition.workspace_switcher_entries(scope)} do
        {[], []} ->
          assert has_element?(view, "#breadcrumb #organisation-block", scope.organisation.name)
          refute has_element?(view, "#breadcrumb-menus, #organisation-menu, #workspace-menu")
          refute has_element?(view, "#breadcrumb button, #drawer-place")

        {entries, workspace_entries} ->
          refute has_element?(view, "#organisation-block")

          for entry <- entries do
            assert has_element?(view, "#organisation-menu a#organisation-menu-#{entry.key}")
          end

          for entry <- workspace_entries do
            assert has_element?(view, "#workspace-menu a#workspace-menu-#{entry.key}")
          end
      end
    end

    test "the breadcrumb's segments are its trail's, whatever the menus beside them list",
         %{conn: conn, user: user, scope: scope} do
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)

      ws = scope.workspace
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{ws}/settings/runs")
      html = render(view)

      # The menu's places are items inside the breadcrumb too, and no segment of it.
      assert has_element?(view, "#breadcrumb #organisation-menu li")

      assert html |> LazyHTML.from_fragment() |> LazyHTML.query("#breadcrumb li") |> Enum.count() >
               length(trail(html))

      assert tl(trail(html)) == [ws.name, "Workspace settings", "Runs"]
    end

    test "with several places the organisation's chevron opens the organisation menu: the organisations, and the workspaces of the one pointed at",
         %{conn: conn, user: user, scope: scope} do
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)
      org = scope.organisation.slug
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      refute has_element?(view, "#organisation-block")

      assert has_element?(
               view,
               "#breadcrumb #breadcrumb-menus[phx-hook='Switcher'][data-page-base='#{workspace_path(scope)}']"
             )

      # Each chevron controls its own menu; this organisation has no other workspace, so
      # the workspace has one only where the edition gives its menu an entry.
      assert has_element?(
               view,
               "button#organisation-menu-button[aria-controls='organisation-menu'][aria-expanded='false']"
             )

      case ApiaryWeb.Edition.workspace_switcher_entries(scope) do
        [] ->
          refute has_element?(view, "#workspace-menu-button, #workspace-menu")

        entries ->
          assert has_element?(
                   view,
                   "button#workspace-menu-button[aria-controls='workspace-menu'][aria-expanded='false']"
                 )

          assert has_element?(view, "#workspace-menu[role='group'][hidden]")

          for entry <- entries do
            assert has_element?(view, "#workspace-menu a#workspace-menu-#{entry.key}")
          end
      end

      assert has_element?(
               view,
               "#organisation-menu[role='group'][aria-label='Switch organisation'][hidden]"
             )

      assert has_element?(
               view,
               "#organisation-menu input#organisation-menu-search[aria-label='Find an organisation or workspace'][placeholder='Find an organisation or workspace…']"
             )

      # What the search leaves is said in a status line the Switcher hook fills.
      assert has_element?(
               view,
               "#organisation-menu p#organisation-menu-status[role='status'][data-none='No organisation or workspace matches.'][data-one='1 organisation matches.'][data-other='%{count} organisations match.']"
             )

      # No form, and no Recent.
      refute has_element?(view, "#organisation-menu form, #organisation-menu-recent")
      refute text(html, "#organisation-menu") =~ "Recent"

      # The left panel: each organisation a link to it, which lands in the workspace last
      # used there, at the section the reader is on, the current one marked and pointed at.
      assert has_element?(
               view,
               "#organisation-menu-places li[data-org='#{org}'] a#switch-#{org}[aria-current='true'][href='/#{org}/-/switch/runs']",
               scope.organisation.name
             )

      assert has_element?(
               view,
               "#organisation-menu-places a#switch-#{other.organisation.slug}:not([aria-current])[href='/#{other.organisation.slug}/-/switch/runs']",
               other.organisation.name
             )

      # A name cut to the panel keeps the whole of it in its title.
      assert has_element?(
               view,
               ~s{a#switch-#{other.organisation.slug} .truncate[title="#{other.organisation.name}"]}
             )

      # Its ›, which shows its workspaces in the right panel.
      for {organisation, expanded} <- [
            {scope.organisation, "true"},
            {other.organisation, "false"}
          ] do
        assert has_element?(
                 view,
                 "li[data-org='#{organisation.slug}'] button[data-show][aria-label='Show the workspaces of #{organisation.name}'][aria-controls='organisation-menu-workspaces'][aria-expanded='#{expanded}']"
               )
      end

      # The right panel: the workspaces of each organisation under its own heading, the
      # pointed one's shown, each a link at the section the reader is on.
      assert has_element?(
               view,
               "#organisation-menu-workspaces section#organisation-menu-of-#{org}:not([hidden]) h3",
               "Workspaces of #{scope.organisation.name}"
             )

      assert has_element?(
               view,
               "#organisation-menu-of-#{org} ul[aria-labelledby='organisation-menu-heading-#{org}'] a#switch-#{org}_#{scope.workspace.slug}[aria-current='true'][href='#{workspace_path(scope, "/switch/runs")}']"
             )

      assert has_element?(
               view,
               "#organisation-menu-of-#{other.organisation.slug}[hidden] a#switch-#{other.organisation.slug}_#{other.workspace.slug}:not([aria-current])[href='#{workspace_path(other, "/switch/runs")}']"
             )

      # A phone's way back from the workspaces.
      assert has_element?(
               view,
               "#organisation-menu-workspaces button[data-back]",
               "Organisations"
             )

      assert has_element?(
               view,
               "#organisation-menu .q-switcher-foot a#organisation-menu-organisations[href='/users/organisations']"
             )

      for entry <- ApiaryWeb.Edition.switcher_entries(scope) do
        assert has_element?(
                 view,
                 "#organisation-menu .q-switcher-foot a#organisation-menu-#{entry.key}"
               )
      end
    end

    test "the workspace's chevron opens the workspace menu: only this organisation's workspaces",
         %{conn: conn, user: user, scope: scope} do
      platform = workspace_fixture(scope.organisation, "Platform")
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)
      org = scope.organisation.slug

      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines")

      assert has_element?(
               view,
               "button#workspace-menu-button[aria-controls='workspace-menu'][aria-expanded='false']"
             )

      assert has_element?(
               view,
               "#workspace-menu[role='group'][aria-label='Switch workspace'][hidden]"
             )

      assert has_element?(
               view,
               "#workspace-menu input#workspace-menu-search[aria-label='Find a workspace'][placeholder='Find a workspace…']"
             )

      assert has_element?(
               view,
               "#workspace-menu h3#workspace-menu-heading",
               "Workspaces of #{scope.organisation.name}"
             )

      assert has_element?(
               view,
               "#workspace-menu p#workspace-menu-status[role='status'][data-none='No workspace matches.'][data-one='1 workspace matches.'][data-other='%{count} workspaces match.']"
             )

      assert has_element?(
               view,
               "#workspace-menu p#workspace-menu-empty[hidden]",
               "No workspace matches."
             )

      # The organisation's two workspaces, by name, the current one marked, each a link at
      # the section the reader is on; no other organisation's.
      links =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(
          "#workspace-menu ul[aria-labelledby='workspace-menu-heading'] a[data-switch]"
        )

      assert links |> Enum.map(&String.trim(LazyHTML.text(&1))) ==
               Enum.sort_by([scope.workspace.name, platform.name], &String.downcase/1)

      assert Enum.all?(LazyHTML.attribute(links, "href"), &String.starts_with?(&1, "/#{org}/"))

      assert has_element?(
               view,
               "#workspace-menu a#workspace-menu-switch-#{scope.workspace.slug}[aria-current='true'][href='#{workspace_path(scope, "/switch/nodes")}']"
             )

      assert has_element?(
               view,
               "#workspace-menu a#workspace-menu-switch-#{platform.slug}:not([aria-current])[href='/#{org}/#{platform.slug}/switch/nodes']"
             )

      assert has_element?(
               view,
               ~s{a#workspace-menu-switch-#{platform.slug} .truncate[title="#{platform.name}"]}
             )

      refute text(html, "#workspace-menu") =~ other.organisation.name

      # Its foot holds the edition's entries for it, and is absent without one.
      case ApiaryWeb.Edition.workspace_switcher_entries(scope) do
        [] ->
          refute has_element?(view, "#workspace-menu .q-switcher-foot")

        entries ->
          for entry <- entries do
            assert has_element?(
                     view,
                     "#workspace-menu .q-switcher-foot a#workspace-menu-#{entry.key}"
                   )
          end
      end

      # The organisation menu lists them too, under the organisation pointed at.
      assert has_element?(
               view,
               "#organisation-menu-of-#{org} #switch-#{org}_#{scope.workspace.slug}"
             )

      assert has_element?(view, "#organisation-menu-of-#{org} #switch-#{org}_#{platform.slug}")

      assert has_element?(
               view,
               ~s{#switch-#{org}_#{platform.slug} .truncate[title="#{platform.name}"]}
             )

      assert has_element?(
               view,
               "#organisation-menu-of-#{other.organisation.slug} #switch-#{other.organisation.slug}_#{other.workspace.slug}"
             )
    end

    test "on a phone the drawer's head opens the organisation menu and the workspace menu, which the bar's segments do not show",
         %{conn: conn, user: user, scope: scope} do
      workspace_fixture(scope.organisation, "Research")
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      # Below 768 px the bar names the page alone: the organisation's and the workspace's
      # segments, chevrons and all, are leading ones, which a phone's bar hides.
      assert has_element?(view, "#breadcrumb li.q-trail-lead #organisation-menu-button")
      assert has_element?(view, "#breadcrumb li.q-trail-lead #workspace-menu-button")

      # The drawer's head holds them, shown below 768 px only, nothing around them hidden.
      assert has_element?(view, "#sidebar .q-drawer-head #drawer-place[class~='md:hidden']")

      for hidden <- ["[hidden]", "[class~='hidden']", "[class~='max-md:hidden']"] do
        refute has_element?(view, "#sidebar #{hidden} #drawer-place")
      end

      # Each closes the drawer and opens the bar's menu as the sheet under the bar; Escape
      # closes the menu and gives the focus to the bar's menu button.
      assert has_element?(
               view,
               "#drawer-place button#drawer-organisation-menu-button[data-switcher-open][data-switcher-back='nav-drawer-open'][aria-controls='organisation-menu'][aria-expanded='false'][aria-label='Switch organisation, current: #{scope.organisation.name}']",
               scope.organisation.name
             )

      assert has_element?(
               view,
               "#drawer-place button#drawer-workspace-menu-button[data-switcher-open][data-switcher-back='nav-drawer-open'][aria-controls='workspace-menu'][aria-expanded='false'][aria-label='Switch workspace, current: #{scope.workspace.name}']",
               scope.workspace.name
             )

      # Each name cut to the drawer's head keeps the whole of it in its title.
      assert has_element?(
               view,
               ~s{#drawer-organisation-menu-button .truncate[title="#{scope.organisation.name}"]}
             )

      assert has_element?(
               view,
               ~s{#drawer-workspace-menu-button .truncate[title="#{scope.workspace.name}"]}
             )

      assert has_element?(
               view,
               "#top-bar #breadcrumb-menus[phx-hook='Switcher'] #organisation-menu"
             )

      assert has_element?(view, "#top-bar #breadcrumb-menus[phx-hook='Switcher'] #workspace-menu")
      assert has_element?(view, "button#nav-drawer-open[data-drawer-open][class~='md:hidden']")

      # The organisation comes first, then the workspace, then the close button.
      html = render(view)

      assert before?(
               html,
               ~s(id="drawer-organisation-menu-button"),
               ~s(id="drawer-workspace-menu-button")
             )

      assert before?(html, ~s(id="drawer-workspace-menu-button"), "data-drawer-close")

      # An organisation's own page has no workspace, so no workspace menu.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/settings/people")
      assert has_element?(view, "#drawer-place #drawer-organisation-menu-button")
      refute has_element?(view, "#drawer-workspace-menu-button")
    end

    test "the organisation menu lists the organisations by name, and one that reaches no workspace as plain words",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      [own] = :sys.get_state(view.pid).socket.assigns.memberships

      # Two more memberships, made up: Beta reaches no workspace, Alpha one.
      made_up = fn name, workspaces ->
        id = Ecto.UUID.generate()
        slug = name |> String.downcase() |> String.replace(" ", "-")

        %{
          own
          | id: Ecto.UUID.generate(),
            organisation_id: id,
            organisation: %{own.organisation | id: id, name: name, slug: slug},
            workspaces: workspaces
        }
      end

      alpha = made_up.("Alpha Org", [%{scope.workspace | id: Ecto.UUID.generate()}])
      beta = made_up.("Beta Org", [])
      assigns = %{scope: scope, memberships: [own, beta, alpha]}

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app
          flash={%{}}
          current_scope={@scope}
          memberships={@memberships}
          place={:workspace}
          nav={:overview}
        >
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      names =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#organisation-menu-places li[data-org] > a > span.truncate")
        |> Enum.map(&String.trim(LazyHTML.text(&1)))

      assert names ==
               Enum.sort_by(
                 ["Alpha Org", "Beta Org", scope.organisation.name],
                 &String.downcase/1
               )

      assert text(html, "#organisation-menu-of-beta-org") ==
               "Workspaces of Beta Org No workspace yet"

      assert count(html, "#organisation-menu-of-beta-org a") == 0
      # Beta's own row still leads to it, which says so.
      assert attribute(html, "a#switch-beta-org", "href") == "/beta-org/-/switch/overview"
    end

    test "the menus' ids are unique, whatever the slugs they are made of", %{
      conn: conn,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      [own] = :sys.get_state(view.pid).socket.assigns.memberships

      # alpha's workspace prod beside the organisation alpha-prod, and alpha-heading: each
      # pair of slugs that joined with a hyphen would read the same.
      made_up = fn slug, workspaces ->
        id = Ecto.UUID.generate()

        %{
          own
          | id: Ecto.UUID.generate(),
            organisation_id: id,
            organisation: %{own.organisation | id: id, name: slug, slug: slug},
            workspaces:
              for(
                w <- workspaces,
                do: %{scope.workspace | id: Ecto.UUID.generate(), name: w, slug: w}
              )
        }
      end

      own = %{
        own
        | workspaces: [
            scope.workspace,
            %{scope.workspace | id: Ecto.UUID.generate(), name: "heading", slug: "heading"}
          ]
      }

      memberships = [
        own,
        made_up.("alpha", ["prod"]),
        made_up.("alpha-prod", ["x"]),
        made_up.("alpha-heading", [])
      ]

      assigns = %{scope: scope, memberships: memberships}

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app
          flash={%{}}
          current_scope={@scope}
          memberships={@memberships}
          place={:workspace}
          nav={:overview}
        >
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      ids =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[id]")
        |> LazyHTML.attribute("id")

      assert "switch-alpha_prod" in ids
      assert "switch-alpha-prod" in ids
      assert "organisation-menu-of-alpha-heading" in ids
      assert "organisation-menu-heading-alpha" in ids
      assert "workspace-menu-switch-heading" in ids
      assert ids -- Enum.uniq(ids) == []
    end

    test "a link leads through the switch at the section the reader is on; from an organisation's page, to the workspace's overview",
         %{conn: conn, user: user, scope: scope} do
      other = sign_up_fixture()
      %{token: token} = invitation_fixture(other.scope, %{"email" => user.email})
      {:ok, _membership} = Organisations.accept_invitation(user, token)
      ws = "#organisation-menu a#switch-#{other.organisation.slug}_#{other.workspace.slug}"
      org = "#organisation-menu a#switch-#{other.organisation.slug}"

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines")
      assert has_element?(view, "#{ws}[href='#{workspace_path(other, "/switch/nodes")}']")
      assert has_element?(view, "#{org}[href='/#{other.organisation.slug}/-/switch/nodes']")

      # An organisation's page names no workspace: the hook writes no page, and the link
      # lands on the workspace's overview.
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/settings/people")
      refute has_element?(view, "#breadcrumb-menus[data-page-base]")
      href = attribute(html, ws, "href")
      assert href =~ ~r{^#{workspace_path(other, "/switch/")}}
      assert redirected_to(get(conn, href)) == workspace_path(other)

      # the workspace's page opens it, and the session remembers it for `/`
      conn = get(conn, workspace_path(other, "/machines"))
      assert html_response(conn, 200) =~ other.organisation.name
      assert redirected_to(get(recycle(conn), ~p"/")) == workspace_path(other)
    end

    test "the palette asks the page's scope", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      assert has_element?(
               view,
               "dialog#palette[phx-hook='Palette'][phx-update='ignore'][data-url='#{workspace_path(scope, "/jump")}']"
             )

      assert has_element?(
               view,
               "#palette input#palette-input[role='combobox'][aria-controls='palette-results']"
             )

      assert has_element?(view, "#palette #palette-results[role='listbox']")

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/audit-log")
      assert has_element?(view, "dialog#palette[data-url='/#{scope.organisation.slug}/jump']")

      # A person's own page shows the workspace's sidebar: the palette asks that workspace,
      # as the frame shows, not the organisation.
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      assert has_element?(view, "aside#sidebar[aria-label='Workspace']")
      assert has_element?(view, "dialog#palette[data-url='#{workspace_path(scope, "/jump")}']")
    end

    test "every menu of the frame and of a list's filters has a trigger the Menu hook finds",
         %{conn: conn, scope: scope} do
      js = File.read!(Path.expand("../../../assets/js/hooks/menu.js", __DIR__))
      [_, trigger] = Regex.run(~r/export const TRIGGER = "([^"]+)"/, js)

      for path <- [
            ~p"/#{scope.organisation}/audit-log",
            ~p"/#{scope.organisation}/#{scope.workspace}/runs",
            ~p"/#{scope.organisation}/#{scope.workspace}/network"
          ] do
        {:ok, view, _html} = live(conn, path)
        doc = view |> render() |> LazyHTML.from_fragment()
        menus = doc |> LazyHTML.query("[phx-hook=Menu]") |> Enum.to_list()
        assert menus != [], path

        for menu <- menus do
          [id] = LazyHTML.attribute(menu, "id")
          found = menu |> LazyHTML.query(trigger) |> Enum.take(1)
          # The first match is the menu's own button, which says whether it is open.
          assert [[button_id]] = Enum.map(found, &LazyHTML.attribute(&1, "id")), "#{path} #{id}"
          assert button_id == "#{id}-button", "#{path} #{id}"
          assert [_] = Enum.flat_map(found, &LazyHTML.attribute(&1, "aria-expanded"))
        end
      end

      # The audit log's chips are among them: disclosures, found by aria-controls.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/audit-log")

      assert has_element?(
               view,
               "#filter-action[phx-hook=Menu] #filter-action-button[aria-controls][aria-expanded]"
             )
    end

    test "the organisation's notices describe the title that takes the focus", %{
      conn: conn,
      scope: scope
    } do
      # Above the page, in a box of no size of their own, named for the script.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      assert has_element?(view, "#main > .q-page > div > #shell-notices.contents")

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/settings")
      assert has_element?(view, "#shell-notices")

      # A person's own pages carry none.
      {:ok, view, _html} = live(conn, ~p"/users/settings")
      refute has_element?(view, "#shell-notices")
    end

    test "a page's own segments end the breadcrumb, the last one the page", %{
      conn: conn,
      scope: scope
    } do
      run = Apiary.RunListFixtures.started_run(scope, Apiary.RunListFixtures.shop())

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert has_element?(view, "#breadcrumb a[href='#{workspace_path(scope, "/runs")}']", "Runs")
      assert has_element?(view, "#breadcrumb [aria-current='page']", "Run #{run.number}")
      assert has_element?(view, "#nav-runs[aria-current='page']")
    end

    test "a phone's bar keeps a page's parent, a link back, in the one breadcrumb", %{
      conn: conn,
      scope: scope
    } do
      run = Apiary.RunListFixtures.started_run(scope, Apiary.RunListFixtures.shop())
      runs = workspace_path(scope, "/runs")

      # A run: Runs is its parent, marked to stay on a phone, with the back chevron.
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      html = render(view)
      assert has_element?(view, "#breadcrumb li.q-trail-up a[href='#{runs}'] .q-trail-back")
      assert has_element?(view, "#breadcrumb li.q-trail-up", "Runs")
      assert count(html, "#breadcrumb li.q-trail-up") == 1
      # One trail: the parent is an item of the one breadcrumb, not a second link to it.
      assert count(html, "nav#breadcrumb") == 1
      assert count(html, "#top-bar a[href='#{runs}']") == 1

      # A section's own page has no parent to keep.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      refute has_element?(view, "#breadcrumb .q-trail-up")
      refute has_element?(view, "#breadcrumb .q-trail-back")

      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/settings/runs")
      refute has_element?(view, "#breadcrumb .q-trail-up")

      # A page under a settings section: the frame's section is the parent.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/settings/people/invite")
      assert has_element?(view, "#breadcrumb li.q-trail-up a#breadcrumb-section .q-trail-back")
    end

    test "the page title carries the product name as its suffix", %{conn: conn, scope: scope} do
      {:ok, _view, html} = live(conn, ~p"/#{scope.organisation}/settings/people")
      name = Regex.escape(scope.organisation.name)

      assert html =~
               ~r{<title[^>]*>\s*People · Organisation settings · #{name} · Qory Apiary\s*</title>}
    end
  end

  describe "the pinned targets" do
    test "a workspace's sidebar lists the targets the counts carry, and nothing without them" do
      %{scope: scope} = sign_up_fixture()

      shop = Ecto.UUID.generate()
      api = Ecto.UUID.generate()

      pins = [
        %{
          id: shop,
          public_id: "tg_0000000000000001",
          system: "github.example",
          path: "acme/shop",
          shared: true
        },
        %{
          id: api,
          public_id: "tg_0000000000000002",
          system: "github.example",
          path: "acme/api",
          shared: false
        }
      ]

      html = shell(scope, :runs, %{pins: pins})
      assert html =~ ~s(id="nav-group-pinned")
      assert html =~ ~s(id="nav-pin-#{shop}")
      # A pin's address is its public id; its name its path, with its system only where
      # the path is shared.
      assert html =~ ~s(href="#{workspace_path(scope, "/targets/tg_0000000000000002")}")
      assert html =~ ~s(href="#{workspace_path(scope, "/targets/tg_0000000000000001")}")
      assert before?(html, "acme/shop", "acme/api")
      # The system shows where the same path is in another system, and nowhere else.
      assert html =~ ~r{q-nav-pin-sys"><bdi[^>]*>github.example</bdi>/</span><bdi[^>]*>acme/shop}
      refute html =~ ~r{q-nav-pin-sys"><bdi[^>]*>github.example</bdi>/</span><bdi[^>]*>acme/api}

      refute shell(scope, :runs, %{}) =~ "nav-group-pinned"
      # an organisation's page lists none
      refute shell(scope, :activity, %{pins: pins}) =~ "nav-group-pinned"
    end

    defp shell(scope, nav, counts) do
      assigns = %{scope: scope, nav: nav, counts: counts}

      ~H"""
      <ApiaryWeb.Layouts.app flash={%{}} current_scope={@scope} nav={@nav} counts={@counts}>
        <p>page</p>
      </ApiaryWeb.Layouts.app>
      """
      |> rendered_to_string()
    end
  end

  describe "the connected applications" do
    setup :register_and_log_in_user

    test "are links at the sidebar's foot, above the settings, on a workspace's and an organisation's pages",
         %{conn: conn, scope: %{organisation: organisation, workspace: workspace}} do
      application =
        Apiary.ConnectedApplicationsFixtures.stored_application_fixture(%{name: "Reports"})

      link = "#sidebar .q-sidebar-foot > a#nav-application-#{application.id}"
      href = Apiary.ConnectedApplications.link(application, organisation)

      for path <- [~p"/#{organisation}/#{workspace}", ~p"/#{organisation}"] do
        {:ok, view, html} = live(conn, path)

        assert text(html, link) == "Reports"
        assert attribute(html, link, "href") == href
        # Whole on hover where a long name is cut.
        assert attribute(html, link, "data-title") == "Reports"
        # In the same tab.
        refute has_element?(view, link <> "[target]")
        assert has_element?(view, link <> " + a#nav-settings, " <> link <> " ~ a.q-nav-item")
      end
    end

    test "are not there without one, nor in a person's sidebar", %{conn: conn, scope: scope} do
      Apiary.ConnectedApplicationsFixtures.delete_applications()
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
      refute has_element?(view, "[id^='nav-application-']")

      application = Apiary.ConnectedApplicationsFixtures.stored_application_fixture()
      counts = %{applications: [application]}
      person = %{scope | organisation: nil, workspace: nil}
      assert shell(scope, :runs, counts) =~ "nav-application-"
      refute shell(person, :user_organisations, counts) =~ "nav-application-"
    end
  end

  describe "narrowing, carried by the sidebar" do
    @tg_a "tg_0123456789abcdef"
    @tg_b "tg_ghjkmnpqrstvwxyz"

    setup do
      %{scope: sign_up_fixture().scope}
    end

    @tag :feature_sets
    test "on Runs narrowed to a target, Runs and Network access carry it; every other entry links plainly",
         %{scope: scope} do
      narrowed = %{target: [@tg_a], system: nil, path: "acme/shop"}

      for nav <- [:runs, :network] do
        html = narrowed_shell(scope, nav, narrowed)

        assert attribute(html, "#nav-runs", "href") ==
                 workspace_path(scope, "/runs?target=#{@tg_a}")

        assert attribute(html, "#nav-network", "href") ==
                 workspace_path(scope, "/network?target=#{@tg_a}")

        assert attribute(html, "#nav-runs", "aria-label") == "Runs, narrowed to acme/shop"
        assert attribute(html, "#nav-runs", "title") == "Runs, narrowed to acme/shop"
        assert attribute(html, "#nav-runs", "data-title") == "Runs, narrowed to acme/shop"

        assert attribute(html, "#nav-network", "aria-label") ==
                 "Network access, narrowed to acme/shop"

        for {key, path} <- [overview: "", targets: "/targets", settings: "/settings"] do
          assert attribute(html, "#nav-#{key}", "href") == workspace_path(scope, path)
          assert attribute(html, "#nav-#{key}", "aria-label") == nil
        end

        if Apiary.Features.on?(:security),
          do: assert(attribute(html, "#nav-policy", "href") == workspace_path(scope, "/policy"))
      end
    end

    test "the system is named only where two systems share the path; the ids are carried",
         %{scope: scope} do
      shared = %{target: [@tg_b], system: "gitlab.example", path: "acme/shop"}
      html = narrowed_shell(scope, :runs, shared)

      assert attribute(html, "#nav-network", "href") ==
               workspace_path(scope, "/network?target=#{@tg_b}")

      assert attribute(html, "#nav-network", "aria-label") ==
               "Network access, narrowed to gitlab.example/acme/shop"

      # The targets of one path on two systems, named by the path, carried by their ids.
      both = %{target: [@tg_a, @tg_b], system: nil, path: "acme/shop"}
      html = narrowed_shell(scope, :network, both)

      assert attribute(html, "#nav-runs", "href") ==
               workspace_path(scope, "/runs?target=#{@tg_a}%2C#{@tg_b}")

      assert attribute(html, "#nav-runs", "aria-label") == "Runs, narrowed to acme/shop"
    end

    test "nothing carries on any other page, or without a target", %{scope: scope} do
      narrowed = %{target: [@tg_a], system: nil, path: "acme/shop"}

      for nav <- [:overview, :targets, :policy, :settings] do
        html = narrowed_shell(scope, nav, narrowed)
        assert attribute(html, "#nav-runs", "href") == workspace_path(scope, "/runs"), "#{nav}"
        assert attribute(html, "#nav-network", "href") == workspace_path(scope, "/network")
        assert attribute(html, "#nav-runs", "aria-label") == nil
      end

      html = narrowed_shell(scope, :runs, nil)
      assert attribute(html, "#nav-network", "href") == workspace_path(scope, "/network")

      assert ApiaryWeb.Narrowing.carried(nil, nil) == nil
      assert ApiaryWeb.Narrowing.carried(nil, :none) == nil
    end

    test "a typed name that names no target is carried as the query keeps it", %{scope: scope} do
      narrowed = ApiaryWeb.Narrowing.carried(nil, {:name, "acme/nowhere"})
      html = narrowed_shell(scope, :runs, narrowed)

      assert attribute(html, "#nav-network", "href") ==
               workspace_path(scope, "/network?q=target%3Aacme%2Fnowhere")

      assert attribute(html, "#nav-network", "aria-label") ==
               "Network access, narrowed to acme/nowhere"
    end

    defp narrowed_shell(scope, nav, narrowed) do
      assigns = %{scope: scope, nav: nav, narrowed: narrowed}

      ~H"""
      <ApiaryWeb.Layouts.app
        flash={%{}}
        current_scope={@scope}
        nav={@nav}
        counts={%{}}
        narrowed={@narrowed}
      >
        <p>page</p>
      </ApiaryWeb.Layouts.app>
      """
      |> rendered_to_string()
    end
  end

  describe "the account menu and the Instance" do
    setup do
      %{scope: sign_up_fixture().scope}
    end

    test "the account menu holds the person's own; Instance settings is the Qory Apiary menu's",
         %{scope: scope} do
      html = level_shell(scope, %{place: :workspace, counts: %{}})
      assert attribute(html, "#user-menu-settings", "href") == "/users/settings"
      assert attribute(html, "#user-menu-organisations", "href") == "/users/organisations"
      refute html =~ ~s(id="user-menu-instance")
      refute html =~ ~s(id="brand-menu-instance")

      # Where a section of the Instance level is open: Instance settings, first in the Qory
      # Apiary menu, leading to the first section, then a rule before Docs. The account
      # menu has no Instance.
      for given <- [%{place: :workspace}, %{place: :instance, section: :accounts}] do
        html = level_shell(scope, Map.put(given, :counts, %{instance: instance_sections()}))
        refute html =~ ~s(id="user-menu-instance")

        link = "#sidebar .q-sidebar-foot #brand-menu ul[role='menu'] > li > a#brand-menu-instance"
        assert attribute(html, link, "href") == "/instance/organisations"
        assert attribute(html, link, "role") == "menuitem"
        assert text(html, "#brand-menu-instance") == "Instance settings"

        assert attribute(
                 html,
                 "#brand-menu li:has(#brand-menu-instance) + li.menu-divider",
                 "role"
               ) == "separator"

        assert before?(html, ~s(id="brand-menu-instance"), ~s(id="brand-menu-docs"))
      end

      assert [%{key: :settings}, %{key: :organisations}] =
               ApiaryWeb.Layouts.account_menu_entries(scope)

      assert ApiaryWeb.Layouts.instance_sections(scope) == []
      assert ApiaryWeb.Layouts.instance_sections(nil) == []
    end

    test "an Instance page keeps the sidebar it came from; its sections are the second column",
         %{scope: scope} do
      html =
        level_shell(scope, %{
          place: :instance,
          section: :accounts,
          counts: %{instance: instance_sections()}
        })

      assert attribute(html, "aside#sidebar", "aria-label") == "Workspace"
      assert attribute(html, "#instance-tabs .q-second-heading #instance-tabs-heading", "id")
      # The level's name, as Workspace settings and Organisation settings.
      assert text(html, "#instance-tabs-heading") == "Instance settings"
      assert attribute(html, "#instance-tabs", "aria-labelledby") == "instance-tabs-heading"
      refute html =~ ~s(id="instance-tabs-place")
      assert attribute(html, "#instance-tab-organisations", "href") == "/instance/organisations"
      assert attribute(html, "#instance-tab-accounts", "aria-current") == "page"
      refute html =~ ~s(id="drawer-sections")
      assert attribute(html, "#breadcrumb a", "href") == "/instance/organisations"
      # With a second column, a phone's bar names the section alone: the disclosure names
      # the level.
      assert attribute(html, "#breadcrumb li", "class") =~ "q-trail-lead"
      assert trail(html) == ["Instance settings", "Accounts"]

      assert html =~
               ~r{id="breadcrumb".*Instance settings.*aria-current="page"[^>]*>\s*<span class="truncate">Accounts}s

      # One section opens no second column.
      html =
        level_shell(scope, %{
          place: :instance,
          section: :organisations,
          counts: %{instance: Enum.take(instance_sections(), 1)}
        })

      refute html =~ ~s(id="instance-tabs")
      refute html =~ ~s(id="settings-disclosure")

      # With no second column, a phone's bar keeps both: Instance settings / Organisations.
      assert trail(html) == ["Instance settings", "Organisations"]
      refute attribute(html, "#breadcrumb li", "class") =~ "q-trail-lead"
      refute attribute(html, "#breadcrumb .q-trail-sep", "class") =~ "max-md:hidden"
    end

    test "with no workspace, a person's and an Instance page stand alone in the person's column",
         %{scope: scope} do
      scope = %{scope | workspace: nil}

      for {place, nav} <- [person: :user_settings, instance: nil] do
        html =
          level_shell(scope, %{
            place: place,
            nav: nav,
            section: :accounts,
            counts: %{instance: instance_sections()}
          })

        assert attribute(html, "aside#sidebar", "aria-label") == "Your account"
        assert attribute(html, "#sidebar #nav-group-account #nav-user_settings", "href")
        refute html =~ ~s(id="nav-overview")
        if place == :person, do: refute(html =~ "q-has-second")
      end
    end

    test "a level's settings with one section open no second column", %{scope: scope} do
      [general | _] = ApiaryWeb.SettingsComponents.sections(scope, :workspace)

      html = level_shell(scope, %{nav: :settings, sections: [general], section: :general})
      refute html =~ ~s(id="settings-tabs")
      refute html =~ "q-has-second"

      # Without a second column Settings is the page itself; with one, its parent.
      assert attribute(html, "#nav-settings", "aria-current") == "page"
      refute attribute(html, "#nav-settings", "class") =~ "q-nav-parent"

      html =
        level_shell(scope, %{
          nav: :settings,
          sections: ApiaryWeb.SettingsComponents.sections(scope, :workspace),
          section: :general
        })

      assert html =~ "q-has-second"
      assert attribute(html, "#settings-tab-general", "aria-current") == "page"
      assert attribute(html, "#nav-settings", "aria-current") == "true"
      assert attribute(html, "#nav-settings", "class") =~ "q-nav-parent"
    end

    test "a page under a section, with segments of its own, has the section as its parent",
         %{scope: scope} do
      assigns = %{
        scope: scope,
        sections: ApiaryWeb.SettingsComponents.sections(scope, :workspace)
      }

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app
          flash={%{}}
          current_scope={@scope}
          nav={:settings}
          sections={@sections}
          section={:runs}
        >
          <:crumb>Retention of events</:crumb>
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      # The section and Workspace settings are the page's parents; the page is the
      # breadcrumb's last. The frame writes the level and the section; the page, the rest.
      assert attribute(html, "#settings-tab-runs", "aria-current") == "true"
      assert attribute(html, "#nav-settings", "aria-current") == "true"
      refute html =~ ~r{id="(settings-tab|nav)-[a-z_]+"[^>]*aria-current="page"}
      assert html =~ ~r{aria-current="page"[^>]*>\s*<span class="truncate">Retention of events}

      org = scope.organisation.slug
      ws = scope.workspace.slug

      # (the organisation's segment starts with its avatar's initial)
      assert tl(trail(html)) == [
               scope.workspace.name,
               "Workspace settings",
               "Runs",
               "Retention of events"
             ]

      assert attribute(html, "a#breadcrumb-settings", "href") == "/#{org}/#{ws}/settings"
      assert attribute(html, "a#breadcrumb-section", "href") == "/#{org}/#{ws}/settings/runs"
      refute attribute(html, "#breadcrumb-section", "aria-current")

      # A page may lead its section's segment elsewhere, such as a tab of it or its list
      # as it was found, and mark the section as its parent without segments of its own,
      # as a tab other than the one the section's entry leads to does (Variables).
      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app
          flash={%{}}
          current_scope={@scope}
          nav={:settings}
          sections={@sections}
          section={:people}
          section_path="/acme/shop/settings/people?q=dana"
          section_current="true"
        >
          <:crumb>Dana</:crumb>
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      assert attribute(html, "a#breadcrumb-section", "href") ==
               "/acme/shop/settings/people?q=dana"

      assert attribute(html, "#settings-tab-people", "aria-current") == "true"

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app
          flash={%{}}
          current_scope={@scope}
          nav={:settings}
          sections={@sections}
          section={:runs}
          section_current="true"
        >
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      assert attribute(html, "#settings-tab-runs", "aria-current") == "true"
      assert attribute(html, "span#breadcrumb-section", "aria-current") == "page"
    end

    test "a person's page under a section names it in the breadcrumb, then its own segments",
         %{scope: scope} do
      assigns = %{scope: scope}

      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app flash={%{}} current_scope={@scope} nav={:user_organisations}>
          <:crumb>New organisation</:crumb>
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      trail =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#breadcrumb li")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.replace(~r/[\s\/]+/, " ") |> String.trim()))

      assert trail == ["Your settings", "Organisations", "New organisation"]

      assert attribute(html, "#breadcrumb a[href='/users/organisations']", "class") =~
               "q-trail-link"

      assert html =~
               ~r{id="breadcrumb".*aria-current="page"[^>]*>\s*<span class="truncate">New organisation}s

      assert attribute(html, "#nav-user_organisations", "aria-current") == "true"

      # Without segments the section is the page.
      html =
        rendered_to_string(~H"""
        <ApiaryWeb.Layouts.app flash={%{}} current_scope={@scope} nav={:user_organisations}>
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """)

      refute attribute(html, "#breadcrumb a[href='/users/organisations']", "href")

      assert html =~
               ~r{id="breadcrumb".*aria-current="page"[^>]*>\s*<span class="truncate">Organisations}s

      assert attribute(html, "#nav-user_organisations", "aria-current") == "page"
    end

    test "below 1024 px the second column is one disclosure: a button over the same links",
         %{scope: scope} do
      for {given, label} <- [
            {%{
               nav: :settings,
               sections: ApiaryWeb.SettingsComponents.sections(scope, :workspace),
               section: :general
             }, "Workspace settings · #{scope.workspace.name}"},
            {%{place: :instance, section: :accounts, counts: %{instance: instance_sections()}},
             "Instance settings"},
            {%{place: :person, nav: :user_preferences}, "Your settings"}
          ] do
        html = level_shell(scope, given)

        [list] =
          html
          |> LazyHTML.from_fragment()
          |> LazyHTML.query(".q-second-list")
          |> LazyHTML.attribute("id")

        # The button names the level and the place, opens the list in place, and Escape on
        # it or on a link of the list closes it and gives it the focus back.
        button = "nav.q-second > button#settings-disclosure"
        assert attribute(html, button, "type") == "button"
        assert attribute(html, button, "aria-expanded") == "false"
        assert attribute(html, button, "aria-controls") == list
        assert attribute(html, button, "phx-click") =~ "toggle_attr"
        assert attribute(html, button, "phx-key") == "Escape"
        assert attribute(html, button, "phx-keydown") =~ "aria-expanded"
        assert attribute(html, button, "phx-keydown") =~ "focus"

        text =
          html
          |> LazyHTML.from_fragment()
          |> LazyHTML.query(button)
          |> LazyHTML.text()
          |> String.replace(~r/\s+/, " ")
          |> String.trim()

        assert text == label

        # The separator is seen, not read: the button's name is the level and the place.
        # The column's heading carries the place's full name, which it may cut short.
        if label =~ " · " do
          assert html =~ ~s(<span aria-hidden="true"> · </span>)

          assert attribute(html, "nav.q-second .q-second-place", "title") ==
                   scope.workspace.name
        end

        # The list follows the button, every link in it, each closing on Escape.
        assert before?(html, ~s(id="settings-disclosure"), ~s(id="#{list}"))
        assert attribute(html, "##{list} a.q-second-link", "phx-key") == "Escape"

        # The drawer holds the sidebar alone.
        refute html =~ ~s(id="drawer-sections")
      end

      # The stylesheet: the button below 1024 px, the column's heading from 1024 px; the
      # list shown while the button is expanded.
      css = File.read!(Path.expand("../../../assets/css/app.css", __DIR__))

      assert css =~
               ~r/\.q-second-toggle\[aria-expanded="true"\] \+ \.q-second-list \{\s*display: grid;/

      assert css =~
               ~r/@media \(min-width: 1024px\) \{[^@]*?\.q-second-toggle \{\s*display: none;/s

      refute css =~ "q-drawer-sections"
    end

    defp instance_sections do
      for {key, label} <- [organisations: "Organisations", accounts: "Accounts"] do
        %ApiaryWeb.Nav.Entry{
          key: key,
          label: label,
          path: "/instance/#{key}",
          place: :instance,
          section: :instance
        }
      end
    end

    defp level_shell(scope, given) do
      assigns =
        Map.merge(
          %{scope: scope, nav: nil, place: nil, section: nil, sections: nil, counts: %{}},
          given
        )

      ~H"""
      <ApiaryWeb.Layouts.app
        flash={%{}}
        current_scope={@scope}
        nav={@nav}
        place={@place}
        counts={@counts}
        sections={@sections}
        section={@section}
      >
        <p>page</p>
      </ApiaryWeb.Layouts.app>
      """
      |> rendered_to_string()
    end
  end

  describe "the Instance, for an instance admin" do
    setup :register_and_log_in_user

    test "the Qory Apiary menu's Instance settings leads to the first section for an instance admin, and is absent for anyone else",
         %{conn: conn, user: user, scope: scope} do
      home = ~p"/#{scope.organisation}/#{scope.workspace}"

      {:ok, view, _html} = live(conn, home)
      refute has_element?(view, "#brand-menu-instance")

      {:ok, %{granted?: true}} = Organisations.grant_instance_admin(user)
      [first | _] = ApiaryWeb.Layouts.instance_sections(scope)
      path = ApiaryWeb.Nav.Entry.path(first, scope.organisation, scope.workspace)

      {:ok, view, _html} = live(conn, home)

      assert has_element?(
               view,
               "#sidebar #brand-menu a#brand-menu-instance[href='#{path}']",
               "Instance settings"
             )

      refute has_element?(view, "#user-menu-instance")

      # The sidebar is the one they came from, and the palette asks its workspace. The
      # core's one section opens no second column; with an edition's sections before it,
      # the column lists it too. The drawer never copies the sections.
      {:ok, view, _html} = live(conn, ~p"/instance/configuration")
      refute has_element?(view, "#drawer-sections")

      case ApiaryWeb.Layouts.instance_sections(scope) do
        [_configuration] ->
          refute has_element?(view, "#instance-tabs")

        [_, _ | _] ->
          assert has_element?(
                   view,
                   "#instance-tabs a#instance-tab-configuration[href='/instance/configuration'][aria-current='page']"
                 )
      end

      assert has_element?(view, "aside#sidebar[aria-label='Workspace']")
      assert has_element?(view, "dialog#palette[data-url='#{workspace_path(scope, "/jump")}']")
    end
  end

  describe "the person with no organisation" do
    test "their pages have the person's sidebar, and no palette, New or breadcrumb of a place",
         %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, ~p"/users/organisations")

      assert has_element?(view, "aside#sidebar[aria-label='Your account']")
      assert has_element?(view, "#nav-group-account #nav-user_organisations[aria-current='page']")
      refute has_element?(view, "#palette-open, #palette, #new-menu")

      assert has_element?(
               view,
               "#top-bar #user-menu-button[aria-label='Account menu, #{user.email}']"
             )

      assert has_element?(view, "#user-menu-account", "Your personal account")
      assert has_element?(view, "#sidebar #brand-menu a#brand-menu-docs[href='/docs']")
      assert html =~ ~r{<title[^>]*>\s*No workspace yet · Qory Apiary\s*</title>}
    end
  end

  describe "a page without a person" do
    test "has no sidebar, and the Qory Apiary menu opens downward from the bar" do
      assigns = %{}

      html =
        ~H"""
        <ApiaryWeb.Layouts.app flash={%{}} current_scope={nil}>
          <p>page</p>
        </ApiaryWeb.Layouts.app>
        """
        |> rendered_to_string()

      refute html =~ ~s(id="sidebar")
      refute html =~ ~s(id="breadcrumb")
      refute html =~ ~s(id="user-menu")
      assert html =~ ~r{<header[^>]*id="top-bar".*id="brand-menu"}s
      refute html =~ "dropdown-top"
      assert html =~ ~s(id="brand-menu-docs")
      assert html =~ "hero-chevron-down-micro"

      # The same button and Changelog line as the sidebar's.
      product = ApiaryWeb.Edition.product_name()
      assert text(html, "#brand-menu-button") == product
      assert attribute(html, "#brand-menu-button", "aria-label") == "#{product} menu"
      assert text(html, "#brand-menu-changelog") =~ ~r/^Changelog \S+$/
      assert count(html, "#brand-menu-button #brand-version") == 0
    end

    test "the Qory Apiary menu's Changelog line reads Changelog alone without a version" do
      html =
        render_component(&ApiaryWeb.Layouts.brand_menu/1, version: nil, direction: "up")

      assert text(html, "#brand-menu-changelog") == "Changelog"
      assert count(html, "#brand-version") == 0
      assert text(html, "#brand-menu-button") == ApiaryWeb.Edition.product_name()

      html =
        render_component(&ApiaryWeb.Layouts.brand_menu/1, version: "0.1.0", direction: "up")

      assert text(html, "#brand-menu-changelog") == "Changelog 0.1.0"
      assert attribute(html, "#brand-menu-changelog #brand-version", "title") == "Version 0.1.0"
    end

    test "folded, the sidebar's foot shows the mark alone, and the open menu its version" do
      css = File.read!(Path.expand("../../../assets/css/app.css", __DIR__))

      assert css =~
               ~r/\[data-sidebar="collapsed"\] :is\(\.q-brand-name, \.q-brand-chev\) \{\s*display: none;/

      refute css =~ ~r/\[data-sidebar="collapsed"\][^{]*\.q-brand-version/
    end
  end

  describe "a scroll box in a page of the window's height" do
    # The side beside the Stages canvas and a run's Transcript scroll inside a page that is
    # the window's height. Their hidden labels (`.sr-only`, absolute) stay inside them only
    # while they are positioned; else the labels make the page taller than the window.
    # The test reads the rule whose whole selector is the class, without comments, so the
    # file's indent and spacing do not matter. It covers these two boxes only.
    test "keeps its hidden labels inside it" do
      css =
        File.read!(Path.expand("../../../assets/css/app.css", __DIR__))
        |> String.replace(~r{/\*.*?\*/}s, "")

      for class <- ~w(q-canvas-side q-term-tr) do
        bodies =
          Regex.scan(~r/(?:^|[{};])\s*\.#{class}\s*\{([^{}]*)\}/, css, capture: :all_but_first)

        assert bodies != [], "app.css has no rule for .#{class} alone"

        assert Enum.any?(bodies, fn [body] ->
                 body =~ ~r/(?:^|;)\s*position\s*:\s*relative\s*(?:;|$)/
               end),
               "no rule for .#{class} alone sets position: relative"
      end
    end
  end

  describe "the title" do
    test "defaults to Qory Apiary", %{conn: conn} do
      response = conn |> get(~p"/") |> html_response(200)
      assert response =~ ~s(<title phx-r data-default="Qory Apiary" data-suffix=" · Qory Apiary">)
      assert response =~ ~r{<title[^>]*>\s*Welcome · Qory Apiary\s*</title>}
      assert response =~ "Welcome to Qory Apiary"
    end
  end

  describe "the auth panel" do
    @tag :feature_sets
    test "the slogan is one sentence with its accented words", %{conn: conn} do
      response = conn |> get(~p"/") |> html_response(200)

      assert response =~
               ~s(Can you trust your agents? With Qory <span class="text-accent">you don&#39;t have to</span>.)

      # The line under it, by the instance's features.
      assert response =~
               "Every run of a connected machine reports to Qory Apiary: its session, terminal and every connection, with the decision and rule behind it." ==
               Apiary.Features.on?(:security)
    end
  end

  describe "the reader" do
    test "the body hands the scripts the locale and the time zone the server formats in", %{
      conn: conn
    } do
      html = conn |> get(~p"/users/log-in") |> html_response(200)

      assert html =~ ~s(data-locale="en-GB")
      assert html =~ ~s(data-time-zone="Etc/UTC")
    end
  end

  describe "time_ago" do
    test "says the time as people say it, with the count's plural" do
      now = ~U[2026-09-20 14:04:00Z]
      time = &ApiaryWeb.Format.time_ago(&1, now)

      assert time.(~U[2026-09-20 14:03:30Z]) == "Just now"
      assert time.(~U[2026-09-20 14:03:00Z]) == "1 minute ago"
      assert time.(~U[2026-09-20 14:02:00Z]) == "2 minutes ago"
      assert time.(~U[2026-09-20 13:00:00Z]) == "1 hour ago"
      assert time.(~U[2026-09-20 11:00:00Z]) == "3 hours ago"
      assert time.(~U[2026-09-19 16:40:03Z]) == "Yesterday, 16:40"
      assert time.(~U[2026-09-17 10:00:00Z]) == "3 days ago"
      assert time.(~U[2026-09-01 10:00:00Z]) == "1 Sept 2026"
    end

    test "mid-sentence: just now and yesterday in lower case, every other form the same" do
      now = ~U[2026-09-20 14:04:00Z]
      start = &ApiaryWeb.Format.time_ago(&1, now, case: :start)
      inline = &ApiaryWeb.Format.time_ago(&1, now, case: :inline)

      assert inline.(~U[2026-09-20 14:03:30Z]) == "just now"
      assert inline.(~U[2026-09-20 14:03:00Z]) == "1 minute ago"
      assert inline.(~U[2026-09-20 14:02:00Z]) == "2 minutes ago"
      assert inline.(~U[2026-09-20 13:00:00Z]) == "1 hour ago"
      assert inline.(~U[2026-09-20 11:00:00Z]) == "3 hours ago"
      assert inline.(~U[2026-09-19 16:40:03Z]) == "yesterday, 16:40"
      assert inline.(~U[2026-09-17 10:00:00Z]) == "3 days ago"
      assert inline.(~U[2026-09-01 10:00:00Z]) == "1 Sept 2026"

      assert start.(~U[2026-09-20 14:03:30Z]) == "Just now"
      assert start.(~U[2026-09-20 14:03:00Z]) == "1 minute ago"
      assert start.(~U[2026-09-20 14:02:00Z]) == "2 minutes ago"
      assert start.(~U[2026-09-20 13:00:00Z]) == "1 hour ago"
      assert start.(~U[2026-09-20 11:00:00Z]) == "3 hours ago"
      assert start.(~U[2026-09-19 16:40:03Z]) == "Yesterday, 16:40"
      assert start.(~U[2026-09-17 10:00:00Z]) == "3 days ago"
      assert start.(~U[2026-09-01 10:00:00Z]) == "1 Sept 2026"

      for at <- [~U[2026-09-20 14:03:30Z], ~U[2026-09-19 16:40:03Z], ~U[2026-09-01 10:00:00Z]] do
        assert ApiaryWeb.Format.time_ago(at, now) == start.(at)
      end
    end

    test "each lower-case form is a sentence in the catalogues, the counterpart of its start" do
      for path <- ["default.pot", "en@software/LC_MESSAGES/default.po"] do
        catalogue = File.read!(Application.app_dir(:apiary, "priv/gettext/" <> path))

        for {lower, upper} <- [
              {"just now", "Just now"},
              {"yesterday, %{time}", "Yesterday, %{time}"}
            ] do
          assert catalogue =~ ~s(msgid "#{lower}"\n), path
          assert catalogue =~ ~s(msgid "#{upper}"\n), path
        end
      end

      Gettext.with_locale(ApiaryWeb.Gettext, "en@software", fn ->
        now = ~U[2026-09-20 14:04:00Z]

        assert ApiaryWeb.Format.time_ago(~U[2026-09-20 14:03:30Z], now, case: :inline) ==
                 "just now"

        assert ApiaryWeb.Format.time_ago(~U[2026-09-19 16:40:03Z], now, case: :inline) ==
                 "yesterday, 16:40"
      end)
    end

    test "the component: lower case with case={:inline}, the start form by default" do
      at = DateTime.add(DateTime.utc_now(), -10, :second)

      inline = render_component(&ApiaryWeb.CoreComponents.time_ago/1, at: at, case: :inline)
      start = render_component(&ApiaryWeb.CoreComponents.time_ago/1, at: at)

      assert text(inline, "time") == "just now"
      assert text(start, "time") == "Just now"
      assert attribute(inline, "time", "datetime") == DateTime.to_iso8601(at)
      assert attribute(inline, "time", "title") == attribute(start, "time", "title")
    end
  end
end
